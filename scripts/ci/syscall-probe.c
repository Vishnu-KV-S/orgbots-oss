/* The system calls a bot's command must not be able to make (docker/computer/
 * command-seccomp.py), each tried once with harmless arguments, from inside the sandbox.
 * scripts/ci/test-isolation.sh compiles it statically and runs it as a bot command.
 *
 * Prints one line per call: "<name> blocked <errno>" when the filter refused it (EPERM,
 * or ENOSYS for clone3), else "<name> NOT-blocked <result or errno>" — a call that got
 * past the filter fails with EFAULT/EINVAL from the kernel itself, or succeeds.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static int failures = 0;

static void report(const char *name, long rc, int err, int want) {
    if (rc == -1 && err == want) {
        printf("%s blocked %s\n", name, strerror(err));
    } else {
        failures++;
        if (rc == -1)
            printf("%s NOT-blocked errno=%s\n", name, strerror(err));
        else
            printf("%s NOT-blocked rc=%ld\n", name, rc);
    }
}

#define TRY(name, want, call)                     \
    do {                                          \
        errno = 0;                                \
        long rc_ = (long)(call);                  \
        report(name, rc_, errno, want);           \
    } while (0)

int main(void) {
    TRY("bpf", EPERM, syscall(SYS_bpf, 0, NULL, 0));
    TRY("userfaultfd", EPERM, syscall(SYS_userfaultfd, 0));
    TRY("io_uring_setup", EPERM, syscall(SYS_io_uring_setup, 1, NULL));
    TRY("keyctl", EPERM, syscall(SYS_keyctl, 0, -3, 0));
    TRY("perf_event_open", EPERM, syscall(SYS_perf_event_open, NULL, 0, -1, -1, 0));
    TRY("ptrace", EPERM, syscall(SYS_ptrace, 0 /* PTRACE_TRACEME */, 0, 0, 0));
    TRY("clone3", ENOSYS, syscall(SYS_clone3, NULL, 0));
    TRY("unshare(user)", EPERM, syscall(SYS_unshare, CLONE_NEWUSER));
    TRY("unshare(net)", EPERM, syscall(SYS_unshare, CLONE_NEWNET));
    TRY("mount", EPERM, syscall(SYS_mount, "none", "/tmp", "tmpfs", 0, NULL));
    TRY("socket(AF_PACKET)", EPERM, socket(17 /* AF_PACKET */, SOCK_RAW, 0));
    TRY("ioctl(TIOCSTI)", EPERM, ioctl(0, 0x5412, "x"));
    /* clone with a namespace flag: refused before a child exists. */
    {
        errno = 0;
        long rc = syscall(SYS_clone, CLONE_NEWNS | SIGCHLD, NULL, NULL, NULL, NULL);
        if (rc == 0) _exit(0);
        if (rc > 0) waitpid((pid_t)rc, NULL, 0);
        report("clone(CLONE_NEWNS)", rc, errno, EPERM);
    }
    /* An ordinary fork must still work. */
    {
        pid_t pid = fork();
        if (pid == 0) _exit(7);
        int status = 0;
        if (pid > 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 7)
            printf("fork works\n");
        else {
            printf("fork BROKEN\n");
            failures++;
        }
    }
    printf("%s\n", failures ? "SOME-NOT-BLOCKED" : "ALL-BLOCKED");
    return failures ? 1 : 0;
}
