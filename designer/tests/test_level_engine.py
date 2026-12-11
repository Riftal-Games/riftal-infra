import atexit
import hashlib
import io
import json
import re
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

import pytest

from designer import level_engine, phar, stack
from designer.bridge import Bridge
from designer.level import LevelError
from designer.level_engine import Sources, read_tree
from tests import test_level
from tests.fake_bridge import FakeBridge
from tests.test_level import _index

# The folder the run's own phar is built into; the fake engine writes DesignBridge.phar there and the run removes it.
PLUGINS = Path(tempfile.mkdtemp(prefix="riftal-test-plugins-"))
atexit.register(shutil.rmtree, PLUGINS, ignore_errors=True)
SOURCES = Sources(Path("/src/designbridge"), PLUGINS, Path("/src/tools"), 19190)
root = test_level.root
WORK = "riftal_smoke_levelbuild_zt"
OUTPUT = "riftal_smoke_level_zt"
BOOTED = "[Server thread/INFO]: [DesignBridge] enabled, bridge target 0.0.0.0:19140\n[Server thread/INFO]: Done (3.2s)!\n"
# Each runtime's own spelling of the verbs the fake answers in docker's; wslc's is from devtools/rig.js and dev-stack.ps1.
SPELLINGS = {
    "wslc": {"ps": ["list"], "rm": ["remove"], "volume rm": ["volume", "remove"]},
    "docker": {"ps": ["ps"], "rm": ["rm"], "volume rm": ["volume", "rm"]},
}

CONFIG_BLOB = b'{"architecture":"amd64","os":"linux","rootfs":{"type":"layers","diff_ids":[]}}'
CONFIG = hashlib.sha256(CONFIG_BLOB).hexdigest()
MANIFEST_BLOB = json.dumps({"schemaVersion": 2, "config": {"digest": f"sha256:{CONFIG}"}, "layers": []}).encode()
MANIFEST = hashlib.sha256(MANIFEST_BLOB).hexdigest()
INDEX_BLOB = json.dumps({"schemaVersion": 2, "manifests": [{"digest": f"sha256:{MANIFEST}"}]}).encode()
INDEX = hashlib.sha256(INDEX_BLOB).hexdigest()


def tar_of(files: dict[str, bytes]) -> bytes:
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w") as tar:
        for path, body in files.items():
            info = tarfile.TarInfo(f"./{path}")
            info.size = len(body)
            tar.addfile(info, io.BytesIO(body))
    return out.getvalue()


def image_tar(manifest: bytes = MANIFEST_BLOB, config: bytes | None = CONFIG_BLOB, index: bytes = INDEX_BLOB, listed: object = None, extra: bytes = b"") -> bytes:
    """What ``image save`` writes on either runtime: an OCI layout with the legacy ``manifest.json`` beside it."""
    files = {f"blobs/sha256/{hashlib.sha256(b).hexdigest()}": b for b in (manifest, index)}
    if config is not None:
        files[f"blobs/sha256/{hashlib.sha256(config).hexdigest()}"] = config
    if extra:
        files[f"blobs/sha256/{hashlib.sha256(extra).hexdigest()}"] = extra
    files["manifest.json"] = json.dumps([{"Config": f"blobs/sha256/{CONFIG}"}] if listed is None else listed).encode()
    return tar_of(files)


