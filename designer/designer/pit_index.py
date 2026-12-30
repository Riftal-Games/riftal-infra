"""The pit index and its 18 position sets (pit plan 6.1 and 15.1 item 8, spec 026).

``designer/pit/`` holds what an instance receives at boot: ``pit_index.json`` in world
coordinates, ``mine_sets/layer_01.bin`` to ``layer_14.bin`` and ``contested.bin``, and
``pit.sha256``, the ``sha256sum`` manifest ``images/plugins/deliver-pit-index.sh`` checks before
it copies anything. Layers 1 to 13 are the ``packed_mud`` of each deck's bed, layer 14 the floor
ring, and ``contested.bin`` the ``terracotta`` of the contested cylinder, all of the pinned
structure: the same bytes ``pit_matches_handoff`` checks 02 to 04 hold the built level to. The index's
``racks`` list each log rack's upright oak logs, from ``specs/pit_prop_racks.json``, in the order of the builder's piece.
``farm_wheat.bin``, ``farm_carrots.bin`` and ``farm_potatoes.bin`` hold the plants of the farm shelf,
each the cells ``specs/pit_farm.json`` first gives that crop, never the farmland under them.

    python -m designer.pit_index write    # regenerate designer/pit/ from designer/sources/
    python -m designer.pit_index check    # regenerate and compare with the committed files, then the named places and the ore count
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
import sys
from itertools import product
from pathlib import Path
from typing import Any, NamedTuple

import numpy as np

from designer.builders.arch import ArchSpec
from designer.mcstructure import open_structure, read_structure
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.structure import StructureSpec

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "pit"
MAGIC = b"RPS1"
HEADER = struct.Struct("<4s7i")
PLACEHOLDER = "minecraft:packed_mud"
AIR = "minecraft:air"
# Blocks that give a player no floor.
OPEN = (AIR, "minecraft:barrier")
# Bedrock's id for the plain terracotta routes.json calls contested_placeholder.
CONTESTED_PLACEHOLDER = "minecraft:hardened_clay"
INDEX, MANIFEST, CONTESTED = "pit_index.json", "pit.sha256", "mine_sets/contested.bin"
POSITIONS = (
    "door_lower", "door_upper", "button_outside", "plate_inside", "outside_door", "interior_min", "interior_max",
    "bed_head", "bed_foot", "chest", "light",
)
RACKS = ("rack_south", "rack_west", "rack_north", "rack_east")
FARMS = ("farm_wheat", "farm_carrots", "farm_potatoes")
BANDS = {"south": ("z", 1), "north": ("z", -1), "east": ("x", 1), "west": ("x", -1)}
# The stairs the catwalk flights are built of, one for each masonry band of the pit wall.
GALLERY_STAIRS = ("minecraft:stone_brick_stairs", "minecraft:deepslate_brick_stairs", "minecraft:polished_blackstone_brick_stairs")
# The x and z a stair of each ``weirdo_direction`` rises towards.
RISE = ((1, 0), (-1, 0), (0, 1), (0, -1))
GALLERY_LAYERS = 12
# Row 2 is catwalk 1, five blocks above the terrace, row 3 catwalk 2, five above that.
GALLERY_ROWS = (2, 3)
FLIGHT_STEPS = 5
# The grand stairways take every column within this many blocks of an axis.
GRAND_HALF = 16
HALF_BAND = 16
# The deck whose south balcony holds two furnaces.
BALCONY_LAYER = 12
RIM_HEIGHT = 4
DECK_HEIGHT = 3
# The two blocks spec 035 reserves for rare ore. The pit build holds none, so a count above zero is a stray.
ORES = ("minecraft:nether_gold_ore", "minecraft:deepslate_gold_ore")
# Each place a plugin or a trail reads by name: its section of the index, its name and the zone it must lie in.
PLACES = (
    ("points", "board_gate_hall", "gate_hall"),
    ("points", "forge_gate_hall", "gate_hall"),
    ("points", "board_rim_south", "rim_south"),
    ("points", "forge_rim_south", "rim"),
    ("points", "sell_rim", "rim_south"),
    ("points", "rankup_rim", "rim_south"),
    ("doorways", "portal_lumber", "rim"),
    ("points", "farm_rim", "rim"),
    *(("points", f"station_crafting_{n}", "rim") for n in (1, 2, 3)),
    *(("points", f"station_furnace_smithy_{n}", "rim") for n in range(1, 7)),
    ("points", "station_anvil_smithy", "rim"),
    *(("points", f"station_furnace_hall_{n}", "gate_hall") for n in (1, 2, 3)),
    ("points", "gate_hall_west", "gate_arch_west"),
    ("points", "gate_hall_east", "gate_arch_east"),
    *(("points", f"station_furnace_l12_{n}", "balcony_south_12") for n in (1, 2)),
    *(("landings", f"landing_1_{bearing}", "deck_1") for bearing in ("east", "north", "south", "west")),
    *(("racks", rack, "deck_1") for rack in RACKS),
)

Vec = tuple[int, int, int]


class PitIndexError(ValueError):
    """A set or the index is not what the hand-off says."""


def set_name(layer: int) -> str:
    return f"mine_sets/layer_{layer:02d}.bin"


def farm_file(name: str) -> str:
    return f"mine_sets/{name}.bin"


def encode_set(origin: Vec, size: Vec, points: np.ndarray) -> bytes:
    sx, sy, sz = size
    rel = points - np.array(origin)
    if (rel < 0).any() or (rel >= np.array(size)).any():
        raise PitIndexError(f"a position lies outside the box {origin} + {size}")
    bits = np.zeros(sx * sy * sz, dtype=np.uint8)
    bits[(rel[:, 1] * sz + rel[:, 2]) * sx + rel[:, 0]] = 1
    return HEADER.pack(MAGIC, *origin, *size, int(bits.sum())) + np.packbits(bits, bitorder="little").tobytes()


def decode_set(data: bytes) -> tuple[Vec, Vec, np.ndarray]:
    """Origin, size and the world positions of the set bits; refuses any file the header does not describe."""
    if len(data) < HEADER.size or data[:4] != MAGIC:
        raise PitIndexError("wrong magic or header")
    _, ox, oy, oz, sx, sy, sz, count = HEADER.unpack_from(data)
    cells = sx * sy * sz
    if min(sx, sy, sz) < 1 or len(data) != HEADER.size + (cells + 7) // 8:
        raise PitIndexError("wrong length for the header's size")
    bits = np.unpackbits(np.frombuffer(data, np.uint8, offset=HEADER.size), bitorder="little")
    if bits[cells:].any() or int(bits.sum()) != count:
        raise PitIndexError(f"popcount {int(bits.sum())}, header says {count}")
    i = np.flatnonzero(bits[:cells])
    return (ox, oy, oz), (sx, sy, sz), np.stack([i % sx + ox, i // (sx * sz) + oy, i // sx % sz + oz], axis=1)


def _drain(_layer: int, chunks: Any) -> None:
    for _ in chunks:
        pass


def placeholder_positions(
    path: Path, spec: StructureSpec, names: tuple[str, ...] = (PLACEHOLDER, CONTESTED_PLACEHOLDER)
) -> dict[str, np.ndarray]:
    """World position of every block of each name in the structure's first layer, one row each."""
    with open_structure(path) as stream:
        structure = read_structure(stream, _drain)
    palette = {name: [i for i, state in enumerate(structure.palette) if state.name == name] for name in names}
    _, sy, sz = structure.size
    found: dict[str, list[np.ndarray]] = {name: [np.zeros((0, 3), dtype=np.int64)] for name in names}

    def collect(layer: int, chunks: Any) -> None:
        for start, chunk in chunks:
            if layer == 0:
                for name, ids in palette.items():
                    i = start + np.flatnonzero(np.isin(chunk, ids))
                    found[name].append(np.stack([i // (sy * sz), i // sz % sy, i % sz], axis=1))

    with open_structure(path) as stream:
        read_structure(stream, collect)
    return {name: np.concatenate(rows) + np.array(spec.world_min()) for name, rows in found.items()}


class Blocks(NamedTuple):
    """The structure's first layer as palette indices ``ids[x, y, z]``, from ``low`` in the level."""

    ids: np.ndarray
    palette: list[Any]
    low: Vec

    def name(self, pos: Vec) -> str:
        x, y, z = (p - lo for p, lo in zip(pos, self.low, strict=True))
        if min(x, y, z) < 0 or any(i >= n for i, n in zip((x, y, z), self.ids.shape)):
            return AIR
        return str(self.palette[int(self.ids[x, y, z])].name)

    def standable(self, pos: Vec) -> bool:
        """Solid under the feet and nothing in the two cells the player fills."""
        x, y, z = pos
        return self.name((x, y - 1, z)) not in OPEN and self.name(pos) == AIR and self.name((x, y + 1, z)) == AIR


def layer_blocks(path: Path, spec: StructureSpec) -> Blocks:
    with open_structure(path) as stream:
        structure = read_structure(stream, _drain)
    sx, sy, sz = structure.size
    ids = np.zeros(sx * sy * sz, dtype=np.int16)

    def collect(layer: int, chunks: Any) -> None:
        for start, chunk in chunks:
            if layer == 0:
                ids[start:start + len(chunk)] = chunk

    with open_structure(path) as stream:
        read_structure(stream, collect)
    return Blocks(ids.reshape(sx, sy, sz), structure.palette, spec.world_min())


def upright_stairs(blocks: Blocks) -> dict[Vec, int]:
    """Position of every straight, upright stair of ``GALLERY_STAIRS``, with the way it rises."""
    facing = {
        i: int(state.states["weirdo_direction"]) for i, state in enumerate(blocks.palette)
        if state.name in GALLERY_STAIRS and not state.states["upside_down_bit"] and state.states["minecraft:corner"] == "none"
    }
    found = np.argwhere(np.isin(blocks.ids, list(facing)))
    return {(int(x) + blocks.low[0], int(y) + blocks.low[1], int(z) + blocks.low[2]): facing[int(blocks.ids[x, y, z])] for x, y, z in found}


def flight_foot(stairs: dict[Vec, int], top: Vec, base: int) -> Vec | None:
    """The first step of the flight whose last step is ``top``, or None when the stairs below it make no flight.

    Each step is one block lower than the next and one block behind it, or one block to the side of that
    where the wall's curve moves the lane.
    """
    way = stairs[top]
    dx, dz = RISE[way]
    cur = top
    for y in range(top[1] - 1, base, -1):
        behind = [(cur[0] - dx + s * abs(dz), y, cur[2] - dz + s * abs(dx)) for s in (-1, 0, 1)]
        behind = [p for p in behind if stairs.get(p) == way]
        if len(behind) != 1:
            return None
        cur = behind[0]
    return cur


def flight_bottom(blocks: Blocks, foot: Vec, way: int) -> Vec:
    """Where a player stands to step onto the first step: the cell in front of it at its own height, or, where
    the catwalk's edge leaves that cell without a floor, the nearest standable cell touching the step, wall side first."""
    dx, dz = RISE[way]
    side = (abs(dz), abs(dx))
    if side[0] * foot[0] + side[1] * foot[2] < 0:
        side = (-side[0], -side[1])
    front = (foot[0] - dx, foot[1], foot[2] - dz)
    around = [
        front, (foot[0] + side[0], foot[1], foot[2] + side[1]), (front[0] + side[0], foot[1], front[2] + side[1]),
        (foot[0] - side[0], foot[1], foot[2] - side[1]), (front[0] - side[0], foot[1], front[2] - side[1]),
    ]
    return next((p for p in around if blocks.standable(p)), front)


def gallery_stairs(
    blocks: Blocks, layers: list[dict[str, Any]], cells: list[dict[str, Any]], ladders: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Every way down between the cell galleries of layers 1 to 12, ordered by layer, row, then the x and z of its top.

    A flight is a run of ``FLIGHT_STEPS`` stairs on the ring of a layer's wall outside the grand stairways,
    starting at ``terrace_y`` for row 2 and five above it for row 3. ``top`` is the cell a player's feet are
    in on the last step, ``bottom`` the standable cell by the first, at the lower floor's standing height.
    A stretch between two grand stairways that has cells on a row and no flight has the wall ladders that
    pass both catwalks instead: ``top`` and ``bottom`` are cells of the ladder itself, at the heights of the
    gallery and of the floor below it.
    """
    stairs = upright_stairs(blocks)
    flights = []
    for entry in layers[:GALLERY_LAYERS]:
        wall, k = entry["wall_radius"], entry["layer"]
        for row, base in zip(GALLERY_ROWS, (entry["terrace_y"], entry["terrace_y"] + FLIGHT_STEPS), strict=True):
            tops = sorted(
                p for p in stairs
                if p[1] == base + FLIGHT_STEPS and min(abs(p[0]), abs(p[2])) > GRAND_HALF and wall - 5 <= math.hypot(p[0], p[2]) <= wall + 1
            )
            found = []
            for top in tops:
                foot = flight_foot(stairs, top, base)
                if foot is None:
                    raise PitIndexError(f"the stair at {top} on layer {k} ends no flight of {FLIGHT_STEPS} steps")
                bottom = flight_bottom(blocks, foot, stairs[top])
                found.append({"layer": k, "row": row, "top": [top[0], top[1] + 1, top[2]], "bottom": list(bottom)})
            flown = {(f["top"][0] > 0, f["top"][2] > 0) for f in found}
            housed = {(c["outside_door"][0] > 0, c["outside_door"][2] > 0) for c in cells if c["layer"] == k and c["row"] == row}
            rungs = sorted(
                (m["x"], m["z"]) for m in ladders
                if m["layer"] == k and m["y_from"] <= base + 1 and m["y_to"] >= base + FLIGHT_STEPS + 1 and (m["x"] > 0, m["z"] > 0) in housed - flown
            )
            found += [{"layer": k, "row": row, "top": [x, base + FLIGHT_STEPS + 1, z], "bottom": [x, base + 1, z]} for x, z in rungs]
            flights += sorted(found, key=lambda f: (f["top"][0], f["top"][2]))
    return flights


class Mine(NamedTuple):
    """One position set: its file, the block it holds, its box in local coordinates and the shape inside the box.

    ``tower`` is the half-open range of the distance from ``centre`` and ``pit_max`` the exclusive bound on the
    distance from the pit axis.
    """

    label: str
    file: str
    block: str
    low: Vec
    size: Vec
    count: int
    tower: tuple[float, float]
    pit_max: float
    centre: tuple[float, float]


def mines(routes: dict[str, Any]) -> list[Mine]:
    """The 13 deck beds, the floor ring and the contested cylinder, in the order of their files."""
    out = []
    for deck in routes["decks"]:
        (inner, outer), (low, high) = deck["bed_r"], deck["bed_y"]
        out.append(Mine(
            f"layer {deck['deck']}", set_name(deck["deck"]), PLACEHOLDER, (-outer, low, -outer), (2 * outer, high - low + 1, 2 * outer),
            deck["bed_blocks"], (inner, outer), math.inf, tuple(deck["centre"]),
        ))
    ring, tower = routes["pit_floor"]["layer14_ring"], routes["decks"][0]["centre"]
    (inner, outer), (low, high) = ring["r"], ring["y"]
    out.append(Mine(
        "layer 14", set_name(14), PLACEHOLDER, (1 - outer, low, 1 - outer), (2 * outer - 1, high - low + 1, 2 * outer - 1),
        ring["blocks"], (inner, math.inf), outer, tuple(tower),
    ))
    cylinder = routes["contested_mine"]
    size = tuple(h - m + 1 for m, h in zip(cylinder["box_min"], cylinder["box_max"], strict=True))
    out.append(Mine(
        "contested", CONTESTED, CONTESTED_PLACEHOLDER, tuple(cylinder["box_min"]), size, cylinder["blocks"],
        (0, cylinder["radius"]), math.inf, tuple(cylinder["centre"]),
    ))
    return out


def in_shape(mine: Mine, points: np.ndarray, origin: Vec) -> np.ndarray:
    """Which world ``points`` lie in the mine's box and shape, by squared distances so no edge depends on rounding."""
    local = points - np.array(origin)
    low, size = np.array(mine.low), np.array(mine.size)
    boxed = ((local >= low) & (local < low + size)).all(axis=1)
    tower = (local[:, 0] - mine.centre[0]) ** 2 + (local[:, 2] - mine.centre[1]) ** 2
    pit = local[:, 0].astype(float) ** 2 + local[:, 2] ** 2
    return boxed & (tower >= mine.tower[0] ** 2) & (tower < mine.tower[1] ** 2) & (pit < mine.pit_max**2)


def split_mines(found: dict[str, np.ndarray], routes: dict[str, Any], origin: Vec) -> dict[str, bytes]:
    """One set file per mine; each holds ``routes.json``'s count and every placeholder lies in exactly one."""
    files: dict[str, bytes] = {}
    claimed = {block: np.zeros(len(points), dtype=np.int64) for block, points in found.items()}
    for mine in mines(routes):
        inside = in_shape(mine, found[mine.block], origin)
        if int(inside.sum()) != mine.count:
            raise PitIndexError(f"{mine.label}: {int(inside.sum())} placeholders, routes.json says {mine.count}")
        low = (mine.low[0] + origin[0], mine.low[1] + origin[1], mine.low[2] + origin[2])
        files[mine.file] = encode_set(low, mine.size, found[mine.block][inside])
        claimed[mine.block] += inside
    stray = sum(int((c == 0).sum()) for c in claimed.values())
    if stray:
        raise PitIndexError(f"{stray} placeholders lie in no mine's shape")
    shared = sum(int((c > 1).sum()) for c in claimed.values())
    if shared:
        raise PitIndexError(f"{shared} placeholders lie in more than one mine's shape")
    return files


def _w(pos: list[int], origin: Vec) -> list[int]:
    return [pos[0] + origin[0], pos[1] + origin[1], pos[2] + origin[2]]


def rack_entries(layout: dict[str, Any], spec: dict[str, Any], origin: Vec) -> dict[str, dict[str, Any]]:
    """Each rack's point, count and positions, in ascending x, then y, then z, the order of the builder's piece."""
    racks = layout["racks"]
    grids = [
        np.mgrid[tuple(slice(lo, hi + 1) for lo, hi in zip(fill["bounds"]["min"], fill["bounds"]["max"], strict=True))].reshape(3, -1).T
        for fill in spec["fills"]
        if fill["block"] == racks["block"]
    ]
    logs = np.concatenate(grids) if grids else np.zeros((0, 3), dtype=np.int64)
    if len(np.unique(logs, axis=0)) != len(logs):
        raise PitIndexError("the spec places a log twice")
    claimed = np.zeros(len(logs), dtype=np.int64)
    out: dict[str, dict[str, Any]] = {}
    for name in RACKS:
        box = racks["boxes"][name]
        low, high = _w(box["min"], origin), _w(box["max"], origin)
        inside = ((logs >= low) & (logs <= high)).all(axis=1)
        held = logs[inside]
        held = held[np.lexsort((held[:, 2], held[:, 1], held[:, 0]))]
        out[name] = {"point": _w(box["point"], origin), "count": len(held), "positions": held.tolist()}
        claimed += inside
    if (claimed != 1).any():
        raise PitIndexError(f"{int((claimed == 0).sum())} logs lie in no rack's box and {int((claimed > 1).sum())} in more than one")
    return out


def farm_files(layout: dict[str, Any], spec: dict[str, Any]) -> dict[str, bytes]:
    """One set file per crop: each cell whose first fill in the spec places that crop, in the box that just holds them.

    The spec's coordinates are the level's own and its fills replace air only, so the first fill over a cell decides what it holds.
    """
    placed: dict[Vec, str] = {}
    for fill in spec["fills"]:
        low, high = fill["bounds"]["min"], fill["bounds"]["max"]
        for cell in product(*(range(lo, hi + 1) for lo, hi in zip(low, high, strict=True))):
            placed.setdefault(cell, fill["block"])
    files: dict[str, bytes] = {}
    for name in FARMS:
        block = layout["farms"]["blocks"][name]
        found = np.array([cell for cell, placed_block in placed.items() if placed_block == block], dtype=np.int64)
        if not len(found):
            raise PitIndexError(f"{name}: the farm spec places no {block}")
        low, high = found.min(axis=0), found.max(axis=0)
        files[farm_file(name)] = encode_set(tuple(int(c) for c in low), tuple(int(c) for c in high - low + 1), found)
    return files


def _keys(points: np.ndarray) -> np.ndarray:
    """One integer per position, for set arithmetic; every pit coordinate lies within 1024 of zero."""
    return ((points[:, 0] + 1024) << 22) | ((points[:, 1] + 1024) << 11) | (points[:, 2] + 1024)


def farm_problems(directory: Path, index: dict[str, Any]) -> list[str]:
    """Where a crop set leaves the rim zone, or a plant or the farmland under it lies on a mine, a log rack or another crop."""
    boxes = list(index["zones"]["rim"]["also"].values())
    mines = [index["contested"]["set"], *(layer["mine"]["set"] for layer in index["layers"])]
    held = [_keys(decode_set((directory / entry["file"]).read_bytes())[2]) for entry in mines]
    held += [_keys(np.array(rack["positions"], dtype=np.int64).reshape(-1, 3)) for rack in index["racks"].values()]
    crops = {name: decode_set((directory / farm_file(name)).read_bytes())[2].astype(np.int64) for name in FARMS}
    problems: list[str] = []
    for name, points in crops.items():
        outside = [tuple(int(c) for c in p) for p in points if not any(_within(box, list(p), list(p)) for box in boxes)]
        if outside:
            problems.append(f"{name}: {len(outside)} plants lie outside the rim zone, first at {outside[0]}")
        taken = np.concatenate([*held, *(_keys(rows) for other, rows in crops.items() if other != name)])
        if np.isin(_keys(points), taken).any() or np.isin(_keys(points - np.array([0, 1, 0])), taken).any():
            problems.append(f"{name}: a plant or its farmland lies on a position of a layer mine, the contested mine, a log rack or another crop")
    return problems


def _box(low: list[int], high: list[int], origin: Vec) -> dict[str, list[int]]:
    return {"min": _w(low, origin), "max": _w(high, origin)}


def _set(files: dict[str, bytes], name: str) -> dict[str, Any]:
    return {"file": name, "count": HEADER.unpack_from(files[name])[7], "sha256": hashlib.sha256(files[name]).hexdigest()}


def _layers(routes: dict[str, Any], origin: Vec, files: dict[str, bytes]) -> list[dict[str, Any]]:
    layers = []
    for terrace, mine in zip(routes["terraces"], mines(routes)[:14], strict=True):
        k, y = terrace["layer"], [mine.low[1] + origin[1], mine.low[1] + mine.size[1] - 1 + origin[1]]
        shape = {"kind": "deck", "r_t": list(mine.tower)} if k < 14 else {"kind": "floor_ring", "r_t_min": mine.tower[0], "r_max": mine.pit_max}
        layers.append({
            "layer": k, "terrace_y": terrace["surface_y"] + origin[1], "stand_y": terrace["stand_y"] + origin[1], "wall_radius": terrace["wall_radius"],
            "walkway_r": terrace["walkway_r"], "mine": {**shape, "y": y, "set": _set(files, mine.file)},
        })
    return layers


def _decks(routes: dict[str, Any], origin: Vec) -> list[dict[str, Any]]:
    return [
        {
            "deck": d["deck"], "outer_radius": d["outer_radius"], "walkway_r_t": d["walkway_r"], "floor_y": [y + origin[1] for y in d["floor_y"]],
            "surface_y": d["surface_y"] + origin[1], "pillars": [[p["centre"][0] + origin[0], p["centre"][2] + origin[2]] for p in d["pillars"]],
            "bed_stair_tops": [_w(s["local"], origin) for s in d["bed_stairs_top_step"]], "bridges": d["bridges"],
        }
        for d in routes["decks"]
    ]


def _band(stairway: str, reach: int, y: tuple[int, int]) -> tuple[list[int], list[int]]:
    axis, sign = BANDS[stairway]
    along = (0, reach) if sign > 0 else (-reach, 0)
    if axis == "z":
        return [-HALF_BAND, y[0], along[0]], [HALF_BAND, y[1], along[1]]
    return [along[0], y[0], -HALF_BAND], [along[1], y[1], HALF_BAND]


def transit_regions(routes: dict[str, Any], layout: dict[str, Any], origin: Vec) -> list[dict[str, Any]]:
    """Each stairway's flights and balconies, the odd decks' landings, the gate hall and its arches.

    A flight or balcony is a band box plus ``r``, an inclusive range of the pit radius
    ``sqrt((x - ox)^2 + (z - oz)^2)`` over integer block x and z. A flight's lower bound is its terrace's wall radius,
    so it never covers a bridge strip or the open pit in front of its bay; the upper bound is the rim's outer edge.
    A region without ``r`` is the box alone.
    """
    terrace_y = {t["layer"]: t["surface_y"] for t in routes["terraces"]}
    terrace_y[0] = routes["rim"]["walkway_y"]
    walls = {t["layer"]: t["wall_radius"] for t in routes["terraces"]}
    reach = routes["rim"]["walkway_r"][1]
    out: list[dict[str, Any]] = []
    for stairway in BANDS:
        for k in range(1, 15):
            low, high = _band(stairway, reach, (terrace_y[k], terrace_y[k - 1] + 3))
            out.append({"name": f"flight_{stairway}_{k:02d}", "kind": "flight", **_box(low, high, origin), "r": [walls[k], reach]})
            if k < 14:
                low, high = _band(stairway, reach, (terrace_y[k], terrace_y[k] + 3))
                out.append({"name": f"balcony_{stairway}_{k:02d}", "kind": "balcony", **_box(low, high, origin), "r": [walls[k] - 7, walls[k]]})
    for bridge in routes["bridges"]:
        if bridge["layer"] % 2 and bridge["bearing"] in BANDS:
            landing = bridge["landing"]
            out.append({"name": landing["name"], "kind": "landing", **_box(landing["box_min"], landing["box_max"], origin)})
    return out + [{"name": n, "kind": "gate", **_box(b["min"], b["max"], origin)} for n, b in layout["transit"].items()]


def zones(routes: dict[str, Any], layout: dict[str, Any], origin: Vec) -> dict[str, dict[str, Any]]:
    """The regions ``PLACES`` must lie in. ``r`` is an inclusive range of the pit radius, as for a transit flight.

    The ``rim`` zone's ``also`` holds the boxes of ``layout["rim_sites"]``, builds that stand beside the rim ring and
    are always safe with it. A site's own bounds may reach below the rim floor, where the pit's first layer is not
    safe in a riot, so each box starts at the rim floor, the same height as the ring.
    """
    rim, deck = routes["rim"], routes["terraces"][0]
    reach, wall, ring = rim["walkway_r"][1], deck["wall_radius"], rim["walkway_r"]
    top, floor = rim["walkway_y"], deck["surface_y"]
    hall, arches = layout["transit"]["gate_hall"], layout["transit"]
    terrace = next(t for t in routes["terraces"] if t["layer"] == BALCONY_LAYER)
    low, high = _band("south", reach, (terrace["surface_y"], terrace["surface_y"] + 3))
    sites = {n: _box([b["min"][0], top, b["min"][2]], b["max"], origin) for n, b in layout["rim_sites"].items()}
    return {
        "gate_hall": _box(hall["min"], hall["max"], origin),
        "gate_arch_west": _box(arches["gate_arch_west"]["min"], arches["gate_arch_west"]["max"], origin),
        "gate_arch_east": _box(arches["gate_arch_east"]["min"], arches["gate_arch_east"]["max"], origin),
        "rim": {**_box([-reach, top, -reach], [reach, top + RIM_HEIGHT, reach], origin), "r": list(ring), "also": sites},
        "rim_south": {**_box([-HALF_BAND, top, 0], [HALF_BAND, top + RIM_HEIGHT, reach], origin), "r": list(ring)},
        "balcony_south_12": {**_box(low, high, origin), "r": [terrace["wall_radius"] - 7, terrace["wall_radius"]]},
        "deck_1": {**_box([-wall, floor, -wall], [wall, floor + DECK_HEIGHT, wall], origin), "r": [0, wall]},
    }


def _extent(index: dict[str, Any], section: str, name: str) -> tuple[list[int], list[int]] | None:
    if section == "landings":
        found = next((b["landing"] for b in index["bridges"] if b["landing"]["name"] == name), None)
    elif section == "racks":
        found = index.get(section, {}).get(name, {}).get("point")
    else:
        found = index.get(section, {}).get(name)
    if found is None:
        return None
    return (found, found) if section in ("points", "racks") else (found["min"], found["max"])


def _radii(low: list[int], high: list[int], origin: list[int]) -> tuple[float, float]:
    """Nearest and farthest pit radius of the x and z rectangle between ``low`` and ``high``."""
    xs, zs = (range(low[i] - origin[i], high[i] - origin[i] + 1) for i in (0, 2))
    near = math.hypot(min(xs, key=abs), min(zs, key=abs))
    far = math.hypot(max(abs(xs[0]), abs(xs[-1])), max(abs(zs[0]), abs(zs[-1])))
    return near, far


def _within(box: dict[str, Any], low: list[int], high: list[int]) -> bool:
    return all(box["min"][i] <= low[i] and high[i] <= box["max"][i] for i in range(3))


def _in_ring(zone: dict[str, Any], low: list[int], high: list[int], origin: list[int]) -> bool:
    if "r" not in zone:
        return True
    near, far = _radii(low, high, origin)
    return zone["r"][0] <= near and far <= zone["r"][1]


def place_problems(index: dict[str, Any]) -> list[str]:
    """Every place in ``PLACES`` the index lacks or puts outside its zone; empty when none."""
    problems: list[str] = []
    for section, name, zone_name in PLACES:
        extent = _extent(index, section, name)
        if extent is None:
            problems.append(f"{section}.{name}: not in the index")
            continue
        zone = index.get("zones", {}).get(zone_name)
        if zone is None:
            problems.append(f"{section}.{name}: the index has no zone {zone_name}")
            continue
        low, high = extent
        held = _within(zone, low, high) and _in_ring(zone, low, high, index["origin"])
        held = held or any(_within(box, low, high) for box in zone.get("also", {}).values())
        if not held:
            problems.append(f"{section}.{name} {low}..{high} lies outside zone {zone_name}")
    return problems


def count_blocks(path: Path, names: tuple[str, ...]) -> dict[str, int]:
    """How many cells of the structure, in either layer, hold each of ``names``."""
    with open_structure(path) as stream:
        structure = read_structure(stream, _drain)
    wanted = {name: [i for i, state in enumerate(structure.palette) if state.name == name] for name in names}
    totals = dict.fromkeys(names, 0)

    def collect(_layer: int, chunks: Any) -> None:
        for _, chunk in chunks:
            for name, ids in wanted.items():
                if ids:
                    totals[name] += int(np.isin(chunk, ids).sum())

    with open_structure(path) as stream:
        read_structure(stream, collect)
    return totals


def level_blocks(root: Path, names: tuple[str, ...], pit: Path) -> dict[str, int]:
    """Blocks of ``names`` the pit level's own fill steps write on top of the structure."""
    totals = dict.fromkeys(names, 0)
    for step in read_json(root / "levels" / "pit.json")["steps"]:
        spec = read_json(root / step["spec"])
        if step["build"] == "fill_box":
            for one in spec.get("fills", [spec]):
                name = one.get("block", "").split("[")[0]
                if name in totals:
                    low, high = one["bounds"]["min"], one["bounds"]["max"]
                    totals[name] += math.prod(h - m + 1 for m, h in zip(low, high, strict=True))
        elif step["build"] == "fill_sets" and spec.get("block", "").split("[")[0] in totals:
            totals[spec["block"].split("[")[0]] += sum(HEADER.unpack_from((pit / set_name(k)).read_bytes())[7] for k in spec["layers"])
    return totals


def ore_problems(source: Path = SOURCE_DIR, root: Path = ROOT, pit: Path = OUT_DIR) -> list[str]:
    """One line per rare-ore block name the pit build holds; empty when it holds none."""
    found = count_blocks(source / STRUCTURE, ORES)
    for name, count in level_blocks(root, ORES, pit).items():
        found[name] += count
    return [f"{name}: {count} in the pit build, spec 035 reserves it for minted ore" for name, count in found.items() if count]


def index_document(
    source: Path, layout: dict[str, Any], world_index: dict[str, Any], origin: Vec, files: dict[str, bytes], gate: ArchSpec,
    racks: dict[str, dict[str, Any]], blocks: Blocks,
) -> dict[str, Any]:
    routes, handoff = (read_json(source / n) for n in ("routes.json", "cells.json"))
    cells = [{**{k: c[k] for k in ("id", "layer", "row", "number", "faces")}, **{k: _w(c[k], origin) for k in POSITIONS}} for c in handoff["cells"]]
    ladders = [{"layer": d["layer"], "x": d["x"] + origin[0], "z": d["z"] + origin[2], "y_from": d["y_from"] + origin[1], "y_to": d["y_to"] + origin[1], "facing": d["facing"]} for d in handoff["ladders"]]
    stairs = [{"stair": s["stair"], "layer": s["layer"], "top": _w(s["top_landing"], origin), "bottom": _w(s["bottom_landing"], origin)} for s in routes["stairs"]]
    bridges = [
        {
            "name": b["name"], "deck": b["layer"], "bearing": b["bearing"], "tower_end": _w(b["tower_end"], origin), "terrace_end": _w(b["terrace_end"], origin),
            "deck_y": b["deck_y"] + origin[1], "width": b["width"], "walk_width": b["walk_width"],
            "landing": {"name": b["landing"]["name"], **_box(b["landing"]["box_min"], b["landing"]["box_max"], origin)},
        }
        for b in routes["bridges"]
    ]
    floor, cylinder = routes["pit_floor"], routes["contested_mine"]
    hall, ring, tower = floor["hall"], floor["layer14_ring"], routes["decks"][0]["centre"]
    margin = layout["lumber_exit_margin"]
    doorways = {n: {"world": d["world"], **_box(d["min"], d["max"], origin)} for n, d in layout["doorways"].items()}
    for yard in ("lumber", "quarry", "farm"):
        spawn = next(p for p in world_index["locations"] if p["name"] == f"{yard}_spawn" and p["world"] == yard)["pos"]
        doorways[f"{yard}_exit"] = {
            "world": yard, "min": [spawn[0] - margin, spawn[1], spawn[2] - margin], "max": [spawn[0] + margin, spawn[1] + 2, spawn[2] + margin],
        }
    doorways["plots_exit"] = {"world": gate.world, **gate.exit_box().to_json()}
    transit = transit_regions(routes, layout, origin)
    counts = {"layers": 14, "decks": len(routes["decks"]), "cells": len(cells), "ladders": len(ladders), "stairs": len(stairs), "bridges": len(bridges), "transit": len(transit)}
    return {
        "format": 2,
        "origin": list(origin),
        "centres": {"pit": [origin[0], origin[2]], "tower": [tower[0] + origin[0], tower[1] + origin[2]]},
        "build_box": _box(routes["build_box_local"]["min"], routes["build_box_local"]["max"], origin),
        "counts": counts,
        "layers": _layers(routes, origin, files), "decks": _decks(routes, origin), "cells": cells, "ladders": ladders, "stairs": stairs,
        "gallery_stairs": gallery_stairs(blocks, _layers(routes, origin, files), cells, ladders), "transit": transit,
        "gate": {n: _box(b["min"], b["max"], origin) for n, b in layout["gate"].items()},
        "bridges": bridges,
        "floor": {
            "surface_y": floor["surface_y"] + origin[1], "wall_walkway_r": floor["wall_walkway_r"],
            "ring": {"r_t_min": ring["r"][0], "r_max": ring["r"][1], "y": [y + origin[1] for y in ring["y"]], "blocks": ring["blocks"]},
            "causeways": [{"name": n, "width": c["width"], "from_r": c["from_r"], "to_r": c["to_r"], "y": c["y"] + origin[1]} for n, c in floor["causeways"].items()],
        },
        "hall": {"r_t_max": hall["radius"], "y": [cylinder["y"][0] + origin[1], hall["ceiling_y"] + origin[1] - 1]},
        "contested": {
            "centre": [cylinder["centre"][0] + origin[0], cylinder["centre"][1] + origin[2]], "radius": cylinder["radius"],
            "y": [y + origin[1] for y in cylinder["y"]], "set": _set(files, CONTESTED),
        },
        "racks": racks,
        "farms": {n: {"set": _set(files, farm_file(n))} for n in FARMS},
        "warps": {n: {"pos": _w(w["local"], origin), "yaw": w["yaw"]} for n, w in routes["warps"].items()},
        "doorways": doorways,
        "points": {n: _w(p, origin) for n, p in layout["points"].items()},
        "zones": zones(routes, layout, origin),
    }


def build_files(source: Path = SOURCE_DIR, root: Path = ROOT) -> dict[str, bytes]:
    spec = StructureSpec.from_dict(read_json(root / "specs" / "pit_structure.json"))
    routes = read_json(source / "routes.json")
    files = split_mines(placeholder_positions(source / STRUCTURE, spec), routes, spec.origin)
    layout = read_json(root / "specs" / "pit_index.json")
    racks = rack_entries(layout, read_json(root / layout["racks"]["spec"]), spec.origin)
    files.update(farm_files(layout, read_json(root / layout["farms"]["spec"])))
    gate = ArchSpec.from_dict(read_json(root / "specs" / "plots_gate.json"))
    document = index_document(source, layout, read_json(root / "world_index.json"), spec.origin, files, gate, racks, layer_blocks(source / STRUCTURE, spec))
    files[INDEX] = (json.dumps(document, separators=(",", ":")) + "\n").encode("utf-8")
    files[MANIFEST] = "".join(f"{hashlib.sha256(files[n]).hexdigest()}  {n}\n" for n in sorted(files)).encode("utf-8")
    return files


def verify(directory: Path, source: Path = SOURCE_DIR) -> list[str]:
    """Every way ``directory`` differs from its own manifest, the index and routes.json; empty when none."""
    problems: list[str] = []
    manifest = (directory / MANIFEST).read_text(encoding="utf-8") if (directory / MANIFEST).is_file() else ""
    named: dict[str, str] = {}
    for line in manifest.splitlines():
        digest, separator, name = line.partition("  ")
        if separator:
            named[name] = digest
        else:
            problems.append(f"{MANIFEST}: malformed line {line!r}")
    wanted = mines(read_json(source / "routes.json"))
    for name in [INDEX, *(mine.file for mine in wanted), *map(farm_file, FARMS)]:
        path = directory / name
        got = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else "missing"
        if named.get(name) != got:
            problems.append(f"{name}: sha256 {got}, {MANIFEST} names {named.get(name)}")
    if problems:
        return problems
    index = json.loads((directory / INDEX).read_text(encoding="utf-8"))
    problems += place_problems(index)
    entries = [*(layer["mine"]["set"] for layer in index["layers"]), index["contested"]["set"]]
    for mine, entry in zip(wanted, entries, strict=True):
        try:
            count = len(decode_set((directory / entry["file"]).read_bytes())[2])
        except PitIndexError as exc:
            problems.append(f"{entry['file']}: {exc}")
            continue
        if hashlib.sha256((directory / entry["file"]).read_bytes()).hexdigest() != entry["sha256"]:
            problems.append(f"{entry['file']}: sha256 differs from the one {INDEX} names")
        if not count == entry["count"] == mine.count:
            problems.append(f"{mine.label}: set {count}, index {entry['count']}, routes.json {mine.count}")
    problems += rack_problems(index, directory, wanted)
    problems += farm_set_problems(index, directory)
    if not problems:
        problems += farm_problems(directory, index)
    return problems


def farm_set_problems(index: dict[str, Any], directory: Path) -> list[str]:
    """Every way the index's ``farms`` are not the three crop sets its files hold: the list, or an entry that is not its file's."""
    farms = index.get("farms", {})
    if list(farms) != list(FARMS):
        return [f"{INDEX}: farms are {list(farms)}, expected {list(FARMS)}"]
    problems: list[str] = []
    for name, farm in farms.items():
        try:
            body = (directory / farm_file(name)).read_bytes()
            entry = {"file": farm_file(name), "count": len(decode_set(body)[2]), "sha256": hashlib.sha256(body).hexdigest()}
        except (OSError, PitIndexError) as exc:
            problems.append(f"{farm_file(name)}: {exc}")
            continue
        if farm["set"] != entry:
            problems.append(f"{name}: the index holds {farm['set']}, its file is {entry}")
    return problems


def rack_problems(index: dict[str, Any], directory: Path, wanted: list[Mine]) -> list[str]:
    """Every way the index's ``racks`` are not the four lists: a count that differs from its list, a position twice, or one a mine set or another rack holds."""
    racks = index.get("racks", {})
    if list(racks) != list(RACKS):
        return [f"{INDEX}: racks are {list(racks)}, expected {list(RACKS)}"]
    taken: dict[Vec, str] = {}
    for mine in wanted:
        try:
            cells = decode_set((directory / mine.file).read_bytes())[2]
        except (PitIndexError, OSError):
            continue
        taken.update({(int(x), int(y), int(z)): mine.label for x, y, z in cells})
    problems: list[str] = []
    for name, rack in racks.items():
        listed = rack.get("positions")
        if not isinstance(listed, list) or any(not isinstance(p, list) or len(p) != 3 or not all(type(v) is int for v in p) for p in listed):
            problems.append(f"{name}: positions are not a list of integer triples")
            continue
        cells = [(p[0], p[1], p[2]) for p in listed]
        if not cells or rack.get("count") != len(cells):
            problems.append(f"{name}: count {rack.get('count')}, lists {len(cells)}")
        if len(set(cells)) != len(cells):
            problems.append(f"{name}: lists a position twice")
        shared = {cell: taken[cell] for cell in set(cells) if cell in taken}
        problems += [f"{name}: {cell} is also in {owner}" for cell, owner in sorted(shared.items())]
        taken.update(dict.fromkeys(cells, name))
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="designer.pit_index")
    parser.add_argument("mode", choices=("write", "check"))
    args = parser.parse_args(argv)
    files = build_files()
    problems: list[str] = []
    if args.mode == "write":
        for name, data in files.items():
            (OUT_DIR / name).parent.mkdir(parents=True, exist_ok=True)
            (OUT_DIR / name).write_bytes(data)
    else:
        problems = [f"{name} differs from the structure it is built from" for name, data in files.items() if not (OUT_DIR / name).is_file() or (OUT_DIR / name).read_bytes() != data]
    problems += verify(OUT_DIR)
    problems += ore_problems()
    for problem in problems:
        print(f"::error::{problem}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
