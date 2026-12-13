"""The four log racks and four pay windows on layer 1 (riftal-infra#1738)."""

from __future__ import annotations

import hashlib
import json
import shutil
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import Any

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills, pit_index
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import MANIFEST, OUT_DIR, RACKS, decode_set
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.test_pit_index import committed_index, strip
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, WINDOWS, RACK_SPEC = "specs/pit_pay_windows_l01_clear.json", "specs/pit_pay_windows_l01.json", "specs/pit_prop_racks.json"
# The builder's files, by the sha256 of their bytes.
SPEC_SHA = {
    CLEAR: "76e0a4455f0b898a7768ef1e1f12d1d4c543dd485693b819ac536d6e3df0330d",
    WINDOWS: "ff9e4612a821728f41a0b16fd116de8b6e2b4ff7c37b8093346f2f64399791e7",
    RACK_SPEC: "302ef28dc770a6166062de4a8d20167baed5a08cf39fbbe46f7a3d6b7638f1d4",
}
LOG, COUNTER = "minecraft:oak_log[pillar_axis=y]", "minecraft:waxed_weathered_cut_copper"
# Each rack's count and the sha256 of its positions as compact JSON in the builder's order, from the builder's piece.json.
RACK_POSITIONS = {
    "rack_south": (54, "fa956ce433d60e33d3d1e03689db824d5eb198d62980d4e922e6f39d5cef2b47"),
    "rack_west": (55, "4c3795e8e605eb62521498f77a1f917becd2058818e7f6d78c526730fc48fe42"),
    "rack_north": (54, "5421ad9a768eea3c58867d8ff4011604b67f68d0030dd070b6dbc3da01ff71be"),
    "rack_east": (55, "ae9954b6365207421b8407afa9d7054ebaf626a5a7c63a0f6b97fd0eee199dcf"),
}
POINTS = {"rack_south": (-10, 208, 117), "rack_west": (-117, 208, -9), "rack_north": (10, 208, -117), "rack_east": (117, 208, 9)}
WINDOWS_AT = {"sell_l01_s": (0, 208, 120), "sell_l01_w": (-120, 208, 0), "sell_l01_n": (0, 208, -120), "sell_l01_e": (120, 208, 0)}
SIDES = ("south", "west", "north", "east")
# The sha256 of the 416 cells the clear empties with the block each held (the builder's piece.json), and of the 15
# pit.sha256 lines naming the layer and contested sets, joined by newlines.
REPLACED_SHA = "c0a0adf822e2a64da804e56aac9ae97c28eb589e07a66057f1dbd5d1a3124c29"
OLD_SETS_SHA = "2605ef8fc8f678adc23d3b97149e3b07e573fa298f9fa669870bb065c9be6a7f"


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


def cleared() -> set[Pos]:
    return {pos for box in fills.clearances([spec(CLEAR)]) for pos in cells_of(box)}


def positions(name: str) -> set[Pos]:
    return {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}


def rack_cells(index: dict[str, Any], rack: str) -> list[Pos]:
    return [(p[0], p[1], p[2]) for p in index["racks"][rack]["positions"]]


def stand_of(at: Pos) -> Pos:
    """The cell a player stands in at a window, one block in from the counter."""
    return (int(np.sign(-at[0])) + at[0], at[1], int(np.sign(-at[2])) + at[2])


def digest(text: Any) -> str:
    return hashlib.sha256(json.dumps(text, separators=(",", ":")).encode()).hexdigest()


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, WINDOWS, RACK_SPEC))


def test_the_three_specs_are_the_builders_files_byte_for_byte() -> None:
    assert {n: hashlib.sha256((PROJECT_ROOT / n).read_bytes()).hexdigest() for n in SPEC_SHA} == SPEC_SHA


def test_the_recipe_clears_then_writes_the_windows_then_the_racks_and_the_read_back_expects_each() -> None:
    steps = [s.spec for s in load_recipe("pit").steps if s.build == "fill_box"]
    assert steps[steps.index(CLEAR) :][:3] == [CLEAR, WINDOWS, RACK_SPEC]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert CLEAR in args["removals"] and args["additions"][args["additions"].index(WINDOWS) :][:2] == [WINDOWS, RACK_SPEC]
    assert len(fills.clearances([spec(CLEAR)])) == 16 and len(fills.additions([spec(WINDOWS), spec(RACK_SPEC)])) == 164 + 115


def test_the_clear_empties_the_416_cells_the_builder_named_and_every_fill_lands_in_air_or_in_one_of_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    windows, racks, emptied = written(WINDOWS), written(RACK_SPEC), cleared()
    assert len(emptied) == 416 and digest([[list(p), before.get(*p)] for p in sorted(emptied)]) == REPLACED_SHA
    assert all(before.get(*p) != AIR and after.get(*p) == windows.get(p, AIR) for p in emptied)
    assert len(windows) == 408 and len(racks) == 414 and not windows.keys() & racks.keys() and not racks.keys() & emptied
    assert {p: before.get(*p) for p in windows if p not in emptied and before.get(*p) != AIR} == {}
    assert {p: before.get(*p) for p in racks if before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p, block in {**windows, **racks}.items() if after.get(*p) != block} == {}


