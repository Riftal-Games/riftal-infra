# Go-live runbook

The go-live runbook of the riftal-pm workspace's spec 016 (criterion 6). The
launch topology is one instance and MySQL, with no proxy: players connect to
the instance directly, on the address `INSTANCE_BIND` names. The loop rehearses
every step but the last on staging, which is a CI runner with its own container
daemon and is not the host. The last, section 7, is Nasir's alone, and so is
running any step here on the host he chooses.

The closed alpha's host has its own section, "The alpha host", at the end of
this file. It is the one text Nasir reads on that host once the tree is
extracted there (the riftal-pm workspace's spec 025 criterion 10, ADR 045
item 8). Go-live borrows some command forms from it and is otherwise complete
without it.

## The release this runbook cites

The host runs only the tag of the latest release run cited here. A later launch
candidate needs a new `level-venue` `release` run and a pull request that pins
its tag and replaces every citation of that run.

The release run is `level-venue` `release` run 49649246582, job 152917158340, on
riftal-infra `e425234070b28c9899571e6ed8ea017a49864417`, on the runner
`riftal-remote-riftal-infra-6`. It built
`2026-12-15-corecc65a7f-game0342eaa-infrae425234`, which carries riftal-game
commit `0342eaa345005a639054c7a30cf1e3cd3e1ca702`, and rehearsed it against the
earlier tag `2026-12-15-corecc65a7f-game0566ef8-infrae425234`, built from
riftal-game `0566ef877c2e1533a117b5d0bbdb8abb177a2a61`:

```text
RELEASE REHEARSAL PASS: riftal/pocketmine-mp:2026-12-15-corecc65a7f-game0342eaa-infrae425234 on runner riftal-remote-riftal-infra-6
  R_ID=a0d847589f05270ff8e85368cb9aabb94efb26d7921e4bf15f5fdb673f312af4
  B_ID=365407253334a4d878bd8d3b788495869d05b929087632b08c854ad9c68011fa
  ARCHIVE_SHA256=c8d42c0d0ff2bc71e73f35733f162123a068df571e5a864b5ac9b3bd277f9530
  step 5 rollback: TAG SWAP, ROLLBACK CHECK PASS: 2026-12-15-corecc65a7f-game0342eaa-infrae425234 to 2026-12-15-corecc65a7f-game0566ef8-infrae425234, proxy image SKIPPED, 600s window
```

A repair of this release can no longer be built from riftal-game `b3d95016`: since
`release-image.sh` requires `RiftalFeedback.phar`, such a build finds none and fails
after the levels are built. Build a repair from riftal-game `main`, or revert the
change that added the plugin to the lists first.

Its transfer record and image store:

```text
R_ID=a0d847589f05270ff8e85368cb9aabb94efb26d7921e4bf15f5fdb673f312af4
B_ID=365407253334a4d878bd8d3b788495869d05b929087632b08c854ad9c68011fa
ARCHIVE_SHA256=9ec3342f19b0f458b4d99268c0e07210a1bf6102005d7550d048cb3f8f47175f
image store containerd-overlayfs
```

The `ARCHIVE_SHA256` is that of the archive in the release directory, which is not
the one the release run printed (`c8d42c0d...9530`, below). After the run, the two
images were saved a second time on the same runner with `transfer-images.sh save`,
and that second save has other bytes. The image ids in both records are equal, and
`load` checks them.

The images exist only in a release directory on Nasir's PC, which may be named
`release` or `release-<tag>`: the archive
`images-2026-12-15-corecc65a7f-game0342eaa-infrae425234.tar`, `record` and
`meta`. They were saved with `transfer-images.sh save` from the daemon the
release run used, whose machine was temporary and is not kept, so no runner
holds them and none is to be asked for them. Nothing was pushed or uploaded. If
the directory is lost, the tag is built and rehearsed anew. "The release reaches
the host" says how the directory is checked before it is used.

The release run runs before the tag is pinned, so the first line of its compose
pass list names the tag committed at its riftal-infra commit, which is the tag
before this one. The images it then runs under that name are the new tag's, held
to the record's ids.

The CI run is run 47319230465, job 144994097355 ("lint and validate"), on
riftal-infra `63771f03231f810824ddee0da7b9e138ccf1dcdf`. Its images carry stub
plugins, or its runtime is a fake, so it shows a mechanism and not the release's
phars. A line under "CI run" below is quoted from it, and one under "release
run" from the run above. A block keeps the log's order, drops each line's
timestamp and may leave lines out.

Several host commands below are not run as written by any staging run. Each
citation shows what its step checks, as the self-test or the rehearsal does it,
on throwaway volumes.

## Order on the host

The section numbers are names the release run's log and other files here cite.
This is the order:

1. The release reaches the host (next section).
2. Place the secrets.
3. Check and load the images, and pull MySQL.
   3a. The feedback agent, steps 1 to 3 of its section: the secrets folder and the
   two keys. They need the loaded images, so they come after step 3.
4. Section 3: read the wipe notice in the image.
5. Section 6, Bring-up, with section 4's binlog read before `migrate`.
6. The packs and the item registry, once the instance is healthy.
   6a. The feedback agent, step 4 onward: the worker starts, straight after the
   rollout, and the proof follows.
7. Section 2: read the operator gate line.
8. Section 1: the write-latency probe.
9. The join check.
10. Section 6: a set, then the restore.
11. Section 5: the rollback path, which for this release is a
    tag swap, rehearsed by the release run, with the old tag of `ROLLOUT.md` as the
    way back, before and after the first join. Only a restore stops at the first
    join.
12. Section 7: advertise, bind, join signed in, open.

Items 1 to 11 run with `INSTANCE_BIND` and `INSTANCE_ADVERTISE` unset, so the
instance publishes on the host's `127.0.0.1` only.

## The release reaches the host

This is part of section 7, so it is Nasir's. Two things go to the host: a
tarball of this repository's files, and the release directory of images. Both
are on his PC and are copied with his own access to the host. The host gets no
clone and no GitHub credential. Any GitHub credential used here is Nasir's and
stays on his PC.

From his clone of riftal-infra, with `COMMIT` the commit on `main` that pinned
this tag:

```sh
git fetch origin
git diff e425234070b28c9899571e6ed8ea017a49864417 "$COMMIT" -- deploy/production instances/alpha
git archive --format=tar.gz -o riftal-deploy.tar.gz "$COMMIT" deploy instances/alpha
```

The `diff` must show only the image tag lines. Anything else is a definition the
release run did not rehearse, and stops here. The tarball holds the compose,
the secrets example, `transfer-images.sh`, which checks the archive, the probe
and this file. Read this copy of the file on the host: the ops image's copy is
older than the pin.

The release directory holds three files: `images-<tag>.tar`, `record` and
`meta`. `load` needs all three and refuses a directory with a second `.tar`. It
takes the directory by path, so the name is nothing to it. On the PC a copy is
named `release-<tag>`, and the commands below use that name; a directory named
`release` is checked by setting `DIR=release`. Check it on the PC before it is
copied to the host, once any copy into it has finished. This block is bash, not
`sh`: `sha256sum` is GNU's, as in Git Bash. From the directory that holds the
release directory:

```bash
TAG=2026-12-15-corecc65a7f-game0342eaa-infrae425234
DIR="release-$TAG"
ls "$DIR"
cat "$DIR/record"
sha256sum "$DIR/images-$TAG.tar"
```

The pass is all of: the three files and no other `.tar`; `record` equal, line
for line, to the transfer record under "The release this runbook cites"; and
`sha256sum` printing that record's `ARCHIVE_SHA256`. Anything else, and the directory is not used and is
not copied to the host. Make the copy again from its source and check it again.
When no copy matches, the tag is built and rehearsed anew.

`load` reads `record` and `meta` and takes the archive's sha256 from `record`.
That catches a damaged copy, not a `record` that belongs to another build, which
is why `record` is compared with the transfer record above and not trusted by
itself. On the host, `load` also refuses a daemon whose image store differs
from the `SAVE_STORE` in `meta`, which is `containerd-overlayfs`, since an image
id depends on the store. No registry holds these images and `load` pulls none:
only MySQL is pulled, by its digest.

Copy `riftal-deploy.tar.gz` and the release directory to the host, where the
commands below call the directory `release`: a copy named `release-<tag>` is
renamed to `release` on the host once it has arrived. The host needs a
container runtime with `docker compose`, whose image store is
`containerd-overlayfs`, and `bash`, GNU coreutils, `awk`, `grep` and `sed`.

The release run's own `save`, on its daemon, printed this. No run performs the
`git archive` or the copy to the host.

```text
saved riftal/pocketmine-mp:2026-12-15-corecc65a7f-game0342eaa-infrae425234 (a0d847589f05270ff8e85368cb9aabb94efb26d7921e4bf15f5fdb673f312af4)
saved riftal/backup:2026-12-15-corecc65a7f-game0342eaa-infrae425234 (365407253334a4d878bd8d3b788495869d05b929087632b08c854ad9c68011fa)
image store containerd-overlayfs
archive /tmp/tmp.jBXDP8eVVM/n/images-2026-12-15-corecc65a7f-game0342eaa-infrae425234.tar sha256 c8d42c0d0ff2bc71e73f35733f162123a068df571e5a864b5ac9b3bd277f9530
record of 2026-12-15-corecc65a7f-game0342eaa-infrae425234:
        R_ID=a0d847589f05270ff8e85368cb9aabb94efb26d7921e4bf15f5fdb673f312af4
        B_ID=365407253334a4d878bd8d3b788495869d05b929087632b08c854ad9c68011fa
        ARCHIVE_SHA256=c8d42c0d0ff2bc71e73f35733f162123a068df571e5a864b5ac9b3bd277f9530
```

## Place the secrets

Extract the tarball, put the release directory inside it as `release`, and in
every new shell on the host:

