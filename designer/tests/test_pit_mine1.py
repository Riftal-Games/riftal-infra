"""The builder's mine 1 piece: its clear and its fills, run after the corner pay booths and before the guide line, then the stone sets (riftal-infra#1752)."""

from __future__ import annotations

import hashlib
import json
from collections import Counter
from typing import Any

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, MANIFEST, OUT_DIR, decode_set, set_name
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_racks_windows import OLD_SETS_SHA
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, SPEC = "specs/pit_mine1_clear.json", "specs/pit_mine1.json"
SHA256 = {
    CLEAR: "5068ec83e6fc34caae4649cd0f1bfff59ca9262ac50d45c6f556f566647fb74c",
    SPEC: "49bfaa6ae32a8afb3cbd5087bbaae8a9aceccee01b71f2a273274ec2bd69c518",
}
BOUNDS = Bounds((-36, -56, -36), (35, 217, 35))
# The builder's piece.json, which stays outside this repo: its 489 replaced cells with the block each holds in the
# recipe's level, as the sha256 of compact JSON in position order.
REPLACED_SHA = "9de01db53352bd73230ae8b9086b77145028cea618b5b17997a758f996b89a8e"
LAMP = "minecraft:shroomlight"
HEAP_AND_TUB = {"minecraft:coal_block": 12, "minecraft:raw_iron_block": 4, "minecraft:raw_copper_block": 4}
# The builder's twelve new walks from piece.json: (from, to, margin, length with the piece, whether it passes without it).
# The four contested-mine walks start at -55 over the rim where the builder's start at -58, which would put the check's box below the recipe's;
# the check snaps each start onto the stair tread at -56 under the rim, so the rim's half step is on the walk.
NEW_WALKS = {
    "pit_walk_mine1_bridge_east": ((60, 208, 0), (26, 208, 5), 24, 39.0, True),
    "pit_walk_mine1_past_east": ((34, 208, 10), (34, 208, -10), 24, 19.0, True),
    "pit_walk_contested_out_east": ((15, -55, 0), (25, -52, 0), 16, 12.0, False),
    "pit_walk_mine1_bridge_west": ((-60, 208, 0), (-26, 208, -5), 24, 39.0, True),
    "pit_walk_mine1_past_west": ((-35, 208, -10), (-35, 208, 10), 24, 19.0, True),
    "pit_walk_contested_out_west": ((-16, -55, 0), (-25, -52, 0), 16, 11.0, False),
    "pit_walk_mine1_bridge_south": ((0, 208, 60), (-5, 208, 26), 24, 39.0, True),
    "pit_walk_mine1_past_south": ((-10, 208, 34), (10, 208, 34), 24, 21.0, True),
    "pit_walk_contested_out_south": ((0, -55, 15), (0, -52, 25), 16, 12.0, False),
    "pit_walk_mine1_bridge_north": ((0, 208, -60), (5, 208, -26), 24, 39.0, True),
    "pit_walk_mine1_past_north": ((10, 208, -35), (-10, 208, -35), 24, 19.0, True),
    "pit_walk_contested_out_north": ((0, -55, -16), (0, -52, -25), 16, 11.0, False),
}


def spec(name: str) -> dict[str, Any]:
    return read_json(PROJECT_ROOT / name)


