"""The free-passage routes of the built pit are walked up with no jump (riftal-infra#1720)."""

from __future__ import annotations

from dataclasses import replace
from functools import cache
from itertools import product

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR, base_name
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.pit_handoff import expected_blocks, source_cells
from designer.pit_index import OUT_DIR
from designer.region import Bounds, Region
from designer.structure import StructureSpec
from designer.verify import path_exists, walk_edges
from designer.world_index import WorldIndex

Pos = tuple[int, int, int]
CLEAR, STEPS = "specs/pit_steps_clear.json", "specs/pit_steps.json"
# The four stairways from the pit floor to the rim, and the forecourt south of the gate.
CONTEXT = Bounds((-136, -63, -136), (136, 272, 176))
STAIRWAYS = ("south", "north", "east", "west")
# The four columns of a flight across its width, from its top landing's.
LANES = {"south": range(-1, 3), "east": range(-1, 3), "north": range(-2, 2), "west": range(-2, 2)}


def stepped() -> list[tuple[Bounds, str]]:
    return [(Bounds.from_json(one["bounds"]), one["block"]) for one in fills.boxes(read_json(PROJECT_ROOT / STEPS))]


def cells_of(box: Bounds) -> list[Pos]:
    return list(product(*(range(lo, hi + 1) for lo, hi in zip(box.min, box.max, strict=True))))


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, STEPS))


@cache
def source_blocks() -> tuple[np.ndarray, tuple[str, ...]]:
    """The pinned source over ``CONTEXT`` and its palette, converted once for every module that calls ``built``.

    The array is read-only, so no test can change what another one starts from.
    """
    spec = StructureSpec.from_dict(read_json(PROJECT_ROOT / "specs" / "pit_structure.json"))
    ids = {AIR: 0}
    blocks = expected_blocks(source_cells(SOURCE_DIR / STRUCTURE, spec), CONTEXT, ids)
    blocks.flags.writeable = False
    return blocks, tuple(name for name, _ in sorted(ids.items(), key=lambda kv: kv[1]))


def built(without: tuple[str, ...]) -> tuple[Region, Region]:
    """``CONTEXT`` as the recipe builds it, without and with the specs ``without`` names."""
    blocks, names = source_blocks()
    before = Region("pit", CONTEXT, blocks.copy(), list(names))
    after = Region("pit", CONTEXT, blocks.copy(), list(names))
    for step in load_recipe("pit").steps:
        if step.build != "fill_box":
            continue
        for op in fills.box_edits(read_json(PROJECT_ROOT / step.spec)).ops:
            if (inside := CONTEXT.intersect(op.bounds)) is None:
                continue
            clipped = replace(op, bounds=inside)
            clipped.paint(after)
            if step.spec not in without:
                clipped.paint(before)
    return before, after


def test_the_path_check_walks_each_route_and_no_stairway_without_the_steps(levels: tuple[Region, Region]) -> None:
    before, after = levels
    routes = [c for c in checks_mod.load_checks() if c.id.startswith(("pit_walk_", "pit_gate_outside_to_"))]
    stairs = {f"pit_walk_stair_{name}" for name in STAIRWAYS}
    assert stairs <= {c.id for c in routes} and all(c.args["jump"] is False and c.zone == "pit" for c in routes)
    index = WorldIndex.load()

    def failed(region: Region) -> dict[str, str]:
        ctx = checks_mod.RunContext({"pit": region})
        results = [checks_mod.run_one(ctx, index, c) for c in routes]
        return {r.id: r.detail for r in results if not r.ok}

    assert failed(after) == {}
    # Every way up from a terrace is one of the stairways.
    assert set(failed(before)) == stairs | {"pit_walk_layer_1_to_sell"}


def test_every_column_of_every_flight_is_walked_up_only_with_the_steps(levels: tuple[Region, Region]) -> None:
    before, after = levels
    flights = read_json(OUT_DIR / "pit_index.json")["stairs"]
    assert len(flights) == 4 * 14
    stuck, walked = [], []
    for flight in flights:
        top, bottom = flight["top"], flight["bottom"]
        along = 0 if flight["stair"] in ("north", "south") else 2
        across = 2 - along
        for offset in LANES[flight["stair"]]:
            a, b, low, high = list(bottom), list(top), [0, bottom[1] - 1, 0], [0, top[1] + 3, 0]
            a[across] = b[across] = low[across] = high[across] = top[across] + offset
            low[along], high[along] = min(top[along], bottom[along]) - 3, max(top[along], bottom[along]) + 3
            lane = dict(corridor=Bounds(tuple(low), tuple(high)), snap_radius=0, jump=False)
            name = (flight["stair"], flight["layer"], offset)
            if not path_exists(after, a, b, **lane).ok:
                stuck.append(name)
            if path_exists(before, a, b, **lane).ok:
                walked.append(name)
    assert stuck == []
    assert walked == []


def test_each_step_turns_a_full_block_into_the_stair_below_it_and_nothing_else_changes(levels: tuple[Region, Region]) -> None:
    before, after = levels
    now = {name: i for i, name in enumerate(after.palette)}
    was = np.array([now.get(name, -1) for name in before.palette], dtype=np.int16)[before.blocks]
    changed = {(int(x) + CONTEXT.min[0], int(y) + CONTEXT.min[1], int(z) + CONTEXT.min[2]) for y, z, x in np.argwhere(was != after.blocks)}
    written = {pos: block for box, block in stepped() for pos in cells_of(box)}
    assert changed == set(written)
    # The top step of all 56 flights across four columns, and one weathered step in each of two flights.
    assert len(written) == 56 * 4 + 2
    assert [box for box, _ in stepped()] == list(fills.clearances([read_json(PROJECT_ROOT / CLEAR)]))
    for (x, y, z), block in written.items():
        old = before.get(x, y, z)
        assert base_name(block).endswith("_stairs") and after.get(x, y, z) == block
        assert walk_edges(old) == ([2] * 4, [2] * 4) and base_name(old) != "packed_mud", (x, y, z, old)
        assert after.get(x, y + 1, z) == AIR and after.get(x, y + 2, z) == AIR, (x, y, z)
        # The stair it copies is one step down the flight: a block lower, against the way it rises.
        dx, dz = ((1, 0), (-1, 0), (0, 1), (0, -1))[int(block.split("weirdo_direction=")[1].rstrip("]"))]
        assert before.get(x - dx, y - 1, z - dz) == block, (x, y, z)


def test_no_step_is_in_a_cell_or_at_a_named_place() -> None:
    index = read_json(OUT_DIR / "pit_index.json")
    written = {pos for box, _ in stepped() for pos in cells_of(box)}
    named = {tuple(p) for p in index["points"].values()} | {tuple(w["pos"]) for w in index["warps"].values()}
    assert written & named == set()
    for cell in index["cells"]:
        low, high = cell["interior_min"], cell["interior_max"]
        room = Bounds((low[0] - 1, low[1] - 1, low[2] - 1), (high[0] + 1, high[1] + 1, high[2] + 1))
        assert not any(room.contains(pos) for pos in written), cell["id"]


def test_the_read_back_expects_the_steps() -> None:
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert CLEAR in args["removals"] and STEPS in args["additions"]
    assert len(fills.additions([read_json(PROJECT_ROOT / STEPS)])) == len(stepped())
