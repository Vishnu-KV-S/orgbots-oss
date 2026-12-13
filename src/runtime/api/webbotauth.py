"""The bots' key list, published — `/.well-known/http-message-signatures-directory`.

When the bots' browser signs its requests (`RUNTIME_SIGNATURE_AGENT`, see
`runtime.computer.webbotauth`), a site checking a signature fetches the public keys from
the agent's own address. The web app rewrites that path here (`ui/proxy.ts`).

Every computer signs with one key derived from the runtime's secret
(`computers.signing_seed`), so the runtime makes and signs the list itself
(`gateway.web_bot_auth`). It works while every computer sleeps, and a request to this
public address never reaches Docker.

Public on purpose, like any `/.well-known` document: it holds public keys only.
"""

from __future__ import annotations

from fastapi import APIRouter, HTTPException, Request, Response

from runtime.gateway.computers import signing_seed
from runtime.gateway.web_bot_auth import signed_directory
from runtime.settings import Settings

router = APIRouter(prefix="/v1/web-bot-auth", tags=["computer"])


@router.get("/directory")
async def directory(request: Request) -> Response:
    settings: Settings = request.app.state.settings
    if not settings.signature_agent:
        raise HTTPException(status_code=404, detail="this server's bots do not sign requests")
    if not settings.computer_token:
        raise HTTPException(status_code=503, detail="the computers' secret is not set")
    try:
        body, headers = signed_directory(
            signing_seed(settings.computer_token), settings.signature_agent
        )
    except ValueError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    return Response(content=body, headers=headers)
