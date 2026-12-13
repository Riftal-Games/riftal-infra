"""The farm shelf on the pit's south wall: its two specs, three crop sets, safe zone, point and walks (riftal-infra#1739)."""

from __future__ import annotations

import hashlib
import json
import math
import shutil
from dataclasses import replace
from pathlib import Path
from typing import Any

import pytest

from designer import checks as checks_mod
from designer import fills, pit_index
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_handoff import PLACEHOLDER, pit_matches_handoff
from designer.pit_index import FARMS, MANIFEST, OUT_DIR, decode_set, farm_file
from designer.region import Bounds, Region
from designer.world_index import WorldIndex
from tests.pit_fixture import build
from tests.test_pit_index import SCRIPT, committed_index, deliver, needs_script, tampered
from tests.test_pit_racks_windows import digest, walk
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, FARM = "specs/pit_farm_clear.json", "specs/pit_farm.json"
# The builder's files, by the sha256 of their bytes.
SPEC_SHA = {
    CLEAR: "e1b77b52a1f204796a7d41b41d3e439cc02d9a565714be334b82ea1f741e8450",
    FARM: "dce4f0698dd3df0be1ba2e6a4858290444a1777013d5dc2a0014ca30e4b4e233",
}
PLANTS = {
    "farm_wheat": ("minecraft:wheat[growth=7]", 353, "c72cb980367c9c6521465831607debeffda8dc346ccdbd8f24579f0c272aaa4a"),
    "farm_carrots": ("minecraft:carrots[growth=7]", 229, "8831d1b51dee4837f242cf96d8a8b978ef105d9f50f31b1886bed67de07eb646"),
    "farm_potatoes": ("minecraft:potatoes[growth=7]", 183, "c2739dddbe32dd9ae96ced0d649f99259631f87f96dfa38c17a2f07e60fb21f2"),
}
FARMLAND = "minecraft:farmland[moisturized_amount=7]"
# The sha256 of the 85 cells the clear empties with the block each held, from the builder's piece.json, and of the 19
# pit.sha256 lines naming the layer, contested and rack sets as they were before the farm, joined by newlines.
REPLACED_SHA = "2da23f2a63e31326ad6a97f248f4f1707d08acbf2f0ea1f0132f6796603f8fac"
EARLIER_SETS_SHA = "69ab2b231b0124a8a20fd660521347a1617c24b6a2761cf0a4ac81f3b6e9a422"
SHELF = {"min": [-42, 227, 129], "max": [42, 246, 152]}
GATEWAY = {"min": [-2, 227, 132], "max": [2, 233, 136]}
STAIR_TOP, FARM_RIM = (-11, 228, 122), (0, 228, 135)
MIDDLE, BARN = (0, 228, 145), (34, 228, 147)


def spec(name: str) -> dict[str, Any]:
    return read_json(PROJECT_ROOT / name)


