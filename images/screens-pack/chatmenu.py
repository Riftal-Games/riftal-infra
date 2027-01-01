"""The Menu key on the chat screen, ui/chat_screen.json.

One key, 58 x 30, sits at the top right of the chat screen under the header, over
the ends of the top three chat lines and clear of the header, Exit, the text box,
the send arrow and the phone keyboard. A tap sends /menu as if it were typed.

The client's send action sends the text of the text box named #message_text_box,
so two hidden boxes of that name are stacked over the key: the upper selects and
passes the tap on, the lower sends. Both hold the line in an invisible label. A
panel above them closes the phone keyboard and also passes the tap on. The key is
added to the client's own chat_screen_content through a modification, so the
client's text box, send button, scrolling and suggestions stay its own.

The art is three textures: the key, the key pressed, and a 16 x 16 icon of which
the key draws columns 0 to 8 and rows 3 to 11. The focus plate is the form
buttons' dark focus plate.
"""
import json

import kit

NAMESPACE = "chat"
# A line that starts with the slash alone is not sent; a leading space is, and the
# client takes it off before the line goes out.
LINE = "(' /menu')"
WIDTH = 58
HEIGHT = 30
# Under the chat header, which is 22 high.
OFFSET = [-4, 24]

KEY = "textures/ui/riftal_chat_key"
KEY_DOWN = "textures/ui/riftal_chat_key_down"
ICON = "textures/ui/riftal_icon_menu"
FOCUS = "textures/ui/riftal_btn_dark_focus"

SLATE_LIT = (0x8A, 0x91, 0xA0, 255)
LANTERN = (0xFF, 0xC9, 0x3C, 255)

SELECT = "button.menu_select"
CONFIRM = "button.menu_ok"
KEYBOARD_UP = {"binding_name": "#keyboard_being_used", "binding_name_override": "#visible"}


def grid(width, height, fill):
    return [[fill] * width for _ in range(height)]


def ring(g, depth, color, sides="tlbr"):
    h, w = len(g), len(g[0])
    for x in range(depth, w - depth):
        if "t" in sides:
            g[depth][x] = color
        if "b" in sides:
            g[h - 1 - depth][x] = color
    for y in range(depth, h - depth):
        if "l" in sides:
            g[y][depth] = color
        if "r" in sides:
            g[y][w - 1 - depth] = color


def across(g, y, color):
    for x in range(1, len(g[0]) - 1):
        g[y][x] = color


def key(pressed=False):
    """A dark key with a lit top edge and a two row Lantern shade lip; pressed, the top row is dark and the lip one row."""
    g = grid(12, 12, kit.SLATE_DARK)
    ring(g, 0, kit.PIT)
    ring(g, 1, kit.SLATE_MID, "lr")
    across(g, 1, SLATE_LIT)
    across(g, 9, kit.LANTERN_SHADE)
    across(g, 10, kit.LANTERN_SHADE)
    g[1][1] = g[1][10] = g[10][1] = g[10][10] = kit.PIT
    if pressed:
        across(g, 1, kit.PIT)
        across(g, 2, SLATE_LIT)
        g[2][1] = g[2][10] = kit.PIT
        across(g, 9, kit.SLATE_DARK)
        g[9][1] = g[9][10] = kit.SLATE_MID
    return g


def icon():
    """Three Lantern dots, each with a Bone bar, on a Pit tile with cut corners."""
    g = grid(16, 16, kit.CLEAR)
    for y in range(3, 12):
        for x in range(9):
            g[y][x] = kit.PIT
    for y in (4, 7, 10):
        g[y][1] = LANTERN
        for x in range(3, 8):
            g[y][x] = kit.BONE
    g[3][0] = g[3][8] = g[11][0] = g[11][8] = kit.CLEAR
    return g


def plate(name, g):
    side = json.dumps({"nineslice_size": 3, "base_size": [12, 12]}, separators=(",", ":")).encode()
    return {"textures/ui/%s.png" % name: kit.png(12, 12, g), "textures/ui/%s.json" % name: side}


def textures():
    art = {}
    art.update(plate("riftal_chat_key", key()))
    art.update(plate("riftal_chat_key_down", key(True)))
    art["textures/ui/riftal_icon_menu.png"] = kit.png(16, 16, icon())
    return art


def face(texture, pressed):
    """The key in one state; pressed, the icon and the word sit one pixel lower."""
    drop = 1 if pressed else 0
    return {"type": "image", "texture": texture, "size": ["100%", "100%"], "controls": [
        {"icon": {"type": "image", "texture": ICON, "uv": [0, 3], "uv_size": [9, 9], "size": [18, 18],
                  "offset": [6, 5 + drop], "layer": 3, **kit.TOP}},
        {"word": {"type": "label", "text": "Menu", "localize": False, "layer": 3, "color": kit.WHITE,
                  "font_scale_factor": 1, "size": ["default", "default"], "offset": [28, 10 + drop], **kit.TOP}}]}


def deselect_panel():
    """Closes the phone keyboard on a tap and lets the tap go on to the boxes below."""
    mapping = {"to_button_id": "button.text_edit_box_deselected", "mapping_type": "pressed", "consume_event": False}
    return {"type": "input_panel", "size": ["100%", "100%"], "layer": 3, "consume_hover_events": False,
            "button_mappings": [{"from_button_id": t, **mapping} for t in (SELECT, CONFIRM)],
            "bindings": [KEYBOARD_UP]}


def document():
    doc = {"namespace": NAMESPACE}

    doc["riftal_cmd_text"] = {
        "type": "label", "text": "#item_name", "visible": False, "localize": False,
        "property_bag": {"#property_field": "#item_name"},
        "bindings": [{"binding_type": "view", "source_property_name": "$command",
                      "target_property_name": "#item_name"}]}

    doc["riftal_cmd_box"] = {
        "type": "edit_box", "size": ["100%", "100%"], "text_box_name": "#message_text_box",
        "text_control": "command", "max_length": 512, "enabled": True, "always_listening": True,
        "button_mappings": [{"from_button_id": SELECT, "to_button_id": "$action",
                             "mapping_type": "pressed", "consume_event": "$consume"}],
        "controls": [{"command@chat.riftal_cmd_text": {}}]}

    doc["riftal_menu_key"] = {
        "type": "panel", "size": [WIDTH, HEIGHT], "layer": 7, "$command": LINE,
        "anchor_from": "top_right", "anchor_to": "top_right", "offset": OFFSET,
        "controls": [
            {"send@chat.riftal_cmd_box": {"layer": 1, "$action": "button.send", "$consume": True}},
            {"select@chat.riftal_cmd_box": {
                "layer": 2, "$action": "button.text_edit_box_selected", "$consume": False,
                "default_control": "default", "hover_control": "hover", "pressed_control": "pressed",
                "controls": [
                    {"command@chat.riftal_cmd_text": {}},
                    {"default": face(KEY, False)},
                    {"hover": face(FOCUS, False)},
                    {"pressed": face(KEY_DOWN, True)}]}},
            {"close_keyboard": deselect_panel()}]}

    doc["chat_screen_content"] = {"modifications": [
        {"array_name": "controls", "operation": "insert_back",
         "value": [{"riftal_menu_key@chat.riftal_menu_key": {}}]}]}
    return (json.dumps(doc, ensure_ascii=True, separators=(",", ":")) + "\n").encode()