```sh
cd <the directory the tarball was extracted into>
SECRETS=/etc/riftal/production/secrets.env
TAG=2026-12-15-corecc65a7f-game0342eaa-infrae425234
dc() { docker compose --env-file "$SECRETS" -f deploy/production/compose.yaml "$@"; }
dcf() { dc -f deploy/production/feedback.compose.yaml "$@"; }
F=/etc/riftal/production/feedback
```

`cat instances/alpha/image` must print `riftal/pocketmine-mp:$TAG`. The secrets
are the names in `production/secrets.env.example`, each at least 24 characters
of `[A-Za-z0-9]`, in a file mode 0600 outside the extracted tree. With no file
there yet:

```sh
install -d -m 0700 /etc/riftal/production
test ! -e "$SECRETS" && (umask 077 && for name in MYSQL_ROOT_PASSWORD \
  RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_EFFECTS RIFTAL_DB_PASSWORD_ITEMS \
  RIFTAL_DB_PASSWORD_MINES \
  RIFTAL_DB_PASSWORD_RANKS RIFTAL_DB_PASSWORD_CELLS RIFTAL_DB_PASSWORD_ECONOMY \
  RIFTAL_DB_PASSWORD_GANGS RIFTAL_DB_PASSWORD_RIOTS RIFTAL_DB_PASSWORD_PLOTS \
  RIFTAL_DB_PASSWORD_RARES RIFTAL_DB_PASSWORD_WELCOME \
  RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_FEEDBACK_WORKER \
  RIFTAL_DB_PASSWORD_BACKUP; do
  printf '%s=%s\n' "$name" "$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32)"
done >"$SECRETS")
dc config --quiet && echo secrets placed
```

The pass is `secrets placed`. A file already there is kept, since MySQL takes
its root password from the first start of an empty volume.

Every release built from `main` after riftal-infra#1795 reads two more names,
`RIFTAL_DB_PASSWORD_FEEDBACK` and `RIFTAL_DB_PASSWORD_FEEDBACK_WORKER`, in the
compose file even when the feedback worker is never started, and a file placed
before them lacks both. Without them every compose command of the new tree stops
and names the missing one, `ps`, `logs` and `stop` included. The old tree does not
read them, so they can be added while the old stack runs, and must be added before
the first compose command of the new tree, a repair release's included. The
names missing from a file already there are added by the step below. It leaves
every line that is there as it is, prints no value, and changes nothing when both
are present:

```sh
test -s "$SECRETS" && for name in RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_FEEDBACK_WORKER; do
  grep -q "^$name=" "$SECRETS" || {
    [ -z "$(tail -c1 "$SECRETS")" ] || echo >>"$SECRETS"
    printf '%s=%s\n' "$name" "$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32)" >>"$SECRETS"
  }
done
dc config --quiet && echo secrets placed
```

The launch roster in `instances/alpha/instance.env` is `RiftalMines RiftalRanks
RiftalCells RiftalEconomy RiftalGangs RiftalRiots RiftalPlots RiftalAnvil
RiftalLogo RiftalRares RiftalWelcome RiftalEnchants RiftalFeedback`, over the levels
`pit lumber quarry plots`. Every plugin in it but `RiftalAnvil`,
`RiftalLogo` and `RiftalEnchants` has a login, and the start command refuses
the boot while one of those logins' secrets is missing. The file above holds
all of them, and the three logins of the always-on `RiftalAccounts`,
`RiftalEffects` and `RiftalItems`.

CI run:

```text
secrets-check: deploy/production/compose.yaml and deploy/production/secrets.env.example agree on 8 secrets, and docker compose refuses each one unset or empty by name
history-credential-check: 143583 added lines across every ref, no credential
```

The release run starts the production compose on secrets it generates, under the
names the example lists:

```text
  ok    migrate checked the binlog, applied 58 migration(s) and provisioned the logins
  ok    neither the instance nor backup holds a password that is not its own
```

## The feedback agent

The roster carries `RiftalFeedback`, and the release image carries its phar and the
worker (`/opt/riftal/feedback-worker`). The worker is the one service of
`deploy/production/feedback.compose.yaml` (ADR 067). Both compose files run together
every time, never one of them, and never with `--remove-orphans`, which would stop
the worker. `dcf` and `F` are set in the every-new-shell block of "Place the
secrets"; every command below needs both. Steps 2 and 3 run `riftal/backup:$TAG`,
so they come after "Check and load the images", where it is loaded. Step 4 comes
after the instance is healthy (step 5 of "Order on the host").

1. The two passwords are in `$SECRETS`, by the step in "Place the secrets" above.
   Without them every command here stops and names the missing one.
2. Once, the secrets folder, as ADR 067 item 6 sets it. It belongs to uid 1000 as
   the container sees it, and the service user cannot open it afterwards:

   ```sh
   install -d -m 0700 "$F"
   docker run --rm -m 256m --cpus 1 --network none -v "$F":/f "riftal/backup:$TAG" chown 1000:1000 /f
   ```

3. The owner places the API key and the alert webhook himself, on the host, each
   with its own command. The value is typed, so it is in no command line, history
   or `docker inspect`. No agent places either, and neither is ever written in the
   repository, the secrets file or a ticket. Run the first command and paste the
   API key when it asks `value:`; nothing shows as you type. Then run the second
   and paste the webhook address. Each command ends in the name of its own file,
   and the two must not be swapped:

   ```sh
   read -rsp 'value: ' V; printf %s "$V" | docker run --rm -i -m 256m --cpus 1 --network none --user 1000:1000 -v "$F":/f "riftal/backup:$TAG" bash -c 'umask 077; cat >/f/.new && mv -f /f/.new /f/anthropic_api_key'; unset V
   ```

   ```sh
   read -rsp 'value: ' V; printf %s "$V" | docker run --rm -i -m 256m --cpus 1 --network none --user 1000:1000 -v "$F":/f "riftal/backup:$TAG" bash -c 'umask 077; cat >/f/.new && mv -f /f/.new /f/alert_webhook'; unset V
   ```

4. The worker starts last, once the instance is healthy, and straight after a
   rollout: `dcf up -d feedback`. Read its log:

   ```sh
   dcf logs --no-color feedback
   ```

   It holds `started`, then `key read` and `webhook read`, each within about a
   minute of its file holding a value. `no key` or `no webhook` means that file is absent or empty, and a line
   saying the folder must be owned by 1000:1000 means step 2 was not done.
5. The proof it works is one real `/feedback` with a short first text and an
   answer, then reading the channel:
   - Join with an account that is at least 10 minutes old; a newer one is not asked
     a question. Type `/feedback` and send a first text of four words or fewer, such
     as `the shop is confusing`. A short first text is always met with a question,
     while a full clear text may get none. Answer the question with a sentence.
   - The answer to your question is the text the AI reads. Its sign is an
     `answered` line in the worker's log (step 4). The first text alone is never
     read by the AI.
   - A second new `/feedback` from the same account within 10 minutes is saved
     without the AI, and so is any once the account has had 3 AI conversations in a
     day. Do not read that as a fault; wait 10 minutes before trying again.
   - Every item is in the channel within about 10 seconds of being saved, safety
     items included. While a question is open the item is not saved yet, which
     can take 10 minutes. A typed `https://example.com` is not clickable, and
     nobody is pinged. The digest at 08:00 UTC holds counts only.
   - A boot that reaches LOADS proves none of this.
6. The last seven days of records, safety records first:

   ```sh
   dc run --rm migrate bash /opt/riftal/ops/deploy/feedback-report.sh 7
   ```

7. The AI is turned off by removing the key file. No value is typed:

   ```sh
   docker run --rm -m 256m --cpus 1 --network none --user 1000:1000 -v "$F":/f "riftal/backup:$TAG" bash -c 'rm -f /f/anthropic_api_key'
   ```

   The worker notices within a minute and logs `no key`. Texts are then saved
   plain, and alerts, every item's post and the digest still go out. Stopping the
   worker is the off switch for everything it does: `dcf stop feedback`.
8. A request to delete one account's feedback runs only on the owner's word: the
   one command that calls `feedback_forget` as root, through the `migrate` service.
   A safety record nobody was alerted to yet stays, and `kept` counts those:

   ```sh
   read -rp 'name: ' NAME
   export NAME
   dc run --rm -e NAME migrate bash -c '[[ $NAME =~ ^[A-Za-z0-9_\ -]{1,16}$ ]] || { echo "not a name"; exit 2; }; MYSQL_PWD="$MYSQL_PASSWORD" mysql --host="$MYSQL_HOST" --port="${MYSQL_PORT:-3306}" --user="${MYSQL_USER:-root}" --database="$MYSQL_DATABASE" -e "CALL feedback_forget(\"$NAME\", @left); SELECT @left AS kept"'
   ```

   The messages leave Discord within a few minutes, 5 seconds apart.
9. If the same item ever stands twice in the channel, delete the **older** copy by
   hand: the worker knows only the newer one. Before the webhook is replaced or
   deleted, delete its old item messages by hand, since only the webhook that
   posted a message can remove it. Each copy in Discord goes only while the worker
   runs, and after a long stop it catches up by itself.

## The AI release: `/ask`, `help_ai` and its report

The release that carries `/ask`'s AI path ships with `help_ai: false`
(`ROLLOUT.md`, "The AI release", the one AMBER release for 0061 to 0063). Players get
the book's answers as before, and no `/ask` text is sent to the model. `help_ai` is
switched on later, in a tag of its own, and only once every gate below holds, in this
order. Turning it on is a PR and a release of its own, never part of another.

### The D7 call, before any eval

One live call to the model, before the first eval of the AI release is run, carries
the request the worker builds, with the full enum of the book's ids in `entries`
(`HelpModel::$schema`) and one fixed, harmless question. The owner makes it once, with
the API key the worker already holds, from the host, after the instance is healthy
(step 5 of "Order on the host"). The service's image tag has to come from a build that
holds `d7.php`; an older tag answers `Could not open input file`.

```sh
dcf run --rm --no-deps feedback php /opt/riftal/feedback-worker/d7.php
```

