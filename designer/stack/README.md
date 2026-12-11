# Designer stack

One core container, no proxy, no database. It also admits dev bots on
request; see [Bot scenarios](#bot-scenarios). `compose.yaml` is the definition;
the commands below are its standard docker form, followed by the `wslc` form
for local use. All paths assume this directory as the working directory and
`pmmp-core` as a sibling of `riftal-infra`.

The world lives on the named volume `designer-world`. Containers are
disposable, that volume is not. Never `down -v`, never `volume remove` it.

## Port

The instance's RakNet port publishes to host `19134/udp` by default, not
`19132`. The regular dev stack (`../../images/compose.yaml`, run by
`/dev-stack`) already holds `19132` for its always-on instance and `19133` for
its second one, so `19132` here would collide with it and one of the two
stacks would fail to bind, or silently steal the port depending on the
container engine. `19134` lets both stacks run at once, each answering its
own pong on its own port. Override with `DESIGNER_GAME_PORT` if `19134` is
also taken:

```sh
DESIGNER_GAME_PORT=19135 docker compose up -d
```

## Token

`DESIGNBRIDGE_TOKEN` has no default in `compose.yaml`. DesignBridge disables
itself on an empty token, so an unset one fails safe instead of falling back
to a literal every clone of this repo would otherwise carry. Export a value
before starting the stack, matching `designer/.env.example`'s empty
`DESIGNER_TOKEN`, which the toolkit reads to talk to the same plugin:

```sh
export DESIGNBRIDGE_TOKEN=choose-your-own-value
```

## Build the core image

The first build compiles PHP and takes 20 to 40 minutes. Later builds reuse
that layer.

```sh
docker build -f ../../../pmmp-core/docker/Dockerfile -t local-pocketmine-mp \
  --build-arg GIT_HASH="$(git -C ../../../pmmp-core rev-parse HEAD)" \
  ../../../pmmp-core
```

## Build DevTools.phar

Optional. Core ships only the phar and script plugin loaders, and DevTools
carries the folder loader for a plugin source tree. DesignBridge never loads
that way: it loads only as the phar below, and `designer level build` needs no
DevTools. Build DevTools only to load some other folder plugin. It is built with
its own `ConsoleScript.php`, run by the PHP inside the core image, and lands in
`plugins/`, which is gitignored.

```sh
docker run --rm \
  -v "$PWD/../../../pmmp-core/tests/plugins/DevTools:/src:ro" \
  -v "$PWD/plugins:/out" \
  local-pocketmine-mp \
  php -dphar.readonly=0 /src/src/ConsoleScript.php \
    --make src,plugin.yml,resources,stub.php --relative /src \
    --stub stub.php --out /out/DevTools.phar
```

The toolkit runs the same build as one command, from `riftal-infra/designer`,
with `local-pocketmine-mp` already built and `pmmp-core` a sibling. It writes
`stack/plugins/DevTools.phar` and runs its container under `--memory 1G --cpus 1`:

```sh
uv run designer stack build-devtools
```

## Build contracts.phar

Every game plugin declares `depend: [RiftalContracts]`, so a stack that loads
one without `contracts.phar` makes PocketMine log `Unknown dependency:
RiftalContracts` and shut the whole server down. DesignBridge
itself does not depend on it, so a bare designer stack boots without the phar
and the gap only shows once a game plugin is added. `contracts.phar` goes at
the top of `plugins/`, where every phar is loaded from, so it needs no mount of
its own and is picked up beside `DevTools.phar`.

It is built with riftal-game's own CI script, the recipe `images/README.md`
gives for the dev stack's phars: pinned `pharynx`, a `composer install
--no-dev`, and a check that the phar holds a `plugin.yml`. Build it once per
clone, and again when `contracts` changes. `--user` lets the container write
into the two `mktemp` directories, which only their owner can open.

```sh
GAME=../../../riftal-game
BUILD=$(mktemp -d) OUT=$(mktemp -d)
git -C "$GAME" archive origin/main contracts .github/scripts/packages.sh | tar -x -C "$BUILD"
curl -fsSLo "$BUILD/pharynx.phar" \
  https://github.com/SOF3/pharynx/releases/download/0.3.8/pharynx.phar
echo "de84964df51d595a9d521ee42df010cf6e817b1e5ceef17de6ef884c41b28133  $BUILD/pharynx.phar" | sha256sum -c -
curl -fsSLo "$BUILD/composer-setup.php" https://getcomposer.org/installer

docker run --rm -m 2g --cpus 2 --user "$(id -u):$(id -g)" -v "$BUILD:/build" -v "$OUT:/out" \
  -e COMPOSER_ALLOW_SUPERUSER=1 -e HOME=/tmp --entrypoint bash local-pocketmine-mp -c '
    mkdir -p /tmp/bin
    php /build/composer-setup.php --install-dir=/tmp/bin --filename=composer --quiet
    PATH=/tmp/bin:$PATH bash /build/.github/scripts/packages.sh phar /build /build/pharynx.phar /out
  '
cp "$OUT/contracts.phar" plugins/contracts.phar
```

`contracts.phar` is named after its folder, as `packages.sh` names every phar;
PocketMine loads a plugin by its `plugin.yml` name, `RiftalContracts`, which
declares `load: STARTUP`, so it enables before any plugin that depends on it.
The boot log is the proof, never the exit code: `Loading RiftalContracts` and
`Enabling RiftalContracts` must come before the first dependent plugin's lines,
and the log must reach `Done (` with no `/(ERROR|CRITICAL|EMERGENCY|ALERT)]`.

## Level build limits

`designer level build <zone>` runs its server container
(`riftal_smoke_levelbuild_<zone>`) and its phar build container
(`riftal_smoke_levelphar_<zone>`) under `--memory 2G --cpus 2` and each
one-shot tool container (`tar`, `tee`, `cp`) under `--memory 1G --cpus 1`.
Override per run with `--memory`, `--cpus`, `--tool-memory` and `--tool-cpus`;
`0` leaves that flag out of the engine command, so the container has no cap on
either runtime.

```sh
uv run designer level build lumber --memory 3G --cpus 3
```

## Build DesignBridge.phar

DesignBridge loads only as a phar that pharynx builds, at the version and
sha256 riftal-game's `.github/workflows/ci.yml` pins, so the stack, `designer
level build`, a rig and CI run the same thing. No path mounts the
`designbridge/` source folder. Pharynx shades `lib` into the phar once
DesignBridge requires it.

```sh
uv run designer stack build-designbridge
```

The command builds from the `riftal-game` tree that is a sibling of
`riftal-infra`, in a `--rm` container on `local-pocketmine-mp` named
`riftal_smoke_designbridge_build` under `--memory 2G --cpus 2`, with no
published port. The tree is mounted read-only and copied inside the container,
so composer's `vendor/` never lands in it. composer and pharynx are fetched
into `designer/.cache/phar-tools/` and sha256-checked on every use. The
container needs network, which `composer install --no-dev` uses. The phar is
written to `stack/plugins/DesignBridge.phar`, which is gitignored.

A change under `designbridge/` or `lib/` means a rebuild and then a restart of
the stack. A designer editing a level through the bridge needs neither.

`designer level build <zone>` builds its own phar on every run, from the
`designbridge/` and `lib/` it is given, into a temporary folder only that run
mounts at `/plugins` and removes. It never writes `stack/plugins/`, so a level
build never replaces the phar the stack loads. Its lock's DesignBridge commit
is `-dirty` when anything under `designbridge/` or `lib/` differs.

## Start

```sh
docker compose up -d
docker compose logs -f designer
```

Ready is the line starting `Done (`; the timing in the parentheses varies per
boot. DesignBridge is loaded when `Enabling DesignBridge` and `[DesignBridge]
enabled, bridge target` appear before it. PocketMine logs severity as
`[<thread>/<LEVEL>]`, so check for `/(ERROR|CRITICAL|EMERGENCY|ALERT)]` or an
exception in the log; either one is a failed boot even though the container is
still running.

`start.sh` prints a `WARNING` that files under `/plugins` are not owned by
`pocketmine` when `plugins/` is a bind mount from Windows. The phar still loads;
the warning is about writes, and nothing writes there at runtime.

## Console

The server reads commands on stdin, which `stdin_open: true` keeps open.

```sh
echo 'say hello' | docker attach "$(docker compose ps -q designer)"
```

## Stop cleanly

`stop` on stdin, then wait for the shutdown sequence in the log:
`[CONSOLE: Stopping the server]`, `Disabling DesignBridge`, `Unloading world
"design"`, `Stopping other threads`. Only then remove the container. An abrupt
stop can corrupt a world mid-write, so never `kill`, and never `down` before
`Stopping other threads`.

```sh
echo stop | docker attach "$(docker compose ps -q designer)"
docker compose logs designer | tail -n 5
docker compose down
```

`down` keeps the named volume.

## Bot scenarios

This stack is the one where a playtester scenario can drive a DesignBridge op
(`fill`, `get_light`) and check both its effect in the world and its audit
line. `images/plugins/RiftalDevBots.php` is mounted here as well, so bots are
admitted under the same three signals as on the dev stack: the
`riftal-dev-bots` flag, `xbox-auth=false`, and `RIFTAL_DEV_ENV=1`. The flag is
`DESIGNER_DEV_BOTS`, `off` by default, so a builder's session never admits
bots it did not ask for.

A scenario edits the world, so it never runs on `designer-world`. Point
`DESIGNER_VOLUME` at a `riftal_smoke_` volume, which the guard lets you remove
afterwards; a name with `world` in it is refused even with that prefix.

```sh
export DESIGNBRIDGE_TOKEN=choose-your-own-value
export DESIGNER_DEV_BOTS=on DESIGNER_VOLUME=riftal_smoke_designbridge
docker compose up -d
```

Before running anything, read the boot log for all of these, plus `Done (`
and no `/(ERROR|CRITICAL|EMERGENCY|ALERT)]`:

- `[RiftalDevBots] dev bots admitted`. `dev bots refused` means
  `DESIGNER_DEV_BOTS` did not reach the container.
- `[DesignBridge] enabled, bridge target 0.0.0.0:19140`. `no token
  configured` means `DESIGNBRIDGE_TOKEN` was empty.

How a scenario reaches the stack, from `riftal-pm/devtools`:

- **Bots** join through a second `relay.js` (see the root `CLAUDE.md` on why
  bots never join a published port directly). `19142` stays the dev stack's
  relay, so this one listens on `19143` and forwards to this stack's game
  port:

  ```sh
  RELAY_PORT=19143 RELAY_UPSTREAM_PORT=19134 node relay.js
  BOT_PORT=19143 node run-scenario.js <name> --container <container>
  ```

  `<container>` is `designer` under `wslc`, or `docker compose ps -q
  designer` under compose; add `--engine docker` for the WSL docker engine.
- **Ops** go to `127.0.0.1:19140` over TCP with `DESIGNBRIDGE_TOKEN`, the same
  protocol `designer/`'s toolkit bridge client speaks.
- **The audit line** is appended to
  `/data/plugin_data/DesignBridge/designbridge.log` inside the container:

  ```sh
  docker compose exec designer cat /data/plugin_data/DesignBridge/designbridge.log
  ```

Under the WSL docker engine (`wsl -d Ubuntu-26.04 -u runner --exec docker ...`),
the distro's `127.0.0.1` is its own loopback, not Windows'.

- **`19140` stays on the distro's loopback.** It has no bind override, because
  it edits the world for anyone holding the token. Run the op client inside
  the distro against `127.0.0.1:19140`: a shell from
  `wsl -d Ubuntu-26.04 -u runner`, or a container started with
  `--network host`.
- **The game port stays on the distro's loopback too, so Windows cannot
  reach it.** The distro is bridged onto the LAN, so every address in it
  that Windows can reach is a LAN address, and the server runs in offline
  mode. A bot scenario against the designer stack waits for `wslc` and is
  reported `SCENARIO BLOCKED: environment` (steward, riftal-infra#275).

Stop cleanly as above, then `docker volume rm riftal_smoke_designbridge`.

## Export a world folder

A throwaway container reads the volume and copies one world out.

```sh
mkdir -p export
docker run --rm -v designer-world:/data:ro -v "$PWD/export:/out" \
  ubuntu:24.04 cp -r /data/worlds/design /out/
```

## Local convenience: wslc

`wslc` has no `compose`, so the service block is translated to `run` flags by
hand. Nothing in `compose.yaml` depends on this; production runs standard
docker. Run from Git Bash with `MSYS_NO_PATHCONV=1` so the `C:/...:/...` mount
arguments survive.

```sh
export MSYS_NO_PATHCONV=1
INFRA=C:/Users/nasir/riftal-games/riftal-infra
STACK=$INFRA/designer/stack
CORE=C:/Users/nasir/riftal-games/pmmp-core
export DESIGNBRIDGE_TOKEN=choose-your-own-value

wslc build -f "$CORE/docker/Dockerfile" -t local-pocketmine-mp \
  --build-arg GIT_HASH="$(git -C "$CORE" rev-parse HEAD)" "$CORE"

(cd "$INFRA/designer" && DESIGNER_RUNTIME=wslc uv run designer stack build-designbridge)

wslc run -d -i --name designer \
  -p "127.0.0.1:${DESIGNER_GAME_PORT:-19134}:19132/udp" -p 127.0.0.1:19140:19140/tcp \
  -v "${DESIGNER_VOLUME:-designer-world}:/data" -v "$STACK/plugins:/plugins" \
  -v "$INFRA/images/plugins/RiftalDevBots.php:/plugins/RiftalDevBots.php:ro" \
  -e "DESIGNBRIDGE_TOKEN=$DESIGNBRIDGE_TOKEN" -e RIFTAL_DEV_ENV=1 \
  -e "POCKETMINE_ARGS=--level-name=design --level-type=normal --level-seed=20260907 --xbox-auth=false --gamemode=1 --max-players=4 --view-distance=16 --motd=riftal-designer --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 --riftal-dev-bots=${DESIGNER_DEV_BOTS:-off}" \
  local-pocketmine-mp

wslc logs designer
echo stop | wslc attach designer
wslc inspect designer
wslc remove designer
```

`wslc attach` forwards piped stdin to a container started with `-d -i`, so
that is the console path. `wslc list` hides exited containers, so read
`"Status": "exited"` and `"ExitCode": 0` from `inspect` before `remove`.
Published ports bind to `127.0.0.1` by default.
