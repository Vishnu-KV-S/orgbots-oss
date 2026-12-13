"""The computer's terminal and its workspace.

Every bot has a shell on the shared computer, and every bot shares one directory,
`/workspace`: what one bot downloads or builds there, the next can use — the way GrokBot
describes its cloud computer. Browser downloads land in `/workspace/downloads`.

**A command runs in a sandbox** (bubblewrap): the system's programs read-only, the
workspace as the only writable directory besides a private `/tmp`, no view of the home
directory, the browser profile, the runtime's checkout or its `.env`, and an environment
with nothing in it but a PATH. The network is on — installing a package, fetching a
page — unless `COMPUTER_SANDBOX_NETWORK=off`. Every command has a timeout and its output
is cut at `OUTPUT_BYTES`; the whole process group is killed on timeout, so a background
child does not outlive it.

**A local command runs on the person's own machine** (`local`): no sandbox, in the
workspace directory, as the person's user — for the jobs a sandbox cannot do. It is off
unless the machine's owner turns it on (`COMPUTER_LOCAL_COMMANDS=on`): a computer that
other people's bots reach must not hand them a shell outside the sandbox by default.
When it is on, the bot asks before every one unless the person chose "always allow" for
that bot (`domain.bots.needs_approval`). The environment is still scrubbed: the computer
is often started with the runtime's `.env` exported, and a local command is not a way to
read its keys.

**What a sandboxed command can do to the kernel is cut down too**, because a list of
forbidden command text is no boundary (`python -c`, `base64 -d | sh`, a renamed binary
all get around one): whatever a command does, it does it

- in a user namespace that may not make another (`--unshare-user --disable-userns`), so
  nothing inside can build itself a fresh set of capabilities to attack the kernel with;
- under a system-call filter (`--seccomp`, `/usr/share/orgbots/command-seccomp.bpf`,
  built with the image by docker/computer/command-seccomp.py) that refuses tracing,
  eBPF, io_uring, userfaultfd, the keyring, mounts, namespaces and modules. If the
  filter cannot be read, commands are refused — never run without it
  (`COMPUTER_SANDBOX_SECCOMP=off` is the only way to run them so, and says so);
- with per-command limits (`prlimit`): files no bigger than `COMPUTER_COMMAND_MAX_FILE_MB`
  (2 GB), no core dumps, `COMPUTER_COMMAND_MAX_OPEN_FILES` (4096) open files. Not a
  process limit: RLIMIT_NPROC counts every process of the user, so concurrent commands
  would share it; the shell container's PID limit bounds a fork bomb to its owner.

**Paths are confined to the workspace**, and not only by resolving them once. Every
sandboxed command can make links in the workspace, and a link made between the moment a
path was checked and the moment it is opened would otherwise be followed — a planted
`/workspace/.report.csv.part -> /data/profiles/web-bot-auth.key` turned a bot's
`workspace.write` into a write of the browser's signing key. So the workspace is walked
one folder at a time from its root, each opened without following a link, and a file is
written beside its final name under a fresh name that cannot already exist, then renamed
into place (a rename replaces a link, it never writes through one). Reads open the file
the same way. Browser downloads are saved outside the workspace first and moved in by
the same route, under a name that is taken only if nothing — not even a dangling link —
is there already.

**Team secrets** reach a sandboxed command as environment variables, and only under a
name that cannot change how a program starts (`safe_env_name`): bubblewrap itself runs
with that environment, outside the sandbox, so an `LD_PRELOAD` pointing at a file in the
workspace would load a bot's code into it.
"""

from __future__ import annotations

import asyncio
import contextlib
import os
import re
import secrets as _secrets
import shutil
import signal
import stat
import time
from collections.abc import Iterable, Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, BinaryIO

OUTPUT_BYTES = 64 * 1024
"""Per stream. A build log longer than this is cut, with a note saying so."""

MAX_TIMEOUT_S = 300.0
DEFAULT_TIMEOUT_S = 60.0
MAX_FILE_BYTES = 1000 * 1024 * 1024
"""The most one file copied out of (or into) the workspace may be — the ceiling a team
drive file can ever reach (`runtime.domain.files.MAX_BLOB_BYTES`; this package imports
nothing from the runtime). The organization's own limit is checked where it is stored."""
LIST_ENTRIES = 500

