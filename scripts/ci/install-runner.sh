#!/usr/bin/env bash
# One-time setup of the server for .github/workflows/deploy.yml: a self-hosted GitHub
# Actions runner for this repository, next to the other app's on the same
# host, plus Orgbots' directories, its env file, Kata Containers (each bot computer a
# microVM: scripts/ci/install-kata.sh), the computers' firewall and automatic security
# updates.
#
# A runner registered to one personal repository cannot serve another, so Orgbots gets a
# second runner instance with its own user, directory and systemd unit. The other app's runner
# (gh-runner, /opt/actions-runner, github-runner.service) is not touched.
#
# On the server, from a checkout of this repository:
#   sudo bash scripts/ci/install-runner.sh <registration-token>
#   sudo bash scripts/ci/install-runner.sh --no-register   # everything but the runner
#   sudo bash scripts/ci/install-runner.sh --no-kata ...   # a test machine without KVM:
#                                                         # computers stay on runc
#   sudo bash scripts/ci/install-runner.sh --no-volumes ... # no volumes file system:
#                                                         # Docker's own volumes, no quotas
# Token (valid 1 hour): GitHub -> Vishnu-KV-S/orgbots -> Settings -> Actions -> Runners
# -> New self-hosted runner, the --token value. Running it again is safe: it skips the
# registration when the runner already exists, and needs no token then.
#
# Never restarts or reconfigures Docker: the other app's containers keep running on runc.
set -euo pipefail

TOKEN=""
REGISTER=1
KATA=1
VOLUMES=1
for arg in "$@"; do
  case "$arg" in
    --no-register) REGISTER=0 ;;
    --no-kata) KATA=0 ;;
    --no-volumes) VOLUMES=0 ;;
    -*) echo "unknown option $arg" >&2; exit 2 ;;
    *) TOKEN=$arg ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }

REPO=Vishnu-KV-S/orgbots
LOGIN_USER=${SUDO_USER:-}
RUNNER_USER=gh-runner-orgbots
RUNNER_DIR=/opt/actions-runner-orgbots
RUNNER_HOME=/var/lib/$RUNNER_USER
DEPLOY_GROUP=orgbots-deploy
APP_DIR=/opt/orgbots
CONFIG_DIR=/etc/orgbots
NAME=orgbots-app
UNIT=github-runner-orgbots
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

command -v docker >/dev/null || { echo "Docker is not installed on this host" >&2; exit 1; }

# Ubuntu's needrestart restarts services after apt upgrades a library they use — on this
# host the other app's Redis and Ollama (and it would queue dockerd). Never here: it only lists
# them, for you to restart in a quiet moment. This covers unattended-upgrades too.
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
if [[ -d /etc/needrestart ]]; then
  install -d -m 0755 /etc/needrestart/conf.d
  cat >/etc/needrestart/conf.d/50-orgbots-list-only.conf <<'NR'
# Written by orgbots scripts/ci/install-runner.sh: list services that need a restart
# after an upgrade, never restart them (the other app's Redis, Ollama and dockerd run here).
$nrconf{restart} = 'l';
NR
fi
apt-get install -y acl git jq curl iptables python3 zstd xfsprogs util-linux

# --- who may deploy ----------------------------------------------------------------
getent group "$DEPLOY_GROUP" >/dev/null || groupadd "$DEPLOY_GROUP"
[[ -n $LOGIN_USER && $LOGIN_USER != root ]] && usermod -aG "$DEPLOY_GROUP" "$LOGIN_USER"

install -d -o root -g "$DEPLOY_GROUP" -m 2770 "$APP_DIR" "$APP_DIR/backups"

# Every container running before Orgbots' first install (the other app's), as it was: ID,
# name, runtime, start time. scripts/ci/test-isolation.sh checks each still runs on
# runc, never restarted. Written once.
if [[ ! -f $APP_DIR/containers-before-install.tsv ]]; then
  # The first line names this boot: after a reboot every container restarts, as it should.
  { echo "#boot $(cat /proc/sys/kernel/random/boot_id)"
  docker ps -q --no-trunc | while read -r id; do
    docker inspect -f '{{.Id}}{{"\t"}}{{.Name}}{{"\t"}}{{.HostConfig.Runtime}}{{"\t"}}{{.State.StartedAt}}' "$id"
  done; } >"$APP_DIR/containers-before-install.tsv"
  echo "Recorded $(grep -vc '^#' "$APP_DIR/containers-before-install.tsv") running containers in $APP_DIR/containers-before-install.tsv"
