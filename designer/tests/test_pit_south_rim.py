"""The south rim's market, board, rank spire and smithy, and five more furnaces: specs, points, zones, desk region and walks (riftal-infra#1750)."""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any

import pytest

from designer import checks as checks_mod
from designer import fills, pit_index
from designer.blocks import AIR
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import read_json
from designer.pit_index import FARMS, MANIFEST, OUT_DIR
from designer.region import Bounds, Region
from designer.world_index import NamedRegion, WorldIndex
from tests.test_pit_farm import cleared as farm_cleared
from tests.test_pit_farm import positions as farm_positions
from tests.test_pit_farm import written as farm_written
from tests.test_pit_index import committed_index, reached_before_rim
from tests.test_pit_racks_windows import digest, walk
from tests.test_pit_steps import Pos, built, cells_of

CLEAR, RIM, FURNACES = "specs/pit_south_rim_clear.json", "specs/pit_south_rim.json", "specs/pit_furnaces.json"
SPECS = (CLEAR, RIM, FURNACES)
# The sha256 of each file parsed and written in canonical form (sorted keys, compact separators). The committed files pack
# three fills to a line, so their bytes differ from the builder's and their content does not, except that the rim's three
# plain pumpkin fills face south here, which is the direction the core saves, and north in the builder's file.
CANONICAL_SHA = {
    CLEAR: "ceb3d9d76afde55445c5ba1af9f1237d4fdd185c416b29b80d47a0c42c4a2b36",
    RIM: "a0fd4ab4f87bd8859a6ffb31d444da9d550d346b3063eb277ee8b5a4d097640b",
    FURNACES: "991edfedd0267ff307a390979c0ca50c3979a85f76e0c0579f06fce935548c74",
}
BUILDER_RIM_SHA = "c97c7fb3aca67672bd2e8ebd146ebfbe925fcf5e6b22e7ca536f608d2ecae627"
FILLS = {CLEAR: 16, RIM: 721, FURNACES: 4}
PUMPKIN, PUMPKIN_AS_SAVED = "minecraft:pumpkin", "minecraft:pumpkin[minecraft:cardinal_direction=south]"
# A plain pumpkin, bare or with any state, and nothing longer: carved_pumpkin and pumpkin_stem do not match.
PLAIN_PUMPKIN = re.compile(r"(?<![A-Za-z0-9_])(?:minecraft:)?pumpkin(?![A-Za-z0-9_])(?:\[[^\]\"]*\])?")
# The sha256 of the 252 cells the clear empties with the block each held, from the builder's piece.json.
REPLACED_SHA = "2ce9d2cf4a06c30220db679139d103edaa258bde354e260d66a123ea9c62b0e0"
# The 15 pit.sha256 lines naming the layer and contested sets, joined by newlines, as they were before the farm.
EARLIER_SETS_SHA = "2605ef8fc8f678adc23d3b97149e3b07e573fa298f9fa669870bb065c9be6a7f"
DESK = Bounds((-18, 228, 128), (-5, 228, 128))
DESK_BLOCKS = {"minecraft:gold_block", "minecraft:smooth_quartz[pillar_axis=y]"}
FURNACE, CRAFTING, ANVIL = "minecraft:furnace", "minecraft:crafting_table", "minecraft:anvil"

# Each new named point of the pit index and the block the build holds there, in world coordinates.
STATIONS: dict[str, tuple[Pos, str]] = {
    **{f"station_crafting_{n}": ((18 + n, 228, 127), CRAFTING) for n in (1, 2, 3)},
    **{f"station_furnace_smithy_{n}": ((18 + n, 228, 130), FURNACE) for n in (1, 2, 3)},
    **{f"station_furnace_smithy_{n}": ((15 + n, 229, 130), FURNACE) for n in (4, 5, 6)},
    "station_anvil_smithy": ((24, 228, 128), ANVIL),
    **{f"station_furnace_hall_{n}": ((20, 68, z), FURNACE) for n, z in ((1, 94), (2, 96), (3, 97))},
    **{f"station_furnace_l12_{n}": ((x, -12, 53), FURNACE) for n, x in ((1, -1), (2, 1))},
}
# The standing block each new walk ends on: in front of a furnace column, the anvil, the desk, the board and so on.
WALK_ENDS = {
    "pit_walk_rim_to_pay_desk": (-17, 228, 127),
    "pit_walk_rim_to_board": (-12, 228, 127),
    "pit_walk_rim_to_stall_ore": (-22, 228, 126),
    "pit_walk_rim_to_stall_food": (-28, 228, 125),
    "pit_walk_rim_to_stall_timber": (-34, 228, 124),
    "pit_walk_rim_to_rank_post": (4, 228, 127),
    "pit_walk_rim_to_spire": (12, 228, 127),
    "pit_walk_rim_to_smithy": (20, 228, 128),
    "pit_walk_rim_to_furnace_19": (19, 228, 129),
    "pit_walk_rim_to_furnace_20": (20, 228, 129),
    "pit_walk_rim_to_furnace_21": (21, 228, 129),
    "pit_walk_rim_to_anvil": (24, 228, 127),
    "pit_walk_rim_past_everything": (26, 228, 124),
    "pit_walk_hall_to_furnace_z94": (19, 68, 94),
    "pit_walk_hall_to_furnace_z96": (19, 68, 96),
    "pit_walk_hall_to_furnace_z97": (19, 68, 97),
    "pit_walk_balcony_12_to_furnace_x-1": (-1, -12, 52),
    "pit_walk_balcony_12_to_furnace_x1": (1, -12, 52),
    "pit_walk_balcony_12_past_furnaces": (4, -12, 52),
}