The command builds the worker's own request with `HelpModel`, never a player's words,
reads the key from the secrets folder as the worker does, and sends one call. It
prints the model, whether the schema was accepted, the HTTP status, the error's type
if there was one, the parsed status and entries, the token counts and the request id,
and nothing else: no key, no word of the request, no message of the API. Its exit
status is 0 for an accepted schema, 1 for any other answer and 2 when nothing was
sent (no key, a spent budget). The call is reserved and settled in help's budget as a
turn's is, an attempt with no turn, so the day's and the month's caps count it, and a
call that fails is charged its whole reservation. `feedback_purge` deletes it with
every other attempt that has no turn. Read only the `schema:` line:

- `schema: accepted` is what the API said to the full enum. Write the date, the model
  and `accepted` on riftal-pm#10388. Nothing else changes.
- `schema: refused` is a 400 whose message names the schema. Write the date, the model
  and the `error:` type on riftal-pm#10388. `entries` then becomes an array of at most 2 plain strings
  (`Schema::plain()`), and the worker's and the plugin's id checks, which both run
  today, are the only gate on what is shown. That is a change of the worker and the
  plugin, in a PR of its own, and `help_ai` stays off until its tag is out.
- `schema: unknown` means the call failed before the schema was judged: a key the API
  refused, a limit, the network. Nothing is recorded. Put that right and run the
  command again; each try is paid for.

### The `help_ai: true` gate

1. **A6 is merged.** The book is the 200-entry book of riftal-pm#10388, and the tag
   under test carries it.
2. **The evals pass**, with the real key, on the model `help/worker.yml` names, and
   again after any change to a file they read. Eval calls are charged to help's budget
   (`$1.50` a day, `$25` a month), so a run is split across UTC days and the caps are
   never raised for it.
3. **The privacy page is live and has been read back.** It names `/ask` beside
   `/feedback` and covers: what `/ask` saves and for how long (a question deleted once
   answered, an unanswered one kept 55 days with details taken out), that an AI reads
   `/ask` with game facts and never the gamertag and only picks Riftal's own pages,
   that a question that suggests danger is read like a feedback report, the "never
   type" and under-13 lines, the contact and the date. Read it back from outside the
   host, as a person would, and check each line against what the worker and the
   database do. It says the owner reads the unanswered questions "with details taken
   out, in a private list" and that they are "not posted to Discord", which is what
   the report below is.
4. **The D7 call is on record** on riftal-pm#10388, dated before the first eval.

Then `help_ai: true` goes into `images/plugins/instance-only/RiftalFeedback.config.yml`
in its own PR, and into its own tag. With it on, `/privacy`'s first line names the AI.
The tag's release is the usual one: no migration, the worker restarted last, then one
real `/ask` in the client and a look at the report below.

### Reading the report and the daily line

```sh
dc run --rm migrate bash /opt/riftal/ops/deploy/feedback-report.sh 7
```

After the feedback sections it prints two for `/ask`, read only by the owner:

- `HELP`, one line: `help: <n> asked, <n> AI answers, <n> local answers, <n> no
  answer, <n> steering attempts`. Asked is every `/ask` question of the days given.
  An AI answer is one the model answered with a page. A local answer is the plugin's
  matcher's, given in place of the model: a limit was past, the queue was full, or the
  model's answer could not be used.
  No answer is a question the model found no page for or that held personal details.
  A steering attempt is a text that tried to give the model orders.
- `HELP GAPS`, newest first: each question no page answered, with its day and
  language and the scrubbed text the database keeps for 55 days. This is the list the
  owner writes pages from. It names no gamertag and no account, and the script selects
  none; `report-selftest.sh` proves it by running the report as a login that cannot
  read those columns. Gaps are never posted to Discord one by one.

The same counts, as one line without any text, are meant for the 08:00 UTC post to
Discord. The worker's digest prints that line whenever the database's
`feedback_digest` returns a `help` object of `asked`, `ai`, `local`, `none` and
`steering`. Until riftal-game's `feedback_digest` returns it, the post carries no
`/ask` line and this report is the only place the counts are read.

## Check and load the images

```sh
cat release/record
MYSQL="$(sed -n 's/^    image: \(mysql@sha256:[0-9a-f]\{64\}\)$/\1/p' deploy/production/compose.yaml)"
docker pull "$MYSQL"
MYSQL_IMAGE="$MYSQL" bash deploy/transfer-images.sh load release
```

`R_ID` and `B_ID` must equal the ids under "The release this runbook cites".
`load` checks the archive's sha256 and the image store before it loads, then each
image's id, labels and the pair. The pass is exit 0, `pair check ok` and the
`mysql sha256:` line. MySQL is not in the archive: it is pulled from Docker Hub
by the digest the compose pins.

CI run, the transfer self-test's result and the compose self-test on loaded
images:

```text
79 passed, 0 failed
  ok    R is on the daemon under the committed reference with the recorded id
  ok    B is on the daemon under the committed reference with the recorded id
  ok    the MySQL image carries the compose's digest
```

Release run, saved, removed and loaded back on the real images:

```text
== R and B, saved, removed and loaded back
  ok    R is on the daemon under the committed reference with the recorded id
  ok    B is on the daemon under the committed reference with the recorded id
  ok    the MySQL image carries the compose's digest
```

## 1. Write-latency probe, before the host first takes anyone

The steward's ruling on riftal-pm#1348, item 3. Custody makes two durable
writes on the main thread: a player file write (riftal-game `lib`'s
`DatFilePlayerSave`), for each pickup flush, at most K a tick, and each tile
deposit; and a chunk write (`DurableChunkSave`), for each tile withdrawal.
Tile moves run at most W a tick. The probe times each write with its fsyncs on
the host's storage and passes, as ADR 017 P11 and ADR 025 P7 do, when the
player file write's p99 times K is under 25 ms and the slower tile save's p99,
the slower of the two writes, times W is under 25 ms. A fail means lowering K
or W in tuning and probing again. K cannot go below 2 or W below 1, since
`custody` stops the instance at boot below either (ADR 017 item 5, ADR 025
item 8); a fail at those floors goes to Nasir.

`write-latency-probe.sh` runs `write-latency-probe.php` with the image's `php`
in a throwaway container of the instance's image tag, with `--network none`,
so no port is published, limits of 2 GB and 2 CPUs, and a throwaway
`riftal_smoke_latency_*` volume of the instance volume's driver. It boots no
server: no dev bots, no `--riftal-dev-bots`, no xbox-auth change. Both are
removed when it ends. It makes 1,000 writes of each (`WRITES`), 8 KiB player
files and chunks of 16 subchunks of 4 KiB, random so compression flatters
neither. It times storage, not serializing a real player or chunk.

K and W come from the RiftalCustody `config.yml` the instance boots with,
`pickup-flushes-per-tick` and `tile-moves-per-tick`, the values `custody`
enforces; the riftal-pm workspace's `docs/tuning-numbers.md` records why. On a
booted instance that is `plugin_data/RiftalCustody/config.yml` on its volume.
The shipped config sets K to 2 and W to 1 (riftal-game
`custody/resources/config.yml` at `2f53850`). The probe refuses, before starting
anything, when either is missing, set twice or not a positive integer.

On the chosen host, after Bring-up:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data:ro "riftal/backup:$TAG" \
  cat /data/plugin_data/RiftalCustody/config.yml >custody.config.yml
CORE_IMAGE="riftal/pocketmine-mp:$TAG" CUSTODY_CONFIG=custody.config.yml \
  INSTANCE_VOLUME=riftal-world bash deploy/write-latency-probe.sh
```

Exit 0 is `WRITE LATENCY PASS`, 1 `WRITE LATENCY FAIL` naming the bound over
budget, 2 `WRITE LATENCY REFUSED`, never a pass. An `INSTANCE_VOLUME` with
driver options is refused, since they can name the instance's own storage;
probe a volume made the same way by hand. In CI, `write-latency-selftest.sh`
proves the arithmetic and each refusal, and `write-latency-probe-selftest.sh`
proves on a stub `docker` that the probe volume takes the instance volume's
driver and is the one the probe writes to, and with `--probe` runs the probe
once for real.

Only the probe run on the chosen host is the go-live result. A staging run,
PASS or FAIL, is the rehearsal spec 016 criterion 6 asks for: the step was
performed, not passed. Its number is not read as a verdict, since the dev
machine's shared WSL2 disk and daemon spread it widely from run to run
(riftal-infra#1147, riftal-pm#1367).

CI run, on the pinned core image the release is built on:

```text
ok   probe run on local-pocketmine-mp:e83eb5d407782cd6bb6b279e3e5deaf9787ed33a, exit 1
WRITE LATENCY: player file write p99 29.669 ms over 100, chunk write p99 27.297 ms over 100
WRITE LATENCY FAIL: K, player file write p99: 2 x 29.669 ms = 59.338 ms, not under 25 ms
WRITE LATENCY FAIL: W, slower tile save p99: 2 x 29.669 ms = 59.338 ms, not under 25 ms
```

## 2. Operator gate closed, before an instance opens

Spec 024 (criterion 8) and the steward's ruling on riftal-pm#1557. On an
instance where `lib`'s `DevGate` is closed, `custody` removes `give`,
`enchant`, `xp` and `defaultgamemode` from the command map at enable, so no
operator and no console can create an item, an enchantment or experience.
`DevGate` is open only with the `riftal-dev-bots` option on, xbox-auth off and
`RIFTAL_DEV_ENV=1`. The production compose and the instance definition set
none of the three that way, and this step's log line is what proves it.

Before the instance opens, read its boot log, with `T` as Bring-up set it:

```sh
dc logs --no-color --since "$T" instance | grep -F 'Dev gate'
```

It must carry a line from
`custody`, once, that ends in exactly this text. The plugin logger puts a
prefix before it, such as `[Server thread/INFO]: [RiftalCustody] `:

```text
Dev gate closed: operator item creation is off. Removed commands: give, enchant, xp, defaultgamemode.
```

An instance whose log carries `Dev gate open: operator item creation is on.`,
or neither line, does not open. Neither line means the instance is not running
a `custody` that carries the rule, or it stopped before enable. An instance
whose log carries this critical line has stopped at enable and does not open
either:

```text
The server default game mode is creative, which no instance with the dev gate closed may run. Set gamemode to survival.
```

The release image already carries `RiftalCustody.phar`, so this step needs no
image change. It reads the log, never the compose file: the compose says what
should happen and the log says what did.

Every operator act on production is Nasir's: the console, `op` and `deop`,
`ops.txt`, bans, kicks, stops and any restore. No agent, script or scenario
performs one there, and none is needed to pass this step.

Release run, a boot of the release image. Only a boot on the chosen host is the
go-live result, as in step 1.

```text
== GO-LIVE step 2: the operator gate
  ok    step 2: custody closed the operator gate on this boot
        [21:56:48.739] [Server thread/INFO]: [RiftalCustody] Dev gate closed: operator item creation is off. Removed commands: give, enchant, xp, defaultgamemode.
