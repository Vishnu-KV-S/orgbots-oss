#!/usr/bin/env bash
# Orgbots in one container: PostgreSQL, Redis, the API, the worker and the web UI,
# started in order and stopped together. The bots' computers run beside it, one for each
# organization, started by the runtime through the Docker socket mounted in
# (scripts/orgbots.sh; runtime.gateway.computers).
#
# The first boot creates the database cluster and a credential key under
# $ORGBOTS_DATA; every boot runs the migrations. Each process's output is prefixed
# with its name. If any process exits, the rest are stopped and the script exits
# non-zero, so a restart policy brings the whole set back rather than half of it.
#
# Every path and port can be overridden through the environment, so the same script
# also runs outside a container.
set -euo pipefail

DATA="${ORGBOTS_DATA:-/data}"
APP="${ORGBOTS_APP:-/app}"
PY="${ORGBOTS_PYTHON:-$APP/.venv/bin/python}"
UI_DIR="${ORGBOTS_UI_DIR:-$APP/ui}"
PGBIN="${ORGBOTS_PGBIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)}"
PG_PORT="${ORGBOTS_PG_PORT:-5432}"
REDIS_PORT="${ORGBOTS_REDIS_PORT:-6379}"
API_PORT="${ORGBOTS_API_PORT:-8000}"
UI_PORT="${ORGBOTS_PORT:-3000}"
UI_HOST="${ORGBOTS_HOST:-0.0.0.0}"

log() { printf '%-8s | %s\n' orgbots "$*"; }

mkdir -p "$DATA/postgres" "$DATA/redis" "$DATA/artifacts" "$DATA/secrets"
chmod 700 "$DATA/postgres" "$DATA/secrets"

# --- the processes ------------------------------------------------------------------
declare -A NAME_OF=()
APP_PIDS=()
PG_PID=""
REDIS_PID=""

# Start a process in the background with its output prefixed by its name.
start() {
  local name=$1
  shift
  "$@" > >(sed -u "s/^/$(printf '%-8s' "$name") | /") 2>&1 &
  NAME_OF[$!]=$name
  LAST_PID=$!
}

stop() {
  local signal=$1
  shift
  local pid
  for pid in "$@"; do kill "-$signal" "$pid" 2>/dev/null || true; done
  for pid in "$@"; do
    for _ in $(seq 1 100); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    kill -KILL "$pid" 2>/dev/null || true
  done
}