_SAFE_ENV = ("LANG", "LC_ALL", "TZ", "TERM")
_RO_ETC = (
    "/etc/resolv.conf",
    "/etc/hosts",
    "/etc/nsswitch.conf",
    "/etc/ssl",
    "/etc/ca-certificates",
    "/etc/alternatives",
    "/etc/localtime",
    "/etc/passwd",
    "/etc/group",
    "/etc/ld.so.cache",
    "/etc/python3",
    "/etc/gitconfig",
)


SECCOMP_FILE = "/usr/share/orgbots/command-seccomp.bpf"
"""The filter every sandboxed command runs under (`COMPUTER_SANDBOX_SECCOMP_FILE`)."""
DEFAULT_MAX_FILE_MB = 2048
DEFAULT_MAX_OPEN_FILES = 4096


def _on(name: str, default: str = "on") -> bool:
    return os.environ.get(name, default).strip().lower() not in ("off", "false", "0", "no")


def _whole(name: str, default: int) -> int:
    """A non-negative whole number from the environment; `default` when unset or not one."""
    try:
        return max(0, int(os.environ.get(name, str(default)).strip() or default))
    except ValueError:
        return default


class TerminalError(Exception):
    """A command or a path that cannot be run or used. The message is shown to the bot."""


_ENV_NAME = re.compile(r"^[A-Z_][A-Z0-9_]{0,63}$")
_RESERVED_ENV = frozenset(
    {
        "BASH_ENV",
        "ENV",
        "PATH",
        "HOME",
        "SHELL",
        "IFS",
        "PYTHONPATH",
        "PYTHONSTARTUP",
        "PYTHONHOME",
        "NODE_OPTIONS",
        "PERL5OPT",
        "PERL5LIB",
        "RUBYOPT",
        "WORKSPACE",
        "GCONV_PATH",
        "GLIBC_TUNABLES",
        "LOCPATH",
        "NLSPATH",
        "HOSTALIASES",
        "LOCALDOMAIN",
        "RES_OPTIONS",
        "RESOLV_HOST_CONF",
        "TMPDIR",
        "TZDIR",
        "SHELLOPTS",
        "BASHOPTS",
        "PS4",
        "PROMPT_COMMAND",
    }
)
_RESERVED_PREFIXES = ("LD_", "DYLD_", "PYTHON", "MALLOC_", "BASH_FUNC_")


def safe_env_name(name: str) -> bool:
    """Whether a team secret may be put in a command's environment under `name`.

    An upper-case shell name, and none of the ones that change how a program starts
    rather than what it is told: the dynamic loader's (`LD_*`, `DYLD_*`, glibc's own
    list), the shells' and interpreters' start-up hooks (`BASH_ENV`, `ENV`,
    `PYTHON*`, `NODE_OPTIONS`, `PERL5OPT`), and the variables the sandbox sets itself.
    bubblewrap runs with the command's environment before the sandbox exists, so a
    loader variable naming a file in the workspace would run a bot's code outside it."""
    if not _ENV_NAME.match(name):
        return False
    return name not in _RESERVED_ENV and not name.startswith(_RESERVED_PREFIXES)


def safe_env(values: dict[str, str] | None) -> dict[str, str]:
    """`values` with every name `safe_env_name` refuses left out."""
    return {k: v for k, v in (values or {}).items() if safe_env_name(k)}


_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
_NEW_FILE_FLAGS = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
_READ_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)


def workspace_for(base: Path, profile: str) -> Path:
    """A browser profile's workspace: the base for `""`, a sibling directory for any
    other — never inside the base, where the default profile's bots could read it."""
    return base if not profile else base.with_name(f"{base.name}-{profile}")


@dataclass
class Ran:
    exit_code: int | None
    stdout: str
    stderr: str
    truncated: bool
    timed_out: bool
    seconds: float
    mode: str

    def as_dict(self) -> dict[str, Any]:
        return {
            "exit_code": self.exit_code,
            "stdout": self.stdout,
            "stderr": self.stderr,
            "truncated": self.truncated,
            "timed_out": self.timed_out,
            "seconds": round(self.seconds, 2),
            "mode": self.mode,
        }


