"""OpenTelemetry export — an organization's events to its own collector, as OTLP logs.

OTLP/HTTP with the JSON encoding (`POST {endpoint}/v1/logs`), which every OpenTelemetry
Collector, and most vendors' intake, accepts without a protobuf toolchain here. One
request per batch; a non-2xx answer is an `OTelError` with the collector's reason, and
the exporter keeps the batch for its next try.

Records are built by `runtime.runtime.telemetry` from the audit trail and the gateway's
decision log; this module only knows the wire format and the HTTP.
"""

from __future__ import annotations

import datetime as dt
from typing import Any
from urllib.parse import urlsplit, urlunsplit

import httpx

from runtime.gateway.egress import public_transport

SERVICE = "agent-org-runtime"
TIMEOUT_S = 15.0


class OTelError(Exception):
    """The collector could not be reached, or refused the batch. Shown to admins."""


def _value(value: Any) -> dict[str, Any]:
    if isinstance(value, bool):
        return {"boolValue": value}
    if isinstance(value, int):
        return {"intValue": str(value)}
    if isinstance(value, float):
        return {"doubleValue": value}
    return {"stringValue": str(value)}


def attributes(values: dict[str, Any]) -> list[dict[str, Any]]:
    return [{"key": k, "value": _value(v)} for k, v in values.items() if v not in (None, "")]


def log_record(
    when: dt.datetime, name: str, attrs: dict[str, Any], *, severity: str = "INFO"
) -> dict[str, Any]:
    nanos = str(int(when.timestamp() * 1_000_000_000))
    number = {"INFO": 9, "WARN": 13, "ERROR": 17}.get(severity, 9)
    return {
        "timeUnixNano": nanos,
        "observedTimeUnixNano": nanos,
        "severityNumber": number,
        "severityText": severity,
        "body": {"stringValue": name},
        "attributes": attributes({"event.name": name, **attrs}),
    }


def payload(organization_id: str, scope: str, records: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        "resourceLogs": [
            {
                "resource": {
                    "attributes": attributes(
                        {"service.name": SERVICE, "agent_org.organization_id": organization_id}
                    )
                },
                "scopeLogs": [{"scope": {"name": scope}, "logRecords": records}],
            }
        ]
    }


def logs_url(endpoint: str) -> str:
    """The OTLP/HTTP logs address for a collector's: `/v1/logs` on its path."""
    parts = urlsplit(endpoint.strip())
    path = parts.path.rstrip("/")
    if not path.endswith("/v1/logs"):
        path += "/v1/logs"
    return urlunsplit((parts.scheme, parts.netloc, path, parts.query, ""))


class OTLPSender:
    def __init__(
        self, *, transport: httpx.AsyncBaseTransport | None = None, public_only: bool = False
    ) -> None:
        """`public_only`: the collector must be on a public address (`gateway.egress`).
        A hosted runtime sets it — any customer's admin names the collector, and the
        worker posts to it every few seconds."""
        self._transport = transport
        self._public_only = public_only

    async def send(self, endpoint: str, headers: dict[str, str], body: dict[str, Any]) -> None:
        url = logs_url(endpoint)
        transport = self._transport
        if transport is None and self._public_only:
            transport = public_transport()
        try:
            async with httpx.AsyncClient(
                timeout=TIMEOUT_S, transport=transport, trust_env=False, follow_redirects=False
            ) as http:
                got = await http.post(
                    url, json=body, headers={**headers, "content-type": "application/json"}
                )
        except httpx.HTTPError as exc:
            raise OTelError(
                f"the collector at {url} is not reachable ({type(exc).__name__})"
            ) from exc
        if got.status_code >= 300:
            # The status only: what a collector answers is not shown back to whoever
            # named it, or any address it could reach would be readable through here.
            raise OTelError(f"the collector answered {got.status_code}")
