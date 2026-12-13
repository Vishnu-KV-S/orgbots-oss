"""`python -m runtime.computer.main` — start a computer's browser service.

In docker/computer, one container for each organization (runtime.gateway.computers).

RUNTIME_COMPUTER_PORT=8020            # where it listens (loopback in docker/computer)
RUNTIME_COMPUTER_PROFILE=.computer    # cookies and logins live here
RUNTIME_COMPUTER_WORKSPACE=.computer/workspace   # the bots' shared /workspace
COMPUTER_SANDBOX_NETWORK=on           # off: sandboxed commands have no network
COMPUTER_LOCAL_COMMANDS=off           # on: bots may run unsandboxed commands here
COMPUTER_BROWSER=playwright           # desktop: a real Chrome on $DISPLAY (docker/computer)
RUNTIME_COMPUTER_HEADLESS=true        # playwright only
COMPUTER_CHROMIUM_PATH=...            # playwright only: a specific Chromium build
COMPUTER_CHROME_PATH=google-chrome    # desktop only
COMPUTER_CHROME_FLAGS=...             # desktop only: extra Chrome switches
COMPUTER_DESKTOP_URL=...              # where a person sees the whole desktop (noVNC)
COMPUTER_SHELL_SOCKET=...             # bots' commands run in the shell container there
COMPUTER_TOKEN=...                    # asked of every caller (else RUNTIME_COMPUTER_TOKEN);
                                      # required, unless COMPUTER_ALLOW_NO_TOKEN=1 and the
                                      # host is loopback
COMPUTER_CALLERS=loopback             # answer loopback callers only: the runtime's
                                      # `docker exec` relay (docker/computer)
COMPUTER_ALLOWED_HOSTS=a,b            # more names callers may address it by (Host), beside
                                      # 127.0.0.1, localhost, ::1, computer and its hostname
COMPUTER_BROWSER_PRIVATE=allow        # pages may reach private addresses (a developer's)
COMPUTER_SIGNATURE_AGENT=https://...  # sign every request as this agent (Web Bot Auth;
                                      # else RUNTIME_SIGNATURE_AGENT; empty: no signing)
COMPUTER_SIGNING_KEY=...              # its Ed25519 key, made on first use (beside the
                                      # profiles by default)
COMPUTER_SIGNING_SEED=<64 hex>        # or the key itself, given: every organization's
                                      # computer then signs with the one key the runtime
                                      # publishes (runtime.gateway.computers)
"""

from __future__ import annotations

import ipaddress
import os
import socket
import sys
from pathlib import Path

import uvicorn

from runtime.computer.app import create_app
from runtime.computer.engine import engine_from_env, signature_agent
from runtime.computer.webbotauth import Signer


def loopback(host: str) -> bool:
    if host.strip().lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.strip().strip("[]")).is_loopback
    except ValueError:
        return False


def allowed_hosts() -> set[str]:
    """The names the runtime may address this computer by: loopback, the compose
    service's name, this machine's own name, and any in `COMPUTER_ALLOWED_HOSTS`."""
    names = {"127.0.0.1", "localhost", "::1", "computer", socket.gethostname().lower()}
    extra = os.environ.get("COMPUTER_ALLOWED_HOSTS", "")
    return names | {h.strip().lower() for h in extra.split(",") if h.strip()}


def callers() -> set[str] | None:
    """`COMPUTER_CALLERS=loopback`: callers on this machine only. Unset: any."""
    if os.environ.get("COMPUTER_CALLERS", "").strip().lower() != "loopback":
        return None
    return {"127.0.0.1", "::1"}


def signer(key: Path, agent: str) -> Signer | None:
    if not agent:
        return None
    seed = os.environ.get("COMPUTER_SIGNING_SEED", "").strip()
    if seed:
        return Signer.from_seed(bytes.fromhex(seed), agent)
    return Signer.from_file(key, agent)


def main() -> None:
    port = int(os.environ.get("RUNTIME_COMPUTER_PORT", "8020"))
    host = os.environ.get("RUNTIME_COMPUTER_HOST", "127.0.0.1")
    token = os.environ.get("COMPUTER_TOKEN") or os.environ.get("RUNTIME_COMPUTER_TOKEN")
    # A browser signed in to real accounts, answering whoever reaches the port, is not
    # started by accident: without a token only on loopback, and only when asked for.
    if not token and (os.environ.get("COMPUTER_ALLOW_NO_TOKEN") != "1" or not loopback(host)):
        sys.exit(
            "runtime.computer: no COMPUTER_TOKEN (or RUNTIME_COMPUTER_TOKEN). Set one — "
            "the runtime sends RUNTIME_COMPUTER_TOKEN — or, on loopback only, "
            "COMPUTER_ALLOW_NO_TOKEN=1."
        )
    profile = Path(os.environ.get("RUNTIME_COMPUTER_PROFILE", ".computer/profile"))
    headless = os.environ.get("RUNTIME_COMPUTER_HEADLESS", "true").lower() != "false"
    workspace = Path(
        os.environ.get("RUNTIME_COMPUTER_WORKSPACE", str(profile.parent / "workspace"))
    )
    agent = signature_agent()
    key = Path(os.environ.get("COMPUTER_SIGNING_KEY") or profile.parent / "web-bot-auth.key")
    uvicorn.run(
        create_app(
            profile,
            headless=headless,
            workspace=workspace,
            engine=engine_from_env(),
            desktop_url=os.environ.get("COMPUTER_DESKTOP_URL") or None,
            desktop_size=os.environ.get("COMPUTER_SCREEN") or None,
            shell_socket=os.environ.get("COMPUTER_SHELL_SOCKET") or None,
            commands=os.environ.get("COMPUTER_COMMANDS", "").strip().lower() != "off",
            token=token,
            peers=callers(),
            signer=signer(key, agent),
            allowed_hosts=allowed_hosts(),
        ),
        host=host,
        port=port,
        log_level="info",
    )


if __name__ == "__main__":
    main()
