#!/usr/bin/env python3
"""Rebuilds the form screens inside riftal_items_RP.mcpack.

Usage: build.py <pack> <version>      for example: build.py riftal_items_RP.mcpack 1.8.0

Opens the pack, draws the screen textures, writes ui/server_form.json, sets the
header and module versions to <version>, writes the pack back with its members
in name order, the fixed timestamp 2026-01-01 05:30 and mode 0644, and rewrites
<pack>.sha256. Every other member is kept byte for byte, so running it again on
its own output gives the same bytes. Needs python3 and Pillow.

The picture is pit.jpg beside this file: a view of the pit with no words, no
player and no HUD, cropped to the 272 x 75 box the welcome screen draws it in.

The screens the pack draws are chosen by the form's title, which the server
sends. A form titled exactly "Riftal" draws the welcome screen. Every other
title reaches the client's own list form, which the router hides only for the
titles a screen claims. To claim another title, add its screen to SCREENS with
its test, and the router, the guard around the list form and the pack
self-test follow from that one entry.
"""
import hashlib
import io
import json
import os
import sys
import zipfile

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))

PIT = (0x14, 0x12, 0x1A, 255)
SLATE_DARK = (0x2B, 0x2E, 0x36, 255)
SLATE_MID = (0x4A, 0x4F, 0x5A, 255)
SLATE_LIGHT = (0x8A, 0x91, 0xA0, 255)
BONE = (0xE8, 0xE2, 0xD6, 255)
CLEAR = (0, 0, 0, 0)
BONE_RGB = [0.91, 0.89, 0.84]

PICTURE_SIZE = (256, 71)
PICTURE_COLOURS = 32


def png(img, colours):
    out = io.BytesIO()
    img.quantize(colors=max(colours, 2), method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE).save(out, "PNG", optimize=True)
    return out.getvalue()


def indexed(img):
    """PNG bytes of a flat-colour image, as an indexed png with exactly its colours."""
    return png(img, len(img.getcolors(maxcolors=256)))


def boxed(width, height, fill, ring, highlight=None):
    img = Image.new("RGBA", (width, height), fill)
    for x in range(width):
        for y in range(height):
            if x in (0, width - 1) or y in (0, height - 1):
                img.putpixel((x, y), ring)
            elif highlight and (x == 1 or y == 1):
                img.putpixel((x, y), highlight)
    return img


def frame():
    img = Image.new("RGBA", (24, 24), SLATE_DARK)
    for x in range(24):
        for y in range(24):
            edge = min(x, y, 23 - x, 23 - y)
            if edge == 0 or edge >= 7:
                img.putpixel((x, y), PIT)
            elif edge == 1 and (x == 1 or y == 1):
                img.putpixel((x, y), SLATE_MID)
    for cx, cy in ((3, 3), (20, 3), (3, 20), (20, 20)):
        for dx in (0, 1):
            for dy in (0, 1):
                img.putpixel((cx + dx, cy + dy), SLATE_LIGHT)
    return img


def wall():
    img = Image.new("RGBA", (16, 16), PIT)
    for x in range(16):
        img.putpixel((x, 0), SLATE_DARK)
        img.putpixel((x, 8), SLATE_DARK)
    for y in range(8):
        img.putpixel((0, y), SLATE_DARK)
    for y in range(8, 16):
        img.putpixel((8, y), SLATE_DARK)
    return img


def cross():
    """A white cross the layout tints Bone, so one file serves every state."""
    img = Image.new("RGBA", (16, 16), CLEAR)
    white = (255, 255, 255, 255)
    for i in range(3, 13):
        for x in (i, i + 1):
            img.putpixel((x, i), white)
            img.putpixel((15 - x, i), white)
    return img


def picture():
    src = Image.open(os.path.join(HERE, "pit.jpg")).convert("RGB").resize(PICTURE_SIZE, Image.Resampling.LANCZOS)
    return png(src, PICTURE_COLOURS)


def nine(size, base):
    return json.dumps({"nineslice_size": size, "base_size": [base, base]}, separators=(",", ":")).encode()


