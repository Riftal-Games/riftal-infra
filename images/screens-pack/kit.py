"""Pieces every screen of the pack draws from: palette, png writer, button art
and layout helpers. A screen module imports what it uses from here, so a new
screen adds its own module and, where it needs a new piece of art, one function
here.
"""
import json
import os
import struct
import zlib

import fields

PIT = (0x14, 0x12, 0x1A, 255)
SLATE_DARK = (0x2B, 0x2E, 0x36, 255)
SLATE_MID = (0x4A, 0x4F, 0x5A, 255)
LANTERN_SHADE = (0xC9, 0x8A, 0x1B, 255)
BONE = (0xE8, 0xE2, 0xD6, 255)
ALARM = (0xE0, 0x45, 0x3A, 255)
ALARM_DARK = (0x8E, 0x1F, 0x1C, 255)
CLEAR = (0, 0, 0, 0)

PIT_RGB = [0.078, 0.071, 0.102]
WHITE = [1, 1, 1]
BONE_RGB = [0.91, 0.89, 0.84]
ASH = [0.667, 0.667, 0.667]
LANTERN = [1.0, 0.788, 0.235]
RED = [1.0, 0.333, 0.333]
SLATE_MID_RGB = [0.29, 0.31, 0.353]
GLYPH_PAGE = "font/glyph_E3"

FORM = "form_buttons"
TOP = {"anchor_from": "top_left", "anchor_to": "top_left"}
TITLE = {"binding_name": "#title_text"}
BUTTON_TEXT = {"binding_name": "#form_button_text", "binding_type": "collection", "binding_collection_name": FORM}
BUTTON_DETAILS = {"binding_type": "collection_details", "binding_collection_name": FORM}

BTN = "#form_button_text"
LEAD = "\u00a7r"
DRAWN = fields.mark("6")
HERE = os.path.dirname(os.path.abspath(__file__))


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


def panel_textures():
    """The frame, tag, balance plate, focus line, tab in use, close cross and the fade under a details box."""
    art = {}
    art.update(nine_slice("riftal_frame", (PIT, SLATE_DARK, SLATE_DARK, SLATE_MID), CLEAR, 8, 24))
    art.update(nine_slice("riftal_tag", (PIT, SLATE_MID), SLATE_DARK))
    art.update(nine_slice("riftal_badge", (SLATE_MID,), PIT))
    art.update(nine_slice("riftal_edge", (SLATE_MID,), CLEAR))
    art.update(nine_slice("riftal_tab_on", (SLATE_MID,), SLATE_MID))
    art.update(nine_slice("riftal_tab_on_focus", (BONE, BONE), SLATE_MID))
    for name, line, fill in (("riftal_close", SLATE_MID, SLATE_DARK), ("riftal_close_focus", ALARM, ALARM_DARK)):
        rows = rings(20, (line,), fill)
        for i in range(7):
            rows[6 + i][6 + i] = rows[6 + i][12 - i] = BONE
        art["textures/ui/%s.png" % name] = png(20, 20, rows)
    # Light behind the item picture, then a short step to half Pit under the name
    # so Ash text keeps 4.5:1 over the picture's lightest pixels.
    stops = [(0, 0.1), (0.23, 0.1), (0.285, 0.55), (0.6, 0.55), (0.85, 0.88), (1, 0.92)]
    strip = []
    for i in range(32):
        at = i / 31
        (x0, y0), (x1, y1) = next(pair for pair in zip(stops, stops[1:]) if at <= pair[1][0])
        strip.append([PIT[:3] + (round(255 * (y0 + (y1 - y0) * (at - x0) / (x1 - x0))),)])
    art["textures/ui/riftal_window_fade.png"] = png(1, 32, strip)
    return art


def fade_up(name, strength):
    """A 1 x 32 strip of Pit, clear at the top and `strength` opaque at the foot."""
    rows = [[PIT[:3] + (round(255 * strength * i / 31),)] for i in range(32)]
    return {"textures/ui/%s.png" % name: png(1, 32, rows)}


def view(expr, target="#visible"):
    return {"binding_type": "view", "source_property_name": expr, "target_property_name": target}


