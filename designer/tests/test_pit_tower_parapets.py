"""Nothing a player can reach from the rim leads out of the prison but the main gate: iron bars close the gaps in six corner towers' parapets (riftal-infra#1873)."""

from __future__ import annotations

import re

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills, pit_road, pit_scan
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, FARMS, OUT_DIR, decode_set, farm_file, set_name
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_steps import Pos, built, cells_of

SPEC = "specs/pit_tower_parapets.json"
BRICKS = "minecraft:stone_bricks"
# Centre of each tower with the feet level of the merlons that stand on its parapet's ring. The two towers on the gate side are
# closed all round by barriers and are not in the list.
TOWERS = {
    "north-west": ((-53, -127), 259),
    "west-south": ((-127, 53), 259),
    "east-north": ((127, -53), 259),
    "north-east": ((53, -127), 267),
    "west-north": ((-127, -53), 267),
    "east-south": ((127, 53), 267),
}
RES, REACH = 20, 6


def ring(centre: tuple[int, int]) -> list[tuple[int, int]]:
    cx, cz = centre
    return [(cx + dx, cz + dz) for dx in range(-7, 8) for dz in range(-7, 8) if max(abs(dx), abs(dz)) == 7]


def written() -> dict[Pos, str]:
    placed: dict[Pos, str] = {}
    for one in fills.boxes(read_json(PROJECT_ROOT / SPEC)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{SPEC} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((SPEC,))


@pytest.fixture(scope="module")
def index() -> dict:
    return read_json(OUT_DIR / "pit_index.json")


def test_the_spec_writes_iron_bars_into_the_28_gaps_of_each_of_six_parapets_and_nothing_else(levels: tuple[Region, Region]) -> None:
    before = levels[0]
    spec = read_json(PROJECT_ROOT / SPEC)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert len(fills.boxes(spec)) == 168
    expected = {(x, y, z) for (centre, y) in TOWERS.values() for x, z in ring(centre) if before.get(x, y, z) == AIR}
    assert set(written()) == expected and len(expected) == 6 * 28
    for centre, y in TOWERS.values():
        for x, z in ring(centre):
            if (x, y, z) not in expected:
                assert before.get(x, y, z) == BRICKS, (x, y, z)
            assert before.get(x, y - 1, z) == BRICKS, (x, y - 1, z)


def test_the_step_follows_the_gaps_in_the_rim_roads_wall_in_the_recipe_and_the_read_back_expects_it_there() -> None:
    specs = [s.spec for s in load_recipe("pit").steps]
    assert specs[specs.index(SPEC) - 1] == "specs/pit_rim_wall_gaps.json" and specs.count(SPEC) == 1
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["additions"].index(SPEC) == args["additions"].index("specs/pit_rim_wall_gaps.json") + 1
    assert SPEC not in args["removals"]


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


def test_every_cell_is_air_before_and_bars_after_and_nothing_else_changes(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for pos, block in written().items():
        assert before.get(*pos) == AIR and after.get(*pos) == block, pos
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(written())


def test_every_piece_of_bars_runs_along_its_side_and_meets_a_block_at_each_end(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    for (x, y, z), block in written().items():
        arms = {side: f"connection_{side}=true" in block for side in ("east", "west", "north", "south")}
        along_x = arms["east"] and arms["west"] and not arms["north"] and not arms["south"]
        along_z = arms["north"] and arms["south"] and not arms["east"] and not arms["west"]
        assert along_x != along_z, (x, y, z)
        ends = [(x - 1, z), (x + 1, z)] if along_x else [(x, z - 1), (x, z + 1)]
        assert all(after.get(ex, y, ez) == BRICKS for ex, ez in ends), (x, y, z)


def test_before_the_step_the_prison_leaks_from_each_tower_top_and_after_it_nowhere_by_a_step_a_drop_or_a_leap(levels: tuple[Region, Region], index: dict) -> None:
    before, after = levels
    for leap in (False, True):
        found = pit_road.leaks(before, index, leap=leap)
        assert found
        for name, ((cx, cz), _) in TOWERS.items():
            assert [leak for leak in found if abs(leak.at[0] - cx) <= 12 and abs(leak.at[2] - cz) <= 12], name
        assert pit_road.leaks(after, index, leap=leap) == []


def test_every_tower_top_is_still_reached_from_the_road(levels: tuple[Region, Region], index: dict) -> None:
    standing = [pit_road.reached(region, index) for region in levels]
    for name, ((cx, cz), y) in TOWERS.items():
        assert all((cx - 4, y - 1, cz) in cells for cells in standing), name


def test_the_walk_checks_of_the_pit_find_the_same_routes_before_and_after(levels: tuple[Region, Region]) -> None:
    index = WorldIndex.load()
    walks = [c for c in checks_mod.load_checks() if c.id.startswith(("pit_walk_", "pit_gate_outside_to_"))]
    assert len(walks) > 10
    for check in walks:
        found = [checks_mod._run_path(checks_mod.RunContext({"pit": region}), index, check.args) for region in levels]
        assert found[0].ok and found[1].ok and found[0].length == found[1].length, check.id


def piece(name: str) -> np.ndarray:
    """What a block holds in the height a body occupies, as a RES by RES mask of rows z and columns x."""
    mask = np.zeros((RES, RES), dtype=bool)
    if name == AIR:
        return mask
    if not name.startswith("minecraft:iron_bars"):
        mask[:, :] = True
        return mask
    arm = {side: re.search(rf"connection_{side}=(\w+)", name).group(1) == "true" for side in ("east", "west", "north", "south")}
    mask[9:11, 9:11] = True
    mask[9:11, 10:] |= arm["east"]
    mask[9:11, :10] |= arm["west"]
    mask[10:, 9:11] |= arm["south"]
    mask[:10, 9:11] |= arm["north"]
    return mask


def escapes(region: Region, centre: tuple[int, int], y: int) -> int:
    """The positions, in 1/20 blocks, outside the ring that a body 0.6 wide reaches from inside the tower with its feet at level ``y``.

    Level ``y`` is the top of the ring's wall, which a player reaches by jumping up the block from the floor inside. The body
    moves freely among the blocks and pieces of bars that fill the heights it occupies. It starts four cells west of the middle,
    clear of the pavilion that stands there.
    """
    cx, cz = centre
    x0, z0 = cx - 8, cz - 8
    n = 17 * RES
    solid, beyond = np.zeros((n, n), dtype=bool), np.zeros((n, n), dtype=bool)
    for z in range(z0, z0 + 17):
        for x in range(x0, x0 + 17):
            at = (slice((z - z0) * RES, (z - z0 + 1) * RES), slice((x - x0) * RES, (x - x0 + 1) * RES))
            solid[at] = piece(region.get(x, y, z)) | piece(region.get(x, y + 1, z))
            beyond[at] = max(abs(x - cx), abs(z - cz)) == 8
    padded, grown = np.pad(solid, REACH), np.zeros_like(solid)
    for dz in range(2 * REACH + 1):
        for dx in range(2 * REACH + 1):
            grown |= padded[dz : dz + n, dx : dx + n]
    free = ~grown
    free[:REACH] = free[-REACH:] = False
    free[:, :REACH] = free[:, -REACH:] = False
    ids = np.full(free.shape, -1, dtype=np.int64)
    ids[free] = np.arange(int(free.sum()))
    both_x, both_z = free[:, :-1] & free[:, 1:], free[:-1] & free[1:]
    a = np.concatenate([ids[:, :-1][both_x], ids[:-1][both_z]])
    b = np.concatenate([ids[:, 1:][both_x], ids[1:][both_z]])
    label = np.full(free.shape, -1, dtype=np.int64)
    label[free] = pit_scan.components(int(free.sum()), a, b)
    sz, sx = 8 * RES + RES // 2, 4 * RES + RES // 2
    assert free[sz, sx], centre
    return int(((label == label[sz, sx]) & beyond).sum())


def test_a_body_0_6_wide_gets_out_of_each_tower_at_the_top_of_the_ring_before_the_step_and_not_after_it(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for name, (centre, y) in TOWERS.items():
        assert escapes(before, centre, y) > 0, name
        assert escapes(after, centre, y) == 0, name
