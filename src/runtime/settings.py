"""Process configuration.

Read once at startup. Nothing here is consulted during a run — a run executes
under its frozen `RunSpec`, never under live config.
"""

from __future__ import annotations

from functools import lru_cache
from typing import Literal

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict

from runtime.domain.bots import DEFAULT_TRIPWIRE
from runtime.domain.members import DEFAULT_BOTS_ORGANIZATION, share_profile_with


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="RUNTIME_", env_file=".env", extra="ignore", frozen=True
    )

    database_url: str = "postgresql+psycopg://runtime:runtime@127.0.0.1:5432/runtime"
    db_pool_size: int = 10
    db_max_overflow: int = 20
    db_echo: bool = False

    redis_url: str = "redis://127.0.0.1:6379/0"
    stream_prefix: str = "runtime"
    consumer_group: str = "workers"

    # Artifacts. `fs` is the dockerless dev backend; `s3` is MinIO or real S3.
    artifact_backend: Literal["s3", "fs"] = "s3"
    artifact_bucket: str = "runtime-artifacts"
    artifact_fs_root: str = ".devstack/artifacts"
    s3_endpoint_url: str | None = "http://127.0.0.1:9000"
    s3_access_key: str = "minioadmin"
    s3_secret_key: str = "minioadmin"  # noqa: S105  local MinIO default, not a secret
    s3_region: str = "us-east-1"

    # Anything larger than this in a tool result goes to the artifact store and the
    # journal keeps a reference. Keeps `effect_intents` rows small enough that the
    # journal transaction stays fast under contention.
    artifact_threshold_bytes: int = 32 * 1024

    # Leases.
    lease_seconds: float = Field(default=30.0, gt=0)
    heartbeat_seconds: float = Field(default=10.0, gt=0)
    max_lease_expiries: int = Field(default=3, ge=1)
    reaper_interval_seconds: float = Field(default=5.0, gt=0)

    # Graph nodes (`runtime.graphs.policies`).
    node_max_attempts: int = Field(default=3, ge=1, le=10)
    """Attempts per graph node on a `TransientFault` — a provider that is overloaded, a
    tool that timed out — before the node's error handler (or the run) hears of it. A
    retried node replays through the effect journal, so a step that already acted is
    not acted twice."""
    node_timeout_seconds: float = Field(default=900.0, gt=0)
    """Hard cap on one attempt of one node. Generous on purpose: a bot step can hold a
    long command or a deep-thinking model call. It is the backstop for a call that
    hangs without failing, which the lease cannot catch because the heartbeat is a
    separate task and keeps beating."""
    drain_grace_seconds: float = Field(default=60.0, ge=0)
    """On SIGTERM, how long in-flight runs get to reach a step boundary and hand their
    run back to the queue before the worker cancels them."""
    delete_checkpoints_on_finish: bool = True
    """Drop a run's LangGraph checkpoints once the run is terminal. Every run is its own
    thread and nothing resumes a finished one, so without this the `lg` tables only
    grow."""

    # Outbox relay.
    relay_batch_size: int = 100
    relay_interval_seconds: float = Field(default=0.25, gt=0)
    stream_maxlen: int = 100_000

    # Budget.
    reservation_ttl_seconds: float = Field(default=300.0, gt=0)
    budget_sweep_interval_seconds: float = Field(default=30.0, gt=0)

    # --- M1: the two tools that touch the world ------------------------------------
    # Both default to unset, and both *refuse* rather than degrade when unset. A
    # search tool that silently returns nothing produces a CompetitorReport with
    # invented sources, which is the single worst failure this milestone could have:
    # it looks like work, it passes schema validation if the agent is fluent enough,
    # and the only thing that would catch it is the 20% human sample.
    search_endpoint_url: str | None = None
    """A JSON search API taking `?q=` and returning `{"results": [{title,url,snippet}]}`."""
    search_api_key: str | None = None
    search_cents_per_call: int = 1
    """§ M0 retro: the first tool with a real price. `estimate_tool_cents` reads it."""

    publish_endpoint_url: str | None = None
    publish_api_key: str | None = None
    publish_target: Literal["staging", "production"] = "staging"
    """M1 risk 5: *"Point it at a staging destination for the first week regardless
    of what the approval gate says."* Defaulting to staging makes forgetting safe;
    production requires both this and `publish_allow_production`."""
    publish_allow_production: bool = False
    """A second, independent switch. One setting is a typo away from a real publish;
    two are not."""

    # --- model providers -------------------------------------------------------------
    # The *connection* lives here; the *model* does not. Which model an actor runs, at
    # what price and for which work class, is a `ModelProfile` frozen into its spec —
    # authored in the agents YAML below, hashed into `spec_hash`, and therefore
    # answerable months later from the run alone. An endpoint moved by an operator is
    # a deployment fact; a model swapped under a running department is a spec change,
    # and putting the two in the same file would blur that.
    deepseek_enabled: bool = True
    """On by default, because every profile in `runtime.org.department` now names it.
    It was off while DeepSeek was the optional second provider — a provider registered
    but unreachable is worse than an absent one — but with the department on DeepSeek
    the absent provider is the worse failure: `ModelCallNotAllowed: provider
    'deepseek' is not configured` at the first WORK call of a seeded department, for a
    setting nobody knew they had to turn on. On does not mean reachable; the
    credential is still resolved per call, and a missing one still names itself."""
    deepseek_base_url: str = "https://api.deepseek.com/anthropic"
    """The Anthropic-compatible endpoint, not the OpenAI-compatible one — see
    `providers.deepseek_provider` for why that choice is load-bearing."""
    deepseek_api_key: str | None = None
    """The dev path. Production stores it in the M2 credentials table under
    `deepseek_api_key`, which is fetched per call and rotates without a restart.
    A bare `DEEPSEEK_API_KEY` in the environment also works — it is the SDK-style
    variable `DeepSeekProvider.env_var` names, read without the `RUNTIME_` prefix."""
    deepseek_web_search: bool = False
    """DeepSeek's *server-side* search: it runs the search, the tool gateway never
    sees it, and no `effect_intents` row is written. Off by default for that reason,
    and even on, the gateway offers it only to an actor holding `web.search@1`."""
    deepseek_web_search_tool: str = "web_search_20250305"
    deepseek_web_search_max_uses: int = Field(default=5, ge=1)

    # --- M4/M6: the config plane, over HTTP -----------------------------------------
    spec_roots: str = "config"
    """Comma-separated directories `/v1/control` may read and write spec files under.

    A `str`, not a `tuple[str, ...]`, and that is not laziness: pydantic-settings v2
    parses a complex-typed field from the environment as **JSON**, so
    `RUNTIME_SPEC_ROOTS=config` would raise rather than produce `("config",)`. The
    convention in this file is a comma-separated string — see `memory_injection_actors`
    — and `runtime.api.control.spec_roots()` is the one place that splits it.

    Every path the control surface touches is resolved against these roots, with
    symlinks followed *before* the comparison, and refused if it lands outside. The
    roots are a confinement boundary, not a search path."""

    spec_editable: bool = True
    """Whether `/v1/control` may write spec files at all.

    The blunt instrument. `/v1/control` has no authentication of any kind: anything
    that can reach it can stop a department, spend money and rewrite `config/`. That is
    fine on a local devstack and must not be exposed on a network. Set this to `false`
    and every write verb answers 403 while the reads keep working."""

    spec_operator: str = "ui"
    """The name recorded as `created_by` / `engaged_by` / `applied_by` for actions taken
    through `/v1/control`.

    There is no auth, so there is no caller identity to draw on. Recording a constant
    that says *where* the action came from is honest; inventing a person would not be,
    and `applied_by = "operator"` for both a CLI apply and a UI apply would make the
    apply history unable to answer the one question it exists for."""

    # --- agents ----------------------------------------------------------------------
    agents_config_path: str | None = None
    """Optional YAML overlay for the department's model profiles. Unset means the
    values in `runtime.org.department` — which stay the defaults, so a checkout with
    no config file behaves exactly as it did. See `config/agents.example.yaml`."""

    # --- M1: scheduler and dispatcher ----------------------------------------------
    scheduler_interval_seconds: float = Field(default=20.0, gt=0)
    dispatcher_interval_seconds: float = Field(default=1.0, gt=0)
    dispatcher_batch_size: int = Field(default=16, ge=1)
    approval_sweep_interval_seconds: float = Field(default=60.0, gt=0)
    eval_deadline_sweep_interval_seconds: float = Field(default=60.0, gt=0)

    conductor_enabled: bool = True
    """Whether `runtime.worker.main` runs the scheduler and the dispatcher.

    **On by default, and that is the point.** Without it there is no long-lived
    process that turns a cron into a run or an inbox message into a run — only
    `runtime.cli tick`, typed by a human. `docs/MEASUREMENT_PROTOCOL.md` §4 requires
    two consecutive weeks with the long-lived processes left alone and counts any
    intervention as a reset, so a runtime with no conductor cannot *have* a clean run:
    somebody has to type `tick`, and typing it is the intervention.

    Turn it off (`RUNTIME_CONDUCTOR_ENABLED=false`) when something else is driving the
    loop — a test that ticks deliberately, a second deployment that owns scheduling,
    or a worker pool scaled out behind one conductor. Two conductors are safe (the
    `trigger_fires` primary key and `uq_run_idem` make them idempotent); zero is not.

    The scheduler half also needs `scheduler_enabled`, which is off by default."""

    scheduler_enabled: bool = False
    """Whether the conductor's scheduler fires cron triggers by itself.

    **Off by default: work starts on an instruction, not on a clock.** A run is started
    by a person (a chat message, the run button, `tick`), or by the run that delegated
    to it (`ask_bot`, a head assigning a task through the inbox — which is why the
    dispatcher stays on). A trigger nobody is watching otherwise starts research runs on
    its own, and after any downtime catches up with one run per trigger at startup.

    `runtime.cli tick` and the UI's tick still fire due triggers: pressing it is the
    instruction. Set `RUNTIME_SCHEDULER_ENABLED=true` for a department that is meant to
    run itself — §4's clean run needs it, since there a person typing `tick` is the
    intervention."""

    # --- M3: memory ------------------------------------------------------------------
    # Everything here is off or shadowed by default. M3 §9: PR-27 through PR-34 are safe
    # to build at any time because none of them touches a prompt, and **PR-35 is the only
    # one that changes what the models see**. The default value of
    # `memory_injection_enabled` is what makes that sentence true of a checkout as well
    # as of a plan.

    memory_enabled: bool = False
    """Master switch for the whole subsystem: write path, retrieval, traces.

    Off by default so that M1's and M2's measurement weeks can be re-run from this
    checkout and produce comparable numbers. Turning it on with
    `memory_injection_enabled` still off is shadow mode (§5), which is where M3 is
    supposed to live for its first two weeks."""

    memory_injection_enabled: bool = False
    """**PR-35.** Whether retrieved memories actually enter a prompt.

    Separate from `memory_enabled` because the two answer different questions and §5's
    entire argument is that they must be flippable independently: *"Injecting first and
    measuring later means quality and cost move together and you can attribute
    neither."* Per-actor overrides live in `memory_injection_actors`."""

    memory_injection_actors: str = ""
    """Comma-separated actor names, applied when `memory_injection_enabled` is on.

    §13 risk 1 names the per-actor flag as the escape hatch. Empty means every actor;
    naming actors means only those, which is how injection is rolled out to one actor
    for a week before the department."""

    memory_shadow_sample_rate: float = Field(default=1.0, ge=0.0, le=1.0)
    """Fraction of eligible calls that retrieve at all. 1.0 in shadow mode — the whole
    point is to accumulate traces to grade — and a dial for later, when retrieval is
    live and the question is cost rather than evidence."""

    memory_top_k: int = Field(default=20, ge=1)
    """`[CHOSEN]` §7. Retrieved from the store, before reranking."""
    memory_inject_k: int = Field(default=6, ge=0)
    """`[CHOSEN]` §7's `K=3-6`, at the top of the range."""
    memory_max_injected_tokens: int = Field(default=900, ge=0)
    """`[CHOSEN]`. Replace with the budget eval 8 produces; until then it is a stop,
    not a budget."""
    memory_min_similarity: float = Field(default=0.15, ge=0.0, le=1.0)
    """`[CHOSEN]`. Below this a candidate is noise the reranker would otherwise dress
    up with recency and importance. A floor on the *similarity* term specifically,
    because that is the only term that says the memory has anything to do with the
    query."""

    memory_rerank_similarity: float = 1.0
    memory_rerank_importance: float = 0.3
    memory_rerank_recency: float = 0.2
    memory_rerank_access: float = 0.1
    memory_rerank_half_life_days: float = Field(default=30.0, gt=0)
    """The four rerank weights and the decay, in config rather than buried in code —
    §7 asks for exactly this, so that tuning shows up in a diff."""

    memory_store: Literal["native", "mem0"] = "native"
    """Which `MemoryStore` adapter to construct.

    `native` is the default because pgvector is absent from stock Postgres and from
    this repository's dev stack (`docs/M3_LIBRARY_FACTS.md` fact 3), and gating the
    three zero-tolerance isolation evals on an optional package would make them
    decorative. `mem0` is the production path and needs `pip install
    'agent-org-runtime[memory]'` plus the extension."""

    memory_consolidation_enabled: bool = True
    """The consolidation worker. Always off the hot path (§2), so this is about whether
    it runs at all, never about where."""
    memory_worker_interval_seconds: float = Field(default=5.0, gt=0)
    memory_write_batch_size: int = Field(default=16, ge=1)

    memory_prune_after_days: float = Field(default=180.0, gt=0)
    """`[CHOSEN]` §13 risk 2. A memory this old that has never once been retrieved is
    retired — not deleted, so the pruning stays measurable."""

    memory_procedure_min_observations: int = Field(default=3, ge=2)
    memory_procedure_min_successes: int = Field(default=2, ge=1)
    """`[CHOSEN]`. Two observations is a coincidence with a sample size; three with two
    successes is the smallest thing worth a reviewer's attention. Both are a starting
    position and neither is derived from anything."""

    # --- M3: embeddings --------------------------------------------------------------
    # Same rule as M1's two world-touching tools: unset means the deterministic local
    # embedder, and it says so in a log line rather than degrading quietly.
    embedding_endpoint_url: str | None = None
    embedding_api_key: str | None = None
    embedding_model: str = "hashing-v1"
    embedding_dim: int = Field(default=256, ge=8)
    embedding_cents_per_mtok: int = 0
    embedding_version: str | None = None
    """Overrides the derived `provider-model-dim` collection name (§3.3). Set it when a
    provider reissues a model under an unchanged name — which is the exact failure the
    version string exists to survive, and the only one the derived name cannot see."""

    # --- M5: delegation ---------------------------------------------------------------
    # Off by default, and that default is what M5a's exit criterion is written over:
    # *"a checkout with M5a merged and delegation off is indistinguishable from M4"*
    # (T68). Everything below this line is dark until somebody sets one environment
    # variable, which is the same shape M3 shipped in and for the same reason — the
    # code being present is not the same claim as the code being on.

    delegation_enabled: bool = False
    """Master switch. `delegate()` refuses with `DelegationDisabled` when it is off,
    loudly rather than by degrading to doing the work inline: a flag that changed what
    a graph *did* rather than what it *could* do would make M4's and M5's numbers
    incomparable, which is the one thing the dark ship is protecting."""

    delegation_max_depth: int = Field(default=2, ge=0, le=8)
    """`[CHOSEN]` §2 puts *delegation depth > 2* out of scope, so this is that scope as
    a number. It is the **ceiling on the per-actor limit**, not a replacement for it:
    an actor's own `maxDepth` still governs, and this is what stops a configuration
    edit from opting the organization into depth 5 without a code change.

    The upper bound of 8 is not a considered limit, it is a guard: the descendant walk
    is a recursive query and a depth nobody reviewed is a query nobody bounded."""

    delegation_root_pool_enabled: bool = True
    """The fourth budget level (`root_run` scope), which M2 built and left off.

    Separate from `delegation_enabled` so that T55 can run the chain-reservation
    concurrency test in **both** configurations against the same code — turning the
    root pool on changes the lock chain from depth 3 to depth 4 and adds pool
    *creation* under contention to a path that previously only did pool *update*, and
    that is a different concurrency shape rather than the same one with a longer chain.

    Only consulted when delegation is on. A run tree with one member gains nothing from
    a pool that bounds what `ceilings.max_cost_cents` already bounds, and pays a row and
    a lock per reservation for it."""

    delegation_child_poll_seconds: float = Field(default=0.25, gt=0)
    """How often a waiting parent asks whether its child has finished.

    A poll rather than a notification, and that is a deliberate M5a simplification: the
    parent holds its lease and heartbeats while it waits, so a crash is the ordinary
    lease-expiry case the reaper already handles (T66) rather than a new suspend/resume
    path with its own failure modes. The cost is a worker slot held for the child's
    duration, which is the right trade at depth 2 and the wrong one at depth 5 — which
    is another reason depth 5 is out of scope."""

    delegation_child_timeout_seconds: float = Field(default=900.0, gt=0)
    """How long a parent waits before giving up on a child and cancelling it.

    Not the child's deadline — the child has its own — but a backstop for the parent:
    a child whose worker died and whose lease is being retried can outlive any
    reasonable parent, and a parent that waited forever would hold a lease forever and
    be reaped, releasing nothing. On expiry the parent cancels the subtree and reports
    what it got, which is `drain` semantics arrived at by the clock."""

    worker_slots: int = Field(default=1, ge=1, le=64)
    """How many runs one worker process executes at once — that many independent
    worker loops, each with its own id, each claiming runs the ordinary way (I5's
    conditional claim is what makes several in one process as safe as several
    processes). One is the M0 default and what the chaos tests assume.

    **Bots want at least 2**, and a few more is better: every bot that is working holds
    a slot, and a bot that asks a helper (`ask_bot`) holds its slot *while the helper
    works in another one* — with a single slot the two would wait on each other until
    the delegation timeout."""

    # --- bots ------------------------------------------------------------------------
    command_tripwire: list[str] = Field(default_factory=lambda: list(DEFAULT_TRIPWIRE))
    """Patterns (regular expressions, ignoring case) that make a bot's command ask its
    person first, even under "Always allow" — never past "Never allow". A JSON list in
    `RUNTIME_COMMAND_TRIPWIRE`; `[]` turns it off. The defaults
    (`domain.bots.DEFAULT_TRIPWIRE`): `rm -rf`, a pipe into a shell, `curl`/`wget` into
    an interpreter, `base64 -d`, `chmod +s`, `nc`/`ncat`/`socat`, `dd if=`, `mkfs`, a
    fork bomb, `/dev/tcp/`, `xmrig` and `stratum+tcp`. A tripwire, not the boundary:
    the sandbox is what keeps any command harmless (docs/DEPLOY.md)."""

    local_commands: bool = False
    """Whether a bot's command may run outside the sandbox (`terminal.run` with `local`),
    as the computer's own user beside every profile's cookies. Off: every command runs
    in bubblewrap. Member-owned bots never may, whatever this says."""

    computer_token: str = ""
    """The runtime's own secret for the bots' computers: each computer's
    token is derived from it (`runtime.gateway.computers.token_for`), and it never
    leaves this process. `scripts/computer.sh build` makes one in `.env`."""

    signature_agent: str = ""
    """Web Bot Auth: the https:// address of this server as the bots' browser signs every
    request as (`runtime.computer.webbotauth`), e.g. `https://bots.example.com`. The
    computer reads the same variable and signs; this runtime publishes the signed key
    list at `{signature_agent}/.well-known/http-message-signatures-directory`, which is
    what to register with Cloudflare. Empty (the default): no signing."""

    # Each person's computer (`runtime.gateway.computers`): its own containers,
    # started on first use through the Docker socket, reached through `docker exec`.
    computer_image: str = "agent-org-runtime/computer"
    """The image every computer runs (`scripts/computer.sh build`)."""

    computer_docker_socket: str = "/var/run/docker.sock"
    """The Docker Engine API the runtime starts computers through. On a Mac with
    Docker Desktop, `~/.docker/run/docker.sock` when /var/run's link is missing."""

    computer_docker_runtime: str = ""
    """The OCI runtime every computer and shell runs under (`HostConfig.Runtime`).
    Empty: Docker's default (runc), a container on the host's kernel — right for
    development. On a server, `io.containerd.kata.v2` (Kata Containers,
    `scripts/ci/install-kata.sh`): each computer and each shell is a microVM with a kernel
    of its own, so a bot that escapes Chrome's sandbox or bubblewrap lands in a
    throwaway VM, not on the host. A container found under another runtime is recreated
    when next used (its volumes, and so its logins, are kept): switching back to empty
    is the rollback."""

    computer_resolv_conf: str = ""
    """A host file mounted read-only at `/etc/resolv.conf` in every computer and shell,
    only when `computer_docker_runtime` is set. On a network of its own Docker writes
    `nameserver 127.0.0.11` (its embedded resolver) there, which nothing answers inside
    a Kata VM: every name lookup fails. `scripts/ci/install-runner.sh` writes
    `/etc/orgbots/resolv.conf` from `ORGBOTS_COMPUTER_DNS` (public resolvers) and sets
    this to it. Empty, or under runc: Docker's own, as before. A container with another
    (or no) such mount is recreated when next used, its volumes kept."""

    computer_shell_apparmor: str = "unconfined"
    """The AppArmor profile the shell runs under (`--security-opt apparmor=`). Docker's
    default profile forbids the mounts bubblewrap makes, so not that. Ubuntu 23.10+
    (`kernel.apparmor_restrict_unprivileged_userns=1`) keeps an *unconfined* process
    from using the user namespace it creates, which stops bubblewrap too: there, the
    `orgbots-shell` profile `scripts/ci/install-runner.sh` loads, unconfined but allowed
    user namespaces. Ignored under Kata (no AppArmor in the VM)."""

    computer_prefix: str = "orgbots"
    """Names this runtime's computers (`{prefix}-computer-{organization}`), so two
    runtimes on one Docker do not take each other's."""

    computer_subnets: str = "10.213.0.0/16"
    """The address range every computer's network is made from (a /28 each). Give the
    host's firewall this range (`scripts/computer-firewall.sh`): it drops what comes from
    it to private addresses and to the host, so a bot reaches the internet and nothing
    of ours. Pick one no network of yours uses."""

    computer_memory_mb: int = Field(default=3072, ge=512)
    """Each computer (Chrome and its 1 GB of /dev/shm), and no more."""

    computer_cpus: float = Field(default=2.0, ge=0)
    """Each computer's CPUs; 0 is no limit."""

    computer_pids: int = Field(default=2048, ge=64)

    computer_shell_memory_mb: int = Field(default=1024, ge=256)
    """Each organization's shell, where its bots' commands run."""

    computer_shell_cpus: float = Field(default=1.0, ge=0)
    """Each shell's CPUs, so one bot's command cannot take every core; 0 is no limit."""

    computer_shell_pids: int = Field(default=1024, ge=64)

    computer_max_running: int = Field(default=-1, ge=-1)
    """How many computers may run at once. When a new one would pass it, the one idle
    longest (at least `computer_evict_idle_s`) is stopped to make room; if none is,
    the bot is told to try again. -1: as many as 80% of Docker's memory holds at each
    computer's and shell's limit. 0: no limit."""

    computer_evict_idle_s: float = Field(default=300.0, ge=0)
    """How long a computer must have been idle before it may be stopped to make room
    for another (`computer_max_running`)."""

    computer_idle_stop_s: float = Field(default=1800.0, ge=0)
    """A computer nobody has used for this long is stopped (not
    removed: its logins and files stay, and the next bot to need it starts it again).
    0 never stops one."""

    computer_tz: str = ""
    """The time zone each computer's clock shows — where its traffic
    comes from (COMPUTER_TZ works too). Empty: the host's."""

    computer_start_timeout_s: float = Field(default=90.0, ge=5)
    """How long a bot waits for its computer to start."""

    # --- containment: what one bot's command or page can do to anyone else -------------
    # Every one is a restriction with a default that holds; switching it off (as each
    # says) gives back the behaviour from before it. docs/DEPLOY.md -> "Containment".

    computer_sandbox_network: bool = True
    """Whether a bot's commands get the network at all (`COMPUTER_SANDBOX_NETWORK` in the
    shell). Off: no command reaches anything, `pip install` and `curl` included; the
    browser is not affected."""

    computer_command_seccomp: bool = True
    """Every command under the system-call filter built into the computer image, in a
    user namespace that may make no other (runtime.computer.terminal). If the image's
    filter is missing, commands are refused. False: neither (before this setting)."""

    computer_command_max_file_mb: int = Field(default=2048, ge=0)
    """The largest file one command may write; past it the write fails. 0: no limit."""

    computer_command_max_open_files: int = Field(default=4096, ge=0)
    """Open files per command process. 0: the container's own limit."""

    computer_command_core_dumps: bool = False
    """Whether a crashing command may leave a core dump in the workspace."""

    computer_chrome_jit: Literal["off", "on"] = "off"
    """Chrome's JavaScript JIT on every computer (`DefaultJavaScriptJitSetting`). Off: pages
    run interpreted, which closes the class of V8 bugs most browser exploits use, at a
    cost in speed on script-heavy pages. On: as before. Applied when a computer starts; a
    change recreates running computers when next used."""

    computer_chrome_lockdown: bool = True
    """The image's Chrome policies against a page doing harm: Safe Browsing (standard),
    dangerous downloads blocked, no extensions, no sync, no browser sign-in (signing in
    to sites, Google's included, still works). False: none of them, as before."""

    computer_url_blocklist: str = ""
    """Extra URL patterns no computer's Chrome may open, comma separated, in Chrome's
    URLBlocklist syntax (`intranet.example.com`, `https://admin.example.com/*`). Added
    to the image's own list (loopback, metadata, Docker's names). A change recreates
    computers when next used."""

    computer_read_only_root: bool = True
    """Computer and shell run with a read-only root file system; only their volumes and
    size-limited tmpfs (/tmp, the home folder, Chrome's policy folder) can be written.
    False: writable, as before."""

    computer_tmp_mb: int = Field(default=512, ge=16)
    """The computer's /tmp and the shell's (tmpfs, counted in their memory)."""

    computer_log_max_size: str = "10m"
    """Each computer's and shell's Docker log: rotated at this size (json-file) and
    `computer_log_max_files` kept. Empty: Docker's default logging, unrotated."""

    computer_log_max_files: int = Field(default=3, ge=1)

    computer_cpu_shares: int = Field(default=512, ge=0)
    """Relative CPU weight of computers and shells under contention (`CpuShares`;
    Docker's default is 1024, cgroup v2 maps it to cpu.weight 20 against the 100 of
    every other service). The other app wins when the CPU is busy; an idle server lets a
    computer use its whole `computer_cpus`. 0: Docker's default."""

    computer_io_weight: int = Field(default=0, ge=0, le=1000)
    """Relative disk weight (`BlkioWeight`, 10 to 1000; io.weight). Only honoured by the BFQ
    I/O scheduler — NVMe disks default to none, so it usually does nothing; see
    `computer_io_write_mbps`. 0: not set."""

    computer_io_write_mbps: int = Field(default=0, ge=0)
    """A hard cap on how fast each computer and shell writes to each device in
    `computer_io_devices` (`BlkioDeviceWriteBps`, io.max; works with any scheduler).
    0: no cap."""

    computer_io_devices: str = ""
    """The host's block devices `computer_io_write_mbps` applies to, comma separated
    (`/dev/nvme0n1`, the volumes' `/dev/loop0`)."""

    computer_volumes_root: str = ""
    """Where each owner's volumes live on the host: a folder on the volumes file system
    (`/var/lib/orgbots-volumes`, XFS with project quotas, scripts/orgbots-volumes.sh), so
    one owner filling theirs fills nothing of anyone else's. Each volume is a local bind
    volume into `{root}/{volume name}`, its folder made (and its quota set,
    `RUNTIME_COMPUTER_DISK_QUOTA_GB`) by the root helper at `computer_volumes_helper`
    before the volume is first used. Empty: Docker's own volumes, as before."""

    computer_volumes_helper: str = "/run/orgbots-quota/quota.sock"
    """The root helper's socket (orgbots-quota.socket). Its folder is mounted into this
    container by scripts/ci/deploy.sh (the folder, so a re-made socket is still seen).
    Used only with `computer_volumes_root`."""

    bots_organization_id: str = DEFAULT_BOTS_ORGANIZATION
    """The organization personal bots live in when a request names none. Bots are
    actors, so they need an organization; this one is created on first use."""

    bots_organization_name: str = "Personal"

    bot_auto_continue_chunks: int = Field(default=20, ge=1, le=100)
    """A runaway guard on how many runs ("chunks") one instruction to a bot may take — not
    what ends a long task. A run is `MAX_STEPS` (24) steps; past that, a long task posts
    itself a `bot.continue` message and the dispatcher starts the next chunk with the
    same turn, so Stop and a new message still interrupt it. 1 means never carry on
    unasked.

    **What ends a task is whether it is getting anywhere** (`graphs.bot_agent.graph`):
    three chunks in a row whose plan and notes did not move stop it, and it says what is
    in the way; a chunk spent waiting on something slow is not counted against it. The
    default, 20 chunks — 480 steps — is about where browser-use puts its own guard
    (500), and near it the bot is told to wrap up rather than be cut off.

    **The dispatcher does this**, so it only happens where the conductor runs
    (`conductor_enabled`); with the conductor off, every chunk ends with "say continue",
    as it did before. **Worst case it is this many times a run's ceiling**, though a
    step costs about a cent and a stuck task stops after three chunks."""

    public_url: str = ""
    """Where this API is reachable from outside, e.g. a tunnel's https URL. Used only to
    show an event routine's webhook URL; unset, the URL is built from the request, which
    is right for a sender on the same machine and wrong for GitHub or Slack."""

    auth_mode: Literal["none", "members"] = "none"
    """Who may use the bots. `none` (the default) is one person and no sign-in: whoever
    reaches the API is them, and the browser names its organization — right for a
    runtime on your own machine, and how it has always worked. `members` requires every
    request to the bot surface to come from a signed-in member (`domain.members`), takes
    the organization from them, and holds each to their role and to whose bots are
    whose. The operator console (`/v1/control`, `/v1/observe`) then needs an admin.
    Create the first owner with `python -m runtime.cli members add-owner`."""

    require_two_step_for_admins: bool = False
    """With `auth_mode=members`: an owner or admin who has not turned on two-step
    sign-in gets no session's worth of access but `/v1/auth` — where they turn it on —
    until they do. Their role reaches every bot, secret and computer of the
    organization, so a password or a sign-in link alone should not."""

    edition: Literal["self_hosted", "saas"] = "self_hosted"
    """What this runtime is (`domain.platform`). `self_hosted` (the default) is one
    organization or one company running it for themselves: every feature on, no plans,
    no billing. `saas` offers it to the public: it needs `auth_mode=members`; anyone may
    sign up with Google or GitHub and gets an organization of their own; plans, billing,
    the platform panel and resellers are on, and each organization's AI spend on the
    platform's keys is held to its plan."""

    platform_admins: str = ""
    """Comma-separated emails who may open the platform panel (`/platform`) — the
    people who run the runtime itself. Others are added from the panel. Without members
    the one person is the platform's admin."""

    revenuecat_allow_sandbox: bool = False
    """Whether App Store and Google Play test purchases (RevenueCat's SANDBOX events)
    buy a plan. Off in production: a test purchase costs nothing. On for a staging
    runtime that tests the stores' checkout."""

    signup_open: bool = True
    """On a `saas` runtime, whether anyone may sign up. Off lets in only people invited
    to an organization, as on a self-hosted one."""

    allow_unauthenticated: bool = False
    """With `auth_mode=none`, the API refuses to start when `ui_url` is anything but this
    machine (`localhost`, `127.0.0.1`): a runtime other people can reach, with nobody
    signed in, hands each of them the whole organization. Set this to start anyway —
    behind a VPN or an authenticating proxy that already decides who gets in."""

    egress_allow_private: bool = False
    """Whether the runtime's own outbound requests (connectors, `web.fetch`) may reach
    private, loopback and link-local addresses (`gateway.egress`). Off: a URL a person or
    a model chose cannot reach the database, the computer's API or a cloud's metadata
    service. On only for a developer whose MCP server runs on their own machine."""

    ui_url: str = "http://localhost:3000"
    """Where people open the UI. Sign-in links and the single sign-on redirect point
    here (`{ui_url}/rt/v1/auth/sso/callback` is what to register with the identity
    provider). An https address also makes the session cookie `Secure`."""

    google_client_id: str = ""
    google_client_secret: str = ""
    """Sign in with Google, for a runtime with members: an OAuth client ("Web
    application") made in Google Cloud Console, with
    `{ui_url}/rt/v1/auth/oauth/google/callback` as its redirect URI. Unset, the button
    is not shown. The same client is "Connect with Google" for the Gmail, Calendar and
    Drive connectors: add `{ui_url}/rt/v1/connectors/oauth/callback` as a second redirect
    URI and turn on those three APIs in the project."""

    github_client_id: str = ""
    github_client_secret: str = ""
    """Sign in with GitHub: an OAuth app made under GitHub → Settings → Developer
    settings, with `{ui_url}/rt/v1/auth/oauth/github/callback` as its callback URL."""

    microsoft_client_id: str = ""
    microsoft_client_secret: str = ""
    microsoft_tenant: str = "common"
    """"Connect with Microsoft" for the Outlook, OneDrive and Teams connectors: an app
    registered in Microsoft Entra (App registrations → New registration, "Web" platform)
    with `{ui_url}/rt/v1/connectors/oauth/callback` as its redirect URI and a client
    secret. `common` lets work and personal accounts connect; a tenant id keeps it to one
    organization's. Unset, those connectors say an admin has to set them up."""

    slack_client_id: str = ""
    slack_client_secret: str = ""
    """"Connect with Slack": a Slack app (api.slack.com/apps) with
    `{ui_url}/rt/v1/connectors/oauth/callback` as a redirect URL and the user scopes the
    Slack connector asks for (`domain.connector_scopes.SLACK_SCOPES`)."""

    oauth_join: str = ""
    """Who may join by signing in with Google or GitHub without an invitation, as a
    `member` of the bots organization: comma-separated email addresses and `@domains`
    (`you@gmail.com, @acme.com`). Empty (the default) lets in only people who are
    already members — an owner from `members add-owner`, or someone invited."""

    x_api_url: str = "https://api.x.com/2"
    """X's API, for Tag @bot on X (`runtime.runtime.x_tags`). Changed only to go through
    a proxy, or to a stand-in in a test."""

    x_poll_seconds: float = Field(default=60.0, ge=5.0, le=3600.0)
    """How often each connected X account's mentions are read. X allows about 450 reads
    per 15 minutes per app; a minute is far inside that, and a tag waits at most this."""

    push_contact: str = "mailto:bots@localhost"
    """Who runs this runtime, for the push services (Web Push's VAPID `sub` claim). Some
    services reject a push without one; set a real `mailto:` or `https:` address."""

    voice_url: str = ""
    """The voice service (`voice/`, `orgbots_voice`): realtime voice calls with a bot,
    speech to text and the bot's voice on the server's GPU, over WebRTC. Set to where
    this runtime reaches it (`http://127.0.0.1:3200`). Unset: no server voice, and the
    apps fall back to the phone's or browser's own speech."""

    voice_secret: str = ""
    """Shared with the voice service (`ORGBOTS_VOICE_SECRET`), so only this runtime can
    start a call there."""

    fcm_credentials: str = ""
    """A Firebase service account's JSON, or the path to it, for pushes to the iOS and
    Android app (`runtime.gateway.fcm`). Unset: the app can't register for notifications
    and only browsers get them."""

    bot_routines_enabled: bool = True
    """Whether the worker starts bots' routines (`runtime.runtime.routines`).

    On by default, unlike `scheduler_enabled`, because a routine exists only when a
    person created one, or asked their bot for it in the conversation: it is their
    standing instruction, not the department's clock. It still runs only where the
    conductor runs (`conductor_enabled`). A routine waits for a busy bot rather than
    interrupting it, and a worker that was down fires each routine's latest missed
    occurrence once, never the backlog."""

    credential_keys: str = ""
    """`RUNTIME_CREDENTIAL_KEYS`, read here so `.env` is enough for the login vault
    (`runtime.gateway.vault.load_cipher`). The credential broker still reads the process
    environment only; this copy fills in for the vault when the environment lacks it."""

    credential_active_key: str = ""

    log_level: str = "INFO"
    log_json: bool = True
    otel_enabled: bool = False
    service_name: str = "agent-org-runtime"

    @property
    def sync_database_url(self) -> str:
        """Alembic and the LangGraph checkpointer setup path want a sync DSN."""
        return self.database_url.replace("+psycopg_async", "+psycopg")


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    settings = Settings()
    share_profile_with(settings.bots_organization_id)
    return settings
