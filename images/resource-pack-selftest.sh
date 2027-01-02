#!/usr/bin/env bash
# Self-test for the resource packs an instance sends (riftal-infra#1534,
# riftal-infra#1538, riftal-infra#1730). Holds images/plugins/resource_packs to
# what the studio handed over and to what PocketMine reads: it holds exactly the
# listed packs, each matches its own .sha256 and carries the studio's header
# uuid, and no pack changes its contents without a higher version than the git
# base's. The items pack holds a 16x16 icon for every item_texture.json entry
# and every item texture the server registers, no two the same, the logo at
# 256x64, the cloud map at 256x256 with every pixel the client's clear-sky value,
# the icon glyph page with every glyph inside its band, and the three UI overrides
# (the sidebar, the boss-bar name plate, and the form text box with the form
# screens) with every texture they name. The form screens hide the client's
# list form for exactly the titles a screen claims. No
# listed pack describes a block the server does not register. Generated packs
# prove that the icon check, the version check, the cloud check, the block
# check and the cube check can fail. The studio pack draws the pit's logo as
# bbstudio:riftal_cube, and every file its client entity names is in the pack.
# resource_packs.yml forces the stack and names exactly those packs, and
# stage-resource-pack.sh puts them in a data folder on every boot, again over
# files it left read-only, and refuses a pack or .sha256 that is missing or
# differs before writing anything. The Prison Menu key on the chat screen is behind one
# build switch, off in the shipped pack: the self-test holds the shipped pack to
# the switch's position and builds the switched-on pack to hold it to its layout.
# Needs bash, git, sha256sum and python3; no container engine. The version check
# reads the base from git history, so a checkout needs origin/main, and a push to
# main is compared with its first parent.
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
# The override files the items pack holds under ui/, each with its namespace and
# the top-level controls it may define. Putting the sidebar back to the one-key
# file of 1.5.0 (deploy/README.md, "Resource packs") changes these lines: the
# scoreboards.json line keeps scoreboard_sidebar_score only and the hud_screen.json
# line goes.
FIELDS_JSON="$DIR/screens-pack/fields.json"
UI_OVERRIDES=(
  "ui/scoreboards.json scoreboard scoreboard_sidebar_score,scoreboard_sidebar"
  "ui/hud_screen.json hud boss_name_panel"
  "ui/server_form.json server_form custom_input,main_screen_content,riftal_*"
)
# The Prison Menu key on the chat screen (images/screens-pack/chatmenu.py) is behind
# the --chat-key switch of build.py. CHAT_KEY is the position the shipped pack is
# built in, off or on; the checks below follow it.
CHAT_KEY=off
CHAT_OVERRIDE="ui/chat_screen.json chat chat_screen_content,riftal_*
ui/host_options_screen.json host_options host_weather_buttons"
# The pack may grow by at most 2 KiB when the switch is on.
CHAT_GROWTH=2048
# The version the switched-on test pack is built at, above any release.
CHAT_TEST_VERSION=9.0.0
SHIPPED_UI_EXTRA=""
SHIPPED_FLAG=""
if [ "$CHAT_KEY" = on ]; then
  SHIPPED_UI_EXTRA="$CHAT_OVERRIDE"
  SHIPPED_FLAG="--chat-key"
fi
NAMES=()
for entry in "${PACKS[@]}"; do NAMES+=("${entry%% *}"); done
want_names="$(printf '%s\n' "${NAMES[@]}")"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=$((208 + 6 * ${#PACKS[@]}))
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
# atlases expect, except the sidebar logo, which is exactly 256x64, the cloud
# map, which is exactly 256x256, and the form screens' art: the 256x144 picture,
# the 1x32 shade and the 12x12 button plates, which their layout stretches.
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
logo = "textures/ui/riftal_logo.png"
clouds = "textures/environment/clouds.png"
for required in (logo, clouds):
    if required not in names:
        bad.append("the pack has no " + required)
pngs = sorted(n for n in names if n.startswith("textures/") and n.endswith(".png"))
for n in pngs:
    head = z.read(n)[:24]
    want = {
        logo: (256, 64),
        clouds: (256, 256),
        "textures/ui/riftal_bg_pit.png": (256, 144),
        "textures/ui/riftal_shade_up.png": (1, 32),
        "textures/ui/riftal_window_fade.png": (1, 32),
        "textures/ui/riftal_window.png": (70, 94),
        "textures/ui/riftal_frame.png": (24, 24),
        "textures/ui/riftal_close.png": (20, 20),
        "textures/ui/riftal_close_focus.png": (20, 20),
    }.get(n, (12, 12) if n.startswith("textures/ui/riftal_") else (16, 16))
    if head[1:4] != b"PNG":
        bad.append(n + " is not a png")
    elif struct.unpack(">II", head[16:24]) != want:
        bad.append("%s is %dx%d, not %dx%d" % ((n,) + struct.unpack(">II", head[16:24]) + want))
print("; ".join(bad) if bad else "ok %d items, %d blocks, %d pngs" % (len(data), len(terrain), len(pngs)))
PY
)"
case "$icons" in
  "ok "*) pass "every item_texture.json entry of riftal_items_RP.mcpack has its file, both ores are overridden, every png is 16x16 except the 256x64 logo, the 256x256 cloud map and the art of the form screens (${icons#ok })" ;;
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
# The server's text uses the cells listed here, so each holds a multi-colour
# icon of opaque pixels and every other cell stays clear.
# $1 pack. Prints ok, or what is wrong.
glyph_check() {
"$py" -I - "$1" "$DIR/check-icons.py" <<'PY' 2>&1 || true
import importlib.util, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)
try:
    width, height, rgba = ci.read_png(zipfile.ZipFile(sys.argv[1]).read("font/glyph_E3.png"))
except ValueError as err:
    sys.exit("not an 8-bit RGBA png: %s" % err)
if (width, height) != (256, 256):
    sys.exit("not 256x256")
used = set(range(0xE300, 0xE30F)) | {0xE313, 0xE314} | set(range(0xE320, 0xE328))
bad = []
for cell in range(256):
    top, left = cell // 16 * 16, cell % 16 * 16
    pixels = [bytes(rgba[((y * 256) + x) * 4:((y * 256) + x) * 4 + 4]) for y in range(top, top + 16) for x in range(left, left + 16)]
    drawn = {p for p in pixels if p[3]}
    point = 0xE300 + cell
    if point not in used and drawn:
        bad.append("U+%X is drawn and no icon is listed for it" % point)
    elif point in used and (len(drawn) < 2 or any(p[3] != 255 for p in drawn)):
        bad.append("U+%X holds %d colours, not several opaque colours" % (point, len(drawn)))
print("; ".join(bad) if bad else "ok %d icons" % len(used))
PY
}

glyphs="$(glyph_check "$SRC/riftal_items_RP.mcpack")"
case "$glyphs" in
  "ok "*) pass "font/glyph_E3.png of riftal_items_RP.mcpack holds its listed icons and nothing else (${glyphs#ok })" ;;
  *) fail "riftal_items_RP.mcpack glyphs: $glyphs" ;;
esac

