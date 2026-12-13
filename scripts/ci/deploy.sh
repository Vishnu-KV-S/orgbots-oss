#!/usr/bin/env bash
# Build and deploy Orgbots on the server it runs on.
#
# Run on the server (originally by a self-hosted runner workflow, not included here) (scripts/ci/install-runner.sh),
# and usable by hand from any checkout on the server, by a user in the docker and
# orgbots-deploy groups:
#
#   scripts/ci/deploy.sh all           # preflight + build + smoke + backup + release
#   scripts/ci/deploy.sh preflight     # refuse unless Kata, the firewall, the volumes,
#                                      # free disk and the env hold
#   scripts/ci/deploy.sh build         # build both images, tagged with the commit
#   scripts/ci/deploy.sh smoke         # boot the new image on a throwaway volume
#   scripts/ci/deploy.sh backup        # pg_dump of the running Orgbots database
#   scripts/ci/deploy.sh release       # (re)start the container from orgbots:latest
#   scripts/ci/deploy.sh rollback TAG  # point :latest at an earlier build, release
#   scripts/ci/deploy.sh tags          # builds kept for rollback
#
# `release` (and so `rollback`) runs the preflight first: no release while the bots'
# computers would run outside their microVMs or without their firewall. A rollback runs
# it before it changes anything, and only warns about free disk and the firewall: those
# do not change with the image, and a bad release is what may have caused them.
#
# The same layout as the other app's scripts/ci/deploy.sh, on the same host: images are built
# here and never pushed, one container (Dockerfile) holds Orgbots' own PostgreSQL, Redis,
# API, worker and UI, its data is the orgbots-data volume, and the bots' computers are
# containers the runtime starts through the Docker socket from the computer image.
#
# The other app already publishes 127.0.0.1:3000, so Orgbots is published on loopback only, on
# ORGBOTS_HOST_PORT (3100). Put your tunnel or reverse proxy in front of that.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
APP_DIR=${APP_DIR:-/opt/orgbots}
CONFIG_DIR=${CONFIG_DIR:-/etc/orgbots}
ENV_FILE=${ENV_FILE:-$CONFIG_DIR/env}
KEEP_BUILDS=${KEEP_BUILDS:-3}
KEEP_BACKUPS=${KEEP_BACKUPS:-7}
HOST_PORT=${ORGBOTS_HOST_PORT:-3100}
CONTAINER=${ORGBOTS_CONTAINER:-orgbots}
VOLUME=${ORGBOTS_VOLUME:-orgbots-data}
SOCKET=${DOCKER_SOCKET:-/var/run/docker.sock}

IMAGE=orgbots
# The runtime starts every computer from this name (settings.computer_image).
COMPUTER_IMAGE=agent-org-runtime/computer

# Voice calls (docker/voice/Dockerfile), when ORGBOTS_VOICE_ENABLED=true in the env file:
# the GPU service on a network of its own with Orgbots, nothing published on the host.
VOICE_IMAGE=orgbots-voice
VOICE_CONTAINER=orgbots-voice
VOICE_NETWORK=orgbots-voice
VOICE_VOLUME=orgbots-voice-models

# What the preflight's throwaway container runs (small, and kept after the first pull).
PROBE_IMAGE=${ORGBOTS_PROBE_IMAGE:-alpine:3.20}

# What the root firewall unit last found (scripts/computer-firewall.sh, write_status):
# this user cannot read iptables, so the preflight goes by it.
FIREWALL_STATUS=${ORGBOTS_FIREWALL_STATUS:-/run/orgbots-firewall/status}
FIREWALL_UNIT=orgbots-computer-firewall

export DOCKER_BUILDKIT=1

# Never bare `mktemp -d`: the runner service has PrivateTmp=true, so its /tmp is not the
# Docker daemon's /tmp (same reason as the other app's deploy.sh).
make_tmpdir() {
  mktemp -d -p "${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
}

build_tag() {
  git -C "$REPO_ROOT" rev-parse --short=12 HEAD
}

log() { printf '==> %s\n' "$*"; }

