"""The runes page (docs/design/screens.md 2.3): the things the rune in hand goes
on, as rows on the left, and the rune with its cost and one gold button on the
right, drawn for a form whose title carries mark 4.

A row is a button whose text is the tile's header and four fields more
(fields.py, RUNE_HEADER). Rows are radio toggles, each with its own forced index,
and the details box of a row follows its toggle, as a tile's does on the auction
page. A box under all of them reads the first button, so the rune, its cost and
what you have show while nothing is chosen. Every row sits in a stack that skips a
row the form does not send, so the list is as tall as its rows and scrolls only
from the sixth. Cells, boxes and their names are written out one by one, since the
client does not fill in a variable inside a list or a control's name.
"""
import fields
import kit
from kit import ASH, PIT_RGB, RED, SLATE_MID_RGB, WHITE, TOP
from kit import both, box, caption, has, image, label, lacks, line_of, view

NAME = "riftal_runes"
CLAIM = ("marked", ["4"])

M = fields.mark
RUNES, EMPTY = M("4"), M(next(iter(fields.TITLE_FLAGS)))
ROW, UPGRADE, REFILL, POOR, CANNOT = (M(c) for c in "1ab7c")
NAMED, BOXED = M("9"), M("0")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

SPAN = {**fields.offsets(), **fields.offsets(fields.RUNE_HEADER, fields.HEADER_END)}
TABLET = (12, 0)
# A row is the list's pane less the 4 pixels that keep it off the scroll bar: 244 at the full panel.
ROW_FIT = ["100% - 4px", 36]
PITCH = 38
PANEL_MAX = [422, 224]
HINT = "Pick what to put it on."

COST = kit.field(SPAN["p"], "p")
# The value of `l` can hold its own letter ("3 levels"), so it is cut by position.
LEFT = kit.after_letter(SPAN["l"])
# A row's name field is the tile's seller field.
THING_NAME = kit.field(SPAN["seller"], NAMED)
BOX_TEXT = kit.field(SPAN["box"], BOXED)
WHERE, HAS, WHY = (kit.field(SPAN[n], NAMED) for n in ("where", "has", "why"))
THING, RUNE = kit.item_number(SPAN["i"], "i"), kit.item_number(SPAN["n"], "n")
PLAIN = both(lacks(BTN, POOR), lacks(BTN, CANNOT))


def textures():
    return kit.item_page_textures()


def line(where, layer, color, align, expr, target):
    """One line of a row, clipped to its box: on a narrow row a long text is cut, never wrapped over the next line."""
    return {"type": "panel", "clips_children": True, "layer": layer, **box(*where), "controls": [{"text": label(
        target, (0, 0, "100%", 10), 1, color, align, [BTEXT, view(expr, target)])}]}


def row_lines(small):
    """A row, the pane wide and 36 high: the thing, its name, where it is and the rune it holds.

    The name ends 8 pixels short of the row's end and so does the rune held, right aligned.
    """
    return [
        {"icon": {"type": "image", "layer": 3, **box(4, 2, 32, 32), "bindings": kit.flat_icon()}},
        {"drawn": kit.drawn_icon((4, 2, 32, 32), 3, THING)},
        {"name": line((44, 7, "100% - 52px", 10), 4, WHITE, "left", THING_NAME, "#nm")},
        {"where": {**line((44, 19, "100% - 52px", 10), 4, small, "left", WHERE, "#wh"), "max_size": [96, 10]}},
        {"has": line((48, 19, "100% - 56px", 10), 5, small, "right", HAS, "#hs")},
    ]


def row_state(doc, name, plate, small):
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"plate": image("textures/ui/" + plate, 1, (0, 0, "100%", ROW_FIT[1]))},
        {"content": {"type": "panel", "layer": 2, "size": ["100%", ROW_FIT[1]], **TOP, "controls": row_lines(small)}}]}