# The pack's ui folder holds exactly the override files listed in UI_OVERRIDES,
# each valid JSON in the namespace it overrides, defining only the controls
# listed. The sidebar still hides the score column, has no title strip behind a
# logo that replaces the title and sizes its rule from its siblings, and every
# riftal texture either file names is in the pack. The form screens are claimed
# by the title they draw for. The client's list form is wrapped in one plain
# panel per claimed title, each with one simple test, so it stays visible for
# every other title, and the tests it holds are exactly the screens' own.
# $1 pack, $2 an override line to add to the listed files. Prints ok, or what is wrong.
ui_check() {
local extra=() line
  while IFS= read -r line; do [ -n "$line" ] && extra+=("$line"); done <<<"${2:-}"
  "$py" -I - "$1" "$FIELDS_JSON" "${UI_OVERRIDES[@]}" ${extra[@]+"${extra[@]}"} <<'PY' 2>&1 || true
import json, re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
fields = json.load(open(sys.argv[2]))
rows = fields["fields"] + fields["rune_fields"] + fields["gang_fields"]
edges = {f[end] for f in rows for end in ("start", "end")}
# A field that can hold its own letter is cut after the letter, by position.
edges |= {f["start"] + 1 for f in rows if f["name"] in fields["cut_after_letter"]}
names = set(z.namelist())
bad = []
want = {line.split()[0] for line in sys.argv[3:]}
held = {n for n in names if n.startswith("ui/")}
if held != want:
    bad.append("ui/ holds %s, not %s" % (sorted(held), sorted(want)))

def find(node, key):
    if isinstance(node, dict):
        return ([node[key]] if key in node else []) + [hit for v in node.values() for hit in find(v, key)]
    if isinstance(node, list):
        return [hit for v in node for hit in find(v, key)]
    return []

for line in sys.argv[3:]:
    name, namespace, keys = line.split()
    if name not in names:
        bad.append(name + " is missing")
        continue
    try:
        doc = json.loads(z.read(name))
    except ValueError as err:
        bad.append("%s is not JSON: %s" % (name, err))
        continue
    if doc.get("namespace") != namespace:
        bad.append("%s namespace is %r, not %r" % (name, doc.get("namespace"), namespace))
    controls = {k.split("@")[0] for k in doc} - {"namespace"}
    named = {k for k in keys.split(",") if not k.endswith("*")}
    prefixes = tuple(k[:-1] for k in keys.split(",") if k.endswith("*"))
    if not named <= controls or not all(c in named or c.startswith(prefixes) for c in controls):
        bad.append("%s defines %s, not %s" % (name, sorted(controls), sorted(keys.split(","))))
    if name == "ui/scoreboards.json":
        if doc.get("scoreboard_sidebar_score") != {"visible": False}:
            bad.append("the sidebar score column is not hidden")
        if "scoreboard_sidebar" in doc:
            if find(doc, "displayed_objective_background"):
                bad.append("displayed_objective_background still draws a strip behind the logo")
            rules = find(doc, "rule")
            if len(rules) != 1 or rules[0].get("size", [None])[0] != "100%sm":
                bad.append("the rule is not exactly one control sized 100%sm wide")
    if name == "ui/host_options_screen.json":
        # The client's weather list is emptied, so it neither draws nor takes focus.
        if "button.sub_command" in json.dumps(doc):
            bad.append("the host options screen uses button.sub_command")
        if set(doc) != {"namespace", "host_weather_buttons"}:
            bad.append("ui/host_options_screen.json defines %s, not the weather list alone" % sorted(set(doc) - {"namespace"}))
        if doc.get("host_weather_buttons") != {"visible": False, "bindings": [], "controls": []}:
            bad.append("host_weather_buttons is not emptied: it is not hidden, or it keeps a binding or a control")
    if name == "ui/chat_screen.json":
        NAV, SEND = "button.menu_navigation", "button.send"
        if "button.sub_command" in json.dumps(doc):
            bad.append("the chat screen uses button.sub_command")
        # No control stays that the key does not use.
        if set(doc) != {"namespace", "riftal_menu_key", "chat_screen_content"}:
            bad.append("ui/chat_screen.json defines %s, not the key alone" % sorted(set(doc) - {"namespace"}))
        # The client's own chat controls stay the client's: the pack only adds
        # its key to the end of chat_screen_content.
        content = doc.get("chat_screen_content", {})
        mods = content.get("modifications", [])
        added = [{"riftal_menu_key@chat.riftal_menu_key": {}}]
        if set(content) != {"modifications"} or len(mods) != 1 or (
                mods[0].get("array_name"), mods[0].get("operation"), mods[0].get("value")) != ("controls", "insert_back", added):
            bad.append("chat_screen_content is not changed by one insert_back of riftal_menu_key alone")
        key = doc.get("riftal_menu_key", {})
        tops = {}
        for entry in key.get("controls", []):
            for k, v in entry.items():
                tops[k] = v
        # 77 x 30 at the top right under the 22 high header covers only the ends of the top three chat lines.
        place = (key.get("size"), key.get("anchor_from"), key.get("anchor_to"), key.get("offset"))
        if place != ([77, 30], "top_right", "top_right", [-4, 24]):
            bad.append("riftal_menu_key is placed %s, not 77 x 30 at the top right with offset [-4, 24]" % (place,))
        parts = tops
        if set(parts) != {"menu", "again"}:
            bad.append("riftal_menu_key holds %s, not menu and again" % sorted(parts))
        # The first tap navigates, the second sends; each also answers the confirm key of a keyboard or pad.
        # The plate of the first key against the highest thing the lower key draws, its word.
        def reach(button, pick):
            found = []
            for entry in button.get("controls", []):
                for state in entry.values():
                    found.append(state.get("layer", 0))
                    found += [w.get("layer", 0) for e in state.get("controls", []) for w in e.values()]
            return button.get("layer", 0) + pick(found or [0])
        plate, word_top = reach(parts.get("menu", {}), min), reach(parts.get("again", {}), max)
        if plate <= word_top:
            bad.append("the plate of the menu key lies at %d, not above the word of the again key at %d" % (plate, word_top))
        # The Tap again key lies under the first key at all times, so the pointer has hovered it before the
        # first tap; its focus is on while the list is open. The first key is lifted above everything the
        # lower key draws, and its plate is opaque, so the lower word never shows through it.
        # (name, action, layer, button property the list flag drives, its expression, idle texture, word,
        # focus identifier, default focus precedence)
        for n, action, layer, target, expr, idle, word_text, focus, precedence in (
                ("menu", NAV, 10, "#visible", "(not #shown)", "textures/ui/riftal_chat_key", "Prison Menu", "riftal_menu_focus", None),
                ("again", SEND, 1, "#focus_enabled", "#shown", "textures/ui/riftal_btn_dark_focus", "Tap again", "riftal_again_focus", 10)):
            button = parts.get(n, {})
            seen = [(m.get("from_button_id"), m.get("to_button_id"), m.get("mapping_type"), m.get("consume_event"))
                    for m in button.get("button_mappings", [])]
            if seen != [("button.menu_select", action, "pressed", True), ("button.menu_ok", action, "focused", True)]:
                bad.append("the %s key maps %s, not a pressed tap and a focused confirm to %s alone" % (n, seen, action))
            bag = button.get("property_bag")
            if bag != ({"#button_navigation": 7} if action == NAV else None):
                bad.append("the %s key carries the property %s, not #button_navigation 7 on the navigating key alone" % (n, bag))
            bound = button.get("bindings", [])
            if [b.get("binding_name") for b in bound if "binding_name" in b] != ["#host_weather_visible"] or [
                    (b.get("source_property_name"), b.get("target_property_name")) for b in bound if "source_property_name" in b] != [(expr, target)]:
                bad.append("the %s key does not follow the weather list: %s is not %s" % (n, target, expr))
            if button.get("layer") != layer or button.get("consume_hover_events") != (False if n == "menu" else None):
                bad.append("the %s key is not on layer %d, or the first key does not let the pointer hover the one under it" % (n, layer))
            if (button.get("focus_enabled"), button.get("focus_identifier"), button.get("default_focus_precedence")) != (True, focus, precedence):
                bad.append("the %s key does not take focus as %s with precedence %s" % (n, focus, precedence))
            if (button.get("default_control"), button.get("hover_control"), button.get("pressed_control")) != ("default", "hover", "pressed"):
                bad.append("the %s key does not name the states default, hover and pressed" % n)
            states = {}
            for entry in button.get("controls", []):
                for k, v in entry.items():
                    states[k] = v
            # Focus is the form buttons' dark focus plate; pressed lowers the word by one.
            for state, texture, drop in (("default", idle, 0),
                                         ("hover", "textures/ui/riftal_btn_dark_focus", 0),
                                         ("pressed", "textures/ui/riftal_chat_key_down", 1)):
                face = states.get(state, {})
                if face.get("texture") != texture:
                    bad.append("the %s %s key draws %s, not %s" % (state, n, face.get("texture"), texture))
                if "bindings" in face:
                    bad.append("the %s %s key face is bound, which a button's own states override" % (state, n))
                inside = {}
                for entry in face.get("controls", []):
                    for k, v in entry.items():
                        inside[k] = v
                if set(inside) != {"word"}:
                    bad.append("the %s %s key holds %s, not the word alone" % (state, n, sorted(inside)))
                word = inside.get("word", {})
                said = (word.get("text"), word.get("color"), word.get("font_scale_factor"), word.get("anchor_from"),
                        word.get("anchor_to"), word.get("offset"))
                if said != (word_text, [1, 1, 1], 1, "top_middle", "top_middle", [0, 10 + drop]):
                    bad.append("the word of the %s %s key is %s, not %s in white at scale 1, centred, at [0, %d]" % (state, n, said, word_text, 10 + drop))
    if name == "ui/server_form.json":
        # The server refuses a form answer over 10240 bytes and disconnects the
        # sender, so the box stops at 9000 characters.
        if doc.get("custom_input") != {"$max_text_edit_length": 9000}:
            bad.append("the form text box is not limited to exactly 9000 characters")
        factory = doc["main_screen_content"]["controls"][0]["server_form_factory"]["control_ids"]
        if factory != {"long_form": "@server_form.riftal_router", "custom_form": "@server_form.custom_form"}:
            bad.append("the form factory does not route the list form through riftal_router alone")

        def guards(node, key, seen):
            if isinstance(node, dict):
                mine = seen + [x["source_property_name"] for x in node.get("bindings", []) if isinstance(x, dict) and x.get("target_property_name") == "#visible"]
                if key in node:
                    return mine
                for v in node.values():
                    hit = guards(v, key, mine)
                    if hit is not None:
                        return hit
            elif isinstance(node, list):
                for v in node:
                    hit = guards(v, key, seen)
                    if hit is not None:
                        return hit
            return None

        guarded = guards(doc["riftal_router"], "vanilla_form@server_form.long_form", [])
        if guarded is None:
            bad.append("riftal_router does not hold the client list form")
            guarded = []
        claimed = []
        for control in doc["riftal_router"]["controls"]:
            for key in control:
                if not key.startswith("screen_"):
                    continue
                screen = doc[key.split("@server_form.")[1]]
                tests = [x["source_property_name"] for x in screen.get("bindings", []) if x.get("target_property_name") == "#visible"]
                if len(tests) != 1:
                    bad.append("%s has %d visibility tests, not 1" % (key, len(tests)))
                    continue
                exact = re.fullmatch(r"\(#title_text = '([^']+)'\)", tests[0])
                marked = re.fullmatch(r"\(not (\(+#title_text(?: - '[^']+'\))+ = #title_text\))\)", tests[0])
                if exact:
                    claimed.append("(not (#title_text = '%s'))" % exact.group(1))
                elif marked:
                    claimed.append(marked.group(1))
                else:
                    bad.append("%s claims its title with a test of no known shape: %s" % (key, tests[0]))
        if sorted(guarded) != sorted(claimed):
            bad.append("the list form is guarded by %s but the screens claim %s" % (sorted(guarded), sorted(claimed)))

        # The client evaluated a not around an or, and around a nested not, as
        # if the outer not were missing, which hid the list form for ordinary
        # titles. A not group holds one plain test.
        def unsafe(node):
            if isinstance(node, dict):
                if node.get("target_property_name") == "#visible":
                    expr = node.get("source_property_name", "")
                    at = expr.find("not (")
                    while at >= 0:
                        depth = 0
                        for end in range(at + 4, len(expr)):
                            depth += (expr[end] == "(") - (expr[end] == ")")
                            if depth == 0:
                                break
                        group = expr[at + 5:end]
                        if " or " in group or " and " in group or "not " in group:
                            bad.append("a #visible test puts or, and or not inside a not group: " + expr)
                        at = expr.find("not (", at + 5)
                for v in node.values():
                    unsafe(v)
            elif isinstance(node, list):
                for v in node:
                    unsafe(v)

        unsafe(doc)

        # The client fills in no variable inside an array or a control's name,
        # and it reads each field of a tile's text by a cut at a boundary that
        # riftal-infra's fields.json and the sending side both name.
        def variables(node):
            if isinstance(node, dict):
                for k, v in node.items():
                    if "$" in k and not k.startswith("$"):
                        bad.append("the control name %s holds a variable" % k)
                    variables(v)
            elif isinstance(node, list):
                for v in node:
                    if isinstance(v, str) and "$" in v:
                        bad.append("an array holds the variable %s" % v)
                    variables(v)

        variables(doc)
        text = z.read(name).decode()
        for cut in sorted({int(n) for n in re.findall(r"'%\.(\d+)s'", text)} - edges):
            bad.append("a cut of %d bytes is not a field boundary of fields.json" % cut)
        # The client skips, without a word, an entry of a controls list that is
        # not an object holding exactly one named control, and a control it
        # skips takes everything it holds along. A view binding that names a
        # control (source_control_name) must find it among what its screen
        # reaches through the entries the client keeps.
        def entries(node, where):
            if isinstance(node, dict):
                for k, v in node.items():
                    if k == "controls" and isinstance(v, list):
                        for i, entry in enumerate(v):
                            if not (isinstance(entry, dict) and len(entry) == 1 and isinstance(next(iter(entry.values())), dict)):
                                bad.append("entry %d of %s/controls is not an object with exactly one named control" % (i, where))
                    entries(v, where + "/" + k)
            elif isinstance(node, list):
                for v in node:
                    entries(v, where)

        entries(doc, "")

        def reach(node, found, used, seen):
            if isinstance(node, dict):
                for k, v in node.items():
                    base = k.split("@")[0]
                    if k == "controls" and isinstance(v, list):
                        for entry in v:
                            if isinstance(entry, dict) and len(entry) == 1 and isinstance(next(iter(entry.values())), dict):
                                reach(entry, found, used, seen)
                        continue
                    if isinstance(v, dict) and k not in ("bindings",):
                        found[base] = found.get(base, 0) + 1
                    if "@server_form." in k:
                        ref = k.split("@server_form.")[1]
                        if ref in doc and ref not in seen:
                            seen.add(ref)
                            reach(doc[ref], found, used, seen)
                    if isinstance(v, str):
                        for ref in re.findall(r"server_form\.(riftal_[A-Za-z0-9_]+)", v):
                            if ref in doc and ref not in seen:
                                seen.add(ref)
                                reach(doc[ref], found, used, seen)
                    if k == "source_control_name" and isinstance(v, str):
                        used.add(v)
                    reach(v, found, used, seen)
            elif isinstance(node, list):
                for v in node:
                    reach(v, found, used, seen)

        for control in doc["riftal_router"]["controls"]:
            for key in (k for c in [control] for k in c if k.startswith("screen_")):
                screen = key.split("@server_form.")[1]
                found, used = {}, set()
                reach(doc[screen], found, used, {screen})
                for missing in sorted(used - set(found)):
                    bad.append("a view binding of %s names %s, which %s does not reach" % (screen, missing, screen))
                # A name on two controls is ambiguous to the binding that names it.
                for twice in sorted(n for n in used if found.get(n, 0) > 1):
                    bad.append("a view binding of %s names %s, which %s reaches %d times" % (screen, twice, screen, found[twice]))

        # The client drops a literal that an expression joins to a field with +,
        # so the only literal a + may hold is the invisible lead, which keeps a
        # field that starts with a digit from being read as a number.
        def joins(node):
            if isinstance(node, dict):
                expr = node.get("source_property_name")
                if isinstance(expr, str):
                    for pair in re.findall(r"'([^']*)' \+ |\+ '([^']*)'", expr):
                        for literal in pair:
                            if literal and literal != "\u00a7r":
                                bad.append("an expression joins the literal '%s' to a field with +, which the client drops" % literal)
                for v in node.values():
                    joins(v)
            elif isinstance(node, list):
                for v in node:
                    joins(v)

        joins(doc)

        # Every mark a title test removes is a title mark or a title flag of fields.json.
        title_marks = set(fields["title_marks"]) | set(fields["title_flags"])

        def titles(node):
            if isinstance(node, dict):
                expr = node.get("source_property_name")
                if isinstance(expr, str) and "#title_text" in expr:
                    for code in re.findall(r"- '\u00a7r\u00a7(.)\u00a7r'", expr):
                        if code not in title_marks:
                            bad.append("a title test uses the mark %s, which fields.json does not list as a title mark or flag" % code)
                for v in node.values():
                    titles(v)
            elif isinstance(node, list):
                for v in node:
                    titles(v)

        titles(doc)

        # Every mark a button test reads is a button mark of fields.json, or the mark that leads a free text field.
        marks_read = set(fields["button_marks"]) | {f["mark"] for f in rows if "mark" in f}

        def button_marks(node):
            if isinstance(node, dict):
                expr = node.get("source_property_name")
                if isinstance(expr, str) and "#form_button_text" in expr:
                    for code in re.findall(r"- '\u00a7r\u00a7(.)\u00a7r'", expr):
                        if code not in marks_read:
                            bad.append("a button test uses the mark %s, which fields.json lists as neither a button mark nor a field's" % code)
                for v in node.values():
                    button_marks(v)
            elif isinstance(node, list):
                for v in node:
                    button_marks(v)

        button_marks(doc)

        order = fields["button_order"]
        top = order["tiles_at_most"]
        expect = {"cell": set(range(top)), "box": set(range(top)), "bar": set(range(top + 1)),
                  "end": {order["see_more_only_after_tiles"], order["see_more_only_after_tiles"] + 1}}
        rune_rows = set(range(fields["rune_rows_at_most"]))
        gang_rows = set(range(fields["gang_rows_at_most"]))
        map_squares = set(range(fields["map_squares"]))

        def indexed(node, seen):
            if isinstance(node, dict):
                for k, v in node.items():
                    m = re.fullmatch(r"(cell|box|bar|end|row|rbox|grow|prow|gbox|pbox|arow|brow|abox|bbox|mrow|mbox)(\d+)@server_form\.[A-Za-z0-9_]+", k)
                    if m and isinstance(v, dict):
                        if v.get("collection_index") != int(m.group(2)):
                            bad.append("%s sits at collection index %s" % (k, v.get("collection_index")))
                        seen.setdefault(m.group(1), set()).add(int(m.group(2)))
                    indexed(v, seen)
            elif isinstance(node, list):
                for v in node:
                    indexed(v, seen)
            return seen

        seen = indexed(doc, {})
        for screen, want in (("riftal_auction", expect), ("riftal_runes", {"row": rune_rows, "rbox": rune_rows}),
                             ("riftal_gang", {kind: gang_rows for kind in ("grow", "prow", "gbox", "pbox")}),
                             ("riftal_price", {kind: gang_rows for kind in ("arow", "brow", "abox", "bbox")}),
                             ("riftal_map", {kind: map_squares for kind in ("mrow", "mbox")})):
            if screen in doc:
                for kind, want_at in sorted(want.items()):
                    if seen.get(kind, set()) != want_at:
                        bad.append("the %s controls sit at indexes %s, not %s as fields.json says" % (kind, sorted(seen.get(kind, set())), sorted(want_at)))
        # A details box that follows a toggle the form does not send stays
        # visible, so each box, row cell and row toggle shows only for the row mark.
        if "riftal_runes" in doc:
            row_guard = "(not ((#form_button_text - '\u00a7r\u00a71\u00a7r') = #form_button_text))"
            for what, node in (("a rune details box", doc["riftal_rune_box"]["controls"][0]["body@server_form.riftal_rune_body"]),
                               ("a rune row toggle", doc["riftal_rune_pick@common.toggle"]),
                               ("a rune row cell", doc["riftal_rune_list"]["controls"][0]["row0@server_form.riftal_rune_cell0"])):
                if row_guard not in [b.get("source_property_name") for b in node.get("bindings", [])]:
                    bad.append("%s is not guarded by the row mark" % what)
        # The same holds for the gang page: a cell, a toggle and a box that no row mark guards would show for a tab.
        if "riftal_gang" in doc:
            row_guard = "(not ((#form_button_text - '\u00a7r\u00a71\u00a7r') = #form_button_text))"
            for what, node in (("a gang details box", doc["riftal_gang_box"]["controls"][0]["body@server_form.riftal_gang_body"]),
                               ("a gang row toggle", doc["riftal_gang_pick@common.toggle"]),
                               ("a gang row toggle without tabs", doc["riftal_gang_bare_pick@common.toggle"]),
                               ("a gang row cell", doc["riftal_gang_cell"]), ("the first gang row cell", doc["riftal_gang_cell0"])):
                if row_guard not in [b.get("source_property_name") for b in node.get("bindings", [])]:
                    bad.append("%s is not guarded by the row mark" % what)
        # The price page draws the gang page's rows, so its own toggles and box carry the same guard.
        if "riftal_price" in doc:
            row_guard = "(not ((#form_button_text - '\u00a7r\u00a71\u00a7r') = #form_button_text))"
            for what, node in (("a price details box", doc["riftal_price_box"]["controls"][0]["body@server_form.riftal_gang_body"]),
                               ("a price row toggle", doc["riftal_price_pick@common.toggle"]),
                               ("a price row toggle without tabs", doc["riftal_price_bare_pick@common.toggle"])):
                if row_guard not in [b.get("source_property_name") for b in node.get("bindings", [])]:
                    bad.append("%s is not guarded by the row mark" % what)
        # The plot map's squares are the gang page's rows, so its toggle carries the same guard.
        if "riftal_map" in doc:
            row_guard = "(not ((#form_button_text - '\u00a7r\u00a71\u00a7r') = #form_button_text))"
            if row_guard not in [b.get("source_property_name") for b in doc["riftal_map_pick@common.toggle"].get("bindings", [])]:
                bad.append("a map square toggle is not guarded by the row mark")
        # A box that takes input stands over the button place and the hover of what it covers, so where it
        # follows a toggle the form does not send it may not stay visible. The node that carries the follows
        # binding holds the row guard too, with the follows property in the same test.
        def boxes_of(node, where, found):
            if isinstance(node, dict):
                for k, v in node.items():
                    if isinstance(v, dict) and any(b.get("source_property_name") == "#toggle_state" for b in v.get("bindings", []) if isinstance(b, dict)):
                        found.append((where, k, v))
                    boxes_of(v, where, found)
            elif isinstance(node, list):
                for v in node:
                    boxes_of(v, where, found)
            return found

        def taking(controls):
            for entry in controls:
                for v in entry.values():
                    if isinstance(v, dict):
                        if v.get("type") == "input_panel" or v.get("consume_hover_events"):
                            yield v
                        yield from taking(v.get("controls", []))

        by_base = {k.split("@")[0]: v for k, v in doc.items() if isinstance(v, dict)}
        for screen in ("riftal_auction", "riftal_runes", "riftal_gang", "riftal_price", "riftal_map"):
            for where, key, node in boxes_of(doc.get(screen, {}), screen, []):
                wrapper = by_base.get(key.split("@server_form.")[-1], {})
                guard = "(not ((#form_button_text - '\u00a7r\u00a71\u00a7r') = #form_button_text))"
                # A control under the wrapper that takes input holds the guard itself.
                for blocker in taking(wrapper.get("controls", [])):
                    if not any(guard in b.get("source_property_name", "") for b in blocker.get("bindings", [])):
                        bad.append("a control of the box %s of %s takes input but does not hold the row guard" % (key.split("@")[0], where))
                        break
                if wrapper.get("type") != "input_panel" and not wrapper.get("consume_hover_events"):
                    # The map's boxes stand over the Make a shop chest button, so each must take the taps of what it covers.
                    if where == "riftal_map":
                        bad.append("the box %s of riftal_map does not take input, so a tap in its blank button place reaches the Make a shop chest button beneath" % key.split("@")[0])
                    continue
                follow = next(b for b in node["bindings"] if b.get("source_property_name") == "#toggle_state")
                tests = [b.get("source_property_name", "") for b in node["bindings"] if b.get("target_property_name") == "#visible"]
                if follow.get("target_property_name") == "#visible" or not any(guard in t and follow.get("target_property_name") in t for t in tests):
                    bad.append("the box %s of %s takes input but its own node does not hold the row guard with the toggle it follows" % (key.split("@")[0], where))
        # A grid with no template, and a size taken from the children on an axis where
        # a child takes a percent of that same axis, each crash the client in a loop
        # of sizing that never ends: it dies with signal 11 when any form opens.
        by_name = {k.split("@")[0]: v for k, v in doc.items() if isinstance(v, dict)}

        def base_of(key):
            return by_name.get(key.split("@")[1].split(".")[-1]) if "@" in key else None

        def size_on(key, node, axis):
            if "size" in node:
                return node["size"][axis]
            base = base_of(key)
            return size_on(next(k for k, v in doc.items() if v is base), base, axis) if base else None

        def kids(key, node):
            base = base_of(key)
            return list(node.get("controls", [])) + (kids(next(k for k, v in doc.items() if v is base), base) if base else [])

        def loops(key, node, where):
            if not isinstance(node, dict):
                return
            if node.get("type") == "grid" and "grid_item_template" not in node:
                bad.append("%s is a grid with no grid_item_template" % where)
            for axis in (0, 1):
                mine = size_on(key, node, axis)
                if isinstance(mine, str) and (mine == "default" or mine.endswith("c")):
                    for child in kids(key, node):
                        if not isinstance(child, dict) or len(child) != 1:
                            continue
                        (ck, cv), = child.items()
                        theirs = size_on(ck, cv, axis) if isinstance(cv, dict) else None
                        if isinstance(theirs, str) and "%" in theirs and not theirs.endswith("c"):
                            bad.append("%s is sized '%s' on axis %d and holds %s sized '%s' on it" % (where, mine, axis, ck.split("@")[0], theirs))
            for child in node.get("controls", []):
                if isinstance(child, dict) and len(child) == 1:
                    (ck, cv), = child.items()
                    loops(ck, cv, where + "/" + ck.split("@")[0])

        for key, node in doc.items():
            loops(key, node, key.split("@")[0])

        # The client's GUI is never under 376 wide, so the panel, which is the screen
        # less 8 wide and at most 422, is never under 368. Each size is resolved from the
        # panel down to the list's pane, then to the auction cells and the rune rows.
        def num(expr, whole):
            if isinstance(expr, (int, float)):
                return float(expr)
            total, sign = 0.0, 1
            for term in re.findall(r"[+-]|[0-9.]+%|[0-9.]+", expr):
                if term in "+-":
                    sign = 1 if term == "+" else -1
                else:
                    total += sign * (float(term[:-1]) * whole / 100 if term.endswith("%") else float(term))
            return total

        def sized(node, whole):
            wide = num(node["size"][0], whole)
            return min(wide, num(node["max_size"][0], whole)) if "max_size" in node else wide

        def pane(panel, screen, key="window"):
            window = next(c[key] for c in doc[screen]["controls"] if key in c)
            scroll = window["controls"][0]["scroll@common.scrolling_panel"]
            return num(scroll["$scrolling_pane_size"][0], num(window["size"][0], panel))

        def widths():
            for panel in (422, 386, 368):
                if "riftal_auction" in doc:
                    room = pane(panel, "riftal_auction")
                    box = sized(doc["riftal_auction_list"], room)
                    cell = num(doc["riftal_cell"]["size"][0], box)
                    state = doc["riftal_tap_off"]["controls"]
                    tile = sized(next(c["plate"] for c in state if "plate" in c), cell)
                    if box > room or abs(cell * 5 - box) > 0.001:
                        bad.append("at a panel %d wide the cells are %.1f wide in a list %.1f wide in a pane %.1f wide, not a fifth of it" % (panel, cell, box, room))
                    cells = {}
                    for entry in next(c for c in doc["riftal_auction_list"]["controls"] if "cells" in c)["cells"]["controls"]:
                        (key, node), = entry.items()
                        cells[int(re.match(r"cell(\d+)@", key).group(1))] = num(node["offset"][0], box)
                    for k, at in sorted(cells.items()):
                        if abs(at - (k % 5) * cell) > 0.001:
                            bad.append("at a panel %d wide cell%d sits at %.1f, not column %d of cells %.1f wide" % (panel, k, at, k % 5, cell))
                            break
                    if tile < 36 or tile > 46:
                        bad.append("at a panel %d wide a tile is %.1f wide, not between 36 and 46" % (panel, tile))
                    ends = [v for entry in doc["riftal_page_nav"]["controls"] for k, v in entry.items() if k.startswith("end")]
                    nav = doc["riftal_end_button@server_form.riftal_btn_dark"]["size"][0]
                    if any(num(v["offset"][0], box) > 0 or 2 * nav > box for v in ends):
                        bad.append("at a panel %d wide the page buttons of 2 x %d do not fit a list %.1f wide" % (panel, nav, box))
                    if panel == 422 and (cell != 49 or tile != 46):
                        bad.append("at a panel 422 wide a cell is %.1f and a tile %.1f wide, not 49 and 46" % (cell, tile))
                if "riftal_runes" in doc:
                    room = pane(panel, "riftal_runes")
                    cell = num(doc["riftal_rune_cell"]["size"][0], sized(doc["riftal_rune_list"], room))
                    row = num(doc["riftal_rune_pick@common.toggle"]["size"][0], cell)
                    if row != room - 4:
                        bad.append("at a panel %d wide a runes row is %d wide, not its pane's %d less 4" % (panel, row, room))
                    lines = {k: v for c in doc["riftal_rune_off"]["controls"][1]["content"]["controls"] for k, v in c.items()}
                    for key in ("name", "has"):
                        gap = row - (lines[key]["offset"][0] + num(lines[key]["size"][0], row))
                        if gap != 8:
                            bad.append("at a panel %d wide the %s of a runes row ends %d from the row's end, not 8" % (panel, key, gap))

        def gang_widths():
            for screen, label, lists, picks in (
                    ("riftal_gang", "gang", (("window", "riftal_gang_list"), ("bare_window", "riftal_gang_bare_list")),
                     ("riftal_gang_pick@common.toggle", "riftal_gang_bare_pick@common.toggle")),
                    ("riftal_price", "price", (("window", "riftal_price_list"), ("bare_window", "riftal_price_bare_list")),
                     ("riftal_price_pick@common.toggle", "riftal_price_bare_pick@common.toggle"))):
                if screen not in doc:
                    continue
                for panel in (422, 386, 368):
                    for key, lst in lists:
                        room = pane(panel, screen, key)
                        cell = num(doc["riftal_gang_cell"]["size"][0], sized(doc[lst], room))
                        for pick in picks:
                            row = num(doc[pick]["size"][0], cell)
                            if row != room - 4:
                                bad.append("at a panel %d wide a %s row is %d wide, not its pane's %d less 4" % (panel, label, row, room))
                    lines = {k: v for c in doc["riftal_gang_lines_off"]["controls"] for k, v in c.items()}
                    gap = row - (lines["right"]["offset"][0] + num(lines["right"]["size"][0], row))
                    if gap != 8:
                        bad.append("at a panel %d wide the right-hand word of a %s row ends %d from the row's end, not 8" % (panel, label, gap))

        try:
            widths()
            gang_widths()
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the widths of the auction tiles, rune rows and gang rows cannot be read from the layout")

        # The auction page and the shop chest page at the largest panel, 422 x 224, which is also a
        # 512 x 288 window: the list, the tabs and the details box (docs/design/screens.md 2.2 and 2.4),
        # and a tag for every title mark of fields.json.
        def placed(node):
            return (num(node["offset"][0], 422), num(node["offset"][1], 224), sized(node, 422), num(node["size"][1], 224))

        def parts_of(screen):
            return {k.split("@")[0]: v for c in doc[screen]["controls"] for k, v in c.items()}

        try:
            parts = parts_of("riftal_auction")
            want = {"window": ("the auction list", (12, 54, 252, 158)), "tabs": ("the tabs", (10, 20, 246, 32)),
                    "shop_window": ("the shop chest list", (12, 24, 252, 188)),
                    "details": ("the auction details box", (270, 24, 140, 188)),
                    "shop_details": ("the shop chest details box", (270, 24, 140, 188))}
            for key, (words, expect_box) in want.items():
                got = placed(parts[key]) if key in parts else None
                if got != expect_box:
                    bad.append("%s is at %s, not %s as docs/design/screens.md 2.2 and 2.4 say" % (words, got, expect_box))
            screens = ("riftal_auction", "riftal_runes", "riftal_gang", "riftal_price", "riftal_menu", "riftal_map")
            tag_bottom = max(t["offset"][1] + t["size"][1] for s in screens for k, t in parts_of(s).items() if k.startswith("tag_"))
            if tag_bottom > want["shop_window"][1][1]:
                bad.append("the tag ends at %d, past the shop chest list's top at %d" % (tag_bottom, want["shop_window"][1][1]))
            tags = {k[4:]: t for s in screens for k, t in parts_of(s).items() if k.startswith("tag_")}
            for mark, entry in sorted(fields["title_marks"].items()):
                tag = tags.get(mark)
                tested = " ".join(b.get("source_property_name", "") for b in (tag or {}).get("bindings", []))
                if "'\u00a7r\u00a7%s\u00a7r'" % mark not in tested:
                    bad.append("no tag is shown for the title mark %s" % mark)
                elif tag["size"] != [entry["tag_width"], 22]:
                    bad.append("the tag of the title mark %s is %s, not %d x 22" % (mark, tag["size"], entry["tag_width"]))
            # The details rows a listing shows are drawn for the shop chest too: one group, both marks.
            rows = {k: v for c in doc["riftal_detail_body"]["controls"] for k, v in c.items()}

            def marks_of(group):
                return sorted(re.findall(r"'\u00a7r\u00a7(.)\u00a7r'", " ".join(b.get("source_property_name", "") for b in rows[group]["bindings"])))

            if marks_of("listing") != ["2", "5"] or marks_of("orders") != ["3"] or marks_of("mine") != ["7"]:
                bad.append("the details rows are drawn for the title marks %s (listing), %s (orders) and %s (mine), not 2 and 5, 3 and 7" % (marks_of("listing"), marks_of("orders"), marks_of("mine")))
            # The tabs are a third of a strip as wide as the list's pane, at most 82 each, and the strip
            # ends 4 or more before the details box at every panel width the client gives.
            tab = doc["riftal_tab"]
            for panel in (368, 386, 407, 422):
                strip = sized(parts["tabs"], panel)
                each = min(num(tab["size"][0], strip), num(tab["max_size"][0], strip))
                ends, box_at = num(parts["tabs"]["offset"][0], panel) + strip, num(parts["details"]["offset"][0], panel)
                if box_at - ends < 4 or each > 82 or each * 3 > strip + 0.01:
                    bad.append("at a panel %d wide the tabs end at %.1f, %.1f before the details box, and are %.1f wide each, in a strip %.1f wide" % (panel, ends, box_at - ends, each, strip))
            for label, lst, details, suffix in (("auction", "riftal_auction_list", "details", ""), ("shop chest", "riftal_shop_list", "shop_details", "s")):
                toggles = [next(iter(e["controls"][0])).split("@")[0]
                           for c in doc[lst]["controls"][0]["cells"]["controls"] for e in c.values()]
                follows = [b["source_control_name"] for c in parts[details]["controls"] for e in c.values() for b in e["bindings"]]
                if toggles != ["riftal_t%d%s" % (i, suffix) for i in range(25)] or follows != toggles:
                    bad.append("the %s list's toggles and the boxes that follow them do not pair up one to one as riftal_t<index>%s" % (label, suffix))
            if parts["shop_window"]["controls"][0]["scroll@common.scrolling_panel"]["$scrolling_content"] != "server_form.riftal_shop_list":
                bad.append("the shop chest list does not scroll riftal_shop_list")
            for panel in (422, 386, 368):
                room = pane(panel, "riftal_auction")
                wide = sized(doc["riftal_shop_list"], room)
                if wide > room:
                    bad.append("at a panel %d wide the shop chest list is %.1f wide in a pane %.1f wide" % (panel, wide, room))
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the auction and shop chest pages cannot be read from the layout")

        # The gang page at the largest panel: the list under its tabs or from the top, the tabs and the
        # details box (docs/design/screens.md 2.5). Three tabs keep one line each at every panel width.
        try:
            gang = parts_of("riftal_gang")
            for key, (words, expect_box) in {
                    "window": ("the gang list under the tabs", (12, 54, 252, 158)), "tabs": ("the gang tabs", (10, 20, 246, 32)),
                    "bare_window": ("the gang list without tabs", (12, 24, 252, 188)),
                    "details": ("the gang details box", (270, 24, 140, 188)),
                    "bare_details": ("the gang details box without tabs", (270, 24, 140, 188))}.items():
                got = placed(gang[key]) if key in gang else None
                if got != expect_box:
                    bad.append("%s is at %s, not %s as docs/design/screens.md 2.5 says" % (words, got, expect_box))
            for panel in (368, 386, 407, 422):
                strip = sized(gang["tabs"], panel)
                each = min(num(doc["riftal_tab"]["size"][0], strip), num(doc["riftal_tab"]["max_size"][0], strip))
                label = num(doc["riftal_tab_off_content"]["controls"][0]["text"]["size"][0], each)
                for word, wide in sorted(fields["gang_tab_words"].items()):
                    if wide > label:
                        bad.append("at a panel %d wide the gang tab word %s is %d wide in a label %.1f wide, so it would take two lines" % (panel, word, wide, label))
            for label, lst, details, toggle in (("gang", "riftal_gang_list", "details", "riftal_g"),
                                                ("gang without tabs", "riftal_gang_bare_list", "bare_details", "riftal_gp")):
                toggles = [next(iter(c[next(iter(c))]["controls"][0])).split("@")[0] for c in doc[lst]["controls"]]
                follows = [b["source_control_name"] for c in gang[details]["controls"] for e in c.values() for b in e["bindings"]]
                if toggles != ["%s%d" % (toggle, i) for i in range(fields["gang_rows_at_most"])] or follows != toggles:
                    bad.append("the %s list's toggles and the boxes that follow them do not pair up one to one as %s<index>" % (label, toggle))
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the gang page cannot be read from the layout")

        # The price page and its count pages take the gang page's places, with its Go back in the details box's
        # button place, and the auction's listings carry the stack in the hand in the details box's place.
        try:
            price = parts_of("riftal_price")
            for key, (words, expect_box) in {
                    "window": ("the price list under the tabs", (12, 54, 252, 158)), "tabs": ("the price tabs", (10, 20, 246, 32)),
                    "bare_window": ("the count list without tabs", (12, 24, 252, 188)),
                    "details": ("the price details box", (270, 24, 140, 188)),
                    "bare_details": ("the count details box", (270, 24, 140, 188)),
                    "back": ("the price page's Go back", (278, 178, 124, 30))}.items():
                got = placed(price[key]) if key in price else None
                if got != expect_box:
                    bad.append("%s is at %s, not %s" % (words, got, expect_box))
            for label, lst, details, toggle in (("price", "riftal_price_list", "details", "riftal_pa"),
                                                ("count", "riftal_price_bare_list", "bare_details", "riftal_pb")):
                toggles = [next(iter(c[next(iter(c))]["controls"][0])).split("@")[0] for c in doc[lst]["controls"]]
                follows = [b["source_control_name"] for c in price[details]["controls"] for e in c.values() for b in e["bindings"] if "source_control_name" in b]
                if toggles != ["%s%d" % (toggle, i) for i in range(fields["gang_rows_at_most"])] or follows != toggles:
                    bad.append("the %s list's toggles and the boxes that follow them do not pair up one to one as %s<index>" % (label, toggle))
            # Each toggle name belongs to one group, so a box never follows a toggle of the gang page.
            picks = [doc[n]["$toggle_name"] for n in ("riftal_gang_pick@common.toggle", "riftal_gang_bare_pick@common.toggle",
                                                     "riftal_price_pick@common.toggle", "riftal_price_bare_pick@common.toggle",
                                                     "riftal_map_pick@common.toggle")]
            if len(set(picks)) != 5:
                bad.append("the row toggles of the gang and price pages share a radio group: %s" % picks)
            auction = parts_of("riftal_auction")
            hand = auction.get("hand")
            if hand is None or placed(hand) != (270, 24, 140, 188):
                bad.append("the stack in the hand is not in the auction's details box place")
            elif hand["factory"]["control_ids"] != {"button": "server_form.riftal_hand"}:
                bad.append("the stack in the hand is not built from riftal_hand")
            elif not hand["layer"] < auction["details"]["layer"] or not hand["layer"] < auction["shop_details"]["layer"]:
                bad.append("the stack in the hand is not under the details boxes, so a box would not cover it")
            if "sell_hint" not in auction or placed(auction["sell_hint"])[:1] != (278,):
                bad.append("the auction has no sentence saying how to sell, in the details box")
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the price page and the stack in the hand cannot be read from the layout")

        # The Prison Menu's rows are the form's buttons in a stack, one every 38 from the panel's top, each
        # as wide as the panel less 24 and 36 high, so five fill the panel to 12 above its foot.
        try:
            menu = parts_of("riftal_menu")["rows"]
            cell, button = doc["riftal_menu_cell"], doc["riftal_menu_cell"]["controls"][0]["row@server_form.riftal_btn_dark"]
            if menu["factory"]["control_ids"] != {"button": "server_form.riftal_menu_cell"} or menu["orientation"] != "vertical":
                bad.append("the menu rows are not a vertical stack built from riftal_menu_cell")
            if (num(menu["offset"][0], 422), num(menu["offset"][1], 224)) != (12, 24):
                bad.append("the menu rows are at %s, not 12, 24" % menu["offset"])
            for panel in (422, 386, 368):
                if sized(menu, panel) != panel - 24:
                    bad.append("at a panel %d wide a menu row is %.1f wide, not the panel less 24" % (panel, sized(menu, panel)))
            if (cell["size"][1], button["size"][1]) != (38, 36) or 24 + 38 * 4 + 36 > 224 - 12:
                bad.append("a menu row is %s high in a cell %s high, not 36 in 38, or five rows do not end 12 above the panel's foot" % (button["size"][1], cell["size"][1]))
            if "collection_index" in json.dumps(doc["riftal_menu_cell"]) + json.dumps(doc["riftal_menu_content"]):
                bad.append("a menu row is placed by its index in the form, not by its order among the rows sent")
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the Prison Menu cannot be read from the layout")

        # The plot map's squares stand 36 across and 2 apart in a 5 by 5 grid of 188, at 12, 24 from the panel's
        # top left in a room that is 170 narrower than the panel and 188 high, so the grid ends 12 above the foot of
        # the smallest panel, 224 high. The grid is centred in the room and clear of the details box by 4 or more.
        try:
            plot = parts_of("riftal_map")
            room = plot["room"]
            grid = room["controls"][0]["grid"]
            pick = doc["riftal_map_pick@common.toggle"]
            if (num(room["offset"][0], 422), num(room["offset"][1], 224), num(room["size"][1], 224)) != (12, 24, 188) or grid["size"] != [188, 188]:
                bad.append("the map's room is %s and its grid %s, not at 12, 24 and 188 high holding a grid of 188 x 188" % (room["offset"], grid["size"]))
            if 24 + 188 > 224 - 12:
                bad.append("the map's grid ends at %d, less than 12 above the foot of a panel 224 high" % (24 + 188))
            if grid.get("collection_name") != "form_buttons" or grid.get("anchor_from") != "top_middle" or grid.get("anchor_to") != "top_middle":
                bad.append("the map's grid is not a collection of the form's buttons centred on its room")
            if pick["size"] != [36, 36] or not pick.get("allow_deselect"):
                bad.append("a map square is %s and %s, not 36 x 36 and free to be chosen again" % (pick["size"], "deselects" if pick.get("allow_deselect") else "keeps its choice"))
            for panel in (422, 386, 368):
                wide = num(room["size"][0], panel)
                box_at = num(plot["details"]["offset"][0], panel)
                end = 12 + (wide - 188) / 2 + 188
                if wide < 188 or box_at - end < 4:
                    bad.append("at a panel %d wide the map's grid ends at %.1f in a room %.1f wide, %.1f before the details box" % (panel, end, wide, box_at - end))
            cells = grid["controls"]
            if len(cells) != fields["map_squares"]:
                bad.append("the map's grid holds %d squares, not %d" % (len(cells), fields["map_squares"]))
            for i, entry in enumerate(cells):
                (key, cell), = entry.items()
                at = [i % 5 * 38, i // 5 * 38]
                if cell.get("offset") != at or key.split("@")[0] != "mrow%d" % i:
                    bad.append("square %d of the map stands at %s as %s, not at %s as mrow%d" % (i, cell.get("offset"), key.split("@")[0], at, i))
                    break
                if next(iter(cell["controls"][0])).split("@")[0] != "riftal_m%d" % i:
                    bad.append("square %d of the map holds the toggle %s, not riftal_m%d" % (i, next(iter(cell["controls"][0])), i))
                    break
            follows = [b["source_control_name"] for c in plot["details"]["controls"] for e in c.values() for b in e["bindings"] if "source_control_name" in b]
            if follows != ["riftal_m%d" % i for i in range(fields["map_squares"])]:
                bad.append("the map's boxes do not follow its toggles one to one as riftal_m<index>")
            if placed(plot["details"]) != (270, 24, 140, 188) or placed(plot["hint"]) != (278, 70, 124, 70):
                bad.append("the map's details box is at %s and its hint at %s, not the gang page's places" % (placed(plot["details"]), placed(plot["hint"])))
            # The Make a shop chest button stands in the details box's button place, under the hint's box and under the
            # boxes, which cover it while a square is chosen.
            if "make" not in plot:
                bad.append("the map has no control for the Make a shop chest button")
            else:
                make = plot["make"]
                act_at = num(doc["riftal_make"]["controls"][0]["act@server_form.riftal_gang_act_button"]["offset"][1], placed(make)[3])
                hint_end = placed(plot["hint"])[1] + placed(plot["hint"])[3]
                if placed(make)[1] + act_at < hint_end + 4:
                    bad.append("the map's Make a shop chest button starts at %.0f and overlaps the hint, which ends at %d" % (placed(make)[1] + act_at, hint_end))
                if placed(make) != placed(plot["details"]):
                    bad.append("the map's Make a shop chest button is at %s, not in the details box's place %s" % (placed(make), placed(plot["details"])))
                if make.get("layer", 0) >= plot["details"].get("layer", 0):
                    bad.append("the map's Make a shop chest button is not under the boxes, so it is shown while a square is chosen")
                if make["factory"]["control_ids"]["button"] != "server_form.riftal_make" or make.get("collection_name") != "form_buttons":
                    bad.append("the map's Make a shop chest button is not made from the form's buttons")
        except (StopIteration, KeyError, IndexError, TypeError, AttributeError, ValueError):
            bad.append("the plot map cannot be read from the layout")

        defined = {k.split("@")[0] for k in doc}
        for ref in sorted(set(re.findall(r"server_form\.(riftal_[A-Za-z0-9_]+)", text)) - defined):
            bad.append("server_form.%s is named but not defined" % ref)
    for ref in sorted(set(re.findall(r"textures/ui/riftal_[A-Za-z0-9_]+", z.read(name).decode()))):
        if ref + ".png" not in names:
            bad.append("%s names %s, which the pack lacks" % (name, ref))
print("; ".join(bad) if bad else "ok %d override files" % len(want))
PY
}

# Every control that sends button.form_button_click answers only the button it belongs to, so it
# must either carry a collection_details binding for form_buttons itself (its own bindings, or the
# nearest base that has any), or be built the way the gang and auction tiles are: itself a child with a
# fixed collection_index, or in a definition whose every placement is such a child or sits in a definition that is. A
# placement by a factory or by a $ variable is not one. $1 the pack. Prints ok, or the controls at fault.
click_check() {
"$py" -I - "$1" <<'PY' 2>&1 || true
import json, sys, zipfile
doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/server_form.json"))
CLICK = "button.form_button_click"
defs = {}
for key, node in doc.items():
    if isinstance(node, dict):
        defs[key.split("@")[0]] = (key.split("@")[1] if "@" in key else None, node)

def local(ref):
    return ref.split(".", 1)[1] if ref and ref.startswith("server_form.") else None

def chain(base, node):
    seen = []
    while True:
        yield node
        name = local(base)
        if name is None or name in seen or name not in defs:
            return
        seen.append(name)
        base, node = defs[name]

def sends(base, node):
    return any(n.get("$pressed_button_name") == CLICK or any(
        m.get("to_button_id") == CLICK for m in n.get("button_mappings", []) if isinstance(m, dict))
        for n in chain(base, node))

def holds_form_buttons(base, node):
    for n in chain(base, node):
        if "bindings" in n:
            return any(b.get("binding_type") == "collection_details" and b.get("binding_collection_name") == "form_buttons"
                       for b in n["bindings"] if isinstance(b, dict))
    return False

clicks = {name for name, (base, node) in defs.items() if sends(base, node)}
# (placed definition, the node that places it, the definition holding that node)
places = []
uses = []

def walk(value, home):
    if isinstance(value, dict):
        for key, child in value.items():
            if isinstance(child, dict) and "@" in key:
                target = local(key.split("@")[1])
                if target:
                    places.append((target, child, home))
                    if target in clicks:
                        uses.append((key, home, key.split("@")[1], child))
            elif isinstance(child, str) and local(child):
                places.append((local(child), None, home))
                if local(child) in clicks:
                    uses.append((child, home, child, {}))
            walk(child, home)
    elif isinstance(value, list):
        for child in value:
            walk(child, home)

for name, (base, node) in defs.items():
    walk(node, name)

extenders = {}
for name, (base, node) in defs.items():
    if local(base):
        extenders.setdefault(local(base), []).append(name)

def everywhere(name, seen=()):
    found = [p for p in places if p[0] == name]
    for more in extenders.get(name, []):
        found += everywhere(more, seen + (name,)) if more not in seen else []
    return found

def fixed(name, seen=()):
    spots = everywhere(name)
    if not spots or name in seen:
        return False
    return all((node is not None and isinstance(node.get("collection_index"), int)) or fixed(home, seen + (name,))
               for _, node, home in spots)

bad = []
for key, home, base, node in uses:
    if holds_form_buttons(base, node) or isinstance(node.get("collection_index"), int) or fixed(home):
        continue
    bad.append("%s in %s sends button.form_button_click with no collection_details binding for form_buttons, and %s is not placed only by children with a fixed collection_index" % (key, home, home))
print("; ".join(sorted(set(bad))) if bad else "ok %d button placements" % len(uses))
PY
}

SAMPLES_JSON="$DIR/screens-pack/price-samples.json"
VISIBLE_PY="$DIR/screens-pack/visible.py"
# Draws the titles, bodies and button texts riftal-game writes for the price page, the count pages and the
# stack in the hand (screens-pack/price-samples.json) through the pack's own visibility tests, and
# reads which screen claims each title and which controls show. The tests are the client's small
# language: a text less a literal, equal to itself or not, joined by and, or and not.
price_check() {
"$py" -I - "$1" "$SAMPLES_JSON" "$FIELDS_JSON" "$VISIBLE_PY" <<'PY' 2>&1 || true
import importlib.util, json, re, sys, zipfile
sys.dont_write_bytecode = True
doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/server_form.json"))
samples = json.load(open(sys.argv[2]))
fields = json.load(open(sys.argv[3]))
bad = []

spec = importlib.util.spec_from_file_location("visible", sys.argv[4])
vis = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vis)
holds, shows = vis.make(doc)

def named(screen):
    return {k.split("@")[0]: (k, v) for c in doc[screen]["controls"] for k, v in c.items()}

def below(node, wanted):
    """Every control under node called wanted, as (key, control)."""
    if isinstance(node, dict):
        for k, v in node.items():
            if k.split("@")[0] == wanted and isinstance(v, dict):
                yield k, v
            yield from below(v, wanted)
    elif isinstance(node, list):
        for v in node:
            yield from below(v, wanted)

MARK = "\u00a7r\u00a7%s\u00a7r"
TITLE_OF = {"1": "menu", "2": "auction", "3": "auction", "4": "runes", "5": "auction", "7": "auction", "8": "gang", "9": "gang",
            "a": "price", "b": "price", "c": "map"}
try:
    router = doc["riftal_router"]
    claimants = {}
    for control in router["controls"]:
        for key in control:
            if key.startswith("screen_"):
                claimants[key.split("@server_form.")[1]] = doc[key.split("@server_form.")[1]]
    # A title is claimed by exactly one screen, and a claimed title hides the client's list form.
    guards = []
    def walk(node, seen):
        if isinstance(node, dict):
            mine = seen + [b["source_property_name"] for b in node.get("bindings", []) if b.get("target_property_name") == "#visible"]
            if any(k.startswith("vanilla_form@") for k in node):
                guards.append(mine)
            for v in node.values():
                walk(v, mine)
        elif isinstance(node, list):
            for v in node:
                walk(v, seen)
    walk(router, [])
    for code in sorted(fields["title_marks"]):
        env = {"#title_text": MARK % code + fields["title_marks"][code]["title"]}
        who = sorted(n for n, s in claimants.items() if shows(n, s, env))
        want = "riftal_" + TITLE_OF[code] if code in TITLE_OF else None
        if who != [want]:
            bad.append("the title mark %s is claimed by %s, not %s" % (code, who, want))
        if any(all(holds(e, env) for e in g) for g in guards):
            bad.append("the client's list form still shows under the title mark %s" % code)
    env = {"#title_text": "Somebody's list"}
    if [n for n, s in claimants.items() if shows(n, s, env)] or not any(all(holds(e, env) for e in g) for g in guards):
        bad.append("an unmarked title does not reach the client's own list form alone")

    # What each page of the price screen and the auction's listings shows for the titles the plugin writes.
    price, auction = named("riftal_price"), named("riftal_auction")
    want = {
        ("Price", False): {"tag_a": 1, "tabs": 1, "window": 1, "bare_window": 0, "sentence": 0, "hint": 1},
        ("Price", True): {"tag_a": 1, "tabs": 1, "window": 0, "bare_window": 0, "sentence": 1, "hint": 0},
        ("Count", False): {"tag_b": 1, "tabs": 0, "window": 0, "bare_window": 1, "sentence": 0, "hint": 1},
        ("Count", True): {"tag_b": 1, "tabs": 0, "window": 0, "bare_window": 1, "sentence": 1, "hint": 0},
    }
    for head in samples["heads"]:
        env = {"#title_text": head["title"]}
        if head["layout"] in ("Price", "Count"):
            for name, on in sorted(want[(head["layout"], head["empty"])].items()):
                key, node = price[name]
                if name in ("sentence", "hint"):
                    key, node = "line", node["controls"][0]["line"]
                if shows(key, node, env) != bool(on):
                    bad.append("on a %s page%s the control %s is %s" % (head["layout"], " with no row" if head["empty"] else "", name, "hidden" if on else "shown"))
            if head["body"].count("\n") != 3 or not head["body"].startswith("\ue300 "):
                bad.append("the body of a %s page is not the coin and balance, a blank line, then two more lines" % head["layout"])
        elif head["layout"] == "Listings":
            for name, on in (("hand", 1), ("sell_hint", 0 if head["empty"] else 1)):
                key, node = auction[name]
                if shows(key, node, env) != bool(on):
                    bad.append("on a listings page%s the control %s is %s" % (" with no tile" if head["empty"] else "", name, "hidden" if on else "shown"))
    # The stack in the hand is drawn on the listings page and on a shop chest's page alone.
    for code in sorted(set(TITLE_OF) - {"2", "5"}):
        key, node = auction["hand"]
        if shows(key, node, {"#title_text": MARK % code + fields["title_marks"][code]["title"]}):
            bad.append("the stack in the hand is drawn under the title mark %s" % code)

    # Which button controls show for each button text the plugin writes.
    def controls_for(text):
        env = {"#form_button_text": text}
        out = {}
        for name, (key, node) in (("row cell", ("riftal_gang_cell0", doc["riftal_gang_cell0"])),
                                  ("price toggle", ("riftal_price_pick@common.toggle", doc["riftal_price_pick@common.toggle"])),
                                  ("count toggle", ("riftal_price_bare_pick@common.toggle", doc["riftal_price_bare_pick@common.toggle"])),
                                  ("go back", ("riftal_price_back@server_form.riftal_btn_dark", doc["riftal_price_back@server_form.riftal_btn_dark"])),
                                  ("tab", ("riftal_tab", doc["riftal_tab"])),
                                  ("tab off", ("riftal_tab_off_button", doc["riftal_tab_off_button@server_form.riftal_btn_dark"])),
                                  ("tab on", ("riftal_tab_on_button", doc["riftal_tab_on_button@server_form.riftal_btn_tabon"])),
                                  ("hand", ("riftal_hand", doc["riftal_hand"]))):
            out[name] = shows(key, node, env)
        out["tab off"] = out["tab off"] and out["tab"]
        out["tab on"] = out["tab on"] and out["tab"]
        return out
    rows = ["row cell", "price toggle", "count toggle"]
    expected = {"price row": (samples["price_rows"], rows), "gang row": ([samples["tile_gang"]], rows),
                "go back": ([samples["back"]], ["go back"]), "tab": ([samples["tab"]], ["tab", "tab off"]),
                "tab in use": ([samples["tab_in_use"]], ["tab", "tab on"]),
                "hand": ([samples["hand_sell"], samples["hand_cannot"], samples["hand_bare"]], ["hand"])}
    for what, (texts, shown) in sorted(expected.items()):
        for text in texts:
            got = controls_for(text)
            if sorted(n for n, on in got.items() if on) != sorted(shown):
                bad.append("a %s button shows %s, not %s" % (what, sorted(n for n, on in got.items() if on), sorted(shown)))

    # A tile's box holds a blocker under its body, so a tap in a state of the box that has no button of its own
    # does not reach the stack in the hand beneath; it is shown for a tile and for no other button.
    box = doc["riftal_box"]["controls"]
    if [k for e in box for k in e][:1] != ["blocker"]:
        bad.append("a tile's box holds no blocker under its body, so a tap on it reaches the stack in the hand")
    else:
        blocker = box[0]["blocker"]
        for label, text, want in (("a price row's text", samples["price_rows"][0], True), ("the stack in the hand", samples["hand_sell"], False),
                                  ("Go back", samples["back"], False), ("a tab", samples["tab"], False)):
            if shows("blocker", blocker, {"#form_button_text": text}) != want:
                bad.append("the blocker of a tile's box is %s for %s" % ("hidden" if want else "shown", label))

    # A box is shown for a chosen row and for no other button, so one that follows a chosen toggle at an
    # index the form sent a Go back, a tab or the hand for stays hidden.
    for label, text, chosen, want in (("a chosen price row", samples["price_rows"][0], True, True), ("an unchosen price row", samples["price_rows"][0], False, False),
                                      ("a chosen Go back", samples["back"], True, False), ("a chosen tab", samples["tab"], True, False),
                                      ("a chosen hand", samples["hand_sell"], True, False)):
        for name in ("abox0", "bbox0"):
            for key, node in below(doc["riftal_price"], name):
                if shows(key, node, {"#form_button_text": text, "#chosen": chosen}) != want:
                    bad.append("the box %s is %s for %s" % (name, "hidden" if want else "shown", label))

    # The hand's box: a gold Sell this, or the reason, in the button place; the picture of an item or none.
    body = dict((k.split("@")[0], (k, v)) for c in doc["riftal_hand_body"]["controls"] for k, v in c.items())
    for name, text, shown in (("Sell this", samples["hand_sell"], ["act", "text_item"]),
                              ("the reason", samples["hand_cannot"], ["reason", "text_item"]),
                              ("Sell this on an item with no number", samples["hand_bare"], ["act", "text_bare"])):
        env = {"#form_button_text": text}
        got = sorted(n for n in ("act", "dark", "reason", "text_item", "text_bare", "short_row") if shows(*body[n], env))
        if got != sorted(shown):
            bad.append("the stack in the hand with %s shows %s, not %s" % (name, got, sorted(shown)))

    # Each sample row and hand is the gang page's text: its header, then the marks.
    header = fields["gang_header_bytes"]
    for text in samples["price_rows"] + [samples["tile_gang"]]:
        tail = text.encode()[header:].decode()
        if not re.fullmatch(re.escape((MARK % "1")) + "(" + re.escape((MARK % "6")) + ")?(" + re.escape((MARK % "4")) + ")?", tail):
            bad.append("a row's marks after its header are %r, not the row mark, the item mark and the gold mark" % tail)
    for key in ("hand_sell", "hand_cannot", "hand_bare"):
        tail = samples[key].encode()[header:].decode()
        if not re.fullmatch(re.escape((MARK % "g")) + "(" + re.escape((MARK % "6")) + ")?(" + re.escape((MARK % "4")) + "|" + re.escape((MARK % "c")) + ")", tail):
            bad.append("the marks of %s after its header are %r, not the hand mark, the item mark and the gold or reason mark" % (key, tail))
    for head in samples["heads"]:
        if head["layout"] in ("Price", "Count") and not re.fullmatch(re.escape(MARK % ("a" if head["layout"] == "Price" else "b")) + "(" + re.escape((MARK % "6")) + ")?Auction house", head["title"]):
            bad.append("the title of a %s page is %r" % (head["layout"], head["title"]))
except (KeyError, StopIteration, IndexError, ValueError, TypeError) as err:
    bad.append("the price page cannot be drawn from the pack: %s %s" % (type(err).__name__, err))
print("; ".join(bad) if bad else "ok %d sample texts" % (len(samples["price_rows"]) + 8))
PY
}


