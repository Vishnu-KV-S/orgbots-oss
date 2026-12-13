#!/usr/bin/env bash
# The host's firewall for the bots' computers: they reach the internet, and nothing of
# ours. Run as root on the Linux host Docker runs on, once per boot (a systemd unit, see
# below), and again whenever RUNTIME_COMPUTER_SUBNETS changes.
#
#   sudo scripts/computer-firewall.sh install   add the rules (again: replaces them)
#   sudo scripts/computer-firewall.sh remove    take them away
#   sudo scripts/computer-firewall.sh status    show them
#   sudo scripts/computer-firewall.sh verify    exit 0 only if every rule is in place,
#                                               ORGBOTS_BLOCKED_HOSTS' entries included
#   scripts/computer-firewall.sh check          try, from a computer's range, to reach
#                                               the host and a private address
#
# Every computer and shell sit on a network of their own, made from one
# range (RUNTIME_COMPUTER_SUBNETS, 10.213.0.0/16 by default; runtime.gateway.computers).
# Docker already keeps one such network from another. What it does not stop is a
# container reaching *out* to a private address — another machine on the host's
# network, a cloud's metadata service (169.254.169.254), a database — or to the host
# itself, where anything listening on all addresses answers. A bot's command could
# otherwise do exactly that. These rules drop, for traffic from that range:
#
#   - to any private, link-local, loopback or reserved address  (FORWARD: DOCKER-USER)
#   - to the host itself, on any of its addresses                (INPUT)
#   - to each of ORGBOTS_BLOCKED_HOSTS: public addresses of your other servers, as IPs,
#     CIDRs or hostnames (resolved when the rules are installed), comma or space
#     separated                                                   (FORWARD: DOCKER-USER)
#
# And, so no bot can get this server's address blocklisted or starve its connection,
# for what a computer sends to the internet (each a setting in /etc/orgbots/env; empty or
# 0 leaves that rule out):
#
#   ORGBOTS_SMTP_PORTS        25,465,587,2525  mail ports: reset (email connectors run in
#                                              the orgbots container, not a computer)
#   ORGBOTS_BLOCKED_PORTS     3333,4444,5555,7777,14444,45700  mining pools' ports: reset
#   ORGBOTS_NEW_CONN_RATE     20/sec   new connections per computer, past a burst of
#   ORGBOTS_NEW_CONN_BURST    100      this many: dropped (a flood or a scan stalls)
#   ORGBOTS_MAX_CONNECTIONS   300      open TCP connections per computer: past it, reset
#   ORGBOTS_UPLOAD_RATE       4mb/s    bytes per second each computer may send, after a
#   ORGBOTS_UPLOAD_BURST      16mb     burst of this many (iptables' hashlimit: mb = MiB)
#   ORGBOTS_DOWNLOAD_RATE     8mb/s    and receive, after a burst of
#   ORGBOTS_DOWNLOAD_BURST    32mb
#   ORGBOTS_COMPUTER_DNS      1.1.1.1,8.8.8.8  the computers' public resolvers (under
#                                              Kata, /etc/orgbots/resolv.conf): port 53
#                                              to them is not held to the new-connection
#                                              rate (a heavy page makes many lookups)
#
# Every limit is per computer (per source address): one owner's flood or download does
# not slow another's. The upload cap comes before the rule that lets replies through, so
# it holds for every packet; the download cap is a chain of its own for traffic to the
# range (ORGBOTS-COMPUTERS-DL).
#
# Under Kata (RUNTIME_COMPUTER_DOCKER_RUNTIME) each computer is a VM, but its traffic
# still leaves through its container's veth onto the Docker bridge with the container's
# address, so these same rules hold it.
#
# Every `install` (the unit's start and reload, and so the hourly refresh) ends with a
# `verify`, and writes its result to /run/orgbots-firewall/status (ORGBOTS_FIREWALL_STATUS
# _DIR), readable by the orgbots-deploy group: scripts/ci/deploy.sh's preflight reads it,
# since that user cannot read iptables. It says "installing" from the moment an install
# starts, so one that dies half-way never leaves an old "ok" behind; `remove` says
# "removed".
#
# Replies to connections a computer made to the internet are not affected. DNS: under
# runc, Docker's resolver answers inside each container and asks upstream from the host,
# not from the range. Under Kata nothing answers Docker's 127.0.0.11 inside the VM, so
# each computer asks ORGBOTS_COMPUTER_DNS itself, from the range: those (public) addresses
# on port 53 skip the new-connection rate, after the private drops, so a private
# address named there is still dropped.
#
# Needs Docker's iptables firewall (the default; not `"firewall-backend": "nftables"`),
# whose DOCKER-USER chain is the one Docker leaves to the operator. Rules do not survive
# a reboot on their own; a unit that runs this after Docker starts:
#
#   [Unit]
#   Description=Orgbots computers' firewall
#   After=docker.service
#   Requires=docker.service
#   [Service]
#   Type=oneshot
#   ExecStart=/opt/orgbots/scripts/computer-firewall.sh install
#   RemainAfterExit=yes
#   [Install]
#   WantedBy=multi-user.target
set -euo pipefail
cd "$(dirname "$0")/.."