```

## 3. Alpha players are told progress may be wiped

Nasir's wipe policy, riftal-pm's decision log, 2026-08-29. Alpha state does not
carry across to launch: wipes between MVPs are allowed and announced in
advance, and the launch deploy is the last allowed wipe, the one in `WIPE.md`.
The policy stands. What the game itself tells a player is one line, which
riftal-game#2294 moved from a chat message into the first-join intro form.

A new player reads it at the foot of the intro form, RiftalWelcome's
`IntroForm` (`welcome/src/RiftalGames/Welcome/IntroForm.php`). The form is
titled "Riftal", opens once as the arrival shot ends, and is sent only to an
account the walkthrough has not met that holds the first rank. It is not a chat
message and not sent on every join, so a returning player is never shown it.
The last line is grey italic, and the buttons are "Show me the way" and "I know
the way":

```text
You are a prisoner in the pit.
Mine. Sell. Rank up. Go deeper.

Closed alpha: progress may be wiped.
```

The line does not say that wipes are announced in advance, that the launch
deploy is the last one, or what a wipe clears. Those are policy, not game text.

This repository has no carry-over procedure and needs none: the pit replan left
one shared pit world, so no zone's state survives into launch either.

RiftalWelcome is in the launch roster of `instances/alpha/instance.env`
(`RIFTAL_PLUGINS`), so the instance loads it. Before the launch deploy, confirm
the release image's `RiftalWelcome.phar`, in `/opt/riftal/plugins`, still
carries the line. The form is shown to a player, not logged at boot, so read the
image, never the source tree. A throwaway container with `--network none` prints
exactly one line, `NOTICE PRESENT` when the words are in the phar's intro form
and `NOTICE MISSING` for a missing phar, a missing file or other words. Anything
but `NOTICE PRESENT` means the image does not carry it, and the deploy does not
start:

```sh
docker run --rm --network none --entrypoint php "riftal/pocketmine-mp:$TAG" -r \
  '$t = @file_get_contents("phar:///opt/riftal/plugins/RiftalWelcome.phar/src/RiftalGames/Welcome/IntroForm.php");
echo is_string($t) && str_contains($t, "Closed alpha: progress may be wiped.") ? "NOTICE PRESENT\n" : "NOTICE MISSING\n";'
```

The policy promises wipes are announced in advance. Nasir's announcement of the
wipe date keeps that promise, and sending it is part of section 7.

Running a wipe on a host is Nasir's, as `WIPE.md` says. A host with the new
volumes of Bring-up holds nothing to wipe.

Release run, the notice read:

```text
== GO-LIVE step 3: the wipe notice in the release image
NOTICE PRESENT
```

CI run, the results of the wipe and wipe volumes self-tests:

```text
all 51 assertions passed
all 116 assertions passed
```

## 4. Binary log retention confirmed, before the database holds anything

ADR 005 names the MySQL binary log as the only per-change history of a balance,
and `README.md` (Binary log retention) records the retention it must keep: the
log on, `ROW` format, `FULL` row images, 30 days before automatic purge
(riftal-infra#268). `production/compose.yaml` sets those as flags on the
`mysql` service. This step reads them back from the running server, since the
compose says what should happen and the server says what did.

With the external volumes created (step 6, Bring-up), start `mysql` alone, so no
instance has connected to it, and wait until it is healthy:

```sh
dc up -d mysql

dc exec -T mysql bash -c \
  'MYSQL_HOST=127.0.0.1 MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" bash -s' \
  < deploy/binlog-check.sh
```

The script runs inside the `mysql` container, which publishes no port, and
takes the root password from that container's own environment, so no secret
reaches the host's command line. It must print `binlog-check: PASS` and exit 0.
Exit 1 names each setting that differs, and the database does not open to
players: a server that keeps less than 30 days is a lost audit trail, found
only when it is needed. Any other output, or no output, is not a pass.

Only the run on the chosen host is the go-live result, as in step 1.

CI run: the production compose self-test, on MySQL at the compose's digest and
flags, then the binlog self-test and its count:

```text
  ok    migrate checked the binlog, applied 2 migration(s) and provisioned the logins
        binlog-check: PASS
14 passed, 0 failed, 14 expected
```

Release run, the same read on the launch tag's `migrate`:

```text
  ok    migrate checked the binlog, applied 58 migration(s) and provisioned the logins
        binlog-check: PASS
```

## 5. Image rollback rehearsed

Spec 016 criterion 3. A rollback is the previous tag (`../CLAUDE.md`,
Containers). The check needs two release tags, N and N-1, each saved with
`transfer-images.sh save` and held by the checking daemon at the ids its record
names. In the release run N was saved, removed and loaded back, and N-1 was
saved on the daemon that built it. N-1 is built for this check alone from the
riftal-game commit the run is given as `previous_game_commit`: it is named under
`riftal_smoke_prev/`, the run removes it, and no host holds it.

```sh
bash deploy/rollback-check.sh <release dir N> <release dir N-1> <evidence dir>
```

It starts MySQL by the production compose's digest and one release instance from
`instances/alpha/instance.env`, Xbox authentication on, all named
`riftal_smoke_rb_<pid>_*`, on an `--internal` network with no port published,
and removes them when it ends. It deploys N, requires the running `{{.Image}}`
to be the record's `R_ID`, prints the labels from the running image and fails
when the tag's `core`, `game` or `infra` part does not start its label. It
writes a marker into `/data` and a row under N into MySQL, stops N with
`docker stop` and requires its `Stopping other threads` line, deploys N-1 and
holds the window, 600 s: still running and `healthy`, `RestartCount`, `StartedAt`
and image id unchanged, no `EMERGENCY`, `ALERT`, `CRITICAL` or `ERROR` line in
the log. Then it reads both markers back.

`ROLLBACK CHECK PASS` with exit 0 is the pass, 1 a finding, 2 a refusal. Tags
whose ops images carry another `grants.sql` or migrations set are refused before
anything starts: that rollback is `ROLLOUT.md`, "When a restore is a rollback".

When the check runs, its report's `proxy image: SKIPPED` line is expected, since
launch runs none.

The host's first release has no earlier one to return to, and the check does not
run there: if that release fails, the server does not open, and data is what step
6's restore covers. From the second release on, the earlier release's tarball and
images stay on the host until the new one has survived a peak. Its tag is the
rollback when the release run for the new one built its N-1 from the earlier
release's riftal-game commit and printed `TAG SWAP`. When it printed
`RESTORE PATH`, the rollback is `ROLLOUT.md`, "When a restore is a rollback".

Release run, which of the two these tags have:

```text
== GO-LIVE step 5: rollback from N to N-1
saved riftal_smoke_prev/pocketmine-mp:2026-12-15-corecc65a7f-game0566ef8-infrae425234 (da4915889b4da455511c61dfb4a8fa13e3a320f0a4e338d372173ab487badf2d)
saved riftal_smoke_prev/backup:2026-12-15-corecc65a7f-game0566ef8-infrae425234 (750991bf6a20bef15c6182779baa4b290df41123149f77109c0fb2a6bd9c720d)
image store containerd-overlayfs
archive /tmp/tmp.jBXDP8eVVM/p/images-2026-12-15-corecc65a7f-game0566ef8-infrae425234.tar sha256 2dcb39eb9d10e50ebc0b1accc70bf84a5d813a07ce596ec83dc21ffc6126aedb
record of 2026-12-15-corecc65a7f-game0566ef8-infrae425234:
        R_ID=da4915889b4da455511c61dfb4a8fa13e3a320f0a4e338d372173ab487badf2d
        B_ID=750991bf6a20bef15c6182779baa4b290df41123149f77109c0fb2a6bd9c720d
        ARCHIVE_SHA256=2dcb39eb9d10e50ebc0b1accc70bf84a5d813a07ce596ec83dc21ffc6126aedb
ROLLBACK CHECK PASS: 2026-12-15-corecc65a7f-game0342eaa-infrae425234 to 2026-12-15-corecc65a7f-game0566ef8-infrae425234, proxy image SKIPPED, 600s window
step 5 rollback: TAG SWAP, ROLLBACK CHECK PASS: 2026-12-15-corecc65a7f-game0342eaa-infrae425234 to 2026-12-15-corecc65a7f-game0566ef8-infrae425234, proxy image SKIPPED, 600s window
```

This release's rollback is the tag swap, and the check passed it: N-1 held for
the whole 600 s window and the marker and the row under N survived. The two
tags carry the same `grants.sql` and the same migrations, the newest being 0060.
N-1 is built from riftal-game `0566ef877c2e1533a117b5d0bbdb8abb177a2a61` at
this release's infra commit, so it is not the tag the live host runs before this
update, `2026-12-15-corecc65a7f-game0566ef8-infra28cf3ff`: that tag carries the same
riftal-game commit, and differs in its infra commit and in the digest of every
phar. That tag is the rollback the steps use, on the same database
(`ROLLOUT.md`, "This update on the live host", "The way back"). Nothing in this
release touches the database or the grants, so the swap stays the way back after
players have joined. Only a restore is limited: after the first join it is
destructive and Nasir's call, as `ROLLOUT.md`, "When a restore is a rollback",
sets out.

CI run, the check's self-test on a fake runtime:

```text
40 passed, 0 failed
```

## 6. Backup scheduled, taken and restored under the production compose

Spec 016 criterion 5. Every command here that starts or stops the instance,
takes a set or restores one on a real host is Nasir's, in a shell set up as in
"Place the secrets". No step sets a `PRODUCTION_*_VOLUME` variable, which exist
so the self-test can use throwaway volumes.

### Bring-up

On a first bring-up the three external volumes do not exist. This prints
nothing; a name it prints is data already on the host, and is a stop:

```sh
docker volume ls --format '{{.Name}}' | grep -E '^riftal-(mysql|world|sets)$'
```

Then create them, and run step 4 before `migrate`:

```sh
docker volume create riftal-mysql
docker volume create riftal-world
docker volume create riftal-sets
dc up -d mysql
```

Repeat `docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q mysql)"`
until it prints `healthy`, run section 4's read, and only then:

