"""The rim road's pocket rule (riftal-infra#1893) and the rule that nothing leads out of the prison but the gate (riftal-infra#1873), on small made-up maps."""

from __future__ import annotations

import copy
from typing import Any

import numpy as np
import pytest

from designer.pit_road import Pocket, leaks, leaps, pockets, reached, road
from designer.pit_scan import Walk, world_points
from designer.region import Bounds, Region

STONE = "minecraft:stone"
LADDER = "minecraft:ladder[facing_direction=4]"
WALL = "minecraft:stone_brick_wall[wall_connection_type_east=none,wall_connection_type_north=none,wall_connection_type_south=none,wall_connection_type_west=none,wall_post_bit=true]"
START = (15, 10, 15)
LEDGE_Z = (10, 11, 12)


def ledge_map(floor_y: int = 7) -> Region:
    """A road of stone at y 9, feet at y 10, with a three block ledge beside its west edge closed in on every side."""
    region = Region.empty("pit", Bounds((0, 0, 0), (40, 30, 40)))
    region.fill(Bounds((5, 9, 5), (25, 9, 25)), STONE)
    region.fill(Bounds((4, floor_y, 10), (4, floor_y, 12)), STONE)
    region.fill(Bounds((3, floor_y, 9), (3, 12, 13)), STONE)
    region.fill(Bounds((4, floor_y, 9), (4, 12, 9)), STONE)
    region.fill(Bounds((4, floor_y, 13), (4, 12, 13)), STONE)
    return region


def test_a_ledge_two_below_the_road_edge_with_no_way_up_is_a_pocket_entered_from_each_cell_beside_it() -> None:
    assert pockets(ledge_map(), START) == [Pocket((4, 8, z), ((5, 10, z),)) for z in LEDGE_Z]


def test_a_ledge_with_a_block_to_climb_back_by_is_no_pocket() -> None:
    region = ledge_map()
    region.set(4, 8, 12, STONE)
    assert pockets(region, START) == []


def test_a_drop_that_hurts_into_a_place_with_no_way_up_is_a_pocket() -> None:
    assert [p.landing for p in pockets(ledge_map(floor_y=1), START)] == [(4, 2, z) for z in LEDGE_Z]


def test_a_wall_on_each_road_cell_beside_the_ledge_leaves_no_step_to_it() -> None:
    region = ledge_map()
    region.fill(Bounds((5, 10, 10), (5, 10, 12)), WALL)
    assert pockets(region, START) == []


def test_a_drop_from_a_floor_above_the_road_is_not_the_roads() -> None:
    region = ledge_map()
    # A platform at feet y 19 up a ladder from the road's east edge, with a closed pocket fourteen below its own east edge.
    region.fill(Bounds((27, 18, 12), (29, 18, 14)), STONE)
    region.fill(Bounds((26, 10, 13), (26, 18, 13)), LADDER)
    region.fill(Bounds((30, 4, 11), (33, 4, 15)), STONE)
    region.fill(Bounds((34, 4, 11), (34, 24, 15)), STONE)
    region.fill(Bounds((30, 4, 11), (33, 24, 11)), STONE)
    region.fill(Bounds((30, 4, 15), (33, 24, 15)), STONE)
    assert [p.landing for p in pockets(region, START)] == [(4, 8, z) for z in LEDGE_Z]
    assert [p.landing for p in pockets(region, (28, 19, 13))] == [(30, 5, z) for z in (12, 13, 14)]


def test_the_road_is_the_cells_at_the_start_level_joined_to_it_on_the_flat() -> None:
    region = ledge_map()
    cells = road(region, START)
    assert {p[1] for p in cells} == {10} and len(cells) == 21 * 21
    region.fill(Bounds((5, 10, 14), (25, 10, 14)), WALL)
    assert len(road(region, START)) == 21 * 11


def test_a_start_no_one_can_stand_at_is_refused() -> None:
    with pytest.raises(ValueError, match="no one can stand"):
        pockets(ledge_map(), (15, 12, 15))


# Outside is further than 20 from the axis and under feet y 10; the main gate is the box at the south of the yard.
INDEX: dict[str, Any] = {
    "zones": {"rim": {"r": [10, 20], "min": [-30, 10, -30]}},
    "centres": {"pit": [0, 0]},
    "gate": {"tunnel": {"min": [-2, 0, 30], "max": [2, 20, 40]}},
}
YARD_START = (0, 10, 0)


def yard(wall: int = 0, door: bool = False) -> Region:
    """A floor at feet y 10 from -25 to 25 on both axes with a wall ``wall`` blocks high on its edge, over open ground at feet y 5.

    ``door`` opens the south wall at x -1 to 1 onto a strip of floor 11 long between two walls 2 high.
    """
    region = Region.empty("pit", Bounds((-40, 0, -40), (40, 30, 40)))
    region.fill(Bounds((-40, 4, -40), (40, 4, 40)), STONE)
    region.fill(Bounds((-25, 9, -25), (25, 9, 25)), STONE)
    if wall:
        for box in (((-25, 25), (-25, -25)), ((-25, 25), (25, 25)), ((-25, -25), (-25, 25)), ((25, 25), (-25, 25))):
            region.fill(Bounds((box[0][0], 10, box[1][0]), (box[0][1], 9 + wall, box[1][1])), STONE)
    if door:
        region.fill(Bounds((-1, 10, 25), (1, 11, 25)), "minecraft:air")
        region.fill(Bounds((-1, 9, 26), (1, 9, 36)), STONE)
        region.fill(Bounds((-2, 10, 26), (-2, 11, 36)), STONE)
        region.fill(Bounds((2, 10, 26), (2, 11, 36)), STONE)
    return region


