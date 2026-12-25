"""The rim road holds no step off it into a pocket: 24 wall pieces continue the corners' diagonal walls (riftal-infra#1893)."""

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

CLEAR, SPEC = "specs/pit_rim_wall_gaps_clear.json", "specs/pit_rim_wall_gaps.json"
RIM_WALKS = {
    "pit_walk_rim_south_to_east": ((0, 228, 127), (127, 228, 0)),
    "pit_walk_rim_east_to_north": ((127, 228, 0), (0, 228, -127)),
    "pit_walk_rim_south_to_west": ((0, 228, 127), (-127, 228, 0)),
}
SIDES = {"east": (1, 0), "west": (-1, 0), "south": (0, 1), "north": (0, -1)}
OPPOSITE = {"east": "west", "west": "east", "south": "north", "north": "south"}


def wall(*arms: str) -> str:
    on = {side: "short" if side in arms else "none" for side in SIDES}
    return "minecraft:stone_brick_wall[" + ",".join(f"wall_connection_type_{side}={on[side]}" for side in sorted(SIDES)) + ",wall_post_bit=true]"


# Posts that continue a corner's diagonal, each touching the next only at a corner, as the pieces already there do.
POSTS = [
    (79, -91), (81, -89), (82, -88), (83, -87), (88, -82), (89, -81),
    (85, 85), (82, 88), (89, 81), (90, 80), (91, 79),
    (-85, 85), (-84, 86), (-82, 88), (-81, 89),
    (-89, -81), (-82, -88), (-81, -89),
]
# Three posts land beside a piece the source wrote with no arm toward them, as it never does for two pieces side by side.
# Each pair is written joined: the new post, and the piece that was there rewritten with the arm.
JOINED = {
    (84, -86): wall("east"), (85, -86): wall("south", "west"),
    (-86, 84): wall("west"), (-87, 84): wall("east"),
    (-83, -87): wall("west"), (-84, -87): wall("east", "south"),
}
REWRITTEN = {(85, -86): wall("south"), (-87, 84): wall(), (-84, -87): wall("south")}
NEW = {*POSTS, (84, -86), (-86, 84), (-83, -87)}
Y = 228
# Where a player on the road could step down to, before the step: the ledge one block wide under the road's inner edge.
LEDGE = {
    "north-east": [(x, -90 + n) for n, x in enumerate(range(79, 85))] + [(87, -82), (88, -81), (89, -80)],
    "south-east": [(81, 88), (82, 87), (84, 85), (88, 81), (89, 80), (90, 79), (91, 78)],
    "south-west": [(-86, 83), (-85, 84), (-84, 85), (-83, 86), (-82, 87), (-81, 88), (-80, 89)],
    "north-west": [(-89, -80), (-88, -81), (-83, -86), (-82, -87), (-81, -88), (-80, -89)],
}
LANDINGS = sorted((x, 226, z) for cells in LEDGE.values() for x, z in cells)
# The window of each corner's wall and a cell of road well inside it.
CORNERS = {"north-east": ((74, 96, -96, -72), (88, -87)), "south-east": ((74, 96, 72, 96), (88, 88)), "south-west": ((-96, -72, 76, 96), (-88, 88)), "north-west": ((-96, -72, -96, -74), (-88, -88))}
# Pixels per block, and half the width of a player (0.6) in pixels.
RES, REACH = 20, 6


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
    return built((CLEAR, SPEC))


def test_the_clear_spec_empties_the_three_pieces_the_gaps_spec_rewrites() -> None:
    spec = read_json(PROJECT_ROOT / CLEAR)
    assert spec["world"] == "pit" and "replace" not in spec
    assert written(CLEAR) == {(x, Y, z): AIR for x, z in REWRITTEN}


def test_the_gaps_spec_is_24_walls_into_air_at_the_road_level() -> None:
    spec = read_json(PROJECT_ROOT / SPEC)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert len(fills.boxes(spec)) == 24
    assert written(SPEC) == {**{(x, Y, z): wall() for x, z in POSTS}, **{(x, Y, z): block for (x, z), block in JOINED.items()}}


def test_the_recipe_runs_the_clear_then_the_gaps_after_the_rim_edge_fix_and_the_read_back_expects_both() -> None:
    specs = [s.spec for s in load_recipe("pit").steps]
    at = specs.index(CLEAR)
    assert specs[at - 1 : at + 2] == ["specs/pit_rim_edge_fix.json", CLEAR, SPEC] and specs.count(SPEC) == 1
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"].index(CLEAR) == args["removals"].index("specs/pit_wayfinding_clear.json") + 1
    assert args["additions"].index(SPEC) == args["additions"].index("specs/pit_rim_edge_fix.json") + 1
    assert SPEC not in args["removals"] and CLEAR not in args["additions"]


def test_no_cell_lies_in_a_mine_set_a_crop_set_or_in_any_other_step() -> None:
    cells = {(x, Y, z) for x, z in [*POSTS, *JOINED]}
    for name in [*(set_name(layer) for layer in range(1, 15)), CONTESTED, *(farm_file(n) for n in FARMS)]:
        held = {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}
        assert not cells & held, name
    for step in load_recipe("pit").steps:
        if step.build != "fill_box" or step.spec in (CLEAR, SPEC):
            continue
        for one in fills.boxes(read_json(PROJECT_ROOT / step.spec)):
            box = Bounds.from_json(one["bounds"])
            assert not [pos for pos in cells if box.contains(pos)], step.spec