class FakeEngine:
    """Answers the engine and git argv the build sends, holding volumes, containers and logs in memory."""

    def __init__(self, stop_log: str = "", boot_log: str = "", exit_lag: int = 0, save_lag: int = 0) -> None:
        self.calls: list[list[str]] = []
        self.booted = BOOTED
        self.save_lag = save_lag
        self.pending: dict[str, list] = {}
        self.volumes: set[str] = set()
        self.exited: set[str] = set()
        self.mounts: dict[str, list[str]] = {}
        self.logs: dict[str, str] = {}
        self.tokens: list[str] = []
        self.dirty: set[str] = set()
        self.phar_error: bytes | None = None
        self.phar_written = True
        self.omit: set[str] = set()
        self.lag: dict[str, int] = {}
        self.level = {"db/CURRENT": b"MANIFEST-1\n", "level.dat": b"\x0a"}
        self.stray: dict[str, bytes] = {}
        self.copied: dict[str, bytes] = {}
        self.absent_says = b"Error response from daemon: get volume: no such volume"
        self.inspect_error: bytes | None = None
        self.vanished: dict[str, bytes] = {}
        self.image_id = f"sha256:{CONFIG}"
        self.saved_image = image_tar()
        self.save_error: bytes | None = None
        self.stop_log, self.boot_log, self.exit_lag, self.written = stop_log, boot_log, exit_lag, b""

    @staticmethod
    def is_phar_build(args: list[str]) -> bool:
        return "--name" in args and args[args.index("--name") + 1].startswith(level_engine.PHAR_PREFIX)

    @staticmethod
    def id_of(name: str) -> str:
        return hashlib.sha256(name.encode()).hexdigest()[:12]

    def __call__(self, argv: list[str], stdin: bytes | None, timeout: float) -> subprocess.CompletedProcess[bytes]:
        self.calls.append(argv)
        args, out, err, code = argv[1:], b"", b"", 0
        if argv[0] != "git":
            spoken, other = SPELLINGS[argv[0]], SPELLINGS["docker" if argv[0] == "wslc" else "wslc"]
            if any(args[:len(v)] == v for v in other.values() if v not in spoken.values()):
                return subprocess.CompletedProcess(argv, 1, stdout=b"", stderr=f"{argv[0]}: unknown verb {' '.join(args[:2])}".encode())
            args = next(([*k.split(), *args[len(v):]] for k, v in spoken.items() if args[:len(v)] == v), args)
        if argv[0] == "git":
            if "status" in argv:
                out = b" M plugin.yml\n" if Path(argv[2]).name in self.dirty else b""
            else:
                out = f"{Path(argv[2]).name}-sha\n".encode()
        elif args[:2] == ["volume", "inspect"]:
            if self.inspect_error is not None:
                code, err = 1, self.inspect_error
            elif args[2] not in self.volumes:
                code, err = 1, self.absent_says
        elif args[:2] == ["volume", "create"]:
            self.volumes.add(args[2])
        elif args[:2] == ["volume", "rm"]:
            self.volumes.discard(args[2])
        elif args[:3] == ["ps", "-a", "-q"]:
            # docker's ps -q answers ids, never names.
            out = "\n".join(map(self.id_of, [*self.mounts, *self.vanished])).encode()
        elif args[0] == "inspect" and (gone := next((n for n in self.vanished if self.id_of(n) == args[1]), None)):
            code, err = 1, self.vanished[gone]
        elif args[0] == "inspect":
            name = next((n for n in self.mounts if self.id_of(n) == args[1]), args[1])
            info = {"Name": f"/{name}", "Image": self.image_id, "State": {"Status": "exited" if name in self.exited else "running"}}
            if name in self.lag and (left := self.lag.pop(name) - 1):
                self.lag[name] = left
            elif name in self.logs and stack.SHUTDOWN_MARKER in self.logs[name]:
                self.exited.add(name)
            info["Mounts"] = [{"Type": "volume", "Name": v} for v in self.mounts.get(name, [])]
            out = json.dumps([{k: v for k, v in info.items() if k not in self.omit}]).encode()
        elif args[:3] == ["image", "save", "-o"]:
            if self.save_error is not None:
                code, err = 1, self.save_error
            else:
                Path(args[3]).write_bytes(self.saved_image)
        elif args[:2] == ["run", "-d"]:
            name = args[args.index("--name") + 1]
            self.mounts[name], self.logs[name] = [name], self.boot_log + self.booted
        elif args[:2] == ["run", "--rm"] and self.is_phar_build(args):
            if self.phar_error is not None:
                code, err = 1, self.phar_error
            elif self.phar_written:
                out_mount = next(a for a in args if a.endswith(":/out"))
                (Path(out_mount.removesuffix(":/out")) / "DesignBridge.phar").write_bytes(b"phar")
        elif args[:2] == ["run", "--rm"]:
            if "tee" in args:
                self.written = stdin or b""
            elif "cp" in args:
                self.copied = {**self.level, "level-manifest.json": self.written, **self.stray}
            else:
                out = tar_of(self.copied if f"{OUTPUT}:/data:ro" in args else self.level)
        elif args[0] == "logs":
            out = self.logs[args[1]].encode()
            # The save lands save_lag reads after the stop, so a stop that reads the log once misses it.
            if args[1] in self.pending:
                self.pending[args[1]][0] -= 1
                if not self.pending[args[1]][0]:
                    self.logs[args[1]] += self.pending.pop(args[1])[1]
        elif args[0] == "attach" and stdin == b"stop\n":
            saved = f"{self.stop_log}[Server thread/INFO]: {stack.SHUTDOWN_MARKER}\n"
            if self.save_lag:
                self.pending[args[1]] = [self.save_lag, saved]
            else:
                self.logs[args[1]] += saved
            if self.exit_lag:
                self.lag[args[1]] = self.exit_lag
            else:
                self.exited.add(args[1])
        elif args[0] == "rm":
            if args[1] in self.exited:
                del self.mounts[args[1]]
            else:
                code, err = 1, b"cannot remove a running container"
        return subprocess.CompletedProcess(argv, code, stdout=out, stderr=err)

    def verbs(self) -> list[str]:
        return [" ".join(a[1:3]) for a in self.calls if a[0] != "git"]


def _build(engine: FakeEngine, fake: FakeBridge, root: Path, runtime: str = "docker") -> Path:
    def connect(port: int, token: str) -> Bridge:
        engine.tokens.append(token)
        return Bridge("127.0.0.1", fake.port, fake.token, timeout=2.0, max_retries=1)

    return level_engine.build("zt", runtime, SOURCES, root=root, runner=engine, connect=connect, index=_index(), checks_path=root / "checks.yaml", mines_config=root / "mines.yml")


