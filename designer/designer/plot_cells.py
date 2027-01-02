"""Where riftal-game's ``PlotGrid`` puts the plots on the grid: the spacing, the whole cells that fit, and the order cells are given out in.

``PlotGrid`` puts cells ``max_plot_side_chunks + border_chunks`` chunks apart round the grid's centre chunk, a cell exists only
when its whole reserved square lies inside the grid, and cell 0 is the centre. Ring ``r`` holds the ``8r`` cells at Chebyshev
distance ``r``, cells ``(2r-1)^2`` to ``(2r+1)^2 - 1``, starting due north at ``(0, -r)`` and walking clockwise seen from above,
with north as -Z. The order is persisted by the plugin and is the same here, so a check can name a plot by its index.
"""

from __future__ import annotations

from dataclasses import dataclass

from designer.region import Bounds

CHUNK = 16


@dataclass(frozen=True)
class PlotCells:
    """``rings`` is how many rings round cell 0 fit whole, ``-1`` when the grid holds no cell at all."""

    centre: tuple[int, int]
    reach: int
    spacing: int
    rings: int

    @classmethod
    def from_grid(cls, grid: Bounds, max_plot_side_chunks: int, border_chunks: int) -> PlotCells:
        half = (grid.max[0] + 1 - grid.min[0]) // CHUNK // 2
        centre = (grid.min[0] // CHUNK + half, grid.min[2] // CHUNK + half)
        reach, spacing = (max_plot_side_chunks - 1) // 2, max_plot_side_chunks + border_chunks
        return cls(centre, reach, spacing, (half - reach) // spacing if half >= reach else -1)

    @property
    def count(self) -> int:
        return (2 * self.rings + 1) ** 2 if self.rings >= 0 else 0

    @staticmethod
    def offset(cell: int) -> tuple[int, int]:
        """The cell's distance from cell 0 in cells, east (+X) and south (+Z)."""
        if cell < 0:
            raise ValueError(f"cell {cell} is negative")
        if cell == 0:
            return 0, 0
        ring = 1
        while (2 * ring + 1) ** 2 <= cell:
            ring += 1
        step = cell - (2 * ring - 1) ** 2
        if step <= ring:
            return step, -ring
        if step <= 3 * ring:
            return ring, step - 2 * ring
        if step <= 5 * ring:
            return 4 * ring - step, ring
        if step <= 7 * ring:
            return -ring, 6 * ring - step
        return step - 8 * ring, -ring

    def chunk(self, cell: int) -> tuple[int, int]:
        """The chunk the cell is centred on, which is also its plot's starter chunk."""
        if cell >= self.count:
            raise ValueError(f"cell {cell} is outside a grid of {self.count} cells")
        dx, dz = self.offset(cell)
        return self.centre[0] + dx * self.spacing, self.centre[1] + dz * self.spacing

    def square(self, dx: int, dz: int) -> tuple[int, int, int, int]:
        """The blocks ``(x0, z0, x1, z1)`` of the reserved square of the cell ``dx`` east and ``dz`` south of cell 0."""
        cx, cz = self.centre[0] + self.spacing * dx, self.centre[1] + self.spacing * dz
        return CHUNK * (cx - self.reach), CHUNK * (cz - self.reach), CHUNK * (cx + self.reach + 1) - 1, CHUNK * (cz + self.reach + 1) - 1
