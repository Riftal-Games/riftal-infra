"""Standing, pathing, travel time, light, floor and mine checks over a ``Region``. Pure numpy, no server."""

from __future__ import annotations

import heapq
import math
from collections.abc import Sequence
from dataclasses import dataclass, field
from typing import Any

import numpy as np

from designer.blocks import AIR, FEET_CELL_HEADROOM, UNMAPPED, BlockClass, box_top, format_name, is_tall_floor, is_unmapped, parse_name
from designer.builders.mine_spec import FARMLAND, SIDES, WETNESS_STATE, MineSpec
from designer.region import Bounds, LightRegion, Region
from designer.reset_states import RESET_STATES

# Bedrock player speeds on level ground, blocks per second.
WALK_SPEED = 4.317
SPRINT_SPEED = 5.612

# A default corridor grows the endpoints' bounding box this far in y. A route
# rarely climbs or drops more than a few storeys between two points that a
# check names together, and every extra layer is another plane of nodes.
MARGIN_Y = 8

# Move costs in blocks: a step up is a jump, a drop is a short fall.
STEP_UP = 0.5
DROP = 0.25

# The client scales horizontal motion by 0.25 while its hitbox touches a web,
# so a step into one takes four steps' time. The server has no say in it:
# pmmp-core's Cobweb.php:36 only resets fall distance.
WEB_COST = 4.0

# The most the feet rise in one move, in half blocks: a jump gains 1.25 blocks (Living.php jumpVelocity), a walk 0.6 (Player.php stepHeight).
JUMP_RISE, WALK_RISE = 2.5, 1.2

# Blocks below the feet within which a warp must find solid ground.
LANDING = 3

# A cell and its eight neighbours, as ``(dz, dx)``.
RING = [(dz, dx) for dz in (-1, 0, 1) for dx in (-1, 0, 1)]

# How many offending cells a whole-region check names: enough to see the
# shape of the problem, few enough to read.
LIGHT_WORST = 20
HOLES_REPORTED = 50
LEAKS_REPORTED = 20

LIGHT_KINDS = ("block", "sky", "max")

# MineSpec refuses an ores key whose base is not a block id, so no key can spell
# a canonical name with this appended.
NOT_RESET_STATE = " (not its reset state)"

# Farmland at wetness 0 turns to dirt on its first random tick with no event for a plugin to cancel, and the
# crop above it pops.
MIN_WETNESS = 1

Pos = tuple[int, int, int]


@dataclass
class Check:
    ok: bool
    detail: str
    coords: list[Pos] = field(default_factory=list)
    data: dict[str, Any] = field(default_factory=dict)


@dataclass
class PathResult(Check):
    """``path`` is world ``(x, y, z)`` per step, ``length`` its cost in blocks, ``explored`` the closed nodes."""

    path: list[Pos] = field(default_factory=list)
    length: float = 0.0
    explored: int = 0


@dataclass
class TravelResult(Check):
    seconds: float = 0.0
    blocks: float = 0.0
    path: list[Pos] = field(default_factory=list)


@dataclass
class MineResult(Check):
    """``leaks`` are padding cells the interior reaches; ``composition`` observed fractions; ``deviations`` their distance from the spec."""

    leaks: list[Pos] = field(default_factory=list)
    entrances_found: int = 0
    composition: dict[str, float] = field(default_factory=dict)
    deviations: dict[str, float] = field(default_factory=dict)


def stand_mask(region: Region) -> np.ndarray:
    """Bool ``[y][z][x]``: a player can stand with feet in the cell. See ``Region.stand_mask``."""
    return region.stand_mask()


def _block(pos: Sequence[float]) -> Pos:
    """World ``(x, y, z)`` of the block ``pos`` falls in.

    Each coordinate is floored, because block ``n`` spans ``[n, n + 1)``, so
    ``-0.5`` is in block ``-1``. ``int()`` truncates toward zero, which is the
    wrong block for every negative fraction.
    """
    x, y, z = (math.floor(v) for v in pos)
    return x, y, z


def _snap(mask: np.ndarray, bounds: Bounds, pos: Sequence[float], radius: int) -> tuple[int, int, int] | None:
    """Local ``(iy, iz, ix)`` of the nearest standable cell within Chebyshev ``radius`` of the block ``pos`` is in."""
    ix, iy, iz = (p - lo for p, lo in zip(_block(pos), bounds.min, strict=True))
    lo = tuple(max(i - radius, 0) for i in (iy, iz, ix))
    hi = tuple(min(i + radius, n - 1) for i, n in zip((iy, iz, ix), mask.shape))
    if any(a > b for a, b in zip(lo, hi)):
        return None
    hits = np.argwhere(mask[lo[0]:hi[0] + 1, lo[1]:hi[1] + 1, lo[2]:hi[2] + 1]) + lo
    if not len(hits):
        return None
    nearest = hits[int(((hits - (iy, iz, ix)) ** 2).sum(axis=1).argmin())]
    return int(nearest[0]), int(nearest[1]), int(nearest[2])


def _world(box: Bounds, local: Sequence[int]) -> Pos:
    iy, iz, ix = (int(v) for v in local)
    return ix + box.min[0], iy + box.min[1], iz + box.min[2]