@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_build_boots_stops_and_writes_the_lock_and_manifest(fake: FakeBridge, root: Path, runtime: str) -> None:
    engine = FakeEngine()
    lock = json.loads(_build(engine, fake, root, runtime).read_text(encoding="utf-8"))
    assert {a[0] for a in engine.calls if a[0] != "git"} == {runtime}
    run = next(a for a in engine.calls if a[1:3] == ["run", "-d"])
    assert run[run.index("-p") + 1] == "127.0.0.1:19190:19140/tcp" and run.count("-p") == 1
    flags = next(a for a in run if a.startswith("POCKETMINE_ARGS=")).split()
    assert {"POCKETMINE_ARGS=--level-name=zt", "--level-type=normal", "--level-seed=7", "--xbox-auth=false", "--auto-report.enabled=0"} <= set(flags)
    assert [f for f in flags if f.startswith("--auto-updater.enabled")] == ["--auto-updater.enabled=0"]
    assert [f for f in flags if f.startswith("--anonymous-statistics.enabled")] == ["--anonymous-statistics.enabled=0"]
    assert "riftal_smoke_levelbuild_zt:/data" in run and f"{PLUGINS.as_posix()}:/plugins" in run
    copy_out = next(a for a in engine.calls if a[1:3] == ["run", "--rm"] and "tar" in a)
    assert copy_out[copy_out.index("-v") + 1] == "riftal_smoke_levelbuild_zt:/data:ro"
    assert f"DESIGNBRIDGE_TOKEN={engine.tokens[0]}" in run
    verbs, remove = engine.verbs(), " ".join(SPELLINGS[runtime]["rm"])
    removed = verbs.index(f"{remove} riftal_smoke_levelbuild_zt")
    assert verbs.index("attach riftal_smoke_levelbuild_zt") < removed < verbs.index("run --rm", removed)
    assert (lock["core_image"], lock["designbridge_commit"], lock["toolkit_commit"]) == (f"sha256:{CONFIG}", "designbridge-sha", f"{root.name}-sha")
    tree, size, _ = read_tree(tar_of(engine.level))
    assert lock["size_bytes"] == size == 12
    assert json.loads(engine.written) == {"content_sha256": lock["content_sha256"], "tree_sha256": tree}
    tee = next(a for a in engine.calls if "tee" in a)
    assert tee[tee.index("-v") + 1] == f"{WORK}:/data" and tee[-1] == "/data/worlds/zt/level-manifest.json"
    assert read_tree(tar_of(engine.copied))[0] == tree