```sh
dc run --rm migrate
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q instance)"
```

`migrate` passes as in "The alpha host" step 4. Repeat the `inspect` until it
prints `healthy`. LOADS is that section's step 6, with `instance` for `alpha`.

Release run:

```text
  ok    migrate checked the binlog, applied 58 migration(s) and provisioned the logins
  ok    the first boot reached LOADS
        LOADS PASS: Done on line 151, RiftalCustody enabled on line 63 before the first world on line 67
  ok    RiftalCapture and the roster are enabled and online mode is on
  ok    the roster files are the ones R's labels name
  ok    the first boot seeded every listed zone with the tag's hashes
  ok    the instance reads healthy by R's HEALTHCHECK
  ok    the instance image is R's recorded id
  ok    backup runs B's recorded id
  ok    backup's loop ran at once on the same up: complete at /backups/20261215T215644791630277Z
```

### Where the schedule is confirmed

`backup` runs a set at once and then every `BACKUP_INTERVAL_SECONDS`, 21600 by
default, and comes back after a reboot:

```sh
docker inspect --format '{{.State.Status}} {{.HostConfig.RestartPolicy.Name}}' "$(dc ps -q backup)"
dc logs --no-color backup | grep -E 'complete at /backups/|backup-loop: run at'
```

The first prints `running unless-stopped`. The first run races the instance's
boot, as in "The alpha host" step 5. The schedule is confirmed when a run one
interval later has logged its own `complete at /backups/<ts>` line. Any `failed`
line after the first run is a finding. Nothing alerts on one, and the sets are
on the same host's disk as the data, so they do not survive its loss.

No staging run waits an interval or reboots. The release run shows the first run
alone, in the lines under Bring-up above, so the later run and the return after
a reboot are first seen on the host.

### A set while the instance runs

```sh
dc exec -T backup bash /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
dc exec -T backup grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
```

The pass is `capture_mode.riftal-world: held <id>` and `capture_fence: <id>`
with the same `<id>`.

### Restore

Run the set and the restore once on the chosen host before it takes anyone,
while it holds no player's data. Stop the instance, then `backup` between two
runs, exactly as "The alpha host" step 7 does, reading
`A="$(dc ps -q instance)"`.

With both stopped, mark the instance's volume, take the set to be restored, and
mark the volume again. This sets `SET` anew: the set restored is this one, not
the one taken above while the instance ran.

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ | tee /data/riftal-restore-before'
dc run --rm backup /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
docker run --rm -m 1g --cpus 1 --network none -v riftal-sets:/backups:ro "riftal/backup:$TAG" \
  grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ >/data/riftal-restore-after'
```

The manifest must print `capture_mode.riftal-world: stopped` and a
`capture_fence: <id>` line. A set without either is not restored.

The next block is conditional, both of its commands. Run it only when
`riftal-world` was just created, on a replacement host or volume: the first
command gives the empty volume the instance's owner, the second starts `mysql`,
which must be healthy before going on. On the host that just took the set above,
run neither.

```sh
docker run --rm --network none -v riftal-world:/data --entrypoint true "riftal/pocketmine-mp:$TAG"
dc up -d mysql
```

Then restore:

```sh
NET="$(docker inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$(dc ps -q mysql)")"
MYSQL_PASSWORD="$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$SECRETS")" \
  docker run --rm -m 1g --cpus 1 --user root --network "$NET" \
  -v riftal-sets:/backups:ro -v riftal-world:/worlds/riftal-world \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD -e MYSQL_DATABASE=riftal_alpha \
  -e "BACKUP_SET=/backups/$SET" "riftal/backup:$TAG" bash /opt/riftal/ops/deploy/restore.sh
```

It must print `restore /backups/<ts>: complete, database riftal_alpha and 1
world volume(s) rebuilt`. Read the state back, then run `migrate` and start the
stack:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data:ro "riftal/backup:$TAG" \
  bash -c 'cat /data/riftal-restore-before; test ! -e /data/riftal-restore-after && echo after-marker absent'
dc run --rm migrate
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q instance)"
```

Repeat the `inspect` until it prints `healthy`, and only then read the boot log:

```sh
dc logs --no-color --since "$T" instance | grep -E 'seed-levels: .*(present at|seeded at)|LEVEL DIFFERS'
```

The pass is all of:

- the `restore ... complete` line above;
- the read prints the time `tee` printed before the set was taken, and
  `after-marker absent`: the volume holds what it held at backup time and
  nothing written after;
- `migrate` prints `binlog-check: PASS`, `nothing pending, <n> migration(s)
  already applied` with the same `<n>` the bring-up's `migrate` applied, and the
  thirteen `provisioned login` lines, one for each login in the secrets file but
  root's and the two feedback logins', and two more lines for `feedback` and
  `feedback_worker`: `provisioned login` for each whose role the release's
  `grants.sql` creates, `skipped login` for each whose role it does not, so
  fifteen `provisioned login` lines or thirteen and two `skipped login` lines:
  the database rows of its migration history came back;
- the instance reads `healthy`, and LOADS passes over the instance's log since
  `$T` ("The alpha host" step 6, with `instance` for `alpha`);
- the boot log holds one `<zone> present at /data/worlds/<zone>; nothing
  seeded` line for each zone `RIFTAL_LEVEL_ZONES` names in
  `instances/alpha/instance.env`, which the production compose reads, and no
  `seeded at` or `LEVEL DIFFERS` line.

Any other result is a stop, and the host takes nobody. The two marker files stay
on the volume; the server reads neither.

A later restore, such as onto a replacement host or volume, restores a set that
already exists: set `SET` to it, take no set and write no marker. The pass is
the list above without the marker read, with `<n>` the count of migrations the
set's release applied.

### Rehearsal

Both runs are `alpha-selftest.sh --production`: on `production/compose.yaml` as
committed it takes a held set while the instance runs, stops it, restores onto
fresh volumes and reads a database row and a file in the level back. Only a run
on the chosen host is the go-live result, as in step 1.

CI run, which proves the topology and the mechanism on stub plugins and the real
`RiftalCapture.php`:

```text
        capture_mode.riftal-world: held 20261204T112412124951580Z
capture_fence: 20261204T112412124951580Z
  ok    the set restored as root onto fresh volumes with neither override
  ok    the marker file in level pit read back as it was at backup time
30 assertions passed: the production compose restored its own backup.
```

Release run, the same pass list against the launch instance's real images,
plugins and levels:

```text
== a coordinated backup while the instance runs
  ok    the set's manifest holds the volume and carries a capture_fence line
        capture_mode.riftal-world: held 20261215T215701693995807Z
capture_fence: 20261215T215701693995807Z
  ok    the instance stopped on stop and exited 0
== the set restored onto fresh volumes
  ok    the set restored as root onto fresh volumes with neither override
  ok    the restored capture fence is lowered
  ok    the second migrate provisioned every login the dump does not carry
  ok    the boot on the restored state reached LOADS
        LOADS PASS: Done on line 151, RiftalCustody enabled on line 63 before the first world on line 67
  ok    the restored boot found every zone present and seeded nothing
  ok    the balance read back as 500 through root, and the accounts login reads the restored accounts table
  ok    the marker file in level pit read back as it was at backup time
  ok    the restored instance stopped on stop and exited 0
44 assertions passed: the production compose restored its own backup.
```

## The packs and the item registry

The riftal-pm workspace's spec 036 (custom item registrar and items). This
section cites what that spec names. The release cited above carries
`riftal_items_RP.mcpack` and `RiftalItems.phar`, which its image labels name,
and its riftal-game commit holds migration `0049_create_item_registry.sql`. Its
run performs none of the reads below. The release passes them on the chosen
host before it opens, and a release that carries any of these pieces but not
all is not opened. Every read runs on the chosen host after Bring-up or step 5
of "The alpha host", with `instance` for `alpha`.

**Why the registry is checked here.** An instance that decodes a stored item
whose id it has not registered turns it into air. Every instance loads
`RiftalItems` at startup from the same `items.yml`, and the boot test compares
the id list's hash with the one row `item_registry` holds for its
`registry_version`.

**`items.yml` is append-only.** An entry is only ever added at the end. An id
is never renamed, reused or reordered, and `registry_version` only rises.
Numeric ids follow file order, so a reorder or a rename moves every id after
it: each stored item under a moved id, in a cell stash, an inventory or an
auction listing, decodes to air on the next boot, and the items are gone. The
hash row exists to stop that boot (spec 036 criterion 5), and it is the last
guard, not the first. Hand-checking the file is the first.

**1. Three packs, each at its recorded sha256.** Each pack sits beside a
`<pack>.sha256` file that holds its digest. The instance's own `stage-resource-pack.sh`
already refuses a boot when a pack differs from its file, so this read shows
the three digests and that the copy staged for clients is the same:

```sh
dc exec -T instance bash -c '
  sed -n "s/^  - //p" /opt/riftal/resource_packs/resource_packs.yml
  cd /opt/riftal/resource_packs && cat bbstudio_RP.mcpack.sha256 \
    riftal_effects_RP.mcpack.sha256 riftal_items_RP.mcpack.sha256 \
    && sha256sum --check bbstudio_RP.mcpack.sha256 \
    riftal_effects_RP.mcpack.sha256 riftal_items_RP.mcpack.sha256
  cd /data/resource_packs && sha256sum bbstudio_RP.mcpack \
    riftal_effects_RP.mcpack riftal_items_RP.mcpack'
```

The pass is all of: the first three lines name `bbstudio_RP.mcpack`,
`riftal_effects_RP.mcpack` and `riftal_items_RP.mcpack` and no other pack, each
`.sha256` file prints one 64-hex digest followed by its own pack's name, each
`sha256sum --check` line ends in `OK`, and the last three digests equal the
three the files printed, pack for pack. A missing file, a `FAILED` line or a
digest that differs from its file is a stop, and the instance does not open.
This text holds no digest: the file beside each pack is the record, and a new
studio export replaces the pack and its file together.

**2. `RiftalItems` loaded.** LOADS (step 6 of "The alpha host") must pass as
before. Beside it, the instance's boot log from this start carries the enable
lines of `RiftalItems` and of `RiftalCells`, `RiftalEconomy`, `RiftalGangs`,
`RiftalAnvil`, `RiftalEnchants` and `RiftalRares`, which list it under `depend`.
`RiftalItems` is `load: STARTUP` and those six are not, so it enables before each
of them. It
softdepends `RiftalCustody`, which therefore enables first:

```sh
dc logs --no-color --since "$T" instance | grep -nE \
  '\]: Enabling Riftal(Items|Cells|Economy|Gangs|Anvil|Enchants|Rares) v|/(EMERGENCY|ALERT|CRITICAL|ERROR)\].*RiftalItems'
```

The pass is exactly seven lines, one `Enabling` line for each of the seven
plugins, with `RiftalItems`'s on the lowest line number. A missing `Enabling`
line, or a line above WARNING that names `RiftalItems`, is a stop, and the
instance does not open. `loads-check.sh` in this tree names `RiftalCustody`
only, so this read is the one that names `RiftalItems`.

**3. `item_registry` holds the shipped version.** The first instance to boot
a `registry_version` writes its row, so on a first bring-up the table is empty
until the instance reaches enable, and the read follows that boot:

```sh
dc exec -T mysql bash -c \
  'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot riftal_alpha \
    -e "SELECT registry_version, ids_sha256 FROM item_registry"'
```

The pass is one row per `registry_version` the host has ever booted, and for
the release being opened the row whose `registry_version` is the integer at
the top of that release's `items.yml` and is the highest in the table. Its
`ids_sha256` is a 64-hex digest. Spec 036 names no file that holds the
expected digest, so this read records it: Nasir notes the pair when it first
appears, and a later boot of the same version on any instance that reaches
Done shows the stored row accepted it, since a differing hash stops the boot
at enable with an error naming the first differing id. An empty table after
the instance reached Done, or a `registry_version` below the release's, is a
stop. The table is never emptied and a row is never deleted or edited by
hand to get past a boot refusal: the refusal is the table doing its work.

**4. The boot refusal, seen once on purpose.** Spec 036 criterion 4: an
instance started without `RiftalItems.phar` does not reach Done. The release
image's own start command refuses it: for every phar the roster needs,
`start-release.sh` stops with `start-release.sh: <path> is missing from this
image` when the file is absent or empty (`images/release/start-release.sh:300-302`),
and the phars are baked into the image, so the read hides the file with an empty
one, as `deploy/release-start-selftest.sh:364-366` does for `RiftalCapture.php`.
The read starts the release image once, with the alpha definition's environment
and the secrets file, and is `--network none` with no data mount, so it publishes
nothing, reaches no database and can touch no volume of any instance:

```sh
EMPTY="$(mktemp)"
rc=0
out="$(docker run --rm --network none -m 1g --cpus 1 \
  --env-file "$REL/instances/alpha/instance.env" --env-file "$SECRETS" \
  -v "$EMPTY:/opt/riftal/plugins/RiftalItems.phar:ro" \
  "riftal/pocketmine-mp:$TAG" 2>&1)" || rc=$?
echo "exit $rc"
printf '%s\n' "$out" | tail -n 3
printf '%s\n' "$out" | grep -cE '^roster |Done'
```

`REL` is the tree's root under Bring-up, and `SECRETS` and `TAG` are the names
that section sets. The pass is all of: `exit 1`, a last line that is exactly
`start-release.sh: /opt/riftal/plugins/RiftalItems.phar is missing from this
image`, and a final count of `0`, since the refusal comes before the roster's
`roster <sha256>` lines and before PocketMine starts. Any other first refusal
means the alpha definition is at fault, not the phar, and the read is not
passed. `exit 0`, or a boot that gets as far as a `roster` line, means this
release's `start-release.sh` does not require `RiftalItems`, which is the
failure this read exists to catch, and the instance does not open. The refusal
comes before `/data` is written (`images/release/start-release.sh:22-23`), and
`--rm` removes the anonymous volume the base image declares for it.

Only the run on the chosen host is the go-live result, as in step 1.

## Join check, before the bind is widened

Spec 016 criterion 2. Read the running instance, not the compose file:

```sh
docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$(dc ps -q instance)" \
  | grep -E '^(POCKETMINE_ARGS|RIFTAL_DEV_ENV)='
dc exec -T instance grep -F 'verify-xuid' /data/pocketmine.yml
docker inspect --format '{{json .NetworkSettings.Ports}}' "$(dc ps -q instance)"
```

The pass is all of: `POCKETMINE_ARGS` carries `--xbox-auth=true` and no
`--riftal-dev-bots`, there is no `RIFTAL_DEV_ENV` line, `verify-xuid` reads
`true`, and the publishes are `19132/udp`, `19132/tcp` and `19140` to
`19160/udp`, each on `127.0.0.1`.

An unsigned client being refused is rehearsed by the release run alone: it sends
one offline-mode login to the real instance from inside its network namespace.
No step on the host sends one. The signed-in join is in section 7.

Release run:

```text
  ok    the instance takes online mode and no dev path from its definition
  ok    the publishes are the three of ADR 056, on 127.0.0.1
== GO-LIVE step 7 and criterion 2: the running instance's settings
        verify-xuid=true
  ok    criterion 2: xbox-auth is true and verify-xuid is at its default
  ok    criterion 2: no dev bots option and no RIFTAL_DEV_ENV
== criterion 2: one offline-mode login
        CLIENT login sent
        Server requested disconnect: You need to authenticate to Xbox Live.
        CLIENT disconnect You need to authenticate to Xbox Live.
        Server closed connection: undefined
        CLIENT close
        [21:57:00.661] [Server thread/INFO]: [NetworkSession: 127.0.0.1 41422] Player: RiftalRefused
        [21:57:00.676] [Server thread/INFO]: [NetworkSession: RiftalRefused] Session closed: Not authenticated
  ok    criterion 2: the unsigned client is refused as not authenticated and never joins
```

## 7. The last step, Nasir's: advertise, join and open

Only Nasir performs this step, and nothing in it is left to the loop. No staging
run has widened a bind or joined signed in: the steward's ruling on
riftal-infra#1428 (comment 7398794375) puts the join here, since no staging
venue lets a signed-in client reach a release image. The bind set here is the
instance's own, `INSTANCE_BIND`: there is no proxy (the steward's ruling on
riftal-pm#2258, comment 7222452543).

1. Choose and pay for the host. Make the tarball, check the release
   directory, bring both to it ("The release reaches the host"), and run items 2
   to 11 of "Order on the host" there.
2. Send the wipe date announcement (section 3).
3. Set a firewall outside the host that admits only his own address to
   `19132/udp`, `19132/tcp` and `19140-19160/udp`. Docker's publishes pass a
   host firewall such as `ufw`.
4. Add both lines to `$SECRETS`, the env file that `--env-file` names, kept
   outside every checkout and never committed:

   ```sh
   INSTANCE_BIND=<the host address to publish on>
   INSTANCE_ADVERTISE=<the host's public IPv4 address>
   ```

5. Stop the instance cleanly, as "The alpha host" step 7 does, reading
   `A="$(dc ps -q instance)"`. Then run `T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"` and
   `dc up -d`, wait for `healthy`, and read LOADS and section 2's line again.
6. Before anyone else is let in, join signed in, with the released client, from
   a real device. If the join fails, remove both lines, stop and start the
   instance the same way, and the server does not open.
7. Only after that join, open the firewall to everyone. The server is open.

`production/compose.yaml` passes `INSTANCE_ADVERTISE` to the instance as
`RIFTAL_NETHERNET_ADVERTISE`, and the release image writes it into
`/data/pocketmine.yml` at every start. Unset, it is `127.0.0.1`, and no
NetherNet client outside the host can connect. It takes exactly one IPv4 address;
anything else stops the boot. One instance takes at most 21 NetherNet connections
at once while `RIFTAL_NETHERNET_ICE_UDP_MUX` is `false`.

Release run, the settings the start command wrote at the `127.0.0.1` default:

```text
        ice-udp-mux=false
        port-range=[19140,19160]
        advertise-addresses=["127.0.0.1"]
  ok    step 7: the start command wrote the NetherNet settings, advertising 127.0.0.1
```

The go-live runbook ends here.

## The alpha host

The riftal-pm workspace's spec 025 criterion 10 and ADR 045 item 8. This
section is read only after spec 025's host bootstrap is done, and done clean:
the archive's sha256 checked `OK`, the archive loaded, R
(`riftal/pocketmine-mp:<tag>`) and B (`riftal/backup:<tag>`) each at the id the
record beside the archive holds, the pair check passed, the tree extracted, and
`sha256sum -c ops.sha256` printing `OK` for every line with `sha256sum
ops.sha256` equal to B's `org.riftal.ops-sha256`. If any bootstrap step printed
anything else, this file is not read from that tree and the archive is not used.