class Terminal:
    def __init__(self, workspace: Path) -> None:
        self.workspace = workspace
        self.workspace.mkdir(parents=True, exist_ok=True)
        (self.workspace / "downloads").mkdir(exist_ok=True)
        self._root = self.workspace.resolve()
        self._locks: dict[str, asyncio.Lock] = {}
        self.bwrap = shutil.which("bwrap")
        self.network = os.environ.get("COMPUTER_SANDBOX_NETWORK", "on").lower() != "off"
        # The kernel-facing hardening (`_sandboxed`); off only when the operator says so.
        self.seccomp = _on("COMPUTER_SANDBOX_SECCOMP")
        self.seccomp_file = os.environ.get("COMPUTER_SANDBOX_SECCOMP_FILE", SECCOMP_FILE)
        self.max_file_mb = _whole("COMPUTER_COMMAND_MAX_FILE_MB", DEFAULT_MAX_FILE_MB)
        self.max_open_files = _whole("COMPUTER_COMMAND_MAX_OPEN_FILES", DEFAULT_MAX_OPEN_FILES)
        self.core_dumps = _on("COMPUTER_COMMAND_CORE_DUMPS", "off")
        self.prlimit = shutil.which("prlimit")
        # Off unless the machine's owner said so: a local command has no sandbox.
        self.local_allowed = os.environ.get("COMPUTER_LOCAL_COMMANDS", "off").lower() in (
            "on",
            "true",
            "1",
        )

    # --- commands ----------------------------------------------------------------------

    async def run(
        self,
        screen_id: str,
        command: str,
        *,
        timeout_s: float,
        local: bool = False,
        network: bool = True,
        secrets: dict[str, str] | None = None,
    ) -> Ran:
        """Run one command for one bot. A bot's commands run one at a time.

        `network` False runs the sandbox with no network at all — how an organization's
        allowlist applies to commands, which a host list cannot hold. `secrets` are the
        organization's team secrets, as environment variables in the sandbox only."""
        if not command.strip():
            raise TerminalError("there is no command to run")
        timeout_s = max(1.0, min(MAX_TIMEOUT_S, timeout_s))
        lock = self._locks.setdefault(screen_id, asyncio.Lock())
        if local:
            if not self.local_allowed:
                raise TerminalError(
                    "running commands on this machine is turned off (COMPUTER_LOCAL_COMMANDS); "
                    "use the sandbox"
                )
            async with lock:
                return await _execute(
                    ["/bin/bash", "-c", command],
                    self._env(local=True),
                    self._root,
                    timeout_s,
                    mode="local",
                )
        if self.bwrap is None:
            raise TerminalError(
                "the sandbox (bubblewrap, `bwrap`) is not installed on the computer"
            )
        env = {**safe_env(secrets), **self._env(local=False)}
        async with lock:
            # Opened for each command and handed to bubblewrap as a descriptor: a filter
            # that went missing since the last command refuses this one.
            filter_fd = self._open_filter()
            try:
                return await _execute(
                    self._limited(self._sandboxed(command, network=network, seccomp_fd=filter_fd)),
                    env,
                    self._root,
                    timeout_s,
                    mode="sandbox",
                    pass_fds=() if filter_fd is None else (filter_fd,),
                )
            finally:
                if filter_fd is not None:
                    os.close(filter_fd)

    def _open_filter(self) -> int | None:
        """The system-call filter, open for bubblewrap; None when it is turned off.
        Missing or unreadable, the command is refused: it never runs unfiltered by
        accident."""
        if not self.seccomp:
            return None
        try:
            fd = os.open(self.seccomp_file, os.O_RDONLY | getattr(os, "O_CLOEXEC", 0))
        except OSError as exc:
            raise TerminalError(
                f"commands are refused: the sandbox's system-call filter ({self.seccomp_file}) "
                f"cannot be read ({exc.strerror or exc}). Rebuild the computer image "
                "(scripts/computer.sh build); COMPUTER_SANDBOX_SECCOMP=off runs commands "
                "without it"
            ) from exc
        if os.fstat(fd).st_size == 0:
            os.close(fd)
            raise TerminalError(
                f"commands are refused: the sandbox's system-call filter ({self.seccomp_file}) "
                "is empty"
            )
        return fd

    def _limited(self, argv: list[str]) -> list[str]:
        """`argv` under the per-command limits: `prlimit` sets them (soft and hard, so the
        command cannot raise them) on itself and then runs bubblewrap, which hands them
        on to everything the command starts."""
        limits: list[str] = []
        if self.max_file_mb:
            limits.append(f"--fsize={self.max_file_mb * 1024 * 1024}")
        if not self.core_dumps:
            limits.append("--core=0")
        if self.max_open_files:
            limits.append(f"--nofile={self.max_open_files}")
        if not limits:
            return argv
        if self.prlimit is None:
            raise TerminalError(
                "commands are refused: `prlimit` (util-linux) is not installed, so the "
                "per-command limits cannot be set"
            )
        return [self.prlimit, *limits, "--", *argv]

    def _env(self, *, local: bool) -> dict[str, str]:
        env = {k: os.environ[k] for k in _SAFE_ENV if k in os.environ}
        env["PATH"] = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        if local:
            env["HOME"] = os.environ.get("HOME", str(self._root))
            env["USER"] = os.environ.get("USER", "")
        else:
            env["HOME"] = "/workspace"
            # Ubuntu's pip refuses `pip install --user` (PEP 668) to protect the system's
            # packages. In the sandbox /usr is read-only, so the only place pip can put
            # anything is the workspace (~/.local): nothing of the system's to protect.
            env["PIP_BREAK_SYSTEM_PACKAGES"] = "1"
        env["WORKSPACE"] = "/workspace" if not local else str(self._root)
        return env

    def _sandboxed(
        self, command: str, *, network: bool = True, seccomp_fd: int | None = None
    ) -> list[str]:
        argv = [
            self.bwrap or "bwrap",
            "--unshare-all",
        ]
        if self.seccomp:
            # A user namespace of its own (explicitly: `--disable-userns` needs it) in which
            # no further one can be made — so nothing in the command can give itself
            # capabilities in a namespace it owns, the usual first step against the kernel.
            argv += ["--unshare-user", "--disable-userns"]
        argv += [
            "--die-with-parent",
            "--new-session",
            "--ro-bind",
            "/usr",
            "/usr",
            "--proc",
            "/proc",
            "--dev",
            "/dev",
            "--tmpfs",
            "/tmp",  # noqa: S108 - the sandbox's own private tmpfs, not the host's /tmp
            "--bind",
            str(self._root),
            "/workspace",
            "--chdir",
            "/workspace",
        ]
        if self.network and network:
            argv.append("--share-net")
        for top in ("bin", "lib", "lib64", "sbin"):
            target = Path("/") / top
            if target.is_symlink():
                argv += ["--symlink", os.readlink(target), f"/{top}"]
            elif target.exists():
                argv += ["--ro-bind", str(target), f"/{top}"]
        for path in _RO_ETC:
            if os.path.exists(path):
                argv += ["--ro-bind", path, path]
        # The environment is not on this command line: bwrap is started with exactly the
        # sandbox's (`run`), and its child inherits it — so a team secret is never in
        # an argument another user on this machine could read in the process table.
        if seccomp_fd is not None:
            argv += ["--seccomp", str(seccomp_fd)]
        return [*argv, "/bin/bash", "-c", command]

    # --- the workspace -------------------------------------------------------------------

    def resolve(self, raw: str) -> Path:
        """`/workspace/a/b.csv`, `a/b.csv` or `/a/b.csv` → a path inside the workspace.

        Links are resolved, and the result must still be inside: a link to `/etc` or to
        a browser profile names nothing a bot may use. That is the check a path passes
        once; what is then opened is opened by `_open_dir`, which follows no link, so a
        link made after this check is refused rather than followed."""
        text = (raw or "").strip()
        if "\x00" in text:
            raise TerminalError(f"{raw!r} is not a path")
        for prefix in ("/workspace/", "/workspace"):
            if text == prefix.rstrip("/") or text.startswith(prefix):
                text = text[len(prefix) :]
                break
        candidate = (self._root / text.lstrip("/")).resolve()
        if candidate != self._root and not candidate.is_relative_to(self._root):
            raise TerminalError(f"{raw} is outside /workspace")
        return candidate

    def _parts(self, path: Path) -> tuple[str, ...]:
        return path.relative_to(self._root).parts

    def _open_dir(self, parts: Sequence[str], *, create: bool = False) -> int:
        """A descriptor for the folder `parts` below the workspace root, reached one
        folder at a time with no link followed — and made on the way when `create`. A
        link anywhere on the way is refused: `resolve` already turned the links a bot
        made on purpose into the real path, so a link found here is one that appeared
        since, and following it is exactly the race this exists to close."""
        fd = os.open(self._root, os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_CLOEXEC", 0))
        try:
            for part in parts:
                if part in ("", ".", ".."):
                    raise TerminalError(f"{part!r} is not a folder name")
                if create:
                    with contextlib.suppress(FileExistsError):
                        os.mkdir(part, 0o777, dir_fd=fd)
                try:
                    inner = os.open(part, _DIR_FLAGS, dir_fd=fd)
                except FileNotFoundError as exc:
                    raise TerminalError(f"there is no folder {part} in /workspace") from exc
                except OSError as exc:  # ELOOP / ENOTDIR: a link, or a file in the way
                    raise TerminalError(
                        f"{part} in /workspace is a link or a file, not a folder"
                    ) from exc
                os.close(fd)
                fd = inner
            return fd
        except BaseException:
            os.close(fd)
            raise

    def _open_file(self, raw: str) -> tuple[Path, BinaryIO]:
        """The workspace file `raw` names, open for reading, and where it is. Opened
        without following a link, from a folder reached the same way."""
        path = self.resolve(raw)
        parts = self._parts(path)
        if not parts:
            raise TerminalError(f"there is no file {raw} in /workspace")
        folder = self._open_dir(parts[:-1])
        try:
            fd = os.open(parts[-1], _READ_FLAGS, dir_fd=folder)
        except FileNotFoundError as exc:
            raise TerminalError(f"there is no file {raw} in /workspace") from exc
        except OSError as exc:
            raise TerminalError(f"{raw} is not a file in /workspace") from exc
        finally:
            os.close(folder)
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            os.close(fd)
            raise TerminalError(f"there is no file {raw} in /workspace")
        return path, os.fdopen(fd, "rb")

    def shown(self, path: Path) -> str:
        """A path as a bot names it. Not resolved: a link in the workspace is shown where
        it is, whatever it points at."""
        try:
            rel = path.relative_to(self._root).as_posix()
        except ValueError:
            rel = path.resolve().relative_to(self._root).as_posix()
        return "/workspace" + ("" if rel == "." else f"/{rel}")

    def listing(self, raw: str = "/workspace") -> list[dict[str, Any]]:
        folder = self.resolve(raw)
        try:
            fd = self._open_dir(self._parts(folder))
        except TerminalError as exc:
            raise TerminalError(f"{raw} is not a folder in /workspace") from exc
        rows: list[tuple[str, bool, bool, os.stat_result]] = []
        try:
            with os.scandir(fd) as entries:
                for entry in entries:
                    try:
                        info = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    # A link is listed, never followed: where it points may be outside.
                    link = stat.S_ISLNK(info.st_mode)
                    rows.append((entry.name, link, stat.S_ISDIR(info.st_mode), info))
        finally:
            os.close(fd)
        rows.sort(key=lambda r: (r[1] or not r[2], r[0].lower()))
        out: list[dict[str, Any]] = []
        for name, link, is_folder, info in rows[:LIST_ENTRIES]:
            out.append(
                {
                    "name": name,
                    "path": self.shown(folder / name),
                    "folder": is_folder,
                    "link": link,
                    "bytes": 0 if is_folder or link else info.st_size,
                    "modified": info.st_mtime,
                }
            )
        return out

    def read(self, raw: str) -> tuple[Path, bytes]:
        path, handle = self._open_file(raw)
        with handle:
            size = os.fstat(handle.fileno()).st_size
            if size > MAX_FILE_BYTES:
                raise TerminalError(
                    f"{raw} is {size / 1_048_576:.1f} MB; files over "
                    f"{MAX_FILE_BYTES // 1_048_576} MB stay in the workspace"
                )
            return path, handle.read(MAX_FILE_BYTES + 1)

    def copy_out(self, raw: str, target: Path) -> Path:
        """Copy the workspace file `raw` to `target`, outside the workspace (a page's
        upload folder). The copy is what is handed on, so a link swapped in after this
        cannot change what a site receives."""
        path, handle = self._open_file(raw)
        with handle, open(target, "wb") as out:
            shutil.copyfileobj(handle, out, 1 << 20)
        return path

    def write(self, raw: str, data: bytes) -> Path:
        if len(data) > MAX_FILE_BYTES:
            raise TerminalError(f"files over {MAX_FILE_BYTES // 1_048_576} MB cannot be copied")
        path = self.resolve(raw)
        parts = self._parts(path)
        if not parts or raw.strip().endswith("/"):
            raise TerminalError(f"{raw} is a folder; name the file, e.g. {raw.rstrip('/')}/a.txt")
        folder = self._open_dir(parts[:-1], create=True)
        try:
            self._place(folder, parts[-1], lambda out: out.write(data), replace=True)
        finally:
            os.close(folder)
        return path

    def _place(
        self, folder: int, name: str, fill: Any, *, replace: bool, names: Iterable[str] = ()
    ) -> str:
        """Write a file into the open `folder`: under a fresh name nothing can already
        have (`O_EXCL` refuses even a dangling link), then moved to `name`. With
        `replace`, onto `name` whatever is there — a rename replaces a link rather than
        writing through it, and a folder or a link found there is refused all the same.
        Without, to the first of `name` and `names` that nothing at all is at yet: a
        hard link to the fresh file, which fails if the name is taken. Returns the name."""
        temp = f".{name[:100]}.{_secrets.token_hex(6)}.part"
        fd = os.open(temp, _NEW_FILE_FLAGS, 0o644, dir_fd=folder)
        try:
            with os.fdopen(fd, "wb") as out:
                fill(out)
            if replace:
                with contextlib.suppress(FileNotFoundError):
                    there = os.stat(name, dir_fd=folder, follow_symlinks=False)
                    if stat.S_ISDIR(there.st_mode) or stat.S_ISLNK(there.st_mode):
                        raise TerminalError(
                            f"{name} in /workspace is a folder or a link; name another file"
                        )
                os.replace(temp, name, src_dir_fd=folder, dst_dir_fd=folder)
                return name
            for candidate in (name, *names):
                try:
                    os.link(temp, candidate, src_dir_fd=folder, dst_dir_fd=folder)
                except FileExistsError:
                    continue
                return candidate
            raise TerminalError("too many downloads with that name")
        finally:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(temp, dir_fd=folder)

    @staticmethod
    def _download_names(suggested: str) -> tuple[str, Iterator[str]]:
        name = "".join(c for c in suggested if c not in '/\\:*?"<>|\x00').strip(" .")
        name = name[:200] or "download"
        stem, dot, ext = name.rpartition(".")
        if not dot or not stem:
            stem, ext = name, ""
        return name, (f"{stem}-{n}" + (f".{ext}" if ext else "") for n in range(2, 1000))

    def keep_download(self, source: Path, suggested: str) -> Path:
        """Move a finished download — saved outside the workspace — into
        `downloads/<name>`, numbered when taken. The folder is reached without following
        a link and the name is claimed only if nothing is there, so a link a command
        planted in `downloads` is never written through."""
        name, others = self._download_names(suggested)
        folder = self._open_dir(("downloads",), create=True)
        try:

            def fill(out: BinaryIO) -> None:
                with open(source, "rb") as src:
                    shutil.copyfileobj(src, out, 1 << 20)

            kept = self._place(folder, name, fill, replace=False, names=others)
        finally:
            os.close(folder)
        return self._root / "downloads" / kept


async def _execute(
    argv: list[str],
    env: dict[str, str],
    cwd: Path,
    timeout_s: float,
    *,
    mode: str,
    pass_fds: tuple[int, ...] = (),
) -> Ran:
    started = time.monotonic()
    process = await asyncio.create_subprocess_exec(
        *argv,
        cwd=str(cwd),
        env=env,
        stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
        start_new_session=True,
        pass_fds=pass_fds,
    )
    kept = {"stdout": bytearray(), "stderr": bytearray()}
    cut = {"stdout": False, "stderr": False}

    async def drain(stream: asyncio.StreamReader | None, name: str) -> None:
        if stream is None:
            return
        while chunk := await stream.read(8192):
            room = OUTPUT_BYTES - len(kept[name])
            if room > 0:
                kept[name] += chunk[:room]
            if len(chunk) > room:
                cut[name] = True

    readers = [
        asyncio.create_task(drain(process.stdout, "stdout")),
        asyncio.create_task(drain(process.stderr, "stderr")),
    ]
    timed_out = False
    try:
        await asyncio.wait_for(process.wait(), timeout=timeout_s)
    except TimeoutError:
        timed_out = True
    # The command's own process group, whatever it left running in the background — a
    # `server &` would otherwise hold the pipes open and outlive the command it was.
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(process.pid, signal.SIGKILL)
    with contextlib.suppress(Exception):
        await asyncio.wait_for(process.wait(), timeout=5)
    with contextlib.suppress(TimeoutError):
        await asyncio.wait_for(asyncio.gather(*readers, return_exceptions=True), timeout=5)
    for reader in readers:
        reader.cancel()
    stdout = bytes(kept["stdout"]).decode("utf-8", errors="replace")
    stderr = bytes(kept["stderr"]).decode("utf-8", errors="replace")
    if timed_out:
        stderr += f"\n(stopped: the command ran past its {timeout_s:.0f}s timeout)"
    return Ran(
        exit_code=None if timed_out else process.returncode,
        stdout=stdout,
        stderr=stderr,
        truncated=cut["stdout"] or cut["stderr"],
        timed_out=timed_out,
        seconds=time.monotonic() - started,
        mode=mode,
    )
