"""Cell assignment against the delivered pit index: ranks M and N, and the overflow rule (riftal-infra#1525).

The plugin's own picker is riftal-game's `cells/src/RiftalGames/Cells/CellPicker.php`. `pick` below restates its
rule so the real 1,869 cells and the real instance config can be driven through it here, without PHP. The cases
that name the rule are riftal-game's `CellPickerTest`; nothing here replaces them.
"""

from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path
from typing import Any

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[2]
INDEX = ROOT / "designer" / "pit" / "pit_index.json"
INSTANCE_ONLY = ROOT / "images" / "plugins" / "instance-only"

# docs/pit/plan.md 7.1: one rank per layer, A on layer 1 to N on layer 14.
LADDER = {chr(ord("A") + i): i + 1 for i in range(14)}
CELL_LAYERS = 12


def cells() -> list[dict[str, Any]]:
    return sorted(json.loads(INDEX.read_text(encoding="utf-8"))["cells"], key=lambda c: c["id"])


def by_layer() -> dict[int, list[str]]:
    found: dict[int, list[str]] = {}
    for cell in cells():
        found.setdefault(cell["layer"], []).append(cell["id"])
    return found


def rank_layer(rank: str | None, ladder: dict[str, int], deepest: int) -> int | None:
    key = rank if rank is not None else next(iter(ladder))
    layer = ladder.get(key)
    return None if layer is None else min(layer, deepest)


def pick(
    layer: int,
    held: set[str],
    last: str | None = None,
    deepest: int | None = None,
) -> tuple[str, str] | None:
    """The cell id and how it was reached, or None where the player is kicked."""
    layers = by_layer()
    top = max(layers) if deepest is None else deepest
    if last is not None and last not in held and last in layers.get(layer, []):
        return last, "last"
    for l in range(layer, 0, -1):
        for cell in layers.get(l, []):
            if cell not in held:
                return cell, "own" if l == layer else "shallower"
    for l in range(layer + 1, top + 1):
        for cell in layers.get(l, []):
            if cell not in held:
                return cell, "deeper"
    return None


def layer_of(cell_id: str) -> int:
    match = re.fullmatch(r"L(\d\d)-R\d+-\d+", cell_id)
    assert match is not None, cell_id
    return int(match.group(1))


def test_cells_exist_on_layers_1_to_12_and_on_no_other() -> None:
    counts = Counter(c["layer"] for c in cells())
    assert sorted(counts) == list(range(1, CELL_LAYERS + 1))
    assert sum(counts.values()) == 1869
    assert counts[1] == 234
    assert counts[12] == 72


@pytest.mark.parametrize("rank", ["M", "N"])
def test_rank_m_and_n_are_given_a_layer_12_cell(rank: str) -> None:
    layer = rank_layer(rank, LADDER, max(by_layer()))
    assert layer == CELL_LAYERS
    got = pick(layer, set())
    assert got is not None
    assert layer_of(got[0]) == CELL_LAYERS
    assert got[1] == "own"


def test_the_cap_is_what_lets_rank_n_reuse_its_layer_12_cell() -> None:
    assert LADDER["N"] == 14
    assert by_layer().get(14) is None
    last = by_layer()[CELL_LAYERS][7]
    capped = rank_layer("N", LADDER, max(by_layer()))
    assert capped is not None
    assert pick(capped, set(), last=last) == (last, "last")
    uncapped = LADDER["N"]
    got = pick(uncapped, set(), last=last)
    assert got is not None
    assert got[0] != last


def test_every_rank_below_m_gets_a_cell_on_its_own_layer() -> None:
    top = max(by_layer())
    for rank, layer in LADDER.items():
        got = pick(rank_layer(rank, LADDER, top) or 0, set())
        assert got is not None
        assert layer_of(got[0]) == min(layer, CELL_LAYERS)


def test_seventy_two_rank_n_players_take_layer_12_and_no_cell_twice() -> None:
    held: set[str] = set()
    for _ in range(72):
        got = pick(CELL_LAYERS, held)
        assert got is not None
        assert got[1] == "own"
        assert got[0] not in held
        held.add(got[0])
    assert held == set(by_layer()[CELL_LAYERS])


def test_overflow_from_a_full_layer_12_goes_to_the_nearest_layer_above() -> None:
    held = set(by_layer()[CELL_LAYERS])
    got = pick(CELL_LAYERS, held)
    assert got is not None
    assert layer_of(got[0]) == 11
    assert got[1] == "shallower"
    held |= set(by_layer()[11])
    got = pick(CELL_LAYERS, held)
    assert got is not None
    assert layer_of(got[0]) == 10


def test_overflow_is_never_deeper_than_the_rank_while_a_shallower_cell_is_free() -> None:
    held = {c for l, ids in by_layer().items() if l >= 5 for c in ids}
    got = pick(8, held)
    assert got is not None
    assert layer_of(got[0]) == 4


def test_rank_a_with_layer_1_full_overflows_to_the_nearest_layer_below() -> None:
    held = set(by_layer()[1])
    got = pick(1, held)
    assert got is not None
    assert layer_of(got[0]) == 2
    assert got[1] == "deeper"


def test_with_every_cell_held_the_next_join_is_kicked() -> None:
    held = {c["id"] for c in cells()}
    assert len(held) == 1869
    assert pick(CELL_LAYERS, held) is None
    assert pick(1, held) is None


def test_the_cell_last_held_is_reused_only_on_the_rank_layer() -> None:
    last_12 = by_layer()[CELL_LAYERS][5]
    assert pick(CELL_LAYERS, set(), last=last_12) == (last_12, "last")
    assert pick(CELL_LAYERS, {last_12}, last=last_12) != (last_12, "last")
    last_11 = by_layer()[11][5]
    got = pick(CELL_LAYERS, set(), last=last_11)
    assert got is not None
    assert layer_of(got[0]) == CELL_LAYERS


def test_the_instance_ladder_is_a_prefix_of_the_plan_ladder_in_every_plugin_that_lists_it() -> None:
    cells_cfg = yaml.safe_load((INSTANCE_ONLY / "RiftalCells.config.yml").read_text(encoding="utf-8"))
    ranks_cfg = yaml.safe_load((INSTANCE_ONLY / "RiftalRanks.config.yml").read_text(encoding="utf-8"))
    gangs_cfg = yaml.safe_load((INSTANCE_ONLY / "RiftalGangs.config.yml").read_text(encoding="utf-8"))
    rank_layers = cells_cfg["rank-layers"]
    assert rank_layers == {r: LADDER[r] for r in rank_layers}
    assert list(rank_layers) == ranks_cfg["rank_order"] == gangs_cfg["rank_order"]
    top = max(by_layer())
    for rank in rank_layers:
        layer = rank_layer(rank, rank_layers, top)
        assert layer is not None
        got = pick(layer, set())
        assert got is not None
        assert layer_of(got[0]) == min(rank_layers[rank], CELL_LAYERS)
