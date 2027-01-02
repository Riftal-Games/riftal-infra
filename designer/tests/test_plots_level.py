"""The plots level: its recipe, its two index regions and the check that keeps them readable by the plots plugin (spec 017, Plots level)."""

from __future__ import annotations

import itertools
import json
from pathlib import Path

import numpy as np
import pytest

from designer.bridge import Bridge
from designer.checks import RunContext, check_world, load_checks, plan_heights, run_one
from designer import fills
from designer.config import PROJECT_ROOT
from designer.edits import Replace
from designer.level import LevelError, Saved, build_level, check_line, load_recipe
from designer.plot_cells import PlotCells
from designer.region import Bounds, Bounds2D, fetch_region
from designer.verify import plot_grid_valid
from designer.world_index import NamedRegion, WorldIndex
from tests import fake_bridge
from tests.fake_bridge import FakeBridge, FakeWorld

BEDROCK = "minecraft:bedrock"
PLACEHOLDER = Bounds((-496, -64, -496), (511, 319, 511))


def _box(x0: int, z0: int, x1: int, z1: int) -> Bounds:
    return Bounds((x0, -64, z0), (x1, 319, z1))


def test_the_committed_regions_are_the_placeholder_square_with_chunk_0_0_in_the_middle() -> None:
    index = WorldIndex.load()
    grid, edge = index.regions_tagged("plot_grid"), index.regions_tagged("world_edge")
    assert [(r.name, r.world) for r in grid] == [("plots_grid", "plots")]
    assert [(r.name, r.world) for r in edge] == [("plots_edge", "plots")]
    assert grid[0].bounds == edge[0].bounds == PLACEHOLDER
    assert grid[0].tags == ["plot_grid"] and edge[0].tags == ["world_edge"]
    found = plot_grid_valid(grid[0].bounds, edge[0].bounds)
    assert found.ok and found.detail == "63 chunks a side inside 63, centre chunk (0, 0)"


@pytest.mark.parametrize(
    ("grid", "edge", "detail"),
    [
        pytest.param(_box(-495, -496, 512, 511), PLACEHOLDER, "grid x -495..512 is not chunk-aligned", id="grid-min-off-the-chunk-line"),
        pytest.param(_box(-496, -496, 510, 511), PLACEHOLDER, "grid x -496..510 is not chunk-aligned", id="grid-max-off-the-chunk-line"),
        pytest.param(_box(-496, -496, 511, 510), PLACEHOLDER, "grid z -496..510 is not chunk-aligned", id="grid-z-off-the-chunk-line"),
        pytest.param(PLACEHOLDER, _box(-496, -496, 512, 511), "edge x -496..512 is not chunk-aligned", id="edge-off-the-chunk-line"),
        pytest.param(_box(-496, -496, 511, 255), PLACEHOLDER, "grid is 63 x 47 chunks, not square", id="grid-not-square"),
        pytest.param(_box(-496, -496, 527, 527), PLACEHOLDER, "grid is 64 chunks a side, which has no middle chunk", id="grid-even-sided"),
        pytest.param(PLACEHOLDER, _box(-496, -496, 527, 527), "edge is 64 chunks a side, which has no middle chunk", id="edge-even-sided"),
        pytest.param(_box(-496, -496, 527, 511), PLACEHOLDER, "grid is 64 x 63 chunks, not square", id="grid-one-chunk-wider"),
        pytest.param(_box(-512, -496, 511, 511), PLACEHOLDER, "grid is 64 x 63 chunks, not square", id="grid-wider-on-the-min-side"),
        pytest.param(
            _box(-528, -528, 511, 511), PLACEHOLDER, "grid -528,-528..511,511 is not inside edge -496,-496..511,511", id="grid-larger-than-the-edge",
        ),
        pytest.param(
            _box(-480, -480, 527, 527), PLACEHOLDER, "grid -480,-480..527,527 is not inside edge -496,-496..511,511", id="grid-past-the-edge",
        ),
        pytest.param(
            _box(-480, -480, 15, 15), PLACEHOLDER, "grid centre chunk (-15, -15) is not the edge's (0, 0)", id="grid-off-centre",
        ),
    ],
)
def test_a_grid_or_edge_the_plugin_could_not_read_is_refused(grid: Bounds, edge: Bounds, detail: str) -> None:
    found = plot_grid_valid(grid, edge)
    assert not found.ok and found.detail == detail


