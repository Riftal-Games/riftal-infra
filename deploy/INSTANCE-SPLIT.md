# Instance split

Moving one zone's level from the instance that serves it onto a second instance
that runs the same image tag, against the one shared MySQL. This is the
procedure behind `/add-instance` (`../.claude/skills/add-instance/SKILL.md`) in
its pre-proxy form: no WaterdogPE, so no proxy step and no player join. The
proxy arrives with the first split that players must reach
(`../docs/decision-log.md`, 2026-09-12), and its steps stay in `/add-instance`.

**Rehearsal status: PARTIAL.** Steps marked Observed ran on staging, the dev
machine, on 2026-12-01 and their output is quoted. Steps marked Not run have
nothing behind them: they are a plan, not a result. riftal-infra#1526 stays open
until every Not run step has been run and recorded here.

Running the moving steps is the operator's. They write under a level folder, and
the guard denied the first agent command that did, on a `riftal_smoke_` volume the
run had created itself. Nothing was rephrased to get past it.

## Variables

```sh
IMAGE=riftal/pocketmine-mp:<the one tag every instance runs>
ZONE=pit
SRC=<instance_id that serves ZONE now>      # alpha on the launch topology
DST=<new instance_id, short, stable, never reused>
SRC_VOL=<the volume mounted at /data in SRC>
DST_VOL=<a new volume, never the container layer>
```

The tag is the same for `SRC` and `DST`: `instances/<id>/image` names it for each,
and `docker inspect -f '{{.Config.Image}}'` on both containers prints it. Mixed
tags behind one database are a schema mismatch waiting to happen.

## Preconditions

Those of `/add-instance`: a backup set of the database and every volume, verified
restorable, the announced window, and a `DST` that no instance has used. The
split adds nothing to the database (riftal-pm ADR 009, Instance-split impact): the
zone's level folder is the only thing that moves, and `DST` shares `SRC`'s MySQL.

## 1. Draft both definitions

Create `instances/$DST/image` (one line, `$IMAGE`) and `instances/$DST/instance.env`
with `INSTANCE_ID=$DST`, `RIFTAL_LEVEL_ZONES=$ZONE` and a `POCKETMINE_ARGS` with
exactly one `--level-name=$ZONE`. Edit `instances/$SRC/instance.env` so
`RIFTAL_LEVEL_ZONES` drops `$ZONE` and `--level-name` names a zone that stays. Do not
commit yet. Check the pair:

```sh
bash deploy/instance-levels-check.sh
```

It must print `INSTANCE LEVELS OK` and the zones. Two definitions that both list
`$ZONE`, which is the state between drafting `DST` and editing `SRC`, are refused.

Observed, on scratch definitions, `JQ_BIN` set to the host's `jq`, against
`designer/levels` at `c80c2ad`:

```text
one definition, lumber and pit:    INSTANCE LEVELS OK: 1 instance definition(s) read, 2 built zone(s): lumber pit   exit 0
split-a lumber, split-b pit:       INSTANCE LEVELS OK: 2 instance definition(s) read, 2 built zone(s): lumber pit   exit 0
split-a lumber pit, split-b pit:   INSTANCE LEVELS REFUSED: split-b: zone pit is also listed by split-a, and two instances never list the same zone   exit 1
```

The third line is the check failing on the one mistake that matters here.

## 2. Stop writes at the source

Stop `SRC` with `stop` on its console, never a kill: PocketMine saves and unloads
the levels on that path. The proof is the log and the exit code, since `docker stop`
exits 0 even when it had to kill the container.

```sh
docker logs --since "$T0" "$SRC" 2>&1 | grep -E 'Unloading world|Stopping other threads'
docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$SRC"
```

Observed, `echo stop | wslc attach <container>` on a container started `-d -i`,
from the pinned core image, one level loaded:

```text
[21:18:35.501] [Server thread/INFO]: [CONSOLE: Stopping the server]
[21:18:35.551] [Server thread/INFO]: Unloading world "pit"
[21:18:35.557] [Server thread/INFO]: Stopping other threads
"ExitCode": 0, "Status": "exited"
```

If `SRC` holds more than one level and the full release roster, the log carries an
`Unloading world` line per level its plugins loaded. Read them all.

## 3. Move the level, verify it, freeze the source copy

Not run.