def rows(doc):
    # Both small lines are white on the chosen row, since Ash on Slate mid is 3.5:1.
    row_state(doc, "riftal_rune_off", "riftal_btn_dark", ASH)
    row_state(doc, "riftal_rune_off_hover", "riftal_btn_dark_focus", ASH)
    row_state(doc, "riftal_rune_on", "riftal_tab_on", WHITE)
    row_state(doc, "riftal_rune_on_hover", "riftal_tab_on_focus", WHITE)
    doc["riftal_rune_pick@common.toggle"] = {
        "$toggle_name": "riftal_rune_group", "$radio_toggle_group": True, "$toggle_default_state": False,
        "$toggle_binding_type": "none",
        "$unchecked_control": "server_form.riftal_rune_off", "$checked_control": "server_form.riftal_rune_on",
        "$unchecked_hover_control": "server_form.riftal_rune_off_hover", "$checked_hover_control": "server_form.riftal_rune_on_hover",
        "$unchecked_locked_control": "server_form.riftal_rune_off", "$unchecked_locked_hover_control": "server_form.riftal_rune_off_hover",
        "$checked_locked_control": "server_form.riftal_rune_on", "$checked_locked_hover_control": "server_form.riftal_rune_on_hover",
        "size": ROW_FIT, **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
        "bindings": [DETAILS, BTEXT, view(has(BTN, ROW))]}
    # The first row stands 36 high and each later one 38, so n rows are 38n - 2 tall and five fill the list.
    doc["riftal_rune_cell0"] = {"type": "panel", "size": ["100%", ROW_FIT[1]], **TOP}
    doc["riftal_rune_cell"] = {"type": "panel", "size": ["100%", PITCH], **TOP}


def list_and_boxes(doc):
    cells, boxes = [], []
    for i in range(fields.RUNE_ROWS):
        toggle = {"$toggle_group_forced_index": i, "$toggle_group_default_selected": -1, **({"offset": [0, 2]} if i else {})}
        cells.append({"row%d@server_form.%s" % (i, "riftal_rune_cell" if i else "riftal_rune_cell0"): {
            "collection_index": i, "bindings": [BTEXT, view(has(BTN, ROW))],
            "controls": [{"riftal_r%d@server_form.riftal_rune_pick" % i: toggle}]}})
        boxes.append({"rbox%d@server_form.riftal_rune_box" % i: {
            "collection_index": i, "bindings": [kit.follows("riftal_r%d" % i)]}})
    doc["riftal_rune_list"] = {"type": "stack_panel", "orientation": "vertical", "collection_name": kit.FORM,
                               "size": ["100%", "100%c"], **TOP, "controls": cells}
    return boxes


def buttons(doc):
    for key, word, test in (("add", "Add rune", both(PLAIN, both(lacks(BTN, UPGRADE), lacks(BTN, REFILL)))),
                            ("upgrade", "Upgrade rune", both(PLAIN, has(BTN, UPGRADE))),
                            ("refill", "Refill rune", both(PLAIN, has(BTN, REFILL)))):
        kit.gold_content(doc, "riftal_rune_%s_content" % key, [
            {"word": {"type": "label", "text": word, "color": PIT_RGB, "size": ["default", 10]}}])
        kit.gold_button(doc, "riftal_rune_%s_button" % key, "riftal_rune_%s_content" % key, test)


def in_button_place(test, kid):
    return {"type": "panel", "layer": 5, **box(8, "100% - 34px", "100% - 16px", 30), "bindings": test, "controls": [{"words": {
        "type": "label", "layer": 1, "color": ASH, "text_alignment": "center", "size": ["100%", "default"],
        "anchor_from": "center", "anchor_to": "center", **kid}}]}


