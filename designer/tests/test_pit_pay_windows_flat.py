"""The 28 pay windows in the flat walls of layers 3, 5, 7, 9, 11, 13 and 14 (riftal-infra#1743)."""

from __future__ import annotations

import hashlib
import json
from typing import Any

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_index import committed_index, strip
from tests.test_pit_racks_windows import COUNTER, digest, positions, sealed, stand_of, walk
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, WINDOWS = "specs/pit_pay_windows_l03_l14_flat_clear.json", "specs/pit_pay_windows_l03_l14_flat.json"
STEPS = "specs/pit_pay_windows_l13_steps.json"
# The four layer 13 cells where a grand stairway's stair step must survive the window's counter backing, which the
# builder's piece.json names as replaced stairs, each with the block it must hold afterwards.
STEP = "minecraft:polished_blackstone_brick_stairs[minecraft:corner=none,upside_down_bit=false,weirdo_direction={}]"
STEP_CELLS = {(-49, -26, 3): STEP.format(3), (-3, -26, -49): STEP.format(0), (3, -26, 49): STEP.format(1), (49, -26, -3): STEP.format(2)}
EARLIER = ("specs/pit_pay_windows_l01_clear.json", "specs/pit_pay_windows_l01.json", "specs/pit_prop_racks.json", "specs/pit_farm_clear.json", "specs/pit_farm.json")
# The builder's two specs by the sha256 of their parsed JSON in canonical form (sorted keys, compact separators). The
# committed files pack ten fills to a line, so their bytes differ from the builder's.
CANONICAL_SHA = {
    CLEAR: "5f7b94f061b2fb3f9c85b84b2ebbf981761eb8b0d15acae75b14d71867aee651",
    WINDOWS: "fc3b8c07badc9183d0d30deb90bab3ba03905163ae2159610326a0b5ac2398fc",
}
# The sha256 of the 2,998 cells the clear empties with the block each held, from the builder's piece.json.
REPLACED_SHA = "b6cbb92e757988758fa49c2404e72667b56e93d49d21c9a9fbd07a6de8b68d46"
LAYERS = (3, 5, 7, 9, 11, 13, 14)
SIDES = {"s": "south", "w": "west", "n": "north", "e": "east"}
NAMES = [f"sell_l{layer:02d}_{k}" for layer in LAYERS for k in SIDES]
# The counter's middle block for each layer, on the south side.
MIDDLE_Z = {3: 108, 5: 96, 7: 84, 9: 72, 11: 60, 13: 48, 14: 42}
TERRACE_Y = {3: 168, 5: 128, 7: 88, 9: 48, 11: 8, 13: -32, 14: -52}
# Layer 14 has no bridge: its walks start this far from the stand cell, as a bridge's terrace end is on the decks.
RING_WALK = 14


def spec(name: str) -> dict[str, Any]:
    return read_json(PROJECT_ROOT / name)


