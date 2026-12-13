#!/usr/bin/env bash
# The bots' computers (docker/computer): one for each organization, which the runtime
# starts from this image when one of its bots needs it, on a network of its own and
# with no port, and stops when idle (runtime.gateway.computers).
#
#   scripts/computer.sh build      build the image (and make RUNTIME_COMPUTER_TOKEN in .env)
#   scripts/computer.sh rebuild    newest Ubuntu packages and Chrome; each computer moves
#                                  to it the next time it starts
#   scripts/computer.sh list       every computer and shell, and whose
#   scripts/computer.sh logs OWNER follow one computer (m-<member>, t-<team>, o-<org>)
#   scripts/computer.sh stop       stop them all; their logins and files are kept
#
# On a Linux host, run scripts/computer-firewall.sh too: it keeps the computers' range
# from reaching private addresses and the host.
set -euo pipefail
cd "$(dirname "$0")/.."

# The runtime's secret, from which each computer's token is derived.
# Made once, on first build, and kept.
ensure_token() {
  if [[ -n "${RUNTIME_COMPUTER_TOKEN:-}" ]] || grep -q '^RUNTIME_COMPUTER_TOKEN=.' .env 2>/dev/null; then
    return
  fi
  printf '\n# The bots computers: each organization'\''s token is derived from this (scripts/computer.sh).\nRUNTIME_COMPUTER_TOKEN=%s\n' \
    "$(openssl rand -hex 32)" >>.env
  echo "computer: made RUNTIME_COMPUTER_TOKEN in .env; restart the runtime so it uses it" >&2
}
mine=(--filter "label=orgbots.computer.role")

case "${1:-build}" in
  build) ensure_token && docker compose build computer ;;
  rebuild) ensure_token && docker compose build --pull computer ;;
  list) docker ps -a "${mine[@]}" --format 'table {{.Names}}\t{{.Status}}\t{{.Label "orgbots.computer.owner"}}' ;;
  logs)
    owner="${2:?usage: $0 logs OWNER (m-<member>, t-<team> or o-<organization>)}"
    docker logs -f "$(docker ps -aq --filter "label=orgbots.computer.owner=$owner" --filter "label=orgbots.computer.role=computer")"
    ;;
  stop)
    ids="$(docker ps -q "${mine[@]}")"
    if [[ -n "$ids" ]]; then
      # shellcheck disable=SC2086
      docker stop $ids
    fi
    ;;
  *)
    echo "usage: $0 build | rebuild | list | logs OWNER | stop" >&2
    exit 2
    ;;
esac
