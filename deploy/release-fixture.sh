#!/usr/bin/env bash
# Sourced by release-image-selftest.sh and release-start-selftest.sh, never
# run. Builds the fixtures a release image is baked from: level build volumes
# holding a manifest, and the zone locks naming them. Needs CORE_IMAGE set by
# core_image, since every volume is written through the pinned core image.

# $1 a volume, $2 the content_sha256 to record. Writes level-manifest.json at
# the root of the volume, its tree_sha256 over every other file in it, in the
# format designer level build writes.
fixture_manifest() {
  docker run --rm -m 1g --cpus 1 --network none --user root -v "$1:/level" -e "CONTENT=$2" \
    --entrypoint bash "$CORE_IMAGE" -c '
      set -euo pipefail
      cd /level
      rm -f level-manifest.json
      tree="$(find . -type f -printf "%P\0" | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d" " -f1)"
      printf "{\n  \"content_sha256\": \"%s\",\n  \"tree_sha256\": \"%s\"\n}\n" "$CONTENT" "$tree" >level-manifest.json
      chmod -R a+rX .'
}

# $1 a volume, $2 the zone. Fills it with a small folder tree of its own.
fixture_tree() {
  docker run --rm -m 1g --cpus 1 --network none --user root -v "$1:/level" -e "ZONE=$2" \
    --entrypoint bash "$CORE_IMAGE" -c '
      set -euo pipefail
      mkdir -p /level/db/nested
      printf "level %s\n" "$ZONE" >/level/level.dat
      printf "table %s\n" "$ZONE" >/level/db/000001.ldb
      printf "deep %s\n" "$ZONE" >/level/db/nested/file'
}

# $1 the locks directory, $2 zone, $3 content_sha256, $4 core_image.
fixture_lock() {
  printf '{"zone": "%s", "content_sha256": "%s", "core_image": "%s"}\n' "$2" "$3" "$4" >"$1/$2.lock.json"
}

# $1 a file to write. A PHP script, run as `php stub.php <out dir> <version>`,
# that writes one stub phar for each plugin of the release roster. RiftalCustody
# loads at STARTUP so images/loads-check.sh finds it enabled before any level is
# prepared, as the real plugin is.
fixture_stub_php() {
  cat >"$1" <<'PHP'
<?php
[, $out, $version] = $argv;
$files = [
  'RiftalCustody.phar' => ['RiftalCustody', null],
  'RiftalAccounts.phar' => ['RiftalAccounts', 'RiftalContracts'],
  'contracts.phar' => ['RiftalContracts', null],
  'RiftalEffects.phar' => ['RiftalEffects', 'RiftalContracts, RiftalAccounts'],
  'RiftalMines.phar' => ['RiftalMines', 'RiftalContracts'],
  'RiftalRanks.phar' => ['RiftalRanks', 'RiftalContracts'],
  'RiftalCells.phar' => ['RiftalCells', 'RiftalContracts'],
  'RiftalEconomy.phar' => ['RiftalEconomy', 'RiftalContracts'],
  'RiftalGangs.phar' => ['RiftalGangs', 'RiftalContracts'],
  'RiftalRiots.phar' => ['RiftalRiots', 'RiftalContracts'],
  'RiftalPlots.phar' => ['RiftalPlots', 'RiftalContracts'],
  'RiftalAnvil.phar' => ['RiftalAnvil', 'RiftalContracts'],
  'RiftalLogo.phar' => ['RiftalLogo', 'RiftalContracts'],
  'RiftalItems.phar' => ['RiftalItems', 'RiftalContracts'],
  'RiftalRares.phar' => ['RiftalRares', 'RiftalContracts, RiftalAccounts, RiftalItems'],
  'RiftalWelcome.phar' => ['RiftalWelcome', 'RiftalContracts, RiftalAccounts'],
  'RiftalEnchants.phar' => ['RiftalEnchants', 'RiftalContracts, RiftalItems'],
  'RiftalFeedback.phar' => ['RiftalFeedback', 'RiftalContracts, RiftalAccounts'],
];
foreach ($files as $file => [$name, $depend]) {
  $phar = new Phar("$out/$file");
  $yml = "name: $name\nversion: $version\nmain: Stub\\$name\\Main\napi: 5.0.0\n";
  if ($name === 'RiftalCustody') {
    $yml .= "load: STARTUP\n";
  }
  $phar->addFromString('plugin.yml', $depend === null ? $yml : $yml . "depend: [$depend]\n");
  $phar->addFromString('src/Stub/' . $name . '/Main.php',
    "<?php\nnamespace Stub\\$name;\nclass Main extends \\pocketmine\\plugin\\PluginBase {}\n");
}
PHP
}

# $1 a new directory, $2 a phar's file name, $3 the name its plugin.yml declares.
# Makes the directory with that one phar in it.
fixture_named_phar() {
  mkdir -m 0777 "$1"
  docker run --rm -m 1g --cpus 1 --network none -v "$1:/out" --entrypoint php "$CORE_IMAGE" -d phar.readonly=0 \
    -r '$phar = new Phar("/out/" . $argv[1]); $phar->addFromString("plugin.yml", "name: $argv[2]\nversion: 1.0.0\nmain: Stub\\Main\napi: 5.0.0\n");' "$2" "$3"
}

# $1 an empty volume, $2 a zone, $3 a scratch directory. Boots the core image
# once with --level-name=$2 on a flat level, stops it and leaves the level in
# the volume's worlds/$2. The container has no network.
fixture_generate_level() {
  local vol="$1" zone="$2" scratch="$3" log="$3/gen-$2.log" fifo="$3/gen-$2.stdin" pid i
  mkfifo "$fifo"
  docker run -i --rm --name "riftal_smoke_gen_$$_$zone" -m 2g --cpus 2 --network none -v "$vol:/data" \
    -e "POCKETMINE_ARGS=--level-name=$zone --level-type=flat --xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0" \
    "$CORE_IMAGE" <"$fifo" >"$log" 2>&1 &
  pid=$!
  exec 4>"$fifo"
  for i in $(seq 1 120); do
    grep -q 'Done (' "$log" && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  { echo stop >&4; } 2>/dev/null || true
  exec 4>&-
  for i in $(seq 1 90); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  wait "$pid" || true
  if ! grep -q 'Stopping other threads' "$log"; then
    printf '::error::generating level %s did not reach its shutdown line: %s\n' "$zone" "$(tail -5 "$log")"
    return 1
  fi
}