def test_no_cell_is_in_a_doorway_a_stair_a_landing_a_station_or_a_named_place_nor_beside_a_location() -> None:
    cells = {(x, Y, z) for x, z in [*POSTS, *JOINED]}
    index, world = read_json(OUT_DIR / "pit_index.json"), WorldIndex.load()
    windows = {p.name: p.pos for p in world.locations if p.world == "pit" and "pay_window" in p.tags}
    boxes = [(name, box) for name, box, _ in pit_scan.targets(index, windows) if not name.startswith("zone ")]
    boxes += [(r.name, r.bounds) for r in world.regions if r.world == "pit"]
    boxes += [(p.name, Bounds(p.pos, p.pos).expand(1)) for p in world.locations if p.world == "pit"]
    for name, box in boxes:
        assert not [pos for pos in cells if box.contains(pos)], name


def test_every_cell_is_air_before_the_steps_and_holds_its_block_after_and_nothing_else_changes(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for (x, z), old in REWRITTEN.items():
        assert before.get(x, Y, z) == old, (x, z)
    for x, z in NEW:
        assert before.get(x, Y, z) == AIR, (x, z)
    for pos, block in written(SPEC).items():
        assert after.get(*pos) == block, pos
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    box = before.bounds
    changed = {(int(x) + box.min[0], int(y) + box.min[1], int(z) + box.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    assert changed == set(written(SPEC))


def test_every_arm_of_a_written_piece_meets_a_piece_with_the_arm_back_and_none_points_at_air_or_a_barrier(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    pieces = {(x, z) for x, z in [*POSTS, *JOINED]}
    for x, z in pieces:
        for side, (dx, dz) in SIDES.items():
            arm = re.search(rf"wall_connection_type_{side}=(\w+)", after.get(x, Y, z)).group(1)
            other = after.get(x + dx, Y, z + dz)
            if other.startswith("minecraft:stone_brick_wall"):
                back = re.search(rf"wall_connection_type_{OPPOSITE[side]}=(\w+)", other).group(1)
                assert arm == back == "short", ((x, z), side)
            else:
                assert arm == "none", ((x, z), side, other)


def test_before_the_step_29_ledge_cells_can_be_stepped_onto_from_the_road_and_left_only_by_a_longer_fall_and_after_it_none(levels: tuple[Region, Region]) -> None:
    before, after = levels
    assert [p.landing for p in pit_road.pockets(before)] == LANDINGS and len(LANDINGS) == 29
    assert pit_road.pockets(after) == []


def test_the_step_takes_only_the_cells_it_fills_from_the_road_and_the_rim_walks_are_as_long(levels: tuple[Region, Region]) -> None:
    before, after = levels
    assert pit_road.road(before) - pit_road.road(after) == {(x, Y, z) for x, z in NEW}
    assert pit_road.road(after) <= pit_road.road(before)
    index = WorldIndex.load()
    walks = {c.id: c for c in checks_mod.load_checks() if c.id in RIM_WALKS}
    assert set(walks) == set(RIM_WALKS)
    for name, check in walks.items():
        assert check.args["jump"] is False and check.zone == "pit"
        assert tuple(map(int, check.args["from"].split(","))) == RIM_WALKS[name][0] and tuple(map(int, check.args["to"].split(","))) == RIM_WALKS[name][1]
        for region in levels:
            found = checks_mod._run_path(checks_mod.RunContext({"pit": region}), index, check.args)
            assert found.ok and found.length == 254.0, name


def piece(name: str) -> np.ndarray:
    """What a block holds in the height a body occupies, as a RES by RES mask of rows z and columns x."""
    mask = np.zeros((RES, RES), dtype=bool)
    if name == AIR:
        return mask
    if not name.startswith("minecraft:stone_brick_wall"):
        mask[:, :] = True
        return mask
    arm = {side: re.search(rf"wall_connection_type_{side}=(\w+)", name).group(1) != "none" for side in SIDES}
    mask[5:15, 5:15] = "wall_post_bit=true" in name
    mask[6:14, 15:] |= arm["east"]
    mask[6:14, :5] |= arm["west"]
    mask[15:, 6:14] |= arm["south"]
    mask[:5, 6:14] |= arm["north"]
    return mask


def walked_off(region: Region, window: tuple[int, int, int, int], start: tuple[int, int]) -> list[tuple[int, int]]:
    """The cells with no floor a body 0.6 wide reaches from ``start`` over the road, moving freely among the pieces of the wall."""
    x0, x1, z0, z1 = window
    nx, nz = (x1 - x0 + 1) * RES, (z1 - z0 + 1) * RES
    solid, floor = np.zeros((nz, nx), dtype=bool), np.zeros((nz, nx), dtype=bool)
    for z in range(z0, z1 + 1):
        for x in range(x0, x1 + 1):
            at = (slice((z - z0) * RES, (z - z0 + 1) * RES), slice((x - x0) * RES, (x - x0 + 1) * RES))
            solid[at] = piece(region.get(x, Y, z)) | piece(region.get(x, Y + 1, z))
            floor[at] = region.get(x, Y - 1, z) != AIR
    padded, grown = np.pad(solid, REACH), np.zeros_like(solid)
    for dz in range(2 * REACH + 1):
        for dx in range(2 * REACH + 1):
            grown |= padded[dz : dz + nz, dx : dx + nx]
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
    sx, sz = int((start[0] - x0 + 0.5) * RES), int((start[1] - z0 + 0.5) * RES)
    assert free[sz, sx] and floor[sz, sx], start
    off = (label == label[sz, sx]) & ~floor
    return sorted({(int(x // RES + x0), int(z // RES + z0)) for z, x in np.argwhere(off)})


def test_a_body_0_6_wide_walks_off_the_road_at_every_corner_before_the_step_and_nowhere_after_it(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for corner, (window, start) in CORNERS.items():
        assert set(LEDGE[corner]) <= set(walked_off(before, window, start)), corner
        assert walked_off(after, window, start) == [], corner
