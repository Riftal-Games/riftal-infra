"""The Prison Menu key on the chat screen, ui/chat_screen.json, and ui/host_options_screen.json.

One key, 77 x 30, sits at the top right of the chat screen under the header, over
the ends of the top three chat lines and clear of the header, Exit, the text box,
the send arrow and the phone keyboard. It takes two taps, at one place.

The first tap presses the client's own command button: button.menu_navigation with
the property #button_navigation 7, which makes the client write "/weather " in the
chat box by itself, with no keyboard. The line is not in the box until after that
press, so the key cannot send it in the same tap. A second key, "Tap again", lies
under it at all times, so the pointer has hovered it before the first tap and a still
click reaches it; it sends with button.send and takes focus while the client says its
weather list is open (#host_weather_visible). The first key is on top, high above
everything the lower one draws so that its opaque plate hides the lower face, hides
while the list is open, and takes the first tap alone. The server
takes the line as the Prison Menu.

The client's weather list would open at that moment and take focus, so
ui/host_options_screen.json empties it: the second key is then the only thing to
focus, and a tap with a still pointer, the A button or Enter all land on it. The
client's other command lists are not touched.

The keys are added to the client's own chat_screen_content through a modification,
so the client's text box, send button, scrolling and suggestions stay its own.

The art is two textures, the key and the key pressed, and each key's one word is a
label. The focus plate is the form buttons' dark focus plate.
"""
import json

import kit

NAMESPACE = "chat"
WIDTH = 77
HEIGHT = 30
# Under the chat header, which is 22 high.
OFFSET = [-4, 24]
NAV = "button.menu_navigation"
SEND = "button.send"
# Navigation 7 is the client's own weather command, which writes "/weather ".
WEATHER = 7
OPEN_LIST = "#host_weather_visible"
# The word of a key draws WORD_LAYER above its button. The first key is lifted above everything the Tap
# again key under it draws, its word included, and its plate is opaque, so the lower word never shows through.
WORD_LAYER = 3
UNDER = 1
OVER = UNDER + WORD_LAYER + 6

KEY = "textures/ui/riftal_chat_key"
KEY_DOWN = "textures/ui/riftal_chat_key_down"
FOCUS = "textures/ui/riftal_btn_dark_focus"

SLATE_LIT = (0x8A, 0x91, 0xA0, 255)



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


def plate(name, g):
    side = json.dumps({"nineslice_size": 3, "base_size": [12, 12]}, separators=(",", ":")).encode()
    return {"textures/ui/%s.png" % name: kit.png(12, 12, g), "textures/ui/%s.json" % name: side}


def textures():
    art = {}
    art.update(plate("riftal_chat_key", key()))
    art.update(plate("riftal_chat_key_down", key(True)))
    return art


def shown(expr, target):
    """Binds a property to the client's own weather list flag through a view expression on it."""
    return [{"binding_name": OPEN_LIST, "binding_name_override": "#shown"},
            {"binding_type": "view", "source_property_name": expr, "target_property_name": target}]


def face(texture, pressed, text):
    """The key in one state; pressed, the word sits one pixel lower. The word is centred, 8 from each end."""
    drop = 1 if pressed else 0
    return {"type": "image", "texture": texture, "size": ["100%", "100%"], "controls": [
        {"word": {"type": "label", "text": text, "localize": False, "layer": WORD_LAYER, "color": kit.WHITE,
                  "font_scale_factor": 1, "size": ["default", "default"], "offset": [0, 10 + drop],
                  "anchor_from": "top_middle", "anchor_to": "top_middle"}}]}


def button(action, text, lit, focus, layer, rest, precedence):
    """A button that maps a tap and the confirm key, as the client's own buttons do, to one action.

    lit draws the focus plate while idle. rest is the view expression that shows the whole button, and
    None for a button that is always there, under the first key, whose opaque plate hides it while the
    list is closed.
    """
    idle = FOCUS if lit else KEY
    under = rest is None
    body = {"type": "button", "size": ["100%", "100%"], "layer": layer,
            "default_control": "default", "hover_control": "hover", "pressed_control": "pressed",
            "focus_enabled": True, "focus_identifier": focus, "focus_magnet_enabled": True,
            "button_mappings": [
                {"from_button_id": "button.menu_select", "to_button_id": action, "mapping_type": "pressed", "consume_event": True},
                {"from_button_id": "button.menu_ok", "to_button_id": action, "mapping_type": "focused", "consume_event": True}],
            "controls": [{"default": face(idle, False, text)},
                         {"hover": face(FOCUS, False, text)},
                         {"pressed": face(KEY_DOWN, True, text)}]}
    if under:
        # The pointer has hovered the key since before the first tap, so a still click reaches it. It
        # only takes focus while the list is open, so it never takes the chat box's focus when chat opens.
        body["bindings"] = shown("#shown", "#focus_enabled")
    else:
        body["bindings"] = shown(rest, "#visible")
        # The pointer also hovers the key underneath.
        body["consume_hover_events"] = False
    if precedence:
        body["default_focus_precedence"] = precedence
    if action == NAV:
        body["property_bag"] = {"#button_navigation": WEATHER}
    return body


def document():
    doc = {"namespace": NAMESPACE}
    doc["riftal_menu_key"] = {
        "type": "panel", "size": [WIDTH, HEIGHT], "layer": 7,
        "anchor_from": "top_right", "anchor_to": "top_right", "offset": OFFSET,
        "controls": [{"again": button(SEND, "Tap again", True, "riftal_again_focus", UNDER, None, 10)},
                     {"menu": button(NAV, "Prison Menu", False, "riftal_menu_focus", OVER, "(not #shown)", 0)}]}
    doc["chat_screen_content"] = {"modifications": [
        {"array_name": "controls", "operation": "insert_back",
         "value": [{"riftal_menu_key@chat.riftal_menu_key": {}}]}]}
    return (json.dumps(doc, ensure_ascii=True, separators=(",", ":")) + "\n").encode()


def host_options():
    """The client's weather list, emptied so it neither draws nor takes focus."""
    doc = {"namespace": "host_options", "host_weather_buttons": {"visible": False, "bindings": [], "controls": []}}
    return (json.dumps(doc, ensure_ascii=True, separators=(",", ":")) + "\n").encode()
