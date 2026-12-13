"""The 24 pay booths on the corners of layers 2, 4, 6, 8, 10 and 12 (riftal-infra#1757)."""

from __future__ import annotations

from collections import Counter
from typing import Any

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR
from designer.level import load_recipe
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_index import committed_index, strip
from tests.test_pit_pay_windows_flat import CLEAR as FLAT_CLEAR
from tests.test_pit_pay_windows_flat import EARLIER as FLAT_EARLIER
from tests.test_pit_pay_windows_flat import STEPS as FLAT_STEPS
from tests.test_pit_pay_windows_flat import WINDOWS as FLAT_WINDOWS
from tests.test_pit_pay_windows_flat import canonical_sha, cleared, spec, written
from tests.test_pit_racks_windows import COUNTER, digest, positions, sealed, stand_of, walk
from tests.test_pit_steps import Pos, built

CLEAR, WINDOWS = "specs/pit_pay_windows_l02_l12_corner_clear.json", "specs/pit_pay_windows_l02_l12_corner.json"
# The builder's two specs by the sha256 of their parsed JSON in canonical form (sorted keys, compact separators). The
# committed files pack twelve fills to a line, so their bytes differ from the builder's.
CANONICAL_SHA = {
    CLEAR: "407a06e4dd8d253da658e803a76966d4d6cb572408256e11d94090f171fa93d5",
    WINDOWS: "260b02cd166a461a0cc94bd0366d28d4a23346cbbb9f4e0b76261c1f8f11efaa",
}
# The sha256 of the 1,198 cells the clear empties with the block each held, and of each booth's middle counter block,
# the other two counter blocks, stand cell and kept-free cell as the builder's piece.json lists them.
REPLACED_SHA = "27820608addb65d819381238bc3e6edd8c48381f6946f19efffd2a1933ea174b"
BOOTHS_SHA = "7dcd6ab66040444653da4f82a73f093ba99b0ce9cd6647733d72d6fe4a25b9c3"
BEARING = {"se": "south-east", "sw": "south-west", "nw": "north-west", "ne": "north-east"}
# Each booth's middle counter block. The nose between the cell wings is not square on every layer, so a layer's four
# corners are not mirrors of one another.
MIDDLE = {
    **dict(zip((f"sell_l02_{k}" for k in BEARING), ((81, 188, 81), (-81, 188, 81), (-81, 188, -81), (80, 188, -81)), strict=True)),
    **dict(zip((f"sell_l04_{k}" for k in BEARING), ((75, 148, 69), (-75, 148, 69), (-75, 148, -69), (69, 148, -75)), strict=True)),
    **dict(zip((f"sell_l06_{k}" for k in BEARING), ((63, 108, 64), (-63, 108, 64), (-63, 108, -64), (63, 108, -64)), strict=True)),
    **dict(zip((f"sell_l08_{k}" for k in BEARING), ((58, 68, 52), (-58, 68, 52), (-57, 68, -53), (52, 68, -58)), strict=True)),
    **dict(zip((f"sell_l10_{k}" for k in BEARING), ((46, 28, 47), (-46, 28, 47), (-46, 28, -47), (46, 28, -47)), strict=True)),
    **dict(zip((f"sell_l12_{k}" for k in BEARING), ((39, -12, 38), (-39, -12, 37), (-39, -12, -38), (37, -12, -39)), strict=True)),
}
BARREL, HOPPER = "minecraft:barrel[facing_direction=1,open_bit=false]", "minecraft:hopper[facing_direction=0,toggle_bit=false]"


def booth(at: Pos) -> dict[str, Any]:
    """The counter's L bends outward from the pit's axis, and a player stands diagonally in from the bend."""
    sx, sz = int(np.sign(at[0])), int(np.sign(at[2]))
    return {
        "location": list(at),
        "counter": sorted([list(at), [at[0] + sx, at[1], at[2]], [at[0], at[1], at[2] + sz]]),
        "stand": [at[0] - sx, at[1], at[2] - sz],
        "npc": [at[0] + sx, at[1], at[2] + sz],
    }


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, WINDOWS))


def test_the_two_specs_hold_the_builders_content_repacked() -> None:
    assert {n: canonical_sha(n) for n in CANONICAL_SHA} == CANONICAL_SHA


def test_the_recipe_clears_then_writes_the_booths_after_the_flat_windows_and_before_the_stone_and_the_read_back_expects_each() -> None:
    steps = [s.spec for s in load_recipe("pit").steps]
    assert steps.index(FLAT_WINDOWS) < steps.index(CLEAR) and steps.index(WINDOWS) == steps.index(CLEAR) + 1 < steps.index("specs/pit_stone.json")
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"].index(FLAT_CLEAR) < args["removals"].index(CLEAR) and args["additions"].index(FLAT_WINDOWS) < args["additions"].index(WINDOWS)
    assert args["removals"].count(CLEAR) == 1 and args["additions"].count(WINDOWS) == 1
    assert len(fills.clearances([spec(CLEAR)])) == 172 and len(fills.additions([spec(WINDOWS)])) == 932


