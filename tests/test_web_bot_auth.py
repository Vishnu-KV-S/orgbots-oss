"""Web Bot Auth: the bots' browser signs every request as an agent, and the server
publishes the signed key list a site checks it against.

Pinned to published material: the RFC 8037 §A.3 thumbprint, and RFC 9421's Ed25519 test
key, whose thumbprint is the `keyid` in Cloudflare's own examples. Signatures are
checked with the public key over the signature base built here from the headers sent —
what a verifier does. (Against Cloudflare itself the same code was checked by hand: its
research server answers "You successfully authenticated as owning the test public key",
and crawltest.com/cdn-cgi/web-bot-auth answers 401 "unknown public key" — a well-formed
request from a key it does not know yet.)
"""

from __future__ import annotations

import base64
import json
import re
import stat
from pathlib import Path
from typing import Any

import httpx
import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import load_der_private_key

from runtime.api.app import create_app as create_runtime
from runtime.computer.app import create_app as create_computer
from runtime.computer.engine import DesktopChrome
from runtime.computer.webbotauth import DIRECTORY_TYPE, Signer, authority

RFC9421_TEST_KEY = "MC4CAQAwBQYDK2VwBCIEIJ+DYvh6SEqVTm50DFtMDoQikTmiCqirVv9mWG9qfSnF"
NONCE = "bm9uY2U="


def _test_key() -> Any:
    return load_der_private_key(base64.b64decode(RFC9421_TEST_KEY), None)


def _verify(base: str, header: str) -> None:
    """Checked with the test key's public half: raises if the signature does not match."""
    match = re.fullmatch(r"sig1=:(.+):", header)
    assert match is not None
    _test_key().public_key().verify(base64.b64decode(match.group(1)), base.encode())


def test_the_keyid_is_the_jwk_thumbprint() -> None:
    rfc8037 = base64.urlsafe_b64decode("nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A=")
    signer = Signer(Ed25519PrivateKey.from_private_bytes(rfc8037), "https://a.test")
    assert signer.jwk["x"] == "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"
    assert signer.keyid == "kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k"
    cloudflare = Signer(_test_key(), "https://a.test")
    assert cloudflare.keyid == "poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U"


def test_a_request_is_signed_over_its_authority_and_the_agent() -> None:
    signer = Signer(_test_key(), "https://bots.example.com/")
    got = signer.request_headers(
        "https://Shop.Example:443/cart?x=1", now=1_735_689_600, nonce=NONCE
    )
    params = (
        '("@authority" "signature-agent");created=1735689600;'
        'keyid="poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U";alg="ed25519";'
        f'expires=1735689660;nonce="{NONCE}";tag="web-bot-auth"'
    )
    assert got["signature-agent"] == '"https://bots.example.com"', "a quoted string, not sig1="
    assert got["signature-input"] == f"sig1={params}"
    base = (
        '"@authority": shop.example\n'
        '"signature-agent": "https://bots.example.com"\n'
        f'"@signature-params": {params}'
    )
    _verify(base, got["signature"])


def test_what_is_signed_and_what_is_not() -> None:
    assert authority("http://site.test:8080/a") == "site.test:8080"
    assert authority("http://site.test:80/a") == "site.test"
    assert authority("https://[::1]:8443/") == "[::1]:8443"
    signer = Signer(_test_key(), "https://bots.example.com")
    for url in ("data:text/html,x", "blob:https://a.test/1", "chrome://newtab/", "about:blank"):
        assert signer.request_headers(url) == {}
    with pytest.raises(ValueError, match="https://"):
        Signer(_test_key(), "http://bots.example.com")


def test_the_key_list_is_public_keys_only_and_signed_for_the_agents_host() -> None:
    signer = Signer(_test_key(), "https://bots.example.com")
    body, headers = signer.directory(now=1_750_105_829, nonce=NONCE)
    assert json.loads(body) == {
        "keys": [
            {"kty": "OKP", "crv": "Ed25519", "x": "JrQLj5P_89iXES9-vFgrIy29clF9CC_oPPsw3c5D0bs"}
        ]
    }
    assert headers["content-type"] == DIRECTORY_TYPE
    params = (
        '("@authority";req);created=1750105829;'
        'keyid="poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U";alg="ed25519";'
        f'expires=1750106129;nonce="{NONCE}";tag="http-message-signatures-directory"'
    )
    assert headers["signature-input"] == f"sig1={params}"
    base = f'"@authority";req: bots.example.com\n"@signature-params": {params}'
    _verify(base, headers["signature"])


def test_the_key_is_made_once_kept_private_and_reused(tmp_path: Path) -> None:
    path = tmp_path / "keys" / "web-bot-auth.key"
    first = Signer.from_file(path, "https://bots.example.com")
    assert stat.S_IMODE(path.stat().st_mode) == 0o600 and len(path.read_bytes()) == 32
    assert Signer.from_file(path, "https://bots.example.com").keyid == first.keyid


def test_a_signing_browser_does_not_also_hide_that_it_is_automated() -> None:
    hiding = "--disable-blink-features=AutomationControlled"
    assert hiding in DesktopChrome(display=":9")._base
    assert hiding not in DesktopChrome(display=":9", identified=True)._base


async def test_the_computer_serves_the_signed_key_list_only_when_it_signs(tmp_path: Path) -> None:
    signer = Signer(_test_key(), "https://bots.example.com")
    for app, status in (
        (create_computer(tmp_path / "a", signer=signer), 200),
        (create_computer(tmp_path / "b"), 404),
    ):
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://computer"
        ) as client:
            got = await client.get("/web-bot-auth/directory")
            assert got.status_code == status
            health = (await client.get("/healthz")).json()
            if status == 200:
                assert got.headers["content-type"] == DIRECTORY_TYPE
                assert got.headers["signature-input"].startswith('sig1=("@authority";req)')
                assert health["signature_keyid"] == signer.keyid
            else:
                assert health["signature_agent"] is None


async def test_the_runtime_publishes_nothing_unless_it_signs(settings: Any) -> None:
    app = create_runtime(settings)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url="http://runtime"
    ) as client:
        got = await client.get("/v1/web-bot-auth/directory")
    assert got.status_code == 404


def test_the_runtime_signs_the_key_list_as_every_computer_does() -> None:
    """The runtime publishes the list itself (computers sleep), so its list must be the
    computers' own, byte for byte."""
    from runtime.gateway.computers import signing_seed
    from runtime.gateway.web_bot_auth import signed_directory

    seed = signing_seed("m" * 64)
    computer = Signer.from_seed(bytes.fromhex(seed), "https://bots.example.com:8443/")
    assert signed_directory(
        seed, "https://bots.example.com:8443/", now=1_750_105_829, nonce=NONCE
    ) == computer.directory(now=1_750_105_829, nonce=NONCE)


async def test_the_runtime_publishes_the_list_with_no_computer_running(settings: Any) -> None:
    app = create_runtime(
        settings.model_copy(
            update={"signature_agent": "https://bots.example.com", "computer_token": "m" * 64}
        )
    )
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url="http://runtime"
    ) as client:
        got = await client.get("/v1/web-bot-auth/directory")
    assert got.status_code == 200
    assert got.headers["content-type"] == DIRECTORY_TYPE
    assert got.headers["signature-input"].startswith('sig1=("@authority";req)')
