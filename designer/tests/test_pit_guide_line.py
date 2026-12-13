"""The layer 1 guide line: a strip of polished diorite and shroomlight in the walkway floor (riftal-infra#1752)."""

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
from designer.region import Bounds, Region
from tests.test_pit_index import committed_index, strip
from tests.test_pit_racks_windows import digest, positions, walk
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, LINE = "specs/pit_guide_line_l01_clear.json", "specs/pit_guide_line_l01.json"
DIORITE, LAMP = "minecraft:polished_diorite", "minecraft:shroomlight"
FLOOR_Y = 207
BOUNDS = Bounds((-119, FLOOR_Y, -119), (119, FLOOR_Y, 116))
# The builder's two specs by the sha256 of their parsed JSON in canonical form (sorted keys, compact separators). The
# committed files pack twelve fills to a line, so their bytes differ from the builder's.
CANONICAL_SHA = {
    CLEAR: "6b3bfc5d6a8df224e34c4e64e676c952693c84715575342b7112bca79a9cbc07",
    LINE: "6be486ef0a2b10a36377bcd03d347d6c9b8e6f8f27aeb6bd2b1b58c7d9e957d0",
}
# The sha256 of the 1,055 cells the clear empties with the block each held, from the builder's piece.json.
REPLACED_SHA = "94ce9ed5432f7e03962f857468caa7eaa1a5b66ab94322efc48dc1c1f028b54f"
FILLS = {CLEAR: 312, LINE: 478}


def spec(name: str) -> dict[str, Any]:
    return read_json(PROJECT_ROOT / name)


def written(name: str) -> dict[Pos, str]:
    """Every cell a spec's fills write, each once."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(spec(name)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{name} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def cleared() -> set[Pos]:
    cells: set[Pos] = set()
    for box in fills.clearances([spec(CLEAR)]):
        for pos in cells_of(box):
            assert pos not in cells, f"{CLEAR} clears {pos} twice"
            cells.add(pos)
    return cells


def canonical_sha(name: str) -> str:
    return hashlib.sha256(json.dumps(spec(name), sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, LINE))


def test_the_two_specs_hold_the_builders_content_repacked() -> None:
    assert {n: canonical_sha(n) for n in CANONICAL_SHA} == CANONICAL_SHA
    assert {n: len(fills.boxes(spec(n))) for n in FILLS} == FILLS


def test_the_recipe_runs_the_clear_then_the_line_after_every_other_piece_and_before_the_stone_and_the_read_back_expects_each() -> None:
    steps = [s.spec for s in load_recipe("pit").steps]
    corner, mine1 = "specs/pit_pay_windows_l02_l12_corner", "specs/pit_mine1"
    closure = ["specs/pit_south_wall_closure.json", "specs/pit_rim_crane_fences.json"]
    assert steps[-10:] == ["specs/pit_furnaces.json", *closure, f"{corner}_clear.json", f"{corner}.json", f"{mine1}_clear.json", f"{mine1}.json", CLEAR, LINE, "specs/pit_stone.json"]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"][-4:] == ["specs/pit_south_rim_clear.json", f"{corner}_clear.json", f"{mine1}_clear.json", CLEAR]
    assert args["additions"][-6:] == ["specs/pit_furnaces.json", *closure, f"{corner}.json", f"{mine1}.json", LINE]
    assert len(fills.clearances([spec(CLEAR)])) == FILLS[CLEAR] and len(fills.additions([spec(LINE)])) == FILLS[LINE]


def test_the_line_is_931_diorite_and_124_lamps_every_block_at_y_207_inside_the_builders_bounds() -> None:
    line = written(LINE)
    assert len(line) == 1055 and Counter(line.values()) == {DIORITE: 931, LAMP: 124}
    assert {p[1] for p in line} == {FLOOR_Y} and all(BOUNDS.contains(p) for p in line)
    assert min(p[0] for p in line) == BOUNDS.min[0] and max(p[0] for p in line) == BOUNDS.max[0]
    assert min(p[2] for p in line) == BOUNDS.min[2] and max(p[2] for p in line) == BOUNDS.max[2]


def test_the_clear_empties_the_1055_cells_the_builder_named_and_the_line_fills_each_again(levels: tuple[Region, Region]) -> None:
    before, after = levels
    line, emptied = written(LINE), cleared()
    assert emptied == set(line) and len(emptied) == 1055
    assert all(before.get(*p) != AIR for p in emptied)
    assert digest([[list(p), before.get(*p)] for p in sorted(emptied)]) == REPLACED_SHA
    assert {p: after.get(*p) for p, block in line.items() if after.get(*p) != block} == {}


def test_the_line_is_flush_with_the_floor_with_nothing_raised_above_it(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    assert {p: after.get(p[0], p[1] + 1, p[2]) for p in written(LINE) if after.get(p[0], p[1] + 1, p[2]) != AIR} == {}


def test_no_cell_the_line_writes_or_clears_is_in_a_mine_set_or_in_any_other_piece() -> None:
    touched = {*written(LINE), *cleared()}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin"]
    assert touched & set().union(*map(positions, sets)) == set()
    shared: dict[str, int] = {}
    for step in load_recipe("pit").steps:
        if step.build != "fill_box" or step.spec in (CLEAR, LINE):
            continue
        for one in fills.boxes(spec(step.spec)):
            if (inside := BOUNDS.intersect(Bounds.from_json(one["bounds"]))) is not None:
                shared[step.spec] = shared.get(step.spec, 0) + len(touched & set(cells_of(inside)))
    assert {name: n for name, n in shared.items() if n} == {}


def test_the_line_is_clear_of_every_deck_and_meets_each_deck_1_bridge_only_in_its_last_four_blocks_at_the_terrace() -> None:
    index = committed_index()
    touched = set(written(LINE))
    centre = index["centres"]["tower"]
    assert min(float(np.hypot(x - centre[0], z - centre[1])) for x, _, z in touched) > max(d["outer_radius"] for d in index["decks"])
    onto: dict[str, list[Pos]] = {}
    for bridge in index["bridges"]:
        if shared := sorted(touched & {tuple(p) for p in strip(bridge).tolist()}):
            end = bridge["terrace_end"]
            assert max(abs(p[0] - end[0]) + abs(p[2] - end[2]) for p in shared) <= 4, bridge["name"]
            onto[bridge["name"]] = shared
    assert {name: len(cells) for name, cells in onto.items()} == dict.fromkeys(("bridge_1_east", "bridge_1_north", "bridge_1_south", "bridge_1_west"), 4)


def test_every_pit_walk_passes_with_the_line_and_none_is_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    assert len(walks) == 129
    for check in walks.values():
        was, now = walk(before, check), walk(after, check)
        assert was.ok and now.ok and now.length <= was.length, (check.id, now.detail)
