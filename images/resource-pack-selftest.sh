#!/usr/bin/env bash
# Self-test for the resource packs an instance sends (riftal-infra#1534,
# riftal-infra#1538). Holds images/plugins/resource_packs to what the studio
# handed over and to what PocketMine reads: it holds exactly the listed packs,
# each matches its own .sha256 and carries the studio's header uuid, the
# items pack holds a 16x16 icon for every item_texture.json entry and every
# item texture the server registers, the icon glyph page and the override
# that hides the sidebar's score column,
# resource_packs.yml forces the stack and names exactly those packs, and
# stage-resource-pack.sh puts them in a data folder on every boot, again over
# files it left read-only, and refuses a pack or .sha256 that is missing or
# differs before writing anything.
# Needs bash, sha256sum and python3; no container engine.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$DIR/plugins/resource_packs"

# The studio's packs in resource_stack order, each with the header uuid the
# studio keeps across versions. The bytes of a pack are pinned by the .sha256
# beside it, so a new studio export changes those two files only.
PACKS=(
  "bbstudio_RP.mcpack 4a2c1634-abd2-599e-90ed-eb065aea1b96"
  "riftal_effects_RP.mcpack 660a2563-b2f2-5082-8f93-af0aa910b22a"
  "riftal_items_RP.mcpack 668ecf5c-6621-5543-b5cf-8631b7448751"
)
# The texture name riftal-game's items/resources/items.yml gives each item. A
# checkout of this repository cannot read riftal-game, so a new item adds its
# name here.
ITEM_TEXTURES=(
  riftal_rift_shard
  riftal_rift_pickaxe
  riftal_riot_ember
  riftal_unstable_core
  riftal_soul_vial
  riftal_soul_vial_filled
  riftal_rift_blade
  riftal_rune_prospector_1
  riftal_rune_prospector_2
  riftal_rune_momentum_1
  riftal_rune_momentum_2
  riftal_rune_rupture_1
  riftal_rune_rupture_2
  riftal_rune_executioner_1
  riftal_rune_executioner_2
  riftal_rune_last_stand_1
  riftal_rune_last_stand_2
  riftal_rune_fleet_1
  riftal_rune_fleet_2
)
NAMES=()
for entry in "${PACKS[@]}"; do NAMES+=("${entry%% *}"); done
want_names="$(printf '%s\n' "${NAMES[@]}")"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=$((14 + 5 * ${#PACKS[@]}))
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

py=""
for candidate in python3 python; do
  if "$candidate" -I -c 'import zipfile' >/dev/null 2>&1; then
    py="$candidate"
    break
  fi
done
if [ -z "$py" ]; then
  printf '::error::no python3 with zipfile to read the pack manifest\n'
  exit 1
fi

work="$(mktemp -d)"
trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT

committed="$(cd "$SRC" && printf '%s\n' *.mcpack | LC_ALL=C sort)"
if [ "$committed" = "$(LC_ALL=C sort <<<"$want_names")" ]; then
  pass "the committed packs are exactly: ${NAMES[*]}"
else
  fail "the committed packs are: $committed"
fi

for entry in "${PACKS[@]}"; do
  read -r name uuid <<<"$entry"
  got="$(sha256sum "$SRC/$name" 2>/dev/null | cut -d' ' -f1 || true)"
  if [ -n "$got" ] && [ "$(cat "$SRC/$name.sha256" 2>/dev/null || true)" = "$got  $name" ]; then
    pass "$name matches $name.sha256"
  else
    fail "$name has sha256 '$got' and $name.sha256 holds: $(cat "$SRC/$name.sha256" 2>&1 || true)"
  fi
  manifest="$("$py" -I - "$SRC/$name" <<'PY'
import json, sys, zipfile
m = json.loads(zipfile.ZipFile(sys.argv[1]).read("manifest.json"))
print(m["header"]["uuid"], ",".join(x["type"] for x in m["modules"]))
PY
)" || manifest="unreadable"
  if [ "$manifest" = "$uuid resources" ]; then
    pass "the manifest of $name is the studio's resource pack $uuid"
  else
    fail "the manifest of $name reads: $manifest"
  fi
done

# Every atlas entry of the items pack names a texture the pack holds, the
# terrain atlas overrides the two carrier ores of spec 035 under their vanilla
# keys, and every png under textures/ is 16x16, which is what the client's
# atlases expect.
icons="$("$py" -I - "$SRC/riftal_items_RP.mcpack" <<'PY' 2>&1 || true
import json, struct, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
bad = []
data = json.loads(z.read("textures/item_texture.json"))["texture_data"]
terrain = json.loads(z.read("textures/terrain_texture.json"))["texture_data"]
for key, entry in list(data.items()) + list(terrain.items()):
    ref = entry["textures"]
    if ref + ".png" not in names:
        bad.append(key + " has no file " + ref + ".png")
for key in ("nether_gold_ore", "deepslate_gold_ore"):
    if key not in terrain:
        bad.append("terrain_texture.json does not override " + key)
pngs = sorted(n for n in names if n.startswith("textures/") and n.endswith(".png"))
for n in pngs:
    head = z.read(n)[:24]
    if head[1:4] != b"PNG":
        bad.append(n + " is not a png")
    elif struct.unpack(">II", head[16:24]) != (16, 16):
        bad.append(n + " is %dx%d" % struct.unpack(">II", head[16:24]))
print("; ".join(bad) if bad else "ok %d items, %d blocks, %d pngs" % (len(data), len(terrain), len(pngs)))
PY
)"
case "$icons" in
  "ok "*) pass "every item_texture.json entry of riftal_items_RP.mcpack has its file, both ores are overridden and every png is 16x16 (${icons#ok })" ;;
  *) fail "riftal_items_RP.mcpack icons: $icons" ;;
