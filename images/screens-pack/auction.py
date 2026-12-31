"""The auction house page (docs/design/screens.md 2.2): listings under title mark
2 and buy orders under title mark 3, one layout with the captions that differ
chosen by the title.

Every fact a tile or the details box shows is cut out of the button's text by
the widths in fields.py. The client reads a text that starts with a digit as a
number, so every cut is led by an invisible reset, the filler goes first and the
letter or the mark last. Cells, boxes and their names are written out one by one,
since the client does not fill in a variable inside a list or a control's name.
"""
import fields
import kit
from kit import BONE_RGB, ASH, LANTERN, PIT_RGB, RED, SLATE_MID_RGB, WHITE, TOP
from kit import both, box, caption, glyph, has, image, label, lacks, line_of, strip, value, view

NAME = "riftal_auction"
CLAIM = ("marked", ["2", "3"])

BTN = kit.BTN
M = fields.mark
LISTING, ORDERS = M("2"), M("3")
TILE, BAR, END, OWN, TAB, DRAWN, POOR, ON = (M(c) for c in "12345678")
SELLER, BOXED = M("9"), M("0")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))

CELL = (49, 58)
# "grid": the tiles are a grid that takes as many columns as the pane holds. A number is
# that many columns at any width, with every cell and button at its own literal offset.
COLUMNS = "grid"
FULL_COLS = 5
FULL_PAGE = fields.PAGE // FULL_COLS * CELL[1]
SPAN = fields.offsets()
PANEL_MAX = [422, 224]
COIN, PURSE = (0, 0), (6, 0)
HINT = "Pick an item to see what it does and buy it."
HINT_ORDERS = "Pick an item to see who wants it and sell yours."
TILE_W = 46
NAV = (76, 32)


def textures():
    return kit.item_page_textures()


TILE_PRICE, COUNT, PRICE, LEFT = (kit.field(SPAN[n], n) for n in "tcpl")
SELLER_TEXT, BOX_TEXT = kit.field(SPAN["seller"], SELLER), kit.field(SPAN["box"], BOXED)
AUX = kit.item_number(SPAN["i"], "i")
REST = "(%s - %s)" % (BTN, kit.pre(fields.HEADER_END))
BTEXT = kit.BUTTON_TEXT
DETAILS = kit.BUTTON_DETAILS
ICON_BINDINGS = kit.flat_icon()


def drawn_icon(where, layer):
    return kit.drawn_icon(where, layer, AUX)


def tile_controls(tooltip):
    """A tile, 46 x 54: the item, its count with a shadow, a coin and the price."""
    kids = [
        {"icon": {"type": "image", "layer": 3, **box(7, 4, 32, 32), "bindings": ICON_BINDINGS}},
        {"drawn": drawn_icon((7, 4, 32, 32), 3)},
        {"count_shadow": label("#n", (2, 29, 40, 10), 4, PIT_RGB, "right", [BTEXT, view(COUNT, "#n")])},
        {"count": label("#n", (1, 28, 40, 10), 5, WHITE, "right", [BTEXT, view(COUNT, "#n")])},
        {"price_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 4, "size": ["100%c", 10],
                       "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, 42], "controls": [
                           {"coin": glyph(COIN, 9, offset=[0, 0])},
                           {"gap": {"type": "panel", "size": [2, 10]}},
                           {"amount": {"type": "label", "text": "#p", "color": LANTERN, "size": ["default", 10],
                                       "bindings": [BTEXT, view(TILE_PRICE, "#p")]}}]}},
    ]
    if tooltip:
        # The width limit counts raw pixels, so it is left at none and the text brings its own breaks.
        kids.append({"tip@common.hover_text": {"layer": 20, "bindings": [BTEXT, view(REST, "#hover_text")]}})
    return kids


def tile_state(doc, name, plate, tooltip):
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"plate": image("textures/ui/" + plate, 1, (0, 0, 46, 54))},
        {"content": {"type": "panel", "layer": 2, "size": [46, 54], **TOP, "controls": tile_controls(tooltip)}}]}


def price_row(y):
    return {"type": "stack_panel", "orientation": "horizontal", "layer": 6, "size": ["100%c", 10],
            "anchor_from": "top_right", "anchor_to": "top_right", "offset": [-8, y], "controls": [
                {"coin": glyph(COIN, 9)},
                {"gap": {"type": "panel", "size": [2, 10]}},
                {"price": {"type": "label", "text": "#p", "color": LANTERN, "size": ["default", 10],
                           "bindings": [BTEXT, view(PRICE, "#p")]}}]}


