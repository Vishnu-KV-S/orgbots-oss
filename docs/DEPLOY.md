# Deploying to our own server (CI/CD from `main`)

> **Note for this public repository:** the `.github/workflows/deploy.yml` workflow and its
> self-hosted runner are not included. Never attach a self-hosted runner to a public
> repository: anyone who can trigger a workflow could run code on your server. Use this
> guide as a reference for your own private deployment.

Every push to `main` deploys Orgbots to a server it shares with another app.
It works the same way as the other app's pipeline. A **self-hosted GitHub Actions runner on
that server** builds the images there and restarts the container. Nothing is pushed to
a registry, no SSH key is stored in GitHub, and no inbound port is opened.

| | |
|---|---|
| Workflow | `.github/workflows/deploy.yml`: push to `main` (code changes only), or run it by hand |
| Steps | `scripts/ci/deploy.sh`: build → smoke test → database backup → release |
| Runner | `orgbots-app` label, user `gh-runner-orgbots`, unit `github-runner-orgbots` |
| Container | `orgbots` on `127.0.0.1:3100` (the other app has `:3000`), data in volume `orgbots-data` |
| Settings | `/etc/orgbots/env` (root:orgbots-deploy, 0640) |
| Backups | `/opt/orgbots/backups/orgbots-*.dump` (the newest 7, `pg_dump -Fc`) |

The other app's runner, directories and containers are not touched. The two runners can
build at the same time, and builds share CPU with both live apps.

## Security model

