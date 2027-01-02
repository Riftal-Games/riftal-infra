# Zone levels

A zone level is built, never committed (riftal-pm ADR 009). This directory holds, per
zone, the recipe that builds it and the lock that names what was built. Both are
read and written by `designer/level.py`.

## Recipe, `<zone>.json`

```json
{
  "generator": "normal",
  "seed": 23,
  "bounds": {"min": [-10, 38, -10], "max": [10, 52, 10]},
  "steps": [
    {"build": "mine", "spec": "specs/lumber.json", "palette": "mine_stone"},
    {"build": "stairs", "spec": "specs/lumber_access_south.json", "palette": "mine_stone"},
    {"build": "stairs", "spec": "specs/lumber_access_east.json", "palette": "mine_stone"}
  ]
}
```

- The file name is the zone. It matches `^[a-z0-9_]+$` and never contains `world`,
  `player` or `backup`, which are refused before any engine call.
- `generator` and `seed` are authoritative. `seed` must be a JSON integer: `7.0`,
  `"7"` and `true` are refused. The zone's `worlds` entry in `world_index.json` must
  exist and agree, or the build fails before any engine call.
- `bounds` is the box that must exist as chunks, and the box `content_sha256` covers.
  Terrain the generator populates (grass, ore pockets, dirt) differs between two builds
  of one seed, so `bounds` holds only cells a step overwrites. A step may write outside
  it, within the populated chunks `pregen` makes (`pregen_bounds`), and the lock's
  `inputs` hash names it.
- `steps` run in order. `build` is a builder in `designer.builders.BUILDERS`, `spec` a
  committed file relative to `designer/`, `palette` a name in `palettes.json`. Every
  step's spec must name the zone as its `world`. An unknown builder or palette, or a
  spec naming another world, refuses the build before any engine call.
- Each step's locations and regions are registered into the build's own copy of
  `world_index.json` before the checks run. The committed file is never written. A
  step may name a committed entry only by reproducing it exactly: a name whose kind,
  world, coordinates, tags or other fields differ refuses the build before that step
  writes anything, naming the entry and each field. Tag order does not count, a repeated
  tag does, and a tag that is not a string refuses. Two steps naming one entry refuse.
- A check belongs to a zone when its `checks.yaml` entry carries `zone: <zone>`. The
  build runs only those, and needs at least one. Each must resolve against the built
  index, read the zone's world and pass. A check with no `zone` never gates a build.
- `content_sha256` does not cover stairs written outside `bounds`, so lumber's
  `lumber_spawn_to_surface`, `mine_a_spawn_to_surface`, `mine_b_spawn_to_surface`,
  `mine_c_spawn_to_surface`, `quarry_spawn_to_surface` and `farm_spawn_to_surface`
  (`path_exists`, `world` the zone) walk the built terrain from the spawn to a
  cell on the exit's ground and fail the build when a leg ends short of it.
- A zone listed under `worlds:` in riftal-game `mines/resources/config.yml` is built
  only when `checks.yaml` has a `mine_valid` with its `zone` on a spec one of the
  recipe's `mine` steps builds (ADR 014 item 7). The file is read from
  `$RIFTAL_GAME_DIR`, else the `riftal-game` checkout beside this repository;
  `build_level(mines_config=...)` takes another path. With it absent or unreadable
  every zone is refused. Both refusals come before any engine call.
- After the checks, a chorus flower anywhere in `bounds` outside every `mine` step's
  interior refuses the build: a projectile breaks one with no cancellable event.
- A step `{"build": "structure", "spec": "specs/<name>.json"}` has no palette. Its spec
  names a pinned source (`source` folder, `file`), the `origin` the source's local
  coordinates are added to, the source's `min_corner` in those local coordinates, and
  `substitutes`, a map from a block name to the block name written in place of every state
  of it. Before the server boots the toolkit cuts the source into 16^3 cell files on the
  world's 16 grid, not the source's, under a folder the server mounts read-only at
  `/structures` (`designer level build --structures`, default a temporary folder). A cell
  of air is not written. The only block entity a cell file carries is a bed's colour; every
  other tile and every item field is dropped (hard rule 1). The build runs `load_structure`
  once per batch of cells whose box stays within `max_region_edge`, after `pregen`. The
  source's uncompressed sha256 must equal `structure_sha256` in its `pins.json`, which is
  also hashed into `inputs`. The pit's origin `0 66 0` is the pit's centre at ground level,
  so its minimum corner, `-184 -63 -184`, is where the recipe's bounds start.
