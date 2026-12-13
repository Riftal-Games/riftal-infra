"""The pit's forecourt as built: the pinned source with the level's own fill steps over it (riftal-infra#1704)."""

from __future__ import annotations

import json
from dataclasses import replace
from typing import Any

import numpy as np
import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR, BlockClass
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.pit_handoff import expected_blocks, pit_matches_handoff, source_cells
from designer.region import Bounds, Region
from designer.structure import StructureSpec
from designer.verify import path_exists
from designer.world_index import WorldIndex
from tests.pit_fixture import build, world

CONTEXT = Bounds((-80, 58, 80), (50, 100, 184))
COURTYARD = Bounds((-30, 64, 153), (30, 74, 184))
COURTYARD_SPECS = [f"specs/pit_courtyard_{n}.json" for n in ("names", "arches", "gate", "walls")]
STAIRS = "minecraft:stone_brick_stairs"
LEVEL_BLOCKS = {
    "minecraft:stone_bricks", "minecraft:cracked_stone_bricks", "minecraft:mossy_stone_bricks", "minecraft:polished_andesite",
    "minecraft:cobbled_deepslate", "minecraft:polished_deepslate",
    f"{STAIRS}[minecraft:corner=none,upside_down_bit=false,weirdo_direction=3]",
}
LETTERS = {
    "PLOTS": ["###.#...###.###.###", "#.#.#...#.#..#..#..", "###.#...#.#..#..###", "#...#...#.#..#....#", "#...###.###..#..###"],
    "QUARRY": ["###.#.#..#..##..##..#.#", "#.#.#.#.#.#.#.#.#.#.#.#", "#.#.#.#.###.##..##...#.", "###.#.#.#.#.#.#.#.#..#.", "..#.###.#.#.#.#.#.#..#."],
}


def _read(name: str) -> Any:
    return json.loads((PROJECT_ROOT / name).read_text(encoding="utf-8"))


@pytest.fixture(scope="module")
def built() -> Region:
    """The pinned source over ``CONTEXT``, then every fill step of the pit recipe that reaches it, in order."""
    spec = StructureSpec.from_dict(read_json(PROJECT_ROOT / "specs" / "pit_structure.json"))
    ids = {AIR: 0}
    blocks = expected_blocks(source_cells(SOURCE_DIR / STRUCTURE, spec), CONTEXT, ids)
    region = Region("pit", CONTEXT, blocks, [name for name, _ in sorted(ids.items(), key=lambda kv: kv[1])])
    for step in load_recipe("pit").steps:
        if step.build == "fill_box":
            for op in fills.box_edits(_read(step.spec)).ops:
                if (inside := CONTEXT.intersect(op.bounds)) is not None:
                    replace(op, bounds=inside).paint(region)
    return region


def _solid(region: Region) -> np.ndarray:
    return region.classes() == BlockClass.SOLID


def _walkable_from(built: Region, start: tuple[int, int, int]) -> set[tuple[int, int, int]]:
    """Every standable cell a player reaches from ``start`` by steps of one block or less, up or down."""
    stand, bounds = built.stand_mask(), built.bounds
    seen, todo = {start}, [start]
    while todo:
        x, y, z = todo.pop()
        for nx, nz in ((x + 1, z), (x - 1, z), (x, z + 1), (x, z - 1)):
            for ny in (y + 1, y, y - 1):
                if (nx, ny, nz) not in seen and bounds.contains((nx, ny, nz)) and stand[bounds.local((nx, ny, nz))]:
                    seen.add((nx, ny, nz))
                    todo.append((nx, ny, nz))
    return seen


def test_no_standable_courtyard_block_has_a_drop_beside_it(built: Region) -> None:
    solid, bounds = _solid(built), built.bounds
    spots = [p for p in _walkable_from(built, (0, 65, 162)) if COURTYARD.contains(p)]
    assert len(spots) > 1500

    # Past the edge of the box is the void. Otherwise a neighbour is safe when it is a wall, or has
    # ground at most one block below the player's.
    def drops(x: int, y: int, z: int) -> bool:
        if not bounds.contains((x, y, z)):
            return True
        return not solid[bounds.local((x, y, z))] and not any(solid[bounds.local((x, y - d, z))] for d in (1, 2))

    assert [(p, n) for p in spots for n in ((p[0] + 1, p[2]), (p[0] - 1, p[2]), (p[0], p[2] + 1), (p[0], p[2] - 1)) if drops(n[0], p[1], n[1])] == []


