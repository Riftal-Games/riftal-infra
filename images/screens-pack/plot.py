"""The plot map (riftal-pm docs/design/tap.md 4.5): a form whose title carries mark c
draws the 25 squares of the viewer's reserved plot as a 5 by 5 grid on the left, and
the chosen square's box on the right, the gang page's box with its own hint.

A square is a button whose text is a gang row's (gang.py), then mark 1, the button
mark (4, 7, c or none), one kind mark and, on the square the viewer stands on, mark f.
The form sends exactly 25, north-west first, row by row, and the pack draws each by
its place in the list: square i stands in column i % 5 and row i // 5. The kind is
found by its mark: a is the client's own grass block, b a Lantern plus, and e, which
the pack never reads, stays an empty slot. Mark f puts the word the right field holds
on a Pit plate at the square's foot. A square is 36 across and the gaps are 2, as the
gang rows', so the grid is 188 square and fills the panel's height between its tag
and its foot at the smallest window. It stands centred in the room beside the box.

Squares are radio toggles of a group of their own and tapping the chosen one again
leaves none chosen; a box follows its toggle and the box's text, button and reason
are the gang page's. Nothing is chosen when the page opens, and the hint stands in
the box's place. The page sends no Go back and no tabs.

A 26th button, after the squares and carrying mark g, is the gold "Make a shop chest"
or, in its place, the reason it cannot be made. It is drawn in the box's button place
under the hint's rows, as the auction page draws "Sell this" but with no picture or
text of its own, and it stands under the boxes, which cover it and take its taps while a square is
chosen. A map that sends no such button shows the 25 squares and the hint, with nothing drawn in the button place.
"""
import fields
import gang
import kit
import price
import runes
from kit import LANTERN, TOP, WHITE
from kit import both, box, has, image, label, lacks, view

NAME = "riftal_map"
CLAIM = ("marked", ["c"])

M = fields.mark
MAP = M("c")
ROW, YOURS, ADD, HERE, MAKE = (M(c) for c in "1abfg")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

SIDE = fields.MAP_SIDE
SQUARE, GAP = 36, 2
PITCH = SQUARE + GAP
GRID = SIDE * SQUARE + (SIDE - 1) * GAP
# U+E314, the plot, is cell 20 of the glyph page: column 4 of row 1.
GLYPH_CELL = (4, 1)
GRASS = "textures/blocks/grass_side_carried"
# The plus is two bars 12 long and 2 thick, crossing at the square's centre, 4 higher where the word "you" takes the foot.
PLUS, PLUS_THICK = 12, 2
YOU_PLATE = (5, 22, 26, 12)


def textures():
    return kit.item_page_textures()


def plus(name, lift, test):
    middle = (SQUARE - PLUS) // 2
    cross = (SQUARE - PLUS_THICK) // 2
    return {name: {"type": "panel", "layer": 4, "size": ["100%", "100%"], "bindings": [BTEXT, view(test)], "controls": [
        {"across": image("textures/ui/White", 1, (middle, cross - lift, PLUS, PLUS_THICK), color=LANTERN)},
        {"down": image("textures/ui/White", 1, (cross, middle - lift, PLUS_THICK, PLUS), color=LANTERN)}]}}


def content(doc):
    doc["riftal_map_content"] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"grass": image(GRASS, 3, (2, 2, 32, 32), bindings=[BTEXT, view(has(BTN, YOURS))])},
        plus("plus", 0, both(has(BTN, ADD), lacks(BTN, HERE))),
        plus("plus_here", 4, both(has(BTN, ADD), has(BTN, HERE))),
        {"you": {"type": "panel", "layer": 5, **box(*YOU_PLATE), "bindings": [BTEXT, view(has(BTN, HERE))], "controls": [
            {"back": image("textures/ui/riftal_badge", 1)},
            {"word": label("#rt", (0, 2, "100%", 10), 2, WHITE, "center", [BTEXT, view(gang.RIGHT_T, "#rt")])}]}},
    ]}