- A step `{"build": "fill_box", "spec": "specs/<name>.json"}` has no palette. Its spec
  (`world`, `bounds`, `block`) is one fill, written in order. The pit's `pit_bedrock.json`
  fills y -64, one below the recipe's bounds, so `content_sha256` does not cover it. A spec
  with `replace` (a block name) writes `block` only over that block, so `pit_forecourt.json`
  floors the forecourt without touching what the source built there. A spec may hold `fills`,
  a list of `{bounds, block}` under one `world` and `replace`, instead of `bounds` and `block`;
  the fills are written in list order, so with `replace` of air the first to reach a cell keeps
  it. The pit's `pit_courtyard_*.json` steps wall, floor and name the forecourt this way, and
  `pit_clear.json` writes air with no `replace`, over the rock and the cut-off steps the source
  leaves there. `pit_matches_handoff` takes those as `removals`, expected empty before any
  `additions` apply, and the additions in the order the recipe writes them, except that
  `pit_south_rim.json` is listed just before `pit_wayfinding.json`: its clear empties the three
  cells of the wayfinding post that it then rebuilds, and the first addition listed keeps a cell. An addition
  replaces air, so `pit_wayfinding.json` swaps a floor block for the sell or rank-up block
  only after `pit_wayfinding_clear.json` removes it. Those four cells are the `sell` and
  `rankup` locations of `world_index.json`; the game reads the position, not the block.
  `pit_steps_clear.json` and `pit_steps.json` work the same way on the top step of every stairway
  flight, where the source has a full block: a stair goes in, so the flight is walked up with no
  jump. `pit_ways_clear.json` and `pit_ways.json` do the same for the top step of the mine
  flights that end on fixed ground, and open the side of each first-layer landing towards its
  stairwell. The `pit_walk_*` checks hold these routes to that with `jump: false`.
  `pit_rim_edge_fix.json` only adds solid blocks over air, so no player steps off the prison or into a
  pocket they cannot leave: bars in the corner towers' lower windows, stone and copper beside mine 1
  and two stones by mine 8's south stair. It has no clear spec and is an `additions` entry alone.
  `pit_rim_wall_gaps_clear.json` and `pit_rim_wall_gaps.json` follow it: 24 `stone_brick_wall` pieces on the
  four diagonal corners of the rim road, where the wall along its inner edge is missing posts and a player stepped
  through onto a ledge one block wide that no step leads back from. Each continues the line, an isolated post
  touching the next only at a corner as the pieces there do. Three of them land beside a piece the source wrote
  with no arm toward them, and the source never writes two pieces side by side unjoined, so the clear empties those
  three and the spec writes each pair joined. `designer.pit_road.pockets` is the rule `tests/test_pit_rim_road.py`
  holds the painted recipe to: from the road, the cells at feet y 228 joined to the south stairs' top on the
  flat, no step lands in a place that no steps lead back from but by a fall over 3 blocks. A drop from the corner
  towers' upper floors begins off the road and is not looked at.
  `pit_farm_clear.json` and `pit_farm.json`, the builder's files (the second repacked to three
  fills a line), hang the farm shelf on the south wall's outside and cut its gate through the
  parapet; the pit index's `farms` sets are the plants that spec places.
  `pit_south_rim_clear.json`, `pit_south_rim.json` and `pit_furnaces.json`, the builder's files
  repacked to three fills a line, follow it: the south rim's market, pay desk, board, rank spire
  and smithy, then five furnaces in the gate hall and on layer 12's south balcony. The index's
  `station_*` points stand on them, and `world_index.json`'s `sell_rim_desk` is the desk.
  `pit_south_rim.json` differs from the builder's file in three fills, the food stall's plain
  pumpkins, which face south here because the core keeps no direction for a plain pumpkin and
  always saves it as south.
  `pit_south_wall_closure.json` and `pit_rim_crane_fences.json` follow the furnaces and, like the rim edge fix,
  are `additions` entries alone: nine stone bricks at x -42 that continue the farm's end wall above
  its top, so a jump from the south stalls cannot clear it, and 24 dark oak fences on the feet of the
  crane huts, six boxes of four that close the gaps a player could jump out through.
  `pit_tower_parapets.json`, an `additions` entry alone, follows them: 168 `iron_bars` at the top of six corner towers, one in
  each gap between the merlons of the parapet, joined to the merlon on each side. Through those gaps a player dropped from the
  tower onto the wall below and walked its top to the rock outside the prison, 368 cells from which a step leads out; the two
  towers on the gate side are closed by barriers and are not written. `designer.pit_road.leaks` is the rule
  `tests/test_pit_tower_parapets.py` holds the painted recipe to: walking from the rim road, with the gate's tunnel, barbican and
  forecourt never entered, no step, drop or sprint jump lands past the rim's outer radius and under its floor.
  `pit_stair_post_caps.json`, an `additions` entry alone, follows it: 26 blocks, one on top of the post (a fence or a wall, once
  with a lantern on it) at the foot of a short flight of stairs on layers 3, 4, 6, 10 and 12. A player stepped down from the
  flight onto the post's top and no step led back up. Each cap is the block of the flight's own mass (polished andesite, deepslate
  or blackstone) and the cell above it is the new floor, a step from the flight.
  `tests/test_pit_stair_post_caps.py` holds the painted recipe to `pit_scan`'s own traps: 26 before, none after, and the cells a
  player reaches differ by exactly the 26 and the 26 above them.
  `pit_mine1_clear.json` and `pit_mine1.json` follow the pay booths: lamps in the fixed floor and pillars of
  mines 1 to 3, a shored mouth over each stair into mine 1, a coal heap and an ore tub beside each
  bridge, and half steps out of the contested mine. The clear empties the 489 solid cells the piece
  replaces. No cell of either is in a mine set, so the lamps and the ore blocks cannot be broken.
  `pit_guide_line_l01_clear.json` and `pit_guide_line_l01.json`, the builder's files (repacked to
  twelve fills a line), run last of the fill steps: a pale strip of polished diorite with a
  shroomlight every few blocks, flush in layer 1's walkway at y 207, turning in at each bridge to an
  arrow. The clear empties exactly the 1,055 cells the line then fills.
