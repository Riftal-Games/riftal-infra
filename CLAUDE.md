# riftal-infra

Everything between the code and the players: images, server instances, the shared database, migrations, backups, releases and live updates, and the map toolkit. Gameplay is `riftal-game`'s and the server core is `pmmp-core`'s.

The parent workspace's [CLAUDE.md](../CLAUDE.md) holds what every repository shares: the hard rules, who decides, git, comments, this PC, how to talk to Nasir. This file adds what is specific here.

**This repository is public.** No addresses, local paths, account names, player details or secrets in any file, commit or pull request. A real closed alpha is live, so a mistake here can lose people's progress.

## Who does what on the live server

- The conductor runs live updates through `/deploy-release`, after a steward has reviewed the steps (Nasir, 2026-12-17). An agent building an issue never touches the live server, its data or its secrets: it changes the scripts.
- Nasir only: removing a kept backup set or a replaced level, spending money, and opening the server to more players.

## Layout

| Path | Contents |
|---|---|
| `images/` | The dev stack (`compose.yaml`, `.env.example`), the plugins and start scripts it mounts, and the release image recipe in `release/`. `core-image.sha` pins the core commit that CI and releases build on. `riftal-game-snapshot/` holds copies of the plugin configs a release ships; a release refuses when they differ from the commit it builds. `feedback-worker/` is the PHP worker that sorts player feedback |
| `instances/<instance_id>/` | One definition per running instance, exactly two files. `image` is one line, the image tag that instance runs. `instance.env` holds `RIFTAL_LEVEL_ZONES`, `RIFTAL_PLUGINS` and `POCKETMINE_ARGS`, with exactly one `--level-name=<zone>` |
| `migrations/` | The migration runner. The migrations themselves are written in `riftal-game/lib/resources/sql/migrations/` |
| `deploy/` | Release build, live update, backup and restore, wipe, and their self-tests. `production/` is the live topology, `alpha/` the earlier rehearsal one. Runbooks: `ROLLOUT.md`, `LEVEL-REPLACE.md`, `GO-LIVE.md`, `WIPE.md` |
| `designer/` | The map toolkit: zone recipes and locks in `levels/`, the Python tools and MCP server, and its own stack in `stack/` |
| `proxy/` | Empty. WaterdogPE's config goes here when the first world splits off |

## Platform facts

Verified, do not re-derive:

- **One instance runs in production**, serving `pit`, `lumber`, `quarry` and `plots` from one release image with eighteen plugins. No proxy runs.
- **Players connect directly.** Current clients join over NetherNet: `19132/tcp` for signaling and `19140-19160/udp` for media. RakNet answers on `19132/udp`. Check any change to ports, networks or firewalls against all three: a TCP-only test passes while players fail to connect.
- **The live instance checks its own players**, with `--xbox-auth=true` and `player.verify-xuid` at its default. That check is what stops one player posing as another.
- **An instance with Xbox sign-in off is published on `127.0.0.1` only.** Anyone who can reach it can claim any identity ([details](../pmmp-core/docs/player-identity-consequences-for-m1.md)).
- **PocketMine flags are cast, not parsed.** Turn one off with `0`. `--auto-report.enabled=false` counts as true and uploads crash dumps publicly. Every instance passes `0` for `--auto-report.enabled`, `--auto-updater.enabled` and `--anonymous-statistics.enabled`.
- **PocketMine exits 0 with errors in its log.** Judge a boot by the log.
- **MySQL 8**, one shared database for every instance, on a named volume, never published in production.

When a proxy arrives, it is WaterdogPE on Java 17 or newer, and every instance behind it runs `--xbox-auth=false` with `--player.verify-xuid=0`, because a proxied login arrives with an empty XUID that no plugin can recover. Those instances are then published to the proxy's network only, and the proxy is the one public entrance.

CI holds the publish rules: the compose port policy and the alpha and production compose lints refuse a wider default bind, an extra port, a dev path, or a live service without sign-in.

## Containers

- **Images come from Dockerfiles in git and deploy by immutable tag.** Never `latest`, never patched in place, never built on the host that runs them, never a tag moved to another image.
- **One image serves every instance.** Its definition and `INSTANCE_ID` make it a particular one.
- **The container's disk is thrown away.** Worlds, MySQL's data, logs and backup sets live on named volumes. A world in a container layer is gone at the next deploy.
- **Stop a server with `stop` on its console, or SIGTERM with at least 60 seconds of grace,** and wait for `Stopping other threads` and exit 0. Never kill one: a kill loses unsaved progress and can corrupt a save.
- **`wslc` exists only on the dev PC.** Every Dockerfile and compose file must work on a standard container runtime.
- Base image `ubuntu:24.04`, pinned by digest.

## Rollout rules

- Order: database migrations, then instances one at a time, then the proxy once there is one.
- Take the backup with everything stopped, before the migration. A backup that has never been restored is not a backup: CI rehearses the restore.
- Write the way back before you start. The way back is the previous image tag, as long as every migration and grant in the release still works with it (`deploy/ROLLOUT.md`, "The general rule"). If a step has no way back, stop and ask.
- Restoring a set after a player has joined deletes what they did since. That is never a rollback, and it is Nasir's call.
- Before a long stop, such as a Minecraft protocol update, players are told in Discord. Nasir posts it. For a short update during the alpha, a one-minute chat warning is enough and nobody waits for an empty server (Nasir, 2026-12-18).

## Splitting a world onto its own instance

The core scaling move, and it must stay a rehearsed procedure. The runbook is `/add-instance`; when the topology changes, it changes in the same commit. One shared database makes a split a move of a world folder, not of player state.

## Tests

- CI's `lint and validate` job runs every check and self-test, and is the full list (`.github/workflows/ci.yml`). A new check comes with a self-test that shows it refusing the bad case.
- `deploy/bot-proofs.sh` and `deploy/capture-proofs.sh` run in CI only, never from a shell here.
- Lists that exist twice must agree: plugin rosters, image pins, the config snapshot, the tag in `instances/*/image` and the compose files. Search for the other copies.
- In a reused worktree, run Python tests with `PYTHONPYCACHEPREFIX` set to a fresh scratch folder. An old `__pycache__` can look current to Python and fail tests that CI passes; `PYTHONDONTWRITEBYTECODE` does not help, since it only stops writing.

## Skills

- `/dev-stack` to run the local server and database
- `/deploy-release` to build a release and put it live
- `/add-instance` to split a world onto its own instance