def path_exists(
    region: Region, a: Sequence[float], b: Sequence[float], *,
    max_nodes: int = 200_000, corridor: Bounds | None = None, margin: int = 16,
    max_drop: int = 1, snap_radius: int = 2, jump: bool = True,
) -> PathResult:
    """A* from ``a`` to ``b`` over standable cells, four horizontal moves, up one, down ``max_drop``.

    Both ends snap to the nearest standable cell within ``snap_radius``. The
    search covers ``corridor``, or the endpoints' box grown by ``margin`` in x
    and z, clipped to the region. Costs are 1.0 per horizontal move, or
    ``WEB_COST`` onto a cell with a web at the feet or head, plus ``STEP_UP``
    per block climbed and ``DROP`` per block fallen, so ``length`` is in
    blocks of open walking. The heuristic charges the open-ground rates, so it
    never overestimates. A step up onto a fence, wall or closed fence gate
    (``is_tall_floor``) is open only from another such floor, with the third
    cell above the feet clear for the head; a step up from one onto ordinary
    ground is a 0.5 rise and needs only the usual two. A level step or a drop
    off a tall floor needs that third cell clear in the column it enters, and
    a level step onto one needs it clear above the origin. No step stands on
    an unmapped block; when the route exists only over one, the result fails
    as ``path only over`` it, with ``path`` that route and ``coords`` its
    unmapped floor cells.

    With ``jump`` off a step up is open only as far as a player walks up by
    itself, half a block (``walk_edges``): onto a bottom slab or the low side of
    a stair, from a floor that reaches the top of its block on the side left by.
    Either way the rise is between the true tops, at most ``JUMP_RISE`` or ``WALK_RISE``.
    """
    found = _search(region, stand_mask(region), a, b, max_nodes, corridor, margin, max_drop, snap_radius, jump)
    if found.ok or not region.unmapped().any():
        return found
    over = _search(region, region.stand_mask(unmapped_floor=True), a, b, max_nodes, corridor, margin, max_drop, snap_radius, jump)
    if not over.ok:
        return found
    floors = [(x, y - 1, z) for x, y, z in over.path if is_unmapped(region.get(x, y - 1, z))]
    return PathResult(
        False, f"path only over {UNMAPPED_NOTE}", floors, over.data,
        path=over.path, length=over.length, explored=found.explored + over.explored,
    )


def walk_edges(name: str) -> tuple[list[float], list[float]]:
    """``(enter, leave)`` heights of a block's top in half blocks, one per side in the order east, west, south, north.

    ``enter`` is the lowest height a player steps onto from that side and ``leave`` the highest it can
    step off from there. A stair's index in that order is its ``weirdo_direction``, the side it rises
    towards; its corner shapes are not modelled. Any other shape is as high as its ``box_top``, and a
    block a player walks through counts as a full one.
    """
    base, states = parse_name(name)
    base = base.rpartition(":")[2]
    if base.endswith("_stairs") and states.get("upside_down_bit") != "true":
        up = int(states.get("weirdo_direction", "0"))
        low = up ^ 1
        return [2 if side == up else 1 for side in range(4)], [1 if side == low else 2 for side in range(4)]
    top = box_top(name)
    height = 2 * top if top > FEET_CELL_HEADROOM else 2
    return [height] * 4, [height] * 4


