"""The stack in the viewer's hand on the auction's listings page
(riftal-pm docs/design/tap.md 4.1), added to the auction screen after it is built.

The hand is the last button of the form and carries mark g. Its text is a gang
row's (gang.py), so the box that shows it is the gang page's with one more line:
"In your hand" above the picture, then the name, the sentence and the button,
gold "Sell this" or the reason in its place. It is drawn in the box's place, above
the hint and below a chosen tile's box, so it shows while no tile is chosen. With
no button carrying mark g the box instead says how to sell. Only title mark 2
draws either; a shop chest, buy orders and My items are as they were.
"""
import auction
import fields
import gang
import kit
from kit import ASH, TOP
from kit import both, box, has, label, lacks, view

M = fields.mark
LISTING = M("2")
EMPTY = M(next(iter(fields.TITLE_FLAGS)))
HAND = M("g")
BTN, BTEXT, DETAILS = kit.BTN, kit.BUTTON_TEXT, kit.BUTTON_DETAILS

SELL_HINT = "To sell, hold a stack and open this page."
# The hint above it takes up to three lines from 70; this starts clear of them.
SELL_HINT_AT = ("100% - 144px", 108, 124, 10)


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
                               title, view(has("#title_text", LISTING))]}},
    ]