One throwaway container mounts both volumes and moves nothing it cannot prove. It
hashes the source tree before touching anything, runs the comparison once against
the empty destination to show it can fail, copies, compares again, and only then
renames the source folder. The source is renamed, never deleted: it is the
rollback.

```sh
docker run --rm -m 1g --cpus 1 --user 0 --entrypoint bash \
  -v "$SRC_VOL":/src -v "$DST_VOL":/dst -e ZONE "$IMAGE" -c '
set -euo pipefail
treehash() { (cd "$1" && find . -type f -printf "%P\0" | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d" " -f1); }
stats() { echo "files=$(find "$1" -type f | wc -l) bytes=$(find "$1" -type f -printf "%s\n" | awk "{s+=\$1} END{print s+0}")"; }
[ -d "/src/worlds/$ZONE" ] || { echo "no /src/worlds/$ZONE"; exit 1; }
[ ! -e "/dst/worlds/$ZONE" ] || { echo "/dst/worlds/$ZONE already exists"; exit 1; }
want="$(treehash "/src/worlds/$ZONE")"
mkdir -p /dst/worlds
[ "$(treehash /dst/worlds)" != "$want" ] || { echo "the check cannot fail"; exit 1; }
cp -a "/src/worlds/$ZONE" "/dst/worlds/$ZONE"
got="$(treehash "/dst/worlds/$ZONE")"
echo "src $want $(stats "/src/worlds/$ZONE")"
echo "dst $got $(stats "/dst/worlds/$ZONE")"
[ "$got" = "$want" ] || { echo "COPY DIFFERS"; exit 1; }
chown -R 1000:1000 /dst
mv -T "/src/worlds/$ZONE" "/src/worlds/$ZONE.frozen"
echo "MOVED $ZONE"'
```

`1000:1000` is the image's `pocketmine` user (`id` in the pinned core image prints
`uid=1000(pocketmine) gid=1000(pocketmine)`). The pass is a `MOVED` line with equal `src` and
`dst` hashes, file counts and byte counts. Anything else, and `SRC`'s folder is
untouched. Core loads no level named `$ZONE.frozen`, and `seed-levels.sh` seeds only the
zones its list names.