esac

# A client draws an empty slot for an item whose texture name the atlas lacks.
registered="$("$py" -I - "$SRC/riftal_items_RP.mcpack" "${ITEM_TEXTURES[@]}" <<'PY' 2>&1 || true
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
data = json.loads(z.read("textures/item_texture.json"))["texture_data"]
bad = []
for key in sys.argv[2:]:
    if key not in data:
        bad.append("item_texture.json has no entry " + key)
    if "textures/items/" + key + ".png" not in names:
        bad.append("no file textures/items/" + key + ".png")
print("; ".join(bad) if bad else "ok %d textures" % len(sys.argv[2:]))
PY
)"
case "$registered" in
  "ok "*) pass "riftal_items_RP.mcpack has an entry and an icon for every registered item texture (${registered#ok })" ;;
  *) fail "riftal_items_RP.mcpack registered items: $registered" ;;
esac

# Glyph page E3 is a 16x16 grid of 16px cells, one per code point from U+E300.
# The server's text uses the cells listed here, so each holds a one-colour icon
# and every other cell stays clear.
glyphs="$("$py" -I - "$SRC/riftal_items_RP.mcpack" <<'PY' 2>&1 || true
import struct, sys, zipfile, zlib
png = zipfile.ZipFile(sys.argv[1]).read("font/glyph_E3.png")
if png[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack(">IIBBBBB", png[16:29]) != (256, 256, 8, 6, 0, 0, 0):
    sys.exit("not a 256x256 8-bit RGBA png")
at, idat = 8, b""
while at < len(png):
    size = struct.unpack(">I", png[at:at + 4])[0]
    if png[at + 4:at + 8] == b"IDAT":
        idat += png[at + 8:at + 8 + size]
    at += size + 12
raw, rows, above = zlib.decompress(idat), [], bytes(1024)
for y in range(256):
    kind, row = raw[y * 1025], bytearray(raw[y * 1025 + 1:(y + 1) * 1025])
    for i in range(1024):
        a, b, c = row[i - 4] if i >= 4 else 0, above[i], above[i - 4] if i >= 4 else 0
        paeth = min((abs(b - c), 0, a), (abs(a - c), 1, b), (abs(a + b - 2 * c), 2, c))[2]
        row[i] = (row[i] + (0, a, b, (a + b) // 2, paeth)[kind]) & 255
    rows.append(row)
    above = row
used = set(range(0xE300, 0xE308)) | set(range(0xE310, 0xE318))
bad = []
for cell in range(256):
    top, left = cell // 16 * 16, cell % 16 * 16
    pixels = [bytes(rows[y][x * 4:x * 4 + 4]) for y in range(top, top + 16) for x in range(left, left + 16)]
    drawn = {p for p in pixels if p[3]}
    point = 0xE300 + cell
    if point not in used and drawn:
        bad.append("U+%X is drawn and no icon is listed for it" % point)
    elif point in used and (len(drawn) != 1 or next(iter(drawn))[3] != 255):
        bad.append("U+%X holds %d colours, not one opaque colour" % (point, len(drawn)))
print("; ".join(bad) if bad else "ok %d icons" % len(used))
PY
)"
case "$glyphs" in
  "ok "*) pass "font/glyph_E3.png of riftal_items_RP.mcpack holds its listed icons and nothing else (${glyphs#ok })" ;;
  *) fail "riftal_items_RP.mcpack glyphs: $glyphs" ;;
esac

# The override hides the sidebar's score label and touches no other control.
sidebar="$("$py" -I - "$SRC/riftal_items_RP.mcpack" <<'PY' 2>&1 || true
import json, sys, zipfile
got = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/scoreboards.json"))
want = {"namespace": "scoreboard", "scoreboard_sidebar_score": {"visible": False}}
print("ok" if got == want else json.dumps(got))
PY
)"
if [ "$sidebar" = "ok" ]; then
  pass "ui/scoreboards.json of riftal_items_RP.mcpack hides the sidebar score label and nothing else"