def body(chosen):
    """The details box. Chosen, it names the thing and ends in one of the states; not, in the hint."""
    y = {"on": "100% - 82px", "cost": "100% - 71px", "have": "100% - 60px", "rule": "100% - 49px", "left": "100% - 47px"}
    kids = kit.details_backdrop() + [
        {"rune": kit.drawn_icon(("50% - 24px", 3, 48, 48), 5, RUNE)},
        {"text": {"type": "panel", "clips_children": True, "layer": 5, **box(8, 53, "100% - 16px", "100% - 138px"), "controls": [
            {"lines": {"type": "label", "text": "#r", "layer": 1, "color": WHITE, "size": ["100%", "default"], **TOP,
                       "bindings": [BTEXT, view(BOX_TEXT, "#r")]}}]}},
        {"cost_label": caption("Level cost", y["cost"])},
        {"cost": kit.value(y["cost"], COST, "#c")},
        {"have_label": caption("You have", y["have"])},
        {"have": line_of((68, y["have"], "100% - 76px", 10), 2, WHITE, "right", 5, wide=True)},
    ]
    if not chosen:
        hint = in_button_place([kit.TITLE, view(lacks("#title_text", EMPTY))], {"text": HINT})
        return {"type": "panel", "size": ["100%", "100%"], "controls": kids + [{"hint": hint}]}
    kids += [
        {"on_label": caption("On", y["on"], wide=16)},
        {"on": label("#on", (24, y["on"], "100% - 32px", 10), 5, WHITE, "right", [BTEXT, view(THING_NAME, "#on")])},
        {"rule": image("textures/ui/White", 5, (8, y["rule"], "100% - 16px", 1), color=SLATE_MID_RGB,
                       bindings=[BTEXT, view(PLAIN)])},
        {"left_label": label("Left after", (8, y["left"], 60, 10), 5, ASH, bindings=[BTEXT, view(PLAIN)])},
        {"left": kit.value(y["left"], LEFT, "#l", extra=PLAIN)},
        {"add@server_form.riftal_rune_add_button": {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}},
        {"upgrade@server_form.riftal_rune_upgrade_button": {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}},
        {"refill@server_form.riftal_rune_refill_button": {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}},
        {"missing_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 5, "size": ["100%c", 10],
                         "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, "100% - 24px"],
                         "bindings": [BTEXT, view(has(BTN, POOR))], "controls": [
                             {"word": {"type": "label", "text": "Missing", "color": RED, "size": ["default", 10]}},
                             {"gap": {"type": "panel", "size": [4, 10]}},
                             {"amount": {"type": "label", "text": "#l", "color": RED, "size": ["default", 10],
                                         "bindings": [BTEXT, view(LEFT, "#l")]}}]}},
        {"reason": in_button_place([BTEXT, view(has(BTN, CANNOT))], {"text": "#why", "bindings": [BTEXT, view(WHY, "#why")]})},
    ]
    return {"type": "panel", "size": ["100%", "100%"], "controls": kids}


def controls(doc):
    kit.close_button(doc)
    rows(doc)
    buttons(doc)
    doc["riftal_rune_body"] = body(True)
    doc["riftal_rune_first"] = body(False)
    doc["riftal_rune_box"] = {"type": "panel", "size": ["100%", "100%"], "layer": 8, "controls": [
        {"body@server_form.riftal_rune_body": {"bindings": [BTEXT, view(has(BTN, ROW))]}}]}
    boxes = list_and_boxes(doc)
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [kit.TITLE],
        "controls": kit.panel_parts(False) + [
            kit.title_tag(RUNES, fields.TITLE_MARKS["4"], fields.tag_width("4"), TABLET, (EMPTY,)),
            {"window": {**kit.scroller((12, 24, "100% - 170px", "100% - 36px"), "server_form.riftal_rune_list"),
                        "bindings": [kit.TITLE, view(lacks("#title_text", EMPTY))]}},
            {"sentence": line_of((16, 108, "100% - 178px", 30), 3, ASH, "center", 5)},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"),
                         "controls": [{"first@server_form.riftal_rune_first": {"collection_index": 0, "layer": 2}}] + boxes}},
        ]}
