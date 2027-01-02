"""The plots level's land: a dry gate, dry starter plots a player can walk to, and at most a quarter of the rest under water (riftal-infra#1961)."""

from __future__ import annotations

import numpy as np
import pytest

from designer.builders.arch import ArchSpec
from designer.plot_cells import PlotCells
from designer.plot_land import Land, plot_land_valid, reach
from designer.region import Bounds, Bounds2D, Heightmap, Region

AIR, GRASS, WATER, LEAVES, STONE, LAVA, ICE, TALL_GRASS = range(8)
PALETTE = [
    "minecraft:air", "minecraft:grass_block", "minecraft:water", "minecraft:oak_leaves", "minecraft:stone", "minecraft:lava",
    "minecraft:ice", "minecraft:tall_grass",
]
LEVEL = 63

# Five chunks a side, plots a chunk wide and one chunk of border: nine plots, in the order of riftal-game's PlotGrid.
#   8 1 2
#   7 0 3      plot 0 is chunk (0, 0), a chunk is 16 blocks, north is -z.
#   6 5 4
GRID = Bounds((-32, -64, -32), (47, 319, 47))
CELLS = PlotCells.from_grid(GRID, 1, 1)
DRY_PLOTS = 5
GATE = ArchSpec.from_dict({
    "name": "plots_gate", "world": "plots", "location": "prison_gate", "floor_y": LEVEL, "floor": {"min": [20, -28], "max": [28, -20]},
    "arch": {"opening_x": [23, 25], "z": [-24, -23], "opening_height": 3, "pier": 1, "lintel": 1}, "stand": [24, -26], "yaw": 180,
    "margin": 3, "clearance": 8, "fill_depth": 3,
})
START = (24, LEVEL + 1, -26)


def _plot(cell: int) -> tuple[slice, slice]:
    """The ``[z][x]`` slices of the starter chunk of plot ``cell``."""
    cx, cz = CELLS.chunk(cell)
    return slice(cz * 16 + 32, cz * 16 + 48), slice(cx * 16 + 32, cx * 16 + 48)


def _at(x0: int, z0: int, x1: int, z1: int) -> tuple[slice, slice]:
    return slice(z0 + 32, z1 + 33), slice(x0 + 32, x1 + 33)


def _flat() -> Heightmap:
    """Grass to y 63 everywhere, and the gate's pad and arch of the gate spec on it."""
    heights = np.full((80, 80), LEVEL, dtype=np.int16)
    top = np.full((80, 80), GRASS, dtype=np.int16)
    top[_at(20, -28, 28, -20)] = STONE
    heights[_at(22, -24, 26, -23)] = LEVEL + 4
    top[_at(22, -24, 26, -23)] = STONE
    return Heightmap("plots", Bounds2D((-32, -32), (47, 47)), heights, top, list(PALETTE))


def _under() -> Region:
    """The row under the pad's fill, all stone."""
    return Region.empty("plots", Bounds((20, LEVEL - 3, -28), (28, LEVEL - 3, -20)), "minecraft:stone")


def _check(hm: Heightmap, under: Region | None = None, **over: int) -> tuple[bool, str]:
    found = plot_land_valid(hm, _under() if under is None else under, GATE, START, CELLS, **{"dry_plots": DRY_PLOTS, "max_water_percent": 25, **over})
    return found.ok, found.detail


def _paint(hm: Heightmap, where: tuple[slice, slice], block: int) -> Heightmap:
    hm.top[where] = block
    return hm


def _failed(detail: str) -> list[int]:
    return [int(part.split(" ")[1]) for part in detail.split("; ") if part.startswith("plot ")]


def test_dry_land_passes() -> None:
    ok, detail = _check(_flat())
    assert ok
    assert detail == (
        "the gate stands on dry ground, plots 0 to 4 are dry, plots 5 to 8 are at most 25% water, and all 9 are reached on foot from prison_gate"
    )