def button_base(doc, name, texture, focus=None):
    """A client light_content_button drawn with our plate and its Bone focus form, the texture's own unless one is named."""
    focus = focus or texture + "_focus"
    doc["%s@common_buttons.light_content_button" % name] = {
        "$default_button_texture": "textures/ui/" + texture,
        "$hover_button_texture": "textures/ui/" + focus,
        "$pressed_button_texture": "textures/ui/" + focus,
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


def has(var, mark):
    return "(not ((%s - '%s') = %s))" % (var, mark, var)


def lacks(var, mark):
    return "((%s - '%s') = %s)" % (var, mark, var)


def both(a, b):
    return "(%s and %s)" % (a, b)


def strip(var, marks):
    for mark in marks:
        var = "(%s - '%s')" % (var, mark)
    return var


def box(x, y, w, h, **more):
    return {"offset": [x, y], "size": [w, h], **TOP, **more}


def image(texture, layer, where=None, **more):
    return {"type": "image", "texture": texture, "layer": layer, **(box(*where) if where else {"size": ["100%", "100%"]}), **more}


def label(text, where, layer, color=WHITE, align="left", bindings=None, **more):
    d = {"type": "label", "text": text, "layer": layer, "color": color, "text_alignment": align, **box(*where)}
    if bindings:
        d["bindings"] = bindings
    return {**d, **more}


def glyph(cell, size, **more):
    """A 9 x 9 icon of the glyph page, drawn at `size`."""
    col, row = cell
    return {"type": "image", "texture": GLYPH_PAGE, "uv": [col * 16, row * 16 + 3], "uv_size": [9, 9], "size": [size, size], **more}


def line_of(where, line, color, align, layer, wide=False, bindings=None):
    """One line of a longer text in a box one line tall; the rest is clipped.

    A wide inner label is 250 wide with its right edge on the box's, so the line
    before it does not wrap and a right aligned line lands on the edge.
    """
    inner = {"type": "label", "text": "#form_text", "layer": 1, "color": color, "text_alignment": align,
             "size": [250, "default"] if wide else ["100%", "default"],
             "offset": ["100% - 250px" if wide else 0, -(line - 1) * 10], **TOP}
    if bindings:
        inner["bindings"] = bindings
    return {"type": "panel", "clips_children": True, "layer": layer, **box(*where), "controls": [{"line": inner}]}


def scroller(where, content, layer=4):
    return {"type": "panel", "layer": layer, **box(*where), "controls": [{"scroll@common.scrolling_panel": {
        "$show_background": False,
        "$allow_scrolling_even_when_content_fits": False,
        "$scrolling_content": content,
        "$scrolling_pane_size": ["100% - 4px", "100%"],
        "$scrolling_pane_offset": [0, 0],
        "$scroll_size": [4, "100%"],
        "$scroll_bar_left_padding_size": [0, 0],
        "$scroll_bar_right_padding_size": [0, 0],
        "size": ["100%", "100%"], **TOP}}]}


def close_button(doc):
    """The cross at the panel's top right; its target is 32 x 32 around the 20 x 20 art."""
    def art(texture):
        return image("textures/ui/" + texture, 1, (6, 6, 20, 20))
    doc["riftal_close"] = {
        "type": "button", "layer": 12, "size": [32, 32], "offset": ["100% - 38px", -13], **TOP,
        "default_control": "default", "hover_control": "hover", "pressed_control": "pressed", "sound_name": "random.click",
        "button_mappings": [
            {"from_button_id": "button.menu_select", "to_button_id": "button.menu_exit", "mapping_type": "pressed"},
            {"from_button_id": "button.menu_ok", "to_button_id": "button.menu_exit", "mapping_type": "focused"},
        ],
        "controls": [{"default": art("riftal_close")}, {"hover": art("riftal_close_focus")},
                     {"pressed": art("riftal_close_focus")}],
    }


def panel_parts(balance_line=True):
    """The fill, the frame, the balance and the cross; a screen adds its own tag."""
    parts = [
        {"solid": image("textures/ui/White", 1, color=PIT_RGB)},
        {"frame": image("textures/ui/riftal_frame", 3)},
    ]
    if balance_line:
        parts.append({"badge": {"type": "panel", "layer": 5, **box("100% - 112px", -6, 72, 18), "controls": [
            {"back": image("textures/ui/riftal_badge", 1)},
            {"amount": line_of((4, 4, 64, 10), 1, WHITE, "center", 3)}]}})
    return parts + [{"close@server_form.riftal_close": {}}]


def pre(n):
    return "('%%.%ds' * %s)" % (n, BTN)


def cut(span):
    """The bytes of a field, from the whole button text: the text to its end less the text to its start."""
    start, end = span
    return pre(end) if start == 0 else "(%s - %s)" % (pre(end), pre(start))


def lead(expr):
    return "('%s' + %s)" % (LEAD, expr)


def field(span, tag):
    """A field with the filler and its letter or mark taken off, led by the invisible reset."""
    return "((%s - '%s') - '%s')" % (lead(cut(span)), fields.FILLER, tag)


def after_letter(span):
    """A field with the filler and its first byte, the letter, taken off by position.

    Subtracting the letter takes away every copy of it, so a value that holds the
    letter itself, "3 levels" in the field `l`, would lose it. The text up to the
    letter is taken out of the led text, so the reset stays in front of the value.
    """
    return "((%s - %s) - '%s')" % (lead(pre(span[1])), pre(span[0] + 1), fields.FILLER)


def item_number(span, letter):
    """The one field read as a number."""
    return "(((%s - '%s') - '%s') * 1)" % (cut(span), fields.FILLER, letter)


def flat_icon():
    """Bindings of the button's own flat picture, shown while the item has no number."""
    return [
        {"binding_name": "#form_button_texture", "binding_name_override": "#texture",
         "binding_type": "collection", "binding_collection_name": FORM},
        {"binding_name": "#form_button_texture_file_system", "binding_name_override": "#texture_file_system",
         "binding_type": "collection", "binding_collection_name": FORM},
        BUTTON_TEXT,
        view(both("(not (#texture = ''))", lacks(BTN, DRAWN))),
    ]


def drawn_icon(where, layer, aux):
    """The client's own item drawing, fed the item number the expression reads from the button's text."""
    return {"type": "custom", "renderer": "inventory_item_renderer", "layer": layer, **box(*where),
            "bindings": [BUTTON_TEXT, view(has(BTN, DRAWN)), view(aux, "#item_id_aux")]}


def caption(words, y, layer=5, wide=60):
    return label(words, (8, y, wide, 10), layer, ASH)


def value(y, expr, target, layer=5, color=WHITE, extra=None):
    bindings = [BUTTON_TEXT, view(expr, target)] + ([view(extra)] if extra else [])
    return label(target, (68, y, "100% - 76px", 10), layer, color, "right", bindings)


def follows(name):
    return {"binding_type": "view", "source_control_name": name, "source_property_name": "#toggle_state",
            "target_property_name": "#visible"}


def gold_button(doc, name, content, test):
    button_item(doc, name, "riftal_btn_gold", content, test, focus_magnet_enabled=False, focus_wrap_enabled=False,
                size=[100, 30])


def gold_content(doc, name, kids):
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"row": {"type": "stack_panel", "orientation": "horizontal", "layer": 4, "size": ["100%c", 10],
                 "anchor_from": "center", "anchor_to": "center", "controls": kids}}]}


