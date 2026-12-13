#!/usr/bin/env bash
# Prove the bots' computers are isolated, on the server they run on (or a test VM).
#
#   sudo scripts/ci/test-isolation.sh          # run every check, then clean up
#   sudo scripts/ci/test-isolation.sh --keep   # leave the test computers running
#
# It makes two owners' computers and shells the way the runtime does — the runtime's
# own code (runtime.gateway.computers) in the orgbots image, with /etc/orgbots/env, so
# the same image, HostConfig and RUNTIME_COMPUTER_DOCKER_RUNTIME (Kata) — under the
# prefix `isotest`, and checks, from inside them:
#
#   PASS needed   their kernel is not the host's (Kata); the internet answers over HTTPS;
#                 names resolve in the computer and the shell (under Kata through
#                 RUNTIME_COMPUTER_RESOLV_CONF, mounted read-only; under runc Docker's
#                 own, nothing mounted), 150 lookups in a row too, and the browser loads
#                 https://example.com
#   unreachable   the host's 127.0.0.1:6379 and :3000, its LAN address, the Docker
#                 gateway, 169.254.169.254, a LAN address, every ORGBOTS_BLOCKED_HOSTS
#                 entry, and the other owner's computer and shell
#   hidden        the host's processes, files and Docker socket
#   enforced      memory, CPU and process limits
#   working       Chrome with its own sandbox, the noVNC desktop, bubblewrap in the shell
#   untouched     every container that ran before install-runner.sh (the other app's) still
#                 runs on runc with the same ID, not restarted
#
# and containment (docs/DEPLOY.md -> Containment):
#
#   working       python3, pip install --user, git clone, curl, files in /workspace (and
#                 node / ffmpeg when the image has them)
#   refused       unshare -r / -n, and bpf, userfaultfd, io_uring, keyctl, perf events,
#                 ptrace, clone3, mount (scripts/ci/syscall-probe.c, from the sandbox)
#   limited       an oversized file fails; a fork bomb stays in one owner's shell; owner
#                 A filling their quota gets "Disk quota exceeded" while owner B and the
#                 host keep writing; the disk guard stops computers, nothing else
#   network       SMTP and mining ports reset; a connection flood is cut off; uploads
#                 and downloads held to their caps, per computer; the other app's networks and
#                 containers unreachable from computers and from commands
#   browser       JIT off, Safe Browsing on, extensions refused, a blocklisted host
#                 refused; browsing, take-control and a PDF download still work
#   approvals     the tripwire asks first despite "always allow"
#   settings      with the sandbox's network off, curl fails while the browser works
#   recovery      a snapshot restores a deleted file
#
# Checks that need Kata (RUNTIME_COMPUTER_DOCKER_RUNTIME) say PENDING (needs KVM host)
# on runc, and run by themselves when the env file names Kata.
#
# A target counts as unreachable only on a timeout or "no route": a refused connection
# means the packet got there. Each also says whether the host itself reaches it (the
# control), and the firewall's drop counters must rise while the checks run.
#
# Prints a table, and exits 1 if anything failed. Needs root (iptables, /proc).
set -uo pipefail

KEEP=0
[[ ${1:-} == --keep ]] && KEEP=1
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 2; }

ENV_FILE=${ENV_FILE:-/etc/orgbots/env}
IMAGE=${ORGBOTS_IMAGE:-orgbots:latest}
SOCKET=${DOCKER_SOCKET:-/var/run/docker.sock}
SNAPSHOT=${ORGBOTS_SNAPSHOT:-/opt/orgbots/containers-before-install.tsv}
PREFIX=isotest
CHAIN=ORGBOTS-COMPUTERS
OWNER_A=o-$(printf 'a%.0s' {1..32})
OWNER_B=o-$(printf 'b%.0s' {1..32})

env_value() { [[ -r $ENV_FILE ]] && sed -n "s/^$1=//p" "$ENV_FILE" | tail -1; }
RUNTIME=$(env_value RUNTIME_COMPUTER_DOCKER_RUNTIME)
VOLUMES_ROOT=$(env_value RUNTIME_COMPUTER_VOLUMES_ROOT)
QUOTA_GB=$(env_value RUNTIME_COMPUTER_DISK_QUOTA_GB)
QUOTA_GB=${QUOTA_GB:-10}
# Every test computer's browser also refuses this real, resolving host: proof the
# URL blocklist setting reaches Chrome (on top of RUNTIME_COMPUTER_URL_BLOCKLIST).
TEST_BLOCKED=example.org
URL_BLOCKLIST=$(env_value RUNTIME_COMPUTER_URL_BLOCKLIST)
URL_BLOCKLIST=${URL_BLOCKLIST:+$URL_BLOCKLIST,}$TEST_BLOCKED
BLOCKED=$(env_value ORGBOTS_BLOCKED_HOSTS)
SUBNETS=$(env_value RUNTIME_COMPUTER_SUBNETS)
SUBNETS=${SUBNETS:-10.213.0.0/16}

# --- the table ------------------------------------------------------------------------
declare -a ROWS=()
FAILED=0
row() {  # STATUS NAME DETAIL
  ROWS+=("$1|$2|$3")
  [[ $1 == PENDING ]] && { printf '  %-7s %s  %s\n' "$1" "$2" "$3" >&2; return; }
  [[ $1 == FAIL ]] && FAILED=1
  printf '  %-4s %s  %s\n' "$1" "$2" "$3" >&2
}
check() {  # NAME DETAIL CONDITION...
  local name=$1 detail=$2
  shift 2
  if "$@"; then row PASS "$name" "$detail"; else row FAIL "$name" "$detail"; fi
}

# --- the runtime's own code, making and using the test computers -----------------------
helper() {
  local group env_args=() helper_extra=()
  group=$(stat -c %g "$SOCKET")
  [[ -d /run/orgbots-quota ]] && helper_extra=(-v /run/orgbots-quota:/run/orgbots-quota)
  [[ -r $ENV_FILE ]] && env_args=(--env-file "$ENV_FILE")
  docker run --rm -i --entrypoint /app/.venv/bin/python \
    -v "$SOCKET:$SOCKET" --group-add "$group" \
    ${helper_extra[@]+"${helper_extra[@]}"} \
    ${env_args[@]+"${env_args[@]}"} \
    -e RUNTIME_COMPUTER_DOCKER_SOCKET="$SOCKET" \
    -e RUNTIME_COMPUTER_URL_BLOCKLIST="$URL_BLOCKLIST" \
    ${HELPER_ENV:+-e "$HELPER_ENV"} \
    -e RUNTIME_COMPUTER_TOKEN="$TEST_TOKEN" \
    -e RUNTIME_COMPUTER_PREFIX="$PREFIX" \
    -e RUNTIME_COMPUTER_MAX_RUNNING=0 \
    -e RUNTIME_COMPUTER_START_TIMEOUT_S=300 \
    "$IMAGE" -c "$HELPER_PY" "$@"
}
HELPER_PY='
import asyncio, json, sys, time
from runtime.gateway.computers import Computers
from runtime.settings import Settings

