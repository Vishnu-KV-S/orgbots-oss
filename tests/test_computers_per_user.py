"""Each person's computer (`runtime.gateway.computers`), against a fake Docker.

What is held here: a computer belongs to an owner — a member, a team, or an
organization's own — and two members of one organization get two computers; each is
made hardened, with no port, on
networks of its own from the computers' address range (never overlapping another), with
volumes and a token of its own; one found loosened, given a port, or wired to another
owner's volumes is recreated rather than used; one on an older image is left
running while it works and recreated once stopped or broken; an idle one is stopped and
started again; and nothing of the runtime's own token reaches a computer. Under a
configured runtime (Kata), both run under it, and one found under another runtime is
recreated; a bot's command goes from the runtime straight to the shell, never through
the computer, since under Kata the two cannot reach each other.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import uuid
from typing import Any

import httpx
import pytest

from runtime.gateway import computers as mod
from runtime.gateway.computers import Computers, owner_key, signing_seed, token_for
from runtime.settings import Settings

A = uuid.UUID("aaaaaaaa-0000-4000-8000-000000000001")
B = uuid.UUID("bbbbbbbb-0000-4000-8000-000000000002")
KA, KB = owner_key(A), owner_key(B)
MASTER = "m" * 64


class FakeDocker:
    """The Engine API calls `Computers` makes, kept in memory."""

    def __init__(self) -> None:
        self.image = "sha256:new"
        self.containers: dict[str, dict[str, Any]] = {}
        # Another network of the host's, already inside the computers' range.
        self.networks: dict[str, dict[str, Any]] = {
            "someone-elses": {
                "Name": "someone-elses",
                "IPAM": {"Config": [{"Subnet": "10.213.0.0/27"}]},
            }
        }
        self.volumes: dict[str, dict[str, Any]] = {}
        self.calls: list[tuple[str, str]] = []
        self.memory = 64 * 1024**3
        self.info: dict[str, Any] = {}

    def response(self, status: int, body: Any = None) -> httpx.Response:
        return httpx.Response(status, json=body if body is not None else {})

    async def __call__(
        self, method: str, path: str, *, ok: tuple[int, ...] = (200, 201, 204), **kw: Any
    ) -> httpx.Response:
        self.calls.append((method, path))
        out = self.route(method, path, **kw)
        if out.status_code not in ok:
            raise mod.ComputerUnavailableError(f"{method} {path}: {out.status_code}")
        return out

    def route(self, method: str, path: str, **kw: Any) -> httpx.Response:
        parts = path.split("?")[0].strip("/").split("/")
        if parts == ["info"]:
            return self.response(200, {"MemTotal": self.memory, **self.info})
        if parts[0] == "images":
            return self.response(200, {"Id": self.image})
        if parts == ["networks"]:
            return self.response(200, list(self.networks.values()))
        if parts == ["networks", "create"]:
            config = kw["json"]
            if config["Name"] in self.networks:
                return self.response(409)
            mine = ipaddress.ip_network(config["IPAM"]["Config"][0]["Subnet"])
            for other in self.networks.values():
                for c in other["IPAM"]["Config"]:
                    if mine.overlaps(ipaddress.ip_network(c["Subnet"])):
                        return self.response(400, {"message": "Pool overlaps"})
            self.networks[config["Name"]] = config
            return self.response(201)
        if parts[0] == "networks":
            return self.response(200 if parts[1] in self.networks else 404)
        if parts[0] == "volumes":
            self.volumes[kw["json"]["Name"]] = kw["json"]
            return self.response(201)
        if parts == ["containers", "create"]:
            name = kw["params"]["name"]
            if name in self.containers:
                return self.response(409)
            config = kw["json"]
            self.containers[name] = {
                "Name": "/" + name,
                "Image": config["Image"],
                "Config": {"Labels": config["Labels"], "Env": config["Env"]},
                "HostConfig": json.loads(json.dumps(config["HostConfig"])),
                "State": {"Running": False},
                "_config": config,
            }
            return self.response(201)
        if parts == ["containers", "json"]:
            filters = json.loads(kw["params"]["filters"])
            wanted = dict(f.split("=", 1) for f in filters["label"])
            rows = [
                {"Names": [c["Name"]], "Labels": c["Config"]["Labels"], "Created": 0}
                for c in self.containers.values()
                if c["State"]["Running"]
                and all(c["Config"]["Labels"].get(k) == v for k, v in wanted.items())
            ]
            return self.response(200, rows)
        name = parts[1]
        found = self.containers.get(name)
        if parts[2:] == ["json"]:
            return self.response(200, found) if found else self.response(404)
        if found is None:
            return self.response(404)
        if parts[2:] == ["start"]:
            found["State"] = {"Running": True}
            return self.response(204)
        if parts[2:] == ["stop"]:
            found["State"] = {"Running": False}
            return self.response(204)
        if method == "DELETE":
            del self.containers[name]
            return self.response(204)
        raise AssertionError(f"unexpected {method} {path}")


@pytest.fixture
def docker(monkeypatch: pytest.MonkeyPatch) -> tuple[Computers, FakeDocker, dict[str, Any]]:
    settings = Settings(computer_token=MASTER, computer_prefix="t")
    machines = Computers(settings)
    fake = FakeDocker()
    monkeypatch.setattr(machines, "_call", fake)
    health: dict[str, Any] = {"ok": True, "idle_s": 0}

    async def answers(computer: mod.Computer) -> dict[str, Any] | None:
        return dict(health)

    monkeypatch.setattr(machines, "_health", answers)
    return machines, fake, health


def env(config: dict[str, Any]) -> dict[str, str]:
    return dict(e.split("=", 1) for e in config["Env"])


def test_each_organization_has_a_token_of_its_own_and_none_is_the_runtimes() -> None:
    a, b = token_for(MASTER, A), token_for(MASTER, B)
    assert a != b
    assert MASTER not in (a, b)
    assert a == token_for(MASTER, str(A))  # stable: nothing is stored
    assert token_for("other", A) != a
    assert signing_seed(MASTER) not in (a, b, MASTER)
    assert len(bytes.fromhex(signing_seed(MASTER))) == 32


async def test_an_organizations_computer_is_hardened_with_no_port_on_its_own_network(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    computer = await machines.get(A)
    assert computer.name == f"t-computer-{KA}"
    assert computer.token == token_for(MASTER, A)
    assert computer.headers == {"authorization": f"Bearer {token_for(MASTER, A)}"}
    assert computer.transport is not None and computer.screen is not None  # docker exec

    made = fake.containers[f"t-computer-{KA}"]["_config"]
    host = made["HostConfig"]
    assert "PortBindings" not in host and "ExposedPorts" not in made
    assert host["CapDrop"] == ["ALL"] and host["Privileged"] is False
    assert "no-new-privileges:true" in host["SecurityOpt"]
    assert host["IpcMode"] == "private" and host["CgroupnsMode"] == "private"
    assert host["Memory"] > 0 and host["PidsLimit"] > 0
    assert host["NetworkMode"] == f"t-net-{KA}"
    assert {m["Source"] for m in host["Mounts"]} == {f"t-profiles-{KA}", f"t-workspaces-{KA}"}
    assert "Runtime" not in host  # Docker's default unless one is configured
    values = env(made)
    assert values["COMPUTER_TOKEN"] == token_for(MASTER, A)
    assert values["RUNTIME_COMPUTER_HOST"] == "127.0.0.1"
    assert values["COMPUTER_CALLERS"] == "loopback"
    assert values["COMPUTER_LOCAL_COMMANDS"] == "off"
    assert values["COMPUTER_COMMANDS"] == "off" and "COMPUTER_SHELL_SOCKET" not in values
    assert values["COMPUTER_ALLOWLIST_PRIVATE"] == "off"
    assert MASTER not in json.dumps(made)
    # compose's labels from the image, blanked so `docker compose down` leaves it be
    assert made["Labels"]["com.docker.compose.project"] == ""

    shell = fake.containers[f"t-shell-{KA}"]["_config"]
    assert shell["HostConfig"]["NetworkMode"] == f"t-shellnet-{KA}"
    assert shell["HostConfig"]["CapDrop"] == ["ALL"]
    assert "PortBindings" not in shell["HostConfig"]
    assert not any("TOKEN" in e for e in shell["Env"])
    assert {m["Source"] for m in shell["HostConfig"]["Mounts"]} == {f"t-workspaces-{KA}"}
    # Its socket is on a tmpfs of its own: nothing else mounts it, even under Kata.
    assert "mode=0700" in shell["HostConfig"]["Tmpfs"]["/run/shell"]


async def test_every_network_is_from_the_range_and_overlaps_no_other(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    await machines.get(B)
    pool = ipaddress.ip_network(machines.settings.computer_subnets)
    subnets = [
        ipaddress.ip_network(n["IPAM"]["Config"][0]["Subnet"])
        for name, n in fake.networks.items()
        if name.startswith("t-")
    ]
    assert len(subnets) == 4  # a computer's and a shell's, for each organization
    assert all(s.subnet_of(pool) for s in subnets)  # type: ignore[arg-type]
    everything = [*subnets, ipaddress.ip_network("10.213.0.0/27")]
    for i, one in enumerate(everything):
        for other in everything[i + 1 :]:
            assert not one.overlaps(other)
    assert all(
        n["Options"]["com.docker.network.bridge.enable_icc"] == "false"
        for name, n in fake.networks.items()
        if name.startswith("t-")
    )


async def test_two_organizations_share_nothing(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    a, b = await machines.get(A), await machines.get(B)
    assert a.name != b.name and a.token != b.token
    mounts = {
        org: {
            m["Source"]
            for c in fake.containers.values()
            if c["Config"]["Labels"][mod.OWNER] == owner_key(org)
            for m in c["HostConfig"]["Mounts"]
        }
        for org in (A, B)
    }
    assert not mounts[A] & mounts[B]
    nets = {c["HostConfig"]["NetworkMode"] for c in fake.containers.values()}
    assert len(nets) == 4


@pytest.mark.parametrize(
    "loosen",
    [
        lambda h: h.update(Privileged=True),
        lambda h: h.update(CapDrop=[]),
        lambda h: h.update(CapAdd=["SYS_ADMIN"]),
        lambda h: h.update(SecurityOpt=["seccomp=unconfined"]),
        lambda h: h.update(NetworkMode="bridge"),
        lambda h: h["Mounts"].append({"Type": "volume", "Source": f"t-profiles-{KB}"}),
        lambda h: h.update(PortBindings={"8020/tcp": [{"HostIp": "127.0.0.1", "HostPort": ""}]}),
        lambda h: h.update(PublishAllPorts=True),
        lambda h: h.update(Binds=["/:/host"]),
    ],
)
async def test_a_loosened_computer_is_recreated_not_used(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], loosen: Any
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    name = f"t-computer-{KA}"
    loosen(fake.containers[name]["HostConfig"])
    machines._known.clear()
    assert await machines.find(A) is None  # never handed out as it is
    await machines.get(A)
    assert ("DELETE", f"/containers/{name}?force=true") in fake.calls
    assert machines._hardened(fake.containers[name], "computer", KA)


async def test_a_computer_on_an_older_image_keeps_working_until_it_stops(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    name = f"t-computer-{KA}"
    fake.image = "sha256:newer"
    machines._known.clear()
    await machines.get(A)
    assert fake.containers[name]["Image"] == "sha256:new"  # mid-task: left alone

    fake.containers[name]["State"] = {"Running": False}
    machines._known.clear()
    await machines.get(A)
    assert fake.containers[name]["Image"] == "sha256:newer"


async def test_an_unhealthy_computer_on_an_older_image_is_recreated(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    name = f"t-computer-{KA}"
    fake.image = "sha256:fixed"
    fake.containers[name]["State"] = {"Running": True, "Health": {"Status": "unhealthy"}}
    machines._known.clear()
    await machines.get(A)
    assert fake.containers[name]["Image"] == "sha256:fixed"


async def test_an_idle_computer_is_stopped_and_starts_again(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, health = docker
    await machines.get(A)
    await machines.get(B)

    health["idle_s"] = 5
    assert await machines.stop_idle() == []

    health["idle_s"] = machines.settings.computer_idle_stop_s + 1
    stopped = await machines.stop_idle()
    assert set(stopped) == {KA, KB}
    assert not any(c["State"]["Running"] for c in fake.containers.values())
    assert await machines.find(A) is None

    again = await machines.get(A)
    assert fake.containers[f"t-computer-{KA}"]["State"]["Running"]
    assert again.token == token_for(MASTER, A)


async def test_without_a_secret_there_are_no_computers() -> None:
    with pytest.raises(mod.ComputerUnavailableError):
        Computers(Settings(computer_token=""))


async def test_a_computers_client_carries_its_token_and_only_its_own() -> None:
    seen: list[str] = []

    def answer(request: httpx.Request) -> httpx.Response:
        seen.append(request.headers.get("authorization", ""))
        return httpx.Response(200, json={})

    computer = mod.Computer(
        name="c",
        token="tok",
        transport=httpx.MockTransport(answer),
        desktop_transport=httpx.MockTransport(answer),
    )
    async with computer.client() as client:
        await client.get(f"{computer.url}/screens")
    async with computer.client(desktop=True) as client:
        await client.get(f"{computer.desktop_url}/vnc.html")
    # The service asks for the token; noVNC's page is a public file and gets none.
    assert seen == ["Bearer tok", ""]


def test_an_owner_is_a_member_a_team_or_an_organization() -> None:
    member, team = "m-" + "1" * 32, "t-" + "2" * 32
    assert owner_key(member) == member and owner_key(team) == team
    assert owner_key(A) == owner_key(str(A)) == f"o-{A.hex}"
    for junk in ("", "m-../../etc", "x-" + "1" * 32, "m-" + "1" * 31, "M-" + "1" * 32):
        with pytest.raises(ValueError):
            owner_key(junk)
    assert len({token_for(MASTER, k) for k in (member, team, A)}) == 3


async def test_two_people_in_one_organization_get_two_computers(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    alice, bob, team = "m-" + "a" * 32, "m-" + "b" * 32, "t-" + "c" * 32
    a, b, t = await machines.get(alice), await machines.get(bob), await machines.get(team)
    assert len({a.name, b.name, t.name}) == 3
    assert len({a.token, b.token, t.token}) == 3
    assert a.name == f"t-computer-{alice}"
    volumes = {
        who: {
            m["Source"]
            for c in fake.containers.values()
            if c["Config"]["Labels"][mod.OWNER] == who
            for m in c["HostConfig"]["Mounts"]
        }
        for who in (alice, bob, team)
    }
    assert not volumes[alice] & volumes[bob]
    assert not volumes[alice] & volumes[team]
    # Alice's computer, wired to Bob's volumes, is not handed out.
    fake.containers[f"t-computer-{alice}"]["HostConfig"]["Mounts"].append(
        {"Type": "volume", "Source": f"t-profiles-{bob}"}
    )
    machines._known.clear()
    assert await machines.find(alice) is None


def test_a_project_is_its_own_profile_on_its_owners_computer() -> None:
    """Logins are kept per project (a browser profile of its own) — on the person's one
    computer, not a computer of its own. A shared bot uses its team's, project or not."""
    from types import SimpleNamespace

    from runtime.computer.browser import PROFILE
    from runtime.domain.members import computer_owner, computer_profile

    org, olive, team = uuid.uuid4(), uuid.uuid4(), uuid.uuid4()
    p1, p2 = uuid.uuid4(), uuid.uuid4()

    def bot(project: uuid.UUID | None, visibility: str = "private") -> Any:
        return SimpleNamespace(
            organization_id=org,
            owner_member_id=olive,
            team_id=team,
            visibility=visibility,
            project_id=project,
        )

    a, b, loose = bot(p1), bot(p2), bot(None)
    assert computer_profile(a) == f"p-{p1.hex}" and computer_profile(b) == f"p-{p2.hex}"
    assert computer_profile(loose) == f"m-{olive.hex}"
    # Three sets of logins, one computer: Olive's.
    assert {computer_owner(x) for x in (a, b, loose)} == {f"m-{olive.hex}"}
    assert all(PROFILE.match(computer_profile(x)) for x in (a, b, loose))

    shared = bot(p1, "team")
    assert computer_profile(shared) == computer_owner(shared) == f"t-{team.hex}"

    # A project's profile is never a computer of its own.
    with pytest.raises(ValueError):
        owner_key(computer_profile(a))


