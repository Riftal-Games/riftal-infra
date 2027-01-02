"""The gang page (docs/design/screens.md 2.5): rows on the left, the chosen one on
the right, drawn for a form whose title carries mark 8 (three tabs above the list)
or mark 9 (no tabs, the list from the top of the panel).

A row is a button whose text is the fields of fields.py GANG_HEADER and then its
marks. Rows are radio toggles like the runes page's, and a box beside the list
follows each toggle. The picture of an item shows only for a row with mark 6, and
the text starts 36 pixels further in, or at the box's top when there is no picture.
Each box holds four caption and value pairs, a rule before the last, and one of a
gold button, a dark button with red words, a shortfall in red or a reason, all
words read from the button's text so the pack holds none of its own. The list and
the boxes exist once for each mark, since a box finds its toggle by name and a
name on two toggles would leave a box following the wrong one. The tabs are the
auction page's.
"""
import auction
import fields
import kit
import runes
from kit import ASH, PIT_RGB, RED, SLATE_MID_RGB, WHITE, TOP
from kit import both, box, has, image, label, lacks, line_of, view

NAME = "riftal_gang"
CLAIM = ("marked", ["8", "9"])

M = fields.mark
TABBED, BARE = M("8"), M("9")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))
ROW, DRAWN, GOLD, DARK, POOR, CANNOT = (M(c) for c in "164d7c")
NAMED, BOXED = M("9"), M("0")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

SPAN = fields.offsets(fields.GANG_HEADER)
# A row is the list's pane less the 4 pixels that keep it off the scroll bar.
ROW_FIT = ["100% - 4px", 36]
PITCH = 38
PANEL_MAX = [422, 224]
# U+E313 is cell 19 of the glyph page: column 3 of row 1.
GLYPH_CELL = (3, 1)
ACT = auction.ACT
CALM = both(lacks(BTN, POOR), lacks(BTN, CANNOT))

NAME_T, SMALL_T, RIGHT_T, ACT_T = (kit.field(SPAN[n], NAMED) for n in ("name", "small", "right", "act"))
BOX_T = kit.field(SPAN["text"], BOXED)
ITEM = kit.item_number(SPAN["item"], "i")
CAPTION = [kit.after_letter(SPAN["cap%d" % n]) for n in range(1, 5)]
VALUE = [kit.after_letter(SPAN["val%d" % n]) for n in range(1, 5)]
# The line under the rule is there only when its value is. The lead is the invisible reset the cut starts with.
FILLED = "(not (%s = '%s'))" % (VALUE[3], kit.LEAD)
# The four caption rows of a box as distances from its foot: three above the rule and one under it.
LINES = ["100% - 82px", "100% - 71px", "100% - 60px", "100% - 47px"]
RULE = "100% - 49px"
# "Left after" with its space and the coin glyph is 66 wide by the model, and a caption may not wrap.
CAPTION_W = 66


def textures():
    return kit.item_page_textures()


def row_lines(small):
    """A row, the pane wide and 36 high: an item when there is one, the name above, the small line and the right-hand word below.

    The text starts at 44 beside an item and at 8 without one, a step the row's own stack takes by hiding the
    36 wide gap that stands in for the item. The right-hand word ends 8 short of the row's end.
    """
    def words(expr, target, where, color, align="left"):
        return label(target, where, 4, color, align, bindings=[BTEXT, view(expr, target)])

    return [
        {"icon": {"type": "image", "layer": 3, **box(4, 2, 32, 32), "bindings": kit.flat_icon()}},
        {"drawn": kit.drawn_icon((4, 2, 32, 32), 3, ITEM)},
        {"text": {"type": "stack_panel", "orientation": "horizontal", "layer": 4, **box(8, 0, "100%c", 36), "controls": [
            {"gap": {"type": "panel", "size": [36, 36], "bindings": [BTEXT, view(has(BTN, DRAWN))]}},
            {"lines": {"type": "panel", "size": [150, 36], "controls": [
                {"name": words(NAME_T, "#nm", (0, 7, 150, 10), WHITE)},
                {"small": words(SMALL_T, "#sm", (0, 19, 150, 10), small)}]}}]}},
        {"right": words(RIGHT_T, "#rt", (8, 19, "100% - 16px", 10), small, "right")},
    ]


def row_state(doc, name, plate, lines):
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"plate": image("textures/ui/" + plate, 1, (0, 0, "100%", ROW_FIT[1]))},
        {"content@server_form.%s" % lines: {"layer": 2}}]}