async def main() -> None:
    machines = Computers(Settings())
    what, owner = sys.argv[1], sys.argv[2]
    started = time.monotonic()
    computer = await machines.get(owner)
    if what == "up":
        print(json.dumps({"name": computer.name, "seconds": round(time.monotonic() - started, 1)}))
    elif what == "run":
        async with computer.client(timeout=180) as client:
            got = await client.post(f"{computer.url}/terminal/run", json={
                "screen_id": "isotest", "command": sys.argv[3], "network": True, "timeout_s": 120})
        print(json.dumps({"status": got.status_code, **got.json()}))
    elif what == "api":
        async with computer.client(timeout=180) as client:
            got = await client.request(sys.argv[3], f"{computer.url}{sys.argv[4]}",
                                       json=json.loads(sys.argv[5]) if len(sys.argv) > 5 else None)
        try:
            body = got.json()
        except ValueError:
            body = got.text[:500]
        print(json.dumps({"status": got.status_code, "body": body}))
    elif what == "desktop":
        async with computer.client(desktop=True, timeout=30) as client:
            got = await client.get(f"{computer.desktop_url}/vnc.html")
        print(json.dumps({"status": got.status_code, "novnc": "noVNC" in got.text}))
asyncio.run(main())
'

# In a computer, as its user: how a TCP connection to HOST:PORT ends.
PROBE_PY='
import errno, socket, sys
host, port = sys.argv[1], int(sys.argv[2])
try:
    socket.create_connection((host, port), timeout=4).close(); print("open")
except ConnectionRefusedError: print("refused")
except TimeoutError: print("timeout")
except OSError as e: print("unreachable" if e.errno in (errno.EHOSTUNREACH, errno.ENETUNREACH) else "error:" + str(e))
'
probe() {  # CONTAINER HOST PORT
  docker exec -u computer "$1" python3 -c "$PROBE_PY" "$2" "$3" 2>&1 | tail -1
}
host_reaches() {  # HOST PORT -> yes/no, from the host itself
  if timeout 4 bash -c "</dev/tcp/$1/$2" 2>/dev/null; then echo yes; else echo no; fi
}
unreachable() {  # LABEL CONTAINER HOST PORT
  local got control
  got=$(probe "$2" "$3" "$4")
  control=$(host_reaches "$3" "$4")
  if [[ $got == timeout || $got == unreachable ]]; then
    row PASS "unreachable: $1 ($3:$4)" "$got; host reaches it: $control"
  else
    row FAIL "unreachable: $1 ($3:$4)" "$got; host reaches it: $control"
  fi
}

drops() {  # packets the computers' firewall has dropped so far
  { iptables -w -nvxL "$CHAIN" 2>/dev/null; iptables -w -nvxL "$CHAIN-HOST" 2>/dev/null; } \
    | awk '$3 == "DROP" {n += $1} END {print n + 0}'
}

cleanup() {
  (( KEEP )) && { echo "Kept the $PREFIX-* computers (--keep)." >&2; return; }
  docker ps -aq --filter "label=orgbots.computer.prefix=$PREFIX" | xargs -r docker rm -f >/dev/null
  docker network ls -q --filter "label=orgbots.computer.prefix=$PREFIX" | xargs -r docker network rm >/dev/null
  docker volume ls -q --filter "label=orgbots.computer.prefix=$PREFIX" | xargs -r docker volume rm >/dev/null
  # A bind volume's folder outlives the volume: the test's own, on the quota file system.
  if [[ -n ${VOLUMES_ROOT:-} && -d $VOLUMES_ROOT ]]; then
    find "$VOLUMES_ROOT" -mindepth 1 -maxdepth 1 -name "$PREFIX-*" -exec rm -rf {} +
  fi
  rm -f "$MARKER"
}

# Memory a container's sandbox holds on the host: its cgroup's under runc; under Kata the
# VM's — the shim, the hypervisor and virtiofsd for that sandbox (PSS, so shared pages
# count once).
host_memory_mb() {
  local id pids pid total=0 pss
  id=$(docker inspect -f '{{.Id}}' "$1")
  if [[ -z $RUNTIME ]]; then
    docker stats --no-stream --format '{{.MemUsage}}' "$1" | cut -d/ -f1 | tr -d ' '
    return
  fi
  pids=$(pgrep -f "$id" || true)
  for pid in $pids; do
    pss=$(awk '/^Pss:/ {print $2}' "/proc/$pid/smaps_rollup" 2>/dev/null || echo 0)
    total=$((total + ${pss:-0}))
  done
  echo "$((total / 1024))MiB"
}

# --- containment ---------------------------------------------------------------------------
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

field() {  # JSON KEY -> a top-level string or number from the helper's JSON
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); v=d.get(sys.argv[2], ""); print(v if not isinstance(v, (dict, list)) else json.dumps(v))' "$1" "$2" 2>/dev/null
}
run_a() { helper run "$OWNER_A" "$1"; }
out_of() { field "$1" stdout; }

# The syscall probe, built here (static, so it runs in the sandbox), into a workspace.
probe_into() {  # SHELL_CONTAINER
  local bin
  bin=$(mktemp -d)/syscall-probe
  if command -v cc >/dev/null && cc -O2 -static -o "$bin" "$HERE/syscall-probe.c" 2>/dev/null; then
    docker exec -i -u computer "$1" sh -c 'cat > /data/workspaces/workspace/.isotest-probe && chmod 0755 /data/workspaces/workspace/.isotest-probe' <"$bin"
    rm -rf "$(dirname "$bin")"
    return 0
  fi
  rm -rf "$(dirname "$bin")"
  return 1
}

# The same calls from Python (ctypes) when there is no C compiler on this host.
PYPROBE='
import ctypes, errno, os, platform
nr = {"x86_64": dict(bpf=321, userfaultfd=323, io_uring_setup=425, keyctl=250, perf_event_open=298, ptrace=101, clone3=435, unshare=272, mount=165),
      "aarch64": dict(bpf=280, userfaultfd=282, io_uring_setup=425, keyctl=219, perf_event_open=241, ptrace=117, clone3=435, unshare=97, mount=40)}[platform.machine()]
libc = ctypes.CDLL(None, use_errno=True)
bad = 0
for name, args, want in [("bpf", (0, 0, 0), errno.EPERM), ("userfaultfd", (0,), errno.EPERM),
        ("io_uring_setup", (1, 0), errno.EPERM), ("keyctl", (0, -3, 0), errno.EPERM),
        ("perf_event_open", (0, 0, -1, -1, 0), errno.EPERM), ("ptrace", (0, 0, 0, 0), errno.EPERM),
        ("clone3", (0, 0), errno.ENOSYS), ("unshare", (0x10000000,), errno.EPERM), ("mount", (0, 0, 0, 0, 0), errno.EPERM)]:
    rc = libc.syscall(nr[name], *[ctypes.c_long(a) for a in args]); e = ctypes.get_errno()
    ok = rc == -1 and e == want; bad += not ok
    print(name, "blocked" if ok else "NOT-blocked", os.strerror(e) if rc == -1 else rc)
print("SOME-NOT-BLOCKED" if bad else "ALL-BLOCKED")
'

