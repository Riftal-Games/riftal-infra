"""Read, index and mutating tools over stdio, each answering ``{"ok": ...}`` and never raising.

The bridge and the index are created on first use, so the server starts while the
design instance is down and ``server_status`` can say so. Bridge calls run on a
worker thread through ``_run``; a failed tool answers ``{"ok": False, "error", "code"}``.
A ``mutating`` tool is refused under ``DESIGNER_READ_ONLY=1`` and unless the bridge
is a designer instance; one that writes blocks snapshots its bounds and pushes the
undo entry before the first request goes out.
"""

from __future__ import annotations

import functools
import json
import logging
import os
import threading
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import anyio
import numpy as np
from mcp.server.fastmcp import Context, FastMCP

from designer import checks as checks_mod
from designer import config
from designer import persist
from designer import snapshot as snapshots
from designer import terrain as terrain_mod
from designer.blocks import base_name
from designer.bridge import Bridge, BridgeError
from designer.builders import BUILDERS
from designer.builders.base import Palette, opt
from designer.builders.mine_spec import MineSpec
from designer.edits import ApplyResult, EditList, Fill, Replace, SetBlock
from designer.palettes import load_palettes
from designer.region import (
    WORLD_MAX_Y, WORLD_MIN_Y, Bounds, Bounds2D, Heightmap, Region, fetch_heightmap, fetch_region, heightmap_from_region,
)
from designer.render import Marker, ascii_heightmap, isometric_png, markers_from_index, summary, timelapse_png, topdown_png
from designer.snapshot import UndoStack
from designer.verify import mine_valid
from designer.world_index import Location, NamedRegion, WorldIndex, resolve_at

MAX_AREA, MAX_RADIUS, MAX_LOG_LINES, MAX_BLOCKS_PER_CALL, MAX_CHECK_ROWS = 256, 8, 200, 4096, 60
# One glyph per ``BlockClass`` value: air, solid, liquid, passable, danger.
CLASS_GLYPHS = np.array(list(".#~,!"))
NOT_DESIGNER = "the bridge is not a designer instance: server_info.designer is false"
READ_ONLY = "DESIGNER_READ_ONLY=1 is set: mutating tools are disabled for this session"
SESSION = datetime.now(UTC).strftime("mcp-%Y%m%dT%H%M%SZ")

mcp = FastMCP("riftal-designer")
log = logging.getLogger("designer.mcp")
_bridge: Bridge | None = None
_index: WorldIndex | None = None
_lock = threading.Lock()

def bridge() -> Bridge:
    global _bridge
    with _lock:
        if _bridge is None:
            settings = config.load_settings()
            _bridge = Bridge(settings.host, settings.port, settings.token)
        return _bridge

def index() -> WorldIndex:
    global _index
    with _lock:
        if _index is None:
            _index = WorldIndex.load()
        return _index

def reset() -> None:
    global _bridge, _index
    with _lock:
        if _bridge is not None:
            _bridge.close()
        _bridge = _index = None