def test_a_floor_with_an_open_edge_leaks_from_every_cell_on_the_edge_to_the_ground_past_the_wall() -> None:
    found = leaks(yard(), INDEX, YARD_START)
    assert found and all(p[1] == 5 for leak in found for p in leak.to)
    assert {max(abs(leak.at[0]), abs(leak.at[2])) for leak in found} == {25}


def test_a_wall_two_blocks_high_all_round_leaves_no_leak_by_a_step_a_drop_or_a_leap() -> None:
    assert leaks(yard(wall=2), INDEX, YARD_START) == []
    assert leaks(yard(wall=2), INDEX, YARD_START, leap=False) == []


def test_a_wall_one_block_high_is_climbed_or_leapt_over_and_leaks() -> None:
    assert {leak.at[1] for leak in leaks(yard(wall=1), INDEX, YARD_START, leap=False)} == {11}
    assert {leak.at[1] for leak in leaks(yard(wall=1), INDEX, YARD_START)} == {10, 11}


def test_the_way_through_the_gate_is_no_leak_but_the_same_strip_with_the_gate_elsewhere_is() -> None:
    region = yard(wall=2, door=True)
    assert leaks(region, INDEX, YARD_START) == []
    assert (-1, 10, 29) in reached(region, INDEX, YARD_START) and (0, 10, 30) not in reached(region, INDEX, YARD_START)
    moved = copy.deepcopy(INDEX)
    moved["gate"]["tunnel"] = {"min": [30, 0, 0], "max": [31, 1, 1]}
    found = leaks(region, INDEX | {"gate": moved["gate"]}, YARD_START)
    assert found and all(leak.at[2] >= 26 and abs(leak.at[0]) <= 1 for leak in found)


def two_floors(gap: int, lower: int = 0, wall: int = 0) -> tuple[Region, Walk]:
    """A floor at feet y 10 ending at x 10, then ``gap`` cells of nothing, then a floor ``lower`` blocks under it; a wall ``wall`` high stands at x 12."""
    region = Region.empty("pit", Bounds((0, 0, 0), (40, 30, 12)))
    region.fill(Bounds((0, 9, 0), (10, 9, 12)), STONE)
    region.fill(Bounds((11 + gap, 9 - lower, 0), (30, 9 - lower, 12)), STONE)
    if wall:
        region.fill(Bounds((12, 10, 0), (12, 9 + wall, 12)), STONE)
    return region, Walk(region)


def landings(region: Region, walk: Walk, pos: tuple[int, int, int]) -> list[tuple[int, int, int]]:
    """Where a sprint jump east, west, south or north from ``pos`` lands."""
    cells = leaps(walk, int(np.ravel_multi_index(region.bounds.local(pos), region.bounds.shape)))
    return sorted(tuple(int(v) for v in world_points(region.bounds, np.array([c]))[0]) for c in cells)  # type: ignore[misc]


def test_a_sprint_jump_crosses_three_cells_of_nothing_on_the_level_and_not_four() -> None:
    assert landings(*two_floors(3), (10, 10, 5)) == [(14, 10, 5)]
    assert landings(*two_floors(4), (10, 10, 5)) == []


def test_a_sprint_jump_carries_one_cell_further_onto_a_lower_floor_and_a_wall_in_the_way_stops_it() -> None:
    assert landings(*two_floors(4, lower=2), (10, 10, 5)) == [(15, 8, 5)]
    assert landings(*two_floors(5, lower=2), (10, 10, 5)) == []
    assert landings(*two_floors(4, lower=2, wall=2), (10, 10, 5)) == []
    assert landings(*two_floors(4, lower=2, wall=1), (10, 10, 5)) == [(15, 8, 5)]


def leap_yard(pad_from: int) -> Region:
    """A floor at feet y 10 from -10 to 10 and, with nothing between, a pad one block under it from ``pad_from`` to 20, past the rim's 14."""
    region = Region.empty("pit", Bounds((-40, 0, -40), (40, 30, 40)))
    region.fill(Bounds((-10, 9, -5), (10, 9, 5)), STONE)
    region.fill(Bounds((pad_from, 8, -5), (20, 8, 5)), STONE)
    return region


def test_a_leap_onto_a_pad_outside_the_wall_leaks_by_the_jump_alone_and_only_when_it_is_in_reach() -> None:
    index = copy.deepcopy(INDEX)
    index["zones"]["rim"]["r"] = [8, 14]
    near = leap_yard(15)
    assert leaks(near, index, YARD_START, leap=False) == []
    assert {leak.at for leak in leaks(near, index, YARD_START)} == {(10, 10, z) for z in range(-5, 6)}
    assert leaks(leap_yard(16), index, YARD_START) == []


def test_a_walk_that_starts_where_no_one_can_stand_is_refused() -> None:
    with pytest.raises(ValueError, match="no one can stand"):
        leaks(yard(), INDEX, (0, 12, 0))