def own_group(command):
    """Where the gold button would be: the words in Ash, then the command in white and the number.

    The client drops a literal joined to a field with +, so each piece is its own control.
    """
    return {"type": "panel", "layer": 5, **box(8, "100% - 34px", "100% - 16px", 30),
            "bindings": [BTEXT, view(has(BTN, OWN))], "controls": [
                {"words": label("Take it back:", (0, 0, "100%", 10), 5, ASH)},
                {"row": {"type": "stack_panel", "orientation": "horizontal", "layer": 5, "size": ["100%c", 10], **TOP,
                         "offset": [0, 12], "controls": [
                             {"command": {"type": "label", "text": command, "color": WHITE, "size": ["default", 10]}},
                             {"gap": {"type": "panel", "size": [4, 10]}},
                             {"number": {"type": "label", "text": "#l", "color": WHITE, "size": ["default", 10],
                                         "bindings": [BTEXT, view(LEFT, "#l")]}}]}}]}


def details_rows(order):
    """The rows that carry words, for one title: the captions, the values and the button."""
    y = {"seller": "100% - 82px", "price": "100% - 71px", "have": "100% - 60px", "rule": "100% - 49px",
         "left": "100% - 47px"}
    rows = [
        {"seller_label": caption("Buyer" if order else "Seller", y["seller"], wide=36)},
        {"seller": {**label("#sl", (46, y["seller"], "100% - 54px", 10), 5, WHITE, "right",
                            [BTEXT, view(SELLER_TEXT, "#sl")])}},
        {"price_label": caption("Price each" if order else "Price", y["price"])},
        {"price": price_row(y["price"])},
        {"have_label": caption("Wanted" if order else "You have", y["have"])},
    ]
    if order:
        rows += [{"have": value(y["have"], COUNT, "#n")},
                 {"sell@server_form.riftal_sell_button": {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}},
                 {"own": own_group("/ah cancelorder")}]
        return rows
    plain = both(lacks(BTN, POOR), lacks(BTN, OWN))
    rows += [
        {"have": line_of((68, y["have"], "100% - 76px", 10), 2, WHITE, "right", 5, wide=True)},
        {"rule": image("textures/ui/White", 5, (8, y["rule"], "100% - 16px", 1), color=SLATE_MID_RGB,
                       bindings=[BTEXT, view(plain)])},
        {"left_label": label("Left after", (8, y["left"], 60, 10), 5, ASH, bindings=[BTEXT, view(plain)])},
        {"left": value(y["left"], LEFT, "#l", extra=plain)},
        {"buy@server_form.riftal_buy_button": {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}},
        {"missing_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 5, "size": ["100%c", 10],
                         "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, "100% - 24px"],
                         "bindings": [BTEXT, view(has(BTN, POOR))], "controls": [
                             {"word": {"type": "label", "text": "Missing", "color": RED, "size": ["default", 10]}},
                             {"gap": {"type": "panel", "size": [4, 10]}},
                             {"amount": {"type": "label", "text": "#l", "color": RED, "size": ["default", 10],
                                         "bindings": [BTEXT, view(LEFT, "#l")]}}]}},
        {"own": own_group("/ah cancel")},
    ]
    return rows


def details_body(doc):
    doc["riftal_detail_body"] = {"type": "panel", "size": ["100%", "100%"], "controls": kit.details_backdrop() + [
        {"icon": {"type": "image", "layer": 5, **box("50% - 24px", 3, 48, 48), "bindings": ICON_BINDINGS}},
        {"drawn": drawn_icon(("50% - 24px", 3, 48, 48), 5)},
        {"text": {"type": "panel", "clips_children": True, "layer": 5, **box(8, 53, "100% - 16px", "100% - 138px"), "controls": [
            {"lines": {"type": "label", "text": "#r", "layer": 1, "color": WHITE, "size": ["100%", "default"], **TOP,
                       "bindings": [BTEXT, view(BOX_TEXT, "#r")]}}]}},
        {"listing": kit.under_title(LISTING, details_rows(False))},
        {"orders": kit.under_title(ORDERS, details_rows(True))},
    ]}