def test_the_clear_empties_the_1198_cells_the_builder_named_and_every_booth_cell_lands_in_air_or_in_one_of_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    windows, emptied = written(WINDOWS), cleared(CLEAR)
    assert len(emptied) == 1198 and digest([[list(p), before.get(*p)] for p in sorted(emptied)]) == REPLACED_SHA
    assert all(before.get(*p) != AIR for p in emptied) and len(windows) == 1756 and len(windows.keys() & emptied) == 999
    held = Counter(before.get(*p) for p in emptied)
    assert (held[BARREL], held[HOPPER], held["minecraft:barrier"]) == (16, 16, 12)
    assert not any("stairs" in block or "ladder" in block for block in held)
    assert {p: before.get(*p) for p in windows if p not in emptied and before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p in emptied if after.get(*p) != windows.get(p, AIR)} == {}
    assert {p: after.get(*p) for p, block in windows.items() if after.get(*p) != block} == {}


def test_the_index_holds_24_booth_locations_each_at_a_middle_counter_block_and_no_pay_window_is_a_rank_up_point() -> None:
    locations = WorldIndex.load().locations
    found = {loc.name: loc for loc in locations if len(loc.name) == 11 and loc.name.startswith("sell_l")}
    assert sorted(found) == sorted(MIDDLE) and len(found) == 24
    for name, loc in found.items():
        assert (loc.world, tuple(loc.pos), loc.yaw, loc.pitch, loc.tags) == ("pit", MIDDLE[name], 0, 0, ["pay_window", "sell"]), name
    pay = [loc for loc in locations if "pay_window" in loc.tags]
    assert len(pay) == 56 and not any("rankup" in loc.tags for loc in pay)
    assert Counter(loc.name[6:8] for loc in pay) == {f"{n:02d}": 4 for n in range(1, 15)}


def test_the_booth_cells_are_the_builders_counter_stand_and_kept_free_cells() -> None:
    assert digest({name: booth(at) for name, at in MIDDLE.items()}) == BOOTHS_SHA


def test_each_counter_is_an_l_of_three_blocks_with_the_location_in_the_middle_and_floor_and_head_room_at_the_stand_cell(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    placed = {loc.name: tuple(loc.pos) for loc in WorldIndex.load().locations}
    for name in MIDDLE:
        cells = booth(placed[name])
        assert [after.get(*p) for p in cells["counter"]] == [COUNTER] * 3, name
        assert placed[name] in map(tuple, cells["counter"]) and stand_of(placed[name]) == tuple(cells["stand"])
        x, y, z = cells["stand"]
        assert [after.get(x, y + n, z) for n in range(3)] == [AIR] * 3 and after.get(x, y - 1, z) != AIR, name
        x, y, z = cells["npc"]
        assert [after.get(x, y + n, z) for n in range(2)] == [AIR] * 2, name


def test_no_cell_the_booths_write_or_clear_is_in_a_mine_set_an_earlier_piece_a_deck_a_bridge_a_landing_or_a_cell_interior() -> None:
    index = committed_index()
    touched = {*written(WINDOWS), *cleared(CLEAR)}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin"]
    assert touched & set().union(*map(positions, sets)) == set()
    earlier: set[Pos] = set()
    for name in (*FLAT_EARLIER, FLAT_CLEAR, FLAT_STEPS, FLAT_WINDOWS):
        earlier |= cleared(name) if name.endswith("_clear.json") else set(written(name))
    assert touched & earlier == set()
    centre = index["centres"]["tower"]
    assert min(float(np.hypot(x - centre[0], z - centre[1])) for x, _, z in touched) > max(d["outer_radius"] for d in index["decks"])
    inside: dict[Pos, int] = {}
    for bridge in index["bridges"]:
        landing = Bounds(tuple(bridge["landing"]["min"]), tuple(bridge["landing"]["max"]))
        assert touched & {tuple(p) for p in strip(bridge).tolist()} == set(), bridge["name"]
        inside |= {p: landing.min[1] for p in touched if landing.contains(p)}
    # The counter's copper paving reaches the floor row in front of and beside it in 16 landing boxes, and the foot of two old
    # chutes stood one block above it in two of them. No other cell of a landing box is touched.
    assert len(inside) == 25 and {p for p, floor in inside.items() if p[1] != floor} == {(38, -12, -38), (-38, -12, 38)}
    cloud = np.array(sorted(touched))
    for cell in index["cells"]:
        low, high = np.array(cell["interior_min"]), np.array(cell["interior_max"])
        assert not ((cloud >= low) & (cloud <= high)).all(axis=1).any(), cell["id"]


def test_the_24_walks_run_from_the_corner_bridge_end_to_the_stand_cell_and_every_pit_walk_passes_and_is_no_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    ends = {(b["deck"], b["bearing"]): b["terrace_end"] for b in committed_index()["bridges"]}
    assert len(walks) == 129
    for name, at in MIDDLE.items():
        args = walks[f"pit_walk_{name}"].args
        start = ends[(int(name[6:8]), BEARING[name[-2:]])]
        assert args["jump"] is False and args["from"] == ",".join(map(str, start)) and args["to"] == ",".join(map(str, booth(at)["stand"])), name
    for check in walks.values():
        was, now = walk(before, check), walk(after, check)
        assert was.ok and now.ok and now.length <= was.length, (check.id, now.detail)


@pytest.mark.parametrize("name", ["sell_l02_ne", "sell_l04_sw", "sell_l08_nw", "sell_l10_se", "sell_l12_sw"])
def test_a_sealed_booth_stand_cell_fails_its_walk(name: str, levels: tuple[Region, Region]) -> None:
    after = levels[1]
    check = next(c for c in checks_mod.load_checks() if c.id == f"pit_walk_{name}")
    assert walk(after, check).ok
    with sealed(after, tuple(booth(MIDDLE[name])["stand"])):
        assert not walk(after, check).ok, check.id
    assert walk(after, check).ok