class Steps:
    """The one-step rules of ``path_exists`` over the cells of ``box``, each named by its flat ``[y][z][x]`` index.

    ``mask`` marks the cells a player can be in. ``climb``, a mask inside it, marks the ladder cells, which join up
    and down; ``path_exists`` gives none, so it does not climb. The masks are bytes, which index faster than arrays.
    """
    # East, west, south, north as ``(dz, dx)``: the side order of ``walk_edges``.
    SIDES = ((0, 1), (0, -1), (1, 0), (-1, 0))

    def __init__(
        self, region: Region, mask: np.ndarray, box: Bounds, *, max_drop: int, jump: bool = True, climb: np.ndarray | None = None, max_fall: float = math.inf,
    ) -> None:
        at = region.bounds.slices(box)
        self.shape, self.max_drop, self.max_fall = box.shape, max_drop, 2 * max_fall
        self.stand, self.passable = mask[at].tobytes(), region.passable()[at].tobytes()
        self.tall = region.on_tall_floor()[at].tobytes()
        self.climb = None if climb is None else climb[at].tobytes()
        self.rise = JUMP_RISE if jump else WALK_RISE
        self.enter, self.leave = zip(*(walk_edges(name) for name in region.palette))
        self.edge = self.enter
        if jump:
            # A jump leaves a stair from its higher half, and lands on the lower one from the low side or by ``_overhang``.
            self.enter, self.leave = self.leave, [[max(edges)] * 4 for edges in self.leave]
        # A carpet or thin snow in the cell of the feet, which class PASSABLE, lifts them.
        self.lift = [2 + 2 * top if 0 < (top := box_top(name)) <= FEET_CELL_HEADROOM else 0 for name in region.palette]
        self.blocks = np.ascontiguousarray(region.blocks[at]).reshape(-1).data

    def _height(self, edges: Sequence[Sequence[float]], cell: int, side: int) -> float:
        """How high the feet are in ``cell``, in half blocks above the bottom of the block under it."""
        return max(edges[self.blocks[cell - self.shape[1] * self.shape[2]]][side], self.lift[self.blocks[cell]])

    def moves(self, cur: int) -> list[tuple[int, float]]:
        """Each cell one step from ``cur``, with what the climb or the drop adds to the cost of the step."""
        ny, nz, nx = self.shape
        plane = nz * nx
        stand, passable, tall = self.stand, self.passable, self.tall
        y, own = divmod(cur, plane)
        z, x = divmod(own, nx)
        ladder = self.climb is not None and self.climb[cur]
        out: list[tuple[int, float]] = []
        for side, (dz, dx) in enumerate(self.SIDES):
            z2, x2 = z + dz, x + dx
            if not (0 <= z2 < nz and 0 <= x2 < nx):
                continue
            col = z2 * nx + x2
            level = y * plane + col
            # A ladder carries the feet up to its own cell, whatever is under it.
            reach = self.rise + max(self._height(self.leave, cur, side), 2 if ladder else 0)
            # On a tall floor the head reaches the third cell above the feet, so a level step or a drop
            # off one carries it into that cell of the neighbour column, and a level step onto one lifts
            # it into that cell above the origin while the feet are still there.
            third = y + 2 < ny
            off_tall = not tall[cur] or (third and passable[(y + 2) * plane + col])
            onto = off_tall and (not tall[level] or (third and passable[(y + 2) * plane + own]))
            if stand[level] and onto and self._height(self.enter, level, side ^ 1) <= reach:
                out.append((level, 0.0))
            # Two cells up is in reach only from a high top onto a low one: from a fence onto a bottom slab.
            for up in (1, 2):
                nb = level + up * plane
                if y + up + 1 < ny and stand[nb] and 2 * up + self._height(self.edge, nb, side ^ 1) <= reach:
                    # The head passes every cell up to where it ends, a third one above the feet on a tall floor.
                    head = y + up + 1 + tall[nb]
                    lands = 2 * up + self._height(self.enter, nb, side ^ 1) <= reach or self._overhang(nb, (z, x), (z2, x2))
                    if lands and head < ny and all(passable[h * plane + own] for h in range(y + 2, head + 1)):
                        out.append((nb, STEP_UP * up))
            # The head enters the neighbour column before the feet leave the ledge.
            if off_tall and passable[(y + 1) * plane + col]:
                out += self._fall(y, col, self._height(self.edge, cur, side))
        if ladder:
            if y + 1 < ny and self.climb[cur + plane]:
                out.append((cur + plane, STEP_UP))
            out += self._fall(y, own, 2)
        return out

    def _overhang(self, nb: int, *columns: tuple[int, int]) -> bool:
        """Whether a jump across the rise of the stair under ``nb`` can land on its lower half: that is 0.5 wide and a player 0.6,
        so the cells on its low side of both ``columns``, the one left and the stair's, have to be open."""
        nz, nx = self.shape[1:]
        y, low = nb // (nz * nx),self.SIDES[self.enter[self.blocks[nb - nz * nx]].index(1)]
        beside = [(z + low[0], x + low[1]) for z, x in columns]
        return all(0 <= z < nz and 0 <= x < nx and self.passable[(h * nz + z) * nx + x] for z, x in beside for h in (y - 1, y, y + 1))

    def _fall(self, y: int, col: int, feet: float) -> list[tuple[int, float]]:
        """The cell of column ``col`` a player drops into from ``feet`` high in ``y``, within ``max_drop`` cells and ``max_fall`` blocks."""
        plane = self.shape[1] * self.shape[2]
        for d in range(1, self.max_drop + 1):
            land = (y - d) * plane + col
            if y - d < 1 or not self.passable[land + plane]:
                break
            if self.stand[land]:
                fallen = 2 * d + feet - max(self._height(self.leave, land, side) for side in range(4))
                return [(land, DROP * d)] if fallen <= self.max_fall else []
        return []


def _search(
    region: Region, mask: np.ndarray, a: Sequence[float], b: Sequence[float],
    max_nodes: int, corridor: Bounds | None, margin: int, max_drop: int, snap_radius: int, jump: bool,
) -> PathResult:
    """``path_exists`` over the standable cells of ``mask``."""
    start = _snap(mask, region.bounds, a, snap_radius)
    if start is None:
        return PathResult(False, "start not standable", [_block(a)])
    goal = _snap(mask, region.bounds, b, snap_radius)
    if goal is None:
        return PathResult(False, "goal not standable", [_block(b)])
    start_w, goal_w = _world(region.bounds, start), _world(region.bounds, goal)
    if corridor is None:
        corridor = Bounds(start_w, goal_w).expand(margin, "xz").expand(MARGIN_Y, "y")
    box = region.bounds.intersect(corridor)
    data: dict[str, Any] = {"start": start_w, "goal": goal_w, "corridor": box.to_json() if box else None}
    if box is None or not (box.contains(start_w) and box.contains(goal_w)):
        return PathResult(False, "no path", [], data)

    at = region.bounds.slices(box)
    ny, nz, nx = box.shape
    plane = nz * nx
    steps = Steps(region, mask, box, max_drop=max_drop, jump=jump)
    step = np.where(region.web_mask()[at], WEB_COST, 1.0).ravel().tolist()
    g = np.full(ny * plane, np.inf, dtype=np.float32)
    closed = np.zeros(ny * plane, dtype=bool)
    parent = np.full(ny * plane, -1, dtype=np.int32)
    (sy, sz, sx), (gy, gz, gx) = box.local(start_w), box.local(goal_w)
    s, t = (sy * nz + sz) * nx + sx, (gy * nz + gz) * nx + gx

    def h(y: int, z: int, x: int) -> float:
        dy = gy - y
        return abs(gx - x) + abs(gz - z) + (STEP_UP * dy if dy > 0 else -DROP * dy)

    g[s] = 0.0
    heap = [(h(sy, sz, sx), s)]
    explored = 0
    detail = "no path"
    while heap:
        _, cur = heapq.heappop(heap)
        if closed[cur]:
            continue
        if cur == t:
            path = []
            while cur >= 0:
                y, rest = divmod(cur, plane)
                path.append(_world(box, (y, *divmod(rest, nx))))
                cur = int(parent[cur])
            path.reverse()
            return PathResult(True, "path found", [], data, path=path, length=float(g[t]), explored=explored)
        closed[cur] = True
        explored += 1
        if explored >= max_nodes:
            detail = "node cap reached"
            break
        base = float(g[cur])
        for nb, extra in steps.moves(cur):
            cost = base + extra + step[nb]
            if not closed[nb] and cost < g[nb]:
                g[nb] = cost
                parent[nb] = cur
                y2, rest = divmod(nb, plane)
                heapq.heappush(heap, (cost + h(y2, *divmod(rest, nx)), nb))

    seen = np.flatnonzero(closed)
    ys, rest = np.divmod(seen, plane)
    zs, xs = np.divmod(rest, nx)
    order = np.argsort((ys - gy) ** 2 + (zs - gz) ** 2 + (xs - gx) ** 2, kind="stable")[:5]
    hints = [_world(box, (int(ys[i]), int(zs[i]), int(xs[i]))) for i in order]
    return PathResult(False, detail, hints, data, explored=explored)


