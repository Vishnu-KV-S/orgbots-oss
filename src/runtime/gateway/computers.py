"""Each person's computer — their own machine, started for them, reached only by us.

Every bot works on a computer (`runtime.computer`, `docker/computer`): a Linux desktop
with Chrome, the service the runtime drives it through, and a shell container beside it
where its commands run. Everything that talks to a computer — the browser and terminal
tools, a person's live view and controls, the whole desktop, the status page — asks this
module for its owner's, and gets one nobody else's can reach.

**Whose.** A computer belongs to an owner (`owner_key`), the same key as a bot's browser
profile (`domain.members.computer_profile`), the way a hosted bot service gives each
user one computer that all their bots share:

- `m-{member}` — a person's: every bot they own and keep private works on it, and the
  desktop they open is it. Nobody else in their organization reaches it.
- `t-{team}` — a team's: a bot its owner shared with the team (and its helpers) works
  on the team's computer, so sharing a bot never shares the owner's logins or files.
- `o-{organization}` — an organization's own: without members (one person), or for a
  bot that has no owner.

Each owner gets, started on first use through the Docker socket:

- `{prefix}-computer-{owner}` (Chrome, the desktop, the service) and `{prefix}-shell-{owner}`
  (its bots' commands), with volumes of their own for its profiles and files. Nothing
  of another owner's is mounted in.
- A network of its own for each, from one address range (`computer_subnets`), with no
  published port: nothing on another network can reach either container (Docker
  drops traffic between bridge networks to a port that is not published). The range
  is one an operator's firewall drops to private addresses and the host
  (`scripts/computer-firewall.sh`), so a bot's command reaches the internet and
  nothing of ours — not the database, not the runtime, not a cloud's metadata service.
- No port at all: the runtime reaches the service, its desktop and its screen through
  `docker exec` (`computer_link`), which only the holder of the Docker socket can do.
  Inside, the service and the desktop listen on loopback, and answer loopback only.
  A bot's command goes the same way, straight to the shell's socket (`_ShellRoute`):
  the two containers share no socket and no network, so they can be two VMs.
- Optionally, each its own microVM (`computer_docker_runtime`, Kata Containers): its
  own kernel, so an escape from Chrome's sandbox or bubblewrap ends in a throwaway VM.
  Everything below holds inside it; what Kata does not apply is in docs/DEPLOY.md.
- A token of its own (`token_for`): an HMAC of the runtime's `RUNTIME_COMPUTER_TOKEN`
  and the owner, asked of every call besides — so the runtime stores nothing, and one
  computer's token opens no other.
- Hardened the way OpenMausBot runs its desktops: every capability dropped, no new
  privileges, private IPC and cgroup namespaces, memory, CPU and process limits. A
  container is checked against that before it is used (`_hardened`), and one that is
  not — or that runs an older image and is stopped or broken — is recreated. Its
  volumes are kept, so its logins survive.
- Stopped, never removed, when nobody has used it for `computer_idle_stop_s`
  (`stop_idle`, from the API's lifespan): the next bot to need it starts it again, with
  its logins and files as they were. A person on its desktop counts as use. It does not
  restart by itself when Docker does (after a reboot, say): it starts when needed.
- At most `computer_max_running` run at once. Starting one more first stops the one
  idle longest, and refuses (try again later) when every one is in use.

Web Bot Auth: every computer signs with one key, derived from the
runtime's token (`signing_seed`), so the one key list the runtime publishes holds for
all of them.
"""

from __future__ import annotations

import asyncio
import contextlib
import hashlib
import hmac
import ipaddress
import json
import os
import re
import time
import uuid
from collections.abc import AsyncIterator, Awaitable, Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Protocol

import httpx

from runtime.gateway import computer_link
from runtime.observability.logging import get_logger
from runtime.settings import Settings

log = get_logger("gateway.computers")

PORT = 8020
"""The service's port, inside the computer (loopback)."""
DESKTOP_PORT = 6080
"""noVNC's page and scripts, inside the computer (loopback)."""
SCREEN_PORT = 5901
"""The desktop's VNC screen, inside the computer (loopback)."""

SPEC = "8"
"""The shape of the containers this module makes. A container labelled with another is
recreated (once stopped): change it when the container's configuration changes."""

ROLE = "orgbots.computer.role"
OWNER = "orgbots.computer.owner"
PREFIX = "orgbots.computer.prefix"
SPEC_LABEL = "orgbots.computer.spec"

SHELL_SOCKET = "/run/shell/shell.sock"
"""The shell's service, inside the shell (on a tmpfs of its own)."""

SUBNET_PREFIX = 28
"""Each network's size: one container, its gateway, room to spare."""

POLICY_DIR = "/etc/opt/chrome/policies/managed"
"""Chrome's managed policies, written at every start (`runtime.computer.policies`)."""

RESOLV_TARGET = "/etc/resolv.conf"
"""Where the host's resolv.conf for computers goes, under a VM runtime (`_resolv_mount`)."""

_VOLUME_NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,30}-(profiles|workspaces)-[mto]-[0-9a-f]{32}$")


class ComputerUnavailableError(Exception):
    """A computer could not be found or started."""


class Screen(Protocol):
    """A byte stream to the desktop's VNC screen."""

    async def read(self, max_bytes: int) -> bytes: ...

    async def write(self, data: bytes) -> None: ...

    async def close(self) -> None: ...


