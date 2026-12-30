# Rollout notes

Ordering constraints that the fixed rollout order in `../CLAUDE.md`
(migrations, then instances one at a time, then the proxy) does not cover on
its own. Read this before every `/deploy-release` and before any manual
migration run against a database that instances are using. Newest constraints
go at the end; an entry stays as long as a database or an image tag it
describes can still be met.

## The general rule: a migration or grants change that needs a matching plugin build

Most migrations are additive and safe under the serial rollout: an instance on
the previous image tag keeps working against the migrated schema, so instances
can be replaced one at a time and rolled back to the previous tag. A run that
drops a stored routine still needs its callers stopped while it runs, additive
or not: see A migration that drops a routine, below.

A migration is **coupled** when that is not true: when an instance on an older
plugin build, running against the migrated schema, fails or writes rows the
schema now treats differently. The other direction, a newer build against the
unmigrated schema, is not part of the test: migrations always run before any
instance starts on the newer build, so the procedure already rules it out.

A `grants.sql` change is coupled the same way. `run-migrations.sh` applies the
`GRANTS_FILE` it is given on every run, a run with nothing pending included
(`../migrations/run-migrations.sh:309`), so the file's REVOKEs reach the
database on every run, and on a fresh server a role holds only what the file
grants. `grants-revoke-check.sh` runs in `/deploy-release` stage 1, before
the migrations run, and refuses a REVOKE that is new against a tag that can
still run (`README.md`, Grants REVOKE check). A change is coupled
when a plugin build that an instance may still run, or be rolled back to,
needs a privilege the file revokes or does not grant: every statement of that
build that uses it fails with ERROR 1142 or 1143.

For a coupled migration or grants change:

- The migration or grants change and the plugin build that matches it reach
  every instance together. No instance runs the older build against a schema
  with the migration applied or grants with the change, and no instance runs
  the newer build against a schema without the migration.
- Since one image serves every instance, that means stopping every instance
  cleanly before the migration run, then starting each on the new image tag.
  The serial, one-at-a-time replacement does not apply to that window: the
  window is a full stop, so announce it in Discord before it opens.
- The previous image tag is not a rollback target once the migration or the
  grants change has applied. The only rollback is an image tag that carries
  the matching build of every coupled migration and every coupled grants
  change the run applied.
- Every instance stops before anything else in the window happens, the
  backup included.
- The backup is one `backup.sh` run taken after that stop, its set name
  recorded, as in The window's backup and restore, below.
- A restore of that set is a rollback only until the first instance on the
  new tag admits a player. After that it is destructive (`README.md`, Restore:
  the database is dropped and every world directory is cleared, so everything
  players did since the backup is gone), it is never a rollback, and it is
  Nasir's call.
- Write the coupled pair into the release's "what is shipping" list and into
  its rollback path before the window opens, naming the migration number or
  the `grants.sql` change, and the plugin change.
- The runner applies every pending migration in one run, then the whole
  grants file, so a run can cross several coupled migrations and coupled
  grants changes. The image tag the instances start on, and every rollback
  tag, must carry the matching build of each coupled migration and each
  coupled grants change that run applies, not only the first.
- Whoever lands a coupled migration or grants change in `riftal-game` files
  an `owner:infra` issue to add its entry here.

## A migration that drops a routine: stop its callers first

This applies to a run with a pending migration that drops a stored procedure or
function the target database already has, whether or not the same file
recreates it.

The drop takes every `EXECUTE` grant on the routine with it, and recreating it
gives none back. `run-migrations.sh` applies the grants file once, after the
whole migration loop (`../migrations/run-migrations.sh:309`), or on its way out
of a failed one (`:282`). Until then the routine is missing, or its callers can
be refused with ERROR 1370 (execute command denied). The server can go on
honouring a role's cached `EXECUTE` until it reloads privileges
(`../migrations/selftest.sh:647`), so a call that succeeds inside the window
shows nothing.

- Before `run-migrations.sh` starts, every instance stops cleanly. A migration
  that drops `capture_fence_raise` or `capture_fence_lower` also stops the
  `backup` service and holds back every `backup.sh` run by hand, since
  `backup.sh` calls both as the dump login (`backup.sh:241`, `:253`). The
  window's own backup finishes before the migrations start.
- Everything stopped stays stopped until a `run-migrations.sh` run has exited 0
  with `applying grants from <file>` in its log (`run-migrations.sh:267`). A
  run given no grants file can exit 0 having restored nothing (`:273`).
- The window is a full stop, announced in Discord as one. After the stop comes
  one `backup.sh` run with its set name recorded (The window's backup and
  restore, below), then the migrations, then the instances start. A migration
  that errors is handled as in A migration that fails partway, below.
- The drop alone does not make a release coupled, so it does not take away the
  previous image tag as a rollback target. That is decided by the general
  rule's test, or, for what is not audited, by An unaudited migration or
  `grants.sql` change, below. A release that is neither coupled nor unaudited
  may start its instances on the previous tag again once the run has exited 0
  as above.
- A routine that the same run creates for the first time has no caller yet, so
  dropping it later in that run needs no stop.

Find the drops by reading every pending file for `DROP PROCEDURE` and
`DROP FUNCTION`. Among the audited migrations, these need the stop when the
target's `schema_migrations` already lists the one that created the routine:

| Pending migration | Routine it drops | Created by |
|---|---|---|
| 0010, 0015 | `gangs_ledger_contribute` | 0009 |
| 0017 | `gangs_level_raise` | 0012 |
| 0021, 0029, 0030 | `gangs_join` | 0012 |
| 0027 | `economy_listing_collect` | 0025 |
| 0032 | `plots_claim` | 0031 |
| 0046 | `gangs_vault_withdraw` | 0028 |
| 0074 | `gangs_ledger_contribute`, `gangs_vault_deposit` | 0015, 0020 |
| 0075 | `economy_listing_purchase` | 0026 |

0023's `DROP PROCEDURE IF EXISTS gangs_contested_mine_sweep` needs none: no
earlier migration creates that procedure.

## The window's backup and restore

A restore is never a routine step of a window. The backup below is taken in
every window; the restore is the recovery for a window that cannot go on.

Commands are for the dev stack, with the variables set as in `README.md`,
Running it locally. Elsewhere they take that environment's network, volume
names, database name and credentials, and the same scripts. That database
name is never `riftal_dev`: see the section "`riftal_dev` and the wipe's
`RIFTAL_DEV_ENV=1` belong to the dev stack" at the end of this file.

### Take the backup

Every instance has stopped cleanly, and its shutdown line is read. An instance
that restarts only on failure (the dev stack, the alpha) takes `stop` on stdin. The
production instance restarts unless stopped, so it takes
`docker compose stop -t 300 instance`, and `docker wait` prints `0`. A console
`stop` exits 0 and is started again at once.

1. Run `backup.sh` once, with one read-only mount per instance world volume,
   the same list the `backup` service mounts in `../images/compose.yaml`. The
   image is `riftal-backup` (`README.md`, Running it locally), because
   `backup.sh` takes `flock` on a `server.lock`, which `mysql:8` does not carry:

   ```sh
   timeout 120 wslc run --rm --network riftal-dev \
     -v "$INFRA/deploy:/deploy:ro" \
     -v riftal-backups:/backups \
     -v riftal-world:/worlds/riftal-world:ro \
     -v riftal-world-b:/worlds/riftal-world-b:ro \
     -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" \
     -e MYSQL_DATABASE=riftal_dev -e BACKUP_RETENTION="${BACKUP_RETENTION:-10}" \
     riftal-backup bash /deploy/backup.sh
   ```

2. Read its log. Success is `backup <ts>: complete at <set>`, for example
   `complete at /backups/20261012T120000000000000Z` (`backup.sh:265`). A run
   that ends any other way left no set behind (`backup.sh:172`); fix the cause
   and run it again. `another run already holds the lock` means the `backup`
   service's scheduled run is under way: wait for it to finish, then run
   again. Record this run's set only, never a scheduled one.
3. Write `<set>` into the release's rollback path before the migrations run.
   Read its `manifest.txt`: `world_volumes:` must list every instance world
   volume, since a restore rebuilds only the worlds the set holds.
4. Nothing stands in for the set, a database-only dump least of all.
   `restore.sh` refuses a set with no `worlds/` directory or no world tar in
   it (`restore.sh:29`, `:34`).
5. Retention prunes the set once `BACKUP_RETENTION` later runs complete,
   scheduled ones included: 2.5 days at the defaults, unless it is the newest
   set of its UTC day and that day is one of the last 7 (`README.md`, Retention).
   Do not count on that. A window that could outlast 2.5 days copies the set
   out of `BACKUP_ROOT` first, and where to is Nasir's call.

### Count `gangs` before a run that applies 0010

After the backup and before the migrations:

```sh
timeout 120 wslc run --rm --network riftal-dev \
  -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" \
  mysql:8 mysql --host=mysql --user=root -N -B riftal_dev \
  -e 'SELECT COUNT(*) FROM gangs'
```

It prints one bare number. Record it next to the set name; 0010's step 3
compares the backfill count with it. Every instance is stopped, so nothing
writes to `gangs` in between.

### When a restore is a rollback

Restoring the recorded set rebuilds the database and every world volume to
the moment of the stop. That loses nothing a player did only until the first
instance on the new tag admits a player. An instance has admitted one once
any of its logs since it started on the new tag holds a `logged in with
entity id` line (pmmp-core `resources/translations/eng.ini:557`). A bot
counts. A log that cannot be read in full counts as an admission.

After the first admission, there is no restore step in this file. A restore
then is destructive, never a rollback, and Nasir's call (`../CLAUDE.md`,
Rollout rules).

Before it:

1. Stop cleanly every instance that started on the new tag, the `backup`
   service and the feedback worker (`dcf stop feedback`). `restore.sh` refuses
   while any other session is connected to the database, and the worker holds one.
2. Run `restore.sh` with `BACKUP_SET` the recorded set, as in `README.md`,
   Running it locally. Success is `restore <set>: complete, database <db> and
   <n> world volume(s) rebuilt` (`restore.sh:208`), `<n>` the count in the
   manifest's `world_volumes:`.
3. Run `../migrations/run-migrations.sh`, which every restore needs for its
   grants and logins (`README.md`, Restore). For a release whose ops image was
   built before the feedback logins were skipped when their roles are absent,
   run it from that release's own tree: this tree's compose gives `migrate`
   two passwords that the older script refuses (`../migrations/README.md`).
   The directories it is given decide where the window goes:
   - To retry, the `MIGRATIONS_DIR` and `GRANTS_FILE` of the riftal-game
     commit the release tag's plugins were built from, once the cause of the
     failure is found and fixed. That run is the entry's step 3 again, its
     checks included, and the window goes on from there. The `gangs` count
     taken before the first run still holds, since the restore put the table
     back to the stop.

     A fix that changes a riftal-game migration or plugin build, or anything
     else the image carries, needs a new image tag, built outside the rollout
     (`/deploy-release`: never build during a rollout). The retry ships that
     tag only once it meets every `/deploy-release` "Before anything" item a
     tag carries: built and pushed to the registry off any host that runs
     instances, the core boot test and `/test-server` passed on it. Before the
     retry run, stage 1's `grants-revoke-check.sh` passes with the new tag,
     the `grants.sql` of the riftal-game commit the new tag's plugins were
     built from, and a `<tag>=<grants.sql>` for every other tag in use.

     Still before the retry run, the release's "what is shipping" list is
     rewritten for the new tag:
     its image tag, core tag, plugin versions and migration numbers
     (`/deploy-release`, "Know exactly what is shipping"), and every coupled
     migration or `grants.sql` change the retry run applies, each named with
     its plugin change, as in The general rule, above. Every tag in the
     release's rollback path is read again against The general rule's
     condition for the retry run: a tag stays only if it carries the matching
     build of each coupled migration and each coupled grants change that run
     applies, and is dropped from the path otherwise. That read is by hand:
     `grants-revoke-check.sh` checks only REVOKEs, and only against tags in
     use, so it says nothing about a migration's coupling. The recorded set
     is kept.

     The retry run then takes the `MIGRATIONS_DIR` and `GRANTS_FILE` of that
     same riftal-game commit, and every instance starts on the new tag. The
     window is not retried when the new tag cannot meet all of this inside
     it: take the previous-tag path below.
   - To go back to the previous tag, the `MIGRATIONS_DIR` and `GRANTS_FILE`
     of the riftal-game commit that tag's plugins were built from. Its log
     must read `nothing pending` (`run-migrations.sh:299`); anything applied
     means the directory is not that release's, so stop there. Then start
     each instance on the previous tag. The database holds none of the run's
     migrations, so no migration entry's bar on older tags applies to it.
     That run applies the previous release's `grants.sql`, and its GRANTs
     give back what a newer file revoked from the builds it shipped with:
     riftal-game CI runs every statement of each plugin's SQL file as that
     plugin's login against the same tree's file (`lib/tests/mysql/grants.sh`,
     run by `.github/workflows/ci.yml:123` at `cea814f`). So no grants
     entry's bar applies either. A previous tag whose plugins were built from
     before riftal-game PR #454 (`cea814f`), a release with no `grants.sql`,
     is never a rollback, serial or by restore: see No rollback to a plugin
     build from before riftal-game PR #454, below.
