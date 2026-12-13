"""The rim edge fix: bars in the corner towers' lower windows and stone and copper beside mine 1 (riftal-infra#1746)."""

from __future__ import annotations

import hashlib
import math
from collections import Counter

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, OUT_DIR, decode_set, set_name
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_steps import Pos, built, cells_of

SPEC = "specs/pit_rim_edge_fix.json"
SHA256 = "68ed13ec06d6c6b9b9ed95cb4ecd6d59f2f5425acec34cda645aa1576ff8c56a"
BARS = "minecraft:iron_bars[minecraft:connection_east={},minecraft:connection_north={},minecraft:connection_south={},minecraft:connection_west={}]"
ACROSS_X, ACROSS_Z = BARS.format("true", "false", "false", "true"), BARS.format("false", "true", "true", "false")
COUNTS = {
    ACROSS_X: 168,
    ACROSS_Z: 168,
    "minecraft:waxed_weathered_cut_copper": 43,
    "minecraft:polished_andesite": 12,
    "minecraft:waxed_oxidized_copper": 11,
    "minecraft:stone_bricks": 2,
}
WINDOW_ROWS = {(229, 230), (234, 235)}
RIM_WALKS = {
    "pit_walk_rim_south_to_east": ((0, 228, 127), (127, 228, 0)),
    "pit_walk_rim_east_to_north": ((127, 228, 0), (0, 228, -127)),
    "pit_walk_rim_south_to_west": ((0, 228, 127), (-127, 228, 0)),
}


def written() -> dict[Pos, str]:
    """Every cell the spec writes, by level position; a cell written twice fails."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(read_json(PROJECT_ROOT / SPEC)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{SPEC} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((SPEC,))


def test_the_committed_spec_is_the_builders_file_byte_for_byte() -> None:
    assert hashlib.sha256((PROJECT_ROOT / SPEC).read_bytes()).hexdigest() == SHA256


def test_it_places_404_solid_blocks_of_six_kinds_into_air_and_clears_nothing() -> None:
    spec = read_json(PROJECT_ROOT / SPEC)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert len(fills.boxes(spec)) == 224
    placed = written()
    assert len(placed) == 404
    assert Counter(placed.values()) == COUNTS


def test_the_recipe_runs_it_after_the_wayfinding_steps_and_the_read_back_expects_it() -> None:
    steps = load_recipe("pit").steps
    specs = [s.spec for s in steps]
    assert specs.count(SPEC) == 1
    at = specs.index(SPEC)
    assert at > specs.index("specs/pit_wayfinding.json") and steps[at].build == "fill_box"
    assert steps[-1].build == "fill_sets" and at < len(steps) - 1
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert SPEC in args["additions"] and SPEC not in args["removals"]
    recipe_order = [s for s in specs if s in args["additions"]]
    rim, wayfinding = "specs/pit_south_rim.json", "specs/pit_wayfinding.json"
    recipe_order.remove(rim)
    recipe_order.insert(recipe_order.index(wayfinding), rim)
    assert recipe_order == args["additions"]


def test_no_cell_lies_in_a_mine_set_a_deck_or_a_bridge() -> None:
    cells = set(written())
    sets = [set_name(layer) for layer in range(1, 15)] + [CONTESTED]
    for name in sets:
        mined = {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}
        assert not cells & mined, name
    index = read_json(OUT_DIR / "pit_index.json")
    for deck in index["decks"]:
        lo, hi = deck["floor_y"][0], deck["surface_y"] + 3
        assert not [p for p in cells if lo <= p[1] <= hi and math.hypot(p[0], p[2]) <= deck["outer_radius"] + 1], deck["deck"]
    for bridge in index["bridges"]:
        reach = bridge["width"] // 2
        a, b = bridge["tower_end"], bridge["terrace_end"]
        strip = Bounds(
            (min(a[0], b[0]) - reach, bridge["deck_y"], min(a[2], b[2]) - reach),
            (max(a[0], b[0]) + reach, bridge["deck_y"] + 3, max(a[2], b[2]) + reach),
        )
        landing = Bounds(tuple(bridge["landing"]["min"]), tuple(bridge["landing"]["max"]))
        assert not [p for p in cells if strip.contains(p) or landing.contains(p)], bridge["name"]


def test_every_cell_is_air_before_the_step_and_holds_its_block_after(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for pos, block in written().items():
        assert before.get(*pos) == AIR, pos
        assert after.get(*pos) == block, pos


def test_all_168_lower_windows_of_the_eight_towers_are_open_without_the_step_and_barred_with_it(levels: tuple[Region, Region]) -> None:
    before, after = levels
    bars = {pos for pos, block in written().items() if block in (ACROSS_X, ACROSS_Z)}
    assert len(bars) == 336
    windows: dict[tuple[int, int, bool], set[int]] = {}
    for x, y, z in bars:
        windows.setdefault((x, z, y > 232), set()).add(y)
    assert len(windows) == 168
    assert {tuple(sorted(ys)) for ys in windows.values()} == WINDOW_ROWS
    for x, y, z in bars:
        assert before.get(x, y, z) == AIR, (x, y, z)
        assert after.get(x, y, z) in (ACROSS_X, ACROSS_Z), (x, y, z)


def test_the_walks_round_the_rim_are_254_blocks_with_and_without_the_step(levels: tuple[Region, Region]) -> None:
    index = WorldIndex.load()
    walks = {c.id: c for c in checks_mod.load_checks() if c.id in RIM_WALKS}
    assert set(walks) == set(RIM_WALKS)
    for name, check in walks.items():
        assert check.args["jump"] is False and check.zone == "pit"
        assert tuple(map(int, check.args["from"].split(","))) == RIM_WALKS[name][0]
        assert tuple(map(int, check.args["to"].split(","))) == RIM_WALKS[name][1]
        for region in levels:
            found = checks_mod._run_path(checks_mod.RunContext({"pit": region}), index, check.args)
            assert found.ok and found.length == 254.0, name


def test_the_step_changes_only_the_cells_it_writes(levels: tuple[Region, Region]) -> None:
    before, after = levels
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(written())