- A step `{"build": "arch", "spec": "specs/<name>.json", "palette": "<name>"}` paves a
  rectangle, clears air above it and stands an arch in it: two piers and a lintel round an
  opening walked along z, a location `stand` in front of it facing away, and a region tagged
  `plot_gate` that holds the whole column grown by `margin` (at least 3). The column lies
  above the plots recipe's `bounds`, so `content_sha256` does not cover it; the spec and the
  palette are hashed into `inputs`, and the gate's checks read it.
- A step `{"build": "fill_sets", "spec": "specs/<name>.json"}` has no palette and runs
  after the zone's checks, since they read the placeholder it replaces. Its spec (`world`,
  `sets`, `manifest`, `layers`, `from`, `block`) names a folder of `mine_sets/layer_NN.bin`
  and the `sha256sum` manifest in it. For each layer listed it replaces `from` with
  `block` in the set's box, refusing a set the manifest does not vouch for, a set position
  not holding `from`, and any `from` in the box that the set lacks. The manifest is hashed
  into `inputs`, and `content_sha256` covers the level after the fill. The pit lists
  layers 4, 5 and 7 to 14, so layers 1 to 3 and 6 keep their placeholder for `mines` to fill.
  Layer 6 is left out because its mix holds stone: `mines` treats stone as a placeholder only
  where a mix has none, so a stone-filled layer 6 would read as already filled.
- A `plot_gate_valid` check (`world`, `location`, `max_plot_side_chunks`, `border_chunks`) reads
  the index alone and takes `plot_grid_valid`'s grid and edge as valid. It refuses a `plot_gate`
  region that is not the only one of its tag in the world, meets the reserved square of any cell
  the grid holds, meets a region tagged `pvp_zone` (or with `meta.role` `pvp_zone`), leaves the
  edge or lacks `location`, naming each.
