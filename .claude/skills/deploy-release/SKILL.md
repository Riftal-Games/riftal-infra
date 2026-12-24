---
name: deploy-release
description: Build a release and put it on the live server - the release run, the plan with its GREEN, AMBER or RED class, the update with a one-minute warning, the checks after it, and the way back. Use for every update of the live server, protocol updates and migrations included.
when_to_use: Merged work should reach players, a protocol update or a migration is ready to ship, or a live update has to be taken back.
argument-hint: [riftal-game commit]
---

# Deploy a release

The conductor runs this, after a fresh `steward` has reviewed the plan. Nobody else touches the live server. Only Nasir removes a kept backup set or a replaced level, spends money, or opens the server to more players.

How the conductor reaches the server is not written here: this repository is public. No address, account name, path on the server or secret goes into a commit, a pull request or a log you paste.

`deploy/riftal-deploy.sh` does the update. It runs on the server as the user that owns rootless Docker, and refuses anything it cannot do safely.

| Command | Does |
|---|---|
| `status` | Running and previous tag, health, players on, last backup set |
| `fetch <tag> <release digest> <ops digest>` | Pulls both images by digest, checks them, names them. Touches nothing that runs |
| `plan <tag> [--tree <dir>]` | Compares the new release with the running one and prints its class. Changes nothing |
| `go <tag> [--now] [--tree <dir>]` | The whole update. GREEN only |
| `back` | Returns to the previous tag. GREEN only |

## Before anything

- [ ] **Know exactly what is shipping**: the pull requests since the live commit, the core, the migration numbers, any `grants.sql` change, and changes to items, maps, compose files or secrets. A tag is `<UTC date>-core<7>-game<7>-infra<7>`, named after the three commits.
- [ ] Every one of them is merged, reviewed and green on `main`, and the scheduled bot scenarios have no new failure. A change to controls, menus, text or the map had its client playtest.
- [ ] Read the release against the audit in `deploy/ROLLOUT.md`. A migration or `grants.sql` change the audit does not list counts as coupled: the server stops for it, and the old tag is no way back once it has applied.
- [ ] A protocol update ships alone. Never put it in one release with gameplay.
- [ ] The way back is written down, and `steward` has read the plan. Give it the class, the list above and every step you will run by hand.

## 1. Build

The `level venue` workflow in `release` mode builds the release and ops images, rehearses the update and the way back on a throwaway stack, and pushes both images to the private registry. Never build on the server.

```bash
gh workflow run level-venue.yml -R Riftal-Games/riftal-infra --ref main -f mode=release \
  -f core_pin=<core commit> -f core_image_id=sha256:<id> \
  -f game_commit=<commit> -f game_main_commit=<the same commit> \
  -f previous_game_commit=<the commit now live> -f runner_label=release
```

- All commits are full 40-character ones. `game_commit` must be `riftal-game` `main`'s head, so merge nothing there until the run has read it. `core_pin` is what `images/core-image.sha` names.
- `runner_label=release` sends it to the runner that keeps earlier release images, so unchanged levels and plugins are reused. With neither changed a run took 17 minutes. A label no runner carries leaves the run waiting.
- The run refuses when the configs in `images/riftal-game-snapshot/` differ from the commit's. Refresh them with `images/refresh-riftal-game-snapshot.sh` in a pull request, then start again.
- Leaving `game_commit` empty builds the commit pinned in the workflow instead.
- When it is green, copy the tag and both digests from the `REGISTRY RECORD` in the push job's log. The push job never fails the run, so a green run with no record has pushed nothing. `deploy/README.md`, "Private registry", has the fallback.

## 2. Put it on the server, unused

Nothing here touches the running game.

1. `riftal-deploy.sh status`. Stop if it is unhealthy or not on the tag you expect.
2. `riftal-deploy.sh fetch <tag> <release digest> <ops digest>`.
3. Extract `deploy/` and `instances/` of this repository, at the infra commit the tag names, into a new folder `release-<tag>` in that user's home. Never reuse or edit an older one: it is the way back.
4. The committed files name an earlier tag. In the new folder only, replace it with the new tag in `deploy/production/compose.yaml`, `deploy/production/feedback.compose.yaml` and `instances/<instance_id>/image`, and check that each now names it.
5. Check that the folder's `riftal-deploy.sh` has the sha256 of the committed one, and use that copy from here on.
6. `riftal-deploy.sh plan <tag>`.

Keep `RIFTAL_DEPLOY_STATE` the same for every command, in this release and the next. It holds the lock and the previous tag that `back` reads.

## 3. Read the class

| Class | What differs | How it ships |
|---|---|---|
| **GREEN** | Only plugins, packs or scripts inside the image | `go` |
| **AMBER** | Migrations, `grants.sql` or the item list | By hand, section 5 |
| **RED** | The core, a map, MySQL's digest, secret names, the compose files or instance definitions beyond the tag; or an image, the folder or the item list cannot be read | By hand, section 5, once each reason is understood |