async def _run(fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
    return await anyio.to_thread.run_sync(functools.partial(fn, *args, **kwargs))

def _error(exc: BaseException) -> dict[str, Any]:
    message = exc.args[0] if isinstance(exc, KeyError) and exc.args else str(exc)
    return {"ok": False, "error": str(message), "code": getattr(exc, "code", None)}

def _ensure_designer() -> dict[str, Any] | None:
    """``None`` when the bridge reports ``designer: true``, else the refusal every mutating tool answers with."""
    if bridge().is_designer():
        return None
    return {"ok": False, "error": NOT_DESIGNER, "code": "not_designer"}

def tool(fn: Callable[..., Any]) -> Callable[..., Any]:
    @functools.wraps(fn)
    async def wrapper(*args: Any, **kwargs: Any) -> dict[str, Any]:
        try:
            return {"ok": True, **await fn(*args, **kwargs)}
        except Exception as exc:
            return _error(exc)

    return mcp.tool()(wrapper)

def _area(at: str, size: int, world: str | None) -> tuple[Heightmap, list[Marker]]:
    size = min(int(size), MAX_AREA)
    world, (x, _, z) = resolve_at(index(), at, world)
    bounds = Bounds2D.from_center((x, z), (size, size))
    return fetch_heightmap(bridge(), world, bounds, need_top=True), markers_from_index(index(), world, bounds)

def _summary(hm: Heightmap) -> dict[str, Any]:
    return {**summary(hm), "size": "x".join(map(str, hm.bounds.size))}

def _status() -> dict[str, Any]:
    b = bridge()
    try:
        rtt = b.ping()
    except BridgeError as exc:
        return {"connected": False, "designer": False, "error": str(exc)}
    info = b.server_info(refresh=True)
    return {"connected": True, "rtt_ms": round(rtt * 1000, 1), "server_info": info, "designer": info.get("designer") is True, "worlds": b.call("list_worlds")}

def _full_pos(at: str, world: str | None) -> tuple[str, tuple[int, int, int]]:
    """``resolve_at``, filled to a concrete ``y`` from the heightmap when ``at`` names only a column."""
    world, (x, y, z) = resolve_at(index(), at, world)
    if y is None:
        y = fetch_heightmap(bridge(), world, Bounds2D((x, z), (x, z))).height(x, z)
        if y is None:
            raise ValueError(f"column {x},{z} in {world} is empty; give x,y,z")
    return world, (x, y, z)

def _inspect(at: str, radius: int, world: str | None) -> dict[str, Any]:
    radius = max(0, min(int(radius), MAX_RADIUS))
    world, (x, y, z) = _full_pos(at, world)
    if not WORLD_MIN_Y <= y <= WORLD_MAX_Y:
        raise ValueError(f"y {y} is outside the build range {WORLD_MIN_Y}..{WORLD_MAX_Y}")
    box = Bounds.from_center((x, y, z), (2 * radius + 1,) * 3)
    (x0, _, z0), (x1, _, z1) = box.min, box.max
    region = fetch_region(bridge(), world, box.intersect(Bounds((x0, WORLD_MIN_Y, z0), (x1, WORLD_MAX_Y, z1))))
    glyphs = CLASS_GLYPHS[region.classes()]
    slices = [{"y": region.bounds.min[1] + iy, "rows": ["".join(row) for row in layer]} for iy, layer in enumerate(glyphs)]
    return {"world": world, "center": [x, y, z], "bounds": region.bounds.to_json(), "counts": region.counts(), "slices": slices}

def _save(entry: Location | NamedRegion | None = None) -> dict[str, Any]:
    index().save()
    return {"entry": None if entry is None else entry.to_json()}

@tool
async def server_status() -> dict[str, Any]:
    """Whether the bridge answers, its round trip, ``server_info``, the designer flag and the worlds on disk.

    RETURNS: connected, rtt_ms, server_info, designer, worlds; or connected false, designer false and error.
    """
    return await _run(_status)

METRICS_KEYS = ("tps", "tps_avg", "tick_usage", "tick_usage_avg", "memory_bytes")

@tool
async def metrics() -> dict[str, Any]:
    """``server_info``'s TPS, tick usage and memory, refreshed so a caller can sample it before and after a heavy operation.

    RETURNS: tps, tps_avg, tick_usage, tick_usage_avg, memory_bytes.
    """
    info = await _run(bridge().server_info, refresh=True)
    return {key: info.get(key) for key in METRICS_KEYS}

@tool
async def index_list(kind: str | None = None, tag: str | None = None) -> dict[str, Any]:
    """Entries of ``world_index.json``: ``kind`` is worlds, locations or regions; ``tag`` filters locations and regions.

    RETURNS: default_world, then a list per kind asked for: worlds, locations, regions; a tag drops worlds.
    """
    idx = index()
    return {"default_world": idx.default_world, **idx.select(kind, tag)}

@tool
async def index_resolve(name: str) -> dict[str, Any]:
    """The location or region called ``name`` and the position it stands for; a region resolves to its centre.

    RETURNS: kind, entry, pos.
    """
    entry = index().resolve(name)
    return {"kind": type(entry).__name__.lower().removeprefix("named"), "entry": entry.to_json(), "pos": list(index().resolve_pos(name))}

@tool
async def heightmap_ascii(at: str, size: int = 64, world: str | None = None) -> dict[str, Any]:
    """An ASCII heightmap of a ``size`` square (at most 256) around ``at``: a name, ``x,z`` or ``x,y,z``.

    RETURNS: text, summary.
    """
    hm, markers = await _run(_area, at, size, world)
    return {"text": ascii_heightmap(hm, markers), "summary": _summary(hm)}

RENDERS = {"topdown": topdown_png, "isometric": isometric_png}

@tool
async def render(at: str, kind: str = "topdown", size: int = 64, world: str | None = None) -> dict[str, Any]:
    """Write a PNG under ``reports/`` and return its path with a summary; ``kind`` is ``topdown`` or ``isometric``.

    RETURNS: path, summary.
    """
    if kind not in RENDERS:
        raise ValueError(f"unknown render kind {kind!r}; expected one of {sorted(RENDERS)}")
    hm, markers = await _run(_area, at, size, world)
    path = await _run(RENDERS[kind], hm, load_palettes()["colors"], markers)
    return {"path": str(path), "summary": _summary(hm)}

def _timelapse(region: str, out: str | None) -> dict[str, Any]:
    entry = index().resolve(region)
    if not isinstance(entry, NamedRegion):
        raise ValueError(f"{region!r} is a location; timelapse needs a region name")
    folder = config.SNAPSHOTS_DIR / entry.world
    frames, skipped = [], []
    for path in sorted(folder.glob("*.npz")) if folder.is_dir() else []:
        try:
            snap = snapshots.load(path)
        except snapshots.UNREADABLE as exc:
            skipped.append({"path": str(path), "error": str(exc), "code": snapshots.SnapshotLoadError.code})
            continue
        if snap.bounds == entry.bounds:
            frames.append((snap.timestamp, heightmap_from_region(snap.region)))
    if not frames:
        unread = f"; {len(skipped)} unreadable snapshot file(s) in {folder} skipped" if skipped else ""
        raise ValueError(f"no snapshot of {region!r} taken at its exact bounds{unread}; call snapshot(target={region!r}, ...) first")
    path = timelapse_png(frames, load_palettes()["colors"], out=out)
    return {"region": region, "world": entry.world, "frames": len(frames), "path": str(path), "skipped": skipped}

@tool
async def timelapse(region: str, out: str | None = None) -> dict[str, Any]:
    """A top-down PNG strip, one frame per snapshot on disk whose bounds exactly match ``region``, oldest first.

    A frame is either an explicit ``snapshot`` call naming ``region`` or the automatic
    before-mutation snapshot a mutating tool takes when its own ``target`` was ``region``;
    a snapshot over any other box, such as a builder's own extras, is not one of its frames.
    A file in the world's folder that cannot be read is left out and listed in ``skipped``
    with code ``snapshot_unreadable``, so one damaged file costs one frame, not the strip.

    RETURNS: region, world, frames, path, skipped as [{path, error, code}].
    """
    return await _run(_timelapse, region, out)

@tool
async def inspect(at: str, radius: int = 3, world: str | None = None) -> dict[str, Any]:
    """Block counts and one ASCII slice per y around ``at``, ``radius`` at most 8; glyphs ``. # ~ , !`` by class.

    The box stops at the build range, y -64..319, so ``bounds`` is shorter than ``2*radius+1`` near either end;
    an ``at`` outside that range is refused.

    RETURNS: world, center, bounds, counts, slices as [{y, rows}] from the lowest y up.
    """
    return await _run(_inspect, at, radius, world)

@tool
async def define_region(
    name: str, min: list[int], max: list[int], world: str, tags: list[str] | None = None, meta: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Add a named region to the index and save it; the name must be new and match ``[a-z0-9_]+``.

    RETURNS: entry, the region as saved.
    """
    entry = index().add_region(NamedRegion(name, world, tuple(min), tuple(max), list(tags or []), dict(meta or {})))
    return await _run(_save, entry)

@tool
async def define_location(
    name: str, pos: list[int], world: str, yaw: float = 0, pitch: float = 0, tags: list[str] | None = None,
) -> dict[str, Any]:
    """Add a named location to the index and save it; ``pos`` is the feet block.

    RETURNS: entry, the location as saved.
    """
    entry = index().add_location(Location(name, world, tuple(pos), yaw, pitch, list(tags or [])))
    return await _run(_save, entry)

@tool
async def index_remove(name: str) -> dict[str, Any]:
    """Remove a location or region from the index and save it.

    RETURNS: entry, the one removed.
    """
    return await _run(_save, index().remove(name))

@tool
async def list_entities(world: str) -> dict[str, Any]:
    """Entities in ``world`` as the bridge reports them, players excluded.

    RETURNS: world, count, entities.
    """
    entities = await _run(bridge().call, "list_entities", world=world)
    return {"world": world, "count": len(entities), "entities": entities}

@tool
async def tail_log(lines: int = 50) -> dict[str, Any]:
    """The last ``lines`` (at most 200) of the server log, colour codes stripped.

    RETURNS: lines, as the bridge answers.
    """
    return await _run(bridge().call, "tail_log", n=max(1, min(int(lines), MAX_LOG_LINES)))

def _check(kind: str, args: dict[str, Any]) -> dict[str, Any]:
    """One check run outside ``checks.yaml``, fetching only the bounds that kind needs."""
    spec = checks_mod.CheckSpec(kind, kind, args)
    ctx = checks_mod.RunContext.fetch(bridge(), checks_mod.plan_fetches([spec], index()))
    found = checks_mod.run_one(ctx, index(), spec)
    return {"passed": found.ok, "detail": found.detail, "coords": [list(c) for c in found.coords], "seconds": round(found.seconds, 3)}

@tool
async def check_path(start: str, end: str, max_seconds: int = 10) -> dict[str, Any]:
    """Whether a walkable path from ``start`` to ``end`` exists and its travel time is under ``max_seconds``.

    ``start`` and ``end`` are ``from``/``to`` in ``checks.yaml``, renamed here since ``from`` is a Python keyword.

    RETURNS: passed, detail, coords, seconds.
    """
    margin, speed = checks_mod.DEFAULTS["corridor_margin"], checks_mod.DEFAULTS["walk_speed"]
    return await _run(_check, "travel_time", {"from": start, "to": end, "margin": margin, "speed": speed, "max_seconds": max_seconds})

@tool
async def check_warp_safe(at: str) -> dict[str, Any]:
    """Whether a warp landing at ``at`` is clear, grounded, free of liquid or danger, with no deep hole underfoot.

    RETURNS: passed, detail, coords, seconds.
    """
    return await _run(_check, "warp_safe", {"at": at})

@tool
async def check_entity_clear(at: str) -> dict[str, Any]:
    """Whether the 1x2 hitbox at ``at`` is free.

    RETURNS: passed, detail, coords, seconds.
    """
    return await _run(_check, "entity_clear", {"at": at})

@tool
async def check_mine(region: str, spec: str) -> dict[str, Any]:
    """Whether the named ``region`` matches the mine ``spec`` (a path under ``specs/``): enclosure, entrances, ore mix, floor, and an interior of only air and ``ores``.

    RETURNS: passed, detail, coords, seconds.
    """
    return await _run(_check, "mine_valid", {"region": region, "spec": spec})

def _run_checks(only: list[str] | None) -> dict[str, Any]:
    report = checks_mod.run_checks(bridge(), index(), checks_mod.load_checks(), only=only)
    path, failed = checks_mod.write_report(report), report.failed
    table = [{"id": r.id, "check": r.check, "ok": r.ok, "seconds": round(r.seconds, 2), "detail": r.detail} for r in report.results[:MAX_CHECK_ROWS]]
    return {"report": str(path), "passed": len(report.results) - len(failed), "failed": len(failed), "total": len(report.results), "table": table}

@tool
async def run_checks(only: list[str] | None = None) -> dict[str, Any]:
    """Run every check in ``checks.yaml``, or only the ids in ``only``, and write the markdown report.

    RETURNS: report, passed, failed, total, table (at most sixty rows) of id, check, ok, seconds, detail.
    """
    return await _run(_run_checks, only)

def _read_only() -> dict[str, Any] | None:
    if os.environ.get("DESIGNER_READ_ONLY") == "1":
        return {"ok": False, "error": READ_ONLY, "code": "read_only"}
    return None

def mutating(fn: Callable[..., dict[str, Any]]) -> Callable[..., Any]:
    """A sync tool that runs on the worker thread once the read-only switch and the designer gate both pass."""
    @functools.wraps(fn)
    async def wrapper(*args: Any, **kwargs: Any) -> dict[str, Any]:
        refused = _read_only() or await _run(_ensure_designer)
        return refused if refused is not None else await _run(fn, *args, **kwargs)

    return tool(wrapper)

def _confirm_required(action: str) -> dict[str, Any]:
    return {"ok": False, "error": f"{action} needs confirm=True", "code": "confirm_required"}

@mutating
def spawn_npc(name: str, at: str, kind: str = "human", yaw: float | None = None, meta: dict[str, Any] | None = None) -> dict[str, Any]:
    """Spawn an NPC called ``name`` at ``at`` (a name, ``x,z`` or ``x,y,z``); ``kind`` defaults to ``human``.

    Registers no location: a caller that wants ``at`` to persist calls ``define_location`` itself.

    RETURNS: world, pos, npc_id, entity_id.
    """
    world, pos = _full_pos(at, None)
    result = bridge().call("spawn_npc", world=world, pos=list(pos), yaw=0.0 if yaw is None else yaw, kind=kind, name=name, meta=meta or {})
    return {"world": world, "pos": list(pos), **result}

@mutating
def move_entity(id: str, at: str, world: str | None = None) -> dict[str, Any]:
    """Move entity or NPC ``id`` to ``at`` (a name, ``x,z`` or ``x,y,z``) inside the world it is in.

    ``world`` is the entity's current world; any other is refused with BAD_ARGS. Bare coordinates
    with no ``world`` leave the choice to the bridge, and a column with no ``y`` is then measured
    in the default world.

    RETURNS: id, pos, and world when one was given or ``at`` names a location.
    """
    resolved, pos = _full_pos(at, world)
    named = world is not None or "," not in at
    args: dict[str, Any] = {"entity_id": id, "pos": list(pos)}
    if named:
        args["world"] = resolved
    bridge().call("move_entity", **args)
    return {"id": id, "pos": list(pos), **({"world": resolved} if named else {})}

@mutating
def remove_entity(id: str) -> dict[str, Any]:
    """Remove entity or NPC ``id``.

    RETURNS: id.
    """
    bridge().call("remove_entity", entity_id=id)
    return {"id": id}

@mutating
def set_spawn(world: str, at: str) -> dict[str, Any]:
    """Set ``world``'s spawn to ``at`` (a name, ``x,z`` or ``x,y,z``).

    RETURNS: world, pos.
    """
    world, pos = _full_pos(at, world)
    bridge().call("set_spawn", world=world, pos=list(pos))
    return {"world": world, "pos": list(pos)}

@mutating
def set_text(at: str, text: str, id: str | None = None) -> dict[str, Any]:
    """Place floating text ``text`` at ``at`` (a name, ``x,z`` or ``x,y,z``); passing a prior ``id`` updates it in place.

    RETURNS: world, pos, text, id.
    """
    world, pos = _full_pos(at, None)
    result = bridge().call("set_text", world=world, pos=list(pos), text=text, id=id)
    return {"world": world, "pos": list(pos), "text": text, **result}

@mutating
def remove_text(id: str) -> dict[str, Any]:
    """Remove the floating text ``id``.

    RETURNS: id.
    """
    bridge().call("remove_text", id=id)
    return {"id": id}

@mutating
def save_world(world: str) -> dict[str, Any]:
    """Flush ``world`` to disk along with its NPC and text registries.

    RETURNS: world.
    """
    bridge().call("save_world", name=world)
    return {"world": world}

@mutating
def load_world(name: str, confirm: bool = False) -> dict[str, Any]:
    """Load world ``name`` from the worlds folder, discarding any unsaved change already loaded under that name.

    Refused unless ``confirm=True``: a load nobody meant is state silently gone.

    RETURNS: world, spawn, seed, generator.
    """
    if not confirm:
        return _confirm_required("load_world")
    result = bridge().call("load_world", name=name)
    return {"world": name, **result}

@mutating
def create_world(name: str, generator: str, seed: int, confirm: bool = False) -> dict[str, Any]:
    """Create world ``name`` with ``generator`` (``flat``, ``normal`` or ``hell``) and ``seed``; spawn chunks generate in the background.

    Refused unless ``confirm=True``: a name typo would otherwise leave a stray world on disk.

    RETURNS: world, generator, seed.
    """
    if not confirm:
        return _confirm_required("create_world")
    bridge().call("create_world", name=name, generator=generator, seed=seed)
    return {"world": name, "generator": generator, "seed": seed}

@mutating
def pregen(world: str, min: list[int], max: list[int], confirm: bool = False, ctx: Context | None = None) -> dict[str, Any]:
    """Generate every chunk in the ``x,z`` box ``min``..``max`` of ``world`` ahead of a build that needs it loaded.

    A wide box can run for minutes and cost real disk, so it is refused unless ``confirm=True``.

    RETURNS: world, bounds, job, result.
    """
    if not confirm:
        return _confirm_required("pregen")
    bounds = Bounds2D(tuple(min), tuple(max))
    status = bridge().call_job("pregen", world=world, bounds=bounds.to_json(), on_progress=_progress(ctx))
    return {"world": world, "bounds": bounds.to_json(), "job": status["job"], "result": status.get("result")}

@mutating
def run_command(command: str, confirm: bool = False) -> dict[str, Any]:
    """Run ``command`` as the console; the plugin's own denylist still applies underneath.

    Refused unless ``confirm=True``: a command is the one tool here scoped to nothing but itself.

    RETURNS: command, success, output.
    """
    if not confirm:
        return _confirm_required("run_command")
    result = bridge().call("run_command", cmd=command)
    return {"command": command, **result}

def _target(target: str | dict[str, Any], world: str | None) -> tuple[str, Bounds]:
    """A region name from the index or a ``{"min", "max"}`` dict; ``world`` defaults to the region's, else the index default."""
    if isinstance(target, str):
        entry = index().resolve(target)
        if not isinstance(entry, NamedRegion):
            raise ValueError(f"{target!r} is a location; a target is a region name or a min/max dict")
        return world or entry.world, entry.bounds
    return world or index().default_world, Bounds.from_json(target)

def _progress(ctx: Context | None) -> Callable[[int, int], None] | None:
    """Job progress forwarded to the client from the worker thread, or ``None`` when no request is being served."""
    if ctx is None:
        return None
    try:
        ctx.request_context
    except ValueError:
        return None
    return lambda done, total: anyio.from_thread.run(ctx.report_progress, done, total)

def _finish(out: dict[str, Any], result: ApplyResult) -> dict[str, Any]:
    """The first error folded into the answer when the run stopped early, so the undo entry is still reported."""
    out["jobs"] = result.jobs
    return out if result.ok else {**out, **_error(result.errors[0])}

def _apply(edits: EditList, op: str, dry_run: bool, ctx: Context | None) -> dict[str, Any]:
    """Send ``edits`` through ``snapshots.apply_undoable`` and answer with its undo id."""
    box = edits.bounds
    out: dict[str, Any] = {
        "world": edits.world, "bounds": None if box is None else box.to_json(), "dry_run": dry_run,
        "blocks": edits.count_blocks(), "requests": len(edits.requests()),
    }
    done = snapshots.apply_undoable(bridge(), edits, op, SESSION, dry_run=dry_run, on_progress=_progress(ctx))
    out["snapshot"], out["undo_id"] = done.snapshot, done.undo_id
    if not dry_run:
        out["blocks"] = done.result.blocks
    return _finish(out, done.result)

def _load_snapshot(ref: str | int) -> snapshots.Snapshot:
    """A manifest id, held to the level and bounds its entry recorded, or a path that must resolve under ``SNAPSHOTS_DIR``.

    A relative path is rooted at ``SNAPSHOTS_DIR``, not at the cwd.
    """
    if isinstance(ref, int) or ref.isdigit():
        for entry in UndoStack().entries():
            if entry["id"] == int(ref) and entry["path"] is None:
                raise ValueError(f"undo entry {ref} is floating text with no snapshot; undo removes it")
            if entry["id"] == int(ref):
                return snapshots._load_entry(entry)
        raise KeyError(f"no undo entry with id {ref}")
    root = config.SNAPSHOTS_DIR.resolve()
    path = (root / ref).resolve()
    if not path.is_relative_to(root):
        raise ValueError(f"{ref!r} resolves outside the snapshots directory {root}")
    try:
        return snapshots.load(path)
    except snapshots.UNREADABLE as exc:
        raise snapshots.SnapshotLoadError(f"cannot load snapshot {path}: {exc}") from exc

def _entry_id(path: Path) -> int | None:
    ids = [e["id"] for e in UndoStack().entries() if e["path"] == str(path)]
    return ids[-1] if ids else None

@mutating
def fill(target: str | dict[str, Any], block: str, world: str | None = None, dry_run: bool = False, ctx: Context | None = None) -> dict[str, Any]:
    """Fill ``target``, a region name or ``{"min", "max"}``, with ``block``; snapshots first and answers with the undo id.

    RETURNS: world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs.
    """
    world, bounds = _target(target, world)
    return _apply(EditList(world, [Fill(bounds, block)]), "fill", dry_run, ctx)

@mutating
def replace(
    target: str | dict[str, Any], from_block: str | list[str], to_block: str, world: str | None = None, dry_run: bool = False, ctx: Context | None = None,
) -> dict[str, Any]:
    """Turn every ``from_block`` inside ``target`` into ``to_block``; snapshots first and answers with the undo id.

    RETURNS: world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs.
    """
    world, bounds = _target(target, world)
    return _apply(EditList(world, [Replace(bounds, from_block, to_block)]), "replace", dry_run, ctx)

@mutating
def set_blocks(blocks: list[list[Any]], world: str | None = None, dry_run: bool = False, ctx: Context | None = None) -> dict[str, Any]:
    """Set up to 4096 ``[x, y, z, block]`` entries; runs of eight or more along x go as fills. Snapshots the bounding box first.

    RETURNS: world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs.
    """
    if not 1 <= len(blocks) <= MAX_BLOCKS_PER_CALL:
        raise ValueError(f"set_blocks takes 1 to {MAX_BLOCKS_PER_CALL} entries per call, got {len(blocks)}")
    edits = EditList(world or index().default_world, [SetBlock(*entry) for entry in blocks]).coalesce()
    return _apply(edits, "set_blocks", dry_run, ctx)

@mutating
def persist_mark(marker: str, at: str, block: str = "minecraft:diamond_block", dry_run: bool = False, ctx: Context | None = None) -> dict[str, Any]:
    """Place ``block`` at ``at`` and record it as ``marker``, so ``persist_verify`` can prove it survived the container underneath being replaced.

    RETURNS: marker, pos, block, world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs.
    """
    world, pos = _full_pos(at, None)
    out = _apply(EditList(world, [SetBlock(*pos, block)]), "persist_mark", dry_run, ctx)
    if not dry_run and out.get("ok") is not False:
        persist.record(marker, world, pos, block)
    return {"marker": marker, "pos": list(pos), "block": block, **out}

def _persist_verify(marker: str) -> dict[str, Any]:
    entry = persist.get(marker)
    world, pos, expected = entry["world"], tuple(entry["pos"]), entry["block"]
    found = fetch_region(bridge(), world, Bounds(pos, pos)).get(*pos)
    return {"marker": marker, "world": world, "pos": list(pos), "expected": expected, "found": found, "passed": base_name(found) == base_name(expected)}

@tool
async def persist_verify(marker: str) -> dict[str, Any]:
    """Whether the block ``persist_mark`` placed as ``marker`` is still there, fetched straight from the world.

    RETURNS: marker, world, pos, expected, found, passed.
    """
    return await _run(_persist_verify, marker)

def _target2d(target: str | dict[str, Any], world: str | None) -> tuple[str, Bounds2D]:
    """A region name from the index, shrunk to its x/z footprint, or a ``{"min", "max"}`` 2D dict."""
    if isinstance(target, str):
        entry = index().resolve(target)
        if not isinstance(entry, NamedRegion):
            raise ValueError(f"{target!r} is a location; a target is a region name or a min/max dict")
        (x0, _, z0), (x1, _, z1) = entry.min, entry.max
        return world or entry.world, Bounds2D((x0, z0), (x1, z1))
    return world or index().default_world, Bounds2D.from_json(target)

def _terrain_stats(target: str | dict[str, Any], world: str | None, flat_slope: int) -> dict[str, Any]:
    world, bounds = _target2d(target, world)
    hm = fetch_heightmap(bridge(), world, bounds, need_top=True)
    return terrain_mod.analyze_terrain(hm, flat_slope=flat_slope).to_json()

@tool
async def analyze_terrain(target: str | dict[str, Any], world: str | None = None, flat_slope: int = 1) -> dict[str, Any]:
    """Height stats, slope map and the flat and water fractions of ``target``, a region name or ``{"min", "max"}``.

    RETURNS: world, bounds, columns, min, max, mean, water_fraction, flat_fraction.
    """
    return await _run(_terrain_stats, target, world, flat_slope)

def _find_sites(
    target: str | dict[str, Any], size: int, world: str | None, near: str | None,
    max_slope: int, max_range: int | None, max_water: float, limit: int,
) -> dict[str, Any]:
    world, bounds = _target2d(target, world)
    hm = fetch_heightmap(bridge(), world, bounds, need_top=True)
    near_pos = None if near is None else index().resolve_pos(near)
    sites = terrain_mod.find_flat_site(hm, size, max_slope=max_slope, max_range=max_range, max_water=max_water, near=near_pos, limit=limit)
    return {"world": world, "bounds": bounds.to_json(), "sites": [s.to_json() for s in sites]}

@tool
async def find_flat_site(
    target: str | dict[str, Any], size: int, world: str | None = None, near: str | None = None,
    max_slope: int = 1, max_range: int | None = None, max_water: float = 0.0, limit: int = 5,
) -> dict[str, Any]:
    """The best ``size``-square sites in ``target`` by slope, height range and water, ranked by distance to ``near`` when given.

    RETURNS: world, bounds, sites as [{bounds, x, z, height, range, slope_max, water_fraction, score}].
    """
    return await _run(_find_sites, target, size, world, near, max_slope, max_range, max_water, limit)

@mutating
def terraform(
    target: str | dict[str, Any], mode: str, world: str | None = None, level: int = 0, block: str = "minecraft:stone",
    feather: int = 0, smooth_radius: int = 2, dry_run: bool = False, ctx: Context | None = None,
) -> dict[str, Any]:
    """Flatten, raise, lower or smooth every column of ``target`` toward ``level``; snapshots first, answers with the undo id.

    RETURNS: world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs.
    """
    world, bounds = _target2d(target, world)
    margin = feather + (smooth_radius if mode == "smooth" else 0)
    hm = fetch_heightmap(bridge(), world, bounds.expand(margin) if margin else bounds)
    edits = terrain_mod.terraform(hm, bounds, mode=mode, level=level, block=block, feather=feather, smooth_radius=smooth_radius)
    return _apply(edits, "terraform", dry_run, ctx)

def _load_build_spec(spec: dict[str, Any] | str) -> dict[str, Any]:
    """``spec`` as given, or a JSON file read from a path rooted under ``specs/``, never at the cwd."""
    if isinstance(spec, dict):
        return dict(spec)
    root = (config.PROJECT_ROOT / "specs").resolve()
    path = (root / spec).resolve()
    if not path.is_relative_to(root):
        raise ValueError(f"{spec!r} resolves outside the specs directory {root}")
    return json.loads(path.read_text(encoding="utf-8"))

def _mine_valid(edits: EditList) -> dict[str, Any]:
    mine_spec = MineSpec.from_dict(edits.extras["mine_spec"])
    geo = mine_spec.geometry()
    region = edits.to_region(Region.empty(mine_spec.world, geo.padding.union(geo.exit_platform)))
    found = mine_valid(region, mine_spec)
    return {"ok": found.ok, "detail": found.detail}

@mutating
def build(
    kind: str, spec: dict[str, Any] | str, palette: str = "mine_stone", register_index: bool = True,
    replace_index: bool = False, verify: bool = True, dry_run: bool = False, ctx: Context | None = None,
) -> dict[str, Any]:
    """Build ``kind`` (a name in ``designer.builders.BUILDERS``) from ``spec``, a dict or a path under ``specs/``.

    Checks every location and region it will register before the snapshot, the undo entry and the
    first edit, then answers with the undo id like every mutating tool. Registers the builder's
    locations and regions in the index unless ``register_index`` is false or ``dry_run``. Unless
    ``register_index`` is false, refuses a name that breaks the index's naming rules, names an
    unlisted world or appears twice in the build, and a name already taken unless ``replace_index``,
    a dry run included, so a dry run answers every refusal the build would; runs ``mine_valid`` when ``kind`` is
    ``mine`` unless ``verify`` is false, and refuses a build that fails it before the snapshot, a dry run
    reporting the failure instead; writes the edit list's extras to ``reports/<kind>-<name>-extras.json`` unless ``dry_run``,
    falling back to ``kind`` itself when the spec carries no ``name`` (``stairs`` and ``signage``, deliberately).

    A build of floating text alone, ``signage``, touches no block, so it answers ``bounds`` and ``snapshot`` as null
    and takes no snapshot, and is undoable all the same: its undo entry is pushed once the texts are set, and
    ``undo`` removes every text it set with ``remove_text``. An id that already carried text before the build is
    removed too, not put back as it was.

    RETURNS: world, bounds, dry_run, blocks, requests, snapshot, undo_id, jobs, locations, regions, mine_valid, extras_report.
    """
    if kind not in BUILDERS:
        raise ValueError(f"unknown build kind {kind!r}, expected one of {sorted(BUILDERS)}")

    def fetch(world: str, bounds: Bounds2D) -> Heightmap:
        return fetch_heightmap(bridge(), world, bounds)

    spec_dict = _load_build_spec(spec)
    edits = BUILDERS[kind](spec_dict, Palette.load(palette), fetch)
    locations, regions = edits.extras.get("locations", []), edits.extras.get("regions", [])
    register = not dry_run and register_index
    taken = index().preflight(locations, regions) if register_index else []
    if taken and not replace_index:
        raise ValueError(f"{taken} already defined; pass replace_index=True to overwrite")
    found = _mine_valid(edits) if verify and kind == "mine" else None
    if found is not None and not found["ok"] and not dry_run:
        raise ValueError(f"mine_valid failed: {found['detail']}; nothing sent, pass verify=False to send it anyway")
    out = _apply(edits, f"build_{kind}", dry_run, ctx)
    out["locations"], out["regions"] = locations, regions
    out["mine_valid"] = found
    if register and out.get("ok") is not False:
        idx = index()
        idx.register(locations, regions, replace=replace_index)
        idx.save()
    out["extras_report"] = None
    if not dry_run:
        config.REPORTS_DIR.mkdir(parents=True, exist_ok=True)
        report_path = config.REPORTS_DIR / f"{kind}-{opt(spec_dict, 'name', kind)}-extras.json"
        report_path.write_text(json.dumps(edits.extras, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
        out["extras_report"] = str(report_path)
    return out

@mutating
def snapshot(target: str | dict[str, Any], label: str, world: str | None = None) -> dict[str, Any]:
    """Save ``target`` to disk as ``label`` without an undo entry; ``restore`` takes the path back.

    RETURNS: world, bounds, label, timestamp, path.
    """
    world, bounds = _target(target, world)
    snap = snapshots.take(bridge(), world, bounds, label)
    return {"world": snap.world, "bounds": snap.bounds.to_json(), "label": snap.label, "timestamp": snap.timestamp, "path": str(snap.path)}

@mutating
def restore(snapshot: str | int, dry_run: bool = False) -> dict[str, Any]:
    """Put a snapshot back by path or undo id, sending only the cells that differ; what it overwrites is pushed as a ``restore`` entry.

    A snapshot file that is missing or cannot be read, or an undo id whose snapshot names a level other than the one its entry recorded, fails with code ``snapshot_unreadable`` before anything is sent.

    RETURNS: world, bounds, restored, dry_run, blocks, snapshot, undo_id, jobs.
    """
    snap = _load_snapshot(snapshot)
    result = snapshots.restore(bridge(), snap, dry_run=dry_run)
    out: dict[str, Any] = {
        "world": snap.world, "bounds": snap.bounds.to_json(), "restored": str(snap.path), "dry_run": dry_run,
        "blocks": result.blocks, "snapshot": None, "undo_id": None,
    }
    if result.before_result is not None:
        out["snapshot"], out["undo_id"] = str(result.before_result.path), UndoStack(session=SESSION).push(result.before_result, "restore")
    return _finish(out, result)

@mutating
def undo(n: int = 1, dry_run: bool = False) -> dict[str, Any]:
    """Reverse the ``n`` newest edits not yet undone, from any session; each pushes an ``undo`` entry that plain ``undo`` skips.

    Stops at the first failure with ``ok`` false. ``undone`` still names what was reversed before it, and
    ``snapshot`` and ``undo_id`` the newest snapshot pushed, the failed restore's own when it took one. An entry whose snapshot file is missing or cannot be read fails with code
    ``snapshot_unreadable``.

    RETURNS: dry_run, count, undone, blocks, snapshot, undo_id, jobs.
    """
    stack = UndoStack(session=SESSION)
    done_before = {e["id"] for e in stack.entries() if e["restored"]}
    results = stack.undo(bridge(), max(1, int(n)), dry_run=dry_run)
    undone = [e["id"] for e in stack.entries() if e["restored"] and e["id"] not in done_before]
    out: dict[str, Any] = {
        "dry_run": dry_run, "count": len(results), "undone": sorted(undone, reverse=True), "blocks": sum(r.blocks for r in results),
        "snapshot": None, "undo_id": None, "jobs": [job for r in results for job in r.jobs],
    }
    # A text undo takes no snapshot, so the one to report is the last snapshot any restore pushed, a failed one included.
    last = next((r.before_result for r in reversed(results) if r.before_result is not None), None)
    if last is not None:
        out["snapshot"], out["undo_id"] = str(last.path), _entry_id(last.path)
    failed = [r for r in results if not r.ok]
    return {**out, **_error(failed[0].errors[0])} if failed else out

@tool
async def list_snapshots(world: str | None = None, limit: int = 20) -> dict[str, Any]:
    """Snapshot files on disk, newest first, with the undo id of any that the manifest knows.

    RETURNS: snapshots as [{path, world, timestamp, label, bytes, undo_id}].
    """
    if (refused := _read_only()) is not None:
        return refused
    if world is not None and not snapshots.LABEL_RE.fullmatch(world):
        raise ValueError(f"world must match {snapshots.LABEL_RE.pattern!r}, got {world!r}")
    ids = {e["path"]: e["id"] for e in UndoStack().entries()}
    files = sorted(config.SNAPSHOTS_DIR.glob(f"{world or '*'}/*.npz"), key=lambda p: p.name, reverse=True)[: max(1, int(limit))]
    return {"snapshots": [
        {"path": str(p), "world": p.parent.name, "timestamp": p.stem.partition("-")[0], "label": p.stem.partition("-")[2], "bytes": p.stat().st_size, "undo_id": ids.get(str(p))}
        for p in files
    ]}

@tool
async def list_undo(limit: int = 20) -> dict[str, Any]:
    """Undo manifest entries newest first: id, session, op, world, bounds, label, timestamp, path, restored, and texts.

    A floating-text entry has ``texts``, the ids its undo removes, and null ``path`` and ``bounds``.

    RETURNS: manifest, total, entries.
    """
    if (refused := _read_only()) is not None:
        return refused
    entries = UndoStack().entries()
    return {"manifest": str(UndoStack().manifest), "total": len(entries), "entries": entries[::-1][: max(1, int(limit))]}

def main() -> None:
    try:
        refused = _ensure_designer()
    except Exception as exc:
        log.warning("bridge unavailable at start: %s", exc)
    else:
        if refused is not None:
            log.warning("%s; mutating tools will be refused", refused["error"])
    mcp.run(transport="stdio")

if __name__ == "__main__":
    main()
