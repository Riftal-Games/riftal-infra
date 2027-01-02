"""``PlotCells`` gives out cells in the order riftal-game's ``PlotGrid`` does, with the vectors its ``PlotGridTest`` holds."""

from __future__ import annotations

import pytest

from designer.plot_cells import PlotCells
from designer.region import Bounds

PLACEHOLDER = Bounds((-496, -64, -496), (511, 319, 511))

# PlotGridTest::testOffsetVectors: cell, east, south.
OFFSETS = [
    (0, 0, 0), (1, 0, -1), (2, 1, -1), (3, 1, 0), (4, 1, 1), (5, 0, 1), (6, -1, 1), (7, -1, 0), (8, -1, -1), (9, 0, -2),
    (10, 1, -2), (11, 2, -2), (12, 2, -1), (24, -1, -2),
]


@pytest.mark.parametrize(("cell", "dx", "dz"), OFFSETS)
def test_a_cell_is_given_out_in_the_order_of_the_plugin(cell: int, dx: int, dz: int) -> None:
    assert PlotCells.offset(cell) == (dx, dz)


@pytest.mark.parametrize("ring", [1, 2, 3, 4])
def test_each_ring_is_walked_clockwise_from_due_north_and_ends_beside_its_start(ring: int) -> None:
    first, last = (2 * ring - 1) ** 2, (2 * ring + 1) ** 2 - 1
    walked = [PlotCells.offset(cell) for cell in range(first, last + 1)]
    assert walked[0] == (0, -ring) and walked[-1] == (-1, -ring)
    assert len(set(walked)) == 8 * ring
    assert all(max(abs(dx), abs(dz)) == ring for dx, dz in walked)
    assert all(abs(a[0] - b[0]) + abs(a[1] - b[1]) == 1 for a, b in zip(walked, walked[1:]))


def test_the_committed_grid_holds_81_cells_and_their_centres_are_the_plugin_s() -> None:
    cells = PlotCells.from_grid(PLACEHOLDER, 5, 2)
    assert (cells.count, cells.centre, cells.spacing, cells.reach, cells.rings) == (81, (0, 0), 7, 2, 4)
    assert [cells.chunk(n) for n in (0, 1, 4, 80)] == [(0, 0), (0, -7), (7, 7), (-7, -28)]


def test_the_reserved_square_of_the_middle_cell_is_five_chunks_round_its_centre() -> None:
    assert PlotCells.from_grid(PLACEHOLDER, 5, 2).square(0, 0) == (-32, -32, 47, 47)


@pytest.mark.parametrize(("chunks", "count"), [(63, 81), (17, 1), (5, 1), (19, 9), (33, 25)])
def test_the_number_of_whole_cells_a_grid_holds(chunks: int, count: int) -> None:
    half = chunks // 2
    grid = Bounds((-16 * half, 0, -16 * half), (16 * (half + 1) - 1, 0, 16 * (half + 1) - 1))
    assert PlotCells.from_grid(grid, 5, 2).count == count


def test_a_grid_too_small_for_one_plot_holds_no_cell() -> None:
    cells = PlotCells.from_grid(Bounds((0, 0, 0), (47, 0, 47)), 5, 2)
    assert cells.count == 0
    with pytest.raises(ValueError, match="outside a grid of 0 cells"):
        cells.chunk(0)


def test_a_cell_past_the_grid_or_below_zero_is_refused() -> None:
    cells = PlotCells.from_grid(PLACEHOLDER, 5, 2)
    with pytest.raises(ValueError, match="cell 81 is outside a grid of 81 cells"):
        cells.chunk(81)
    with pytest.raises(ValueError, match="negative"):
        PlotCells.offset(-1)
