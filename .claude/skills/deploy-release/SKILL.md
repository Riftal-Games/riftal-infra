---
name: deploy-release
description: Roll out a new build across the database, the instances, and the proxy in the correct order, with rollback steps for each stage. Use for any production deployment, including protocol updates.
when_to_use: Shipping a plugin release, a core protocol update, or a schema migration to production.
argument-hint: [version]
---

# Deploy a release

## Order

Fixed, and it is not negotiable:

1. **Database migrations**
2. **Instances**, one at a time
3. **Proxy**, last

The proxy goes last because it is the gate that admits clients. Opening the gate before the downstreams can serve what comes through it turns a maintenance window into an incident. On a protocol update this matters most: the proxy is what decides whether an updated client is allowed in at all.

## Before anything

- [ ] Know exactly what is shipping: **image tag**, core tag, plugin versions, migration numbers. Write it down. The image tag is the deployable artifact and everything else is a description of it. A release image tag is `<UTC date>-core<7 of the pmmp-core pin>-game<7 of the riftal-game commit>-infra<7 of the riftal-infra commit>`, built by `deploy/release-image.sh` from a clean riftal-infra checkout (the commit is read from the checkout holding the script), and the image's `org.riftal.infra-commit` label names the riftal-infra commit.
- [ ] Check the release against the audit in `deploy/ROLLOUT.md`, before the backup and before the window is announced. The audit is the one list of coupled migrations and `grants.sql` changes: read it there for every release, since a copy here goes stale. A migration or grants change is coupled when an instance on an older plugin build, running against the migrated schema, fails or writes rows the schema treats differently (`ROLLOUT.md`'s general rule). A migration or grants change the audit has not covered is treated as `ROLLOUT.md` says for unaudited ones. A pending migration that drops a stored routine the database already has needs every instance stopped for the run, coupled or not: `ROLLOUT.md`, A migration that drops a routine. A coupled release does not roll out one instance at a time: follow `ROLLOUT.md`'s general rule and the migration's own entry in place of Stage 2's serial rollout, and write the coupled pair, the migration number or grants change and the plugin change, into what is shipping and into the rollback path before the window opens.
- [ ] The image is built and pushed to the registry before the window opens. Never build during a rollout, and never build on a host that runs instances.
- [ ] Confirm `pmmp-core` passed its boot test and `riftal-game` passed `/test-server`. Deployment does not discover bugs, it ships verified builds.
- [ ] Every instance will run the same core tag and the same shared library version when this finishes. Mixed library versions against one schema is a data bug.
- [ ] Database backup taken. Confirm the file exists and its size is plausible. For a coupled release, or one whose run drops a stored routine the database already has, every instance stops cleanly first and the backup is one `backup.sh` run after that stop, its set name recorded, as `ROLLOUT.md` says. A fresh database has nothing to back up: skip this, and the stage 1 runner pass, with `RIFTAL_DB_PASSWORD_BACKUP` among its passwords, provisions the `backup` login and its `EXECUTE` grant on the capture fence procedures. A login provisioned without `grants.sql` cannot raise the fence, and `deploy/backup.sh` stops before the dump (`deploy/README.md`).
- [ ] Announce in Discord: what is changing, when the window starts, how long it should take. For a protocol update, announce before work begins, not at rollout. For a coupled release, or one whose run drops a stored routine the database already has, the window is a full stop, so the announcement says so.
- [ ] Rollback path written down for every stage below, including which backup restores what. For instances and the proxy of an additive release this is the previous image tag, and it must still be in the registry. Confirm that, do not assume it. For a coupled release the previous image tag is not a rollback target once the migration or grants change has applied: the rollback is an image tag that carries the matching build of every coupled change the run applies.

## Stage 1: Database migrations

- [ ] Take the backup if not already taken. On a fresh database there is none to take.
- [ ] Review pending migrations against the check in "Before anything". A coupled release follows `ROLLOUT.md` in place of Stage 2's serial rollout. A run that drops a stored routine the database already has starts only with every instance stopped, and `backup` too when the routine is `capture_fence_raise` or `capture_fence_lower`. They start again once it has exited 0 with the grants applied. Every other migration must be additive. A migration that drops or renames a column while old instances are still running will take them down mid-rollout.
- [ ] Run `deploy/grants-revoke-check.sh` with the `grants.sql` about to be applied, the new tag, and a `<tag>=<grants.sql>` for every other tag a running or stopped container or an instance definition names, once per machine's container runtime. Stop on any refusal or exit 2 (`deploy/README.md`, Grants REVOKE check).
- [ ] Apply migrations with `migrations/run-migrations.sh`, `MIGRATIONS_DIR` and `GRANTS_FILE` taken from the riftal-game commit the release's plugins were built from, and every `RIFTAL_DB_PASSWORD_<NAME>` set, `RIFTAL_DB_PASSWORD_BACKUP` included. The runner takes a MySQL named lock so simultaneous boots cannot race, and its last phase provisions the logins (`migrations/README.md`, Provisioning logins).
- [ ] Verify `schema_migrations` lists everything expected and nothing unexpected.

**Rollback:** additive migrations need no rollback, leave them. A coupled migration or grants change has no previous-tag rollback, since an older build fails or writes differently against the migrated schema or grants: use the rollback `ROLLOUT.md` names for it. For a destructive migration, restore from the backup, which means the whole window restarts. This is exactly why migrations are additive. After `restore.sh`, run the runner again with the same variables: a dump carries no roles or logins (`deploy/README.md`, Restore; `deploy/ROLLOUT.md`, When a restore is a rollback, step 3).

## Stage 2: Instances, one at a time

Where Stage 1 needed every instance stopped, skip the drain and stop, and start each on the new image tag one at a time.

For each instance:

- [ ] Drain it. Stop routing new players to it at the proxy and let the current ones leave or transfer.
- [ ] Stop it cleanly, with a real stop signal and enough grace time to save. A hard kill risks unsaved world chunks, and a container runtime will kill a slow-stopping container by default, so check the timeout rather than trusting it.
- [ ] Replace the container with one from the new image tag. Same volumes, same mounted
  config from `instances/`, same `instance_id`. Only the tag changes. Set
  `instances/<instance_id>/image` to the new tag in the same step, so your checkout's
  record never names a tag the instance is not on. `main` names the old tag until the
  change merges. Land it on riftal-infra `main` through a PR. The release tag names the
  infra commit it was built from, so the change always comes after that commit. CI holds
  the compose files to the record, so the same PR also sets:
  - in `deploy/alpha/compose.yaml` and `deploy/production/compose.yaml`, the `image:`
    of each service whose `env_file:` is this instance's `instance.env`, to the
    record's line. An instance that neither file names has no such line.
  - in `deploy/production/feedback.compose.yaml`, the `image:` of the feedback worker,
    to the same tag as the instance's, which the lint holds it to.
  - `backup` and `migrate` in `deploy/alpha/compose.yaml`, where needed: both name one
    tag, some `instances/<id>/image` names it, and the records name at most one other
    tag. While only one instance is defined, they move with it.
- [ ] Start it. Confirm it reaches "Done", every plugin enables, and no schema errors appear.
- [ ] Smoke it: join directly, confirm a database read and write round-trips.
- [ ] Return it to rotation.
- [ ] Watch it for a few minutes before moving to the next instance.

Never do all instances at once. Serial rollout means the first failure costs one instance, not the server.

**Rollback:** stop the container, run one from the previous image tag against the same
volumes and config, start it, and set `instances/<instance_id>/image` back to the
previous tag. Land that revert on riftal-infra `main` through a PR too, setting the
compose lines by the same two rules. The database is shared and already migrated, which
is safe only when every
migration and grants change in the release was additive. A release with a coupled
migration or grants change has no previous-tag rollback: use the one `ROLLOUT.md` names.
For an additive release this rollback is cheap and exact, so use it early rather than
debugging a bad release in production.

## Stage 3: Proxy

- [ ] Update the proxy image if the release includes a proxy change or a protocol update. Java 17 or newer in the image.
- [ ] Update `proxy/config.yml` if the instance list or routing changed.
- [ ] Restart or reload the proxy. A restart disconnects everyone, so do it inside the window, not after announcing completion.
- [ ] Verify: join through the proxy on the target client version, land in the right world, transfer between two instances, confirm identity and balance are correct.

**Rollback:** run the previous proxy image tag with the previous `config.yml`, restart. If the release was a protocol update, rolling the proxy back also means rolling every instance back, because a proxy on the old protocol cannot serve clients that already auto-updated. Decide that before starting, not during.

## After

- [ ] Announce completion in Discord, naming the version and, for a protocol update, the Bedrock version now supported.
- [ ] Watch logs and player reports through the next peak.
- [ ] Tag the deployed state in this repo so the running configuration is reproducible.
  The rollout record is `instances/<id>/image` for every instance defined under
  `instances/`, running or stopped: a stopped instance starts on the tag its file names,
  so an older tag there is still in use. Commit every file at the tag its instance runs
  or will start on, set the compose lines to match as in Stage 2, and land it all on
  riftal-infra `main` through a PR.
- [ ] Before any step that needs no instance able to run older code again, such as ADR
  006's split 4 balance snapshot, check all three on every machine that runs instances:
  every running container is on the required tag or later, no stopped container was
  created from an older tag, and every `instances/<id>/image` names the required tag or
  later. `deploy/grants-revoke-check.sh` counts all three as a tag in use
  (`deploy/README.md`, Grants REVOKE check).
- [ ] Keep the previous image tag in the registry until the release has survived a full peak. For an additive release it is the rollback. For a coupled or unaudited one it serves only `ROLLOUT.md`'s restore path, before the first admission.
- [ ] Add a dated entry to `../docs/decision-log.md`: what shipped, actual window length, and anything that went wrong.

## Starting the release build

The `level venue` workflow in `release` mode builds the images and rehearses them. Two ways to give it the riftal-game commit, and the pinned way is the default:

- **Pinned.** Merge a pull request that moves the pinned ref in `level-venue.yml`, `ci.yml` and `images/riftal-game-snapshot/SOURCE`, then dispatch with `game_commit` left empty.
- **Named commit.** Dispatch with `game_commit` set to riftal-game `main`'s full head and `game_main_commit` set to the same value. No pull request moves a pin first. The run refuses when the commit is not main's head as the job's read key can tell, or when the eight configs under `images/riftal-game-snapshot` differ from that commit's, which needs the normal pull request. It runs the feedback worker tests against the commit before it builds, and the image's `org.riftal.game-commit` label names that commit.

```bash
gh workflow run level-venue.yml -R Riftal-Games/riftal-infra --ref main -f mode=release \
  -f core_pin=<pmmp-core sha> -f core_image_id=sha256:<id> \
  -f previous_game_commit=<N-1 sha> -f game_main_commit=<sha> -f game_commit=<sha> \
  -f runner_label=<label>
```

`runner_label` is optional: with it the job needs that label in place of `riftal`, so a runner given only that label is not offered to the main runs. Left empty it needs `riftal`, as before. A label no runner carries leaves the run queued.

## Rules

One release at a time. Never overlap a protocol update with a gameplay release. When both are ready, ship the protocol update alone, verify it through a peak, then ship the gameplay release. Untangling which of two simultaneous changes broke something costs more than the extra window.