MENU_SAMPLES_JSON="$DIR/screens-pack/menu-samples.json"
# Draws the Prison Menu's title and rows as riftal-game writes them (screens-pack/menu-samples.json)
# through the pack's own tests and cuts: which screen claims the title, which icon and which colour
# each row shows, the words the pack reads out of each row, where the rows stand, and whether the
# longest words fit the smallest window's row with the small line and the right-hand word apart.
# $1 pack, $2 samples file (the committed one by default). Prints ok, or what is wrong.
menu_check() {
"$py" -I - "$1" "${2:-$MENU_SAMPLES_JSON}" "$FIELDS_JSON" "$VISIBLE_PY" <<'PY' 2>&1 || true
import importlib.util, json, re, sys, zipfile
sys.dont_write_bytecode = True
doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/server_form.json"))
samples = json.load(open(sys.argv[2]))
fields = json.load(open(sys.argv[3]))
spec = importlib.util.spec_from_file_location("visible", sys.argv[4])
vis = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vis)
read, shows = vis.make(doc)
bad = []
NARROW = {**{c: 2 for c in "i!.,:;|"}, **{c: 3 for c in "'l`"}, **{c: 4 for c in " tI[](){}*"}, **{c: 5 for c in '"fk<>'}, "@": 7, "~": 7}
width = lambda words: sum(NARROW.get(c, 6) for c in words)
# Each icon mark and the cell of the glyph page it draws: U+E306, U+E313, U+E314, U+E30D and U+E30E.
CELLS = {"a": (6, 0), "b": (3, 1), "c": (4, 1), "d": (13, 0), "e": (14, 0)}
# The right-hand word holds 16 bytes, so a gang name of 18 letters is cut to 14 and "..".
CUT = {"Iron Row Mining Co": "Iron Row Minin.."}
ROW = 344

def named(node):
    return {k.split("@")[0]: (k, v) for c in node["controls"] for k, v in c.items()}