def spec(name: str) -> dict[str, Any]:
    return read_json(PROJECT_ROOT / name)


def canonical_sha(name: str) -> str:
    return hashlib.sha256(json.dumps(spec(name), sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def written(name: str) -> dict[Pos, str]:
    """Every cell a spec's fills write; the first fill over a cell keeps it, as the level's fills replace air only."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(spec(name)):
        for pos in cells_of(Bounds.from_json(one["bounds"])):
            placed.setdefault(pos, one["block"])
    return placed


def cleared() -> set[Pos]:
    return {pos for box in fills.clearances([spec(CLEAR)]) for pos in cells_of(box)}


def base_name(block: str) -> str:
    return block.split("[")[0]


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    return built(SPECS)


def test_the_three_specs_hold_the_builders_content_with_three_fills_to_a_line() -> None:
    assert {name: canonical_sha(name) for name in SPECS} == CANONICAL_SHA
    assert {name: len(spec(name)["fills"]) for name in SPECS} == FILLS
    for name in SPECS:
        body = (PROJECT_ROOT / name).read_text(encoding="utf-8").splitlines()
        assert max(line.count('{"bounds"') for line in body) == 3, name


def test_turning_the_three_plain_pumpkin_fills_back_to_north_gives_the_builders_file() -> None:
    builders = spec(RIM)
    turned = [one for one in builders["fills"] if one["block"] == PUMPKIN_AS_SAVED]
    assert len(turned) == 3
    for one in turned:
        one["block"] = PUMPKIN + "[minecraft:cardinal_direction=north]"
    assert hashlib.sha256(json.dumps(builders, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest() == BUILDER_RIM_SHA


def test_every_plain_pumpkin_in_every_spec_is_written_the_way_the_core_saves_it() -> None:
    files = sorted((PROJECT_ROOT / "specs").glob("*.json"))
    assert files
    found = {path.name: PLAIN_PUMPKIN.findall(path.read_text(encoding="utf-8")) for path in files}
    assert {name: [m for m in matches if m != PUMPKIN_AS_SAVED] for name, matches in found.items()} == {name: [] for name in found}
    assert len(found["pit_south_rim.json"]) == 3
    assert [m for m in PLAIN_PUMPKIN.findall('"minecraft:pumpkin" "pumpkin" "minecraft:pumpkin[a=b]" "minecraft:carved_pumpkin[a=b]" "minecraft:pumpkin_stem"')] == [
        PUMPKIN,
        "pumpkin",
        "minecraft:pumpkin[a=b]",
    ]


def test_the_recipe_clears_then_writes_the_piece_then_the_furnaces_after_the_farm_and_before_the_stone() -> None:
    steps = [s.spec for s in load_recipe("pit").steps]
    assert steps[steps.index("specs/pit_pay_windows_l03_l14_flat.json") + 1 :][:5] == [CLEAR, RIM, FURNACES, "specs/pit_south_wall_closure.json", "specs/pit_rim_crane_fences.json"]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert args["removals"][args["removals"].index(CLEAR) - 1] == "specs/pit_pay_windows_l03_l14_flat_clear.json"
    # The rim rebuilds the wayfinding post its clear empties, so the first-listed-wins read-back needs it before wayfinding.
    additions = args["additions"]
    assert additions[additions.index(RIM) + 1] == "specs/pit_wayfinding.json"
    assert additions[additions.index(FURNACES) - 1] == "specs/pit_pay_windows_l03_l14_flat.json"
    wayfinding, post = fills.additions([spec("specs/pit_wayfinding.json")]), cleared()
    shared = {p for box, _ in wayfinding for p in cells_of(box)} & set(written(RIM))
    assert shared == {(4, 228, 128), (4, 229, 128), (4, 230, 128)} and shared <= post
    assert len(fills.clearances([spec(CLEAR)])) == 16 and len(fills.additions([spec(RIM), spec(FURNACES)])) == 725


def test_the_clear_empties_the_252_cells_the_builder_named_and_every_piece_cell_lands_in_air_or_in_one_of_them(levels: tuple[Region, Region]) -> None:
    before, after = levels
    piece, furnaces, emptied = written(RIM), written(FURNACES), cleared()
    held = {p: before.get(*p) for p in emptied}
    assert len(emptied) == 252 and AIR not in held.values() and digest([[list(p), held[p]] for p in sorted(held)]) == REPLACED_SHA
    assert len(piece) == 2724 and len(furnaces) == 5
    assert {p: before.get(*p) for p in {**piece, **furnaces} if p not in emptied and before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p, block in {**piece, **furnaces}.items() if after.get(*p) != block} == {}
    assert {p: after.get(*p) for p in emptied if p not in piece and after.get(*p) != AIR} == {}


def test_the_pieces_touch_no_cell_of_the_farm_the_racks_the_windows_or_any_mine_set() -> None:
    touched = {*written(RIM), *written(FURNACES), *cleared()}
    others = {*farm_written("specs/pit_farm.json"), *farm_cleared(), *written("specs/pit_prop_racks.json"), *written("specs/pit_pay_windows_l01.json")}
    others |= {pos for box in fills.clearances([spec("specs/pit_pay_windows_l01_clear.json")]) for pos in cells_of(box)}
    sets = [f"mine_sets/layer_{n:02d}.bin" for n in range(1, 15)] + ["mine_sets/contested.bin", *(f"mine_sets/{n}.bin" for n in FARMS)]
    assert touched & others == set() and touched & set().union(*map(farm_positions, sets)) == set()


def test_no_fill_carries_more_than_bounds_and_block_and_the_pieces_place_no_block_the_census_or_the_mud_check_counts() -> None:
    counted = {"minecraft:packed_mud", "minecraft:chest", "minecraft:bed", "minecraft:iron_door", "minecraft:hardened_clay"}
    for name in (RIM, FURNACES):
        assert all(set(one) == {"bounds", "block"} for one in spec(name)["fills"]), name
        assert counted.isdisjoint(base_name(b) for b in written(name).values()), name
        assert spec(name)["replace"] == "minecraft:air"
    assert {base_name(b) for b in written(FURNACES).values()} == {FURNACE}


def test_the_build_holds_6_furnaces_in_the_smithy_4_in_the_gate_hall_and_2_on_layer_12_and_each_is_a_bare_state(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    boxes = {
        "smithy": Bounds((17, 228, 127), (25, 230, 131)),
        "gate hall": Bounds((17, 67, 90), (22, 72, 100)),
        "layer 12": Bounds((-8, -13, 49), (8, -11, 54)),
    }
    count = {n: sum(base_name(after.get(*p)) == FURNACE for p in cells_of(box)) for n, box in boxes.items()}
    assert count == {"smithy": 6, "gate hall": 4, "layer 12": 2}
    assert {after.get(*p) for p in written(FURNACES)} == {"minecraft:furnace[minecraft:cardinal_direction=north]", "minecraft:furnace[minecraft:cardinal_direction=west]"}


@pytest.mark.parametrize("name", sorted(STATIONS))
def test_each_station_point_is_in_the_pit_index_and_on_the_block_its_name_says(name: str, levels: tuple[Region, Region]) -> None:
    pos, block = STATIONS[name]
    before, after = levels
    assert committed_index()["points"][name] == list(pos)
    assert base_name(after.get(*pos)) == block and base_name(before.get(*pos)) != block
    assert name.startswith({CRAFTING: "station_crafting", FURNACE: "station_furnace", ANVIL: "station_anvil"}[block])


def test_the_moved_points_are_where_the_issue_puts_them_and_the_sets_and_the_older_points_are_unchanged() -> None:
    points = committed_index()["points"]
    assert points["forge_rim_south"] == [20, 228, 126] and points["board_rim_south"] == [-12, 231, 130]
    assert (points["sell_rim"], points["rankup_rim"]) == ([-4, 227, 127], [4, 227, 127])
    assert points["station_furnace"] == [20, 68, 95] and points["station_anvil"] == [18, 68, 95]
    lines = (OUT_DIR / MANIFEST).read_text(encoding="utf-8").splitlines()
    earlier = [line for line in lines if "farm_" not in line and "pit_index" not in line]
    assert len(lines) == 19 and len(earlier) == 15 and hashlib.sha256("\n".join(earlier).encode()).hexdigest() == EARLIER_SETS_SHA


def test_every_new_point_is_a_checked_place_in_its_zone_and_a_point_out_of_its_zone_is_named() -> None:
    index = committed_index()
    named = {name: zone for _, name, zone in pit_index.PLACES}
    assert set(STATIONS) <= set(named) and named["forge_rim_south"] == "rim" and named["board_rim_south"] == "rim_south"
    assert {named[n] for n in STATIONS if "hall" in n} == {"gate_hall"} and {named[n] for n in STATIONS if "l12" in n} == {"balcony_south_12"}
    assert pit_index.place_problems(index) == []
    for name in ("forge_rim_south", "station_anvil_smithy", "station_furnace_l12_1"):
        moved = json.loads(json.dumps(index))
        moved["points"][name] = [0, 228, 0]
        assert pit_index.place_problems(moved) == [f"points.{name} [0, 228, 0]..[0, 228, 0] lies outside zone {named[name]}"]


def test_the_smithy_is_in_the_rim_ring_and_outside_the_rim_south_box_and_the_board_is_in_both() -> None:
    index = committed_index()
    zones, origin = index["zones"], index["origin"]
    for name in ("forge_rim_south", "station_crafting_1", "station_crafting_3", "station_anvil_smithy", "station_furnace_smithy_1"):
        point = index["points"][name]
        assert not pit_index._within(zones["rim_south"], point, point), name
        assert pit_index._within(zones["rim"], point, point) and pit_index._in_ring(zones["rim"], point, point, origin), name
    board = index["points"]["board_rim_south"]
    assert pit_index._within(zones["rim_south"], board, board) and pit_index._in_ring(zones["rim_south"], board, board, origin)


@pytest.mark.parametrize(
    ("what", "low", "high"),
    [
        ("in the smithy, in front of its tables, furnaces and anvil", (17, 228, 124), (26, 229, 131)),
        ("in front of the pay desk, the stalls and the board", (-36, 228, 124), (-5, 229, 127)),
        ("at the rank-up post and the spire's foot", (2, 228, 124), (16, 229, 127)),
    ],
)
def test_a_player_standing_at_each_new_rim_spot_reaches_rim_before_any_earlier_zone_in_zone_at_and_is_in_the_rim_ring(what: str, low: Pos, high: Pos) -> None:
    index = committed_index()
    assert reached_before_rim(index, {"min": list(low), "max": list(high)}) == [], what
    assert pit_index._in_ring(index["zones"]["rim"], list(low), list(high), index["origin"]), what


def test_a_player_in_front_of_each_new_furnace_below_the_rim_is_in_a_transit_region() -> None:
    index = committed_index()
    regions = {r["name"]: r for r in index["transit"]}
    hall = regions["gate_hall"]
    assert all(hall["min"][i] <= v <= hall["max"][i] for stand in [(19, 68, 94), (19, 68, 96), (19, 68, 97)] for i, v in enumerate(stand))
    balcony = regions["balcony_south_12"]
    for stand in [(-1, -12, 52), (1, -12, 52)]:
        assert all(balcony["min"][i] <= v <= balcony["max"][i] for i, v in enumerate(stand))
        assert balcony["r"][0] <= (stand[0] ** 2 + stand[2] ** 2) ** 0.5 <= balcony["r"][1]
    assert index["zones"]["balcony_south_12"] == {key: balcony[key] for key in ("min", "max", "r")}


def test_the_pay_desk_region_is_the_desks_14_blocks_tagged_sell_with_no_pay_window_tag_and_no_other_reader_is_given_one(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    index = WorldIndex.load()
    found = index.resolve("sell_rim_desk")
    assert isinstance(found, NamedRegion) and found.world == "pit" and found.tags == ["sell"] and found.meta == {}
    assert Bounds(tuple(found.min), tuple(found.max)) == DESK and len(cells_of(DESK)) == 14
    assert {after.get(*p) for p in cells_of(DESK)} <= DESK_BLOCKS
    assert {after.get(x, 228, 128) for x in (-19, -4)}.isdisjoint(DESK_BLOCKS)
    assert [r.name for r in index.regions if r.world == "pit" and "pay_window" not in r.tags] == ["sell_rim_desk"]
    assert [r.name for r in index.regions_tagged("sell") if "pay_window" not in r.tags] == ["sell_rim_desk"]
    assert [r.name for r in index.regions_tagged("safe_zone") if r.world == "pit"] == []


def test_the_new_walks_have_no_jump_end_on_a_standing_block_and_pass_and_no_older_walk_is_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    walks = {c.id: c for c in checks_mod.load_checks() if c.kind == "path_exists" and c.zone == "pit"}
    assert len(walks) == 129
    stand = after.stand_mask()
    for name, end in WALK_ENDS.items():
        assert walks[name].args["jump"] is False and walks[name].args["to"] == ",".join(map(str, end)), name
        assert stand[after.bounds.local(end)], name
    for check in walks.values():
        now = walk(after, check)
        assert now.ok, (check.id, now.detail)
        if check.id not in WALK_ENDS:
            assert now.length <= walk(before, check).length, check.id
