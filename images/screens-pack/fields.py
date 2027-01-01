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

# A rune row's text is the tile's header and four fields more; the button marks
# of a row follow the last of them, and no text follows the marks.
RUNE_HEADER = [
    {"name": "n", "letter": "n", "bytes": 12},
    {"name": "where", "mark": "9", "bytes": 24},
    {"name": "has", "mark": "9", "bytes": 40},
    {"name": "why", "mark": "9", "bytes": 64},
]

TITLE_MARKS = {"2": "Auction house", "3": "Auction house", "4": "Runes", "5": "Shop chest", "7": "Auction house"}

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
    "1": "a tile or a rune row",
    "2": "go back",
    "3": "see more",
    "4": "the gold button acts: take a listing back, cancel an order or collect a waiting stack",
    "5": "a tab",
    "6": "the item number is present",
    "7": "not enough coins or levels",
    "8": "the tab in use",
    "a": "runes only: the button says Upgrade rune",
    "b": "runes only: the button says Refill rune",
    "c": "runes only: the thing cannot take the rune, and the reason is in why",
    "e": "My items only: an order of yours, its foot says Buying, or Ended without mark 4",
    "f": "My items only: a waiting stack, its foot says Waiting",
}
BODY_LINES = {"1": "the coin and the balance", "2": "the balance alone", "3": "the sentence for an empty list"}
RUNE_BODY_LINES = {"1": "the level count in words, not drawn", "2": "the number for You have", "3": "the first sentence of an empty list",
                   "4": "the second sentence of an empty list"}
RUNE_ROWS = 25
# Fields whose value the pack cuts by position, skipping the letter, because the
# value can hold the letter itself ("3 levels" in l); a subtraction would take that out too.
AFTER_LETTER = ["l"]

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


def offsets(header=HEADER, at=0):
    """Each field as (start, end) in bytes."""
    out = {}
    for field in header:
        out[field["name"]] = (at, at + field["bytes"])
        at += field["bytes"]
    return out


HEADER_END = sum(f["bytes"] for f in HEADER)
RUNE_END = HEADER_END + sum(f["bytes"] for f in RUNE_HEADER)


def spanned(header, at):
    spans = offsets(header, at)
    return [{**field, "start": spans[field["name"]][0], "end": spans[field["name"]][1]} for field in header]


def table():
    return {
        "filler": FILLER,
        "mark_bytes": len(mark("0").encode()),
        "header_bytes": HEADER_END,
        "fields": spanned(HEADER, 0),
        "rune_header_bytes": RUNE_END,
        "rune_fields": spanned(RUNE_HEADER, HEADER_END),
        "rune_rows_at_most": RUNE_ROWS,
        "cut_after_letter": AFTER_LETTER,
        "title_marks": {m: {"title": t, "tag_width": tag_width(m)} for m, t in TITLE_MARKS.items()},
        "title_flags": TITLE_FLAGS,
        "button_order": BUTTON_ORDER,
        "button_marks": BUTTON_MARKS,
        "body_lines": BODY_LINES,
        "rune_body_lines": RUNE_BODY_LINES,
    }


if __name__ == "__main__":
    sys.stdout.write(json.dumps(table(), indent=2) + "\n")
