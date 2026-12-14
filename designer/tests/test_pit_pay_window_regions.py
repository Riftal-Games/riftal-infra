"""The 56 pay window regions: each sells on its whole booth, gold block and lectern included (riftal-infra#1778)."""

from __future__ import annotations

from itertools import combinations
from typing import Any

import pytest

from designer.blocks import AIR
from designer.region import Bounds, Region
from designer.world_index import Location, NamedRegion, WorldIndex
from tests.test_pit_index import committed_index
from tests.test_pit_pay_windows_flat import written
from tests.test_pit_steps import Pos, built, cells_of

BOOTH_SPECS = (
    "specs/pit_pay_windows_l01.json",
    "specs/pit_pay_windows_l02_l12_corner.json",
    "specs/pit_pay_windows_l03_l14_flat.json",
    "specs/pit_pay_windows_l13_steps.json",
)
GOLD, LECTERN = "minecraft:gold_block", "minecraft:lectern"
# Windows whose box is smaller than the default of two blocks to each side and two outward, with the reason.
SHRUNK: dict[str, str] = {}


def sign(value: int) -> int:
    return (value > 0) - (value < 0)


def default_box(at: Pos) -> Bounds:
    """Flat window: two each side along the counter, two outward. Corner: two outward on both axes. Three above the block."""
    x, y, z = at
    if x == 0:
        low, high = (x - 2, y, z), (x + 2, y + 3, z + 2 * sign(z))
    elif z == 0:
        low, high = (x, y, z - 2), (x + 2 * sign(x), y + 3, z + 2)
    else:
        low, high = (x, y, z), (x + 2 * sign(x), y + 3, z + 2 * sign(z))
    return Bounds(tuple(map(min, low, high)), tuple(map(max, low, high)))


def window_locations(index: WorldIndex) -> dict[str, Location]:
    return {l.name: l for l in index.locations if "pay_window" in l.tags}


def booth_regions(index: WorldIndex) -> dict[str, NamedRegion]:
    return {r.name: r for r in index.regions if "pay_window" in r.tags}


def booth_blocks() -> dict[Pos, set[str]]:
    """Every block each cell is given by any booth spec."""
    given: dict[Pos, set[str]] = {}
    for name in BOOTH_SPECS:
        for pos, block in written(name).items():
            given.setdefault(pos, set()).add(block)
    return given


def reserved(index: WorldIndex, pit: dict[str, Any]) -> tuple[list[tuple[str, Bounds]], dict[Pos, str]]:
    """The boxes and single cells a pay window may not take: cells, racks, stations, rank-up spots."""
    boxes: list[tuple[str, Bounds]] = []
    cells: dict[Pos, str] = {}
    for cell in pit["cells"]:
        boxes.append((f"{cell['id']} interior", Bounds(tuple(cell["interior_min"]), tuple(cell["interior_max"]))))
        for key in ("door_lower", "door_upper", "button_outside", "plate_inside", "bed_head", "bed_foot", "chest", "light"):
            cells[tuple(cell[key])] = f"{cell['id']} {key}"
    for rack, one in pit["racks"].items():
        cells[tuple(one["point"])] = f"{rack} point"
        for pos in one["positions"]:
            cells[tuple(pos)] = f"{rack} log"
    for key, pos in pit["points"].items():
        if key.startswith(("station_", "rankup_", "forge_", "board_")):
            cells[tuple(pos)] = f"point {key}"
    for loc in index.locations:
        if loc.world == "pit" and {"station", "rankup"} & set(loc.tags):
            cells[tuple(loc.pos)] = f"location {loc.name}"
    return boxes, cells


@pytest.fixture(scope="module")
def after() -> Region:
    return built(())[1]


def test_there_are_56_booth_regions_one_per_pay_window_location_each_in_the_pit_tagged_pay_window_and_sell() -> None:
    index = WorldIndex.load()
    windows, regions = window_locations(index), booth_regions(index)
    assert len(windows) == 56 and len(regions) == 56
    assert sorted(regions) == sorted(f"{name}_booth" for name in windows)
    for name, loc in windows.items():
        found = regions[f"{name}_booth"]
        assert (found.world, found.tags, found.meta) == ("pit", ["pay_window", "sell"], {}), name
        assert Bounds(found.min, found.max).contains(loc.pos), name


def test_no_two_booth_regions_overlap_and_none_touches_the_pay_desk() -> None:
    index = WorldIndex.load()
    boxes = {name: r.bounds for name, r in booth_regions(index).items()}
    desk = index.resolve("sell_rim_desk").bounds
    assert [pair for pair in combinations(boxes, 2) if boxes[pair[0]].intersect(boxes[pair[1]]) is not None] == []
    assert [name for name, box in boxes.items() if box.intersect(desk) is not None] == []


def test_every_booth_region_is_the_default_box_except_the_listed_shrunk_ones() -> None:
    index = WorldIndex.load()
    windows, regions = window_locations(index), booth_regions(index)
    assert set(SHRUNK) <= set(windows)
    for name, loc in windows.items():
        want = default_box(tuple(loc.pos))
        have = regions[f"{name}_booth"].bounds
        if name in SHRUNK:
            assert have != want and want.contains(have.min) and want.contains(have.max), name
        else:
            assert have == want, (name, have, want)


def test_each_booth_region_holds_its_marked_block_gold_block_and_lectern() -> None:
    index = WorldIndex.load()
    given = booth_blocks()
    for name, loc in window_locations(index).items():
        box = booth_regions(index)[f"{name}_booth"].bounds
        x, y, z = loc.pos
        near = [p for p in given if abs(p[0] - x) <= 3 and abs(p[2] - z) <= 3 and 0 <= p[1] - y <= 3]
        gold = [p for p in near if GOLD in given[p]]
        lectern = [p for p in near if any(b.startswith(LECTERN) for b in given[p])]
        assert len(gold) == 1 and len(lectern) == 1, (name, gold, lectern)
        assert box.contains(tuple(loc.pos)) and box.contains(gold[0]) and box.contains(lectern[0]), (name, box, gold, lectern)


def test_every_block_in_each_booth_region_is_one_the_booth_specs_wrote(after: Region) -> None:
    index = WorldIndex.load()
    given = booth_blocks()
    stray = {}
    for name, found in booth_regions(index).items():
        for pos in cells_of(found.bounds):
            block = after.get(*pos)
            if block != AIR and block not in given.get(pos, set()):
                stray[(name, pos)] = block
    assert stray == {}


def test_no_booth_region_meets_a_cell_door_button_chest_or_bed_a_log_rack_a_station_or_a_rank_up_spot() -> None:
    index = WorldIndex.load()
    boxes, cells = reserved(index, committed_index())
    assert len(boxes) == 1869
    hit = []
    for name, found in booth_regions(index).items():
        box = found.bounds
        hit += [(name, label) for label, one in boxes if one.intersect(box) is not None]
        hit += [(name, label) for pos, label in cells.items() if box.contains(pos)]
    assert hit == []


def test_the_reserved_set_names_the_things_it_claims_to() -> None:
    index = WorldIndex.load()
    boxes, cells = reserved(index, committed_index())
    assert {"L01-R1-001 door_lower", "L01-R1-001 chest", "L01-R1-001 bed_head", "rack_south log", "point station_crafting_1"} <= set(cells.values())
    assert cells[(4, 227, 127)].endswith("rankup_rim") and cells[(4, 67, 96)].endswith("rankup_gate") and cells[(18, 68, 95)].endswith("station_anvil")
    assert len({label for label, _ in boxes}) == 1869