def bound(node, target):
    return next(b["source_property_name"] for b in node["bindings"] if b.get("target_property_name") == target)

def room(node, whole):
    expr = node["size"][0]
    total, sign = 0.0, 1
    for term in re.findall(r"[+-]|[0-9.]+%|[0-9.]+", str(expr)):
        if term in "+-":
            sign = 1 if term == "+" else -1
        else:
            total += sign * (float(term[:-1]) * whole / 100 if term.endswith("%") else float(term))
    return total

try:
    # The title is the menu's alone and its tag reads the words.
    env = {"#title_text": samples["title"]}
    who = sorted(n for n in ("riftal_auction", "riftal_runes", "riftal_gang", "riftal_price", "riftal_menu", "riftal_map") if shows(n, doc[n], env))
    if who != ["riftal_menu"]:
        bad.append("the title %r is claimed by %s, not riftal_menu" % (samples["title"], who))
    menu = named(doc["riftal_menu"])
    tag = menu["tag_1"][1]
    if not shows("tag_1", tag, env):
        bad.append("the menu's tag is not shown for its title")
    words = read(bound(named(tag)["text"][1], "#title_shown"), env)
    if words != "Prison Menu":
        bad.append("the menu's tag reads %r, not Prison Menu" % words)
    pit = named(tag)["icon"][1]
    if pit["uv"] != [3 * 16, 3] or pit["size"] != [18, 18]:
        bad.append("the menu's tag draws %s at %s, not the pit, cell 3, 0, at 18 x 18" % (pit["uv"], pit["size"]))

    content = named(doc["riftal_menu_content"])
    for code, (col, row) in sorted(CELLS.items()):
        icon = content["icon_" + code][1]
        if icon["uv"] != [col * 16, row * 16 + 3] or icon["uv_size"] != [9, 9] or icon["size"] != [18, 18] or icon["offset"] != [9, 9]:
            bad.append("the icon of mark %s is %s at %s, %s at %s, not cell %d, %d at 18 x 18 at 9, 9" % (code, icon["uv"], icon["offset"], icon["size"], icon["uv_size"], col, row))
    if sorted(k for k in content if k.startswith("icon_")) != ["icon_" + c for c in sorted(CELLS)]:
        bad.append("the menu has icons %s, not one for each of %s" % (sorted(k for k in content if k.startswith("icon_")), sorted(CELLS)))

    def drawn(text):
        env = {"#form_button_text": text}
        return {name: shows(k, v, env) for name, (k, v) in content.items()}

    def said(name, text):
        return read(bound(content[name][1], "#" + {"name": "nm", "small": "sm", "right": "rt", "news": "rt"}[name]), {"#form_button_text": text})

    cell_key = "riftal_menu_cell"
    seen = {code: 0 for code in CELLS}
    for row in samples["rows"]:
        env = {"#form_button_text": row["text"]}
        what = "%s row with %r" % (row["name"], row["right"])
        if not shows(cell_key, doc[cell_key], env):
            bad.append("the %s is not drawn as a row" % what)
        on = drawn(row["text"])
        icons = sorted(n[5:] for n, v in on.items() if n.startswith("icon_") and v)
        if icons != [row["icon"]]:
            bad.append("the %s shows the icons %s, not %s" % (what, icons, [row["icon"]]))
        seen[row["icon"]] += 1
        shown = CUT.get(row["right"], row["right"])
        for name, want in (("name", row["name"]), ("small", row["small"]), ("right", shown)):
            got = said(name, row["text"])
            if got != "\u00a7r" + want:
                bad.append("the %s reads its %s as %r, not %r" % (what, name, got, "\u00a7r" + want))
        quiet, news = on["right"], on["news"]
        if (quiet, news) != (not row["news"], row["news"]):
            bad.append("the %s shows its right-hand word in Ash: %s, in white: %s, where news is %s" % (what, quiet, news, row["news"]))
    for code, count in sorted(seen.items()):
        if not count:
            bad.append("no sample row carries the icon mark %s" % code)

    # A word in white is the name's colour and one in Ash is the small line's.
    if content["news"][1]["color"] != content["name"][1]["color"] or content["right"][1]["color"] != content["small"][1]["color"]:
        bad.append("news is not drawn in the name's colour, or the quiet word not in the small line's")
    if content["news"][1]["color"] == content["right"][1]["color"]:
        bad.append("news and a quiet word are the same colour")

    # The smallest window, 376 x 250, gives a panel of 368 and a row of 344. Every word is inside its label,
    # the right-hand word ends 8 before the row's end, and the small line and it are 1 or more apart.
    for key, left in (("name", 36), ("small", 36)):
        box = content[key][1]
        if box["offset"][0] != left or room(box, ROW) != ROW - 44:
            bad.append("the %s label is at %s and %s wide, not at %d and %d wide at a row of %d" % (key, box["offset"][0], room(box, ROW), left, ROW - 44, ROW))
    for key in ("right", "news"):
        box = content[key][1]
        gap = ROW - (box["offset"][0] + room(box, ROW))
        if gap != 8 or box["text_alignment"] != "right":
            bad.append("the %s label ends %d from the row's end and is aligned %s, not 8 and right" % (key, gap, box["text_alignment"]))
    for row in samples["rows"]:
        name, small, right = row["name"], row["small"], CUT.get(row["right"], row["right"])
        if 36 + width(name) > ROW - 8 or 36 + width(small) > ROW - 8:
            bad.append("at a row of %d the name or small line of %s is wider than the row" % (ROW, name))
        if right and 36 + width(small) + 1 > ROW - 8 - width(right):
            bad.append("at a row of %d the small line %r ends at %d and the word %r starts at %d" % (ROW, small, 36 + width(small), right, ROW - 8 - width(right)))
    widest_small = max(width(r["small"]) for r in samples["rows"])
    widest_right = max(width(CUT.get(r["right"], r["right"])) for r in samples["rows"])
    if 36 + widest_small + 1 > ROW - 8 - widest_right:
        bad.append("the widest small line and the widest right-hand word meet at a row of %d" % ROW)

    # A menu whose owner is off sends one row fewer: each icon follows its mark and the rest close up.
    first = {}
    for row in samples["rows"]:
        first.setdefault(row["icon"], row)
    sent = [first[c] for c in "abde"]
    for place, row in enumerate(sent):
        icons = sorted(n[5:] for n, v in drawn(row["text"]).items() if n.startswith("icon_") and v)
        if icons != [row["icon"]]:
            bad.append("with the plot row missing, row %d shows the icons %s, not %s" % (place, icons, [row["icon"]]))
    stack = menu["rows"][1]
    if "factory" not in stack or stack["orientation"] != "vertical" or doc[cell_key]["size"][1] != 38:
        bad.append("the rows are not a stack that closes up where a row is missing")
except (KeyError, StopIteration, IndexError, ValueError, TypeError) as err:
    bad.append("the Prison Menu cannot be drawn from the pack: %s %s" % (type(err).__name__, err))
print("; ".join(bad) if bad else "ok %d sample rows" % len(samples["rows"]))
PY
}


MAP_SAMPLES_JSON="$DIR/screens-pack/map-samples.json"
# Draws the plot map's title, body and 25 squares as riftal-game writes them (screens-pack/map-samples.json)
# through the pack's own tests and cuts: the field table lib prints against fields.json, which screen claims the
# title, which picture each square shows and where, the word "you", and the words the box and its button read out
# of each square's text against the bytes lib wrote.
# $1 pack, $2 samples file (the committed one by default). Prints ok, or what is wrong.
map_check() {
"$py" -I - "$1" "${2:-$MAP_SAMPLES_JSON}" "$FIELDS_JSON" "$VISIBLE_PY" <<'PY' 2>&1 || true
import importlib.util, json, re, sys, zipfile
sys.dont_write_bytecode = True
doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/server_form.json"))
samples = json.load(open(sys.argv[2]))
fields = json.load(open(sys.argv[3]))
spec = importlib.util.spec_from_file_location("visible", sys.argv[4])
vis = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vis)
read, shows = vis.make(doc)
bad = []
MARK = "\u00a7r\u00a7%s\u00a7r"

def named(node):
    return {k.split("@")[0]: (k, v) for c in node["controls"] for k, v in c.items()}

def bound(node, target):
    return next(b["source_property_name"] for b in node["bindings"] if b.get("target_property_name") == target)

try:
    # The field table lib prints is the gang row's in fields.json: the same bytes, widths and leads.
    lib = [line.split() for line in samples["fields"].split("\n")]
    pack = fields["gang_fields"]
    if lib[-1] != ["marks", str(fields["gang_header_bytes"])] or len(lib) - 1 != len(pack):
        bad.append("lib's field table has %d fields and marks at %s, not %d and %d" % (len(lib) - 1, lib[-1][-1], len(pack), fields["gang_header_bytes"]))
    else:
        for (lead, start, width), f in zip(lib, pack):
            lead_ok = lead == f["letter"] if "letter" in f else (lead == "0") == (f["mark"] == "0")
            if (int(start), int(width)) != (f["start"], f["bytes"]) or not lead_ok:
                bad.append("lib's field %s is %s bytes from %s, and the pack's %s is %d from %d" % (lead, width, start, f["name"], f["bytes"], f["start"]))
    span = {f["name"]: (f["start"], f["end"]) for f in pack}

    env = {"#title_text": samples["title"]}
    who = sorted(n for n in ("riftal_auction", "riftal_runes", "riftal_gang", "riftal_price", "riftal_menu", "riftal_map") if shows(n, doc[n], env))
    if who != ["riftal_map"]:
        bad.append("the title %r is claimed by %s, not riftal_map" % (samples["title"], who))
    plot = named(doc["riftal_map"])
    tag = plot["tag_c"][1]
    if not shows("tag_c", tag, env) or read(bound(named(tag)["text"][1], "#title_shown"), env) != "Plot":
        bad.append("the map's tag is not shown for its title or does not read Plot")

    # The body is the coin and balance, two empty lines, then the hint in rows of its own: one to four rows,
    # none empty, none over 20 letters, each within the hint box's 124 by the pack's width model, and the
    # rows together within the box's 70 high. Any other body is refused.
    NARROW = {**{c: 2 for c in "i!.,:;|"}, **{c: 3 for c in "'l`"}, **{c: 4 for c in " tI[](){}*"}, **{c: 5 for c in '"fk<>'}, "@": 7, "~": 7}
    lines = samples["body"].split("\n")
    hint = lines[3:]
    if len(lines) < 4 or lines[1] or lines[2] or not lines[0].startswith("\ue300") or not 1 <= len(hint) <= 4 or not all(hint):
        bad.append("the body is not the coin and balance, two empty lines and one to four hint rows: %r" % samples["body"])
    for row in hint:
        wide = sum(NARROW.get(c, 6) for c in row)
        if len(row) > 20 or wide > 124:
            bad.append("the hint row %r is %d letters and %d wide, over 20 letters or the box's 124" % (row, len(row), wide))
    if len(hint) * 10 > 70:
        bad.append("the hint's %d rows are %d high, over the box's 70" % (len(hint), len(hint) * 10))

    squares = samples["squares"]
    if len(squares) != fields["map_squares"]:
        bad.append("lib writes %d squares, not %d" % (len(squares), fields["map_squares"]))
    content = named(doc["riftal_map_content"])
    body = named(doc["riftal_gang_body"])
    word = named(content["you"][1])["word"][1]
    act_words = named(named(doc["riftal_gang_act_content"])["row"][1])["word"][1]
    reason_words = body["reason"][1]["controls"][0]["words"]
    box_text = named(body["text_bare"][1])["lines"][1]
    make = named(doc["riftal_make"]) if "riftal_make" in doc else None
    tail_re = re.compile(re.escape(MARK % "1") + "(" + "|".join(re.escape(MARK % m) for m in "47c") + ")?("
                         + "|".join(re.escape(MARK % m) for m in "abe") + ")(" + re.escape(MARK % "f") + ")?")
    seen = {"kinds": set(), "buttons": set(), "here": 0}

    def said(text, name, tag):
        a, b = span[name]
        return "\u00a7r" + text.encode()[a:b].decode().replace("~", "").replace(MARK % tag, "")

    def after_letter(text, name):
        a, b = span[name]
        return "\u00a7r" + text.encode()[a + 1:b].decode(errors="ignore").replace("~", "")

    for i, text in enumerate(squares):
        env = {"#form_button_text": text}
        m = tail_re.fullmatch(text.encode()[fields["gang_header_bytes"]:].decode())
        if not m:
            bad.append("the marks of square %d after its header are %r, not the row mark, a button mark, a kind and the stood mark" % (i, text.encode()[fields["gang_header_bytes"]:].decode()))
            continue
        button, kind, here = (m.group(1) or "")[3:4] if m.group(1) else "", m.group(2)[3:4], bool(m.group(3))
        seen["kinds"].add(kind)
        seen["buttons"].add(button)
        seen["here"] += here
        if not shows("riftal_map_pick@common.toggle", doc["riftal_map_pick@common.toggle"], env):
            bad.append("square %d is not drawn as a toggle" % i)
        if make is not None and shows("riftal_make", doc["riftal_make"], env):
            bad.append("the make button is drawn for square %d" % i)
        want = {"grass": kind == "a", "plus": kind == "b" and not here, "plus_here": kind == "b" and here, "you": here}
        got = {n: shows(*content[n], env) for n in want}
        if got != want:
            bad.append("square %d draws %s, not %s" % (i, sorted(n for n, on in got.items() if on), sorted(n for n, on in want.items() if on)))
        if here and read(bound(word, "#rt"), env) != said(text, "right", "9"):
            bad.append("square %d reads its word as %r, not %r" % (i, read(bound(word, "#rt"), env), said(text, "right", "9")))
        shown = {n: shows(*body[n], env) for n in ("act", "dark", "reason", "short_row", "text_item", "text_bare")}
        want = {"act": button == "4", "dark": False, "reason": button == "c", "short_row": button == "7", "text_item": False, "text_bare": True}
        if shown != want:
            bad.append("the box of square %d shows %s, not %s" % (i, sorted(n for n, on in shown.items() if on), sorted(n for n, on in want.items() if on)))
        if read(bound(box_text, "#r"), env) != said(text, "text", "0"):
            bad.append("the box of square %d reads %r, not %r" % (i, read(bound(box_text, "#r"), env), said(text, "text", "0")))
        if button == "4" and read(bound(act_words, "#w"), env) != said(text, "act", "9"):
            bad.append("the gold button of square %d reads %r, not %r" % (i, read(bound(act_words, "#w"), env), said(text, "act", "9")))
        if button == "c" and read(bound(reason_words, "#why"), env) != said(text, "act", "9"):
            bad.append("the reason of square %d reads %r, not %r" % (i, read(bound(reason_words, "#why"), env), said(text, "act", "9")))
        if button == "7":
            caption = read(bound(body["short_row"][1]["controls"][0]["word"], "#k"), env)
            amount = read(bound(body["short_row"][1]["controls"][2]["amount"], "#v"), env)
            if (caption, amount) != (after_letter(text, "cap4"), after_letter(text, "val4")):
                bad.append("the shortfall of square %d reads %r and %r, not %r and %r" % (i, caption, amount, after_letter(text, "cap4"), after_letter(text, "val4")))
    # The 26th button follows the squares when the viewer may make a shop chest: its row text, mark g, then 4 for the gold
    # button or c for the reason in its place. Its words are read back whole, as the pack draws them in 112.
    if make is None or "make" not in named(doc["riftal_map"]):
        bad.append("the map draws no Make a shop chest button")
    else:
        for key, gold, words in (("make", True, samples["make_label"]), ("make_refused", False, samples["make_reason"])):
            text = samples[key]
            env = {"#form_button_text": text}
            tail = text.encode()[fields["gang_header_bytes"]:].decode()
            if tail != (MARK % "g") + (MARK % ("4" if gold else "c")):
                bad.append("the marks of the %s button after its header are %r, not g and %s" % (key, tail, "4" if gold else "c"))
            got = {"button": shows("riftal_make", doc["riftal_make"], env), "act": shows(*make["act"], env), "reason": shows(*make["reason"], env)}
            want = {"button": True, "act": gold, "reason": not gold}
            if got != want:
                bad.append("the %s button draws %s, not %s" % (key, sorted(n for n, on in got.items() if on), sorted(n for n, on in want.items() if on)))
            reads = read(bound(act_words if gold else reason_words, "#w" if gold else "#why"), env)
            if reads != said(text, "act", "9") or reads.replace("\n", " ") != "\u00a7r" + words:
                bad.append("the %s button reads %r, not the whole %r" % (key, reads, words))
        wide = sum(NARROW.get(c, 6) for c in samples["make_label"])
        if wide > 112:
            bad.append("the words %r are %d wide, over the button's 112" % (samples["make_label"], wide))
    # A can-add square the viewer stands on is not among lib's samples, so it is made from one: the same text and mark f.
    plain = next((t for t in squares if MARK % "b" in t and MARK % "f" not in t), None)
    if plain is not None:
        env = {"#form_button_text": plain + MARK % "f"}
        got = {n: shows(*content[n], env) for n in ("plus", "plus_here", "you")}
        if got != {"plus": False, "plus_here": True, "you": True}:
            bad.append("a can-add square with the stood mark draws %s, not the lifted plus and the word you" % sorted(n for n, on in got.items() if on))
    if seen["kinds"] != {"a", "b", "e"} or seen["buttons"] != {"", "4", "7", "c"} or not seen["here"]:
        bad.append("the samples show the kinds %s, the button places %s and %d stood squares, not every kind, every place and one stood" % (sorted(seen["kinds"]), sorted(seen["buttons"]), seen["here"]))
except (KeyError, StopIteration, IndexError, ValueError, TypeError) as err:
    bad.append("the plot map cannot be drawn from the pack: %s %s" % (type(err).__name__, err))
print("; ".join(bad) if bad else "ok %d squares" % len(samples["squares"]))
PY
}


# A shop chest's page for its owner holds the stack in the hand, or a hint in the body's third line where there is
# none to show; a buyer's page sends neither and its box says the page's own hint. $1 the pack, $2 the price samples.
# Prints ok, or the faults found.
chest_check() {
"$py" -I - "$1" "${2:-$SAMPLES_JSON}" "$FIELDS_JSON" "$VISIBLE_PY" <<'PY' 2>&1 || true
import importlib.util, json, re, sys, zipfile
sys.dont_write_bytecode = True
doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/server_form.json"))
samples = json.load(open(sys.argv[2]))
fields = json.load(open(sys.argv[3]))
spec = importlib.util.spec_from_file_location("visible", sys.argv[4])
vis = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vis)
read, shows = vis.make(doc)
bad = []
MARK = "\u00a7r\u00a7%s\u00a7r"
NARROW = {**{c: 2 for c in "i!.,:;|"}, **{c: 3 for c in "'l`"}, **{c: 4 for c in " tI[](){}*"}, **{c: 5 for c in '"fk<>'}, "@": 7, "~": 7}

def named(node):
    return {k.split("@")[0]: (k, v) for c in node["controls"] for k, v in c.items()}

def bound(node, target):
    return next(b["source_property_name"] for b in node["bindings"] if b.get("target_property_name") == target)

def num(expr, whole):
    if isinstance(expr, (int, float)):
        return float(expr)
    total, sign = 0.0, 1
    for term in re.findall(r"[+-]|[0-9.]+%|[0-9.]+", expr):
        if term in "+-":
            sign = 1 if term == "+" else -1
        else:
            total += sign * (float(term[:-1]) * whole / 100 if term.endswith("%") else float(term))
    return total

def width(text):
    return sum(NARROW.get(c, 6) for c in text)

def rows_of(text, wide):
    out, line = [], ""
    for word in text.split(" "):
        trial = word if not line else line + " " + word
        if line and width(trial) > wide:
            out.append(line)
            line = word
        else:
            line = trial
    return out + [line]

try:
    auction = named(doc["riftal_auction"])
    price = named(doc["riftal_price"])
    body = named(doc["riftal_hand_body"])
    shop = {h["who"]: h for h in samples["shop_heads"]}
    if set(shop) != {"buyer", "hold", "full"}:
        bad.append("the samples hold the shop chest pages %s, not a buyer's, a hold and a full" % sorted(shop))

    # The stack in the hand is drawn under the shop chest's title, under the boxes, which take the taps of what lies beneath.
    for who, head in sorted(shop.items()):
        if not shows(*auction["hand"], {"#title_text": head["title"]}):
            bad.append("the stack in the hand is not drawn on a shop chest page")
            break
    hand, boxes = auction["hand"][1], auction["shop_details"][1]
    if hand.get("layer", 0) >= boxes.get("layer", 0):
        bad.append("the stack in the hand is not under the boxes of a shop chest page, so it is shown while a tile is chosen")
    for key, entry in ((k, e) for c in boxes["controls"] for k, e in c.items()):
        if not key.endswith("@server_form.riftal_box"):
            bad.append("the shop chest box %s is not riftal_box, which holds the blocker under the stack in the hand" % key.split("@")[0])
            break
    if [k for e in doc["riftal_box"]["controls"] for k in e][:1] != ["blocker"]:
        bad.append("the box of a shop chest's tile holds no blocker under its body")

    # The hand's own texts: the gold button or the reason, read back whole, and nothing else draws the hand.
    act_words = named(named(doc["riftal_gang_act_content"])["row"][1])["word"][1]
    reason_words = body["reason"][1]["controls"][0]["words"]
    header = fields["gang_header_bytes"]
    span = {f["name"]: (f["start"], f["end"]) for f in fields["gang_fields"]}
    for key, gold, words in (("hand_here", True, "Sell this here"), ("hand_full", False, "This chest is full.")):
        text = samples[key]
        env = {"#form_button_text": text}
        tail = text.encode()[header:].decode()
        if not re.fullmatch(re.escape(MARK % "g") + "(" + re.escape(MARK % "6") + ")?" + re.escape(MARK % ("4" if gold else "c")), tail):
            bad.append("the marks of %s after its header are %r, not the hand mark, the item mark and %s" % (key, tail, "the gold mark" if gold else "the reason mark"))
        if not shows("riftal_hand", doc["riftal_hand"], env):
            bad.append("%s is not drawn as the stack in the hand" % key)
        got = {n: shows(*body[n], env) for n in ("act", "reason", "text_item")}
        want = {"act": gold, "reason": not gold, "text_item": True}
        if got != want:
            bad.append("%s draws %s, not %s" % (key, sorted(n for n, on in got.items() if on), sorted(n for n, on in want.items() if on)))
        a, b = span["act"]
        said = "\u00a7r" + text.encode()[a:b].decode().replace("~", "").replace(MARK % "9", "")
        reads = read(bound(act_words if gold else reason_words, "#w" if gold else "#why"), env)
        if reads != said or reads != "\u00a7r" + words:
            bad.append("%s reads %r, not the whole %r" % (key, reads, words))
    if width("Sell this here") > 112:
        bad.append("\"Sell this here\" is wider than the button's 112")
    for label, text in [("a shop chest tile", t) for t in samples["shop_tiles"]] + [("a price row", samples["price_rows"][0]), ("a gang row", samples["tile_gang"]),
                                                                              ("Go back", samples["back"]), ("a tab", samples["tab"])]:
        if shows("riftal_hand", doc["riftal_hand"], {"#form_button_text": text}):
            bad.append("the stack in the hand is drawn for %s" % label)

    # The third line of the body is the owner's hint. It starts at row 3, so a buyer's two rows draw nothing, and it
    # stands in the place of the page's own hint and clear of the button place.
    node = auction["shop_hint"][1]
    inner = node["controls"][0]["line"]
    first = int(-inner["offset"][1] / 10) + 1
    for who, head in sorted(shop.items()):
        if not shows("line", inner, {"#title_text": head["title"]}):
            bad.append("the hint is not drawn on a shop chest page")
            break
    for title in ("\u00a7r\u00a72\u00a7rAuction house", "\u00a7r\u00a73\u00a7rAuction house", "\u00a7r\u00a77\u00a7rAuction house"):
        if shows("line", inner, {"#title_text": title}):
            bad.append("the shop chest's hint is drawn on a page that is not a shop chest's")
    top, high = num(node["offset"][1], 224), num(node["size"][1], 224)
    above = num(auction["empty_shop"][1]["offset"][1], 224)
    act = body["act"][1]
    act_top = num(hand["offset"][1], 224) + num(act["offset"][1], num(hand["size"][1], 224))
    if top != above:
        bad.append("the shop chest's hint stands at %d, not in the place of the page's own hint, at %d" % (top, above))
    if top + high > act_top - 4:
        bad.append("the shop chest's hint ends at %d and overlaps the button place, which starts at %d" % (top + high, act_top))
    # The owner's hint is said in place of the page's own, so the box shows one text: the page's own is drawn for a
    # buyer's body and for no body that has a third line, and the listings page's own hint is never drawn here.
    for who, head in sorted(shop.items()):
        env = {"#title_text": head["title"], "#form_text": head["body"]}
        own = shows(*auction["empty_shop"], env)
        if own != (who == "buyer"):
            bad.append("the page's own hint is %s on the %s shop chest page" % ("drawn with the owner's" if own else "not drawn for a buyer's body", who) if own
                       else "a buyer's shop chest page does not say the page's own hint")
        if shows(*auction["empty_listing"], env):
            bad.append("the listings page's own hint is drawn on the %s shop chest page" % who)
    for who, head in sorted(shop.items()):
        lines = head["body"].split("\n")
        if len(lines) < 2 or not all(width(l) <= 124 for l in lines[:2]):
            bad.append("the body of the %s shop chest page does not start with two rows of its own" % who)
            continue
        drawn = [l for l in lines[first - 1:] if l]
        if first <= 2 and len(lines) >= first:
            bad.append("a %s shop chest page draws its row %d, %r, as a hint" % (who, first, lines[first - 1]))
            continue
        if who == "buyer":
            if drawn:
                bad.append("a buyer's shop chest page draws %r as a hint" % drawn)
            continue
        rows = sum(len(rows_of(l, 124)) for l in drawn)
        if not drawn or rows * 10 > high:
            bad.append("the hint of the %s shop chest page is %d rows, %d high, over the box's %d" % (who, rows, rows * 10, high))

    # The price page's hint where it is opened from a shop chest: each row within the box's 124, all of it within its 70.
    hint = price["hint"][1]["controls"][0]["line"]
    start = int(-hint["offset"][1] / 10) + 1
    room = num(price["hint"][1]["size"][1], 224)
    for head in samples["chest_price_heads"]:
        if not shows("riftal_price", doc["riftal_price"], {"#title_text": head["title"]}):
            bad.append("a price page opened from a shop chest is not drawn as the price page")
        lines = head["body"].split("\n")
        text = " ".join(lines[start - 1:])
        rows = rows_of(text, 124)
        if any(width(r) > 124 for r in rows) or len(rows) * 10 > room:
            bad.append("the price page's hint %r is %d rows, %d high, over the box's %d" % (text, len(rows), len(rows) * 10, room))
