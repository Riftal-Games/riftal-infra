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
# The arch passage is walled from z 75 and open to terrace 8 at z 74; its floor is the terrace's, y 67.
FIRST_ROW = 74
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
    assert len(spots) == 4 * 9
    held = transit_at(committed_index(), spots)
    assert spots[~held].tolist() == []


@pytest.mark.parametrize("xs", [WEST, EAST], ids=["west", "east"])
def test_the_terrace_beside_the_way_stays_ordinary(built: Region, xs: tuple[int, int]) -> None:
    spots = standable(built, (xs[0] - 1, xs[1] + 1), (66, FIRST_ROW - 1))
    assert len(spots) > 20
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