def travel_time(
    region: Region, a: Sequence[float], b: Sequence[float], *, speed: float = WALK_SPEED, **path_kwargs: Any
) -> TravelResult:
    """Seconds to walk the cheapest path from ``a`` to ``b`` at ``speed`` blocks per second."""
    if speed <= 0:
        raise ValueError(f"speed must be positive, got {speed}")
    found = path_exists(region, a, b, **path_kwargs)
    if not found.ok:
        return TravelResult(False, found.detail, found.coords, found.data)
    seconds = found.length / speed
    return TravelResult(
        True, f"{found.length:.2f} blocks in {seconds:.2f} s", [], found.data,
        seconds=seconds, blocks=found.length, path=found.path,
    )


def _within(mask: np.ndarray, iy: int, iz: int, ix: int, n: int) -> bool:
    """A ``mask`` cell among the ``n`` cells from ``(iy, iz, ix)`` downward; cells below the region count as not in it."""
    return bool(mask[max(iy - n + 1, 0):iy + 1, iz, ix].any())


# An unmapped block classes SOLID, so without naming it a designer reads an ordinary wall or
# floor where the world may hold kelp, water or anything else the core does not know.
UNMAPPED_NOTE = f"a block the core does not map ({UNMAPPED})"


def _obstruction(region: Region, cells: list[Pos]) -> Check:
    unmapped = [c for c in cells if is_unmapped(region.get(*c))]
    if unmapped:
        return Check(False, f"hitbox blocked by {UNMAPPED_NOTE}", unmapped)
    return Check(False, "hitbox blocked", cells)


def entity_clear(region: Region, pos: Sequence[float]) -> Check:
    """A 1x2 hitbox with its feet at ``pos`` is free and whatever it rests on is walkable.

    Feet and head must be passable; a danger block there fails as ``hitbox in
    danger``, else a liquid as ``hitbox in liquid``, any other obstruction as
    ``hitbox blocked``, or ``hitbox blocked by`` an unmapped block when one is
    among them. The support is the first block below the feet that is neither
    air nor passable, and it must be solid and mapped, because a player over
    liquid sinks and over danger burns. A column with no support inside the
    region obstructs nothing here; ``warp_safe`` is the check that demands a
    landing. On a floor taller than one block directly under the feet, the
    cell two above the feet must be passable too, and passes when it is
    outside the region, as the head cell does. ``coords`` names the offending
    cells. A fractional ``pos`` means the block it falls in, each coordinate
    floored. ``pos`` outside the region is a failed check, not a crash, for a
    caller that did not fetch around it first.
    """
    at = _block(pos)
    if not region.bounds.contains(at):
        return Check(False, f"{at} is outside the fetched region {region.bounds.min}..{region.bounds.max}", [at])
    iy, iz, ix = region.bounds.local(at)
    x, y, z = at
    classes, passable = region.classes(), region.passable()
    blocked = [d for d in (0, 1) if iy + d < classes.shape[0] and not passable[iy + d, iz, ix]]
    # A berry bush or wither rose in the hitbox hurts rather than obstructs, so
    # it is named ahead of any solid cell beside it.
    danger = [d for d in blocked if classes[iy + d, iz, ix] == BlockClass.DANGER]
    if danger:
        return Check(False, "hitbox in danger", [(x, y + d, z) for d in danger])
    # Water lets a player move through it, so a designer reading "blocked"
    # would look for a wall that is not there.
    liquid = [d for d in blocked if classes[iy + d, iz, ix] == BlockClass.LIQUID]
    if liquid:
        return Check(False, "hitbox in liquid", [(x, y + d, z) for d in liquid])
    if blocked:
        return _obstruction(region, [(x, y + d, z) for d in blocked])
    support = np.flatnonzero(~passable[:iy, iz, ix])
    if len(support):
        top = int(support[-1])
        kind = BlockClass(int(classes[top, iz, ix]))
        if kind != BlockClass.SOLID:
            return Check(False, f"floor is {kind.name.lower()}", [(x, y - (iy - top), z)])
        if is_unmapped(region.get(x, y - (iy - top), z)):
            return Check(False, f"floor is {UNMAPPED_NOTE}", [(x, y - (iy - top), z)])
        # Standing on a tall floor (is_tall_floor) puts the head half a block into the cell
        # two above the feet.
        if top == iy - 1 and is_tall_floor(region.get(x, y - 1, z)):
            if iy + 2 < classes.shape[0] and not passable[iy + 2, iz, ix]:
                return _obstruction(region, [(x, y + 2, z)])
    return Check(True, "clear")