fi
install -d -o root -g "$DEPLOY_GROUP" -m 0750 "$CONFIG_DIR"

# --- the env file (docker --env-file: KEY=value, no quotes, no `export`) --------------
if [[ ! -f $CONFIG_DIR/env ]]; then
  install -o root -g "$DEPLOY_GROUP" -m 0640 /dev/null "$CONFIG_DIR/env"
  cat >"$CONFIG_DIR/env" <<'ENV'
# Orgbots' settings, read by scripts/ci/deploy.sh at every release (docker --env-file).
# Values are literal: no quotes. A line commented out keeps the runtime's default.
# Change it, then re-run the Deploy workflow (or: scripts/ci/deploy.sh release).

# Sign-in is required. Make the first owner once it runs:
#   docker exec -it orgbots sh -c 'RUNTIME_DATABASE_URL="postgresql+psycopg://runtime:$(cat /data/secrets/postgres-password)@127.0.0.1:${ORGBOTS_PG_PORT:-5432}/runtime" exec /app/.venv/bin/python -m runtime.cli members add-owner you@example.com'
RUNTIME_AUTH_MODE=members

# The https address people open (your tunnel / proxy in front of 127.0.0.1:3100).
# https makes the cookies Secure.
#RUNTIME_UI_URL=https://orgbots.example.com

# The AI key the bots think with (or add keys later under /platform -> API keys).
#RUNTIME_DEEPSEEK_API_KEY=

# This host also runs the other app: keep the number of bot computers running at once small.
# Each may use RUNTIME_COMPUTER_MEMORY_MB (3072) + its shell's 1024 MB.
RUNTIME_COMPUTER_MAX_RUNNING=2

# The computers' network range (scripts/computer-firewall.sh reads it too). Must not
# overlap any network on this host or your LAN.
#RUNTIME_COMPUTER_SUBNETS=10.213.0.0/16

# Optional: set it here instead of letting the container make one in its volume.
# Back it up either way: without it every saved login and key is unreadable.
#RUNTIME_CREDENTIAL_KEYS=k1:<base64 of 32 random bytes>
ENV
  echo "Wrote $CONFIG_DIR/env: edit it (RUNTIME_UI_URL, an AI key) before the first deploy."
fi

# Settings added since the file was first written: appended once, never overwritten.
ensure_env() {
  local key=$1 value=$2 comment=$3
  grep -qE "^#?$key=" "$CONFIG_DIR/env" && return 0
  printf '\n# %s\n%s=%s\n' "$comment" "$key" "$value" >>"$CONFIG_DIR/env"
  echo "Added $key to $CONFIG_DIR/env"
}
if (( KATA )); then
  ensure_env RUNTIME_COMPUTER_DOCKER_RUNTIME io.containerd.kata.v2 \
    "Each bot computer and shell is a Kata microVM (its own kernel). Empty: runc (rollback; also set ORGBOTS_REQUIRE_KATA=false)."
else
  ensure_env RUNTIME_COMPUTER_DOCKER_RUNTIME "" \
    "Installed with --no-kata (no KVM here): computers run on runc. Never on the production server."
  ensure_env ORGBOTS_REQUIRE_KATA false \
    "deploy.sh refuses to release without Kata unless this is false."
fi
# --- the shell's AppArmor profile -------------------------------------------------------
# Ubuntu 23.10+ keeps an unconfined process from using a user namespace it makes
# (kernel.apparmor_restrict_unprivileged_userns=1), which stops bubblewrap in the bots'
# shell under runc. This profile is the shell's: unconfined as before, but allowed
# user namespaces — the way Ubuntu's own profiles for Chrome and bwrap do it.
if command -v apparmor_parser >/dev/null && [[ -d /sys/kernel/security/apparmor ]]; then
  cat >/etc/apparmor.d/orgbots-shell <<'AA'
# Written by orgbots scripts/ci/install-runner.sh: the bots' shell container
# (RUNTIME_COMPUTER_SHELL_APPARMOR=orgbots-shell), so bubblewrap may use user namespaces.
abi <abi/4.0>,
include <tunables/global>

