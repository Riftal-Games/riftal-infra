"""The plots level's layout rules over its index entries (spec 017 criteria 3 and 15, spec 032 criterion 1).

The cell grid and the world edge are two regions of the ``plots`` world, each found by its tag, with the maths of
riftal-game's ``PlotGrid``: cells sit ``max_plot_side_chunks + border_chunks`` chunks apart round the grid's centre chunk,
and a cell exists only when its whole reserved square lies inside the grid. The gate is closed to every change, so its
region may share no block with a reserved square, a PvP zone or the outside of the edge.
"""

from __future__ import annotations

from designer.builders.arch import REGION_TAG as GATE_TAG
from designer.region import Bounds
from designer.verify import Check
from designer.world_index import Location, NamedRegion, WorldIndex

GRID_TAG, EDGE_TAG, PVP_TAG = "plot_grid", "world_edge", "pvp_zone"
CHUNK = 16


def _tagged(index: WorldIndex, world: str, tag: str) -> list[NamedRegion]:
    return [r for r in index.regions_tagged(tag) if r.world == world]


def _footprint(box: Bounds) -> tuple[int, int, int, int]:
    return box.min[0], box.min[2], box.max[0], box.max[2]


def _meet(a: tuple[int, int, int, int], b: tuple[int, int, int, int]) -> bool:
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]


def _shape(region: NamedRegion) -> tuple[list[str], int]:
    """What is wrong with a grid or edge region, and its chunks per side."""
    x0, z0, x1, z1 = _footprint(region.bounds)
    problems = []
    if any(v % CHUNK for v in (x0, z0)) or any((v + 1) % CHUNK for v in (x1, z1)):
        problems.append(f"{region.name!r} does not start and end on chunk edges in x and z")
    if x1 - x0 != z1 - z0:
        problems.append(f"{region.name!r} is not square")
    side = (x1 + 1 - x0) // CHUNK
    if side % 2 == 0:
        problems.append(f"{region.name!r} has an even {side} chunks a side, so it has no centre chunk")
    return problems, side


def plots_layout(index: WorldIndex, world: str, location: str, max_plot_side_chunks: int, border_chunks: int) -> Check:
    """Every way the ``plots`` level's regions break the rules above, or ``ok`` when none does."""
    found = {tag: _tagged(index, world, tag) for tag in (GRID_TAG, EDGE_TAG, GATE_TAG)}
    if bad := [f"{len(found[tag])} regions tagged {tag!r} in {world!r}, not one" for tag in found if len(found[tag]) != 1]:
        return Check(False, "; ".join(bad))
    (grid,), (edge,), (gate,) = found[GRID_TAG], found[EDGE_TAG], found[GATE_TAG]
    problems: list[str] = []
    sides = {}
    for region in (grid, edge):
        wrong, sides[region.name] = _shape(region)
        problems += wrong
    if problems:
        return Check(False, "; ".join(problems))
    g, e, w = _footprint(grid.bounds), _footprint(edge.bounds), _footprint(gate.bounds)
    if not (e[0] <= g[0] and e[1] <= g[1] and g[2] <= e[2] and g[3] <= e[3]):
        problems.append(f"{grid.name!r} is not inside {edge.name!r}")
    half, edge_half = (sides[grid.name] - 1) // 2, (sides[edge.name] - 1) // 2
    centre, edge_centre = (g[0] // CHUNK + half, g[1] // CHUNK + half), (e[0] // CHUNK + edge_half, e[1] // CHUNK + edge_half)
    if centre != edge_centre:
        problems.append(f"{grid.name!r} is centred on chunk {centre}, {edge.name!r} on chunk {edge_centre}")
    reach, spacing = (max_plot_side_chunks - 1) // 2, max_plot_side_chunks + border_chunks
    if half < reach:
        problems.append(f"{grid.name!r} holds no whole {max_plot_side_chunks}-chunk plot")
    else:
        rings = (half - reach) // spacing
        for i in range(-rings, rings + 1):
            for j in range(-rings, rings + 1):
                (cx, cz) = (centre[0] + spacing * i, centre[1] + spacing * j)
                square = (CHUNK * (cx - reach), CHUNK * (cz - reach), CHUNK * (cx + reach + 1) - 1, CHUNK * (cz + reach + 1) - 1)
                if _meet(w, square):
                    problems.append(f"{gate.name!r} meets the reserved square of the cell at offset ({i}, {j}), blocks x {square[0]}..{square[2]} and z {square[1]}..{square[3]}")
    if not (e[0] <= w[0] and e[1] <= w[1] and w[2] <= e[2] and w[3] <= e[3]):
        problems.append(f"{gate.name!r} is not inside {edge.name!r}")
    for zone in index.regions:
        if zone.world == world and (PVP_TAG in zone.tags or zone.meta.get("role") == PVP_TAG) and _meet(w, _footprint(zone.bounds)):
            problems.append(f"{gate.name!r} meets the PvP zone {zone.name!r}")
    try:
        spot = index.resolve(location)
    except KeyError:
        problems.append(f"{location!r} is not in the index")
    else:
        if not isinstance(spot, Location) or spot.world != world or not gate.bounds.contains(spot.pos):
            problems.append(f"{location!r} is not a location inside {gate.name!r}")
    return Check(False, "; ".join(problems)) if problems else Check(True, f"{gate.name!r} stands in a border strip, inside {edge.name!r}")
