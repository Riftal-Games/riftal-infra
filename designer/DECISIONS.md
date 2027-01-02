# Designer toolkit decisions

Conventions every module follows. Each entry says what and why. The spec is
`docs/specs/001-designer-toolchain.md` in the `riftal-pm` workspace; this file
records the choices it makes so a reader of one module does not have to reopen
it.

## 2026-09-07 Arrays are `blocks[y][z][x]`, int16, one palette per region, air at index 0

The bridge streams a region as runs with x fastest, then z, then y. Indexing
the array `[y][z][x]` means a decoded run reshapes straight into place with no
transpose. int16 leaves room for palettes past 256 entries, which uint8 cannot
hold, while staying half the size of int32 for a 128^3 tile. Air at 0 makes
`numpy.zeros` an empty region and `array.any()` a content test. One palette per
region keeps an index meaning one block inside one array.

## 2026-09-07 Positions in every API are `(x, y, z)`

The game's order, so coordinates copied from a client, a command or the log
paste in unchanged. The array order above is an internal layout that callers
never spell.

## 2026-09-07 `Bounds` are inclusive; `.tiles(128)` splits bigger requests

Block coordinates name blocks, not edges, so both `min` and `max` are blocks
inside the region, as the bridge and the game report them. Tiling to 128 keeps
every request under the bridge's `max_region_edge`, and a failure part-way loses
one tile rather than the whole fetch.

## 2026-09-07 `RLE_ORDER` is one constant in `blocks.py`

The wire order appears in decode, encode and every test that touches a region.
A second spelling of it is a silent transpose that no check catches.

## 2026-09-07 Block classes `AIR SOLID LIQUID PASSABLE DANGER` come from a rule table keyed on base name; unknown is `SOLID`

Every verification check reads the class, not the block name. Defaulting an
unknown block to `SOLID` makes it block a path, so a missing rule shows up as a
failing check instead of a wall the checker walks through.

## 2026-09-07 Builders and `terraform` are pure and return an `EditList`

An `EditList` can be counted, diffed, dry-run and unit tested with no server.
`apply` is the only call that touches the bridge, so a bad spec costs nothing
until someone chooses to apply it.

## 2026-09-07 Every mutating MCP tool snapshots the affected bounds first and pushes a persisted undo entry

An agent-driven edit on a hand-built map must always be reversible. The undo
list is persisted because the MCP server restarts with every Claude Code
session, and an undo that lives only in memory is gone exactly when it is
needed.

## 2026-09-07 Mutating tools are refused unless `server_info.designer` is true; `DESIGNER_READ_ONLY=1` disables them all

The toolkit must never write to a world on any instance other than the design
one, even if a config points it there. The read-only switch is for sessions
that only need to look, so a wrong tool call cannot edit anything.

## 2026-09-07 Data describing the map is committed; `snapshots/` and `reports/` are not

`world_index.json`, `checks.yaml` and `specs/*.json` are the map's source and
are reviewed in pull requests. Snapshots are binary, large and reproducible
from the volume. Reports are per-run output.

## 2026-09-07 Stdio transport; `.mcp.json` carries no secrets

Stdio needs no port and no authentication of its own, so there is nothing to
expose. The token lives in the untracked `.env`, which is what lets `.mcp.json`
be committed in `riftal-pm`.

## 2026-09-07 `world_index.json` is validated on load; worlds are hand-edited in first; a region resolves to its centre; save is sorted

Worlds have no add API. They are written into the file by hand and must exist
before any location or region in them, since an entry in an unlisted world can
be neither fetched nor teleported to. Names match `^[a-z0-9_]+$` and are unique
across locations and regions, and `load` checks all of it because the file is
hand-edited and a hand edit is exactly what the `add_*` checks never see.
`resolve_pos` of a region is its centre block, the upper-middle on an even size
so `Bounds.from_center` round-trips, because `--at <region>` wants the middle
and the min corner may be inside solid ground. `save` sorts keys and lists by
name so a diff is one line per real change.

## 2026-09-07 Only `IDEMPOTENT_OPS` are resent; every attempt gets a fresh id; a timeout is never retried

Reads are idempotent: `ping`, `server_info`, `list_worlds`, `list_entities`,
`tail_log`, `get_job`, `cancel_job`, `get_region`, `get_heightmap` and
`get_light` return the same answer however many times they run, and the region
reads also take one `max_pending_jobs` slot per attempt, which is why the
client backs off between reconnects instead of resending at once. Writes are
not: a `fill` that was sent and never answered may have run, and running it
twice is a second edit and a second undo entry, so the bridge raises
`BridgeConnectionError` with `detail="sent_unconfirmed"` and the caller
decides. Each attempt carries its own request id so a late reply to the first
send can never be taken as the answer to the second. A response timeout is not
retried even on an idempotent op: the server is still working on the request,
so a resend queues the same work behind it and turns one slow read into two.

## 2026-09-07 `call_job` polls `get_job` from 0.25 s growing 1.5x to a 1 s cap; a timeout cancels

A job that finishes in its first tick comes back `done` inline, so no poll is
spent on it. The interval starts short because most region reads settle in a
few ticks, and it caps at one second so a `pregen` running for minutes costs
one request a second rather than a busy loop. On the deadline the job is
cancelled before `JobTimeout` is raised, because a job the client has given up
on would otherwise keep its slot and its pinned chunks for the rest of its run.

## 2026-09-07 The ASCII map ticks on absolute multiples of 16; a downsampled cell is the block mean; `flat` is the share at the modal height

Ticks on chunk edges line up with what a player sees at a chunk border, which
a tick counted from the map's corner does not. A cell wider than a block is
the mean of its non-empty columns, and it is water when at least half of them
are, so a pond survives downsampling and a single wet column does not flood a
cell. `summary` calls a column flat when it sits at the most common height,
which is the number a builder wants: how much of the area is already the
platform it will stand on.

## 2026-09-08 `apply` batches 4096 blocks; `COALESCE_RUN` is 8; the first error stops it and nothing is resent; `Text` has no bounds

The bridge accepts 65536 blocks per `set_blocks` but writes `blocks_per_tick`
50000, so a batch at the cap spans ticks and every one of them needs a poll.
4096 is a twelfth of a tick: the batch settles inline in the tick that
received it, and a batch that goes `sent_unconfirmed` on a dropped
connection is 4096 blocks to inspect and resend by hand, which is cheap,
where a lost 65536 is a real question of what landed. Eight is the run
length at which a `fill` starts paying for itself: a `fill` is its own job
with its own chunk pinning and audit line, while eight `set_blocks` entries
ride in a batch that is being sent anyway, and a shorter run is more often
two neighbouring single blocks than a deliberate line. `apply` stops at the
first `BridgeError` and resends nothing because a write is not idempotent,
so a resend after an unclear failure is a possible second edit, and a later
op may depend on the one that failed; the result carries every job that ran
so the caller knows exactly how far it got, and the undo entry covers the
rest. `Text` changes no block, so it has no bounds, counts for nothing and
lies outside `before()`: the snapshot exists to reverse block changes, and a
text is reversed by `remove_text` with the id its own job returns.

## 2026-09-08 A snapshot is one self-describing `.npz` under `snapshots/<world>/<ts>-<label>.npz`; `diff` remaps by name; `restore` sends only what differs and snapshots first; the manifest is replaced whole; `prune` is never automatic

The file carries its own palette, bounds and a JSON `meta` naming the world,
the timestamp, the label, the toolkit version and `RLE_ORDER`, so a snapshot
found on disk months later still says what it is and `load` can refuse one
written in another axis order. `diff` maps the second region into the first
one's palette by name because an index means one block inside one region and
nothing across two. `restore` fetches the current state and sends only the
cells that differ, coalesced like any edit list, because a full rewrite of a
128^3 box is two million blocks of jobs to reverse a hundred, and it takes a
`restore` snapshot first through `before` so an undo is itself undoable. The
undo manifest is written to a temp file and moved over the old one, so a
crash mid-write leaves the previous manifest rather than half of a new one.
`prune` only runs when called and defaults to a dry run, because the undo
trail is the one thing that makes an agent edit on a hand-built map safe to
try, and deleting it is a choice someone makes on purpose.

## 2026-09-08 `session` is a label; `undo` is global and newest-first; an undo pushes an `op="undo"` entry that `undo` skips unless asked; the manifest has one writer; `prune` keeps 14 days

`session` is written on every entry a stack pushes and is what
`entries(session=...)` filters on, nothing more. `undo` ignores it and walks
every session's entries newest first, because the MCP server restarts with
each Claude Code session and the edits most in need of reversing are the
ones a crashed session left behind, which only the next session can reach.
The `restore` snapshot an undo takes is pushed as an `op="undo"` entry so it
is listed, walkable and pruned like any other; plain `undo` skips those
entries, because two undos must reverse two edits rather than toggle the
newest one back and forth, so undoing an undo is `include_undo=True`, asked
for by name. Push is read-modify-write with ids from `max + 1`, so the
manifest assumes one writer at a time; two concurrent sessions would race,
and the current model runs one. `prune` keeps 14 days because a design
session's edits are reviewed within the week they land and a fortnight
covers a missed one, while snapshots of 128^3 tiles are large enough that an
unbounded default would fill the disk before anyone chose to.

## 2026-09-08 The MCP server caps `MAX_AREA` 256, `MAX_RADIUS` 8, `MAX_LOG_LINES` 200; the bridge and the index are created on first use under one lock; every tool answers an `ok` envelope and never raises

The caps bound what one tool call can put into a model's context. A 256
square is four 128 tiles of heightmap and the largest ASCII map that is still
legible when pasted; radius 8 is a 17^3 inspect, which is 17 slices of 17
rows, about what a reader can hold while comparing layers; 200 log lines is a
boot's worth of output, and anything longer is a file to open, not an answer
to read. The bridge and the index are built lazily so the server starts with
the design instance down and `server_status` can report that rather than the
process dying before the first call, and one lock covers both so two tools
racing at first use share one connection instead of opening two. Every tool
answers `{"ok": True, ...}` or `{"ok": False, "error", "code"}` because an
exception out of a tool reaches the client as a transport error with the
detail lost, and the `code` is what lets the caller tell `not_designer` from
a bad block name without parsing prose.

## 2026-09-08 `DESIGNER_READ_ONLY` is checked before the bridge; `set_blocks` takes 4096 entries per call; the snapshot and its undo entry are written inside `before`; `restore` takes a path or an undo id; the session label is the server's start time

The read-only switch is the one check that must hold with the bridge down, so
it answers first and costs no request; it covers the two lists as well
because a read-only session has no use for what feeds `restore` and `undo`.
4096 is `DEFAULT_BATCH`, so one call is one request and its progress is one
job's progress, and a bigger edit is a fill or a builder. The snapshot is
taken and pushed inside `apply`'s `before` hook so the manifest names the
entry before the first block is sent, and a run that stops at a `BridgeError`
still answers with the entry that covers what landed. An undo id spares the
caller a path it would otherwise copy out of `list_undo`. The session label
is the start time because the MCP server lives exactly one Claude Code
session, so the label groups the entries that session made.

