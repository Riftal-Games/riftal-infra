# Pit index and mine position sets

Written by `python -m designer.pit_index write`, compared by `check`. `pit_index.json` is in world coordinates,
`mine_sets/layer_01.bin` to `layer_13.bin` hold each deck bed's `packed_mud`, `layer_14.bin` the floor ring's and
`contested.bin` the contested cylinder's terracotta, `rack_south.bin`, `rack_west.bin`, `rack_north.bin` and
`rack_east.bin` the upright oak logs of layer 1's four log racks, `farm_wheat.bin`, `farm_carrots.bin` and
`farm_potatoes.bin` the plants of the farm shelf, one bit per cell of the mine's box (format `RPS1`,
spec 026), and `pit.sha256` is the `sha256sum` manifest of all 23. `images/plugins/deliver-pit-index.sh` refuses a boot
when a file differs or is missing, then copies `pit_index.json` and all 22 sets into the data folders of `RiftalMines`, `RiftalRanks`,
`RiftalCells`, `RiftalGangs`, `RiftalRiots`, `RiftalEffects`, `RiftalRares` and `RiftalWelcome`.
`RiftalCustody` gets no file (spec 026, ADR 014 item 4). A transit
flight or balcony is a band box plus `r`, an inclusive range of the pit radius; no transit region holds a bridge
strip. Only the gate, doorway, point and rim site bounds, and the sell and rank-up positions, are in
`specs/pit_index.json`; the flight and balcony bounds (`HALF_BAND`, each terrace's wall radius) are in
`designer/pit_index.py`.

`racks` lists the four racks, south, west, north, east: `name`, `block` (what a refill places), `stand_y` and `set`, the
same shape as `contested.set`. A rack's set is every cell the fills of `specs/pit_prop_racks.json` give that block inside
the box `specs/pit_index.json` declares for it; posts, beams, the stump and lanterns are in no set. Its trail point is
`points.rack_south`, `rack_west`, `rack_north` or `rack_east`. The pay windows are `sell_l01_s`, `_w`, `_n` and `_e` in
`world_index.json`, each at the middle of its three counter blocks.

`farms` is an object keyed by crop, `farm_wheat`, `farm_carrots` and `farm_potatoes`, each `{"set": {file, count, sha256}}`,
which is what RiftalMines reads (riftal-game#2354). A set holds the plants' own positions at y 228, never the farmland
under them, in the box that just holds them: every cell `specs/pit_farm.json` first gives that crop, which are the
positions of the builder's `piece.json`. `specs/pit_index.json` names the spec and each crop's block under `farms`.
`check` fails a plant outside the rim zone, a plant or its farmland that is a position of a layer mine, the contested
mine or another crop, and an index whose `farms` are not the three crops in that order. The shelf's gate is
`points.farm_rim` (world 0 228 135), tied to the `rim` zone, and `farm_rim` in `world_index.json` is the same block.

`points` names the places a board, a forge or a trail reads: `board_gate_hall`, `board_rim_south`, `forge_gate_hall`,
`forge_rim_south`, `sell_rim`, `rankup_rim` and `farm_rim`. With `doorways.portal_lumber` and deck 1's four landings (`landing_1_east`,
`_north`, `_south`, `_west`, under `bridges`) and the four rack points, in zone `deck_1` too, they are the `PLACES` of `designer/pit_index.py`, each tied to a zone in the
index's `zones` (`gate_hall`, `rim`, `rim_south`, `deck_1`; `r` is the same inclusive pit radius). `check` fails a place
the index lacks or puts outside its zone, and fails when the pit build, the structure and the level's own fill steps
together, holds any `minecraft:nether_gold_ore` or `minecraft:deepslate_gold_ore`, the blocks spec 035 gives to minted
ore. An index point is a position, not a block: `forge_gate_hall` is the anvil `specs/pit_station_anvil.json` places,
and `forge_rim_south` is a cell on the south rim with no anvil in it until the build gains one.

The `rim` zone is the rim ring plus `also`, the boxes of the sites that stand beside it: `farm_gateway`, `farm_shelf` and
`timber_yard`. The farm shelf is built in the first two (world -42 227 129 to 42 246 152, and the gate's
-2 227 132 to 2 233 136); nothing is built in `timber_yard` yet. A place lies in `rim` when it lies wholly in the ring or wholly in one `also` box. Their
bounds are in `specs/pit_index.json` under `rim_sites`, in pit coordinates, and each box starts at the rim floor
(world y 227), whatever height the site's own bounds start at: below the rim the pit's first layer is not safe in a riot.
No plugin reads `zones`; `PitGeometry::zoneAt()` names `rim` for feet at or above the rim floor's standing height (y 228)
and at or beyond layer 1's wall radius, so the two boxes agree with it from y 228 up.
