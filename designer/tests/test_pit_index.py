"""The pit index, its 18 position sets and their delivery before the server starts (riftal-infra#1507)."""

from __future__ import annotations

import gzip
import hashlib
import json
import shutil
import subprocess
from pathlib import Path
from typing import Any

import numpy as np
import pytest

from designer import mcstructure, pit_index
from designer.pit_census import SOURCE_DIR, read_json
from designer.pit_index import CONTESTED, CONTESTED_PLACEHOLDER, MANIFEST, OUT_DIR, PLACEHOLDER, PitIndexError, decode_set, encode_set, set_name
from designer.pit_index import FARMS, farm_file
from designer.structure import StructureSpec
from tests import test_structure
from tests.test_structure import structure_bytes

FIXTURE = Path(__file__).parent / "fixtures" / "set_4x2x3.bin"
SCRIPT = Path(__file__).resolve().parents[2] / "images" / "plugins" / "deliver-pit-index.sh"
BED_BLOCKS = [19140, 17916, 16668, 15492, 14388, 13356, 12324, 11292, 10404, 9348, 8508, 7740, 6900, 11718]
CONTESTED_BLOCKS = 5824
INDEX_PLUGINS = ("RiftalMines", "RiftalRanks", "RiftalCells", "RiftalGangs", "RiftalRiots", "RiftalEffects", "RiftalRares", "RiftalWelcome", "RiftalFeedback")
SETS = (*(set_name(layer) for layer in range(1, 15)), CONTESTED, *map(farm_file, FARMS))
# Bits 0, 3, 10, 17 and 20 of a 4 x 2 x 3 box at (10, 60, -3), i = ((y - oy) * 3 + (z - oz)) * 4 + (x - ox), worked by hand.
FIXTURE_POINTS = [(10, 60, -3), (13, 60, -3), (12, 60, -1), (11, 61, -2), (10, 61, -1)]


def test_the_fixture_set_is_the_bytes_the_format_defines() -> None:
    raw = FIXTURE.read_bytes()
    assert raw == b"RPS1" + b"".join(v.to_bytes(4, "little", signed=True) for v in (10, 60, -3, 4, 2, 3, 5)) + bytes([0x09, 0x04, 0x12])
    assert encode_set((10, 60, -3), (4, 2, 3), np.array(FIXTURE_POINTS)) == raw
    origin, size, points = decode_set(raw)
    assert (origin, size) == ((10, 60, -3), (4, 2, 3))
    assert sorted(map(tuple, points.tolist())) == sorted(FIXTURE_POINTS)


@pytest.mark.parametrize(
    ("damage", "message"),
    [
        (lambda b: b"RPS2" + b[4:], "magic"),
        (lambda b: b[:-1], "length"),
        (lambda b: b + b"\x00", "length"),
        (lambda b: b[:-1] + b"\x13", "popcount"),
        (lambda b: b[:-1] + b"\xf2", "popcount"),
    ],
)
def test_a_set_the_header_does_not_describe_is_refused(damage: Any, message: str) -> None:
    with pytest.raises(PitIndexError, match=message):
        decode_set(damage(FIXTURE.read_bytes()))


def test_a_position_outside_the_box_is_refused() -> None:
    with pytest.raises(PitIndexError, match="outside the box"):
        encode_set((0, 0, 0), (2, 2, 2), np.array([(2, 0, 0)]))