def test_a_starter_plot_under_water_fails_and_is_named_with_its_numbers() -> None:
    hm = _paint(_flat(), _plot(3), WATER)
    ok, detail = _check(hm)
    assert not ok
    assert detail == (
        "plot 3 (chunk 2, 0): 256 of 256 columns are water, lava or ice; cut off from prison_gate, 0 of 0 ground columns reached"
    )


def test_one_wet_column_in_a_starter_plot_is_enough() -> None:
    hm = _flat()
    hm.top[_at(8, 8, 8, 8)] = WATER
    ok, detail = _check(hm)
    assert not ok and detail == "plot 0 (chunk 0, 0): 1 of 256 columns are water, lava or ice"


@pytest.mark.parametrize("block", [LAVA, ICE])
def test_lava_and_ice_on_top_count_as_water(block: int) -> None:
    ok, detail = _check(_paint(_flat(), _plot(4), block))
    assert not ok and _failed(detail) == [4]


def test_a_gate_standing_in_a_lake_fails_on_its_ring_and_cuts_every_plot_off() -> None:
    hm = _flat()
    hm.top[_at(17, -31, 31, -17)] = WATER
    hm.top[_at(20, -28, 28, -20)] = STONE
    ok, detail = _check(hm)
    assert not ok
    assert "gate: 144 of 144 columns within 3 of the pad are water, lava or ice, first at (17, -31)" in detail
    assert _failed(detail) == list(range(9))
    assert "cut off from prison_gate, 0 of 256 ground columns reached" in detail


def test_water_under_the_pad_fails_the_gate() -> None:
    under = _under()
    under.set(24, LEVEL - 3, -24, "minecraft:water")
    ok, detail = _check(_flat(), under)
    assert not ok and detail == "gate: 1 of 81 blocks under the pad, at y 60, are water, lava or ice"


def test_a_gate_whose_own_column_is_water_fails() -> None:
    hm = _paint(_flat(), _at(24, -26, 24, -26), WATER)
    ok, detail = _check(hm)
    assert not ok and "prison_gate (24, 64, -26) stands on a column whose top is minecraft:water, which is not ground" in detail


def test_a_plot_behind_a_river_is_cut_off_and_no_other_is() -> None:
    hm = _flat()
    hm.top[_at(31, -1, 47, -1)] = WATER
    hm.top[_at(31, 16, 47, 16)] = WATER
    hm.top[_at(31, -1, 31, 16)] = WATER
    ok, detail = _check(hm)
    assert not ok
    assert detail == "plot 3 (chunk 2, 0): cut off from prison_gate, 0 of 256 ground columns reached"


def test_a_cliff_cuts_a_plot_off_as_water_does() -> None:
    hm = _flat()
    hm.heights[_plot(2)] = LEVEL + 2
    ok, detail = _check(hm)
    assert not ok and _failed(detail) == [2]
    assert "0 of 256 ground columns reached" in detail


def test_a_step_of_one_up_does_not_cut_a_plot_off() -> None:
    hm = _flat()
    hm.heights[_plot(2)] = LEVEL + 1
    assert _check(hm)[0]


@pytest.mark.parametrize(("wet", "passes"), [(64, True), (65, False)])
def test_an_outer_plot_may_be_a_quarter_water_and_no_more(wet: int, passes: bool) -> None:
    hm = _flat()
    hm.top[_plot(6)][np.arange(256).reshape(16, 16) < wet] = WATER
    ok, detail = _check(hm)
    assert ok is passes
    if not passes:
        assert detail == "plot 6 (chunk -2, 2): 65 of 256 columns (25%) are water, lava or ice, over 25%"


def test_an_outer_plot_under_water_is_named_with_its_share() -> None:
    hm = _paint(_flat(), _plot(8), WATER)
    ok, detail = _check(hm)
    assert not ok and detail == (
        "plot 8 (chunk -2, -2): 256 of 256 columns (100%) are water, lava or ice, over 25%; cut off from prison_gate, 0 of 0 ground columns reached"
    )


