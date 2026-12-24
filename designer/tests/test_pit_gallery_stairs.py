"""The ways down between the pit's cell galleries are in the index, are real, and are reached from the gallery's cells."""

from __future__ import annotations

import numpy as np
import pytest

from designer.pit_census import read_json
from designer.pit_index import FLIGHT_STEPS, OUT_DIR
from designer.pit_scan import Walk
from designer.region import Bounds, Region
from designer.verify import path_exists
from tests.test_pit_steps import built

Pos = tuple[int, int, int]
LAYERS = range(1, 13)
ROWS = (2, 3)
# The stretches between two grand stairways that hold cells and no flight: the wall ladders are their way down.
# (layer, east of the axis, south of the axis)
LADDER_STRETCHES = {(10, False, False), (10, True, True), (11, False, False)}


@pytest.fixture(scope="module")
def level() -> Region:
    return built(())[1]


@pytest.fixture(scope="module")
def index() -> dict:
    return read_json(OUT_DIR / "pit_index.json")


def quadrant(pos: Pos | list[int]) -> tuple[bool, bool]:
    return pos[0] > 0, pos[2] > 0


def gallery_y(row: int, layer: dict) -> int:
    """The y a player's feet are at on the gallery of ``row``."""
    return layer["stand_y"] + FLIGHT_STEPS * (row - 1)


def is_ladder(entry: dict, index: dict) -> bool:
    return any(m["layer"] == entry["layer"] and (m["x"], m["z"]) == (entry["top"][0], entry["top"][2]) for m in index["ladders"])


def test_the_entries_are_ordered_and_span_five_blocks_and_ladders_stand_for_the_stretches_without_a_flight(index: dict) -> None:
    flights = index["gallery_stairs"]
    layers = {layer["layer"]: layer for layer in index["layers"]}
    assert [(f["layer"], f["row"]) for f in flights] == sorted((f["layer"], f["row"]) for f in flights)
    assert len({(f["layer"], f["row"], *f["top"]) for f in flights}) == len(flights) == 176
    for f in flights:
        assert f["layer"] in LAYERS and f["row"] in ROWS
        assert f["top"][1] == gallery_y(f["row"], layers[f["layer"]]) and f["bottom"][1] == f["top"][1] - FLIGHT_STEPS, f
        assert max(abs(f["top"][0] - f["bottom"][0]), abs(f["top"][2] - f["bottom"][2])) <= FLIGHT_STEPS, f
    rungs = {(f["layer"], f["row"], *quadrant(f["top"])) for f in flights if is_ladder(f, index)}
    assert rungs == {(k, row, *q) for k, *q in LADDER_STRETCHES for row in ROWS}
    wanted = [m for m in index["ladders"] if (m["layer"], *quadrant((m["x"], 0, m["z"]))) in LADDER_STRETCHES]
    assert sum(is_ladder(f, index) for f in flights) == len(wanted) * len(ROWS)


def test_no_stretch_with_cells_on_a_row_is_without_an_entry(index: dict) -> None:
    entered = {(f["layer"], f["row"], *quadrant(f["top"])) for f in index["gallery_stairs"]}
    celled = {(c["layer"], c["row"], *quadrant(c["outside_door"])) for c in index["cells"] if c["row"] in ROWS}
    assert celled - entered == set()


def walk_of(level: Region, layer: dict) -> Walk:
    """The cells from the layer's terrace up past its second catwalk, walked with every door open."""
    box = Bounds((level.bounds.min[0], layer["stand_y"] - 1, level.bounds.min[2]), (level.bounds.max[0], layer["stand_y"] + 2 * FLIGHT_STEPS + 3, level.bounds.max[2]))
    return Walk(Region(level.world, box, np.ascontiguousarray(level.blocks[level.bounds.slices(box)]), level.palette))


