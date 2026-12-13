#!/usr/bin/env bash
# Kata Containers on this host, so each bot computer and shell can run in a microVM of
# its own (RUNTIME_COMPUTER_DOCKER_RUNTIME=io.containerd.kata.v2): its own kernel, so a
# bot that escapes Chrome's sandbox or bubblewrap lands in a throwaway VM.
#
#   sudo bash scripts/ci/install-kata.sh            # install / check (safe to re-run)
#   sudo KATA_HYPERVISOR=qemu bash scripts/ci/install-kata.sh   # force QEMU
#
# Called by scripts/ci/install-runner.sh. What it does, and what it never does:
#
#   - Installs the official static release, pinned and checksum-verified, into /opt/kata,
#     and links containerd-shim-kata-v2 (and kata-runtime) into /usr/local/bin.
#   - Docker (23+) runs a container under it when asked by its shim name,
#     `--runtime io.containerd.kata.v2`: no daemon.json change, and dockerd is NEVER
#     restarted or reloaded. Docker's default runtime stays runc, so every other
#     container on this host (the other app's) is untouched.
#   - Picks the hypervisor: Cloud Hypervisor (clh, a small Rust microVM monitor that
#     works with Docker's overlayfs through virtio-fs), else QEMU. Not Firecracker: it
#     needs the devmapper snapshotter, which Docker does not use.
#   - Writes /etc/kata-containers/configuration.toml (the shim reads it first) from that
#     hypervisor's default, with a smaller base VM (KATA_BASE_MEMORY_MB): the container's
#     own memory limit is added on top of it.
#   - Refuses without a usable /dev/kvm, runs `kata-runtime check`, and proves a
#     container gets a kernel of its own, and that it resolves a name on a network of
#     its own with the computers' resolv.conf mounted, as a computer does (Docker's
#     127.0.0.11 answers nothing inside the VM).
set -euo pipefail

KATA_VERSION=${KATA_VERSION:-3.32.0}
# sha256 of kata-static-$KATA_VERSION-<arch>.tar.zst, as GitHub publishes it for the
# release's assets. Change both together.
declare -A KATA_SHA256=(
  [amd64]=1449ecea50bd91fa73a94648db195d18950fe869ba4b1f12d05f55f1fa7c1b01
  [arm64]=8736c054d9223974735394f822000823baef509e1c33405ec798240fa9b6e4b5
)
KATA_BASE_MEMORY_MB=${KATA_BASE_MEMORY_MB:-512}
KATA_HYPERVISOR=${KATA_HYPERVISOR:-}   # clh | qemu; empty: clh, else qemu
RUNTIME=io.containerd.kata.v2
TEST_IMAGE=${KATA_TEST_IMAGE:-alpine:3.20}
# The computers' resolv.conf (scripts/ci/install-runner.sh writes it first).
RESOLV_CONF=${ORGBOTS_RESOLV_CONF:-/etc/orgbots/resolv.conf}
PREFIX=/opt/kata
DEFAULTS=$PREFIX/share/defaults/kata-containers
CONFIG_DIR=/etc/kata-containers
STAMP=$PREFIX/.orgbots-version

log() { printf '==> kata: %s\n' "$*"; }
die() { printf 'ERROR: kata: %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo"
command -v docker >/dev/null || die "Docker is not installed"

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) die "unsupported CPU architecture $(uname -m)" ;;
esac

# --- preflight: hardware virtualization --------------------------------------------------
preflight() {
  [[ -e /dev/kvm ]] || die "/dev/kvm does not exist: this machine has no KVM (bare metal with VT-x/AMD-V on, or a VM with nested virtualization). See docs/DEPLOY.md."
  [[ -c /dev/kvm ]] || die "/dev/kvm is not a character device"
  # Opening it is what a VMM does; a node that exists but refuses (no module, or a
  # hypervisor holding VT-x) fails here rather than at the first computer.
  if ! python3 -c 'import os; os.close(os.open("/dev/kvm", os.O_RDWR))' 2>/dev/null; then
    die "/dev/kvm exists but cannot be opened read-write"
  fi
  log "/dev/kvm is usable"
}

# --- the release -----------------------------------------------------------------------
install_release() {
  if [[ -x $PREFIX/bin/containerd-shim-kata-v2 && "$(cat "$STAMP" 2>/dev/null)" == "$KATA_VERSION" ]]; then
    log "Kata $KATA_VERSION is already in $PREFIX"
    return
  fi
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get install -y zstd curl >/dev/null
  local sum=${KATA_SHA256[$arch]} work tarball
  work=$(mktemp -d)
  # shellcheck disable=SC2064  # expand now: $work is local
  trap "rm -rf '$work'" RETURN
  tarball=$work/kata-static-$KATA_VERSION-$arch.tar.zst
  log "Downloading Kata $KATA_VERSION ($arch)"
  curl -fsSL --retry 3 -o "$tarball" \
    "https://github.com/kata-containers/kata-containers/releases/download/$KATA_VERSION/kata-static-$KATA_VERSION-$arch.tar.zst"
  echo "$sum  $tarball" | sha256sum -c - >/dev/null || die "checksum mismatch for $tarball"
  log "Checksum verified ($sum)"
  # The tarball holds ./opt/kata/...: unpacked aside, then swapped in, so a computer VM
  # already running keeps its files and a failed unpack leaves the old install.
  mkdir -p "$work/root"
  tar --zstd -xf "$tarball" -C "$work/root"
  [[ -x $work/root$PREFIX/bin/containerd-shim-kata-v2 ]] || die "the release has no containerd-shim-kata-v2"
  echo "$KATA_VERSION" >"$work/root$PREFIX/.orgbots-version"
  rm -rf "$PREFIX.old"
  [[ -d $PREFIX ]] && mv "$PREFIX" "$PREFIX.old"
  mv "$work/root$PREFIX" "$PREFIX"
  rm -rf "$PREFIX.old"
  log "Installed in $PREFIX"
}