def textures():
    return {
        "textures/ui/riftal_frame.png": indexed(frame()),
        "textures/ui/riftal_frame.json": nine(8, 24),
        "textures/ui/riftal_wall.png": indexed(wall()),
        "textures/ui/riftal_plate.png": indexed(boxed(12, 12, SLATE_DARK, PIT, SLATE_MID)),
        "textures/ui/riftal_plate.json": nine(4, 12),
        "textures/ui/riftal_card.png": indexed(boxed(16, 16, SLATE_DARK, PIT, SLATE_MID)),
        "textures/ui/riftal_card.json": nine(4, 16),
        "textures/ui/riftal_card_focus.png": indexed(boxed(16, 16, SLATE_MID, BONE)),
        "textures/ui/riftal_card_focus.json": nine(4, 16),
        "textures/ui/riftal_card_pressed.png": indexed(boxed(16, 16, PIT, BONE)),
        "textures/ui/riftal_card_pressed.json": nine(4, 16),
        "textures/ui/riftal_close.png": indexed(cross()),
        "textures/ui/riftal_bg_pit.png": picture(),
    }


# One entry per screen: its control name and the test that claims its title.
# ("equals", "Riftal") claims the title exactly; ("marked", mark) claims every
# title that holds the mark.
SCREENS = [("riftal_welcome", ("equals", "Riftal"))]

FORM = "form_buttons"
TITLE = {"binding_name": "#title_text"}
TOP = {"anchor_from": "top_left", "anchor_to": "top_left"}


def view(expr):
    return {"binding_type": "view", "source_property_name": expr, "target_property_name": "#visible"}


def claims(test):
    kind, text = test
    if kind == "equals":
        return "(#title_text = '%s')" % text
    return "(not ((#title_text - '%s') = #title_text))" % text


def leaves(test):
    kind, text = test
    if kind == "equals":
        return "(not (#title_text = '%s'))" % text
    return "((#title_text - '%s') = #title_text)" % text


def image(texture, x, y, w, h, layer, **more):
    d = {"type": "image", "texture": texture, "size": [w, h], "offset": [x, y], "layer": layer, **TOP}
    d.update(more)
    return d


def label(text, x, y, w, h, layer, **more):
    d = {"type": "label", "text": text, "size": [w, h], "offset": [x, y], "layer": layer,
         "color": BONE_RGB, "shadow": False, "text_alignment": "left", **TOP}
    d.update(more)
    return d


def close_state(color):
    return {"type": "image", "texture": "textures/ui/riftal_close", "size": [16, 16], "layer": 1,
            "color": color, "anchor_from": "center", "anchor_to": "center"}