else
  fail "riftal_items_RP.mcpack ui/scoreboards.json: $sidebar"
fi

yml="$SRC/resource_packs.yml"
if [ "$(grep -c '^force_resources: true$' "$yml")" -eq 1 ] && ! grep -q '^force_resources: false' "$yml"; then
  pass "resource_packs.yml sets force_resources: true"
else
  fail "resource_packs.yml does not set force_resources: true exactly once"
fi

stack="$(awk '/^resource_stack:/{in_stack=1; next} in_stack && /^[^ #]/{in_stack=0} in_stack && /^  - /{sub(/^  - /,""); print}' "$yml")"
if [ "$stack" = "$want_names" ]; then
  pass "resource_stack names exactly: ${NAMES[*]}"
else
  fail "resource_stack names: $stack"
fi

# $1 destination. Stages from a read-only copy of the source directory, the
# way the release image holds it.
stage_from_readonly_copy() {
  local copy="$work/ro-src"
  if [ ! -d "$copy" ]; then
    cp -R "$SRC" "$copy"
    chmod 0444 "$copy"/*
  fi
  bash "$copy/stage-resource-pack.sh" "$1"
}

# $1 directory. True when it holds every listed pack and resource_packs.yml
# byte for byte.
holds_stack() {
  local file
  for file in "${NAMES[@]}" resource_packs.yml; do
    cmp -s "$SRC/$file" "$1/$file" || return 1
  done
}

dest="$work/data/resource_packs"
if stage_from_readonly_copy "$dest" 2>"$work/stage.err" && holds_stack "$dest"; then
  pass "staging puts every pack and resource_packs.yml in the data folder byte for byte"
else
  fail "staging did not leave the packs and resource_packs.yml: $(cat "$work/stage.err")"
fi

if grep -q '^force_resources: true$' "$dest/resource_packs.yml"; then
  pass "the staged resource_packs.yml forces the stack"
else
  fail "the staged resource_packs.yml does not force the stack"
fi

printf 'stale\n' > "$dest/resource_packs.yml"
for name in "${NAMES[@]}"; do chmod 0444 "$dest/$name" || true; done
if stage_from_readonly_copy "$dest" 2>"$work/stage.err" && holds_stack "$dest"; then
  pass "a second boot restores a changed resource_packs.yml and replaces read-only packs"
else
  fail "a second boot did not restore the staged files: $(cat "$work/stage.err")"
fi

# Puts a fresh copy of the source directory in $broken.
broken_copy() {
  broken="$(mktemp -d "$work/broken.XXXXXX")"
  cp -R "$SRC/." "$broken/"
}

# $1 what is wrong with $broken, $2 the text its refusal must carry.
refused() {
  local out
  if out="$(bash "$broken/stage-resource-pack.sh" "$broken/data" 2>&1)"; then
    fail "$1 was staged"
  elif ! grep -qF -- "$2" <<<"$out"; then
    fail "$1 was refused without saying '$2': $out"
  elif [ -e "$broken/data" ]; then
    fail "$1 was refused after the data folder was created"
  else
    pass "$1 is refused naming '$2', with the data folder untouched"
  fi
}

for name in "${NAMES[@]}"; do
  broken_copy
  printf 'x' >> "$broken/$name"
  refused "a $name that differs from its sha256" "differs from $name.sha256"
  broken_copy
  rm -f "$broken/$name"
  refused "a missing $name" "$name is missing or empty"
  broken_copy
  rm -f "$broken/$name.sha256"
  refused "a missing $name.sha256" "$name.sha256 is missing or empty"
done

# A tampered pack whose .sha256 holds another pack's line, which sha256sum
# alone would accept.
broken_copy
cp "$broken/${NAMES[0]}.sha256" "$broken/${NAMES[1]}.sha256" || true
printf 'x' >> "$broken/${NAMES[1]}"
refused "a .sha256 that names another pack" "differs from ${NAMES[1]}.sha256"

broken_copy
rm -f "$broken/resource_packs.yml"
refused "a missing resource_packs.yml" "resource_packs.yml is missing or empty"

broken_copy
printf 'force_resources: true\nresource_stack: []\n' > "$broken/resource_packs.yml"
refused "a resource_packs.yml that names no pack" "resource_packs.yml names no pack"

# The packs must be listed in no place that would load them as a plugin.
if [ ! -e "$DIR/plugins/resource_packs/plugin.yml" ]; then
  pass "the resource_packs folder is not a plugin source folder"
else
  fail "plugins/resource_packs/plugin.yml exists, so start-instance.sh would load the folder as a plugin"
fi

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed: every pack matches its sha256, is forced, and is staged on every boot.\n' "$PASSES"
