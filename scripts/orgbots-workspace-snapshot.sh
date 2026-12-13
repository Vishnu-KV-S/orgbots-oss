#!/usr/bin/env bash
# Daily snapshots of every owner's workspace, so a bot (or a page that talked it into
# something) deleting files is not the end of them. Run as root on the host
# (scripts/ci/install-runner.sh installs it as /usr/local/sbin/orgbots-workspace-snapshot,
# with orgbots-workspace-snapshot.timer).
#
#   orgbots-workspace-snapshot run [VOLUME...]          every owner's workspace (or
#                                                       only these volumes), now
#   orgbots-workspace-snapshot list [OWNER]             the snapshots kept
#   orgbots-workspace-snapshot restore OWNER SNAPSHOT PATH
#        put PATH (a file or folder, as in the workspace volume: e.g.
#        workspace/report.csv) back from SNAPSHOT (a file name from `list`), never over
#        something that is there now
#
# Each snapshot is a zstd tar of the volume `<prefix>-workspaces-<owner>` (every profile's
# workspace of that owner), read through a read-only bind mount of it, at
# ORGBOTS_SNAPSHOT_DIR/<owner>/<prefix>-<UTC time>.tar.zst (/opt/orgbots/backups/workspaces,
# root only, 0600). The newest ORGBOTS_SNAPSHOT_KEEP (7) of each are kept. They are on the
# root disk, outside the volumes file system, so they count against no owner's quota.
#
# A restore runs tar as the computer's user (uid 1000), not root: a link in a snapshot
# can lead it nowhere that user could not write anyway.
set -euo pipefail

DIR=${ORGBOTS_SNAPSHOT_DIR:-/opt/orgbots/backups/workspaces}
KEEP=${ORGBOTS_SNAPSHOT_KEEP:-7}
USER_ID=1000
TAG=orgbots-workspace-snapshot
NAME_RE='^([a-z0-9][a-z0-9-]{0,30})-workspaces-([mto]-[0-9a-f]{32})$'

say() { echo "$TAG: $*" >&2; }
die() { say "$*"; exit 1; }
[[ $EUID -eq 0 ]] || die "run as root"

# Where a volume's files are on the host: its bind device (orgbots-volumes), else
# Docker's own folder for it.
volume_path() {
  local device
  device=$(docker volume inspect -f '{{index .Options "device"}}' "$1" 2>/dev/null || true)
  if [[ -n $device ]]; then echo "$device"; else docker volume inspect -f '{{.Mountpoint}}' "$1"; fi
}

snapshot_one() {  # VOLUME
  local name=$1 prefix owner src out stamp mnt
  [[ $name =~ $NAME_RE ]] || return 0
  prefix=${BASH_REMATCH[1]} owner=${BASH_REMATCH[2]}
  src=$(volume_path "$name")
  [[ -d $src ]] || { say "skipping $name: $src is not there"; return 0; }
  install -d -m 0700 "$DIR" "$DIR/$owner"
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  out="$DIR/$owner/$prefix-$stamp.tar.zst"
  mnt=$(mktemp -d /run/orgbots-snapshot.XXXXXX)
  # Read-only, in a mount namespace of its own: the snapshot cannot change a byte of the
  # workspace, and the mount goes away with the process whatever happens.
  (umask 077 && unshare -m --propagation private sh -c '
      mount --bind "$1" "$2" && mount -o remount,bind,ro "$2" \
        && tar --zstd -C "$2" --one-file-system --numeric-owner -cf "$3.part" .
    ' sh "$src" "$mnt" "$out") || { rm -f "$out.part"; rmdir "$mnt"; say "FAILED: $name"; return 1; }
  rmdir "$mnt"
  chmod 0600 "$out.part"
  mv "$out.part" "$out"
  # shellcheck disable=SC2012  # our own names: <prefix>-<UTC stamp>.tar.zst
  ls -1t "$DIR/$owner/$prefix"-*.tar.zst 2>/dev/null | tail -n +"$((KEEP + 1))" | xargs -r rm -f
  say "$name -> $out ($(du -h "$out" | cut -f1))"
}

cmd_run() {
  local failed=0 name
  while read -r name; do
    [[ -n $name ]] || continue
    snapshot_one "$name" || failed=1
  done < <(if (( $# )); then printf '%s\n' "$@"; else
             docker volume ls -q --filter label=orgbots.computer.role=volume; fi)
  return "$failed"
}

cmd_list() {
  local owner=${1:-}
  if [[ -n $owner ]]; then
    ls -lh "$DIR/$owner" 2>/dev/null || die "no snapshots for $owner"
  else
    find "$DIR" -name '*.tar.zst' -printf '%TY-%Tm-%Td %TH:%TM  %8s  %p\n' 2>/dev/null | sort
  fi
}

cmd_restore() {
  local owner=${1:?usage: restore OWNER SNAPSHOT PATH} snap=${2:?snapshot file} path=${3:?path} prefix vol dest mnt
  [[ $owner =~ ^[mto]-[0-9a-f]{32}$ ]] || die "$owner is not an owner key (m-/t-/o- and 32 hex digits)"
  [[ $snap == */* ]] && snap=$(basename "$snap")
  [[ -f $DIR/$owner/$snap ]] || die "no snapshot $DIR/$owner/$snap (see: list $owner)"
  [[ $path != /* && $path != *..* ]] || die "PATH is inside the volume, e.g. workspace/report.csv"
  prefix=${snap%-*}
  vol="$prefix-workspaces-$owner"
  dest=$(volume_path "$vol")
  [[ -d $dest ]] || die "the volume $vol is not there"
  # As the computer's user, never over what is there now. The volume is bind-mounted
  # where that user can reach it first: Docker's own volumes sit under
  # /var/lib/docker/volumes, which only root may enter.
  mnt=$(mktemp -d /run/orgbots-restore.XXXXXX)
  chmod 0755 "$mnt"
  unshare -m --propagation private sh -c '
      mount --bind "$1" "$2" && exec setpriv --reuid="$3" --regid="$3" --clear-groups \
        --no-new-privs tar --zstd -C "$2" --skip-old-files --no-same-owner -xf - "./$4"
    ' sh "$dest" "$mnt" "$USER_ID" "$path" <"$DIR/$owner/$snap" \
    || { rmdir "$mnt"; die "FAILED to restore $path from $snap"; }
  rmdir "$mnt"
  say "restored $path from $snap into $vol"
}

case "${1:-}" in
  run) shift; cmd_run "$@" ;;
  list) shift; cmd_list "$@" ;;
  restore) shift; cmd_restore "$@" ;;
  *) sed -n '2,13p' "$0"; exit 2 ;;
esac
