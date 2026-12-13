#!/usr/bin/env bash
# The bots' volumes file system: one owner filling their disk fills nothing of anyone
# else's, nor the server's. Run as root on the host (scripts/ci/install-runner.sh installs
# it as /usr/local/sbin/orgbots-volumes, with its units).
#
#   orgbots-volumes setup        make and mount the file system (idempotent)
#   orgbots-volumes serve        the helper: read one volume name on stdin, make its
#                                folder under its owner's quota, answer "ok" (the
#                                runtime asks through orgbots-quota.socket)
#   orgbots-volumes make NAME    the same, from the command line
#   orgbots-volumes reconcile    every folder under its owner's quota, at today's size
#                                (orgbots-quota.timer; after a quota change)
#   orgbots-volumes migrate      move Docker's own computer volumes onto it, logins kept
#   orgbots-volumes report       each owner's use against their quota
#   orgbots-volumes remove-unit  stop and remove the mount unit (data is kept)
#
# Layout:
#   ORGBOTS_VOLUMES_IMAGE  /opt/orgbots/volumes.img, a sparse file of ORGBOTS_VOLUMES_SIZE
#                          (100G): it takes only what is written, up to that size
#   ORGBOTS_VOLUMES_DEVICE a real partition instead (formatted only if it has no file
#                          system; an existing XFS one is used as it is)
#   ORGBOTS_VOLUMES_ROOT   /var/lib/orgbots-volumes, XFS mounted with prjquota by the
#                          unit var-lib-orgbots\x2dvolumes.mount (systemd names a mount
#                          unit after its path; it cannot be called orgbots-volumes.mount)
#
# Each volume is a folder <root>/<volume name>, owned by the computer's user (1000).
# Both of an owner's volumes (profiles and workspaces) are one XFS project, limited to
# RUNTIME_COMPUTER_DISK_QUOTA_GB (10; 0 = no limit): writing past it fails with "Disk
# quota exceeded" for that owner only. Projects are recorded in /etc/orgbots/projects and
# /etc/orgbots/projid — never the host's /etc/projects, which is not ours.
set -euo pipefail

ROOT=${ORGBOTS_VOLUMES_ROOT:-/var/lib/orgbots-volumes}
IMAGE=${ORGBOTS_VOLUMES_IMAGE:-/opt/orgbots/volumes.img}
SIZE=${ORGBOTS_VOLUMES_SIZE:-100G}
DEVICE=${ORGBOTS_VOLUMES_DEVICE:-}
QUOTA_GB=${RUNTIME_COMPUTER_DISK_QUOTA_GB:-10}
PROJECTS=${ORGBOTS_PROJECTS_FILE:-/etc/orgbots/projects}
PROJID=${ORGBOTS_PROJID_FILE:-/etc/orgbots/projid}
LOCK=/run/orgbots-volumes.lock
FIRST_ID=21300
USER_ID=1000
NAME_RE='^([a-z0-9][a-z0-9-]{0,30})-(profiles|workspaces)-([mto]-[0-9a-f]{32})$'
# A shell's own volume, which shells had before they shared the workspaces volume: no
# longer used, so `migrate` removes it rather than moving it.
OLD_SHELL_RE='^([a-z0-9][a-z0-9-]{0,30})-shell-([mto]-[0-9a-f]{32})$'

say() { echo "orgbots-volumes: $*" >&2; }
die() { say "$*"; exit 1; }

unit_name() { systemd-escape -p --suffix=mount "$ROOT"; }

mounted() { findmnt -n -t xfs -M "$ROOT" >/dev/null 2>&1; }

need_mounted() {
  mounted || die "$ROOT is not mounted (orgbots-volumes setup; systemctl status '$(unit_name)')"
  grep -qE '(^|,)(prjquota|pquota)(,|$)' <<<"$(findmnt -n -M "$ROOT" -o OPTIONS)" \
    || die "$ROOT is mounted without prjquota"
}

# Chrome's lock files are sockets and links, which carry no project: said, not a fault.
xq() {
  xfs_quota -x -D "$PROJECTS" -P "$PROJID" -c "$1" "$ROOT" 2> >(grep -v 'skipping special file' >&2)
}