@pytest.fixture
def mud(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(mcstructure, "BULK_MIN", 4)
    monkeypatch.setattr(mcstructure, "CHUNK_CELLS", 5)
    monkeypatch.setattr(test_structure, "PALETTE", ["minecraft:air", "minecraft:stone", "minecraft:packed_mud"])


def test_the_scan_returns_each_placeholder_in_world_coordinates(mud: None, tmp_path: Path) -> None:
    placed = {(0, 0, 0): 2, (2, 1, 3): 2, (1, 0, 1): 1, (1, 1, 1): 0}
    path = tmp_path / "s.mcstructure.gz"
    path.write_bytes(gzip.compress(structure_bytes((3, 2, 4), placed, {}), mtime=0))
    spec = StructureSpec("pit", "s", "s", (0, 66, 0), (-1, -1, -2), {})
    found = pit_index.placeholder_positions(path, spec, (PLACEHOLDER,))
    assert sorted(map(tuple, found[PLACEHOLDER].tolist())) == [(-1, 65, -2), (1, 66, 1)]


TOWER = [-0.5, -0.5]
ORIGIN = (0, 66, 0)
MINI = {
    "decks": [{"deck": 1, "centre": TOWER, "bed_r": [1, 3], "bed_y": [0, 1], "bed_blocks": 1}],
    "pit_floor": {"layer14_ring": {"r": [26, 39], "y": [-5, -4], "blocks": 1}},
    "contested_mine": {"centre": TOWER, "radius": 2, "box_min": [-2, -9, -2], "box_max": [1, -8, 1], "blocks": 1},
}
BED, RING, CYLINDER = (1, 66, 0), (30, 61, 0), (0, 57, 0)


def mini(mud: list[tuple[int, int, int]], **override: Any) -> dict[str, bytes]:
    found = {PLACEHOLDER: np.array(mud), CONTESTED_PLACEHOLDER: np.array([CYLINDER])}
    return pit_index.split_mines(found, {**MINI, **override}, ORIGIN)


def test_each_placeholder_goes_to_the_set_whose_shape_holds_it() -> None:
    files = mini([BED, RING])
    assert sorted(files) == [CONTESTED, set_name(1), set_name(14)]
    for name, want in ((set_name(1), BED), (set_name(14), RING), (CONTESTED, CYLINDER)):
        assert decode_set(files[name])[2].tolist() == [list(want)]


def test_a_mine_whose_count_is_not_routes_jsons_is_refused() -> None:
    deck = {**MINI["decks"][0], "bed_blocks": 2}
    with pytest.raises(PitIndexError, match="layer 1: 1 placeholders, routes.json says 2"):
        mini([BED, RING], decks=[deck])


def test_a_placeholder_in_no_mines_shape_is_refused() -> None:
    inside_the_spine = (0, 66, 0)
    with pytest.raises(PitIndexError, match="1 placeholders lie in no mine's shape"):
        mini([BED, RING, inside_the_spine])


def test_the_ring_stops_before_pit_radius_39() -> None:
    with pytest.raises(PitIndexError, match="1 placeholders lie in no mine's shape"):
        mini([BED, RING, (39, 61, 0)])


def test_the_ring_outer_edge_is_the_pit_radius_not_the_tower_radius() -> None:
    with pytest.raises(PitIndexError, match="1 placeholders lie in no mine's shape"):
        mini([BED, RING, (-39, 61, 0)])


def test_the_15_committed_counts_equal_routes_json() -> None:
    routes = read_json(SOURCE_DIR / "routes.json")
    assert [d["bed_blocks"] for d in routes["decks"]] + [routes["pit_floor"]["layer14_ring"]["blocks"]] == BED_BLOCKS
    assert routes["contested_mine"]["blocks"] == CONTESTED_BLOCKS
    assert sum(BED_BLOCKS) == routes["mines"]["total_packed_mud"] == 175194
    index = json.loads((OUT_DIR / "pit_index.json").read_text(encoding="utf-8"))
    assert [e["mine"]["set"]["count"] for e in index["layers"]] == BED_BLOCKS
    assert index["contested"]["set"]["count"] == CONTESTED_BLOCKS
    for layer, wanted in enumerate(BED_BLOCKS, 1):
        assert len(decode_set((OUT_DIR / set_name(layer)).read_bytes())[2]) == wanted
    assert len(decode_set((OUT_DIR / CONTESTED).read_bytes())[2]) == CONTESTED_BLOCKS
    assert pit_index.verify(OUT_DIR) == []


def test_the_committed_files_are_what_the_pinned_structure_builds() -> None:
    built = pit_index.build_files()
    assert {n: (OUT_DIR / n).read_bytes() for n in built} == built


def test_the_index_holds_the_positions_integration_md_quotes() -> None:
    index = json.loads((OUT_DIR / "pit_index.json").read_text(encoding="utf-8"))
    south = next(s for s in index["stairs"] if s["stair"] == "south" and s["layer"] == 1)
    assert south["bottom"] == [11, 208, 122]
    assert next(c for c in index["cells"] if c["id"] == "L08-R2-010")["door_lower"] == [75, 73, -24]
    warps = {name: warp["pos"] for name, warp in index["warps"].items()}
    assert (warps["contested_mine_top"], warps["deck_1"], warps["hall"]) == ([0, -55, 6], [0, 208, 34], [0, -52, 23])
    assert index["counts"] == {"layers": 14, "decks": 13, "cells": 1869, "ladders": 111, "stairs": 56, "bridges": 52, "transit": 139}


def tampered(tmp_path: Path, name: str) -> Path:
    copy = tmp_path / "pit"
    shutil.copytree(OUT_DIR, copy)
    raw = bytearray((copy / name).read_bytes())
    raw[-1] ^= 0x01
    (copy / name).write_bytes(bytes(raw))
    return copy


@pytest.mark.parametrize("name", [set_name(3), CONTESTED, "pit_index.json"])
def test_the_verifier_fails_a_tampered_file_by_name(tmp_path: Path, name: str) -> None:
    problems = pit_index.verify(tampered(tmp_path, name))
    assert len(problems) == 1
    assert problems[0].startswith(f"{name}: sha256")


needs_script = pytest.mark.skipif(not SCRIPT.is_file(), reason="images/plugins is not mounted, as in the container test run")


def deliver(tmp_path: Path, pit: Path, *command: str) -> tuple[subprocess.CompletedProcess[str], Path]:
    """Runs deliver-pit-index.sh with /etc/riftal and /data moved under a scratch root."""
    root = tmp_path / "root"
    (root / "etc").mkdir(parents=True)
    shutil.copytree(pit, root / "etc" / "pit")
    script = root / "deliver.sh"
    script.write_bytes(SCRIPT.read_bytes().replace(b"/etc/riftal", f"{root.as_posix()}/etc".encode()).replace(b"/data/plugin_data", f"{root.as_posix()}/data/plugin_data".encode()))
    done = subprocess.run([shutil.which("bash") or "bash", str(script), *command], capture_output=True, text=True, check=False)
    return done, root / "data" / "plugin_data"


@needs_script
def test_a_boot_delivers_the_index_and_all_18_sets_to_every_reader_then_starts(tmp_path: Path) -> None:
    done, data = deliver(tmp_path, OUT_DIR, "printf", "%s|", "started")
    assert (done.returncode, done.stdout) == (0, "started|")
    assert sorted(p.name for p in data.iterdir()) == sorted(INDEX_PLUGINS)
    for plugin in INDEX_PLUGINS:
        assert (data / plugin / "pit_index.json").read_bytes() == (OUT_DIR / "pit_index.json").read_bytes()
        for name in SETS:
            assert (data / plugin / name).read_bytes() == (OUT_DIR / name).read_bytes()
        assert sorted(p.name for p in (data / plugin).iterdir()) == ["mine_sets", "pit_index.json"]
        assert len(list((data / plugin / "mine_sets").iterdir())) == 18
    assert not (data / "RiftalCustody").exists()


@needs_script
@pytest.mark.parametrize("name", [set_name(3), set_name(14), CONTESTED, "pit_index.json"])
def test_a_tampered_file_stops_the_boot_before_the_start_command_and_delivers_nothing(tmp_path: Path, name: str) -> None:
    done, data = deliver(tmp_path, tampered(tmp_path, name), "printf", "started")
    assert done.returncode != 0
    assert "started" not in done.stdout
    assert f"{name}: FAILED" in done.stderr
    assert not data.exists()


@needs_script
def test_a_missing_set_or_manifest_stops_the_boot(tmp_path: Path) -> None:
    short = tmp_path / "short"
    shutil.copytree(OUT_DIR, short)
    (short / set_name(9)).unlink()
    done, data = deliver(tmp_path, short, "printf", "started")
    assert done.returncode != 0 and "started" not in done.stdout
    assert "layer_09.bin" in done.stderr
    assert not data.exists()
    bare = tmp_path / "bare"
    bare.mkdir()
    done, _ = deliver(tmp_path / "second", bare, "printf", "started")
    assert done.returncode != 0 and f"{MANIFEST} is not mounted" in done.stderr


@needs_script
def test_a_manifest_that_omits_a_set_stops_the_boot(tmp_path: Path) -> None:
    omitted = tmp_path / "omitted"
    shutil.copytree(OUT_DIR, omitted)
    lines = (omitted / MANIFEST).read_text(encoding="utf-8").splitlines(keepends=True)
    (omitted / MANIFEST).write_text("".join(line for line in lines if "layer_05" not in line), encoding="utf-8", newline="\n")
    done, data = deliver(tmp_path, omitted, "printf", "started")
    assert done.returncode != 0 and "mine_sets/layer_05.bin is not named" in done.stderr
    assert not data.exists()


def test_a_malformed_manifest_line_is_a_problem_line_not_an_exception(tmp_path: Path) -> None:
    copy = tmp_path / "pit"
    shutil.copytree(OUT_DIR, copy)
    with (copy / MANIFEST).open("a", encoding="utf-8", newline="\n") as manifest:
        manifest.write("not a manifest line\n")
    assert pit_index.verify(copy) == [f"{MANIFEST}: malformed line 'not a manifest line'"]


def committed_index() -> dict[str, Any]:
    return json.loads((OUT_DIR / "pit_index.json").read_text(encoding="utf-8"))


def test_a_bridge_carries_its_ends_deck_y_widths_and_landing() -> None:
    bridges = committed_index()["bridges"]
    assert len({b["name"] for b in bridges}) == 52
    for bridge in bridges:
        assert sorted(bridge) == ["bearing", "deck", "deck_y", "landing", "name", "terrace_end", "tower_end", "walk_width", "width"]
        assert bridge["landing"]["name"] == bridge["name"].replace("bridge", "landing")


def transit_at(index: dict[str, Any], points: np.ndarray) -> np.ndarray:
    """Which of ``points`` lie in any transit region; ``r`` is the pit radius from the origin's x and z."""
    held = np.zeros(len(points), dtype=bool)
    for region in index["transit"]:
        inside = ((points >= np.array(region["min"])) & (points <= np.array(region["max"]))).all(axis=1)
        if "r" in region:
            radius = np.hypot(points[:, 0] - index["origin"][0], points[:, 2] - index["origin"][2])
            inside &= (radius >= region["r"][0]) & (radius <= region["r"][1])
        held |= inside
    return held


def strip(bridge: dict[str, Any]) -> np.ndarray:
    """Every block from the tower end up to, not including, the terrace end, within half the width across, deck y to deck y + 3."""
    a, b = np.array(bridge["tower_end"])[[0, 2]], np.array(bridge["terrace_end"])[[0, 2]]
    length = float(np.hypot(*(b - a)))
    along = (b - a) / length
    low, high = np.minimum(a, b) - 8, np.maximum(a, b) + 8
    xs, zs = np.meshgrid(np.arange(low[0], high[0] + 1), np.arange(low[1], high[1] + 1))
    flat = np.stack([xs.ravel(), zs.ravel()], axis=1)
    reach, across = (flat - a) @ along, np.abs((flat - a) @ np.array([-along[1], along[0]]))
    kept = flat[(reach >= 0) & (reach < length) & (across <= bridge["width"] / 2)]
    return np.array([(x, y, z) for x, z in kept.tolist() for y in range(bridge["deck_y"], bridge["deck_y"] + 4)])


def test_no_transit_region_holds_a_bridge_strip() -> None:
    index = committed_index()
    for bridge in index["bridges"]:
        points = strip(bridge)
        held = transit_at(index, points)
        assert len(points) > 0
        assert not held.any(), f"{bridge['name']} has {int(held.sum())} blocks in transit, first at {points[held][0].tolist()}"


def test_transit_holds_both_ends_of_every_flight_the_gate_hall_and_the_first_decks_south_landing() -> None:
    index = committed_index()
    ends = np.array([s[end] for s in index["stairs"] for end in ("top", "bottom")])
    assert transit_at(index, ends).all()
    assert transit_at(index, np.array([index["warps"]["gate_hall"]["pos"], [0, 208, 109]])).all()


GATE_STEPS = [
    (0, 65, 157), (0, 66, 154), (0, 66, 155), (0, 65, 155), (-30, 65, 156), (30, 65, 158), (17, 68, 153), (19, 68, 151),
    (-15, 68, 141), (12, 68, 145), (11, 70, 142), (17, 68, 149), (22, 68, 95), (-22, 68, 88), (-21, 68, 104),
]


@pytest.mark.parametrize("pos", GATE_STEPS)
def test_every_spot_from_the_gate_hall_to_the_forecourt_reads_gate(pos: tuple[int, int, int]) -> None:
    index = committed_index()
    boxes = [*index["gate"].values(), *(r for r in index["transit"] if r["kind"] == "gate")]
    assert any(all(b["min"][i] <= pos[i] <= b["max"][i] for i in range(3)) for b in boxes)


def test_the_open_pit_in_front_of_a_bay_and_the_middle_of_bridge_1_south_are_not_transit() -> None:
    assert not transit_at(committed_index(), np.array([[0, 208, 70], [0, 150, 80], [0, 208, 104]])).any()


def test_the_quarry_and_farm_doorways_are_disjoint_walk_in_boxes_inside_the_forecourt() -> None:
    index = committed_index()
    forecourt = index["gate"]["forecourt"]
    quarry, farm = index["doorways"]["portal_quarry"], index["doorways"]["portal_farm"]
    for door in (quarry, farm):
        assert door["world"] == "pit"
        assert all(forecourt["min"][i] <= door["min"][i] <= door["max"][i] <= forecourt["max"][i] for i in range(3))
        assert [door["max"][i] - door["min"][i] + 1 for i in range(3)] == [3, 3, 3]
    assert quarry["max"][0] < farm["min"][0]


def test_each_yard_exit_surrounds_the_yards_spawn_and_names_the_way_back_to_its_doorway() -> None:
    index = committed_index()
    locations = json.loads((Path(__file__).resolve().parents[1] / "world_index.json").read_text(encoding="utf-8"))["locations"]
    spawns = {l["world"]: l["pos"] for l in locations if l["name"].endswith("_spawn")}
    for yard in ("lumber", "quarry", "farm"):
        area = index["doorways"][f"{yard}_exit"]
        assert area["world"] == yard
        assert all(area["min"][i] <= spawns[yard][i] <= area["max"][i] for i in range(3))
        assert [area["max"][i] - area["min"][i] + 1 for i in range(3)] == [5, 3, 5]
        assert f"portal_{yard}_out" in index["points"]
    assert (index["doorways"]["quarry_exit"]["min"][1], index["doorways"]["farm_exit"]["min"][1]) == (40, 41)


def test_the_quarry_and_farm_out_points_stand_in_front_of_their_doorways_inside_the_forecourt() -> None:
    index = committed_index()
    forecourt = index["gate"]["forecourt"]
    for yard in ("quarry", "farm"):
        door, out = index["doorways"][f"portal_{yard}"], index["points"][f"portal_{yard}_out"]
        assert all(forecourt["min"][i] <= out[i] <= forecourt["max"][i] for i in range(3))
        assert out[1] == door["min"][1] and out[0] == (door["min"][0] + door["max"][0]) // 2
        assert out[2] < door["min"][2]
        assert not all(door["min"][i] <= out[i] <= door["max"][i] for i in range(3))


NAMED_PLACES = [
    ("points", "board_gate_hall"), ("points", "board_rim_south"), ("doorways", "portal_lumber"),
    ("landings", "landing_1_east"), ("landings", "landing_1_north"), ("landings", "landing_1_south"), ("landings", "landing_1_west"),
    ("points", "sell_rim"), ("points", "rankup_rim"), ("points", "forge_rim_south"), ("points", "forge_gate_hall"),
    ("racks", "rack_south"), ("racks", "rack_west"), ("racks", "rack_north"), ("racks", "rack_east"),
    ("points", "farm_rim"),
    *(("points", f"station_crafting_{n}") for n in (1, 2, 3)), *(("points", f"station_furnace_smithy_{n}") for n in range(1, 7)),
    ("points", "station_anvil_smithy"), *(("points", f"station_furnace_hall_{n}") for n in (1, 2, 3)),
    ("points", "gate_hall_west"), ("points", "gate_hall_east"),
    *(("points", f"station_furnace_l12_{n}") for n in (1, 2)),
]
ZONE_OF = {name: zone for _, name, zone in pit_index.PLACES}


def test_the_index_names_every_place_the_walkthrough_the_boards_and_the_forges_read() -> None:
    index = committed_index()
    assert {(section, name) for section, name, _ in pit_index.PLACES} == set(NAMED_PLACES)
    assert pit_index.place_problems(index) == []
    for section, name in NAMED_PLACES:
        assert pit_index._extent(index, section, name) is not None, name
    assert sorted(index["zones"]) == ["balcony_south_12", "deck_1", "gate_arch_east", "gate_arch_west", "gate_hall", "rim", "rim_south"]


RIM_RING = {"min": [-134, 227, -134], "max": [134, 231, 134], "r": [120, 134]}
FARM_SHELF = {"min": [-42, 227, 129], "max": [42, 246, 152]}
FARM_GATEWAY = {"min": [-2, 227, 132], "max": [2, 233, 136]}
TIMBER_YARD = {"min": [43, 227, 128], "max": [76, 242, 167]}


def test_the_rim_zone_holds_the_farm_shelf_its_gateway_and_the_timber_yard_from_the_rim_floor_up() -> None:
    zones = committed_index()["zones"]
    assert zones["rim"] == {**RIM_RING, "also": {"farm_gateway": FARM_GATEWAY, "farm_shelf": FARM_SHELF, "timber_yard": TIMBER_YARD}}


def test_the_other_zones_are_what_they_were() -> None:
    zones = committed_index()["zones"]
    assert zones["gate_hall"] == {"min": [-22, 67, 82], "max": [22, 80, 110]}
    assert zones["rim_south"] == {"min": [-16, 227, 0], "max": [16, 231, 134], "r": [120, 134]}
    assert zones["deck_1"] == {"min": [-120, 207, -120], "max": [120, 210, 120], "r": [0, 120]}
    assert {k: v for k, v in zones["rim"].items() if k != "also"} == RIM_RING


def test_a_site_reaching_below_the_rim_floor_is_cut_to_it() -> None:
    routes = {"rim": {"walkway_r": [120, 134], "walkway_y": 161}, "terraces": [{"layer": 1, "wall_radius": 120, "surface_y": 141}, {"layer": 12, "wall_radius": 54, "surface_y": -13}]}
    sites = {"low": {"min": [1, 100, 2], "max": [3, 170, 4]}, "high": {"min": [5, 170, 6], "max": [7, 180, 8]}}
    box = {"min": [0, 0, 0], "max": [1, 1, 1]}
    layout = {"transit": {"gate_hall": box, "gate_arch_west": box, "gate_arch_east": box}, "rim_sites": sites}
    assert pit_index.zones(routes, layout, (10, 66, 20))["rim"]["also"] == {
        "low": {"min": [11, 227, 22], "max": [13, 236, 24]},
        "high": {"min": [15, 227, 26], "max": [17, 246, 28]},
    }


def reached_before_rim(index: dict[str, Any], box: dict[str, list[int]], feet_from: int = 228) -> list[str]:
    """What PitGeometry::zoneAt tests ahead of `rim` that a foot position in ``box`` from y ``feet_from`` up to its top could meet.

    Names each of these the box reaches: outside the build box, closer to the pit axis than layer 1's wall radius, a
    cell interior, a gate box, a bridge landing, a bridge strip or a ladder column. A transit region is safe like the
    rim, so it is not named.
    """
    low, high = np.array([box["min"][0], feet_from, box["min"][2]]), np.array([box["max"][0], box["max"][1], box["max"][2]])
    found = []

    def meets(other_min: list[int], other_max: list[int]) -> bool:
        return bool((np.array(other_min) <= high).all() and (np.array(other_max) >= low).all())

    build = index["build_box"]
    if not (np.array(build["min"]) <= low).all() or not (np.array(build["max"]) >= high).all():
        found.append("outside the build box")
    near, _ = pit_index._radii(low.tolist(), high.tolist(), index["origin"])
    if near < index["layers"][0]["wall_radius"]:
        found.append(f"pit radius {near:.1f} is inside layer 1's wall")
    found += [f"cell {c['id']}" for c in index["cells"] if meets(c["interior_min"], c["interior_max"])]
    found += [f"gate {n}" for n, b in index["gate"].items() if meets(b["min"], b["max"])]
    found += [f"landing {b['landing']['name']}" for b in index["bridges"] if meets(b["landing"]["min"], b["landing"]["max"])]
    found += [f"ladder at {c['x']} {c['z']}" for c in index["ladders"] if meets([c["x"], c["y_from"], c["z"]], [c["x"], c["y_to"], c["z"]])]
    for bridge in index["bridges"]:
        points = strip(bridge)
        if ((points >= low) & (points <= high)).all(axis=1).any():
            found.append(f"bridge {bridge['name']}")
    return found


@pytest.mark.parametrize("site", ["farm_gateway", "farm_shelf", "timber_yard"])
def test_no_foot_position_in_a_site_meets_what_zone_at_tests_before_rim(site: str) -> None:
    index = committed_index()
    assert reached_before_rim(index, index["zones"]["rim"]["also"][site]) == []


def test_the_guard_names_a_box_that_reaches_a_cell_the_gate_a_landing_the_layer_1_wall_or_the_build_box_edge() -> None:
    index = committed_index()

    def column(low: list[int], high: list[int]) -> dict[str, list[int]]:
        return {"min": [low[0], 228, low[2]], "max": [high[0], 232, high[2]]}

    cell = index["cells"][0]
    inside = {"min": cell["interior_min"], "max": cell["interior_max"]}
    assert f"cell {cell['id']}" in reached_before_rim(index, inside, cell["interior_min"][1])
    gate = index["gate"]["tunnel"]
    assert "gate tunnel" in reached_before_rim(index, gate, gate["min"][1])
    landing = next(b["landing"] for b in index["bridges"] if b["landing"]["name"] == "landing_1_south")
    assert "landing landing_1_south" in reached_before_rim(index, landing, landing["min"][1])
    assert any("layer 1's wall" in f for f in reached_before_rim(index, column([0, 0, 100], [10, 0, 119])))
    assert "outside the build box" in reached_before_rim(index, column([0, 0, 170], [10, 0, 190]))


def site_problems(low: list[int], monkeypatch: pytest.MonkeyPatch, high: list[int] | None = None) -> list[str]:
    index = committed_index()
    if high is None:
        monkeypatch.setattr(pit_index, "PLACES", (("points", "site", "rim"),))
        index["points"]["site"] = low
    else:
        monkeypatch.setattr(pit_index, "PLACES", (("doorways", "site", "rim"),))
        index["doorways"]["site"] = {"min": low, "max": high}
    return pit_index.place_problems(index)


@pytest.mark.parametrize("point", [[0, 228, 140], [-42, 227, 129], [42, 246, 152], [0, 235, 135], [60, 228, 150], [43, 242, 167], [76, 227, 128], [125, 228, 0], [0, 229, -130]])
def test_a_place_on_the_shelf_in_the_yard_or_on_the_ring_is_inside_the_rim_zone(point: list[int], monkeypatch: pytest.MonkeyPatch) -> None:
    assert site_problems(point, monkeypatch) == []


@pytest.mark.parametrize(
    "point",
    [[0, 228, 153], [-43, 228, 140], [43, 228, 127], [0, 247, 140], [0, 226, 140], [77, 228, 150], [60, 243, 150], [60, 228, 168]],
)
def test_a_place_just_outside_a_site_is_outside_the_rim_zone(point: list[int], monkeypatch: pytest.MonkeyPatch) -> None:
    assert site_problems(point, monkeypatch) == [f"points.site {point}..{point} lies outside zone rim"]


def test_a_place_across_the_shelf_and_the_yard_is_outside_the_rim_zone(monkeypatch: pytest.MonkeyPatch) -> None:
    low, high = [40, 228, 135], [46, 229, 140]
    assert site_problems(low, monkeypatch, high) == [f"doorways.site {low}..{high} lies outside zone rim"]


@pytest.mark.parametrize(("section", "name"), NAMED_PLACES)
def test_a_missing_place_is_named(section: str, name: str) -> None:
    index = committed_index()
    if section == "landings":
        index["bridges"] = [b for b in index["bridges"] if b["landing"]["name"] != name]
    else:
        del index[section][name]
    assert pit_index.place_problems(index) == [f"{section}.{name}: not in the index"]


def test_a_missing_zone_is_named() -> None:
    index = committed_index()
    del index["zones"]["gate_hall"]
    assert pit_index.place_problems(index) == [
        "points.board_gate_hall: the index has no zone gate_hall", "points.forge_gate_hall: the index has no zone gate_hall",
        *(f"points.station_furnace_hall_{n}: the index has no zone gate_hall" for n in (1, 2, 3)),
    ]


@pytest.mark.parametrize(
    ("name", "local"),
    [
        ("board_gate_hall", [0, 5, 60]),
        ("forge_gate_hall", [18, 20, 95]),
        ("board_rim_south", [0, 164, -127]),
        ("forge_rim_south", [60, 162, 127]),
        ("forge_rim_south", [12, 140, 127]),
        ("gate_hall_west", [-18, 2, 60]),
        ("gate_hall_east", [18, 20, 75]),
        ("sell_rim", [-4, 161, 100]),
        ("rankup_rim", [4, 161, 140]),
    ],
)
def test_a_point_outside_its_zone_is_named(name: str, local: list[int]) -> None:
    index = committed_index()
    index["points"][name] = [local[i] + index["origin"][i] for i in range(3)]
    assert pit_index.place_problems(index) == [f"points.{name} {index['points'][name]}..{index['points'][name]} lies outside zone {ZONE_OF[name]}"]


def test_the_lumber_doorway_off_the_rim_is_outside_its_zone() -> None:
    index = committed_index()
    door = index["doorways"]["portal_lumber"]
    for end in ("min", "max"):
        door[end][2] -= 60
    problems = pit_index.place_problems(index)
    assert len(problems) == 1 and problems[0].endswith("lies outside zone rim")


def test_a_landing_of_deck_1_off_the_deck_is_outside_its_zone() -> None:
    index = committed_index()
    landing = next(b["landing"] for b in index["bridges"] if b["landing"]["name"] == "landing_1_east")
    landing["min"][1] += 20
    landing["max"][1] += 20
    assert pit_index.place_problems(index) == [f"landings.landing_1_east {landing['min']}..{landing['max']} lies outside zone deck_1"]
    landing["min"][1] -= 20
    landing["max"][1] -= 20
    landing["max"][0] += 8
    assert len(pit_index.place_problems(index)) == 1


def test_the_verifier_reports_a_place_missing_from_an_index_whose_manifest_agrees(tmp_path: Path) -> None:
    copy = tmp_path / "pit"
    shutil.copytree(OUT_DIR, copy)
    index = committed_index()
    del index["points"]["board_rim_south"]
    body = (json.dumps(index, separators=(",", ":")) + "\n").encode("utf-8")
    (copy / "pit_index.json").write_bytes(body)
    lines = (copy / MANIFEST).read_text(encoding="utf-8").splitlines(keepends=True)
    digest = hashlib.sha256(body).hexdigest()
    (copy / MANIFEST).write_text(
        "".join(f"{digest}  pit_index.json\n" if line.endswith("  pit_index.json\n") else line for line in lines), encoding="utf-8", newline="\n"
    )
    assert pit_index.verify(copy) == ["points.board_rim_south: not in the index"]


def test_forge_gate_hall_is_the_anvil_the_level_places() -> None:
    spec = read_json(Path(__file__).resolve().parents[1] / "specs" / "pit_station_anvil.json")
    points = committed_index()["points"]
    assert spec["bounds"]["min"] == spec["bounds"]["max"] == points["forge_gate_hall"] == points["station_anvil"]
    assert spec["block"].startswith("minecraft:anvil[")


@pytest.fixture
def ores(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(mcstructure, "BULK_MIN", 4)
    monkeypatch.setattr(mcstructure, "CHUNK_CELLS", 5)
    monkeypatch.setattr(test_structure, "PALETTE", ["minecraft:air", "minecraft:stone", *pit_index.ORES])


def pit_source(tmp_path: Path, placed: dict[tuple[int, int, int], int], layer1: int = -1) -> Path:
    source = tmp_path / "source"
    source.mkdir()
    (source / pit_index.STRUCTURE).write_bytes(gzip.compress(structure_bytes((3, 2, 4), placed, {}, layer1), mtime=0))
    return source


def level_root(tmp_path: Path, steps: list[dict[str, str]], specs: dict[str, dict[str, Any]]) -> Path:
    root = tmp_path / "root"
    (root / "levels").mkdir(parents=True)
    (root / "specs").mkdir()
    (root / "levels" / "pit.json").write_text(json.dumps({"steps": steps}), encoding="utf-8")
    for name, body in specs.items():
        (root / "specs" / name).write_text(json.dumps(body), encoding="utf-8")
    return root


def test_the_committed_pit_build_holds_no_rare_ore() -> None:
    assert pit_index.ore_problems() == []
    assert pit_index.count_blocks(SOURCE_DIR / pit_index.STRUCTURE, pit_index.ORES) == {"minecraft:nether_gold_ore": 0, "minecraft:deepslate_gold_ore": 0}


def test_each_ore_in_either_layer_of_the_structure_is_counted_and_fails_the_check(ores: None, tmp_path: Path) -> None:
    source = pit_source(tmp_path, {(0, 0, 0): 2, (1, 1, 1): 2, (2, 1, 3): 3, (1, 0, 0): 1}, layer1=3)
    assert pit_index.count_blocks(source / pit_index.STRUCTURE, pit_index.ORES) == {"minecraft:nether_gold_ore": 2, "minecraft:deepslate_gold_ore": 2}
    assert pit_index.ore_problems(source, level_root(tmp_path, [], {}), tmp_path) == [
        "minecraft:nether_gold_ore: 2 in the pit build, spec 035 reserves it for minted ore",
        "minecraft:deepslate_gold_ore: 2 in the pit build, spec 035 reserves it for minted ore",
    ]


def test_a_structure_without_ore_passes_the_check(ores: None, tmp_path: Path) -> None:
    source = pit_source(tmp_path, {(0, 0, 0): 1, (1, 1, 1): 1})
    assert pit_index.ore_problems(source, level_root(tmp_path, [], {}), tmp_path) == []


def test_an_ore_a_level_fill_step_writes_counts_as_in_the_pit_build(ores: None, tmp_path: Path) -> None:
    source = pit_source(tmp_path, {(0, 0, 0): 1})
    box = {"bounds": {"min": [0, 0, 0], "max": [1, 1, 2]}, "block": "minecraft:deepslate_gold_ore[x=1]"}
    root = level_root(
        tmp_path, [{"build": "fill_box", "spec": "specs/ore.json"}, {"build": "fill_box", "spec": "specs/stone.json"}],
        {"ore.json": box, "stone.json": {**box, "block": "minecraft:stone"}},
    )
    assert pit_index.ore_problems(source, root, tmp_path) == ["minecraft:deepslate_gold_ore: 12 in the pit build, spec 035 reserves it for minted ore"]


def test_an_ore_a_level_set_fill_writes_counts_as_in_the_pit_build(ores: None, tmp_path: Path) -> None:
    source = pit_source(tmp_path, {(0, 0, 0): 1})
    (tmp_path / "mine_sets").mkdir()
    (tmp_path / set_name(2)).write_bytes(FIXTURE.read_bytes())
    root = level_root(tmp_path, [{"build": "fill_sets", "spec": "specs/sets.json"}], {"sets.json": {"layers": [2], "block": "minecraft:nether_gold_ore"}})
    assert pit_index.ore_problems(source, root, tmp_path) == ["minecraft:nether_gold_ore: 5 in the pit build, spec 035 reserves it for minted ore"]
