"""The furnace, anvil and enchanting table station in the pit's gate hall (riftal-infra#1120, pit plan 15.2 P3)."""

from __future__ import annotations

import json
from itertools import product

import numpy as np

from designer import checks as checks_mod
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.pit_handoff import expected_blocks, source_cells
from designer.pit_index import OUT_DIR, decode_set, set_name
from designer.region import Bounds
from designer.structure import StructureSpec
from designer.world_index import WorldIndex

Pos = tuple[int, int, int]
TABLE, SHELF = "minecraft:enchanting_table", "minecraft:bookshelf"
MAX_POWER = 15
SPECS = sorted((PROJECT_ROOT / "specs").glob("pit_station_*.json"))


def committed() -> dict[Pos, str]:
    """Every block the station specs write, by world position."""
    placed: dict[Pos, str] = {}
    for path in SPECS:
        spec = json.loads(path.read_text(encoding="utf-8"))
        box = Bounds.from_json(spec["bounds"])
        for pos in product(*(range(lo, hi + 1) for lo, hi in zip(box.min, box.max, strict=True))):
            assert pos not in placed, f"{path.name} writes {pos} twice"
            placed[pos] = spec["block"]
    return placed


def bookshelves_seen(blocks: dict[Pos, str], table: Pos) -> int:
    """EnchantingHelper::countBookshelves: a ring at distance 2 whose two cells between it and the table are air."""
    count = 0
    for dx, dz in product(range(-2, 3), repeat=2):
        if abs(dx) != 2 and abs(dz) != 2:
            continue
        gap = (max(min(dx, 1), -1), max(min(dz, 1), -1))
        if any((table[0] + gap[0], table[1] + dy, table[2] + gap[1]) in blocks for dy in (0, 1)):
            continue
        count += sum(blocks.get((table[0] + dx, table[1] + dy, table[2] + dz)) == SHELF for dy in (0, 1))
        if count >= MAX_POWER:
            return MAX_POWER
    return count


def the_table(blocks: dict[Pos, str]) -> Pos:
    (table,) = [pos for pos, name in blocks.items() if name == TABLE]
    return table


def pit_index() -> dict:
    return json.loads((OUT_DIR / "pit_index.json").read_text(encoding="utf-8"))


def test_the_table_sees_15_bookshelves() -> None:
    blocks = committed()
    assert sum(name == SHELF for name in blocks.values()) == MAX_POWER
    assert bookshelves_seen(blocks, the_table(blocks)) == MAX_POWER


def test_a_shelf_short_of_15_a_shelf_out_of_the_ring_and_a_blocked_gap_are_each_seen() -> None:
    blocks = committed()
    table = the_table(blocks)
    shelf = next(pos for pos, name in blocks.items() if name == SHELF)
    assert bookshelves_seen({p: n for p, n in blocks.items() if p != shelf}, table) == MAX_POWER - 1
    far = {**{p: n for p, n in blocks.items() if p != shelf}, (shelf[0] + 1, shelf[1], shelf[2]): SHELF}
    assert bookshelves_seen(far, table) == MAX_POWER - 1
    gap = (table[0] + 1, table[1], table[2])
    assert bookshelves_seen({**blocks, gap: "minecraft:stone"}, table) < MAX_POWER


def test_every_station_block_lies_outside_every_declared_interior() -> None:
    blocks = committed()
    boxes = {}
    for name in [set_name(n) for n in range(1, 15)] + ["mine_sets/contested.bin"]:
        origin, size, _ = decode_set((OUT_DIR / name).read_bytes())
        boxes[name] = Bounds(origin, tuple(o + s - 1 for o, s in zip(origin, size, strict=True)))
    assert len(boxes) == 15
    inside = sorted((pos, name) for pos in blocks for name, box in boxes.items() if box.contains(pos))
    assert inside == []
    regions = [r for r in WorldIndex.load().regions if r.world == "pit" and "mine" in r.tags]
    assert [r.name for r in regions if any(Bounds(r.min, r.max).contains(pos) for pos in blocks)] == []


def test_the_station_stands_in_the_gate_hall_on_the_floor_and_every_spec_replaces_air() -> None:
    blocks = committed()
    hall = Bounds.from_json(next(r for r in pit_index()["transit"] if r["name"] == "gate_hall"))
    assert all(hall.contains(pos) for pos in blocks)
    assert {json.loads(p.read_text(encoding="utf-8"))["replace"] for p in SPECS} == {"minecraft:air"}
    assert {json.loads(p.read_text(encoding="utf-8"))["world"] for p in SPECS} == {"pit"}
    floor = pit_index()["origin"][1] + 1
    assert min(y for _, y, _ in blocks) == floor + 1


def test_the_points_name_the_table_the_furnace_and_the_anvil_and_the_world_index_repeats_them() -> None:
    blocks = committed()
    points = pit_index()["points"]
    at = {name: next(pos for pos, block in blocks.items() if block.startswith(f"minecraft:{kind}")) for name, kind in (
        ("station_enchanting", "enchanting_table"), ("station_furnace", "furnace"), ("station_anvil", "anvil"),
    )}
    assert {name: points[name] for name in at} == {name: list(pos) for name, pos in at.items()}
    found = {loc.name: (loc.world, loc.pos, loc.tags) for loc in WorldIndex.load().locations if loc.name.startswith("station_")}
    assert found == {name: ("pit", pos, ["station"]) for name, pos in at.items()}


def test_the_level_recipe_builds_every_station_spec_and_the_read_back_expects_each() -> None:
    wanted = [f"specs/{p.name}" for p in SPECS]
    assert len(wanted) == 6
    built = [s.spec for s in load_recipe("pit").steps if s.build == "fill_box"]
    assert sorted(s for s in built if "pit_station_" in s) == wanted
    additions = next(c.args["additions"] for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert sorted(a for a in additions if "pit_station_" in a) == wanted



def the_source_around(blocks: dict[Pos, str]) -> tuple[Bounds, np.ndarray, dict[str, int]]:
    """The pinned source as the build cuts it, over the station's box grown by one cell on every side."""
    spec = StructureSpec.from_dict(read_json(PROJECT_ROOT / "specs" / "pit_structure.json"))
    axes = list(zip(*blocks, strict=True))
    box = Bounds(tuple(min(a) - 1 for a in axes), tuple(max(a) + 1 for a in axes))
    ids = {AIR: 0}
    return box, expected_blocks(source_cells(SOURCE_DIR / STRUCTURE, spec), box, ids), ids


def test_the_pinned_source_holds_air_at_every_station_cell_and_every_gap_cell_and_a_solid_block_under_each_station_block() -> None:
    blocks = committed()
    table = the_table(blocks)
    gaps = [(table[0] + dx, table[1] + dy, table[2] + dz) for dy in (0, 1) for dx, dz in ((0, -1), (1, -1), (1, 0), (1, 1))]
    box, source, ids = the_source_around(blocks)
    names = {i: n for n, i in ids.items()}

    def at(pos: Pos) -> str:
        return names[int(source[box.local(pos)])]

    assert sorted(set(gaps) & set(blocks)) == []
    assert {pos: at(pos) for pos in (*blocks, *gaps) if at(pos) != AIR} == {}
    floor = {(x, y - 1, z): at((x, y - 1, z)) for x, y, z in blocks if y == min(y for _, y, _ in blocks)}
    assert {pos: name for pos, name in floor.items() if name == AIR} == {}
    assert len(floor) == len({(x, z) for x, _, z in blocks})