- A `plot_land_valid` check (`world`, `grid`, `location`, `spec` the gate's arch spec, `max_plot_side_chunks`,
  `border_chunks`, `dry_plots`, `max_water_percent`, optional `max_drop`) reads the built level, never the seed. It
  fetches the whole grid as one heightmap with its top blocks, plus the row of blocks under the pad's fill, and
  holds the order and the starter chunk of each plot to riftal-game's `PlotGrid` through `designer/plot_cells.py`.
  It refuses a level unless the gate's pad has no water, lava or ice within `margin` columns of it or under its
  fill, plots `0` to `dry_plots - 1` have none on top of their starter chunk, no later plot's starter chunk is more
  than `max_water_percent` wet, and a walk from `location` reaches at least one ground column of every plot's
  starter chunk. A plot the walk cannot reach turns the build red, so a missing causeway does. Block names that
  only lie on water or hold it (lily pad, frog spawn, mangrove roots, sea pickle, coral) count as wet. A
  column is judged by its top block: a leaf, log or wood block, and cactus, fire or magma, is in the way and
  is not ground, since a heightmap cannot see the ground under a tree; everything else is ground. A step in the
  four directions is open when the feet rise by at most one or fall by at most `max_drop`, which `checks.yaml` sets to
  one because the wilderness is closed to breaking and placing and a fall of two could not be climbed back.
  `path_exists` cannot do this at this size: it searches one pair of points over a fetched 3D region, inside a
  corridor of the two ends grown by `margin` and y by 8, and stops at `max_nodes`. The failure names each plot with
  its chunk and its counts, and the gate with its counts.
- A `pit_matches_handoff` check (`world`, `spec` the structure spec, optional `deviations`
  `additions`, the `fill_box` specs with `replace` of air whose block the read-back expects, and
  `removals`, the ones that write air over everything, which it expects empty)
  reads the whole of `bounds` once, the same region `content_sha256` hashes, and runs the
  thirteen checks of the pit plan's section 4.4 against the hand-off's `cells.json`,
  `routes.json` and `census.json` and the source cut again by `convert`: the read-back
  against the source cell by cell (01), `packed_mud` in each deck's bed box and the floor
  ring's (02) and nowhere else (03, which leaves out the `packed_mud` an `additions` fill places itself, as the farm shelf does),
  the contested cylinder's terracotta (04), every
  cell's blocks and gray bed (05), the census totals of iron door halves, chests and
  beds (06), each ladder (07), a solid block under and two air blocks at every stair
  landing, warp and bridge end (08), `path_exists` along the south stairway, from the
  gate, from terraces 1 to 3 to their decks and from the pit floor to the hall (09), the
  positions INTEGRATION.md quotes (10), no liquid the source lacks (11), every
  placeholder at the radius of its own centre, the tower axis or the pit axis (12), and
  each of the 52 bridges walked from its tower end to a terrace end inside its landing's
  box (13). A failure names the cell or position. A bed's colour is not in the read-back, so 05 reads it from the cell files.
  `deviations` is a file of `{"<check>": {"<exact problem text>": "<why>"}}`: a problem
  whose text is listed is counted under `accepted_deviations` and does not fail the
  build, and a listed text that is no longer found fails it. `specs/pit_handoff_deviations.json`
  lists what the pinned hand-off itself gets wrong.

- The `plots` recipe has three steps. A `fill_box` of bedrock covers its whole bounds, which are
  one block high at y -64 and as wide as `plots_grid` and `plots_edge`, chunks -31 to 31. The
  natural terrain above is the generator's, never committed and never hashed, so the lock
  names a square a build can reproduce. A second `fill_box`, `specs/plots_raise.json`, raises
  plot 52's starter chunk out of its lake and lays a four block wide causeway from it to the
  shore with dirt and grass; its fills replace air and water only, so a tree or the gate is
  never overwritten. It lies above the bounds, so `content_sha256` does not cover it and the
  spec's hash is in the lock's `inputs`. The `arch` step then builds the gate at the prison's
  door, above those bounds. The recipe adds no chest, and `scan_items` must find nothing. Its
  zone checks are `plot_gate_valid`, `plot_land_valid` and `plot_grid_valid` (`grid`, `edge`):
  the plots plugin reads each region by its tag in the level, so the check fails unless
  `plots_grid` (`plot_grid`) and `plots_edge` (`world_edge`) are the only regions of
  their tag in the level, each whole chunks, square and an odd number of chunks a side,
  the grid inside the edge on x and z with the edge's middle chunk. Y is ignored.
