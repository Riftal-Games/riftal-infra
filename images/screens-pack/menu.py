"""The Prison Menu (riftal-pm docs/design/screens.md 2.6): a title of mark 1 draws
a panel holding one row for each button, each the gang row's plate and text lines
with an icon at its left.

A row is a gang row's text (gang.py) with only its name, small line and right-hand
word filled, then mark 1 for a row, one icon mark, and mark 4 where the right-hand
word is news and is drawn white instead of Ash. The icon is found by its mark and not
by the row's place, since a menu whose owner is off sends one row fewer. A row is a
button, so a press anywhere on it answers the form, and the rows stand one every 38
from the panel's top, as wide as the panel less 24, in a stack that takes each button
the form has. There is no balance, body or details box.
"""
import fields
import gang
import kit
from kit import ASH, TOP, WHITE
from kit import box, glyph, has, label, lacks, view

NAME = "riftal_menu"
CLAIM = ("marked", ["1"])

M = fields.mark
ROW, NEWS = M("1"), M("4")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

# Each icon's mark, and its cell of the glyph page: the purse U+E306, the pennant U+E313,
# the plot U+E314, the book U+E30D and the sliders U+E30E.
ICONS = {"a": (6, 0), "b": (3, 1), "c": (4, 1), "d": (13, 0), "e": (14, 0)}
# The tag's icon: the stepped pit, U+E303.
TAG_CELL = (3, 0)
ROW_H, PITCH = 36, 38
ICON_AT, NAME_AT, SMALL_AT = (9, 9), (36, 7), (36, 19)


def textures():
    return kit.item_page_textures()


def content(doc):
    kids = [{"icon_%s" % code: glyph(cell, 18, layer=4, offset=list(ICON_AT), bindings=[BTEXT, view(has(BTN, M(code)))], **TOP)}
            for code, cell in ICONS.items()]
    kids += [
        {"name": label("#nm", (*NAME_AT, "100% - 44px", 10), 4, WHITE, bindings=[BTEXT, view(gang.NAME_T, "#nm")])},
        {"small": label("#sm", (*SMALL_AT, "100% - 44px", 10), 4, ASH, bindings=[BTEXT, view(gang.SMALL_T, "#sm")])},
    ]
    for name, colour, test in (("right", ASH, lacks(BTN, NEWS)), ("news", WHITE, has(BTN, NEWS))):
        kids.append({name: label("#rt", (8, 19, "100% - 16px", 10), 4, colour, "right",
                                 [BTEXT, view(gang.RIGHT_T, "#rt"), view(test)])})
    doc["riftal_menu_content"] = {"type": "panel", "size": ["100%", "100%"], "controls": kids}


def controls(doc):
    content(doc)
    # A press answers the button the form lists only where the button holds the form's binding
    # itself, as kit.button_item's buttons do; the cell's own binding does not carry to it.
    doc["riftal_menu_cell"] = {"type": "panel", "size": ["100%", PITCH], "bindings": [DETAILS, BTEXT, view(has(BTN, ROW))], "controls": [
        {"row@server_form.riftal_btn_dark": {
            "$button_content": "server_form.riftal_menu_content", "size": ["100%", ROW_H],
            "bindings": [DETAILS],
            "focus_magnet_enabled": False, "focus_wrap_enabled": False, **TOP}}]}
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": gang.PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [kit.TITLE],
        "controls": kit.panel_parts(False) + [
            kit.title_tag(M("1"), fields.TITLE_MARKS["1"], fields.tag_width("1"), TAG_CELL),
            {"rows": {"type": "stack_panel", "orientation": "vertical", "layer": 4, **box(12, 24, "100% - 24px", "100%c"),
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_menu_cell"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}]}},
        ]}