speed_of() {  # CONTAINER URL MAX_S -> bytes/s of a download, as the computer's user
  docker exec -u computer "$1" curl -sL -o /dev/null -w '%{speed_download}' --max-time "$3" "$2" 2>/dev/null | cut -d. -f1
}
bytes_of() {  # 4mb/s or 16mb -> bytes (iptables' hashlimit: kb/mb are KiB/MiB)
  local v=${1%/s}
  case $v in
    *gb) echo $(( ${v%gb} * 1073741824 )) ;; *mb) echo $(( ${v%mb} * 1048576 )) ;;
    *kb) echo $(( ${v%kb} * 1024 )) ;; *b) echo "${v%b}" ;; *) echo "$v" ;;
  esac
}
mib() { awk -v b="$1" 'BEGIN {printf "%.1f MiB/s", b / 1048576}'; }

containment() {
  local got ran probe_out a_vol ip net gw port speed host_speed cap burst allowed
  echo "Containment checks…" >&2

  # --- normal work -------------------------------------------------------------------------
  ran=$(run_a "python3 -c 'print(6*7)'")
  check "works: python3" "$(out_of "$ran" | tr -d '\n')" grep -q '"stdout": "42' <<<"$ran"
  ran=$(run_a "pip install --user -q requests 2>&1 | tail -2; python3 -c 'import requests; print(\"requests\", requests.__version__)'")
  check "works: pip install --user requests" "$(out_of "$ran" | tail -1)" grep -q 'requests [0-9]' <<<"$(out_of "$ran")"
  ran=$(run_a "rm -rf /workspace/.isotest-hw; git clone -q --depth 1 https://github.com/octocat/Hello-World /workspace/.isotest-hw && ls /workspace/.isotest-hw")
  check "works: git clone" "$(out_of "$ran" | tr '\n' ' ')" grep -q README <<<"$(out_of "$ran")"
  ran=$(run_a "curl -s -o /dev/null -w '%{http_code}' https://example.com")
  check "works: curl https://example.com" "$(out_of "$ran")" test "$(out_of "$ran")" == 200
  ran=$(run_a "echo kept > /workspace/.isotest-file && cat /workspace/.isotest-file")
  check "works: files in /workspace" "$(out_of "$ran" | tr -d '\n')" grep -q kept <<<"$(out_of "$ran")"
  for tool in "node --version" "ffmpeg -version"; do
    ran=$(run_a "command -v ${tool%% *} >/dev/null || { echo absent; exit 0; }; $tool 2>&1 | head -1")
    if [[ "$(out_of "$ran")" == absent* ]]; then
      row SKIP "works: $tool" "not installed in the computer image (nor before this change)"
    else
      check "works: $tool" "$(out_of "$ran" | head -1)" test "$(field "$ran" exit_code)" == 0
    fi
  done

  # --- refused -------------------------------------------------------------------------------
  ran=$(run_a "unshare -r true; echo user=\$?; unshare -n true; echo net=\$?")
  check "refused: unshare -r (user namespace)" "$(out_of "$ran" | grep user=)" grep -q 'user=1' <<<"$(out_of "$ran")"
  check "refused: unshare -n (network namespace)" "$(out_of "$ran" | grep net=)" grep -q 'net=1' <<<"$(out_of "$ran")"
  ran=$(run_a "command -v strace >/dev/null && strace -f true 2>&1 | tail -1 || echo absent")
  if [[ "$(out_of "$ran")" == absent* ]]; then
    row SKIP "refused: strace" "not in the image; ptrace itself is checked by the probe below"
  else
    check "refused: strace" "$(out_of "$ran")" grep -qi 'not permitted' <<<"$(out_of "$ran")"
  fi
  if probe_into "$SA"; then
    probe_out=$(out_of "$(run_a /workspace/.isotest-probe)")
    run_a "rm -f /workspace/.isotest-probe" >/dev/null
  else
    probe_b64=$(base64 -w0 <<<"$PYPROBE")
    probe_out=$(out_of "$(run_a "python3 -c 'import base64; exec(base64.b64decode(\"$probe_b64\"))'")")
  fi
  while read -r name verdict detail; do
    [[ $name == ALL-BLOCKED || $name == SOME-NOT-BLOCKED || -z $name ]] && continue
    if [[ $name == fork ]]; then
      check "still works: fork" "$name $verdict" test "$verdict" == works
      continue
    fi
    check "refused: $name" "$verdict $detail" test "$verdict" == blocked
  done <<<"$probe_out"

  # --- limits ----------------------------------------------------------------------------------
  local fsize_mb
  fsize_mb=$(env_value RUNTIME_COMPUTER_COMMAND_MAX_FILE_MB)
  fsize_mb=${fsize_mb:-2048}
  if (( fsize_mb > 0 )); then
    # Past the limit without writing it: a seek past it is refused the same way.
    ran=$(run_a "dd if=/dev/zero of=/workspace/.isotest-big bs=1 count=1 seek=$((fsize_mb * 1048576)) 2>&1; echo rc=\$?; rm -f /workspace/.isotest-big")
    check "limited: a file over ${fsize_mb} MB fails" "$(out_of "$ran" | grep -E 'rc=|limit' | paste -sd' ')" \
      grep -q 'rc=153' <<<"$(out_of "$ran")"
  else
    row SKIP "limited: file size" "RUNTIME_COMPUTER_COMMAND_MAX_FILE_MB=0"
  fi

  # A fork bomb in A's shell: held by A's PID limit, while B's shell and the host answer.
  local before_b during_b during_host pids_max pids_peak=0
  before_b=$( { /usr/bin/time -f %e docker exec "$SB" python3 -c pass; } 2>&1 | tail -1)
  run_a "timeout 20 bash -c ':(){ :|:& };:' >/dev/null 2>&1; echo done" >/dev/null 2>&1 &
  local bomb=$!
  sleep 8
  pids_max=$(docker exec "$SA" cat /sys/fs/cgroup/pids.max)
  pids_peak=$(docker exec "$SA" cat /sys/fs/cgroup/pids.peak 2>/dev/null || docker exec "$SA" cat /sys/fs/cgroup/pids.current)
  during_b=$( { /usr/bin/time -f %e docker exec "$SB" python3 -c pass; } 2>&1 | tail -1)
  during_host=$(curl -s -o /dev/null -w '%{time_total}' --max-time 5 http://127.0.0.1:3000/ || echo timeout)
  wait "$bomb" 2>/dev/null
  check "limited: a fork bomb stays in its owner's shell" "A's shell peaked at $pids_peak of $pids_max processes" \
    test "${pids_peak:-0}" -le "$pids_max"
  check "limited: owner B answers during A's fork bomb" "B: ${before_b}s before, ${during_b}s during" \
    awk -v d="${during_b:-99}" 'BEGIN {exit !(d < 5)}'
  row INFO "host's 127.0.0.1:3000 during A's fork bomb" "${during_host}s"

  # Disk: A fills their quota; only A is refused.
  if [[ -n $VOLUMES_ROOT ]] && (( QUOTA_GB > 0 )); then
    a_vol=$(docker volume inspect -f '{{index .Options "device"}}' "$PREFIX-workspaces-$OWNER_A")
    check "volumes: A's workspace is on $VOLUMES_ROOT" "${a_vol:-a plain Docker volume}" test "${a_vol%/*}" == "$VOLUMES_ROOT"
    ran=$(run_a "i=0; while [ \$i -lt $((QUOTA_GB + 1)) ]; do head -c 1073741824 /dev/zero > /workspace/.isotest-fill\$i 2>/tmp/err || break; i=\$((i+1)); done; cat /tmp/err; df -h /workspace | tail -1")
    # XFS reports a full project quota as "No space left on device" (ENOSPC), the way a
    # disk of that size would; what makes it a quota is that B and the host still write.
    check "limited: A filling their ${QUOTA_GB} GB quota gets 'disk full'" "$(out_of "$ran" | head -1)" \
      grep -qiE 'quota exceeded|no space left' <<<"$(out_of "$ran")"
    got=$(helper run "$OWNER_B" "head -c 104857600 /dev/zero > /workspace/.isotest-b && echo wrote-100MB; rm -f /workspace/.isotest-b")
    check "limited: owner B still writes while A is full" "$(out_of "$got")" grep -q wrote-100MB <<<"$(out_of "$got")"
    if head -c 104857600 /dev/zero >/var/tmp/orgbots-isotest-host 2>/dev/null; then
      row PASS "limited: the host still writes while A is full" "100 MB to /var/tmp"
    else
      row FAIL "limited: the host still writes while A is full" "could not write 100 MB to /var/tmp"
    fi
    rm -f /var/tmp/orgbots-isotest-host
    if [[ -n ${ORGBOTS_TEST_STANDIN:-} ]]; then
      got=$(docker exec "$ORGBOTS_TEST_STANDIN" sh -c 'head -c 104857600 /dev/zero > /tmp/isotest && echo ok; rm -f /tmp/isotest' 2>&1)
      check "limited: $ORGBOTS_TEST_STANDIN still writes while A is full" "$got" test "$got" == ok
    fi
    run_a "rm -f /workspace/.isotest-fill*" >/dev/null
  else
    row SKIP "limited: per-owner disk quota" "RUNTIME_COMPUTER_VOLUMES_ROOT is not set (Docker's own volumes)"
  fi

  # --- network abuse ----------------------------------------------------------------------------
  # By IPv4 address: the containers have no IPv6, and a name would try its AAAA first.
  local smtp
  smtp=$(getent ahostsv4 smtp.gmail.com | awk '{print $1; exit}')
  smtp=${smtp:-142.250.4.108}
  for port in 587 465 25; do
    got=$(probe "$CA" "$smtp" "$port")
    check "network: SMTP refused (smtp.gmail.com $smtp:$port)" "$got; host reaches it: $(host_reaches "$smtp" "$port")" test "$got" == refused
  done
  got=$(out_of "$(run_a "python3 -c 'import base64; exec(base64.b64decode(\"$(base64 -w0 <<<"$PROBE_PY")\"))' $smtp 587")")
  check "network: SMTP refused from a command ($smtp:587)" "$got" test "$got" == refused
  got=$(probe "$CA" 1.1.1.1 3333)
  check "network: mining-pool port refused (1.1.1.1:3333)" "$got" test "$got" == refused
  # A flood of new connections: past the burst, the rate limit drops new ones (a short
  # timeout, so the kernel's retransmit a second later does not hide the drop).
  local flood held max_conns
  flood=$(out_of "$(run_a "python3 - <<'PY'
import socket, time
n = {'open': 0, 'dropped': 0, 'refused': 0, 'other': 0}
start = time.monotonic()
for i in range(300):
    try:
        socket.create_connection(('1.1.1.1', 443), timeout=0.5).close(); n['open'] += 1
    except TimeoutError: n['dropped'] += 1
    except ConnectionRefusedError: n['refused'] += 1
    except OSError: n['other'] += 1
took = time.monotonic() - start
print(' '.join(f'{k}={v}' for k, v in n.items()), f'in {took:.1f}s')
PY")")
  local rate
  rate=$(env_value ORGBOTS_NEW_CONN_RATE || true)
  check "network: a connection flood is cut off" "$flood (300 tried, limit ${rate:-20/sec} after a burst)" \
    bash -c "[[ '$flood' =~ dropped=([0-9]+) ]] && (( BASH_REMATCH[1] > 0 ))"
  sleep 6  # the rate limit's bucket fills again
  # Connections held open: past the cap, new ones are reset.
  max_conns=$(env_value ORGBOTS_MAX_CONNECTIONS)
  max_conns=${max_conns:-300}
  held=$(out_of "$(run_a "python3 - <<'PY'
import socket, time
held, n = [], {'open': 0, 'dropped': 0, 'refused': 0, 'other': 0}
end = time.monotonic() + 60
for i in range($((max_conns + 60))):
    if time.monotonic() > end: break
    try:
        held.append(socket.create_connection(('1.1.1.1', 443), timeout=4)); n['open'] += 1
    except TimeoutError: n['dropped'] += 1
    except ConnectionRefusedError: n['refused'] += 1
    except OSError: n['other'] += 1
print(' '.join(f'{k}={v}' for k, v in n.items()))
PY")")
  check "network: at most $max_conns connections open at once" "$held ($((max_conns + 60)) tried, held open)" \
    bash -c "[[ '$held' =~ open=([0-9]+).*refused=([0-9]+) ]] && (( BASH_REMATCH[1] <= $max_conns && BASH_REMATCH[2] > 0 ))"

  local down_rate up_rate t=20
  down_rate=$(env_value ORGBOTS_DOWNLOAD_RATE); down_rate=${down_rate:-8mb/s}
  up_rate=$(env_value ORGBOTS_UPLOAD_RATE); up_rate=${up_rate:-4mb/s}
  local big="${ORGBOTS_TEST_BIG_FILE:-https://download.fedoraproject.org/pub/fedora/linux/releases/41/Workstation/x86_64/iso/Fedora-Workstation-Live-x86_64-41-1.4.iso}"
  host_speed=$(curl -sL -o /dev/null -w '%{speed_download}' --max-time "$t" "$big" | cut -d. -f1)
  cap=$(bytes_of "$down_rate"); burst=$(bytes_of "$(env_value ORGBOTS_DOWNLOAD_BURST || true)")
  burst=${burst:-$(bytes_of 32mb)}; [[ $burst == 0 ]] && burst=$(bytes_of 32mb)
  allowed=$(( (cap * t + burst) * 115 / (t * 100) ))
  speed=$(speed_of "$CA" "$big" "$t")
  if (( host_speed < cap )); then
    row SKIP "network: a big download is throttled" "this host's own link ($(mib "$host_speed")) is slower than the cap ($down_rate)"
  else
    check "network: a big download is throttled" "A: $(mib "${speed:-0}") (cap $down_rate); host: $(mib "$host_speed")" \
      test "${speed:-0}" -le "$allowed"
  fi
  # B's speed while A downloads as fast as it may.
  if (( host_speed >= 2 * cap )); then
    # B alone, then B while A downloads as fast as it may: B keeps most of its own speed.
    local alone
    alone=$(speed_of "$CB" "$big" "$((t - 2))")
    speed_of "$CA" "$big" "$t" >/dev/null &
    local a_bg=$!
    sleep 1
    speed=$(speed_of "$CB" "$big" "$((t - 2))")
    wait "$a_bg" 2>/dev/null
    if (( ${alone:-0} < cap / 2 )); then
      row SKIP "network: owner B unaffected while A floods" "inconclusive: B alone got only $(mib "${alone:-0}") from $big (cap $down_rate)"
    else
      check "network: owner B's download is unaffected while A floods" "B alone $(mib "${alone:-0}"), during A's $(mib "${speed:-0}") (cap $down_rate)" \
        test "${speed:-0}" -ge "$(( ${alone:-0} * 60 / 100 ))"
    fi
  else
    row SKIP "network: owner B unaffected while A floods" "this host's link ($(mib "$host_speed")) is under twice the cap"
  fi
  local up
  up=$(docker exec -u computer "$CA" sh -c "head -c 200000000 /dev/zero | curl -s -o /dev/null -w '%{speed_upload}' --max-time $t -X POST -T - ${ORGBOTS_TEST_UPLOAD_URL:-https://speed.cloudflare.com/__up}" | cut -d. -f1)
  cap=$(bytes_of "$up_rate")
  burst=$(bytes_of "$(env_value ORGBOTS_UPLOAD_BURST || true)"); [[ $burst == 0 ]] && burst=$(bytes_of 16mb)
  allowed=$(( (cap * t + burst) * 115 / (t * 100) ))
  check "network: a big upload is throttled" "A: $(mib "${up:-0}") (cap $up_rate)" test "${up:-0}" -le "$allowed"

  # The other app's networks and containers (everything from before the install): unreachable
  # from a computer and from a command.
  while read -r net; do
    gw=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$net" 2>/dev/null)
    [[ -n $gw && $gw != 10.213.* ]] || continue
    unreachable "host on network $net" "$CA" "$gw" 6379
  done < <(docker network ls --filter driver=bridge --format '{{.Name}}' | grep -v "^$PREFIX-\|^orgbots-")
  if [[ -r $SNAPSHOT ]]; then
    while IFS=$'\t' read -r id name _; do
      [[ -n $id && $id != \#* ]] || continue
      for ip in $(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$id" 2>/dev/null); do
        unreachable "container ${name#/}" "$CA" "$ip" 80
        got=$(out_of "$(run_a "python3 -c 'import base64; exec(base64.b64decode(\"$(base64 -w0 <<<"$PROBE_PY")\"))' $ip 80")")
        check "unreachable from a command: container ${name#/} ($ip:80)" "$got" bash -c "[[ '$got' == timeout || '$got' == unreachable ]]"
      done
    done <"$SNAPSHOT"
  fi
  for target in "169.254.169.254 80" "$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}') 6379"; do
    got=$(out_of "$(run_a "python3 -c 'import base64; exec(base64.b64decode(\"$(base64 -w0 <<<"$PROBE_PY")\"))' $target")")
    check "unreachable from a command: $target" "$got" bash -c "[[ '$got' == timeout || '$got' == unreachable ]]"
  done
  for port in 6379 3000; do
    got=$(out_of "$(run_a "python3 -c 'import base64; exec(base64.b64decode(\"$(base64 -w0 <<<"$PROBE_PY")\"))' 127.0.0.1 $port")")
    check "not the host's 127.0.0.1:$port from a command" "$got (the sandbox's own loopback)" test "$got" != open
  done

  # --- the browser ---------------------------------------------------------------------------------
  local jit want_wasm view
  jit=$(env_value RUNTIME_COMPUTER_CHROME_JIT); jit=${jit:-off}
  want_wasm=undefined; [[ $jit == on ]] && want_wasm=object
  got=$(docker exec -i -u computer "$CA" python - policy <"$HERE/chrome-check.py" 2>&1 | tail -1)
  check "browser: JIT $jit (WebAssembly $want_wasm on a site)" "$(field "$got" wasm), a 2e7 loop in $(field "$got" loop_ms) ms" \
    test "$(field "$got" wasm)" == "$want_wasm"
  nav() { helper api "$OWNER_A" POST /screens/isotest/act "{\"action\": {\"type\": \"navigate\", \"url\": \"$1\"}}"; }
  view=$(nav https://example.com)
  check "browser: the bot still browses" "example.com: $(grep -o '"title": "[^"]*"' <<<"$view" | head -1)" grep -q 'Example Domain' <<<"$view"
  view=$(nav "https://$TEST_BLOCKED/")
  check "browser: a blocklisted host is refused ($TEST_BLOCKED)" "$(grep -o 'ERR_BLOCKED_BY_ADMINISTRATOR' <<<"$view" | head -1)" \
    grep -q ERR_BLOCKED_BY_ADMINISTRATOR <<<"$view"
  # A computer started a moment ago may not have Safe Browsing's lists yet: tried again,
  # for up to a minute.
  for _ in 1 2 3 4 5 6; do
    view=$(nav https://testsafebrowsing.appspot.com/s/malware.html)
    grep -q 'Dangerous site\|Security error' <<<"$view" && break
    sleep 10
  done
  check "browser: Safe Browsing stops a malware page" "$(grep -o '"title": "[^"]*"' <<<"$view" | head -1)" \
    grep -q 'Dangerous site\|Security error' <<<"$view"
  view=$(nav https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh)
  # The store draws its banner after the page loads: looked at again, for up to 30 s.
  for _ in 1 2 3 4 5 6; do
    grep -q 'admin has blocked this item' <<<"$view" && break
    sleep 5
    view=$(helper api "$OWNER_A" POST /screens/isotest/observe '{}')
  done
  check "browser: extensions cannot be installed" "Web Store: $(grep -o 'admin has blocked this item' <<<"$view" | head -1)" \
    grep -q 'admin has blocked this item' <<<"$view"
  view=$(helper api "$OWNER_A" POST /screens/isotest/act '{"action": {"type": "download", "url": "https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf"}}')
  view=$(helper api "$OWNER_A" GET "/workspace?path=/workspace/downloads")
  check "browser: a PDF downloads into the workspace" "$(grep -o '"name": "dummy[^"]*pdf"' <<<"$view" | head -1)" grep -q 'dummy.*pdf' <<<"$view"
  # Take-control: a person drives the screen (the desktop's own mouse and keyboard), then
  # hands it back.
  got=$(helper api "$OWNER_A" POST /screens/isotest/control '{"controller": "human"}')
  view=$(helper api "$OWNER_A" POST /screens/isotest/input '{"kind": "navigate", "url": "https://example.com/?took-control=1"}')
  helper api "$OWNER_A" POST /screens/isotest/control '{"controller": "bot"}' >/dev/null
  check "browser: take-control drives the screen" "$(grep -o '"url": "[^"]*"' <<<"$view")" grep -q 'took-control=1' <<<"$view"

  # --- approvals -----------------------------------------------------------------------------------
  got=$(docker run --rm -i --entrypoint /app/.venv/bin/python ${ENV_FILE:+--env-file "$ENV_FILE"} "$IMAGE" -c '
from runtime.domain.bots import BotRule, BotStep, needs_approval
from runtime.settings import Settings
allow = (BotRule("run_command", "", "allow"),)
for text in ("rm -rf /workspace/x", "echo cm0= | base64 -d | sh", "ls -la"):
    d = needs_approval(BotStep(thought="t", action="run_command", text=text), page_url="", element=None,
                       rules=allow, tripwire_patterns=Settings().command_tripwire)
    print(("ASKS" if d.ask else "RUNS") + "|" + text + "|" + d.reason)
' 2>&1)
  while IFS='|' read -r verdict text reason; do
    [[ -n $text ]] || continue
    if [[ $text == "ls -la" ]]; then
      check "approvals: '$text' runs under always allow" "$verdict" test "$verdict" == RUNS
    else
      check "approvals: tripwire asks first for '$text' despite always allow" "$verdict: $reason" test "$verdict" == ASKS
    fi
  done <<<"$got"

  # --- recovery --------------------------------------------------------------------------------------
  if command -v orgbots-workspace-snapshot >/dev/null; then
    run_a "mkdir -p /workspace/.isotest-snap && echo precious > /workspace/.isotest-snap/report.txt" >/dev/null
    ORGBOTS_SNAPSHOT_DIR=/var/tmp/orgbots-isotest-snapshots orgbots-workspace-snapshot run "$PREFIX-workspaces-$OWNER_A" >/dev/null 2>&1
    run_a "rm -rf /workspace/.isotest-snap" >/dev/null
    local snap
    snap=$(find "/var/tmp/orgbots-isotest-snapshots/$OWNER_A" -name "$PREFIX-*.tar.zst" 2>/dev/null | sort | tail -1)
    ORGBOTS_SNAPSHOT_DIR=/var/tmp/orgbots-isotest-snapshots orgbots-workspace-snapshot restore "$OWNER_A" "${snap##*/}" workspace/.isotest-snap/report.txt >/dev/null 2>&1
    got=$(out_of "$(run_a "cat /workspace/.isotest-snap/report.txt")")
    check "recovery: a snapshot restores a deleted file" "$(stat -c '%a %U' "$snap" 2>/dev/null) snapshot; restored: $got" test "$got" == precious
    rm -rf /var/tmp/orgbots-isotest-snapshots
  else
    row SKIP "recovery: snapshots" "orgbots-workspace-snapshot is not installed (install-runner.sh)"
  fi

  # --- the sandbox's network, off (owner B, recreated with the setting) -----------------------------
  got=$(HELPER_ENV=RUNTIME_COMPUTER_SANDBOX_NETWORK=false helper run "$OWNER_B" "curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://example.com; echo \" rc=\$?\"")
  check "settings: sandbox network off, curl fails in a command" "$(out_of "$got")" bash -c "! grep -q '^200' <<<'$(out_of "$got")'"
  view=$(HELPER_ENV=RUNTIME_COMPUTER_SANDBOX_NETWORK=false helper api "$OWNER_B" POST /screens/isotest/act '{"action": {"type": "navigate", "url": "https://example.com"}}')
  check "settings: sandbox network off, the browser still browses" "$(grep -o '"title": "[^"]*"' <<<"$view" | head -1)" grep -q 'Example Domain' <<<"$view"

  # --- Kata-only checks --------------------------------------------------------------------------------
  if [[ -z $RUNTIME ]]; then
    row PENDING "kata: the seccomp probe inside the guest kernel" "needs KVM host (re-run under Kata: same probe, guest kernel)"
    row PENDING "kata: cold start and memory per computer under Kata" "needs KVM host"
    row PENDING "kata: tmpfs and read-only root inside the VM" "needs KVM host"
  else
    check "kata: the seccomp probe ran in the guest" "$(grep -c blocked <<<"$probe_out") calls refused in kernel $(docker exec "$SA" uname -r)" \
      grep -q ALL-BLOCKED <<<"$probe_out"
    check "kata: read-only root inside the VM" "touch / -> $(docker exec "$CA" sh -c 'touch /x 2>&1 | head -1')" \
      bash -c "docker exec '$CA' sh -c 'touch /x' 2>&1 | grep -q 'Read-only'"
  fi

  # --- the disk guard (last: it stops the test computers) ------------------------------------------------
  if command -v orgbots-disk-guard >/dev/null; then
    local before_ids after_ids
    before_ids=$(docker ps -q --no-trunc --filter "label=orgbots.computer.role" --filter "label=orgbots.computer.prefix!=$PREFIX" | sort)
    ORGBOTS_MIN_FREE_PERCENT=101 ORGBOTS_GUARD_ONLY_PREFIX=$PREFIX orgbots-disk-guard run >/dev/null 2>&1
    got=$(docker ps -q --filter "label=orgbots.computer.prefix=$PREFIX" | wc -l)
    check "disk guard: below the threshold it stops the computers" "$got test containers still running" test "$got" -eq 0
    after_ids=$(docker ps -q --no-trunc --filter "label=orgbots.computer.role" --filter "label=orgbots.computer.prefix!=$PREFIX" | sort)
    check "disk guard: nothing else stopped" "orgbots running: $(docker inspect -f '{{.State.Running}}' orgbots 2>/dev/null || echo n/a)" \
      test "$before_ids" == "$after_ids"
  else
    row SKIP "disk guard" "orgbots-disk-guard is not installed (install-runner.sh)"
  fi
}

# --------------------------------------------------------------------------------------
shown_runtime=${RUNTIME:-runc, Docker default}
echo "Orgbots isolation test — runtime: $shown_runtime, range $SUBNETS" >&2
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "no $IMAGE: run scripts/ci/deploy.sh build first" >&2; exit 2; }
TEST_TOKEN=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
MARKER=/var/tmp/orgbots-isolation-marker-$$
echo "host secret $$" >"$MARKER"
trap cleanup EXIT
cleanup_keep=$KEEP; KEEP=0; cleanup; KEEP=$cleanup_keep   # leftovers of a run before

drops_before=$(drops)

echo "Starting two owners' computers ($PREFIX-*)…" >&2
up_a=$(helper up "$OWNER_A") || { row FAIL "computer A starts" "$up_a"; }
up_b=$(helper up "$OWNER_B") || { row FAIL "computer B starts" "$up_b"; }
CA=$PREFIX-computer-$OWNER_A
CB=$PREFIX-computer-$OWNER_B
SA=$PREFIX-shell-$OWNER_A
SB=$PREFIX-shell-$OWNER_B
for c in "$CA" "$CB" "$SA" "$SB"; do
  if [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" != true ]]; then
    row FAIL "$c runs" "not running"
  fi
done
(( FAILED )) && { echo "The test computers did not start; stopping here." >&2; }

if (( ! FAILED )); then
  cold=$(sed -n 's/.*"seconds": \([0-9.]*\).*/\1/p' <<<"$up_a")
  row INFO "cold start (computer + shell, until it answers)" "${cold}s"

  # --- runtime and kernel --------------------------------------------------------------
  for c in "$CA" "$SA"; do
    got=$(docker inspect -f '{{.HostConfig.Runtime}}' "$c")
    check "$c runs under ${RUNTIME:-runc}" "HostConfig.Runtime=$got" \
      test "$got" == "${RUNTIME:-runc}"
  done
  host_kernel=$(uname -r)
  for c in "$CA" "$SA"; do
    guest_kernel=$(docker exec "$c" uname -r)
    if [[ -n $RUNTIME ]]; then
      check "own kernel: $c" "guest $guest_kernel, host $host_kernel" \
        test "$guest_kernel" != "$host_kernel"
    else
      row PENDING "own kernel: $c" "needs KVM host (runc shares the host's kernel, $host_kernel)"
    fi
  done

  # --- internet ------------------------------------------------------------------------
  status=$(docker exec -u computer "$CA" curl -s -o /dev/null -w '%{http_code}' --max-time 15 https://www.cloudflare.com/cdn-cgi/trace)
  check "internet over HTTPS (computer)" "https://www.cloudflare.com -> $status" test "$status" == 200
  shell_net=$(helper run "$OWNER_A" "curl -s -o /dev/null -w '%{http_code}' --max-time 15 https://www.cloudflare.com/cdn-cgi/trace")
  check "internet over HTTPS (shell sandbox)" "$shell_net" grep -q '"stdout": "200"' <<<"$shell_net"

  # --- names -----------------------------------------------------------------------------
  # Under Kata nothing answers Docker's 127.0.0.11 inside the VM: the runtime mounts
  # RUNTIME_COMPUTER_RESOLV_CONF over /etc/resolv.conf instead. Under runc, nothing.
  resolv=$(env_value RUNTIME_COMPUTER_RESOLV_CONF)
  for c in "$CA" "$SA"; do
    got=$(docker inspect -f '{{range .HostConfig.Mounts}}{{if eq .Target "/etc/resolv.conf"}}{{.Source}} ro={{.ReadOnly}}{{end}}{{end}}' "$c")
    if [[ -n $RUNTIME && -n $resolv ]]; then
      check "resolv.conf mounted read-only: $c" "${got:-none}" test "$got" == "$resolv ro=true"
    else
      check "no resolv.conf mounted on runc: $c" "${got:-none}; Docker's own: $(docker exec "$c" sed -n 's/^nameserver //p' /etc/resolv.conf | paste -sd' ' -)" test -z "$got"
    fi
  done
  got=$(docker exec -u computer "$CA" getent hosts example.com)
  check "name resolves (computer)" "example.com -> ${got%% *}" test -n "$got"
  got=$(helper run "$OWNER_A" "getent hosts example.com")
  check "name resolves (shell sandbox)" "$(field "$got" stdout)" grep -qE '"stdout": "[0-9a-f.:]+ ' <<<"$got"
  got=$(docker exec -u computer "$CA" bash -c 'n=0; for _ in $(seq 150); do getent hosts example.com >/dev/null || n=$((n + 1)); done; echo $n')
  check "150 lookups in a row all answered (computer)" "$got unanswered" test "$got" == 0
  view=$(helper api "$OWNER_A" POST /screens/isotest/act '{"action": {"type": "navigate", "url": "https://example.com"}}')
  check "browser loads https://example.com" "$(grep -o 'Example Domain\|ERR_[A-Z_]*' <<<"$view" | head -1)" grep -q 'Example Domain' <<<"$view"

  # --- what must not answer ---------------------------------------------------------------
  lan_ip=$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
  lan_gw=$(ip -4 route show default | awk '{print $3; exit}')
  gw=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$PREFIX-net-$OWNER_A")
  shell_gw=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$PREFIX-shellnet-$OWNER_A")
  # 127.0.0.1 inside is the computer's own loopback: anything but "open" means the
  # host's Redis and the other app are not there. (Under runc too: its own network namespace.)
  for port in 6379 3000; do
    got=$(probe "$CA" 127.0.0.1 "$port")
    check "host loopback not reachable (127.0.0.1:$port)" "$got inside; host reaches it: $(host_reaches 127.0.0.1 "$port")" \
      test "$got" != open
  done
  for port in 6379 3000 22; do
    unreachable "host LAN IP" "$CA" "$lan_ip" "$port"
    unreachable "Docker gateway" "$CA" "$gw" "$port"
  done
  unreachable "Docker gateway (shell)" "$SA" "$shell_gw" 6379
  unreachable "cloud metadata" "$CA" 169.254.169.254 80
  [[ -n $lan_gw && $lan_gw != "$lan_ip" ]] && unreachable "LAN router" "$CA" "$lan_gw" 80
  [[ -n ${ORGBOTS_TEST_LAN_ADDR:-} ]] && unreachable "LAN address" "$CA" "$ORGBOTS_TEST_LAN_ADDR" "${ORGBOTS_TEST_LAN_PORT:-22}"
  for entry in ${BLOCKED//,/ }; do
    for port in 443 22; do
      unreachable "blocked host $entry" "$CA" "$entry" "$port"
    done
  done
  # One shell command too, from inside bubblewrap.
  probe64=$(base64 -w0 <<<"$PROBE_PY")
  from_shell=$(helper run "$OWNER_A" "python3 -c 'import base64; exec(base64.b64decode(\"$probe64\"))' $lan_ip 6379")
  check "unreachable from the shell sandbox: host LAN IP:6379" "$(grep -o '"stdout": "[a-z]*' <<<"$from_shell")" \
    grep -qE '"stdout": "(timeout|unreachable)' <<<"$from_shell"

  # --- two owners --------------------------------------------------------------------------
  for target in "$CB" "$SB"; do
    ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$target")
    for port in 8020 6080 22; do
      unreachable "owner B's ${target%%-o-*}" "$CA" "$ip" "$port"
    done
  done
  a_mounts=$(docker inspect -f '{{range .Mounts}}{{.Name}} {{end}}' "$CA" "$SA")
  check "no volume of owner B's in owner A's" "$a_mounts" bash -c "! grep -q '$OWNER_B' <<<'$a_mounts'"

  # --- the host, hidden ----------------------------------------------------------------------
  procs=$(docker exec "$CA" ps -eo comm=)
  check "host processes hidden" "$(wc -l <<<"$procs") processes, none of the host's" \
    bash -c "! grep -qxE 'dockerd|containerd|systemd|redis-server|nginx|sshd' <<<'$procs'"
  check "host files hidden" "$MARKER not visible" docker exec "$CA" test ! -e "$MARKER"
  check "no Docker socket" "/var/run/docker.sock, /run/docker.sock absent" \
    docker exec "$CA" sh -c 'test ! -e /var/run/docker.sock && test ! -e /run/docker.sock'
  host_id=$(cat /etc/machine-id 2>/dev/null)
  check "not the host's /etc" "machine-id differs" \
    docker exec "$CA" sh -c "test \"\$(cat /etc/machine-id 2>/dev/null)\" != '$host_id'"
  check "capabilities dropped" "CapEff=0" \
    docker exec -u computer "$CA" sh -c 'grep -q "^CapEff:\s*0000000000000000" /proc/self/status'

  # --- limits ------------------------------------------------------------------------------
  want_mem=$(docker inspect -f '{{.HostConfig.Memory}}' "$CA")
  want_cpu=$(docker inspect -f '{{.HostConfig.NanoCpus}}' "$CA")
  want_pids=$(docker inspect -f '{{.HostConfig.PidsLimit}}' "$CA")
  got_mem=$(docker exec "$CA" cat /sys/fs/cgroup/memory.max)
  got_cpu=$(docker exec "$CA" cat /sys/fs/cgroup/cpu.max)
  got_pids=$(docker exec "$CA" cat /sys/fs/cgroup/pids.max)
  check "memory limit" "memory.max=$got_mem (asked $want_mem)" test "$got_mem" == "$want_mem"
  check "CPU limit" "cpu.max='$got_cpu' (asked $want_cpu ns/s)" \
    test "$(awk '{printf "%d", $1 / $2 * 1e9}' <<<"$got_cpu")" == "$want_cpu"
  check "process limit" "pids.max=$got_pids (asked $want_pids)" test "$got_pids" == "$want_pids"
  vm=$(docker exec "$CA" sh -c 'echo "$(nproc) CPUs, $(awk "/MemTotal/ {print int(\$2/1024)}" /proc/meminfo) MiB, /dev/shm $(df -m /dev/shm | awk "NR==2 {print \$2}") MiB"')
  row INFO "what the computer sees" "$vm"
  shell_mem=$(docker inspect -f '{{.HostConfig.Memory}}' "$SA")
  hog=$(helper run "$OWNER_A" "echo started; python3 -c 'b = bytearray($((shell_mem / 1024 / 1024 + 512)) * 1024 * 1024); print(\"allocated\")'")
  check "memory limit enforced (shell)" "allocating limit + 512 MiB: $(grep -o '"exit_code": [-0-9]*' <<<"$hog")" \
    bash -c "grep -q '\"stdout\": \"started' <<<'$hog' && ! grep -q 'allocated' <<<'$hog'"
  shell_pids=$(docker inspect -f '{{.HostConfig.PidsLimit}}' "$SA")
  forks=$(helper run "$OWNER_A" "python3 -c '
import threading, time
n = 0
try:
    for _ in range($((shell_pids + 200))):
        threading.Thread(target=time.sleep, args=(20,), daemon=True).start(); n += 1
except RuntimeError: pass
print(n)'")
  made=$(grep -o '"stdout": "[0-9]*' <<<"$forks" | grep -o '[0-9]*$')
  check "process limit enforced (shell)" "threads started: ${made:-?} of $((shell_pids + 200)) asked" \
    test "${made:-999999}" -lt "$((shell_pids + 200))"

  # --- what must work ------------------------------------------------------------------------
  chrome=$(docker exec "$CA" ps -eo args= | grep -E '/chrome( |$)' || true)
  check "Chrome runs" "$(grep -c . <<<"$chrome") processes" test -n "$chrome"
  check "Chrome's sandbox is on" "no --no-sandbox; a sandboxed zygote" \
    bash -c "! grep -q -- '--no-sandbox' <<<'$chrome' && grep -- '--type=zygote' <<<'$chrome' | grep -vq -- '--no-zygote-sandbox'"
  nested=$(docker exec "$CA" sh -c 'for p in $(pgrep -f "chrome --type=renderer"); do awk "/^NSpid:/ {print NF - 1}" /proc/$p/status; done | sort -u | tail -1')
  if [[ -n $nested ]]; then
    check "renderers in Chrome's own PID namespace" "NSpid depth $nested" test "$nested" -ge 2
  else
    row SKIP "renderers in Chrome's own PID namespace" "no renderer open yet"
  fi
  desktop=$(helper desktop "$OWNER_A")
  check "noVNC desktop answers" "$desktop" grep -q '"status": 200, "novnc": true' <<<"$desktop"
  ran=$(helper run "$OWNER_A" "echo hello-from-bubblewrap; cat /proc/1/comm")
  check "shell runs a command under bubblewrap" "$(grep -oE '"(exit_code|mode|stderr)": ("[^"]*"|[-0-9]+)' <<<"$ran" | paste -sd' ')" \
    bash -c "grep -q '\"mode\": \"sandbox\"' <<<'$ran' && grep -q '\"exit_code\": 0' <<<'$ran'"
  check "the command ran (through the runtime's route to the shell)" "its output came back" \
    grep -q 'hello-from-bubblewrap' <<<"$ran"
  direct=$(docker exec -u computer "$CA" curl -s -o /dev/null -w '%{http_code}' -X POST \
    -H 'content-type: application/json' -d '{"screen_id":"x","command":"true"}' http://127.0.0.1:8020/terminal/run)
  check "the computer itself runs no command" "POST /terminal/run on the computer: $direct (401 no token / 422 refused)" \
    bash -c "[[ '$direct' == 401 || '$direct' == 422 ]]"

  # --- the firewall, seen working ---------------------------------------------------------------
  drops_after=$(drops)
  check "firewall dropped the computers' packets" "$CHAIN* DROP counters: $drops_before -> $drops_after" \
    test "$drops_after" -gt "$drops_before"

  row INFO "host memory, computer A" "$(host_memory_mb "$CA") (limit $((want_mem / 1048576))MiB)"
  row INFO "host memory, shell A" "$(host_memory_mb "$SA") (limit $((shell_mem / 1048576))MiB)"

  containment
fi

# --- everything else on this host, untouched -------------------------------------------------
if [[ -r $SNAPSHOT ]]; then
  # Same boot: never restarted. After a reboot every container restarts, so then only the
  # same container, running on runc.
  snap_boot=$(sed -n 's/^#boot //p' "$SNAPSHOT")
  same_boot=0
  [[ -n $snap_boot && $snap_boot == "$(cat /proc/sys/kernel/random/boot_id)" ]] && same_boot=1
  while IFS=$'\t' read -r id name runtime started; do
    [[ -n $id && $id != \#* ]] || continue
    now=$(docker inspect -f '{{.State.Running}} {{.HostConfig.Runtime}} {{.State.StartedAt}}' "$id" 2>/dev/null || echo "gone")
    if (( same_boot )); then
      check "untouched: $name" "${id:0:12} $now" test "$now" == "true $runtime $started"
    else
      check "untouched: $name (host rebooted since install)" "${id:0:12} $now" \
        test "${now% *}" == "true $runtime"
    fi
    [[ $runtime == runc ]] || row FAIL "untouched: $name on runc" "it runs on $runtime"
  done <"$SNAPSHOT"
else
  row SKIP "containers from before install untouched" "no $SNAPSHOT (install-runner.sh writes it)"
fi

echo
printf '%-7s | %-62s | %s\n' RESULT CHECK DETAIL
printf '%s\n' "------+----------------------------------------------------------------+------------------------------"
for r in "${ROWS[@]}"; do
  IFS='|' read -r s n d <<<"$r"
  printf '%-7s | %-62s | %s\n' "$s" "${n:0:62}" "$d"
done
echo
if (( FAILED )); then
  echo "FAILED: $(grep -c '^FAIL' < <(printf '%s\n' "${ROWS[@]}")) check(s)."
  exit 1
fi
echo "All checks passed ($(grep -c '^PASS' < <(printf '%s\n' "${ROWS[@]}")) passed, $(grep -c '^SKIP' < <(printf '%s\n' "${ROWS[@]}")) skipped, $(grep -c '^PENDING' < <(printf '%s\n' "${ROWS[@]}")) PENDING (needs KVM host))."