The script prints every reason. Never change a file to make a class greener.

## 4. GREEN: `go`

```bash
nohup bash release-<tag>/deploy/riftal-deploy.sh go <tag> --tree "$PWD/release-<tag>" --now > go-<tag>.out 2>&1 < /dev/null &
```

Run it detached, as here or in `tmux`. A dropped connection between the stop and the start would leave the game down.

`--now` tells players in chat that the server restarts in one minute, waits 60 seconds and goes on. That is the way during the closed alpha. Without it the script waits for an empty server, and gives up after 30 minutes having changed nothing.

It then checks custody, stops the worker and the game cleanly, takes one backup set with everything stopped, checks the grants, runs `migrate`, starts the new tag, checks its boot, starts the worker and watches for five minutes. `DONE` names the new tag, the previous one and the set.

If it stops, read its last line before doing anything:

| When | What it did | What you do |
|---|---|---|
| Before the game stopped | Nothing changed | Fix the cause, run it again |
| Stop, backup set or grants check failed | Started the old tag again | Check that it is healthy, then find the cause |
| `migrate` failed | Nothing starts and nothing is restored | Follow the message and `ROLLOUT.md`, "A migration that fails partway". Not `back`: its previous tag is an older release |
| The new tag failed and nobody had joined | Went back once by itself | Check `status`, then find the cause |
| The new tag failed after a player joined | Left it running | Decide on section 7 |
| The worker failed | The game runs on the new tag | Fix the worker alone |

A run that was killed keeps its lock. Remove the lock only after you have checked that the process it names is dead and no other run is alive.

## 5. AMBER or RED: by hand

`go` and `back` both refuse, and nothing goes back by itself. Write every command down first, for this release, and have `steward` read it. `ROLLOUT.md`, "This update on the live host", has each command and what a pass looks like. The order is fixed:

1. Everything that only reads: images and folder in place, the custody check, a recent backup set, free disk space.
2. Warn in chat with the console's `say`, then wait 60 seconds. If the stop will be long, players are told in Discord beforehand, and Nasir posts that.
3. Stop the worker. Stop the game with `stop` on its console, and wait for exit 0 and `Stopping other threads`. Let a running backup copy finish, then stop `backup`.
4. Take one set with everything stopped, from the **old** folder. Its manifest must hold `capture_mode.<volume>: stopped` for the game's volume and a `capture_fence:` line. Write its name down.
5. If a map changed: swap and verify it as `LEVEL-REPLACE.md` says. The old level is kept.

### Stage 1: Database migrations

6. `deploy/grants-revoke-check.sh` with the new `grants.sql`, the new tag, and `<tag>=<grants.sql>` for every other tag still in use. Stop on any refusal.
7. `migrate` from the **new** folder. Its log must list exactly the migrations this release names, no `failed` line, `binlog-check: PASS`, and every login as provisioned.

### Stage 2: Start

8. Start `mysql`, `backup` and `instance` from the new folder, by name. Never `--remove-orphans`.
9. Check it as `go` does: healthy, `LOADS PASS`, the closed dev gate line once, no restart, the new tag, ports on the expected address only.
10. Start the worker last.
11. Look at the change in a real client before you call it done.

With several instances, step 8 onward runs for one instance at a time. With a proxy, the proxy goes last.

## 6. After

- [ ] `status` is healthy on the new tag. Watch the log for errors through the first players.
- [ ] The way the change looks and works was seen in the real client.
- [ ] Protect the backup set the same day if this release may still need it. Retention keeps the newest 10 and deletes the rest, about two and a half days at the default interval. Copy it out of the rotation, and never delete a copy yourself.
- [ ] Record the new tag on `main` by pull request: `instances/<instance_id>/image`, and every `image:` line in `deploy/production/` and `deploy/alpha/` that names a release tag. CI holds them to each other. It comes after the deploy, since a tag names the infra commit it was built from.
- [ ] A release whose migrations or grants the audit did not list gets its entry in `ROLLOUT.md`.
- [ ] Tell Nasir what players will notice, in one or two lines. Tag, set name and length of the stop go on the release's issue.
- [ ] The previous images and folder stay until the new release has survived a busy evening.

## 7. The way back

- **GREEN release:** `riftal-deploy.sh back`, detached like `go`. It works after players have joined too, since the database did not change. It does not warn them, so say it in chat first.
- **AMBER or RED release:** what the plan wrote down. The old tag may start only if every migration and grant that applied still works with it.
- **Restoring the set** undoes everything since the stop. It is a way back only until the first player has joined (`logged in with entity id` in the log since the start). After that it destroys progress, and it is Nasir's call. Run the migration runner after any restore: a dump carries no logins.
- A protocol update has no way back once players' clients have updated. The old tag cannot serve them.

Go back early. It costs one short restart, and debugging on the live server costs more.