@pytest.mark.parametrize("rack", RACKS)
def test_a_rack_lists_the_builders_log_positions_in_order_and_only_upright_oak_logs(rack: str, levels: tuple[Region, Region]) -> None:
    after, index = levels[1], committed_index()
    listed = index["racks"][rack]["positions"]
    assert (len(listed), digest(listed)) == RACK_POSITIONS[rack] and index["racks"][rack]["count"] == len(listed)
    assert listed == sorted(listed) and len({tuple(p) for p in listed}) == len(listed)
    box = read_json(PROJECT_ROOT / "specs" / "pit_index.json")["racks"]["boxes"][rack]
    low, high = (tuple(box[k][i] + index["origin"][i] for i in range(3)) for k in ("min", "max"))
    # Every log in the box is listed, so the posts, beams, stump and lanterns beside the logs are not.
    box_cells = cells_of(Bounds(low, high))
    assert sorted(p for p in box_cells if after.get(*p) == LOG) == sorted(map(tuple, listed)) and {after.get(*tuple(p)) for p in listed} == {LOG}
    assert any(after.get(*p) != LOG and after.get(*p) != AIR for p in box_cells)


def test_the_index_lists_the_four_racks_in_order_with_their_points_and_the_sets_are_unchanged() -> None:
    index = committed_index()
    assert list(index["racks"]) == list(RACKS) and index["format"] == 2
    for name, rack in index["racks"].items():
        assert list(rack) == ["point", "count", "positions"] and tuple(rack["point"]) == POINTS[name]
        assert name not in index["points"]
    assert set().union(*(set(rack_cells(index, n)) for n in RACKS)) == {p for p, b in written(RACK_SPEC).items() if b == LOG}
    assert sum(len(rack_cells(index, n)) for n in RACKS) == 218
    lines = (OUT_DIR / MANIFEST).read_text(encoding="utf-8").splitlines()
    layers = [line for line in lines if "layer_" in line or "contested" in line]
    assert len(lines) == 19 and len(layers) == 15 and hashlib.sha256("\n".join(layers).encode()).hexdigest() == OLD_SETS_SHA
    assert index["counts"] == {"layers": 14, "decks": 13, "cells": 1869, "ladders": 111, "stairs": 56, "bridges": 52, "transit": 139}


