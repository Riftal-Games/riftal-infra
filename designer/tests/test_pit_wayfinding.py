"""The wayfinding lights and the marked sell and rank-up blocks of the built pit (riftal-infra#1710)."""

from __future__ import annotations

import json
from dataclasses import replace
from itertools import product
from typing import Any

import pytest

from designer import checks as checks_mod
from designer import fills
from designer.blocks import AIR, base_name
from designer.config import PROJECT_ROOT
from designer.level import load_recipe
from designer.pit_census import SOURCE_DIR, STRUCTURE, read_json
from designer.pit_handoff import expected_blocks, source_cells
from designer.pit_index import OUT_DIR
from designer.region import Bounds, Region
from designer.structure import StructureSpec
from designer.verify import path_exists
from designer.world_index import WorldIndex

Pos = tuple[int, int, int]
CLEAR, LIGHTS = "specs/pit_wayfinding_clear.json", "specs/pit_wayfinding.json"
CONTEXT = Bounds((-132, 62, -132), (132, 234, 132))
GOLD, QUARTZ = "minecraft:gold_block", "minecraft:chiseled_quartz_block[pillar_axis=y]"
TRADE = {"sell_rim": GOLD, "rankup_rim": QUARTZ, "sell_gate": GOLD, "rankup_gate": QUARTZ}
# The layer 1 to 3 walkways and the rim, by the height a player's feet are at.
STANDS = (228, 208, 188, 168)


def _read(name: str) -> Any:
    return json.loads((PROJECT_ROOT / name).read_text(encoding="utf-8"))


def written() -> dict[Pos, str]:
    """Every cell the air-replacing spec writes, by level position."""
    placed: dict[Pos, str] = {}
    for one in fills.boxes(_read(LIGHTS)):
        box = Bounds.from_json(one["bounds"])
        for pos in product(*(range(lo, hi + 1) for lo, hi in zip(box.min, box.max, strict=True))):
            assert pos not in placed, f"{LIGHTS} writes {pos} twice"
            placed[pos] = one["block"]
    return placed


def taken() -> set[Pos]:
    """Every cell the south rim spec writes, a later step that rebuilds the rank-up post these lights stood on."""
    boxes = [Bounds.from_json(one["bounds"]) for one in fills.boxes(_read("specs/pit_south_rim.json"))]
    return {p for box in boxes for p in product(*(range(lo, hi + 1) for lo, hi in zip(box.min, box.max, strict=True)))}


def lanterns() -> dict[Pos, str]:
    return {pos: block for pos, block in written().items() if base_name(block) == "lantern"}


def pit_index() -> dict:
    return json.loads((OUT_DIR / "pit_index.json").read_text(encoding="utf-8"))


def points() -> dict[str, Pos]:
    return {name: tuple(pit_index()["points"][name]) for name in TRADE}


def _under(pos: Pos, by: int = 1) -> Pos:
    return (pos[0], pos[1] - by, pos[2])


@pytest.fixture(scope="module")
def levels() -> tuple[Region, Region]:
    """``CONTEXT`` as the recipe builds it, without and with the two wayfinding steps."""
    spec = StructureSpec.from_dict(read_json(PROJECT_ROOT / "specs" / "pit_structure.json"))
    ids = {AIR: 0}
    blocks = expected_blocks(source_cells(SOURCE_DIR / STRUCTURE, spec), CONTEXT, ids)
    names = [name for name, _ in sorted(ids.items(), key=lambda kv: kv[1])]
    before = Region("pit", CONTEXT, blocks, list(names))
    after = Region("pit", CONTEXT, blocks.copy(), list(names))
    for step in load_recipe("pit").steps:
        if step.build != "fill_box":
            continue
        for op in fills.box_edits(_read(step.spec)).ops:
            if (inside := CONTEXT.intersect(op.bounds)) is None:
                continue
            clipped = replace(op, bounds=inside)
            clipped.paint(after)
            if step.spec not in (CLEAR, LIGHTS):
                clipped.paint(before)
    return before, after


def test_every_written_cell_is_air_before_the_step_and_holds_its_block_after(levels: tuple[Region, Region]) -> None:
    before, after = levels
    cleared, later = set(points().values()), taken()
    assert {p: before.get(*p) for p in written() if p not in cleared | later and before.get(*p) != AIR} == {}
    assert {p: after.get(*p) for p, block in written().items() if p not in later and after.get(*p) != block} == {}


def test_every_lantern_has_the_block_that_holds_it(levels: tuple[Region, Region]) -> None:
    after = levels[1]
    loose = []
    for pos, block in lanterns().items():
        if pos in taken():
            continue
        hanging = block.endswith("[hanging=true]")
        support = after.get(*_under(pos, -1 if hanging else 1))
        kind = base_name(support)
        if hanging:
            held = kind == "stone_bricks" or (kind == "stone_brick_slab" and "vertical_half=bottom" in support)
        else:
            held = kind.endswith(("fence", "_wall", "stone_bricks"))
        if not held:
            loose.append((pos, support))
    assert loose == []