# The app processes first, then Redis, then PostgreSQL with a fast shutdown, so
# nothing is still writing when the database goes.
stop_all() {
  trap - TERM INT
  log "stopping"
  # Reverse start order: the UI first.
  local reversed=()
  local i
  for ((i = ${#APP_PIDS[@]} - 1; i >= 0; i--)); do reversed+=("${APP_PIDS[i]}"); done
  if ((${#reversed[@]})); then stop TERM "${reversed[@]}"; fi
  if [[ -n "$REDIS_PID" ]]; then stop TERM "$REDIS_PID"; fi
  if [[ -n "$PG_PID" ]]; then stop INT "$PG_PID"; fi
  log "stopped"
}
trap 'stop_all; exit 0' TERM INT

wait_for() {
  local what=$1
  shift
  for _ in $(seq 1 120); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  log "$what did not come up"
  stop_all
  exit 1
}

# A secret made once and kept under $DATA/secrets (mode 600), printed to stdout.
secret_file() {
  local file="$DATA/secrets/$1"
  if [[ ! -s "$file" ]]; then
    (umask 077 && "$PY" -c "import secrets; print(secrets.token_urlsafe(32))" >"$file")
  fi
  cat "$file"
}

# --- PostgreSQL ---------------------------------------------------------------------
# Password authentication even on loopback: with trust, any process in the container —
# the bots' browser among them — would be the database's superuser.
PG_PASSWORD="$(secret_file postgres-password)"
export PGPASSWORD="$PG_PASSWORD"
if [[ ! -s "$DATA/postgres/PG_VERSION" ]]; then
  log "first boot: creating the database cluster"
  "$PGBIN/initdb" -D "$DATA/postgres" -U runtime --auth=scram-sha-256 -E UTF8 \
    --pwfile=<(printf '%s\n' "$PG_PASSWORD") >/dev/null
fi
# TCP on loopback only; no Unix socket, whose path has a 107-byte limit a deep data
# directory can exceed, and which nothing here uses.
start postgres "$PGBIN/postgres" -D "$DATA/postgres" -p "$PG_PORT" -k "" \
  -c listen_addresses=127.0.0.1 -c max_connections=200
PG_PID=$LAST_PID
wait_for postgres "$PGBIN/pg_isready" -h 127.0.0.1 -p "$PG_PORT" -U runtime -d postgres
# A cluster made before passwords (trust) gets one now, and from then on asks for it.
# The password goes in on psql's input (printf is the shell's own, so no process is
# started with it), not on its command line, where `ps` would show it. Quoted for
# psql's \set: a backslash doubled, a quote written twice.
QUOTE="'"
PG_PASSWORD_QUOTED="${PG_PASSWORD//\\/\\\\}"
PG_PASSWORD_QUOTED="${PG_PASSWORD_QUOTED//$QUOTE/$QUOTE$QUOTE}"
{
  printf '\\set pw %s\n' "'$PG_PASSWORD_QUOTED'"
  printf "ALTER ROLE runtime WITH PASSWORD :'pw';\n"
} | "$PGBIN/psql" -q -h 127.0.0.1 -p "$PG_PORT" -U runtime -d postgres -v ON_ERROR_STOP=1 \
  >/dev/null
unset PG_PASSWORD_QUOTED QUOTE
HBA='local all all scram-sha-256
host  all all 127.0.0.1/32 scram-sha-256
host  all all ::1/128 scram-sha-256'
if [[ "$(cat "$DATA/postgres/pg_hba.conf")" != "$HBA" ]]; then
  # Once per data directory: a reload while started with command-line settings logs that
  # postgresql.conf "contains errors" (the command line wins, as it should).
  printf '%s\n' "$HBA" >"$DATA/postgres/pg_hba.conf"
  "$PGBIN/pg_ctl" reload -D "$DATA/postgres" -s
fi
if [[ -z "$("$PGBIN/psql" -h 127.0.0.1 -p "$PG_PORT" -U runtime -d postgres -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'runtime'")" ]]; then
  "$PGBIN/createdb" -h 127.0.0.1 -p "$PG_PORT" -U runtime runtime
fi

# --- Redis --------------------------------------------------------------------------
REDIS_PASSWORD="$(secret_file redis-password)"
# The password in a config file only this user reads, not on the command line where
# `ps` would show it.
(umask 077 && printf 'requirepass %s\n' "$REDIS_PASSWORD" >"$DATA/secrets/redis.conf")
start redis redis-server "$DATA/secrets/redis.conf" --bind 127.0.0.1 --port "$REDIS_PORT" \
  --dir "$DATA/redis" --appendonly yes --save ""
REDIS_PID=$LAST_PID
wait_for redis env REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli -p "$REDIS_PORT" ping

# --- who may use it -----------------------------------------------------------------
# Without sign-in, whoever reaches port $UI_PORT owns the organization: its bots, their
# saved logins, the desktop. So the container does not start that way unless told to.
export RUNTIME_AUTH_MODE="${RUNTIME_AUTH_MODE:-members}"
if [[ "$RUNTIME_AUTH_MODE" != "members" ]]; then
  if [[ "${ORGBOTS_INSECURE_NO_SIGNIN:-}" != "1" ]]; then
    log "RUNTIME_AUTH_MODE=$RUNTIME_AUTH_MODE: anyone who reaches this would own it."
    log "Use RUNTIME_AUTH_MODE=members (the default), or set ORGBOTS_INSECURE_NO_SIGNIN=1"
    log "for a container only you can reach."
    stop_all
    exit 1
  fi
  export RUNTIME_ALLOW_UNAUTHENTICATED=true
  log "WARNING: no sign-in (ORGBOTS_INSECURE_NO_SIGNIN=1); keep port $UI_PORT private"
fi

# --- the bots' computers --------------------------------------------------------------
# Each organization's computer is a container of its own, which the runtime starts
# through the Docker socket. No browser runs in here, beside the database and the keys.
export RUNTIME_COMPUTER_DOCKER_SOCKET="${RUNTIME_COMPUTER_DOCKER_SOCKET:-/var/run/docker.sock}"
if [[ ! -S "$RUNTIME_COMPUTER_DOCKER_SOCKET" || ! -w "$RUNTIME_COMPUTER_DOCKER_SOCKET" ]]; then
  log "no Docker socket at $RUNTIME_COMPUTER_DOCKER_SOCKET that this user may use: the bots"
  log "have no computers. Mount it in and add its group (scripts/orgbots.sh does both)."
fi

# --- configuration for the runtime's processes ---------------------------------------
# The login vault's key: from the environment if given, otherwise made once and kept.
if [[ -z "${RUNTIME_CREDENTIAL_KEYS:-}" ]]; then
  if [[ ! -s "$DATA/secrets/credential-keys" ]]; then
    log "first boot: creating the credential key"
    (umask 077 && "$PY" -c \
      "import base64, os; print('k1:' + base64.b64encode(os.urandom(32)).decode())" \
      >"$DATA/secrets/credential-keys")
  fi
  RUNTIME_CREDENTIAL_KEYS="$(cat "$DATA/secrets/credential-keys")"
fi

export RUNTIME_CREDENTIAL_KEYS

# The runtime's secret for the bots' computers (each organization's computer's token is
# derived from it): from the environment if given, otherwise made once and kept.
if [[ -z "${RUNTIME_COMPUTER_TOKEN:-}" ]]; then
  if [[ ! -s "$DATA/secrets/computer-token" ]]; then
    log "first boot: creating the computers' secret"
    (umask 077 && "$PY" -c "import secrets; print(secrets.token_urlsafe(32))" \
      >"$DATA/secrets/computer-token")
  fi
  RUNTIME_COMPUTER_TOKEN="$(cat "$DATA/secrets/computer-token")"
fi
export RUNTIME_COMPUTER_TOKEN
export RUNTIME_DATABASE_URL="postgresql+psycopg://runtime:$PG_PASSWORD@127.0.0.1:$PG_PORT/runtime"
export RUNTIME_REDIS_URL="redis://:$REDIS_PASSWORD@127.0.0.1:$REDIS_PORT/0"
export RUNTIME_ARTIFACT_BACKEND=fs
export RUNTIME_ARTIFACT_FS_ROOT="$DATA/artifacts"
export RUNTIME_UI_URL="${RUNTIME_UI_URL:-http://localhost:$UI_PORT}"
# Helper bots are delegations, and a bot waiting on its helper holds a worker slot.
export RUNTIME_DELEGATION_ENABLED="${RUNTIME_DELEGATION_ENABLED:-true}"
export RUNTIME_WORKER_SLOTS="${RUNTIME_WORKER_SLOTS:-4}"
export RUNTIME_LOG_JSON="${RUNTIME_LOG_JSON:-false}"

if [[ -z "${RUNTIME_DEEPSEEK_API_KEY:-}" ]]; then
  log "RUNTIME_DEEPSEEK_API_KEY is not set: the app runs, but bots cannot think until it is"
fi

# --- migrations, then the runtime ---------------------------------------------------
log "running migrations"
if ! (cd "$APP" && "$PY" -m alembic upgrade head) 2>&1 |
  sed -u "s/^/$(printf '%-8s' migrate) | /"; then
  log "migrations failed"
  stop_all
  exit 1
fi

cd "$APP"
start api "$PY" -m uvicorn runtime.api.app:app --host 127.0.0.1 --port "$API_PORT" \
  --no-access-log
APP_PIDS+=("$LAST_PID")
start worker "$PY" -m runtime.worker.main
APP_PIDS+=("$LAST_PID")
start ui env PORT="$UI_PORT" HOSTNAME="$UI_HOST" \
  RUNTIME_API_URL="http://127.0.0.1:$API_PORT" node "$UI_DIR/server.js"
APP_PIDS+=("$LAST_PID")

log "Orgbots is starting on http://localhost:$UI_PORT"

# Run until any process exits; then stop the rest and exit with an error.
set +e
wait -n -p EXITED "$PG_PID" "$REDIS_PID" "${APP_PIDS[@]}"
status=$?
set -e
log "${NAME_OF[$EXITED]:-a process} exited with status $status"
stop_all
exit 1