def form():
    doc = {"namespace": "server_form"}
    doc["custom_input"] = {"$max_text_edit_length": 9000}
    doc["main_screen_content"] = {
        "type": "panel", "size": [0, 0],
        "controls": [{"server_form_factory": {"type": "factory", "control_ids": {
            "long_form": "@server_form.riftal_router",
            "custom_form": "@server_form.custom_form"}}}],
    }

    # The client's list form, wrapped once per claimed title. Each wrapper is a
    # plain panel with one simple test, so an ordinary title passes them all.
    guarded = {"vanilla_form@server_form.long_form": {}}
    for index, (_, test) in reversed(list(enumerate(SCREENS))):
        guarded = {"keep_%d" % index: {
            "type": "panel", "size": ["100%", "100%"],
            "bindings": [TITLE, view(leaves(test))], "controls": [guarded]}}
    doc["riftal_router"] = {
        "type": "panel", "size": [288, 200],
        "controls": [guarded] + [{"screen_%d@server_form.%s" % (i, name): {}} for i, (name, _) in enumerate(SCREENS)],
    }

    doc["riftal_button_base@common_buttons.light_content_button"] = {
        "$pressed_button_name": "button.form_button_click",
        "$default_button_texture": "textures/ui/riftal_card",
        "$hover_button_texture": "textures/ui/riftal_card_focus",
        "$pressed_button_texture": "textures/ui/riftal_card_pressed",
        "$locked_button_texture": "textures/ui/riftal_card",
        "$button_content_size": ["100%", "100%"],
        "$button_content": "server_form.riftal_label_plain",
        **TOP,
        "bindings": [{"binding_type": "collection_details", "binding_collection_name": FORM}],
    }
    doc["riftal_label_plain"] = label(
        "#form_button_text", 0, 0, "100%", "default", 2,
        bindings=[{"binding_name": "#form_button_text", "binding_type": "collection", "binding_collection_name": FORM}],
        anchor_from="center", anchor_to="center", text_alignment="center", max_size=["100%", 20])

    doc["riftal_close"] = {
        "type": "button", "size": [20, 20], "layer": 10, "offset": [-7, 8],
        "anchor_from": "top_right", "anchor_to": "top_right",
        "default_control": "default", "hover_control": "hover", "pressed_control": "pressed",
        "sound_name": "random.click",
        "button_mappings": [
            {"from_button_id": "button.menu_select", "to_button_id": "button.menu_exit", "mapping_type": "pressed"},
            {"from_button_id": "button.menu_ok", "to_button_id": "button.menu_exit", "mapping_type": "focused"},
        ],
        "controls": [
            {"default": close_state(BONE_RGB)},
            {"hover": close_state([1.0, 1.0, 1.0])},
            {"pressed": close_state([0.54, 0.57, 0.63])},
        ],
    }

    doc["riftal_welcome_item"] = {
        "type": "panel", "size": [138, 32],
        "controls": [{"btn@server_form.riftal_button_base": {"size": [134, 32]}}],
    }
    doc["riftal_welcome_row"] = {
        "type": "stack_panel", "orientation": "horizontal", "size": [276, 32], "offset": [8, 158], "layer": 7, **TOP,
        "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_welcome_item"}},
        "collection_name": FORM,
        "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}],
    }
    doc["riftal_welcome"] = {
        "type": "panel", "size": [288, 200],
        "bindings": [TITLE, view(claims(SCREENS[0][1]))],
        "controls": [
            {"frame": image("textures/ui/riftal_frame", 0, 0, 288, 200, 1)},
            {"wall": image("textures/ui/riftal_wall", 8, 8, 272, 184, 2, tiled=True)},
            {"picture": image("textures/ui/riftal_bg_pit", 8, 29, 272, 75, 3, keep_ratio=False)},
            {"logo": image("textures/ui/riftal_logo", 112, 10, 64, 16, 5)},
            {"plate": image("textures/ui/riftal_plate", 8, 106, 272, 48, 4)},
            {"body": label("#form_text", 14, 108, 260, 44, 6, color=[1, 1, 1])},
            {"buttons@server_form.riftal_welcome_row": {}},
            {"close@server_form.riftal_close": {}},
        ],
    }
    return (json.dumps(doc, indent="\t", ensure_ascii=True) + "\n").encode()


def main(argv):
    if len(argv) != 3:
        sys.stderr.write(__doc__)
        return 2
    pack, version = argv[1], [int(part) for part in argv[2].split(".")]
    with zipfile.ZipFile(pack) as z:
        files = {i.filename: z.read(i.filename) for i in z.infolist() if not i.is_dir()}
    files.update(textures())
    files["ui/server_form.json"] = form()
    manifest = json.loads(files["manifest.json"])
    manifest["header"]["version"] = version
    for module in manifest["modules"]:
        module["version"] = version
    files["manifest.json"] = json.dumps(manifest, indent="\t").encode()
    with zipfile.ZipFile(pack, "w", zipfile.ZIP_DEFLATED) as z:
        for name in sorted(files):
            info = zipfile.ZipInfo(name, (2026, 1, 1, 5, 30, 0))
            info.create_system = 3
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, files[name])
    with open(pack, "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()
    with open(pack + ".sha256", "w") as f:
        f.write("%s  %s\n" % (digest, os.path.basename(pack)))
    print("%s %s %d bytes sha256 %s" % (os.path.basename(pack), argv[2], os.path.getsize(pack), digest))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