The level lands on `DST_VOL` before `$ZONE` is in any running instance's list there.
The other order seeds a pristine level for the listed zone and hides the real one
(ADR 009 item 5). `DST` is started with no `/etc/riftal/levels` mount, so a missing
copy stops the boot at `seed-levels.sh`, which names the zone, instead of
seeding (that script's header; this refusal was not run).

## 4. Start the new instance

Not run.

From the same image tag, with `--env-file instances/$DST/instance.env`, `DST_VOL` at
`/data`, `riftal-capture:/capture:ro`, the shared network and the database
passwords `instance.env` leaves out, from the operator's env file. Publish nothing
until a route exists (see Players, below). No instance with `--xbox-auth=false`
publishes off `127.0.0.1`.

Pass: the log reaches `Done (`, prepares `$ZONE`, logs no
`[.../CRITICAL]`, `[.../EMERGENCY]`, `[.../ALERT]` or `[.../ERROR]` line
(`../images/loads-check.sh` reads one boot log), and `seed-levels:` reports
`$ZONE present at /data/worlds/$ZONE; nothing seeded`, not `seeded at`
(that line's text is from `seed-levels.sh`; it was not run on a moved level). Then compare
the file list of `/data/worlds/$ZONE` with the list `MOVED` hashed: every file the
copy held is still there. The server rewrites `level.dat` and the `db/` files on
save, so compare names, not hashes, once it has run.

## 5. Restart the source without the zone

Not run.

Start `SRC` from the same tag with its edited `instance.env`. Pass: its log does not
prepare `$ZONE`, `ls /data/worlds` on `SRC` shows `$ZONE.frozen` and no `$ZONE`, and
`seed-levels:` names only the zones that remain. Both lists together are the
whole of the original: `$ZONE` on `DST`, the rest on `SRC`.

## 6. Shared state

Not run.

- `migrations/run-migrations.sh` has run against the database before `DST` booted,
  with `RIFTAL_DB_PASSWORD_<NAME>` for every login `DST` loads
  (`../migrations/README.md`). It takes `GET_LOCK('riftal_schema_migrations')`, so
  two instances booting together cannot both migrate.
- Both instances reach the same server: `SELECT @@server_uuid` from each
  instance's container, and a row written from one is read from the other. The core
  image has `mysqli`, so a one-line `php -r` run with `docker exec` is enough. No
  instance gets the root password: use a login of its own.
- A row `DST` writes carries `INSTANCE_ID=$DST`, and rows `SRC` wrote for the zone
  are still there with `$SRC` on them. A split moves no row.

## 7. Cut over

Not run. After step 6 holds and the window's checks (`/add-instance` step 5, minus
the proxy lines) pass:

1. Commit the two `instances/` definitions in one commit, so no commit holds a zone
   in two lists. CI runs `instance-levels-check.sh` on it.
2. Add `DST` to `production/compose.yaml` as a service of its own: same image tag,
   `env_file: ../../instances/$DST/instance.env`, `DST_VOL` as an `external: true`
   volume, `riftal-capture:/capture:ro`, no `ports:` (`check_port_policy.py
   --production` holds the compose to the policy), and `mem_limit` and `cpus` as
   `instance` has them. Mount `DST_VOL` read-only in the `backup` service too, as
   `/worlds/<volume>`, wherever that service is defined, so `backup.sh` captures it
   (`README.md`, What one run produces).
3. Record the split in `../docs/decision-log.md`, with whatever this document got
   wrong.
4. `$ZONE.frozen` on `SRC_VOL` stays through one full peak. Deleting it is Nasir's.

## Rollback

Before cut-over, `DST` is a container with no state worth keeping. Stop it and
remove it, rename `$ZONE.frozen` back to `$ZONE` on `SRC_VOL`, put `$ZONE` back in
`instances/$SRC/instance.env`, discard the `instances/$DST` draft, and start `SRC`.
Nothing in the database moved, so nothing there is undone. `restore.sh` is the
fallback and restores the whole set, every volume and the database
(`README.md`, Restore).

After cut-over, players have written to `DST_VOL`, and moving back is this
procedure with the roles swapped.

## Players

A split a player can reach needs a route to `DST`. Before the proxy
(riftal-infra#2) the launch compose publishes one instance and nothing else, and
`/add-instance` step 3 is where the second route is made. The rehearsal here moves a
level and its state and starts no client, so it says nothing about a join, a
transfer between instances or the XUID on the new one.

## What the 2026-12-01 run covered

Staging was `wslc` on the dev machine, the core image
`local-pocketmine-mp:971d10b927eb280461ada08af5c07de3150c2e6b` (`../images/core-image.sha`),
no game plugins, the dev stack's `riftal-mysql` container (`mysql:8`, 8.4.13) on
network `riftal-dev` with a throwaway schema and login, and one `riftal_smoke_`
volume. No port was published.

Observed:

- The definition check, step 1, with its refusal.
- The boot of the source with `RIFTAL_LEVEL_ZONES=lumber pit` and
  `--level-name=pit`, through the real `seed-levels.sh` (passed in byte for byte
  from `../images/plugins/seed-levels.sh`) on an empty volume:

  ```text
  seed-levels: lumber seeded at /data/worlds/lumber content_sha256=db2cab3f...c3de tree_sha256=5bb10469...c968
  seed-levels: pit seeded at /data/worlds/pit content_sha256=93fb1b7b8abc4ce422a70a72e84b6576ec6e34948975345143720e1f292f6e16 tree_sha256=f0929ac4...b4f9
  [21:17:23.589] [Server thread/INFO]: Preparing world "pit"
  [21:17:23.897] [Server thread/INFO]: Done (0.956s)! For help, type "help" or "?"
  ```

  The pit's `content_sha256` is the one `../designer/levels/pit.lock.json` holds.
  Core prepares only its default level; any other zone is loaded by a plugin, so a
  core-only boot shows one `Preparing world` line, and `lumber` was seeded onto the
  volume but not loaded.
- The clean stop, step 2.
- The schema and login created, and dropped; the volume and container removed;
  `riftal-mysql` stopped again, as found.

Not run: steps 3 to 7, which is every step that moves the level, starts the second
instance, restarts the first without the zone or touches the shared database from
an instance. The database proof was not started. The two instances were never up at
the same time: the run was held to two containers at once, MySQL and one
instance. Nothing here proves the roster of
release plugins survives the move: the rehearsal ran none.