def test_an_outer_plot_that_is_dry_but_cut_off_fails() -> None:
    hm = _flat()
    hm.heights[_plot(8)] = LEVEL + 5
    ok, detail = _check(hm)
    assert not ok and detail == "plot 8 (chunk -2, -2): cut off from prison_gate, 0 of 256 ground columns reached"


def _lake_round_plot_8(causeway: bool) -> Heightmap:
    """Plot 8 raised on an island in a lake, with a strip of land from the island to the shore when ``causeway``."""
    hm = _flat()
    hm.top[_at(-32, -32, -1, -1)] = WATER
    _paint(hm, _plot(8), GRASS)
    if causeway:
        _paint(hm, _at(-24, -16, -21, -1), GRASS)
    return hm


def test_a_raised_outer_plot_is_reached_over_its_causeway() -> None:
    assert _check(_lake_round_plot_8(causeway=True))[0]


def test_the_same_plot_without_its_causeway_fails_as_cut_off() -> None:
    ok, detail = _check(_lake_round_plot_8(causeway=False))
    assert not ok and detail == "plot 8 (chunk -2, -2): cut off from prison_gate, 0 of 256 ground columns reached"


def test_a_lake_at_the_middle_like_the_seed_s_fails_the_gate_and_the_plots_round_it() -> None:
    hm = _flat()
    z, x = np.mgrid[-32:48, -32:48]
    hm.top[(x - 8) ** 2 + (z + 8) ** 2 < 36**2] = WATER
    hm.top[_at(20, -28, 28, -20)] = STONE
    ok, detail = _check(hm)
    assert not ok
    assert {0, 1} <= set(_failed(detail))
    assert "gate: " in detail and "plot 0 (chunk 0, 0): 256 of 256 columns are water, lava or ice" in detail


def test_a_column_that_is_not_ground_stops_the_walk() -> None:
    feet = np.array([[64, 64, 64, 64]])
    assert reach(np.array([[1, 1, 1, 1]], dtype=bool), feet, (0, 0)).tolist() == [[True, True, True, True]]
    assert reach(np.array([[1, 0, 1, 1]], dtype=bool), feet, (0, 0)).tolist() == [[True, False, False, False]]


def test_a_line_of_treetops_cuts_off_the_plots_behind_it() -> None:
    hm = _flat()
    hm.top[_at(-32, 16, 47, 16)] = LEAVES
    ok, detail = _check(hm)
    assert not ok and _failed(detail) == [4, 5, 6]
    assert "0 of 256 ground columns reached" in detail


@pytest.mark.parametrize(
    ("feet", "max_drop", "reached"),
    [
        ([64, 65, 66, 67], 1, [True, True, True, True]),
        ([64, 66, 66, 66], 1, [True, False, False, False]),
        ([66, 65, 64, 63], 1, [True, True, True, True]),
        ([66, 64, 64, 64], 1, [True, False, False, False]),
        ([66, 64, 64, 64], 2, [True, True, True, True]),
    ],
)
def test_a_step_rises_by_one_and_falls_by_at_most_the_drop(feet: list[int], max_drop: int, reached: list[bool]) -> None:
    found = reach(np.ones((1, 4), dtype=bool), np.array([feet]), (0, 0), 1, max_drop)
    assert found.tolist() == [reached]


def test_a_walk_goes_round_a_wall_it_cannot_cross() -> None:
    walk = np.ones((3, 3), dtype=bool)
    walk[0:2, 1] = False
    found = reach(walk, np.full((3, 3), 64), (0, 0))
    assert found.tolist() == [[True, False, True], [True, False, True], [True, True, True]]


def test_a_walk_does_not_leave_the_edge_of_its_area() -> None:
    assert reach(np.ones((2, 2), dtype=bool), np.full((2, 2), 64), (1, 1)).all()