def test_the_flight_is_complete_between_the_tower_pillars_with_solid_blocks_under_it(built: Region) -> None:
    solid = _solid(built)
    for x in range(-19, 20):
        for z, y in ((153, 67), (154, 66), (155, 65)):
            assert built.get(x, y, z).startswith(STAIRS), (x, y, z)
        for z, tops in ((153, (64, 65, 66)), (154, (64, 65)), (155, (64,))):
            assert all(solid[built.bounds.local((x, y, z))] for y in tops), (x, z)
        assert built.get(x, 64, 156) != AIR


def test_the_walls_run_to_the_gatehouse_front_and_close_the_courtyard_up_to_y_78(built: Region) -> None:
    solid = _solid(built)
    sides = [(x, y, z) for x in (-30, -29, 29, 30) for y in range(64, 79) for z in range(153, 185)]
    back = [(x, y, z) for x in range(-30, 31) for y in range(64, 79) for z in (183, 184)]
    assert [p for p in (*sides, *back) if not solid[built.bounds.local(p)]] == []


def test_both_tower_doors_open_onto_a_wall_and_the_east_steps_that_ended_in_the_air_are_gone(built: Region) -> None:
    for x in (-40, 40):
        assert [built.get(x, y, 155) for y in (68, 69, 70)] == ["minecraft:stone_bricks"] * 3
    steps = built.sub(Bounds((39, 64, 156), (41, 68, 158)))
    assert {steps.palette[i] for i in np.unique(steps.blocks)} == {AIR}


def test_nothing_floats_south_of_the_gatehouse(built: Region) -> None:
    solid = _solid(built)
    edge = built.bounds.local((CONTEXT.min[0], CONTEXT.min[1], 152))[1]
    reached = np.zeros_like(solid)
    reached[:, : edge + 1, :] = solid[:, : edge + 1, :]
    while True:
        grown = reached.copy()
        for axis in range(3):
            lo, hi = [slice(None)] * 3, [slice(None)] * 3
            lo[axis], hi[axis] = slice(1, None), slice(None, -1)
            grown[tuple(lo)] |= reached[tuple(hi)]
            grown[tuple(hi)] |= reached[tuple(lo)]
        grown &= solid
        if (grown == reached).all():
            break
        reached = grown
    zone = Bounds((-72, CONTEXT.min[1], 156), (41, CONTEXT.max[1], 184))
    assert int((solid & ~reached)[built.bounds.slices(zone)].sum()) == 0
    assert int(solid[built.bounds.slices(Bounds((-72, 65, 172), (-17, 72, 184)))].sum()) < 1500


def test_the_old_farms_doorway_region_is_solid_in_every_cell_and_its_exit_cell_is_still_standable(built: Region) -> None:
    door = read_json(PROJECT_ROOT / "pit" / "pit_index.json")["doorways"]["portal_farm"]
    low, high = door["min"], door["max"]
    cells = [(x, y, z) for x in range(low[0], high[0] + 1) for y in range(low[1], high[1] + 1) for z in range(low[2], high[2] + 1)]
    solid = _solid(built)
    assert len(cells) == 27 and [c for c in cells if not solid[built.bounds.local(c)]] == []
    out = WorldIndex.load().resolve("portal_farm_out").pos
    assert built.stand_mask()[built.bounds.local(tuple(out))]


