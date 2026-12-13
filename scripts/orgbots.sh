#!/usr/bin/env bash
# Orgbots with one command: the single container (Dockerfile), and the image every
# person's computer runs (docker/computer), which Orgbots starts through the Docker
# socket when one of their bots needs it.
#
#   scripts/orgbots.sh up      build what changed, then start Orgbots
#   scripts/orgbots.sh down    stop Orgbots and every computer; data, sign-ins and files kept
#   scripts/orgbots.sh logs    follow Orgbots' output
#
# The Docker socket is mounted in, and its group given to Orgbots' user: holding it is
# holding Docker, so nothing else in that container runs a bot's page or command. On a
# Linux host, run scripts/computer-firewall.sh as well. Settings come from .env.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=orgbots
PORT="${ORGBOTS_PORT:-3000}"
SOCKET=/var/run/docker.sock

up() {
  scripts/computer.sh build
  docker build -t orgbots .
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  local env_file=()
  if [[ -f .env ]]; then env_file=(--env-file .env); fi
  # The socket's group as the container sees it (Docker Desktop's differs from the host's).
  local group
  group="$(docker run --rm -v "$SOCKET:$SOCKET" --entrypoint stat orgbots -c %g "$SOCKET")"
  docker run -d --name "$NAME" --restart unless-stopped \
    -p "$PORT:3000" -v orgbots-data:/data \
    -v "$SOCKET:$SOCKET" --group-add "$group" \
    ${env_file[@]+"${env_file[@]}"} \
    -e RUNTIME_COMPUTER_DOCKER_SOCKET="$SOCKET" \
    orgbots >/dev/null

  printf 'waiting for Orgbots'
  for _ in $(seq 1 90); do
    if curl -fsS -o /dev/null "http://localhost:$PORT/"; then
      printf '\nOrgbots is running on http://localhost:%s\n' "$PORT"
      return 0
    fi
    printf '.'
    sleep 2
  done
  printf '\nOrgbots did not come up; see: docker logs %s\n' "$NAME" >&2
  return 1
}

case "${1:-up}" in
  up) up ;;
  down) docker rm -f "$NAME" >/dev/null 2>&1 || true; scripts/computer.sh stop ;;
  logs) docker logs -f "$NAME" ;;
  *)
    echo "usage: $0 up | down | logs" >&2
    exit 2
    ;;
esac