C = uuid.UUID("cccccccc-0000-4000-8000-000000000003")
KC = owner_key(C)


class _FakeScreen:
    closed = False

    async def read(self, max_bytes: int) -> bytes:
        return b""

    async def write(self, data: bytes) -> None:
        return None

    async def close(self) -> None:
        self.closed = True


async def test_a_computer_with_its_desktop_open_is_not_stopped_while_idle(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The desktop's VNC stream never reaches the computer's service, so its own idle
    clock would say nobody is there: the runtime counts it."""
    machines, fake, health = docker

    async def raw(*_: Any, **__: Any) -> _FakeScreen:
        return _FakeScreen()

    monkeypatch.setattr(mod.computer_link, "open_raw", raw)
    computer = await machines.get(A)
    screen = await computer.open_screen()
    health["idle_s"] = machines.settings.computer_idle_stop_s + 1
    assert await machines.stop_idle() == []
    assert fake.containers[f"t-computer-{KA}"]["State"]["Running"]

    assert screen._toucher is not None and not screen._toucher.done()  # type: ignore[attr-defined]

    # Closed just now: the person was there a moment ago.
    await screen.close()
    await asyncio.sleep(0)
    assert screen._toucher.cancelled()  # type: ignore[attr-defined]
    await screen.close()  # twice is once
    assert machines._screens[KA] == 0
    assert await machines.stop_idle() == []

    machines._touched[KA] -= machines.settings.computer_idle_stop_s + 1
    assert await machines.stop_idle() == [KA]


async def test_a_computer_being_started_is_not_stopped_under_it(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, health = docker
    await machines.get(A)
    health["idle_s"] = machines.settings.computer_idle_stop_s + 1
    async with machines._locks[KA]:
        assert await machines.stop_idle() == []
    assert fake.containers[f"t-computer-{KA}"]["State"]["Running"]


async def test_computers_restart_on_failure_only_and_shells_have_cpu_limits(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    for role in ("computer", "shell"):
        host = fake.containers[f"t-{role}-{KA}"]["_config"]["HostConfig"]
        assert host["RestartPolicy"]["Name"] == "on-failure"
    shell = fake.containers[f"t-shell-{KA}"]["_config"]["HostConfig"]
    assert shell["NanoCpus"] == int(machines.settings.computer_shell_cpus * 1e9) > 0
    assert shell["PidsLimit"] == machines.settings.computer_shell_pids


async def test_at_the_limit_the_longest_idle_computer_makes_room(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], monkeypatch: pytest.MonkeyPatch
) -> None:
    machines, fake, _ = docker
    machines.settings = machines.settings.model_copy(update={"computer_max_running": 2})
    idle = {KA: 0.0, KB: 0.0}

    async def answers(computer: mod.Computer) -> dict[str, Any]:
        owner = computer.name.removeprefix("t-computer-")
        return {"ok": True, "idle_s": idle.get(owner, 0.0)}

    monkeypatch.setattr(machines, "_health", answers)
    await machines.get(A)
    await machines.get(B)

    # Both busy: the third is refused, and nothing is stopped.
    with pytest.raises(mod.ComputerUnavailableError, match="in use"):
        await machines.get(C)
    assert (
        f"t-computer-{KC}" not in fake.containers
        or not fake.containers[f"t-computer-{KC}"]["State"]["Running"]
    )

    idle[KA] = machines.settings.computer_evict_idle_s + 10
    idle[KB] = machines.settings.computer_evict_idle_s + 99
    await machines.get(C)
    assert fake.containers[f"t-computer-{KC}"]["State"]["Running"]
    assert not fake.containers[f"t-computer-{KB}"]["State"]["Running"]  # idle longest
    assert fake.containers[f"t-computer-{KA}"]["State"]["Running"]


async def test_the_default_limit_is_what_dockers_memory_holds(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    fake.memory = 48 * 1024**3
    assert await machines._limit() == int(48 * 1024 * 0.8) // (3072 + 1024)
    no_limit = machines.settings.model_copy(update={"computer_max_running": 0})
    machines.settings = no_limit
    assert await machines._limit() == 0


async def test_a_shell_left_without_its_computer_is_stopped(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    fake.containers[f"t-computer-{KA}"]["State"] = {"Running": False}
    machines._forget(KA)
    await machines.stop_idle()
    assert not fake.containers[f"t-shell-{KA}"]["State"]["Running"]


# --- the runtime they run under (Kata) --------------------------------------------------------

KATA = "io.containerd.kata.v2"


def kata(docker: tuple[Computers, FakeDocker, dict[str, Any]]) -> None:
    machines, _, _ = docker
    machines.settings = machines.settings.model_copy(update={"computer_docker_runtime": KATA})


async def test_under_a_configured_runtime_both_containers_run_under_it(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    kata(docker)
    machines, fake, _ = docker
    await machines.get(A)
    for role in ("computer", "shell"):
        host = fake.containers[f"t-{role}-{KA}"]["_config"]["HostConfig"]
        assert host["Runtime"] == KATA
        # Hardened the same inside the VM, and sized from the same limits.
        assert host["CapDrop"] == ["ALL"] and host["Memory"] > 0 and host["NanoCpus"] > 0
    assert machines._hardened(fake.containers[f"t-computer-{KA}"], "computer", KA)


@pytest.mark.parametrize(
    ("configured", "found", "kept"),
    [
        ("", "runc", True),
        ("", KATA, False),  # back to runc: the rollback
        (KATA, KATA, True),
        (KATA, "runc", False),  # first use after switching to Kata
        (KATA, "", False),
        (KATA, "io.containerd.kata-qemu.v2", False),
    ],
)
async def test_a_container_under_another_runtime_is_recreated_with_its_volumes(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], configured: str, found: str, kept: bool
) -> None:
    machines, fake, _ = docker
    machines.settings = machines.settings.model_copy(update={"computer_docker_runtime": configured})
    await machines.get(A)
    name = f"t-computer-{KA}"
    fake.containers[name]["HostConfig"]["Runtime"] = found
    volumes = dict(fake.volumes)
    assert machines._hardened(fake.containers[name], "computer", KA) is kept
    machines._known.clear()
    await machines.get(A)
    recreated = ("DELETE", f"/containers/{name}?force=true") in fake.calls
    assert recreated is not kept
    assert fake.volumes == volumes  # its logins and files stay
    assert fake.containers[name]["HostConfig"].get("Runtime", "runc") in (configured or "runc",)


RESOLV = "/etc/orgbots/resolv.conf"
RESOLV_MOUNT = {"Type": "bind", "Source": RESOLV, "Target": "/etc/resolv.conf", "ReadOnly": True}


def kata_dns(docker: tuple[Computers, FakeDocker, dict[str, Any]]) -> None:
    machines, _, _ = docker
    machines.settings = machines.settings.model_copy(
        update={"computer_docker_runtime": KATA, "computer_resolv_conf": RESOLV}
    )


async def test_under_kata_both_containers_get_the_hosts_resolv_conf_read_only(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    """Inside a Kata VM nothing answers Docker's 127.0.0.11, so every lookup failed."""
    kata_dns(docker)
    machines, fake, _ = docker
    await machines.get(A)
    for role in ("computer", "shell"):
        info = fake.containers[f"t-{role}-{KA}"]
        assert RESOLV_MOUNT in info["_config"]["HostConfig"]["Mounts"]
        assert [m for m in info["HostConfig"]["Mounts"] if m["Type"] == "bind"] == [RESOLV_MOUNT]
        assert machines._hardened(info, role, KA)  # accepted


@pytest.mark.parametrize("runtime", ["", KATA])
async def test_without_kata_or_without_the_setting_no_resolv_conf_is_mounted(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], runtime: str
) -> None:
    machines, fake, _ = docker
    resolv = RESOLV if not runtime else ""  # runc with the setting; Kata without it
    machines.settings = machines.settings.model_copy(
        update={"computer_docker_runtime": runtime, "computer_resolv_conf": resolv}
    )
    await machines.get(A)
    for role in ("computer", "shell"):
        info = fake.containers[f"t-{role}-{KA}"]
        assert all(m["Type"] == "volume" for m in info["HostConfig"]["Mounts"])
        assert machines._hardened(info, role, KA)