def test_a_smaller_grid_centred_in_a_larger_edge_passes() -> None:
    edge = _box(-624, -624, 639, 639)
    found = plot_grid_valid(PLACEHOLDER, edge)
    assert found.ok and found.detail == "63 chunks a side inside 79, centre chunk (0, 0)"


def test_y_is_ignored() -> None:
    assert plot_grid_valid(Bounds((-496, 0, -496), (511, 0, 511)), PLACEHOLDER).ok


def _run(index: WorldIndex) -> tuple[bool, str]:
    spec = next(s for s in load_checks() if s.kind == "plot_grid_valid")
    found = run_one(RunContext({}), index, spec)
    return found.ok, found.detail


def test_the_zone_check_reads_the_plots_level_and_passes_on_the_committed_index() -> None:
    spec = next(s for s in load_checks() if s.kind == "plot_grid_valid")
    index = WorldIndex.load()
    assert (spec.zone, check_world(index, spec)) == ("plots", "plots")
    assert _run(index) == (True, "63 chunks a side inside 63, centre chunk (0, 0)")


def test_the_zone_check_fails_on_a_second_region_with_either_tag() -> None:
    for tag, name in (("plot_grid", "plots_grid_two"), ("world_edge", "plots_edge_two")):
        index = WorldIndex.load()
        index.add_region(NamedRegion(name, "plots", PLACEHOLDER.min, PLACEHOLDER.max, [tag]))
        ok, detail = _run(index)
        assert not ok
        assert f"must hold exactly one region tagged {tag!r}" in detail and name in detail


def test_the_zone_check_fails_when_a_region_lacks_its_tag() -> None:
    index = WorldIndex.load()
    index.resolve("plots_edge").tags = ["safe_zone"]
    ok, detail = _run(index)
    assert not ok and "exactly one region tagged 'world_edge'" in detail


def test_the_zone_check_fails_when_the_two_regions_are_in_different_levels() -> None:
    index = WorldIndex.load()
    index.resolve("plots_edge").world = "contested"
    ok, detail = _run(index)
    assert not ok and detail == "grid 'plots_grid' is in 'plots' but edge 'plots_edge' is in 'contested'"


def test_the_zone_check_fails_on_a_misaligned_grid_in_the_index() -> None:
    index = WorldIndex.load()
    index.regions[index.regions.index(index.resolve("plots_grid"))] = NamedRegion(
        "plots_grid", "plots", (-495, -64, -496), (512, 319, 511), ["plot_grid"]
    )
    assert _run(index) == (False, "grid x -495..512 is not chunk-aligned")


def test_the_recipe_is_the_index_s_plots_entry_over_the_grid_with_a_bedrock_floor_and_the_gate() -> None:
    recipe, index = load_recipe("plots"), WorldIndex.load()
    entry = index.world("plots")
    assert (recipe.generator, recipe.seed) == (entry.generator, entry.seed) == ("normal", 53603787391)
    assert [(s.build, s.spec, s.palette) for s in recipe.steps] == [
        ("fill_box", "specs/plots_bedrock.json", None), ("fill_box", "specs/plots_raise.json", None), ("arch", "specs/plots_gate.json", "mine_stone")
    ]
    grid = index.resolve("plots_grid").bounds
    assert (recipe.bounds.min[0], recipe.bounds.min[2], recipe.bounds.max[0], recipe.bounds.max[2]) == (
        grid.min[0], grid.min[2], grid.max[0], grid.max[2]
    )
    spec = json.loads((PROJECT_ROOT / "specs/plots_bedrock.json").read_text(encoding="utf-8"))
    assert (spec["world"], spec["block"], Bounds.from_json(spec["bounds"])) == ("plots", BEDROCK, recipe.bounds)