4. Start the feedback worker again, last, once the instances are up
   (`dcf up -d --no-deps feedback`, "The feedback worker in a rollout"). Its login
   is provisioned by step 3's run, so it starts only after it.

### A migration that fails partway

`run-migrations.sh` stops at the first migration that errors and leaves it
unrecorded (`../migrations/README.md`, step 4). It does the same when a
migration applied but its `schema_migrations` row could not be written. The
log names either: `migration <id> failed` or `<id> applied but could not be
recorded as applied`, each followed by `applying grants for what did apply,
then stopping` (`run-migrations.sh:276`, `:290`, `:294`).

What ran before the failing statement stays: MySQL DDL commits implicitly and
is never rolled back. For 0010 that is `ALTER TABLE gangs ADD COLUMN founded`
(`0010_add_gang_founded_marker.sql:4`), so a retry fails on that line with a
duplicate column error and never reaches the backfill or the procedure. A
failure after its `DROP PROCEDURE IF EXISTS gangs_ledger_contribute` (`:16`)
also leaves no procedure at all, and 0015 drops the same procedure before it
recreates it (`0015_raise_gang_level_with_contribution.sql:9`).

Inside the window:

1. Start no instance. A partly applied migration matches no build.
2. Repair nothing by hand: no dropping the column, recreating the procedure,
   or writing the `schema_migrations` row. The failed run's log is the only
   record of what committed, and a hand repair is a second, unrecorded
   migration.
3. Restore the recorded set as in When a restore is a rollback, above, and
   take its retry path once the cause is fixed. No instance has admitted a
   player, so this loses nothing.
4. If the cause is not found and fixed inside the window, take the
   previous-tag path above. If neither path can finish, the server stays down
   and it is Nasir's call.

A partial apply found after the first admission is Nasir's call, like any
restore then.

## Audited migrations

Every migration in `riftal-game/lib/resources/sql/migrations/` from `0001` to
`0046_check_gang_vault_withdraw_arguments.sql` has been checked against the
rule above, at riftal-game `main` `278bb74`. There is no 0034 on `main`.
Coupled: 0010, 0014, 0015, 0029, 0032 and 0035, each with its entry below.
0030 is covered by 0029's entry. 0039 is not coupled on its own, but the
`grants.sql` change of the same PR is: see PR #1888's entry below. A migration
numbered above 0046 is unaudited until it is listed here, except 0058 to 0060
and 0066 to 0076 below, and until then it is handled as An unaudited migration
or `grants.sql` change, below, says. There is no 0067 and no 0069 on `main`, and
0061 to 0065 never reached it. A file numbered below the highest one a database
has applied is refused by `run-migrations.sh`, so a later migration takes a
number above 0076.

Each check is the rule above: whether a build from before the migration's PR,
running against the migrated schema, fails or writes rows the schema treats
differently. A newer build against an unmigrated schema fails for nearly
every migration whose table or procedure it uses, which is why the rule
leaves that direction to the migrations-first order; a coupled entry names it
only to explain what the entry's procedure prevents. `grants.sql` has its own
audit, below.

Not coupled describes the schema once the run has finished, not the run itself.
0017, 0021, 0027, 0046, 0074 and 0075 each drop a routine, so a run that applies one to a
database that already has the routine stops its callers first (A migration that
drops a routine, above).

Not coupled:

- 0001 to 0006 and 0008: each creates a table in the same riftal-game PR as
  the first plugin code that uses it (#46, #60, #112, #146, #148, #174; #148
  carries both 0005 and 0006), so no older build reads it.
- 0007: `cumulative_contribution_minor_units` is `NOT NULL DEFAULT 0`, so a
  gang an older build creates starts where any new gang starts.
- 0009: a gangs build from before PR #217 (`a113487`) raises
  `cumulative_contribution_minor_units` with a direct `UPDATE` and writes no
  ledger row. That increment still lands, and the table and procedure 0009
  creates are ones that build never touches.
- 0011: an economy build from before PR #264 (`9bfc4df`) moves a balance
  without setting the nullable `updated_by_instance`, so that row keeps naming
  an earlier writer. No plugin reads the column.
- 0012: a gangs build from before PR #344 (`ba16152`) never raises `level`.
  The level is a high-water mark of the cumulative total, so the next raise
  by a newer build catches it up, the same lag 0012 gives every existing gang.
- 0013: PR #422 (`835ea66`) changes no plugin code, and `accounts.username`
  has no unique key (`0001:5-12`), so the collation change merges no rows.
- 0016: an economy build from before PR #891 (`9a80ef1`) moves balances with
  no `economy_ledger` row. ADR 006 (riftal-pm `docs/decisions/006`,
  Consequences) accepts that window under the serial rollout and pins the
  balance snapshot to after it. The `grants.sql` from PR #923 closes that
  window: see its entry below.
- 0017: a gangs build from before PR #808 (`fec6736`) passes a levels list
  with no `contested_mine` marker, so its raises leave the flag `FALSE`. The
  next raise by a newer build sets it (`0017:22-28`), the same lag 0017 gives
  every gang already at the level, and nothing writes it back to `FALSE`.
- 0018: no plugin build calls `economy_balance_snapshot_take` or `_void`.
- 0019: a mines build from before PR #884 (`1105889`) never reads or clears
  the unstable ore columns. A position it leaves set holds a block its refill
  wrote, and the next reset claim on a newer build clears it
  (`mines/resources/sql/mines.sql:39`, `:49`).