cmd_build() {
  local tag ort
  tag=$(build_tag)
  cd "$REPO_ROOT"
  log "Building the computer image ($tag)"
  # Context is the repo root; BuildKit uses docker/computer/Dockerfile.dockerignore.
  docker build -f docker/computer/Dockerfile \
    -t "$COMPUTER_IMAGE:$tag" -t "$COMPUTER_IMAGE:latest" .
  log "Building the Orgbots image ($tag)"
  docker build -t "$IMAGE:$tag" -t "$IMAGE:latest" .
  if voice_enabled; then
    ort=$(unquote "$(env_value ORGBOTS_VOICE_ORT_GPU)")
    log "Building the voice image ($tag)"
    docker build -f docker/voice/Dockerfile ${ort:+--build-arg "ORT_GPU=$ort"} \
      -t "$VOICE_IMAGE:$tag" -t "$VOICE_IMAGE:latest" .
  fi
}

voice_enabled() {
  [[ "$(unquote "$(env_value ORGBOTS_VOICE_ENABLED)")" == true ]]
}

# The value of KEY in the env file (the last line that sets it), or empty.
env_value() {
  [[ -r $ENV_FILE ]] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | tail -1
}

# A value as systemd's EnvironmentFile= reads it: without the quotes around it.
unquote() {
  local v=$1
  if [[ $v =~ ^\"(.*)\"$ || $v =~ ^\'(.*)\'$ ]]; then v=${BASH_REMATCH[1]}; fi
  printf '%s' "$v"
}

# Why the computers' firewall cannot be taken to be in place, or nothing when it can:
# its status file must be there and readable, say "ok", be no older than the unit's or
# its hourly refresh's last run, and be for the range and blocked hosts in the env file.
firewall_problem() {
  local status result written since unit want_range want_blocked want_dns state
  if [[ ! -e $FIREWALL_STATUS ]]; then
    echo "$FIREWALL_STATUS is missing: the firewall unit has not run since boot, or is older than this check. Run: sudo systemctl reload-or-restart $FIREWALL_UNIT (or re-run scripts/ci/install-runner.sh --no-register)."
    return
  fi
  if ! status=$(cat "$FIREWALL_STATUS" 2>/dev/null); then
    echo "cannot read $FIREWALL_STATUS: is $(id -un) in the orgbots-deploy group (and logged in again since)?"
    return
  fi
  result=$(sed -n 's/^result=//p' <<<"$status" | head -1)
  written=$(sed -n 's/^time=//p' <<<"$status" | head -1)
  if [[ $result != ok ]]; then
    echo "the firewall unit says '${result:-nothing}': $(sed '1,/^---$/d' <<<"$status" | tr '\n' ' ')See: journalctl -u $FIREWALL_UNIT"
    return
  fi
  if [[ ! $written =~ ^[0-9]+$ ]]; then
    echo "$FIREWALL_STATUS says when it was written in no way this can read"
    return
  fi
  state=$(systemctl is-active "$FIREWALL_UNIT.service" 2>/dev/null || true)
  if [[ $state != active ]]; then
    echo "$FIREWALL_UNIT is ${state:-unknown}, not active. See: journalctl -u $FIREWALL_UNIT"
    return
  fi
  for unit in "$FIREWALL_UNIT.service" "$FIREWALL_UNIT-refresh.service"; do
    since=$(systemctl show "$unit" -p ExecMainStartTimestamp --timestamp=unix --value 2>/dev/null || true)
    since=${since#@}
    if [[ $since =~ ^[0-9]+$ ]] && (( written < since )); then
      echo "$FIREWALL_STATUS is older than $unit's last run, which did not write one. See: journalctl -u $unit"
      return
    fi
  done
  want_range=$(unquote "$(env_value RUNTIME_COMPUTER_SUBNETS)")
  want_range=${want_range:-10.213.0.0/16}
  want_blocked=$(unquote "$(env_value ORGBOTS_BLOCKED_HOSTS)")
  want_dns=$(unquote "$(env_value ORGBOTS_COMPUTER_DNS)")
  want_dns=${want_dns:-1.1.1.1,8.8.8.8}
  if [[ "$(sed -n 's/^range=//p' <<<"$status" | head -1)" != "$want_range" \
    || "$(sed -n 's/^blocked=//p' <<<"$status" | head -1)" != "$want_blocked" \
    || "$(sed -n 's/^dns=//p' <<<"$status" | head -1)" != "$want_dns" ]]; then
    echo "the firewall in place is for other RUNTIME_COMPUTER_SUBNETS, ORGBOTS_BLOCKED_HOSTS or ORGBOTS_COMPUTER_DNS than $ENV_FILE's. Run: sudo systemctl reload $FIREWALL_UNIT"
    return
  fi
}

# Under Kata the VM's default route arrives a moment after the container starts (Docker
# sets the network up as it starts, and Kata plugs it in after): a lookup made at once
# finds "Network unreachable". So wait for the route, up to 30s, then look the name up.
# shellcheck disable=SC2016  # expanded by the container's shell, not this one
KATA_DNS_PROBE='i=0; until ip -4 route | grep -q "^default"; do i=$((i + 1)); if [ "$i" -ge 30 ]; then echo "no default route after 30s:"; ip -4 route; exit 1; fi; sleep 1; done; nslookup example.com'

# Why a computer under `runtime` could not look a name up, or nothing when it can: the
# env file must name the resolv.conf the runtime mounts (RUNTIME_COMPUTER_RESOLV_CONF),
# it must be there, and a throwaway container under the runtime, on a network of its own
# from the computers' range (so behind their firewall, as a computer is) with that file
# mounted, must resolve a name. On a network of its own Docker's resolver (127.0.0.11)
# answers nothing inside a Kata VM: without the file every lookup fails.
kata_dns_problem() {
  local runtime=$1 resolv range subnet net=orgbots-preflight-dns said
  resolv=$(unquote "$(env_value RUNTIME_COMPUTER_RESOLV_CONF)")
  if [[ -z $resolv ]]; then
    echo "$ENV_FILE does not set RUNTIME_COMPUTER_RESOLV_CONF: under $runtime the computers could resolve no name. Re-run: sudo bash scripts/ci/install-runner.sh --no-register"
    return
  fi
  if [[ ! -r $resolv ]]; then
    echo "$resolv (RUNTIME_COMPUTER_RESOLV_CONF) is missing or unreadable: under $runtime the computers could resolve no name. Re-run: sudo bash scripts/ci/install-runner.sh --no-register"
    return
  fi
  range=$(unquote "$(env_value RUNTIME_COMPUTER_SUBNETS)")
  # The range's last /28 but one (the firewall's own `check` uses the last).
  if ! subnet=$(python3 -c 'import ipaddress, sys; print(list(ipaddress.ip_network(sys.argv[1]).subnets(new_prefix=28))[-2])' "${range:-10.213.0.0/16}"); then
    echo "cannot take a test subnet from RUNTIME_COMPUTER_SUBNETS (${range:-10.213.0.0/16})"
    return
  fi
  docker network rm "$net" >/dev/null 2>&1 || true
  if ! said=$(docker network create --label orgbots.preflight=dns --subnet "$subnet" "$net" 2>&1); then
    echo "could not make the test network $net ($subnet): $said"
    return
  fi
  if ! said=$(timeout 90 docker run --rm --runtime "$runtime" --network "$net" \
    -v "$resolv:/etc/resolv.conf:ro" "$PROBE_IMAGE" sh -c "$KATA_DNS_PROBE" 2>&1) \
    || ! grep -qE '^Address: [0-9a-f.:]+$' <<<"$(sed -n '/^Name:/,$p' <<<"$said")"; then
    echo "a container under $runtime on a network of its own, with $resolv mounted, could not resolve example.com: $(tr '\n' ' ' <<<"$said")(nameservers: $(sed -n 's/^nameserver //p' "$resolv" | paste -sd' ' -))"
  fi
  docker network rm "$net" >/dev/null 2>&1 || true
}

# Refuse to release unless the bots' computers will run as they must:
#   - the env file names the Kata runtime (RUNTIME_COMPUTER_DOCKER_RUNTIME), and a
#     container under it boots, with a kernel that is not the host's;
#   - under Kata, the computers' resolv.conf (RUNTIME_COMPUTER_RESOLV_CONF, written by
#     install-runner.sh) is there, and a name resolves through it from a throwaway Kata
#     container on a network of its own, as a computer looks one up;
#   - the computers' firewall (scripts/computer-firewall.sh) has every rule in place,
#     ORGBOTS_BLOCKED_HOSTS included.
# ORGBOTS_REQUIRE_KATA=false in the env file allows runc: the rollback, or a test machine
# without KVM. The firewall is required either way, except by `preflight rollback`.
cmd_preflight() {
  local mode=${1:-} runtime require host guest dns_problem failed=0
  # A check a rollback may go past: an error otherwise.
  soft_fail() {
    if [[ $mode == rollback ]]; then
      echo "::warning title=Orgbots rollback::preflight: $1 (rolling back anyway)"
    else
      echo "ERROR: preflight: $1" >&2
      failed=1
    fi
  }
  [[ -r $ENV_FILE ]] || { echo "ERROR: preflight: $ENV_FILE is missing or unreadable" >&2; exit 1; }
  runtime=$(env_value RUNTIME_COMPUTER_DOCKER_RUNTIME)
  require=$(env_value ORGBOTS_REQUIRE_KATA)
  docker image inspect "$PROBE_IMAGE" >/dev/null 2>&1 || docker pull -q "$PROBE_IMAGE" >/dev/null

  if [[ $require != false && $runtime != *kata* ]]; then
    echo "ERROR: preflight: $ENV_FILE does not set RUNTIME_COMPUTER_DOCKER_RUNTIME to Kata (it is '${runtime}'). Set it to io.containerd.kata.v2, or ORGBOTS_REQUIRE_KATA=false to release on runc." >&2
    failed=1
  fi
  if [[ -n $runtime ]]; then
    host=$(uname -r)
    if guest=$(timeout 60 docker run --rm --network none --runtime "$runtime" "$PROBE_IMAGE" uname -r 2>&1) \
      && [[ -n $guest && $guest != "$host" ]]; then
      log "Preflight: $runtime works (guest kernel $guest, host $host)"
    else
      echo "ERROR: preflight: a container under $runtime did not run in a VM of its own: ${guest:-no output} (host kernel $host). See scripts/ci/install-kata.sh." >&2
      failed=1
    fi
    dns_problem=$(kata_dns_problem "$runtime")
    if [[ -z $dns_problem ]]; then
      log "Preflight: names resolve under $runtime on a network of its own"
    else
      echo "ERROR: preflight: $dns_problem" >&2
      failed=1
    fi
  else
    echo "::warning title=Orgbots computers::RUNTIME_COMPUTER_DOCKER_RUNTIME is empty: bot computers run on runc, on this host's kernel (ORGBOTS_REQUIRE_KATA=false)."
  fi

  # The rules live in the host's iptables, which this (unprivileged) user cannot read:
  # the root firewall unit verifies them every time it installs them, and says so.
  local problem
  problem=$(firewall_problem)
  if [[ -z $problem ]]; then
    log "Preflight: the computers' firewall is in place ($FIREWALL_STATUS)"
  else
    soft_fail "the computers' firewall: $problem"
  fi

  # Disk: below ORGBOTS_MIN_FREE_PERCENT the disk guard is stopping computers already,
  # and a new image would take more.
  if ORGBOTS_MIN_FREE_PERCENT=$(env_value ORGBOTS_MIN_FREE_PERCENT) \
    ORGBOTS_VOLUMES_ROOT=$(env_value RUNTIME_COMPUTER_VOLUMES_ROOT) \
    bash "$REPO_ROOT/scripts/orgbots-disk-guard.sh" check; then
    log "Preflight: enough free disk"
  else
    soft_fail "a disk is below ORGBOTS_MIN_FREE_PERCENT free; free some space first (docker system df, docker image prune)."
  fi

  # The volumes file system, when the env file puts computers' volumes on it.
  local root unmigrated
  root=$(env_value RUNTIME_COMPUTER_VOLUMES_ROOT)
  if [[ -n $root ]]; then
    if grep -qE '(^|,)(prjquota|pquota)(,|$)' <<<"$(findmnt -n -t xfs -M "$root" -o OPTIONS 2>/dev/null)"; then
      log "Preflight: $root is mounted with project quotas"
    else
      echo "ERROR: preflight: $root is not an XFS mount with prjquota. Run: sudo orgbots-volumes setup (or re-run install-runner.sh)." >&2
      failed=1
    fi
    if [[ -S /run/orgbots-quota/quota.sock ]]; then
      log "Preflight: the volumes helper is listening"
    else
      echo "ERROR: preflight: /run/orgbots-quota/quota.sock is missing. Run: sudo systemctl enable --now orgbots-quota.socket" >&2
      failed=1
    fi
    # Only profiles and workspaces go on it (orgbots-volumes' NAME_RE). A shell volume
    # from before is not used any more: `orgbots-volumes migrate` removes it.
    unmigrated=$(docker volume ls -q --filter label=orgbots.computer.role=volume | while read -r v; do
      [[ $v =~ -(profiles|workspaces)-[mto]-[0-9a-f]{32}$ ]] || continue
      [[ "$(docker volume inspect -f '{{index .Options "device"}}' "$v")" == "$root/$v" ]] || echo "$v"
    done)
    if [[ -n $unmigrated ]]; then
      echo "ERROR: preflight: $(wc -l <<<"$unmigrated") computer volume(s) are not on $root yet, so not under a quota. Run: sudo orgbots-volumes migrate" >&2
      failed=1
    fi
  fi
  (( failed == 0 )) || exit 1
}

# HTTP status of a URL, or 000 when nothing answers.
http_status() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$1" || true
}

# Boot the image just built on a throwaway volume, with no Docker socket and no secrets,
# and check the UI and the API answer through it. Nothing live is touched.
cmd_smoke() {
  local name="orgbots-smoke-$$" port ok=0 code
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --name "$name" -p 127.0.0.1::3000 "$IMAGE:latest" >/dev/null
  # Subshell + EXIT trap so the container and its volume go even when a check fails.
  (
    trap 'docker logs --tail 80 "$name" 2>&1 | sed "s/^/[smoke] /" >&2 || true
          docker rm -f -v "$name" >/dev/null 2>&1 || true' ERR
    trap 'docker rm -f -v "$name" >/dev/null 2>&1 || true' EXIT
    port=$(docker port "$name" 3000/tcp | head -1 | sed 's/.*://')
    for i in $(seq 1 90); do
      # Signed-in mode is the default, so the API answering 401 means it is up.
      code=$(http_status "http://127.0.0.1:$port/rt/v1/bots")
      if [[ $code == 200 || $code == 401 ]]; then ok=1; log "Smoke: API up after $((i * 2))s"; break; fi
      if [[ "$(docker inspect -f '{{.State.Running}}' "$name")" != true ]]; then break; fi
      sleep 2
    done
    (( ok )) || { echo "ERROR: the new image did not come up" >&2; false; }
    code=$(http_status "http://127.0.0.1:$port/")
    [[ $code =~ ^(200|30[0-9])$ ]] || { echo "ERROR: the UI answered $code" >&2; false; }
    log "Smoke: UI answers ($code)"
    docker stop --time 30 "$name" >/dev/null
  )
}

# A dump of the live database before the new image's migrations run on it.
cmd_backup() {
  if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" != true ]]; then
    log "No running $CONTAINER container; nothing to back up"
    return 0
  fi
  local dir="$APP_DIR/backups" file
  mkdir -p "$dir"
  file="$dir/orgbots-$(date -u +%Y%m%dT%H%M%SZ).dump"
  log "Backing up the database to $file"
  (umask 077 && docker exec "$CONTAINER" sh -c \
    'PGPASSWORD="$(cat /data/secrets/postgres-password)" exec pg_dump -h 127.0.0.1 -p "${ORGBOTS_PG_PORT:-5432}" -U runtime -Fc runtime' \
    >"$file.part")
  mv "$file.part" "$file"
  # Keep the newest KEEP_BACKUPS.
  # shellcheck disable=SC2012  # our own names: orgbots-<UTC stamp>.dump
  ls -1t "$dir"/orgbots-*.dump 2>/dev/null | tail -n +"$((KEEP_BACKUPS + 1))" | xargs -r rm -f
}

# Start the container from an image (default orgbots:latest).
run_container() {
  local image=${1:-$IMAGE:latest} group env_args=() helper_args=()
  [[ -S $SOCKET ]] || { echo "ERROR: no Docker socket at $SOCKET" >&2; exit 1; }
  group=$(stat -c %g "$SOCKET")
  if [[ -r $ENV_FILE ]]; then
    env_args=(--env-file "$ENV_FILE")
  else
    echo "::warning title=Orgbots env::$ENV_FILE is missing or unreadable; starting with defaults (no AI key, http://localhost UI URL). See docs/DEPLOY.md."
  fi
  # The volumes helper's folder (not the socket itself, which is re-made when its unit
  # restarts): how the runtime gets each owner's volume folder made under a quota.
  if [[ -n "$(env_value RUNTIME_COMPUTER_VOLUMES_ROOT)" && -d /run/orgbots-quota ]]; then
    helper_args=(-v /run/orgbots-quota:/run/orgbots-quota)
  fi
  local voice_args=()
  if voice_enabled; then
    docker network inspect "$VOICE_NETWORK" >/dev/null 2>&1 || docker network create "$VOICE_NETWORK" >/dev/null
    [[ -n "$(env_value RUNTIME_VOICE_URL)" ]] || voice_args=(-e "RUNTIME_VOICE_URL=http://$VOICE_CONTAINER:3200")
  fi
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker run -d --name "$CONTAINER" --restart unless-stopped \
    ${voice_args[@]+"${voice_args[@]}"} \
    -p "127.0.0.1:$HOST_PORT:3000" \
    -v "$VOLUME:/data" \
    -v "$SOCKET:$SOCKET" --group-add "$group" \
    ${helper_args[@]+"${helper_args[@]}"} \
    --log-driver json-file --log-opt max-size=20m --log-opt max-file=5 \
    ${env_args[@]+"${env_args[@]}"} \
    -e RUNTIME_COMPUTER_DOCKER_SOCKET="$SOCKET" \
    --label "orgbots.deploy.commit=$(build_tag 2>/dev/null || echo unknown)" \
    "$image" >/dev/null
  # The voice service reaches Orgbots by name on their network, and Orgbots reaches it.
  if voice_enabled; then
    docker network connect "$VOICE_NETWORK" "$CONTAINER" >/dev/null 2>&1 || true
  fi
}

# (Re)start the voice service from orgbots-voice:latest. It gets only its own settings
# (ORGBOTS_VOICE_* from the env file) and the secret it shares with Orgbots, not the
# rest of the env file. A voice service that won't start never fails the release:
# calls fall back to the phone's own speech.
run_voice() {
  local secret env_args=() gpu_args=(--gpus all) line
  voice_enabled || { docker rm -f "$VOICE_CONTAINER" >/dev/null 2>&1 || true; return 0; }
  docker image inspect "$VOICE_IMAGE:latest" >/dev/null 2>&1 || {
    echo "::warning title=Orgbots voice::No $VOICE_IMAGE image yet; run the build."
    return 0
  }
  secret=$(unquote "$(env_value RUNTIME_VOICE_SECRET)")
  if [[ -z $secret ]]; then
    echo "::warning title=Orgbots voice::RUNTIME_VOICE_SECRET is not set in $ENV_FILE; the voice service is not started. See docs/VOICE.md."
    return 0
  fi
  while IFS= read -r line; do
    env_args+=(-e "$line")
  done < <(grep -E '^ORGBOTS_VOICE_[A-Z_]+=' "$ENV_FILE" | grep -vE '^ORGBOTS_VOICE_(ENABLED|ORT_GPU|SECRET|API_URL)=' | while IFS= read -r l; do
    printf '%s=%s\n' "${l%%=*}" "$(unquote "${l#*=}")"; done)
  docker network inspect "$VOICE_NETWORK" >/dev/null 2>&1 || docker network create "$VOICE_NETWORK" >/dev/null
  docker rm -f "$VOICE_CONTAINER" >/dev/null 2>&1 || true
  for attempt in gpu cpu; do
    [[ $attempt == cpu ]] && gpu_args=()
    if docker run -d --name "$VOICE_CONTAINER" --restart unless-stopped \
      ${gpu_args[@]+"${gpu_args[@]}"} \
      --network "$VOICE_NETWORK" \
      -v "$VOICE_VOLUME:/models" \
      --log-driver json-file --log-opt max-size=20m --log-opt max-file=3 \
      ${env_args[@]+"${env_args[@]}"} \
      -e "ORGBOTS_VOICE_SECRET=$secret" \
      -e "ORGBOTS_VOICE_API_URL=http://$CONTAINER:3000/rt/v1" \
      --label "orgbots.deploy.commit=$(build_tag 2>/dev/null || echo unknown)" \
      "$VOICE_IMAGE:latest" >/dev/null 2>&1; then
      [[ $attempt == cpu ]] && echo "::warning title=Orgbots voice::Started without the GPU (is the NVIDIA container toolkit installed?). Calls work, slower."
      log "Voice service started ($attempt); it loads its models in the background"
      return 0
    fi
    docker rm -f "$VOICE_CONTAINER" >/dev/null 2>&1 || true
  done
  echo "::warning title=Orgbots voice::The voice service did not start: $(docker logs --tail 20 "$VOICE_CONTAINER" 2>&1 | tail -5)"
}

wait_healthy() {
  local code
  for i in $(seq 1 90); do
    code=$(http_status "http://127.0.0.1:$HOST_PORT/rt/v1/bots")
    if [[ $code == 200 || $code == 401 ]]; then
      log "Orgbots is answering on 127.0.0.1:$HOST_PORT (after $((i * 2))s)"
      return 0
    fi
    [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" == true ]] || break
    sleep 2
  done
  return 1
}

cmd_release() {
  local previous
  # A rollback has run its own preflight already, before it retagged anything.
  [[ ${1:-} == --checked ]] || cmd_preflight
  # The image the live container runs now, to go back to if the new one fails.
  previous=$(docker inspect -f '{{.Image}}' "$CONTAINER" 2>/dev/null || true)

  log "Releasing $IMAGE:latest ($(docker image inspect "$IMAGE:latest" --format '{{.Created}}'))"
  run_container "$IMAGE:latest"
  if wait_healthy; then
    run_voice
    cleanup_images
    return 0
  fi

  echo "::error title=Orgbots release::The new container did not come up. Last log lines:"
  docker logs --tail 120 "$CONTAINER" 2>&1 || true
  if [[ -n $previous && $previous != "$(docker image inspect -f '{{.Id}}' "$IMAGE:latest")" ]]; then
    echo "==> Starting the previous image again ($previous)"
    # If the new build's migrations already ran, the old code may refuse the newer
    # schema; the dump taken by `backup` is in $APP_DIR/backups.
    run_container "$previous"
    wait_healthy || echo "::error title=Orgbots rollback::The previous image did not come up either; restore from $APP_DIR/backups"
  fi
  exit 1
}

# Keep the newest KEEP_BUILDS commit-tagged builds of each image for rollback. An image a
# running computer still uses is kept by Docker (rm fails, and that is fine).
cleanup_images() {
  local image
  for image in "$IMAGE" "$COMPUTER_IMAGE" "$VOICE_IMAGE"; do
    docker image ls "$image" --format '{{.CreatedAt}}\t{{.Tag}}' \
      | grep -v -P '\t(latest|<none>)$' \
      | sort -r \
      | tail -n +"$((KEEP_BUILDS + 1))" \
      | cut -f2 \
      | while read -r tag; do docker image rm "$image:$tag" >/dev/null 2>&1 || true; done
  done
  docker image prune -f >/dev/null
}

cmd_tags() {
  docker image ls "$IMAGE" --format '{{.Tag}}\t{{.CreatedAt}}' | grep -v -P '^(latest|<none>)\t'
}

cmd_rollback() {
  local tag=${1:?usage: deploy.sh rollback TAG (see: deploy.sh tags)}
  docker image inspect "$IMAGE:$tag" >/dev/null
  cmd_preflight rollback
  docker tag "$IMAGE:$tag" "$IMAGE:latest"
  if docker image inspect "$COMPUTER_IMAGE:$tag" >/dev/null 2>&1; then
    docker tag "$COMPUTER_IMAGE:$tag" "$COMPUTER_IMAGE:latest"
  fi
  cmd_backup
  cmd_release --checked
}

case "${1:-}" in
  build) cmd_build ;;
  smoke) cmd_smoke ;;
  backup) cmd_backup ;;
  release) cmd_release ;;
  preflight) cmd_preflight ;;
  all) cmd_preflight; cmd_build; cmd_smoke; cmd_backup; cmd_release ;;
  rollback) shift; cmd_rollback "$@" ;;
  tags) cmd_tags ;;
  *) sed -n '2,15p' "$0"; exit 2 ;;
esac