Each person, team or organization gets one **computer** (Chrome desktop) and one
**shell** (where its bots' commands run under bubblewrap). Both are containers that the
runtime starts through the Docker socket (`src/runtime/gateway/computers.py`). There are
three layers, so an escape from one is not an escape from all:

1. **A microVM each (Kata Containers).** With
   `RUNTIME_COMPUTER_DOCKER_RUNTIME=io.containerd.kata.v2`, every computer and every
   shell is a small VM (Cloud Hypervisor, or QEMU as the fallback) with its own kernel.
   A bot that escapes Chrome's sandbox or bubblewrap and then the container lands in a
   throwaway VM, not on this server. This is the same model as one microVM per user.
   Docker's default runtime stays `runc`, so the other app's containers are unchanged.
2. **The firewall** (`scripts/computer-firewall.sh`, unit `orgbots-computer-firewall`).
   Traffic from the computers' range (`RUNTIME_COMPUTER_SUBNETS`) may reach the
   internet only. It is dropped to this host (any address, any port: the other app's Redis,
   Ollama and the rest), to private, link-local and metadata addresses (the LAN,
   `169.254.169.254`), and to each of `ORGBOTS_BLOCKED_HOSTS`. A Kata VM's traffic still
   leaves through its container's veth onto the Docker bridge, so these rules hold it.
   Each owner's two containers also sit on networks of their own with
   `enable_icc=false`, so two owners' computers cannot reach each other.
3. **Two-step sign-in for owners and admins.** With
   `RUNTIME_REQUIRE_TWO_STEP_FOR_ADMINS=true`, an owner or admin who has not turned on
   two-step sign-in can reach nothing but `/v1/auth`. The web app shows only the
   two-step setup until it is on. A leaked sign-in link alone can't take over the
   organization. The phone app has no such screen yet, so turn two-step sign-in on in
   the web app first.

Commands go from the runtime straight to the shell over `docker exec` (`socat` into the
shell's socket, on a tmpfs only the shell mounts). Under Kata the computer and the shell
are two VMs, and a socket on a shared volume would not cross between them. The computer
itself refuses commands (`COMPUTER_COMMANDS=off`).

### What Kata changes, ignores or relaxes

| HostConfig | Under Kata |
|---|---|
| `CapDrop: ALL`, `no-new-privileges`, `IpcMode`/`CgroupnsMode: private`, empty `MaskedPaths`/`ReadonlyPaths` | Applied by the Kata agent inside the guest, the same as under runc, but against the guest kernel. |
| `seccomp=unconfined` | Kata does not apply container seccomp profiles in the guest at all (`disable_guest_seccomp = true`). Ours is unconfined anyway (Chrome's sandbox and bubblewrap need user namespaces), so nothing is lost. The hypervisor runs under its own seccomp filter on the host. The commands' own filter (Containment, below) is loaded by bubblewrap inside the guest, so it holds under Kata too. |
| AppArmor | No AppArmor in the guest, and the host's profiles do not apply to a VM. Nothing is lost: the computer's `docker-default` adds little behind Chrome's sandbox, and the shell was unconfined. Under runc the shell uses `orgbots-shell` (`RUNTIME_COMPUTER_SHELL_APPARMOR`), which `install-runner.sh` loads. It is unconfined but allowed user namespaces, because Ubuntu 24.04 (`kernel.apparmor_restrict_unprivileged_userns=1`) otherwise stops bubblewrap with "setting up uid map: Permission denied". That breaks every bot command, and it was already happening on `main`. |
| `Memory` | The VM boots with a 512 MB base (`KATA_BASE_MEMORY_MB`, written by `install-kata.sh`), and the container's limit is hot-plugged on top. Inside, the cgroup limit is `Memory` as before. On the host the VM's own overhead (hypervisor, virtiofsd) is outside Docker's cgroup (`sandbox_cgroup_only = false`), and `docker stats` does not show a VM's real usage. `test-isolation.sh` reports it from the processes' PSS instead. |
| `NanoCpus` | vCPUs hot-plugged (1 base + the limit rounded up). The cgroup's `cpu.max` inside applies the exact fraction. |
| `PidsLimit` | The guest cgroup's `pids.max`. |
| `ShmSize` | `/dev/shm` is a tmpfs inside the guest, of the same size, so it counts against the VM's memory. |
| `docker exec` | Works through the Kata agent (vsock). The runtime reaches every computer this way. |
| Named volumes | Shared into the VM over virtio-fs. The workspace volume is mounted by both VMs, and a file one writes is seen by the other within about a second (`virtio_fs_cache = auto`). |
| Networks | The container's veth is redirected into the VM (`tcfilter`), so the per-owner bridges, `enable_icc=false`, `DOCKER-USER` and `INPUT` all apply unchanged. |
| DNS | Changed. On a network of its own Docker writes `nameserver 127.0.0.11` (its embedded resolver) into `/etc/resolv.conf`, even with `--dns`. That resolver lives in the container's network namespace on the host, and inside the VM nothing answers there ("write to 127.0.0.11: Connection refused"), so every lookup failed: Chrome showed `ERR_TUNNEL_CONNECTION_FAILED` and commands said "Could not resolve host". Under Kata the runtime mounts `/etc/orgbots/resolv.conf` (`RUNTIME_COMPUTER_RESOLV_CONF`) read-only over it in the computer and the shell, so they ask `ORGBOTS_COMPUTER_DNS` themselves. Under runc nothing is mounted and Docker's resolver works as before. |

**The DNS trade-off.** Under Kata a bot's lookups go straight from its computer to the
public resolvers in `ORGBOTS_COMPUTER_DNS` (default `1.1.1.1,8.8.8.8`), not through the
host's resolver, so those providers see the names bots look up, from the server's
address. Computers also lose Docker's container-name DNS; they don't use it (nothing of
ours is reachable from them, and the runtime reaches them by `docker exec`). Only public
IPv4 resolvers are accepted: the computers' firewall drops private, loopback and
link-local addresses, so an internal resolver could not be reached anyway. Port 53 to
those addresses is exempt from the new-connection rate (a heavy page makes many
lookups), after the private drops. To change them, set `ORGBOTS_COMPUTER_DNS` and re-run
`sudo bash scripts/ci/install-runner.sh --no-register`, which rewrites
`/etc/orgbots/resolv.conf` (root, 0644) and reloads the firewall. Existing computers
read the new file on their next start. A computer without exactly this read-only mount
is recreated the next time it is used, its volumes and logins kept (`_hardened`).

Kata needs `/dev/kvm`: bare metal with VT-x/AMD-V, or a VM with nested virtualization.

## Containment: no bot can harm another owner, the other app or the server

A bot's command can be anything: a script it wrote, `python -c`, a binary it downloaded,
`echo … | base64 -d | sh`. **A list of forbidden command text is not a security
boundary**: every entry has a dozen spellings that get past it. So nothing here depends
on recognising a bad command. Every command and every page is made **harmless whatever
it does**, and every shared resource is **capped per owner**. Each layer below holds on
its own:

1. **A microVM** per computer and shell (Kata, above): a kernel exploit lands in a
   throwaway VM.
2. **No kernel attack surface for commands.** Every command runs under bubblewrap in a
   user namespace that may make no other (`--unshare-user --disable-userns`), with a
   system-call filter built into the image (`docker/computer/command-seccomp.py` →
   `/usr/share/orgbots/command-seccomp.bpf`, root-owned, 0444). It refuses `ptrace`,
   `process_vm_*`, `bpf`, `perf_event_open`, `userfaultfd`, the keyring, `io_uring`,
   mounts, `unshare`/`setns` and `clone` with any namespace flag, modules, kexec,
   open-by-handle, `TIOCSTI` and `AF_PACKET` sockets (EPERM; `clone3` gets ENOSYS so libc
   falls back to `clone`). Threads, subprocesses, venvs, git and Node keep working, at
   no measurable cost per command. If the filter file is missing or unreadable,
   commands are **refused**, never run unfiltered.
3. **Per-command limits** (`prlimit`): files up to 2 GB, no core dumps, 4096 open
   files. No `RLIMIT_NPROC`: it counts every process of the user, so concurrent commands
   would share it. The shell's `PidsLimit` bounds a fork bomb to its owner.
4. **Per-owner quotas.**
   - Disk: each owner's volumes live on an XFS filesystem with project quotas
     (`/var/lib/orgbots-volumes`), limited to `RUNTIME_COMPUTER_DISK_QUOTA_GB`. An owner
     who fills theirs gets "No space left on device", and nobody else does.
   - Computer and shell run with a **read-only root**. Only size-limited tmpfs
     (`/tmp`, `/var/tmp`, the home folder, Chrome's policy folder, the shell's socket)
     and their own volumes can be written.
   - Docker logs are rotated (10 MB × 3 per container, 20 MB × 5 for `orgbots`).
   - `orgbots-disk-guard` stops every computer if any disk falls under 15 % free.
   - **CPU:** `CpuShares 512` (cgroup v2 `cpu.weight` 20 against 100 for every other
     service), so the other app wins under contention. Memory and PID limits are as before.
   - **Disk I/O:** `BlkioWeight` maps to `io.weight`, which only the BFQ scheduler
     honours (NVMe defaults to `none`, so it usually does nothing). The hard cap that
     works with any scheduler is `RUNTIME_COMPUTER_IO_WRITE_MBPS` on the devices in
     `RUNTIME_COMPUTER_IO_DEVICES` (`io.max`). It is off by default.
5. **Network caps** (`scripts/computer-firewall.sh`, per computer):
   - no SMTP (25, 465, 587, 2525) and no mining-pool ports;
   - new connections held to 20/s after a burst of 100;
   - at most 300 open TCP connections;
   - uploads held to 4 MiB/s and downloads to 8 MiB/s.

   The rules sit after the existing drops of private addresses and of this host. The
   upload cap comes before the rule that lets replies through, so it counts every
   packet; downloads have a chain of their own (`ORGBOTS-COMPUTERS-DL`). Email
   connectors run in the `orgbots` container, not a computer, so they are not affected.
6. **The browser**, through Chrome's managed policies:
   - the JIT is off (`DefaultJavaScriptJitSetting: 2`);
   - Safe Browsing is on, and dangerous downloads are blocked;
   - no extensions, no sync, no browser sign-in;
   - the image's URL blocklist plus `RUNTIME_COMPUTER_URL_BLOCKLIST`.
7. **The tripwire and approvals.** A command matching a tripwire pattern
   (`RUNTIME_COMMAND_TRIPWIRE`: `rm -rf`, a pipe into a shell, `curl`/`wget` into an
   interpreter, `base64 -d`, `chmod +s`, `nc`/`ncat`/`socat`, `dd if=`, `mkfs`, a fork
   bomb, `/dev/tcp/`, `xmrig`, `stratum+tcp`) always asks its person first, even under
   *Always allow*, but never overrides *Never allow*. The approval card says which text
   matched. It is a tripwire for a person to look, not a wall: the layers above are what
   make the command harmless.
8. **Snapshots.** Every owner's workspace is tarred daily (read-only), and 7 are kept
   (below).

### Containment settings

In `/etc/orgbots/env`. `install-runner.sh` writes each one there commented out at its
default. Every restriction has a value that turns it off and restores the behaviour
from before it.

| Setting | Default | What it does (off value) |
|---|---|---|
| `RUNTIME_COMPUTER_SANDBOX_NETWORK` | `true` | Commands reach the internet. `false`: none at all (pip, curl fail); the browser is unaffected. |
| `RUNTIME_COMPUTER_COMMAND_SECCOMP` | `true` | The syscall filter and no user namespaces. `false`: neither. |
| `RUNTIME_COMPUTER_COMMAND_MAX_FILE_MB` | `2048` | Largest file a command writes (`0`: no limit). |
| `RUNTIME_COMPUTER_COMMAND_MAX_OPEN_FILES` | `4096` | Open files per command process (`0`: the container's). |
| `RUNTIME_COMPUTER_COMMAND_CORE_DUMPS` | `false` | Core dumps from commands. |
| `RUNTIME_COMMAND_TRIPWIRE` | built-in list | JSON list of regexes that always ask first (`[]`: off). |
| `RUNTIME_COMPUTER_CHROME_JIT` | `off` | Chrome's JavaScript JIT (`on`: as Chrome ships). |
| `RUNTIME_COMPUTER_CHROME_LOCKDOWN` | `true` | Safe Browsing, dangerous downloads blocked, no extensions, sync or browser sign-in (`false`: none). |
| `RUNTIME_COMPUTER_URL_BLOCKLIST` | empty | More URL patterns no bot browser may open (comma separated, Chrome's syntax). |
| `RUNTIME_COMPUTER_READ_ONLY_ROOT` | `true` | Read-only root, tmpfs for the paths that must be writable (`false`: writable). |
| `RUNTIME_COMPUTER_TMP_MB` | `512` | Size of each container's `/tmp`. |
| `RUNTIME_COMPUTER_LOG_MAX_SIZE` / `_FILES` | `10m` / `3` | Docker log rotation per computer and shell (empty size: Docker's default). |
| `RUNTIME_COMPUTER_CPU_SHARES` | `512` | CPU weight under contention (`0`: Docker's 1024). |
| `RUNTIME_COMPUTER_IO_WEIGHT` | `0` | `BlkioWeight` 10–1000 (BFQ only). |
| `RUNTIME_COMPUTER_IO_WRITE_MBPS` / `_DEVICES` | `0` / empty | Hard write cap per device. |
| `RUNTIME_COMPUTER_VOLUMES_ROOT` | `/var/lib/orgbots-volumes` (set by the installer) | Volumes on the quota filesystem (empty: Docker's own, no quota). |
| `RUNTIME_COMPUTER_DISK_QUOTA_GB` | `10` | Each owner's disk, logins plus workspace (`0`: no limit). |
| `ORGBOTS_VOLUMES_SIZE` | `100G` | The sparse image `/opt/orgbots/volumes.img`. Raise it and re-run the installer to grow it. |
| `ORGBOTS_VOLUMES_DEVICE` | empty | A spare partition to use instead of the image (formatted only if it has no filesystem). |
| `ORGBOTS_MIN_FREE_PERCENT` | `15` | Below this, the disk guard stops computers and `deploy.sh` refuses to release. |
| `ORGBOTS_SNAPSHOT_KEEP` | `7` | Daily snapshots kept per owner. |
| `ORGBOTS_SMTP_PORTS` | `25,465,587,2525` | Reset (empty: allowed). |
| `ORGBOTS_BLOCKED_PORTS` | `3333,4444,5555,7777,14444,45700` | Mining pools' ports, reset (empty: allowed). |
| `ORGBOTS_NEW_CONN_RATE` / `_BURST` | `20/sec` / `100` | New connections per computer (empty rate: no limit). |
| `ORGBOTS_MAX_CONNECTIONS` | `300` | Open TCP connections per computer (empty: no cap). |
| `ORGBOTS_UPLOAD_RATE` / `_BURST` | `4mb/s` / `16mb` | Per computer; hashlimit's `mb` is MiB (empty rate: no cap). |
| `ORGBOTS_DOWNLOAD_RATE` / `_BURST` | `8mb/s` / `32mb` | Per computer (empty rate: no cap). |
| `ORGBOTS_COMPUTER_DNS` | `1.1.1.1,8.8.8.8` | Public IPv4 resolvers computers ask under Kata, written to `/etc/orgbots/resolv.conf` by the installer (re-run it after a change); port 53 to them skips the new-connection rate. |
| `RUNTIME_COMPUTER_RESOLV_CONF` | `/etc/orgbots/resolv.conf` (set by the installer) | Mounted read-only at `/etc/resolv.conf` in each computer and shell under Kata; ignored on runc (empty: Docker's own, which resolves nothing inside a Kata VM). |

The `RUNTIME_*` settings are read when a computer is made. A computer started under
other values is recreated the next time it is used (`_hardened`), and its volumes and
logins are kept. The `ORGBOTS_*` network settings take effect on
`sudo systemctl reload orgbots-computer-firewall`.

### Why each design choice

- **The policy file is written at start, by the computer's user.** Chrome doesn't merge
  one list policy across two files in its managed folder; one file wins. So the image
  keeps its policies read-only in `/usr/share/orgbots/`, and `start-computer` writes the
  merged file into the managed folder (a tmpfs under the read-only root). Chrome is not
  started if that fails. The folder belongs to the same user Chrome runs as. That is no
  weaker than before: anything running as that user could already ignore policies, and
  no page or command can write there.
- **Volume folders come from a root helper, not pre-made.** The runtime can't make host
  folders, and owners are not known in advance. Folders made by a timer would race the
  first start, and a missing folder fails the mount. So the runtime asks
  `orgbots-quota.socket` (root, socket-activated, reachable only by the `docker` group,
  one validated volume name per connection). The helper makes the folder, owned by uid
  1000, and puts it under its owner's project quota before Docker binds it. If the
  helper doesn't answer, the computer doesn't start: a volume is never made outside the
  quota. `orgbots-quota.timer` reapplies every quota every 10 minutes, which also
  picks up a changed `RUNTIME_COMPUTER_DISK_QUOTA_GB`.
- **The mount unit is `var-lib-orgbots\x2dvolumes.mount`**, because systemd names a
  mount unit after its path. It is ordered before Docker but never required by it. If
  it fails, Docker and the other app start as always, and computers fail to start (their
  folders are not there) rather than writing to the root disk.
- **JIT off costs speed, not features.** Measured in the test VM (Chrome, arm64): a
  pure-JavaScript loop is about 8× slower (≈820 ms vs ≈100 ms). Page loads were within
  noise (The Verge 4.3–5.6 s vs 4.4–4.5 s, Google Maps 1.2–2.0 s vs 1.4–2.0 s, BBC News
  0.5–1.3 s vs 0.6–0.8 s). WebAssembly is unavailable with the JIT off, so a site that
  needs it (some editors, games, video tools) won't work. Turn it back on with
  `RUNTIME_COMPUTER_CHROME_JIT=on`.
- **Removing a volume leaves its folder.** Docker never deletes a bind volume's folder.
  To get rid of an owner's files for good, run `docker volume rm` and then
  `sudo rm -rf /var/lib/orgbots-volumes/<volume name>`.
- **XFS project quotas report `ENOSPC`.** A full owner sees "No space left on device",
  as if their own disk were that size, not "Disk quota exceeded".

### Restoring a deleted file

```sh
sudo orgbots-workspace-snapshot list o-<owner key>            # or m-… / t-…
sudo orgbots-workspace-snapshot restore o-<owner key> orgbots-<UTC time>.tar.zst workspace/report.csv
```

`PATH` is as inside the workspace volume: `workspace/…` for the default profile,
`workspace-<profile>/…` for another. A restore never overwrites a file that is there
now, and it runs as the computer's user (uid 1000), not root. Snapshots are at
`/opt/orgbots/backups/workspaces/<owner>/` (root only, 0600), on the root disk, outside
any quota. The owner key is the `orgbots.computer.owner` label of their containers.

## One-time setup

1. **Get a runner token** (valid 1 hour): GitHub → **Vishnu-KV-S/orgbots → Settings →
   Actions → Runners → New self-hosted runner**. Copy only the `--token` value.
2. **Install it on the server** (over SSH):
   ```sh
   ls /dev/kvm   # must exist: Kata needs KVM
   # any checkout of this repo will do (it is private: clone it the way you clone
   # the other app there, or scp a copy over)
   sudo bash orgbots/scripts/ci/install-runner.sh <TOKEN>
   ```
   This creates the runner user and its sandboxed systemd unit, `/opt/orgbots`, and
   `/etc/orgbots/env` (a template). If the env file already exists, missing settings are
   appended. It also sets up:
   - **Kata** (`scripts/ci/install-kata.sh`): the pinned, checksum-verified 3.x release
     in `/opt/kata`. It checks `/dev/kvm` and `kata-runtime check`, picks Cloud
     Hypervisor (else QEMU), and proves a container boots its own kernel and resolves a
     name on a network of its own with the computers' resolv.conf mounted. It does not
     touch `daemon.json` and never restarts dockerd.
   - **`/etc/orgbots/resolv.conf`** from `ORGBOTS_COMPUTER_DNS`, rewritten whenever the
     setting changes; it refuses private, loopback and link-local addresses. See "The
     DNS trade-off" above.
   - The **computers' firewall** unit, plus an hourly timer that resolves
     `ORGBOTS_BLOCKED_HOSTS` again. Each time it installs the rules it runs `verify` and
     writes the result to `/run/orgbots-firewall/status` (root's, readable by the
     `orgbots-deploy` group), which the deploy's preflight reads.
   - **Automatic security updates** (unattended-upgrades). Docker's own packages are
     included only if dockerd has `live-restore` on, because upgrading Docker restarts
     it. needrestart is set to list services, never restart them (the other app's Redis and
     Ollama). It prints how to add Ubuntu Livepatch for kernel fixes without a reboot.
     `/etc/apt/apt.conf.d/52orgbots-unattended-upgrades` never lets them upgrade
     `redis-server`, `redis-tools` or the NVIDIA driver and CUDA packages (`nvidia-`,
     `libnvidia-`, `cuda-`, `linux-modules-nvidia-`, `linux-objects-nvidia-`,
     `linux-signatures-nvidia-`, `xserver-xorg-video-nvidia-`): upgrading Redis restarts
     the other app's Redis, and upgrading the driver leaves the GPU unusable until a reboot.
     Upgrade those by hand in a quiet moment. If another tool already set an
     unattended-upgrades policy on the host (any `apt.conf.d` file that sets one and is
     not as its package installed it), that policy is left alone: the script writes only
     the blacklist and names the files it found. It warns if a later file clears the
     blacklist.
   - The `orgbots-shell` AppArmor profile (see the table above), so bubblewrap works in
     the shell under runc on Ubuntu 24.04.
   - A snapshot of the containers running before the install, in
     `/opt/orgbots/containers-before-install.tsv`. The isolation test checks they were
     never restarted.
   - The **volumes filesystem** (`orgbots-volumes setup`): `/opt/orgbots/volumes.img`
     (sparse, `ORGBOTS_VOLUMES_SIZE`), XFS with `prjquota`, mounted at
     `/var/lib/orgbots-volumes`. Also `orgbots-quota.socket` (the root helper),
     `orgbots-quota.timer`, and `RUNTIME_COMPUTER_VOLUMES_ROOT` in the env file.
   - `orgbots-disk-guard.timer` (every minute) and `orgbots-workspace-snapshot.timer`
     (daily, 03:30).
   - Every containment setting, commented out at its default, in the env file.

   `--no-register` does everything but the runner. `--no-kata` is for a test machine
   without KVM, never for the server. `--no-volumes` skips the volumes filesystem
   (Docker's own volumes, no quotas).
   Every host addition is named `orgbots-*` (plus the mount unit, named after its path),
   is idempotent, and survives a reboot. None of them restarts or reconfigures Docker.
3. **Edit `/etc/orgbots/env`.** Set at least `RUNTIME_UI_URL=https://<your orgbots
   domain>`, an AI key such as `RUNTIME_DEEPSEEK_API_KEY`, and `ORGBOTS_BLOCKED_HOSTS`
   (your other servers' public IPs or hostnames). Then
   `sudo systemctl reload orgbots-computer-firewall`. Keep
   `RUNTIME_COMPUTER_DOCKER_RUNTIME=io.containerd.kata.v2` and
   `RUNTIME_REQUIRE_TWO_STEP_FOR_ADMINS=true`.
4. **Expose it.** Point a hostname at `http://localhost:3100` the same way the other app's
   domain reaches `localhost:3000`, for example a public hostname on the Cloudflare
   tunnel or a reverse-proxy server block. Never publish 3100 directly.
5. **Deploy.** Push to `main`, or open **Actions → Deploy → Run workflow**.
6. **Make the first owner:**
   ```sh
   docker exec -it orgbots sh -c 'RUNTIME_DATABASE_URL="postgresql+psycopg://runtime:$(cat /data/secrets/postgres-password)@127.0.0.1:${ORGBOTS_PG_PORT:-5432}/runtime" exec /app/.venv/bin/python -m runtime.cli members add-owner you@example.com'
   ```
   Open the link it prints. The app asks you to turn on two-step sign-in before anything
   else.
7. **Move existing computers' volumes onto the quota filesystem** (once, if computers
   ran before this version): `sudo orgbots-volumes migrate`. It removes each owner's
   containers (the runtime recreates them), copies their volumes with logins intact,
   checks the copy, and only then swaps the volume. An owner already over their quota
   is left where they were and reported. The preflight refuses to release until no
   volume is left behind.
8. **Run the isolation test** (below) and keep its output.
9. **Back up the credential key** (`docker exec orgbots cat /data/secrets/credential-keys`)
   somewhere safe, unless you set `RUNTIME_CREDENTIAL_KEYS` in the env file. Without
   that key, saved logins and keys can't be read.

## What a deploy does

0. **Preflight.** It refuses to release unless the env file names the Kata runtime and a
   container under it boots a kernel that is not the host's, and every firewall rule
   is in place. The deploy user cannot read iptables, so for the firewall it reads
   `/run/orgbots-firewall/status`, which the root firewall unit writes each time it
   installs the rules (at boot, on reload, and hourly). It refuses if that file is
   missing or unreadable, or doesn't say `ok` from `orgbots-computer-firewall verify`
   (every rule, each `ORGBOTS_BLOCKED_HOSTS` entry and the network caps). It also
   refuses if the file is older than the unit's or its refresh's last run, if the unit
   isn't active, or if it was written for a different `RUNTIME_COMPUTER_SUBNETS`,
   `ORGBOTS_BLOCKED_HOSTS` or `ORGBOTS_COMPUTER_DNS` than the env file has. Under Kata it
   also refuses if `RUNTIME_COMPUTER_RESOLV_CONF` is unset or its file is missing, or if
   a throwaway Kata container on a network of its own (`orgbots-preflight-dns`, from the
   computers' range) with that file mounted cannot resolve `example.com`. No privileged
   container is involved.
   It also needs every disk to have at least `ORGBOTS_MIN_FREE_PERCENT` free. With
   `RUNTIME_COMPUTER_VOLUMES_ROOT`, the volumes must be mounted with `prjquota`, the
   helper must be listening, and no computer volume may be left to migrate. `release`
   runs it too. `rollback` runs it before it changes anything and only warns about the
   firewall and free disk, which don't change with the image and may be what the bad
   release broke.
1. Builds `agent-org-runtime/computer` (the bots' computers) and `orgbots`, each tagged
   with the commit and `:latest`.
2. Boots the new `orgbots` image on a throwaway volume, with no socket and no secrets,
   and checks that the UI and the API answer. A broken build stops here, and the live
   app is untouched.
3. Runs `pg_dump` of the live database into `/opt/orgbots/backups`.
4. Replaces the container. Migrations run as it starts (`docker/start.sh`). If it does
   not answer within about 3 minutes, the previous image is started again and the job
   fails.
5. Keeps the last 3 builds of each image for rollback.

Running computers keep their image until they stop. The next one to start uses the new
image.

## By hand, on the server

The user must be in the `docker` and `orgbots-deploy` groups.

```sh
scripts/ci/deploy.sh all            # the whole deploy from a checkout
scripts/ci/deploy.sh tags           # builds kept for rollback
scripts/ci/deploy.sh rollback <tag> # back to an earlier build, no rebuild
docker logs -f orgbots
```

You can also roll back from GitHub: **Actions → Deploy → Run workflow** with
*rollback_tag* set.

A rollback across a migration can fail, because older code may not start on a newer
schema. In that case restore the dump taken just before that deploy:

```sh
docker exec -i orgbots sh -c 'PGPASSWORD="$(cat /data/secrets/postgres-password)" \
  pg_restore -h 127.0.0.1 -U runtime -d runtime --clean --if-exists' < /opt/orgbots/backups/<file>.dump
```

## The isolation test

```sh
sudo scripts/ci/test-isolation.sh          # then cleans up; --keep leaves them running
```

It starts two owners' computers and shells with the runtime's own code (the `orgbots`
image, `/etc/orgbots/env`, so the same image, HostConfig and runtime), under the
prefix `isotest`. It checks:

- the guest kernel is not the host's;
- HTTPS to the internet works, from the computer and from a shell command;
- names resolve in the computer and in a shell command, 150 lookups in a row all
  answer, and the browser loads `https://example.com`. Under Kata both containers have
  `RUNTIME_COMPUTER_RESOLV_CONF` mounted read-only at `/etc/resolv.conf`; under runc
  neither has any such mount;
- these are unreachable from the computer:
  - the host's `127.0.0.1:6379` and `:3000`, its LAN IP and the Docker gateway (ports
    6379, 3000 and 22);
  - `169.254.169.254`, the LAN router, `ORGBOTS_TEST_LAN_ADDR` if set, and every
    `ORGBOTS_BLOCKED_HOSTS` entry;
  - the other owner's computer and shell.

  "Unreachable" means a timeout or no route. A refused connection counts as reachable.
  Each row also shows whether the host itself reaches the target, as a control;
- the firewall's drop counters went up during the run;
- the host's processes, files and Docker socket are hidden, and capabilities are zero;
- memory, CPU and PID limits are set, and the memory and PID limits really stop a hog;
- Chrome runs with its own sandbox, the noVNC page answers, and bubblewrap runs a
  command in the shell;
- every container from before the install still runs on runc, with the same ID and
  start time;
- containment:
  - normal work still works: `python3`, `pip install --user`, `git clone`, `curl`, and
    files in `/workspace` (`node` and `ffmpeg` too when the image has them; it doesn't
    today);
  - refused with EPERM: `unshare -r`, `unshare -n`, and from a small C program
    (`scripts/ci/syscall-probe.c`, or a ctypes version where there is no compiler)
    `bpf`, `userfaultfd`, `io_uring_setup`, `keyctl`, `perf_event_open`, `ptrace`,
    `clone3`, `mount`, `AF_PACKET`, `TIOCSTI` and `clone(CLONE_NEWNS)`, while `fork`
    works;
  - a file over the size limit fails, and a fork bomb stays in its owner's shell while
    the other owner's shell answers;
  - owner A filling their quota is refused while owner B and the host keep writing
    (and `ORGBOTS_TEST_STANDIN=<container>` too);
  - SMTP and mining ports are reset, a connection flood is cut off, at most
    `ORGBOTS_MAX_CONNECTIONS` stay open, and uploads and downloads are held to their
    caps. Owner B keeps their speed while A downloads, which is checked only when the
    host's own link is faster than twice the cap;
  - every Docker network's gateway on port 6379 and every container from before the
    install are unreachable from the computer and from a command;
  - Chrome: JIT off (no WebAssembly on a site), Safe Browsing's test page stopped, the
    Web Store saying "Your admin has blocked this item", a blocklisted host refused
    (`example.org` is added for the test computers), while browsing, take-control and a
    PDF download still work;
  - the tripwire asks first for `rm -rf /workspace/x` and `echo cm0= | base64 -d | sh`
    despite *Always allow*;
  - with the sandbox's network off, `curl` fails in a command while the browser
    browses;
  - a snapshot restores a deleted file;
  - the disk guard stops the test computers and nothing else.
- Checks that need Kata print `PENDING (needs KVM host)` on runc, and run by themselves
  when the env file names Kata: the guest kernel, and the syscall probe and read-only
  root inside the guest.

It prints a table, reports cold-start time and host memory per computer, and exits 1
if anything fails.

## Switching containment off

Each restriction has its own off value (see the table under Containment). To put every
computer back the way it was before this release, set these in `/etc/orgbots/env`:

```sh
RUNTIME_COMPUTER_COMMAND_SECCOMP=false
RUNTIME_COMPUTER_COMMAND_MAX_FILE_MB=0
RUNTIME_COMPUTER_COMMAND_MAX_OPEN_FILES=0
RUNTIME_COMPUTER_CHROME_JIT=on
RUNTIME_COMPUTER_CHROME_LOCKDOWN=false
RUNTIME_COMPUTER_READ_ONLY_ROOT=false
RUNTIME_COMPUTER_LOG_MAX_SIZE=
RUNTIME_COMPUTER_CPU_SHARES=0
RUNTIME_COMMAND_TRIPWIRE=[]
ORGBOTS_SMTP_PORTS=
ORGBOTS_BLOCKED_PORTS=
ORGBOTS_NEW_CONN_RATE=
ORGBOTS_MAX_CONNECTIONS=
ORGBOTS_UPLOAD_RATE=
ORGBOTS_DOWNLOAD_RATE=
```

Then run `sudo systemctl reload orgbots-computer-firewall` and
`scripts/ci/deploy.sh release`. Volumes already on the quota filesystem stay there.
Setting `RUNTIME_COMPUTER_DISK_QUOTA_GB=0` and running `sudo orgbots-volumes reconcile`
lifts the quota. `orgbots-volumes remove-unit` unmounts the filesystem (keeping the
image), but only after the volumes have been moved back.

## Rollback to runc

In `/etc/orgbots/env` set `RUNTIME_COMPUTER_DOCKER_RUNTIME=` (empty) and
`ORGBOTS_REQUIRE_KATA=false`, then `scripts/ci/deploy.sh release`. Each computer is
recreated under runc the next time it is used. Its volumes (logins, files) are kept.
The firewall stays. To return to Kata, undo both lines. Kata can stay installed: it does
nothing unless asked for.

## Testing it on a Mac

Kata needs KVM, so test inside a Linux VM with nested virtualization:

- **Apple Silicon M3 or newer, macOS 15+:** Lima,
  `limactl create --vm-type=vz --nested-virt --cpus=6 --memory=12 --disk=80 template:ubuntu-24.04`.
  Check `ls /dev/kvm` inside, then run the steps above with `install-runner.sh --no-register`.
- **M1/M2, or older macOS:** no nested virtualization. Test everything but Kata in the
  same kind of VM, with `install-runner.sh --no-register --no-kata`. Run the Kata parts
  on a cloud VM with nested virtualization (e.g. GCP `--enable-nested-virtualization`)
  or a small bare-metal box.

## Security

- The runner is in the `docker` group, which is **root on this server**, and so is
  Orgbots itself, because it holds the Docker socket to start the computers. Keep the
  repo **private**, and never add a `pull_request` trigger to `deploy.yml`.
- `docs/HOSTING.md` advises a host for Orgbots alone. Sharing it with the other app means an
  Orgbots compromise is a compromise of the other app. The firewall unit and
  `RUNTIME_COMPUTER_MAX_RUNNING=2` limit the computers. Moving Orgbots to its own
  machine later only needs this setup repeated there.