def warp_safe(region: Region, pos: Sequence[float]) -> Check:
    """``entity_clear`` at ``pos``, plus a landing a warp can drop a player onto.

    In order: the hitbox check; a solid block within ``LANDING`` blocks below
    the feet, so a warp over a hole or a void column is refused; no liquid or
    danger in the 3x3 at floor, feet or head level, because the first step off
    the warp goes in any direction and a lava floor is the same death as a
    lava wall; no unmapped block in those same cells, since it may be either;
    and no cell in the 3x3 at floor level that is a hole deeper
    than ``LANDING``, so that step cannot be a fall either. An unmapped
    block is no landing, and a ring cell whose only landing is one fails
    last, as ``floor ring lands only on`` it, naming those blocks.
    ``detail`` names the first rule that fails and ``coords`` the cells that
    break it. Cells outside the region are unknown: they never offend, and
    they never count as solid. ``pos`` itself outside the region is a failed
    check, not a crash: a warp target is often hand-typed, and a fetch that
    missed it by a block is exactly the case this check exists to catch.
    """
    clear = entity_clear(region, pos)
    if not clear.ok:
        return clear
    x, y, z = at = _block(pos)
    iy, iz, ix = region.bounds.local(at)
    classes, unmapped_at = region.classes(), region.unmapped()
    solid = (classes == BlockClass.SOLID) & ~unmapped_at
    ny, nz, nx = classes.shape
    if not _within(solid, iy - 1, iz, ix, LANDING):
        return Check(False, f"no solid within {LANDING} below", [(x, y - 1, z)])
    around = [(dz, dx) for dz, dx in RING if 0 <= iz + dz < nz and 0 <= ix + dx < nx]
    hazards = [
        (x + dx, y + dy, z + dz)
        for dy in (-1, 0, 1) if 0 <= iy + dy < ny
        for dz, dx in around
        if classes[iy + dy, iz + dz, ix + dx] in (BlockClass.LIQUID, BlockClass.DANGER)
    ]
    if hazards:
        return Check(False, "liquid or danger beside the hitbox", hazards)
    unmapped = [
        (x + dx, y + dy, z + dz)
        for dy in (-1, 0, 1) if 0 <= iy + dy < ny
        for dz, dx in around
        if is_unmapped(region.get(x + dx, y + dy, z + dz))
    ]
    if unmapped:
        return Check(False, f"{UNMAPPED_NOTE} beside the hitbox", unmapped)
    open_ring = [
        (dz, dx) for dz, dx in around
        if (dz, dx) != (0, 0) and not _within(solid, iy - 1, iz + dz, ix + dx, LANDING + 1)
    ]
    holes = [(x + dx, y - 1, z + dz) for dz, dx in open_ring if not _within(unmapped_at, iy - 1, iz + dz, ix + dx, LANDING + 1)]
    if holes:
        return Check(False, f"hole deeper than {LANDING} in the floor ring", holes)
    landings = [
        (x + dx, y - d, z + dz)
        for dz, dx in open_ring
        for d in range(2, LANDING + 2) if iy - d >= 0 and unmapped_at[iy - d, iz + dz, ix + dx]
    ]
    if landings:
        return Check(False, f"floor ring lands only on {UNMAPPED_NOTE}", landings)
    return Check(True, "warp safe")


def light_ok(light: LightRegion, min_level: int, *, mask: np.ndarray | None = None, kind: str = "block") -> Check:
    """Every checked cell has ``kind`` light of at least ``min_level``.

    ``mask`` is bool ``[y][z][x]`` naming the cells to check, every cell when
    ``None``; pass a region's ``passable()`` to skip the inside of walls. The
    mask must come from a region fetched over the same bounds as the light,
    since only its shape is checked and a same-shaped mask from other bounds
    would silently check the wrong cells.
    ``kind`` is ``block``, ``sky`` or ``max`` of the two. ``data`` carries the
    count ``below`` and its ``fraction`` of the checked cells; ``coords`` the
    ``LIGHT_WORST`` darkest cells, lowest level first.
    """
    if kind not in LIGHT_KINDS:
        raise ValueError(f"kind must be one of {LIGHT_KINDS}, got {kind!r}")
    if not 0 <= min_level <= 15:
        raise ValueError(f"min_level must be 0..15, got {min_level}")
    levels = {"block": light.block, "sky": light.sky, "max": np.maximum(light.block, light.sky)}[kind]
    checked = np.ones(levels.shape, dtype=bool) if mask is None else np.asarray(mask, dtype=bool)
    if checked.shape != levels.shape:
        raise ValueError(f"mask shape {checked.shape} does not match light shape {levels.shape}")
    dark = checked & (levels < min_level)
    below, total = int(dark.sum()), int(checked.sum())
    data = {"below": below, "fraction": below / total if total else 0.0}
    if not below:
        return Check(True, f"{kind} light at least {min_level}", [], data)
    hits = np.argwhere(dark)
    order = np.lexsort((hits[:, 2], hits[:, 1], hits[:, 0], levels[dark]))[:LIGHT_WORST]
    return Check(False, f"{below} of {total} cells below {kind} light {min_level}", [_world(light.bounds, hits[i]) for i in order], data)


