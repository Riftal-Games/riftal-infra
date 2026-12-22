"""Each check of the pit scan finds a fault planted in a small made-up map, and none of them speaks on the good one."""

from __future__ import annotations

import json
from dataclasses import replace
from pathlib import Path
from typing import Any

import numpy as np
import pytest

from designer import level, pit_scan
from designer.config import PROJECT_ROOT
from designer.level import LevelError, load_recipe, offline_region
from designer.pit_index import encode_set
from designer.pit_scan import Finding, accept, floating, scan
from designer.region import Bounds, Region

STONE = "minecraft:stone"
DOOR = "minecraft:iron_door[door_hinge_bit=false,minecraft:cardinal_direction=west,open_bit=false,upper_block_bit={}]"
LADDER = "minecraft:ladder[facing_direction=5]"
BOX = Bounds((0, 0, 0), (40, 30, 40))
# The blocks of the one mine: 11 by 11 and three deep, its top flush with the floor a player walks at y 6.
MINE = np.array([(x, y, z) for x in range(10, 21) for y in (3, 4, 5) for z in range(10, 21)])


def box(low: tuple[int, int, int], high: tuple[int, int, int]) -> dict[str, list[int]]:
    return {"min": list(low), "max": list(high)}


def index() -> dict[str, Any]:
    ladder = {"layer": 1, "x": 1, "z": 30, "y_from": 6, "y_to": 12, "facing": "east"}
    landing = {"name": "landing_1", **box((26, 5, 14), (30, 8, 18))}
    return {
        "centres": {"pit": [15, 15], "tower": [15, 15]}, "layers": [{"layer": 1, "terrace_y": 5, "mine": {"set": {"file": "one.bin"}}}],
        "decks": [{"deck": 1, "outer_radius": 9, "floor_y": [1, 2], "surface_y": 5}],
        "bridges": [{"name": "bridge_1", "tower_end": [23, 6, 16], "terrace_end": [27, 6, 16], "deck_y": 5, "width": 3, "landing": landing}],
        "zones": {"rim": {**box((0, 12, 0), (40, 24, 40)), "r": [0, 60], "also": {}}}, "floor": {"surface_y": 0}, "hall": {"r_t_max": 0, "y": [0, 0]},
        "transit": [], "gate": {}, "doorways": {}, "warps": {"deck_1": {"pos": [23, 6, 23]}}, "points": {}, "racks": {}, "stairs": [], "ladders": [ladder],
        "cells": [{"id": "L01", "layer": 1, "plate_inside": [34, 6, 35], "interior_min": [33, 6, 34], "interior_max": [35, 8, 36]}],
    }


@pytest.fixture
def good() -> Region:
    """A floor with the mine set in it, a cell behind an iron door, and a loft up a ladder, inside a wall too high to climb."""
    region = Region.empty("pit", BOX)
    region.fill(Bounds((0, 0, 0), (40, 5, 40)), STONE)
    region.fill(Bounds((0, 6, 0), (40, 16, 40)), STONE)
    region.fill(Bounds((1, 6, 1), (39, 16, 39)), "minecraft:air")
    # The loft: twelve blocks of floor at y 12, the top of its ladder one below the feet of who stands there.
    region.fill(Bounds((1, 11, 31), (3, 11, 34)), STONE)
    region.fill(Bounds((1, 6, 30), (1, 11, 30)), LADDER)
    region.fill(Bounds((0, 12, 30), (0, 16, 34)), STONE)
    region.fill(Bounds((32, 6, 33), (36, 16, 37)), STONE)
    region.fill(Bounds((33, 6, 34), (35, 8, 36)), "minecraft:air")
    region.set(32, 6, 35, DOOR.format("false"))
    region.set(32, 7, 35, DOOR.format("true"))
    region.fill(Bounds((0, 17, 0), (40, 30, 40)), STONE)
    return region


@pytest.fixture
def look(tmp_path: Path) -> Any:
    (tmp_path / "one.bin").write_bytes(encode_set((10, 3, 10), (11, 3, 11), MINE))

    def run(region: Region) -> list[Finding]:
        return scan(region, index(), {"sell_l01": [38, 6, 5]}, tmp_path)

    return run


def test_the_good_map_has_no_finding(good: Region, look: Any) -> None:
    assert [(f.check, f.name, f.detail, f.at) for f in look(good)] == []


def test_a_block_that_touches_nothing_is_floating_and_one_that_touches_a_corner_is_not(good: Region, look: Any) -> None:
    good.fill(Bounds((30, 13, 7), (31, 13, 7)), STONE)
    assert [(f.check, f.cells, f.low, f.high) for f in look(good)] == [("floating", 2, (30, 13, 7), (31, 13, 7))]
    good.set(32, 14, 8, STONE)
    assert [f.cells for f in floating(good)] == [3]
    good.fill(Bounds((33, 15, 9), (33, 16, 9)), STONE)
    assert floating(good) == []


def test_an_invisible_barrier_holds_nothing_up(good: Region) -> None:
    good.set(30, 13, 7, STONE)
    good.fill(Bounds((30, 14, 7), (30, 16, 7)), "minecraft:barrier")
    assert [f.at for f in floating(good)] == [(30, 13, 7)]