except (KeyError, StopIteration, IndexError, ValueError, TypeError) as err:
    bad.append("the shop chest page cannot be drawn from the pack: %s %s" % (type(err).__name__, err))
print("; ".join(bad) if bad else "ok %d texts" % (len(samples["shop_heads"]) + len(samples["shop_tiles"]) + len(samples["chest_price_heads"]) + 2))
PY
}


ui="$(ui_check "$SRC/riftal_items_RP.mcpack" "$SHIPPED_UI_EXTRA")"
case "$ui" in
  "ok "*) pass "the ui overrides of riftal_items_RP.mcpack are the listed files, hide the score column and resolve every riftal texture (${ui#ok })" ;;
  *) fail "riftal_items_RP.mcpack ui overrides: $ui" ;;
esac

price="$(price_check "$SRC/riftal_items_RP.mcpack")"
case "$price" in
  "ok "*) pass "the price page, the count pages and the stack in the hand draw from the texts riftal-game writes, and each title mark is claimed by one screen (${price#ok })" ;;
  *) fail "riftal_items_RP.mcpack price page: $price" ;;
esac

chest="$(chest_check "$SRC/riftal_items_RP.mcpack")"
case "$chest" in
  "ok "*) pass "a shop chest's page draws the stack in the hand and the owner's hint from the texts riftal-game writes, and a buyer's page keeps the page's own hint (${chest#ok })" ;;
  *) fail "riftal_items_RP.mcpack shop chest page: $chest" ;;
esac

click="$(click_check "$SRC/riftal_items_RP.mcpack")"
case "$click" in
  "ok "*) pass "every control that sends button.form_button_click carries the form's collection_details binding or is a child of a fixed collection_index (${click#ok })" ;;
  *) fail "riftal_items_RP.mcpack form buttons: $click" ;;
esac

menu="$(menu_check "$SRC/riftal_items_RP.mcpack")"
case "$menu" in
  "ok "*) pass "the Prison Menu draws from the rows riftal-game writes: one icon by mark, news in white, the words cut out of each field and the longest of them clear of each other at 376 x 250 (${menu#ok })" ;;
  *) fail "riftal_items_RP.mcpack Prison Menu: $menu" ;;
esac

plotmap="$(map_check "$SRC/riftal_items_RP.mcpack")"
case "$plotmap" in
  "ok "*) pass "the plot map draws from the squares riftal-game writes: lib's field table is the gang row's, one picture by kind, the word you on the stood square, and the box, button and reason read back the words lib wrote (${plotmap#ok })" ;;
  *) fail "riftal_items_RP.mcpack plot map: $plotmap" ;;
esac

# The form screens of the items pack are what images/screens-pack/build.py makes
# from the pack's own version: it is run on a copy and every member is compared.
# A png is compared by its header, palette and decoded pixels, since the bytes of
# a deflate stream are the zlib's to choose.
# $1 pack, $2 the build switch to pass, the shipped pack's own when left out.
# Prints ok, or the first member that differs.
rebuild_check() {
  local copy="$work/rebuild.mcpack" version flag="${2-$SHIPPED_FLAG}"
  cp "$1" "$copy"
  version="$("$py" -I -c 'import json, sys, zipfile; print(".".join(str(n) for n in json.loads(zipfile.ZipFile(sys.argv[1]).read("manifest.json"))["header"]["version"]))' "$copy")"
  "$py" -I "$DIR/screens-pack/build.py" "$copy" "$version" ${flag:+"$flag"} >/dev/null
  "$py" -I - "$1" "$copy" <<'PY' 2>&1 || true
import struct, sys, zipfile, zlib
have, made = (zipfile.ZipFile(p) for p in sys.argv[1:3])

def png(data):
    parts, at, pixels = [], 8, b""
    while at < len(data):
        size = struct.unpack(">I", data[at:at + 4])[0]
        kind, body = data[at + 4:at + 8], data[at + 8:at + 8 + size]
        if kind == b"IDAT":
            pixels += body
        else:
            parts.append((kind, body))
        at += 12 + size
    return parts, zlib.decompress(pixels)

bad = []
for name in sorted(set(have.namelist()) | set(made.namelist())):
    if name not in have.namelist():
        bad.append("missing: " + name)
    elif name not in made.namelist():
        bad.append("extra: " + name)
    else:
        a, b = have.read(name), made.read(name)
        if (png(a) if name.endswith(".png") else a) != (png(b) if name.endswith(".png") else b):
            bad.append("differs: " + name)
print("; ".join(bad[:3]) if bad else "ok %d members" % len(have.namelist()))
PY
}

rebuilt="$(rebuild_check "$SRC/riftal_items_RP.mcpack")"
case "$rebuilt" in
  "ok "*) pass "riftal_items_RP.mcpack is what images/screens-pack/build.py makes at its own version with the chat key switch $CHAT_KEY (${rebuilt#ok })" ;;
  *) fail "riftal_items_RP.mcpack differs from images/screens-pack/build.py: $rebuilt" ;;
esac

# The Prison Menu key's build switch. The shipped pack holds the key's files exactly when
# CHAT_KEY is on; with the switch on, build.py writes a second pack to a path of
# its own at a higher version, and that pack differs from the switched-off build
# by the key's six members and the version alone, within CHAT_GROWTH bytes.
# $1 pack, $2 on or off. Prints ok, or what is wrong.
chat_key_check() {
"$py" -I - "$1" "$2" <<'PY' 2>&1 || true
import json, struct, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
on = sys.argv[2] == "on"
art = {"textures/ui/riftal_chat_key.png": (12, 12), "textures/ui/riftal_chat_key_down.png": (12, 12)}
slices = ("textures/ui/riftal_chat_key.json", "textures/ui/riftal_chat_key_down.json")
bad = []
for n in sorted(list(art) + list(slices) + ["ui/chat_screen.json", "ui/host_options_screen.json"]):
    if not on and n in names:
        bad.append("%s is in the pack while the switch is off" % n)
    if on and n not in names:
        bad.append("%s is missing while the switch is on" % n)
if on:
    for n, want in art.items():
        if n in names:
            head = z.read(n)[:24]
            got = struct.unpack(">II", head[16:24]) if head[1:4] == b"PNG" else None
            if got != want:
                bad.append("%s is %s, not %dx%d" % (n, "not a png" if got is None else "%dx%d" % got, want[0], want[1]))
    for n in slices:
        if n in names and json.loads(z.read(n)) != {"nineslice_size": 3, "base_size": [12, 12]}:
            bad.append("%s is not a nineslice of 3 over 12 x 12" % n)
print("; ".join(bad) if bad else "ok " + sys.argv[2])
PY
}

# $1 the pack built with the switch off, $2 the pack built with it on. Prints ok
# and the growth, or what is wrong.
chat_diff_check() {
"$py" -I - "$1" "$2" "$CHAT_GROWTH" <<'PY' 2>&1 || true
import json, os, sys, zipfile
off, on = (zipfile.ZipFile(p) for p in sys.argv[1:3])
grow = os.path.getsize(sys.argv[2]) - os.path.getsize(sys.argv[1])
have, made = set(off.namelist()), set(on.namelist())
want = {"textures/ui/riftal_chat_key.png", "textures/ui/riftal_chat_key.json", "textures/ui/riftal_chat_key_down.png",
        "textures/ui/riftal_chat_key_down.json", "ui/chat_screen.json", "ui/host_options_screen.json"}
bad = []
if made - have != want:
    bad.append("the switch adds %s, not %s" % (sorted(made - have), sorted(want)))
if have - made:
    bad.append("the switch drops %s" % sorted(have - made))
changed = sorted(n for n in have & made if off.read(n) != on.read(n))
if changed != ["manifest.json"]:
    bad.append("the switch changes %s, not the manifest alone" % changed)
if json.loads(on.read("manifest.json"))["header"]["version"] <= json.loads(off.read("manifest.json"))["header"]["version"]:
    bad.append("the version of the switched-on pack is not above the switched-off one")
if grow > int(sys.argv[3]):
    bad.append("the switch grows the pack by %d bytes, over %s" % (grow, sys.argv[3]))
print("; ".join(bad) if bad else "ok %d bytes" % grow)
PY
}

shipped_version="$("$py" -I -c 'import json, sys, zipfile; print(".".join(str(n) for n in json.loads(zipfile.ZipFile(sys.argv[1]).read("manifest.json"))["header"]["version"]))' "$SRC/riftal_items_RP.mcpack")"
chat_off="$work/chat-off.mcpack"
chat_on="$work/chat-on.mcpack"
chat_on_again="$work/chat-on-again.mcpack"
chat_back="$work/chat-back.mcpack"
before="$(sha256sum "$SRC/riftal_items_RP.mcpack" | cut -d' ' -f1)"
"$py" -I "$DIR/screens-pack/build.py" "$SRC/riftal_items_RP.mcpack" "$shipped_version" --out "$chat_off" >/dev/null
"$py" -I "$DIR/screens-pack/build.py" "$SRC/riftal_items_RP.mcpack" "$CHAT_TEST_VERSION" --chat-key --out "$chat_on" >/dev/null
"$py" -I "$DIR/screens-pack/build.py" "$SRC/riftal_items_RP.mcpack" "$CHAT_TEST_VERSION" --chat-key --out "$chat_on_again" >/dev/null
"$py" -I "$DIR/screens-pack/build.py" "$chat_on" "$shipped_version" --out "$chat_back" >/dev/null

out="$(chat_key_check "$SRC/riftal_items_RP.mcpack" "$CHAT_KEY")"
case "$out" in
  "ok "*) pass "riftal_items_RP.mcpack holds the Prison Menu key's textures, ui/chat_screen.json and ui/host_options_screen.json exactly when the switch is on, and it is $CHAT_KEY" ;;
  *) fail "riftal_items_RP.mcpack and the chat key switch: $out" ;;
esac
if [ "$before" = "$(sha256sum "$SRC/riftal_items_RP.mcpack" | cut -d' ' -f1)" ] \
    && [ "$(cat "$chat_on.sha256")" = "$(sha256sum "$chat_on" | cut -d' ' -f1)  chat-on.mcpack" ]; then
  pass "a build with --out leaves the committed pack as it was and writes the sha256 beside its own file"
else
  fail "a build with --out changed the committed pack or wrote a wrong sha256 beside its own file"
fi
out="$(chat_key_check "$chat_on" on)"
case "$out" in
  "ok "*) pass "the pack built with --chat-key holds the key's two textures, their two nineslice files, ui/chat_screen.json and ui/host_options_screen.json" ;;
  *) fail "the pack built with --chat-key: $out" ;;
esac
out="$(ui_check "$chat_on" "$CHAT_OVERRIDE")"
case "$out" in
  "ok "*) pass "ui/chat_screen.json of the pack built with --chat-key adds one 77 x 30 key at the top right that navigates, then sends, and empties the client's weather list (${out#ok })" ;;
  *) fail "ui/chat_screen.json of the pack built with --chat-key: $out" ;;
esac
out="$(chat_diff_check "$chat_off" "$chat_on")"
case "$out" in
  "ok "*) pass "the switch adds the key's six members, changes the manifest's version and nothing else, and grows the pack by ${out#ok }, within $CHAT_GROWTH" ;;
  *) fail "the chat key switch: $out" ;;
esac
if cmp -s "$chat_on" "$chat_on_again"; then
  pass "two builds with --chat-key are the same bytes"
else
  fail "two builds with --chat-key differ"
fi
if cmp -s "$chat_off" "$chat_back" && [ "$(chat_key_check "$chat_back" off)" = "ok off" ]; then
  pass "building the switched-on pack again without --chat-key gives the switched-off build byte for byte"
else
  fail "building the switched-on pack again without --chat-key does not give the switched-off build"
fi

# fields.json is what fields.py prints, so the sending side's tests and the pack
# read one table. $1 the file. Prints ok, or what differs.
fields_check() {
  if diff <("$py" -I "$DIR/screens-pack/fields.py") "$1" >/dev/null; then
    echo "ok $(wc -l <"$1" | tr -d ' ') lines"
  else
    echo "$(basename "$1") differs from what screens-pack/fields.py prints"
  fi
}

out="$(fields_check "$FIELDS_JSON")"
case "$out" in
  "ok "*) pass "fields.json is what screens-pack/fields.py prints (${out#ok })" ;;
  *) fail "$out" ;;
esac

# The logo is Bone and Lantern over the picture's sky, so it reads only while the
# shade over the picture keeps 3:1 against the brightest pixel behind the logo's
# box, at every screen shape from 4:3 to 24:9. The logo's box is 40% of the width
# wide and 10% of the width tall, 8% down; the picture is cropped to cover.
# $1 pack. Prints ok, or the worst contrast found.
logo_check() {
"$py" -I - "$1" "$DIR/check-icons.py" <<'PY' 2>&1 || true
import importlib.util, json, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)
z = zipfile.ZipFile(sys.argv[1])
width, height, rgba = ci.read_png(z.read("textures/ui/riftal_bg_pit.png"))
alpha = next(c["shade"]["alpha"] for c in json.loads(z.read("ui/server_form.json"))["riftal_welcome"]["controls"] if "shade" in c)
pit = (0x14, 0x12, 0x1A)

def light(rgb):
    lin = [c / 255 / 12.92 if c / 255 <= 0.04045 else ((c / 255 + 0.055) / 1.055) ** 2.4 for c in rgb]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]

foreground = min(light((0xE8, 0xE2, 0xD6)), light((0xFF, 0xC9, 0x3C)))
worst = 99
for shape in (4 / 3, 3 / 2, 16 / 10, 16 / 9, 2, 21 / 9, 24 / 9):
    scale = max(shape / width, 1 / height)
    left, top = (shape - width * scale) / 2, (1 - height * scale) / 2
    xs = range(max(0, int((0.3 * shape - left) / scale)), min(width, int((0.7 * shape - left) / scale) + 1))
    ys = range(max(0, int((0.08 - top) / scale)), min(height, int((0.08 + 0.1 * shape - top) / scale) + 1))
    bright = max(light([(1 - alpha) * rgba[(y * width + x) * 4 + k] + alpha * pit[k] for k in range(3)]) for x in xs for y in ys)
    worst = min(worst, (foreground + 0.05) / (bright + 0.05))
print("ok worst contrast %.2f" % worst if worst >= 3 else "the logo has contrast %.2f over the picture, under 3" % worst)
PY
}

logo="$(logo_check "$SRC/riftal_items_RP.mcpack")"
case "$logo" in
  "ok "*) pass "the logo of the welcome screen keeps 3:1 over the picture at every screen shape (${logo#ok })" ;;
  *) fail "the welcome logo: $logo" ;;
esac

# The icon check of images/check-icons.py: no two item icons alike, none blank,
# and every glyph inside rows 3-11 and columns 0-8 of its cell, with no
# exemption for a pack that means to repeat an icon.
icon_check="$work/icon-check.out"
if "$py" -I "$DIR/check-icons.py" "$SRC/riftal_items_RP.mcpack" >"$icon_check" 2>&1 && [ "$(cut -c1-3 "$icon_check")" = "ok:" ]; then
  pass "riftal_items_RP.mcpack passes the icon check ($(tr -d '\r' <"$icon_check"))"
else
  fail "riftal_items_RP.mcpack fails the icon check: $(cat "$icon_check")"
fi

# Generated packs that the icon check must refuse: one whose two icons are the
# same picture and one with a glyph pixel below its band. They prove the check
# can fail, so it cannot decay into one that passes everything.
fix="$work/fixtures"
mkdir -p "$fix"
"$py" -I - "$SRC/riftal_items_RP.mcpack" "$DIR/check-icons.py" "$fix" <<'PY'
import importlib.util, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)
src = zipfile.ZipFile(sys.argv[1])

def variant(path, replace):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as out:
        for info in src.infolist():
            out.writestr(info.filename, replace.get(info.filename, src.read(info.filename)))

blade = src.read("textures/items/riftal_rift_blade.png")
variant(sys.argv[3] + "/twin-icons.mcpack", {"textures/items/riftal_rift_shard.png": blade})
width, height, rgba = ci.read_png(src.read("font/glyph_E3.png"))
low = bytearray(rgba)
low[((12 * 256) + 0) * 4:((12 * 256) + 0) * 4 + 4] = b"\xff\xff\xff\xff"
variant(sys.argv[3] + "/low-glyph.mcpack", {"font/glyph_E3.png": ci.write_png(width, height, bytes(low))})
PY

for spec in "twin-icons.mcpack|riftal_rift_shard: identical to riftal_rift_blade|two item icons that are the same picture" \
            "low-glyph.mcpack|U+E300: drawn outside rows 3-11, columns 0-8|a glyph drawn below its band"; do
  IFS="|" read -r file want what <<<"$spec"
  if out="$("$py" -I "$DIR/check-icons.py" "$fix/$file" 2>&1)"; then
    fail "the icon check passed $what"
  elif grep -qF -- "$want" <<<"$out"; then
    pass "the icon check refuses $what, saying '$want'"
  else
    fail "the icon check refused $what without saying '$want': $out"
  fi
done

# The client draws a cloud wherever the cloud map's pixel is opaque, and the
# pit's layers 1 and 2 sit at cloud height. The map the items pack ships holds
# only the client's own clear-sky pixel, (255,255,255,1), everywhere.
# $1 pack. Prints ok, or what is wrong.
clouds_check() {
  "$py" -I - "$1" "$DIR/check-icons.py" <<'PY' 2>&1 || true
import importlib.util, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)
try:
    width, height, rgba = ci.read_png(zipfile.ZipFile(sys.argv[1]).read("textures/environment/clouds.png"))
except (KeyError, ValueError) as err:
    sys.exit("textures/environment/clouds.png is not an 8-bit RGBA png: %s" % err)
if (width, height) != (256, 256):
    sys.exit("clouds.png is %dx%d, not 256x256" % (width, height))
pixels = [bytes(rgba[i:i + 4]) for i in range(0, len(rgba), 4)]
off = sum(1 for p in pixels if p != b"\xff\xff\xff\x01")
print("%d pixels are not (255,255,255,1)" % off if off else "ok %d pixels" % len(pixels))
PY
}

# A custom block the server never registers makes the client log it as missing
# from the registry and warn on the loading screen. The server registers no
# custom block, so a blocks.json holds only vanilla names.
# $@ packs. Prints ok, or what is wrong.
blocks_check() {
  "$py" -I - "$@" <<'PY' 2>&1 || true
import json, sys, zipfile
bad = []
for path in sys.argv[1:]:
    z = zipfile.ZipFile(path)
    if "blocks.json" not in z.namelist():
        continue
    for key in json.loads(z.read("blocks.json")):
        if key != "format_version" and ":" in key and not key.startswith("minecraft:"):
            bad.append("%s blocks.json describes %s" % (path.rsplit("/", 1)[-1], key))
print("; ".join(bad) if bad else "ok %d packs" % len(sys.argv[1:]))
PY
}

# The pit's logo cube is the client entity bbstudio:riftal_cube. The client
# draws nothing for an entity whose geometry, texture, render controller or
# animation the pack lacks, and the server cannot see that it is missing.
# The studio's own copy of this pack is numbered 1.x, and a client keeps the copy
# it holds when the uuid and version match, so the served pack is 2.x or above.
# $1 pack. Prints ok, or what is wrong.
cube_check() {
  "$py" -I - "$1" <<'PY' 2>&1 || true
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
try:
    desc = json.loads(z.read("entity/riftal_cube.entity.json"))["minecraft:client_entity"]["description"]
except KeyError:
    sys.exit("entity/riftal_cube.entity.json is missing")
bad = []
if desc["identifier"] != "bbstudio:riftal_cube":
    bad.append("identifier is %s" % desc["identifier"])
if "spawn_egg" in desc:
    bad.append("it carries a spawn_egg")
if json.loads(z.read("manifest.json"))["header"]["version"][0] < 2:
    bad.append("the version is below 2.0.0")
if any("riftal_logo" in n for n in names):
    bad.append("riftal_logo files remain")
geometry, controllers, animations = set(), set(), set()
for n in names:
    if n.startswith("models/entity/") and n.endswith(".json"):
        geometry |= {g["description"]["identifier"] for g in json.loads(z.read(n)).get("minecraft:geometry", [])}
    elif n.startswith("render_controllers/"):
        controllers |= set(json.loads(z.read(n)).get("render_controllers", {}))
    elif n.startswith("animations/"):
        animations |= set(json.loads(z.read(n)).get("animations", {}))
for texture in desc["textures"].values():
    if texture + ".png" not in names:
        bad.append("texture %s.png is missing" % texture)
for geo in desc["geometry"].values():
    if geo not in geometry:
        bad.append("geometry %s is missing" % geo)
for controller in desc["render_controllers"]:
    if controller not in controllers:
        bad.append("render controller %s is missing" % controller)
for anim in desc["animations"].values():
    if anim not in animations:
        bad.append("animation %s is missing" % anim)
print("; ".join(bad) if bad else "ok %d animations" % len(desc["animations"]))
PY
}

