# Pit index and mine position sets

Written by `python -m designer.pit_index write`, compared by `check`. `pit_index.json` is in world coordinates,
`mine_sets/layer_01.bin` to `layer_13.bin` hold each deck bed's `packed_mud`, `layer_14.bin` the floor ring's and
`contested.bin` the contested cylinder's terracotta, `farm_wheat.bin`, `farm_carrots.bin` and `farm_potatoes.bin` the plants of
the farm shelf, one bit per cell of the mine's box (format `RPS1`, spec 026), and
`pit.sha256` is the `sha256sum` manifest of all 19. `images/plugins/deliver-pit-index.sh` refuses a boot when a file
differs, then copies `pit_index.json` and all 18 sets into the data folders of `RiftalMines`, `RiftalRanks`,
`RiftalCells`, `RiftalGangs`, `RiftalRiots`, `RiftalEffects`, `RiftalRares` and `RiftalWelcome`.
`RiftalCustody` gets no file (spec 026, ADR 014 item 4). A transit
flight or balcony is a band box plus `r`, an inclusive range of the pit radius; no transit region holds a bridge
strip. Only the gate, doorway, point and rim site bounds, and the sell and rank-up positions, are in
`specs/pit_index.json`; the flight and balcony bounds (`HALF_BAND`, each terrace's wall radius) are in
`designer/pit_index.py`.

`gallery_stairs` lists the ways down between a layer's cell galleries, layers 1 to 12, as
`{"layer", "row", "top", "bottom"}` in world coordinates, ordered by layer, row, then the top's x and z (176 entries).
`row` is the row of cells the way leads down from: row 2 is catwalk 1, five blocks above the terrace walkway, row 3 is
catwalk 2, five above that. For a flight of five stairs `top` is the cell a player's feet are in on the last step, at the gallery's
standing height, and `bottom` the standable cell by the first step at the lower floor's, the cell in front of it unless the
catwalk's edge leaves that without a floor. `designer/pit_index.py` finds the flights as the five-stair runs of the structure's
stairs on each wall's ring outside the grand stairways. Three stretches between two grand stairways hold cells and no flight, layer 10
(x and z both below zero, and both above) and layer 11 (both below). Their entries, for rows 2 and 3, are the wall ladders of the
index's `ladders` that pass both catwalks, and `top` and `bottom` are cells of the ladder itself at the gallery's and the lower floor's
standing heights (12 of the 176).

`racks` maps `rack_south`, `rack_west`, `rack_north` and `rack_east` to `point` (where a trail ends), `count` and
`positions`: every cell the fills of `specs/pit_prop_racks.json` give the upright oak log inside the box
`specs/pit_index.json` declares for that rack, in world coordinates, ascending x, then y, then z, each once. Posts,
beams, the stump and lanterns are in no list. `check` fails a rack whose `count` differs from its list, that lists a cell
twice, or that shares a cell with another rack or any of the 15 sets. Each rack's `point` is one of the `PLACES` too, in
zone `deck_1`. The pay windows are `sell_l01_s`, `_w`, `_n` and `_e` in `world_index.json`, each at the middle of its
three counter blocks, and the same four on layers 3, 5, 7, 9, 11, 13 and 14 (`sell_l03_s` and so on, 32 in all). The
flat ones on layers 3 to 14 are `specs/pit_pay_windows_l03_l14_flat_clear.json` and `specs/pit_pay_windows_l03_l14_flat.json`,
repacked twelve fills to a line. Layer 14 is the floor ring, so its walks start on the causeway, not on a bridge.
`specs/pit_pay_windows_l13_steps.json` runs between the two and keeps the one stair step in each grand stairway flight that a
layer 13 window's backing would otherwise replace with a full block, so every column of the flights still walks up.
Layers 2, 4, 6, 8, 10 and 12 add four corner booths each, `sell_l02_se` to `sell_l12_ne` (24 more, 56 pay windows in all), each
at the middle block of an L of three counter blocks, from `specs/pit_pay_windows_l02_l12_corner_clear.json` and
`specs/pit_pay_windows_l02_l12_corner.json`. A walk ends on the cell diagonal to the bend of the L.
Each of the 56 also has a region `<name>_booth`, tagged `pay_window` and `sell`, so a use on its gold block or lectern sells and takes the fee too:
two blocks to each side of the marked block along a flat counter, two outward, and from it three up; a corner booth is two outward on both axes.

`farms` maps `farm_wheat`, `farm_carrots` and `farm_potatoes` to `{"set": {file, count, sha256}}`, the keys and shape
RiftalMines reads (riftal-game#2354). A set holds the plants' own positions at y 228, never the farmland under them:
every cell `specs/pit_farm.json` first gives that crop, the positions of the builder's `piece.json`. `check` fails a
plant outside the rim zone, a plant or its farmland on a position of a layer mine, the contested mine, a log rack or
another crop, and `farms` that are not the three crops in that order. The shelf's gate is `points.farm_rim` (0 228 135),
in `world_index.json` too.

`points` names the places a board, a forge, a label or a trail reads: `board_gate_hall`, `board_rim_south`, `forge_gate_hall`,
`forge_rim_south`, `sell_rim`, `rankup_rim`, `farm_rim`, and `gate_hall_west` and `gate_hall_east`, the cell in the middle of each
corridor mouth (x -18 and 18, z 75) where a way from landing 8 turns into the gate hall. With `doorways.portal_lumber` and deck 1's four landings (`landing_1_east`,
`_north`, `_south`, `_west`, under `bridges`) they are the `PLACES` of `designer/pit_index.py`, each tied to a zone in the
index's `zones` (`gate_hall`, `gate_arch_west`, `gate_arch_east`, `rim`, `rim_south`, `deck_1`, `balcony_south_12`; `r` is the same inclusive pit radius). `check` fails a place
the index lacks or puts outside its zone, and fails when the pit build, the structure and the level's own fill steps
together, holds any `minecraft:nether_gold_ore` or `minecraft:deepslate_gold_ore`, the blocks spec 035 gives to minted
ore. An index point is a position, not a block, except the `station_*` points below. `forge_gate_hall` is the anvil
`specs/pit_station_anvil.json` places, and `forge_rim_south` (20 228 126) is the cell in front of the smithy's crafting tables.

The south rim's smithy, pay desk and board (`specs/pit_south_rim.json`) and five more furnaces (`specs/pit_furnaces.json`) give
these points their own block, in world coordinates: `station_crafting_1` to `_3` (19 to 21, 228, 127, the tables riftal-game
protects by that prefix), `station_furnace_smithy_1` to `_6` (19 to 21 at 228 and 229, 130), `station_anvil_smithy`
(24 228 128), `station_furnace_hall_1` to `_3` (20 68 94, 96, 97) and `station_furnace_l12_1` and `_2` (-1 and 1, -12, 53).
RiftalWelcome leads a player to the nearest `station_furnace*` point, so every furnace has one. `board_rim_south` is the middle
of the board's wall, -12 231 130. The smithy points are tied to `rim`, since x 19 to 24 is past the `rim_south` box (x -16 to 16)
but inside the ring; `balcony_south_12` is layer 12's south balcony. `gate_hall_west` and `gate_hall_east` are tied to
`gate_arch_west` and `gate_arch_east`, the corridors' boxes (z 71 to 82, from the terrace's walkway to the hall), since the hall's own box starts at z 82. Name readers:
RiftalWelcome's labels and figures, routes and racks, RiftalRares and RiftalMines' doorways look a point up by name, and
RiftalWelcome and RiftalMines also scan the list by the prefixes `station_furnace` and `station_crafting`, which neither name
has, so no reader is moved by the two. Here, `pit_scan` walks to every point. The pay desk, -18 to -5 at 228 128, is the region
`sell_rim_desk` in `world_index.json`, tagged `sell` and not `pay_window`, so a use anywhere along it sells at full price.

