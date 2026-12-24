---
name: dev-stack
description: Start, check, or stop the local server and database on the dev PC - MySQL and one core instance with all eight zones, through dev-stack.ps1. Use when something needs a running local server or database, or when the local stack will not start.
when_to_use: Starting local development, needing a database or a running server to test against, or the local stack will not come up.
---

# Local dev stack

The runbook for the shared local stack: `riftal-mysql`, `riftal-instance` and a relay that clients and bots join through. `images/compose.yaml` defines it. To try a `riftal-game` branch on it, `riftal-game`'s `/test-server` starts from here.

The parent workspace's `dev-stack.ps1` runs it. It creates the instance itself from the parent's `devtools/instance-shape.js`, and refuses one that differs from `compose.yaml`, so there is no `wslc run` line to copy for it. Run it from the parent folder:

```bash
pwsh -NoProfile -File dev-stack.ps1 <command>
```

| Command | Does |
|---|---|
| `start` | MySQL, the instance, then the relay, each waited for |
| `restart` | Stop, then start. Loads new plugin files |
| `recreate` | Replaces the instance container. Its world volume stays |
| `stop` | Clean stop: relay, instance, MySQL |
| `status` | What runs. Changes nothing |
| `logs <mysql\|instance\|relay>` | Container logs. The parent's `node devtools/ops/logs.js` shows only the lines that matter |
| `wslc-mounts` | How many of the 15 mounts `wslc` allows are used up |
| `wslc-restart` | Stops the stack and restarts the `wslc` session, which frees the mounts |

Several sessions share this stack. Look at `status`, and at the lock `devtools/.stack-lock` in the parent, before you stop or replace anything.

## First time on a machine

1. **The core submodule**: `git -C ../pmmp-core submodule update --init build/php`. The image build copies `build/php/compile.sh` and fails at once without it.
2. **Settings**: copy `images/.env.example` to `images/.env` (gitignored) and set `MYSQL_ROOT_PASSWORD`. `dev-stack.ps1` fills missing plugin login passwords itself. Set any other line that ends in `=` by hand, `RIFTAL_DB_PASSWORD_BACKUP` included: at least 24 characters, `[A-Za-z0-9]` only. Never print the file.
3. **The core image**, again whenever `pmmp-core` changes. The first build compiles PHP and takes 20 to 40 minutes; later ones reuse that layer.

   ```bash
   wslc build -f ../pmmp-core/docker/Dockerfile -t local-pocketmine-mp \
     --build-arg GIT_HASH="$(git -C ../pmmp-core rev-parse HEAD)" ../pmmp-core
   ```

4. **The eight levels**: `lumber`, `mine_a`, `mine_b`, `mine_c`, `quarry`, `farm`, `pit`, `plots`. In `designer/`, run `uv run designer level build <zone>` for each ([details](../../../designer/levels/README.md)). Each fills a volume `riftal_smoke_level_<zone>`. A level is copied into `riftal-world` only when that zone is absent there; an existing one is never replaced.
5. **Network and MySQL**, from Git Bash in this repository:

   ```bash
   export MSYS_NO_PATHCONV=1
   set -a; . images/.env; set +a
   wslc network create riftal-dev
   wslc run -d --name riftal-mysql --network riftal-dev --network-alias mysql \
     --memory 1G --cpus 1 \
     --health-cmd "mysqladmin ping -h 127.0.0.1" \
     --health-interval 5s --health-timeout 5s --health-retries 24 \
     --health-start-period 30s \
     -p 127.0.0.1:3306:3306 \
     -e MYSQL_ROOT_PASSWORD="$MYSQL_ROOT_PASSWORD" -e MYSQL_DATABASE=riftal_dev \
     -v riftal-mysql:/var/lib/mysql mysql:8
   ```

   Wait for `ready for connections` with **`port: 3306`** in `wslc logs riftal-mysql`. The first boot logs an earlier line with `port: 0`, from a temporary server.