# The effects pack's sounds: every definition names files the pack holds, every
# .ogg is named by a definition, and the pit's own ids are 2D ambient sounds, so
# a pass keeps its level while the player walks. The studio's own copy of the
# pack is numbered 1.x with the same uuid, so the served pack is 2.x or above.
# $1 pack. Prints ok, or what is wrong.
sounds_check() {
  "$py" -I - "$1" <<'PY' 2>&1 || true
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
defs = json.loads(z.read("sounds/sound_definitions.json"))["sound_definitions"]
pit = {
    "riftal.hum.top": 1, "riftal.hum.mid": 1, "riftal.hum.low": 1, "riftal.hum.cell": 1,
    "riftal.far.pick": 2, "riftal.far.chain": 2, "riftal.far.iron": 2,
    "riftal.far.groan": 2, "riftal.far.boom": 1, "riftal.far.stones": 2,
    "riftal.welcome.join": 1,
}
bad = []
if json.loads(z.read("manifest.json"))["header"]["version"][0] < 2:
    bad.append("the version is below 2.0.0")
used = set()
for key, entry in defs.items():
    if key.split(".")[1] in ("amb", "crowd", "machine"):
        bad.append("%s is a removed sound id" % key)
    for sound in entry["sounds"]:
        used.add(sound["name"] + ".ogg")
        if sound["name"] + ".ogg" not in names:
            bad.append("%s names %s.ogg, which the pack lacks" % (key, sound["name"]))
for key, count in pit.items():
    entry = defs.get(key)
    if entry is None:
        bad.append("%s is not defined" % key)
        continue
    if entry["category"] != "ambient" or any(s["is3D"] for s in entry["sounds"]):
        bad.append("%s is not a 2D ambient sound" % key)
    if len(entry["sounds"]) != count:
        bad.append("%s holds %d files, not %d" % (key, len(entry["sounds"]), count))
for n in sorted(names):
    if n.endswith(".ogg") and n not in used:
        bad.append("%s is named by no definition" % n)
print("; ".join(bad) if bad else "ok %d definitions, %d sounds" % (len(defs), len(used)))
PY
}

# The effects pack's place icon: the particle names a texture the pack holds,
# the texture is the 4-icon strip its uv reads (48 x 12, four 12 x 12 tiles),
# and every tile has opaque pixels, so no tile draws as an empty quad.
# $1 pack, $2 check-icons.py. Prints ok, or what is wrong.
icon_check() {
  "$py" -I - "$1" "$2" <<'PY' 2>&1 || true
import importlib.util, json, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)
z = zipfile.ZipFile(sys.argv[1])
try:
    effect = json.loads(z.read("particles/place_icon.particle.json"))["particle_effect"]
except KeyError:
    sys.exit("particles/place_icon.particle.json is missing")
bad = []
if effect["description"]["identifier"] != "riftal:place_icon":
    bad.append("identifier is %s" % effect["description"]["identifier"])
texture = effect["description"]["basic_render_parameters"]["texture"] + ".png"
if texture not in z.namelist():
    sys.exit("%s is missing" % texture)
width, height, rgba = ci.read_png(z.read(texture))
uv = effect["components"]["minecraft:particle_appearance_billboard"]["uv"]
if (width, height) != (uv["texture_width"], uv["texture_height"]) or (width, height) != (48, 12):
    bad.append("%s is %d x %d, not the 48 x 12 its uv reads" % (texture, width, height))
else:
    for tile in range(4):
        opaque = sum(1 for y in range(12) for x in range(12) if rgba[(y * width + tile * 12 + x) * 4 + 3])
        if opaque == 0:
            bad.append("icon %d is empty" % tile)
print("; ".join(bad) if bad else "ok 4 icons")
PY
}

out="$(clouds_check "$SRC/riftal_items_RP.mcpack")"
case "$out" in
  "ok "*) pass "the cloud map of riftal_items_RP.mcpack is clear sky, (255,255,255,1), in every pixel (${out#ok })" ;;
  *) fail "riftal_items_RP.mcpack cloud map: $out" ;;
esac
out="$(blocks_check "${NAMES[@]/#/$SRC/}")"
case "$out" in
  "ok "*) pass "no listed pack describes a block the server does not register (${out#ok })" ;;
  *) fail "a listed pack describes an unregistered block: $out" ;;
esac
out="$(cube_check "$SRC/bbstudio_RP.mcpack")"
case "$out" in
  "ok "*) pass "bbstudio:riftal_cube in bbstudio_RP.mcpack has every geometry, texture, render controller and animation it names, no spawn egg, and no riftal_logo file remains (${out#ok })" ;;
  *) fail "bbstudio_RP.mcpack logo cube: $out" ;;
esac
out="$(sounds_check "$SRC/riftal_effects_RP.mcpack")"
case "$out" in
  "ok "*) pass "riftal_effects_RP.mcpack holds the pit's 11 sound ids as 2D ambient sounds, every definition has its files, no .ogg is unused and no amb, crowd or machine id remains (${out#ok })" ;;
  *) fail "riftal_effects_RP.mcpack sounds: $out" ;;
esac
out="$(icon_check "$SRC/riftal_effects_RP.mcpack" "$DIR/check-icons.py")"
case "$out" in
  "ok "*) pass "riftal:place_icon in riftal_effects_RP.mcpack reads a 48 x 12 strip with all four icons drawn (${out#ok })" ;;
  *) fail "riftal_effects_RP.mcpack place icon: $out" ;;
esac

# Generated packs the checks above must refuse: a form layout that hides the
# list form with an or inside a not, one that hides it for a title no screen
# claims and one that never hides it under a screen, a cloud map with one cloud
# pixel in it, the clay kiln's blocks.json put back in the studio pack, and the
# studio pack without the cube's render controller, the effects pack with a
# sound no definition names, with a definition whose file is gone, and without
# the place icon's texture.
"$py" -I - "$SRC" "$DIR/check-icons.py" "$fix" <<'PY'
import importlib.util, json, sys, zipfile
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_icons", sys.argv[2])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)

def variant(pack, path, replace, drop=()):
    src = zipfile.ZipFile(sys.argv[1] + "/" + pack)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as out:
        for info in src.infolist():
            if info.filename not in drop:
                out.writestr(info.filename, replace.get(info.filename, src.read(info.filename)))
        for name in replace.keys() - set(src.namelist()):
            out.writestr(name, replace[name])

width, height, rgba = ci.read_png(zipfile.ZipFile(sys.argv[1] + "/riftal_items_RP.mcpack").read("textures/environment/clouds.png"))
cloudy = bytearray(rgba)
cloudy[(128 * 256 + 128) * 4 + 3] = 255
variant("riftal_items_RP.mcpack", sys.argv[3] + "/cloudy.mcpack",
        {"textures/environment/clouds.png": ci.write_png(width, height, bytes(cloudy))})
variant("bbstudio_RP.mcpack", sys.argv[3] + "/kiln.mcpack",
        {"blocks.json": b'{"format_version": "1.21.40", "bbstudio:clay_kiln": {"sound": "stone"}}'})
variant("bbstudio_RP.mcpack", sys.argv[3] + "/nocontroller.mcpack", {},
        drop=("render_controllers/riftal_cube.render_controllers.json",))
variant("riftal_effects_RP.mcpack", sys.argv[3] + "/unusedsound.mcpack",
        {"sounds/riftal/pit/spare.ogg": b"OggS"})
variant("riftal_effects_RP.mcpack", sys.argv[3] + "/nosound.mcpack", {},
        drop=("sounds/riftal/pit/hum_top.ogg",))
variant("riftal_effects_RP.mcpack", sys.argv[3] + "/noicon.mcpack", {},
        drop=("textures/particle/riftal/place_icon.png",))

form = json.loads(zipfile.ZipFile(sys.argv[1] + "/riftal_items_RP.mcpack").read("ui/server_form.json"))

def with_guard(expr):
    doc = json.loads(json.dumps(form))
    panel = doc["riftal_router"]["controls"][0]["keep_0"]
    if expr is None:
        node = panel
        while node is not None:
            node["bindings"] = []
            node = next((v for c in node["controls"] for k, v in c.items() if k.startswith("keep_")), None)
    else:
        panel["bindings"][1]["source_property_name"] = expr
    return json.dumps(doc).encode()

variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-or.mcpack",
        {"ui/server_form.json": with_guard("(not ((#title_text = 'Riftal') or (#title_text = 'Other')))")})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-orphan.mcpack",
        {"ui/server_form.json": with_guard("(not (#title_text = 'Other'))")})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-open.mcpack",
        {"ui/server_form.json": with_guard(None)})

items = zipfile.ZipFile(sys.argv[1] + "/riftal_items_RP.mcpack")
raw = items.read("ui/server_form.json")


def structural(name, edit):
    doc = json.loads(raw)
    edit(doc["riftal_auction"]["controls"])
    variant("riftal_items_RP.mcpack", sys.argv[3] + "/%s.mcpack" % name, {"ui/server_form.json": json.dumps(doc).encode()})


def unname(controls):
    at = next(i for i, c in enumerate(controls) if "window" in c)
    controls[at] = controls[at]["window"]


def merge(controls):
    controls[0].update(controls.pop(1))


doc = json.loads(raw)
doc["riftal_rune_box"]["controls"][0]["body@server_form.riftal_rune_body"]["bindings"] = []
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-rune-guard.mcpack", {"ui/server_form.json": json.dumps(doc).encode()})

doc = json.loads(raw)
doc["riftal_cell"]["size"] = [49, 58]
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-fixed-cell.mcpack", {"ui/server_form.json": json.dumps(doc).encode()})

doc = json.loads(raw)
doc["riftal_auction_list"]["controls"][0]["cells"]["controls"].append({"tiles": {"type": "grid", "size": ["100%", "default"], "controls": []}})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-grid.mcpack", {"ui/server_form.json": json.dumps(doc).encode()})

doc = json.loads(raw)
doc["riftal_rune_off"]["controls"][1]["content"]["size"] = ["default", 36]
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-default.mcpack", {"ui/server_form.json": json.dumps(doc).encode()})

doc = json.loads(raw)
doc["riftal_rune_pick@common.toggle"]["size"] = [244, 36]
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-fixed-row.mcpack", {"ui/server_form.json": json.dumps(doc).encode()})
def page_variant(name, edit):
    doc = json.loads(raw)
    edit(doc)
    variant("riftal_items_RP.mcpack", sys.argv[3] + "/%s.mcpack" % name, {"ui/server_form.json": json.dumps(doc).encode()})


def auction_control(doc, key):
    return next(c[key] for c in doc["riftal_auction"]["controls"] if key in c)


def other_mark(doc):
    tag = auction_control(doc, "tag_5")
    tag["bindings"][1]["source_property_name"] = tag["bindings"][1]["source_property_name"].replace("\u00a75", "\u00a77")


def drop_tag(doc):
    doc["riftal_auction"]["controls"] = [c for c in doc["riftal_auction"]["controls"] if "tag_5" not in c]


def widen_tag(doc):
    auction_control(doc, "tag_5")["size"] = [112, 22]


def lower_tag(doc):
    auction_control(doc, "tag_5")["offset"] = [12, 6]


def unclaim(doc):
    test = doc["riftal_auction"]["bindings"][1]["source_property_name"]
    doc["riftal_auction"]["bindings"][1]["source_property_name"] = test.replace(" - '\u00a7r\u00a75\u00a7r'", "")


def rows_of_two(doc):
    group = next(c["listing"] for c in doc["riftal_detail_body"]["controls"] if "listing" in c)
    group["bindings"][1]["source_property_name"] = "(not ((#title_text - '\u00a7r\u00a72\u00a7r') = #title_text))"


def shop_up(doc):
    auction_control(doc, "shop_window")["offset"] = [12, 54]


def auction_up(doc):
    auction_control(doc, "window")["offset"] = [12, 24]


def shop_fixed(doc):
    doc["riftal_shop_list"]["size"] = [300, 322]


def tabs_fixed(doc):
    auction_control(doc, "tabs")["size"] = [246, 32]


def mine_rows_of_two(doc):
    group = next(c["mine"] for c in doc["riftal_detail_body"]["controls"] if "mine" in c)
    group["bindings"][1]["source_property_name"] = "(not ((#title_text - '\u00a7r\u00a72\u00a7r') = #title_text))"


def gang_control(doc, key):
    return next(c[key] for c in doc["riftal_gang"]["controls"] if key in c)


def gang_list_up(doc):
    gang_control(doc, "window")["offset"] = [12, 24]


def gang_untagged(doc):
    doc["riftal_gang"]["controls"] = [c for c in doc["riftal_gang"]["controls"] if "tag_9" not in c]


def gang_unguarded(doc):
    doc["riftal_gang_cell"]["bindings"] = []


def gang_fixed_row(doc):
    doc["riftal_gang_pick@common.toggle"]["size"] = [244, 36]


def gang_wide_right(doc):
    next(c["right"] for c in doc["riftal_gang_lines_off"]["controls"] if "right" in c)["size"] = ["100% - 8px", 10]


def gang_narrow_tab(doc):
    doc["riftal_tab"]["size"] = ["20%", 32]


def gang_crossed_box(doc):
    box = gang_control(doc, "details")["controls"][5]["gbox5@server_form.riftal_gang_box"]
    box["bindings"][0]["source_control_name"] = "riftal_g6"


def price_control(doc, key):
    return next(c[key] for c in doc["riftal_price"]["controls"] if key in c)


def price_up(doc):
    price_control(doc, "window")["offset"] = [12, 24]


def price_untagged(doc):
    doc["riftal_price"]["controls"] = [c for c in doc["riftal_price"]["controls"] if "tag_b" not in c]


def price_unguarded(doc):
    doc["riftal_price_pick@common.toggle"]["bindings"] = []


def price_crossed(doc):
    price_control(doc, "details")["controls"][5]["abox5@server_form.riftal_price_box"]["bindings"][0]["source_control_name"] = "riftal_pa6"


def price_grouped(doc):
    doc["riftal_price_pick@common.toggle"]["$toggle_name"] = "riftal_gang_group"


def hand_up(doc):
    auction_control(doc, "hand")["offset"] = ["100% - 152px", 54]


def hand_unsaid(doc):
    doc["riftal_auction"]["controls"] = [c for c in doc["riftal_auction"]["controls"] if "sell_hint" not in c]


def claim_only_a(doc):
    test = doc["riftal_price"]["bindings"][1]["source_property_name"]
    doc["riftal_price"]["bindings"][1]["source_property_name"] = test.replace(" - '\u00a7r\u00a7b\u00a7r'", "")


def back_on_tabs(doc):
    node = doc["riftal_price_back@server_form.riftal_btn_dark"]
    node["bindings"][2]["source_property_name"] = node["bindings"][2]["source_property_name"].replace("\u00a72", "\u00a75")


def hand_anywhere(doc):
    hand = auction_control(doc, "hand")
    hand["bindings"] = hand["bindings"][:1]


def price_tabs_bare(doc):
    tabs = price_control(doc, "tabs")
    tabs["bindings"][2]["source_property_name"] = tabs["bindings"][2]["source_property_name"].replace("\u00a7a", "\u00a7b")


def sell_hint_empty(doc):
    hint = auction_control(doc, "sell_hint")
    hint["bindings"][1]["source_property_name"] = "(not ((#title_text - '\u00a7r\u00a72\u00a7r') = #title_text))"


def hand_reason_open(doc):
    for c in doc["riftal_hand_body"]["controls"]:
        if "reason" in c:
            c["reason"]["bindings"] = []


def menu_part(doc, key):
    return next(c[key] for c in doc["riftal_menu_content"]["controls"] if key in c)


def menu_rows(doc):
    return next(c["rows"] for c in doc["riftal_menu"]["controls"] if "rows" in c)


def menu_icon_swapped(doc):
    node = menu_part(doc, "icon_c")
    node["bindings"][1]["source_property_name"] = node["bindings"][1]["source_property_name"].replace("\u00a7c", "\u00a7d")


def menu_news_off(doc):
    node = menu_part(doc, "news")
    node["bindings"][2]["source_property_name"] = node["bindings"][2]["source_property_name"].replace("\u00a74", "\u00a75")


def menu_name_from_small(doc):
    menu_part(doc, "name")["bindings"][1]["source_property_name"] = menu_part(doc, "small")["bindings"][1]["source_property_name"]


def menu_unclaimed(doc):
    node = doc["riftal_menu"]["bindings"][1]
    node["source_property_name"] = node["source_property_name"].replace("\u00a71", "\u00a7x")


def menu_right_to_edge(doc):
    menu_part(doc, "right")["size"] = ["100%", 10]


def menu_narrow_words(doc):
    menu_part(doc, "small")["size"] = ["100% - 160px", 10]


def menu_wrong_cell(doc):
    menu_part(doc, "icon_c")["uv"] = [80, 83]


def menu_fixed_stack(doc):
    del menu_rows(doc)["factory"]


def menu_wrong_row_mark(doc):
    node = doc["riftal_menu_cell"]["bindings"][2]
    node["source_property_name"] = node["source_property_name"].replace("\u00a71", "\u00a72")


def menu_up(doc):
    menu_rows(doc)["offset"] = [12, 54]


def menu_fixed_width(doc):
    menu_rows(doc)["size"] = [398, "100%c"]


def menu_untagged(doc):
    doc["riftal_menu"]["controls"] = [c for c in doc["riftal_menu"]["controls"] if "tag_1" not in c]


def menu_by_index(doc):
    doc["riftal_menu_content"]["controls"][0]["icon_a"]["collection_index"] = 0


def menu_short_cell(doc):
    doc["riftal_menu_cell"]["size"] = ["100%", 40]


page_variant("mn-icon", menu_icon_swapped)
page_variant("mn-news", menu_news_off)
page_variant("mn-name", menu_name_from_small)
page_variant("mn-claim", menu_unclaimed)
page_variant("mn-right", menu_right_to_edge)
page_variant("mn-narrow", menu_narrow_words)
page_variant("mn-cell", menu_wrong_cell)
page_variant("mn-stack", menu_fixed_stack)
page_variant("mn-mark", menu_wrong_row_mark)
page_variant("ui-menu-up", menu_up)
page_variant("ui-menu-fixed", menu_fixed_width)
page_variant("ui-menu-untagged", menu_untagged)
page_variant("ui-menu-indexed", menu_by_index)
page_variant("ui-menu-short", menu_short_cell)


def click_menu_row_bare(doc):
    del doc["riftal_menu_cell"]["controls"][0]["row@server_form.riftal_btn_dark"]["bindings"]


def click_tab_bare(doc):
    doc["riftal_tab_off_button@server_form.riftal_btn_dark"]["bindings"].pop(0)


def click_bar_unindexed(doc):
    doc["riftal_bar_button@server_form.riftal_btn_dark"]["bindings"].pop(0)
    del doc["riftal_page_nav"]["controls"][0]["bar0@server_form.riftal_bar_button"]["collection_index"]


page_variant("ck-menu-row", click_menu_row_bare)
page_variant("ck-tab", click_tab_bare)
page_variant("ck-bar", click_bar_unindexed)

def plot_part(doc, key):
    return next(c[key] for c in doc["riftal_map"]["controls"] if key in c)


def plot_content(doc, key):
    return next(c[key] for c in doc["riftal_map_content"]["controls"] if key in c)


def plot_unclaimed(doc):
    node = doc["riftal_map"]["bindings"][1]
    node["source_property_name"] = node["source_property_name"].replace("\u00a7c", "\u00a7x")


def plot_grass_other(doc):
    node = plot_content(doc, "grass")["bindings"][1]
    node["source_property_name"] = node["source_property_name"].replace("\u00a7a", "\u00a7b")


def plot_plus_stays(doc):
    plot_content(doc, "plus_here")["bindings"][1]["source_property_name"] = plot_content(doc, "plus")["bindings"][1]["source_property_name"]


def plot_word_from_small(doc):
    node = plot_content(doc, "you")["controls"][1]["word"]["bindings"][1]
    node["source_property_name"] = node["source_property_name"].replace("%.85s", "%.45s").replace("%.110s", "%.85s")


def plot_room_down(doc):
    plot_part(doc, "room")["offset"] = [12, 54]


def plot_swapped(doc):
    cells = plot_part(doc, "room")["controls"][0]["grid"]["controls"]
    first, second = (next(iter(c.values())) for c in cells[:2])
    first["offset"], second["offset"] = second["offset"], first["offset"]


def plot_grouped(doc):
    doc["riftal_map_pick@common.toggle"]["$toggle_name"] = "riftal_gang_group"


def plot_stuck(doc):
    doc["riftal_map_pick@common.toggle"]["allow_deselect"] = False


def plot_untagged(doc):
    doc["riftal_map"]["controls"] = [c for c in doc["riftal_map"]["controls"] if "tag_c" not in c]


def plot_unguarded(doc):
    doc["riftal_map_pick@common.toggle"]["bindings"] = []


def plot_make_never(doc):
    doc["riftal_make"]["bindings"][2]["source_property_name"] = doc["riftal_make"]["bindings"][2]["source_property_name"].replace("\u00a7g", "\u00a7x")


def plot_make_for_squares(doc):
    doc["riftal_make"]["bindings"][2]["source_property_name"] = doc["riftal_map_pick@common.toggle"]["bindings"][2]["source_property_name"]


def plot_make_gone(doc):
    doc["riftal_map"]["controls"] = [c for c in doc["riftal_map"]["controls"] if "make" not in c]


def plot_make_over(doc):
    plot_part(doc, "make")["layer"] = 9


def plot_make_high(doc):
    plot_part(doc, "make")["size"][1] = "100% - 120px"


def plot_box_open(doc):
    doc["riftal_map_box"]["type"] = "panel"
    del doc["riftal_map_box"]["consume_hover_events"]


def plot_box_unguarded(doc):
    first = next(iter(next(c for c in plot_part(doc, "details")["controls"]).values()))
    first["bindings"] = [{"binding_type": "view", "source_control_name": "riftal_m0", "source_property_name": "#toggle_state", "target_property_name": "#visible"}]


page_variant("mp-claim", plot_unclaimed)
page_variant("mp-grass", plot_grass_other)
page_variant("mp-plus", plot_plus_stays)
page_variant("mp-word", plot_word_from_small)
page_variant("ui-map-down", plot_room_down)
page_variant("ui-map-swapped", plot_swapped)
page_variant("ui-map-grouped", plot_grouped)
page_variant("ui-map-stuck", plot_stuck)
page_variant("ui-map-untagged", plot_untagged)
page_variant("ui-map-unguarded", plot_unguarded)
page_variant("mp-make-never", plot_make_never)
page_variant("mp-make-squares", plot_make_for_squares)
page_variant("mp-make-gone", plot_make_gone)
page_variant("ui-map-make-gone", plot_make_gone)
page_variant("ui-map-make-over", plot_make_over)
page_variant("ui-map-make-high", plot_make_high)
page_variant("ui-map-box-open", plot_box_open)
page_variant("ui-map-box-unguarded", plot_box_unguarded)


def chest_part(doc, key):
    return next(c[key] for c in doc["riftal_auction"]["controls"] if key in c)


def chest_hand_listing_only(doc):
    chest_part(doc, "hand")["bindings"][2]["source_property_name"] = "(not ((#title_text - '\u00a7r\u00a72\u00a7r') = #title_text))"


def chest_hand_over(doc):
    chest_part(doc, "hand")["layer"] = 9