def written(name: str) -> dict[Pos, str]:
    """Every cell a spec's fills write; the first fill over a cell keeps it, as the level's fills replace air only."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(spec(name)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            placed.setdefault(pos, one["block"])
    return placed


def cleared() -> set[Pos]:
    return {pos for box in fills.clearances([spec(CLEAR)]) for pos in cells_of(box)}


def positions(name: str) -> set[Pos]:
    return {(int(x), int(y), int(z)) for x, y, z in decode_set((OUT_DIR / name).read_bytes())[2]}


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built((CLEAR, FARM))


def test_the_two_specs_are_the_builders_files_byte_for_byte() -> None:
    assert {n: hashlib.sha256((PROJECT_ROOT / n).read_bytes()).hexdigest() for n in SPEC_SHA} == SPEC_SHA


def test_the_recipe_clears_then_writes_the_farm_after_the_racks_and_before_the_stone_and_the_read_back_expects_each() -> None:
    steps = [s.spec for s in load_recipe("pit").steps]
    assert steps[steps.index("specs/pit_prop_racks.json") + 1 :] == [CLEAR, FARM, "specs/pit_stone.json"]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"][-1] == CLEAR and args["additions"][-1] == FARM
    assert len(fills.clearances([spec(CLEAR)])) == 6 and len(fills.additions([spec(FARM)])) == 868


def test_the_clear_empties_the_85_cells_the_builder_named_and_every_farm_cell_lands_in_air_or_in_one_of_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    farm, emptied = written(FARM), cleared()
    assert len(emptied) == 85 and digest([[list(p), before.get(*p)] for p in sorted(emptied)]) == REPLACED_SHA
    assert all(before.get(*p) != AIR and after.get(*p) == farm.get(p, AIR) for p in emptied)
    assert len(farm) == 5949
    assert {p: before.get(*p) for p in farm if p not in emptied and before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p, block in farm.items() if after.get(*p) != block} == {}


def test_the_farm_touches_no_cell_of_the_racks_the_windows_or_the_earlier_sets() -> None:
    touched = {*written(FARM), *cleared()}
    others = {*written("specs/pit_prop_racks.json"), *written("specs/pit_pay_windows_l01.json")}
    others |= {pos for box in fills.clearances([spec("specs/pit_pay_windows_l01_clear.json")]) for pos in cells_of(box)}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin"]
    assert touched & others == set() and touched & set().union(*map(positions, sets)) == set()


@pytest.mark.parametrize("name", FARMS)
def test_a_crop_set_holds_the_builders_plant_positions_and_only_them(name: str, levels: tuple[Region, Region]) -> None:
    after = levels[1]
    block, count, sha = PLANTS[name]
    found = sorted(positions(farm_file(name)))
    assert (len(found), digest([list(p) for p in found])) == (count, sha)
    assert {after.get(*p) for p in found} == {block} and {after.get(p[0], p[1] - 1, p[2]) for p in found} == {FARMLAND}
    box = Bounds.from_size(*decode_set((OUT_DIR / farm_file(name)).read_bytes())[:2])
    assert sorted(p for p in cells_of(box) if after.get(*p) == block) == found


def test_every_plant_and_every_bed_of_farmland_is_in_a_set() -> None:
    farm = written(FARM)
    plants = {p for name in FARMS for p in positions(farm_file(name))}
    assert len(plants) == 765 and plants == {p for p, b in farm.items() if b in {v[0] for v in PLANTS.values()}}
    assert {(x, y - 1, z) for x, y, z in plants} == {p for p, b in farm.items() if b == FARMLAND}


def test_the_index_names_the_three_crop_sets_by_name_and_the_earlier_sets_are_unchanged() -> None:
    index = committed_index()
    assert list(index["farms"]) == list(FARMS) and index["format"] == 2
    for name, entry in index["farms"].items():
        sha = hashlib.sha256((OUT_DIR / farm_file(name)).read_bytes()).hexdigest()
        assert entry == {"set": {"file": farm_file(name), "count": PLANTS[name][1], "sha256": sha}}
    lines = (OUT_DIR / MANIFEST).read_text(encoding="utf-8").splitlines()
    earlier = [line for line in lines if "farm_" not in line and "pit_index" not in line]
    assert len(lines) == 23 and len(earlier) == 19 and hashlib.sha256("\n".join(earlier).encode()).hexdigest() == EARLIER_SETS_SHA
    assert index["counts"] == {"layers": 14, "decks": 13, "cells": 1869, "ladders": 111, "stairs": 56, "bridges": 52, "transit": 139}


def test_the_crop_sets_are_in_the_rim_zone_clear_of_every_mine_and_the_check_finds_nothing() -> None:
    index = committed_index()
    assert pit_index.farm_problems(OUT_DIR, index) == []
    boxes = list(index["zones"]["rim"]["also"].values())
    for name in FARMS:
        for x, y, z in positions(farm_file(name)):
            assert any(b["min"][0] <= x <= b["max"][0] and b["min"][1] <= y <= b["max"][1] and b["min"][2] <= z <= b["max"][2] for b in boxes), (name, x, y, z)


def test_the_rim_zone_holds_the_builders_two_boxes_and_the_shelf_holds_the_gateway() -> None:
    also = committed_index()["zones"]["rim"]["also"]
    assert also["farm_shelf"] == SHELF and also["farm_gateway"] == GATEWAY
    assert all(SHELF["min"][i] <= GATEWAY["min"][i] and GATEWAY["max"][i] <= SHELF["max"][i] for i in range(3))


def test_the_farm_check_names_a_plant_outside_the_rim_zone_and_one_over_a_mine(tmp_path: Path) -> None:
    index = committed_index()
    del index["zones"]["rim"]["also"]["farm_shelf"]
    assert any("plants lie outside the rim zone" in p for p in pit_index.farm_problems(OUT_DIR, index))
    copy = tmp_path / "pit"
    shutil.copytree(OUT_DIR, copy)
    bed = decode_set((OUT_DIR / "mine_sets" / "layer_01.bin").read_bytes())[2][:1]
    (copy / farm_file("farm_wheat")).write_bytes(pit_index.encode_set(tuple(int(c) for c in bed[0]), (1, 1, 1), bed))
    assert any("layer mine or the contested mine" in p for p in pit_index.farm_problems(copy, committed_index()))
    carrot = decode_set((OUT_DIR / farm_file("farm_carrots")).read_bytes())[2][:1]
    (copy / farm_file("farm_wheat")).write_bytes(pit_index.encode_set(tuple(int(c) for c in carrot[0]), (1, 1, 1), carrot))
    assert any("a plant or its farmland is a plant of farm_carrots" in p for p in pit_index.farm_problems(copy, committed_index()))


def test_the_farm_rim_point_is_the_gate_in_both_indexes_and_inside_the_rim_zone() -> None:
    index = committed_index()
    found = WorldIndex.load().resolve("farm_rim")
    assert (found.world, tuple(found.pos), found.tags) == ("pit", FARM_RIM, []) and index["points"]["farm_rim"] == list(FARM_RIM)
    assert ("points", "farm_rim", "rim") in pit_index.PLACES and pit_index.place_problems(index) == []
    index["points"]["farm_rim"] = [0, 228, 160]
    assert pit_index.place_problems(index) == ["points.farm_rim [0, 228, 160]..[0, 228, 160] lies outside zone rim"]


def test_the_verifier_refuses_an_index_without_the_three_crops_in_order(tmp_path: Path) -> None:
    copy, index = tmp_path / "pit", committed_index()
    shutil.copytree(OUT_DIR, copy)
    index["farms"] = dict(reversed(index["farms"].items()))
    body = (json.dumps(index, separators=(",", ":")) + "\n").encode("utf-8")
    (copy / "pit_index.json").write_bytes(body)
    lines = (copy / MANIFEST).read_text(encoding="utf-8").splitlines(keepends=True)
    (copy / MANIFEST).write_text("".join(f"{hashlib.sha256(body).hexdigest()}  pit_index.json\n" if "pit_index" in ln else ln for ln in lines), encoding="utf-8", newline="\n")
    assert any("farms are" in problem for problem in pit_index.verify(copy))


@pytest.mark.parametrize("name", [farm_file(n) for n in FARMS])
def test_the_verifier_fails_a_tampered_crop_set_by_name(tmp_path: Path, name: str) -> None:
    problems = pit_index.verify(tampered(tmp_path, name))
    assert len(problems) == 1 and problems[0].startswith(f"{name}: sha256")


@needs_script
@pytest.mark.parametrize("name", [farm_file(n) for n in FARMS])
def test_a_tampered_crop_set_stops_the_boot_before_the_start_command(tmp_path: Path, name: str) -> None:
    done, data = deliver(tmp_path, tampered(tmp_path, name), "printf", "started")
    assert done.returncode != 0 and "started" not in done.stdout and f"{name}: FAILED" in done.stderr
    assert not data.exists()


@needs_script
def test_a_missing_crop_set_stops_the_boot(tmp_path: Path) -> None:
    short = tmp_path / "short"
    shutil.copytree(OUT_DIR, short)
    (short / farm_file("farm_carrots")).unlink()
    done, data = deliver(tmp_path, short, "printf", "started")
    assert done.returncode != 0 and "started" not in done.stdout and "farm_carrots.bin" in done.stderr
    assert not data.exists()


@needs_script
@pytest.mark.parametrize("name", [farm_file(n) for n in FARMS])
def test_a_manifest_that_omits_a_crop_set_stops_the_boot(tmp_path: Path, name: str) -> None:
    omitted = tmp_path / "omitted"
    shutil.copytree(OUT_DIR, omitted)
    lines = (omitted / MANIFEST).read_text(encoding="utf-8").splitlines(keepends=True)
    (omitted / MANIFEST).write_text("".join(line for line in lines if name not in line), encoding="utf-8", newline="\n")
    done, data = deliver(tmp_path, omitted, "printf", "started")
    assert done.returncode != 0 and f"{name} is not named" in done.stderr
    assert not data.exists()


@needs_script
def test_the_delivery_names_all_three_crop_sets() -> None:
    assert "mine_sets/farm_{wheat,carrots,potatoes}.bin" in SCRIPT.read_text(encoding="utf-8")


def test_the_stair_top_reaches_the_gate_the_middle_lane_and_the_barn_with_no_jump_and_the_gate_is_as_near_as_a_walk_can_be(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    walks = {c.id: c for c in checks_mod.load_checks() if c.id.startswith("pit_walk_rim_to_farm_")}
    assert sorted(walks) == ["pit_walk_rim_to_farm_barn", "pit_walk_rim_to_farm_middle", "pit_walk_rim_to_farm_rim"]
    assert all(c.args["jump"] is False and c.args["from"] == ",".join(map(str, STAIR_TOP)) for c in walks.values())
    assert [walks[n].args["to"] for n in sorted(walks)] == [",".join(map(str, BARN)), ",".join(map(str, MIDDLE)), "farm_rim"]
    stand = after.stand_mask()
    assert all(stand[after.bounds.local(p)] for p in (STAIR_TOP, FARM_RIM, MIDDLE, BARN))
    found = {n: walk(after, c) for n, c in walks.items()}
    assert all(f.ok for f in found.values()), {n: f.detail for n, f in found.items()}
    # The walker counts block steps along the axes, so 24 is the least any route between these two blocks can be.
    assert found["pit_walk_rim_to_farm_rim"].length == abs(FARM_RIM[0] - STAIR_TOP[0]) + abs(FARM_RIM[2] - STAIR_TOP[2]) == 24.0
    assert math.dist(STAIR_TOP, FARM_RIM) < 20


def test_the_farm_walks_fail_without_the_two_specs_and_no_pit_walk_is_longer_with_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    assert len(walks) == 44 and "pit_gate_outside_to_portal_farm" not in walks
    new = {"pit_walk_rim_to_farm_rim", "pit_walk_rim_to_farm_middle", "pit_walk_rim_to_farm_barn"}
    assert {n for n in walks if "farm" in n} == new | {"pit_gate_outside_to_portal_farm_out"}
    # Each end of a walk snaps to a standable cell within two blocks, so without the farm the gate walk ends two
    # blocks short of the point, 22 away, and with it ends on the point itself, 24 away.
    assert [walk(before, walks[n]).ok for n in ("pit_walk_rim_to_farm_middle", "pit_walk_rim_to_farm_barn")] == [False, False]
    assert (walk(before, walks["pit_walk_rim_to_farm_rim"]).length, walk(after, walks["pit_walk_rim_to_farm_rim"]).length) == (22.0, 24.0)
    for check in walks.values():
        was, now = walk(before, check), walk(after, check)
        assert now.ok and (check.id in new or now.length <= was.length), (check.id, now.detail)


def test_the_old_farm_exit_still_lands_on_the_cell_in_front_of_the_closed_arch() -> None:
    index = committed_index()
    assert index["points"]["portal_farm_out"] == [23, 65, 169]
    assert {"portal_farm", "farm_exit"} <= set(index["doorways"])


def test_a_packed_mud_the_recipe_places_is_no_stray_placeholder_and_one_it_does_not_place_still_is() -> None:
    placed, stray = (3, 208, 112), (3, 208, 113)
    pit = build()
    pit.region.set(*placed, PLACEHOLDER)
    assert "03_placeholders_elsewhere" in pit_matches_handoff(pit.region, pit.ref, pit.docs).detail
    declared = replace(pit.ref, additions=((Bounds(placed, placed), PLACEHOLDER),))
    assert "03_placeholders_elsewhere" not in pit_matches_handoff(pit.region, declared, pit.docs).detail
    pit.region.set(*stray, PLACEHOLDER)
    detail = pit_matches_handoff(pit.region, declared, pit.docs).detail
    assert f"packed_mud at {stray}, outside every box" in detail and f"packed_mud at {placed}" not in detail
