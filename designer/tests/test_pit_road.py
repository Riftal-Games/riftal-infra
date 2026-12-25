"""The rim road's pocket rule on small made-up maps (riftal-infra#1893)."""

from __future__ import annotations

import pytest

from designer.pit_road import Pocket, pockets, road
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