The `rim` zone is the rim ring plus `also`, the boxes of the sites that stand beside it: `farm_gateway`, `farm_shelf` and
`timber_yard`. The farm shelf is built in the first two (world -42 227 129 to 42 246 152, and the gate's
-2 227 132 to 2 233 136); nothing is built in `timber_yard` yet. A place lies in `rim` when it lies wholly in the ring or wholly in one `also` box. Their
bounds are in `specs/pit_index.json` under `rim_sites`, in pit coordinates, and each box starts at the rim floor
(world y 227), whatever height the site's own bounds start at: below the rim the pit's first layer is not safe in a riot.
No plugin reads `zones`; `PitGeometry::zoneAt()` names `rim` for feet at or above the rim floor's standing height (y 228)
and at or beyond layer 1's wall radius, so the two boxes agree with it from y 228 up.

## Scan for faults

`uv run --frozen python -m designer.pit_scan`, run in `designer/`, paints the level from `levels/pit.json` with no server
and scans it only when its `content_sha256` is the one in `levels/pit.lock.json`, the level a release ships. Otherwise it exits 2,
and `--unlocked` scans it anyway. It takes about half a minute and 1.2 GB of memory, prints a summary and writes every finding with
its coordinates to `reports/pit-scan.json` (`--json` names another file). Exit 1 means a finding that no entry accepts.

- `floating`: a group of blocks that touches no other visible block by a side, an edge or a corner.
- `unreachable`: a named place of the index, a bridge end, a pay window or a mine that no player gets to, then every patch of
  floor of 9 blocks or more but the tops of fences, walls and barriers. The walk starts in the first cell of layer 1 and takes the
  steps of `verify.Steps`, as `path_exists` does, with ladders, every door open and falls of up to 22 blocks. It jumps no gap.
- `traps`: cells the walk gets into and no step leads back from, the way in nearest the start listed first.

`designer/pit_scan_accepted.json` lists what is meant to be so: a `reason` and, in `found`, the `key` the JSON file gives each finding
it covers. The key changes with any cell or way in, so a new, grown or moved finding is reported, and a key of nothing fails the scan.
