"""Whether the built ``plots`` level is land a player can walk out onto from its gate (riftal-infra#1961).

Terrain the generator populates differs between two builds of one seed, so this reads the level that was built, as the
heightmap the bridge reports for the whole grid, and never a prediction from the seed.

A column is judged by its top block alone. Water, lava and ice are wet, and so is a block that only ever lies on water or
holds it, since the water under it never reaches the heightmap: a lily pad, frog spawn, mangrove roots, a sea pickle and a
coral. A leaf, log or wood block, and a block that hurts (cactus, fire, magma), is in the way and is not ground, because the
top of a tree says nothing of the ground under it. Every other block is ground, and a player's feet rest at its top: one above
a full block, level with a plant, half a block up rounded up on a slab. A two-high plant is read one lower, since its top is
the upper half. A step to a neighbouring column is open when the feet rise by at most ``max_up`` (a jump is one) or fall by at
most ``max_drop``, in the four directions. The wilderness is closed to breaking and placing at launch, so a player who drops
more than one cannot climb back, which is why ``max_drop`` is one in ``checks.yaml``.
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from designer.blocks import BlockClass, base_name, box_top, classify
from designer.builders.arch import ArchSpec
from designer.plot_cells import CHUNK, PlotCells
from designer.region import CANOPY_SUFFIXES, Bounds2D, Heightmap, Region
from designer.verify import Check, Pos

# Lava is a hazard class of its own and ice, which a player who breaks it drops into water, is no ground to build a plot on.
WET_EXTRA = frozenset({"lava", "flowing_lava", "ice", "frosted_ice"})
# The bridge reads a chunk's main block layer only, so water under a lily pad, or in a waterlogged block, never arrives and the
# block's own name is all there is to read.
WATER_BORNE = frozenset({"waterlily", "lily_pad", "frog_spawn", "frogspawn", "mangrove_roots", "muddy_mangrove_roots", "sea_pickle"})
DOUBLE_PLANTS = frozenset({"tall_grass", "tall_dry_grass", "large_fern", "sunflower", "lilac", "rose_bush", "peony"})


def _is_coral(base: str) -> bool:
    return "coral" in base and not base.endswith("coral_block")


def is_wet(name: str) -> bool:
    base = base_name(name)
    return classify(name) == BlockClass.LIQUID or base in WET_EXTRA or base in WATER_BORNE or _is_coral(base)


def _kinds(palette: list[str]) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Per palette entry: wet, ground, and how far above the block's own cell the feet rest on it."""
    wet = np.zeros(len(palette), dtype=bool)
    ground = np.zeros(len(palette), dtype=bool)
    rise = np.zeros(len(palette), dtype=np.int16)
    for i, name in enumerate(palette):
        base = base_name(name)
        if is_wet(name):
            wet[i] = True
        elif classify(name) not in (BlockClass.AIR, BlockClass.DANGER) and not base.endswith(CANOPY_SUFFIXES):
            ground[i] = True
            rise[i] = int(box_top(name) + 0.5) - (base in DOUBLE_PLANTS)
    return wet, ground, rise


@dataclass(frozen=True)
class Land:
    """Per column of ``bounds``, as ``[z][x]``: the top is wet, the top is ground, and the feet's y on it."""

    bounds: Bounds2D
    wet: np.ndarray
    walk: np.ndarray
    feet: np.ndarray
    top: np.ndarray
    palette: list[str]

    @classmethod
    def from_heightmap(cls, hm: Heightmap) -> Land:
        if hm.top is None:
            raise ValueError("heightmap carries no top blocks; fetch it with need_top=True")
        wet, ground, rise = _kinds(hm.palette)
        filled = hm.filled()
        feet = (hm.heights + rise[hm.top]).astype(np.int32)
        return cls(hm.bounds, wet[hm.top] & filled, ground[hm.top] & filled, feet, hm.top, hm.palette)

    def local(self, x: int, z: int) -> tuple[int, int]:
        return self.bounds.local((x, z))

    def name_at(self, x: int, z: int) -> str:
        return self.palette[int(self.top[self.local(x, z)])]


def reach(walk: np.ndarray, feet: np.ndarray, start: tuple[int, int], max_up: int = 1, max_drop: int = 1) -> np.ndarray:
    """Every column a walk from ``start`` (local ``(iz, ix)``) reaches, as a bool ``[z][x]``.

    A frontier search over flattened arrays padded by one column, so no step reads past an edge. Each column enters the
    frontier once, so the work is the number of columns however long the way round.
    """
    nz, nx = walk.shape
    width = nx + 2
    open_ = np.zeros((nz + 2, width), dtype=bool)
    open_[1:-1, 1:-1] = walk
    level = np.zeros((nz + 2, width), dtype=np.int32)
    level[1:-1, 1:-1] = feet
    open_, level = open_.ravel(), level.ravel()
    seen = np.zeros(open_.size, dtype=bool)
    first = (start[0] + 1) * width + start[1] + 1
    if open_[first]:
        seen[first] = True
        frontier = np.array([first])
        while frontier.size:
            found = []
            for step in (1, -1, width, -width):
                to = frontier + step
                change = level[to] - level[frontier]
                to = to[open_[to] & ~seen[to] & (change <= max_up) & (-change <= max_drop)]
                seen[to] = True
                found.append(to)
            frontier = np.concatenate(found)
    return seen.reshape(nz + 2, width)[1:-1, 1:-1]


