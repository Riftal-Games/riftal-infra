"""The plots level: the arch builder, the index entries it names, the layout rules and the pit doorways that meet it (spec 032)."""

from __future__ import annotations

import copy
import json
import shutil
from pathlib import Path
from typing import Any

import pytest

from designer import checks as checks_mod
from designer.blocks import AIR
from designer.bridge import Bridge
from designer.builders import BUILDERS
from designer.builders.arch import ArchSpec, build_arch
from designer.builders.base import Palette
from designer.config import PROJECT_ROOT
from designer.level import LevelError, Saved, build_level, load_recipe
from designer.plots_layout import plots_layout
from designer.region import Bounds
from designer.world_index import Location, NamedRegion, WorldIndex
from tests import fake_bridge
from tests.fake_bridge import FakeBridge, FakeWorld

WORLD = "plots"
STRIP = (48, 79)
FLOOR = "minecraft:cobblestone"


def _read(name: str) -> Any:
    return json.loads((PROJECT_ROOT / name).read_text(encoding="utf-8"))


@pytest.fixture
def spec() -> ArchSpec:
    return ArchSpec.from_dict(_read("specs/plots_gate.json"))


@pytest.fixture
def index() -> WorldIndex:
    return WorldIndex.load()


def _bad(change: dict[str, Any]) -> dict[str, Any]:
    data = copy.deepcopy(_read("specs/plots_gate.json"))
    for key, value in change.items():
        data[key] = value if not isinstance(value, dict) else {**data[key], **value}
    return data


def test_the_arch_is_two_piers_and_a_lintel_round_an_opening_a_player_walks_through(spec: ArchSpec) -> None:
    region = build_arch(spec, Palette.load("mine_stone")).to_region()
    box, y = spec.exit_box(), spec.floor_y
    assert {region.get(x, yy, z) for x in range(box.min[0], box.max[0] + 1) for yy in range(box.min[1], box.max[1] + 1) for z in range(box.min[2], box.max[2] + 1)} == {AIR}
    assert region.get(box.min[0] - 1, y + 1, box.min[2]) == region.get(box.max[0] + 1, y + spec.opening_height, box.max[2]) == "minecraft:stone_bricks"
    assert region.get(box.min[0], box.max[1] + 1, box.min[2]) == "minecraft:polished_andesite"
    assert region.get(box.min[0], box.max[1] + spec.lintel + 1, box.min[2]) == AIR
    assert region.get(spec.stand[0], y, spec.stand[1]) == FLOOR and region.get(spec.stand[0], y + 1, spec.stand[1]) == AIR
    assert region.get(spec.floor_x[0], y - spec.fill_depth + 1, spec.floor_z[1]) == FLOOR


def test_the_region_holds_the_column_with_a_margin_of_at_least_three_on_every_side(spec: ArchSpec) -> None:
    edits = build_arch(spec, Palette.load("mine_stone"))
    [region], [location] = (NamedRegion.from_json(r) for r in edits.extras["regions"]), edits.extras["locations"]
    assert region.tags == ["plot_gate"] and location["name"] == "prison_gate"
    assert region.bounds.expand(-3).contains(spec.column().min) and region.bounds.expand(-3).contains(spec.column().max)
    assert region.bounds.contains(location["pos"]) and not spec.exit_box().contains(location["pos"])


@pytest.mark.parametrize(("change", "match"), [
    pytest.param({"margin": 2}, "margin must be at least 3", id="thin-margin"),
    pytest.param({"clearance": 8}, "short of air", id="no-air-over-the-arch"),
    pytest.param({"arch": {"opening_x": [63, 64]}}, "at least 3 blocks wide", id="narrow-opening"),
    pytest.param({"arch": {"opening_x": [55, 60]}}, "piers lie outside the floor", id="pier-off-the-floor"),
    pytest.param({"arch": {"z": [0, 9]}}, "arch lies outside the floor", id="arch-off-the-floor"),
    pytest.param({"stand": [64, 1]}, "in front of the arch", id="stand-behind-the-front"),
    pytest.param({"stand": [57, -6]}, "in line with the opening", id="stand-off-line"),
    pytest.param({"floor_y": 64.5}, "floor_y must be an integer", id="fractional-floor"),
])
def test_an_arch_spec_that_is_not_one_is_refused(change: dict[str, Any], match: str) -> None:
    with pytest.raises(ValueError, match=match):
        ArchSpec.from_dict(_bad(change))