range="${RUNTIME_COMPUTER_SUBNETS:-}"
if [[ -z "$range" && -f .env ]]; then
  range="$(sed -n 's/^RUNTIME_COMPUTER_SUBNETS=//p' .env | tail -1)"
fi
range="${range:-10.213.0.0/16}"
blocked="${ORGBOTS_BLOCKED_HOSTS:-}"
if [[ -z "$blocked" && -f .env ]]; then
  blocked="$(sed -n 's/^ORGBOTS_BLOCKED_HOSTS=//p' .env | tail -1)"
fi

# Network-abuse limits (see above). `${VAR-default}`: set but empty turns a rule off.
SMTP_PORTS=${ORGBOTS_SMTP_PORTS-25,465,587,2525}
BLOCKED_PORTS=${ORGBOTS_BLOCKED_PORTS-3333,4444,5555,7777,14444,45700}
NEW_RATE=${ORGBOTS_NEW_CONN_RATE-20/sec}
NEW_BURST=${ORGBOTS_NEW_CONN_BURST:-100}
MAX_CONNS=${ORGBOTS_MAX_CONNECTIONS-300}
UP_RATE=${ORGBOTS_UPLOAD_RATE-4mb/s}
UP_BURST=${ORGBOTS_UPLOAD_BURST:-16mb}
DOWN_RATE=${ORGBOTS_DOWNLOAD_RATE-8mb/s}
DOWN_BURST=${ORGBOTS_DOWNLOAD_BURST:-32mb}
DNS_SERVERS=${ORGBOTS_COMPUTER_DNS:-1.1.1.1,8.8.8.8}
# Its IPv4 addresses, one a word (install-runner.sh refuses any other entry).
dns_addresses() {
  local addr
  for addr in ${DNS_SERVERS//,/ }; do
    [[ $addr =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && echo "$addr"
  done
}

CHAIN=ORGBOTS-COMPUTERS
STATUS_DIR=${ORGBOTS_FIREWALL_STATUS_DIR:-/run/orgbots-firewall}
STATUS_GROUP=${ORGBOTS_FIREWALL_STATUS_GROUP:-orgbots-deploy}
PRIVATE=(
  0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
  192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24
  203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
)

ipt() { iptables -w "$@"; }

# A hashlimit table's name (at most 15 characters) that changes with its settings: the
# kernel keeps one table per name, with the settings it was first made with, so a
# changed rate gets a table of its own rather than silently keeping the old one.
hl_name() {  # KIND SETTINGS...
  echo "ob$1-$(printf '%s ' "${@:2}" | sha256sum | cut -c1-8)"
}

on() { [[ -n $1 && $1 != 0 && $1 != off ]]; }

# Each entry of ORGBOTS_BLOCKED_HOSTS as "entry address" lines in BLOCKED_LINES: an IP
# or CIDR as it is, a hostname as each IPv4 address it resolves to now. An entry that
# resolves to nothing keeps the addresses the chain in place already drops for it, so a
# brief DNS failure during a refresh never lifts a block; it is said (stderr) and makes
# `install` fail once the rest is in place. Run in this shell, never a subshell, so
# `unresolved` reaches `install`.
unresolved=0
BLOCKED_LINES=()
blocked_addresses() {
  local entry addr found current
  current=$(ipt -S "$CHAIN" 2>/dev/null || true)
  BLOCKED_LINES=()
  for entry in ${blocked//,/ }; do
    if [[ $entry =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]]; then
      BLOCKED_LINES+=("$entry $entry")
      continue
    fi
    found=0
    while read -r addr; do
      [[ -n $addr ]] || continue
      BLOCKED_LINES+=("$entry $addr")
      found=1
    done < <(getent ahostsv4 "$entry" 2>/dev/null | awk '{print $1}' | sort -u)
    if (( ! found )); then
      unresolved=1
      while read -r addr; do
        [[ -n $addr ]] || continue
        BLOCKED_LINES+=("$entry $addr")
        found=1
      done < <(grep -F -e "orgbots-blocked:$entry\"" -e "orgbots-blocked:$entry " <<<"$current" \
        | sed -n 's/.* -d \([^ ]*\) .*/\1/p' | sort -u)
      if (( found )); then
        echo "computer-firewall: WARNING: $entry (ORGBOTS_BLOCKED_HOSTS) resolves to nothing; keeping the addresses it was blocked at" >&2
      else
        echo "computer-firewall: WARNING: $entry (ORGBOTS_BLOCKED_HOSTS) resolves to nothing" >&2
      fi
    fi
  done
}

# The status file deploy.sh reads: RESULT (ok, failed, installing, removed), when, the
# range and blocked hosts it is for, and what `verify` said. Written aside, then renamed,
# so a reader never sees half of one; root's, readable by STATUS_GROUP.
write_status() {  # RESULT DETAIL
  local group=root tmp
  getent group "$STATUS_GROUP" >/dev/null && group=$STATUS_GROUP
  # `command`: this script's own `install` is a function.
  command install -d -o root -g "$group" -m 0750 "$STATUS_DIR"
  tmp=$(mktemp "$STATUS_DIR/.status.XXXXXX")
  {
    echo "result=$1"
    echo "time=$(date +%s)"
    echo "range=$range"
    echo "blocked=$blocked"
    echo "dns=$DNS_SERVERS"
    echo "---"
    printf '%s\n' "$2"
  } >"$tmp"
  chown "root:$group" "$tmp"
  chmod 0640 "$tmp"
  mv -f "$tmp" "$STATUS_DIR/status"
}

# Every rule in `chain` that jumps to `target`, deleted (whatever range it was for).
drop_jumps() {
  local chain=$1 target=$2 rule
  while read -r rule; do
    [[ -n $rule ]] || continue
    # shellcheck disable=SC2086  # the rule's own words
    ipt -D ${rule#-A } || true
  done < <(ipt -S "$chain" 2>/dev/null | grep -E -- "-j $target\$" || true)
}

remove() {
  local c
  write_status removed "the rules were taken away (computer-firewall.sh remove)"
  for c in "$CHAIN" "$CHAIN-HOST" "$CHAIN-DL" "$CHAIN.new" "$CHAIN-HOST.new" "$CHAIN-DL.new"; do
    drop_jumps DOCKER-USER "$c"
    drop_jumps INPUT "$c"
  done
  for c in "$CHAIN" "$CHAIN-HOST" "$CHAIN-DL" "$CHAIN.new" "$CHAIN-HOST.new" "$CHAIN-DL.new"; do
    ipt -F "$c" 2>/dev/null || true
    ipt -X "$c" 2>/dev/null || true
  done
}

# Built aside (`.new`), jumped to, and only then the old chains go and the new ones take
# their names: a computer is never without these rules, even while they are replaced.
install() {
  write_status installing "an install started and has not finished"
  if ! ipt -L DOCKER-USER -n >/dev/null 2>&1; then
    echo "computer-firewall: no DOCKER-USER chain: is Docker running, on its iptables firewall?" >&2
    write_status failed "no DOCKER-USER chain: is Docker running, on its iptables firewall?"
    exit 1
  fi
  local new="$CHAIN.new" newhost="$CHAIN-HOST.new" newdl="$CHAIN-DL.new" entry addr c line
  # Resolved before anything changes, and from the chain still in place.
  blocked_addresses
  for c in "$new" "$newhost" "$newdl"; do
    drop_jumps DOCKER-USER "$c"
    drop_jumps INPUT "$c"
    ipt -F "$c" 2>/dev/null || true
    ipt -X "$c" 2>/dev/null || true
  done
  # Out of the range, to anything private or blocked: dropped. Replies to what a
  # computer started come back through Docker's own rules, before these see them.
  ipt -N "$new"
  # Upload: every packet a computer sends counts, so before replies are let through.
  if on "$UP_RATE"; then
    ipt -A "$new" -m hashlimit --hashlimit-name "$(hl_name u "$UP_RATE" "$UP_BURST")" \
      --hashlimit-mode srcip --hashlimit-above "$UP_RATE" --hashlimit-burst "$UP_BURST" \
      -m comment --comment orgbots-upload -j DROP
  fi
  ipt -A "$new" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
  for line in ${BLOCKED_LINES[@]+"${BLOCKED_LINES[@]}"}; do
    read -r entry addr <<<"$line"
    ipt -A "$new" -d "$addr" -m comment --comment "orgbots-blocked:$entry" -j DROP
  done
  for net in "${PRIVATE[@]}"; do
    ipt -A "$new" -d "$net" -j DROP
  done
  # To the internet: no mail, no mining pools, no floods, no connection hoarding.
  if on "$SMTP_PORTS"; then
    ipt -A "$new" -p tcp -m multiport --dports "$SMTP_PORTS" \
      -m comment --comment orgbots-smtp -j REJECT --reject-with tcp-reset
  fi
  if on "$BLOCKED_PORTS"; then
    ipt -A "$new" -p tcp -m multiport --dports "$BLOCKED_PORTS" \
      -m comment --comment orgbots-ports -j REJECT --reject-with tcp-reset
  fi
  # Before the resolvers' exemption, so TCP to port 53 is held to it too.
  if on "$MAX_CONNS"; then
    ipt -A "$new" -p tcp --syn -m connlimit --connlimit-above "$MAX_CONNS" --connlimit-mask 32 \
      -m comment --comment orgbots-max-conns -j REJECT --reject-with tcp-reset
  fi
  # The computers' own resolvers (under Kata): every lookup a new UDP "connection", so
  # not counted against the new-connection rate. After the private drops and the
  # connection cap.
  for addr in $(dns_addresses); do
    for proto in udp tcp; do
      ipt -A "$new" -d "$addr" -p "$proto" --dport 53 -m comment --comment orgbots-dns -j RETURN
    done
  done
  if on "$NEW_RATE"; then
    ipt -A "$new" -m conntrack --ctstate NEW -m hashlimit \
      --hashlimit-name "$(hl_name n "$NEW_RATE" "$NEW_BURST")" --hashlimit-mode srcip \
      --hashlimit-above "$NEW_RATE" --hashlimit-burst "$NEW_BURST" \
      -m comment --comment orgbots-new-rate -j DROP
  fi
  ipt -A "$new" -j RETURN
  # Download: what comes back to each computer, whatever connection it belongs to.
  ipt -N "$newdl"
  if on "$DOWN_RATE"; then
    ipt -A "$newdl" -m hashlimit --hashlimit-name "$(hl_name d "$DOWN_RATE" "$DOWN_BURST")" \
      --hashlimit-mode dstip --hashlimit-above "$DOWN_RATE" --hashlimit-burst "$DOWN_BURST" \
      -m comment --comment orgbots-download -j DROP
  fi
  ipt -A "$newdl" -j RETURN
  # Out of the range, to the host itself: dropped, whatever port, whatever address.
  ipt -N "$newhost"
  ipt -A "$newhost" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
  ipt -A "$newhost" -j DROP

  ipt -I DOCKER-USER -s "$range" -j "$new"
  ipt -I DOCKER-USER -d "$range" -j "$newdl"
  ipt -I INPUT -s "$range" -j "$newhost"
  for c in "$CHAIN" "$CHAIN-HOST" "$CHAIN-DL"; do
    drop_jumps DOCKER-USER "$c"
    drop_jumps INPUT "$c"
    ipt -F "$c" 2>/dev/null || true
    ipt -X "$c" 2>/dev/null || true
  done
  ipt -E "$new" "$CHAIN"
  ipt -E "$newhost" "$CHAIN-HOST"
  ipt -E "$newdl" "$CHAIN-DL"
  echo "computer-firewall: $range reaches the internet and nothing private, nor this host${blocked:+, nor $blocked}"
  # What deploy.sh's preflight goes by: every rule checked, now that they are in place.
  local said
  if said=$(verify 2>&1); then
    (( unresolved )) && said+=$'\n'"note: some ORGBOTS_BLOCKED_HOSTS did not resolve; their last addresses are kept"
    write_status ok "$said"
  else
    write_status failed "$said"
    echo "$said" >&2
    exit 1
  fi
  if (( unresolved )); then
    echo "computer-firewall: some ORGBOTS_BLOCKED_HOSTS did not resolve; fix them and run install again" >&2
    exit 3
  fi
}

# Every rule `install` makes, present: for scripts/ci/deploy.sh's preflight.
verify() {
  local ok=1 entry forward input mine host
  forward=$(ipt -S DOCKER-USER 2>/dev/null || true)
  input=$(ipt -S INPUT 2>/dev/null || true)
  mine=$(ipt -S "$CHAIN" 2>/dev/null || true)
  host=$(ipt -S "$CHAIN-HOST" 2>/dev/null || true)
  grep -qxF -- "-A DOCKER-USER -s $range -j $CHAIN" <<<"$forward" \
    || { echo "computer-firewall: DOCKER-USER does not send $range to $CHAIN" >&2; ok=0; }
  grep -qxF -- "-A INPUT -s $range -j $CHAIN-HOST" <<<"$input" \
    || { echo "computer-firewall: INPUT does not send $range to $CHAIN-HOST" >&2; ok=0; }
  grep -qxF -- "-A $CHAIN -d 10.0.0.0/8 -j DROP" <<<"$mine" \
    || { echo "computer-firewall: $CHAIN does not drop private addresses" >&2; ok=0; }
  grep -qxF -- "-A $CHAIN-HOST -j DROP" <<<"$host" \
    || { echo "computer-firewall: $CHAIN-HOST does not drop traffic to this host" >&2; ok=0; }
  grep -qxF -- "-A DOCKER-USER -d $range -j $CHAIN-DL" <<<"$forward" \
    || { echo "computer-firewall: DOCKER-USER does not send traffic to $range to $CHAIN-DL" >&2; ok=0; }
  local setting comment
  while read -r comment setting; do
    on "$setting" || continue
    grep -qE -- "--comment \"?$comment\"? " <<<"$mine" \
      || { echo "computer-firewall: $CHAIN has no $comment rule" >&2; ok=0; }
  done <<EOF2
orgbots-smtp $SMTP_PORTS
orgbots-ports $BLOCKED_PORTS
orgbots-new-rate $NEW_RATE
orgbots-max-conns $MAX_CONNS
orgbots-upload $UP_RATE
EOF2
  if on "$DOWN_RATE"; then
    grep -qE -- '--comment "?orgbots-download"? ' <<<"$(ipt -S "$CHAIN-DL" 2>/dev/null || true)" \
      || { echo "computer-firewall: $CHAIN-DL has no download cap" >&2; ok=0; }
  fi
  # The resolvers' exemption, each before the new-connection rate.
  local dns_line rate_line addr proto
  rate_line=$(grep -nE -- '--comment "?orgbots-new-rate"? ' <<<"$mine" | head -1 | cut -d: -f1)
  for addr in $(dns_addresses); do
    for proto in udp tcp; do
      dns_line=$(grep -nE -- "^-A $CHAIN -d $addr/32 -p $proto -m $proto --dport 53 -m comment --comment \"?orgbots-dns\"? -j RETURN\$" <<<"$mine" | head -1 | cut -d: -f1)
      if [[ -z $dns_line ]]; then
        echo "computer-firewall: $CHAIN does not let $proto/53 to $addr (ORGBOTS_COMPUTER_DNS) past the new-connection rate" >&2; ok=0
      elif [[ -n $rate_line ]] && (( dns_line > rate_line )); then
        echo "computer-firewall: $CHAIN checks the new-connection rate before $proto/53 to $addr (ORGBOTS_COMPUTER_DNS)" >&2; ok=0
      fi
    done
  done
  for entry in ${blocked//,/ }; do
    # iptables quotes the comment ("orgbots-blocked:x"); older ones leave it bare.
    grep -qF -e "orgbots-blocked:$entry\"" -e "orgbots-blocked:$entry " <<<"$mine" \
      || { echo "computer-firewall: $entry (ORGBOTS_BLOCKED_HOSTS) is not blocked" >&2; ok=0; }
  done
  (( ok )) && echo "computer-firewall: every rule is in place for $range"
  (( ok ))
}

status() {
  ipt -S "$CHAIN" 2>/dev/null || echo "no $CHAIN chain"
  ipt -S "$CHAIN-HOST" 2>/dev/null || echo "no $CHAIN-HOST chain"
  ipt -S "$CHAIN-DL" 2>/dev/null || echo "no $CHAIN-DL chain"
  ipt -S DOCKER-USER | grep -- "$CHAIN" || echo "DOCKER-USER does not send $range here"
  ipt -S INPUT | grep -- "$CHAIN" || echo "INPUT does not send $range here"
}

# From a throwaway network in the range: the host (the network's gateway) and the cloud
# metadata address must not answer; the internet must.
check() {
  local net=orgbots-firewall-check subnet gateway
  subnet="$(python3 - "$range" <<'PY'
import ipaddress, sys
print(list(ipaddress.ip_network(sys.argv[1]).subnets(new_prefix=28))[-1])
PY
)"
  docker network rm "$net" >/dev/null 2>&1 || true
  docker network create --subnet "$subnet" "$net" >/dev/null
  gateway="$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$net")"
  local image="${RUNTIME_COMPUTER_IMAGE:-agent-org-runtime/computer}" failed=0
  try() {
    docker run --rm --network "$net" --entrypoint bash "$image" -c \
      "timeout 4 bash -c '</dev/tcp/$1/$2' 2>/dev/null && echo open || echo closed"
  }
  for target in "$gateway 22" "$gateway 2375" "169.254.169.254 80"; do
    # shellcheck disable=SC2086
    if [[ "$(try $target)" == open ]]; then
      echo "computer-firewall: FAIL: $target answers a computer" >&2
      failed=1
    else
      echo "computer-firewall: ok: $target does not answer"
    fi
  done
  if [[ "$(try 1.1.1.1 443)" == open ]]; then
    echo "computer-firewall: ok: the internet answers"
  else
    echo "computer-firewall: WARNING: the internet does not answer either" >&2
  fi
  # Names, the way a computer under Kata looks them up: straight to ORGBOTS_COMPUTER_DNS
  # from the range, 150 in a row (past the new-connection burst), every one answered.
  local resolv=${RUNTIME_COMPUTER_RESOLV_CONF:-/etc/orgbots/resolv.conf} missed
  if [[ -r $resolv ]]; then
    missed=$(docker run --rm --network "$net" -v "$resolv:/etc/resolv.conf:ro" --entrypoint bash "$image" -c \
      'n=0; for _ in $(seq 150); do getent hosts example.com >/dev/null || n=$((n + 1)); done; echo $n')
    if [[ $missed == 0 ]]; then
      echo "computer-firewall: ok: 150 lookups in a row through $resolv all answered"
    else
      echo "computer-firewall: FAIL: ${missed:-every one} of 150 lookups through $resolv went unanswered" >&2
      failed=1
    fi
  else
    echo "computer-firewall: no $resolv: the resolvers' lookups were not tried"
  fi
  docker network rm "$net" >/dev/null
  return "$failed"
}

case "${1:-status}" in
  install) install ;;
  remove) remove ;;
  status) status ;;
  verify) verify ;;
  check) check ;;
  *)
    echo "usage: $0 install | remove | status | verify | check" >&2
    exit 2
    ;;
esac
