"""The throwaway server a zone level is built on (ADR 009 item 2, ADR 042 item 6), under ``wslc`` or ``docker``.

Only the bridge port is published, on loopback: nothing joins a build, and the server runs in offline mode.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import secrets
import subprocess
import tarfile
import tempfile
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from designer import checks as checks_mod
from designer import phar, stack
from designer.bridge import Bridge
from designer.config import PROJECT_ROOT
from designer.level import (
    LevelError, Saved, build_level, check_index, check_mine_gate, check_reset_states, load_recipe, mines_config_path,
    prepare_structures,
)
from designer.world_index import WorldIndex

# The output volume's root is the level folder, manifest included; the work volume holds the server's whole /data.
PREFIX = "riftal_smoke_level_"
WORK_PREFIX = "riftal_smoke_levelbuild_"
PHAR_PREFIX = "riftal_smoke_levelphar_"
MANIFEST = "level-manifest.json"
# 19140 is the designer stack's bridge, 19142 the dev stack's relay and 19143 the designer stack's, so a build runs beside all of them.
DEFAULT_BRIDGE_PORT = 19144
BOOT_TIMEOUT = 300
READY = ("[DesignBridge] enabled, bridge target", "Done (")
FAILED = re.compile(r"/(ERROR|CRITICAL|EMERGENCY|ALERT)\]|Exception")
DOCS = ("design_npcs.json", "design_texts.json")
VOLUME_ABSENT = re.compile(r"no such volume|volume\b.*\b(not found|does not exist)", re.IGNORECASE)
CONTAINER_ABSENT = re.compile(r"no such (object|container)", re.IGNORECASE)
IMAGE_ID = re.compile(r"sha256:([0-9a-f]{64})")

Runner = Callable[[list[str], "bytes | None", float], "subprocess.CompletedProcess[bytes]"]


def run_process(argv: list[str], stdin: bytes | None, timeout: float) -> subprocess.CompletedProcess[bytes]:
    try:
        return subprocess.run(argv, input=stdin, capture_output=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired as exc:
        raise LevelError(f"timed out after {timeout}s: {' '.join(argv[:3])}") from exc
    except FileNotFoundError as exc:
        raise LevelError(f"{argv[0]} not found; is it on PATH?") from exc


DOCKER_VERBS = {("volume", "remove"): ("volume", "rm"), ("list",): ("ps",), ("remove",): ("rm",)}


def docker_spelling(args: tuple[str, ...]) -> tuple[str, ...]:
    for verb, spelled in DOCKER_VERBS.items():
        if args[:len(verb)] == verb:
            return (*spelled, *args[len(verb):])
    return args


MEMORY = re.compile(r"0|[1-9]\d*[MG]")
CPUS = re.compile(r"\d+(\.\d+)?")
NO_CAP = re.compile(r"0+(\.0+)?")


def _cap(flag: str, value: str) -> list[str]:
    return [] if NO_CAP.fullmatch(value) else [flag, value]


@dataclass(frozen=True)
class Limits:
    """Memory and CPU caps on the build's containers.

    A value of ``0`` leaves its flag out of the engine's argv, so the container is uncapped on both
    runtimes without relying on how either reads a zero. A memory size is a whole number of ``M`` or
    ``G``, upper case only, the spelling ``wslc`` documents and ``docker`` also accepts.
    """

    memory: str = "2G"
    cpus: str = "2"
    tool_memory: str = stack.TOOL_MEMORY
    tool_cpus: str = stack.TOOL_CPUS

    def __post_init__(self) -> None:
        for flag, value in (("memory", self.memory), ("tool-memory", self.tool_memory)):
            if not MEMORY.fullmatch(value):
                raise LevelError(f"--{flag} must be a size such as 2G or 512M, got {value!r}")
        for flag, value in (("cpus", self.cpus), ("tool-cpus", self.tool_cpus)):
            if not CPUS.fullmatch(value):
                raise LevelError(f"--{flag} must be a number such as 2 or 0.5, got {value!r}")

    def server(self) -> list[str]:
        return [*_cap("--memory", self.memory), *_cap("--cpus", self.cpus)]

    def tool(self) -> list[str]:
        return [*_cap("--memory", self.tool_memory), *_cap("--cpus", self.tool_cpus)]


@dataclass(frozen=True)
class Sources:
    """``designbridge`` and its sibling ``lib`` are the working trees the run builds its phar from.

    ``plugins`` is a folder only this run mounts at ``/plugins``. The run builds ``DesignBridge.phar``
    into it and removes that file afterwards, so it must not hold one already. ``tools`` holds
    pharynx and composer at their pins (``phar.fetch_tools``).
    """

    designbridge: Path
    plugins: Path
    tools: Path
    bridge_port: int = DEFAULT_BRIDGE_PORT
    structures: Path | None = None

    @property
    def lib(self) -> Path:
        return self.designbridge.parent / "lib"


@dataclass(frozen=True)
class Engine:
    """Verbs are given in ``wslc``'s spelling and translated for ``docker``, as ``devtools/rig.js`` does.

    ``wslc`` spells ``list``, ``remove`` and ``volume remove`` what ``docker`` spells ``ps``, ``rm``
    and ``volume rm``. No wslc transcript has yet shown its ``volume inspect``, which is sent unchanged.
    """

    runtime: str
    runner: Runner = run_process

    def __call__(self, *args: str, stdin: bytes | None = None, timeout: float = stack.DEFAULT_TIMEOUT, check: bool = True) -> subprocess.CompletedProcess[bytes]:
        argv = ["docker", *docker_spelling(args)] if self.runtime == "docker" else ["wslc", *args]
        done = self.runner(argv, stdin, timeout)
        if check and done.returncode != 0:
            # Only the verb, since a run's arguments carry the bridge token.
            raise LevelError(f"{' '.join(argv[:3])} failed: {done.stderr.decode(errors='replace').strip()}")
        return done

    def text(self, *args: str) -> str:
        done = self(*args)
        return (done.stdout + done.stderr).decode(errors="replace")

    def inspect(self, ref: str) -> dict[str, Any]:
        doc = json.loads(self.text("inspect", ref))
        return doc[0] if isinstance(doc, list) else doc

    def inspect_listed(self, ref: str) -> dict[str, Any] | None:
        """``inspect`` of a container a listing named; ``None`` when the engine says it is gone since.

        Another job's ``--rm`` helper can exit between the listing and the inspect. Any other
        failure leaves the container's mounts unknown and refuses.
        """
        done = self("inspect", ref, check=False)
        says = (done.stdout + done.stderr).decode(errors="replace").strip()
        if done.returncode == 0:
            doc = json.loads(says)
            return doc[0] if isinstance(doc, list) else doc
        if CONTAINER_ABSENT.search(says):
            return None
        raise LevelError(f"cannot tell whether container {ref} mounts a volume: {says}")

    def field(self, ref: str, key: str) -> Any:
        info = self.inspect(ref)
        if key not in info:
            raise stack.StackError(f"{self.runtime} inspect {ref} has no {key!r} key, which the build reads")
        return info[key]


def check_unmounted(engine: Engine, volume: str) -> bool:
    """Whether ``volume`` exists, refusing with every container that mounts it.

    A failed ``volume inspect`` means the volume is absent only when the engine says so; any other
    failure, a hung or missing engine for one, leaves the volume's state unknown and refuses.
    """
    probe = engine("volume", "inspect", volume, check=False)
    if probe.returncode != 0 and not VOLUME_ABSENT.search((probe.stdout + probe.stderr).decode(errors="replace")):
        raise LevelError(f"cannot tell whether volume {volume} exists: {(probe.stderr or probe.stdout).decode(errors='replace').strip()}")
    if probe.returncode == 0:
        users = []
        for ref in engine.text("list", "-a", "-q").split():
            if (info := engine.inspect_listed(ref)) is None:
                continue
            if any(volume in (m.get("Name"), m.get("Source")) for m in info.get("Mounts") or []):
                users.append(str(info.get("Name") or ref).lstrip("/"))
        if users:
            raise LevelError(f"volume {volume} is mounted by {', '.join(users)}; stop and remove them, then rebuild")
    return probe.returncode == 0


def fresh_volume(engine: Engine, volume: str) -> None:
    """Create ``volume`` empty, refusing with every container that mounts it before anything is removed."""
    if check_unmounted(engine, volume):
        engine("volume", "remove", volume)
    engine("volume", "create", volume)


def run_args(zone: str, generator: str, seed: int, token: str, sources: Sources, limits: Limits = Limits()) -> list[str]:
    name = WORK_PREFIX + zone
    flags = f"--level-name={zone} --level-type={generator} --level-seed={seed} --xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0"
    return [
        "run", "-d", "-i", *limits.server(), "--name", name, "-p", f"127.0.0.1:{sources.bridge_port}:19140/tcp",
        "-v", f"{name}:/data", "-v", f"{sources.plugins.as_posix()}:/plugins",
        *([] if sources.structures is None else ["-v", f"{sources.structures.as_posix()}:/structures:ro"]),
        "-e", f"DESIGNBRIDGE_TOKEN={token}", "-e", f"POCKETMINE_ARGS={flags}", stack.IMAGE,
    ]


def _clean(name: str, log: str) -> str:
    if bad := next((line.strip() for line in log.splitlines() if FAILED.search(line)), None):
        raise LevelError(f"{name} logged: {bad}")
    return log


def _until(done: Callable[[], Any], timeout: float, what: str) -> Any:
    deadline = time.monotonic() + timeout
    while not (result := done()):
        if time.monotonic() >= deadline:
            raise LevelError(f"{what} within {timeout}s")
        time.sleep(0.5)
    return result


def stop(engine: Engine, name: str) -> str:
    """``stop`` on stdin, the shutdown line, then removal once the engine reports an exit; answers the log.

    An error line does not cut the wait short, since the shutdown line is the save.
    """
    engine("attach", name, stdin=b"stop\n", check=False, timeout=stack.STOP_TIMEOUT)

    def saved() -> str:
        log = engine.text("logs", name)
        return log if stack.SHUTDOWN_MARKER in log else ""

    def exited() -> bool:
        state = (info := engine.inspect(name)).get("State", info)
        return str(state.get("Status") if isinstance(state, dict) else state).lower() == "exited"

    log = _until(saved, stack.STOP_TIMEOUT, f"{name} logged no shutdown line")
    _until(exited, stack.STOP_TIMEOUT, f"{name} logged its shutdown line and is left in place, since it has not exited")
    engine("remove", name)
    return log


def config_digest(engine: Engine, reported: str) -> str:
    """``sha256:<hex>`` of the config blob of the image a container reports as ``reported`` (ADR 009 item 11).

    ``wslc`` reports that digest itself and Docker's containerd store reports the digest of the
    manifest or index that wraps it, so the id is never compared as reported: the image is saved,
    its config blob is hashed, and ``reported`` must be that hash or the hash of a manifest or
    index blob in the same save. Any other id is a form this cannot tell, and refuses.
    """
    named = IMAGE_ID.fullmatch(reported)
    if not named:
        raise LevelError(f"the build container reports its image as {reported!r}, not a sha256 id, so the config digest cannot be derived")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "image.tar"
        engine("image", "save", "-o", str(path), reported, timeout=BOOT_TIMEOUT)
        try:
            return _config_digest_in(path, named.group(1))
        except (tarfile.TarError, ValueError, LookupError, TypeError, AttributeError) as exc:
            raise LevelError(f"the saved image {reported} is not a layout the config digest can be read from: {exc}") from exc


def _config_digest_in(path: Path, reported: str) -> str:
    with tarfile.open(path) as tar:
        members = {m.name.removeprefix("./"): m for m in tar if m.isfile()}

        def read(name: str) -> bytes | None:
            member = members.get(name)
            reader = tar.extractfile(member) if member else None
            return reader.read() if reader else None

        listed = json.loads(read("manifest.json") or b"null")
        if not isinstance(listed, list) or len(listed) != 1:
            raise LevelError("the saved image's manifest.json does not list exactly one image")
        config = read(listed[0]["Config"])
        if config is None:
            raise LevelError(f"the saved image has no config blob at {listed[0]['Config']!r}")
        digest = hashlib.sha256(config).hexdigest()
        if reported == digest:
            return f"sha256:{digest}"
        blob = read(f"blobs/sha256/{reported}")
        if blob is None or hashlib.sha256(blob).hexdigest() != reported:
            raise LevelError(f"sha256:{reported} is neither the config digest sha256:{digest} nor a manifest or index in the saved image, so its form cannot be told")
        doc = json.loads(blob)
        if doc.get("config", {}).get("digest") == f"sha256:{digest}":
            return f"sha256:{digest}"
        for entry in doc.get("manifests") or []:
            child = str(entry.get("digest", "")).removeprefix("sha256:")
            body = read(f"blobs/sha256/{child}")
            if body is not None and hashlib.sha256(body).hexdigest() == child and json.loads(body).get("config", {}).get("digest") == f"sha256:{digest}":
                return f"sha256:{digest}"
        raise LevelError(f"sha256:{reported} is a blob of the saved image but not its manifest, nor an index leading to the manifest of sha256:{digest}, so its form cannot be told")


def read_tree(data: bytes) -> tuple[str, int, dict[str, Any]]:
    """The tree hash, the uncompressed size and the marker and text files of a tar of the level folder.

    The tree hash is sha256 over ``sha256sum``'s output for every regular file but the manifest,
    as ``./``-less paths sorted bytewise, so a shell can recompute it from the folder alone.
    """
    files, docs = {}, {}
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        for member in tar:
            path = member.name.removeprefix("./")
            if member.isfile() and path != MANIFEST and (reader := tar.extractfile(member)):
                files[path] = body = reader.read()
                if path in DOCS:
                    docs[path] = json.loads(body)
    lines = "".join(f"{hashlib.sha256(files[p]).hexdigest()}  {p}\n" for p in sorted(files, key=str.encode))
    return hashlib.sha256(lines.encode()).hexdigest(), sum(map(len, files.values())), docs


def commit(runner: Runner, path: Path) -> str:
    """``HEAD`` of ``path``'s repository, ``-dirty`` when anything under ``path`` differs but a lock, which a build writes itself."""
    head = runner(["git", "-C", str(path), "rev-parse", "HEAD"], None, stack.DEFAULT_TIMEOUT)
    status = runner(["git", "-C", str(path), "status", "--porcelain", "--", ".", ":(exclude)levels/*.lock.json"], None, stack.DEFAULT_TIMEOUT)
    if head.returncode != 0 or status.returncode != 0:
        raise LevelError(f"cannot read the commit of {path}: {(head.stderr + status.stderr).decode(errors='replace').strip()}")
    return head.stdout.decode().strip() + ("-dirty" if status.stdout.strip() else "")