# --- setup ---------------------------------------------------------------------------
cmd_setup() {
  [[ $EUID -eq 0 ]] || die "run as root"
  command -v mkfs.xfs >/dev/null || die "mkfs.xfs is missing (apt-get install xfsprogs)"
  local what options unit
  install -d -m 0750 "$(dirname "$PROJECTS")"
  touch "$PROJECTS" "$PROJID"
  chmod 0644 "$PROJECTS" "$PROJID"
  if [[ -n $DEVICE ]]; then
    [[ -b $DEVICE ]] || die "ORGBOTS_VOLUMES_DEVICE=$DEVICE is not a block device"
    if [[ -z "$(blkid -o value -s TYPE "$DEVICE" 2>/dev/null)" ]]; then
      say "formatting $DEVICE as XFS"
      mkfs.xfs -q -L orgbotsvols "$DEVICE"
    fi
    [[ "$(blkid -o value -s TYPE "$DEVICE")" == xfs ]] || die "$DEVICE holds a file system that is not XFS; not touching it"
    what=$DEVICE options=prjquota,nodev,nosuid
  else
    install -d -m 0750 "$(dirname "$IMAGE")"
    if [[ ! -f $IMAGE ]]; then
      say "making $IMAGE (sparse, $SIZE)"
      truncate -s "$SIZE" "$IMAGE"
      chmod 0600 "$IMAGE"
    fi
    # Formatted once: a file with a file system on it already is never formatted again.
    if [[ -z "$(blkid -o value -s TYPE "$IMAGE" 2>/dev/null)" ]]; then
      mkfs.xfs -q -L orgbotsvols "$IMAGE"
    elif (( $(numfmt --from=iec "$SIZE") > $(stat -c %s "$IMAGE") )); then
      say "growing $IMAGE to $SIZE"
      truncate -s "$SIZE" "$IMAGE"
      GROW=1
    fi
    what=$IMAGE options=loop,prjquota,nodev,nosuid
  fi
  install -d -m 0755 "$ROOT"
  unit=$(unit_name)
  cat >"/etc/systemd/system/$unit" <<UNIT
# Written by orgbots scripts/orgbots-volumes.sh: the bots' volumes, with project quotas.
# Ordered before Docker, never required by it: if this fails to mount, Docker (and
# the other app) start as always, and a computer's volume folder is simply not there.
[Unit]
Description=Orgbots computers' volumes (XFS, project quotas)
Before=docker.service

[Mount]
What=$what
Where=$ROOT
Type=xfs
Options=$options

[Install]
WantedBy=local-fs.target
UNIT
  systemctl daemon-reload
  systemctl enable "$unit" >/dev/null 2>&1
  if ! mounted; then
    systemctl start "$unit"
  fi
  if [[ ${GROW:-0} == 1 ]]; then
    losetup -c "$(findmnt -n -M "$ROOT" -o SOURCE)" 2>/dev/null || true
    xfs_growfs "$ROOT" >/dev/null
  fi
  need_mounted
  chmod 0755 "$ROOT"
  say "$ROOT: $(df -h --output=size,used,avail "$ROOT" | tail -1 | xargs) (size used avail), each owner limited to ${QUOTA_GB} GB"
}

# --- one volume's folder ---------------------------------------------------------------
project_id() {  # NAME -> the project's id, made if new (called with the lock held)
  local name=$1 id
  id=$(awk -F: -v n="$name" '$1 == n {print $2}' "$PROJID")
  if [[ -z $id ]]; then
    id=$(awk -F: -v f="$FIRST_ID" 'BEGIN {m = f - 1} $2 > m {m = $2} END {print m + 1}' "$PROJID")
    echo "$name:$id" >>"$PROJID"
  fi
  echo "$id"
}

limit_project() {  # PROJECT
  local gb=$QUOTA_GB
  [[ $gb =~ ^[0-9]+$ ]] || die "RUNTIME_COMPUTER_DISK_QUOTA_GB=$gb is not a whole number"
  xq "limit -p bhard=${gb}g bsoft=0 ihard=$(( gb == 0 ? 0 : 2000000 )) $1" >/dev/null
}

make_one() {  # NAME
  local name=$1 prefix owner project id dir
  [[ $name =~ $NAME_RE ]] || die "not a computer volume's name: ${name:0:80}"
  prefix=${BASH_REMATCH[1]} owner=${BASH_REMATCH[3]}
  need_mounted
  project="$prefix-$owner"
  dir="$ROOT/$name"
  exec 9>"$LOCK"
  flock -w 30 9 || die "another helper holds $LOCK"
  id=$(project_id "$project")
  grep -qxF "$id:$dir" "$PROJECTS" || echo "$id:$dir" >>"$PROJECTS"
  if [[ ! -d $dir ]]; then
    install -d -o "$USER_ID" -g "$USER_ID" -m 0755 "$dir"
  fi
  [[ -L $dir ]] && die "$dir is a link"
  xq "project -s $project" >/dev/null
  limit_project "$project"
  flock -u 9
}

cmd_make() { make_one "${1:?usage: orgbots-volumes make NAME}"; echo ok; }