- After `scan_items`, a `plots` build calls DesignBridge's `scan_refused` (ADR 036 item 3.1)
  and refuses the level if it holds a state at rest by no definition of ADR 036 item 2, at any
  position of any chunk the provider holds, since no chunk is claimed at build. Tolerance is
  zero, and the refusal names every position with its state and the class `lib` reports.
  The toolkit keeps no list of states: DesignBridge asks `lib`'s `AtRest`. The call must walk
  as many chunks as `scan_items` did. Only the zones in `level.REFUSED_STATE_ZONES` are checked,
  and the check adds nothing to the lock, so a refusal leaves the previous lock untouched.

## Lock, `<zone>.lock.json`

| Key | Meaning |
|---|---|
| `zone`, `generator`, `seed`, `bounds` | Copied from the recipe |
| `core_image` | Config digest (`sha256:<hex>` of the image's config blob) of the `local-pocketmine-mp` the build ran on, the same on every engine |
| `designbridge_commit`, `toolkit_commit` | Commits of the DesignBridge source and this toolkit |
| `inputs` | sha256 of the recipe, each step's spec, and each palette as `palette:<name>` |
| `chunks` | Chunks `scan_items` walked: every chunk the saved level holds |
| `size_bytes` | Uncompressed size of the saved level folder |
| `content_sha256` | Block states in `bounds`, then `design_npcs.json` and `design_texts.json` when present |
| `counts` | Only when a zone check reports counts: each such check's id, then each of its numbered checks with what it measured |
| `structure` | Only with a `structure` step: `structure_sha256` of the source, the number of `cells` written and `cells_sha256` over their positions and file hashes, the `substitutes` map and how many blocks of each name it replaced (`substituted`), and the count of each block entity type dropped (`dropped_block_entities`) |

`chunks` and `size_bytes` count more than the recipe bounds. They include the boot
spawn area around (256, 256), the one-chunk margin `pregen` populates around the
bounds, and the ring two chunks out: populating a margin chunk writes into its
neighbours, so that ring is generated and saved but never populated. `content_sha256`
covers only `bounds`, so neither the spawn area nor the margin changes it.

A lock is written only when every stage passed. A scan finding, a failed check or a
failed step leaves the previous lock untouched.

## Build, `designer level build <zone>`

Runs under `DESIGNER_RUNTIME` (`wslc` or `docker`). Two volumes, both caches:

- `riftal_smoke_levelbuild_<zone>` is the work volume. It holds the server's whole `/data`
  tree and is recreated by every build. One container of that name boots on it and
  publishes only the bridge, on `127.0.0.1:19144`; under the docker fallback, run it
  inside the distro.
- `riftal_smoke_level_<zone>` is the output volume. Its root is the level folder itself
  with `level-manifest.json` at that root, which is what an instance mounts read-only at
  `/etc/riftal/levels/<zone>`.

Either volume is refused, naming every container that mounts it, before anything is
removed. The output volume is checked before the server boots, so a mounted one costs no
build.

After the lock the build writes `worlds/<zone>/level-manifest.json` on the work volume:
the lock's `content_sha256` and a `tree_sha256` that is, in the level folder, the sha256 of
`find . -type f ! -path ./level-manifest.json -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum`.
It then creates the output volume fresh and copies the contents of the work volume's
`worlds/<zone>/` into its root, in the core image with plain named-volume mounts. The
copy runs as uid 1000, so every file is readable by it. Last it tars the output volume,
recomputes the tree hash and fails unless it equals the manifest's, so a stray file at the
root fails the build and not a later instance boot. An output volume without a manifest
was not fully built.
