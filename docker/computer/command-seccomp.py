"""Build the system-call filter every bot command runs under (`runtime.computer.terminal`).

Run at image build time, for the image's own architecture (`docker/computer/Dockerfile`):

    python3 command-seccomp.py /usr/share/orgbots/command-seccomp.bpf

bubblewrap loads the result (`--seccomp FD`) just before it starts the command, so
everything the command runs — a script, `python -c`, a renamed binary — is held to it.
It allows everything except the calls an ordinary program never makes and an attack on
the kernel or a neighbour usually starts with:

- tracing and reading other processes (`ptrace`, `process_vm_*`, `kcmp`);
- eBPF, perf events, userfaultfd, io_uring and the kernel keyring — the subsystems most
  local-privilege-escalation bugs of the last years went through;
- mounting, new namespaces (`unshare`, `setns`, and `clone` with any namespace flag),
  modules, kexec, reboot, swap, accounting and quotas;
- open-by-handle (a way out of a mount namespace), `vmsplice`, `syslog`, raw I/O ports,
  `uselib`, `personality`;
- faking keyboard input to a terminal (`TIOCSTI`, `TIOCLINUX`) and raw packet sockets
  (`AF_PACKET`).

Each is refused with EPERM, as a call the program may handle, not a kill. `clone3` gets
ENOSYS: its flags are in memory a filter cannot read, and glibc then falls back to
`clone`, whose flags it can. A call from another architecture's ABI (32-bit x86 on an
x86_64 host) does not match the filter's architecture and is killed (libseccomp's
default for a foreign architecture).

`clone`'s flags are its first argument on both x86_64 and aarch64 (only s390 swaps the
first two), so the same rule holds on both.
"""

from __future__ import annotations

import errno
import sys

import seccomp  # python3-seccomp, the libseccomp bindings

DENIED = [
    "ptrace",
    "process_vm_readv",
    "process_vm_writev",
    "kcmp",
    "bpf",
    "perf_event_open",
    "userfaultfd",
    "keyctl",
    "add_key",
    "request_key",
    "io_uring_setup",
    "io_uring_enter",
    "io_uring_register",
    "mount",
    "umount2",
    "pivot_root",
    "move_mount",
    "open_tree",
    "fsopen",
    "fsconfig",
    "fsmount",
    "fspick",
    "mount_setattr",
    "unshare",
    "setns",
    "init_module",
    "finit_module",
    "delete_module",
    "kexec_load",
    "kexec_file_load",
    "reboot",
    "swapon",
    "swapoff",
    "acct",
    "quotactl",
    "lookup_dcookie",
    "name_to_handle_at",
    "open_by_handle_at",
    "vmsplice",
    "syslog",
    "iopl",
    "ioperm",
    "uselib",
    "personality",
]

NAMESPACE_FLAGS = (
    0x00000080,  # CLONE_NEWTIME
    0x00020000,  # CLONE_NEWNS
    0x02000000,  # CLONE_NEWCGROUP
    0x04000000,  # CLONE_NEWUTS
    0x08000000,  # CLONE_NEWIPC
    0x10000000,  # CLONE_NEWUSER
    0x20000000,  # CLONE_NEWPID
    0x40000000,  # CLONE_NEWNET
)
TIOCSTI = 0x5412
TIOCLINUX = 0x541C
AF_PACKET = 17


def build() -> seccomp.SyscallFilter:
    f = seccomp.SyscallFilter(defaction=seccomp.ALLOW)
    eperm = seccomp.ERRNO(errno.EPERM)
    for name in DENIED:
        try:
            f.add_rule(eperm, name)
        except (RuntimeError, ValueError) as exc:
            # A call this architecture does not have (iopl/ioperm on aarch64): nothing
            # to refuse. Said, so a build log shows what the filter holds.
            print(f"command-seccomp: {name}: not on this architecture ({exc})", file=sys.stderr)
    f.add_rule(seccomp.ERRNO(errno.ENOSYS), "clone3")
    for bit in NAMESPACE_FLAGS:
        f.add_rule(eperm, "clone", seccomp.Arg(0, seccomp.MASKED_EQ, bit, bit))
    for request in (TIOCSTI, TIOCLINUX):
        f.add_rule(eperm, "ioctl", seccomp.Arg(1, seccomp.MASKED_EQ, 0xFFFFFFFF, request))
    f.add_rule(eperm, "socket", seccomp.Arg(0, seccomp.EQ, AF_PACKET))
    return f


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: command-seccomp.py OUTPUT.bpf")
    with open(sys.argv[1], "wb") as out:
        build().export_bpf(out)


if __name__ == "__main__":
    main()