def test_the_committed_lock_names_the_recipe_and_its_inputs() -> None:
    lock = json.loads((PROJECT_ROOT / "levels/plots.lock.json").read_text(encoding="utf-8"))
    recipe = load_recipe("plots")
    assert (lock["zone"], lock["generator"], lock["seed"], lock["bounds"]) == ("plots", "normal", 53603787391, recipe.bounds.to_json())
    assert set(lock["inputs"]) == {"levels/plots.json", "specs/plots_bedrock.json", "specs/plots_raise.json", "specs/plots_gate.json", "palette:mine_stone"}
    assert len(lock["content_sha256"]) == 64


SMALL = {"min": [-80, -64, -80], "max": [95, -64, 95]}


def _small_root(root: Path) -> Path:
    """The committed recipe and specs with the square cut to eleven chunks a side, since 63 would build slowly on the fake."""
    for folder in ("levels", "specs"):
        (root / folder).mkdir()
    for name in ("levels/plots.json", "specs/plots_bedrock.json", "specs/plots_raise.json", "specs/plots_gate.json"):
        data = json.loads((PROJECT_ROOT / name).read_text(encoding="utf-8"))
        if "bounds" in data:
            data["bounds"] = SMALL
        (root / name).write_text(json.dumps(data), encoding="utf-8")
    (root / "mines.yml").write_text("worlds: {}", encoding="utf-8")
    return root