@dataclass(frozen=True)
class Computer:
    """An owner's computer, as this runtime reaches it."""

    name: str
    token: str
    url: str = "http://computer"
    """The service's base URL. The host is the computer's own name, which it answers
    to; the connection itself is made by `transport`."""
    desktop_url: str = "http://computer"
    transport: httpx.AsyncBaseTransport | None = field(default=None, compare=False)
    desktop_transport: httpx.AsyncBaseTransport | None = field(default=None, compare=False)
    screen: Callable[[], Awaitable[Screen]] | None = field(default=None, compare=False)

    @property
    def headers(self) -> dict[str, str]:
        return {"authorization": f"Bearer {self.token}"} if self.token else {}

    def client(self, *, desktop: bool = False, **kwargs: Any) -> httpx.AsyncClient:
        """A client to the service (or the desktop's page), with the token on every
        request. Close it after use; the connections it opened are kept for the next."""
        chosen = self.desktop_transport if desktop else self.transport
        if chosen is not None:
            kwargs["transport"] = chosen
        if not desktop:
            kwargs["headers"] = {**self.headers, **(kwargs.get("headers") or {})}
        return httpx.AsyncClient(**kwargs)

    async def open_screen(self) -> Screen:
        if self.screen is None:
            raise ComputerUnavailableError(f"{self.name} has no screen")
        return await self.screen()


_OWNER_KEY = re.compile(r"^[mto]-[0-9a-f]{32}$")


def owner_key(owner: uuid.UUID | str) -> str:
    """Whose computer: a browser profile key (`domain.members.computer_profile`) —
    `m-…` a member's, `t-…` a team's (a bot shared with its team), `o-…` an
    organization's own (no members, or an ownerless bot). A bare organization id is
    that organization's own."""
    text = str(owner)
    if _OWNER_KEY.match(text):
        return text
    return f"o-{uuid.UUID(text).hex}"


def _same_resolv(mount: dict[str, Any], wanted: list[dict[str, Any]]) -> bool:
    return bool(wanted) and all(
        mount.get(k) == wanted[0][k] for k in ("Type", "Source", "Target", "ReadOnly")
    )


def token_for(master: str, owner: uuid.UUID | str) -> str:
    """The owner's computer's token: an HMAC of the runtime's own, so nothing is
    stored and no owner's token says anything about another's or the master."""
    message = b"orgbots-computer:" + owner_key(owner).encode()
    return hmac.new(master.encode(), message, hashlib.sha256).hexdigest()


def signing_seed(master: str) -> str:
    """The Web Bot Auth key every computer signs with (hex seed)."""
    return hmac.new(master.encode(), b"orgbots-web-bot-auth", hashlib.sha256).hexdigest()


def _time_zone(settings: Settings) -> str:
    """The zone a computer's clock shows: where its traffic comes from, not always the
    host's (COMPUTER_TZ), else the host's own."""
    for zone in (settings.computer_tz, os.environ.get("COMPUTER_TZ", "")):
        if zone:
            return zone
    try:
        return Path("/etc/timezone").read_text().strip() or "UTC"
    except OSError:
        pass
    try:
        return os.readlink("/etc/localtime").split("zoneinfo/", 1)[1]
    except (OSError, IndexError):
        return "UTC"