def marked(var, marks):
    """True when the text holds any of the marks; a mark is taken out of the text wherever it stands."""
    return has(var, marks[0]) if len(marks) == 1 else "(not (%s = %s))" % (strip(var, marks), var)


def under_title(marks, controls):
    """Controls drawn for the titles that hold one mark, or any of a list of marks."""
    test = marked("#title_text", marks if isinstance(marks, list) else [marks])
    return {"type": "panel", "layer": 5, "size": ["100%", "100%"], "bindings": [TITLE, view(test)], "controls": controls}


def details_backdrop():
    """The details box's fill, picture, fade under the text and edge."""
    return [
        {"solid": image("textures/ui/White", 1, color=PIT_RGB)},
        {"picture_box": {"type": "panel", "clips_children": True, "layer": 1, "size": ["100%", "100%"], "controls": [
            {"picture": {"type": "image", "texture": "textures/ui/riftal_window", "keep_ratio": True, "fill": True,
                         "layer": 1, "size": ["100%", "100%"], "anchor_from": "center", "anchor_to": "center"}}]}},
        {"fade": image("textures/ui/riftal_window_fade", 2, keep_ratio=False)},
        {"edge": image("textures/ui/riftal_edge", 3)},
    ]


def item_page_textures():
    """The art every page with a list and a details box draws."""
    art = button_textures()
    art.update(panel_textures())
    with open(os.path.join(HERE, "window.png"), "rb") as f:
        art["textures/ui/riftal_window.png"] = f.read()
    return art


def title_tag(mark, text, width, icon_cell, also=()):
    """The title's tag, shown for its own title mark only; the text is the title less the mark."""
    return {"tag_" + mark_name(mark): {"type": "panel", "layer": 5, "size": [width, 22], "offset": [12, -8], **TOP,
            "bindings": [TITLE, view(has("#title_text", mark))], "controls": [
                {"back": image("textures/ui/riftal_tag", 1)},
                {"icon": glyph(icon_cell, 18, layer=4, offset=[5, 2], **TOP)},
                {"text": label("#title_shown", (27, 7, width - 35, 10), 3, BONE_RGB,
                               bindings=[TITLE, view(strip("#title_text", [mark, *also]), "#title_shown")])}]}}


def mark_name(mark):
    return mark[3]