def test_the_arch_is_a_registered_builder_and_a_spec_missing_a_field_is_refused() -> None:
    assert "arch" in BUILDERS
    with pytest.raises(ValueError, match=r"missing \['stand'\]"):
        ArchSpec.from_dict({k: v for k, v in _read("specs/plots_gate.json").items() if k != "stand"})


def test_the_committed_recipe_builds_the_spec_column_and_names_exactly_the_committed_entries(spec: ArchSpec, index: WorldIndex) -> None:
    recipe = load_recipe("plots")
    assert (recipe.generator, recipe.seed) == (index.world(WORLD).generator, index.world(WORLD).seed) == ("normal", 20260907)
    assert [(s.build, s.spec) for s in recipe.steps] == [("arch", "specs/plots_gate.json")] and recipe.bounds == spec.column()
    assert Location.from_json(spec.standing().to_json()) == index.resolve("prison_gate")
    assert spec.region() == index.resolve("plots_gate")


def test_prison_gate_stands_on_floor_in_front_of_the_opening_facing_away_from_it(spec: ArchSpec, index: WorldIndex) -> None:
    gate = index.resolve("prison_gate")
    assert isinstance(gate, Location) and gate.world == WORLD and gate.yaw == 180
    assert gate.pos[2] < spec.arch_z[0] and spec.opening_x[0] <= gate.pos[0] <= spec.opening_x[1]
    assert gate.pos[1] == spec.floor_y + 1 and not spec.exit_box().contains(gate.pos)


def test_the_gate_stands_in_a_border_strip_beside_the_centre_cell_clear_of_every_reserved_square(index: WorldIndex) -> None:
    box = index.resolve("plots_gate").bounds
    assert STRIP[0] <= box.min[0] and box.max[0] <= STRIP[1]
    assert box.max[2] < 16 * 3 and box.min[2] > -16 * 2
    assert plots_layout(index, WORLD, "prison_gate", 5, 2).ok


def test_the_committed_pit_index_names_the_arch_opening_as_plots_exit_and_a_forecourt_doorway_as_portal_plots(spec: ArchSpec) -> None:
    doorways = json.loads((PROJECT_ROOT / "pit" / "pit_index.json").read_text(encoding="utf-8"))
    assert doorways["doorways"]["plots_exit"] == {"world": WORLD, **spec.exit_box().to_json()}
    door, forecourt, out = doorways["doorways"]["portal_plots"], doorways["gate"]["forecourt"], doorways["points"]
    box = Bounds(door["min"], door["max"])
    assert door["world"] == "pit" and Bounds(forecourt["min"], forecourt["max"]).intersect(box) == box
    assert Bounds(doorways["build_box"]["min"], doorways["build_box"]["max"]).intersect(box) == box
    for other in ("portal_quarry", "portal_farm"):
        assert Bounds(doorways["doorways"][other]["min"], doorways["doorways"][other]["max"]).intersect(box) is None
    assert out["portal_quarry_out"][2] < box.min[2] and doorways["warps"]["gate_outside"]["pos"][2] < box.min[2]