Every step here is Nasir's. No agent runs any of them: the alpha compose's
`backup` and instance start, and `backup.sh` and `restore.sh` run, only in the
CI self-test `alpha-selftest.sh` (spec 025 criterion 8, ADR 027). The other
runbooks travel in the same tree, and their `$INFRA`, `wslc`, `riftal-dev` and
`riftal_dev` blocks are dev-stack commands, never host commands; this section
gives each host step's form.

### What the host needs

A container runtime with `docker compose`, coreutils `sha256sum` for the
bootstrap's checks and step 8, `grep` and `sed` for the reads and the root
password in steps 2 to 7, and `bash` and `awk` for the scripts step 9 runs from
the extracted copy with the host's own `docker` (ADR 045 item 6). Nothing else
is installed: MySQL, the scripts and the SQL run in containers.

### The names every step uses

The release directory holds the archive, its `record` and `meta`, and the two
text files that travel beside it: `deploy/alpha/compose.yaml` and the definition
`instances/alpha/`, at those paths relative to each other, since the compose
reads the definition as `../../instances/alpha/instance.env`
(`alpha/compose.yaml:43-44`). In every new shell:

```sh
REL=<the release directory>
OPS=<the directory the bootstrap extracted into, holding ops/, sql/ and ops.sha256>
TAG=<the release tag>
SECRETS=/etc/riftal/alpha/secrets.env
dc() { docker compose --env-file "$SECRETS" -f "$REL/deploy/alpha/compose.yaml" "$@"; }
```

`cat "$REL/instances/alpha/image"` must print `riftal/pocketmine-mp:$TAG`. Any
other tag means the definition beside the archive is not this release's, and
nothing below runs.

No step sets `ALPHA_MYSQL_VOLUME`, `ALPHA_DATA_VOLUME`, `ALPHA_SETS_VOLUME` or
`ALPHA_CAPTURE_VOLUME`: they exist so the self-test can point the compose at
throwaway volumes, and on the host the compose's own names apply. No step sets
`ALPHA_BIND` either, so every publish binds `127.0.0.1`. Widening it is
Nasir's act when the alpha opens, from a value no repository holds (spec 025
criterion 4), and is not a step here.

### Step 1. Place the secrets

The alpha compose reads fifteen secrets, each a `${NAME:?NAME is not set}`
(`alpha/compose.yaml`): `MYSQL_ROOT_PASSWORD`, `RIFTAL_DB_PASSWORD_ACCOUNTS`,
`RIFTAL_DB_PASSWORD_MINES`, `RIFTAL_DB_PASSWORD_RANKS`,
`RIFTAL_DB_PASSWORD_ECONOMY`, `RIFTAL_DB_PASSWORD_CELLS`,
`RIFTAL_DB_PASSWORD_EFFECTS`, `RIFTAL_DB_PASSWORD_ITEMS`,
`RIFTAL_DB_PASSWORD_GANGS`, `RIFTAL_DB_PASSWORD_RIOTS`,
`RIFTAL_DB_PASSWORD_PLOTS`, `RIFTAL_DB_PASSWORD_RARES`,
`RIFTAL_DB_PASSWORD_WELCOME`, `RIFTAL_DB_PASSWORD_FEEDBACK` and
`RIFTAL_DB_PASSWORD_BACKUP`. The launch roster in `instances/alpha/instance.env`
needs every login of them but backup's, and the start command refuses the boot
while one is unset. They live only in
`$SECRETS`, outside the release directory and the tree, mode 0600 in a 0700
directory (`README.md`, Secrets outside the repository). Each value is at least
24 characters of `[A-Za-z0-9]`, which the migration runner requires of every
login. Root takes the same form, so step 7 reads the exact value compose reads.
On a first bring-up, with no file there yet:

```sh
install -d -m 0700 /etc/riftal/alpha
test ! -e "$SECRETS" && (umask 077 && for name in MYSQL_ROOT_PASSWORD \
  RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_MINES RIFTAL_DB_PASSWORD_RANKS \
  RIFTAL_DB_PASSWORD_ECONOMY RIFTAL_DB_PASSWORD_CELLS RIFTAL_DB_PASSWORD_EFFECTS \
  RIFTAL_DB_PASSWORD_GANGS RIFTAL_DB_PASSWORD_RIOTS RIFTAL_DB_PASSWORD_PLOTS \
  RIFTAL_DB_PASSWORD_ITEMS RIFTAL_DB_PASSWORD_RARES RIFTAL_DB_PASSWORD_WELCOME \
  RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_BACKUP; do
  printf '%s=%s\n' "$name" "$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32)"
done >"$SECRETS")
dc config --quiet && echo secrets placed
```

The pass is `secrets placed`. An unset or empty secret stops `dc config` with
that secret's name. A file already there is kept: MySQL takes its root password
from the first start of an empty volume, so a second set of values would lock
the stack out of its own database. Each service receives only its own: root
goes to `mysql` and `migrate`, every login password to `migrate`, the roster's
to the instance and the backup login's to `backup`.

### Step 2. Create the external volumes

The compose marks MySQL's, the instance's and the backup sets' volumes
`external: true`, so no compose command, `down -v` included, removes them (ADR
045 item 4). `riftal-alpha-capture` holds only the capture request, and compose
makes it at `up`. On a first bring-up, `docker volume ls` lists none of the
three. Read the list first:

```sh
docker volume ls --format '{{.Name}}' | grep -E '^riftal-alpha-(mysql|data|sets)$'
```

It prints nothing on a first bring-up. A name it prints is data already on this
host, and creating over it is not this step: stop here and find out whose it
is. Only on an empty read, create the three:

```sh
docker volume create riftal-alpha-mysql
docker volume create riftal-alpha-data
docker volume create riftal-alpha-sets
```

### Step 3. Start MySQL

```sh
dc up -d mysql
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q mysql)"
```

Compose pulls `mysql@sha256:<digest>` from Docker Hub by the digest the
compose pins; it is not in the archive. Repeat the second command until it
prints `healthy`. `unhealthy` is a stop.

### Step 4. Run `migrate`

```sh
dc run --rm migrate
```

`migrate` is under `profiles: [ops]`, so `up` never starts it and it runs only
by name. It runs `binlog-check.sh` and then `run-migrations.sh` from B, with
the migrations and `grants.sql` at `/opt/riftal/sql` (ADR 045 items 3 and 5).
The pass is exit 0 with `binlog-check: PASS`, `applied <n> pending
migration(s)` and one `provisioned login <name> with role <role>` line for each
of `accounts`, `mines`, `ranks`, `economy`, `cells`, `effects`, `items`,
`gangs`, `riots`, `plots`, `rares`, `welcome`, `feedback` and `backup`. The alpha
compose gives `migrate` no password for `feedback_worker`, so that login prints no
line here, and a release whose `grants.sql` has no `feedback` role prints a
`skipped login feedback` line in place of its `provisioned` one.
A `binlog-check` failure stops the migrations, and no instance starts.

### Step 5. Start the stack

```sh
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q alpha)"
dc logs --no-color backup | grep -E 'complete at /backups/|backup-loop: run at'
```

`up` starts `mysql`, `backup` and then the instance, which waits for MySQL to
be healthy and `backup` to be started, so ADR 027's order holds: migration,
then a backup image running, then the instance. Repeat the `inspect` until it
prints `healthy`; R's `HEALTHCHECK` allows a 180 s start period. A container
that stays `starting` or reads `unhealthy` is a stop.

`backup` runs B's `CMD`, `backup-loop.sh`, which runs `backup.sh` at once and
then every `BACKUP_INTERVAL_SECONDS`, 21600 by default. Its first run races the
instance's boot (`alpha-selftest.sh:390-391`), so a `backup-loop: run at <time>
failed` line from that run alone is not a finding. Any later run that logs one
is, since a failed run is logged and the loop keeps going (spec 008 criterion
5).

### Step 6. LOADS

```sh
dc logs --no-color --no-log-prefix --since "$T" alpha \
  | docker run --rm -i -m 1g --cpus 1 --network none "riftal/backup:$TAG" \
    bash -c 'cat >/tmp/boot.log && exec /opt/riftal/ops/images/loads-check.sh /tmp/boot.log'
```

The tree's `images/loads-check.sh` reads the instance's log from this start in
a one-off B container with no network (ADR 045 item 6). The pass is exit 0 and
one `LOADS PASS:` line. `LOADS FAIL` names each failure, and the stack does not
open. `--since "$T"` keeps earlier boots of the same container out of the log.
The same log answers section 2's dev gate line:

```sh
dc logs --no-color --since "$T" alpha | grep -F 'Dev gate closed'
```

From the first release that carries spec 036's items, LOADS is not the whole
of this step. The four reads of "The packs and the item registry" run after
it, with `alpha` for `instance` and `$REL`, `$SECRETS` and `$TAG` as set above:
the three packs at their sha256, `RiftalItems` loaded, `item_registry` holding
the shipped version, and the boot refusal seen once, which is a one-off
container of the release image and not a read of the running `alpha`. Any one
of them failing stops the alpha from opening, as a LOADS FAIL does.

### Step 7. The restore, before the alpha opens

Nasir's rehearsal of the restore on this host, with this tag, before anyone
joins (spec 025 criterion 10, spec 008 criterion 3). It runs once on a host
that holds no player's data yet. Every later restore on alpha data is also
Nasir's, in the same form.

Stop the instance with `stop` on its stdin, never a kill, which can corrupt a
level mid-write:

```sh
A="$(dc ps -q alpha)"
T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'stop\n' | docker attach --sig-proxy=false "$A"
docker wait "$A"
docker logs --since "$T1" "$A" 2>&1 | grep -F 'Stopping other threads'
```

The pass is `0` from `docker wait` and the `Stopping other threads` line. On
anything else nothing has been written yet: start the stack again (step 5) and
stop it again. A second unclean stop is a stop.

Then stop `backup` between two runs, so no run of the loop holds the lock or a
database session while the one-off run and the restore work:

```sh
dc logs --no-color --tail 3 backup
dc stop -t 10 backup
```

Stop it only between runs: when the log's last run ends either at `applying
retention` and its `pruning` lines, if any, or at a `backup-loop: run at <time>
failed` line, and no `dumping database` line follows. A run holds its lock
until its `pruning` lines are done, usually under a second, so wait a few
seconds after the last line, read the log again, and stop it only if nothing
new has appeared. `backup-loop.sh` is PID 1 under bash, which ignores SIGTERM,
so it ends `exited 137` after the grace period, harmless between runs
(`LEVEL-REPLACE.md` step 1).

Mark the instance's volume before the set is taken, take the set, and mark it
again after:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ | tee /data/riftal-restore-before'
dc run --rm backup /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-sets:/backups:ro "riftal/backup:$TAG" \
  grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ >/data/riftal-restore-after'
```

