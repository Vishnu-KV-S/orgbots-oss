#!/usr/bin/env bash
# Keep the server's disks from filling up because of the bots' computers.
#
#   orgbots-disk-guard run     (orgbots-disk-guard.timer, every minute, as root) if the
#                              root file system, Docker's or the volumes' has less than
#                              ORGBOTS_MIN_FREE_PERCENT (15) free, stop every container
#                              labelled orgbots.computer.role (the bots' computers and
#                              shells; never Orgbots itself, never the other app) and log it
#   orgbots-disk-guard check   exit 1 if any is below the threshold (deploy.sh refuses
#                              to release then); any user may run it
#
# Stopped computers keep their volumes; a bot that needs one starts it again, and the
# guard stops it again within a minute while the disk stays short. Per-owner quotas
# (orgbots-volumes) keep any one owner from getting there; this is the backstop for
# everything else — logs, images, a quota set too large for the disk.
set -euo pipefail

MIN=${ORGBOTS_MIN_FREE_PERCENT:-15}
# Above 100: every disk counts as short (the isolation test's way to see the guard act).
VOLUMES=${ORGBOTS_VOLUMES_ROOT:-/var/lib/orgbots-volumes}
TAG=orgbots-disk-guard
# Only computers of one prefix (scripts/ci/test-isolation.sh: its own, never anyone's).
FILTER=(--filter label=orgbots.computer.role)
[[ -n ${ORGBOTS_GUARD_ONLY_PREFIX:-} ]] && FILTER+=(--filter "label=orgbots.computer.prefix=$ORGBOTS_GUARD_ONLY_PREFIX")

[[ $MIN =~ ^[0-9]+$ ]] || { echo "$TAG: ORGBOTS_MIN_FREE_PERCENT=$MIN is not a whole number" >&2; exit 2; }

# Each file system worth watching, once: /, Docker's data root, the volumes' (if mounted).
paths() {
  local docker_root
  echo /
  docker_root=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)
  [[ -n $docker_root && -d $docker_root ]] && echo "$docker_root"
  if findmnt -n -M "$VOLUMES" >/dev/null 2>&1; then echo "$VOLUMES"; fi
}

# "path free% avail" for each file system below the threshold.
short() {
  local path size avail pct seen=""
  while read -r path; do
    read -r size avail < <(df -B1 --output=size,avail "$path" 2>/dev/null | tail -1)
    [[ -n ${size:-} && $size -gt 0 ]] || continue
    # The same file system under two paths is checked once.
    case " $seen " in *" $(stat -c %d "$path") "*) continue ;; esac
    seen="$seen $(stat -c %d "$path")"
    pct=$(( avail * 100 / size ))
    if (( pct < MIN )); then
      echo "$path ${pct}% $(numfmt --to=iec "$avail")"
    fi
  done < <(paths)
}

log() {
  echo "$TAG: $*"
  logger -t "$TAG" -- "$*" 2>/dev/null || true
}

cmd_check() {
  local low
  low=$(short)
  if [[ -n $low ]]; then
    while read -r path pct avail; do
      echo "$TAG: $path has $pct free ($avail), under ORGBOTS_MIN_FREE_PERCENT=$MIN%" >&2
    done <<<"$low"
    return 1
  fi
  echo "$TAG: every disk has at least $MIN% free"
}

cmd_run() {
  local low ids
  low=$(short)
  [[ -z $low ]] && return 0
  ids=$(docker ps -q "${FILTER[@]}")
  while read -r path pct avail; do
    log "$path has $pct free ($avail), under $MIN%"
  done <<<"$low"
  if [[ -z $ids ]]; then
    log "no bot computer is running; nothing to stop"
    return 0
  fi
  log "stopping $(wc -w <<<"$ids") bot computer and shell container(s): $(docker ps "${FILTER[@]}" --format '{{.Names}}' | paste -sd' ')"
  # shellcheck disable=SC2086  # container ids
  docker stop -t 10 $ids >/dev/null
}

case "${1:-}" in
  run) cmd_run ;;
  check) cmd_check ;;
  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
