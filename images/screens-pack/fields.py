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

TITLE_MARKS = {"1": "Prison Menu", "2": "Auction house", "3": "Auction house", "4": "Runes", "5": "Shop chest", "7": "Auction house",
               "8": "Gang", "9": "Gangs", "a": "Auction house", "b": "Auction house", "c": "Plot"}

# A gang page row is one button whose text is these fields from byte 0, then the
# button marks. Free text leads with the mark 9 (or 0 for the box text) and is cut
# with it taken off; a caption or a value leads with one letter and is cut after
# that byte by position, since its words may hold the letter. A caption is 15 so
# "Left after" with its space and the 3-byte coin glyph fits.
GANG_HEADER = [
    {"name": "item", "letter": "i", "bytes": 12},
    {"name": "name", "mark": "9", "bytes": 33},
    {"name": "small", "mark": "9", "bytes": 40},
    {"name": "right", "mark": "9", "bytes": 25},
    {"name": "act", "mark": "9", "bytes": 60},
    {"name": "cap1", "letter": "A", "bytes": 15},
    {"name": "val1", "letter": "P", "bytes": 12},
    {"name": "cap2", "letter": "B", "bytes": 15},
    {"name": "val2", "letter": "Q", "bytes": 12},
    {"name": "cap3", "letter": "C", "bytes": 15},
    {"name": "val3", "letter": "R", "bytes": 12},
    {"name": "cap4", "letter": "D", "bytes": 15},
    {"name": "val4", "letter": "S", "bytes": 12},
    {"name": "text", "mark": "0", "bytes": 169},
]
GANG_ROWS = 27
GANG_TABS = ["Gang", "Members", "Vault"]
# The price page (title mark a) is the gang page's rows under these tabs; its count pages (mark b) have none.
PRICE_TABS = ["Lower", "Usual", "Higher"]
# The plot map (title mark c) is the gang page's row text for each of exactly MAP_SIDE squared squares, in order, north-west first.
MAP_SIDE = 5
MAP_SQUARES = MAP_SIDE * MAP_SIDE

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
    "1": "a tile or a rune row; on the Prison Menu (title mark 1) a row",
    "2": "go back; on the price and count pages (title marks a and b) it is drawn dark in the details box's button place while no row is chosen",
    "3": "see more",
    "4": "the gold button acts: take a listing back, cancel an order or collect a waiting stack; on the gang page a gold button with its words in act; on the Prison Menu the right-hand word is news and is drawn white",
    "5": "a tab",
    "6": "the item number is present",
    "7": "not enough coins or levels; on the gang page cap4 and val4 are drawn in red as the shortfall",
    "8": "the tab in use",
    "a": "runes: the button says Upgrade rune; on the Prison Menu the row's icon is the auction house's purse; on the plot map a square of the viewer's plot, drawn as a grass block",
    "b": "runes: the button says Refill rune; on the Prison Menu the row's icon is the gang's pennant; on the plot map a square that can be added, drawn as a Lantern plus",
    "c": "runes and gang page: the thing cannot take the rune or act, and the reason is in why (runes) or act (gang page); on the Prison Menu the row's icon is the plot; on the plot map the reason is in act",
    "d": "gang page: the button is dark with red words, its words in act; on the Prison Menu the row's icon is the book of help",
    "e": "My items only: an order of yours, its foot says Buying, or Ended without mark 4; on the Prison Menu the row's icon is the settings sliders; on the plot map a square not yet open, drawn empty",
    "f": "My items only: a waiting stack, its foot says Waiting; on the plot map the square the viewer stands on, whose right field says you",
    "g": "the auction's listings and the plot map, one gang row drawn in the box's place while no tile is chosen: on the listings the stack in the viewer's hand, its act Sell this, and on the map, sent after the 25 squares, its act Make a shop chest with no picture or text of its own; either act is mark 4, or a reason with mark c",
}
BODY_LINES = {"1": "the coin and the balance", "2": "the balance alone", "3": "the sentence for an empty list"}
RUNE_BODY_LINES = {"1": "the level count in words, not drawn", "2": "the number for You have", "3": "the first sentence of an empty list",
                   "4": "the second sentence of an empty list"}
RUNE_ROWS = 25
GANG_BODY_LINES = {"1": "the coin and the balance", "2": "not drawn, sent empty",
                   "3": "the sentence for an empty list, empty otherwise", "4": "the hint, empty when line 3 holds a sentence"}
# Fields whose value the pack cuts by position, skipping the letter, because the
# value can hold the letter itself ("3 levels" in l); a subtraction would take that out too.
AFTER_LETTER = ["l"] + ["%s%d" % (kind, n) for n in range(1, 5) for kind in ("cap", "val")]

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
GANG_END = sum(f["bytes"] for f in GANG_HEADER)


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
        "gang_header_bytes": GANG_END,
        "gang_fields": spanned(GANG_HEADER, 0),
        "gang_rows_at_most": GANG_ROWS,
        "gang_tab_words": {word: text_width(word) for word in GANG_TABS},
        "price_tab_words": {word: text_width(word) for word in PRICE_TABS},
        "map_squares": MAP_SQUARES,
        "cut_after_letter": AFTER_LETTER,
        "title_marks": {m: {"title": t, "tag_width": tag_width(m)} for m, t in TITLE_MARKS.items()},
        "title_flags": TITLE_FLAGS,
        "button_order": BUTTON_ORDER,
        "button_marks": BUTTON_MARKS,
        "body_lines": BODY_LINES,
        "rune_body_lines": RUNE_BODY_LINES,
        "gang_body_lines": GANG_BODY_LINES,
    }


if __name__ == "__main__":
    sys.stdout.write(json.dumps(table(), indent=2) + "\n")