def test_each_of_the_four_stairways_has_a_pair_on_the_rim_and_on_layers_1_to_3() -> None:
    # The rim's mouth is the first flight's top, a walkway's the bottom of the flight that lands on it.
    mouths = {}
    for stair in pit_index()["stairs"]:
        if stair["layer"] == 1:
            mouths[stair["stair"], STANDS[0]] = tuple(stair["top"])
        if stair["layer"] <= 3:
            mouths[stair["stair"], STANDS[stair["layer"]]] = tuple(stair["bottom"])
    assert len(mouths) == 16
    pairs = {
        key: [p for p in lanterns() if key[1] <= p[1] <= key[1] + 3 and abs(p[0] - x) <= 6 and abs(p[2] - z) <= 6]
        for key, (x, _, z) in mouths.items()
    }
    assert {key: len(found) for key, found in pairs.items() if len(found) != 2} == {}


def test_the_sell_and_rank_up_blocks_stand_at_the_places_the_game_reads(levels: tuple[Region, Region]) -> None:
    before, after = levels
    at = points()
    tagged = {loc.name: tuple(loc.pos) for loc in WorldIndex.load().locations if loc.world == "pit" and {"sell", "rankup"} & set(loc.tags) and "pay_window" not in loc.tags}
    assert tagged == at
    cleared = {tuple(one["bounds"]["min"]) for one in fills.boxes(_read(CLEAR))}
    assert cleared == set(at.values())
    for name, pos in at.items():
        assert before.get(*pos) != AIR, name
        assert after.get(*pos) == TRADE[name], name
        assert after.get(*_under(pos, -1)) == AIR, name
        behind = (pos[0], pos[1], pos[2] + (1 if name.endswith("_rim") else -1))
        if _under(behind, -1) in taken():
            continue
        assert [after.get(*_under(behind, -n)) for n in (1, 2)] == ["minecraft:chiseled_stone_bricks"] * 2, name
        assert base_name(after.get(*_under(behind, -3))) == "lantern", name


def test_no_light_at_a_stair_mouth_or_over_the_lumber_door_takes_room_a_player_walks_in(levels: tuple[Region, Region]) -> None:
    before = levels[0]
    stand = before.stand_mask()

    # A rail or a wall top is no way through: no step leads up onto it from the floor beside it.
    def walked(feet: Pos) -> bool:
        return bool(stand[CONTEXT.local(feet)]) and not base_name(before.get(*_under(feet))).endswith(("fence", "_wall"))

    # On the floor by design: beside the lumber door, and the plinths behind the sell and rank-up blocks.
    furniture = {(51, 119), (55, 119), (-4, 128), (4, 128), (-4, 95), (4, 95)}
    taken = [
        pos for pos, block in written().items()
        if block not in (GOLD, QUARTZ) and (pos[0], pos[2]) not in furniture
        and (walked(pos) or walked(_under(pos)))
    ]
    assert taken == []


def _legs() -> list[tuple[Pos, Pos]]:
    index = pit_index()
    warps = {name: tuple(w["pos"]) for name, w in index["warps"].items()}
    at, door = points(), index["doorways"]["portal_lumber"]
    south = sorted((s for s in index["stairs"] if s["stair"] == "south"), key=lambda s: s["layer"])[:3]
    flights = [(tuple(s["bottom"]), tuple(s["top"])) for s in reversed(south)]
    onward = [(warps["rim_south"], at["sell_rim"]), (warps["rim_south"], at["rankup_rim"]), (warps["gate_hall"], warps["layer_8"])]
    feet = [(a, (b[0], b[1] + 1, b[2]) if b in at.values() else b) for a, b in onward]
    # A closed door is solid to the path search, so the leg ends in front of it, where a player opens it.
    lumber = (tuple(index["points"]["portal_lumber_out"]), ((door["min"][0] + door["max"][0]) // 2, door["min"][1], door["min"][2] - 1))
    cell = next(c for c in index["cells"] if c["layer"] == 1 and c["door_lower"][1] == 208)
    front = tuple(2 * d - p for d, p in zip(cell["door_lower"], cell["plate_inside"], strict=True))
    return [(front, flights[-1][0]), *flights, *feet, lumber]


def test_the_way_from_a_cell_up_the_stairs_to_the_rim_and_the_sell_block_is_no_longer(levels: tuple[Region, Region]) -> None:
    before, after = levels
    for a, b in _legs():
        was, now = path_exists(before, a, b, margin=24), path_exists(after, a, b, margin=24)
        assert was.ok, (a, b, was.detail)
        assert now.ok and now.length <= was.length, (a, b, now.detail)


def test_the_recipe_clears_before_it_writes_and_the_read_back_expects_both() -> None:
    steps = [s.spec for s in load_recipe("pit").steps if s.build == "fill_box"]
    assert steps[steps.index(CLEAR) :][:2] == [CLEAR, LIGHTS]
    args = next(c.args for c in checks_mod.load_checks() if c.kind == "pit_matches_handoff")
    assert CLEAR in args["removals"] and LIGHTS in args["additions"]
    assert len(fills.clearances([_read(CLEAR)])) == len(TRADE)
    assert len(fills.additions([_read(LIGHTS)])) == len(fills.boxes(_read(LIGHTS)))
