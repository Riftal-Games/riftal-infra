"""Pieces every screen of the pack draws from: palette, png writer, button art
and layout helpers. A screen module imports what it uses from here, so a new
screen adds its own module and, where it needs a new piece of art, one function
here.
"""
import json
import struct
import zlib

PIT = (0x14, 0x12, 0x1A, 255)
SLATE_DARK = (0x2B, 0x2E, 0x36, 255)
SLATE_MID = (0x4A, 0x4F, 0x5A, 255)
LANTERN_SHADE = (0xC9, 0x8A, 0x1B, 255)
BONE = (0xE8, 0xE2, 0xD6, 255)

PIT_RGB = [0.078, 0.071, 0.102]
WHITE = [1, 1, 1]

FORM = "form_buttons"
TOP = {"anchor_from": "top_left", "anchor_to": "top_left"}
TITLE = {"binding_name": "#title_text"}
BUTTON_TEXT = {"binding_name": "#form_button_text", "binding_type": "collection", "binding_collection_name": FORM}
BUTTON_DETAILS = {"binding_type": "collection_details", "binding_collection_name": FORM}


def chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))


def png(width, height, rows):
    """A png of RGBA pixel rows: indexed when every pixel is opaque, else 8 bit RGBA.

    The palette follows first appearance and the deflate level is fixed, so the
    same pixels always give the same bytes.
    """
    flat = [p for row in rows for p in row]
    head = struct.pack(">IIBBBBB", width, height, 8, 3 if all(p[3] == 255 for p in flat) else 6, 0, 0, 0)
    if head[9] == 3:
        palette = list(dict.fromkeys(flat))
        scan = [bytes([0]) + bytes(palette.index(p) for p in row) for row in rows]
        extra = chunk(b"PLTE", b"".join(bytes(p[:3]) for p in palette))
    else:
        scan = [bytes([0]) + b"".join(bytes(p) for p in row) for row in rows]
        extra = b""
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + extra
            + chunk(b"IDAT", zlib.compress(b"".join(scan), 9)) + chunk(b"IEND", b""))


def rings(size, lines, fill):
    """A square whose outer rings are the given colours, one pixel each, round a flat fill."""
    def at(x, y):
        depth = min(x, y, size - 1 - x, size - 1 - y)
        return lines[depth] if depth < len(lines) else fill
    return [[at(x, y) for x in range(size)] for y in range(size)]


def nine_slice(name, lines, fill, slice_size=4, size=12):
    """The texture and the json beside it that tells the client where its corners end."""
    side = json.dumps({"nineslice_size": slice_size, "base_size": [size, size]}, separators=(",", ":")).encode()
    return {"textures/ui/%s.png" % name: png(size, size, rings(size, lines, fill)),
            "textures/ui/%s.json" % name: side}


def button_textures():
    """Dark and gold buttons with a Slate mid line, and their Bone focus forms."""
    art = {}
    art.update(nine_slice("riftal_btn_dark", (SLATE_MID,), SLATE_DARK))
    art.update(nine_slice("riftal_btn_dark_focus", (BONE, BONE), SLATE_DARK))
    art.update(nine_slice("riftal_btn_gold", (SLATE_MID,), LANTERN_SHADE))
    art.update(nine_slice("riftal_btn_gold_focus", (BONE, BONE), LANTERN_SHADE))
    return art


def fade_up(name, strength):
    """A 1 x 32 strip of Pit, clear at the top and `strength` opaque at the foot."""
    rows = [[PIT[:3] + (round(255 * strength * i / 31),)] for i in range(32)]
    return {"textures/ui/%s.png" % name: png(1, 32, rows)}


def view(expr, target="#visible"):
    return {"binding_type": "view", "source_property_name": expr, "target_property_name": target}


def button_base(doc, name, texture):
    """A client light_content_button drawn with our plate and its Bone focus form."""
    doc["%s@common_buttons.light_content_button" % name] = {
        "$default_button_texture": "textures/ui/" + texture,
        "$hover_button_texture": "textures/ui/%s_focus" % texture,
        "$pressed_button_texture": "textures/ui/%s_focus" % texture,
        "$locked_button_texture": "textures/ui/" + texture,
        "$button_image_size": ["100%", "100%"],
        "$pressed_button_name": "button.form_button_click",
        "$button_content_size": ["100%", "100%"],
        "$button_content": "common.empty_panel",
        "$button_pressed_offset": [0, 0],
        "$default_state_border_visible": False,
        "$hover_state_border_visible": False,
        "$pressed_state_border_visible": False,
        "$locked_state_border_visible": False,
        **TOP,
    }


def button_label(doc, name, color):
    """The text of one button of the form, centred on its plate."""
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [{"text": {
        "type": "label", "text": "#t", "layer": 4, "color": color, "text_alignment": "center",
        "size": ["100%", "default"], "max_size": ["100%", 20], "anchor_from": "center", "anchor_to": "center",
        "bindings": [BUTTON_TEXT, view("#form_button_text", "#t")]}}]}


def button_item(doc, name, base, content, test, **more):
    """One button of the form, shown only for the texts the test accepts."""
    doc["%s@server_form.%s" % (name, base)] = {
        "$button_content": "server_form." + content, "size": ["100%", "100%"],
        "bindings": [BUTTON_DETAILS, BUTTON_TEXT, view(test)], **more}


def button_row(box_offset, box_size, item):
    """The form's buttons laid out in a box; each is shown or hidden by its own test."""
    return {"type": "stack_panel", "orientation": "horizontal", "layer": 7,
            "factory": {"name": "buttons", "control_ids": {"button": "server_form." + item}},
            "collection_name": FORM,
            "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}],
            "offset": box_offset, "size": box_size, **TOP}