6. **Migrations and plugin logins.** Each plugin signs in to MySQL as itself, and the migration runner creates those logins. In the parent, `node devtools/instance-shape.js provision-hint` prints the commands. They use three mounts.
7. **Plugins and the first start**: `dev-stack.ps1 start -GamePlugins` builds the eighteen plugins from `riftal-game`'s `main` and starts the stack.

After that, `start` is enough. Repeat step 6 when a password in `images/.env` changes, when `riftal-game` has a new migration or grant, and after any restore.

## Is it up

PocketMine exits 0 even when a boot failed, so read the log:

- [ ] A line starting `Done (`.
- [ ] No line matching `/(EMERGENCY|ALERT|CRITICAL|ERROR)]`. The log prints `[<thread>/<LEVEL>]`, so a search for `[ERROR]` finds nothing on any boot.
- [ ] `Online mode is disabled`, which shows that the flags arrived.

A RakNet ping proves the port answers, not that a client can join. For that, join it, or run a bot scenario. What a plugin prints in chat does not prove a database write: read the row back.

Three things about `wslc` that mislead:

- `wslc list` hides exited containers. Use `wslc list --all`, and read `Status` and `ExitCode` from `wslc inspect <name>`.
- A crashed instance stays down. `dev-stack.ps1` creates it on `wslc` without the restart policy `compose.yaml` has. Find the cause, then `start`.
- The instance shows no health on `wslc`, because the script creates it without the healthcheck. `wslc` itself runs the `--health-*` flags (seen on 3.0.5), but MySQL's health gates nothing either. Judge by the log.

A warning that files under `/plugins` are not owned by `pocketmine` is normal with a Windows mount.

## Joining

- Bots and clients on this PC join the relay, `127.0.0.1:19142`. `wslc` answers pings on its own forwarded port but drops real sessions.
- A real client needs NetherNet. Hold the stack lock and `recreate` with `RIFTAL_SHARED_NETHERNET=on`. Without it a current client cannot join.
- **Nothing here leaves `127.0.0.1`.** Sign-in is off, so anyone who can reach the server can be anyone. No agent sets `RELAY_BIND`, changes `INSTANCE_BIND` from `127.0.0.1` or adds a firewall rule. Joining from a phone is Nasir's own act: he sets `RELAY_BIND`, opens the port on his private network and undoes both afterwards.

## Two instances

`compose.yaml` also defines `instance-b`, for anything that must work across instances. [The second instance](../../../docs/dev-stack-two-instance.md) has its commands.

## Stopping

Use `dev-stack.ps1 stop`. By hand it is `wslc stop -t 60 riftal-instance`: PocketMine turns SIGTERM into its normal shutdown. The log must end with `Unloading world` and `Stopping other threads`, with exit code 0. Never kill it. Don't stop it by piping `stop` into `wslc attach`: once a killed attach has closed the console's input, the server reads nothing more.

Leave the volumes. `riftal-world` and `riftal-mysql` hold the shared dev data, and removing one is a reset nobody asked for.

## When it will not start

1. Read what `dev-stack.ps1` printed. A refusal names what is missing.
2. Read `logs instance`:
   - `seed-levels:` names a level volume that is missing or half built. Build that zone.
   - `require-custody`, `require-accounts` or `require-items` names a missing plugin file or password. Start with `-GamePlugins`.
   - `RIFTAL BOOT LOOP` means three starts within 120 seconds of each other. Fix the earlier error in the same log, wait two minutes, start again.
   - A plugin that fails at its database login needs step 6.
3. MySQL exits with `Database is uninitialized`: `images/.env` was not loaded in that shell. Nothing was written, so load it and start again.
4. "Port in use" is an old container of yours holding `19132` or `3306`. Another session's container is not yours to remove.
5. `wslc` hangs, answers `ERROR_SHARING_VIOLATION` or refuses a mount: check `wslc-mounts`, then `wslc-restart`. Do not kill its processes; that can wedge it until the PC restarts.
6. A container cannot reach the database at `localhost`. The name is `mysql`.

## Rules

Never point this stack at the production database, and never load production data into it.
