"""The text a screen is read from: what riftal-game's lib writes and the pack cuts.

The widths live here once. `python3 fields.py` prints them as fields.json, which
the pack self-test keeps equal to this file and riftal-game's tests compare with
(docs/design/screens.md, section 3). Every width is in bytes, the client's cut
counts bytes.
"""
import json
import sys

SECTION = "\u00a7"
FILLER = "~"

# A header field is its letter and then its value, padded with the filler.
# The seller and the box text are free text, so a mark leads them: a letter
# would be taken out of the text too.
HEADER = [
    {"name": "t", "letter": "t", "bytes": 8},
    {"name": "c", "letter": "c", "bytes": 4},
    {"name": "p", "letter": "p", "bytes": 12},
    {"name": "l", "letter": "l", "bytes": 12},
    {"name": "i", "letter": "i", "bytes": 12},
    {"name": "seller", "mark": "9", "bytes": 33},
    {"name": "box", "mark": "0", "bytes": 169},
]

TITLE_MARKS = {"2": "Auction house", "3": "Auction house"}

# The buttons of a form come in this order and the layout reads each button at
# its place in it: at most `tiles_at_most` tiles, then go back when there is a
# page before, then see more (only after a full page of tiles), then the tabs.
PAGE = 25
TABS = 3
BUTTON_ORDER = {
    "order": ["tiles", "go_back", "see_more", "tabs"],
    "tiles_at_most": PAGE,
    "see_more_only_after_tiles": PAGE,
    "tabs": TABS,
}
# A flag mark follows the layout's own title mark when it is sent.
TITLE_FLAGS = {"6": "the list has no tile; body line 3 is sent too"}
BUTTON_MARKS = {
    "1": "a tile",
    "2": "go back",
    "3": "see more",
    "4": "your own listing or order",
    "5": "a tab",
    "6": "the item number is present",
    "7": "not enough coins",
    "8": "the tab in use",
}
BODY_LINES = {"1": "the coin and the balance", "2": "the balance alone", "3": "the sentence for an empty list"}

# The tag is the title's width in the client's font plus this much. The real
# client drew "Auction house" with a 112 wide tag.
TAG_PAD = 42
NARROW = {**{c: 2 for c in "i!.,:;|"}, **{c: 3 for c in "'l`"}, **{c: 4 for c in " tI[](){}*"}, **{c: 5 for c in '"fk<>'}, "@": 7, "~": 7}


def mark(code):
    return "%sr%s%s%sr" % (SECTION, SECTION, code, SECTION)


def text_width(text):
    return sum(NARROW.get(c, 6) for c in text)


def tag_width(mark_code):
    return TAG_PAD + text_width(TITLE_MARKS[mark_code])


def offsets():
    """Each header field as (start, end) in bytes."""
    out, at = {}, 0
    for field in HEADER:
        out[field["name"]] = (at, at + field["bytes"])
        at += field["bytes"]
    return out


HEADER_END = sum(f["bytes"] for f in HEADER)


def table():
    spans = offsets()
    fields = []
    for field in HEADER:
        start, end = spans[field["name"]]
        fields.append({**field, "start": start, "end": end})
    return {
        "filler": FILLER,
        "mark_bytes": len(mark("0").encode()),
        "header_bytes": HEADER_END,
        "fields": fields,
        "title_marks": {m: {"title": t, "tag_width": tag_width(m)} for m, t in TITLE_MARKS.items()},
        "title_flags": TITLE_FLAGS,
        "button_order": BUTTON_ORDER,
        "button_marks": BUTTON_MARKS,
        "body_lines": BODY_LINES,
    }


if __name__ == "__main__":
    sys.stdout.write(json.dumps(table(), indent=2) + "\n")