def no_holes(region: Region, floor_y: int, walkway_mask: np.ndarray) -> Check:
    """Every walkway cell has a floor under ``floor_y`` and room to walk at it.

    ``walkway_mask`` is bool ``[z][x]`` over the region's footprint. A hole is a
    walkway cell whose block at ``floor_y - 1`` is not solid, or whose block at
    ``floor_y`` is not passable, so a missing floor block, a lava or water
    floor, a wall across the walkway and a puddle in it all count. ``coords``
    holds up to ``HOLES_REPORTED`` offending cells, the floor cell for a gap
    and the walkway cell for an obstruction; ``data`` the total. With no hole,
    a floor block the core does not map (``unmapped``) fails as ``walkway floor
    cells are`` that note, ``coords`` up to ``HOLES_REPORTED`` of them;
    ``data["unmapped"]`` counts them either way.
    """
    y0, y1 = region.bounds.min[1], region.bounds.max[1]
    if not y0 < floor_y <= y1:
        raise ValueError(f"floor_y {floor_y} needs both {floor_y - 1} and {floor_y} inside y {y0}..{y1}")
    walkway = np.asarray(walkway_mask, dtype=bool)
    if walkway.shape != region.bounds.shape[1:]:
        raise ValueError(f"walkway mask shape {walkway.shape} does not match footprint {region.bounds.shape[1:]}")
    iy = floor_y - y0
    gap = walkway & (region.classes()[iy - 1] != BlockClass.SOLID)
    blocked = walkway & ~region.passable()[iy]
    unmapped = walkway & region.unmapped()[iy - 1]
    holes = gap | blocked
    count = int(holes.sum())
    data = {"holes": count, "unmapped": int(unmapped.sum())}
    if count:
        coords = [
            _world(region.bounds, (iy - 1 if gap[iz, ix] else iy, iz, ix))
            for iz, ix in np.argwhere(holes)[:HOLES_REPORTED]
        ]
        return Check(False, f"{count} holes in the walkway", coords, data)
    if data["unmapped"]:
        coords = [_world(region.bounds, (iy - 1, iz, ix)) for iz, ix in np.argwhere(unmapped)[:HOLES_REPORTED]]
        return Check(False, f"{data['unmapped']} walkway floor cells are {UNMAPPED_NOTE}", coords, data)
    return Check(True, "no holes", [], data)


def _flood(open_: np.ndarray, seed: tuple[Any, ...], stop: np.ndarray) -> np.ndarray:
    """Cells six-connected to the ``seed`` index of ``open_`` by dilation until stable; a ``stop`` cell is reached but never passed."""
    reach = np.zeros(open_.shape, dtype=bool)
    reach[seed] = True
    while True:
        front, grown = reach & ~stop, reach.copy()
        for axis in range(3):
            lo, hi = [slice(None)] * 3, [slice(None)] * 3
            lo[axis], hi[axis] = slice(1, None), slice(None, -1)
            grown[tuple(lo)] |= front[tuple(hi)]
            grown[tuple(hi)] |= front[tuple(lo)]
        grown &= open_
        if grown.sum() == reach.sum():
            return reach
        reach = grown


def _fractions(blocks: np.ndarray, names: list[str]) -> dict[str, float]:
    """Share of each canonical name among the non-air cells of ``blocks``."""
    counts = np.bincount(blocks[blocks != 0].ravel(), minlength=len(names))
    out: dict[str, float] = {}
    for name, share in zip(names, counts / max(int(counts.sum()), 1)):
        if share:
            out[name] = out.get(name, 0.0) + float(share)
    return out


def _as_ores(palette: list[str], ores: dict[str, float]) -> list[str]:
    """Each palette name as the ``ores`` key it satisfies, else a name no ``ores`` key equals.

    A block satisfies a key only in exactly the state the reset writes for its base (``RESET_STATES``), and a key
    names a subset of that state. The engine reads a block back with every state it has,
    ``minecraft:oak_log[pillar_axis=y]``, while a spec names only what it cares about; any other state of the same
    base is a block the next reset would change, so it counts as unnamed. A base the table lacks matches nothing.
    An unnamed block reads as its canonical name, unless a key spells that name, as
    ``minecraft:oak_log[pillar_axis=x]`` can; then it carries ``NOT_RESET_STATE`` so it cannot pass as that key.
    """
    keys = [(key, *parse_name(key)) for key in ores]
    out = []
    for name in palette:
        base, states = parse_name(name)
        reset = RESET_STATES.get(base)
        exact = reset is not None and states == reset
        match = (key for key, kb, ks in keys if exact and kb == base and ks.items() <= states.items())
        canonical = format_name(base, states)
        out.append(next(match, canonical + NOT_RESET_STATE if canonical in ores else canonical))
    return out


def _wet_farmland(name: str) -> bool:
    """``name`` is farmland whose wetness state reads ``MIN_WETNESS`` or more; a missing or malformed state reads as dry."""
    base, states = parse_name(name)
    try:
        return base == FARMLAND and int(states.get(WETNESS_STATE, "0")) >= MIN_WETNESS
    except ValueError:
        return False