def toggles(doc):
    content(doc)
    for name, plate in (("off", "riftal_btn_dark"), ("off_hover", "riftal_btn_dark_focus"),
                        ("on", "riftal_tab_on"), ("on_hover", "riftal_tab_on_focus")):
        gang.row_state(doc, "riftal_map_" + name, plate, "riftal_map_content")
    doc["riftal_map_pick@common.toggle"] = {
        "$toggle_name": "riftal_map_group", "$radio_toggle_group": True, "$toggle_default_state": False,
        "$toggle_binding_type": "none",
        "$unchecked_control": "server_form.riftal_map_off", "$checked_control": "server_form.riftal_map_on",
        "$unchecked_hover_control": "server_form.riftal_map_off_hover", "$checked_hover_control": "server_form.riftal_map_on_hover",
        "$unchecked_locked_control": "server_form.riftal_map_off", "$unchecked_locked_hover_control": "server_form.riftal_map_off_hover",
        "$checked_locked_control": "server_form.riftal_map_on", "$checked_locked_hover_control": "server_form.riftal_map_on_hover",
        "$toggle_group_default_selected": -1,
        "size": [SQUARE, SQUARE], **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
        "allow_deselect": True,
        "bindings": [DETAILS, BTEXT, view(has(BTN, ROW))]}
    doc["riftal_map_cell"] = {"type": "panel", "size": [SQUARE, SQUARE], **TOP}


def make_button(doc):
    doc["riftal_make"] = {"type": "panel", "size": ["100%", "100%"], "bindings": [DETAILS, BTEXT, view(has(BTN, MAKE))], "controls": [
        {"act@server_form.riftal_gang_act_button": gang.ACT},
        {"reason": runes.in_button_place([BTEXT, view(has(BTN, gang.CANNOT))], {"text": "#why", "bindings": [BTEXT, view(gang.ACT_T, "#why")]})}]}


def box_of_square(doc):
    # The box takes the hover of what it covers, so a tap in a chosen square's blank button place never reaches the
    # Make a shop chest button beneath.
    doc["riftal_map_box"] = {"type": "input_panel", "size": ["100%", "100%"], "layer": 8, "consume_hover_events": True, "controls": [
        {"body@server_form.riftal_gang_body": {"bindings": [BTEXT, view(has(BTN, ROW))]}}]}


def squares_and_boxes():
    """The 25 squares by place and the boxes that follow their toggles, all written out by index."""
    cells, boxes = [], []
    for i in range(fields.MAP_SQUARES):
        at = [i % SIDE * PITCH, i // SIDE * PITCH]
        cells.append({"mrow%d@server_form.riftal_map_cell" % i: {
            "collection_index": i, "offset": at,
            "controls": [{"riftal_m%d@server_form.riftal_map_pick" % i: {"$toggle_group_forced_index": i}}]}})
        boxes.append({"mbox%d@server_form.riftal_map_box" % i: {
            "collection_index": i, "bindings": price.chosen_row("riftal_m%d" % i)}})
    return cells, boxes


def controls(doc):
    toggles(doc)
    make_button(doc)
    box_of_square(doc)
    cells, boxes = squares_and_boxes()
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": gang.PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [kit.TITLE],
        "controls": kit.panel_parts() + [
            kit.title_tag(MAP, fields.TITLE_MARKS["c"], fields.tag_width("c"), GLYPH_CELL),
            {"room": {"type": "panel", "layer": 4, **box(12, 24, "100% - 170px", GRID), "controls": [
                {"grid": {"type": "collection_panel", "collection_name": kit.FORM, "size": [GRID, GRID],
                          "anchor_from": "top_middle", "anchor_to": "top_middle", "controls": cells}}]}},
            {"hint_edge": image("textures/ui/riftal_edge", 2, ("100% - 152px", 24, 140, "100% - 36px"))},
            {"hint": kit.line_of(("100% - 144px", 70, 124, 70), 4, kit.ASH, "center", 2)},
            {"make": {"type": "stack_panel", "orientation": "vertical", "layer": 6, **box("100% - 152px", 24, 140, "100% - 36px"),
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_make"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}]}},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"), "controls": boxes}},
        ]}