def buttons(doc):
    kit.gold_content(doc, "riftal_buy_content", [
        {"word": {"type": "label", "text": "Buy for", "color": PIT_RGB, "size": ["default", 10]}},
        {"gap": {"type": "panel", "size": [4, 10]}},
        {"coin": glyph(COIN, 9)},
        {"gap2": {"type": "panel", "size": [2, 10]}},
        {"price": {"type": "label", "text": "#p", "color": PIT_RGB, "size": ["default", 10],
                   "bindings": [BTEXT, view(PRICE, "#p")]}}])
    kit.gold_button(doc, "riftal_buy_button", "riftal_buy_content", both(lacks(BTN, POOR), lacks(BTN, OWN)))
    kit.gold_content(doc, "riftal_sell_content", [{"word": {"type": "label", "text": "Sell yours", "color": PIT_RGB, "size": ["default", 10]}}])
    kit.gold_button(doc, "riftal_sell_button", "riftal_sell_content", lacks(BTN, OWN))
    for name, mark, colour in (("bar", BAR, WHITE), ("end", END, WHITE)):
        doc["riftal_%s_content" % name] = {"type": "panel", "size": ["100%", "100%"], "controls": [{"text": {
            "type": "label", "text": "#t", "layer": 4, "color": colour, "text_alignment": "center", "size": ["100%", "default"],
            "max_size": ["100%", 20], "anchor_from": "center", "anchor_to": "center",
            "bindings": [BTEXT, view(strip(BTN, [mark]), "#t")]}}]}
        kit.button_item(doc, "riftal_%s_button" % name, "riftal_btn_dark", "riftal_%s_content" % name, has(BTN, mark),
                        focus_magnet_enabled=False, focus_wrap_enabled=False, size=list(NAV))
    for kind, colour, base, plate, test in (("off", ASH, "riftal_btn_dark", 24, lacks(BTN, ON)),
                                            ("on", WHITE, "riftal_btn_tabon", 32, has(BTN, ON))):
        doc["riftal_tab_%s_content" % kind] = {"type": "panel", "size": ["100%", "100%"], "controls": [{"text": {
            "type": "label", "text": "#t", "layer": 4, "color": colour, "text_alignment": "center", "size": ["100%", "default"],
            "max_size": ["100%", 20], "anchor_from": "center", "anchor_to": "center",
            "bindings": [BTEXT, view(strip(BTN, [TAB, ON]), "#t")]}}]}
        kit.button_item(doc, "riftal_tab_%s_button" % kind, base, "riftal_tab_%s_content" % kind, test, size=[82, 32],
                        # The open tab takes the starting focus, so two tabs never look chosen.
                        **{"$button_image_size": [78, plate], **({"default_focus_precedence": 1} if kind == "on" else {})})
    doc["riftal_tab"] = {"type": "panel", "size": [82, 32], "bindings": [DETAILS, BTEXT, view(has(BTN, TAB))], "controls": [
        {"off@server_form.riftal_tab_off_button": {}}, {"on@server_form.riftal_tab_on_button": {}}]}


def tiles(doc):
    tile_state(doc, "riftal_tap_off", "riftal_btn_dark", False)
    tile_state(doc, "riftal_tap_off_hover", "riftal_btn_dark_focus", True)
    tile_state(doc, "riftal_tap_on", "riftal_tab_on", False)
    tile_state(doc, "riftal_tap_on_hover", "riftal_tab_on_focus", False)
    # Neither a tile nor the gold button pulls the focus to the nearest control, or the list jumps.
    doc["riftal_tap_tile@common.toggle"] = {
        "$toggle_name": "riftal_pick", "$radio_toggle_group": True, "$toggle_default_state": False,
        "$toggle_binding_type": "none",
        "$unchecked_control": "server_form.riftal_tap_off", "$checked_control": "server_form.riftal_tap_on",
        "$unchecked_hover_control": "server_form.riftal_tap_off_hover", "$checked_hover_control": "server_form.riftal_tap_on_hover",
        "$unchecked_locked_control": "server_form.riftal_tap_off", "$unchecked_locked_hover_control": "server_form.riftal_tap_off_hover",
        "$checked_locked_control": "server_form.riftal_tap_on", "$checked_locked_hover_control": "server_form.riftal_tap_on_hover",
        "size": list(CELL), **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
        "bindings": [DETAILS, BTEXT, view(has(BTN, TILE))]}
    doc["riftal_cell"] = {"type": "panel", "size": list(CELL), **TOP}
    doc["riftal_box"] = {"type": "panel", "size": ["100%", "100%"], "layer": 8,
                         "controls": [{"body@server_form.riftal_detail_body": {"bindings": [BTEXT, view(has(BTN, TILE))]}}]}