def mine_valid(region: Region, spec: MineSpec, *, tolerance: float = 0.03) -> MineResult:
    """The mine in ``region`` is enclosed, opens only where declared, holds the declared ores and stands on a floor.

    Enclosure floods from the whole interior, passable since all of it gets mined, never through the entrance; a
    padding ring cell it reaches is a leak. The entrance must be passable through the whole wall, and any other
    passable surface component is undeclared; a component that also touches the entrance only contributes the
    cells outside it. Composition compares each block's share of the non-air interior to the normalised weights,
    per ore layer where given and ``ores`` elsewhere; an unnamed block deviates by its whole share and an empty
    band passes, so does a mined-out mine. The floor is solid under every interior column, and the exit platform
    is solid under its whole footprint with feet and head cells clear above its walking lane, the centre line a player
    actually spawns and exits on, so a hand edit there is caught here rather than as a less specific failure
    from a check that walks out onto it. Furniture such as the lit posts down either side is outside the lane
    and never trips this rule. A block counts as an ``ores`` key only in exactly the state the reset writes for its
    base, ``RESET_STATES``, and only when the key names a subset of that state; any other state, or a base the
    table lacks, counts as unnamed even under a key spelling its whole name. Every interior cell is air or a block named in ``ores``, with no tolerance: a
    reset refills only from ``ores``, so any other block there would break into an item nobody mined (ADR 014
    item 7), and a name only in ``ore_layers`` fails for the same reason. ``detail`` names every failing rule
    and those interior cells. A floor or platform block the core does not map classes solid but fails as ``floor
    cells are`` or ``exit platform cells are`` that note, since it may be water or kelp in the world. So does
    any other one in the shell or padding ring, as ``wall cells are`` that note, when it lies on the shell's
    surface or the enclosure flood would reach it were it open; one sealed off inside the wall cannot leak.
    A crop mine (``MineSpec.has_crop``) also fails when any floor cell under its interior is not farmland at wetness
    ``MIN_WETNESS`` or more. ``coords`` holds leaks, undeclared cells, unmapped wall cells, missing floor cells,
    unmapped floor cells, dry crop floor cells, missing platform cells, unmapped platform cells, blocked lane
    cells, then those interior cells, ``LEAKS_REPORTED`` of each.
    """
    geo = spec.geometry()
    if region.world != spec.world:
        raise ValueError(f"region is from world {region.world!r}, spec names {spec.world!r}")
    covers = geo.padding.union(geo.exit_platform)
    if region.bounds.intersect(covers) != covers:
        raise ValueError(f"region {region.bounds.min}..{region.bounds.max} does not cover the padding and exit platform {covers.min}..{covers.max}")
    pad = region.sub(geo.padding)
    open_ = pad.passable().copy()
    open_[geo.padding.slices(geo.interior)] = True
    open_[geo.padding.slices(geo.entrance)] = False
    ring = np.ones(open_.shape, dtype=bool)
    ring[geo.padding.slices(geo.outer)] = False
    reach = _flood(open_, geo.padding.slices(geo.interior), ring) & ring
    leaks = [_world(geo.padding, at) for at in np.argwhere(reach)[:LEAKS_REPORTED]]

    # Interior, entrance, floor and platform cells already fail under their own rules when unmapped.
    unknown = pad.unmapped().copy()
    floor = Bounds((geo.interior.min[0], spec.floor_y - 1, geo.interior.min[2]), (geo.interior.max[0], spec.floor_y - 1, geo.interior.max[2]))
    for named in (geo.interior, geo.entrance, floor, geo.padding.intersect(geo.exit_platform)):
        if named is not None:
            unknown[geo.padding.slices(named)] = False
    skin = np.zeros(open_.shape, dtype=bool)
    skin[geo.padding.slices(geo.outer)] = True
    skin[geo.padding.slices(geo.outer.expand(-1))] = False
    wall_unknown = unknown & (_flood(open_ | unknown, geo.padding.slices(geo.interior), ring) | skin)
    wall_odd = [_world(geo.padding, at) for at in np.argwhere(wall_unknown)[:LEAKS_REPORTED]]

    shell = region.sub(geo.outer).passable()
    surface, opening = np.zeros(shell.shape, dtype=bool), np.zeros(shell.shape, dtype=bool)
    for axis in range(3):
        surface[tuple(0 if a == axis else slice(None) for a in range(3))] = True
        surface[tuple(-1 if a == axis else slice(None) for a in range(3))] = True
    opening[geo.outer.slices(geo.entrance)] = True
    entrance_ok = bool(shell[opening].all())
    left, components, undeclared = surface & shell, 0, []
    while left.any():
        part = _flood(left, tuple(np.argwhere(left)[0]), np.zeros(left.shape, dtype=bool))
        left, components = left & ~part, components + 1
        if (part & ~opening).any():
            undeclared.extend(_world(geo.outer, at) for at in np.argwhere(part & ~opening))

    inner = region.sub(geo.interior).blocks
    names = _as_ores(region.palette, spec.ores)
    ys = np.arange(geo.interior.min[1], geo.interior.max[1] + 1)
    bands = [((ys >= l.y_from) & (ys <= l.y_to), l.ores, f"@{l.y_from}..{l.y_to}") for l in spec.ore_layers]
    bands.append((~np.logical_or.reduce([np.zeros(len(ys), dtype=bool), *(rows for rows, _, _ in bands)]), spec.ores, ""))
    deviations: dict[str, float] = {}
    for rows, ores, suffix in bands:
        observed, total = _fractions(inner[rows], _as_ores(region.palette, ores)), sum(ores.values())
        for name in (observed.keys() | ores.keys()) if observed else ():
            deviations[name + suffix] = abs(observed.get(name, 0.0) - ores.get(name, 0.0) / total)

    stray = ~np.array([name == AIR or name in spec.ores for name in names])[inner]
    strays = [_world(geo.interior, at) for at in np.argwhere(stray)[:LEAKS_REPORTED]]

    _, zs, xs = region.bounds.slices(geo.interior)
    fy = spec.floor_y - 1 - region.bounds.min[1]
    missing = region.classes()[fy, zs, xs] != BlockClass.SOLID
    gaps = [_world(geo.interior, (-1, iz, ix)) for iz, ix in np.argwhere(missing)[:LEAKS_REPORTED]]
    unmapped_at = region.unmapped()
    floor_unmapped = unmapped_at[fy, zs, xs]
    floor_odd = [_world(geo.interior, (-1, iz, ix)) for iz, ix in np.argwhere(floor_unmapped)[:LEAKS_REPORTED]]
    dry = np.zeros(missing.shape, dtype=bool)
    if spec.has_crop:
        dry = ~np.array([_wet_farmland(name) for name in region.palette], dtype=bool)[region.blocks[fy, zs, xs]]
    dry_odd = [_world(geo.interior, (-1, iz, ix)) for iz, ix in np.argwhere(dry)[:LEAKS_REPORTED]]

    door_axis, _ = SIDES[spec.entrance.side]
    lateral = 2 if door_axis == "x" else 0
    centre = (geo.exit_platform.min[lateral] + geo.exit_platform.max[lateral] + 1) // 2
    lane_min, lane_max = list(geo.exit_platform.min), list(geo.exit_platform.max)
    lane_min[lateral] = lane_max[lateral] = centre
    lane = Bounds(tuple(lane_min), tuple(lane_max))

    py = geo.exit_platform.min[1] - region.bounds.min[1]
    _, pzs, pxs = region.bounds.slices(geo.exit_platform)
    _, lzs, lxs = region.bounds.slices(lane)
    classes, passable = region.classes(), region.passable()
    platform_missing = classes[py, pzs, pxs] != BlockClass.SOLID
    platform_blocked = ~passable[py + 1:py + 3, lzs, lxs]
    platform_gaps = [_world(geo.exit_platform, (0, iz, ix)) for iz, ix in np.argwhere(platform_missing)[:LEAKS_REPORTED]]
    platform_unmapped = unmapped_at[py, pzs, pxs]
    platform_odd = [_world(geo.exit_platform, (0, iz, ix)) for iz, ix in np.argwhere(platform_unmapped)[:LEAKS_REPORTED]]
    platform_obstructed = [_world(lane, (1 + iy, iz, ix)) for iy, iz, ix in np.argwhere(platform_blocked)[:LEAKS_REPORTED]]

    failing = [
        text for text, bad in (
            (f"{int(reach.sum())} leaks", leaks), ("entrance not open", not entrance_ok),
            (f"{len(undeclared)} undeclared opening cells", undeclared),
            (f"{int(wall_unknown.sum())} wall cells are {UNMAPPED_NOTE}", wall_odd),
            ("composition off", any(d > tolerance for d in deviations.values())),
            (f"{int(stray.sum())} interior cells neither air nor in ores {strays}", strays),
            (f"{int(missing.sum())} floor cells missing", gaps),
            (f"{int(floor_unmapped.sum())} floor cells are {UNMAPPED_NOTE}", floor_odd),
            (f"{int(dry.sum())} crop floor cells are not farmland at wetness {MIN_WETNESS} or more", dry_odd),
            (f"{int(platform_missing.sum())} exit platform cells missing", platform_gaps),
            (f"{int(platform_unmapped.sum())} exit platform cells are {UNMAPPED_NOTE}", platform_odd),
            (f"{int(platform_blocked.sum())} exit platform cells blocked above", platform_obstructed),
        ) if bad
    ]
    data = {
        "undeclared": undeclared[:LEAKS_REPORTED], "wall_unmapped": int(wall_unknown.sum()), "floor_missing": int(missing.sum()),
        "floor_unmapped": int(floor_unmapped.sum()), "crop_floor_dry": int(dry.sum()), "platform_missing": int(platform_missing.sum()),
        "platform_unmapped": int(platform_unmapped.sum()), "platform_blocked": int(platform_blocked.sum()),
    }
    return MineResult(
        not failing, "; ".join(failing) or "mine valid",
        leaks + data["undeclared"] + wall_odd + gaps + floor_odd + dry_odd + platform_gaps + platform_odd + platform_obstructed + strays, data,
        leaks=leaks, entrances_found=components, composition=_fractions(inner, names), deviations=deviations,
    )