profile orgbots-shell flags=(unconfined) {
  userns,
}
AA
  apparmor_parser -r -W /etc/apparmor.d/orgbots-shell
  ensure_env RUNTIME_COMPUTER_SHELL_APPARMOR orgbots-shell \
    "AppArmor profile for the bots' shell: lets bubblewrap use user namespaces on Ubuntu 24.04."
fi
ensure_env RUNTIME_REQUIRE_TWO_STEP_FOR_ADMINS true \
  "Owners and admins must turn on two-step sign-in before they can use anything else."
ensure_env ORGBOTS_BLOCKED_HOSTS "" \
  "Your other servers' public IPs, CIDRs or hostnames (comma separated): no computer may reach them."

# Containment settings (docs/DEPLOY.md -> Containment): written commented out, at their
# defaults, so the file says what each one is. Uncomment to change one.
# A value as systemd's EnvironmentFile= reads it: without the quotes around it.
unquote_env() {
  local v=$1
  if [[ $v =~ ^\"(.*)\"$ || $v =~ ^\'(.*)\'$ ]]; then v=${BASH_REMATCH[1]}; fi
  printf '%s' "$v"
}
ensure_default() {  # KEY DEFAULT COMMENT
  grep -qE "^#?$1=" "$CONFIG_DIR/env" && return 0
  printf '\n# %s\n#%s=%s\n' "$3" "$1" "$2" >>"$CONFIG_DIR/env"
  echo "Added #$1 (default) to $CONFIG_DIR/env"
}
ensure_default RUNTIME_COMPUTER_SANDBOX_NETWORK true \
  "Bots' commands reach the internet (pip, curl). false: no network for commands; the browser keeps it."
ensure_default RUNTIME_COMPUTER_COMMAND_SECCOMP true \
  "Commands run under the image's system-call filter, with no user namespaces. false: without."
ensure_default RUNTIME_COMPUTER_COMMAND_MAX_FILE_MB 2048 \
  "Largest file one command may write (MB). 0: no limit."
ensure_default RUNTIME_COMPUTER_COMMAND_MAX_OPEN_FILES 4096 \
  "Open files per command process. 0: the container's own limit."
ensure_default RUNTIME_COMMAND_TRIPWIRE '["\\brm\\s+-\\w*r\\w*f"]' \
  "Command patterns (JSON list of regexes) that always ask first. Unset: the built-in list; []: off."
ensure_default RUNTIME_COMPUTER_CHROME_JIT off \
  "Chrome's JavaScript JIT on bot computers. off: interpreted (safer, slower); on: as Chrome ships."
ensure_default RUNTIME_COMPUTER_CHROME_LOCKDOWN true \
  "Chrome: Safe Browsing, dangerous downloads blocked, no extensions, sync or browser sign-in. false: none."
ensure_default RUNTIME_COMPUTER_URL_BLOCKLIST "" \
  "Internal hosts and admin URLs no bot browser may open (comma separated, Chrome URLBlocklist syntax)."
ensure_default RUNTIME_COMPUTER_READ_ONLY_ROOT true \
  "Computers and shells run with a read-only root file system (tmpfs for /tmp and home)."
ensure_default RUNTIME_COMPUTER_LOG_MAX_SIZE 10m \
  "Each computer's and shell's Docker log is rotated at this size, RUNTIME_COMPUTER_LOG_MAX_FILES kept."
ensure_default RUNTIME_COMPUTER_LOG_MAX_FILES 3 "How many rotated logs each computer keeps."
ensure_default RUNTIME_COMPUTER_CPU_SHARES 512 \
  "CPU weight of computers under contention (Docker's default 1024): The other app wins. 0: Docker's default."
ensure_default RUNTIME_COMPUTER_IO_WRITE_MBPS 0 \
  "Cap each computer's disk writes (MB/s) on RUNTIME_COMPUTER_IO_DEVICES (e.g. /dev/nvme0n1). 0: none."
ensure_default RUNTIME_COMPUTER_IO_DEVICES "" "Block devices the write cap applies to, comma separated."
ensure_default RUNTIME_COMPUTER_DISK_QUOTA_GB 10 \
  "Each owner's disk (logins + workspace) on the volumes file system, in GB. 0: no limit."
ensure_default ORGBOTS_VOLUMES_SIZE 100G \
  "Size of /opt/orgbots/volumes.img (sparse). Raise and re-run install-runner.sh to grow it."
ensure_default ORGBOTS_VOLUMES_DEVICE "" \
  "A spare partition to use for the volumes instead of the image file (formatted if empty)."
ensure_default ORGBOTS_MIN_FREE_PERCENT 15 \
  "Below this much free disk, orgbots-disk-guard stops every bot computer and deploy.sh refuses to release."
ensure_default ORGBOTS_SNAPSHOT_KEEP 7 "Daily workspace snapshots kept per owner."
ensure_default ORGBOTS_SMTP_PORTS 25,465,587,2525 \
  "Mail ports computers may not connect to (email connectors are not affected). Empty: allowed."
ensure_default ORGBOTS_BLOCKED_PORTS 3333,4444,5555,7777,14444,45700 \
  "Mining-pool ports computers may not connect to. Empty: allowed."
ensure_default ORGBOTS_NEW_CONN_RATE 20/sec "New connections per computer per second, after ORGBOTS_NEW_CONN_BURST."
ensure_default ORGBOTS_NEW_CONN_BURST 100 "Burst of new connections before the rate applies."
ensure_default ORGBOTS_MAX_CONNECTIONS 300 "Open TCP connections per computer."
ensure_default ORGBOTS_UPLOAD_RATE 4mb/s "Upload per computer (mb = MiB), after ORGBOTS_UPLOAD_BURST (16mb)."
ensure_default ORGBOTS_DOWNLOAD_RATE 8mb/s "Download per computer, after ORGBOTS_DOWNLOAD_BURST (32mb)."
ensure_default ORGBOTS_COMPUTER_DNS 1.1.1.1,8.8.8.8 \
  "Public DNS resolvers the bots' computers ask under Kata (/etc/orgbots/resolv.conf). Re-run install-runner.sh after a change."

env_of() { sed -n "s/^$1=//p" "$CONFIG_DIR/env" | tail -1; }

# --- the computers' resolv.conf ----------------------------------------------------------
# On a network of its own, Docker writes `nameserver 127.0.0.11` (its embedded resolver)
# into a container's /etc/resolv.conf, even with --dns. Inside a Kata VM nothing answers
# there, so every name lookup fails. The runtime mounts this file read-only over it
# instead (RUNTIME_COMPUTER_RESOLV_CONF), under Kata only. Public resolvers only: the
# computers' firewall drops private, loopback and link-local addresses.
RESOLV_CONF=$CONFIG_DIR/resolv.conf
dns_servers() {  # "1.1.1.1,8.8.8.8" -> one public IPv4 address a line, or fail
  python3 - "$1" <<'PY'
import ipaddress, sys
out = []
for entry in sys.argv[1].replace(",", " ").split():
    try:
        addr = ipaddress.ip_address(entry)
    except ValueError:
        sys.exit(f"ORGBOTS_COMPUTER_DNS: {entry} is not an IP address")
    if addr.version != 4 or not addr.is_global or addr.is_multicast:
        sys.exit(f"ORGBOTS_COMPUTER_DNS: {entry} is not a public IPv4 address (the computers' firewall drops private, loopback and link-local ones)")
    if str(addr) not in out:
        out.append(str(addr))
if not out:
    sys.exit("ORGBOTS_COMPUTER_DNS names no resolver")
if len(out) > 3:
    sys.exit("ORGBOTS_COMPUTER_DNS: at most 3 resolvers (resolv.conf reads no more)")
print("\n".join(out))
PY
}
dns=$(unquote_env "$(env_of ORGBOTS_COMPUTER_DNS)")
servers=$(dns_servers "${dns:-1.1.1.1,8.8.8.8}") || exit 1
resolv_tmp=$(mktemp "$CONFIG_DIR/.resolv.conf.XXXXXX")
while read -r addr; do echo "nameserver $addr"; done <<<"$servers" >"$resolv_tmp"
echo "options ndots:0 timeout:2 attempts:2" >>"$resolv_tmp"
chown root:root "$resolv_tmp"
chmod 0644 "$resolv_tmp"
if cmp -s "$resolv_tmp" "$RESOLV_CONF"; then
  rm -f "$resolv_tmp"
else
  # Renamed into place: a computer starting now reads the old file or the new, never half.
  mv -f "$resolv_tmp" "$RESOLV_CONF"
  echo "Wrote $RESOLV_CONF ($(paste -sd' ' <<<"$servers"))"
fi
ensure_env RUNTIME_COMPUTER_RESOLV_CONF "$RESOLV_CONF" \
  "Mounted read-only at /etc/resolv.conf in each computer and shell under Kata (ignored on runc)."

# --- the runner ----------------------------------------------------------------------
id "$RUNNER_USER" >/dev/null 2>&1 \
  || useradd --system --create-home --home-dir "$RUNNER_HOME" --shell /usr/sbin/nologin "$RUNNER_USER"
# docker: builds and runs containers (root-equivalent on this host; see docs/DEPLOY.md).
usermod -aG "docker,$DEPLOY_GROUP" "$RUNNER_USER"
install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0750 "$RUNNER_DIR"

if (( REGISTER )) && [[ ! -f $RUNNER_DIR/.runner ]]; then
  [[ -n $TOKEN ]] || { echo "usage: sudo bash $0 <registration-token>  (the runner is not registered yet; or --no-register)" >&2; exit 1; }
  release=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest)
  version=$(jq -r .tag_name <<<"$release" | sed 's/^v//')
  sha=$(jq -r .body <<<"$release" | grep -oP 'BEGIN SHA linux-x64 -->\s*\K[0-9a-f]{64}')
  tarball=$(mktemp -d)/actions-runner-$version.tar.gz
  curl -fsSL -o "$tarball" \
    "https://github.com/actions/runner/releases/download/v$version/actions-runner-linux-x64-$version.tar.gz"
  echo "$sha  $tarball" | sha256sum -c -
  tar -xzf "$tarball" -C "$RUNNER_DIR"
  chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_DIR"
  rm -rf "$(dirname "$tarball")"
  "$RUNNER_DIR/bin/installdependencies.sh"
  (cd "$RUNNER_DIR" && sudo -u "$RUNNER_USER" ./config.sh --unattended --replace \
    --url "https://github.com/$REPO" --token "$TOKEN" \
    --name "$NAME" --labels "$NAME" --work _work)
fi

# Sandboxed like the other app's runner: it may write only its own dir, its home and the app
# dir; /etc/orgbots is readable through the deploy group.
cat >/etc/systemd/system/$UNIT.service <<UNITFILE
[Unit]
Description=GitHub Actions self-hosted runner ($NAME)
After=network-online.target docker.service
Wants=network-online.target

[Service]
User=$RUNNER_USER
Group=$RUNNER_USER
WorkingDirectory=$RUNNER_DIR
Environment=HOME=$RUNNER_HOME
ExecStart=$RUNNER_DIR/run.sh
KillMode=process
KillSignal=SIGTERM
TimeoutStopSec=5min
Restart=always
RestartSec=10

NoNewPrivileges=true
RestrictSUIDSGID=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ReadWritePaths=$RUNNER_DIR $RUNNER_HOME $APP_DIR -/run/docker.sock

[Install]
WantedBy=multi-user.target
UNITFILE

# --- Kata Containers: a microVM for each computer -------------------------------------
if (( KATA )); then
  bash "$SRC/scripts/ci/install-kata.sh"
else
  echo "Skipping Kata (--no-kata): computers run on runc, on this host's kernel."
fi

# --- host helpers: volumes and quotas, the disk guard, workspace snapshots ---------------
install -o root -g root -m 0755 "$SRC/scripts/orgbots-volumes.sh" /usr/local/sbin/orgbots-volumes
install -o root -g root -m 0755 "$SRC/scripts/orgbots-disk-guard.sh" /usr/local/sbin/orgbots-disk-guard
install -o root -g root -m 0755 "$SRC/scripts/orgbots-workspace-snapshot.sh" /usr/local/sbin/orgbots-workspace-snapshot

if (( VOLUMES )); then
  # The volumes file system (XFS with project quotas) and its root helper: the runtime
  # asks it, over a socket only the docker group reaches, to make each new volume's
  # folder under its owner's quota (scripts/orgbots-volumes.sh).
  ORGBOTS_VOLUMES_SIZE=$(env_of ORGBOTS_VOLUMES_SIZE) ORGBOTS_VOLUMES_DEVICE=$(env_of ORGBOTS_VOLUMES_DEVICE) \
    RUNTIME_COMPUTER_DISK_QUOTA_GB=$(env_of RUNTIME_COMPUTER_DISK_QUOTA_GB) \
    /usr/local/sbin/orgbots-volumes setup
  cat >/etc/systemd/system/orgbots-quota.socket <<'UNITFILE'
[Unit]
Description=Orgbots volumes helper (makes each computer volume's folder, under its owner's quota)
RequiresMountsFor=/var/lib/orgbots-volumes

[Socket]
ListenStream=/run/orgbots-quota/quota.sock
SocketMode=0660
SocketGroup=docker
DirectoryMode=0755
Accept=yes
MaxConnections=16

[Install]
WantedBy=sockets.target
UNITFILE
  cat >/etc/systemd/system/orgbots-quota@.service <<'UNITFILE'
[Unit]
Description=Orgbots volumes helper, one request

[Service]
Type=oneshot
EnvironmentFile=-/etc/orgbots/env
ExecStart=/usr/local/sbin/orgbots-volumes serve
StandardInput=socket
StandardOutput=socket
StandardError=journal
TimeoutStartSec=60
NoNewPrivileges=true
PrivateTmp=true
PrivateNetwork=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=/var/lib/orgbots-volumes /etc/orgbots /run
UNITFILE
  cat >/etc/systemd/system/orgbots-quota.service <<'UNITFILE'
[Unit]
Description=Orgbots volumes: every folder under its owner's quota, at today's size
RequiresMountsFor=/var/lib/orgbots-volumes

[Service]
Type=oneshot
EnvironmentFile=-/etc/orgbots/env
ExecStart=/usr/local/sbin/orgbots-volumes reconcile
UNITFILE
  cat >/etc/systemd/system/orgbots-quota.timer <<'UNITFILE'
[Unit]
Description=Re-apply the Orgbots volume quotas every 10 minutes (and at boot)

[Timer]
OnBootSec=2min
OnUnitActiveSec=10min

[Install]
WantedBy=timers.target
UNITFILE
  ensure_env RUNTIME_COMPUTER_VOLUMES_ROOT /var/lib/orgbots-volumes \
    "Each owner's volumes live here, under RUNTIME_COMPUTER_DISK_QUOTA_GB. Empty: Docker's own (no quotas)."
fi

cat >/etc/systemd/system/orgbots-disk-guard.service <<'UNITFILE'
[Unit]
Description=Stop the bots' computers when a disk is nearly full
After=docker.service

[Service]
Type=oneshot
EnvironmentFile=-/etc/orgbots/env
ExecStart=/usr/local/sbin/orgbots-disk-guard run
UNITFILE
cat >/etc/systemd/system/orgbots-disk-guard.timer <<'UNITFILE'
[Unit]
Description=Check the disks for the bots' computers every minute

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=5s

[Install]
WantedBy=timers.target
UNITFILE
install -d -o root -g root -m 0700 "$APP_DIR/backups/workspaces"
cat >/etc/systemd/system/orgbots-workspace-snapshot.service <<'UNITFILE'
[Unit]
Description=Snapshot every bot owner's workspace (read-only tar, 7 kept)
After=docker.service

[Service]
Type=oneshot
EnvironmentFile=-/etc/orgbots/env
ExecStart=/usr/local/sbin/orgbots-workspace-snapshot run
Nice=10
IOSchedulingClass=idle
UNITFILE
cat >/etc/systemd/system/orgbots-workspace-snapshot.timer <<'UNITFILE'
[Unit]
Description=Daily snapshot of the bots' workspaces

[Timer]
OnCalendar=*-*-* 03:30:00
RandomizedDelaySec=20min
Persistent=true

[Install]
WantedBy=timers.target
UNITFILE

# --- the computers' firewall ---------------------------------------------------------
# The bots' computers run commands and browse for the bots. Without these rules they can
# reach this host itself — the other app's Redis, Ollama, Postgres tunnel, anything listening —
# and the LAN. A root-owned copy (not the runner's checkout) runs at every boot.
install -o root -g root -m 0755 "$SRC/scripts/computer-firewall.sh" /usr/local/sbin/orgbots-computer-firewall
cat >/etc/systemd/system/orgbots-computer-firewall.service <<'UNITFILE'
[Unit]
Description=Orgbots computers' firewall
After=docker.service network-online.target
Wants=network-online.target
Requires=docker.service

[Service]
Type=oneshot
EnvironmentFile=-/etc/orgbots/env
ExecStart=/usr/local/sbin/orgbots-computer-firewall install
# Replaces the rules in place, with no moment without them (`install` builds aside).
ExecReload=/usr/local/sbin/orgbots-computer-firewall install
ExecStop=/usr/local/sbin/orgbots-computer-firewall remove
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNITFILE
# ORGBOTS_BLOCKED_HOSTS may name hosts whose addresses change: resolved again hourly.
cat >/etc/systemd/system/orgbots-computer-firewall-refresh.service <<'UNITFILE'
[Unit]
Description=Re-resolve ORGBOTS_BLOCKED_HOSTS in the computers' firewall
After=orgbots-computer-firewall.service
Requisite=orgbots-computer-firewall.service

[Service]
Type=oneshot
ExecStart=/bin/systemctl reload orgbots-computer-firewall.service
UNITFILE
cat >/etc/systemd/system/orgbots-computer-firewall-refresh.timer <<'UNITFILE'
[Unit]
Description=Re-resolve ORGBOTS_BLOCKED_HOSTS hourly

[Timer]
OnBootSec=10min
OnUnitActiveSec=1h

[Install]
WantedBy=timers.target
UNITFILE

# --- security updates ----------------------------------------------------------------
# Ubuntu's security pocket, installed daily without asking. Docker's own packages
# (docker-ce, containerd.io) restart dockerd when they upgrade, which would restart
# the other app's containers too — so they are included only when Docker keeps containers
# running across its own restart (live-restore).
#
# Never upgraded unattended, whoever's policy is in force: the other app's host Redis (its
# upgrade restarts redis-server) and the GPU's driver and CUDA packages (an upgrade
# leaves the loaded kernel module mismatched, so the GPU is gone until a reboot). The
# entries are regexes matched at the start of a package's name.
UU_BLACKLIST=(
  redis-server redis-tools
  nvidia- libnvidia- cuda-
  linux-modules-nvidia- linux-objects-nvidia- linux-signatures-nvidia-
  xserver-xorg-video-nvidia-
)
UU_OURS=/etc/apt/apt.conf.d/52orgbots-unattended-upgrades
UU_MARK="// Written by orgbots scripts/ci/install-runner.sh."
apt-get install -y unattended-upgrades >/dev/null

# Whether `file` is exactly as its package installed it: a dpkg conffile, or a file
# ucf manages (50unattended-upgrades) — the distribution's defaults, not a policy.
uu_stock() {
  local file=$1 sum pkg
  sum=$(md5sum "$file" | cut -d' ' -f1)
  if grep -qxF "$sum  $file" /var/lib/ucf/hashfile 2>/dev/null; then return 0; fi
  pkg=$(dpkg-query -S "$file" 2>/dev/null | cut -d: -f1) || return 1
  [[ -n $pkg ]] && grep -qE "^ $file $sum( |$)" \
    <<<"$(dpkg-query -W -f='${Conffiles}\n' "$pkg" 2>/dev/null)"
}
# The files in apt.conf.d that set an unattended-upgrades policy someone else wrote:
# neither ours, nor as their package installed them, nor the two lines debconf writes
# in 20auto-upgrades (the same as ours).
uu_foreign() {
  local f body
  for f in /etc/apt/apt.conf.d/*; do
    [[ -f $f && $f != "$UU_OURS" ]] || continue
    grep -qE 'Unattended-Upgrade|APT::Periodic' "$f" || continue
    [[ "$(head -1 "$f")" == "$UU_MARK" ]] && continue
    uu_stock "$f" && continue
    if [[ $f == */20auto-upgrades ]]; then
      body=$(sed -e 's|//.*||' -e '/^[[:space:]]*$/d' -e 's/[[:space:]]\+/ /g' "$f" | sort)
      [[ $body == $'APT::Periodic::Unattended-Upgrade "1";\nAPT::Periodic::Update-Package-Lists "1";' ]] && continue
    fi
    [[ $f == */10periodic ]] && ! grep -q 'Unattended-Upgrade' "$f" && continue
    echo "$f"
  done
}
uu_blacklist() {
  local p
  echo "// Never upgraded unattended on this shared host: the other app's Redis, and the GPU's"
  echo "// driver and CUDA (an upgrade breaks the GPU until a reboot)."
  echo "Unattended-Upgrade::Package-Blacklist {"
  for p in "${UU_BLACKLIST[@]}"; do printf '        "%s";\n' "$p"; done
  echo "};"
}

