"""The auction house page (docs/design/screens.md 2.2): listings under title mark
2, buy orders under title mark 3 and what is yours under title mark 7, one layout
with the captions that differ chosen by the title. A shop chest (2.4) is the
listings page without tabs under title mark 5: it shares every piece but its
list, which starts at the top of the panel where the tabs would be.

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
CLAIM = ("marked", ["2", "3", "5", "7"])

BTN = kit.BTN
M = fields.mark
LISTING, ORDERS, SHOP, MINE = M("2"), M("3"), M("5"), M("7")
ORDER, WAIT = M("e"), M("f")
TILE, BAR, END, OWN, TAB, DRAWN, POOR, ON = (M(c) for c in "12345678")
SELLER, BOXED = M("9"), M("0")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))

CELL = (49, 58)
COLS = 5
ROWS = fields.PAGE // COLS
SPAN = fields.offsets()
PANEL_MAX = [422, 224]
COIN, PURSE = (0, 0), (6, 0)
HINT = "Pick an item to see what it does and buy it."
HINT_ORDERS = "Pick an item to see who wants it and sell yours."
HINT_MINE = "Pick an item to see what you can do with it."
TILE_W = 46
# A tile is its cell less the 2 pixel gap, and never wider than the 46 of the full panel.
TILE_FIT = ["100% - 2px", 54]
MIDDLE = {"anchor_from": "top_middle", "anchor_to": "top_middle"}
# The list is five cells at most 49 wide: 245 at the full panel, the pane's width below that.
LIST_MAX = COLS * CELL[0]
NAV = (76, 32)
# A tab is a third of the strip, and the strip is the list's width, so at any panel it ends 8 before
# the details box; at the full panel it stops at three tabs of 82 and ends 14 before it.
TAB_MAX = 82
TABS_MAX = 3 * TAB_MAX
STRIP_W = "100% - 170px"
# The gold button's place, the same on every page.
ACT = {**box(8, "100% - 34px", "100% - 16px", 30), "layer": 5}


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


FOOT_WORDS = [
    ("Waiting", has(BTN, WAIT)),
    ("Buying", both(has(BTN, ORDER), has(BTN, OWN))),
    ("Ended", both(has(BTN, ORDER), lacks(BTN, OWN))),
]


def tile_controls(tooltip):
    """A tile, 46 x 54: the item, its count with a shadow, a coin and the price."""
    kids = [
        {"icon": {"type": "image", "layer": 3, **MIDDLE, "offset": [0, 4], "size": [32, 32], "bindings": ICON_BINDINGS}},
        {"drawn": {**kit.drawn_icon((0, 4, 32, 32), 3, AUX), **MIDDLE, "offset": [0, 4]}},
        {"count_shadow": label("#n", (2, 29, "100% - 6px", 10), 4, PIT_RGB, "right", [BTEXT, view(COUNT, "#n")])},
        {"count": label("#n", (1, 28, "100% - 6px", 10), 5, WHITE, "right", [BTEXT, view(COUNT, "#n")])},
        {"price_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 4, "size": ["100%c", 10],
                       "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, 42],
                       "bindings": [BTEXT, view("(%s = %s)" % (strip(BTN, [ORDER, WAIT]), BTN))], "controls": [
                           {"coin": glyph(COIN, 9, offset=[0, 0])},
                           {"gap": {"type": "panel", "size": [2, 10]}},
                           {"amount": {"type": "label", "text": "#p", "color": LANTERN, "size": ["default", 10],
                                       "bindings": [BTEXT, view(TILE_PRICE, "#p")]}}]}},
    ]
    # The foot of a tile that is not a listing is one white word, chosen by its marks: a field cannot
    # carry it, since the cut of the price field takes every t out of "Waiting".
    for word, test in FOOT_WORDS:
        kids.append({"foot_" + word.lower(): {"type": "label", "text": word, "layer": 4, "color": WHITE, "size": ["default", 10],
                                              **MIDDLE, "offset": [0, 42], "bindings": [BTEXT, view(test)]}})
    if tooltip:
        # The width limit counts raw pixels, so it is left at none and the text brings its own breaks.
        kids.append({"tip@common.hover_text": {"layer": 20, "bindings": [BTEXT, view(REST, "#hover_text")]}})
    return kids


def tile_state(doc, name, plate, tooltip):
    doc[name] = {"type": "panel", "size": ["100%", "100%"], "controls": [
        {"plate": {**image("textures/ui/" + plate, 1, (0, 0, *TILE_FIT)), "max_size": [TILE_W, 54]}},
        {"content": {"type": "panel", "layer": 2, "size": TILE_FIT, "max_size": [TILE_W, 54], **TOP, "controls": tile_controls(tooltip)}}]}


def price_row(y):
    return {"type": "stack_panel", "orientation": "horizontal", "layer": 6, "size": ["100%c", 10],
            "anchor_from": "top_right", "anchor_to": "top_right", "offset": [-8, y], "controls": [
                {"coin": glyph(COIN, 9)},
                {"gap": {"type": "panel", "size": [2, 10]}},
                {"price": {"type": "label", "text": "#p", "color": LANTERN, "size": ["default", 10],
                           "bindings": [BTEXT, view(PRICE, "#p")]}}]}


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
                 {"sell@server_form.riftal_sell_button": ACT},
                 {"cancel@server_form.riftal_cancel_button": ACT}]
        return rows
    plain = both(lacks(BTN, POOR), lacks(BTN, OWN))
    rows += [
        {"have": line_of((68, y["have"], "100% - 76px", 10), 2, WHITE, "right", 5, wide=True)},
        {"rule": image("textures/ui/White", 5, (8, y["rule"], "100% - 16px", 1), color=SLATE_MID_RGB,
                       bindings=[BTEXT, view(plain)])},
        {"left_label": label("Left after", (8, y["left"], 60, 10), 5, ASH, bindings=[BTEXT, view(plain)])},
        {"left": value(y["left"], LEFT, "#l", extra=plain)},
        {"buy@server_form.riftal_buy_button": ACT},
        {"missing_row": {"type": "stack_panel", "orientation": "horizontal", "layer": 5, "size": ["100%c", 10],
                         "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, "100% - 24px"],
                         "bindings": [BTEXT, view(has(BTN, POOR))], "controls": [
                             {"word": {"type": "label", "text": "Missing", "color": RED, "size": ["default", 10]}},
                             {"gap": {"type": "panel", "size": [4, 10]}},
                             {"amount": {"type": "label", "text": "#l", "color": RED, "size": ["default", 10],
                                         "bindings": [BTEXT, view(LEFT, "#l")]}}]}},
        {"take@server_form.riftal_take_button": ACT},
    ]
    return rows


def group(test, controls):
    return {"type": "panel", "layer": 5, "size": ["100%", "100%"], "bindings": [BTEXT, view(test)], "controls": controls}


def mine_rows():
    """The details of a tile of yours, told by its marks: a stack waiting, an order, or else a listing.

    Rows start at the first of the page's rows, 106, since no seller line comes before them.
    """
    y = ["100% - 82px", "100% - 71px", "100% - 60px"]
    acts = has(BTN, OWN)
    return [
        {"waiting": group(has(BTN, WAIT), [{"collect@server_form.riftal_collect_button": ACT}])},
        {"listing": group(both(lacks(BTN, ORDER), lacks(BTN, WAIT)), [
            {"price_label": caption("Price", y[0])},
            {"price": price_row(y[0])},
            {"get_label": caption("You get", y[1])},
            {"get": value(y[1], LEFT, "#l")},
            {"take@server_form.riftal_take_button": ACT}])},
        {"order": group(has(BTN, ORDER), [
            {"price_label": caption("Price each", y[0])},
            {"price": price_row(y[0])},
            {"wanted_label": caption("Wanted", y[1])},
            {"wanted": value(y[1], COUNT, "#n")},
            {"held_label": label("Coins held", (8, y[2], 60, 10), 5, ASH, bindings=[BTEXT, view(acts)])},
            {"held": value(y[2], LEFT, "#l", extra=acts)},
            {"cancel@server_form.riftal_cancel_button": ACT}])},
    ]


def details_body(doc):
    doc["riftal_detail_body"] = {"type": "panel", "size": ["100%", "100%"], "controls": kit.details_backdrop() + [
        {"icon": {"type": "image", "layer": 5, **box("50% - 24px", 3, 48, 48), "bindings": ICON_BINDINGS}},
        {"drawn": drawn_icon(("50% - 24px", 3, 48, 48), 5)},
        {"text": {"type": "panel", "clips_children": True, "layer": 5, **box(8, 53, "100% - 16px", "100% - 138px"), "controls": [
            {"lines": {"type": "label", "text": "#r", "layer": 1, "color": WHITE, "size": ["100%", "default"], **TOP,
                       "bindings": [BTEXT, view(BOX_TEXT, "#r")]}}]}},
        {"listing": kit.under_title([LISTING, SHOP], details_rows(False))},
        {"orders": kit.under_title(ORDERS, details_rows(True))},
        {"mine": kit.under_title(MINE, mine_rows())},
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
    for name, words, test in (("sell", "Sell yours", lacks(BTN, OWN)), ("take", "Take it back", has(BTN, OWN)),
                              ("cancel", "Cancel order", has(BTN, OWN)), ("collect", "Collect all", has(BTN, OWN))):
        kit.gold_content(doc, "riftal_%s_content" % name, [{"word": {"type": "label", "text": words, "color": PIT_RGB, "size": ["default", 10]}}])
        kit.gold_button(doc, "riftal_%s_button" % name, "riftal_%s_content" % name, test)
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
            "type": "label", "text": "#t", "layer": 4, "color": colour, "text_alignment": "center", "size": ["100% - 6px", "default"],
            "max_size": ["100% - 6px", 20], "anchor_from": "center", "anchor_to": "center",
            "bindings": [BTEXT, view(strip(BTN, [TAB, ON]), "#t")]}}]}
        kit.button_item(doc, "riftal_tab_%s_button" % kind, base, "riftal_tab_%s_content" % kind, test,
                        # The open tab takes the starting focus, so two tabs never look chosen.
                        **{"$button_image_size": ["100% - 4px", plate], **({"default_focus_precedence": 1} if kind == "on" else {})})
    # A label is 6 narrower than its tab so a long one breaks onto two lines before it touches the plate.
    doc["riftal_tab"] = {"type": "panel", "size": ["33.33%", 32], "max_size": [TAB_MAX, 32], "bindings": [DETAILS, BTEXT, view(has(BTN, TAB))], "controls": [
        {"off@server_form.riftal_tab_off_button": {}}, {"on@server_form.riftal_tab_on_button": {}}]}


def tiles(doc):
    tile_state(doc, "riftal_tap_off", "riftal_btn_dark", False)
    tile_state(doc, "riftal_tap_off_hover", "riftal_btn_dark_focus", True)
    tile_state(doc, "riftal_tap_on", "riftal_tab_on", False)
    tile_state(doc, "riftal_tap_on_hover", "riftal_tab_on_focus", False)
    # Neither a tile nor the gold button pulls the focus to the nearest control, or the list jumps.
    # The shop chest's tiles are a group of their own: two lists never share a toggle name.
    for name, group in (("riftal_tap_tile", "riftal_pick"), ("riftal_shop_tile", "riftal_shop_pick")):
        doc[name + "@common.toggle"] = {
            "$toggle_name": group, "$radio_toggle_group": True, "$toggle_default_state": False,
            "$toggle_binding_type": "none",
            "$unchecked_control": "server_form.riftal_tap_off", "$checked_control": "server_form.riftal_tap_on",
            "$unchecked_hover_control": "server_form.riftal_tap_off_hover", "$checked_hover_control": "server_form.riftal_tap_on_hover",
            "$unchecked_locked_control": "server_form.riftal_tap_off", "$unchecked_locked_hover_control": "server_form.riftal_tap_off_hover",
            "$checked_locked_control": "server_form.riftal_tap_on", "$checked_locked_hover_control": "server_form.riftal_tap_on_hover",
            "size": ["100%", CELL[1]], **TOP, "focus_magnet_enabled": False, "focus_wrap_enabled": False,
            "bindings": [DETAILS, BTEXT, view(has(BTN, TILE))]}
    doc["riftal_cell"] = {"type": "panel", "size": ["%d%%" % (100 // COLS), CELL[1]], **TOP}
    # The blocker stands under the body and takes the hover and the taps of what lies beneath the box, the
    # stack in the hand among it, so a tap on a state with no button of its own never reaches it. The body's
    # buttons are its siblings, above it. It is shown for a tile and for no other index.
    doc["riftal_box"] = {"type": "panel", "size": ["100%", "100%"], "layer": 8, "controls": [
        {"blocker": {"type": "input_panel", "size": ["100%", "100%"], "consume_hover_events": True,
                     "bindings": [BTEXT, view(has(BTN, TILE))]}},
        {"body@server_form.riftal_detail_body": {"bindings": [BTEXT, view(has(BTN, TILE))]}}]}


def list_and_boxes(doc):
    """Cells and boxes are literal, one per button index. A tile sits at its own index; the nav buttons follow
    the tiles, so one at index n goes in the row under the n tiles before it.

    A cell is a fifth of the list, so five columns fit any pane; the list stops growing at 245, where a cell is 49.
    The shop chest's list is a second copy whose toggles carry an `s` after their index, since a box finds its
    toggle by name and one name on two toggles would leave a box following the one on the other page. Both lists
    share the page buttons' row.
    """
    foot = ROWS * CELL[1]
    nav = []
    for i in range(COLS * ROWS + 2):
        row = -(-i // COLS) * CELL[1]
        if i <= COLS * ROWS:
            nav.append({"bar%d@server_form.riftal_bar_button" % i: {"collection_index": i, "offset": [0, row]}})
        if i >= COLS * ROWS:
            nav.append({"end%d@server_form.riftal_end_button" % i: {
                "collection_index": i, "anchor_from": "top_right", "anchor_to": "top_right",
                "offset": [TILE_W - CELL[0], foot]}})
    height = foot + NAV[1]
    whole = {"size": ["100%", height], "max_size": [LIST_MAX, height], **TOP}
    doc["riftal_page_nav"] = {"type": "collection_panel", "collection_name": kit.FORM, **whole, "controls": nav}
    lists = []
    for suffix, tile, name in (("", "riftal_tap_tile", "riftal_auction_list"), ("s", "riftal_shop_tile", "riftal_shop_list")):
        cells, boxes = [], []
        for i in range(COLS * ROWS):
            column = "%d%%" % (i % COLS * 100 // COLS) if i % COLS else 0
            cells.append({"cell%d@server_form.riftal_cell" % i: {
                "collection_index": i, "offset": [column, (i // COLS) * CELL[1]],
                "controls": [{"riftal_t%d%s@server_form.%s" % (i, suffix, tile): {
                    "$toggle_group_forced_index": i, "$toggle_group_default_selected": -1}}]}})
            boxes.append({"box%d@server_form.riftal_box" % i: {
                "collection_index": i, "bindings": [kit.follows("riftal_t%d%s" % (i, suffix))]}})
        doc[name] = {"type": "panel", **whole, "controls": [
            {"cells": {"type": "collection_panel", "collection_name": kit.FORM, **whole, "controls": cells}},
            {"nav@server_form.riftal_page_nav": {}}]}
        lists.append(boxes)
    return lists


def controls(doc):
    kit.button_base(doc, "riftal_btn_tabon", "riftal_tab_on")
    kit.close_button(doc)
    buttons(doc)
    tiles(doc)
    details_body(doc)
    boxes, shop_boxes = list_and_boxes(doc)
    doc[NAME] = {
        "type": "panel", "size": ["100% - 8px", "100% - 24px"], "max_size": PANEL_MAX,
        "anchor_from": "center", "anchor_to": "center", "offset": [0, 4], "bindings": [kit.TITLE],
        "controls": kit.panel_parts() + [
            kit.title_tag(M(code), fields.TITLE_MARKS[code], fields.tag_width(code), PURSE, (EMPTY,)) for code in CLAIM[1]
        ] + [
            {"tabs": {"type": "stack_panel", "orientation": "horizontal", "layer": 7, **box(10, 20, STRIP_W, 32),
                      "max_size": [TABS_MAX, 32],
                      "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_tab"}},
                      "collection_name": kit.FORM,
                      "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"}]}},
            {"window": {**kit.scroller((12, 54, "100% - 170px", "100% - 66px"), "server_form.riftal_auction_list"),
                        "bindings": [kit.TITLE, view(both(lacks("#title_text", EMPTY), lacks("#title_text", SHOP)))]}},
            {"shop_window": {**kit.scroller((12, 24, "100% - 170px", "100% - 36px"), "server_form.riftal_shop_list"),
                             "bindings": [kit.TITLE, view(has("#title_text", SHOP))]}},
            {"sentence": line_of((16, 128, "100% - 178px", 30), 3, ASH, "center", 5,
                                 bindings=[kit.TITLE, view(lacks("#title_text", SHOP))])},
            {"empty_edge": image("textures/ui/riftal_edge", 2, ("100% - 152px", 24, 140, "100% - 36px"))},
            {"empty_listing": label(HINT, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                    [kit.TITLE, view(both(has("#title_text", LISTING), lacks("#title_text", EMPTY)))], size=[124, "default"])},
            # The page's own hint for a shop chest is not drawn where the body has a third line, which says the
            # owner's hint in its place. Every hint the plugin writes is a sentence, so a period in the body is what
            # tells the third line from the two of a buyer's page, whose balances hold commas only.
            {"empty_shop": label(HINT, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                 [kit.TITLE, {"binding_name": "#form_text"},
                                  view(both(has("#title_text", SHOP), lacks("#form_text", ".")))], size=[124, "default"])},
            {"empty_orders": label(HINT_ORDERS, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                   [kit.TITLE, view(both(has("#title_text", ORDERS), lacks("#title_text", EMPTY)))], size=[124, "default"])},
            {"empty_mine": label(HINT_MINE, ("100% - 144px", 70, 124, 10), 2, ASH, "center",
                                 [kit.TITLE, view(both(has("#title_text", MINE), lacks("#title_text", EMPTY)))], size=[124, "default"])},
            {"details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                         **box("100% - 152px", 24, 140, "100% - 36px"), "controls": boxes}},
            {"shop_details": {"type": "collection_panel", "collection_name": kit.FORM, "layer": 8,
                              **box("100% - 152px", 24, 140, "100% - 36px"), "controls": shop_boxes}},
        ]}