def _first(land: Land, mask: np.ndarray) -> str:
    iz, ix = np.argwhere(mask)[0]
    return f"({ix + land.bounds.min[0]}, {iz + land.bounds.min[1]})"


def _gate_problems(land: Land, under: Region, gate: ArchSpec) -> list[str]:
    """The ring of natural columns the pad is surrounded by and the blocks its fill rests on."""
    (fx0, fx1), (fz0, fz1), margin = gate.floor_x, gate.floor_z, gate.margin
    outer = Bounds2D((fx0 - margin, fz0 - margin), (fx1 + margin, fz1 + margin))
    if land.bounds.intersect(outer) != outer:
        return [f"the gate's pad and the {margin} columns round it, x {outer.min[0]}..{outer.max[0]} z {outer.min[1]}..{outer.max[1]}, are not all in the level"]
    ring = np.zeros(land.bounds.shape, dtype=bool)
    ring[land.bounds.slices(outer)] = True
    ring[land.bounds.slices(Bounds2D((fx0, fz0), (fx1, fz1)))] = False
    problems = []
    if n := int((land.wet & ring).sum()):
        problems.append(f"gate: {n} of {int(ring.sum())} columns within {margin} of the pad are water, lava or ice, first at {_first(land, land.wet & ring)}")
    wet = np.array([is_wet(name) for name in under.palette], dtype=bool)[under.blocks]
    if n := int(wet.sum()):
        problems.append(f"gate: {n} of {wet.size} blocks under the pad, at y {under.bounds.min[1]}, are water, lava or ice")
    return problems


def _percent(part: int, whole: int) -> str:
    return f"{100 * part / whole:.0f}%"


def plot_land_valid(
    heights: Heightmap, under: Region, gate: ArchSpec, start: Pos, cells: PlotCells, *,
    dry_plots: int, max_water_percent: int, max_drop: int = 1, start_name: str = "prison_gate",
) -> Check:
    """Every way the built level leaves the gate in water or a starter plot wet or cut off, or ``ok`` when none does.

    Plots ``0`` to ``dry_plots - 1`` must hold no water, lava or ice on top in their starter chunk, and the rest may be at
    most ``max_water_percent`` wet. A walk from ``start`` must reach at least one ground column of every plot's starter
    chunk, because the wilderness is closed to breaking and placing and an owner could not cross to one it cannot walk to.
    """
    land = Land.from_heightmap(heights)
    problems = _gate_problems(land, under, gate)
    reached = np.zeros(land.walk.shape, dtype=bool)
    if not land.bounds.contains(start[::2]):
        problems.append(f"{start_name} {start} is outside the level")
    elif not land.walk[land.local(start[0], start[2])]:
        problems.append(f"{start_name} {start} stands on a column whose top is {land.name_at(start[0], start[2])}, which is not ground")
    else:
        reached = reach(land.walk, land.feet, land.local(start[0], start[2]), 1, max_drop)
    failed: list[Pos] = []
    for cell in range(cells.count):
        cx, cz = cells.chunk(cell)
        box = Bounds2D((cx * CHUNK, cz * CHUNK), (cx * CHUNK + CHUNK - 1, cz * CHUNK + CHUNK - 1))
        if land.bounds.intersect(box) != box:
            problems.append(f"plot {cell} (chunk {cx}, {cz}): not in the level")
            continue
        at = land.bounds.slices(box)
        wet, walkable, got = int(land.wet[at].sum()), int(land.walk[at].sum()), int(reached[at].sum())
        why = []
        if cell < dry_plots:
            if wet:
                why.append(f"{wet} of {CHUNK * CHUNK} columns are water, lava or ice")
        elif wet * 100 > max_water_percent * CHUNK * CHUNK:
            why.append(f"{wet} of {CHUNK * CHUNK} columns ({_percent(wet, CHUNK * CHUNK)}) are water, lava or ice, over {max_water_percent}%")
        if not got:
            why.append(f"cut off from {start_name}, {got} of {walkable} ground columns reached")
        if why:
            problems.append(f"plot {cell} (chunk {cx}, {cz}): {'; '.join(why)}")
            failed.append((box.min[0] + CHUNK // 2, int(heights.heights[land.local(box.min[0] + CHUNK // 2, box.min[1] + CHUNK // 2)]), box.min[1] + CHUNK // 2))
    if problems:
        return Check(False, "; ".join(problems), failed)
    return Check(
        True,
        f"the gate stands on dry ground, plots 0 to {min(dry_plots, cells.count) - 1} are dry, plots {dry_plots} to {cells.count - 1} "
        f"are at most {max_water_percent}% water, and all {cells.count} are reached on foot from {start_name}",
    )