# The socket's handler (Accept=yes: one connection, stdin/stdout are the socket).
cmd_serve() {
  local name
  IFS= read -r -t 10 name || { echo "error: no name"; exit 0; }
  name=${name%$'\r'}
  if out=$(make_one "$name" 2>&1); then
    echo ok
    logger -t orgbots-volumes "made $name" 2>/dev/null || true
  else
    echo "error: ${out//$'\n'/ }"
    logger -t orgbots-volumes "refused ${name:0:80}: $out" 2>/dev/null || true
  fi
}

cmd_reconcile() {
  need_mounted
  local dir name
  for dir in "$ROOT"/*/; do
    [[ -d $dir ]] || continue
    name=$(basename "$dir")
    [[ $name =~ $NAME_RE ]] || continue
    make_one "$name"
  done
  say "every volume under its owner's ${QUOTA_GB} GB quota"
}

cmd_report() {
  need_mounted
  xq "report -p -b -h" | sed '/^$/d'
}

# --- moving Docker's own volumes in ------------------------------------------------------
cmd_migrate() {
  [[ $EUID -eq 0 ]] || die "run as root"
  need_mounted
  local name device source dest owner prefix failed=0 moved=0 args
  while read -r name; do
    if [[ -n $name && $name =~ $OLD_SHELL_RE ]]; then
      prefix=$(docker volume inspect -f '{{index .Labels "orgbots.computer.prefix"}}' "$name")
      owner=$(docker volume inspect -f '{{index .Labels "orgbots.computer.owner"}}' "$name")
      # Only a shell from before mounts it; the runtime makes a new one when next used.
      docker ps -aq --filter "label=orgbots.computer.owner=$owner" \
        --filter "label=orgbots.computer.prefix=$prefix" --filter "label=orgbots.computer.role=shell" \
        | xargs -r docker rm -f >/dev/null
      if docker volume rm "$name" >/dev/null; then
        say "removed $name (a shell volume from before; no longer used)"
      else
        say "FAILED to remove $name, a shell volume no longer used"
        failed=1
      fi
      continue
    fi
    [[ -n $name && $name =~ $NAME_RE ]] || continue
    device=$(docker volume inspect -f '{{index .Options "device"}}' "$name" 2>/dev/null || true)
    dest="$ROOT/$name"
    [[ $device == "$dest" ]] && continue
    source=$(docker volume inspect -f '{{.Mountpoint}}' "$name")
    prefix=$(docker volume inspect -f '{{index .Labels "orgbots.computer.prefix"}}' "$name")
    owner=$(docker volume inspect -f '{{index .Labels "orgbots.computer.owner"}}' "$name")
    say "moving $name ($(du -sh "$source" 2>/dev/null | cut -f1))"
    # Its containers go first (the runtime makes them again when next used): nothing may
    # write the volume while it is copied, and Docker removes no volume a container uses.
    docker ps -aq --filter "label=orgbots.computer.owner=$owner" --filter "label=orgbots.computer.prefix=$prefix" \
      | xargs -r docker rm -f >/dev/null
    make_one "$name"
    if ! cp -a "$source/." "$dest/"; then
      say "FAILED to copy $name (over its quota?); it stays where it was"
      failed=1
      continue
    fi
    if ! diff -r --no-dereference "$source" "$dest" >/dev/null 2>&1; then
      say "FAILED: the copy of $name differs; it stays where it was"
      failed=1
      continue
    fi
    args=()
    while IFS='=' read -r k v; do
      [[ -n $k ]] && args+=(--label "$k=$v")
    done < <(docker volume inspect -f '{{range $k, $v := .Labels}}{{$k}}={{$v}}{{"\n"}}{{end}}' "$name")
    docker volume rm "$name" >/dev/null
    docker volume create --driver local --opt type=none --opt o=bind --opt "device=$dest" \
      "${args[@]}" "$name" >/dev/null
    moved=$((moved + 1))
  done < <(docker volume ls -q --filter label=orgbots.computer.role=volume)
  say "moved $moved volume(s) onto $ROOT"
  return "$failed"
}

cmd_remove_unit() {
  local unit
  unit=$(unit_name)
  systemctl disable --now "$unit" 2>/dev/null || true
  rm -f "/etc/systemd/system/$unit"
  systemctl daemon-reload
  say "unmounted $ROOT and removed $unit; $IMAGE and its data are kept"
}

case "${1:-}" in
  setup) cmd_setup ;;
  serve) cmd_serve ;;
  make) shift; cmd_make "$@" ;;
  reconcile) cmd_reconcile ;;
  migrate) cmd_migrate ;;
  report) cmd_report ;;
  remove-unit) cmd_remove_unit ;;
  *) sed -n '2,15p' "$0"; exit 2 ;;
esac
