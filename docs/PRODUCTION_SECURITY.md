# Deploying Orgbots where other people can reach it

The runtime defends itself (sign-in, organization scoping, an egress guard, a sandbox),
but some of what keeps a deployment safe is configuration only the operator can set.
This is that list.

## Required

| Setting | Why |
|---|---|
| `RUNTIME_AUTH_MODE=members` | Without it, whoever reaches the UI owns the organization. The single container defaults to it and refuses to start otherwise; the API refuses `none` when `RUNTIME_UI_URL` is not this machine. |
| `RUNTIME_UI_URL=https://…` | The session and sign-in cookies are `Secure` only when this is https, and OAuth/SSO redirect URIs are built from it. |
| TLS in front of port 3000 | A reverse proxy (Caddy, nginx, a load balancer) terminating https. Nothing else should be published. |
| `RUNTIME_CREDENTIAL_KEYS` from a secret manager | Generated into `/data/secrets` when unset, which puts the key on the same volume (and in the same backups) as the ciphertext it protects. |
| `RUNTIME_COMPUTER_TOKEN` | The computer refuses to start without one. `docker/start.sh` and `scripts/computer.sh` generate it; set it yourself anywhere else. |
| `RUNTIME_SPEC_EDITABLE=false` | Unless owners are meant to edit `config/` from the UI. Spec files are runtime-global and owner-only either way. |

## With docker-compose

- Set `POSTGRES_PASSWORD`, `REDIS_PASSWORD` and `MINIO_ROOT_PASSWORD`. Their ports are
  bound to 127.0.0.1, but the defaults are development values.
- Block the `shell` and `computer` containers from private ranges and the cloud metadata
  service at the host firewall (`DOCKER-USER` chain): `10.0.0.0/8`, `172.16.0.0/12`,
  `192.168.0.0/16`, `169.254.0.0/16`, `100.64.0.0/10`. The browser and the runtime's own
  clients refuse these already; a sandboxed command with network access is only held by
  the firewall.
- On AWS, require IMDSv2 with a hop limit of 1.
- Put `/data/workspaces` on a volume with a size limit; bots can fill it.

## Sign-in

- `RUNTIME_OAUTH_JOIN`: exact addresses, or `@domain` rules (honoured for Google Workspace
  accounts of that domain only, never for GitHub).
- Single sign-on and SCIM are set up by an owner. An SSO configuration saved before this
  release signs in members but no owner or admin until an owner saves it again.
- `RUNTIME_OIDC_ALLOW_LOCAL_HTTP` and `RUNTIME_EGRESS_ALLOW_PRIVATE` are for development
  only; leave them unset.

## Known limits

- The browser's private-address check resolves names separately from Chrome, so a DNS
  rebinding race is possible at request time; Chrome's `URLBlocklist` and the computer
  API's Host check are the backstops.
- Xvnc inside the computer container has no password; only processes in that container
  can reach it, and its WebSocket bridge requires the computer token.
- No per-IP rate limiting is built in: put it in the reverse proxy, at least for
  `/rt/v1/auth/*`, and on `/v1/hooks/*` where `RUNTIME_PUBLIC_URL` exposes it.
