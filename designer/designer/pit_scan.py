"""An offline scan of the pit level for faults that need no one to look: README.md in ``designer/pit`` says what each check means.

    python -m designer.pit_scan [--json FILE] [--unlocked]

The level is painted from its recipe with no server, and scanned only when its ``content_sha256`` is the lock's, so what is
scanned is what a release ships. Exit 1 on a finding ``specs/pit_scan_accepted.json`` does not accept, 2 on no scan.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from collections import Counter
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np

from designer.blocks import BlockClass, base_name, class_lut
from designer.config import PROJECT_ROOT, REPORTS_DIR
from designer.level import LevelError, content_sha256, load_recipe, offline_region
from designer.pit_census import read_json
from designer.pit_index import INDEX, OUT_DIR, decode_set
from designer.region import Bounds, Region
from designer.verify import Pos, Steps
from designer.world_index import WorldIndex

ACCEPTED = "specs/pit_scan_accepted.json"
CHECKS = ("floating", "unreachable", "traps")
# The longest drop a player at full health survives: 20 health, and a fall of d blocks costs d - 3 (Living.php calculateFallDamage).
SAFE_FALL = 22
# The fewest blocks of unreachable floor worth a finding.
PATCH = 9
# A point may name a block or a sign rather than a place to stand, so it is reached from within this of it: x and z, down, up.
REACH = (2, 3, 1)
# Invisible, so it neither holds a block up to the eye nor is a floor anyone misses.
BARRIER = "barrier"


@dataclass
class Finding:
    check: str
    name: str
    detail: str
    at: Pos
    low: Pos
    high: Pos
    cells: int
    places: list[Pos] = field(default_factory=list)
    accepted: str | None = None

    @classmethod
    def of(cls, check: str, name: str, detail: str, points: np.ndarray, places: Iterable[Pos] = ()) -> Finding:
        low, high = (tuple(int(v) for v in edge) for edge in (points.min(axis=0), points.max(axis=0)))
        return cls(check, name, detail, tuple(int(v) for v in points[0]), low, high, len(points), list(places))  # type: ignore[arg-type]


def components(n: int, a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """The label of each of ``n`` nodes, one label per group the edges ``a`` to ``b`` join."""
    label = np.arange(n)
    while True:
        one, two = label[a], label[b]
        apart = one != two
        if not apart.any():
            return label
        a, b, one, two = a[apart], b[apart], one[apart], two[apart]
        np.minimum.at(label, np.maximum(one, two), np.minimum(one, two))
        while not np.array_equal(up := label[label], label):
            label = up


def world_points(box: Bounds, flat: np.ndarray) -> np.ndarray:
    y, z, x = np.unravel_index(flat, box.shape)
    return np.stack([x, y, z], axis=1) + np.array(box.min)


def groups(flat: np.ndarray, label: np.ndarray) -> list[np.ndarray]:
    """``flat`` cut into the cells of each label, largest first."""
    if not len(flat):
        return []
    order = np.argsort(label, kind="stable")
    return sorted(np.split(flat[order], np.flatnonzero(np.diff(label[order])) + 1), key=len, reverse=True)


def patches(mask: np.ndarray) -> list[np.ndarray]:
    """The flat cells of each patch of floor: feet cells side by side, at most one block apart in height."""
    flat = np.flatnonzero(mask)
    ids = np.full(mask.size, -1, dtype=np.int32)
    ids[flat] = np.arange(len(flat))
    y, z, x = np.unravel_index(flat, mask.shape)
    ends = []
    for dy in (-1, 0, 1):
        for dz, dx in ((0, 1), (1, 0)):
            inside = (y + dy >= 0) & (y + dy < mask.shape[0]) & (z + dz < mask.shape[1]) & (x + dx < mask.shape[2])
            other = ids[((y[inside] + dy) * mask.shape[1] + z[inside] + dz) * mask.shape[2] + x[inside] + dx]
            ends.append(np.stack([np.flatnonzero(inside)[other >= 0], other[other >= 0]]))
    a, b = np.concatenate(ends, axis=1)
    return groups(flat, components(len(flat), a, b))


def floating(region: Region) -> list[Finding]:
    """Every group of blocks that touches no other block, by a side, an edge or a corner, but the largest group, and holds a solid one."""
    lut = np.array([base_name(n) not in ("air", BARRIER) for n in region.palette])
    held = lut[region.blocks]
    starts = held.copy()
    starts[:, :, 1:] &= ~held[:, :, :-1]
    # One node per run of blocks along x, which keeps the whole map to about a million of them.
    run = np.cumsum(starts.reshape(-1), dtype=np.int32).reshape(held.shape) - 1
    ends = []
    for dy, dz, dx in ((dy, dz, dx) for dy, dz in ((0, 1), (1, -1), (1, 0), (1, 1)) for dx in (-1, 0, 1)):
        lo, hi = zip(*((slice(max(-d, 0), n - max(d, 0)), slice(max(d, 0), n + min(d, 0))) for d, n in zip((dy, dz, dx), held.shape, strict=True)))
        both = held[lo] & held[hi]
        # Two runs meet first where one of them starts, so each pair is kept once per meeting.
        both[:, :, 1:] &= starts[lo][:, :, 1:] | starts[hi][:, :, 1:]
        ends.append(np.stack([run[lo][both], run[hi][both]]))
    if not held.any():
        return []
    a, b = np.concatenate(ends, axis=1)
    label = components(int(starts.sum()), a, b)
    largest = np.bincount(label[run[held]]).argmax()
    flat = np.flatnonzero((label != largest)[run] & held)
    solid = class_lut(region.palette) == BlockClass.SOLID
    found = []
    for cells in groups(flat, label[run.reshape(-1)[flat]]):
        kinds = region.blocks.reshape(-1)[cells]
        if solid[kinds].any():
            names = Counter(base_name(region.palette[k]) for k in kinds.tolist())
            what = ", ".join(f"{n} {name}" for name, n in names.most_common(3))
            found.append(Finding.of("floating", "", f"{len(cells)} blocks touch nothing: {what}", world_points(region.bounds, cells)))
    return found


class Walk:
    """Where a player can stand, climb and go in ``region`` with every door open."""

    def __init__(self, region: Region) -> None:
        doors = np.array([base_name(n).endswith("_door") for n in region.palette])
        lut = np.where(doors, 0, np.arange(len(region.palette))).astype(np.int16)
        self.region = Region(region.world, region.bounds, lut[region.blocks], region.palette)
        ladder = np.array([base_name(n) == "ladder" for n in region.palette])[region.blocks]
        self.climb = np.zeros(ladder.shape, dtype=bool)
        self.climb[:-1] = ladder[:-1] & self.region.passable()[1:]
        self.stand = self.region.stand_mask()
        self.steps = Steps(self.region, self.stand | self.climb, region.bounds, max_drop=SAFE_FALL, climb=self.climb)

    def flood(self, seeds: Iterable[int]) -> tuple[np.ndarray, list[tuple[np.ndarray, np.ndarray]]]:
        """The mask of the cells reached from ``seeds``, and each trap: the cells no step leads back from, joined by the
        steps between them, with the cells that lead into it."""
        queue = list(dict.fromkeys(seeds))
        home, seen, back = set(queue), set(queue), {}
        for cur in queue:
            for nb, _ in self.steps.moves(cur):
                back.setdefault(nb, []).append(cur)
                if nb not in seen:
                    seen.add(nb)
                    queue.append(nb)
        stack = list(home)
        while stack:
            fresh = [prior for prior in back.get(stack.pop(), ()) if prior not in home]
            home.update(fresh)
            stack += fresh
        reached = np.zeros(self.stand.size, dtype=bool)
        reached[queue] = True
        stuck = {cell: n for n, cell in enumerate(c for c in queue if c not in home)}
        pairs = np.array([(n, stuck[prior]) for cell, n in stuck.items() for prior in back[cell] if prior in stuck], dtype=np.int64).reshape(-1, 2)
        held = groups(np.array(list(stuck), dtype=np.int64), components(len(stuck), pairs[:, 0], pairs[:, 1]))
        # Cells stay in the order they were reached, so the first way in is on the shortest walk to the trap.
        ways = [np.array(list(dict.fromkeys(p for c in cells.tolist() for p in back[c] if p in home)), dtype=np.int64) for cells in held]
        return reached.reshape(self.stand.shape), list(zip(held, ways, strict=True))


def in_ring(points: np.ndarray, ring: Sequence[float] | None, centre: Sequence[float]) -> np.ndarray:
    """Which points lie at a horizontal distance in the inclusive range ``ring`` of ``centre``, all of them without a range."""
    if ring is None:
        return np.ones(len(points), dtype=bool)
    r = np.hypot(points[:, 0] - centre[0], points[:, 2] - centre[1])
    return (r >= ring[0]) & (r <= ring[1])


def named_boxes(index: dict[str, Any]) -> list[tuple[str, Bounds, Sequence[float] | None]]:
    """Each place of the index that is a box in the pit, with its range of pit radius when it has one."""
    out = [(f"zone {n}", z) for n, z in index["zones"].items()]
    out += [(f"rim site {n}", b) for n, b in index["zones"].get("rim", {}).get("also", {}).items()]
    out += [(t["name"], t) for t in index["transit"]] + [(b["landing"]["name"], b["landing"]) for b in index["bridges"]]
    out += [(f"gate {n}", b) for n, b in index["gate"].items()] + [(f"doorway {n}", d) for n, d in index["doorways"].items() if d["world"] == "pit"]
    return [(name, Bounds.from_json(box), box.get("r")) for name, box in out]


def name_places(index: dict[str, Any], points: np.ndarray) -> np.ndarray:
    """The most particular named place each of ``points`` lies in: a transit box, bridge, deck, the hall, else its layer."""
    pit, tower = index["centres"]["pit"], index["centres"]["tower"]
    y, out = points[:, 1], np.full(len(points), "above the rim", dtype=object)
    tops = [index["zones"]["rim"]["max"][1] + 1, index["zones"]["rim"]["min"][1], *(layer["terrace_y"] for layer in index["layers"])]
    for name, top in zip(("rim", *(f"layer {layer['layer']}" for layer in index["layers"])), tops, strict=False):
        out[y < top] = name
    out[y < index["floor"]["surface_y"]] = "under the pit floor"
    # Past the rim's outer edge and below its floor there is only the rock round the prison.
    outside = (np.hypot(points[:, 0] - pit[0], points[:, 2] - pit[1]) > index["zones"]["rim"]["r"][1]) & (y < tops[1])
    out[outside] = "outside the wall, by " + out[outside]
    for deck in index["decks"]:
        out[in_ring(points, (0, deck["outer_radius"]), tower) & (y >= deck["floor_y"][0]) & (y <= deck["surface_y"] + 4)] = f"deck {deck['deck']}"
    for bridge in index["bridges"]:
        (ax, _, az), (bx, _, bz) = bridge["tower_end"], bridge["terrace_end"]
        dx, dz = bx - ax, bz - az
        t = np.clip(((points[:, 0] - ax) * dx + (points[:, 2] - az) * dz) / max(dx * dx + dz * dz, 1), 0, 1)
        near = np.hypot(points[:, 0] - ax - t * dx, points[:, 2] - az - t * dz) <= bridge["width"] / 2
        out[near & (y >= bridge["deck_y"]) & (y <= bridge["deck_y"] + 4)] = bridge["name"]
    out[in_ring(points, (0, index["hall"]["r_t_max"]), tower) & (y >= index["hall"]["y"][0]) & (y <= index["hall"]["y"][1])] = "hall"
    for name, box, ring in named_boxes(index):
        if not name.startswith("zone"):
            out[((points >= box.min) & (points <= box.max)).all(axis=1) & in_ring(points, ring, pit)] = name
    return out


def targets(index: dict[str, Any], windows: dict[str, Sequence[int]]) -> list[tuple[str, Bounds, Sequence[float] | None]]:
    """Every place a player must reach, as a box one cell of which has to be reached."""
    def spot(pos: Sequence[int]) -> Bounds:
        return Bounds(pos, pos)

    def near(pos: Sequence[int]) -> Bounds:
        side, down, up = REACH
        return Bounds((pos[0] - side, pos[1] - down, pos[2] - side), (pos[0] + side, pos[1] + up, pos[2] + side))

    out = named_boxes(index)
    out += [(f"bridge end {b['name']} {end}", spot(b[end]), None) for b in index["bridges"] for end in ("tower_end", "terrace_end")]
    out += [(f"pay window {name}", near(pos), None) for name, pos in windows.items()]
    out += [(f"warp {n}", spot(w["pos"]), None) for n, w in index["warps"].items()]
    out += [(f"point {n}", near(p), None) for n, p in index["points"].items()] + [(n, near(r["point"]), None) for n, r in index["racks"].items()]
    out += [(f"{s['stair']} stairway layer {s['layer']} {end}", spot(s[end]), None) for s in index["stairs"] for end in ("top", "bottom")]
    out += [(f"layer {d['layer']} ladder at {d['x']} {d['z']}", Bounds((d["x"], d["y_from"], d["z"]), (d["x"], d["y_to"], d["z"])), None) for d in index["ladders"]]
    out += [(f"cell {c['id']}", Bounds(c["interior_min"], c["interior_max"]), None) for c in index["cells"]]
    return out


def missed(walk: Walk, reached: np.ndarray, index: dict[str, Any], windows: dict[str, Sequence[int]], sets: dict[str, np.ndarray]) -> list[Finding]:
    """The named places, bridge ends, pay windows and mines no reached cell lies in, then the patches of floor."""
    bounds, found = walk.region.bounds, []
    for name, box, ring in targets(index, windows):
        inside = bounds.intersect(box)
        cells = np.zeros((0, 3), dtype=np.int64) if inside is None else world_points(inside, np.flatnonzero(reached[bounds.slices(inside)]))
        if not in_ring(cells, ring, index["centres"]["pit"]).any():
            found.append(Finding.of("unreachable", name, "no way to it", np.array([box.min, box.max])))
    for name, points in sets.items():
        x, y, z = (points - np.array(bounds.min)).T
        if not (reached[y, z, x] | reached[np.minimum(y + 1, bounds.shape[0] - 1), z, x]).any():
            found.append(Finding.of("unreachable", name, "no way onto it", points))
    # The top of a fence or a wall holds a player up and is no floor.
    lone = walk.stand & ~reached & ~walk.region.on_tall_floor()
    lone[1:] &= ~np.array([base_name(n) == BARRIER for n in walk.region.palette])[walk.region.blocks[:-1]]
    for cells in patches(lone):
        if len(cells) >= PATCH:
            found.append(Finding.of("unreachable", "", f"{len(cells)} blocks of floor no one can get to", world_points(bounds, cells)))
    return found


def traps(bounds: Bounds, held: list[tuple[np.ndarray, np.ndarray]]) -> list[Finding]:
    found = []
    for cells, ways in held:
        into = [tuple(p) for p in world_points(bounds, ways).tolist()]
        first = f", first from {' '.join(map(str, into[0]))}" if into else ""
        found.append(Finding.of("traps", "", f"{len(cells)} blocks with no way out, {len(into)} ways in{first}", world_points(bounds, cells), into))
    return found


def accept(findings: list[Finding], entries: list[dict[str, Any]]) -> list[str]:
    """Mark each finding an entry covers: its check, wholly inside the entry's box and no bigger than its ``cells``. Answers the faulty entries."""
    problems = []
    for n, entry in enumerate(entries):
        if entry.get("check") not in CHECKS or not str(entry.get("reason", "")).strip() or type(entry.get("cells")) is not int:
            problems.append(f"accepted entry {n} needs a check, a box, a whole number of cells and a reason")
            continue
        box = Bounds.from_json(entry["box"])
        hits = [f for f in findings if f.check == entry["check"] and box.contains(f.low) and box.contains(f.high) and f.cells <= entry["cells"]]
        for hit in hits:
            hit.accepted = entry["reason"]
        if not hits:
            problems.append(f"accepted entry {n} ({entry['check']}, {box.min}..{box.max}) covers no finding; remove it")
    return problems