def designbridge_commit(runner: Runner, path: Path, lib: Path) -> str:
    """The commit ``DESIGNER_DESIGNBRIDGE_COMMIT`` names for a source tree with no git history, else ``commit``.

    The phar shades ``lib`` in, so a difference under ``lib`` marks the commit ``-dirty`` as one under ``path`` does.
    """
    named = os.environ.get("DESIGNER_DESIGNBRIDGE_COMMIT")
    if named is None:
        found = commit(runner, path)
        return found if found.endswith("-dirty") or not commit(runner, lib).endswith("-dirty") else f"{found}-dirty"
    if not re.fullmatch(r"[0-9a-f]{40}", named):
        raise LevelError(f"DESIGNER_DESIGNBRIDGE_COMMIT is {named!r}, not a full 40-character sha")
    return named


@contextmanager
def built_phar(engine: Engine, zone: str, sources: Sources, limits: Limits) -> Iterator[Path]:
    """``DesignBridge.phar`` built from ``sources`` into ``sources.plugins``, removed when the run is over."""
    path = sources.plugins / phar.PHAR
    if path.exists():
        raise LevelError(f"{path} exists already; a build loads only the phar it builds itself")
    try:
        engine(*phar.run_args(engine.runtime, stack.IMAGE, PHAR_PREFIX + zone, sources.designbridge.parent, sources.tools, sources.plugins, limits.server()), timeout=phar.TIMEOUT)
        if not path.is_file():
            raise LevelError(f"the phar build exited cleanly but {path} does not exist")
        yield path
    finally:
        path.unlink(missing_ok=True)