def test_each_window_is_a_sell_and_pay_window_location_on_its_middle_counter_block(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    found = {loc.name: loc for loc in WorldIndex.load().locations if loc.name.startswith("sell_l01_")}
    assert sorted(found) == sorted(WINDOWS_AT)
    for name, at in WINDOWS_AT.items():
        assert (found[name].world, tuple(found[name].pos), found[name].tags) == ("pit", at, ["pay_window", "sell"]), name
        along = (1, 0) if at[2] else (0, 1)
        assert [after.get(at[0] + k * along[0], at[1], at[2] + k * along[1]) for k in (-1, 0, 1)] == [COUNTER] * 3, name
        stand = stand_of(at)
        assert [after.get(stand[0], stand[1] + n, stand[2]) for n in range(4)] == [AIR] * 4 and after.get(stand[0], 207, stand[2]) != AIR


def test_the_window_locations_and_rack_points_lie_in_the_first_layers_deck_zone() -> None:
    index = committed_index()
    zone = index["zones"]["deck_1"]
    assert pit_index.place_problems(index) == []
    for x, y, z in [*POINTS.values(), *WINDOWS_AT.values(), *map(stand_of, WINDOWS_AT.values())]:
        assert zone["min"][1] <= y <= zone["max"][1] and max(abs(x), abs(z)) <= zone["max"][0]
        assert zone["r"][0] <= float(np.hypot(x - index["origin"][0], z - index["origin"][2])) <= zone["r"][1]


def test_no_rack_or_window_cell_lies_on_a_deck_a_bridge_or_in_a_mine_set() -> None:
    index = committed_index()
    touched = {*written(WINDOWS), *written(RACK_SPEC), *cleared()}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin"]
    assert touched & set().union(*map(positions, sets)) == set()
    centre = index["centres"]["tower"]
    assert min(float(np.hypot(x - centre[0], z - centre[1])) for x, _, z in touched) > max(d["outer_radius"] for d in index["decks"])
    for bridge in index["bridges"]:
        landing = Bounds(tuple(bridge["landing"]["min"]), tuple(bridge["landing"]["max"]))
        assert touched & {tuple(p) for p in strip(bridge).tolist()} == set() and not any(landing.contains(p) for p in touched), bridge["name"]


def walk(region: Region, check: checks_mod.CheckSpec) -> Any:
    return checks_mod.CHECK_RUNNERS["path_exists"](checks_mod.RunContext({"pit": region}), WorldIndex.load(), check.args)


def test_each_bridge_end_reaches_its_window_and_its_rack_with_no_jump_and_no_pit_walk_is_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    ends = {b["bearing"]: b["terrace_end"] for b in committed_index()["bridges"] if b["deck"] == 1}
    assert len(walks) == 117
    for side in SIDES:
        for kind, goal in (("window", stand_of(WINDOWS_AT[f"sell_l01_{side[0]}"])), ("rack", POINTS[f"rack_{side}"])):
            args = walks[f"pit_walk_{kind}_{side}"].args
            assert args["jump"] is False and args["from"] == ",".join(map(str, ends[side])) and args["to"] == ",".join(map(str, goal))
    for check in walks.values():
        was, now = walk(before, check), walk(after, check)
        assert was.ok and now.ok and now.length <= was.length, (check.id, now.detail)


def indexed(tmp_path: Path, mutate: Any) -> Path:
    """A copy of the pit folder whose index ``mutate`` has changed and whose manifest names the changed index."""
    copy, index = tmp_path / "pit", committed_index()
    shutil.copytree(OUT_DIR, copy)
    mutate(index)
    body = (json.dumps(index, separators=(",", ":")) + "\n").encode("utf-8")
    (copy / "pit_index.json").write_bytes(body)
    lines = (copy / MANIFEST).read_text(encoding="utf-8").splitlines(keepends=True)
    (copy / MANIFEST).write_text("".join(f"{hashlib.sha256(body).hexdigest()}  pit_index.json\n" if "pit_index" in ln else ln for ln in lines), encoding="utf-8", newline="\n")
    return copy


def a_mine_cell(index: dict[str, Any]) -> list[int]:
    return [int(v) for v in decode_set((OUT_DIR / index["layers"][0]["mine"]["set"]["file"]).read_bytes())[2][0]]


@pytest.mark.parametrize(
    ("mutate", "message"),
    [
        (lambda i: i["racks"].pop("rack_north"), "racks are"),
        (lambda i: i["racks"]["rack_south"].update(count=53), "rack_south: count 53, lists 54"),
        (lambda i: i["racks"]["rack_east"]["positions"].pop(), "rack_east: count 55, lists 54"),
        (lambda i: i["racks"]["rack_west"]["positions"].append(i["racks"]["rack_west"]["positions"][0]), "lists a position twice"),
        (lambda i: i["racks"]["rack_north"]["positions"].__setitem__(0, i["racks"]["rack_south"]["positions"][0]), "rack_south"),
        (lambda i: i["racks"]["rack_east"]["positions"].__setitem__(0, a_mine_cell(i)), "layer 1"),
        (lambda i: i["racks"]["rack_east"].update(positions=[], count=0), "rack_east: count 0, lists 0"),
        (lambda i: i["racks"]["rack_west"]["positions"].__setitem__(1, [-119.5, 208, -13]), "rack_west: positions are not a list of integer triples"),
        (lambda i: i["racks"]["rack_north"]["positions"].__setitem__(1, [4, 209]), "rack_north: positions are not a list of integer triples"),
    ],
)
def test_the_verifier_refuses_a_rack_whose_count_or_cells_do_not_hold(tmp_path: Path, mutate: Any, message: str) -> None:
    problems = pit_index.verify(indexed(tmp_path, mutate))
    assert any(message in problem for problem in problems), problems


@contextmanager
def sealed(region: Region, at: Pos) -> Iterator[None]:
    """Stone over feet and head of every cell within 2 of ``at``: the walk snaps a blocked goal to a standable cell within 1."""
    cells = [(at[0] + dx, at[1] + dy, at[2] + dz) for dx in range(-2, 3) for dz in range(-2, 3) for dy in (0, 1)]
    was = {cell: region.get(*cell) for cell in cells}
    for cell in cells:
        region.set(*cell, "minecraft:stone")
    try:
        yield
    finally:
        for cell, block in was.items():
            region.set(*cell, block)


@pytest.mark.parametrize("side", SIDES)
def test_a_sealed_window_stand_or_rack_point_fails_its_walk(side: str, levels: tuple[Region, Region]) -> None:
    after = levels[1]
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    for kind, goal in (("window", stand_of(WINDOWS_AT[f"sell_l01_{side[0]}"])), ("rack", POINTS[f"rack_{side}"])):
        check = walks[f"pit_walk_{kind}_{side}"]
        assert walk(after, check).ok
        with sealed(after, goal):
            assert not walk(after, check).ok, check.id
        assert walk(after, check).ok