def rows(doc):
    # The small lines are white on the chosen row, since Ash on Slate mid is 3.5:1.
    for name, small in (("riftal_gang_lines_off", ASH), ("riftal_gang_lines_on", WHITE)):
        doc[name] = {"type": "panel", "size": ["100%", ROW_FIT[1]], **TOP, "controls": row_lines(small)}
    row_state(doc, "riftal_gang_off", "riftal_btn_dark", "riftal_gang_lines_off")
    row_state(doc, "riftal_gang_off_hover", "riftal_btn_dark_focus", "riftal_gang_lines_off")
    row_state(doc, "riftal_gang_on", "riftal_tab_on", "riftal_gang_lines_on")
    row_state(doc, "riftal_gang_on_hover", "riftal_tab_on_focus", "riftal_gang_lines_on")
    for name, group in (("riftal_gang_pick", "riftal_gang_group"), ("riftal_gang_bare_pick", "riftal_gang_bare_group")):
        doc[name + "@common.toggle"] = {
            "$toggle_name": group, "$radio_toggle_group": True, "$toggle_default_state": False,
            "$toggle_binding_type": "none",
            "$unchecked_control": "server_form.riftal_gang_off", "$checked_control": "server_form.riftal_gang_on",
            "$unchecked_hover_control": "server_form.riftal_gang_off_hover", "$checked_hover_control": "server_form.riftal_gang_on_hover",
            "$unchecked_locked_control": "server_form.riftal_gang_off", "$unchecked_locked_hover_control": "server_form.riftal_gang_off_hover",
            "$checked_locked_control": "server_form.riftal_gang_on", "$checked_locked_hover_control": "server_form.riftal_gang_on_hover",
            "$toggle_group_default_selected": -1,
            "size": ROW_FIT, **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
            "bindings": [DETAILS, BTEXT, view(has(BTN, ROW))]}
    # The first row stands 36 high and each later one 38, so n rows are 38n - 2 tall.
    # A cell is shown only for a button that is a row, so the tabs that follow the rows take no place in the list.
    guard = [BTEXT, view(has(BTN, ROW))]
    doc["riftal_gang_cell0"] = {"type": "panel", "size": ["100%", ROW_FIT[1]], **TOP, "bindings": guard}
    doc["riftal_gang_cell"] = {"type": "panel", "size": ["100%", PITCH], **TOP, "bindings": guard}


def lists_and_boxes(doc):
    """Two lists, one for each title mark, and the boxes that follow their toggles, all written out by index."""
    boxes = []
    for cell, toggle, box_name, pick, name in (
            ("grow", "riftal_g", "gbox", "riftal_gang_pick", "riftal_gang_list"),
            ("prow", "riftal_gp", "pbox", "riftal_gang_bare_pick", "riftal_gang_bare_list")):
        cells, mine = [], []
        for i in range(fields.GANG_ROWS):
            spot = {"$toggle_group_forced_index": i, **({"offset": [0, 2]} if i else {})}
            cells.append({"%s%d@server_form.%s" % (cell, i, "riftal_gang_cell" if i else "riftal_gang_cell0"): {
                "collection_index": i,
                "controls": [{"%s%d@server_form.%s" % (toggle, i, pick): spot}]}})
            mine.append({"%s%d@server_form.riftal_gang_box" % (box_name, i): {
                "collection_index": i, "bindings": [kit.follows("%s%d" % (toggle, i))]}})
        doc[name] = {"type": "stack_panel", "orientation": "vertical", "collection_name": kit.FORM,
                     "size": ["100%", "100%c"], **TOP, "controls": cells}
        boxes.append(mine)
    return boxes


def buttons(doc):
    # The red words stand on a Pit plate with the Slate mid edge, the badge's, for 5.9:1; on the dark plate they would be 4.3:1.
    kit.button_base(doc, "riftal_btn_pit", "riftal_badge", "riftal_btn_dark_focus")
    for key, base, colour, test in (("act", "gold", PIT_RGB, GOLD), ("dark", "pit", RED, DARK)):
        kit.gold_content(doc, "riftal_gang_%s_content" % key, [
            {"word": {"type": "label", "text": "#w", "color": colour, "size": ["default", 10],
                      "bindings": [BTEXT, view(ACT_T, "#w")]}}])
        kit.button_item(doc, "riftal_gang_%s_button" % key, "riftal_btn_" + base, "riftal_gang_%s_content" % key,
                        both(has(BTN, test), CALM), focus_magnet_enabled=False, focus_wrap_enabled=False, size=[100, 30])


def text_panel(where, shown):
    return {"type": "panel", "clips_children": True, "layer": 5, **box(*where), "bindings": [BTEXT, view(shown)], "controls": [
        {"lines": {"type": "label", "text": "#r", "layer": 1, "color": WHITE, "size": ["100%", "default"], **TOP,
                   "bindings": [BTEXT, view(BOX_T, "#r")]}}]}