@pytest.mark.parametrize(
    ("change", "found"),
    [
        ("missing", True),  # made before the setting: safe, recreated when next used
        ("wrong source", False),
        ("writable", False),
        ("other target", False),
        ("extra bind", False),
    ],
)
async def test_a_container_without_exactly_the_resolv_mount_is_recreated_with_its_volumes(
    docker: tuple[Computers, FakeDocker, dict[str, Any]], change: str, found: bool
) -> None:
    kata_dns(docker)
    machines, fake, _ = docker
    await machines.get(A)
    for role in ("computer", "shell"):
        name = f"t-{role}-{KA}"
        mounts = fake.containers[name]["HostConfig"]["Mounts"]
        resolv = next(m for m in mounts if m["Type"] == "bind")
        if change == "missing":
            mounts.remove(resolv)
        elif change == "wrong source":
            resolv["Source"] = "/etc/resolv.conf"
        elif change == "writable":
            resolv["ReadOnly"] = False
        elif change == "other target":
            resolv["Target"] = "/etc/hosts"
        else:
            mounts.append({"Type": "bind", "Source": "/", "Target": "/host", "ReadOnly": True})
        assert not machines._hardened(fake.containers[name], role, KA)
        # Only a missing one is still safe to find (and idle-stop) until next used.
        assert machines._hardened(fake.containers[name], role, KA, as_configured=False) is found
    volumes = dict(fake.volumes)
    machines._known.clear()
    assert (await machines.find(A) is not None) is found
    await machines.get(A)
    for role in ("computer", "shell"):
        name = f"t-{role}-{KA}"
        assert ("DELETE", f"/containers/{name}?force=true") in fake.calls
        assert machines._hardened(fake.containers[name], role, KA)
    assert fake.volumes == volumes  # its logins and files stay


