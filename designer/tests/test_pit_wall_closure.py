"""The last ways out of the prison: nine stone bricks over the south wall and 24 fences on the crane huts (riftal-infra#1746)."""

from __future__ import annotations

import hashlib

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, FARMS, OUT_DIR, decode_set, farm_file, set_name
from designer.region import Bounds, Region
from tests.test_pit_steps import Pos, built, cells_of

WALL, FENCES = "specs/pit_south_wall_closure.json", "specs/pit_rim_crane_fences.json"
FENCES_SHA256 = "0be4c6049d3bb9945753823796a5a0ea1f7ed7b6f4840230a439e190bf8c6362"
BRICKS = "minecraft:stone_bricks"
FENCE = "minecraft:dark_oak_fence[minecraft:connection_east={},minecraft:connection_north={},minecraft:connection_south={},minecraft:connection_west={}]"
ALONG_Z, ALONG_X = FENCE.format("false", "true", "true", "false"), FENCE.format("true", "false", "false", "true")

WALL_CELLS = {(-42, y, 127) for y in range(228, 233)} | {(-42, y, z) for y in (231, 232) for z in (128, 129)}
# One 2 x 2 face of fence on each of six crane feet: the west, east and south huts, each in the two rows of its pair.
FENCE_BOXES = [
    (((-127, 230, -39), (-127, 231, -38)), ALONG_Z),
    (((127, 230, 34), (127, 231, 35)), ALONG_Z),
    (((32, 230, 124), (32, 231, 125)), ALONG_Z),
    (((-26, 230, -127), (-25, 231, -127)), ALONG_X),
    (((-125, 230, -40), (-124, 231, -40)), ALONG_X),
    (((29, 230, 127), (30, 231, 127)), ALONG_X),
]
FENCE_CELLS = {pos: block for (low, high), block in FENCE_BOXES for pos in cells_of(Bounds(low, high))}
BOTH = {**dict.fromkeys(WALL_CELLS, BRICKS), **FENCE_CELLS}


def written(name: str) -> dict[Pos, str]:
    """Every cell a spec writes, by level position; a cell written twice fails."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(read_json(PROJECT_ROOT / name)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{name} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((WALL, FENCES))


def test_the_fence_spec_is_the_builders_file_byte_for_byte() -> None:
    assert hashlib.sha256((PROJECT_ROOT / FENCES).read_bytes()).hexdigest() == FENCES_SHA256


def test_the_wall_spec_is_nine_stone_bricks_into_air_in_two_fills() -> None:
    spec = read_json(PROJECT_ROOT / WALL)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert [Bounds.from_json(one["bounds"]) for one in fills.boxes(spec)] == [Bounds((-42, 228, 127), (-42, 232, 127)), Bounds((-42, 231, 128), (-42, 232, 129))]
    assert written(WALL) == dict.fromkeys(WALL_CELLS, BRICKS)
    assert len(WALL_CELLS) == 9


def test_the_fence_spec_is_24_dark_oak_fences_into_air_in_six_fills_and_clears_nothing() -> None:
    spec = read_json(PROJECT_ROOT / FENCES)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert len(fills.boxes(spec)) == 6
    assert written(FENCES) == FENCE_CELLS
    assert len(FENCE_CELLS) == 24


def test_the_recipe_runs_both_right_after_the_furnaces_and_the_read_back_expects_them_in_that_order() -> None:
    steps = load_recipe("pit").steps
    specs = [s.spec for s in steps]
    after = specs.index("specs/pit_furnaces.json")
    assert specs[after : after + 3] == ["specs/pit_furnaces.json", WALL, FENCES]
    assert all(steps[specs.index(name)].build == "fill_box" and specs.count(name) == 1 for name in (WALL, FENCES))
    assert steps[-1].build == "fill_sets"
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    added = args["additions"].index("specs/pit_furnaces.json")
    assert args["additions"][added : added + 3] == ["specs/pit_furnaces.json", WALL, FENCES]
    assert WALL not in args["removals"] and FENCES not in args["removals"]


def test_no_cell_lies_in_a_mine_set_the_contested_set_or_a_crop_set() -> None:
    cells = set(BOTH)
    for name in [*(set_name(layer) for layer in range(1, 15)), CONTESTED, *(farm_file(n) for n in FARMS)]:
        held = {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}
        assert not cells & held, name


def test_no_other_step_of_the_recipe_writes_or_clears_any_cell() -> None:
    cells = list(BOTH)
    for step in load_recipe("pit").steps:
        if step.build != "fill_box" or step.spec in (WALL, FENCES):
            continue
        for one in fills.boxes(read_json(PROJECT_ROOT / step.spec)):
            box = Bounds.from_json(one["bounds"])
            assert not [pos for pos in cells if box.contains(pos)], step.spec


def test_every_cell_is_air_before_the_steps_and_holds_its_block_after(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for pos, block in BOTH.items():
        assert before.get(*pos) == AIR, pos
        assert after.get(*pos) == block, pos


def test_the_steps_change_only_the_cells_they_write(levels: tuple[Region, Region]) -> None:
    before, after = levels
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(BOTH)