def chest_hand_any(doc):
    doc["riftal_hand"]["bindings"] = doc["riftal_hand"]["bindings"][:2]


def chest_box_bare(doc):
    boxes = chest_part(doc, "shop_details")["controls"]
    (key, node), = boxes[0].items()
    boxes[0] = {key.replace("riftal_box", "riftal_gang_box"): node}


def chest_hint_row_two(doc):
    chest_part(doc, "shop_hint")["controls"][0]["line"]["offset"][1] = -10


def chest_hint_low(doc):
    chest_part(doc, "shop_hint")["offset"][1] = 150


def chest_hint_high(doc):
    chest_part(doc, "shop_hint")["offset"][1] = 90


def chest_both_texts(doc):
    node = chest_part(doc, "empty_shop")["bindings"][2]
    node["source_property_name"] = node["source_property_name"].split(" and ")[0][1:] 


def chest_no_own_hint(doc):
    node = chest_part(doc, "empty_shop")["bindings"][2]
    node["source_property_name"] = node["source_property_name"].replace("\u00a7r\u00a75\u00a7r", "\u00a7r\u00a7x\u00a7r")


page_variant("ch-hand-listing", chest_hand_listing_only)
page_variant("ch-hand-over", chest_hand_over)
page_variant("ch-hand-any", chest_hand_any)
page_variant("ch-box-bare", chest_box_bare)
page_variant("ch-hint-row2", chest_hint_row_two)
page_variant("ch-hint-low", chest_hint_low)
page_variant("ch-hint-high", chest_hint_high)
page_variant("ch-hint-both", chest_both_texts)
page_variant("ch-hint-none", chest_no_own_hint)

def box_blocker_open(doc):
    doc["riftal_box"]["controls"][0]["blocker"]["bindings"] = []


def box_blockerless(doc):
    doc["riftal_box"]["controls"] = doc["riftal_box"]["controls"][1:]


def price_box_unguarded(doc):
    for key in ("details", "bare_details"):
        for entry in next(c[key] for c in doc["riftal_price"]["controls"] if key in c)["controls"]:
            for node in entry.values():
                node["bindings"][2]["source_property_name"] = "#chosen"


def price_boxes_open(doc):
    for key in ("details", "bare_details"):
        for entry in next(c[key] for c in doc["riftal_price"]["controls"] if key in c)["controls"]:
            for node in entry.values():
                node["bindings"] = [{**node["bindings"][0], "target_property_name": "#visible"}]


def gang_box_takes_input(doc):
    doc["riftal_gang_box"]["type"] = "input_panel"


page_variant("ph-box-open", price_box_unguarded)
page_variant("ui-box-blocker", box_blocker_open)
page_variant("ph-box-blockerless", box_blockerless)
page_variant("ui-price-open", price_boxes_open)
page_variant("ui-gang-input", gang_box_takes_input)
page_variant("ui-price-up", price_up)
page_variant("ui-price-untagged", price_untagged)
page_variant("ui-price-unguarded", price_unguarded)
page_variant("ui-price-crossed", price_crossed)
page_variant("ui-price-grouped", price_grouped)
page_variant("ui-hand-up", hand_up)
page_variant("ui-hand-unsaid", hand_unsaid)
page_variant("ph-claim-a", claim_only_a)
page_variant("ph-back-tabs", back_on_tabs)
page_variant("ph-hand-anywhere", hand_anywhere)
page_variant("ph-tabs-bare", price_tabs_bare)
page_variant("ph-sell-empty", sell_hint_empty)
page_variant("ph-reason-open", hand_reason_open)
page_variant("ui-gang-up", gang_list_up)
page_variant("ui-gang-untagged", gang_untagged)
page_variant("ui-gang-unguarded", gang_unguarded)
page_variant("ui-gang-fixed-row", gang_fixed_row)
page_variant("ui-gang-wide-right", gang_wide_right)
page_variant("ui-gang-narrow-tab", gang_narrow_tab)
page_variant("ui-gang-crossed", gang_crossed_box)
width, height, rgba = ci.read_png(items.read("font/glyph_E3.png"))
bare = bytearray(rgba)
for y in range(19 // 16 * 16, 19 // 16 * 16 + 16):
    at = (y * 256 + 19 % 16 * 16) * 4
    bare[at:at + 64] = bytes(64)
variant("riftal_items_RP.mcpack", sys.argv[3] + "/no-flag.mcpack", {"font/glyph_E3.png": ci.write_png(width, height, bytes(bare))})
width, height, rgba = ci.read_png(items.read("font/glyph_E3.png"))
plotless = bytearray(rgba)
for y in range(16, 32):
    at = (y * 256 + 4 * 16) * 4
    plotless[at:at + 64] = bytes(64)
variant("riftal_items_RP.mcpack", sys.argv[3] + "/no-plot.mcpack", {"font/glyph_E3.png": ci.write_png(width, height, bytes(plotless))})
page_variant("ui-shop-mark", other_mark)
page_variant("ui-shop-notag", drop_tag)
page_variant("ui-shop-wide", widen_tag)
page_variant("ui-shop-low", lower_tag)
page_variant("ui-shop-unclaimed", unclaim)
page_variant("ui-shop-rows", rows_of_two)
page_variant("ui-shop-up", shop_up)
page_variant("ui-auction-up", auction_up)
page_variant("ui-shop-fixed", shop_fixed)
page_variant("ui-tabs-fixed", tabs_fixed)
page_variant("ui-mine-rows", mine_rows_of_two)
variant("riftal_items_RP.mcpack", sys.argv[3] + "/ui-shop-twin.mcpack",
        {"ui/server_form.json": raw.replace(b"riftal_t3s", b"riftal_t3")})

structural("ui-unnamed", unname)
structural("ui-two", merge)
for name, old, new in (
        ("ui-cut", b"%.12s", b"%.13s"),
        ("ui-name", b'"riftal_t0@server_form.riftal_tap_tile"', b'"riftal_t$i@server_form.riftal_tap_tile"'),
        ("ui-array", b'"max_size":[246,32]', b'"max_size":["$w",32]'),
        ("ui-dangling", b'"server_form.riftal_end_content"', b'"server_form.riftal_end_contnet"'),
        ("ui-order", b'"bar3@server_form.riftal_bar_button":{"collection_index":3', b'"bar3@server_form.riftal_bar_button":{"collection_index":4'),
        ("ui-source", b'"source_control_name":"riftal_t3"', b'"source_control_name":"riftal_t99"'),
        ("ui-rune-cut", b"%.390s", b"%.391s"),
        ("ui-rune-index", b'"row3@server_form.riftal_rune_cell":{"collection_index":3', b'"row3@server_form.riftal_rune_cell":{"collection_index":4'),
        ("ui-plus", b"('\\u00a7r' + ", b"('Take it back: ' + "),
        ("ui-flag", b"#title_text - '\\u00a7r\\u00a76\\u00a7r'", b"#title_text - '\\u00a7r\\u00a7z\\u00a7r'"),
        ("ui-button-mark", b"\\u00a7r\\u00a7e\\u00a7r", b"\\u00a7r\\u00a7z\\u00a7r"),
        ("ui-gang-cut", b"%.447s", b"%.448s"),
        ("ui-gang-index", b'"grow3@server_form.riftal_gang_cell":{"collection_index":3', b'"grow3@server_form.riftal_gang_cell":{"collection_index":4'),
        ("ui-price-index", b'"arow3@server_form.riftal_gang_cell":{"collection_index":3', b'"arow3@server_form.riftal_gang_cell":{"collection_index":4'),
        ("ph-no-hand-mark", b"\\u00a7r\\u00a7g\\u00a7r", b"\\u00a7r\\u00a7z\\u00a7r")):
    assert old in raw, old
    # Mark g is also the plot map's button; the stack in the hand is the first use of it at or after its own definition.
    at = raw.index(old, raw.index(b'"riftal_hand":')) if name == "ph-no-hand-mark" else raw.index(old)
    variant("riftal_items_RP.mcpack", sys.argv[3] + "/%s.mcpack" % name, {"ui/server_form.json": raw[:at] + new + raw[at + len(old):]})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/drift-art.mcpack",
        {"textures/ui/riftal_btn_dark.png": items.read("textures/ui/riftal_btn_gold.png")})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/dim-shade.mcpack",
        {"ui/server_form.json": items.read("ui/server_form.json").replace(b'"alpha":0.45', b'"alpha":0.1')})
variant("riftal_items_RP.mcpack", sys.argv[3] + "/drift-form.mcpack",
        {"ui/server_form.json": items.read("ui/server_form.json").replace(b'"alpha":0.97', b'"alpha":0.5')})
PY

# Generated Prison Menu key packs the checks must refuse, each one a switched-on pack
# with one thing wrong.
"$py" -I - "$chat_on" "$fix" "$chat_off" <<'PY'
import hashlib, json, sys, zipfile
on = zipfile.ZipFile(sys.argv[1])
raw = on.read("ui/chat_screen.json")


def variant(name, replace=None, drop=(), source=on):
    with zipfile.ZipFile(sys.argv[2] + "/" + name + ".mcpack", "w", zipfile.ZIP_DEFLATED) as out:
        for info in source.infolist():
            if info.filename not in drop:
                out.writestr(info.filename, (replace or {}).get(info.filename, source.read(info.filename)))
        for member in (replace or {}).keys() - set(source.namelist()):
            out.writestr(member, replace[member])


def layout(name, edit):
    doc = json.loads(raw)
    edit(doc)
    variant(name, {"ui/chat_screen.json": json.dumps(doc).encode()})


def part(doc, name):
    return next(v for c in doc["riftal_menu_key"]["controls"] for k, v in c.items() if k == name)


def face(doc, name, state):
    return next(v for c in part(doc, name)["controls"] for k, v in c.items() if k == state)


def word(doc, name, state):
    return next(v for c in face(doc, name, state)["controls"] for k, v in c.items() if k == "word")


def host(name, edit):
    doc = json.loads(zipfile.ZipFile(sys.argv[1]).read("ui/host_options_screen.json"))
    edit(doc)
    variant(name, {"ui/host_options_screen.json": json.dumps(doc).encode()})


layout("chat-move", lambda d: d["riftal_menu_key"].update(offset=[-4, 10]))
layout("chat-wide", lambda d: d["riftal_menu_key"].update(size=[80, 30]))
layout("chat-seven", lambda d: part(d, "menu").update(property_bag={"#button_navigation": 6}))
layout("chat-sub", lambda d: part(d, "menu")["button_mappings"].append({"from_button_id": "button.menu_select", "to_button_id": "button.sub_command", "mapping_type": "pressed", "consume_event": True}))
layout("chat-again-nav", lambda d: [m.update(to_button_id="button.menu_navigation") for m in part(d, "again")["button_mappings"]])
layout("chat-open", lambda d: part(d, "again")["bindings"].__setitem__(1, {"binding_type": "view", "source_property_name": "(not #shown)", "target_property_name": "#focus_enabled"}))
layout("chat-face", lambda d: face(d, "again", "default").update(bindings=[{"binding_type": "view", "source_property_name": "#shown", "target_property_name": "#visible"}]))
layout("chat-plate", lambda d: part(d, "menu").update(layer=3))
layout("chat-hidden", lambda d: part(d, "again").update(bindings=part(d, "menu")["bindings"]))
layout("chat-hover", lambda d: part(d, "menu").pop("consume_hover_events"))
layout("chat-under", lambda d: (part(d, "menu").update(layer=1), part(d, "again").update(layer=2)))
layout("chat-global", lambda d: part(d, "menu")["bindings"][0].update(binding_name="#host_main_visible"))
layout("chat-focus-lost", lambda d: part(d, "again").pop("default_focus_precedence"))
layout("chat-confirm", lambda d: part(d, "menu")["button_mappings"].pop())
layout("chat-extra", lambda d: d["riftal_menu_key"]["controls"].append({"box": {"type": "edit_box", "text_box_name": "#message_text_box"}}))
layout("chat-left-over", lambda d: d.update(riftal_cmd_box={"type": "edit_box"}))
layout("chat-modify", lambda d: d["chat_screen_content"]["modifications"][0].update(operation="insert_front"))
layout("chat-word", lambda d: word(d, "again", "hover").update(text="Tap"))
layout("chat-no-pressed", lambda d: word(d, "menu", "pressed").update(offset=[0, 10]))
layout("chat-not-lit", lambda d: face(d, "again", "default").update(texture="textures/ui/riftal_chat_key"))
layout("chat-focus", lambda d: face(d, "menu", "hover").update(texture="textures/ui/riftal_btn_gold_focus"))
layout("chat-states", lambda d: part(d, "menu").pop("pressed_control"))
host("host-shown", lambda d: d["host_weather_buttons"].update(visible=True))
host("host-bound", lambda d: d["host_weather_buttons"].update(bindings=[{"binding_name": "#host_weather_visible", "binding_name_override": "#visible"}]))
host("host-content", lambda d: d["host_weather_buttons"].update(controls=[{"x": {"type": "panel"}}]))
host("host-more", lambda d: d.update(host_main_buttons={"visible": False}))
host("host-sub", lambda d: d["host_weather_buttons"].update(sub="button.sub_command"))
variant("chat-no-down", drop=("textures/ui/riftal_chat_key_down.png",))
variant("chat-slice", {"textures/ui/riftal_chat_key.json": b'{"nineslice_size":4,"base_size":[12,12]}'})
variant("chat-grown", {"textures/ui/riftal_chat_extra.png": b"".join(hashlib.sha256(bytes([i])).digest() for i in range(100))})
variant("chat-stale", {"manifest.json": zipfile.ZipFile(sys.argv[3]).read("manifest.json")})
variant("chat-only-layout", {"ui/chat_screen.json": raw}, source=zipfile.ZipFile(sys.argv[3]))
variant("chat-only-host", {"ui/host_options_screen.json": zipfile.ZipFile(sys.argv[1]).read("ui/host_options_screen.json")}, source=zipfile.ZipFile(sys.argv[3]))
PY

out="$(glyph_check "$fix/no-flag.mcpack")"
case "$out" in
  "ok "*) fail "the glyph check passed a pack without the flag of U+E313" ;;
  *"U+E313 holds 0 colours"*) pass "the glyph check refuses a pack without the flag of U+E313, saying 'U+E313 holds 0 colours'" ;;
  *) fail "the glyph check refused a pack without the flag without saying 'U+E313 holds 0 colours': $out" ;;
esac
out="$(clouds_check "$fix/cloudy.mcpack")"
if [ "$out" = "1 pixels are not (255,255,255,1)" ]; then
  pass "the cloud check refuses a cloud map with one cloud pixel, saying '$out'"
else
  fail "the cloud check on a map with one cloud pixel said: $out"
fi
out="$(blocks_check "$fix/kiln.mcpack")"
if grep -qF -- "kiln.mcpack blocks.json describes bbstudio:clay_kiln" <<<"$out"; then
  pass "the block check refuses a pack describing bbstudio:clay_kiln, saying '$out'"
else
  fail "the block check on a pack describing bbstudio:clay_kiln said: $out"
fi
out="$(cube_check "$fix/nocontroller.mcpack")"
if [ "$out" = "render controller controller.render.bbstudio.riftal_cube is missing" ]; then
  pass "the cube check refuses a pack without the cube's render controller, saying '$out'"
else
  fail "the cube check on a pack without the cube's render controller said: $out"
fi
out="$(sounds_check "$fix/unusedsound.mcpack")"
if [ "$out" = "sounds/riftal/pit/spare.ogg is named by no definition" ]; then
  pass "the sound check refuses a pack holding an unused sound, saying '$out'"
else
  fail "the sound check on a pack holding an unused sound said: $out"
fi
out="$(sounds_check "$fix/nosound.mcpack")"
if [ "$out" = "riftal.hum.top names sounds/riftal/pit/hum_top.ogg, which the pack lacks" ]; then
  pass "the sound check refuses a definition whose file is gone, saying '$out'"
else
  fail "the sound check on a definition whose file is gone said: $out"
fi
out="$(icon_check "$fix/noicon.mcpack" "$DIR/check-icons.py")"
if [ "$out" = "textures/particle/riftal/place_icon.png is missing" ]; then
  pass "the icon check refuses a pack whose place icon texture is gone, saying '$out'"
else
  fail "the icon check on a pack whose place icon texture is gone said: $out"
fi

for spec in "ui-or.mcpack|inside a not group|a layout that puts an or inside a not around the list form test" \
            "ui-orphan.mcpack|Other|a layout that hides the list form for a title no screen claims" \
            "ui-open.mcpack|guarded by []|a layout that never hides the list form under a screen" \
            "ui-cut.mcpack|a cut of 13 bytes is not a field boundary|a cut of a tile's text off every field boundary" \
            "ui-name.mcpack|riftal_t\$i@server_form.riftal_tap_tile holds a variable|a variable in a control's name" \
            "ui-array.mcpack|an array holds the variable \$w|a variable inside an array" \
            "ui-dangling.mcpack|server_form.riftal_end_contnet is named but not defined|a reference to a control the layout lacks" \
            "ui-unnamed.mcpack|is not an object with exactly one named control|a controls entry that is a bare control with no name" \
            "ui-two.mcpack|is not an object with exactly one named control|a controls entry that holds two controls" \
            "ui-flag.mcpack|a title test uses the mark z, which fields.json does not list|a title test on a mark fields.json does not list" \
            "ui-rune-cut.mcpack|a cut of 391 bytes is not a field boundary|a cut of a rune row's text off every field boundary" \
            "ui-rune-index.mcpack|row3@server_form.riftal_rune_cell sits at collection index 4|a rune row whose index disagrees with its name" \
            "ui-rune-guard.mcpack|a rune details box is not guarded by the row mark|a details box that no row mark guards" \
            "ui-fixed-cell.mcpack|at a panel 368 wide the cells are 49.0 wide in a list 194.0 wide in a pane 194.0 wide, not a fifth of it|an auction cell that keeps its fixed width" \
            "ui-grid.mcpack|riftal_auction_list/cells/tiles is a grid with no grid_item_template|a grid with no grid_item_template" \
            "ui-default.mcpack|riftal_rune_off/content is sized 'default' on axis 0 and holds name sized '100% - 52px' on it|a size taken from children that take a percent of it" \
            "ui-fixed-row.mcpack|at a panel 368 wide a runes row is 244 wide, not its pane's 194 less 4|a runes row that keeps its fixed width" \
            "ui-plus.mcpack|an expression joins the literal 'Take it back: ' to a field with +|a literal joined to a field with +" \
            "ui-source.mcpack|names riftal_t99, which riftal_auction does not reach|a binding that names a control the screen lacks" \
            "ui-order.mcpack|bar3@server_form.riftal_bar_button sits at collection index 4|a navigation button whose index disagrees with its name and the button order" \
            "ui-shop-mark.mcpack|no tag is shown for the title mark 5|a shop chest tag shown for the wrong title mark" \
            "ui-shop-notag.mcpack|no tag is shown for the title mark 5|a shop chest page with no tag" \
            "ui-shop-wide.mcpack|the tag of the title mark 5 is [112, 22], not 98 x 22|a shop chest tag of the wrong width" \
            "ui-shop-low.mcpack|the tag ends at 28, past the shop chest list's top at 24|a tag that reaches the first row of the shop chest list" \
            "ui-shop-unclaimed.mcpack|but the screens claim|a shop chest title that no screen claims" \
            "ui-shop-rows.mcpack|not 2 and 5, 3 and 7|details rows that the shop chest page does not draw" \
            "ui-mine-rows.mcpack|not 2 and 5, 3 and 7|details rows of My items that another title draws" \
            "ui-tabs-fixed.mcpack|at a panel 368 wide the tabs end at 256.0, -40.0 before the details box|a tab strip that keeps its fixed width and runs under the details box" \
            "ui-button-mark.mcpack|a button test uses the mark z, which fields.json lists as neither|a button test on a mark fields.json does not list" \
            "ui-shop-up.mcpack|the shop chest list is at (12.0, 54.0, 252.0, 188.0), not (12, 24, 252, 188)|a shop chest list that leaves the tabs' place empty" \
            "ui-auction-up.mcpack|the auction list is at (12.0, 24.0, 252.0, 158.0), not (12, 54, 252, 158)|an auction list that moves up under the tabs" \
            "ui-shop-fixed.mcpack|at a panel 368 wide the shop chest list is 245.0 wide in a pane 194.0 wide|a shop chest list that does not give way on a narrow panel" \
            "ui-shop-twin.mcpack|riftal_t3, which riftal_auction reaches 2 times|two toggles that share one name" \
            "ui-gang-up.mcpack|the gang list under the tabs is at (12.0, 24.0, 252.0, 158.0), not (12, 54, 252, 158)|a gang list that moves up under the tabs" \
            "ui-gang-untagged.mcpack|no tag is shown for the title mark 9|a gang page without its tag for the title mark 9" \
            "ui-gang-unguarded.mcpack|a gang row cell is not guarded by the row mark|a gang row cell that no row mark guards" \
            "ui-gang-fixed-row.mcpack|at a panel 368 wide a gang row is 244 wide, not its pane's 194 less 4|a gang row that keeps its fixed width" \
            "ui-gang-wide-right.mcpack|the right-hand word of a gang row ends 0 from the row's end, not 8|a right-hand word that runs to the row's edge" \
            "ui-gang-narrow-tab.mcpack|at a panel 368 wide the gang tab word Members is 42 wide in a label 33.6 wide|a tab too narrow for its word" \
            "ui-gang-crossed.mcpack|the gang list's toggles and the boxes that follow them do not pair up one to one as riftal_g<index>|a gang box that follows another row's toggle" \
            "ui-gang-cut.mcpack|a cut of 448 bytes is not a field boundary|a cut of a gang row's text off every field boundary" \
            "ui-gang-index.mcpack|grow3@server_form.riftal_gang_cell sits at collection index 4|a gang row whose index disagrees with its name" \
            "ui-price-up.mcpack|the price list under the tabs is at (12.0, 24.0, 252.0, 158.0), not (12, 54, 252, 158)|a price list that moves up under the tabs" \
            "ui-price-untagged.mcpack|no tag is shown for the title mark b|a count page without its tag" \
            "ui-price-unguarded.mcpack|a price row toggle is not guarded by the row mark|a price row toggle that no row mark guards" \
            "ui-price-crossed.mcpack|the price list's toggles and the boxes that follow them do not pair up one to one as riftal_pa<index>|a price box that follows another row's toggle" \
            "ui-price-grouped.mcpack|the row toggles of the gang and price pages share a radio group|a price toggle in the gang page's radio group" \
            "ui-price-index.mcpack|arow3@server_form.riftal_gang_cell sits at collection index 4|a price row whose index disagrees with its name" \
            "ui-price-open.mcpack|the box abox0 of riftal_price takes input but its own node does not hold the row guard with the toggle it follows|price boxes that follow a toggle alone and stay visible past the last row" \
            "ui-box-blocker.mcpack|a control of the box box0 of riftal_auction takes input but does not hold the row guard|a tile's box whose blocker is shown for every index" \
            "ui-gang-input.mcpack|the box gbox0 of riftal_gang takes input but its own node does not hold the row guard|a gang box that takes input with no guard on the node that follows the toggle" \
            "ui-hand-up.mcpack|the stack in the hand is not in the auction's details box place|a stack in the hand that leaves the details box's place" \
            "ui-hand-unsaid.mcpack|the auction has no sentence saying how to sell|a listings page that never says how to sell" \
            "ui-menu-up.mcpack|the menu rows are at [12, 54], not 12, 24|menu rows that start lower than the panel's top" \
            "ui-menu-fixed.mcpack|at a panel 368 wide a menu row is 398.0 wide, not the panel less 24|menu rows that keep their full width on a narrow panel" \
            "ui-menu-untagged.mcpack|no tag is shown for the title mark 1|a menu page without its tag" \
            "ui-menu-indexed.mcpack|a menu row is placed by its index in the form|a menu icon placed by the row's index and not its mark" \
            "ui-menu-short.mcpack|not 36 in 38, or five rows do not end 12 above the panel's foot|a menu row cell that is not 38 high" \
            "ui-map-down.mcpack|the map's room is [12, 54]|a map grid that starts lower than the panel's top" \
            "ui-map-swapped.mcpack|square 0 of the map stands at [38, 0] as mrow0, not at [0, 0] as mrow0|two squares that stand in each other's places" \
            "ui-map-grouped.mcpack|the row toggles of the gang and price pages share a radio group|a map toggle in the gang page's radio group" \
            "ui-map-stuck.mcpack|keeps its choice, not 36 x 36 and free to be chosen again|a map square that cannot be chosen again to leave none chosen" \
            "ui-map-untagged.mcpack|no tag is shown for the title mark c|a map page without its tag" \
            "ui-map-unguarded.mcpack|a map square toggle is not guarded by the row mark|a map square that no row mark guards" \
            "ui-map-make-gone.mcpack|the map has no control for the Make a shop chest button|a map that has nowhere to draw its Make a shop chest button" \
            "ui-map-make-over.mcpack|is not under the boxes, so it is shown while a square is chosen|a Make a shop chest button drawn over a chosen square's box" \
            "ui-map-make-high.mcpack|and overlaps the hint, which ends at 140|a Make a shop chest button that reaches up into the hint" \
            "ui-map-box-open.mcpack|the box mbox0 of riftal_map does not take input, so a tap in its blank button place reaches the Make a shop chest button beneath|a chosen square's box that lets a tap through to the Make a shop chest button" \
            "ui-map-box-unguarded.mcpack|the box mbox0 of riftal_map takes input but its own node does not hold the row guard with the toggle it follows|a chosen square's box that takes input for a square the form sent no row for"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(ui_check "$fix/$file" "$SHIPPED_UI_EXTRA")"
  case "$out" in
    "ok "*) fail "the ui check passed $what" ;;
    *"$want"*) pass "the ui check refuses $what, saying '$want'" ;;
    *) fail "the ui check refused $what without saying '$want': $out" ;;
  esac
