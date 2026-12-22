---
name: add-instance
description: Split a world onto its own server instance - new definition, moving the world folder, routing players, checks, and the way back. Use when a world needs its own instance, or to rehearse a split.
when_to_use: A world is outgrowing its instance, a new world needs one of its own, or the split is being rehearsed.
argument-hint: [world-name]
---

# Add an instance

No split has happened yet. One instance runs in production, players connect to it directly, and there is no proxy. **The first split is therefore a project of its own**: it also brings in WaterdogPE, moves the public entrance to it and turns sign-in checks off on every instance behind it. Plan it with `steward`, build and rehearse it on a throwaway stack, and only then use this list. Steps marked **(proxy)** need that work done first.

On the live server the conductor runs this, inside a window announced in Discord, which Nasir posts.

## Before you start

- [ ] Which world moves, and which instance serves it now.
- [ ] An `instance_id`: short, stable, never used before. For example `plots-1`.
- [ ] A backup set taken now, with its restore tested. Its `manifest.txt` has a `capture_mode.<volume>:` line for every volume; `deploy/restore.sh` refuses a set without them, and overriding that is for a disaster with nothing better.
- [ ] A new database has nothing to back up. The runner in step 4 then creates the `backup` login with its grants, which `deploy/backup.sh` needs.

## 1. Define it

One image serves every instance. The definition makes it a particular one.

- [ ] Create `instances/<instance_id>/` with exactly two files. `image` is one line, the same tag every other instance runs. `instance.env` holds `RIFTAL_LEVEL_ZONES`, `RIFTAL_PLUGINS` and `POCKETMINE_ARGS`, with exactly one `--level-name=<zone>`. No `server.properties`, no `pocketmine.yml`.
- [ ] Leave the moving zone out of `RIFTAL_LEVEL_ZONES` until its folder is on the new volume (step 2).
- [ ] Behind a proxy, `POCKETMINE_ARGS` has `--xbox-auth=false --player.verify-xuid=0`. Every instance has `--auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0`. Write `0`, never `false`: the text is cast, and `false` counts as true.
- [ ] Add the service to the compose file, on the stack's network, with:
  - the world on a named volume, never in the container's disk
  - `restart: on-failure` with no retry limit, because Docker counts a limit over the container's whole life
  - no `command`, `entrypoint` or healthcheck of its own: the release image brings the boot gate and the healthcheck
  - `riftal-capture:/capture:ro`. Without it, or without the `RiftalCapture` plugin, every backup fails
  - a memory and a CPU limit
- [ ] Mount the new world volume read-only in `backup` as `/worlds/<volume>`. `backup.sh` saves what it finds there and does not notice what is missing.
- [ ] **(proxy)** Publish no port of the instance on the host. With sign-in off, whoever reaches it can be anyone.

## 2. Move the world

- [ ] Stop the source instance cleanly. Copying a world that is being written gives a broken copy.
- [ ] Copy the folder to the new volume. File count and total size match.
- [ ] Only now add the zone to the new instance's `RIFTAL_LEVEL_ZONES`. In the other order the first boot puts a fresh, empty level there and hides the real one: nothing lost for a mine, everybody's builds lost for plots.
- [ ] Rename the source folder, do not delete it. It is the way back.

## 3. Route players **(proxy)**

- [ ] Add the instance to WaterdogPE's config by container name. Container addresses change on restart.
- [ ] Change every routing rule and plugin setting that sends a player to that world.
- [ ] Reload the proxy.

## 4. Shared database

- [ ] Same MySQL, same database as every other instance. There is never one per instance.
- [ ] `INSTANCE_ID` is set in the container's environment, to the id you chose.
- [ ] Run `migrations/run-migrations.sh` before the first boot, with `GRANTS_FILE` and every `RIFTAL_DB_PASSWORD_<NAME>`, the new instance's logins and `RIFTAL_DB_PASSWORD_BACKUP` included ([the runner](../../../migrations/README.md)). If a pending migration drops a stored routine, every instance stays stopped until the run has finished ([why](../../../deploy/ROLLOUT.md)).

## 5. Check

Each of these catches a different failure:

- [ ] The boot log is clean, every plugin enabled, and the container is `healthy`.
- [ ] It runs the same image tag as every other instance, stopped ones included.
- [ ] Replace the container, not only restart it. The world is still there.
- [ ] A backup set taken now lists the new volume in its manifest.
- [ ] A real client joins and lands in the moved world, and its rank and balance are right. Empty or wrong means the identity did not arrive: check the sign-in settings.
- [ ] **(proxy)** Moving between the two instances works in both directions.
- [ ] A change made on one instance shows on the other: a balance, a rank, an auction listing bought from the other side.
- [ ] Rows about this world carry the new `instance_id`.
- [ ] Ticks stay healthy with players on.

## 6. Finish

- [ ] The zone is out of the source instance's list, and nothing still routes there.
- [ ] Definition, compose and proxy changes are on `main` in one pull request, with every correction this runbook needed.
- [ ] The frozen source folder stays through at least one busy evening. Removing it is Nasir's.

## The way back

**Until players write to the new copy:** stop the new instance, give the source folder its name back, route players to the source again. Ranks, money and stashes live in the shared database and never moved.

**After that,** going back means moving the world again, the same way. Check before you open it.

A restore takes the database and every instance's volume from one set. Stop every instance first: `deploy/restore.sh` refuses a volume whose `server.lock` is held, and runs in the ops image, because `mysql:8` has no `flock`. Run the migration runner after it, since a dump carries no logins.
