"""The builder's mine 1 piece, committed on its own before any recipe step runs it (riftal-infra#1751)."""

from __future__ import annotations

import hashlib
import json
from collections import Counter

import pytest

from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.pit_census import read_json
from designer.pit_index import CONTESTED, OUT_DIR, decode_set, set_name
from designer.region import Bounds, Region
from tests.test_pit_steps import Pos, built, cells_of

SPEC = "specs/pit_mine1.json"
SHA256 = "49bfaa6ae32a8afb3cbd5087bbaae8a9aceccee01b71f2a273274ec2bd69c518"
BOUNDS = Bounds((-36, -56, -36), (35, 217, 35))
# The builder's piece.json, which stays outside this repo: its 489 replaced cells with the block each holds in the
# recipe's level, as the sha256 of compact JSON in position order.
REPLACED_SHA = "9de01db53352bd73230ae8b9086b77145028cea618b5b17997a758f996b89a8e"
LAMP = "minecraft:shroomlight"
HEAP_AND_TUB = {"minecraft:coal_block": 12, "minecraft:raw_iron_block": 4, "minecraft:raw_copper_block": 4}


def written() -> dict[Pos, str]:
    """Every cell the spec writes, by level position; a cell written twice fails."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(read_json(PROJECT_ROOT / SPEC)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{SPEC} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def mined() -> dict[str, set[Pos]]:
    names = [set_name(layer) for layer in range(1, 15)] + [CONTESTED]
    return {name: {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]} for name in names}


@pytest.fixture(scope="module")
def level() -> Region:
    return built(())[0]


def test_the_committed_spec_is_the_builders_file_byte_for_byte() -> None:
    assert hashlib.sha256((PROJECT_ROOT / SPEC).read_bytes()).hexdigest() == SHA256


def test_it_replaces_air_with_725_blocks_in_591_fills_each_cell_written_once_inside_the_builders_bounds() -> None:
    spec = read_json(PROJECT_ROOT / SPEC)
    assert spec["world"] == "pit" and spec["replace"] == AIR
    assert len(fills.boxes(spec)) == 591
    placed = written()
    assert len(placed) == 725
    assert all(BOUNDS.contains(pos) for pos in placed)
    assert [min(p[i] for p in placed) for i in range(3)] == list(BOUNDS.min)
    assert [max(p[i] for p in placed) for i in range(3)] == list(BOUNDS.max)


def test_it_writes_the_builders_block_counts() -> None:
    counts = Counter(written().values())
    assert len(counts) == 26 and sum(counts.values()) == 725
    assert counts[LAMP] == 441
    assert {block: counts[block] for block in HEAP_AND_TUB} == HEAP_AND_TUB


def test_no_cell_is_in_a_layer_set_or_the_contested_set() -> None:
    cells = set(written())
    sets = mined()
    assert len(sets) == 15 and all(sets.values())
    assert {name: len(cells & found) for name, found in sets.items() if cells & found} == {}


def test_the_cells_the_recipe_leaves_solid_are_the_489_the_builder_lists_and_the_other_236_are_air(level: Region) -> None:
    placed = written()
    solid = {pos: level.get(*pos) for pos in placed if level.get(*pos) != AIR}
    assert len(solid) == 489
    assert hashlib.sha256(json.dumps([[list(p), b] for p, b in sorted(solid.items())], separators=(",", ":")).encode()).hexdigest() == REPLACED_SHA
    assert sum(1 for pos in placed if level.get(*pos) == AIR) == 236