link_binaries() {
  ln -sfn "$PREFIX/bin/containerd-shim-kata-v2" /usr/local/bin/containerd-shim-kata-v2
  ln -sfn "$PREFIX/bin/kata-runtime" /usr/local/bin/kata-runtime
  ln -sfn "$PREFIX/bin/kata-collect-data.sh" /usr/local/bin/kata-collect-data.sh
}

# --- the hypervisor and its configuration -------------------------------------------------
write_config() {
  local hv=$1 source=$DEFAULTS/configuration-$1.toml target=$CONFIG_DIR/configuration.toml tmp
  [[ -f $source ]] || die "no $source"
  install -d -m 0755 "$CONFIG_DIR"
  tmp=$(mktemp "$CONFIG_DIR/.configuration.XXXXXX")
  {
    echo "# Written by orgbots scripts/ci/install-kata.sh from $source"
    echo "# (Kata $KATA_VERSION, hypervisor $hv). Re-run that script instead of editing."
    sed -E "s/^default_memory = .*/default_memory = $KATA_BASE_MEMORY_MB/" "$source"
  } >"$tmp"
  grep -q "^default_memory = $KATA_BASE_MEMORY_MB\$" "$tmp" || die "could not set default_memory in $source"
  chmod 0644 "$tmp"
  mv "$tmp" "$target"
}

runtime_check() {
  kata-runtime --config "$DEFAULTS/configuration-$1.toml" check --no-network-checks
}

# A container under Kata must boot a kernel that is not the host's.
smoke() {
  local guest host
  host=$(uname -r)
  docker image inspect "$TEST_IMAGE" >/dev/null 2>&1 || docker pull -q "$TEST_IMAGE" >/dev/null
  guest=$(timeout 120 docker run --rm --runtime "$RUNTIME" "$TEST_IMAGE" uname -r) || return 1
  if [[ -z $guest || $guest == "$host" ]]; then
    echo "kata: the container saw kernel '$guest', the host's is '$host'" >&2
    return 1
  fi
  log "smoke test: host kernel $host, Kata guest kernel $guest"
}

# Under Kata the VM's default route arrives a moment after the container starts (Docker
# sets the network up as it starts, and Kata plugs it in after): a lookup made at once
# finds "Network unreachable". So wait for the route, up to 30s, then look the name up.
# shellcheck disable=SC2016  # expanded by the container's shell, not this one
KATA_DNS_PROBE='i=0; until ip -4 route | grep -q "^default"; do i=$((i + 1)); if [ "$i" -ge 30 ]; then echo "no default route after 30s:"; ip -4 route; exit 1; fi; sleep 1; done; nslookup example.com'

# A container under Kata, on a network of its own (where Docker writes 127.0.0.11 into
# its resolv.conf), with the computers' resolv.conf mounted, must resolve a name.
dns_smoke() {
  local net=orgbots-kata-dns-check resolv=$RESOLV_CONF tmp="" said
  if [[ ! -r $resolv ]]; then
    # Run by itself, before install-runner.sh wrote one: its default resolvers.
    tmp=$(mktemp)
    printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\noptions ndots:0 timeout:2 attempts:2\n' >"$tmp"
    chmod 0644 "$tmp"
    resolv=$tmp
    log "no $RESOLV_CONF yet: trying with 1.1.1.1 and 8.8.8.8"
  fi
  docker network rm "$net" >/dev/null 2>&1 || true
  docker network create --label orgbots.check=kata-dns "$net" >/dev/null || return 1
  said=$(timeout 120 docker run --rm --runtime "$RUNTIME" --network "$net" \
    -v "$resolv:/etc/resolv.conf:ro" "$TEST_IMAGE" sh -c "$KATA_DNS_PROBE" 2>&1)
  docker network rm "$net" >/dev/null 2>&1 || true
  [[ -n $tmp ]] && rm -f "$tmp"
  if ! grep -qE '^Address: [0-9a-f.:]+$' <<<"$(sed -n '/^Name:/,$p' <<<"$said")"; then
    echo "kata: a container on a network of its own, with $resolv mounted, could not resolve example.com:" >&2
    echo "$said" >&2
    return 1
  fi
  log "smoke test: example.com resolves under Kata on a network of its own ($resolv)"
}

choose_hypervisor() {
  local candidates=(clh qemu) hv
  [[ -n $KATA_HYPERVISOR ]] && candidates=("$KATA_HYPERVISOR")
  for hv in "${candidates[@]}"; do
    log "trying hypervisor: $hv"
    if ! runtime_check "$hv"; then
      log "kata-runtime check failed for $hv"
      continue
    fi
    write_config "$hv"
    if smoke; then
      log "using $hv ($CONFIG_DIR/configuration.toml)"
      return 0
    fi
    log "a container did not start under $hv"
  done
  rm -f "$CONFIG_DIR/configuration.toml"
  die "no hypervisor worked (tried: ${candidates[*]}); see: journalctl -t kata, kata-collect-data.sh"
}

preflight
install_release
link_binaries
choose_hypervisor
dns_smoke || die "names do not resolve under Kata; check $RESOLV_CONF (ORGBOTS_COMPUTER_DNS) and the computers' firewall"
log "Docker's default runtime is still $(docker info --format '{{.DefaultRuntime}}'); only containers asked for $RUNTIME use Kata."
