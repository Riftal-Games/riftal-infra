"""The first-layer landings open to their walkways and each mine flight is walked up with no jump (riftal-infra#1724)."""

from __future__ import annotations

from itertools import product

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR, base_name
from designer.config import PROJECT_ROOT
from designer.pit_census import read_json
from designer.pit_index import OUT_DIR, decode_set, set_name
from designer.region import Bounds, Region
from designer.verify import path_exists, walk_edges
from designer.world_index import WorldIndex
from tests.test_pit_mine1 import written as mine1_written
from tests.test_pit_steps import CONTEXT, Pos, built, cells_of

CLEAR, WAYS = "specs/pit_ways_clear.json", "specs/pit_ways.json"
LIGHT = "minecraft:shroomlight"
# The way a stair of each ``weirdo_direction`` rises, as x and z.
RISE = ((1, 0), (-1, 0), (0, 1), (0, -1))
FULL = ([2] * 4, [2] * 4)


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, WAYS))


def mined() -> set[Pos]:
    """Every cell of the fourteen mine sets."""
    sets = (decode_set((OUT_DIR / set_name(layer)).read_bytes())[2] for layer in range(1, 15))
    return {(int(x), int(y), int(z)) for points in sets for x, y, z in points}


def rise(name: str) -> tuple[int, int]:
    return RISE[int(name.split("weirdo_direction=")[1].rstrip("]"))]


def step(top: Pos, along: tuple[int, int], k: int, up: int) -> Pos:
    return (top[0] + k * along[0], top[1] + up, top[2] + k * along[1])


def lane_tops(level: Region) -> list[Pos]:
    """The top stair of each lane of each flight that ends on fixed ground: three of eight flights on each
    of thirteen decks, and three of four flights of the floor ring. The ring's other four end on its own mine.
    """
    decks = read_json(OUT_DIR / "pit_index.json")["decks"]
    tops = []
    for x, y, z in (tuple(p) for deck in decks for p in deck["bed_stair_tops"]):
        name = level.get(x, y, z)
        dx, dz = rise(name)
        across = [(x + o * abs(dz), y, z + o * abs(dx)) for o in range(-2, 3)]
        tops += [cell for cell in across if level.get(*cell) == name]
    assert len(tops) == 13 * 8 * 3
    ring, ground = mined(), read_json(OUT_DIR / "pit_index.json")["layers"][13]["mine"]["y"][1]
    # The half steps of specs/pit_mine1.json are stairs in the hall, not a flight that ends on fixed ground.
    half_steps = mine1_written()
    for x, z in product(range(-42, 43), repeat=2):
        cell = (x, ground - 1, z)
        name = level.get(*cell)
        if "_stairs[" in name and cell not in half_steps and step(cell, rise(name), 1, 1) not in ring:
            tops.append(cell)
    assert len(tops) == 13 * 8 * 3 + 4 * 3
    return tops


def test_each_landing_and_mine_is_walked_out_of_only_with_the_new_ways(levels: tuple[Region, Region]) -> None:
    before, after = levels
    routes = [c for c in checks_mod.load_checks() if c.id.startswith(("pit_walk_landing_", "pit_walk_mine_"))]
    expected = {f"pit_walk_landing_{side}" for side in ("south", "north", "east", "west")}
    expected |= {f"pit_walk_mine_{layer:02d}" for layer in range(1, 15)}
    assert {c.id for c in routes} == expected and all(c.args["jump"] is False and c.zone == "pit" for c in routes)
    index = WorldIndex.load()

    def failed(region: Region) -> dict[str, str]:
        ctx = checks_mod.RunContext({"pit": region})
        results = [checks_mod.run_one(ctx, index, c) for c in routes]
        return {r.id: r.detail for r in results if not r.ok}

    assert failed(after) == {}
    assert set(failed(before)) == expected


def test_every_lane_of_every_flight_is_walked_up_only_with_the_new_stair(levels: tuple[Region, Region]) -> None:
    before, after = levels
    stuck, walked = [], []
    for top in lane_tops(before):
        along = rise(before.get(*top))
        a, b = step(top, along, -4, -3), step(top, along, 2, 2)
        low, high = step(top, along, -5, -5), step(top, along, 3, 5)
        corridor = Bounds(tuple(map(min, low, high)), tuple(map(max, low, high)))
        lane = dict(corridor=corridor, snap_radius=0, jump=False)
        if not path_exists(after, a, b, **lane).ok:
            stuck.append(top)
        if path_exists(before, a, b, **lane).ok:
            walked.append(top)
    assert stuck == []
    assert walked == []


def test_the_top_of_each_flight_is_its_own_stair_and_no_mine_block_or_light_is_lost(levels: tuple[Region, Region]) -> None:
    before, after = levels
    cleared = {pos for box in fills.clearances([read_json(PROJECT_ROOT / CLEAR)]) for pos in cells_of(box)}
    written = {pos for box in fills.boxes(read_json(PROJECT_ROOT / WAYS)) for pos in cells_of(Bounds.from_json(box["bounds"]))}
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    changed = {(int(x) + CONTEXT.min[0], int(y) + CONTEXT.min[1], int(z) + CONTEXT.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == cleared and written <= cleared
    assert cleared & mined() == set()
    opened = cleared - written
    assert len(opened) == 4 * 2
    assert all(base_name(before.get(*p)) == "stone_brick_wall" and after.get(*p) == AIR for p in opened)
    stairs = set()
    for top in lane_tops(before):
        ahead = step(top, rise(before.get(*top)), 1, 1)
        stairs.add(ahead)
        assert walk_edges(before.get(*ahead)) == FULL and after.get(*ahead) == before.get(*top), ahead
        assert after.get(ahead[0], ahead[1] + 1, ahead[2]) == AIR, ahead
    lit = {p for p in changed if before.get(*p) == LIGHT}
    moved = {p for p in changed if after.get(*p) == LIGHT}
    assert lit <= stairs and len(lit) == len(moved) == 9 * 8 + 4
    # What is left are the four wall ends beside the openings, and the lights one block further on.
    ends = written - stairs - moved
    assert len(ends) == 4 and all("wall_post_bit=true" in after.get(*p) for p in ends)


def test_no_new_way_is_in_a_cell_or_at_a_named_place() -> None:
    index = read_json(OUT_DIR / "pit_index.json")
    touched = {pos for box in fills.clearances([read_json(PROJECT_ROOT / CLEAR)]) for pos in cells_of(box)}
    named = {tuple(p) for p in index["points"].values()} | {tuple(w["pos"]) for w in index["warps"].values()}
    assert touched & named == set()
    for cell in index["cells"]:
        low, high = cell["interior_min"], cell["interior_max"]
        room = Bounds((low[0] - 1, low[1] - 1, low[2] - 1), (high[0] + 1, high[1] + 1, high[2] + 1))
        assert not any(room.contains(pos) for pos in touched), cell["id"]


def test_the_read_back_expects_the_new_ways() -> None:
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert CLEAR in args["removals"] and WAYS in args["additions"]