class Computers:
    """Every owner's computer, in containers of its own."""

    RECHECK_S = 20.0

    def __init__(self, settings: Settings) -> None:
        if not settings.computer_token:
            raise ComputerUnavailableError(
                "the bots' computers need RUNTIME_COMPUTER_TOKEN "
                "(scripts/computer.sh build makes one in .env)"
            )
        self.settings = settings
        self.socket = computer_link.docker_socket(settings.computer_docker_socket)
        self._locks: dict[str, asyncio.Lock] = {}
        self._known: dict[str, tuple[float, Computer]] = {}
        self._links: dict[str, Computer] = {}
        self._subnets = asyncio.Lock()
        self._room = asyncio.Lock()
        self._auto_limit: int | None = None
        self._default_runtime: str | None = None
        self._screens: dict[str, int] = {}
        """Desktops open (`api.desktop`) and commands running (`_command`) on each
        owner's computer, through this process: its service never sees that use, so it
        is counted here."""
        self._touched: dict[str, float] = {}
        self._closing: set[asyncio.Task[None]] = set()

    # --- Docker -------------------------------------------------------------------------

    async def _call(
        self, method: str, path: str, *, ok: tuple[int, ...] = (200, 201, 204), **kwargs: Any
    ) -> httpx.Response:
        try:
            async with httpx.AsyncClient(
                transport=httpx.AsyncHTTPTransport(uds=self.socket),
                base_url="http://docker",
                timeout=httpx.Timeout(30.0, connect=5.0),
            ) as docker:
                response = await docker.request(method, path, **kwargs)
        except httpx.TransportError as exc:
            raise ComputerUnavailableError(
                f"Docker is not reachable at {self.socket} ({type(exc).__name__}); "
                "set RUNTIME_COMPUTER_DOCKER_SOCKET"
            ) from exc
        if response.status_code not in ok:
            try:
                detail = response.json().get("message", response.text)
            except ValueError:
                detail = response.text
            raise ComputerUnavailableError(f"Docker: {method} {path}: {detail}")
        return response

    # --- names ---------------------------------------------------------------------------

    def _name(self, role: str, owner: str) -> str:
        return f"{self.settings.computer_prefix}-{role}-{owner}"

    def _labels(self, role: str, owner: str) -> dict[str, str]:
        return {
            # The image is built by compose and carries its labels: blanked, so `docker
            # compose down` and `ps` take these for no project's.
            "com.docker.compose.project": "",
            "com.docker.compose.service": "",
            ROLE: role,
            OWNER: owner,
            PREFIX: self.settings.computer_prefix,
            SPEC_LABEL: SPEC,
        }

    # --- what a computer is ------------------------------------------------------------

    def _computer_config(self, owner: str, image: str) -> dict[str, Any]:
        s = self.settings
        env = {
            "COMPUTER_SCREEN": os.environ.get("COMPUTER_SCREEN", "1440x900"),
            # Only says there is a desktop: people open it through the runtime's proxy.
            "COMPUTER_DESKTOP_URL": f"http://computer:{DESKTOP_PORT}/vnc.html",
            # Commands go from the runtime to the shell itself (`_ShellRoute`); one sent
            # here is refused rather than run beside Chrome.
            "COMPUTER_COMMANDS": "off",
            "COMPUTER_TOKEN": token_for(s.computer_token, owner),
            "COMPUTER_LOCAL_COMMANDS": "off",
            # The service and the desktop's page listen on loopback, and the service
            # answers loopback only: the runtime's `docker exec` relay is the way in.
            "RUNTIME_COMPUTER_HOST": "127.0.0.1",
            "COMPUTER_CALLERS": "loopback",
            # An organization's allowlist never names a private address: they do not
            # share an operator, and the operator's network is not theirs.
            "COMPUTER_ALLOWLIST_PRIVATE": "off",
            "RUNTIME_EDITION": s.edition,
            "TZ": _time_zone(s),
            **self._policy_env("computer"),
        }
        if s.signature_agent:
            env["COMPUTER_SIGNATURE_AGENT"] = s.signature_agent
            env["COMPUTER_SIGNING_SEED"] = signing_seed(s.computer_token)
        memory = s.computer_memory_mb * 1024 * 1024
        return {
            "Image": image,
            # Chrome's profile lock names the host; a fixed one keeps a recreated
            # container's profiles its own.
            "Hostname": "computer",
            "Env": [f"{k}={v}" for k, v in env.items() if v != ""],
            "Labels": self._labels("computer", owner),
            "HostConfig": {
                **self._hardening(memory, s.computer_pids, s.computer_cpus),
                **self._tmpfs("computer"),
                "ShmSize": min(1024 * 1024 * 1024, memory // 3),
                # Chrome's own sandbox (a process for each page, cut off from the rest)
                # needs user namespaces, which Docker's default seccomp profile denies.
                # Without it Chrome runs unsandboxed — worse than this.
                "SecurityOpt": ["seccomp=unconfined", "no-new-privileges:true"],
                "Mounts": [
                    self._volume(owner, "profiles", "/data/profiles"),
                    self._volume(owner, "workspaces", "/data/workspaces"),
                    *self._resolv_mount(),
                ],
                "NetworkMode": self._name("net", owner),
            },
        }

    def _shell_config(self, owner: str, image: str) -> dict[str, Any]:
        s = self.settings
        memory = s.computer_shell_memory_mb * 1024 * 1024
        return {
            "Image": image,
            "Cmd": ["python", "-m", "runtime.computer.shell"],
            "Hostname": "shell",
            "Env": [
                f"COMPUTER_SHELL_SOCKET={SHELL_SOCKET}",
                "COMPUTER_LOCAL_COMMANDS=off",
                f"TZ={_time_zone(s)}",
                *(f"{k}={v}" for k, v in self._policy_env("shell").items()),
            ],
            "Labels": self._labels("shell", owner),
            "Healthcheck": {
                "Test": ["CMD", "test", "-S", SHELL_SOCKET],
                "Interval": 10_000_000_000,
            },
            "HostConfig": {
                **self._hardening(memory, s.computer_shell_pids, s.computer_shell_cpus),
                # bubblewrap's sandbox for each command: user namespaces and a /proc of
                # its own. It holds no browser, no token, no profile.
                "SecurityOpt": [
                    "seccomp=unconfined",
                    f"apparmor={s.computer_shell_apparmor or 'unconfined'}",
                    "no-new-privileges:true",
                ],
                # `--security-opt systempaths=unconfined`, as the Engine API spells it.
                "MaskedPaths": [],
                "ReadonlyPaths": [],
                "Mounts": [
                    self._volume(owner, "workspaces", "/data/workspaces"),
                    *self._resolv_mount(),
                ],
                # The socket the runtime hands commands to, on a tmpfs: in the shell's
                # own kernel under Kata (a socket on a shared volume would not answer
                # from another VM, and nothing else should reach it), only its user's.
                **self._tmpfs("shell"),
                "NetworkMode": self._name("shellnet", owner),
            },
        }

    def _hardening(self, memory: int, pids: int, cpus: float) -> dict[str, Any]:
        runtime = self.settings.computer_docker_runtime
        return {
            # Under Kata the VM is sized from Memory and NanoCpus (on top of its own
            # small base), and these same limits apply again inside it.
            **({"Runtime": runtime} if runtime else {}),
            "CapDrop": ["ALL"],
            "Privileged": False,
            "IpcMode": "private",
            "CgroupnsMode": "private",
            "Memory": memory,
            "MemorySwap": memory,
            "PidsLimit": pids,
            "NanoCpus": int(cpus * 1e9),
            # Restarted when it fails, not whenever Docker starts: after a reboot, every
            # computer that was running would otherwise start at once.
            "RestartPolicy": {"Name": "on-failure", "MaximumRetryCount": 5},
            **self._sharing(),
        }

    def _sharing(self) -> dict[str, Any]:
        """What keeps one owner's container from starving the host's other users of the
        root file system, the log disk, the CPU and the disk's bandwidth — each off when
        its setting is (`Settings.computer_read_only_root` and below)."""
        s = self.settings
        out: dict[str, Any] = {"ReadonlyRootfs": s.computer_read_only_root}
        if s.computer_log_max_size:
            out["LogConfig"] = {
                "Type": "json-file",
                "Config": {
                    "max-size": s.computer_log_max_size,
                    "max-file": str(s.computer_log_max_files),
                },
            }
        if s.computer_cpu_shares:
            out["CpuShares"] = s.computer_cpu_shares
        if s.computer_io_weight:
            out["BlkioWeight"] = s.computer_io_weight
        devices = [d.strip() for d in s.computer_io_devices.split(",") if d.strip()]
        if s.computer_io_write_mbps and devices:
            rate = s.computer_io_write_mbps * 1024 * 1024
            out["BlkioDeviceWriteBps"] = [{"Path": d, "Rate": rate} for d in devices]
        return out

    def _tmpfs(self, role: str) -> dict[str, Any]:
        """The only places a container may write besides its volumes, when its root file
        system is read-only — each a size-limited tmpfs, counted in its memory:

        - both: `/tmp` (the X server's sockets and lock, supervisord's pid, Chrome's
          and Python's temporary files; bubblewrap's base for each sandbox) and
          `/var/tmp`;
        - computer: the home folder (Chrome's `~/.pki` certificate store, `~/.cache`,
          fontconfig, openbox), and Chrome's managed-policy folder, which
          `start-computer` fills at every start (`runtime.computer.policies`);
        - shell: `/run/shell`, the socket the runtime hands commands to (always)."""
        s = self.settings
        opts = "rw,nosuid,nodev"
        mine = "mode=0755,uid=1000,gid=1000"
        out: dict[str, str] = {}
        if s.computer_read_only_root:
            out["/tmp"] = f"{opts},size={s.computer_tmp_mb}m,mode=1777"  # noqa: S108 - a tmpfs of its own
            out["/var/tmp"] = f"{opts},size=64m,mode=1777"  # noqa: S108 - a tmpfs of its own
            if role == "computer":
                out["/home/computer"] = f"{opts},size=256m,{mine}"
                out[POLICY_DIR] = f"{opts},noexec,size=1m,{mine}"
        if role == "shell":
            out["/run/shell"] = f"{opts},noexec,size=1m,mode=0700,uid=1000,gid=1000"
        return {"Tmpfs": out} if out else {}

    def _policy_env(self, role: str) -> dict[str, str]:
        """The settings a container is started with that change what it lets a bot do:
        a container started with other values is recreated (`_hardened`)."""
        s = self.settings
        if role == "computer":
            return {
                "COMPUTER_CHROME_JIT": s.computer_chrome_jit,
                "COMPUTER_CHROME_LOCKDOWN": "on" if s.computer_chrome_lockdown else "off",
                "COMPUTER_URL_BLOCKLIST": ",".join(
                    p.strip() for p in s.computer_url_blocklist.split(",") if p.strip()
                ),
            }
        return {
            "COMPUTER_SANDBOX_NETWORK": "on" if s.computer_sandbox_network else "off",
            "COMPUTER_SANDBOX_SECCOMP": "on" if s.computer_command_seccomp else "off",
            "COMPUTER_COMMAND_MAX_FILE_MB": str(s.computer_command_max_file_mb),
            "COMPUTER_COMMAND_MAX_OPEN_FILES": str(s.computer_command_max_open_files),
            "COMPUTER_COMMAND_CORE_DUMPS": "on" if s.computer_command_core_dumps else "off",
        }

    def _volume(self, owner: str, what: str, target: str) -> dict[str, Any]:
        return {"Type": "volume", "Source": self._name(what, owner), "Target": target}

    def _resolv_mount(self) -> list[dict[str, Any]]:
        """The host's resolv.conf for computers (`Settings.computer_resolv_conf`), bound
        read-only over the container's: only under a VM runtime, where Docker's own
        (127.0.0.11, its embedded resolver on the host) answers nothing. Under runc,
        none: Docker's resolver works there."""
        s = self.settings
        if not (s.computer_resolv_conf and s.computer_docker_runtime):
            return []
        return [
            {
                "Type": "bind",
                "Source": s.computer_resolv_conf,
                "Target": RESOLV_TARGET,
                "ReadOnly": True,
            }
        ]

    def _hardened(
        self, info: dict[str, Any], role: str, owner: str, *, as_configured: bool = True
    ) -> bool:
        """Whether a container found under an owner's name is one this module
        made for it, as it makes them now — not one someone else made, loosened since,
        given a port, or wired to another owner's volumes or network.

        With `as_configured=False`, only that it is safe to reach: its limits and
        policy settings may be older ones (`_shared_as_configured`). `find` and the idle
        checks use that, so a computer started before a setting changed can still be
        found, stopped and evicted; `_ensure` recreates it when it is next used."""
        host = info.get("HostConfig") or {}
        config = info.get("Config") or {}
        labels = config.get("Labels") or {}
        if labels != {**labels, **self._labels(role, owner)}:
            return False
        if host.get("Privileged") or "ALL" not in (host.get("CapDrop") or []):
            return False
        if host.get("CapAdd") or host.get("Devices") or host.get("Binds"):
            return False
        if host.get("PidMode") or host.get("UsernsMode") or host.get("IpcMode") != "private":
            return False
        if host.get("NetworkMode") in ("host", "bridge", "default"):
            return False
        if not self._runtime_is_wanted(str(host.get("Runtime") or "")):
            return False
        if "no-new-privileges:true" not in (host.get("SecurityOpt") or []):
            return False
        net = "net" if role == "computer" else "shellnet"
        if host.get("NetworkMode") != self._name(net, owner):
            return False
        mine = {self._name(w, owner) for w in ("profiles", "workspaces")}
        mounts = host.get("Mounts") or []
        binds = [m for m in mounts if m.get("Type") == "bind"]
        if any(m.get("Source") not in mine for m in mounts if m.get("Type") != "bind"):
            return False
        # The one bind allowed: the resolv.conf configured now, read-only, at
        # /etc/resolv.conf. Any other is never used; a missing one (Kata turned on, or
        # the setting just made) recreates the container when it is next used.
        resolv = self._resolv_mount()
        if len(binds) > 1 or any(not _same_resolv(m, resolv) for m in binds):
            return False
        if as_configured and len(binds) != len(resolv):
            return False
        if any(host.get("PortBindings") or {}) or host.get("PublishAllPorts"):
            return False
        return not as_configured or self._shared_as_configured(host, config, role)

    def _shared_as_configured(
        self, host: dict[str, Any], config: dict[str, Any], role: str
    ) -> bool:
        """Whether a container's limits and policy settings are today's: a changed
        setting (a URL blocklist, the JIT, the sandbox's network, the log size...)
        recreates it when next used, as a changed runtime does."""
        want = self._sharing()
        if bool(host.get("ReadonlyRootfs")) != want["ReadonlyRootfs"]:
            return False
        if "LogConfig" in want:
            log = host.get("LogConfig") or {}
            if (
                log.get("Type") != "json-file"
                or {k: (log.get("Config") or {}).get(k) for k in ("max-size", "max-file")}
                != want["LogConfig"]["Config"]
            ):
                return False
        if int(host.get("CpuShares") or 0) != int(want.get("CpuShares") or 0):
            return False
        if int(host.get("BlkioWeight") or 0) != int(want.get("BlkioWeight") or 0):
            return False
        had = {
            (d.get("Path"), int(d.get("Rate") or 0)) for d in host.get("BlkioDeviceWriteBps") or []
        }
        if had != {(d["Path"], d["Rate"]) for d in want.get("BlkioDeviceWriteBps") or []}:
            return False
        if set(host.get("Tmpfs") or {}) != set(self._tmpfs(role).get("Tmpfs", {})):
            return False
        if role == "shell":
            apparmor = [o for o in host.get("SecurityOpt") or [] if o.startswith("apparmor=")]
            if apparmor != [f"apparmor={self.settings.computer_shell_apparmor or 'unconfined'}"]:
                return False
        env = dict(e.split("=", 1) for e in config.get("Env") or [] if "=" in e)
        return all(env.get(k, "") == v for k, v in self._policy_env(role).items())

    def _runtime_is_wanted(self, runtime: str) -> bool:
        """Whether a container's runtime is the one computers run under now: the
        configured one, or — none configured — Docker's default (runc unless Docker
        says otherwise, `_learn_default_runtime`)."""
        wanted = self.settings.computer_docker_runtime
        if wanted:
            return runtime == wanted
        return runtime in ("", self._default_runtime or "runc")

    async def _learn_default_runtime(self) -> None:
        """Docker's default runtime, once: what a container made without one runs
        under, and reports (`HostConfig.Runtime`)."""
        if self._default_runtime is None and not self.settings.computer_docker_runtime:
            info = (await self._call("GET", "/info")).json()
            self._default_runtime = str(info.get("DefaultRuntime") or "runc")

    # --- networks ------------------------------------------------------------------------

    async def _taken_subnets(self) -> set[ipaddress.IPv4Network]:
        response = await self._call("GET", "/networks")
        taken: set[ipaddress.IPv4Network] = set()
        for network in response.json():
            for config in (network.get("IPAM") or {}).get("Config") or []:
                try:
                    taken.add(ipaddress.IPv4Network(config.get("Subnet", ""), strict=False))
                except ValueError:
                    continue
        return taken

    async def _network(self, name: str, owner: str) -> None:
        """The network `name`, made if it is not there, with a subnet from the
        computers' range — never another network's."""
        found = await self._call("GET", f"/networks/{name}", ok=(200, 404))
        if found.status_code == 200:
            return
        pool = ipaddress.IPv4Network(self.settings.computer_subnets)
        async with self._subnets:
            taken = await self._taken_subnets()
            for subnet in pool.subnets(new_prefix=SUBNET_PREFIX):
                if any(subnet.overlaps(t) for t in taken):
                    continue
                made = await self._call(
                    "POST",
                    "/networks/create",
                    ok=(201, 409, 400, 403),
                    json={
                        "Name": name,
                        "Driver": "bridge",
                        "Labels": self._labels("network", owner),
                        "IPAM": {"Config": [{"Subnet": str(subnet)}]},
                        # One container on it: nothing for it to talk to there.
                        "Options": {"com.docker.network.bridge.enable_icc": "false"},
                    },
                )
                if made.status_code in (201, 409):
                    return
                # 400/403: another process (or network) took the subnet first.
                taken.add(subnet)
        raise ComputerUnavailableError(
            f"no free subnet left in {self.settings.computer_subnets} (RUNTIME_COMPUTER_SUBNETS)"
        )

    # --- finding and starting ------------------------------------------------------------

    async def _inspect(self, name: str) -> dict[str, Any] | None:
        response = await self._call("GET", f"/containers/{name}/json", ok=(200, 404))
        return None if response.status_code == 404 else dict(response.json())

    async def _image_id(self) -> str:
        image = self.settings.computer_image
        response = await self._call("GET", f"/images/{image}/json", ok=(200, 404))
        if response.status_code == 404 and "/" in image.split(":")[0].split("@")[0]:
            # A published image (registry/name): pulled once, the first time it is needed.
            try:
                async with httpx.AsyncClient(
                    transport=httpx.AsyncHTTPTransport(uds=self.socket),
                    base_url="http://docker",
                    timeout=httpx.Timeout(600.0, connect=5.0),
                ) as docker:
                    await docker.post("/images/create", params={"fromImage": image})
            except httpx.TransportError as exc:
                raise ComputerUnavailableError(f"could not pull {image}: {exc}") from exc
            response = await self._call("GET", f"/images/{image}/json", ok=(200, 404))
        if response.status_code == 404:
            raise ComputerUnavailableError(
                f"no computer image {image}: build it with `scripts/computer.sh build`"
            )
        return str(response.json()["Id"])

    async def _remove(self, name: str) -> None:
        await self._call("DELETE", f"/containers/{name}?force=true", ok=(204, 404))

    async def _ensure(self, role: str, owner: str, image: str) -> None:
        """The owner's `role` container, made and started as it should be."""
        name = self._name(role, owner)
        info = await self._inspect(name)
        if info is not None:
            state = info.get("State") or {}
            running = bool(state.get("Running"))
            broken = (state.get("Health") or {}).get("Status") == "unhealthy"
            stale = info.get("Image") != image
            # A running one on an older image is left to finish its work — unless it is
            # not working, when the newer image may be its fix.
            if not self._hardened(info, role, owner) or (stale and (not running or broken)):
                # Recreated as it should be; its volumes, and so its logins, are kept.
                await self._remove(name)
                self._forget(owner)
                info = None
        if info is None:
            await self._network(
                self._name("net" if role == "computer" else "shellnet", owner), owner
            )
            for what in ("profiles", "workspaces"):
                await self._make_volume(self._name(what, owner), owner)
            config = (
                self._computer_config(owner, image)
                if role == "computer"
                else self._shell_config(owner, image)
            )
            # 409: another process made it a moment ago.
            await self._call(
                "POST", "/containers/create", params={"name": name}, json=config, ok=(201, 409)
            )
        if not ((info or {}).get("State") or {}).get("Running"):
            await self._call("POST", f"/containers/{name}/start", ok=(204, 304))

    async def _make_volume(self, name: str, owner: str) -> None:
        """The volume `name`, made if it is not there. With `computer_volumes_root`, a
        bind volume into that folder on the volumes file system: the root helper makes
        the folder and puts it under its owner's quota first (scripts/orgbots-volumes.sh),
        since this process can make nothing on the host. Without, Docker's own."""
        labels = self._labels("volume", owner)
        root = self.settings.computer_volumes_root.rstrip("/")
        if not root:
            await self._call("POST", "/volumes/create", json={"Name": name, "Labels": labels})
            return
        found = await self._call("GET", f"/volumes/{name}", ok=(200, 404))
        if found.status_code == 200:
            device = ((found.json() or {}).get("Options") or {}).get("device")
            if device != f"{root}/{name}":
                # From before the volumes file system: still used (its logins and files
                # are in it), not under a quota until `orgbots-volumes migrate` moves it.
                log.warning("computers: %s is not on %s yet (orgbots-volumes migrate)", name, root)
            return
        await self._helper_makes(name)
        await self._call(
            "POST",
            "/volumes/create",
            json={
                "Name": name,
                "Labels": labels,
                "Driver": "local",
                "DriverOpts": {"type": "none", "o": "bind", "device": f"{root}/{name}"},
            },
        )

    async def _helper_makes(self, name: str) -> None:
        """Ask the root helper (orgbots-quota.socket) for the folder of the volume
        `name`, owned by the computer's user and under its owner's quota."""
        if not _VOLUME_NAME.match(name):
            raise ComputerUnavailableError(f"{name!r} is not a computer volume's name")
        path = self.settings.computer_volumes_helper
        try:
            reader, writer = await asyncio.wait_for(asyncio.open_unix_connection(path), 10)
            try:
                writer.write(f"{name}\n".encode())
                await writer.drain()
                answer = (await asyncio.wait_for(reader.readline(), 60)).decode().strip()
            finally:
                writer.close()
        except (OSError, TimeoutError) as exc:
            raise ComputerUnavailableError(
                f"the volumes helper at {path} did not answer ({type(exc).__name__}: {exc}); "
                "on the host: systemctl status orgbots-quota.socket"
            ) from exc
        if answer != "ok":
            raise ComputerUnavailableError(f"the volumes helper refused {name}: {answer[:200]}")

    def _link(self, owner: str) -> Computer:
        """How this runtime reaches the owner's computer: `docker exec` relays,
        made once and kept, so their connections are reused."""
        found = self._links.get(owner)
        if found is None:
            name = self._name("computer", owner)
            socket = self.socket

            async def screen() -> Screen:
                stream = await computer_link.open_raw(socket, name, SCREEN_PORT)
                return _HeldScreen(stream, self, owner, self._links.get(owner))

            found = self._links[owner] = Computer(
                name=name,
                token=token_for(self.settings.computer_token, owner),
                transport=_ShellRoute(
                    computer_link.transport(socket, name, PORT),
                    computer_link.transport(socket, self._name("shell", owner), SHELL_SOCKET),
                    busy=lambda: self._command(owner),
                ),
                desktop_transport=computer_link.transport(socket, name, DESKTOP_PORT),
                screen=screen,
            )
        return found

    def _forget(self, owner: str) -> None:
        self._known.pop(owner, None)
        link = self._links.pop(owner, None)
        if link is not None:
            for t in (link.transport, link.desktop_transport):
                if isinstance(t, (computer_link.SharedTransport, _ShellRoute)):
                    task = asyncio.get_running_loop().create_task(t.close_for_good())
                    self._closing.add(task)
                    task.add_done_callback(self._closing.discard)

    def _hold(self, owner: str, change: int) -> None:
        self._screens[owner] = max(0, self._screens.get(owner, 0) + change)
        self._touched[owner] = time.monotonic()

    @contextlib.asynccontextmanager
    async def _command(self, owner: str) -> AsyncIterator[None]:
        """A bot's command running in the owner's shell, counted as use of its computer.
        It goes straight to the shell (`_ShellRoute`), so the computer's own idle clock
        never sees it: it is held here as a desktop is, and the computer is touched every
        `TOUCH_S` so another process deciding which computer is idle sees it too."""
        self._hold(owner, 1)
        computer = self._links.get(owner)
        toucher = (
            asyncio.get_running_loop().create_task(_keep_touching(computer))
            if computer is not None
            else None
        )
        try:
            yield
        finally:
            self._hold(owner, -1)
            if toucher is not None:
                toucher.cancel()

    def _in_use_here(self, owner: str) -> bool:
        """A desktop open or a command running on it now, or either ended less than the
        idle limit ago."""
        if self._screens.get(owner):
            return True
        touched = self._touched.get(owner)
        return touched is not None and (
            time.monotonic() - touched < self.settings.computer_idle_stop_s
        )

    async def _health(self, computer: Computer) -> dict[str, Any] | None:
        """The computer's `/healthz`, or None while it does not answer."""
        try:
            async with computer.client(timeout=5.0) as client:
                got = await client.get(f"{computer.url}/healthz")
            return dict(got.json()) if got.status_code == 200 else None
        except (httpx.TransportError, ValueError):
            return None

    async def get(self, owner: uuid.UUID | str) -> Computer:
        """The owner's computer (`owner_key`), started if it is not running."""
        owner = owner_key(owner)
        known = self._known.get(owner)
        if known and time.monotonic() - known[0] < self.RECHECK_S:
            return known[1]
        async with self._locks.setdefault(owner, asyncio.Lock()):
            known = self._known.get(owner)
            if known and time.monotonic() - known[0] < self.RECHECK_S:
                return known[1]
            image = await self._image_id()
            await self._learn_default_runtime()
            info = await self._inspect(self._name("computer", owner))
            if not (info and (info.get("State") or {}).get("Running")):
                await self._make_room(owner)
            await self._ensure("shell", owner, image)
            await self._ensure("computer", owner, image)
            computer = self._link(owner)
            deadline = time.monotonic() + self.settings.computer_start_timeout_s
            while not (await self._health(computer) or {}).get("ok"):
                if time.monotonic() > deadline:
                    raise ComputerUnavailableError(
                        f"{computer.name} did not start in "
                        f"{self.settings.computer_start_timeout_s:.0f}s"
                    )
                await asyncio.sleep(0.5)
            self._known[owner] = (time.monotonic(), computer)
            return computer

    async def find(self, owner: uuid.UUID | str) -> Computer | None:
        """The owner's computer if it is running; never starts one."""
        owner = owner_key(owner)
        known = self._known.get(owner)
        if known and time.monotonic() - known[0] < self.RECHECK_S:
            return known[1]
        try:
            await self._learn_default_runtime()
            info = await self._inspect(self._name("computer", owner))
        except ComputerUnavailableError:
            return None
        if info is None or not (info.get("State") or {}).get("Running"):
            return None
        if not self._hardened(info, "computer", owner, as_configured=False):
            return None
        return self._link(owner)

    async def _running(self, role: str = "computer") -> list[dict[str, Any]]:
        filters = json.dumps(
            {
                "label": [f"{ROLE}={role}", f"{PREFIX}={self.settings.computer_prefix}"],
                "status": ["running"],
            }
        )
        response = await self._call("GET", "/containers/json", params={"filters": filters})
        return list(response.json())

    async def any_running(self) -> Computer | None:
        for row in await self._running():
            owner = (row.get("Labels") or {}).get(OWNER)
            if owner:
                found = await self.find(owner)
                if found is not None:
                    return found
        return None

    async def _stop(self, owner: str) -> None:
        """Stop the owner's computer and shell (their volumes stay). Called with the
        owner's lock held, so no `get` is starting it meanwhile."""
        self._forget(owner)
        for role in ("computer", "shell"):
            await self._call(
                "POST", f"/containers/{self._name(role, owner)}/stop?t=20", ok=(204, 304, 404)
            )

    async def _idle_s(self, owner: str) -> float | None:
        """How long the owner's running computer has been idle; None when it is in use,
        starting, or does not answer — not idle as far as anyone knows."""
        if self._in_use_here(owner):
            return None
        computer = await self.find(owner)
        if computer is None:
            return None
        health = await self._health(computer)
        if health is None:
            return None
        return float(health.get("idle_s") or 0)

    async def _limit(self) -> int:
        """`computer_max_running`, or (-1) what Docker's memory holds."""
        configured = self.settings.computer_max_running
        if configured >= 0:
            return configured
        if self._auto_limit is None:
            info = (await self._call("GET", "/info")).json()
            total = int(info.get("MemTotal") or 0)
            each = (self.settings.computer_memory_mb + self.settings.computer_shell_memory_mb) * (
                1024 * 1024
            )
            self._auto_limit = max(1, int(total * 0.8) // each) if total else 0
        return self._auto_limit

    async def _make_room(self, owner: str) -> None:
        """Before the owner's computer starts: if the running ones are at the limit,
        stop the ones idle longest; if none may be stopped, refuse."""
        limit = await self._limit()
        if limit <= 0:
            return
        async with self._room:
            others: list[str] = []
            for row in await self._running():
                label = (row.get("Labels") or {}).get(OWNER)
                if label and owner_key(label) != owner:
                    others.append(owner_key(label))
            over = len(others) + 1 - limit
            if over <= 0:
                return
            idle: list[tuple[float, str]] = []
            for other in others:
                lock = self._locks.get(other)
                if lock is not None and lock.locked():
                    continue
                seconds = await self._idle_s(other)
                if seconds is not None and seconds >= self.settings.computer_evict_idle_s:
                    idle.append((seconds, other))
            for _, other in sorted(idle, reverse=True):
                if over <= 0:
                    break
                lock = self._locks.setdefault(other, asyncio.Lock())
                if lock.locked():
                    continue
                async with lock:
                    await self._stop(other)
                over -= 1
            if over > 0:
                raise ComputerUnavailableError(
                    f"all {limit} computers this server runs at once are in use "
                    "(RUNTIME_COMPUTER_MAX_RUNNING); try again in a few minutes"
                )

    async def stop_idle(self) -> list[str]:
        """Stop every computer (and its shell) nobody has used for
        `computer_idle_stop_s`, and any shell left running without its computer.
        Their volumes stay; `get` starts them again."""
        limit = self.settings.computer_idle_stop_s
        if limit <= 0:
            return []
        stopped: list[str] = []
        running: set[str] = set()
        for row in await self._running():
            owner_id = (row.get("Labels") or {}).get(OWNER)
            if not owner_id:
                continue
            owner = owner_key(owner_id)
            running.add(owner)
            lock = self._locks.setdefault(owner, asyncio.Lock())
            if lock.locked():
                continue  # being started or checked right now
            async with lock:
                seconds = await self._idle_s(owner)
                if seconds is None or seconds < limit:
                    continue
                await self._stop(owner)
            stopped.append(owner_id)
        for row in await self._running("shell"):
            owner_id = (row.get("Labels") or {}).get(OWNER)
            if not owner_id or owner_key(owner_id) in running:
                continue
            owner = owner_key(owner_id)
            lock = self._locks.setdefault(owner, asyncio.Lock())
            # A shell starts a moment before its computer (`get`), perhaps in another
            # process: only one up for a while without it is left over.
            if lock.locked() or time.time() - float(row.get("Created") or 0) < 300:
                continue
            async with lock:
                if await self.find(owner) is None:
                    await self._call(
                        "POST",
                        f"/containers/{self._name('shell', owner)}/stop?t=5",
                        ok=(204, 304, 404),
                    )
        return stopped


class _ShellRoute(httpx.AsyncBaseTransport):
    """The computer's API as the runtime calls it, but for a bot's command
    (`POST /terminal/run`), which goes straight to the owner's shell (its `/run`) —
    without the computer's token, which the shell has no use for. The computer never
    relays a command: under Kata the two are separate VMs with no way to each other."""

    def __init__(
        self,
        computer: computer_link.SharedTransport,
        shell: computer_link.SharedTransport,
        *,
        busy: Callable[[], contextlib.AbstractAsyncContextManager[None]] | None = None,
    ) -> None:
        self.computer = computer
        self.shell = shell
        self.busy = busy

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        if request.method == "POST" and request.url.path == "/terminal/run":
            headers = [(k, v) for k, v in request.headers.raw if k.lower() != b"authorization"]
            to_shell = httpx.Request(
                "POST",
                request.url.copy_with(path="/run"),
                headers=headers,
                stream=request.stream,
                extensions=request.extensions,
            )
            # The shell answers once the command has ended, so the computer is held
            # in use for as long as it runs.
            async with self.busy() if self.busy else contextlib.nullcontext():
                return await self.shell.handle_async_request(to_shell)
        return await self.computer.handle_async_request(request)

    async def aclose(self) -> None:
        return None

    async def close_for_good(self) -> None:
        await self.computer.close_for_good()
        await self.shell.close_for_good()


TOUCH_S = 60.0
"""How often a computer in use through this process is told so (`_keep_touching`)."""


async def _keep_touching(computer: Computer) -> None:
    """Call the computer every `TOUCH_S`, which resets its own idle clock."""
    while True:
        await asyncio.sleep(TOUCH_S)
        try:
            async with computer.client(timeout=5.0) as client:
                await client.get(f"{computer.url}/screens")
        except httpx.HTTPError:
            continue


class _HeldScreen:
    """A desktop's screen stream, counted as use of its computer while open: here, and
    on the computer itself (a call every `TOUCH_S`), so another process deciding which
    computer is idle (a worker making room) sees it too."""

    def __init__(
        self, stream: Screen, machines: Computers, owner: str, computer: Computer | None
    ) -> None:
        self._stream = stream
        self._machines = machines
        self._owner = owner
        self._open = True
        machines._hold(owner, 1)
        self._toucher = (
            asyncio.get_running_loop().create_task(_keep_touching(computer))
            if computer is not None
            else None
        )

    async def read(self, max_bytes: int) -> bytes:
        return await self._stream.read(max_bytes)

    async def write(self, data: bytes) -> None:
        await self._stream.write(data)

    async def close(self) -> None:
        if self._open:
            self._open = False
            self._machines._hold(self._owner, -1)
            if self._toucher is not None:
                self._toucher.cancel()
        await self._stream.close()


_made: dict[tuple[Any, ...], Computers] = {}

override: Callable[[Settings], Computers] | None = None
"""What `computers` answers instead, when set — for tests, whose computers are fakes."""


def computers(settings: Settings) -> Computers:
    """The computers for these settings — one object per configuration, so its cache,
    locks and relays are shared by everything in the process that uses them."""
    if override is not None:
        return override(settings)
    key = (
        settings.computer_token,
        settings.computer_docker_socket,
        settings.computer_prefix,
        settings.computer_image,
        settings.computer_subnets,
    )
    found = _made.get(key)
    if found is None:
        found = _made[key] = Computers(settings)
    return found