The one-off run takes `backup`'s own mounts and its dump login (ADR 045 row
26). Its manifest must print `capture_mode.riftal-alpha-data: stopped` and a
`capture_fence: <id>` line. A set without either is not restored: `restore.sh`
refuses it, and no step here sets `ALLOW_UNCAPTURED_SET` or
`ALLOW_UNFENCED_SET` (spec 025 criterion 9).

Restore that set as root in a one-off B container on the compose's network, in
the form the self-test proves (`alpha-selftest.sh:197-203`). Root's password
comes from the one entry of `$SECRETS` that `mysql` and `migrate` read, into
that one command's environment only:

```sh
NET="$(docker inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$(dc ps -q mysql)")"
MYSQL_PASSWORD="$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$SECRETS")" \
  docker run --rm -m 1g --cpus 1 --user root --network "$NET" \
  -v riftal-alpha-sets:/backups:ro -v riftal-alpha-data:/worlds/riftal-alpha-data \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD -e MYSQL_DATABASE=riftal_alpha \
  -e "BACKUP_SET=/backups/$SET" "riftal/backup:$TAG" bash /opt/riftal/ops/deploy/restore.sh
```

The pass is `restore /backups/<ts>: complete, database riftal_alpha and 1
world volume(s) rebuilt`. `restore.sh` refuses, before it touches anything,
while any other session is connected to MySQL or the instance's `server.lock`
is held, so a refusal naming either means a step above was missed.

Read the state back, then run `migrate`, since the dump carries no roles or
logins (`README.md`, Restore), then start the stack:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data:ro "riftal/backup:$TAG" \
  bash -c 'cat /data/riftal-restore-before; test ! -e /data/riftal-restore-after && echo after-marker absent'
dc run --rm migrate
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q alpha)"
```

Repeat the `inspect` until it prints `healthy`, as in step 5, and only then
read the boot log:

```sh
dc logs --no-color --since "$T" alpha | grep -E 'seed-levels: .*(present at|seeded at)|LEVEL DIFFERS'
```

The pass is all of:

- the read prints the time `tee` printed before the set was taken, and
  `after-marker absent`: the volume holds what it held at backup time and
  nothing written after;
- `migrate` prints `binlog-check: PASS`, `nothing pending, <n> migration(s)
  already applied` with the same `<n>` step 4 applied, and the same
  `provisioned login` and `skipped login` lines as the first bring-up's: the
  database came back with its history;
- the instance reads `healthy` (step 5), and LOADS passes over the log since
  `$T` (step 6);
- the boot log holds one `<zone> present at /data/worlds/<zone>; nothing
  seeded` line for each zone `RIFTAL_LEVEL_ZONES` names in
  `$REL/instances/alpha/instance.env`, and no `seeded at` or `LEVEL DIFFERS`
  line.

Any other result is a stop, and the alpha does not open on this host. The two
marker files stay on the volume; the server reads neither.

### Step 8. CLIENT on this tag

Read off the host; it runs nothing here. The alpha opens only on a tag that
carries a CLIENT pass of both spec 025 journeys, `m1-alpha-signed-in-join` and
`m1-alpha-unauthenticated-refused`, run on that same tag (the steward's ruling
on riftal-infra#2, its section (3)). Their verdict comments are posted on
riftal-pm#2071. Both must name this `$TAG` and the record's `ARCHIVE_SHA256`
and `R_ID`, and the `instance.env` sha256 they name must equal what this read
prints on the host at the time of the check:

```sh
sha256sum "$REL/instances/alpha/instance.env"
```

The definition beside the archive is what the instance runs, so a pass that
names any other sha256 was earned on a different definition (ADR 046 item 7,
"Matching at GO-LIVE"). A pass on another tag, or a `BLOCKED`, is not a pass
here.

### Step 9. Each release after the first

From the alpha's second release on, the new tag goes through, in this order:
the custody check and the grants check below, the `items.yml` comparison below,
step 3, step 4, the stop of the outgoing instance and `backup` below, step 5,
step 6 with its item reads and step 8. Steps 1 and 2
do not repeat: the secrets and the volumes stay. Step 7 does not repeat
either: it is the rehearsal on a host that holds no player's data yet, and a
later restore takes its form only when Nasir calls for one.

That order changes when `ROLLOUT.md` has instances stop before the release's
migrations run, for a coupled or unaudited change or under A migration that
drops a routine. The stop below, of the instance and `backup`, then comes before
step 4, `ROLLOUT.md`'s window backup runs between that stop and step 4, and
neither starts again before `migrate` has exited 0.

Before the outgoing tag's instance is replaced, and after any restart nobody
asked for, read the instance's logs with `custody-alert-check.sh` in a one-off
B container, the volume mounted read-only and the logs split under `/tmp`, one
file per process lifetime, oldest first (`README.md`, Custody alert check):

```sh
docker run --rm -i -m 1g --cpus 1 --network none -v riftal-alpha-data:/data:ro \
  "riftal/backup:$TAG" bash -s <<'EOF'
set -e
cd /tmp
shopt -s nullglob
cat /data/log_archive/*.log /data/server.log \
  | awk '/\/INFO\]: Loading server configuration/ { n++ } { print > sprintf("life-%03d.log", n) }'
/opt/riftal/ops/deploy/custody-alert-check.sh life-*.log
EOF
```

The pass is exit 0 and one `CUSTODY OK:` line. `CUSTODY ALERT` or exit 2 holds
the release.

Before the new tag's images are loaded, read its `items.yml` against the
outgoing tag's. Every entry of the old file must be in the new one, unchanged
and in the same order, with entries only after them. A rename, a reuse, a
removal or a reorder stops the release: stored items under a moved id decode to
air, and the new tag's boot would stop at enable on the stored hash. Two cases
pass:

- A release that appends entries has a `registry_version` higher than the old
  one. Step 6's third read then shows a second row, the new version's, written
  by the first instance to boot it, and the old row unchanged.
- A release that changes no id list keeps its `registry_version`, and its row
  stays as it is. Step 6's third read then shows the same single latest row,
  unchanged.

An older tag whose `registry_version` is below the highest row in
`item_registry` does not boot (spec 036, boot test), so section 5's tag swap
back across a version bump stops at enable. That is a stop reported to Nasir.
No row is deleted or edited to get the older tag up.

Before `migrate` runs on the new tag, run `grants-revoke-check.sh` from the
extracted copy with the host's own `docker`. Each older tag still in use gives
its `grants.sql` out of its own B, and its R and B stay loaded until the
release survives a peak:

```sh
OLD=<the outgoing tag>
docker run --rm --network none "riftal/backup:$OLD" cat /opt/riftal/sql/grants.sql >"$REL/grants-$OLD.sql"
INSTANCE_IMAGE=riftal/pocketmine-mp INSTANCES_DIR="$REL/instances" \
  bash "$OPS/ops/deploy/grants-revoke-check.sh" "$OPS/sql/grants.sql" "$TAG" "$OLD=$REL/grants-$OLD.sql"
```

The pass is exit 0 and one `GRANTS REVOKE OK:` line. Exit 1 names each new
REVOKE and the instance holding the older tag, exit 2 is never a pass, and
either one stops `migrate` from running. A file whose sha256 differs from the
older tag's `org.riftal.grants-sha256` label exits 2.

Before step 5 runs on the new tag, stop the outgoing instance and `backup`.
Step 5's `up` replaces each container on another image, and it stops a
container it replaces with SIGTERM and, 10 s later, a kill, since
`alpha/compose.yaml` sets no `stop_grace_period`. For the instance that is the
kill step 7 forbids, on a level that holds alpha data. For `backup` it can end
a run part way and leave its `.lock` behind (`README.md`, Stale lock sweep,
and `WIPE.md` step 2). Stop the instance as in step 7:

```sh
A="$(dc ps -q alpha)"
T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'stop\n' | docker attach --sig-proxy=false "$A"
docker wait "$A"
docker logs --since "$T1" "$A" 2>&1 | grep -F 'Stopping other threads'
```

The pass is `0` from `docker wait` and the `Stopping other threads` line.
Anything else is a stop, and step 5 does not run. Its `restart: on-failure`
leaves the instance stopped after a clean exit, so nothing starts the outgoing
tag again before step 5. Then stop `backup` between two runs, reading its log
as step 7 says:

```sh
dc logs --no-color --tail 3 backup
dc stop -t 10 backup
```

With both stopped, step 5's `up` replaces them on the new tag and starts
`backup` before the instance, and the new `backup`'s first run races the new
instance's boot as step 5 describes.

Run step 5 with `ALPHA_BIND` unset in the shell and absent from `$SECRETS`,
which `dc` reads for its variables, so the new tag's instance publishes on
`127.0.0.1` only, whatever the outgoing one bound. Steps 6 and 8 pass on it
before the alpha reopens. Reopening is Nasir's widening again, as in "The
names every step uses", and a new bind changes the instance's ports, so `up`
replaces the instance for it: stop it as above first.