def body(hand=False):
    """The details box of a row: picture or none, its text, four caption and value pairs and what it ends in.

    The stack in the hand draws the same box with its small line, "In your hand", above the picture and
    the picture and the text 11 lower; it has no caption lines, so its text runs down to its button.
    """
    # A row's text stands 85 clear of the box's foot, over the caption lines; the hand's is clear of its button only.
    drop, clear = (11, 38) if hand else (0, 85)
    item_top, bare_top = 53 + drop, 10 + (12 if hand else 0)
    kids = kit.details_backdrop() + [
        {"icon": {"type": "image", "layer": 5, **box("50% - 24px", 3 + drop, 48, 48), "bindings": kit.flat_icon()}},
        {"drawn": kit.drawn_icon(("50% - 24px", 3 + drop, 48, 48), 5, ITEM)},
        {"text_item": text_panel((8, item_top, "100% - 16px", "100%% - %dpx" % (item_top + clear)), has(BTN, DRAWN))},
        {"text_bare": text_panel((8, bare_top, "100% - 16px", "100%% - %dpx" % (bare_top + clear)), lacks(BTN, DRAWN))},
    ]
    if hand:
        kids.append({"small": label("#sm", (8, 3, "100% - 16px", 10), 5, ASH, "center", [BTEXT, view(SMALL_T, "#sm")])})
    for n, y in enumerate(LINES):
        last = [CALM] if n == 3 else []
        kids.append({"caption%d" % (n + 1): label("#k", (8, y, CAPTION_W, 10), 5, ASH,
                                                  bindings=[BTEXT, view(CAPTION[n], "#k")] + [view(t) for t in last])})
        kids.append({"value%d" % (n + 1): kit.value(y, VALUE[n], "#v", extra=CALM if n == 3 else None)})
    kids += [
        {"rule": image("textures/ui/White", 5, (8, RULE, "100% - 16px", 1), color=SLATE_MID_RGB,
                       bindings=[BTEXT, view(both(CALM, FILLED))])},
        {"act@server_form.riftal_gang_act_button": ACT},
        {"dark@server_form.riftal_gang_dark_button": ACT},
        {"short_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 5, "size": ["100%c", 10],
                       "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, "100% - 24px"],
                       "bindings": [BTEXT, view(has(BTN, POOR))], "controls": [
                           {"word": {"type": "label", "text": "#k", "color": RED, "size": ["default", 10],
                                     "bindings": [BTEXT, view(CAPTION[3], "#k")]}},
                           {"gap": {"type": "panel", "size": [4, 10]}},
                           {"amount": {"type": "label", "text": "#v", "color": RED, "size": ["default", 10],
                                       "bindings": [BTEXT, view(VALUE[3], "#v")]}}]}},
        {"reason": runes.in_button_place([BTEXT, view(has(BTN, CANNOT))],
                                         {"text": "#why", "bindings": [BTEXT, view(ACT_T, "#why")]})},
    ]
    return {"type": "panel", "size": ["100%", "100%"], "controls": kids}


def controls(doc):
    rows(doc)
    buttons(doc)
    doc["riftal_gang_body"] = body()
    doc["riftal_gang_box"] = {"type": "panel", "size": ["100%", "100%"], "layer": 8, "controls": [
        {"body@server_form.riftal_gang_body": {"bindings": [BTEXT, view(has(BTN, ROW))]}}]}
    tabbed, bare = lists_and_boxes(doc)
    title = kit.TITLE
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [title],
        "controls": kit.panel_parts() + [
            kit.title_tag(M(code), fields.TITLE_MARKS[code], fields.tag_width(code), GLYPH_CELL, (EMPTY,)) for code in "89"
        ] + [
            {"tabs": {"type": "stack_panel", "orientation": "horizontal", "layer": 7, **box(10, 20, auction.STRIP_W, 32),
                      "max_size": [auction.TABS_MAX, 32],
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_tab"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"},
                                   title, view(has("#title_text", TABBED))]}},
            {"window": {**kit.scroller((12, 54, "100% - 170px", "100% - 66px"), "server_form.riftal_gang_list"),
                        "bindings": [title, view(both(has("#title_text", TABBED), lacks("#title_text", EMPTY)))]}},
            {"bare_window": {**kit.scroller((12, 24, "100% - 170px", "100% - 36px"), "server_form.riftal_gang_bare_list"),
                             "bindings": [title, view(has("#title_text", BARE))]}},
            {"sentence": line_of((16, 118, "100% - 178px", 30), 3, ASH, "center", 5,
                                 bindings=[title, view(has("#title_text", EMPTY))])},
            {"hint_edge": image("textures/ui/riftal_edge", 2, ("100% - 152px", 24, 140, "100% - 36px"))},
            {"hint": line_of(("100% - 144px", 70, 124, 70), 4, ASH, "center", 2,
                             bindings=[title, view(lacks("#title_text", EMPTY))])},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"), "controls": tabbed}},
            {"bare_details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                              **box("100% - 152px", 24, 140, "100% - 36px"), "controls": bare}},
        ]}
