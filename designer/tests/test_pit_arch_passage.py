"""The ways from a grand stairway's landing 8 to the gate hall, read from the pit as built (riftal-infra#1909)."""

from __future__ import annotations

import json
from dataclasses import replace

import numpy as np
import pytest

from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.pit_handoff import expected_blocks, source_cells
from designer.region import Bounds, Region
from designer.structure import StructureSpec
from tests.test_pit_index import committed_index, transit_at

CONTEXT = Bounds((-30, 60, 60), (30, 90, 100))
# The corridor is walled from z 75. Its box starts at z 71, the first row a straight walk from the balcony into the
# corridor's cells crosses outside the balcony box. Its floor is the terrace's, y 67.
FIRST_ROW = 71
WALLED_ROW = 75
# A body is 0.6 blocks wide.
HALF_BODY = 0.3
WEST, EAST = (-20, -17), (17, 20)
FEET = (68, 72)
# riftal-game's labels.height, how far a label stands above its point.
LABEL_HEIGHT = 3


@pytest.fixture(scope="module")
def built() -> Region:
    """The pinned source over ``CONTEXT``, then every fill step of the pit recipe that reaches it, in order."""
    spec = StructureSpec.from_dict(read_json(PROJECT_ROOT / "specs" / "pit_structure.json"))
    ids = {AIR: 0}
    blocks = expected_blocks(source_cells(SOURCE_DIR / STRUCTURE, spec), CONTEXT, ids)
    region = Region("pit", CONTEXT, blocks, [name for name, _ in sorted(ids.items(), key=lambda kv: kv[1])])
    for step in load_recipe("pit").steps:
        if step.build == "fill_box":
            for op in fills.box_edits(json.loads((PROJECT_ROOT / step.spec).read_text(encoding="utf-8"))).ops:
                if (inside := CONTEXT.intersect(op.bounds)) is not None:
                    replace(op, bounds=inside).paint(region)
    return region


def standable(built: Region, xs: tuple[int, int], zs: tuple[int, int]) -> np.ndarray:
    """Every cell in the columns ``xs`` and rows ``zs`` where a player can stand with feet from ``FEET[0]`` to ``FEET[1]``."""
    mask, low = built.stand_mask(), built.bounds.min
    found = np.argwhere(mask)[:, [2, 0, 1]] + np.array(low)
    keep = (found[:, 0] >= xs[0]) & (found[:, 0] <= xs[1]) & (found[:, 2] >= zs[0]) & (found[:, 2] <= zs[1])
    return found[keep & (found[:, 1] >= FEET[0]) & (found[:, 1] <= FEET[1])]


@pytest.mark.parametrize("xs", [WEST, EAST], ids=["west", "east"])
def test_every_standable_spot_from_terrace_8_into_the_gate_hall_reads_transit_or_gate(built: Region, xs: tuple[int, int]) -> None:
    spots = standable(built, xs, (FIRST_ROW, 82))
    assert len(spots) == 4 * 12
    held = transit_at(committed_index(), spots)
    assert spots[~held].tolist() == []


def floor_cells(built: Region) -> set[tuple[int, int]]:
    """Every column of the pit's terrace 8 height where a body stands."""
    return {(int(x), int(z)) for x, y, z in standable(built, (-30, 30), (60, 90)) if y == FEET[0]}


def balcony_columns(built: Region) -> list[tuple[int, int]]:
    """The columns of landing 8's balcony box a body stands in."""
    index = committed_index()
    box = next(r for r in index["transit"] if r["name"] == "balcony_south_08")
    ox, oz = index["origin"][0], index["origin"][2]
    return [(x, z) for x, z in sorted(floor_cells(built)) if box["min"][0] <= x <= box["max"][0] and box["r"][0] <= np.hypot(x - ox, z - oz) <= box["r"][1]]


def crossed(start: tuple[int, int], end: tuple[int, int]) -> set[tuple[int, int]]:
    """Every column the body touches walking the straight line between the centres of two columns."""
    a, b = np.array(start) + 0.5, np.array(end) + 0.5
    along = a + (b - a) * np.linspace(0, 1, int(np.hypot(*(b - a)) / 0.02) + 2)[:, None]
    low, high = np.floor(along - HALF_BODY + 1e-9).astype(int), np.floor(along + HALF_BODY - 1e-9).astype(int)
    return {(x, z) for (x0, z0), (x1, z1) in zip(low, high, strict=True) for x in range(x0, x1 + 1) for z in range(z0, z1 + 1)}


@pytest.mark.parametrize("xs", [WEST, EAST], ids=["west", "east"])
def test_every_cell_a_straight_walk_from_the_balcony_into_the_corridor_crosses_reads_transit_or_gate(built: Region, xs: tuple[int, int]) -> None:
    floor = floor_cells(built)
    starts = balcony_columns(built)
    ends = [(x, z) for x in range(xs[0], xs[1] + 1) for z in range(WALLED_ROW, WALLED_ROW + 3) if (x, z) in floor]
    walks = [c for s in starts for e in ends if (c := crossed(s, e)) <= floor]
    assert len(starts) > 150 and len(ends) == 12 and len(walks) > 100
    cells = sorted(set().union(*walks))
    held = transit_at(committed_index(), np.array([(x, FEET[0], z) for x, z in cells]))
    assert [c for c, h in zip(cells, held, strict=True) if not h] == []


@pytest.mark.parametrize("xs", [WEST, EAST], ids=["west", "east"])
def test_the_terrace_beside_the_way_stays_ordinary(built: Region, xs: tuple[int, int]) -> None:
    spots = standable(built, (xs[0] - 1, xs[1] + 1), (60, FIRST_ROW - 1))
    assert len(spots) > 10
    held = transit_at(committed_index(), spots)
    assert spots[held & (spots[:, 0] >= xs[0]) & (spots[:, 0] <= xs[1])].tolist() == []


@pytest.mark.parametrize(("name", "side"), [("gate_hall_west", -1), ("gate_hall_east", 1)])
def test_a_gate_hall_point_is_a_standable_cell_in_the_corridor_with_open_air_where_its_label_hangs(built: Region, name: str, side: int) -> None:
    index = committed_index()
    x, y, z = index["points"][name]
    assert (abs(x), z) == (18, 75)
    assert built.stand_mask()[built.bounds.local((x, y, z))]
    label = y + LABEL_HEIGHT
    assert [built.get(x, h, z) for h in range(y, label + 2)] == [AIR] * (LABEL_HEIGHT + 2)
    assert all(built.get(x + side * d, h, z) != AIR for d in (3, -3) for h in range(y, label + 1))
    assert transit_at(index, np.array([[x, label, z]])).all()