def test_a_tall_plant_reads_as_level_with_the_ground_it_stands_on() -> None:
    top = np.array([[GRASS, TALL_GRASS]], dtype=np.int16)
    hm = Heightmap("plots", Bounds2D((0, 0), (1, 0)), np.array([[64, 66]], dtype=np.int16), top, list(PALETTE))
    assert Land.from_heightmap(hm).feet.tolist() == [[65, 65]]


def test_a_level_with_no_top_blocks_is_refused() -> None:
    hm = _flat()
    hm.top = None
    with pytest.raises(ValueError, match="no top blocks"):
        _check(hm)


def _with_block(hm: Heightmap, where: tuple[slice, slice], name: str) -> Heightmap:
    hm.palette.append(name)
    return _paint(hm, where, len(hm.palette) - 1)


@pytest.mark.parametrize(
    "name",
    [
        "minecraft:waterlily", "minecraft:lily_pad", "minecraft:frog_spawn", "minecraft:mangrove_roots",
        "minecraft:muddy_mangrove_roots", "minecraft:sea_pickle", "minecraft:tube_coral", "minecraft:brain_coral_fan",
        "minecraft:dead_fire_coral_wall_fan", "minecraft:coral_fan_dead",
    ],
)
def test_a_block_that_lies_on_water_counts_as_wet(name: str) -> None:
    ok, detail = _check(_with_block(_flat(), _at(8, 8, 8, 8), name))
    assert not ok and detail == "plot 0 (chunk 0, 0): 1 of 256 columns are water, lava or ice"


def test_a_lily_pad_on_a_lake_in_a_starter_plot_fails_and_cuts_it_off() -> None:
    hm = _paint(_flat(), _plot(3), WATER)
    ok, detail = _check(_with_block(hm, _at(40, 8, 40, 8), "minecraft:waterlily"))
    assert not ok
    assert detail == "plot 3 (chunk 2, 0): 256 of 256 columns are water, lava or ice; cut off from prison_gate, 0 of 0 ground columns reached"


def test_a_lily_pad_on_the_gate_ring_fails_the_gate() -> None:
    ok, detail = _check(_with_block(_flat(), _at(18, -30, 18, -30), "minecraft:lily_pad"))
    assert not ok and detail == "gate: 1 of 144 columns within 3 of the pad are water, lava or ice, first at (18, -30)"


@pytest.mark.parametrize("name", ["minecraft:coral_block", "minecraft:tube_coral_block", "minecraft:dead_brain_coral_block", "minecraft:mud"])
def test_a_solid_block_of_the_shallows_is_still_ground(name: str) -> None:
    assert _check(_with_block(_flat(), _at(8, 8, 8, 8), name))[0]


def _cut(hm: Heightmap, max_x: int, max_z: int) -> Heightmap:
    """``hm`` without the columns east of ``max_x`` and south of ``max_z``."""
    nz, nx = max_z - hm.bounds.min[1] + 1, max_x - hm.bounds.min[0] + 1
    return Heightmap("plots", Bounds2D(hm.bounds.min, (max_x, max_z)), hm.heights[:nz, :nx], hm.top[:nz, :nx], hm.palette)


def test_a_level_that_stops_inside_the_gate_s_ring_is_refused() -> None:
    ok, detail = _check(_cut(_flat(), 47, -19))
    assert not ok
    assert "the gate's pad and the 3 columns round it, x 17..31 z -31..-17, are not all in the level" in detail


def test_a_gate_outside_the_level_is_refused() -> None:
    found = plot_land_valid(_flat(), _under(), GATE, (200, LEVEL + 1, 200), CELLS, dry_plots=DRY_PLOTS, max_water_percent=25)
    assert not found.ok
    assert "prison_gate (200, 64, 200) is outside the level" in found.detail


def test_a_plot_the_level_does_not_reach_is_named() -> None:
    ok, detail = _check(_cut(_flat(), 31, 47))
    assert not ok
    assert [part for part in detail.split("; ") if "not in the level" in part] == [
        "plot 2 (chunk 2, -2): not in the level", "plot 3 (chunk 2, 0): not in the level", "plot 4 (chunk 2, 2): not in the level",
    ]