async def test_a_resolv_mount_left_from_kata_is_recreated_away_under_runc(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    kata_dns(docker)
    machines, fake, _ = docker
    await machines.get(A)
    info = fake.containers[f"t-computer-{KA}"]
    info["HostConfig"]["Runtime"] = "runc"
    machines.settings = machines.settings.model_copy(update={"computer_docker_runtime": ""})
    assert not machines._hardened(info, "computer", KA)


async def test_without_a_configured_runtime_dockers_own_default_is_the_one(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    """A host whose Docker defaults to another runtime (nvidia, say) reports it for every
    container made without one: that is not a mismatch to recreate over and over."""
    machines, fake, _ = docker
    fake.info = {"DefaultRuntime": "nvidia"}
    await machines.get(A)
    name = f"t-computer-{KA}"
    fake.containers[name]["HostConfig"]["Runtime"] = "nvidia"
    machines._known.clear()
    await machines.get(A)
    assert ("DELETE", f"/containers/{name}?force=true") not in fake.calls
    fake.containers[name]["HostConfig"]["Runtime"] = KATA
    assert not machines._hardened(fake.containers[name], "computer", KA)


# --- a bot's command goes to the shell, not through the computer --------------------------------


class Recording(httpx.AsyncBaseTransport):
    def __init__(self, who: str) -> None:
        self.who = who
        self.seen: list[httpx.Request] = []

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        await request.aread()
        self.seen.append(request)
        return httpx.Response(200, json={"who": self.who, "path": request.url.path})

    async def close_for_good(self) -> None:
        return None


async def test_a_command_goes_straight_to_the_shell_without_the_computers_token() -> None:
    computer, shell = Recording("computer"), Recording("shell")
    route = mod._ShellRoute(computer, shell)  # type: ignore[arg-type]
    link = mod.Computer(name="c", token="secret-token", transport=route)
    async with link.client() as client:
        ran = await client.post(f"{link.url}/terminal/run", json={"command": "ls"})
        shot = await client.get(f"{link.url}/screenshot")
        listing = await client.post(f"{link.url}/terminal/runs", json={})
    assert ran.json() == {"who": "shell", "path": "/run"}
    assert shot.json()["who"] == "computer" and listing.json()["who"] == "computer"
    sent = shell.seen[0]
    assert "authorization" not in sent.headers
    assert json.loads(sent.content) == {"command": "ls"}
    assert all(r.headers["authorization"] == "Bearer secret-token" for r in computer.seen)


async def test_the_runtime_reaches_the_shell_through_docker_exec_on_its_socket(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, _, _ = docker
    computer = await machines.get(A)
    route = computer.transport
    assert isinstance(route, mod._ShellRoute)
    backend = route.shell.inner._pool._network_backend  # type: ignore[attr-defined]
    assert backend.container == f"t-shell-{KA}" and backend.port == mod.SHELL_SOCKET
    assert route.computer.inner._pool._network_backend.port == mod.PORT  # type: ignore[attr-defined]


def test_a_relay_is_to_a_loopback_port_or_a_socket_path_and_nothing_else() -> None:
    from runtime.gateway.computer_link import _address

    assert _address(8020) == "TCP:127.0.0.1:8020"
    assert _address("/run/shell/shell.sock") == "UNIX-CONNECT:/run/shell/shell.sock"
    for bad in ("run/shell.sock", "/tmp/x,fork", "/x:TCP:1.2.3.4:80"):
        with pytest.raises(ValueError):
            _address(bad)


async def test_the_shells_apparmor_profile_is_the_configured_one(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    """Ubuntu 24.04 stops bubblewrap under `apparmor=unconfined`; the operator's
    `orgbots-shell` profile (unconfined, user namespaces allowed) is used instead."""
    machines, fake, _ = docker
    await machines.get(A)
    shell = fake.containers[f"t-shell-{KA}"]["_config"]["HostConfig"]
    assert "apparmor=unconfined" in shell["SecurityOpt"]  # the default
    machines.settings = machines.settings.model_copy(
        update={"computer_shell_apparmor": "orgbots-shell"}
    )
    await machines.get(B)
    shell = fake.containers[f"t-shell-{KB}"]["_config"]["HostConfig"]
    assert "apparmor=orgbots-shell" in shell["SecurityOpt"]
    assert "no-new-privileges:true" in shell["SecurityOpt"]


class _SlowShell(Recording):
    """A shell whose command runs until `done` is set."""

    def __init__(self) -> None:
        super().__init__("shell")
        self.started = asyncio.Event()
        self.done = asyncio.Event()

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        self.started.set()
        await self.done.wait()
        return await super().handle_async_request(request)


async def test_a_computer_running_a_command_is_not_stopped_or_evicted(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    """A command goes straight to the shell, so the computer's own idle clock never sees
    it: the runtime holds the computer in use while it runs, and for the idle limit
    after, as it does an open desktop."""
    machines, fake, health = docker
    await machines.get(A)
    shell = _SlowShell()
    route = mod._ShellRoute(Recording("computer"), shell, busy=lambda: machines._command(KA))  # type: ignore[arg-type]
    link = mod.Computer(name="c", token="t", transport=route)
    health["idle_s"] = machines.settings.computer_idle_stop_s + 1

    async def run() -> httpx.Response:
        async with link.client() as client:
            return await client.post(f"{link.url}/terminal/run", json={"command": "sleep 600"})

    running = asyncio.create_task(run())
    await shell.started.wait()
    assert machines._screens[KA] == 1
    assert await machines._idle_s(KA) is None
    assert await machines.stop_idle() == []

    shell.done.set()
    assert (await running).json()["who"] == "shell"
    assert machines._screens[KA] == 0
    assert await machines.stop_idle() == []  # ended a moment ago
    machines._touched[KA] -= machines.settings.computer_idle_stop_s + 1
    assert await machines.stop_idle() == [KA]
    assert not fake.containers[f"t-computer-{KA}"]["State"]["Running"]


async def test_a_computer_started_under_older_settings_is_still_found_and_stopped(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    """A changed setting recreates a computer when it is next used, but until then it
    is still found, so it can be idle-stopped and evicted rather than counted forever."""
    machines, fake, health = docker
    await machines.get(A)
    machines.settings = machines.settings.model_copy(
        update={"computer_url_blocklist": "example.com"}
    )
    machines._known.clear()
    info = fake.containers[f"t-computer-{KA}"]
    assert not machines._hardened(info, "computer", KA)
    assert machines._hardened(info, "computer", KA, as_configured=False)
    assert await machines.find(A) is not None
    health["idle_s"] = machines.settings.computer_idle_stop_s + 1
    assert await machines.stop_idle() == [KA]

    # A loosened one is still never found.
    await machines.get(A)
    machines._known.clear()
    fake.containers[f"t-computer-{KA}"]["HostConfig"]["Privileged"] = True
    assert await machines.find(A) is None


async def test_a_changed_apparmor_profile_recreates_the_shell(
    docker: tuple[Computers, FakeDocker, dict[str, Any]],
) -> None:
    machines, fake, _ = docker
    await machines.get(A)
    name = f"t-shell-{KA}"
    assert machines._hardened(fake.containers[name], "shell", KA)
    machines.settings = machines.settings.model_copy(
        update={"computer_shell_apparmor": "orgbots-shell"}
    )
    assert not machines._hardened(fake.containers[name], "shell", KA)
    machines._known.clear()
    await machines.get(A)
    assert ("DELETE", f"/containers/{name}?force=true") in fake.calls
    assert "apparmor=orgbots-shell" in fake.containers[name]["HostConfig"]["SecurityOpt"]
    assert machines._hardened(fake.containers[name], "shell", KA)