- 0020: no gangs build from before PR #1022 (`7fa533e`) reads
  `gang_vault_slots` or calls `gangs_vault_deposit`. On such a build, an item
  already deposited stays in its slot row, out of reach until a build with
  `/gang vault` (PR #1124, `a09b00a`) runs again.
- 0021: `gangs_join` keeps its four parameters (`0021:11-16`, as `0012:24-29`)
  and gains only the account row's lock, so an older build's CALL runs
  unchanged. 0029 changes that signature, with its own entry.
- 0022: `gangs_reserve_founder` is new, and no build from before PR #1224
  (`552d51a`) calls it.
- 0023: `gangs_contested_mine_sweep` is new and no older build calls it. A
  gang an older build leaves ineligible stays so until the next raise by a
  newer build, the same lag as 0017.
- 0024: appends a debit reason, `plot_expansion`, which no older build
  writes, and the CHECK still refuses every combination it refused.
- 0025 and 0026: `listings` and `economy_listing_create`, `_cancel`,
  `_collect` and `_purchase` are new, and `economy_ledger.kind` gains values
  appended last, so no stored kind moves. No build from before PR #1329
  (`49a88bb`) touches any of it.
- 0027: `economy_listing_collect` keeps its five parameters
  (`0027:78-84`, as `0025`). It answers `capture_fenced` only while
  `backup.sh` holds the fence, before any write, so no ledger row exists. An
  economy build from before PR #1543 (`1349062`) does not list that outcome as
  definite and sends such a collect on to ADR 006 item 5's ledger fence.
- 0028: `gangs_vault_withdraw` is new, and no gangs build from before PR #1544
  (`f65704b`) calls it.
- 0031: `plots`, `plot_chunks` and `plots_claim` arrive with no caller; the
  first is PR #1675 (`31354fd`), which calls the six-parameter form
  (`0031:34-41`). A release that applies 0031 alone leaves that build working.
  A release that applies 0032 too is 0032's entry.
- 0033, 0036 and 0037: each creates a table (`contested_mine_control`,
  `gang_shield_windows`, `contested_mine_attempt`) that no build from before
  its PR (#328, #1836, #1843) reads or writes. The rows 0033 and 0037 insert
  are single-row seeds nothing older reads.
- 0038, 0042, 0043 and 0044: each creates tables (`shop_chests` and
  `shop_chest_listings`, `cell_last`, `cell_stash_slots` and
  `cell_stash_ledger`, `player_effect_prefs`), and 0043 the procedures
  `cells_stash_deposit` and `_withdraw`, that no build from before its PR
  (#1860, #1922, #1924, #2015) reads, writes or calls. `shop_chest_listings`
  keys on `listings (id)` (`0038:27`), and no build deletes a `listings` row.
- 0039: `economy_balance_ensure` is new, and no `economy` build from before
  PR #1888 (`5f4a9fe`) calls it. That PR's `grants.sql` change is coupled, with
  its entry below.
- 0040: PR #1905 (`7832475`) changes no plugin code, and `gangs.name` stays
  `VARCHAR(32) NOT NULL` under its unique key (`0005:7`, `:11`; `0040:9`).
  Every build compares names through that one column, so an older build's
  `gangs.create` and `find_by_name` match exactly what a newer build's do.
- 0041: `reset_generation` and `refill_pending` are `NOT NULL DEFAULT 0`
  (`0041:10-11`), and every `mines.sql` INSERT names its columns (`:14`, `:67`
  at `475aa48^`), so a row an older build creates reads 0 in both. Only a ring
  mine reads them (`ring_refill_state`), and no `mines` build from before
  PR #1920 (`475aa48`) resolves one: layer mines arrive with PR #1929
  (`037a5b5`). A box mine's claim on any build reads and writes neither.
- 0045: `plot_expansion_holds` and `plots_expand_settle` are new, and no
  `plots` build from before PR #2036 (`85fcffe`) expands a plot, reads the
  table or calls the procedure. 0045 leaves `plots_claim` as 0032 defines it,
  so an older build's claim is the same CALL a newer build's is, and no build
  deletes the `plots` row the new key names.
- 0046: `gangs_vault_withdraw` keeps its ten parameters (`0046:16-27`, as
  `0028`). The refusal it adds is for a NULL request id, gang, account, slot or
  instance, and every one of them is a non-nullable parameter of the withdraw
  query an older `gangs` build sends (`gangs.sql:185-193` at `59ba01a^`).
- 0058 and 0059 (the feedback agent, riftal-game `2f53850`): 0058 creates eight
  tables, one seed row and the `feedback_*` procedures, and 0059 adds two columns
  to `feedback_turn`, more procedures, and a replacement for `feedback_flag`, which
  0058 created in the same run. No build from before them reads or writes any of it. The one `ALTER` and
  the one `DROP` touch only what 0058 made, so a run that applies both has no
  caller to stop first.
- 0060 (the full Discord posts, riftal-game PR #2418): the `feedback` plugin and
  the worker of the tag before it run correctly on the migrated schema, checked
  against riftal-game `2f53850` and riftal-infra `d9407d2`. It is the only
  migration between that tag and riftal-game `6c30591d`, unchanged since
  `a363ea0e`, and its `grants.sql` change is the same at `6c30591d`.
  - It adds `revision` and `posted_revision` to `feedback_record`, both
    `NOT NULL` with a default (`0060:8-10`). Every statement of the older build
    that writes the table names its columns (`0058:181`, `0059:127`), so its
    inserts take the defaults, and the plugin's own SQL calls procedures only
    (`feedback/resources/sql/feedback.sql` at `2f53850`).
  - It creates `feedback_message` and five procedures, `feedback_post_next`,
    `_sent`, `_stale`, `_gone` and `feedback_forget`. It replaces and drops no
    routine, so every procedure the older build calls keeps its body and its
    parameters, and no caller is stopped first.
  - Its one trigger, `feedback_record_revision` (`0060:26-33`), is a BEFORE
    UPDATE that adds 1 to `revision` when a column Discord shows has changed. It
    reads only `OLD` and `NEW`, calls nothing and signals nothing, so an
    older build's `UPDATE` of the record cannot fail or wait on it. It runs as
    the definer, root, which every procedure of 0058 and 0059 does too.
    It is the first trigger in the migrations. A dump holds it, since the
    `backup` login has `TRIGGER` (`README.md`, the `backup` login).
  - `grants.sql` of the same PR adds four `EXECUTE` grants to
    `riftal_role_feedback_worker` and no REVOKE (`grants.sql:279-282`).
  - What an older build leaves behind is not a failure: a record it saves or
    changes is due for the newer worker, which posts it in full once it runs
    again, the changed ones as a new message with the old one deleted, and a
    record the older build purges leaves its message in Discord until then. A
    record the older build saved is posted in full under the privacy note the
    older form carried, which the migration's own `UPDATE` (`0060:13`) kept off
    Discord for what was saved before it. Where Nasir does not want those records
    posted, marking them posted before the newer worker runs again is, as root:

    ```sh
    dcf run --rm migrate bash -c 'MYSQL_PWD="$MYSQL_PASSWORD" mysql --host="$MYSQL_HOST" --port="${MYSQL_PORT:-3306}" --user="${MYSQL_USER:-root}" --database="$MYSQL_DATABASE" -e "UPDATE feedback_record SET posted_revision = revision WHERE posted_revision < revision"'
    ```

    Those records stay in the database and in `feedback-report.sh`, and are never
    posted.
  - Records longer than the older build wrote (riftal-game PR #2428 keeps the
    whole text, up to 10240 characters, where the older plugin cut at 500 and
    wrote a safety text of at most 2000) fit every column the older build
    uses: `feedback_turn.text_raw` and `text_api` are `TEXT` (`0058:46`),
    `feedback_record.text` is `MEDIUMTEXT` (`0058:98`), 10240 characters are at most
    40960 bytes, and `feedback_finish` joins turns under a
    `group_concat_max_len` of 1000000 (`0058:171`). The older plugin reads no
    text back: its `SELECT`s name no text column (`grants.sql`, spec 040
    "Logins"). The older worker reads `text_api` whatever its length and sends
    it whole (`Worker.php:189-199` at `d9407d2`), its `bytes.turn` number is read
    by no code of the worker, and the model call's reserved cost is sized from
    the message itself, so a long turn costs more of the daily cap and is not
    refused. Its alerts carry no words (`feedback_alert_next`, `0059:217`), and
    its digest carries none. A record of any length therefore runs through the
    older build as it does through the newer one, except that it is not posted.
  - The settings of `6c30591d` (`text_characters`, `safety_write_characters`,
    the help and join-line keys) are not set by hand: the baked
    `RiftalFeedback` config holds only the database section, `ai`, `safety_reader`
    and `build`, is written over `/data/plugin_data` on every boot, and the
    plugin fills every other key from its own `config.yml`. The commands
    `/privacy` and `/help`, their two permissions and `help/book.yml` live in
    the plugin's own phar. No secret, mount, network, login or grant is added
    beyond 0060's.

- 0066 to 0076, riftal-game `main` `5f29377a` (reading of the files, not a
  run against a database; no rollback was rehearsed on them):
  - 0066 (play records), 0068 (`gang_chat`), 0073 (`account_sanctions`) and
    0075's table `listing_sale_notices` each create tables no older build
    names. 0066's tables are written by the riots plugin only.
  - 0070 adds `enchant_taught` and `gang_taught`, and 0076 adds `left_world`,
    `left_layer` and `left_mine`, to `account_onboarding`, all `NOT NULL
    DEFAULT 0` or nullable, so an older welcome build, whose `INSERT` and
    `UPDATE` name their columns, writes rows the new columns fill with their
    defaults. Instant adds.
  - 0071 adds a nullable `plot_expansion_holds.amount_minor_units`. An older
    plots build names its columns and leaves it NULL.
  - 0072 creates `buy_orders` and four procedures, and rebuilds two tables.
    `economy_ledger` takes a `MODIFY` of its `kind` enum, a new `order_id` and a
    `CHECK`, which is `ALGORITHM=COPY`: writes to the ledger wait for the copy,
    about 17 microseconds a row (riftal-game `CLAUDE.md`, "Migrations that copy
    a table"), so it runs only in the full stop, timed from the ledger's row
    count. Existing rows satisfy the `CHECK` since `order_id` is NULL.
    `listings` gains `part` and its unique key becomes `(created_by_request_id,
    part)`, an in-place rebuild. An older build's inserts name their columns,
    leave `part` at 0, and still meet the duplicate-key error on a repeated
    request id. What an older build cannot do is cancel or expire an open buy
    order, so the coins escrowed in it stay in the order row until a newer build
    runs again.
  - 0074 creates `gang_leave_notices` and `gangs_member_remove`, and drops and
    recreates `gangs_ledger_contribute` and `gangs_vault_deposit` with the
    signatures of 0015 and 0020. They return `gang_gone` for an account not on
    the roster. 0075 drops and recreates `economy_listing_purchase` with the
    signature of 0026, and an older build calling it writes a sale notice row
    that the newer one tells at the next login. Both drops follow A migration
    that drops a routine, above: callers stopped, `grants.sql` applied after.
  - Older builds do not enforce a mute or a ban, and never show a gang leave
    notice. Neither fails; a rollback is a loss of those, not an error.

## An unaudited migration or `grants.sql` change

A migration or a `grants.sql` change that the audit above or the `grants.sql`
audit below does not list is handled as coupled until it is audited and
listed:

- The release takes the full stop of the general rule above: every instance
  stops cleanly, then the backup, then the run, and the window is announced
  as a full stop.
- The previous image tag is not a rollback target once the run has applied
  it. No image tag runs against the database after that run unless its
  plugins were built from the riftal-game commit the run's `MIGRATIONS_DIR`
  and `GRANTS_FILE` came from. Until the first instance on the new tag admits
  a player, the restore in When a restore is a rollback, above, is the other
  rollback; after that, nothing else.
- Auditing it is the check the audit sections make, recorded here with an
  entry of its own if it is coupled, and in the table of A migration that drops
  a routine, above, if it drops one. Once listed as not coupled, it rolls out
  serially like any additive change, except for the stop a dropped routine
  needs.

## Audited `grants.sql`

Every version of `riftal-game/lib/resources/sql/grants.sql`, from PR #454
(`cea814f`) through PR #2056 (`59ba01a`), its last change on riftal-game
`main` `278bb74`, has been checked against the rule above. Coupled: PR #923's
REVOKE and PR #1888's REVOKEs, each with its entry below, and PR #1837's
REVOKE on `gang_rank_cache` (`grants.sql:165` at `278bb74`), which ships in
the same commit as 0035 and is covered by 0035's entry. A `grants.sql` change
after `59ba01a` is unaudited until it is listed here, except the nine changes
of riftal-game PRs #2539, #2545, #2560, #2563, #2567, #2570, #2543, #2620 and
#2636 below, and until then it is handled as An unaudited migration or
`grants.sql` change, above, says.

The audit covers plugin builds from riftal-game PR #454 (`cea814f`) onward,
the first release with a `grants.sql`. A tag whose plugins were built from
before PR #454 is never a rollback, serial or by restore: see No rollback to
a plugin build from before riftal-game PR #454, below.

Each check is whether a plugin build from PR #454 onward needs a privilege
that version revokes or never grants. A run that stops at a failed migration
applies grants too (`../migrations/run-migrations.sh:275-278`), but no
instance starts after one (A migration that fails partway, step 1).

Not coupled:

- PRs #264, #337, #344, #651, #675, #735, #884, #1022, #1224, #1258, #1329,
  #1429, #1484, #1504, #1544, #1631, #1643, #1650, #1669, #1687, #328, #1836,
  #1860, #1920, #1922, #1924, #2015, #2036 and #2041 only create roles and
  add GRANTs, so an older build keeps every privilege it had. PR #1843
  (`71db1ab`) replaces `GRANT SELECT ON contested_mine_control` with a GRANT
  of `SELECT, UPDATE (gang_id)`, which still holds SELECT. PRs #1339, #1760
  and #2056 change only comments.
- The feedback agent's change (riftal-game `2f53850`) creates two roles,
  `riftal_role_feedback` and `riftal_role_feedback_worker`, and GRANTs them
  privileges on the tables and procedures 0058 and 0059 create, and adds
  `riftal_role_feedback` to the `ranks_read` grant. It has no REVOKE, so an older
  build keeps every privilege it had. The full-posts change (riftal-game
  `a363ea0e`, PR #2418) adds four `EXECUTE` grants to the worker's role and has
  no REVOKE either (`grants.sql:279-282`).
- The nine changes after `59ba01a` that ship with 0066 to 0076 (riftal-game PRs
  #2539, #2545, #2560, #2563, #2567, #2570, #2543, #2620 and #2636, read at
  `main` `5f29377a`) have no REVOKE. They add the grants on the new tables and
  procedures and widen two existing GRANTs: `riftal_role_welcome`'s `UPDATE`
  columns (`step, guide, food_taught` become the same three plus
  `enchant_taught, gang_taught, left_world, left_layer, left_mine`) and the
  plots role's `INSERT` columns (`amount_minor_units` is added). An older build
  keeps every privilege it had.
- PR #647 (`cfe968b`) revokes `riftal_role_accounts`, the `accounts` write
  role, from the five plugin roles (`grants.sql:38`). No plugin build writes
  `accounts` through one of them: no plugin's `src/` constructs
  `AccountResolver` before PR #473 (`11d8997`), which moved the
  `accounts.resolve` upsert into the `accounts` plugin, whose login keeps the
  role.
- `mines` and `riots`: every version of `mines.sql` (PRs #112, #251, #884)
  and `riots.sql` (PRs #146, #935, #1051, #1112) assigns only columns the file
  grants UPDATE on, and deletes nothing. Under a file from PR #1888 onward, a
  build of either from before that PR is PR #1888's entry.
- Every plugin build from PR #454 onward: riftal-game CI runs every
  statement of each plugin's SQL file as that plugin's login against the same
  tree's `grants.sql` (`lib/tests/mysql/grants.sh`, run on every pull request
  by `.github/workflows/ci.yml:123` at `cea814f`), and every later version
  except PRs #647, #923, #1837 and #1888 only adds GRANTs or changes
  comments, so a build keeps every privilege its own release granted. PR #647
  has its bullet above, PRs #923 and #1888 their entries below, and PR #1837
  is covered by 0035's entry.

## 0010 and the gangs `mark_founded` build ship together

Migration: `riftal-game/lib/resources/sql/migrations/0010_add_gang_founded_marker.sql`.
Matching build: any `gangs` build carrying riftal-game PR #266 (merge commit
`67f6089`), which landed the migration and `gangs.mark_founded`
(`riftal-game/gangs/resources/sql/gangs.sql:28-31` at riftal-game `main`
`164184c`) in the same commit. Source:
riftal-game#247, ADR 004 Decision item 12.

What 0010 does:

- Adds `gangs.founded BOOLEAN NOT NULL DEFAULT FALSE`.
- Marks every gang already present as founded, once, printing the count as
  `founded_backfilled`.
- Recreates `gangs_ledger_contribute` so its `UPDATE` matches only a gang with
  `founded = TRUE`. Anything else reports `gang_gone`, and the contribution is
  refunded. Later redefinitions (`0015_raise_gang_level_with_contribution.sql`)
  keep that condition.

Why the two cannot be split:

- **Older build, migrated schema.** A `gangs` build from before PR #266 never
  calls `mark_founded`, so every gang it creates after 0010 is left at the
  column default, `founded = FALSE`. The database then refuses every
  contribution to that gang, and an instance on a build from riftal-game
  PR #724 (`aed36a6`) onward does not find it through `gangs.find_by_name`
  for a join. The other readers that filter on `founded = TRUE` refuse it the
  same way: `gangs_join` (`0012_add_gang_level_and_join.sql:40`),
  `gangs_vault_deposit` (`0020_create_gang_vault_slots.sql:64`) and
  `gangs.contested_mine_eligible` (`gangs/resources/sql/gangs.sql:165`).
  Nothing marks those rows later: the backfill ran once and 0010 is recorded
  as applied.
- **Newer build, unmigrated schema.** The build from PR #266 onward reads and
  writes `gangs.founded` (`mark_founded`, `delete_reservation`,
  `member.find_gang`, and from PR #724 `find_by_name`), which does not exist
  until 0010 runs, so gang creation and contributions fail.

So, for any release that takes a database from before 0010 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Count the rows in `gangs` with the command in Count `gangs` before a run
   that applies 0010, above, then run the migrations. The runner prints
   result sets without column names (`migrations/run-migrations.sh` calls
   `mysql -N -B`), so the log shows `applying 0010_add_gang_founded_marker.sql`
   followed by a bare number, the backfilled row count, never the label
   `founded_backfilled`. Confirm that number equals the count taken before the
   run, and that `schema_migrations` records `0010_add_gang_founded_marker.sql`.
4. Start every instance on an image tag that carries the matching build of
   every coupled migration and grants change the run applied: PR #266 for
   0010, and PR #675 for 0014, PR #712 for 0015, PR #1643 for 0029, PR #1687
   for 0032, PR #1827 for 0035, PR #891 for PR #923's `grants.sql` and
   PR #1888 for its own `grants.sql` when the run crosses them too (see
   below).
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag older than PR #266 runs against a database with 0010 applied.

If gangs were created by an older build after 0010 was applied, they stay
unfounded. Marking them founded changes player data and is not a step of the
rollout; it needs Nasir's call.

## 0015 and the gangs build that passes `:levels` ship together

Migration: `riftal-game/lib/resources/sql/migrations/0015_raise_gang_level_with_contribution.sql`.
Matching build: any `gangs` build carrying riftal-game PR #712 (merge commit
`829565d`), which landed the migration and the 11-argument
`CALL gangs_ledger_contribute(..., :instance_id, :levels, @gangs_ledger_outcome)`
(`riftal-game/gangs/resources/sql/gangs.sql:112` at riftal-game `main`
`3e60c92`) in the same commit. PR #712
descends from PR #266, so a tag carrying it also meets the 0010 condition.

What 0015 does: drops `gangs_ledger_contribute` and recreates it with an
`IN p_levels JSON` parameter before `OUT p_outcome` (`0015:22`), 11 parameters
where 0009 and 0010 declare 10, so it raises the gang level inside the
contribution's transaction. The `founded = TRUE` condition stays (`0015:40`).

Why the two cannot be split:

- **Older build, migrated schema.** A build from before PR #712 calls the
  procedure with 10 arguments, so every contribution CALL fails on the
  argument count.
- **Newer build, unmigrated schema.** A build from PR #712 onward calls it
  with 11, which the 0010 definition refuses the same way.

So, for any release that takes a database from before 0015 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0015_raise_gang_level_with_contribution.sql`.
4. Start every instance on an image tag whose `gangs` plugin carries PR #712,
   and the matching build of any other coupled migration or grants change the
   run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag older than PR #712 runs against a database with 0015 applied.

## 0014 and the ranks build that holds a rank-up claim ship together

Migration: `riftal-game/lib/resources/sql/migrations/0014_add_player_ranks_claim.sql`.
Matching build: any `ranks` build carrying riftal-game PR #675 (merge commit
`0a1d21d`), which landed the migration and the claim queries `ranks.advance`,
`ranks.settle` and `ranks.revert`
(`riftal-game/ranks/resources/sql/ranks.sql:42-77` at riftal-game `main`
`164184c`) in the same commit.
Source: ADR 021 (riftal-pm#1029).

What 0014 does: adds six nullable claim columns to `player_ranks`, all set or
all `NULL` under a CHECK (`0014:15-20`). A held claim is a rank-up whose debit
has not answered: the block counter is zeroed and `current_rank` has not
moved, because `current_rank` holds only a paid rank (`0014:2-3`).

Why the two cannot be split:

- **Older build, migrated schema.** A `ranks` build from riftal-game PR #651
  (`e5deb31`) up to before PR #675 advances on `current_rank = :from_rank AND
  blocks_mined_since_rankup = :mined` alone (`ranks.sql:40-41` at
  `0a1d21d^`) and never reads the claim columns. On a row holding a claim it
  moves `current_rank` anyway, debiting for a rank the claim may already have
  paid for, and it never settles, reverts or takes over that claim. When a
  build from PR #693 (`59e68bf`) onward takes the claim after its lease, its
  revert adds `claim_mined` to the counter of the rank the older build moved
  to. A `ranks` build from before PR #651 has no rank-up.
- **Newer build, unmigrated schema.** A build from PR #675 onward reads and
  writes the claim columns (`ranks.progress`, `ranks.advance`), which do not
  exist until 0014 runs, so every rank-up fails.

So, for any release that takes a database from before 0014 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0014_add_player_ranks_claim.sql`.
4. Start every instance on an image tag whose `ranks` plugin carries PR #675,
   and the matching build of any other coupled migration or grants change the
   run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag older than PR #675 runs against a database with 0014 applied.

## PR #923's `grants.sql` and the economy build that calls the ledger procedures ship together

Grants change: riftal-game PR #923 (merge commit `b6860bb`), in
`riftal-game/lib/resources/sql/grants.sql`. Matching build: any `economy`
build carrying riftal-game PR #891 (merge commit `9a80ef1`), which moved every
balance change into `CALL economy_ledger_credit` and `CALL
economy_ledger_debit` (`economy/resources/sql/economy.sql:35`, `:47` at
`9a80ef1`). PR #891 is an ancestor of PR #923. Related:
`grants-revoke-check.sh` (riftal-infra#1187, closing riftal-infra#944), which
runs in `/deploy-release` stage 1 and refuses a `grants.sql` REVOKE that is
new against any tag a container or an instance definition still names.

What PR #923 does: leaves `riftal_role_economy` only `UPDATE (account_id)` on
`balances`, for the ensure upsert, and revokes `UPDATE (balance_minor_units,
updated_by_instance)` from it (`grants.sql:52-54` at `7fa533e`). Every run
from then on applies that REVOKE.

Why the two cannot be split:

- **Older build, newer grants.** An `economy` build from before PR #891
  moves a balance with a direct `UPDATE balances SET balance_minor_units`
  (`economy.sql:30`, `:43` at `9a80ef1^`), so every credit and debit fails
  with ERROR 1143, reproduced on mysql:8 8.4.11: the statement succeeds as
  the economy login under the file at `b6860bb^` and is denied on
  `balance_minor_units` once the file at `7fa533e` is applied over it.
- **Newer build, older grants.** Not a constraint: a build from PR #891
  onward needs EXECUTE on the two ledger procedures, which every file from
  PR #735 (`58888cf`) grants.

So, for any release whose run applies a `grants.sql` from PR #923 onward to a
database whose last run applied one from before it:

1. Stop every instance cleanly.
   Then, before stage 1 applies the grants, run `grants-revoke-check.sh` with
   the new file, the release tag and `<tag>=<file>` for each older tag still
   in use (`README.md`, Grants REVOKE check). The check counts a stopped
   container of an older tag and an instance definition naming one as that tag
   in use, so it refuses the run until, on each machine that runs instances,
   every stopped container of the older tag is removed (its volumes stay) and
   every `instances/<id>/image` names the release tag. Run it once per
   runtime and per machine, with `INSTANCE_IMAGE` the exact reference that
   runtime reports; a pass on one covers no other.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations. The log reads `applying grants from <file>`
   (`run-migrations.sh:267`) with no `failed` after it. Confirm the REVOKE
   held: the `balances` line of

   ```sh
   timeout 120 wslc run --rm --network riftal-dev \
     -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" \
     mysql:8 mysql --host=mysql --user=root -N -B \
     -e 'SHOW GRANTS FOR riftal_role_economy'
   ```

   grants UPDATE on `account_id` alone, or, for a file from PR #1888 onward,
   SELECT alone (PR #1888's entry).
4. Start every instance on an image tag whose `economy` plugin carries PR
   #891, and the matching build of any other coupled migration or grants
   change the run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No
   `economy` build older than PR #891 runs against a database whose grants
   came from PR #923 onward.

## 0029 and the gangs build that sends the founder's accept ship together

Migration: `riftal-game/lib/resources/sql/migrations/0029_create_gang_join_requests.sql`,
and 0030 after it. Matching build: any `gangs` build carrying riftal-game
PR #1643 (`99cc7a8`), which landed 0030 and descends from PR #1631
(`f45ee39`), which landed 0029 and the five-argument
`CALL gangs_join(:gang_id, :founder_account_id, :account_id, :levels, @gangs_join_outcome)`
(`riftal-game/gangs/resources/sql/gangs.sql:214` at riftal-game `main`
`3e60c92`). Source: riftal-game#1590 and #1633, closed by PRs #1631 and
#1643.

What 0029 does: creates `gang_join_requests`, creates `gangs_join_request`, and
drops `gangs_join` and recreates it with `IN p_founder_id` before
`p_account_id`, five parameters where 0012 and 0021 declare four
(`0029:41-47`). A join is the founder's accept of a pending request.
0030 drops and recreates it with the same five parameters (`0030:24-30`) and
writes a `gang_join_notices` row on admission.

Why the two cannot be split:

- **Older build, migrated schema.** A `gangs` build from before PR #1631
  calls the procedure with four arguments
  (`gangs.sql:158` at `f45ee39^`), so every gang join fails on the argument
  count, ERROR 1318.
- **Newer build, unmigrated schema.** A build from PR #1631 onward calls it
  with five, which the 0021 definition refuses the same way, and it reads
  `gang_join_requests`, which does not exist until 0029 runs.

No build between PR #1631 and PR #1643 breaks against 0030 alone: the
parameters are unchanged, and no build from before PR #1643 reads
`gang_join_notices`. The matching build is PR #1643 so that a run that
applies both has one tag to name. A run that applies 0030 alone still drops
`gangs_join`, so it stops the instances first (A migration that drops a
routine, above).

So, for any release that takes a database from before 0029 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0029_create_gang_join_requests.sql`, and 0030 when it was pending.
4. Start every instance on an image tag whose `gangs` plugin carries PR
   #1643, and the matching build of any other coupled migration or grants
   change the run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag older than PR #1631 runs against a database with 0029 applied.

## 0032 and the plots build that passes the grid geometry ship together

Migration: `riftal-game/lib/resources/sql/migrations/0032_record_plots_geometry.sql`.
Matching build: any `plots` build carrying riftal-game PR #1687 (`b4f5051`),
which landed the migration and the ten-argument
`CALL plots_claim(..., :centre_chunk_x, :centre_chunk_z, :max_plot_side_chunks, :border_chunks, @plots_claim_outcome)`
(`riftal-game/plots/resources/sql/plots.sql:21-22` at riftal-game `main`
`3e60c92`) in the same commit. PR #1687 descends from PR #1675 (`31354fd`),
the first `plots` build that calls the procedure. Source: riftal-game#1673.

What 0032 does: creates `plot_geometry`, a single row, and drops
`plots_claim` and recreates it with four geometry `IN` parameters, ten
parameters where 0031 declares six, and `OUT p_outcome VARCHAR(24)` where it
declared `VARCHAR(16)` (`0032:29-40`, `0031:34-41`). The claim answers
`geometry_differs` unless the stored row matches the arguments.

Why the two cannot be split:

- **Older build, migrated schema.** A `plots` build from PR #1675 up to
  before PR #1687 calls the procedure with six arguments
  (`plots.sql:17` at `31354fd`), so every plot claim fails on the argument
  count, ERROR 1318.
- **Newer build, unmigrated schema.** A build from PR #1687 onward calls it
  with ten, which the 0031 definition refuses the same way.

So, for any release that takes a database from before 0032 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0032_record_plots_geometry.sql`.
4. Start every instance on an image tag whose `plots` plugin carries PR
   #1687, and the matching build of any other coupled migration or grants
   change the run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag from PR #1675 up to before PR #1687 runs against a database with 0032
   applied. A `plots` build from before PR #1675 never calls the procedure.

The plots plugin writes the geometry row before the first claim, and the
primary key decides which instance's write stands (`0032:1-5`). An instance
whose configured geometry differs from the stored row answers
`geometry_differs` to every claim, so every instance's configuration carries
the same four values before the window ends.

## 0035 and the gangs build that no longer writes the rank cache ship together

Migration: `riftal-game/lib/resources/sql/migrations/0035_drop_gang_rank_cache.sql`.
Matching build: any `gangs` build carrying riftal-game PR #1827 (`76d8e93`),
which removed the cache's repository, its listener and its two queries
(`rank_cache.upsert` and `rank_cache.get`, `gangs.sql:215-228` at `76d8e93^`).
PR #1837 (`37509ff`), which landed 0035, descends from it. Source: ADR 026
item 4, riftal-game#1468.

What 0035 does: `DROP TABLE gang_rank_cache` (`0035:5`). The same PR's
`grants.sql` revokes `riftal_role_gangs`'s privileges on the table, because
MySQL keeps a dropped table's grants (`grants.sql:165` at riftal-game `main`
`278bb74`, and the ADR 026 item 4 comment above it).

Why the two cannot be split:

- **Older build, migrated schema.** A `gangs` build from before PR #1827
  writes the cache on a rank change through `rank_cache.upsert`, and a build
  from before PR #1496 (`0f33055`) also reads it at the rank floor through
  `rank_cache.get`. The table is gone, so those statements fail.
- **Newer build, unmigrated schema.** Not a constraint: a build from PR #1827
  onward never names the table, and runs the same against a database that
  still has it.

So, for any release that takes a database from before 0035 to after it:

1. Stop every instance cleanly.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0035_drop_gang_rank_cache.sql`. Cache rows are derived from
   `player_ranks`, which keeps every fact they held, so the drop loses no
   data (`0035:1-4`).
4. Start every instance on an image tag whose `gangs` plugin carries PR
   #1827, and the matching build of any other coupled migration or grants
   change the run applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No image
   tag older than PR #1827 runs against a database with 0035 applied.

## PR #1888's `grants.sql` and the builds whose upserts leave the key alone ship together

Grants change: riftal-game PR #1888 (`5f4a9fe`), in
`riftal-game/lib/resources/sql/grants.sql`, with
`0039_create_economy_balance_ensure.sql` from the same commit. Matching build:
an image tag whose `economy`, `mines`, `riots` and `ranks` plugins carry PR
#1888, which moved `economy.balance.ensure` into
`CALL economy_balance_ensure(:account_id)` and made the other three no-op
upserts assign a value column in place of the key (`economy.sql`,
`mines.sql`, `riots.sql`, `ranks.sql` at `5f4a9fe`). Source: riftal-game#464.
Related: `grants-revoke-check.sh`, as in PR #923's entry.

What PR #1888 does (`grants.sql` at riftal-game `main` `278bb74`):

- Revokes INSERT and UPDATE (account_id) on `balances` from
  `riftal_role_economy` (`:67`), leaving it SELECT and EXECUTE on
  `economy_balance_ensure` (`:63-64`), the DEFINER procedure 0039 creates.
- Revokes UPDATE (world_name) on `mine_progress` from `riftal_role_mines`
  (`:53`), UPDATE (world_name) on `riot_state` from `riftal_role_riots`
  (`:57`), and UPDATE (account_id) on `player_ranks` from `riftal_role_ranks`
  (`:111`).

Every run from then on applies those REVOKEs.

Why the two cannot be split:

- **Older build, newer grants.** A build from before PR #1888 creates each
  row with a no-op upsert that assigns the key:
  `ON DUPLICATE KEY UPDATE account_id = account_id` in `economy.sql:15` and
  `ranks.sql:11`, and `world_name = world_name` in `mines.sql:14` and
  `riots.sql:12`, all at `5f4a9fe^`. MySQL checks INSERT and UPDATE on every
  assigned column before it looks for a duplicate, so every `ensure` call
  fails: the economy one with ERROR 1142, the other three with ERROR 1143.
  Reproduced on mysql:8 8.4.13 with a stand-in table and role: the same
  upsert succeeds under the earlier grants, is refused with ERROR 1143 on a
  key not yet in the table once UPDATE on the key is revoked, and with ERROR
  1142 once INSERT is revoked.
- **Newer build, older grants.** Not a constraint: a build from PR #1888
  onward calls `economy_balance_ensure`, which 0039 creates and the same file
  grants in the same run, and its other three upserts assign columns every
  earlier file grants UPDATE on.

So, for any release whose run applies a `grants.sql` from PR #1888 onward to
a database whose last run applied one from before it:

1. Stop every instance cleanly, then run `grants-revoke-check.sh` as in PR
   #923's entry, step 1, with the same removals of stopped containers and
   instance definitions of the older tag.
2. Back up as in The window's backup and restore, above, and record the set
   name. Restoring it is a rollback only until the first instance on the new
   tag admits a player; after that it is Nasir's call, never a rollback.
3. Run the migrations and confirm `schema_migrations` records
   `0039_create_economy_balance_ensure.sql`. Confirm the REVOKEs held with the
   command in PR #923's entry, step 3, once for each of
   `riftal_role_economy`, `riftal_role_mines`, `riftal_role_riots` and
   `riftal_role_ranks`: the `balances` line grants SELECT alone, and no UPDATE
   list names `world_name` on `mine_progress` or `riot_state`, or
   `account_id` on `player_ranks`.
4. Start every instance on an image tag whose plugins carry PR #1888, and the
   matching build of any other coupled migration or grants change the run
   applied.
5. Rollback is an image tag that meets the same condition. Until the first
   instance on the new tag admits a player, it can also be the restore in
   When a restore is a rollback, above; after that, nothing else. No
   `economy`, `mines`, `riots` or `ranks` build older than PR #1888 runs
   against a database whose grants came from PR #1888 onward.

## No rollback to a plugin build from before riftal-game PR #454

An image tag whose plugins were built from before riftal-game PR #454
(`cea814f`) is never a rollback target, serial or by restore. The bar is
permanent.

What the release that first ships `grants.sql` leaves: its run creates the
file's roles and grants and provisions one login per
`RIFTAL_DB_PASSWORD_<NAME>`, the six of ADR 008 item 1 (`accounts`,
`economy`, `gangs`, `mines`, `ranks`, `riots`;
`../migrations/run-migrations.sh:304-331`). Neither rollback undoes any of
it:

- Serial: nothing runs against the server, so every role, grant, login and
  password stays as that run left it.
- By restore onto the same server: `restore.sh` drops and recreates only the
  database (`restore.sh:172-174`). Roles, logins and their grants live in the
  `mysql` schema and stay, procedure grants included: on mysql:8 8.4.11,
  `mysql.tables_priv`, `columns_priv` and `procs_priv` held 12, 30 and 6 rows
  for the schema before the drop and the same after it. The pre-#454
  release's run changes none of it: given that release's absent
  `GRANTS_FILE`, or any `RIFTAL_DB_PASSWORD_*`, it refuses before connecting
  (`run-migrations.sh:83-86`); given neither, it applies no grants (`:268`)
  and provisions no login.
- By restore onto a fresh server: no role or login exists.

Which login a pre-#454 build connects as: its config's `database.username`.
Each plugin's `resources/config.yml` has named its own login, with
`password: ""`, since the plugin's scaffold: `economy` (PR #60, `f55afcc`),
`mines` (PR #121, `48f1e8d`), `riots` (PR #146, `cca42db`), `gangs` (PR #148,
`2ba7d0f`), `ranks` (PR #174, `bd8f121`). None connects as `accounts`: that
plugin starts at PR #473 (`11d8997`). The password comes from
`database.password` alone: `DatabaseSettings::fromConfig` takes no
environment before PR #454
(`lib/src/RiftalGames/Lib/Database/DatabaseSettings.php:38` at `cea814f^`).

Why no pre-#454 build runs under what either rollback leaves:

- With the shipped empty password, a login the window provisioned refuses
  it, `ERROR 1045 (28000): Access denied for user 'economy'@'localhost'
  (using password: NO)` on mysql:8 8.4.11, and on a fresh server the login
  does not exist. Every database plugin fails to enable.
- Giving that build a password means writing it into its `config.yml` under
  `/data/plugin_data`, on the world volume every backup set tars, which ADR
  008 item 5 forbids (riftal-pm `docs/decisions/008`). Pointing it at root
  instead is the exposure that ADR's Context describes. Neither is a rollback
  step.
- Authenticated anyway, `gangs` and `economy` fail on the window's grants. As
  `gangs`, a build from before PR #217 (`a113487`) raises the gang total
  with a direct `UPDATE`, which every `grants.sql` version denies: `ERROR
  1143 (42000) ... for column 'cumulative_contribution_minor_units'`. As
  `economy`, a pre-#454 credit's `UPDATE balances SET balance_minor_units`
  gets ERROR 1143 under any file from PR #923 on. Both reproduced on mysql:8
  8.4.11 under the file at `7fa533e`. Every pre-#454 `gangs` build is also
  older than PR #712, and every `ranks` build older than PR #675, so the 0015
  and 0014 entries bar them wherever the run applied those migrations. Only
  `mines` and `riots` would pass on privileges, and only under a file from
  before PR #1888 (Audited `grants.sql`; PR #1888's entry). They still fail
  to authenticate.

The bar is not lifted for `mines` and `riots`, because the only way past
authentication is a credential on the world volume. It costs no reachable
rollback: no production deploy predates PR #454, so a production previous
tag is a pre-#454 one only if such a tag is first deployed new, which fails
on authentication the same way. A window
whose previous tag would be one has only the retry path in When a restore is
a rollback, step 3; if that cannot finish, the server stays down and it is
Nasir's call.

## `riftal_dev` and the wipe's `RIFTAL_DEV_ENV=1` belong to the dev stack

No alpha, production or rig stack names its database `riftal_dev`, and no
alpha, production or rig wipe run is given `RIFTAL_DEV_ENV=1`. Both are
reserved for the shared dev stack, `../images/compose.yaml`
(`../images/README.md`, Reserved for the dev stack). The one other place
`riftal_dev` may appear is riftal-infra#1110's selftest, which creates it in
throwaway `mysql:8` containers as a fixture for the script, not a stack the
wipe serves.

The reservation is a standing rule. It exists for the wipe's dev path, which
riftal-infra#1110 is to build to the steward rulings on riftal-pm#1312 and
riftal-pm#1314. That path takes two keys, both required, each matched
exactly: `RIFTAL_DEV_ENV=1` in the wipe's own environment, and a
`MYSQL_DATABASE` of `riftal_dev` present on the target server. The two keys
gate every wipe that clears a level with no build, default or non-default.
With both, such a level is cleared: afterwards core generates a default level
fresh on the next boot, and a non-default level is left absent. Any other
combination refuses the wipe, `RIFTAL_DEV_ENV=1` against another database
included. A stack outside the shared dev stack carrying either value is one
key away from the dev path, and both would make the wipe treat it as dev. The
ruling reverses if one does.

## A release built from main needs the two feedback passwords in the secrets file first

The production compose of every release built from riftal-infra#1795 on reads
`RIFTAL_DB_PASSWORD_FEEDBACK` and `RIFTAL_DB_PASSWORD_FEEDBACK_WORKER` as required
variables, so a secrets file placed before them stops every compose command of the
new tree, `ps`, `logs` and `stop` included, and a repair release is no exception.
The step that adds the two to a file already there is in `GO-LIVE.md`, "Place the
secrets". Run it before the first compose command of the new tree. The old tree
does not read the names, so it can be run while the old stack is up.

## The feedback worker in a rollout

Both compose files run together every time, and `--remove-orphans` is never used.
The worker stops before `migrate`, with `dcf stop feedback` (`GO-LIVE.md`, "The
feedback agent"), and starts last, straight after the rollout, with `dcf up -d
feedback`, since it shares the database whose migrations `migrate` runs. A worker
left stopped sends no alerts, no item posts and no digest, and a safety record
written meanwhile waits unsent until it runs again. The items catch up by themselves.

A worker that posts every saved item in full (riftal-infra#1812) runs on production
only once the new privacy note is public. Both images carry one tag and the migration
is in the ops image, so the release is the usual new pair and one short restart: the
note is public, the worker stops, `migrate`, the instance, the worker last. Then one
real `/feedback`, read in Discord: the words are complete, a typed
`https://example.com` is not clickable, and nobody is pinged. An earlier worker runs
on the new tables unchanged (0060's entry in Audited migrations), so a rollback
needs no step back in the database.

An image tag built before `RiftalFeedback` joined the roster stops the boot on a
`RIFTAL_PLUGINS` that names it. A rollback to such a tag takes `RiftalFeedback` out
of `RIFTAL_PLUGINS` in the same step, and stops the worker first, since its login
and tables stay in the database.

## What fills the host's disk: not yet applied on the live host

Every service of `deploy/production/compose.yaml` and `feedback.compose.yaml` caps its
log with `json-file`, and `check_production_compose.py` refuses one that does not
(riftal-infra#1888). A container made before that keeps its old, unlimited log until it
is recreated. `dc` is the function in "This update on the live host".

**The release that carries this goes by hand.** The compose file differs beyond the
tag, so `riftal-deploy.sh plan` classes it RED and `go` refuses it (`classify`, the
`bundle` comparison).

| Thing | Largest it can reach | What bounds it |
|---|---|---|
| `instance` log | 500 MB | 10 files of 50 MB |
| `mysql` log | 100 MB | 5 files of 20 MB |
| `backup` log | 50 MB | 5 files of 10 MB |
| `migrate` log | 30 MB | 3 files of 10 MB |
| `feedback` log | 50 MB | 5 files of 10 MB |
| Binary logs | not a size: 30 days of writes | `--binlog-expire-logs-seconds=2592000`, purged as a file rotates, so a little over 30 days; a file is at most 1 GiB, MySQL's default |
| Backup sets | 16 sets | `BACKUP_RETENTION` 10 + `BACKUP_RETENTION_DAYS` 7 - 1, which `retention-selftest.sh` asserts; plus the set being written, and a `.partial` from a killed run until the next run sweeps it |
| Old images | no bound | nothing removes them |

The logs add up to 730 MB. `riftal-deploy.sh` reads the whole instance log for its
`Done (` line (`stop_game`) and its joins and leaves (`players_on`), and the backup log
for its last run, which 500 MB and 50 MB hold at a game's normal rate; that rate is not
measured. A `Done (` line rotated away makes `stop_game` treat the game as not started
and stop it as a container with `-t 120`, not by its console. Also unbounded: the MySQL data, the world volume, which grow
with players, and one `release-<tag>` tree in the service user's home for each release.

**What a set needs on disk is not measured.** Read it, without changing anything, from
the running backup container, and read the whole host's use with `docker system df`:

```sh
dc exec -T backup sh -c 'du -sm /backups/*'
dc exec -T mysql sh -c 'du -ch /var/lib/mysql/binlog.0* | tail -n 1'
```

At the defaults `/backups` holds at most 16 times the largest set, plus the one being
written.

**Remove an old image.** `riftal-deploy.sh back` reads the previous tag from the first
word of `~/.riftal-deploy/previous` and needs both `riftal/pocketmine-mp:<tag>` and
`riftal/backup:<tag>` on the host, and its tree (the second word). Keep the running tag
and that one. `riftal-deploy.sh status` prints them as `current <tag>, previous <tag>`.

```sh
docker image ls --format '{{.Repository}}:{{.Tag}} {{.ID}} {{.Size}}' | grep -E '^riftal/(pocketmine-mp|backup):'
docker image ls --digests --filter 'reference=ghcr.io/riftal-games/*'
docker rmi riftal/pocketmine-mp:<old tag> riftal/backup:<old tag>
docker rmi ghcr.io/riftal-games/riftal-release@sha256:<its digest> ghcr.io/riftal-games/riftal-ops@sha256:<its digest>
docker image inspect riftal/pocketmine-mp:<previous tag> riftal/backup:<previous tag> >/dev/null && echo previous kept
```

Name each image by its tag, one release at a time. Never `docker image prune -a` or
`docker system prune -a`: the previous tag is an image no container uses, and they
take it. `fetch` leaves the registry copy by digest beside the local tag, and the layers
stay until both are removed. Docker refuses to remove an image a container uses. Leave
the `mysql@sha256` image, and the previous release's tree, which `back` needs.

## This update on the live host: feedback in chat only

The live host has run `2026-12-15-corecc65a7f-game0566ef8-infra28cf3ff` since 19:29:51Z
on 2026-12-15, from the tree `OLD`, with the feedback plugin on, the AI on and the worker
running. This update moves it to `2026-12-15-corecc65a7f-game0342eaa-infrae425234`
from a tree `NEW`: a tarball of this repository at the commit that pins that tag,
extracted beside `OLD`, with its `release` directory of images inside it. It has not
run on the live host. The steps run after Nasir's typed yes, over ssh as the service
user of rootless Docker, and nothing here uses `--remove-orphans` or restarts Docker.
The instance is stopped only by `docker compose stop -t 300 instance`, which sends
SIGTERM and waits for the game to save. Docker kills a game that has not stopped
within 300 s, so a missing `Stopping other threads` line or an exit code other than 0
is a failed stop and holds the update. A `stop` typed on its console exits 0 and, under
the instance's `restart: unless-stopped`, would be started again at once.

What changes is riftal-game `0342eaa345005a639054c7a30cf1e3cd3e1ca702`
(riftal-game#2433 and #2434), in the `RiftalFeedback` and `RiftalEffects` plugins:

- `/feedback` alone asks in chat and takes the next plain chat line as the text. The
  feedback form is gone.
- The AI's question about a text comes in chat, and the next plain line answers it.
  What became of a text is a chat line. The nine `feedback.*` cues leave
  `RiftalEffects`' config.
- The safety screens stay, and so do `/ask`, `/help`, `/privacy` and `/feedback <text>`.

Nothing else changes, read from the release run's log and from `git diff`:

- No migration. riftal-game's diff from `0566ef8` to `0342eaa` names no SQL file, so the
  newest stays 0060 and `migrate` has nothing pending. The run applied 58 on a fresh
  database, as the one before did.
- No `grants.sql` change. The `org.riftal.grants-sha256` label is
  `80c8ed06ce3ec6eac1ac567ed60727e627f2cf377b0737f2ecdfd5532ec8744e` on the new tag,
  on its N-1 and on the live tag.
- No item, pack, setting, secret, mount, network or login. The diff holds no file
  outside `feedback/` and `effects/`; the `org.riftal.resource-packs`,
  `org.riftal.script-plugins`, `org.riftal.feedback-worker` and
  `org.riftal.world-index-sha256` labels equal the live tag's, so the items pack is
  the same 1.6.2 and the worker is the same. `RiftalFeedback`'s config gains
  `listen_ticks` and `hold_ticks` and loses `question_min_ticks`; the plugin reads its
  own `config.yml` for every key the baked config lacks, so none is set by hand.
- No Compose change but the image tags. riftal-infra's diff from `28cf3ff` to
  `e425234` holds the `level-venue` workflow and scripts, a skill, the two runbooks and
  the pins, and no file under `images/`, `migrations/` or `proxy/`.
- The core is the same (`cc65a7f`). The levels' content part is the live tag's in every
  `org.riftal.levels` entry; only the part after the colon differs.
- Every phar's digest differs from the live tag's, the unchanged plugins' too, as it
  does between any two tags of this release line.

In every new shell, with the two directories filled in:

```sh
OLD=<the running tree's directory>
NEW=<the new tree's directory>
SECRETS=/etc/riftal/production/secrets.env
OLDTAG=2026-12-15-corecc65a7f-game0566ef8-infra28cf3ff
TAG=2026-12-15-corecc65a7f-game0342eaa-infrae425234
dc() { docker compose --env-file "$SECRETS" -f deploy/production/compose.yaml "$@"; }
dcf() { dc -f deploy/production/feedback.compose.yaml "$@"; }
```

1. **Load the images while the old stack runs.** It changes nothing that is running,
   so the stop is short. From `NEW`:

   ```sh
   cd "$NEW"
   cat release/record
   sha256sum "release/images-$TAG.tar"
   MYSQL="$(sed -n 's/^    image: \(mysql@sha256:[0-9a-f]\{64\}\)$/\1/p' deploy/production/compose.yaml)"
   grep -c "$MYSQL" "$OLD/deploy/production/compose.yaml"
   MYSQL_IMAGE="$MYSQL" bash deploy/transfer-images.sh load release
   docker image inspect --format '{{.Id}}' "riftal/pocketmine-mp:$OLDTAG" "riftal/backup:$OLDTAG"
   ```

   The record holds `R_ID=a0d84758...12af4`, `B_ID=36540725...11fa` and
   `ARCHIVE_SHA256=9ec3342f...175f`.
   The `sha256sum` equals that `ARCHIVE_SHA256`, the `grep -c` prints `1` and `load`
   prints `pair check ok`. The last command prints two ids: the old images stay for the
   way back. Anything else stops here, and nothing has changed on the host.

2. **Back up.** From `OLD`, stop the worker and take the custody check, then stop the
   instance cleanly and take one set:

   ```sh
   cd "$OLD"
   dcf stop feedback
   docker run --rm -i -m 1g --cpus 1 --network none -v riftal-world:/data:ro \
     "riftal/backup:$OLDTAG" bash -s <<'EOF'
   set -e
   cd /tmp
   shopt -s nullglob
   cat /data/log_archive/*.log /data/server.log \
     | awk '/\/INFO\]: Loading server configuration/ { n++ } { print > sprintf("life-%03d.log", n) }'
   /opt/riftal/ops/deploy/custody-alert-check.sh life-*.log
   EOF
   ```

   The pass is exit 0 and one `CUSTODY OK:` line. `CUSTODY ALERT` or exit 2 holds the
   update: stop and tell Nasir. Then:

   ```sh
   A="$(dc ps -q instance)"
   T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
   dc stop -t 300 instance
   docker wait "$A"
   docker logs --since "$T1" "$A" 2>&1 | grep -F 'Stopping other threads'
   dc logs --no-color --tail 3 backup
   ```

   The pass is `0` from `docker wait` and the `Stopping other threads` line. On anything
   else nothing was written yet: `dcf up -d mysql backup instance feedback` brings the
   old stack back, and a second unclean stop is a stop for Nasir. Read the backup log
   again until its last run ended at its `pruning` lines or a `backup-loop: run at
   <time> failed` line with no `dumping database` after it, then:

   ```sh
   dc stop -t 10 backup
   dc run --rm backup /opt/riftal/ops/deploy/backup.sh
   SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
   docker run --rm -m 1g --cpus 1 --network none -v riftal-sets:/backups:ro \
     "riftal/backup:$OLDTAG" grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
   ```

   The pass is the `complete at` line, then `capture_mode.riftal-world: stopped` and a
   `capture_fence: <id>` line. Write the set's name down. Anything else, stop and tell
   Nasir.

3. **Migrate as root.** From `NEW`, the grants check, then `migrate`:

   ```sh
   cd "$NEW"
   docker run --rm --network none "riftal/backup:$OLDTAG" cat /opt/riftal/sql/grants.sql >"/tmp/grants-$OLDTAG.sql"
   docker run --rm --network none "riftal/backup:$TAG" cat /opt/riftal/sql/grants.sql >"/tmp/grants-$TAG.sql"
   INSTANCE_IMAGE=riftal/pocketmine-mp INSTANCES_DIR=instances \
     bash deploy/grants-revoke-check.sh "/tmp/grants-$TAG.sql" "$TAG" "$OLDTAG=/tmp/grants-$OLDTAG.sql"
   dcf run --rm migrate
   ```

   The check ends in one `GRANTS REVOKE OK:` line, and exit 1 or 2 stops before
   `migrate`. `migrate` prints `binlog-check: PASS` and `nothing pending, <n>
   migration(s) already applied`, then each login as `provisioned`. Any `applied <n>
   pending migration(s)` line means the tag holds a migration this update does not
   name: stop and tell Nasir. A failed migration is "A migration that fails partway":
   no instance has started on the new tag, the set from step 2 applies and Nasir is told.

4. **Swap the tag and start.** Name the services; a bare `dcf up -d` would start the
   worker before the instance is read:

   ```sh
   T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
   dcf up -d mysql backup instance
   docker inspect --format '{{.State.Health.Status}}' "$(dcf ps -q instance)"
   dcf logs --no-color --no-log-prefix --since "$T" instance \
     | docker run --rm -i -m 1g --cpus 1 --network none "riftal/backup:$TAG" \
       bash -c 'cat >/tmp/boot.log && exec /opt/riftal/ops/images/loads-check.sh /tmp/boot.log'
   dcf logs --no-color --since "$T" instance | grep -F -e 'Dev gate closed' -e 'Enabling RiftalFeedback'
   dcf exec -T instance sha256sum /data/resource_packs/riftal_items_RP.mcpack
   ```

   Repeat the `inspect` until it prints `healthy`. The pass is one `LOADS PASS:` line, the
   `Dev gate closed: operator item creation is off` line, one `Enabling
   RiftalFeedback v...` line and, from `sha256sum`, the digest
   `1a8fbbd1eae9ba761e0415de9395c41d5a8d047cf5c1d6dc8d352115a142eee0`, the items pack 1.6.2
   a client is sent. The instance takes the bind and the advertised address from
   `$SECRETS`, as before. `docker ps -a --format '{{.Names}}'` shows one `instance`
   container. An instance that does not start is the way back below.

5. **Start the worker, last.**

   ```sh
   dcf up -d feedback
   dcf logs --no-color feedback
   ```

   The log holds `started`, then `key read` and `webhook read`. A `no key` or `no
   webhook` line means the folder lost a file: it is not part of this update, and Nasir
   places it as `GO-LIVE.md`, "The feedback agent", step 3, says.

6. **Prove it with real commands.** Join in the real client, and read the chat: one line
   that names `/ask` and `/feedback` comes a few seconds after the player stands in
   their cell. Then send these, in this order:

   - `/help how do I sell`. The client sends the text, and an answer comes back in
     chat from the help book. A client that answers `/help` itself, with no answer from
     us, is a stop.
   - `/ask how do I sell`. The same answer shape, and a question the book does not cover
     gets the miss line with a pointer to `/feedback`.
   - `/feedback` alone. No form opens: a chat line asks for the text. Type one plain
     line and send it. It is shown back to its writer and nobody else sees it, and within
     about 10 seconds the item stands in the owner's channel with its words complete, a
     typed `https://example.com` is not clickable, and nobody is pinged. A question
     about the text, when the AI has one, comes in chat within about 10 seconds, and the
     next plain line answers it.
   - `/feedback` with a short text after it: saved, and its outcome is a chat line.
   - `/privacy`: three lines.

   A posted item writes no log line: the worker logs only `digest posted`, and a
   failure shows as `post failed`, `an item was refused by Discord and goes out as a
   fixed line` or `the answer to a post held no message id`. So read the channel and
   the counts. The counts hold no words:

   ```sh
   dcf run --rm migrate bash -c 'MYSQL_PWD="$MYSQL_PASSWORD" mysql --host="$MYSQL_HOST" --port="${MYSQL_PORT:-3306}" --user="${MYSQL_USER:-root}" --database="$MYSQL_DATABASE" -e "SELECT (SELECT COUNT(*) FROM feedback_record WHERE posted_revision < revision) AS due, (SELECT COUNT(*) FROM feedback_message) AS messages"'
   ```

   Before the first `/feedback` of this update `due` is `0`. After each item `due` is
   `0` again within a minute and `messages` has risen by one. A form that opens for
   `/feedback`, no item in the channel, no help answer or no join line, or `due` not
   falling to `0` within a minute, is a stop: `dcf stop feedback`, and tell Nasir.

### The way back

Nothing in this update touches the database or the grants, so the old tag runs on it
as it stands, with or without a player having joined, and no restore is needed. At any
step after 2:

```sh
cd "$NEW"
dcf stop feedback
A="$(dcf ps -q instance)"
dcf stop -t 300 instance
docker wait "$A"
dcf logs --no-color --tail 3 backup
```

Read the `backup` log again until its last run ended at its `pruning` lines or a
`backup-loop: run at <time> failed` line with no `dumping database` after it, since
the new tag's `backup` starts a run as soon as step 4 brings it up. Then, with
nothing running, replace it:

```sh
dcf stop -t 10 backup
cd "$OLD"
dcf up -d --no-deps mysql backup instance feedback
```

A `backup` replaced in the middle of a run is killed after its 10 seconds, its cleanup
never runs, the capture fence stays up and refuses stash and vault withdrawals and
auction collects, and its lock fails the old tag's first run. Skip the `stop` lines of
the instance where it never started on the new tag. The old tag opens the
feedback form again for `/feedback` alone and for the AI's question, and answers an
outcome on the action bar. A restore of the set from step 2 is only for damaged data,
and only until the first player has joined; after that it is Nasir's call (When a
restore is a rollback).

## The update that carries migrations 0066 to 0076

The live host runs `2026-12-21-corecc65a7f-gamee299686-infraa536e76`, riftal-game
`e299686c`, with migrations to 0060. The next tag is
`<date>-coredcf02ab-game<7 of the built commit>-infra<7 of this repository's HEAD at the
release run>`. Its infra part is the HEAD the release run checks out, so no commit
can name the tag before the run has printed it.

This is not the update "This update on the live host" describes. That section stays
as the pattern for the steps it shares with this one. `riftal-deploy.sh` is installed
on the live host, under its own state directory, and it brings the images and the tree:
`riftal-deploy.sh fetch <tag> <release digest> <ops digest>` pulls both by digest from
the registry, and the tree is the tag's `deploy/` and `instances/`. What differs:

- `riftal-deploy.sh plan` classes it RED: the core image differs (`cc65a7f` to
  `dcf02abd`), the pit's content differs, and `compose.yaml` differs beyond the tag.
  `go` refuses a RED, so the update is by hand. It is also AMBER, since the
  migrations and `grants.sql` differ. `go` and `back` both stay refused for this
  release, which leaves the deployer unable to take a wrong turn; only its record of
  the previous tag, `previous` in its state directory, is set by hand at the start
  step so that `status` and the next `go` name the right tags.
- Only the pit's content differs between the locks at `a536e76` and `main`: farm,
  lumber, mine_a, mine_b, mine_c, plots and quarry hold the same `content_sha256`. The
  instance serves `pit`, `lumber`, `quarry` and `plots`, and a host that already has
  `worlds/pit` keeps it: the start only logs `LEVEL DIFFERS pit`. The pit takes the
  new level by `LEVEL-REPLACE.md` (step 3 and 4 with `ZONE=pit`, as in "The pit
  without the block letters"), in the same window, after the window's set and before
  `migrate`. The rim road, tower parapet and stair post fixes and the gate hall
  corridors are in it.
  - What the swap loses: the whole `worlds/pit` folder. Every block changed since the
    last seed is gone (the mines come back freshly built, and any rare ore seeded
    and not yet mined goes with them; its `rare_seeds` rows stay `seeded` until the
    mine's next reset expires them, and its daily caps count them), and so is
    anything held by the level's containers and entities, and `level.dat`. That
    includes whatever stands in the eleven shared station furnaces, which keep their
    contents in the level and not in any owner's inventory; testers are told ahead to
    empty them.
  - What survives: `players/` (inventory and ender inventory), `plugin_data/`, and the
    shared database (balances, stash, vault, ranks, custody records). A stash belongs
    to the player. A cell furnace goes back to its owner's ender inventory when the
    owner quits or at a clean stop, so none should stand in the level at the swap. An
    owner entry outlives a stop that was not clean, and a return that waited. The
    first command of `LEVEL-REPLACE.md` step 3 reads
    `plugin_data/RiftalCells/furnace-owners.json` and refuses the swap on any entry or
    on a file the plugin would not read; what to do then is written there. The `plots`, `lumber`
    and `quarry` levels are not touched. A saved position may land inside the new
    geometry, as in `LEVEL-REPLACE.md`.
- A full stop, as for any migration that drops a routine: 0074 drops
  `gangs_ledger_contribute` and `gangs_vault_deposit`, 0075 drops
  `economy_listing_purchase` (A migration that drops a routine, above). Every
  instance and the worker stop first, the `backup` service stops before the window's
  one `backup.sh` run, and nothing starts again until `migrate` has exited 0 with
  `applying grants from <file>`. The one exception is the furnace reopen below: the
  live tag's instance and `backup` service are started again from `OLD`, on the schema
  as it was, so that the owner a furnace entry names can join.
- The order is the stop, the window's set (it holds the old pit, and is the restore),
  the level swap and its check, with one repeat: when the furnace check sends the old
  build up again, the instance is stopped cleanly after it and a new set is taken and
  verified, and that set is the window's set from then on; the earlier one is void
  (`LEVEL-REPLACE.md` step 3), `migrate`, the start, the worker. The swap comes
  before `migrate` so that a failed swap touches no schema, and a failed `migrate`
  leaves a level that renames back.
- `migrate` prints `applied 9 pending migration(s)`, with `applying` lines
  for exactly 0066, 0068, 0070, 0071, 0072, 0073, 0074, 0075 and 0076, in that
  order, and not `nothing pending`. Any other line, or any other number, is a stop.
  A fresh database applies 67. There is no 0067 and no 0069.
- 0072 rebuilds `economy_ledger` (`ALGORITHM=COPY`) at about 17 microseconds a row.
  Nobody may read the live ledger ahead of the window, so its size is not known: the
  migrate step counts its rows once the game is stopped and prints the estimate
  beside the time the run took. A ledger of 200,000 rows took about 3.5 seconds on
  MySQL 8.4.
- `grants-revoke-check.sh` finds no REVOKE in this `grants.sql`, so it passes.
  `migrate` applies the grants file after the migrations, which gives back the
  `EXECUTE` grants 0074 and 0075 dropped.
- The new compose gives `mysql`, `backup` and `instance` log caps (instance 10 files
  of 50 MB, `mysql` 5 of 20 MB, `backup` 5 of 10 MB, `migrate` 3 of 10 MB, the worker
  5 of 10 MB), `BACKUP_RETENTION_DAYS` (7 unless the secrets file sets it) and
  `restart: unless-stopped`, so the running containers differ from their new
  definitions and Compose replaces each one it is asked to start. A recreated
  container's `docker logs` go with it; the game's own log stays in `/data`.
  - `mysql` is replaced once, on purpose, at the start of the migrate step, from the
    new tree: `docker compose up -d --no-deps -t 120 mysql`, a 120 second stop grace
    (its default is 10), a wait for `healthy`, and a read that its log caps are the
    new ones. A bare `docker compose run migrate` would replace it too, through the
    dependency and with the short grace, and under the step's own reads, so every
    `migrate` call in this update is `run --rm -T --no-deps migrate`. The step fails on
    any `NOT AS EXPECTED` line, a changed mysql container included.
  - `backup` and `instance` are started afterwards with `up -d --no-deps`, `backup`
    first, since `instance` only waits for `backup` to have started.
  - Going back leaves `mysql` as it is: a second replacement from the old tree adds
    nothing.
- Every `plan` and `status` in this update is called from a release tree's own copy of
  `riftal-deploy.sh` (`release-<tag>/deploy/riftal-deploy.sh`), never from the copy
  installed in the host's `~/bin`. The copy at `a536e76` stops the game with a `stop` on
  its console, which `unless-stopped` undoes at once. The `sha256` of the installed copy
  is read beside the new tree's before the window. Any later `go` comes from its
  release tree too, or the installed copy is replaced as a step of its own, under the
  same yes as the update.
- The instance is stopped as a container, `docker compose stop -t 300 instance`, which
  works for the live container (`on-failure`) and for the new one (`unless-stopped`). A
  `stop` typed on the new container's console exits 0, and `unless-stopped` starts the
  game again at once.
- Measured on the live host, 2026-12-30, with nobody online: the game was unreachable
  for 82 seconds, from the window's stop mark (15:35:05Z) to the healthy new instance
  (about 15:36:27Z). The steps' own times in that time, in seconds: the stop step 17
  (worker and instance stopped in about 1, a 5 second wait, then the backup service's
  10 second grace before it was killed; it takes no set), the set, one `backup.sh` run
  and its read-back, 2, the furnace check and the level swap 1, the check that the new
  pit hashes to its manifest, the image's label and the lock's content, with the old
  level whole beside it, 1, the migrate step 10 (MySQL replaced from the new tree and
  back to healthy, the reads before the migration, and the nine migrations with the
  grants themselves 1), and the start of `backup` and the instance up to healthy 6.
  They add to 37, and the other 45 or so seconds are the pauses between one step
  ending and the next being started by hand; the outputs' times resolve to a second.
  A `go` has no such pauses. After healthy, and not downtime: the start step's checks
  took 16 more seconds (a 15 second wait, then the boot log, ports, allow-list and the
  deployer's record), the feedback worker's start and its log read 5, and the closing
  reads 2.
  - The `backup` container ended with exit code 137 at the stop, since `backup-loop.sh`
    does not act on SIGTERM within the 10 second grace. Its last run had ended, and the
    set taken afterwards verified whole.
- Once the instance is healthy, a client's server list still shows the name and the
  player count. The instance starts with `--enable-query=0` and takes six
  unfinished NetherNet negotiations per address (`README.md`), and the list is where
  a regression in either shows first.

The way back is "The way back" above, with these differences. The previous tag runs
on the migrated schema and `grants.sql`, which the audits above list as not
coupled, so the swap needs no restore. What the old build cannot do on it: cancel or
expire an open buy order, which keeps its coins escrowed in the order row until a
newer build runs again; enforce a mute or a ban; show a gang leave notice. A restore
of the window's set is only for damaged data, and only until the first player has
joined. The old tree's `dcf up -d` starts the old compose, without the new log caps.

The start from the old tree names `backup`, `instance` and `feedback`, and not `mysql`:

```sh
cd "$OLD"
dcf up -d --no-deps backup instance feedback
```

Naming `mysql` would replace it with the old tree's definition, which has no log caps,
under the default 10 second grace. `mysql` is started from the old tree
(`dcf up -d --no-deps -t 120 mysql`) only when it is not running healthy.

The old build does not need the old pit back. Rolling an image tag back never rolls a
level back (ADR 009 item 7), and what the new pit changes is geometry: walls and
posts closed, free-passage boxes widened in the index the image carries. The old
build then logs `LEVEL DIFFERS pit` and runs. The old pit is put back, by rename, only
before the new tag has started (it loses nothing), or by Nasir's decision after the new
tag has run, which loses what happened in the new pit (`LEVEL-REPLACE.md`, Rollback).
`.replaced-pit-<stamp>` and the window's set, the newest one taken when a furnace
check reopened the old build, stay out of retention until the swap is signed off.

## Watching the host, `riftal-watch.sh`: not yet applied on the live host

`deploy/riftal-watch.sh` is one check, run every minute by a systemd user timer as the
service user that runs `riftal-deploy.sh` (riftal-infra#1885). It runs on the host and
not in a container, since no container is given the Docker socket. It posts to the alert
webhook the feedback worker already uses, one message when a condition starts and one
when it ends, never a stream:

| Condition | Starts when | Ends when |
|---|---|---|
| game | the instance container is missing, stopped, `starting` or `unhealthy` for 5 minutes, or Docker does not answer for 5 minutes | it is `healthy` |
| backup | no complete set exists, or the newest is older than two `BACKUP_INTERVAL_SECONDS` (read from the backup container, else 21600) | a newer complete set exists |
| disk | free space where Docker keeps its data is under 10 GiB | it is back at 12 GiB |

A `.partial` and the `.lock*` folders are no set. The 10 GiB is chosen, not measured: a
release fetch lands two images, a set needs room for its dump and its world copies and
the binary log keeps growing, so it leaves days to act. The 2 GiB between start and
end stops a value that hovers at the limit from alternating. A post that fails is
recorded as sent only after the webhook answers 2xx, so the next run tries again; a
start that was never delivered and is already over sends nothing. The texts hold no
address, token, player name, host name or path, and mention nobody:

- `Riftal alert: the game server has not been healthy for 5 minutes (<reason>).`, with
  reason one of `the container is missing`, `there is not exactly one instance
  container`, `the container is stopped`, `it is still starting`, `its health check
  fails`, `Docker does not answer`
- `Riftal alert over: the game server is healthy again.`
- `Riftal alert: the newest complete backup set is more than <N> hours old.` and
  `Riftal alert: there is no complete backup set.`
- `Riftal alert over: a new complete backup set exists.`
- `Riftal alert: free disk space for the containers is under 10 GB.` and
  `Riftal alert over: free disk space is back above 12 GB.`

**A planned deploy does not page.** While `riftal-deploy.sh`'s lock is held by a live
process, the game condition waits, for at most 45 minutes of the game being down. A
lock that records a start time and a boot is held only by that very process; a lock
with a pid alone is held by any live process of it. A stuck deploy still alerts at 45
minutes, and a lock left by a killed run never waits.

**The webhook.** It is `alert_webhook` in `/etc/riftal/production/feedback`, owned by
container uid 1000, which the service user cannot open (`GO-LIVE.md`, the feedback
step). The watch reads, in order: `~/.riftal-watch/alert_webhook`, a copy the owner
places once, which is the only source that works while Docker is down; and, when Docker
answers and that file is absent, a one-off `riftal/backup` container run as 1000:1000
that prints it. With Docker down and no own copy the watch cannot post and logs `the
alert webhook cannot be read now` once, so the owner's copy is what keeps "Docker is
down" from being silent. The address is accepted only in the form `Webhook.php` accepts,
is held in a variable and goes to curl on its stdin (`--config -`), so it is on no
command line, in no `ps`, `docker inspect`, log or message. With no webhook the log
holds `no alert webhook is set, so no alert can be posted` once, and again only after
it was set and went. Every docker and curl call has a timeout, and a run that finds
another live run does nothing.

Install, not yet done; the owner does it on the host, in the service user's own shell:

```sh
install -d -m 0700 ~/.riftal-watch
install -m 0755 deploy/riftal-watch.sh ~/riftal-watch.sh
read -rsp 'value: ' V; (umask 077; printf %s "$V" >~/.riftal-watch/alert_webhook); unset V
mkdir -p ~/.config/systemd/user
```

`~/.config/systemd/user/riftal-watch.service`, with `DOCKER_HOST` set to the service
user's rootless Docker socket, which a user unit does not inherit:

```ini
[Unit]
Description=Riftal host watch, one check

[Service]
Type=oneshot
Environment=DOCKER_HOST=unix://%t/docker.sock
ExecStart=%h/riftal-watch.sh
TimeoutStartSec=300
```

`~/.config/systemd/user/riftal-watch.timer`, then `systemctl --user daemon-reload` and
`systemctl --user enable --now riftal-watch.timer`; lingering is already on for rootless
Docker:

```ini
[Unit]
Description=Riftal host watch, every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=10s

[Install]
WantedBy=timers.target
```

The proof that posting works is one run with a limit no host can meet:
`RIFTAL_WATCH_DISK_MIN_MB=99999999 ~/riftal-watch.sh` posts the disk start, and the
next timer run posts its end. Read the log with `journalctl --user -u riftal-watch`.
The self-test is `deploy/riftal-watch-selftest.sh`, run in CI with a fake docker, curl,
df and clock. Nothing has run on the live host.

## The host deployer, `riftal-deploy.sh`

`deploy/riftal-deploy.sh` runs the steps of "This update on the live host" as one
script for the service user, each condition a person read for a refusal
(riftal-infra#1826). The release run rehearses it on a throwaway production stack
of the release's own images (`release-rehearsal.sh`, riftal-infra#1829): `status`,
`plan`, `go`, `back`, and a `go` onto a new image that never turns healthy, which
must come back by itself. It is installed on the live host, in the service user's
`bin`, with its own state directory, and the updates of 2026-12-19 and 2026-12-20 ran
through a `go` of it: the game stopped to healthy in 11 seconds. The installed copy
read on 2026-12-30 is the file as of 2026-12-17 and carries no later change, so a
release tree's own copy is what `plan`, `status` and `go` are called from
("The update that carries migrations 0066 to 0076"). Run it with
`RIFTAL_DEPLOY_STATE` set to that directory. The images come from the registry by its
`fetch`, and the new tag's tree is extracted beside the running one (`--tree <dir>`,
else `release-<tag>` in the service user's home).

- `status`: running and previous tag, health, players on, last set.
- `fetch <tag> <release digest> <ops digest>`: pulls both images from the private
  registry by digest (`README.md`, "Private registry"), checks each digest, that
  the two come from one build and that no local tag would move, then tags them.
  It stops, starts and recreates nothing, so it runs while the game is up. The two
  digests are in the release run's `REGISTRY RECORD`.
- `plan <tag>`: changes nothing. GREEN is the same migrations, grants, core,
  levels, MySQL digest, secret names, and compose files and instance definitions
  apart from the tag, and the same `items.yml`, read out of each image's phar
  (phar digests, commits and level hashes always differ, so are not compared).
  AMBER is changed migrations, grants or items. RED is anything else, an
  unreadable `items.yml` included, and so is a dev or test plugin in the new
  image's plugin folder, read out of the image and not from a label, or a plugin
  there whose name cannot be read. `go` takes GREEN only.
- `go <tag>`: lock, plan, an empty server (60 seconds at zero, 30 minutes at
  most; `--now` says one chat line and waits 60 seconds), custody check, worker
  stopped, game stopped as a container (`docker compose stop -t 300`, exit 0 and
  the `Stopping other threads` line), one set, grants check, migrate, start,
  health, boot checks, worker, five minutes of watching. A dev plugin in the boot
  log fails the boot checks.
- `back`: the previous tag, GREEN only.
- `unlock`: see "A deploy that was cut off", below.

The compose file of a release that moves the instance from `on-failure` to
`unless-stopped` differs beyond the tag, so `plan` classes that release RED and
`go` refuses it: the update is by hand, as in "This update on the live host", and its
stop is `docker compose stop -t 300 instance`, which the new policy leaves stopped.

Run it detached (`tmux`): a dropped ssh session between the stop and the start would
leave the game down. Players on is the larger of the status answer and the log's joins
less leaves, and no answer counts as one. Someone who joins and drops before spawning
leaves a join and no leave, so the count stays at one until a restart. A new tag that
fails its boot checks goes back once by itself if nobody has joined. Its container is
stopped with a 120 second wait, since a crashed one saves nothing: Docker kills a game
that has not stopped within the wait, its unsaved progress is lost, and one line
says when the log holds no `Stopping other threads`. A game that will not stop cleanly
in `go`, no complete set or a refused grants check starts the old tag again once. A
failed migration is left as it is, with no start and no restore; the message gives the
command that starts the stopped tag again, unless a migration itself failed (see "A
migration that fails partway"), and `back` is not that command. After a join, or a
failed worker, it stops and says so. It never removes a volume, uses `--remove-orphans`,
restarts Docker or uses sudo, and a killed run keeps its lock. It asks the game to
stop and never kills it itself; Docker does after the wait.

### A deploy that was cut off

A `go` or `back` killed midway (the ssh session, `kill -9`, a power loss) keeps its
lock, and both refuse while it is there. `riftal-deploy.sh unlock` removes it only
when the process that took it is gone: the lock records the pid, the process's start
time and the boot it ran in, so a reused pid, in the same boot or after a reboot,
does not hold it. A lock from an older run holds only a pid, and a live pid then
holds it. It also refuses while a one-off container of the project runs (a `migrate`
or `backup` the run left), naming it. Then it says the step the run reached, which
tag the instance container holds, whether it runs and is healthy, and the one command
that follows: nothing, the `up -d mysql backup instance feedback` line of the right
tree, or `back`. `back` is named only once the new tag has been started, since the
previous tag is recorded just before that. After a failed or unfinished `migrate` it
keeps the advice of "A migration that fails partway".

A `back` that was cut off never advises starting the older tree on its own, which
would skip the backup wait and the gates. Before its swap began it stopped nothing, so
the advice is nothing, or the start line of the tag that runs if the game is down. In
the swap, a game of the tag `back` was leaving that still runs healthy was not swapped:
nothing is needed, `back` can be run again, and one line starts the feedback worker
(which `back` stops first) without touching the game. A game of that tag that runs and
is not healthy may be in its own shutdown: read its log and status again. A game of
that tag that is stopped was stopped by the run, and the advice is `back` again, or the
start line of the tag it holds. Once the tag `back` returns to holds the container, a
healthy one needs nothing (and a previous-tag record that still names it is reset with
the printed line before `back` runs again), one not healthy is read again later, and
one not running is started by its own tree's line.

### After a reboot

The instance runs with `restart: unless-stopped`, so after a clean host reboot
Docker starts MySQL, the backup, the worker and the game again by itself. The game
waits up to 180 seconds for MySQL's port before it starts, since `depends_on` is not
honoured at boot (`RIFTAL_DB_WAIT_SECONDS`), and a start the engine repeats three
times under 120 seconds apart is still parked by the boot gate. Check, in order:
`docker ps` shows the four, `docker inspect --format '{{.State.Health.Status}}'` on the
instance reads `healthy`, and its log holds `Done (`. A container an operator
stopped, with `docker stop` or `docker compose stop`, stays down; start it with the
`up -d mysql backup instance feedback` line. A parked game reads `unhealthy` and its
log holds `RIFTAL BOOT LOOP`: find what refused each start, then
`docker restart` it. Stop the game on purpose only with `docker compose stop -t 300
instance`: `stop` on the console exits 0 and is started again at once.

`release-start-selftest.sh` proves the policy on throwaway containers of the real
release image: SIGTERM to PID 1 exits 0 after a save and the engine starts the game
again, `docker stop` leaves it down, and `on-failure` leaves it down after the same
SIGTERM. It does not prove a real host reboot, the rootless Docker's own start at
boot (`systemctl --user` linger), or MySQL's recovery time.
