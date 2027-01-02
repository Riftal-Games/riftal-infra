"""The stack in the viewer's hand on the auction's listings page and on a shop chest's
page for its owner (riftal-pm docs/design/tap.md 4.1 and 4.4), drawn as controls of the
auction screen.

The hand is the last button of the form and carries mark g. Its text is a gang
row's (gang.py), so the box that shows it is the gang page's with one more line:
"In your hand" above the picture, then the name, the sentence and the button,
gold "Sell this" ("Sell this here" at a chest) or the reason in its place. It is
drawn in the box's place, above the hint and below a chosen tile's box, which also
takes the taps of what lies beneath it, so it shows while no tile is chosen. With
no button carrying mark g the listings page instead says how to sell, in words of
the pack's, and a shop chest's page says what the plugin sends as the third line of
its body, if it sends one, in the place of the pack's own hint. A buyer's shop chest page
sends neither a button nor a third line, and its box says the pack's own hint until a
tile is chosen.
"""
import auction
import fields
import gang
import kit
from kit import ASH, TOP
from kit import both, box, has, label, lacks, line_of, marked, view

M = fields.mark
LISTING = M("2")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))
SHOP = M("5")
HAND = M("g")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

SELL_HINT = "To sell, hold a stack and open this page."
# The hint above it takes up to three lines from 70; this starts clear of them.
SELL_HINT_AT = ("100% - 144px", 108, 124, 10)
# A shop chest's owner with no stack to show is given a hint in the body's third line, in the place of the
# page's own hint. Ten rows of ten end at 170, clear of the button place, which starts at 178 on the smallest panel.
SHOP_HINT_AT = ("100% - 144px", 70, 124, 100)


def attach(doc):
    doc["riftal_hand_body"] = gang.body(hand=True)
    doc["riftal_hand"] = {"type": "panel", "size": ["100%", "100%"], "bindings": [DETAILS, BTEXT, view(has(BTN, HAND))], "controls": [
        {"body@server_form.riftal_hand_body": {"bindings": [BTEXT, view(has(BTN, HAND))]}}]}
    title = kit.TITLE
    doc[auction.NAME]["controls"] += [
        {"sell_hint": label(SELL_HINT, SELL_HINT_AT, 2, ASH, "center",
                            [title, view(both(has("#title_text", LISTING), lacks("#title_text", EMPTY)))], size=[124, "default"])},
        {"hand": {"type": "stack_panel", "orientation": "vertical", "layer": 6, **box("100% - 152px", 24, 140, "100% - 36px"),
                  "factory": {"name": "buttons", "control_ids": {"button": "server_form.riftal_hand"}},
                  "collection_name": kit.FORM,
                  "bindings": [{"binding_name": "#form_button_contents", "binding_name_override": "#collection_length"},
                               title, view(marked("#title_text", [LISTING, SHOP]))]}},
        {"shop_hint": line_of(SHOP_HINT_AT, 3, ASH, "center", 2, bindings=[title, view(has("#title_text", SHOP))])},
    ]
