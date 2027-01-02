#!/usr/bin/env python3
"""Rebuilds the form screens inside riftal_items_RP.mcpack.

Usage: build.py <pack> <version> [--chat-key] [--out <path>]
       for example: build.py riftal_items_RP.mcpack 1.7.0

Opens the pack, writes the art of every screen and ui/server_form.json, sets the
header and module versions to <version>, writes the pack back with its members
in name order, deflated at level 9, the fixed timestamp 2026-01-01 05:30 and mode 0644, and rewrites
<pack>.sha256. Every other member is kept byte for byte, and a ui texture named
riftal_* that no screen draws is dropped, so running it again on its own output
gives the same pack. Needs only python3.

--chat-key is the switch for the Prison Menu key on the chat screen (chatmenu.py): it
adds the key's two textures, ui/chat_screen.json and ui/host_options_screen.json. Without it the pack has
no chat key and is the same bytes as a build that never heard of the switch.
--out writes the pack to <path> and its .sha256 beside that, and leaves <pack>
as it was.

A screen is a module beside this file with NAME (its control), CLAIM (the title
test that claims it), textures() and controls(doc). Add the module to SCREENS
and the router, the guard around the client's list form and the pack self-test
follow from that one entry. Pieces of art several screens share live in kit.py.
hand.py adds the stack in the viewer's hand to the auction screen once every screen is
built, since it draws with the gang page's pieces and the auction page is built before them.

The form's title picks the screen. ("equals", "Riftal") claims the title
exactly; ("marked", [codes]) claims every title that holds one of the title marks
of fields.py. Every other title reaches the client's own list form, which the
router hides only for the titles a screen claims.
"""
import hashlib
import json
import os
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

import auction  # noqa: E402
import chatmenu  # noqa: E402
import fields  # noqa: E402
import gang  # noqa: E402
import hand  # noqa: E402
import kit  # noqa: E402
import menu  # noqa: E402
import plot  # noqa: E402
import price  # noqa: E402
import runes  # noqa: E402
import welcome  # noqa: E402

SCREENS = [welcome, auction, runes, gang, price, menu, plot]

KEPT_ART = {"textures/ui/riftal_logo.png"}


def leaves(test):
    kind, what = test
    if kind == "equals":
        return "(not (#title_text = '%s'))" % what
    return "(%s = #title_text)" % kit.strip("#title_text", [fields.mark(code) for code in what])


def claims(test):
    kind, what = test
    if kind == "equals":
        return "(#title_text = '%s')" % what
    return "(not %s)" % leaves(test)


def form():
    doc = {"namespace": "server_form"}
    doc["custom_input"] = {"$max_text_edit_length": 9000}
    doc["main_screen_content"] = {
        "type": "panel", "size": ["100%", "100%"],
        "controls": [{"server_form_factory": {"type": "factory", "control_ids": {
            "long_form": "@server_form.riftal_router",
            "custom_form": "@server_form.custom_form"}}}],
    }

    # The client's list form is wrapped once per claimed title. Each wrapper is
    # a plain panel with one simple test, so an ordinary title passes them all.
    guarded = {"vanilla_form@server_form.long_form": {}}
    for index, screen in reversed(list(enumerate(SCREENS))):
        guarded = {"keep_%d" % index: {
            "type": "panel", "size": ["100%", "100%"],
            "bindings": [kit.TITLE, kit.view(leaves(screen.CLAIM))], "controls": [guarded]}}
    doc["riftal_router"] = {
        "type": "panel", "size": ["100%", "100%"],
        "controls": [guarded] + [{"screen_%d@server_form.%s" % (i, s.NAME): {}} for i, s in enumerate(SCREENS)],
    }
    kit.button_base(doc, "riftal_btn_dark", "riftal_btn_dark")
    kit.button_base(doc, "riftal_btn_gold", "riftal_btn_gold")
    for screen in SCREENS:
        screen.controls(doc)
        doc[screen.NAME]["bindings"].append(kit.view(claims(screen.CLAIM)))
    hand.attach(doc)
    return (json.dumps(doc, ensure_ascii=True, separators=(",", ":")) + "\n").encode()


def build(pack, version, chat_key=False, out=None):
    with zipfile.ZipFile(pack) as z:
        files = {i.filename: z.read(i.filename) for i in z.infolist() if not i.is_dir()}
    art = {}
    for screen in SCREENS:
        art.update(screen.textures())
    for name in list(files):
        if name.startswith("textures/ui/riftal_") and name not in KEPT_ART:
            del files[name]
    if chat_key:
        art.update(chatmenu.textures())
    files.update(art)
    files["ui/server_form.json"] = form()
    if chat_key:
        files["ui/chat_screen.json"] = chatmenu.document()
        files["ui/host_options_screen.json"] = chatmenu.host_options()
    else:
        files.pop("ui/chat_screen.json", None)
        files.pop("ui/host_options_screen.json", None)
    manifest = json.loads(files["manifest.json"])
    manifest["header"]["version"] = version
    for module in manifest["modules"]:
        module["version"] = version
    files["manifest.json"] = json.dumps(manifest, indent="\t").encode()
    with zipfile.ZipFile(out or pack, "w", zipfile.ZIP_DEFLATED) as z:
        for name in sorted(files):
            info = zipfile.ZipInfo(name, (2026, 1, 1, 5, 30, 0))
            info.create_system = 3
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, files[name], compresslevel=9)


def main(argv):
    args = argv[1:]
    chat_key = "--chat-key" in args
    args = [a for a in args if a != "--chat-key"]
    out = None
    if "--out" in args:
        at = args.index("--out")
        if at + 1 >= len(args):
            sys.stderr.write(__doc__)
            return 2
        out = args[at + 1]
        del args[at:at + 2]
    if len(args) != 2:
        sys.stderr.write(__doc__)
        return 2
    pack = args[0]
    build(pack, [int(part) for part in args[1].split(".")], chat_key, out)
    written = out or pack
    with open(written, "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()
    with open(written + ".sha256", "w") as f:
        f.write("%s  %s\n" % (digest, os.path.basename(written)))
    print("%s %s %d bytes sha256 %s" % (os.path.basename(written), args[1], os.path.getsize(written), digest))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