@pytest.fixture(autouse=True)
def _gate_blocks(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(fake_bridge, "ALLOWED_BLOCKS", fake_bridge.ALLOWED_BLOCKS | {"minecraft:cobblestone", "minecraft:stone_bricks", "minecraft:polished_andesite", *fake_bridge.REFUSED_CLASSES})


def _build(bridge: Bridge, root: Path, index: WorldIndex) -> Path:
    return build_level(
        bridge, "plots", lambda: Saved("sha256:image", "bridge-commit", "toolkit-commit", 4096), root=root,
        index=index, checks_path=PROJECT_ROOT / "checks.yaml", mines_config=root / "mines.yml",
    )


def _small_index(grid_min: tuple[int, int, int] = (-80, -64, -80)) -> WorldIndex:
    index = WorldIndex.load()
    index.resolve("plots_edge").min, index.resolve("plots_edge").max = (-80, -64, -80), (95, 319, 95)
    index.resolve("plots_grid").min, index.resolve("plots_grid").max = grid_min, (95, 319, 95)
    return index


def test_a_build_of_the_recipe_floors_the_whole_square_and_locks_it(fake: FakeBridge, bridge: Bridge, tmp_path: Path) -> None:
    root = _small_root(tmp_path)
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    data = json.loads(_build(bridge, root, _small_index()).read_text(encoding="utf-8"))
    bounds = load_recipe("plots", root).bounds
    assert data["zone"] == "plots" and data["bounds"] == bounds.to_json()
    floor = fetch_region(bridge, "plots", bounds)
    assert {floor.palette[i] for i in np.unique(floor.blocks)} == {BEDROCK}
    assert floor.blocks.shape == (1, 176, 176)
    ops = [r["op"] for r in fake.requests]
    assert "scan_items" in ops and ops.count("scan_refused") == 1
    assert ops.index("scan_items") < ops.index("scan_refused")


REFUSED_FIXTURE = {
    "minecraft:lectern": ((0, -63, 0), "Lectern"),
    "minecraft:daylight_detector": ((20, -63, 4), "DaylightSensor"),
    "minecraft:tube_coral": ((-33, -63, 7), "BaseCoral"),
    "minecraft:stone_button": ((5, -62, -40), "Button"),
    "minecraft:fire": ((70, -63, 70), "Fire"),
    "minecraft:potent_sulfur": ((-70, -63, -70), "WetPotentSulfur"),
    "minecraft:furnace": ((8, -63, 9), "Furnace"),
}


def _with_refused(root: Path, names: list[str]) -> None:
    recipe = json.loads((root / "levels/plots.json").read_text(encoding="utf-8"))
    for n, name in enumerate(names):
        (x, y, z), _ = REFUSED_FIXTURE[name]
        spec = {"world": "plots", "bounds": {"min": [x, y, z], "max": [x, y, z]}, "block": name}
        (root / "specs" / f"refused_{n}.json").write_text(json.dumps(spec), encoding="utf-8")
        recipe["steps"].append({"build": "fill_box", "spec": f"specs/refused_{n}.json"})
    (root / "levels/plots.json").write_text(json.dumps(recipe), encoding="utf-8")


def test_a_recipe_holding_each_refused_class_fails_naming_every_position_and_writes_no_lock(
    fake: FakeBridge, bridge: Bridge, tmp_path: Path
) -> None:
    root = _small_root(tmp_path)
    _with_refused(root, list(REFUSED_FIXTURE))
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    stopped: list[str] = []

    def after_stop() -> Saved:
        stopped.append("after_stop")
        return Saved("sha256:image", "bridge-commit", "toolkit-commit", 4096)

    with pytest.raises(LevelError, match=r"holds 7 refused state\(s\)") as caught:
        build_level(
            bridge, "plots", after_stop, root=root, index=_small_index(), checks_path=PROJECT_ROOT / "checks.yaml", mines_config=root / "mines.yml",
        )
    for name, ((x, y, z), cls) in REFUSED_FIXTURE.items():
        assert f"({x}, {y}, {z}) {name} refused as {cls}" in str(caught.value)
    assert stopped == []
    assert not (root / "levels" / "plots.lock.json").exists()


def test_one_refused_state_among_clean_chunks_is_enough(fake: FakeBridge, bridge: Bridge, tmp_path: Path) -> None:
    root = _small_root(tmp_path)
    _with_refused(root, ["minecraft:furnace"])
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    with pytest.raises(LevelError, match=r"holds 1 refused state\(s\).*\(8, -63, 9\) minecraft:furnace refused as Furnace"):
        _build(bridge, root, _small_index())
    assert not (root / "levels" / "plots.lock.json").exists()


def test_a_walk_of_another_number_of_chunks_than_scan_items_refuses(
    fake: FakeBridge, bridge: Bridge, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = _small_root(tmp_path)
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    monkeypatch.setattr(fake, "op_scan_refused", lambda args: fake._job("scan_refused", {"chunks": 0, "findings": []}, total=0))
    with pytest.raises(LevelError, match=r"scan_refused walked 0 chunk\(s\) of 'plots', scan_items \d+"):
        _build(bridge, root, _small_index())
    assert not (root / "levels" / "plots.lock.json").exists()


def test_a_build_refuses_a_grid_the_plugin_could_not_read_and_writes_no_lock(fake: FakeBridge, bridge: Bridge, tmp_path: Path) -> None:
    root = _small_root(tmp_path)
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    with pytest.raises(LevelError, match="grid x -79..95 is not chunk-aligned"):
        _build(bridge, root, _small_index((-79, -64, -80)))
    assert not (root / "levels" / "plots.lock.json").exists()


def test_a_build_prints_a_line_for_each_check_it_ran_on_stderr_and_none_for_one_it_did_not(
    fake: FakeBridge, bridge: Bridge, tmp_path: Path, capsys: pytest.CaptureFixture[str],
) -> None:
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    lock = _build(bridge, _small_root(tmp_path), _small_index())
    seen = capsys.readouterr()
    ran = [s.id for s in load_checks() if s.zone == "plots" and s.kind != "offdisk_clear"]
    assert "plot_land_valid_plots" in ran
    assert [line for line in seen.err.splitlines() if line.startswith("check ")] == [f"check {i} PASS" for i in ran]
    assert "offdisk_clear" not in seen.err and seen.out == "" and lock.is_file()


def test_a_failing_check_prints_its_message_on_one_line_and_the_build_still_fails_the_same_way(
    fake: FakeBridge, bridge: Bridge, tmp_path: Path, capsys: pytest.CaptureFixture[str],
) -> None:
    root = _small_root(tmp_path)
    level = FakeWorld(((-96, -96), (111, 111)))
    water = level.place("minecraft:water")
    for x, z in itertools.product(range(16), range(16)):
        level.edits[(x, 64, z)] = water
    fake.worlds["plots"] = level
    with pytest.raises(LevelError, match=r"'plots' failed \['plot_land_valid_plots: plot 0 \(chunk 0, 0\): 256 of 256 columns are water"):
        _build(bridge, root, _small_index())
    lines = [line for line in capsys.readouterr().err.splitlines() if line.startswith("check ")]
    failed = [line for line in lines if " FAIL: " in line]
    assert len(failed) == 1 and failed[0].startswith("check plot_land_valid_plots FAIL: plot 0 (chunk 0, 0): 256 of 256 columns are water")
    assert all(line.endswith(" PASS") for line in lines if line not in failed)
    assert not (root / "levels" / "plots.lock.json").exists()


def test_a_build_refused_before_its_checks_prints_no_check_line(
    fake: FakeBridge, bridge: Bridge, tmp_path: Path, capsys: pytest.CaptureFixture[str],
) -> None:
    root = _small_root(tmp_path)
    spec = json.loads((root / "specs/plots_raise.json").read_text(encoding="utf-8"))
    spec["fills"][0]["block"] = "minecraft:not_a_block"
    (root / "specs/plots_raise.json").write_text(json.dumps(spec), encoding="utf-8")
    fake.worlds["plots"] = FakeWorld(((-96, -96), (111, 111)))
    with pytest.raises(LevelError, match=r"step 1 \(fill_box specs/plots_raise.json\) failed"):
        _build(bridge, root, _small_index())
    assert "check " not in capsys.readouterr().err


def test_a_check_line_is_one_line_that_a_log_cannot_read_as_a_command() -> None:
    from designer.checks import CheckResult

    line = check_line(CheckResult("c", "k", False, "a\n::error::b\nc", []))
    assert line == "check c FAIL: a ::error::b c"
    assert check_line(CheckResult("c", "k", True, "::error::x", [])) == "check c PASS"


def test_the_land_check_is_a_zone_check_of_plots_that_reads_the_whole_grid_as_a_heightmap() -> None:
    spec = next(s for s in load_checks() if s.kind == "plot_land_valid")
    index = WorldIndex.load()
    assert (spec.zone, check_world(index, spec)) == ("plots", "plots")
    assert (spec.args["dry_plots"], spec.args["max_water_percent"], spec.args["max_drop"]) == (49, 25, 1)
    assert plan_heights([spec], index) == {"plots": Bounds2D((-496, -496), (511, 511))}


def test_the_land_check_needs_every_parameter_it_reads(tmp_path: Path) -> None:
    text = (PROJECT_ROOT / "checks.yaml").read_text(encoding="utf-8").replace("    dry_plots: 49\n", "")
    (tmp_path / "checks.yaml").write_text(text, encoding="utf-8")
    with pytest.raises(ValueError, match=r"plot_land_valid\) is missing \['dry_plots'\]"):
        load_checks(tmp_path / "checks.yaml")


def test_a_build_whose_first_plot_is_under_water_is_refused_naming_it_and_writes_no_lock(fake: FakeBridge, bridge: Bridge, tmp_path: Path) -> None:
    root = _small_root(tmp_path)
    level = FakeWorld(((-96, -96), (111, 111)))
    water = level.place("minecraft:water")
    for x, z in itertools.product(range(16), range(16)):
        level.edits[(x, 64, z)] = water
    fake.worlds["plots"] = level
    with pytest.raises(LevelError, match=r"plot 0 \(chunk 0, 0\): 256 of 256 columns are water, lava or ice; cut off from prison_gate"):
        _build(bridge, root, _small_index())
    assert not (root / "levels" / "plots.lock.json").exists()


def _raise_spec() -> dict:
    return json.loads((PROJECT_ROOT / "specs/plots_raise.json").read_text(encoding="utf-8"))


def test_the_raise_is_plot_52_and_a_causeway_level_with_the_gate_floor() -> None:
    spec = _raise_spec()
    gate = json.loads((PROJECT_ROOT / "specs/plots_gate.json").read_text(encoding="utf-8"))
    cells = PlotCells.from_grid(WorldIndex.load().resolve("plots_grid").bounds, 5, 2)
    cx, cz = cells.chunk(52)
    body, top, way_body, way_top = (Bounds.from_json(f["bounds"]) for f in spec["fills"])
    assert spec["world"] == "plots"
    assert (top.min, top.max) == ((cx * 16, 63, cz * 16), (cx * 16 + 15, 63, cz * 16 + 15))
    assert (body.min[0], body.min[2], body.max[0], body.max[2]) == (top.min[0], top.min[2], top.max[0], top.max[2])
    assert (way_body.min[0], way_body.min[2], way_body.max[0], way_body.max[2]) == (way_top.min[0], way_top.min[2], way_top.max[0], way_top.max[2])
    assert way_top.min[2] == top.max[2] + 1 and top.min[0] <= way_top.min[0] and way_top.max[0] <= top.max[0]
    assert way_top.max[0] - way_top.min[0] + 1 == 4
    assert top.min[1] == way_top.min[1] == gate["floor_y"]
    assert body.max[1] == way_body.max[1] == gate["floor_y"] - 1
    assert [f["block"] for f in spec["fills"]] == ["minecraft:dirt", "minecraft:grass_block", "minecraft:dirt", "minecraft:grass_block"]
    assert spec["replace"] == ["minecraft:air", "minecraft:water", "minecraft:flowing_water"]
    assert all("replace" not in f for f in spec["fills"])


def test_the_raise_replaces_air_and_water_and_leaves_a_tree_and_the_bed_alone(fake: FakeBridge, bridge: Bridge) -> None:
    level = FakeWorld(((320, -460), (360, -390)))
    water, planks, stone = level.place("minecraft:water"), level.place("minecraft:oak_planks"), level.place("minecraft:stone")
    for x, z in itertools.product(range(336, 352), range(-448, -432)):
        level.edits[(x, 58, z)] = stone
        for y in range(59, 63):
            level.edits[(x, y, z)] = water
    level.edits[(340, 63, -440)] = planks
    level.edits[(341, 62, -440)] = planks
    fake.worlds["plots"] = level
    assert fills.box_edits(_raise_spec()).apply(bridge).ok
    seen = fetch_region(bridge, "plots", Bounds((336, 58, -448), (351, 63, -433)))

    def name(x: int, y: int, z: int) -> str:
        return seen.palette[int(seen.blocks[seen.bounds.local((x, y, z))])]

    assert name(338, 58, -445) == "minecraft:stone"
    assert [name(338, y, -445) for y in range(59, 64)] == ["minecraft:dirt"] * 4 + ["minecraft:grass_block"]
    assert name(340, 63, -440) == "minecraft:oak_planks" and name(341, 62, -440) == "minecraft:oak_planks"


def test_a_fill_replaces_a_list_of_names_and_refuses_an_empty_list() -> None:
    edits = fills.box_edits({"world": "w", "replace": ["minecraft:air", "minecraft:water"], "fills": [
        {"bounds": {"min": [0, 0, 0], "max": [1, 1, 1]}, "block": "minecraft:dirt"},
        {"bounds": {"min": [0, 2, 0], "max": [1, 2, 1]}, "block": "minecraft:stone", "replace": "minecraft:air"},
    ]})
    assert [op.from_block for op in edits.ops if isinstance(op, Replace)] == [("minecraft:air", "minecraft:water"), ("minecraft:air",)]
    with pytest.raises(fills.FillError, match="empty list"):
        fills.box_edits({"world": "w", "bounds": {"min": [0, 0, 0], "max": [1, 1, 1]}, "block": "minecraft:dirt", "replace": []})