docker_origin=""
if [[ "$(docker info --format '{{.LiveRestoreEnabled}}' 2>/dev/null)" == true ]]; then
  docker_origin='"origin=Docker,label=Docker CE";'
fi
mapfile -t uu_others < <(uu_foreign)
if (( ${#uu_others[@]} )); then
  # Another tool's server-wide policy is in force: left as it is, our blacklist added.
  echo "Unattended upgrades: this host already has a policy that is not Orgbots':"
  printf '  %s\n' "${uu_others[@]}"
  echo "  It is left as it is; only Orgbots' package blacklist goes in $UU_OURS."
  {
    echo "$UU_MARK"
    echo "// Only the blacklist: this host's own policy is in ${uu_others[*]}."
    uu_blacklist
  } >"$UU_OURS"
else
  {
    echo "$UU_MARK"
    cat <<APTCONF
Unattended-Upgrade::Origins-Pattern {
        "origin=\${distro_id},archive=\${distro_codename}-security,label=Ubuntu";
        "origin=\${distro_id}ESMApps,archive=\${distro_codename}-apps-security";
        "origin=\${distro_id}ESM,archive=\${distro_codename}-infra-security";
        $docker_origin
};
// Never reboots by itself: a kernel update waits for you (or Livepatch, below).
Unattended-Upgrade::Automatic-Reboot "false";
APTCONF
    uu_blacklist
  } >"$UU_OURS"
  cat >/etc/apt/apt.conf.d/20auto-upgrades <<APTCONF
$UU_MARK
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APTCONF
fi
chmod 0644 "$UU_OURS"
# A later file could `#clear` the list: what apt itself now reads is what counts.
uu_seen=$(apt-config dump Unattended-Upgrade::Package-Blacklist 2>/dev/null || true)
for p in "${UU_BLACKLIST[@]}"; do
  grep -qF "\"$p\";" <<<"$uu_seen" \
    || echo "WARNING: unattended-upgrades would still upgrade $p: another apt.conf.d file overrides Unattended-Upgrade::Package-Blacklist"
done
systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true

systemctl daemon-reload
systemctl enable orgbots-computer-firewall >/dev/null
# Running already: its rules replaced in place with this script and env file's.
systemctl reload-or-restart orgbots-computer-firewall \
  || echo "WARNING: the computers' firewall did not install; see: journalctl -u orgbots-computer-firewall"
systemctl enable --now orgbots-computer-firewall-refresh.timer >/dev/null
if (( VOLUMES )); then
  systemctl enable --now orgbots-quota.socket orgbots-quota.timer >/dev/null
  /usr/local/sbin/orgbots-volumes reconcile || echo "WARNING: orgbots-volumes reconcile failed"
fi
systemctl enable --now orgbots-disk-guard.timer orgbots-workspace-snapshot.timer >/dev/null
if (( REGISTER )); then
  systemctl enable --now "$UNIT"
  systemctl --no-pager status "$UNIT" | head -5
fi
echo
if (( REGISTER )); then
  echo "Done. The runner should show as Idle under Settings -> Actions -> Runners."
else
  echo "Done (--no-register: no runner). Deploy by hand: scripts/ci/deploy.sh all"
fi
echo "Next: edit $CONFIG_DIR/env, then push to main or run the Deploy workflow."
if [[ -z $docker_origin ]]; then
  echo "Security updates: Ubuntu's are automatic. Docker's are not, because upgrading it"
  echo "  restarts dockerd (and the other app). Upgrade Docker by hand in a quiet moment, or turn"
  echo "  on \"live-restore\": true in /etc/docker/daemon.json + 'systemctl reload docker'"
  echo "  (a reload, not a restart) and re-run this script to include it."
fi
echo "Kernel fixes need a reboot. Ubuntu Livepatch applies them without one: free for up"
echo "  to 5 machines, https://ubuntu.com/pro -> 'sudo pro attach <token>' then"
echo "  'sudo pro enable livepatch'."
[[ -n $LOGIN_USER && $LOGIN_USER != root ]] && echo "Log out and back in so $LOGIN_USER picks up the $DEPLOY_GROUP group."
exit 0