## 2026-09-08 Every MCP tool docstring ends in a `RETURNS:` trailer, a missing one is an error, and `TOOLS.md` is rendered from the registered tools with `--check` run in CI

One description of the return shape, in the code beside the return it names.
A hand-kept copy drifts unseen, and a default for a missing trailer is that copy in disguise.

## 2026-09-08 `path_exists` charges the heuristic at the move rates; a view never caches its stand mask; the default corridor grows 8 in y

A drop costs 0.25 a block and a climb 0.5, so a heuristic that charged 0.5
for every block of height would overestimate a descent and A* could return a
dearer path than exists; the heuristic charges 0.5 when the goal is above and
0.25 when it is below, which is exactly what the cheapest move sequence pays.
`stand_mask` does not depend on the drop limit, so `Region.stand_mask` caches
one array on the root region and `_invalidate` clears it with the classes,
but a `sub` view computes fresh every call: an edit through the parent never
reaches the view's cache, and a stale mask is a path through a block placed a
moment ago. The cache lives in `Region` so its contract is read in one file
beside the classes cache it mirrors. A drop reads
the head cell of the neighbour column before the feet leave the ledge, the
same cell a step up the other way reads, so the graph is symmetric on the
same geometry. The default corridor grows the endpoints' box by `margin` in x
and z but only 8 in y, since two points a check names together rarely sit
more than a few storeys apart and every extra layer is another full plane of
nodes.

## 2026-09-08 `entity_clear` judges the support a player would rest on and passes over a void; `warp_safe` demands solid within `LANDING` 3 below and no ring hole deeper than that; `region_inside` names the corner

`entity_clear` looks past air and passable blocks to the first block that
would hold the player, and fails only when that block is liquid or danger,
because a hitbox over a drop is free and a hitbox over lava is a death. A
column with no support is not an obstruction, so it passes, and `warp_safe`
is the check that refuses it: a warp puts a player at the position with no
control over the fall, so there must be solid ground within three blocks of
the feet, which is at most a two-block fall. The floor ring may be one
deeper, solid within four, which is the three-block fall Bedrock takes
without damage, since a player who steps off the warp onto a hole is
choosing to. The hazard scan covers the floor plane of the ring as well as
feet and head, because a first step onto a lava floor is the same death as
a step into a lava wall, and it runs before the ring rule so lava at floor
level is named as lava whether air or stone lies under it. The rules run
hitbox, landing, hazards, ring so that `detail` always names the first
thing a builder must fix. Cells outside the region are unknown, so
they never offend and never count as solid: a check at the edge of a fetch
fails toward caution on the landing and stays silent on what it cannot see.
`region_inside` reports each corner of the inner box that lies outside the
outer one, because a corner is a coordinate a builder can paste into a
teleport, where "not inside" is not.

## 2026-09-08 `LightRegion` splits the packed palette into two uint8 arrays; `light_ok` checks every cell unless masked and names the darkest twenty; `no_holes` names `HOLES_REPORTED` 50 and accepts only a solid floor

The wire packs `sky << 4 | block` into one integer palette entry so a light
payload rides the same run expansion as a region, and `decode_light` splits it
once on arrival because every check reads one kind of light at a time.
`merge` unions the stale chunk lists into a sorted set, since a chunk on a
tile edge is reported by both tiles and a builder wants to know it once. A
light region carries no block classes, so `light_ok` has no way to tell air
from stone and checks every cell by default; a caller with a region passes
its `passable()` as the mask. The worst cells are sorted by level and then
by position so two runs over the same map name the same cells in the same
order. `no_holes` names up to `HOLES_REPORTED` 50 cells, more than the light
cap because holes come in array order rather than worst first, and a missing
strip shows only when its whole run is listed. It accepts only a solid block as floor, so lava or water under
a walkway is a hole like a missing block is: walkable floor in this codebase
means `SOLID`, which is what `stand_mask` requires, and `warp_safe` is a point
check within a block of a warp, so nothing else scans a whole walkway for a
lava tile. At walkway level anything a player cannot pass through is an
obstruction, liquid and danger included.

## 2026-09-28 `build_stairs`' rows sit at `base`'s own y, `HEADROOM` is 2; `build_platform`'s railing is a bottom slab ring; both register in `BUILDERS`

A stairs row is the tread a player's feet stand one cell above, the same
convention `road.py`'s rising tiles already use, so a row at `base.y + i`
needs only its own cell and the one above cleared for `Region.stand_mask` to
call it standable; that is `HEADROOM`, 2. The support fill under each row
closes the gap down to `base`'s height so a staircase over uneven or hollow
ground never opens over a void, mirroring the embankment `road.py` fills
under a rising tile. `build_platform`'s optional railing is a bottom-half
slab ring one block above the floor, low enough to read as an edge without
blocking the view or the headroom clearance above it. `StairsSpec` carries
no `name` and `build_stairs` marks nothing in the world index, because a
staircase is a passage between two named places, not a place of its own;
`build_platform` keeps `name` and tags its floor `walkway` like every other
builder's floor. Both are registered in
`designer.builders.BUILDERS` under `stairs` and `platform`: the CLI's `build`
command and the MCP `build` tool already dispatch on any name in that
registry, so leaving them out would make two working builders reachable only
from a test file.

## 2026-09-08 `MineSpec.geometry()` is the one source of a mine's bounds; `mine_valid` floods the interior as open and stops at the padding ring

The builder and the check read the same `MineGeometry`, so a wall the builder
places one block off is a named leak, not a disagreement between two copies of
the arithmetic. The flood starts from every interior cell, treated as passable
because a mine ships solid and is hollowed by players; a check on the built box
would otherwise prove nothing. It reaches the padding ring but never passes it,
so `leaks` names the cells beside each hole, which a builder teleports to, not
the whole ring. An even entrance width leans to the upper middle, as in
`Bounds.from_center`, so platform, opening and `resolve_pos` agree on the centre.

## 2026-09-28 `build_plot_grid` fills its whole footprint as road first and rings each plot in `plot_edge`; `build_signage` carries no top-level name

Issue #45's scope split with #93 (`build_perimeter`, `build_room`) to fit the
400-line lane; this closes the plot grid and the signage half only, per the
current issue body, not its unedited historical text that still names
perimeter and room. `checks.yaml` is untouched here for the same reason: the
`region_inside`/`no_holes` line in #45's body describes boundary and walkway
checks that belong with whichever issue actually ships `build_perimeter`.

A plot's interior is left as road, same as the gap around it, because the
plots layout waits for the M5 brainstorm; only the outline is the builder's
job today. Filling the whole grid footprint once and then ringing each plot
is simpler than computing the gap geometry directly, and a `buffer` of at
least one road block between plots keeps every ring off its neighbours', so
plots never touch. `SignageSpec` carries no name of its own, the same
reasoning `StairsSpec` already recorded: a sign is a named place, a batch of
them is not, and `build`'s report path already falls back to `kind` for
exactly this case.

## 2026-09-28 `isometric_png` projects on `half_w = 2*scale, half_h = scale`; canvas is `(nx+nz)*half_w` by `(nx+nz+span)*half_h`; a side face darkens by a fixed factor and is drawn only as deep as the neighbour falls short

