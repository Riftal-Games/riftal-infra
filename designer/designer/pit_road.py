"""Where a step off the pit's rim road leads: into a pocket no step leads back from (riftal-infra#1893), or out of the prison (riftal-infra#1873)."""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

import numpy as np

from designer.pit_scan import SAFE_FALL, Walk, world_points
from designer.region import Bounds, Region
from designer.verify import Pos

# The feet level of the rim road, one above the rim zone's floor at y 227.
ROAD_Y = 228
# The top of the south stairs, where the pit_walk_rim_* checks start; the whole road is joined to it on the flat.
ROAD_START: Pos = (-11, ROAD_Y, 122)
# A fall of this many blocks costs no health (Living.php calculateFallDamage), so one longer is no way back.
HARMLESS_FALL = 3
# A sprint jump clears this many cells of open air from the cell jumped from, to a floor at the same level or lower;
# onto a lower floor it carries one further.
LEAP_LEVEL, LEAP_LOWER = 4, 5


@dataclass(frozen=True)
class Pocket:
    """A cell a step off the road leads to, and the road cells that step is taken from."""

    landing: Pos
    from_road: tuple[Pos, ...]


def _pos(bounds: Bounds, flat: int) -> Pos:
    x, y, z = world_points(bounds, np.array([flat]))[0].tolist()
    return x, y, z


def _road(walk: Walk, start: Pos) -> list[int]:
    """The cells at the level of ``start`` joined to it by steps that stay at that level, in the order they were reached."""
    bounds = walk.region.bounds
    plane = bounds.shape[1] * bounds.shape[2]
    first = int(np.ravel_multi_index(bounds.local(start), bounds.shape))
    if not walk.stand.reshape(-1)[first]:
        raise ValueError(f"no one can stand at the road's start {start}")
    seen, queue = {first}, [first]
    for cur in queue:
        for nb, _ in walk.steps.moves(cur):
            if nb // plane == first // plane and nb not in seen:
                seen.add(nb)
                queue.append(nb)
    return queue


def road(region: Region, start: Pos = ROAD_START) -> set[Pos]:
    """Where a player can stand on the rim road: the cells at ``start``'s level joined to it on the flat."""
    return {_pos(region.bounds, cell) for cell in _road(Walk(region), start)}


def pockets(region: Region, start: Pos = ROAD_START) -> list[Pocket]:
    """Every cell a player can step to from the rim road that no steps lead back from to the road, but by a fall over ``HARMLESS_FALL``.

    The road is the cells at ``start``'s level joined to it on the flat. A drop from any other floor, such as a corner
    tower's upper floors, begins off the road and is not looked at.
    """
    walk = Walk(region)
    steps, bounds = walk.steps, region.bounds
    plane = bounds.shape[1] * bounds.shape[2]
    order = _road(walk, start)
    on_road = set(order)
    landings: dict[int, list[int]] = {}
    for cur in order:
        for nb, _ in steps.moves(cur):
            if nb not in on_road:
                landings.setdefault(nb, []).append(cur)
    found = []
    for landing, ways in landings.items():
        seen, wave, home = {landing}, [landing], False
        for cur in wave:
            for nb, _ in steps.moves(cur):
                if nb in on_road:
                    home = True
                    break
                if nb not in seen and cur // plane - nb // plane <= HARMLESS_FALL:
                    seen.add(nb)
                    wave.append(nb)
            if home:
                break
        if not home:
            found.append(Pocket(_pos(bounds, landing), tuple(sorted(_pos(bounds, w) for w in ways))))
    return sorted(found, key=lambda p: p.landing)


@dataclass(frozen=True)
class Leak:
    """A cell a player stands in inside the prison, and the cells outside the wall a step, a drop or a leap from it reaches."""

    at: Pos
    to: tuple[Pos, ...]


def outside_mask(bounds: Bounds, index: Mapping[str, Any]) -> np.ndarray:
    """The cells past the rim's outer radius and below its floor, the rock round the prison, which ``pit_scan.name_places`` calls outside the wall."""
    rim = index["zones"]["rim"]
    cx, cz = index["centres"]["pit"]
    ny, nz, nx = bounds.shape
    z = np.arange(nz).reshape(nz, 1) + (bounds.min[2] - cz)
    x = np.arange(nx).reshape(1, nx) + (bounds.min[0] - cx)
    past = np.hypot(x, z) > rim["r"][1]
    below = np.arange(ny) + bounds.min[1] < rim["min"][1]
    return below[:, None, None] & past[None, :, :]


