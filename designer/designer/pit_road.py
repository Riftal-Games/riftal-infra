"""Pockets off the pit's rim road: a step down from the road into a place no step leads back from (riftal-infra#1893)."""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from designer.pit_scan import Walk, world_points
from designer.region import Bounds, Region
from designer.verify import Pos

# The feet level of the rim road, one above the rim zone's floor at y 227.
ROAD_Y = 228
# The top of the south stairs, where the pit_walk_rim_* checks start; the whole road is joined to it on the flat.
ROAD_START: Pos = (-11, ROAD_Y, 122)
# A fall of this many blocks costs no health (Living.php calculateFallDamage), so one longer is no way back.
HARMLESS_FALL = 3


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