A 2:1 dimetric grid puts a column's screen position at
`(ox+(ix-iz)*half_w, oy+(ix+iz)*half_h-(h-lo)*half_h)`; canceling the height
term against the deepest possible drop (bounded by `span = hi-lo`, since no
neighbour falls below the heightmap's own low point) gives an exact bound on
how far any face can reach, which is the height formula above with `oy`
fixed at `half_h*(span+1)` so the highest, nearest column's top vertex lands
on pixel row zero. A missing or empty neighbour, including one past the
heightmap's edge, is scored at `lo`: a cliff into unmapped ground still shows
its full drop rather than vanishing at the boundary. The two faces darken by
different fixed factors, not a computed light angle, so a block reads as
three-dimensional from one flat top colour with no per-column shading pass
to keep in sync with `topdown_png`'s.

## 2026-09-28 The remaining bridge passthroughs skip the snapshot; `load_world`, `create_world`, `pregen` and `run_command` gate on `confirm=True`; entity calls always send `entity_id`

`spawn_npc`, `move_entity`, `remove_entity`, `set_spawn`, `set_text` and `remove_text`
go through `mutating`'s designer gate and read-only switch like every other write, but
call the bridge directly instead of `_apply`: none of them touches a block, so there is
nothing for a snapshot to cover and nothing for `undo` to reverse. The bridge names an
entity by `entity_id` or `npc_id` interchangeably; the toolkit always sends `entity_id`,
since a caller only ever has the `entity_id` `spawn_npc` handed back to give to
`move_entity` or `remove_entity`. `load_world` drops an unsaved change silently,
`create_world` leaves a stray world on disk on a name typo, `pregen` can run for minutes
and write real chunks, and `run_command` is scoped to nothing but itself; each refuses
without `confirm=True`, checked inside the tool after the designer gate rather than in a
second decorator, so `confirm` stays a plain parameter FastMCP can put in the schema.
`save_world` carries no such gate: it only writes back state a player or a prior tool
call already produced. The generated `TOOLS.md` header said a tool answers either the
`Returns` keys or the `ok: false` envelope; `_finish` and `undo` already merge both when
a run stops after the snapshot is pushed, so the header in `tools_doc.py` now says so.

## 2026-09-28 `build_perimeter` walks the rectangle's edge as one ordered path; `build_room` shells and hollows like `build_mine`

Tracing the wall once around the edge, corners visited exactly once, makes
post placement a plain index into that walk rather than four side loops each
skipping its own corners. Fixed `y` or a `Heightmap` is `build_road`'s choice
again; given neither, the builder refuses rather than guessing a height.
`RoomSpec` carries its own `RoomGeometry`, `MineSpec.geometry()`'s convention,
so the opening the builder cuts and the opening a test checks are one
calculation, and its door location sits one step outside the wall so a warp
there does not land a player wedged in the frame. `checks.yaml` is untouched
here for the reason the previous entry gives: `pvp_boundary` and room walkway
coverage waits for a follow-up, since #165 names only plot and sign regions.

## 2026-09-28 `metrics` refreshes `server_info`; `persist_mark`/`persist_verify` split a `persist_check` across a container replacement; `timelapse` frames on bounds, not label

`metrics` forces `refresh=True` rather than reading the cached `server_info`, since the whole
point is a TPS and tick-usage reading taken right before or right after a heavy operation, and
the 30 s TTL other tools rely on would otherwise answer with a stale sample. `persist_mark` and
`persist_verify` are two tools rather than one because the check spans a container being
replaced on the same volume: the MCP server that marks the block is not the one that verifies
it, so the marker (world, position, block) is written to `reports/persist-markers.json`, not
kept in memory, the same reasoning that put the undo manifest on disk. `persist_mark` goes
through `_apply` like `fill`, so the write it makes is snapshotted and undoable like any other.
`timelapse` finds its frames by bounds equality against the named region rather than by which
tool or label produced them, because a mutating tool's own before-mutation snapshot over that
same region is exactly as much a frame as an explicit `snapshot` call naming it; a snapshot
covering some other box, such as a builder's extras, is not. `topdown_png`'s pixel math is
split into `_topdown_image`, shared with `timelapse_png`, so the two renders can never drift out
of shading agreement with each other.

## 2026-09-28 `warp_safe` fails a `pos` outside the region instead of raising

A warp target outside the fetched region is a failed `Check` naming the position
and the region it fell outside of, the same shape every other failure in this
module returns, not a `ValueError` out of `Bounds.local`. The guard itself lives
in `entity_clear`, which `warp_safe` calls first; see the `entity_clear` entry
below (#192). The checks runner (#41) already fences its own call to
`ctx.around` before a check ever sees an unfetched position, so the guard is for
a check called directly, from a test, a script or a future caller that skips the
runner.

## 2026-09-28 `slice_png` and `slice_ascii` colour a `Region` layer, not a `Heightmap`; `side_by_side` composites two finished PNGs, reshading neither

A slice needs the block classes at a fixed `y` and the layer beneath it, neither of which a
`Heightmap` carries, so both new renders take the `Region` a `get_region` job already returns
rather than adding a second fetch shape. An air cell shows the block one layer down scaled by
`SLICE_FLOOR_SHADE = 0.6`, so an open room still reads as a floor plan instead of a flat void;
a liquid cell, air's floor or not, gets the same `WATER_TINT` mix `topdown_png` uses on its top
block, so the two renders never disagree about what water looks like. `slice_png` duplicates
`topdown_png`'s grid, tick and legend drawing rather than sharing it, the same choice already
made between `topdown_png` and `isometric_png`: each PNG render owns its own draw loop, and the
duplication is smaller than the coupling a shared one would add. `slice_ascii` duplicates
`ascii_heightmap`'s marker, tick and gutter layout for the same reason, downsampling by stride
instead of `ascii_heightmap`'s pooled average, because a `BlockClass` is categorical and a mean
of enum values is not a class. `side_by_side` takes two already-rendered PNG paths rather than
two `Heightmap`s or `Region`s: it exists to compare a render someone already made against
another one, typically the same bounds before and after an edit, not to render anything itself.

## 2026-09-28 `designer build --apply` (CLI) writes `reports/<kind>-<name>-extras.json` on the same terms as the MCP `build` tool

`edits.extras["mine_reset"]` is the only place a mine's ore weights per layer, its interior
bounds, floor and reset percent exist; the region meta the index stores does not carry it. The
CLI's `_build` reached feature parity with `mcp_server.build` (#145) for the index and
`mine_valid`, but never wrote the extras report, so a mine built through the CLI, the reviewed,
human path acceptance criterion 3 exercises, had nowhere for `mines/` to read `mine_reset` from
at runtime. The write happens whenever `--apply` sent blocks, keyed the same way the MCP
tool keys it, `<kind>-<name-or-kind>-extras.json`, and happens unconditionally once blocks are
sent, even when index registration then refuses an already-taken name, because the extras
describe what was just built, not whether the index accepted it. `mines/` is meant to read the
report at `reports/mine-<name>-extras.json` once, at world load, and treat it as the mine's
static reset config; it is not re-read per reset, since a changed report means a rebuild, not a
runtime event. `designer build`'s CLI has no `--replace-index` next to `--no-index`: the CLI is
the reviewed path where re-running under a new name is the expected flow, and the MCP tool's
`replace_index` exists for an agent iterating in one session without a human between attempts.

## 2026-09-28 `checks.yaml` covers plot and sign regions with `no_holes` and `entity_clear`, no new check kind

Issue #165, the plot/sign half of the follow-up #45's original text asked for; #169 carries the
pvp_boundary and room half. `no_holes` already checks a flush, walkable footprint over any
region and `entity_clear` already checks a location for an unobstructed hitbox with real support
underneath, the same kinds `mine_a`'s own entries use for its NPC location, so neither a plot's
ring nor a sign's marker needed a new `mine_valid`-style check kind or a change to `checks.py`.
A plot's floor is `no_holes`'s natural fit: `build_plot_grid` leaves the whole footprint solid at
its flush `y` with clear air above, exactly the shape `no_holes` was built to confirm. A sign
carries no block of its own, per `Text`'s own docstring, so the failure `entity_clear` catches is
a marker placed inside solid terrain, invisible and pointless; `warp_safe`'s stricter landing
rule does not apply, since nobody warps to a floating label.

Unlike `mine_a`'s entries, this pair does not read a committed `specs/*.json`: `plot_size:
[7, 7]` and `buffer: 3` are exactly the two values `tuning-numbers.md` lists as open pending
the M5 plots brainstorm (design plan §10), and neither is Nasir's or the brainstorm's to inherit
as already decided just because a checks-coverage PR needed some footprint to test against. The
fixture spec that exercises `no_holes` and `entity_clear` lives inline in
`tests/test_checks_plot_signage.py`, the same way `test_builders_plot_grid.py`'s own `_spec`
picks `[4, 4]`/`2`: arbitrary numbers sized only to give a check something to pass or fail, not a
proposal for what a plot is. Building the plots world stays out of scope until the M5 brainstorm
decides that, same as `build_plot_grid` and `build_signage` shipping in #164 without touching the
live map; `mine_a`'s own entries wait alongside these two for the session that actually builds
them, but only `mine_a`'s spec is real design data.

## 2026-09-28 `restore`'s run detection is vectorised in numpy; a run becomes a `Fill` only past `batch`; `prune` refuses a manifest path outside `SNAPSHOTS_DIR`

Building one `SetBlock` per changed cell in a Python loop before `coalesce` ever ran was
two million iterations for a fully changed 128^3 region. `_restore_ops` finds x-runs
in numpy instead: a sentinel marks the cells `mask` excludes, a boolean diff over the
reshaped array finds where each run starts, and the gaps between starts give every run's
length in one pass, so the Python loop that follows walks runs, not cells. A run becomes
a `Fill` only once its length exceeds `batch`, not at the fixed `COALESCE_RUN` the rest
of the toolkit uses for a typed edit list: a `Fill` always costs one request whatever its
length, while anything up to `batch` rides the same shared `set_blocks` request as every
other row's cells, for free. Under the default `batch` of 4096 and a row capped by
`MAX_EDGE` at 128, that is nearly every restore, which is the fix for QA's measured
16^3 case: 208 per-row fills for 3328 cells that fit one batched request. `prune`
resolves every path it is about to unlink against `SNAPSHOTS_DIR` and refuses the whole
batch, before any file is touched, if one lands outside it, because the manifest is
read back off disk and a hand edit or a bad write is exactly the kind of input `unlink`
must never trust blind.

## 2026-09-28 `entity_clear` fails a `pos` outside the region instead of raising

`entity_clear` fails a `pos` outside the fetched region with a failed `Check` naming
the position and the region, the same detail `warp_safe` reports, instead of raising
`ValueError` out of `Bounds.local`. The guard lives in `entity_clear` alone:
`warp_safe` calls it first and returns its failure unchanged, so one guard covers both
and there is one message to keep in sync. As with #89, the checks runner (#41) already
fences `ctx.around`; this is for a direct caller that skips the runner.

## 2026-09-28 A position in `verify` is the block it falls in, each coordinate floored

`entity_clear`, `warp_safe` and `path_exists` accept fractional positions, a player's
feet as the server reports them, and map each to its block with one helper, `_block`,
which floors every coordinate. Block `n` spans `[n, n + 1)`, so `-0.5` is block `-1`
and `39.5` is block `39`; truncation toward zero would put `-0.5` in block `0`. The
region guard and `Bounds.local` both read the floored position, so a position is either
inside the region and indexed, or outside it and a failed check, never one and then the
other. `coords` and `detail` name the floored block, not the raw position (#233).

## 2026-09-28 A position in the world index is a block, and a fraction is rejected

`world_index` rejects a non-integral coordinate with `ValueError` rather than flooring it
the way `verify` does. Every writer of an index position hands it a block: the
`define_location` and `define_region` tools take `list[int]`, the builders compute
blocks, `world_index.json` holds none, and an `x,y,z` string parses as integers. A
fraction there is a mistake, and flooring it would store a block nobody chose. A whole
float such as `4.0` is accepted, a `bool` is not (#241).

Builder spec coordinates follow the same rule through `designer.coords`: `int_coords`
for a point, a footprint corner or an ore layer's `y_from` and `y_to`, `int_coord` for
a single value such as `y` or `floor_y`. Both share one whole-number check, so a digit
string such as `"4"` is rejected too, and a spec value is a JSON number or it is an
error (#245, #248).

`checks.yaml`'s one block coordinate, `no_holes`'s `floor_y`, is written by hand like a
builder spec and never reported by the server, so it follows the spec rule, not
`verify`'s floor: a fraction fails the check with `floor_y must be an integer` (#251).

Every size and count in a builder spec is a whole number under the same check, through
`whole_int`: a wall thickness, a door or entrance width, height and offset, an exit
path's length and width, a stair `rise`, a road's `width` and `clear_height`, a
perimeter's `height` and `post_every`, a plot grid's `rows`, `cols`, `plot_size` and
`buffer`, a room's or mine's `lights_every`, and a mine's `seed`. `reset_percent` is
one too: the `mines` plugin's `MineDefinition` refuses a non-integer percent, so a
fraction the builder let through would stop the mine loading rather than tune it. The
counts in `checks.yaml`, `margin`, `max_drop` and `min_level`, fail their check the same
way, `<field> must be an integer, got <value>` (#250).

## 2026-09-28 A build validates every index entry before any snapshot, undo entry or edit

Supersedes the sentence in the 2026-09-28 extras report entry that has index registration
refuse an already-taken name after blocks are sent. Both the CLI's `_build` and the MCP `build`
tool call `WorldIndex.preflight` on the builder's locations and regions before the snapshot, the
undo entry and the first edit. It applies the same `_admissible` rule `add_location` and
`add_region` use, a name matching `NAME_RE` in a listed world, refuses a name given twice within
the one build, and returns the names the index already defines, which each caller refuses unless
the MCP tool's `replace_index` is set. QA on #300 saw a spec named `TBox` send 11 writes and push
an undo entry before `_add` refused `TBox_exit`, leaving blocks in the world that no index entry
described (#302). A name given twice is refused even under `replace_index`, since `_add` would
otherwise let the second silently overwrite the first. Validation runs only when the build will
register: a dry run, `register_index=False` or `--no-index` registers nothing, so it checks
nothing. The extras report is still written whenever blocks were sent.

## 2026-09-28 A mine spec's `safe_zone` defaults to true and tags the mine's outer region

`MineSpec` takes an optional `safe_zone`, a JSON `true` or `false`, and `build_mine` tags the
outer region `["mine", "safe_zone"]` when it is true and `["mine"]` when it is false. The
default is true because the design plan makes regular mines safe zones by default (6.1), with
riots as the only PvP, and names the contested mine as the one mine that is always PvP (7.2).
A contested mine's spec sets `safe_zone: false`. Only the outer region carries the tag: the
entrance lies inside it, and the exit platform is walkway outside the mine. A string, a number
or `null` is refused, `safe_zone must be true or false, got <value>`, since `"false"` would
otherwise read as true. The committed `lumber` and `mine_a` specs state `true` explicitly.
RiftalRiots treats a world as safe when any of its regions carries `safe_zone`, so a built
mine's own region is enough. The hand-defined `lumber_safe_zone` region stays in the committed
index until a lumber build is registered there, since nothing else makes the lumber world safe
today. It is named apart from the builder's `lumber` region, so neither overwrites the other
(#295).

## 2026-09-28 `checks.yaml` covers pvp_boundary and room regions; `no_holes` takes an optional `inset`

Issue #169, the other half of #165. A `pvp_boundary` region is checked with `region_inside`
against `contested_walkable`, a region authored into the index by hand the way
`lumber_safe_zone` is, because no builder emits a world's walkable footprint. The boundary's
bounds include its wall height, so that region spans the headroom above the floor as well as
the floor itself. A room's region is its outer shell, walls included, so `no_holes` over the
whole footprint reads every wall cell at walking height as a hole. `inset`, whole and at least
0, shrinks the checked footprint in x and z by that many blocks on each side; set to the room's
`wall_thickness`, it checks the floor inside the walls and nothing else. It defaults to 0, so an
entry without it checks the region's whole footprint. The names are placeholders for the contested
world the M1 map leaves unbuilt, and the fixture specs in `tests/test_checks_perimeter_room.py`
are throwaway sizes, not a layout proposal.

## 2026-09-28 Loading the world index applies the same entry rule as adding to it

`WorldIndex.validate`, which `WorldIndex.load` runs, checks each location and region through
`_admissible`, the rule `add_location`, `add_region` and `preflight` use, so a rule added there
is enforced on load too (#307). Load raises `ValueError` for every refusal: a `KeyError` from
`_admissible` is re-raised as a `ValueError` prefixed with the entry, so an unlisted world reads
`Location 'gate': no such world 'desgin', did you mean 'design'?`, the same hint `add_location`
gives, and a bad name reads `Location 'Gate' must match ^[a-z0-9_]+$`. A `KeyError` with no
message reads `Location 'gate': not admissible`.

## 2026-09-28 A build refusal is one error, dry run or not

Supersedes the sentence in the 2026-09-28 preflight entry that has a dry run check nothing.
Every index refusal a build makes is an error: a bad name, an unlisted world, a name given twice
in the build, and a name the index already defines. The CLI's `designer build` prints
`designer: <reason>` on stderr, prints no report and exits 1 for each; the MCP `build` tool raises,
so it answers `ok: false` with the reason. `WorldIndex.preflight` is read-only, so both run it on a
dry run too, and a dry run refuses exactly what the build would, before the snapshot and the
first edit. On the CLI an index refusal exits 1, and so does every error `main` catches: a
`ConfigError`, a `BridgeError`, and the `KeyError` or `ValueError` of a bad spec. A failed bridge
write and a failing `mine_valid` exit 0 and are read from the report. Only `--no-index` on the CLI, or
`register_index=False` on the tool, skips the check, since neither registers anything, and
`replace_index` lets the tool's taken names through on a dry run as on a build (#308).

## 2026-09-28 `stack.load_service` names volumes the way docker compose 2.40 does

A volume with a `name:` mounts that name; one with `external: true` and no `name:` mounts its
key; any other mounts `<project>_<key>`. The project is `COMPOSE_PROJECT_NAME` if set and
non-empty, refused unless it is lowercase letters, digits, `_` and `-` starting with a letter or
digit, else the interpolated top-level `name:`, else the compose file's directory name; either of
those two is lowercased, every character other than those dropped, and leading `_` and `-`
stripped. Only an absent or literal empty top-level `name:` falls back to the directory. One
that is not a string, or that interpolates or normalizes to empty, raises `StackError`, since
compose refuses it with `name must be a string` or `project name must not be empty`. A volume `name:` that is null or resolves empty raises
`StackError`, since compose refuses a null one with `must be a string` and an empty one with
`invalid volume name or ID: value is empty` (#277).

## 2026-09-29 A `checks.yaml` entry names its zone with an optional `zone:` key

`build_level` runs only the checks whose entry carries `zone: <zone>`, so a check on a world
not yet built cannot block another zone's build (#349). A key on the entry is the smallest
change to the format spec 001 names: `designer checks run` reads every entry as before, the
id ignores `zone`, and no committed entry changes. Guessing the zone from the world a check
reads was rejected because a check that does not resolve has no world, so it would block
every zone or none. Before its checks, the build registers each step's locations and regions
into its own copy of the index through `WorldIndex.register`, the helper the MCP `build` tool
and `designer build` use, replacing any committed entry of the same name because the step is
what ships. The committed `world_index.json` is never written by a level build.

## 2026-09-29 A level build refuses a step that names a committed index entry differently

Instances are delivered the committed `world_index.json`, not the build's copy (ADR 009), so a
step that replaced a committed entry with a differently placed one let the checks and the lock
pass on geometry the delivered index does not carry (#357). A step may name a committed entry
only by reproducing it exactly, compared as whole entries: kind, world, coordinates, yaw,
pitch, tags and meta. Anything else refuses before that step sends an edit, naming the entry
and each field with the step's value and the committed one. Carrying the step's entry into the
lock instead was rejected: the lock would then describe an index no instance receives, and
moving a committed entry stays a change to `world_index.json` a reviewer sees. This supersedes
the replacement described in the entry above.

## 2026-09-29 Block classes follow the core's collision box, and snow and pitcher crop follow their states

A block a player can stand on but not share a cell with is SOLID, so `flower_pot` is SOLID:
its box is 3/8 of a block (`FlowerPot.php:86`), which blocks a hitbox. Blocks with no box are
PASSABLE: `frame`, `glow_frame`, `portal`, every `cave_vines` id, coral plants and fans, and
five names the core does not implement, taken as vanilla (#327). `snow_layer` and
`pitcher_crop` are the blocks whose collision a state changes, so a seeded rule may return a
function of the states, and the flower pot's headroom rule decides both: a PASSABLE feet cell
promises a 1.8-tall hitbox (`Human.php:121`) fits two cells under a ceiling, which leaves 0.2
of a block. The snow box is `height`/8 (`SnowLayer.php:69`), so from `height=2` (0.25) the
snow is SOLID. The pitcher crop box is 3/16 at `growth=0` and 5/16 from `growth=1`
(`PitcherCrop.php:54`); from `growth=3` the lower half is 5/16 and the upper half has no box
(`DoublePitcherCrop.php:54-61`). So a lower half from `growth=1` is SOLID, and `growth=0` and
every upper half are PASSABLE. For snow, a cut at the 0.6 step-up (`Player.php:281`), SOLID only from `height=5`, was rejected: it let
`entity_clear` and `warp_safe` pass a two-high space the hitbox overflows, with the eye inside
the ceiling at `height=4`. `web` stays PASSABLE. A class cannot give a cell a travel cost, and
DANGER would make `path_exists` deny a route a player can take, so pricing a cobweb belongs to
the path search, not to its class, and is riftal-infra#419.

## 2026-09-29 A failed apply and a failing `mine_valid` exit 1 on the CLI

Supersedes the sentence in the 2026-09-28 build refusal entry that has a failed bridge write
and a failing `mine_valid` exit 0. `designer build` and `designer terrain terraform` still print
the whole report on stdout, since the snapshot path in it is what undoes a half-applied edit
list, then print `designer: apply failed: <error>` for `ok: false` and `designer: mine_valid
failed: <detail>` for a failing check on stderr, one line each, and exit 1. A script reads
success from the exit code alone, as it does for every error `main` catches and for `designer
checks run`. A failing `mine_valid` exits 1 on a dry run too, because the dry run exists to say
whether the build is worth sending. A failed apply still registers nothing in the index (#342).

## 2026-09-29 A build that fails `mine_valid` sends nothing

Supersedes the sentence in the entry above that lets `--apply` send the edits of a mine that
fails `mine_valid`. The check runs before the snapshot, so `designer build --apply` stops there:
no snapshot, no edit, no index entry and no extras report. It prints the report and exits 1 as a
dry run does, with `designer: mine_valid failed: <detail>; nothing sent, --no-verify sends it
anyway` on stderr, since a script that read only the exit code could not tell a refused build
from a half-sent one. The MCP `build` tool refuses the same way unless `verify=False`, raising so
it answers `ok: false` with the reason, and its dry run still answers `ok: true` with the failure
under `mine_valid`, since reporting it is what a dry run is for. Sending first and exiting 1
after was rejected: the world and `world_index.json` had then already changed, and a mine that
fails the check is one no alpha player should be able to walk into (#406).

## 2026-09-29 A text-only build is undoable, and its undo removes the text it set

An MCP edit list of floating text alone, which `build(kind="signage")` makes, is sent like any
other: a dry run and an apply both answer `ok: true`, with `bounds` and `snapshot` null because no
block is touched. The apply pushes an undo entry with `path` and `bounds` null and `texts` holding
the ids the bridge answered for each `set_text`, pushed once the texts are set since there is no
before state to take ahead of them. `undo` removes each of those ids with `remove_text`, counting
one the bridge no longer has as removed, so an entry whose text was removed by hand does not block
every older undo behind it. That undo overwrites no block, so it pushes no `undo` entry of its own,
and `restore` refuses the entry by id since it has no snapshot. An id that carried text before the
build is removed, not put back, because the entry records ids and not what they said before.
Leaving text-only builds without undo was rejected, since `undo` is the one promise every mutating
tool makes. Text in an edit list that also touches blocks is not in that list's undo entry, whose
snapshot covers blocks only; no builder mixes the two today (#409, #410).

## 2026-09-29 `designer build --apply` sends through the MCP server's apply and pushes the same undo entries

The CLI's `build --apply` and every MCP mutating tool send through one function,
`snapshot.apply_undoable`, so a text-only build from the CLI sets its text and pushes an undo
entry that removes it, a block build pushes its snapshot as an undo entry, and an empty edit list
is refused with `nothing to do` and exit 1 before anything is sent. The `mine_valid` refusal and
the index preflight still come first. Each CLI invocation labels its entries with its own session,
`cli-<start time>`, because one command is the whole of a CLI session. The CLI has no `undo`
command; the MCP `undo` walks every session's entries, so it reverses a CLI build too. Keeping a
second apply in the CLI was rejected: it is how a signage build came to send nothing from the CLI
while the MCP path sent it (#438).

## 2026-09-29 A level build compares an entry's tags without their order

A step reproduces a committed index entry when its tags are the same list in any order, since
every consumer only tests a tag for membership and `world_index.json` keeps the order it was
given. A repeated tag still counts, so `["mine", "mine"]` does not reproduce `["mine"]`, and a
tag that is not a string refuses the build naming the entry. Dropping duplicates too was
rejected because it would let a committed entry pass whose tags are not the step's list (#362).

## 2026-09-29 A mine's exit-platform lights stop short of its last row

`build_mine` lights the platform's near edge every `lights_every` blocks out from the wall, but
never on its last row, which holds the sell and rankup signs and the spawn. On a 3-wide path the
sell sign sits on the lit edge itself; a wider path has no collision there, and the row is kept
clear all the same so the signs and spawn stand alone at the platform's end. A light that would
fall on the last row moves one block back toward the mine, so a length
that is a multiple of `lights_every` still lights the platform's end; a one-row platform has no
row to spare and gets no light. Moving lights to the far edge was rejected because the rankup sign
sits there on a width-3 path, and refusing a colliding spec was rejected because length 8 with
`lights_every` 4 is a reasonable mine. Mine A and Lumber, length 6 with `lights_every` 4, keep
their one light at 4 (#485).

## 2026-09-29 No region in a contested world carries `safe_zone`

`WorldIndex._admissible` refuses a region tagged `safe_zone` in a world whose role is
`contested`, so `add_region`, `load` and a build's `preflight` all refuse it, a build before its
snapshot and first edit. RiftalRiots treats a whole world as safe once any region in it carries
the tag, and design plan 7.2 keeps the contested mine always PvP. A mine spec's `safe_zone`
defaults to true, so a contested mine's spec that omits it is refused the same as one stating
`true`, which makes `safe_zone: false` the only spec that builds there. The message reads
`region '<name>' carries safe_zone in '<world>', a contested world that is always PvP; a
contested mine's spec sets safe_zone: false`. Locations are not checked, since riots reads only
regions. Refusing in `MineSpec` was rejected because a spec does not know its world's role; the
index does (#313).

## 2026-09-29 A mine's exit path is at least 3 wide

`MineSpec` refuses `exit_path.width` below 3 with `exit_path width must be at least 3 to hold
both signs beside the walking line, got <width>`. `build_mine` walks players down the platform's
centre, puts the sell and rankup signs one block either side of it on the last row, and lights the
platform's low-coordinate edge. At width 1 every light sits on the walking line and the sell and
rankup signs both land off the platform; at width 2 the rankup sign does. Placing signs and lights
per width was rejected because no committed spec is narrower than 3, and a one- or two-wide
platform has no room for two signs beside a clear path anyway. Mine A and Lumber use width 3
and are unchanged (#495).

## 2026-09-29 A mine interior holds only air and its `ores`; a `mines` zone needs its gate

`mine_valid` fails any interior cell that is not air or a block named in `ores`, at no
tolerance whatever `tolerance` is passed, naming up to 20 cells in the detail so
`build_level`'s refusal names them. A block counts as an `ores` key when the bases match and
its states include the key's, since DesignBridge reads a log back as
`minecraft:oak_log[pillar_axis=y]` while `lumber.json` names `minecraft:oak_log`; the
composition rule matches the same way. A name only in `ore_layers` fails, since the refill never
writes it. `build_level` reads `worlds:` from riftal-game's mines `config.yml` before any engine
call and refuses a listed zone with no `mine_valid` of that `zone` on a spec a `mine` step
builds, and every zone when the file is missing or unreadable. It then refuses a chorus flower
outside every `mine` interior in every zone, plots included: the toolkit builds no plots level
that needs one, and reading `custody`'s plots-world name would be a second cross-repo read. The
tests pass the file as `mines_config`, so CI needs no riftal-game checkout (ADR 014 item 7, #550).

## 2026-09-29 `offdisk_clear` reads `scan_items` and fails a saved Human it cannot see into

`offdisk_clear` runs `scan_items` once per world and fails each saved entity ADR 013 item 4
destroys on load: an item, arrow, trident, falling block or painting, by every save name core
registers and by legacy int id. `scan_items` reports a saved entity's id and position only, so a
saved `Human` fails too, since its inventory, armor and offhand are unread, and so does a save id
core does not register, which may be a plugin's `Human` subclass. Markers never save with a chunk,
so they cannot trip it. Tile findings are item 6's, not item 4's, and `build_level`'s own scan
already refuses them. `checks.yaml` holds each M1 zone, `mine_a` to `mine_c` and `lumber`, to it
(ADR 013 item 4, #520).

## 2026-09-30 A container run of the suite goes through `container-test.sh`, which keeps its environment off the checkout

`sh designer/container-test.sh` runs the suite in `python:3.12-alpine`, or the image named by
`DESIGNER_TEST_IMAGE`, which needs python and pip, under any engine taking docker's run flags,
named by `CONTAINER_ENGINE`. It needs a POSIX `sh` and a path the engine can mount, so from
Windows it runs under the WSL distro's docker on the checkout's `/mnt/c` path:
`wsl -d Ubuntu-26.04 -u runner --exec sh /mnt/c/<checkout>/designer/container-test.sh`. `--exec`
runs no shell, so a variable goes through `env`, as in `--exec env DESIGNER_TEST_IMAGE=<image> sh
...`, and Git Bash needs `MSYS_NO_PATHCONV=1` or it rewrites `/mnt/c/...` into its own install
path. `--` in place of `--exec` hands the line to the distro's shell to re-parse
(riftal-pm#293). The project is mounted read-only and
`UV_PROJECT_ENVIRONMENT` puts the environment at `/opt/designer-venv` inside the container. A
container `uv sync` on a writable mount leaves a Linux `.venv` in the checkout, a `lib64` symlink
and a `pyvenv.cfg` whose home is a container interpreter, and Windows `uv run` then stops on
`failed to remove file ...\.venv\lib64: Access is denied` instead of rebuilding it. The read-only
mount makes a run that omits the variable fail on `Read-only file system` rather than leave one.
CI runs the script before its host-side sync. A checkout that already holds such a `.venv` works
from Windows with `UV_PROJECT_ENVIRONMENT` set to a path outside it, until its owner clears it
(#583).

## 2026-09-30 `requests` splits a `set_blocks` batch under `max_line_bytes` and refuses any other op too long for one line

DesignBridge answers a line over `max_line_bytes` (1 MiB) with `BAD_REQUEST` and closes it,
and no op reports its limits, so `MAX_LINE_BYTES` mirrors the default the way `MAX_SET_BLOCKS`
and `MAX_EDGE` do. A `set_blocks` batch closes at `batch` entries or when the next entry would
pass `LINE_BUDGET`, whichever comes first, the way a `Fill` past `MAX_EDGE` is tiled: the line
length of a batch turns on its block names, which the caller does not pick per batch, so
refusing it would make a valid `batch` fail on content. `LINE_BUDGET` keeps 4096 bytes for the
id, op and token. A `Fill`, `Replace` or `Text` whose own request passes it cannot be split and
is refused with `ValueError` before `apply` sends anything, as an out-of-range `batch` is. So
is a `SetBlock` whose entry alone passes it: sent, the bridge would close the connection after
the batches before it had already landed (#572).

## 2026-09-30 An undo whose restore fails still pushes that restore's snapshot

`UndoStack.undo` pushes the snapshot a restore took as an `undo` entry even when the restore
then fails, as `fill` and `restore` already do, and leaves the entry it was undoing unrestored.
The `undo` tool reports that snapshot and its `undo_id`. A restore can fail after writing some
cells, so its snapshot is the only record of what those cells held. Deleting the file was
rejected for that reason; leaving it on disk outside the manifest, as before, left an orphan
`prune` never found (#544).

## 2026-09-30 `build_level` refuses a mines zone whose fragment's `ores` differ from its spec's

`mine_valid` reads the designer spec's `ores`, but RiftalMines refills from the riftal-game
fragment the mines `config.yml` names for the zone. `build_level` reads that fragment beside the
config and refuses the build, before any request, unless every `mine` step's spec has the same
`ores` (names compared canonically, weights as numbers). A fragment it cannot read also refuses.
Until riftal-game#527 lands, riftal-game `main`'s ore lists are behind the specs, so real mine
builds against it refuse; that is the check working, not a reason to relax it (#549).

## 2026-09-30 A mine's `ores` key matches only the state the reset writes

`mine_valid` counts a block under an `ores` key only when the block is in exactly the state
`designer/reset_states.py` gives for its base, and the key names a subset of that state. Any
other state, or a base the table lacks, counts as unnamed even under a key that spells the
block's whole name, such as `oak_log[pillar_axis=x]` or `quartz_ore`. `build_mine` fills
the interior with that same reset state, so a build reads back as a reset mine does. The
table mirrors what RiftalMines' reset places: the block of `StringToItemParser::parse(name)`
(riftal-game `MineResetListener.php`), not what the bridge reads back for a bare id
(riftal-game#256). It lists only the bases the specs and fragments use; a `mine` step naming a
base the table lacks refuses the build before any request, and a test walks every spec and
fragment base. Any entry for a block with states, today only `oak_log` with `pillar_axis=y`,
needs a one-time live check on the designer stack. `MineSpec` refuses two `ores` keys on one
base where one's states are a subset of the other's, since one block would satisfy both. A
lenient match was rejected because it could pass a level the next reset silently changes; the
vendored Bedrock state data was rejected because it marks no state as the default (#561).

## 2026-10-07 `MineSpec` refuses an `ores` key the mine reset cannot resolve

RiftalMines resolves every `ores` key with `StringToItemParser::parse` and throws on null
(riftal-game `MineResetListener.php`). The parser strips `minecraft:`, lowercases, and looks the
rest up among aliases, none of which holds `:`, `[` or `=` (pmmp-core
`src/item/StringToItemParser.php`). So `MineSpec.from_dict` refuses, in `ores` and in every ore
layer, a key with states, such as `oak_log[pillar_axis=x]`, or a namespace other than
`minecraft`, which would otherwise pass every designer check and fail only at the reset.
Whether a bare id is a registered alias is not checked: the designer holds no copy of the alias
list, and `check_reset_states` already refuses a base outside `RESET_STATES`. `build_mine` fills
each cell with its base's reset state alone, since a key brings no states of its own. `mine_valid`
keeps its reading of stated keys for a spec built without `from_dict` (#650).

## 2026-09-30 A fence, wall or closed fence gate floor needs a third clear cell

Fences, walls and closed fence gates are 1.5 blocks tall, so a player standing on one reaches
half a block into the third cell above it. `blocks.is_tall_floor` names them (base ending
`fence` or `_wall`, or a `fence_gate` without `open_bit=true`). `Region.stand_mask` and
`entity_clear` require that third cell to be passable over such a floor. Outside the region,
each keeps its existing rule: `stand_mask` treats the cell as blocked, as it never marks the
top layer standable, and `entity_clear` lets it pass, as it does a head cell (2026-09-08).
Classing these blocks by their box top like snow layers was rejected: they are still SOLID to
stand on; only the headroom changes (#469).

## 2026-10-06 An open fence gate is PASSABLE, a closed one SOLID

An open gate has no collision box (`FenceGate.php:70`), so a player walks through it and falls
through it. `blocks.classify` reads Bedrock's `open_bit` state (`BlockStateNames::OPEN_BIT`) on
any base ending `fence_gate`: `true` is PASSABLE, anything else SOLID, the same test
`is_tall_floor` uses, so a gate with no states stays a 1.5-tall floor. Every class consumer
follows: `stand_mask` and `path_exists` neither stand on an open gate nor are stopped by one,
`entity_clear` looks through it to the floor beneath, `warp_safe` finds no landing in it,
`verify_mine` counts it as an opening, the ASCII class render draws it `,`, and a `ground`
heightmap looks through it. Leaving it SOLID and special-casing `stand_mask` was rejected: it
would still read an open gate in a hitbox as blocked (#675).

## 2026-09-30 Kelp and seagrass are LIQUID

Both always stand in water in Bedrock, but DesignBridge's region read takes each cell from the
chunk's main block layer only (`RegionReadJob`, `Chunk::getBlockStateId`), so the water beneath
them never reaches the toolkit. Classed PASSABLE, a hitbox in kelp read "clear". They are LIQUID,
so `entity_clear` names them `hitbox in liquid` as it does water and `bubble_column`. Reading the
second layer in DesignBridge was rejected here: that is a riftal-game change, and the class is
right for these blocks whatever the bridge sends (#479).

## 2026-10-05 An unmapped block stays SOLID and the safety checks name it

The core loads a block it has no mapping for as `minecraft:info_update`, so the world may hold
kelp, water or anything else where the toolkit reads one block that classes SOLID. `entity_clear`
names it apart from an ordinary wall: `hitbox blocked by a block the core does not map
(minecraft:info_update)`, and `floor is` the same note when it is the support. `warp_safe` refuses
one anywhere in the 3x3x3 it already scans for liquid and danger, since an unmapped block may be
either. An `UNKNOWN` block class was rejected: every check compares against `SOLID`, so a sixth
class would change what every path, hole and mine check counts, where only the reason a designer
reads needed to change (#664).

## 2026-10-06 `path_exists` climbs onto a fence, wall or closed gate only from another one

A jump rises about 1.25 blocks (`Living.php:117`, `jumpVelocity` 0.42) and a walk steps up 0.6
(`Player.php:281`). A step up one cell onto a tall floor (`is_tall_floor`) is a 1.5 climb from an
ordinary floor, so `path_exists` refuses it, and `travel_time` with it: a fence that exists to stop
players does not read as a path over it. From another tall floor the same step is a 1.0 climb,
so it stays open, but the jump lifts the head into the third cell above the feet, which must be
passable, and outside the region counts as blocked as it does in `stand_mask`. A level step onto a
tall floor rises 0.5, under the walk step, and its headroom is the 2026-10-07 entry's (#747). A
step up from a tall floor onto ordinary ground also rises 0.5, so it needs only the two cells any
step up needs; demanding the third would report no path where a player walks (#726).
`Region.on_tall_floor` is the one per-cell reading of the floor height that `stand_mask` and
`path_exists` share. Refusing every step up onto a tall floor was rejected: it would deny a fence
stair a player can climb (#659).

## 2026-10-06 `timelapse` skips an unreadable snapshot and lists it in `skipped`

`timelapse` reads every `*.npz` in the world's snapshot folder, so a single damaged file there
would otherwise fail the strip for every region in that world, including regions the file never
covered. It catches the same `snapshot.UNREADABLE` errors `_load_entry` turns into
`snapshot_unreadable` for `undo`, leaves that file out, and names it in `skipped` with its error
and that code, so the designer sees which file to look at rather than a silently shorter strip.
When nothing readable matches, the refusal counts the skipped files. Catching every exception was
rejected for the reason `_load_entry` gives: a `TypeError` or `AttributeError` is a bug in `load`
and must still surface (#627).

## 2026-10-06 An unmapped block is no floor to stand or land on, and the route over one is named

An unmapped block still classes SOLID (#664), but it holds no one: `Region.stand_mask` leaves the
cell above it unstandable, and `warp_safe` does not count it as a landing. A floor ring cell whose
only landing within `LANDING + 1` is one fails last, as `floor ring lands only on a block the core
does not map (minecraft:info_update)`, naming those blocks; a real hole in the ring still fails
first. When `path_exists` finds no route, it searches again with unmapped floors allowed
(`stand_mask(unmapped_floor=True)`); a route found that way fails as `path only over` the same
note, with `path` that route and `coords` its unmapped floor cells, and `travel_time` reports the
same. A route that walks round an unmapped floor passes. Letting the route through and naming its
cells in `data` was rejected: `entity_clear` already refuses a player standing on one, and a check
that passes reads as walkable to a designer who never opens `data` (#669).

## 2026-10-06 `no_holes` and `mine_valid` name an unmapped floor instead of passing it

An unmapped block classes SOLID (#664), so a walkway, mine floor or exit platform over one passed
both checks. `no_holes` fails it last, after any real hole, as `walkway floor cells are a block the
core does not map (minecraft:info_update)`, with `coords` those floor cells; `data["unmapped"]`
counts them even when a hole fails first. `mine_valid` adds two rules beside the missing ones,
`floor cells are` and `exit platform cells are` the same note, with `floor_unmapped` and
`platform_unmapped` in `data` and their cells in `coords` after the missing cells of the same
surface. Counting them as holes was rejected: a hole is fixed by placing a block, while an
unmapped one needs a look at what the world really holds there, so the designer reads the same
note `entity_clear`, `warp_safe` and `path_exists` give (#667).

## 2026-10-06 `mine_valid` names an unmapped wall block instead of reading it as sealed

The enclosure flood treated an unmapped block as wall, so a hole through the shell plugged by one
passed, although the world may hold water or air there. `mine_valid` fails it as `wall cells are`
the same note, after the undeclared openings, with `wall_unmapped` in `data` and the cells in
`coords` after the undeclared ones. A shell or padding cell counts when it lies on the shell's
surface or when the flood, letting unmapped blocks through, reaches it from the interior; one
sealed inside the wall by mapped solid blocks cannot leak and passes. Interior, entrance, floor
and exit platform cells are left to the rules that already name them, so no cell gets two notes.
Failing every unmapped block anywhere in the padding was rejected: a wall chunk pasted from the
world would fail over a block that can never reach the mine (#741).

## 2026-10-06 `build_level` refuses `ore_layers` on a mine in a zone mines resets

RiftalMines reads only `ores` from a fragment (riftal-game `MineDefinition.php`) and refills the
whole interior from that one flat mix, while `mine_valid` checks the spec's layers band by band.
A layered spec would pass the gate and reset to another composition, so `build_level` refuses,
before any request, a `mine` step whose spec has any `ore_layers` in a zone the mines `config.yml`
lists. An empty list builds. A zone mines does not list keeps its layers, since nothing refills
it. Carrying layers into the fragment was rejected for now: the plugin would need layer support
first, a riftal-game change of its own (#653).

## 2026-10-07 `path_exists` keeps the head's third cell clear on and off a tall floor

A player on a tall floor stands 0.5 higher, so the 1.8 hitbox reaches about 2.3 above the cell the
feet are in, into the third cell up. The hitbox is 0.6 wide and straddles both columns while it
moves, so a level step or a drop off a tall floor needs the third cell of the column it enters
passable, and a level step from ordinary ground onto one needs the third cell above the origin
passable, since the 0.5 walk step lifts the head there before the feet leave. Outside the region
counts as blocked, as in `stand_mask`. A step up follows #659 and #726, which check the head cell
above the origin, and between two tall floors `stand_mask` holds both third cells. Leaving these
moves to `stand_mask` was rejected: it checks only the cell a player ends in, so a fence edge under
a low ceiling read as a path no player can take (#747).

## 2026-10-07 `restore` answers a damaged snapshot with `snapshot_unreadable`

`restore` reads one named snapshot, so a damaged file is the whole answer, not one skipped frame as
in `timelapse`. It catches the same `snapshot.UNREADABLE` errors `_load_entry` catches for `undo`
and raises `SnapshotLoadError`, so the same damage carries the same code whichever tool meets it,
and the refusal comes before anything reaches the bridge. A missing file counts, as it does for
`undo`. An undo id with no entry and a path outside the snapshots directory refuse the reference,
not a file, and keep no code. A `TypeError` or `AttributeError` from `load` is a bug and is not
caught (#626).

## 2026-10-22 The committed index carries `rankup_npc_a`, the entry the mine builder places

RiftalRanks opens a rank-up at a `rankup`-tagged location with a string world and a position of
three integers, and the committed index had none. The committed entry is the one `build_mine`
emits for `specs/mine_a.json` (`[1, 40, 23]`, the standing sign on the exit platform's last row);
`WorldIndex.save` orders entries by name. It is that entry and no other because a level build
refuses a committed entry it does not reproduce exactly (2026-09-29), and
`test_the_rankup_location_is_what_the_mine_builder_places_and_ranks_accepts` fails when the two
drift. A hand-placed position was rejected: any cell the builder does not choose makes the level
build refuse the recipe, so the sign would have to be moved to match the entry or the entry
rewritten to match the sign, and the builder's output is the one place both are already derived
from. The index alone does not put the sign in the dev stack's `mine_a`: that volume holds a
generated level until the `mine_a` recipe is built into it (ADR 009, riftal-infra#319), so a
right-click there hits whatever terrain stands at that cell until then (#1078).

## 2026-10-22 The committed index carries `sell_npc_a`, the sell sign the mine builder places

RiftalEconomy opens the sell shop at every `sell`-tagged location with a non-empty string world and
a position of exactly three integers (`SellLocations`), and the committed index had none. The
committed entry is the one `build_mine` emits for `specs/mine_a.json` (`[-1, 40, 23]`, the sell
sign one block to the low side of the exit platform's centre, beside `rankup_npc_a` on the last
row). It is that entry and no other for the reason `rankup_npc_a` is (2026-10-22 above): a level
build refuses a committed entry it does not reproduce exactly. A sell location for every ranked
mine was rejected: only `mine_a` carries a rank-up and the dev stack's first sell step is Mine A's,
and each further entry is one more cell the level builds must reproduce. The index alone does not
put the sign in the dev stack's `mine_a`, which holds a generated level until the recipe is built
into it (ADR 009, riftal-infra#319); until then a right-click at that cell opens the shop on
whatever block stands there (#1087).

## 2026-10-26 `StairsSpec` takes a `headroom`, the base row is cleared with it, and `path_exists` takes a `world`

A stair's near half is half a block high and its back half a full block, so a body stepping up a row
still overlaps the column behind it. The whole-block path search needs that column's third cell clear
as well, and a walked staircase wants it. `HEADROOM` stays 2, the figure `plot_grid.clearance` builds
on; `StairsSpec.headroom` defaults to it, and lumber's two legs set 3. The base row is cleared to the same height, since the first
step off the lane's end or the previous leg leaves from it. A rejected alternative was raising `HEADROOM`
itself, which would also have raised every plot's clearance. Lumber's stairs lie outside the hashed
`bounds`, so `content_sha256` cannot see a leg that ends under the ground: `checks.yaml`'s
`lumber_spawn_to_surface` walks the built terrain from `lumber_spawn` to a cell on seed 23's plateau.
Its end is a coordinate, which resolves to the default world unless the check names a `world`, so
`path_exists` and `travel_time` read an optional `world` that places coordinate ends in it and refuses a
named end in another. The search treats a stair as a full block and opens a one-block climb as a move.
A last tread at y 63 would top out at 64.0 against the grass top at 65.0, a 1.0-block step: over the
0.6 walk step and under the 1.25-block jump. `tests/test_lumber_access.py` pins the exit tread at y 64,
so the exit is flush and needs no jump.

## 2026-10-31 `RESET_STATES` carries the six crops at max age

RiftalMines resolves an `ores` key through `MineBlock::resolve`, which reads it as a Bedrock block id
before `StringToItemParser`, so `minecraft:wheat` is the crop, and `MineResetListener.php` sets every
`Crops` block to `getMaxAge()`. A bare crop id reads back at `growth=0`, which `mine_valid` counts as
a stray, and `FarmFloorListener` cancels growth in mine worlds, so a farm built from bare ids would stay
at age 0 until its first reset. `RESET_STATES` lists `wheat`, `carrots`, `potatoes` and
`beetroot` at `growth=7`, and `melon_stem` and `pumpkin_stem` at `growth=7` with `facing_direction=0`.
The live check on the designer stack, on the core image pinned by `images/core-image.sha`, set each crop
as the reset does and read it back through `get_region`; the bridge refuses a stem written with
`growth` alone, `Property "facing_direction" is missing`. The farmland under the row is the
`build_mine` floor, which matches the farmland `MineRefillTask.php` writes (#1347).

## 2026-10-31 The committed index carries `lumber_spawn`, lumber's arrival at the stairway foot

A client arriving in lumber by the level's own spawn lands at 256 55 256, a flooded cave about 360
blocks from the yard, and RiftalCustody refuses every break outside the mine interior. The committed
entry is the one `build_mine` emits for `specs/lumber.json` (`[0, 40, 16]`, facing north up the
stairway the `stairs` steps climb), committed through `WorldIndex.add_location` and saved, so the
level build reproduces it exactly and `lumber_spawn_to_surface` already walks from it. RiftalMines'
join teleport takes the location name from its `join_teleport.location` setting and has no lumber
route of its own, so the name is the builder's, as `mine_a_spawn` is Mine A's. Setting the built
level's own spawn was rejected: the lock does not cover it, and the index, the one file every
plugin reads, would still hold no lumber arrival (#1355).

## 2026-11-04 `mine_a` is sited on seed 23 and climbs from its spawn by two stairs legs

On seed 20260907 the ground over `mine_a` is open ocean at y 62, so its exit lane ended in stone under
the seabed and a join teleport to `mine_a_spawn` sealed a client underground (#1394). Seed 23, lumber's,
is grass at y 63 to 65 across the whole yard and beyond. `mine_a`'s `world_index.json` entry and recipe
take it; its mine spec keeps its own `seed` field, which seeds the ore roll and not the terrain.

Two `stairs` steps climb 13 rows south from the lane's last cell `(0, 39, 23)` and 11 rows east, to a
last tread at y 63, flush with the grass top at `(11, 36)`. A tread one cell higher would stand 1.0
above that grass. They are one block wide, unlike lumber's: a stairs step clears its base row to its
whole width, and the lane's last row holds the sell and rank-up signs at x -1 and 1, which a three-wide
base row erased. `tests/test_mine_a_access.py` pins the signs. The legs lie in the chunks `pregen`
populates around the recipe box.

`bounds` stays the mine's own box. Widening it to z 23, to put the exit platform in `content_sha256`,
reaches the stone beside the lane, which is natural terrain: two builds of the same recipe on one engine
differed in 29 cells (dirt and gravel pockets at x 16 to 17, z 19 to 23, y 47 to 51) and so in the hash.
The platform and the stairs are outside it, so `mine_a_spawn_to_surface` (`path_exists`,
`zone: mine_a`) walks the built terrain from the spawn to `(13, 64, 36)`. The two `travel_time` checks
and `warp_safe` carry `zone: mine_a` and gate the build too, as do `entity_clear` on `sell_npc_a` and
`rankup_npc_a`: the mine builder carves the whole exit platform to head height, so the cells beside the
lane that hold the signs are open and not stone (#1395).

## 2026-11-05 `mine_b` takes `mine_a`'s siting, and `mine_c` waits on its ore name

`mine_b` has the same geometry as `mine_a`, so on seed 23 it takes the same two legs from `(0, 39, 23)`
and `(0, 52, 36)` and the same surface goal `(13, 64, 36)`. Its recipe, `mine_b_spawn_to_surface` and
`entity_clear` on its two signs mirror `mine_a`'s, and `tests/test_mine_a_access.py` runs over both. That
file also reads `warp_safe` at the spawn on a region with the stairs built, so the ring row at z 24 holds
the first tread and not the stone a mine-only box ends in front of (#1407).

`mine_c` has no recipe yet. Its mine spec names lapis by the Bedrock id `minecraft:lapis_ore`, its
RiftalMines fragment by the item alias `minecraft:lapis_lazuli_ore`, and the ore gate refuses the build
on that difference. The fragment is riftal-game#560's to correct, and a build with the fragment edited
only for this run would gate nothing. `mine_c`'s index seed stays 20260907 until its level builds.

## 2026-11-10 `mine_c` takes `mine_a`'s siting once its fragment names `minecraft:lapis_ore`

riftal-game#560 corrected the RiftalMines `mine_c` fragment to the Bedrock id `minecraft:lapis_ore`, so the
ore gate passes the unedited spec and the build runs against the fragment on riftal-game `main`. `mine_c`
has the geometry of `mine_a` and `mine_b`, so it takes the same recipe on seed 23, the same two legs from
`(0, 39, 23)` and `(0, 52, 36)` and the same surface goal `(13, 64, 36)`, and its index seed moves to 23 with
it. `mine_c_spawn_to_surface` and `entity_clear` on `sell_npc_c` and `rankup_npc_c` mirror `mine_b`'s, and
`tests/test_mine_a_access.py` runs over all three mines (#1412).

## 2026-11-13 `quarry` and `farm` take lumber's yard on seed 23, and `farm` stands one row higher

RiftalMines' `quarry` fragment is a 17 by 17 box from y 40 to 50 with `floor_y` 40 and the farm's is the
single row y 41 over `floor_y` 40, which are lumber's footprint and height. Both build on lumber's recipe
box, `(-10, 38, -10)` to `(10, 52, 10)`, its seed 23, and its two three-wide stairs legs, so the exit
lane ends at `(0, 40, 16)` and the legs reach the plateau `lumber_spawn_to_surface` already walks to,
`(14, 65, 30)`. `quarry`'s ores are cobblestone and andesite, as the fragment has them. `farm`'s spec sets
`floor_y` 41: a crop mine's reset row is its bottom interior row and its `mine_reset` fragment names the
farmland under it, so 41 gives the fragment's `floor_y` 40 and row y 41, and the farmland the builder
writes at y 40 is the row `MineRefillTask.php` rewrites. Its exit platform is then y 40 and
`farm_spawn` `(0, 41, 16)`, one above `quarry_spawn` `(0, 40, 16)`, so `farm`'s first leg starts from
`(0, 40, 16)`, its second from `(0, 54, 30)` with a rise of 10, and its last tread is y 64 like lumber's.
Both index seeds move to 23 with the recipes, and `tests/test_lumber_fragment.py` reads all three
fragments from riftal-game. Each commits the outer region the mine builder emits for its spec, tagged
`safe_zone`, since riots makes a level safe only through a tagged region (riftal-infra#1693).

The dev stack's `instance` seeds both from `riftal_smoke_level_quarry` and `riftal_smoke_level_farm`
and its RiftalMines `worlds` lists them. Its `travel` destinations name `quarry_spawn` and `farm_spawn`
too (#1502); riftal-game#1852's `/quarry` and `/farm` commands read the same two spawn names (#1454).

## 2026-11-27 `pit_matches_handoff` accepts twenty defects of the pinned hand-off, each by its exact text (#1506)

The check reads the whole recipe box once, the region `content_sha256` already needs, and runs the eleven
checks of the pit plan's 4.4 against `cells.json`, `routes.json`, `census.json` and the source cut again by
`convert`. Every expected count comes from those files; the plan's own figures are asserted against them in
`tests/test_pit_handoff.py`, so a changed pin shows there first. The real build read back 0 mismatches over
46,567,062 cells and the plan's counts for checks 2 to 6, 10 and 11, but the hand-off disagrees with its own
structure in three places the plan's "all" and "111 of 111" do not allow:

- Seventeen of 111 ladders. Fourteen layer 1 ladders end one block under the rim walkway that `y_to` names, so
  their top block is stone. The ladder at x 86 z 84 has only its top five blocks, the layer 11 ladder at x 43
  z 42 only its top six, and the layer 13 ladder at x -38 z -30 has iron bars in the middle.
- The `gate_outside` warp, `0 -1 162` local. The forecourt under it is the studio's natural terrain, which the
  structure does not carry, so there is no block to stand on in a void level. The leg `gate_outside` to
  `gate_hall` starts there and fails for the same reason.
- The south stairway's layer 13 flight. Two steps have 2 and 3 free cells above them where every other south
  flight has 4, and `path_exists` needs the cell above the next step clear.

`specs/pit_handoff_deviations.json` lists each by the exact text the check prints, with the reason. A listed
text is counted under `accepted_deviations` in the lock and does not fail the build. A listed text the check no
longer finds fails it, and a defect of the same ladder that reads differently, say one more missing block, is
not the listed text and fails. So the list can only shrink toward a fixed hand-off. The builder fixes these
(plan section 14.1) and the pins and the list are refreshed together.

## 2026-12-01 The plots level is a bedrock floor under the generator, and `plot_grid_valid` gates its two regions (#352)

Spec 017 puts the plots level's bounds at the grid's 63 x 63 chunks, but terrain the generator populates differs
between two builds of one seed, so a hash over its surface would never reproduce. The recipe's bounds are the
bottom layer, y -64, which one `fill_box` of bedrock writes in full, so `content_sha256` covers a floor the build
owns and says nothing of the terrain above it. `plots_grid` and `plots_edge` are committed index entries and no
step builds them. `plot_grid_valid` reads both from the built index and fails on a second region of either tag in
the level, a box that is not whole chunks, not square or even-sided, a grid outside its edge on x or z, and a
middle chunk that differs. Y is not compared, because the plots plugin ignores it.

## 2026-12-01 The committed index holds the builder's `lumber` region, not a hand-defined yard (#312)

The committed index carries `lumber`, the region `build_mine` emits for `specs/lumber.json`: the outer box
`-10,38,-10` to `10,52,10`, tags `mine` and `safe_zone`, meta `reset_percent` 60. It replaces
`lumber_safe_zone`, whose box was wider than the mine. A level build refuses a committed entry it does not
reproduce exactly, so a test holds the committed entry to the builder's output. RiftalRiots makes a world
safe from any region of it tagged `safe_zone` and reads the tag and the world, never the name or the box, so
the smaller box changes no riot. No check names the box.

## 2026-12-01 The plots gate stands above the recipe's bounds, and `plot_gate_valid` owns the gate (#1524)

Spec 032. The recipe's `arch` step runs after the bedrock floor and writes the gate column, y 50 to 77 over the
sea bed at x 56..72, z -12..6, well above the bounds' y -64. The bounds stay the floor plane. A box that held the
column too would span the generator's terrain, which differs between two builds of one seed (the entry above), so
`content_sha256` could never be reproduced. The gate is held instead by its spec and the `mine_stone` palette in
the lock's `inputs`, and by the zone's checks: `warp_safe` at `prison_gate`, `path_exists` from it into the opening,
`offdisk_clear` and `plot_gate_valid`. The pregen margin covers the column, because it lies inside the grid's chunks.

`plot_gate_valid` reads the gate and nothing else. `plot_grid_valid` already
refuses a grid or edge that is not whole chunks, square, odd-sided, nested and concentric, and a second region of
either tag, so the gate check takes those as valid. It refuses a `plot_gate` region that is not the only one, meets
a reserved cell square (the maths of riftal-game's `PlotGrid`), meets a `pvp_zone`, leaves the edge or lacks
`prison_gate`. Both run on every plots build.

The seed puts open water five blocks deep at the gate's site, so the pad stands one block over the sea surface
(`floor_y` 63) on the sea bed. A change of seed or site moves `specs/plots_gate.json` and nothing else.

The pit's forecourt floor (`specs/pit_forecourt.json`) replaces air only. The read-back (check 01) takes it as
`additions` and expects its block where the source has air, which closes the two deviations the `gate_outside`
warp needed.

## 2026-12-11 `build-level` refuses a `plots` level holding a refused state, by the bridge's `scan_refused` (#1341)

ADR 036 item 3.1. `level.scan_refused` runs after `scan_items` and before the chorus rule and `after_stop`, for the
zones in `REFUSED_STATE_ZONES` (`plots`), so a refusal writes no lock.
The toolkit holds no list of states or classes: DesignBridge asks `lib`'s `AtRest`, and the refusal quotes each
finding's position, state and class, uncapped. It must walk the chunk count `scan_items` returned, since a walk that
read another level proves nothing. The lock gains no key, so a build that passes reproduces the committed lock's form.

The fake bridge's `scan_refused` classes a block by a short table of names, which stands for `lib` in the tests only.
What `AtRest` refuses is `lib`'s own PHPUnit and, for the shipped level, a run against the real op.

## 2026-12-13 The pit's stair tops are stairs, and `path_exists` takes `jump: false` (riftal-infra#1720)

The pinned source ends every flight in a full block. `specs/pit_steps_clear.json` and `specs/pit_steps.json` put the
flight's own stair there, on all 56 flights, plus the one weathered full block in each of two flights.
With `jump: false` a step up is open only when the two facing sides differ by at most half a block: onto a bottom
slab or a stair's low side, from a full block. A stair's corner shapes are not modelled. Full-block obstacles that a
route walks round stay as the source has them.

## 2026-12-13 The first-layer landings open, and the mine flights end in stairs (riftal-infra#1724)

A wall block draws a block high and stops a player at one and a half, so a landing's side wall towards its stairwell
reads as something to step over and holds them. `specs/pit_ways_clear.json` and `specs/pit_ways.json` take two blocks
of that wall out on each of the four first-layer landings.

The same specs put a flight's own stair over its full-block top step on all eight flights of each deck and the four
floor ring flights that climb to the wall walkway. Where the middle lane's step is the source's flush light, the light
moves one block on. The ring's other four flights end among its mine blocks, and stay: a stair there would take cells
out of the layer 14 set.

## 2026-12-16 The pinned pit structure has no block letters over the tower (riftal-infra#1839)

The logo cube replaces the RIFTAL GAMES block letters (riftal-infra#1837). `rift_prison_bedrock.mcstructure.gz` turns
34,248 blocks to air, all at ring distance 37 or more from the axis, and changes nothing else: its 5,731 block entities
are the same. `pins.json`, `census.json` and `levels/pit.lock.json` follow from it, and no recipe or spec changes, so the
pit checks and their counts are the ones the lock already held. The recipe keeps its bounds, up to y 318, and the content hash
covers them. The hand-off's own structure is the file at the commit
before this one. A host that already runs the pit takes the new level only by `deploy/LEVEL-REPLACE.md`.

## 2027-01-02 `plot_land_valid` reads the built plots level for dry land, and the starter plots must be walked to (riftal-infra#1961)

The seed 20260907 puts a lake at the middle of the plots level: the gate stands in it and 18 of the 81 starter chunks are more
than a quarter water. The terrain the generator populates differs between two builds of one seed, so the check reads the built
level, as one `get_heightmap` over the whole grid with its top blocks, sixty-four jobs of 128 columns, and never the seed.

The gate is judged by the columns round its pad, within `margin`, and the row of blocks the pad's fill rests on, since the
pad's own blocks replace the terrain under it. Plots 0 to 48 must have no water, lava or ice on top of their starter chunk and a
walk from `prison_gate` must reach one of its ground columns; plots 49 to 80 may be a quarter wet. The reserve squares may
hold water, which section 10 item 4 of the design plan values as geography.

`path_exists` does not fit at this size. It searches one pair over a fetched 3D region, inside the two ends grown by `margin`
and y by 8, and stops at 200,000 nodes, so 81 walks would be 81 fetches and searches, and a route round a lake wider than the
margin would read as no route. The check floods the heightmap once instead, 1,016,064 columns in under a tenth of a second.
A column is ground unless its top is a leaf, log, wood, cactus, fire or magma, because the top of a tree says nothing of the
ground under it; a step rises by one or falls by `max_drop`, one in `checks.yaml`, since breaking and placing are closed at
launch and a fall of two could not be climbed back.

The order and the starter chunk of each plot are `designer/plot_cells.py`, a port of `PlotGrid::offset` held to the vectors of
its `PlotGridTest`; `plot_gate_valid` takes its spacing and its reserved squares from the same class.

## 2027-01-02 The plots seed is 53603787391, plot 52 is raised on a causeway, and every plot must be walked to (riftal-infra#1961)

The seed 53603787391 has dry ground for the gate and for plots 0 to 48, and every outer starter but one is at most a quarter
water. Plot 52's starter chunk, chunk (21, -28), is 256 columns of open water over a bed at y 58 to 60, and the nearest
land is 33 blocks south. No seed of the ones surveyed met the whole bar. Plot 52 is raised rather than left out because the claim
code hands out plots in the spiral order of section 10 item 8, and a skip list would break that order: the 53rd claimant would
otherwise be given a lake. Its reserve squares stay water, which is geography.

`specs/plots_raise.json` is a second `fill_box` step, after the bedrock floor and before the arch. Its four fills put dirt to
y 62 and grass at y 63 on the starter chunk, x 336..351, z -448..-433, and on a strip four blocks wide, x 336..339, z -432..-400,
the length of the water between the chunk and ground at z -399, which is y 63 in every build of the seed. The bed under the
strip is y 53 to 61, so the body runs from y 53. The last block of the strip is level with the shore and the shore's next
row is one higher, so no step is over one. Every fill replaces `minecraft:air`, `minecraft:water` and `minecraft:flowing_water`
only, a list the fill step takes for `replace`, so a tree, a leaf, the sea bed and the gate are never overwritten. The blocks are
natural and drop nothing, so the pad creates no item. A strip four wide is the most one step can do: a shorter route does not
exist on any side, and a shore that is a block or two uneven is not worth a second step.

Terrain differs between two builds of one seed, and what moves is small. Ground height, water and the ground block are the same in
all eight chunk orders the survey built; trees, grass and ores are not. A tree on a plot's only way in can wall it off: plot 14
was sealed in one of the eight orders. The answer is a fresh build of the same seed and recipe, never a looser check and never a
different seed. Three builds in a row that fail mean the odds are not one in eight, and the question goes to the steward.

`plot_land_valid` now requires a walk on land from `prison_gate` to a ground column of every starter chunk, 0 to 80, and not only
0 to 48, since the wilderness is closed to breaking and placing at launch and an owner of a plot that trees or water wall in
could not leave it. Without the causeway the check fails plot 52 in all eight layouts, and with it seven pass and the eighth fails
on plot 14 alone. A block that only lies on water, or is waterlogged where it grows, counts as wet: lily pad, frog spawn,
mangrove roots, sea pickle and coral, since the bridge reads the main block layer and the water under them never arrives.

A seed change touches more than the recipe. In this repository: `levels/plots.json`, the `plots` entry of `world_index.json`,
`levels/plots.lock.json` by a relock, `specs/plots_raise.json`, `tests/test_plot_gate.py`, `tests/test_plots_level.py` and
`tests/test_world_index.py`, which pinned 20260907 for every level outside `LEVEL_ZONES` and the pit, plots included. The gate and
its spec do not move while the site is dry, and `DECISIONS.md` above is wrong that a site change moves the spec alone: it also moves
`prison_gate` and `plots_gate` in the index, `checks.yaml`, `pit/pit_index.json` and `pit/pit.sha256`, which the `plots_exit` doorway
comes from, and so `levels/pit.lock.json`. In riftal-pm, five rig fixtures hold the old seed and nothing compares them with this
index: `devtools/rigs/fixtures/delivered/world_index.json`, `delivered/world_index_pit.json`,
`mines/quarry-farm-earn-travel-index.json`, `ranks/full-loop-index.json` and `ranks/zone-travel-index.json`. riftal-game has no plots
seed outside its test fixtures, and `ranks/tests/fixtures/world_index.json` holds 20260907 entries that were not read one by one.

The lock's `content_sha256` covers the bedrock floor at y -64 alone, so the new seed and the raise do not change it. What changes is
the lock's `seed`, its `inputs` (the recipe and `plots_raise.json`), `size_bytes` and `toolkit_commit`, and the level's tree in the
image.