def publish_level(engine: Engine, zone: str, work: str, output: str, tree: str, limits: Limits = Limits()) -> None:
    """Copy the level folder from ``work`` to the root of a fresh ``output`` and fail unless its tree hash is ``tree``.

    ``output`` mounts at ``/data`` because the image declares that path owned by uid 1000, and a
    mountpoint the image lacks is created root-owned. The copy runs as that uid, so every file is
    its own and readable by it.
    """
    fresh_volume(engine, output)
    engine("run", "--rm", *limits.tool(), "-v", f"{work}:/work:ro", "-v", f"{output}:/data", stack.IMAGE, "cp", "-R", f"/work/worlds/{zone}/.", "/data/", timeout=BOOT_TIMEOUT)
    tar = engine("run", "--rm", *limits.tool(), "-v", f"{output}:/data:ro", stack.IMAGE, "tar", "-C", "/data", "-cf", "-", ".", timeout=BOOT_TIMEOUT)
    if (found := read_tree(tar.stdout)[0]) != tree:
        raise LevelError(f"the tree hash of {output} is {found}, not the manifest's {tree}; a file other than the level is at its root")


def build(
    zone: str, runtime: str, sources: Sources, *, root: Path = PROJECT_ROOT, runner: Runner = run_process,
    connect: Callable[[int, str], Bridge] | None = None, index: WorldIndex | None = None, checks_path: Path | None = None,
    mines_config: Path | None = None, limits: Limits = Limits(),
) -> Path:
    """Build ``zone`` on a fresh work volume, publish it to the output volume and return the lock.

    Recipe, name, index and mine gate are refused before any engine call, and a mounted output
    volume before anything is built. The server loads the phar this run builds from ``sources``
    and nothing else under ``/plugins``.
    """
    recipe = load_recipe(zone, root)
    index = WorldIndex.load() if index is None else index
    check_index(recipe, index)
    specs = checks_mod.load_checks(checks_path)
    check_mine_gate(recipe, specs, mines_config_path() if mines_config is None else mines_config, root)
    check_reset_states(recipe, root)
    converted = None
    if any(step.build == "structure" for step in recipe.steps):
        if sources.structures is None:
            raise LevelError(f"{zone!r} has a structure step; pass the directory to convert into as Sources.structures")
        converted = prepare_structures(recipe, root, sources.structures)
    else:
        sources = replace(sources, structures=None)
    engine, name, token = Engine(runtime, runner), WORK_PREFIX + zone, secrets.token_urlsafe(24)
    check_unmounted(engine, PREFIX + zone)
    fresh_volume(engine, name)
    with built_phar(engine, zone, sources, limits):
        engine(*run_args(zone, recipe.generator, recipe.seed, token, sources, limits))
        state: dict[str, Any] = {"stopped": False}

        def after_stop() -> Saved:
            reported = str(engine.field(name, "Image"))
            state["stopped"] = True
            _clean(name, stop(engine, name))
            image = config_digest(engine, reported)
            tar = engine("run", "--rm", *limits.tool(), "-v", f"{name}:/data:ro", stack.IMAGE, "tar", "-C", f"/data/worlds/{zone}", "-cf", "-", ".", timeout=BOOT_TIMEOUT)
            state["tree"], size, docs = read_tree(tar.stdout)
            return Saved(image, designbridge_commit(runner, sources.designbridge, sources.lib), commit(runner, root), size, *(docs.get(d) for d in DOCS))

        try:
            _until(lambda: all(map(_clean(name, engine.text("logs", name)).__contains__, READY)), BOOT_TIMEOUT, f"{name} logged no {READY}")
            with (connect or (lambda port, key: Bridge("127.0.0.1", port, key)))(sources.bridge_port, token) as bridge:
                lock_path = build_level(
                    bridge, zone, after_stop, root=root, index=index, checks_path=checks_path, mines_config=mines_config, converted=converted,
                )
        finally:
            if not state["stopped"]:
                stop(engine, name)
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    manifest = json.dumps({"content_sha256": lock["content_sha256"], "tree_sha256": state["tree"]}, indent=2, sort_keys=True) + "\n"
    # tee rather than a shell redirect, so no argument is ever parsed by a shell.
    engine("run", "--rm", "-i", *limits.tool(), "-v", f"{name}:/data", stack.IMAGE, "tee", f"/data/worlds/{zone}/{MANIFEST}", stdin=manifest.encode())
    publish_level(engine, zone, name, PREFIX + zone, state["tree"], limits)
    return lock_path
