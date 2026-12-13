"""GitHub sign-in — OAuth 2.0, since GitHub is not an OpenID provider.

There is no ID token to verify: the code is exchanged (with the PKCE verifier) for an
access token, and the token is used once, to ask GitHub's API who it belongs to and which
of their email addresses are verified. Only a verified primary address signs anyone in —
an unverified one could be someone else's. The token is not kept.
"""

from __future__ import annotations

from dataclasses import dataclass
from urllib.parse import urlencode

import httpx

from runtime.gateway.oidc import OIDCError

AUTHORIZE_URL = "https://github.com/login/oauth/authorize"
TOKEN_URL = "https://github.com/login/oauth/access_token"  # noqa: S105  a URL, not a secret
API_URL = "https://api.github.com"


@dataclass(frozen=True)
class GitHubUser:
    email: str
    name: str


class GitHubOAuth:
    def __init__(self, *, transport: httpx.AsyncBaseTransport | None = None) -> None:
        self._transport = transport

    def _http(self) -> httpx.AsyncClient:
        return httpx.AsyncClient(timeout=10.0, transport=self._transport, follow_redirects=False)

    def authorize_url(
        self, *, client_id: str, redirect_uri: str, state: str, challenge: str
    ) -> str:
        query = {
            "client_id": client_id,
            "redirect_uri": redirect_uri,
            "scope": "read:user user:email",
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
            "allow_signup": "false",
        }
        return AUTHORIZE_URL + "?" + urlencode(query)

    async def exchange(
        self, *, client_id: str, client_secret: str, code: str, redirect_uri: str, verifier: str
    ) -> GitHubUser:
        """Who signed in — or `OIDCError`, whose message is shown."""
        try:
            async with self._http() as http:
                got = await http.post(
                    TOKEN_URL,
                    data={
                        "client_id": client_id,
                        "client_secret": client_secret,
                        "code": code,
                        "redirect_uri": redirect_uri,
                        "code_verifier": verifier,
                    },
                    headers={"accept": "application/json"},
                )
                body = got.json()
                token = body.get("access_token") if isinstance(body, dict) else None
                if got.status_code != 200 or not isinstance(token, str):
                    said = body if isinstance(body, dict) else {}
                    error = said.get("error_description") or said.get("error") or got.status_code
                    raise OIDCError(f"GitHub refused the sign-in: {error}")
                headers = {
                    "authorization": f"Bearer {token}",
                    "accept": "application/vnd.github+json",
                }
                user = await http.get(f"{API_URL}/user", headers=headers)
                emails = await http.get(f"{API_URL}/user/emails", headers=headers)
            user.raise_for_status()
            emails.raise_for_status()
            profile, addresses = user.json(), emails.json()
        except (httpx.HTTPError, ValueError) as exc:
            raise OIDCError(f"GitHub did not answer: {exc}") from exc
        email = ""
        for entry in addresses if isinstance(addresses, list) else []:
            if isinstance(entry, dict) and entry.get("primary") and entry.get("verified"):
                email = str(entry.get("email") or "")
        if not email:
            raise OIDCError("your GitHub account has no verified primary email address")
        name = ""
        if isinstance(profile, dict):
            name = str(profile.get("name") or profile.get("login") or "")
        return GitHubUser(email=email, name=name[:80])