class Walks:
    def __init__(self, level: Region, index: dict) -> None:
        self.level, self.layers = level, {layer["layer"]: layer for layer in index["layers"]}

    def of(self, k: int) -> Walk:
        layer = self.layers[k]
        key = (k, layer["stand_y"])
        if key not in WALKS:
            WALKS[key] = walk_of(self.level, layer)
        return WALKS[key]


WALKS: dict[tuple[int, int], Walk] = {}


@pytest.fixture(scope="module")
def walks(level: Region, index: dict) -> Walks:
    WALKS.clear()
    return Walks(level, index)


def cell(walk: Walk, pos: Pos) -> int:
    iy, iz, ix = walk.region.bounds.local(pos)
    return (iy * walk.region.bounds.shape[1] + iz) * walk.region.bounds.shape[2] + ix


def walk_to(walk: Walk, start: Pos, goal: Pos, limit: int = 200_000) -> bool:
    """Whether the steps of ``Walk`` lead from ``start`` to ``goal``, searching outwards from the start."""
    a, b = cell(walk, start), cell(walk, goal)
    seen, queue = {a}, [a]
    for cur in queue:
        if cur == b:
            return True
        if len(seen) > limit:
            break
        for nb, _ in walk.steps.moves(cur):
            if nb not in seen:
                seen.add(nb)
                queue.append(nb)
    return False


def test_every_top_and_bottom_is_a_cell_a_player_stands_or_climbs_in(walks: Walks, index: dict) -> None:
    bad = []
    for f in index["gallery_stairs"]:
        walk = walks.of(f["layer"])
        for end in ("top", "bottom"):
            i = cell(walk, tuple(f[end]))
            if not (walk.climb.reshape(-1)[i] if is_ladder(f, index) else walk.stand.reshape(-1)[i]):
                bad.append((f, end))
    assert bad == []


def test_each_flight_is_five_stairs_walked_down_in_order(level: Region, index: dict) -> None:
    bad = []
    for f in index["gallery_stairs"]:
        if is_ladder(f, index):
            continue
        top, bottom = tuple(f["top"]), tuple(f["bottom"])
        box = Bounds((min(top[0], bottom[0]) - 3, bottom[1] - 1, min(top[2], bottom[2]) - 3), (max(top[0], bottom[0]) + 3, top[1] + 3, max(top[2], bottom[2]) + 3))
        down = path_exists(level, top, bottom, corridor=box, snap_radius=0, jump=False)
        if not down.ok:
            bad.append((f, down.detail))
            continue
        steps = [(x, y) for x, y, z in down.path if "_stairs[" in level.get(x, y - 1, z) and "upside_down_bit=false" in level.get(x, y - 1, z)]
        heights = [y for _, y in steps]
        if heights != list(range(top[1], top[1] - FLIGHT_STEPS, -1)):
            bad.append((f, "the stairs under the route are not five in descending order", heights))
    assert bad == []


def test_the_door_furthest_from_its_nearest_entry_walks_to_that_entrys_bottom(walks: Walks, index: dict) -> None:
    failed = []
    for k in LAYERS:
        walk = walks.of(k)
        for row in ROWS:
            entries = [f for f in index["gallery_stairs"] if f["layer"] == k and f["row"] == row]
            doors = [tuple(c["outside_door"]) for c in index["cells"] if c["layer"] == k and c["row"] == row]
            for key in {quadrant(f["top"]) for f in entries}:
                mine = [f for f in entries if quadrant(f["top"]) == key]

                def gap(d: Pos) -> tuple[int, Pos]:
                    return min(abs(d[0] - f["top"][0]) + abs(d[2] - f["top"][2]) for f in mine), d

                door = max((d for d in doors if quadrant(d) == key), key=gap)
                near = min(mine, key=lambda f: abs(door[0] - f["top"][0]) + abs(door[2] - f["top"][2]))
                if not walk_to(walk, door, tuple(near["bottom"])):
                    failed.append((k, row, door, near["bottom"]))
    assert failed == []