def gate_mask(bounds: Bounds, index: Mapping[str, Any]) -> np.ndarray:
    """The cells of the main gate's tunnel, barbican and forecourt, the one way out."""
    mask = np.zeros(bounds.shape, dtype=bool)
    for box in map(Bounds.from_json, index["gate"].values()):
        if (inside := bounds.intersect(box)) is not None:
            mask[bounds.slices(inside)] = True
    return mask


def leaps(walk: Walk, cur: int) -> list[int]:
    """The cells a sprint jump from ``cur`` lands in, across at least one cell with no floor.

    The body is two cells tall and a jump lifts it a block and a quarter, so every cell crossed is open at the head and the cell
    above it, while a block at the feet, a step or a low wall, is jumped over. A neighbour that holds a floor is a step, which
    ``Steps.moves`` already gives.
    """
    steps = walk.steps
    ny, nz, nx = steps.shape
    plane = nz * nx
    passable, stand = steps.passable, steps.stand
    y, own = divmod(cur, plane)
    z, x = divmod(own, nx)
    lands = []
    if y + 2 >= ny:
        return lands
    for dz, dx in steps.SIDES:
        for n in range(1, LEAP_LOWER + 1):
            z2, x2 = z + dz * n, x + dx * n
            if not (0 <= z2 < nz and 0 <= x2 < nx):
                break
            col = z2 * nx + x2
            if stand[y * plane + col]:
                if n > 1 and n <= LEAP_LEVEL:
                    lands.append(y * plane + col)
                break
            if not all(passable[(y + h) * plane + col] for h in (1, 2)):
                break
            if n > 1:
                for drop in range(1, SAFE_FALL + 1):
                    if y - drop < 1:
                        break
                    cell = (y - drop) * plane + col
                    if stand[cell]:
                        lands.append(cell)
                        break
                    if not passable[cell]:
                        break
    return lands


def _inside(region: Region, index: Mapping[str, Any], start: Pos, leap: bool) -> tuple[list[int], dict[int, set[int]]]:
    """The cells reached from ``start`` inside the prison in the order they were reached, and each one's steps outside the wall."""
    walk = Walk(region)
    bounds = region.bounds
    out, gate = outside_mask(bounds, index).reshape(-1), gate_mask(bounds, index).reshape(-1)
    first = int(np.ravel_multi_index(bounds.local(start), bounds.shape))
    if not walk.stand.reshape(-1)[first]:
        raise ValueError(f"no one can stand at the start {start}")
    seen, queue, found = {first}, [first], {}
    for cur in queue:
        reached = [nb for nb, _ in walk.steps.moves(cur)]
        if leap:
            reached += leaps(walk, cur)
        for nb in reached:
            if gate[nb]:
                continue
            if out[nb]:
                found.setdefault(cur, set()).add(nb)
            elif nb not in seen:
                seen.add(nb)
                queue.append(nb)
    return queue, found


def leaks(region: Region, index: Mapping[str, Any], start: Pos = ROAD_START, *, leap: bool = True) -> list[Leak]:
    """Every cell a player can stand in from which a step, a drop or a sprint jump leads outside the wall, but through the main gate.

    The walk begins at ``start`` and goes wherever the steps of ``pit_scan.Walk`` lead, with every door open. No cell of the
    gate is entered, so the forecourt and what lies past it are reached only by the gate. A cell outside the wall is not
    walked on from: the first step into it is the leak.
    """
    bounds = region.bounds
    _, found = _inside(region, index, start, leap)
    return sorted((Leak(_pos(bounds, cur), tuple(sorted(_pos(bounds, nb) for nb in nbs))) for cur, nbs in found.items()), key=lambda leak: leak.at)


def reached(region: Region, index: Mapping[str, Any], start: Pos = ROAD_START, *, leap: bool = True) -> set[Pos]:
    """Where a player can stand from ``start`` without leaving the prison."""
    return {_pos(region.bounds, cell) for cell in _inside(region, index, start, leap)[0]}
