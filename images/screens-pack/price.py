"""The auction's price page and its count pages (riftal-pm docs/design/tap.md 4.1):
the gang page's rows and details box under the auction's title and purse. Title
mark a has the tab row Lower, Usual and Higher and its list under it; mark b has
no tabs and its list from the top of the panel.

A row is a button of the gang page's text (gang.py), so the boxes, the row art and
the buttons are the gang page's. What this screen owns is its two lists, whose
toggles and boxes are named apart from the gang page's, since a box finds its toggle
by name and one name on two toggles would leave a box following the wrong one, and
the way back. While no row is chosen the button carrying mark 2, "Go back", is drawn
dark in the box's button place; a chosen row's box covers it and takes the hover
with it. Tapping the chosen row again leaves nothing chosen.
"""
import auction
import fields
import gang
import kit
from kit import ASH, TOP
from kit import both, box, has, image, lacks, line_of, view

NAME = "riftal_price"
CLAIM = ("marked", ["a", "b"])

M = fields.mark
TABBED, BARE = M("a"), M("b")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))
ROW, BACK = M("1"), M("2")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

# Each list, with the names of its cell, toggle and box, the toggle's radio group and its list.
LISTS = (
    ("arow", "riftal_pa", "abox", "riftal_price_pick", "riftal_price_group", "riftal_price_list"),
    ("brow", "riftal_pb", "bbox", "riftal_price_bare_pick", "riftal_price_bare_group", "riftal_price_bare_list"),
)
# The dark button's place in the page: the box's button place, 124 x 30 and 34 above the box's foot.
BACK_AT = ("100% - 144px", "100% - 46px", 124, 30)


def textures():
    return kit.item_page_textures()


def toggles(doc):
    for _, _, _, pick, group, _ in LISTS:
        doc[pick + "@common.toggle"] = {
            "$toggle_name": group, "$radio_toggle_group": True, "$toggle_default_state": False,
            "$toggle_binding_type": "none",
            "$unchecked_control": "server_form.riftal_gang_off", "$checked_control": "server_form.riftal_gang_on",
            "$unchecked_hover_control": "server_form.riftal_gang_off_hover", "$checked_hover_control": "server_form.riftal_gang_on_hover",
            "$unchecked_locked_control": "server_form.riftal_gang_off", "$unchecked_locked_hover_control": "server_form.riftal_gang_off_hover",
            "$checked_locked_control": "server_form.riftal_gang_on", "$checked_locked_hover_control": "server_form.riftal_gang_on_hover",
            "$toggle_group_default_selected": -1,
            "size": gang.ROW_FIT, **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
            "allow_deselect": True,
            "bindings": [DETAILS, BTEXT, view(has(BTN, ROW))]}


def chosen_row(toggle):
    """A box is shown for a row that is chosen and for nothing else.

    The box takes the hover of what it covers, so it may not stand at an index the
    form sent no row for: a toggle the form does not send leaves a box that only
    follows it visible, over Go back and the chosen row's button.
    """
    return [{**kit.follows(toggle), "target_property_name": "#chosen"}, BTEXT,
            view(both("#chosen", has(BTN, ROW)))]


def lists_and_boxes(doc):
    """Two lists, one for each title mark, and the boxes that follow their toggles, all written out by index."""
    boxes = []
    for cell, toggle, box_name, pick, _, name in LISTS:
        cells, mine = [], []
        for i in range(fields.GANG_ROWS):
            spot = {"$toggle_group_forced_index": i, **({"offset": [0, 2]} if i else {})}
            cells.append({"%s%d@server_form.%s" % (cell, i, "riftal_gang_cell" if i else "riftal_gang_cell0"): {
                "collection_index": i,
                "controls": [{"%s%d@server_form.%s" % (toggle, i, pick): spot}]}})
            mine.append({"%s%d@server_form.riftal_price_box" % (box_name, i): {
                "collection_index": i, "bindings": chosen_row("%s%d" % (toggle, i))}})
        doc[name] = {"type": "stack_panel", "orientation": "vertical", "collection_name": kit.FORM,
                     "size": ["100%", "100%c"], **TOP, "controls": cells}
        boxes.append(mine)
    return boxes


def back_button(doc):
    """The dark Go back, built once for each button of the form and shown for the one that carries mark 2."""
    kit.button_item(doc, "riftal_price_back", "riftal_btn_dark", "riftal_bar_content", has(BTN, BACK),
                    focus_magnet_enabled=False, focus_wrap_enabled=False, size=["100%", "100%"])


def controls(doc):
    toggles(doc)
    back_button(doc)
    # The box takes the hover of what it covers, so a tap in a chosen row's blank button place never reaches Go back.
    doc["riftal_price_box"] = {"type": "input_panel", "size": ["100%", "100%"], "layer": 8, "consume_hover_events": True, "controls": [
        {"body@server_form.riftal_gang_body": {"bindings": [BTEXT, view(has(BTN, ROW))]}}]}
    tabbed, bare = lists_and_boxes(doc)
    title = kit.TITLE
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": gang.PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [title],
        "controls": kit.panel_parts() + [
            kit.title_tag(M(code), fields.TITLE_MARKS[code], fields.tag_width(code), auction.PURSE, (EMPTY,)) for code in "ab"
        ] + [
            {"tabs": {"type": "stack_panel", "orientation": "horizontal", "layer": 7, **box(10, 20, auction.STRIP_W, 32),
                      "max_size": [auction.TABS_MAX, 32],
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_tab"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"},
                                   title, view(has("#title_text", TABBED))]}},
            {"window": {**kit.scroller((12, 54, "100% - 170px", "100% - 66px"), "server_form.riftal_price_list"),
                        "bindings": [title, view(both(has("#title_text", TABBED), lacks("#title_text", EMPTY)))]}},
            {"bare_window": {**kit.scroller((12, 24, "100% - 170px", "100% - 36px"), "server_form.riftal_price_bare_list"),
                             "bindings": [title, view(has("#title_text", BARE))]}},
            {"sentence": line_of((16, 118, "100% - 178px", 30), 3, ASH, "center", 5,
                                 bindings=[title, view(has("#title_text", EMPTY))])},
            {"hint_edge": image("textures/ui/riftal_edge", 2, ("100% - 152px", 24, 140, "100% - 36px"))},
            {"hint": line_of(("100% - 144px", 70, 124, 70), 4, ASH, "center", 2,
                             bindings=[title, view(lacks("#title_text", EMPTY))])},
            {"back": {"type": "stack_panel", "orientation": "vertical", "layer": 5, **box(*BACK_AT),
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_price_back"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}]}},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"), "controls": tabbed}},
            {"bare_details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                              **box("100% - 152px", 24, 140, "100% - 36px"), "controls": bare}},
        ]}