def list_and_boxes(doc):
    """Cells and boxes are literal, one per button index. A tile sits at its own index; the nav buttons follow
    the tiles, so one at index n goes in the row under the n tiles before it."""
    cols = COLUMNS if isinstance(COLUMNS, int) else FULL_COLS
    cells, boxes, nav = [], [], []
    for i in range(fields.PAGE):
        cell = {"collection_index": i}
        if isinstance(COLUMNS, int):
            cell["offset"] = [(i % cols) * CELL[0], (i // cols) * CELL[1]]
        cell["controls"] = [{"riftal_t%d@server_form.riftal_tap_tile" % i: {
            "$toggle_group_forced_index": i, "$toggle_group_default_selected": -1}}]
        if not isinstance(COLUMNS, int):
            # A cell with no tile takes no place in the grid.
            cell["bindings"] = [kit.BUTTON_TEXT, view(has(BTN, TILE))]
        cells.append({"cell%d@server_form.riftal_cell" % i: cell})
        boxes.append({"box%d@server_form.riftal_box" % i: {"collection_index": i, "bindings": [kit.follows("riftal_t%d" % i)]}})
    for i in range(fields.PAGE + 2):
        if isinstance(COLUMNS, int):
            row = -(-i // cols) * CELL[1]
            foot = -(-fields.PAGE // cols) * CELL[1]
            bar, end = {"offset": [0, row]}, {"offset": [(cols - 1) * CELL[0] + TILE_W - NAV[0], foot]}
        else:
            # Each button is at most 76 wide, and narrower when the pane holds less than two of them.
            fit = {"size": ["50% - 5px", NAV[1]], "max_size": list(NAV)}
            bar = fit
            end = {**fit, "anchor_from": "top_right", "anchor_to": "top_right", "offset": [-6, 0]}
        if i <= fields.PAGE:
            nav.append({"bar%d@server_form.riftal_bar_button" % i: {"collection_index": i, **bar}})
        if i >= fields.PAGE:
            nav.append({"end%d@server_form.riftal_end_button" % i: {"collection_index": i, **end}})
    if isinstance(COLUMNS, int):
        width, height = cols * CELL[0], -(-fields.PAGE // cols) * CELL[1] + NAV[1]
        doc["riftal_auction_list"] = {"type": "panel", "size": [width, height], **TOP, "controls": [
            {"cells": {"type": "collection_panel", "collection_name": kit.FORM, "size": [width, height], **TOP, "controls": cells}},
            {"nav": {"type": "collection_panel", "collection_name": kit.FORM, "size": [width, height], **TOP, "controls": nav}}]}
    else:
        # The list is as tall as its rows and page buttons, and never shorter than a full page of five columns.
        doc["riftal_auction_list"] = {
            "type": "stack_panel", "orientation": "vertical", "collection_name": kit.FORM,
            "size": ["100%", "100%c"], "min_size": [0, FULL_PAGE + NAV[1]], **TOP, "controls": [
                {"tiles": {"type": "grid", "grid_rescaling_type": "horizontal", "size": ["100%", "default"], **TOP, "controls": cells}},
                {"nav": {"type": "panel", "size": ["100%", NAV[1]], **TOP, "controls": nav}}]}
    return boxes


def controls(doc):
    kit.button_base(doc, "riftal_btn_tabon", "riftal_tab_on")
    kit.close_button(doc)
    buttons(doc)
    tiles(doc)
    details_body(doc)
    boxes = list_and_boxes(doc)
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [kit.TITLE],
        "controls": kit.panel_parts() + [
            kit.title_tag(M(code), fields.TITLE_MARKS[code], fields.tag_width(code), PURSE, (EMPTY,)) for code in CLAIM[1]
        ] + [
            {"tabs": {"type": "stack_panel", "orientation": "horizontal", "layer": 7, **box(10, 20, 246, 32),
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_tab"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}]}},
            {"window": {**kit.scroller((12, 54, "100% - 170px", "100% - 66px"), "server_form.riftal_auction_list"),
                        "bindings": [kit.TITLE, view(lacks("#title_text", EMPTY))]}},
            {"sentence": line_of((16, 128, "100% - 178px", 10), 3, ASH, "center", 5)},
            {"empty_edge": image("textures/ui/riftal_edge", 2, ("100% - 152px", 24, 140, "100% - 36px"))},
            {"empty_listing": label(HINT, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                    [kit.TITLE, view(both(has("#title_text", LISTING), lacks("#title_text", EMPTY)))], size=[124, "default"])},
            {"empty_orders": label(HINT_ORDERS, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                   [kit.TITLE, view(both(has("#title_text", ORDERS), lacks("#title_text", EMPTY)))], size=[124, "default"])},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"), "controls": boxes}},
        ]}