def test_the_forecourt_floor_fills_only_air_under_the_forecourt_and_carries_the_gate_outside_warp() -> None:
    floor, pit = _read("specs/pit_forecourt.json"), json.loads((PROJECT_ROOT / "pit" / "pit_index.json").read_text(encoding="utf-8"))
    assert floor["replace"] == AIR and floor["world"] == "pit"
    box, spot = Bounds.from_json(floor["bounds"]), pit["warps"]["gate_outside"]["pos"]
    assert box.contains((spot[0], spot[1] - 1, spot[2])) and box.min[1] == box.max[1] == spot[1] - 1
    forecourt = pit["gate"]["forecourt"]
    assert box.min[0] <= forecourt["min"][0] and box.max[0] >= forecourt["max"][0] and box.min[2] <= forecourt["min"][2] and box.max[2] == forecourt["max"][2]
    assert [s.spec for s in load_recipe("pit").steps if s.build == "fill_box"][1] == "specs/pit_forecourt.json"
    assert "specs/pit_forecourt.json" in next(c.args["additions"] for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")


def _refused(index: WorldIndex, *, max_side: int = 5, border: int = 2) -> str:
    result = plots_layout(index, WORLD, "prison_gate", max_side, border)
    assert not result.ok
    return result.detail


def _move(index: WorldIndex, name: str, **box: Any) -> None:
    old = index.resolve(name)
    assert isinstance(old, NamedRegion)
    index.add_region(NamedRegion(name, old.world, box.get("min", old.min), box.get("max", old.max), old.tags, old.meta), replace=True)


def test_a_gate_meeting_a_reserved_square_is_refused_naming_the_gate_and_the_cell(index: WorldIndex) -> None:
    _move(index, "plots_gate", min=(30, 58, -15), max=(75, 81, 9))
    assert "'plots_gate' meets the reserved square of the cell at offset (0, 0), blocks x -32..47 and z -32..47" in _refused(index)


def test_a_wider_reserved_square_reaches_the_gate_in_the_same_strip(index: WorldIndex) -> None:
    assert "'plots_gate' meets the reserved square of the cell at offset (0, 0)" in _refused(index, max_side=7)


@pytest.mark.parametrize("tags", [["pvp_zone"], []])
def test_a_gate_meeting_a_pvp_zone_is_refused_naming_the_zone(index: WorldIndex, tags: list[str]) -> None:
    meta = {} if tags else {"role": "pvp_zone"}
    index.add_region(NamedRegion("ring", WORLD, (70, 0, -40), (120, 255, 40), tags, meta))
    assert "'plots_gate' meets the PvP zone 'ring'" in _refused(index)


def test_a_zone_that_stays_clear_of_the_gate_changes_nothing(index: WorldIndex) -> None:
    index.add_region(NamedRegion("ring", WORLD, (200, 0, -40), (260, 255, 40), ["pvp_zone"]))
    assert plots_layout(index, WORLD, "prison_gate", 5, 2).ok


def test_a_gate_outside_the_edge_is_refused(index: WorldIndex) -> None:
    _move(index, "plots_edge", min=(-496, 0, -496), max=(63, 255, 63))
    _move(index, "plots_grid", min=(-496, 0, -496), max=(63, 255, 63))
    assert "'plots_gate' is not inside 'plots_edge'" in _refused(index)


@pytest.mark.parametrize(("region", "box", "match"), [
    pytest.param("plots_grid", {"min": (-495, 0, -496)}, "'plots_grid' does not start and end on chunk edges", id="grid-off-chunk-edge"),
    pytest.param("plots_grid", {"max": (511, 255, 495)}, "'plots_grid' is not square", id="grid-not-square"),
    pytest.param("plots_grid", {"max": (527, 255, 527)}, "'plots_grid' has an even 64 chunks", id="grid-even-sided"),
    pytest.param("plots_edge", {"min": (-512, 0, -512), "max": (511, 255, 511)}, "'plots_edge' has an even 64 chunks", id="edge-even-sided"),
    pytest.param("plots_grid", {"min": (-512, 0, -512), "max": (527, 255, 527)}, "'plots_grid' is not inside 'plots_edge'", id="grid-outside-edge"),
    pytest.param("plots_edge", {"min": (-512, 0, -496), "max": (527, 255, 511)}, "'plots_edge' is not square", id="edge-not-square"),
    pytest.param("plots_edge", {"min": (-528, 0, -528), "max": (511, 255, 511)}, "centred on chunk (0, 0), 'plots_edge' on chunk (-1, -1)", id="centres-differ"),
])
def test_a_grid_or_edge_that_breaks_the_chunk_rules_is_refused(index: WorldIndex, region: str, box: dict[str, Any], match: str) -> None:
    _move(index, region, **box)
    assert match in _refused(index)


@pytest.mark.parametrize("tag", ["plot_grid", "world_edge", "plot_gate"])
def test_a_missing_or_repeated_region_is_refused(index: WorldIndex, tag: str) -> None:
    [only] = [r for r in index.regions if tag in r.tags and r.world == WORLD]
    index.add_region(NamedRegion("twin", WORLD, only.min, only.max, [tag]))
    assert f"2 regions tagged {tag!r}" in _refused(index)
    index.remove("twin")
    index.remove(only.name)
    assert f"0 regions tagged {tag!r}" in _refused(index)


def test_a_location_outside_the_gate_or_absent_is_refused(index: WorldIndex) -> None:
    index.add_location(Location("far", WORLD, (200, 65, 200)), replace=True)
    assert plots_layout(index, WORLD, "far", 5, 2).detail == "'far' is not a location inside 'plots_gate'"
    assert "'nowhere' is not in the index" in plots_layout(index, WORLD, "nowhere", 5, 2).detail


@pytest.fixture
def level_root(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, fake: FakeBridge) -> Path:
    for name in ("levels/plots.json", "specs/plots_gate.json"):
        (tmp_path / name).parent.mkdir(exist_ok=True)
        shutil.copy(PROJECT_ROOT / name, tmp_path / name)
    (tmp_path / "mines.yml").write_text("worlds:\n  mine_x: worlds/mine_x.json\n", encoding="utf-8")
    monkeypatch.setattr(fake_bridge, "ALLOWED_BLOCKS", fake_bridge.ALLOWED_BLOCKS | {FLOOR, "minecraft:stone_bricks", "minecraft:polished_andesite"})
    fake.worlds[WORLD] = FakeWorld(((-64, -64), (255, 255)))
    return tmp_path


def _build(bridge: Bridge, root: Path, checks_path: Path | None = None) -> Path:
    return build_level(bridge, WORLD, lambda: Saved("sha256:image", "bridge", "toolkit", 4096), root=root, checks_path=checks_path, mines_config=root / "mines.yml")


def test_the_committed_plots_level_builds_with_prison_gate_and_its_lock_covers_the_arch(fake: FakeBridge, bridge: Bridge, level_root: Path) -> None:
    lock = json.loads(_build(bridge, level_root).read_text(encoding="utf-8"))
    assert (lock["zone"], lock["generator"], lock["seed"]) == (WORLD, "normal", 20260907)
    assert set(lock["inputs"]) == {"levels/plots.json", "specs/plots_gate.json", "palette:mine_stone"}
    assert "scan_items" in [r["op"] for r in fake.requests]
    assert len(lock["content_sha256"]) == 64


def test_a_build_whose_gate_would_meet_a_reserved_square_is_refused_before_any_lock(fake: FakeBridge, bridge: Bridge, level_root: Path) -> None:
    text = (PROJECT_ROOT / "checks.yaml").read_text(encoding="utf-8").replace("max_plot_side_chunks: 5", "max_plot_side_chunks: 7")
    (level_root / "wide.yaml").write_text(text, encoding="utf-8")
    with pytest.raises(LevelError, match=r"'plots_gate' meets the reserved square of the cell at offset \(0, 0\)"):
        _build(bridge, level_root, level_root / "wide.yaml")
    assert not (level_root / "levels" / "plots.lock.json").exists()