def written() -> dict[Pos, str]:
    """Every cell the spec writes, by level position; a cell written twice fails."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(spec(SPEC)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{SPEC} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def cleared() -> set[Pos]:
    """Every cell the clear empties; a cell cleared twice fails."""
    emptied: list[Pos] = [pos for box in fills.clearances([spec(CLEAR)]) for pos in cells_of(box)]
    assert len(emptied) == len(set(emptied)), f"{CLEAR} clears a cell twice"
    return set(emptied)


def mined() -> dict[str, set[Pos]]:
    names = [set_name(layer) for layer in range(1, 15)] + [CONTESTED]
    return {name: {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]} for name in names}


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, SPEC))


def walk(region: Region, check: checks_mod.CheckSpec) -> Any:
    return checks_mod.CHECK_RUNNERS["path_exists"](checks_mod.RunContext({"pit": region}), WorldIndex.load(), check.args)


def test_the_two_specs_are_the_builders_files_byte_for_byte() -> None:
    assert {n: hashlib.sha256((PROJECT_ROOT / n).read_bytes()).hexdigest() for n in SHA256} == SHA256


def test_it_replaces_air_with_725_blocks_in_591_fills_each_cell_written_once_inside_the_builders_bounds() -> None:
    piece = spec(SPEC)
    assert piece["world"] == "pit" and piece["replace"] == AIR
    assert len(fills.boxes(piece)) == 591
    placed = written()
    assert len(placed) == 725
    assert all(BOUNDS.contains(pos) for pos in placed)
    assert [min(p[i] for p in placed) for i in range(3)] == list(BOUNDS.min)
    assert [max(p[i] for p in placed) for i in range(3)] == list(BOUNDS.max)


def test_it_writes_the_builders_block_counts() -> None:
    counts = Counter(written().values())
    assert len(counts) == 26 and sum(counts.values()) == 725
    assert counts[LAMP] == 441
    assert {block: counts[block] for block in HEAP_AND_TUB} == HEAP_AND_TUB


def test_no_cell_is_in_a_layer_set_or_the_contested_set_and_the_fifteen_set_lines_are_unchanged() -> None:
    touched = set(written()) | cleared()
    sets = mined()
    assert len(sets) == 15 and all(sets.values())
    assert {name: len(touched & found) for name, found in sets.items() if touched & found} == {}
    lines = (OUT_DIR / MANIFEST).read_text(encoding="utf-8").splitlines()
    layers = [line for line in lines if "layer_" in line or "contested" in line]
    assert len(lines) == 19 and len(layers) == 15 and hashlib.sha256("\n".join(layers).encode()).hexdigest() == OLD_SETS_SHA


def test_the_cells_the_recipe_leaves_solid_are_the_489_the_builder_lists_and_the_other_236_are_air(levels: tuple[Region, Region]) -> None:
    before = levels[0]
    placed = written()
    solid = {pos: before.get(*pos) for pos in placed if before.get(*pos) != AIR}
    assert len(solid) == 489
    assert hashlib.sha256(json.dumps([[list(p), b] for p, b in sorted(solid.items())], separators=(",", ":")).encode()).hexdigest() == REPLACED_SHA
    assert sum(1 for pos in placed if before.get(*pos) == AIR) == 236


def test_the_clear_empties_exactly_those_489_cells_in_455_fills(levels: tuple[Region, Region]) -> None:
    before = levels[0]
    solid = {pos for pos in written() if before.get(*pos) != AIR}
    assert spec(CLEAR)["world"] == "pit" and len(fills.clearances([spec(CLEAR)])) == 455
    assert cleared() == solid and len(solid) == 489


def test_the_recipe_clears_then_writes_the_piece_after_the_prop_racks_and_the_read_back_expects_each() -> None:
    steps = load_recipe("pit").steps
    specs = [s.spec for s in steps]
    assert specs.count(CLEAR) == 1 and specs.count(SPEC) == 1
    at = specs.index(CLEAR)
    assert specs[at + 1] == SPEC and at > specs.index("specs/pit_prop_racks.json")
    assert all(s.build == "fill_box" for s in steps[at:-1]) and steps[-1].build == "fill_sets" and at + 1 < len(steps) - 1
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert CLEAR in args["removals"] and SPEC in args["additions"] and SPEC not in args["removals"] and CLEAR not in args["additions"]
    recipe_order = [s for s in specs if s in args["additions"]]
    rim, wayfinding = "specs/pit_south_rim.json", "specs/pit_wayfinding.json"
    recipe_order.remove(rim)
    recipe_order.insert(recipe_order.index(wayfinding), rim)
    assert recipe_order == args["additions"]
    assert [s for s in specs if s in args["removals"]] == args["removals"]


def test_every_written_cell_holds_its_block_after_the_step(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    assert {pos: after.get(*pos) for pos, block in written().items() if after.get(*pos) != block} == {}


def test_the_step_changes_only_the_cells_it_writes_or_clears(levels: tuple[Region, Region]) -> None:
    before, after = levels
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(written()) | cleared()


def test_every_pit_walk_passes_with_the_piece_and_none_is_longer_than_without_it(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    assert NEW_WALKS.keys() <= walks.keys()
    for name, check in walks.items():
        was, now = walk(before, check), walk(after, check)
        assert now.ok, (name, now.detail)
        if name not in NEW_WALKS or NEW_WALKS[name][4]:
            assert was.ok and now.length <= was.length, (name, was.detail)


def test_the_twelve_new_walks_are_the_builders_apart_from_the_start_height_and_the_four_out_of_the_contested_mine_need_the_half_steps(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    for name, (start, goal, margin, length, passes_without) in NEW_WALKS.items():
        args = walks[name].args
        assert args["jump"] is False and args["margin"] == margin
        assert tuple(map(int, args["from"].split(","))) == start and tuple(map(int, args["to"].split(","))) == goal
        assert walk(after, walks[name]).length == length, name
        assert walk(before, walks[name]).ok is passes_without, name


# The three cells of each contested-mine stair's rim that the piece turns into the half step.
RIMS = {
    "pit_walk_contested_out_east": [(16, -56, z) for z in range(-1, 2)],
    "pit_walk_contested_out_west": [(-17, -56, z) for z in range(-1, 2)],
    "pit_walk_contested_out_south": [(x, -56, 16) for x in range(-1, 2)],
    "pit_walk_contested_out_north": [(x, -56, -17) for x in range(-1, 2)],
}


@pytest.mark.parametrize("name", sorted(RIMS))
def test_each_contested_mine_walk_fails_when_its_rim_holds_the_block_it_held_before_the_piece(levels: tuple[Region, Region], name: str) -> None:
    before, after = levels
    check = next(c for c in checks_mod.load_checks() if c.id == name)
    piece = {pos: after.get(*pos) for pos in RIMS[name]}
    was = {pos: before.get(*pos) for pos in RIMS[name]}
    assert piece != was
    assert walk(after, check).ok
    try:
        for pos, block in was.items():
            after.set(*pos, block)
        assert not walk(after, check).ok, name
    finally:
        for pos, block in piece.items():
            after.set(*pos, block)
    assert walk(after, check).length == NEW_WALKS[name][3]