def scan(region: Region, index: dict[str, Any], windows: dict[str, Sequence[int]], sets: Path) -> list[Finding]:
    """Every finding over ``region``, in the order of ``CHECKS``, walked from inside the first cell of layer 1. ``sets`` holds the mines' position sets."""
    walk = Walk(region)
    start = region.bounds.local(next(c for c in index["cells"] if c["layer"] == 1)["plate_inside"])
    if not walk.stand[start]:
        raise LevelError("no one can stand in the first cell of layer 1, where the scan starts")
    reached, held = walk.flood([int(np.ravel_multi_index(start, region.bounds.shape))])
    mines = {f"mine {layer['layer']}": layer["mine"]["set"] for layer in index["layers"]}
    if "contested" in index:
        mines["contested mine"] = index["contested"]["set"]
    blocks = {name: decode_set((sets / entry["file"]).read_bytes())[2] for name, entry in mines.items()}
    found = floating(region) + missed(walk, reached, index, windows, blocks) + traps(region.bounds, held)
    unnamed = [f for f in found if not f.name]
    if unnamed:
        for finding, name in zip(unnamed, name_places(index, np.array([f.at for f in unnamed])), strict=True):
            finding.name = name
    return found


def summary(findings: list[Finding], problems: list[str], shown: int = 12) -> list[str]:
    lines = []
    for check in CHECKS:
        mine = [f for f in findings if f.check == check]
        new = [f for f in mine if f.accepted is None]
        lines += ["", f"{check}: {len(new)} to look at, {len(mine) - len(new)} accepted"]
        lines += [f"  {f.name}: {f.detail}, at {' '.join(map(str, f.at))}" for f in new[:shown]]
        lines += [f"  and {len(new) - shown} more in the JSON file"] if len(new) > shown else []
    return lines + ["", *problems]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="designer.pit_scan")
    parser.add_argument("--json", type=Path, default=REPORTS_DIR / "pit-scan.json", help="where every finding is written")
    parser.add_argument("--unlocked", action="store_true", help="scan a recipe the lock does not name yet")
    args = parser.parse_args(argv)
    began = time.perf_counter()
    region = offline_region(load_recipe("pit"))
    sha, locked = content_sha256(region), read_json(PROJECT_ROOT / "levels" / "pit.lock.json")["content_sha256"]
    if sha != locked and not args.unlocked:
        print(f"the recipe paints {sha}, the lock names {locked}: this is not the level a release ships; --unlocked scans it anyway")
        return 2
    windows = {p.name: p.pos for p in WorldIndex.load().locations if p.world == "pit" and "pay_window" in p.tags}
    findings = scan(region, read_json(OUT_DIR / INDEX), windows, OUT_DIR)
    problems = accept(findings, read_json(PROJECT_ROOT / ACCEPTED))
    report = {"content_sha256": sha, "locked": sha == locked, "findings": [vars(f) for f in findings], "problems": problems}
    args.json.parent.mkdir(parents=True, exist_ok=True)
    args.json.write_text(json.dumps(report, indent=1) + "\n", encoding="utf-8", newline="\n")
    print(f"pit level {sha[:12]}, {'the one the lock names' if sha == locked else 'NOT the one the lock names'}, scanned in {time.perf_counter() - began:.0f} s")
    print("\n".join(summary(findings, problems)))
    return 1 if problems or any(f.accepted is None for f in findings) else 0


if __name__ == "__main__":
    sys.exit(main())