done

for spec in "chat-move|riftal_menu_key is placed|a key moved up over the chat header" \
            "chat-wide|riftal_menu_key is placed|a key wider than 77" \
            "chat-seven|the menu key carries the property|a navigating key that asks for another list" \
            "chat-sub|the chat screen uses button.sub_command|a key that appends with button.sub_command" \
            "chat-again-nav|the again key maps|a second tap that navigates again instead of sending" \
            "chat-open|the again key does not follow the weather list: #focus_enabled is not #shown|a Tap again key that takes focus while the list is closed" \
            "chat-face|the default again key face is bound, which a button's own states override|a face binding that the button's own states override" \
            "chat-plate|the plate of the menu key lies at 3, not above the word of the again key at 4|a first key whose plate lies under the lower word" \
            "chat-hidden|the again key does not follow the weather list: #focus_enabled is not #shown|a Tap again key that is hidden, not present, while the list is closed" \
            "chat-hover|the menu key is not on layer 10, or the first key does not let the pointer hover|a first key that takes the hover from the key under it" \
            "chat-under|the plate of the menu key lies at 1, not above the word of the again key at 5|a Tap again key on top of the first key" \
            "chat-global|the menu key does not follow the weather list: #visible is not (not #shown)|a first key that follows another list's global" \
            "chat-focus-lost|the again key does not take focus as riftal_again_focus with precedence 10|a second key with no default focus" \
            "chat-confirm|the menu key maps|a first key that ignores the confirm key" \
            "chat-extra|riftal_menu_key holds|a text box left in the key" \
            "chat-left-over|ui/chat_screen.json defines|an unused control left in the file" \
            "chat-modify|chat_screen_content is not changed by one insert_back|a key put in front of the client's own chat controls" \
            "chat-word|the word of the hover again key is|a second word that is not Tap again" \
            "chat-no-pressed|the word of the pressed menu key is|a pressed key whose word does not move" \
            "chat-not-lit|the default again key draws textures/ui/riftal_chat_key, not textures/ui/riftal_btn_dark_focus|a Tap again key that looks like the first" \
            "chat-focus|the hover menu key draws textures/ui/riftal_btn_gold_focus, not textures/ui/riftal_btn_dark_focus|a focus plate of the gold button" \
            "chat-states|the menu key does not name the states default, hover and pressed|a key with no pressed state" \
            "host-shown|host_weather_buttons is not emptied|a weather list that is shown" \
            "host-bound|host_weather_buttons is not emptied|a weather list that keeps its visibility binding" \
            "host-content|host_weather_buttons is not emptied|a weather list that keeps a control" \
            "host-more|ui/host_options_screen.json defines|another client list changed" \
            "host-sub|the host options screen uses button.sub_command|a list file that names button.sub_command" \
            "chat-no-down|names textures/ui/riftal_chat_key_down, which the pack lacks|a pressed key whose texture is gone"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(ui_check "$fix/$file.mcpack" "$CHAT_OVERRIDE")"
  case "$out" in
    "ok "*) fail "the chat key layout check passed $what" ;;
    *"$want"*) pass "the ui check refuses $what, saying '$want'" ;;
    *) fail "the ui check refused $what without saying '$want': $out" ;;
  esac
done

for spec in "chat-no-down|on|riftal_chat_key_down.png is missing while the switch is on|a switched-on pack without the pressed key's texture" \
            "chat-slice|on|riftal_chat_key.json is not a nineslice of 3 over 12 x 12|a key texture cut with a nineslice of 4" \
            "chat-only-layout|off|ui/chat_screen.json is in the pack while the switch is off|a switched-off pack that holds the key's layout" \
            "chat-only-host|off|ui/host_options_screen.json is in the pack while the switch is off|a switched-off pack that holds the emptied weather list"; do
  IFS="|" read -r file position want what <<<"$spec"
  out="$(chat_key_check "$fix/$file.mcpack" "$position")"
  case "$out" in
    "ok "*) fail "the chat key check passed $what" ;;
    *"$want"*) pass "the chat key check refuses $what, saying '$want'" ;;
    *) fail "the chat key check refused $what without saying '$want': $out" ;;
  esac
done
out="$(chat_key_check "$chat_on" off)"
case "$out" in
  "ok "*) fail "the chat key check passed the switched-on pack as switched off" ;;
  *"is in the pack while the switch is off"*) pass "the chat key check refuses the switched-on pack as switched off, saying 'is in the pack while the switch is off'" ;;
  *) fail "the chat key check refused the switched-on pack as switched off without saying so: $out" ;;
esac
out="$(chat_key_check "$chat_off" on)"
case "$out" in
  "ok "*) fail "the chat key check passed the switched-off pack as switched on" ;;
  *"is missing while the switch is on"*) pass "the chat key check refuses the switched-off pack as switched on, saying 'is missing while the switch is on'" ;;
  *) fail "the chat key check refused the switched-off pack as switched on without saying so: $out" ;;
esac
for spec in "chat-grown|the switch grows the pack by|a switch that adds a member of its own and grows the pack past its budget" \
            "chat-stale|the version of the switched-on pack is not above|a switched-on pack whose version is not above the switched-off one"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(chat_diff_check "$chat_off" "$fix/$file.mcpack")"
  case "$out" in
    "ok "*) fail "the chat key diff check passed $what" ;;
    *"$want"*) pass "the chat key diff check refuses $what, saying '$want'" ;;
    *) fail "the chat key diff check refused $what without saying '$want': $out" ;;
  esac
done

for spec in "mn-icon.mcpack|the Plot row with '3 of 25 squares' shows the icons [], not ['c']|a Plot row whose icon waits for another row's mark" \
            "mn-news.mcpack|in white: False, where news is True|news that is never drawn white" \
            "mn-name.mcpack|reads its name as|a row name cut from the small line's field" \
            "mn-claim.mcpack|is claimed by [], not riftal_menu|a Prison Menu title that no screen claims" \
            "mn-right.mcpack|the right label ends -8 from the row's end and is aligned right, not 8 and right|a right-hand word that runs to the row's edge" \
            "mn-narrow.mcpack|the small label is at 36 and 184.0 wide, not at 36 and 300 wide at a row of 344|a small line whose label is too narrow for the longest words" \
            "mn-cell.mcpack|the icon of mark c is [80, 83]|a plot icon drawn from another cell of the glyph page" \
            "mn-stack.mcpack|the rows are not a stack that closes up where a row is missing|rows that do not close up where a row is missing" \
            "mn-mark.mcpack|is not drawn as a row|rows that wait for another button's mark"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(menu_check "$fix/$file")"
  case "$out" in
    "ok "*) fail "the menu check passed $what" ;;
    *"$want"*) pass "the menu check refuses $what, saying '$want'" ;;
    *) fail "the menu check refused $what without saying '$want': $out" ;;
  esac
done
jq '.rows[8].small = "answers, reports, your say and more things" | .rows[8].right = "Iron Row Mining Co"' "$MENU_SAMPLES_JSON" > "$fix/menu-wide.json"
out="$(menu_check "$SRC/riftal_items_RP.mcpack" "$fix/menu-wide.json")"
case "$out" in
  "ok "*) fail "the menu check passed a small line that runs into the right-hand word" ;;
  *"the widest small line and the widest right-hand word meet at a row of 344"*) pass "the menu check refuses a small line that runs into the right-hand word at a row of 344" ;;
  *) fail "the menu check refused a small line that runs into the right-hand word without saying where: $out" ;;
esac
for spec in "mp-claim.mcpack|is claimed by [], not riftal_map|a map title that no screen claims" \
            "mp-grass.mcpack|square 12 draws ['you'], not ['grass', 'you']|a grass block that waits for the can-add mark" \
            "mp-plus.mcpack|a can-add square with the stood mark draws|a plus that stays in place under the word you" \
            "mp-word.mcpack|square 12 reads its word as|a word you cut from the small line's field" \
            "mp-make-never.mcpack|the make button draws ['act'], not ['act', 'button']|a Make a shop chest button that waits for a mark the form never sends" \
            "mp-make-squares.mcpack|the make button is drawn for square 0|a Make a shop chest button that is also drawn for a square" \
            "mp-make-gone.mcpack|the map draws no Make a shop chest button|a map that holds no Make a shop chest button"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(map_check "$fix/$file")"
  case "$out" in
    "ok "*) fail "the map check passed $what" ;;
    *"$want"*) pass "the map check refuses $what, saying '$want'" ;;
    *) fail "the map check refused $what without saying '$want': $out" ;;
  esac
done
jq '.fields |= sub("P 185 12"; "P 185 13")' "$MAP_SAMPLES_JSON" > "$fix/map-width.json"
jq 'del(.squares[24])' "$MAP_SAMPLES_JSON" > "$fix/map-short.json"
jq '.make |= sub("\u00a7r\u00a7g\u00a7r"; "")' "$MAP_SAMPLES_JSON" > "$fix/map-make-mark.json"
jq '.make_label = "Make a shop chest for me"' "$MAP_SAMPLES_JSON" > "$fix/map-make-cut.json"
jq '.squares[0] |= sub("\u00a7r\u00a7e\u00a7r"; "")' "$MAP_SAMPLES_JSON" > "$fix/map-kind.json"
jq '.body |= (split("\n")[:3] | join("\n")) + "\nThis row is over twenty letters"' "$MAP_SAMPLES_JSON" > "$fix/map-hint-long.json"
jq '.body |= (split("\n")[:3] | join("\n")) + "\na\nb\nc\nd\ne"' "$MAP_SAMPLES_JSON" > "$fix/map-hint-rows.json"
jq '.body |= (split("\n")[:3] | join("\n")) + "\n@@@@@@@@@@@@@@@@@@@@"' "$MAP_SAMPLES_JSON" > "$fix/map-hint-wide.json"
for spec in "map-width.json|lib's field P is 13 bytes from 185|a field table whose P is a byte wider than the pack's" \
            "map-short.json|lib writes 24 squares, not 25|a map of 24 squares" \
            "map-make-mark.json|the marks of the make button after its header are|a Make a shop chest button without its mark g" \
            "map-make-cut.json|the make button reads|a Make a shop chest label the pack cuts short" \
            "map-kind.json|the marks of square 0 after its header are|a square with no kind mark" \
            "map-hint-long.json|is 31 letters and|a hint row of more than 20 letters" \
            "map-hint-rows.json|not the coin and balance, two empty lines and one to four hint rows|a hint of five rows" \
            "map-hint-wide.json|is 20 letters and 140 wide|a hint row of 20 letters wider than the box"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(map_check "$SRC/riftal_items_RP.mcpack" "$fix/$file")"
  case "$out" in
    "ok "*) fail "the map check passed $what" ;;
    *"$want"*) pass "the map check refuses $what, saying '$want'" ;;
    *) fail "the map check refused $what without saying '$want': $out" ;;
  esac
done
jq '.shop_heads[1].body |= (split("\n")[:2] | join("\n")) + "\n" + ("a stack to sell " * 30)' "$SAMPLES_JSON" > "$fix/chest-hint-long.json"
jq '.chest_price_heads[1].body |= . + " Every one of these words is another row of the hint that the box cannot hold."' "$SAMPLES_JSON" > "$fix/chest-price-long.json"
jq '.hand_here |= sub("\u00a7r\u00a7g\u00a7r"; "")' "$SAMPLES_JSON" > "$fix/chest-hand-mark.json"
jq '.shop_heads[0].body |= . + "\nA buyer is told this."' "$SAMPLES_JSON" > "$fix/chest-buyer-hint.json"
for spec in "ch-hand-listing.mcpack||the stack in the hand is not drawn on a shop chest page|a stack in the hand that waits for the listings page's mark" \
            "ch-hand-over.mcpack||is not under the boxes of a shop chest page, so it is shown while a tile is chosen|a stack in the hand drawn over a chosen tile's box" \
            "ch-hand-any.mcpack||the stack in the hand is drawn for a shop chest tile|a stack in the hand drawn for a buyer's tiles" \
            "ch-box-bare.mcpack||is not riftal_box, which holds the blocker under the stack in the hand|a shop chest box with no blocker over the stack in the hand" \
            "ch-hint-row2.mcpack||a buyer shop chest page draws its row 2, '1,234', as a hint|a hint that draws a buyer's balance" \
            "ch-hint-low.mcpack||and overlaps the button place, which starts at 178|a hint that reaches down into the button place" \
            "ch-hint-high.mcpack||the shop chest's hint stands at 90, not in the place of the page's own hint, at 70|an owner's hint that stands beside the page's own hint and not in its place" \
            "ch-hint-both.mcpack||the page's own hint is drawn with the owner's on the hold shop chest page|a page's own hint shown over the owner's hint, so the box says two texts" \
            "ch-hint-none.mcpack||a buyer's shop chest page does not say the page's own hint|a buyer's page that loses the page's own hint" \
            "|chest-hint-long.json|the hint of the hold shop chest page is|an owner's hint of more rows than the box holds" \
            "|chest-price-long.json|over the box's 70|a price page hint of more rows than its box holds" \
            "|chest-hand-mark.json|the marks of hand_here after its header are|a stack to sell here without mark g" \
            "|chest-buyer-hint.json|a buyer's shop chest page draws|a buyer's page that is sent a hint"; do
  IFS="|" read -r file samples want what <<<"$spec"
  if [ -n "$file" ]; then
    out="$(chest_check "$fix/$file")"
  else
    out="$(chest_check "$SRC/riftal_items_RP.mcpack" "$fix/$samples")"
  fi
  case "$out" in
    "ok "*) fail "the shop chest check passed $what" ;;
    *"$want"*) pass "the shop chest check refuses $what, saying '$want'" ;;
    *) fail "the shop chest check refused $what without saying '$want': $out" ;;
  esac
done
out="$(glyph_check "$fix/no-plot.mcpack")"
case "$out" in
  "ok "*) fail "the glyph check passed a pack without the plot of U+E314" ;;
  *"U+E314 holds 0 colours"*) pass "the glyph check refuses a pack without the plot of U+E314, saying 'U+E314 holds 0 colours'" ;;
  *) fail "the glyph check refused a pack without the plot without saying 'U+E314 holds 0 colours': $out" ;;
esac

for spec in "ph-box-blockerless.mcpack|a tile's box holds no blocker under its body, so a tap on it reaches the stack in the hand|a tile's box that lets a tap through to the stack in the hand" \
            "ph-box-open.mcpack|the box abox0 is shown for a chosen Go back|a price box that follows a chosen toggle and takes any button's place" \
            "ph-no-hand-mark.mcpack|a hand button shows [], not ['hand']|a stack in the hand that no button text of the plugin makes visible" \
            "ph-claim-a.mcpack|the title mark b is claimed by [], not riftal_price|a count page that no screen claims" \
            "ph-back-tabs.mcpack|a go back button shows [], not ['go back']|a Go back that waits for the tab mark" \
            "ph-hand-anywhere.mcpack|the stack in the hand is drawn under the title mark 3|a stack in the hand drawn on every page" \
            "ph-tabs-bare.mcpack|on a Price page the control tabs is hidden|tabs shown for the count pages instead of the price page" \
            "ph-sell-empty.mcpack|on a listings page with no tile the control sell_hint is shown|a sentence on how to sell drawn over an empty list's own" \
            "ph-reason-open.mcpack|the stack in the hand with Sell this shows|a reason drawn in the box beside the gold button"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(price_check "$fix/$file")"
  case "$out" in
    "ok "*) fail "the price check passed $what" ;;
    *"$want"*) pass "the price check refuses $what, saying '$want'" ;;
    *) fail "the price check refused $what without saying '$want': $out" ;;
  esac
done

for spec in "ck-menu-row.mcpack|row@server_form.riftal_btn_dark in riftal_menu_cell sends button.form_button_click with no collection_details binding|a Prison Menu row whose button has no form binding of its own" \
            "ck-tab.mcpack|off@server_form.riftal_tab_off_button in riftal_tab sends button.form_button_click with no collection_details binding|a tab button that lost its form binding" \
            "ck-bar.mcpack|bar0@server_form.riftal_bar_button in riftal_page_nav sends button.form_button_click with no collection_details binding|a page bar button that has neither the form binding nor a fixed collection_index"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(click_check "$fix/$file")"
  case "$out" in
    "ok "*) fail "the form button check passed $what" ;;
    *"$want"*) pass "the form button check refuses $what, saying '$want'" ;;
    *) fail "the form button check refused $what without saying '$want': $out" ;;
  esac
done

mkdir -p "$work/fields"
sed 's/"end": 250/"end": 251/' "$FIELDS_JSON" >"$work/fields/fields.json"
out="$(fields_check "$work/fields/fields.json")"
case "$out" in
  "ok "*) fail "the fields check passed a table that differs from fields.py" ;;
  *"differs from what screens-pack/fields.py prints"*) pass "the fields check refuses a table that differs from fields.py, saying 'differs from what screens-pack/fields.py prints'" ;;
  *) fail "the fields check refused a drifted table without saying why: $out" ;;
esac

out="$(logo_check "$fix/dim-shade.mcpack")"
case "$out" in
  "ok "*) fail "the logo check passed a shade of 10%" ;;
  *"under 3"*) pass "the logo check refuses a picture shade of 10%, saying '$out'" ;;
  *) fail "the logo check refused a shade of 10% without saying 'under 3': $out" ;;
esac

for spec in "drift-art.mcpack|differs: textures/ui/riftal_btn_dark.png|a button plate swapped for another picture" \
            "drift-form.mcpack|differs: ui/server_form.json|a form layout edited by hand"; do
  IFS="|" read -r file want what <<<"$spec"
  out="$(rebuild_check "$fix/$file")"
  case "$out" in
    "ok "*) fail "the rebuild check passed $what" ;;
    "$want"*) pass "the rebuild check refuses $what, saying '$want'" ;;
    *) fail "the rebuild check refused $what without saying '$want': $out" ;;
  esac
done

# A pack whose contents changed needs a higher version than the one at the git
# base: the merge base with origin/main, or the first parent when HEAD is on
# main itself.
base_rev="" base_err=""
if ! head_rev="$(git -C "$SRC" rev-parse --verify --quiet 'HEAD^{commit}')"; then
  base_err="HEAD is not a commit in $SRC"
elif ! merge_base="$(git -C "$SRC" merge-base HEAD origin/main 2>/dev/null)"; then
  base_err="git cannot find a merge base of HEAD and origin/main; run git fetch origin main with the full history"
elif [ "$merge_base" != "$head_rev" ]; then
  base_rev="$merge_base"
elif ! base_rev="$(git -C "$SRC" rev-parse --verify --quiet 'HEAD^1^{commit}')"; then
  base_err="HEAD is on origin/main and has no parent to compare with"
fi
prefix="$(git -C "$SRC" rev-parse --show-prefix 2>/dev/null || true)"

for name in "${NAMES[@]}"; do
  if [ -n "$base_err" ]; then
    fail "the version of $name cannot be checked: $base_err"
  elif ! git -C "$SRC" cat-file -e "$base_rev:$prefix$name" 2>/dev/null; then
    pass "$name is not at the base ${base_rev:0:12}, so any version is new"
  elif ! git -C "$SRC" show "$base_rev:$prefix$name" >"$work/base-$name" 2>"$work/base.err"; then
    fail "the version of $name cannot be checked, its base copy is unreadable: $(cat "$work/base.err")"
  elif out="$("$py" -I "$DIR/check-pack-version.py" "$work/base-$name" "$SRC/$name" 2>&1)"; then
    pass "$name is unchanged or has a higher version than at ${base_rev:0:12}"
  else
    fail "$name against ${base_rev:0:12}: $out"
  fi
done

# Generated version cases, so the check cannot decay into one that passes every
# pack: the base pack itself, a changed lang file with the version left alone,
# with only the header raised, and with the header and every module raised.
"$py" -I - "$SRC/riftal_items_RP.mcpack" "$fix" <<'PY'
import json, sys, zipfile
src = zipfile.ZipFile(sys.argv[1])

def variant(path, lang=False, header=False, modules=False):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as out:
        for info in src.infolist():
            data = src.read(info.filename)
            if lang and info.filename == "texts/en_US.lang":
                data += b"item.riftal:fixture=Fixture\n"
            if info.filename == "manifest.json":
                doc = json.loads(data)
                if header:
                    doc["header"]["version"][2] += 1
                if modules:
                    for module in doc["modules"]:
                        module["version"][2] += 1
                data = json.dumps(doc).encode()
            out.writestr(info.filename, data)

variant(sys.argv[2] + "/v-unchanged.mcpack")
variant(sys.argv[2] + "/v-no-bump.mcpack", lang=True)
variant(sys.argv[2] + "/v-header-only.mcpack", lang=True, header=True)
variant(sys.argv[2] + "/v-bumped.mcpack", lang=True, header=True, modules=True)
PY

# $1 fixture, $2 pass or fail, $3 what it is, $4 text a refusal must carry.
version_case() {
  local out
  if out="$("$py" -I "$DIR/check-pack-version.py" "$SRC/riftal_items_RP.mcpack" "$fix/$1" 2>&1)"; then
    if [ "$2" = pass ]; then
      pass "the version check passes $3"
    else
      fail "the version check passed $3"
    fi
  elif [ "$2" = fail ] && grep -qF -- "$4" <<<"$out"; then
    pass "the version check refuses $3, saying '$4'"
  else
    fail "the version check on $3 said: $out"
  fi
}
version_case v-unchanged.mcpack pass "a pack with unchanged contents"
version_case v-no-bump.mcpack fail "changed contents with the version left alone" "not above"
version_case v-header-only.mcpack fail "changed contents with only the header version raised" "a module is at"
version_case v-bumped.mcpack pass "changed contents with the header and every module raised"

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