def test_a_loft_without_its_ladder_and_a_walled_off_window_cannot_be_reached(good: Region, look: Any) -> None:
    good.fill(Bounds((1, 7, 30), (1, 11, 30)), "minecraft:air")
    good.fill(Bounds((34, 6, 1), (34, 16, 9)), STONE)
    good.fill(Bounds((34, 6, 9), (39, 16, 9)), STONE)
    missed = [f for f in look(good) if f.check == "unreachable"]
    # Named places come before bare floor, whatever its size.
    assert missed[-1].name in ("layer 1", "rim") and not missed[0].name.startswith(("layer", "rim"))
    found = {(f.name, f.cells) for f in missed}
    # The window's pocket is 5 by 8 and the loft, the only floor in the rim's box, 3 by 4.
    assert found == {("pay window sell_l01", 2), ("layer 1", 40), ("zone rim", 2), ("rim", 12)}


def test_a_bridge_end_and_a_deck_no_one_can_get_to_are_named(good: Region, look: Any) -> None:
    for low, high in (((7, 6, 7), (24, 16, 7)), ((7, 6, 24), (24, 16, 24)), ((7, 6, 7), (7, 16, 24)), ((24, 6, 7), (24, 16, 24))):
        good.fill(Bounds(low, high), STONE)
    names = {f.name for f in look(good) if f.check == "unreachable"}
    assert {"bridge end bridge_1 tower_end", "warp deck_1", "mine 1"} <= names
    assert "bridge end bridge_1 terrace_end" not in names


@pytest.mark.parametrize(("depth", "trapped"), [(1, False), (2, True)])
def test_a_hole_deeper_than_a_jump_is_a_trap(good: Region, look: Any, depth: int, trapped: bool) -> None:
    good.fill(Bounds((28, 6 - depth, 28), (29, 5, 28)), "minecraft:air")
    found = [f for f in look(good) if f.check == "traps"]
    assert [(f.cells, f.low) for f in found] == ([(2, (28, 4, 28))] if trapped else [])
    assert all((27, 6, 28) in f.places for f in found)


@pytest.mark.parametrize(("fall", "reached"), [(22, True), (23, False)])
def test_a_fall_of_22_blocks_is_survived_and_one_of_23_is_not(fall: int, reached: bool) -> None:
    region = Region.empty("pit", Bounds((0, 0, 0), (2, 30, 0)))
    region.fill(Bounds((0, 0, 0), (0, fall + 1, 0)), STONE)
    region.fill(Bounds((1, 0, 0), (2, 1, 0)), STONE)
    walk = pit_scan.Walk(region)
    seen, held = walk.flood([int(np.ravel_multi_index((fall + 2, 0, 0), region.bounds.shape))])
    assert bool(seen[2, 0, 2]) is reached and len(held) == int(reached)


def test_an_entry_accepts_its_finding_until_it_grows_or_goes() -> None:
    entry = {"check": "floating", "box": box((0, 0, 0), (3, 3, 3)), "cells": 1, "reason": "a lamp"}
    small, big = (Finding.of("floating", "", "", np.array([(n, 1, 1) for n in range(size)])) for size in (1, 2))
    assert accept([small, big], [entry]) == [] and (small.accepted, big.accepted) == ("a lamp", None)
    assert "covers no finding" in accept([big], [entry])[0]
    assert "needs a check" in accept([small], [{**entry, "reason": " "}])[0]


def test_the_command_exits_1_on_a_finding_and_0_once_it_is_accepted(monkeypatch: pytest.MonkeyPatch, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    found = Finding.of("traps", "hall", "3 of 9 cells", np.array([(5, 6, 7)]))
    monkeypatch.setattr(pit_scan, "offline_region", lambda recipe: None)
    monkeypatch.setattr(pit_scan, "scan", lambda *args: [replace(found)])
    accepted: list[dict[str, Any]] = []
    monkeypatch.setattr(pit_scan, "read_json", lambda path: accepted if path.name == "pit_scan_accepted.json" else {"content_sha256": "aa"})
    monkeypatch.setattr(pit_scan, "content_sha256", lambda region: "aa")
    out = tmp_path / "scan.json"
    assert pit_scan.main(["--json", str(out)]) == 1
    assert json.loads(out.read_text(encoding="utf-8"))["findings"][0]["at"] == [5, 6, 7]
    assert "hall: 3 of 9 cells, at 5 6 7" in capsys.readouterr().out
    accepted.append({"check": "traps", "box": box((5, 6, 7), (5, 6, 7)), "cells": 1, "reason": "meant"})
    assert pit_scan.main(["--json", str(out)]) == 0
    monkeypatch.setattr(pit_scan, "content_sha256", lambda region: "bb")
    assert pit_scan.main(["--json", str(out)]) == 2 and pit_scan.main(["--json", str(out), "--unlocked"]) == 0


def test_the_pit_painted_offline_is_the_level_the_lock_names() -> None:
    recipe, lock = load_recipe("pit"), json.loads((PROJECT_ROOT / "levels" / "pit.lock.json").read_text(encoding="utf-8"))
    if level.input_hashes(recipe) != lock["inputs"]:
        pytest.skip("the recipe has changed since the lock, which a server build writes")
    assert level.content_sha256(offline_region(recipe)) == lock["content_sha256"]


def test_a_zone_that_needs_a_server_is_not_painted_offline() -> None:
    with pytest.raises(LevelError, match="cannot be painted offline"):
        offline_region(load_recipe("mine_a"))