def region_inside(inner: Bounds, outer: Bounds) -> Check:
    """``inner`` lies entirely within ``outer``; ``coords`` holds each corner of ``inner`` that does not."""
    outside = [tuple(int(v) for v in corner) for corner in (inner.min, inner.max) if not outer.contains(corner)]
    if outside:
        return Check(False, f"corner {outside[0]} is outside {outer.min}..{outer.max}", outside)
    return Check(True, "inside")


def _chunk_span(box: Bounds) -> tuple[int, int] | str:
    """The chunk count along x and z, or why ``box`` is not whole chunks on those axes; y is ignored."""
    for axis, name in ((0, "x"), (2, "z")):
        if box.min[axis] % 16 or (box.max[axis] + 1) % 16:
            return f"{name} {box.min[axis]}..{box.max[axis]} is not chunk-aligned"
    return (box.size[0] // 16, box.size[2] // 16)


def _middle_chunk(box: Bounds) -> tuple[int, int]:
    return ((box.min[0] >> 4) + (box.max[0] >> 4)) // 2, ((box.min[2] >> 4) + (box.max[2] >> 4)) // 2


def plot_grid_valid(grid: Bounds, edge: Bounds) -> Check:
    """The plots level's cell grid and its edge as the plots plugin reads them (spec 017, Plots level).

    Each is whole chunks, square and an odd number of chunks per side, so it has a middle chunk. The grid lies
    inside the edge on x and z and shares the edge's middle chunk. Y is ignored.
    """
    problems = []
    for label, box in (("grid", grid), ("edge", edge)):
        span = _chunk_span(box)
        if isinstance(span, str):
            problems.append(f"{label} {span}")
        elif span[0] != span[1]:
            problems.append(f"{label} is {span[0]} x {span[1]} chunks, not square")
        elif span[0] % 2 == 0:
            problems.append(f"{label} is {span[0]} chunks a side, which has no middle chunk")
    if problems:
        return Check(False, "; ".join(problems))
    if any(grid.min[a] < edge.min[a] or grid.max[a] > edge.max[a] for a in (0, 2)):
        return Check(
            False,
            f"grid {grid.min[0]},{grid.min[2]}..{grid.max[0]},{grid.max[2]} is not inside edge {edge.min[0]},{edge.min[2]}..{edge.max[0]},{edge.max[2]}",
        )
    if (centre := _middle_chunk(grid)) != (other := _middle_chunk(edge)):
        return Check(False, f"grid centre chunk {centre} is not the edge's {other}")
    return Check(True, f"{grid.size[0] // 16} chunks a side inside {edge.size[0] // 16}, centre chunk {centre}")
