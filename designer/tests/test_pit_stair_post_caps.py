"""A short flight of stairs on layers 3, 4, 6, 10 and 12 ends at a post that a player steps down onto and cannot climb from (riftal-infra#1874)."""

from __future__ import annotations

from collections import Counter

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills, pit_scan
from designer.blocks import AIR, base_name
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, FARMS, OUT_DIR, decode_set, farm_file, set_name
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_steps import Pos, built, cells_of

SPEC = "specs/pit_stair_post_caps.json"
PREVIOUS = "specs/pit_tower_parapets.json"
# The block of each flight's mass, which the cap continues.
MASS = {"polished_andesite", "polished_deepslate", "polished_blackstone"}
POSTS = {"dark_oak_fence", "polished_blackstone_wall", "lantern"}
LAYERS = {"layer 3": 6, "layer 4": 8, "layer 6": 4, "layer 10": 4, "layer 12": 4}


def written() -> dict[Pos, str]:
    placed: dict[Pos, str] = {}
    for one in fills.boxes(read_json(PROJECT_ROOT / SPEC)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{SPEC} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def traps_and_reach(region: Region, index: dict) -> tuple[list[pit_scan.Finding], np.ndarray]:
    """What ``pit_scan.scan`` finds as traps over ``region``, walked from the same first cell of layer 1, and every cell reached."""
    walk = pit_scan.Walk(region)
    start = region.bounds.local(next(c for c in index["cells"] if c["layer"] == 1)["plate_inside"])
    reached, held = walk.flood(int(np.ravel_multi_index(start, region.bounds.shape)))
    return pit_scan.traps(region.bounds, held), reached


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((SPEC,))


@pytest.fixture(scope="module")
def walked(levels: tuple[Region, Region]) -> list[tuple[list[pit_scan.Finding], np.ndarray]]:
    index = read_json(OUT_DIR / "pit_index.json")
    return [traps_and_reach(region, index) for region in levels]


def test_the_step_follows_the_tower_parapets_in_the_recipe_and_the_read_back_expects_it_there() -> None:
    specs = [s.spec for s in load_recipe("pit").steps]
    assert specs[specs.index(SPEC) - 1] == PREVIOUS and specs.count(SPEC) == 1
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["additions"].index(SPEC) == args["additions"].index(PREVIOUS) + 1
    assert SPEC not in args["removals"]


def test_before_the_step_26_cells_are_traps_one_cell_each_and_they_are_the_cells_the_spec_writes(walked: list) -> None:
    found = walked[0][0]
    assert len(found) == 26 and {f.cells for f in found} == {1}
    assert {f.at for f in found} == set(written()) and len(written()) == 26
    names = pit_scan.name_places(read_json(OUT_DIR / "pit_index.json"), np.array([f.at for f in found]))
    assert dict(Counter(names.tolist())) == LAYERS


def test_after_the_step_no_cell_in_the_pit_is_a_trap_and_the_accepted_list_holds_none(walked: list) -> None:
    assert walked[1][0] == []
    assert [key for entry in read_json(pit_scan.ACCEPTED) for key in entry["found"] if key.startswith("traps")] == []


def test_every_cell_is_air_over_a_post_before_and_a_block_of_the_flights_mass_that_a_neighbour_has_after_and_nothing_else_changes(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for (x, y, z), block in written().items():
        assert before.get(x, y, z) == AIR and after.get(x, y, z) == block, (x, y, z)
        assert base_name(block) in MASS, (x, y, z)
        assert base_name(before.get(x, y - 1, z)) in POSTS, (x, y, z)
        assert before.get(x, y + 1, z) == AIR and before.get(x, y + 2, z) == AIR, (x, y, z)
        assert block in [before.get(x + dx, y, z + dz) for dx, dz in ((1, 0), (-1, 0), (0, 1), (0, -1))], (x, y, z)
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(written())


def test_the_cells_reached_are_the_same_but_for_each_post_top_that_is_now_covered_and_the_cell_above_it(levels: tuple[Region, Region], walked: list) -> None:
    box = levels[0].bounds
    reached = [{(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(mask)} for _, mask in walked]
    cells = set(written())
    assert reached[0] - reached[1] == cells
    assert reached[1] - reached[0] == {(x, y + 1, z) for x, y, z in cells}


def test_no_cell_lies_in_a_mine_set_a_crop_set_or_any_other_step() -> None:
    cells = set(written())
    for name in [*(set_name(layer) for layer in range(1, 15)), CONTESTED, *(farm_file(n) for n in FARMS)]:
        held = {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}
        assert not cells & held, name
    for step in load_recipe("pit").steps:
        if step.build != "fill_box" or step.spec == SPEC:
            continue
        for one in fills.boxes(read_json(PROJECT_ROOT / step.spec)):
            box = Bounds.from_json(one["bounds"])
            assert not [pos for pos in cells if box.contains(pos)], step.spec


def test_no_cell_is_in_a_doorway_a_stair_a_landing_a_station_or_a_named_place_nor_beside_a_location() -> None:
    cells = set(written())
    index, world = read_json(OUT_DIR / "pit_index.json"), WorldIndex.load()
    windows = {p.name: p.pos for p in world.locations if p.world == "pit" and "pay_window" in p.tags}
    boxes = [(name, box) for name, box, _ in pit_scan.targets(index, windows) if not name.startswith("zone ")]
    boxes += [(r.name, r.bounds) for r in world.regions if r.world == "pit"]
    boxes += [(p.name, Bounds(p.pos, p.pos).expand(1)) for p in world.locations if p.world == "pit"]
    for name, box in boxes:
        assert not [pos for pos in cells if box.contains(pos)], name