def written(name: str) -> dict[Pos, str]:
    """Every cell a spec's fills write, each once."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(spec(name)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            assert pos not in placed, f"{name} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def cleared(name: str = CLEAR) -> set[Pos]:
    return {pos for box in fills.clearances([spec(name)]) for pos in cells_of(box)}


def canonical_sha(name: str) -> str:
    return hashlib.sha256(json.dumps(spec(name), sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def window_at(name: str) -> Pos:
    layer, k = int(name[6:8]), name[-1]
    z = MIDDLE_Z[layer]
    return {"s": (0, TERRACE_Y[layer], z), "w": (-z, TERRACE_Y[layer], 0), "n": (0, TERRACE_Y[layer], -z), "e": (z, TERRACE_Y[layer], 0)}[k]


def walk_start(name: str, ends: dict[tuple[int, str], list[int]]) -> Pos:
    layer, k = int(name[6:8]), name[-1]
    stand = stand_of(window_at(name))
    if layer == 14:
        return (stand[0] - RING_WALK * int(np.sign(stand[0])), stand[1], stand[2] - RING_WALK * int(np.sign(stand[2])))
    end = ends[(layer, SIDES[k])]
    return (end[0], end[1], end[2])


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, STEPS, WINDOWS))


def test_the_two_specs_hold_the_builders_content_repacked() -> None:
    assert {n: canonical_sha(n) for n in CANONICAL_SHA} == CANONICAL_SHA


def test_the_recipe_clears_then_writes_the_four_steps_then_the_windows_after_the_farm_and_the_read_back_expects_each() -> None:
    steps = [s.spec for s in load_recipe("pit").steps]
    assert steps[steps.index("specs/pit_farm.json") + 1 :][:3] == [CLEAR, STEPS, WINDOWS]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"][args["removals"].index("specs/pit_farm_clear.json") :][:2] == ["specs/pit_farm_clear.json", CLEAR]
    assert args["additions"][args["additions"].index("specs/pit_farm.json") :][:3] == ["specs/pit_farm.json", STEPS, WINDOWS]
    assert len(fills.clearances([spec(CLEAR)])) == 121 and len(fills.additions([spec(WINDOWS)])) == 1108


def test_the_clear_empties_the_2998_cells_the_builder_named_and_every_window_cell_lands_in_air_or_in_one_of_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    windows, emptied = written(WINDOWS), cleared()
    assert len(emptied) == 2998 and digest([[list(p), before.get(*p)] for p in sorted(emptied)]) == REPLACED_SHA
    assert all(before.get(*p) != AIR for p in emptied) and len(windows) == 2808
    assert {p: after.get(*p) for p in emptied if p not in STEP_CELLS and after.get(*p) != windows.get(p, AIR)} == {}
    assert {p: before.get(*p) for p in windows if p not in emptied and before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p, block in windows.items() if p not in STEP_CELLS and after.get(*p) != block} == {}


def test_the_steps_spec_writes_the_four_stair_cells_the_builder_replaced_each_inside_the_clear_and_the_window_backing(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    assert written(STEPS) == STEP_CELLS and len(fills.additions([spec(STEPS)])) == 4
    assert set(STEP_CELLS) <= cleared() and {windows for windows in written(WINDOWS) if windows in STEP_CELLS} == set(STEP_CELLS)
    assert {p: after.get(*p) for p in STEP_CELLS} == STEP_CELLS


def test_the_index_holds_28_window_locations_four_per_layer_and_none_is_a_rank_up_point() -> None:
    found = {loc.name: loc for loc in WorldIndex.load().locations if loc.name.startswith("sell_l") and len(loc.name) == 10 and loc.name[6:8] != "01"}
    assert sorted(found) == sorted(NAMES) and len(found) == 28
    for name, loc in found.items():
        assert (loc.world, tuple(loc.pos), loc.yaw, loc.pitch, loc.tags) == ("pit", window_at(name), 0, 0, ["pay_window", "sell"]), name
    pay = [loc for loc in WorldIndex.load().locations if "pay_window" in loc.tags]
    assert len([loc for loc in pay if len(loc.name) == 10]) == 32 and not any("rankup" in loc.tags for loc in pay)
    assert {n: sum(1 for k in SIDES if f"sell_l{n:02d}_{k}" in found) for n in LAYERS} == dict.fromkeys(LAYERS, 4)


def test_each_window_stands_on_the_middle_of_three_counter_blocks_with_floor_and_head_room_at_its_stand_cell(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    placed = {loc.name: tuple(loc.pos) for loc in WorldIndex.load().locations}
    for name in NAMES:
        at = placed[name]
        along = (1, 0) if at[2] else (0, 1)
        assert [after.get(at[0] + k * along[0], at[1], at[2] + k * along[1]) for k in (-1, 0, 1)] == [COUNTER] * 3, name
        stand = stand_of(at)
        assert [after.get(stand[0], stand[1] + n, stand[2]) for n in range(4)] == [AIR] * 4, name
        assert after.get(stand[0], stand[1] - 1, stand[2]) != AIR, name


def test_no_cell_the_windows_write_or_clear_is_in_a_mine_set_an_earlier_piece_a_deck_a_bridge_or_a_landing() -> None:
    index = committed_index()
    touched = {*written(WINDOWS), *cleared()}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin"]
    assert touched & set().union(*map(positions, sets)) == set()
    earlier: set[Pos] = set()
    for name in EARLIER:
        earlier |= cleared(name) if name.endswith("_clear.json") else set(written(name))
    assert touched & earlier == set()
    centre = index["centres"]["tower"]
    assert min(float(np.hypot(x - centre[0], z - centre[1])) for x, _, z in touched) > max(d["outer_radius"] for d in index["decks"])
    for bridge in index["bridges"]:
        landing = Bounds(tuple(bridge["landing"]["min"]), tuple(bridge["landing"]["max"]))
        assert touched & {tuple(p) for p in strip(bridge).tolist()} == set() and not any(landing.contains(p) for p in touched), bridge["name"]


def test_the_28_walks_run_from_the_bridge_end_or_the_causeway_to_the_stand_cell_and_every_pit_walk_passes_and_is_no_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    ends = {(b["deck"], b["bearing"]): b["terrace_end"] for b in committed_index()["bridges"]}
    assert len(walks) == 95
    for name in NAMES:
        args = walks[f"pit_walk_{name}"].args
        assert args["jump"] is False and args["from"] == ",".join(map(str, walk_start(name, ends))) and args["to"] == ",".join(map(str, stand_of(window_at(name)))), name
    for check in walks.values():
        was, now = walk(before, check), walk(after, check)
        assert was.ok and now.ok and now.length <= was.length, (check.id, now.detail)


@pytest.mark.parametrize("name", ["sell_l03_n", "sell_l05_e", "sell_l09_s", "sell_l13_w", "sell_l14_s", "sell_l14_e"])
def test_a_sealed_window_stand_cell_fails_its_walk(name: str, levels: tuple[Region, Region]) -> None:
    after = levels[1]
    check = next(c for c in checks_mod.load_checks() if c.id == f"pit_walk_{name}")
    assert walk(after, check).ok
    with sealed(after, stand_of(window_at(name))):
        assert not walk(after, check).ok, check.id
    assert walk(after, check).ok