@pytest.mark.parametrize("door", ["portal_plots", "portal_quarry"])
def test_each_doorway_region_is_walkable_over_its_whole_floor_and_reachable_from_the_gate_hall(built: Region, door: str) -> None:
    (x0, _, z0), (x1, _, z1) = _read("specs/pit_index.json")["doorways"][door]["min"], _read("specs/pit_index.json")["doorways"][door]["max"]
    stand = built.stand_mask()
    assert [(x, z) for x in range(x0, x1 + 1) for z in range(z0, z1 + 1) if not stand[built.bounds.local((x, 65, z))]] == []
    hall = tuple(read_json(PROJECT_ROOT / "pit" / "pit_index.json")["warps"]["gate_hall"]["pos"])
    found = path_exists(built, hall, ((x0 + x1) // 2, 65, (z0 + z1) // 2), margin=24)
    assert found.ok, found.detail


def test_every_block_the_courtyard_steps_write_is_a_level_block() -> None:
    written = {one["block"] for path in COURTYARD_SPECS for one in fills.boxes(_read(path))}
    assert written <= LEVEL_BLOCKS


def _spell(built: Region, along: str, fixed: int, run: range) -> list[str]:
    def at(y: int, k: int) -> str:
        return built.get(k, y, fixed) if along == "x" else built.get(fixed, y, k)

    return ["".join("#" if at(y, k) == "minecraft:polished_andesite" else "." for k in run) for y in range(76, 71, -1)]


def test_each_name_reads_left_to_right_for_someone_facing_its_wall(built: Region) -> None:
    assert _spell(built, "x", 183, range(9, -10, -1)) == LETTERS["PLOTS"]
    assert _spell(built, "z", -29, range(182, 159, -1)) == LETTERS["QUARRY"]


def test_the_east_wall_is_the_plain_wall_with_no_board_no_letters_and_the_old_farms_arch_is_a_closed_block_of_stone_brick(built: Region) -> None:
    wall = {(y, z): (built.get(29, y, z), built.get(30, y, z)) for y in range(64, 79) for z in range(155, 185)}
    assert [pos for pos, (inner, outer) in wall.items() if inner != outer] == []
    assert {inner for (y, z), (inner, _) in wall.items() if 71 <= y <= 77 and 165 <= z <= 181} == {
        "minecraft:mossy_stone_bricks", "minecraft:stone_bricks", "minecraft:cracked_stone_bricks"
    }
    assert {built.get(29, y, z) for y in range(71, 78) for z in range(165, 182)} & {"minecraft:polished_deepslate", "minecraft:polished_andesite"} == set()
    assert {built.get(29, y, z) for y in range(72, 77) for z in range(155, 185)} == {"minecraft:stone_bricks"}
    opening = {built.get(x, y, z) for x in range(22, 25) for y in range(65, 69) for z in range(172, 175)}
    assert opening == {"minecraft:stone_bricks"}
    frame = {built.get(x, 69, z) for x in range(20, 27) for z in range(172, 175)}
    assert frame == {"minecraft:polished_andesite"}


def test_the_recipe_builds_the_courtyard_after_the_forecourt_and_the_read_back_expects_each_step_in_that_order() -> None:
    steps = [s.spec for s in load_recipe("pit").steps if s.build == "fill_box"]
    start = steps.index("specs/pit_forecourt.json")
    assert steps[start : start + 6] == ["specs/pit_forecourt.json", "specs/pit_clear.json", *COURTYARD_SPECS]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"][0] == "specs/pit_clear.json"
    assert args["additions"][:5] == ["specs/pit_forecourt.json", *COURTYARD_SPECS]


def test_a_clearance_is_an_air_fill_over_everything_and_a_spec_holds_one_box_or_a_list() -> None:
    box = {"min": [0, 64, 0], "max": [1, 64, 1]}
    assert fills.clearances([{"world": "pit", "fills": [{"bounds": box, "block": AIR}]}]) == (Bounds((0, 64, 0), (1, 64, 1)),)
    for bad in ({"bounds": box, "block": "minecraft:stone"}, {"bounds": box, "block": AIR, "replace": "minecraft:stone"}):
        with pytest.raises(fills.FillError, match="cleared"):
            fills.clearances([{"world": "pit", "fills": [bad]}])
    with pytest.raises(fills.FillError, match="not both"):
        fills.boxes({"world": "pit", "bounds": box, "block": AIR, "fills": []})


def test_the_first_fill_to_write_a_cell_keeps_it_and_each_fill_is_an_addition_in_order() -> None:
    box = {"min": [0, 64, 0], "max": [1, 64, 0]}
    stone, dirt = "minecraft:stone", "minecraft:dirt"
    spec = {"world": "pit", "replace": AIR, "fills": [{"bounds": box, "block": stone}, {"bounds": box, "block": dirt}]}
    region = Region.empty("pit", Bounds((0, 63, 0), (1, 65, 1)))
    for op in fills.box_edits(spec).ops:
        op.paint(region)
    assert {region.get(0, 64, 0), region.get(1, 64, 0)} == {stone}
    assert fills.additions([spec]) == ((Bounds((0, 64, 0), (1, 64, 0)), stone), (Bounds((0, 64, 0), (1, 64, 0)), dirt))


def test_the_read_back_expects_air_where_a_step_clears_a_source_block_and_only_there() -> None:
    pit = build()
    floor = world((0, 141, 105))
    assert pit.region.get(*floor) == "minecraft:stone"
    pit.region.set(*floor, AIR)
    assert "01_read_back" in pit_matches_handoff(pit.region, pit.ref, pit.docs).detail
    cleared = replace(pit.ref, removals=(Bounds(floor, floor),))
    assert "01_read_back" not in pit_matches_handoff(pit.region, cleared, pit.docs).detail
    elsewhere = replace(pit.ref, removals=(Bounds(world((0, 141, 106)), world((0, 141, 106))),))
    assert "01_read_back" in pit_matches_handoff(pit.region, elsewhere, pit.docs).detail