def test_the_level_is_copied_to_a_fresh_output_volume_with_plain_named_mounts(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.volumes.add(OUTPUT)
    _build(engine, fake, root)
    verbs = [" ".join(a[1:]) for a in engine.calls if a[0] != "git"]
    removed, created = f"volume rm {OUTPUT}", f"volume create {OUTPUT}"
    assert verbs.count(removed) == verbs.count(created) == 1
    copy = next(a for a in engine.calls if "cp" in a)
    assert next(i for i, v in enumerate(verbs) if "tee" in v) < verbs.index(removed) < verbs.index(created) < verbs.index(" ".join(copy[1:]))
    assert copy[1:] == ["run", "--rm", "--memory", "1G", "--cpus", "1", "-v", f"{WORK}:/work:ro", "-v", f"{OUTPUT}:/data", stack.IMAGE, "cp", "-R", "/work/worlds/zt/.", "/data/"]
    assert {*engine.copied} == {"db/CURRENT", "level.dat", "level-manifest.json"}
    assert OUTPUT in engine.volumes and WORK in engine.volumes


def test_a_rebuild_refuses_while_the_output_volume_is_mounted_before_the_server_boots(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.volumes.add(OUTPUT)
    engine.mounts["instance"] = [OUTPUT]
    with pytest.raises(LevelError, match=f"volume {OUTPUT} is mounted by instance"):
        _build(engine, fake, root)
    assert not [a for a in engine.calls if a[1] in ("run", "rm", "remove") or a[1:3] in (["volume", "rm"], ["volume", "remove"], ["volume", "create"])]
    assert engine.tokens == [] and not (root / "levels" / "zt.lock.json").exists()


@pytest.mark.parametrize("stray", [{"junk.txt": b"x"}, {"db/extra.ldb": b"x"}, {"level.dat": b"\x0b"}])
def test_a_file_that_is_not_the_level_at_the_output_root_fails_the_build(fake: FakeBridge, root: Path, stray: dict[str, bytes]) -> None:
    engine = FakeEngine()
    engine.stray = stray
    with pytest.raises(LevelError, match=f"tree hash of {OUTPUT} is .* not the manifest's"):
        _build(engine, fake, root)


@pytest.mark.parametrize(("runtime", "verbs"), [
    ("wslc", ["volume inspect", "volume inspect", "list -a", "volume remove", "volume create", "run --rm", "run -d"]),
    ("docker", ["volume inspect", "volume inspect", "ps -a", "volume rm", "volume create", "run --rm", "run -d"]),
])
def test_an_existing_volume_is_recreated_but_one_in_use_is_refused_by_name(fake: FakeBridge, root: Path, runtime: str, verbs: list[str]) -> None:
    engine = FakeEngine()
    engine.volumes.add(WORK)
    _build(engine, fake, root, runtime)
    assert engine.verbs()[:7] == verbs

    engine.mounts["instance"] = [WORK]
    before = len(engine.calls)
    with pytest.raises(LevelError, match="mounted by instance"):
        _build(engine, fake, root, runtime)
    assert not [a for a in engine.calls[before:] if a[1] in ("run", "rm", "remove") or a[1:3] in (["volume", "rm"], ["volume", "remove"])]


@pytest.mark.parametrize("says", [b"Error response from daemon: get riftal_smoke_level_zt: no such volume", b"volume riftal_smoke_level_zt not found", b"Volume does not exist"])
def test_a_volume_the_engine_names_as_absent_is_created(fake: FakeBridge, root: Path, says: bytes) -> None:
    engine = FakeEngine()
    engine.absent_says = says
    _build(engine, fake, root)
    assert engine.verbs()[:5] == ["volume inspect", "volume inspect", "volume create", "run --rm", "run -d"]


@pytest.mark.parametrize("says", [b"", b"Cannot connect to the Docker daemon", b"permission denied", b"error: container service unavailable"])
@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_a_volume_inspect_that_fails_without_naming_absence_refuses_before_any_change(fake: FakeBridge, root: Path, runtime: str, says: bytes) -> None:
    engine = FakeEngine()
    engine.volumes.add("riftal_smoke_level_zt")
    engine.inspect_error = says
    with pytest.raises(LevelError, match="cannot tell whether volume riftal_smoke_level_zt exists"):
        _build(engine, fake, root, runtime)
    assert engine.verbs() == ["volume inspect"]
    assert "riftal_smoke_level_zt" in engine.volumes


@pytest.mark.parametrize("says", [
    b"error: no such object: 9dd6acfbdb1d",
    b"Error response from daemon: No such container: 9dd6acfbdb1d",
    b"Error: No such object: 9dd6acfbdb1d",
])
@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_a_container_that_vanishes_between_the_listing_and_its_inspect_is_skipped(fake: FakeBridge, root: Path, runtime: str, says: bytes) -> None:
    engine = FakeEngine()
    engine.volumes.add(OUTPUT)
    engine.vanished["helper"] = says
    _build(engine, fake, root, runtime)
    assert OUTPUT in engine.volumes and "run -d" in engine.verbs()


def test_a_vanished_container_does_not_hide_one_that_still_mounts_the_volume(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.volumes.add(OUTPUT)
    engine.vanished["helper"] = b"error: no such object: 9dd6acfbdb1d"
    engine.mounts["instance"] = [OUTPUT]
    with pytest.raises(LevelError, match=f"volume {OUTPUT} is mounted by instance"):
        _build(engine, fake, root)


@pytest.mark.parametrize("says", [
    b"",
    b"Cannot connect to the Docker daemon",
    b"permission denied",
    b"error: container service unavailable",
    b"error: container runtime not found",
    b"error: container runtime socket not found",
    b"Error: container service does not exist",
])
@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_a_container_inspect_that_fails_without_naming_absence_refuses_before_any_change(fake: FakeBridge, root: Path, runtime: str, says: bytes) -> None:
    engine = FakeEngine()
    engine.volumes.add(OUTPUT)
    engine.vanished["helper"] = says
    with pytest.raises(LevelError, match=f"cannot tell whether container {FakeEngine.id_of('helper')} mounts a volume"):
        _build(engine, fake, root, runtime)
    assert not [a for a in engine.calls if a[1] in ("run", "rm", "remove") or a[1:3] in (["volume", "rm"], ["volume", "remove"], ["volume", "create"])]
    assert OUTPUT in engine.volumes


def test_a_mine_gate_refusal_makes_no_engine_call(fake: FakeBridge, root: Path) -> None:
    (root / "mines.yml").unlink()
    engine = FakeEngine()
    with pytest.raises(LevelError, match="cannot read the mines world list"):
        _build(engine, fake, root)
    assert engine.calls == []


def test_each_build_runs_with_its_own_token(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    _build(engine, fake, root)
    _build(engine, fake, root)
    runs = [next(e for e in a if e.startswith("DESIGNBRIDGE_TOKEN=")) for a in engine.calls if a[1:3] == ["run", "-d"]]
    assert runs == [f"DESIGNBRIDGE_TOKEN={t}" for t in engine.tokens] and len(set(engine.tokens)) == 2


@pytest.mark.parametrize(("boot_log", "match"), [
    ("[Server thread/CRITICAL]: Could not load plugin DesignBridge\n", "Could not load plugin DesignBridge"),
    ("[Server thread/INFO]: pocketmine\\plugin\\PluginException: bad plugin.yml\n", "PluginException: bad plugin.yml"),
])
def test_an_error_in_the_boot_log_stops_before_the_bridge_is_reached(fake: FakeBridge, root: Path, boot_log: str, match: str) -> None:
    engine = FakeEngine(boot_log=boot_log)
    with pytest.raises(LevelError, match=match):
        _build(engine, fake, root)
    assert engine.tokens == [] and "rm riftal_smoke_levelbuild_zt" in engine.verbs()


@pytest.mark.parametrize("booted", BOOTED.splitlines(keepends=True))
def test_boot_waits_for_both_ready_lines(fake: FakeBridge, root: Path, monkeypatch: pytest.MonkeyPatch, booted: str) -> None:
    monkeypatch.setattr(level_engine, "BOOT_TIMEOUT", 1)
    engine = FakeEngine()
    engine.booted = booted
    with pytest.raises(LevelError, match="logged no"):
        _build(engine, fake, root)
    assert engine.tokens == [] and "rm riftal_smoke_levelbuild_zt" in engine.verbs()


# At a lag of 2 the first two inspects report running, and removal needs the status read, not just a wait.
@pytest.mark.parametrize("exit_lag", [1, 2])
def test_removal_waits_for_the_container_to_exit(fake: FakeBridge, root: Path, exit_lag: int) -> None:
    engine = FakeEngine(exit_lag=exit_lag)
    _build(engine, fake, root)
    assert "rm riftal_smoke_levelbuild_zt" in engine.verbs() and "riftal_smoke_levelbuild_zt" not in engine.mounts


def test_an_error_logged_with_a_late_shutdown_line_still_refuses_the_build(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine("[Server thread/ERROR]: Could not save chunk\n", save_lag=1)
    with pytest.raises(LevelError, match="Could not save chunk"):
        _build(engine, fake, root)
    assert "rm riftal_smoke_levelbuild_zt" in engine.verbs() and not (root / "levels" / "zt.lock.json").exists()


def test_the_marker_and_text_files_feed_the_content_hash(fake: FakeBridge, root: Path) -> None:
    hashes = []
    for docs in ({}, {}, {"design_npcs.json": b'{"npcs": [{"name": "guard"}]}'}, {"design_texts.json": b'{"texts": [{"text": "Mine A"}]}'}):
        engine = FakeEngine()
        engine.level.update(docs)
        hashes.append(json.loads(_build(engine, fake, root).read_text(encoding="utf-8"))["content_sha256"])
    assert hashes[0] == hashes[1] and len(set(hashes)) == 3


# The container step's python image carries no git. The host-side pytest step runs this on the runner, which has it.
@pytest.mark.skipif(shutil.which("git") is None, reason="needs a git binary, absent from the container test image")
def test_a_changed_lock_does_not_mark_the_toolkit_dirty(tmp_path: Path) -> None:
    def git(*args: str) -> None:
        subprocess.run(["git", "-C", str(tmp_path), "-c", "user.name=t", "-c", "user.email=t@t", *args], check=True, capture_output=True)

    (tmp_path / "levels").mkdir()
    (tmp_path / "levels" / "zt.lock.json").write_text("{}\n", encoding="utf-8")
    (tmp_path / "README.md").write_text("a\n", encoding="utf-8")
    git("init", "-q")
    git("add", ".")
    git("commit", "-q", "-m", "c")
    (tmp_path / "levels" / "zt.lock.json").write_text('{"seed": 8}\n', encoding="utf-8")
    (tmp_path / "levels" / "zu.lock.json").write_text("{}\n", encoding="utf-8")
    assert not level_engine.commit(level_engine.run_process, tmp_path).endswith("-dirty")
    (tmp_path / "README.md").write_text("b\n", encoding="utf-8")
    assert level_engine.commit(level_engine.run_process, tmp_path).endswith("-dirty")


def test_a_named_designbridge_commit_stands_in_for_git(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    def no_git(*_: object, **__: object) -> None:
        raise AssertionError("git was run")

    monkeypatch.setenv("DESIGNER_DESIGNBRIDGE_COMMIT", "a" * 40)
    assert level_engine.designbridge_commit(no_git, tmp_path, tmp_path) == "a" * 40
    monkeypatch.setenv("DESIGNER_DESIGNBRIDGE_COMMIT", "main")
    with pytest.raises(LevelError, match="40-character"):
        level_engine.designbridge_commit(no_git, tmp_path, tmp_path)


@pytest.mark.parametrize("dirty", [{"designbridge"}, {"lib"}, {"designbridge", "lib"}])
def test_a_dirty_designbridge_or_lib_tree_marks_its_commit(fake: FakeBridge, root: Path, dirty: set[str]) -> None:
    engine = FakeEngine()
    engine.dirty |= dirty
    lock = json.loads(_build(engine, fake, root).read_text(encoding="utf-8"))
    assert (lock["designbridge_commit"], lock["toolkit_commit"]) == ("designbridge-sha-dirty", f"{root.name}-sha")


def test_clean_designbridge_and_lib_trees_leave_the_commit_unmarked(fake: FakeBridge, root: Path) -> None:
    lock = json.loads(_build(FakeEngine(), fake, root).read_text(encoding="utf-8"))
    assert lock["designbridge_commit"] == "designbridge-sha"


def test_an_inspect_without_the_image_key_is_named_and_still_stops(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.omit.add("Image")
    with pytest.raises(stack.StackError, match="no 'Image' key"):
        _build(engine, fake, root)
    assert "rm riftal_smoke_levelbuild_zt" in engine.verbs() and not (root / "levels" / "zt.lock.json").exists()


@pytest.mark.parametrize(("runtime", "reported"), [("wslc", CONFIG), ("docker", MANIFEST), ("docker", INDEX)])
def test_the_lock_records_the_config_digest_whichever_form_the_engine_reports(fake: FakeBridge, root: Path, runtime: str, reported: str) -> None:
    engine = FakeEngine()
    engine.image_id = f"sha256:{reported}"
    lock = json.loads(_build(engine, fake, root, runtime).read_text(encoding="utf-8"))
    assert lock["core_image"] == f"sha256:{CONFIG}"
    save = next(a for a in engine.calls if a[1:3] == ["image", "save"])
    assert save[-1] == f"sha256:{reported}" and save[3] == "-o"


@pytest.mark.parametrize(("what", "match"), [
    ("tag", "not a sha256 id"),
    ("unknown", "its form cannot be told"),
    ("layer", "not its manifest"),
    ("no_config", "no config blob"),
    ("two_images", "exactly one image"),
    ("foreign_manifest", "not its manifest"),
    ("foreign_index", "not its manifest, nor an index"),
    ("save_failed", "image save failed"),
])
def test_an_image_whose_config_digest_cannot_be_told_refuses_and_writes_no_lock(fake: FakeBridge, root: Path, what: str, match: str) -> None:
    engine = FakeEngine()
    layer = b'{"not": "a manifest"}'
    foreign = json.dumps({"schemaVersion": 2, "config": {"digest": "sha256:" + "0" * 64}}).encode()
    if what == "tag":
        engine.image_id = "local-pocketmine-mp:latest"
    elif what == "unknown":
        engine.image_id = "sha256:" + "1" * 64
    elif what == "layer":
        engine.image_id = f"sha256:{hashlib.sha256(layer).hexdigest()}"
        engine.saved_image = tar_of({f"blobs/sha256/{hashlib.sha256(layer).hexdigest()}": layer, f"blobs/sha256/{CONFIG}": CONFIG_BLOB, "manifest.json": json.dumps([{"Config": f"blobs/sha256/{CONFIG}"}]).encode()})
    elif what == "no_config":
        engine.saved_image = image_tar(config=None)
    elif what == "two_images":
        engine.saved_image = image_tar(listed=[{"Config": f"blobs/sha256/{CONFIG}"}] * 2)
    elif what == "foreign_manifest":
        engine.image_id = f"sha256:{hashlib.sha256(foreign).hexdigest()}"
        engine.saved_image = image_tar(manifest=foreign)
    elif what == "foreign_index":
        other = json.dumps({"schemaVersion": 2, "config": {"digest": "sha256:" + "0" * 64}, "layers": []}).encode()
        stray = json.dumps({"schemaVersion": 2, "manifests": [{"digest": f"sha256:{hashlib.sha256(other).hexdigest()}"}]}).encode()
        engine.image_id = f"sha256:{hashlib.sha256(stray).hexdigest()}"
        engine.saved_image = image_tar(index=stray, extra=other)
    else:
        engine.save_error = b"no such image"
    with pytest.raises(LevelError, match=match):
        _build(engine, fake, root, "docker")
    assert "rm riftal_smoke_levelbuild_zt" in engine.verbs() and "tee" not in engine.calls[-1]
    assert not (root / "levels" / "zt.lock.json").exists()


@pytest.mark.parametrize(("stop_log", "findings", "match"), [
    ("", [{"kind": "entity", "chunk": [0, 0], "save_id": "Item"}], "1 item or entity finding"),
    ("[Server thread/ERROR]: Could not save chunk\n", [], "Could not save chunk"),
])
def test_a_refused_build_still_stops_cleanly_and_writes_nothing(fake: FakeBridge, root: Path, stop_log: str, findings: list, match: str) -> None:
    fake.scan_findings, engine = findings, FakeEngine(stop_log)
    with pytest.raises(LevelError, match=match):
        _build(engine, fake, root)
    assert "rm riftal_smoke_levelbuild_zt" in engine.verbs() and "tee" not in engine.calls[-1]
    assert not (root / "levels" / "zt.lock.json").exists()


@pytest.mark.parametrize("zone", ["overworld", "player_hub", "backups", "Lumber"])
def test_a_refused_name_makes_no_engine_call(zone: str) -> None:
    engine = FakeEngine()
    with pytest.raises(LevelError):
        level_engine.build(zone, "wslc", SOURCES, runner=engine)
    assert engine.calls == []


def test_the_tree_hash_is_sha256sum_output_without_the_manifest() -> None:
    files = {"level.dat": b"a", "db/000005.ldb": b"bb", "design_npcs.json": b'{"npcs": []}'}
    tree, size, docs = read_tree(tar_of({**files, "level-manifest.json": b"{}"}))
    listing = "".join(f"{hashlib.sha256(files[p]).hexdigest()}  {p}\n" for p in sorted(files))
    assert tree == hashlib.sha256(listing.encode()).hexdigest()
    assert (size, docs) == (15, {"design_npcs.json": {"npcs": []}})


def test_the_cli_refuses_a_designbridge_with_no_sibling_lib(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    from designer.cli import main

    (tmp_path / "designbridge").mkdir()
    assert main(["level", "build", "zt", "--designbridge", str(tmp_path / "designbridge")]) == 1
    assert "no lib at" in capsys.readouterr().err


def test_the_cli_refuses_the_stacks_own_plugins_folder(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    from designer.cli import main

    (tmp_path / "designbridge").mkdir()
    (tmp_path / "lib").mkdir()
    assert main(["level", "build", "zt", "--designbridge", str(tmp_path / "designbridge"), "--plugins", str(stack.STACK_DIR / "plugins")]) == 1
    assert "never replaces the phar the stack loads" in capsys.readouterr().err


def limit_of(argv: list[str], flag: str) -> str:
    assert argv.count(flag) == 1, argv
    return argv[argv.index(flag) + 1]


def phar_run(engine: FakeEngine) -> list[str]:
    return next(a for a in engine.calls if a[0] != "git" and a[1] == "run" and FakeEngine.is_phar_build(a))


def containers(engine: FakeEngine) -> tuple[list[str], list[list[str]]]:
    runs = [a for a in engine.calls if a[0] != "git" and a[1] == "run"]
    return next(a for a in runs if "-d" in a), [a for a in runs if "--rm" in a and not FakeEngine.is_phar_build(a)]


@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_the_server_and_every_tool_container_run_under_the_default_limits(fake: FakeBridge, root: Path, runtime: str) -> None:
    engine = FakeEngine()
    _build(engine, fake, root, runtime)
    server, tools = containers(engine)
    assert (limit_of(server, "--memory"), limit_of(server, "--cpus")) == ("2G", "2")
    assert len(tools) == 4
    assert {(limit_of(t, "--memory"), limit_of(t, "--cpus")) for t in tools} == {("1G", "1")}
    assert (limit_of(phar_run(engine), "--memory"), limit_of(phar_run(engine), "--cpus")) == ("2G", "2")


@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_the_limits_are_overridable_per_container_kind(fake: FakeBridge, root: Path, runtime: str) -> None:
    engine = FakeEngine()
    limits = level_engine.Limits(memory="3G", cpus="1.5", tool_memory="512M", tool_cpus="0.5")
    level_engine.build("zt", runtime, SOURCES, root=root, runner=engine, limits=limits, index=_index(), checks_path=root / "checks.yaml",
                       mines_config=root / "mines.yml", connect=lambda port, token: Bridge("127.0.0.1", fake.port, fake.token, timeout=2.0, max_retries=1))
    server, tools = containers(engine)
    assert (limit_of(server, "--memory"), limit_of(server, "--cpus")) == ("3G", "1.5")
    assert (limit_of(phar_run(engine), "--memory"), limit_of(phar_run(engine), "--cpus")) == ("3G", "1.5")
    assert {(limit_of(t, "--memory"), limit_of(t, "--cpus")) for t in tools} == {("512M", "0.5")}


@pytest.mark.parametrize("field,value", [("memory", "lots"), ("memory", "2gb "), ("memory", "-1g"), ("memory", "4g"), ("memory", "512m"), ("memory", "10"), ("memory", "512K"), ("memory", "0M"), ("memory", "01G"), ("tool_memory", ""), ("cpus", "two"), ("cpus", "-1"), ("tool_cpus", "1.")])
def test_a_malformed_limit_is_refused_before_any_engine_call(field: str, value: str) -> None:
    with pytest.raises(LevelError, match="must be a"):
        level_engine.Limits(**{field: value})


def test_zero_leaves_the_flag_out_of_the_argv() -> None:
    uncapped = level_engine.Limits(memory="0", cpus="0", tool_memory="0", tool_cpus="0")
    assert uncapped.server() == [] and uncapped.tool() == []
    half = level_engine.Limits(memory="0", cpus="0.0", tool_memory="0", tool_cpus="1")
    assert half.server() == [] and half.tool() == ["--cpus", "1"]
    assert level_engine.Limits(memory="10M", cpus="2").server() == ["--memory", "10M", "--cpus", "2"]


@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_a_zero_limit_reaches_no_container_argv(fake: FakeBridge, root: Path, runtime: str) -> None:
    engine = FakeEngine()
    limits = level_engine.Limits(memory="0", cpus="0", tool_memory="0", tool_cpus="0")
    level_engine.build("zt", runtime, SOURCES, root=root, runner=engine, limits=limits, index=_index(), checks_path=root / "checks.yaml",
                       mines_config=root / "mines.yml", connect=lambda port, token: Bridge("127.0.0.1", fake.port, fake.token, timeout=2.0, max_retries=1))
    server, tools = containers(engine)
    assert len(tools) == 4
    assert not any(flag in argv for argv in [server, phar_run(engine), *tools] for flag in ("--memory", "--cpus"))


def test_the_cli_defaults_and_overrides_reach_the_limits() -> None:
    from designer.cli import build_parser

    parser = build_parser()
    options = parser.parse_args(["level", "build", "zt"])
    assert (options.memory, options.cpus, options.tool_memory, options.tool_cpus) == ("2G", "2", "1G", "1")
    options = parser.parse_args(["level", "build", "zt", "--memory", "4G", "--cpus", "3", "--tool-memory", "2G", "--tool-cpus", "2"])
    assert (options.memory, options.cpus, options.tool_memory, options.tool_cpus) == ("4G", "3", "2G", "2")


def _cli_build(monkeypatch: pytest.MonkeyPatch, tmp_path: Path, *extra: str) -> tuple[int, list[level_engine.Limits]]:
    from designer.cli import main

    seen: list[level_engine.Limits] = []
    lock = tmp_path / "zt.lock.json"
    lock.write_text(json.dumps({"content_sha256": "c0ffee"}), encoding="utf-8")

    def fake_build(zone: str, runtime: str, sources: Sources, **kwargs: level_engine.Limits) -> Path:
        seen.append(kwargs["limits"])
        return lock

    monkeypatch.setattr(level_engine, "build", fake_build)
    monkeypatch.setattr(stack, "runtime_name", lambda: "docker")
    monkeypatch.setattr(phar, "fetch_tools", lambda: tmp_path)
    (tmp_path / "designbridge").mkdir()
    (tmp_path / "lib").mkdir()
    return main(["level", "build", "zt", "--designbridge", str(tmp_path / "designbridge"), *extra]), seen


def test_the_cli_hands_its_limit_options_to_the_build(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    code, seen = _cli_build(monkeypatch, tmp_path, "--memory", "4G", "--cpus", "0", "--tool-memory", "0", "--tool-cpus", "0.5")
    assert code == 0
    assert seen == [level_engine.Limits(memory="4G", cpus="0", tool_memory="0", tool_cpus="0.5")]


def test_the_cli_builds_under_the_default_limits_when_given_none(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    code, seen = _cli_build(monkeypatch, tmp_path)
    assert code == 0 and seen == [level_engine.Limits()]


@pytest.mark.parametrize("option", ["--memory", "--cpus", "--tool-memory", "--tool-cpus"])
def test_the_cli_refuses_a_malformed_limit_without_building(monkeypatch: pytest.MonkeyPatch, tmp_path: Path, capsys: pytest.CaptureFixture[str], option: str) -> None:
    code, seen = _cli_build(monkeypatch, tmp_path, option, "lots")
    assert code == 1 and seen == []
    assert option in capsys.readouterr().err


def test_no_designbridge_source_path_is_mounted_under_plugins(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    _build(engine, fake, root)
    run = next(a for a in engine.calls if a[1:3] == ["run", "-d"])
    mounts = [run[i + 1] for i, flag in enumerate(run) if flag == "-v"]
    targets = [re.search(r":(/[a-z]+)(:ro)?$", m) for m in mounts]
    assert all(targets) and sorted(t.group(1) for t in targets if t) == ["/data", "/plugins"], mounts
    assert not any("designbridge" in a.lower() for a in run if not a.startswith("DESIGNBRIDGE_TOKEN=")), run
    assert run.count(f"{PLUGINS.as_posix()}:/plugins") == 1


def test_the_phar_is_built_from_the_source_trees_before_the_server_boots(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    _build(engine, fake, root)
    build = phar_run(engine)
    assert build[1:4] == ["run", "--rm", "--name"] and build[4] == "riftal_smoke_levelphar_zt"
    assert "-p" not in build and "-d" not in build
    assert "/src/designbridge:/src:ro" not in build and "/src:/src:ro" in build and f"{SOURCES.tools.as_posix()}:/tools:ro" in build
    assert f"{PLUGINS.as_posix()}:/out" in build
    assert engine.calls.index(build) < next(i for i, a in enumerate(engine.calls) if a[1:3] == ["run", "-d"])


def test_the_phar_is_removed_after_the_run(fake: FakeBridge, root: Path) -> None:
    _build(FakeEngine(), fake, root)
    assert not (PLUGINS / "DesignBridge.phar").exists()


def test_the_phar_is_removed_when_the_server_never_boots(fake: FakeBridge, root: Path) -> None:
    with pytest.raises(LevelError):
        _build(FakeEngine(boot_log="[Server thread/CRITICAL]: boom\n"), fake, root)
    assert not (PLUGINS / "DesignBridge.phar").exists()


def test_a_failed_phar_build_refuses_before_a_server_starts(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.phar_error = b"composer: no network"
    with pytest.raises(LevelError, match="composer: no network"):
        _build(engine, fake, root)
    assert not any(a[1:3] == ["run", "-d"] for a in engine.calls if a[0] != "git")


def test_a_build_that_exits_clean_without_a_phar_refuses(fake: FakeBridge, root: Path) -> None:
    engine = FakeEngine()
    engine.phar_written = False
    with pytest.raises(LevelError, match="does not exist"):
        _build(engine, fake, root)


def test_a_phar_already_in_the_plugins_folder_refuses_and_is_left_alone(fake: FakeBridge, root: Path) -> None:
    (PLUGINS / "DesignBridge.phar").write_bytes(b"theirs")
    try:
        engine = FakeEngine()
        with pytest.raises(LevelError, match="exists already"):
            _build(engine, fake, root)
        assert (PLUGINS / "DesignBridge.phar").read_bytes() == b"theirs"
        assert not any(a[1] == "run" for a in engine.calls if a[0] != "git")
    finally:
        (PLUGINS / "DesignBridge.phar").unlink()
