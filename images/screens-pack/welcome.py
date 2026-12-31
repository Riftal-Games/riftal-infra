"""The welcome screen (docs/design/screens.md 2.1): the whole screen, no frame,
tag or cross, drawn for a form titled exactly "Riftal".
"""
import os

import kit

NAME = "riftal_welcome"
CLAIM = ("equals", "Riftal")
GOLD_TEXT = "Show me the way"
# Over the picture's sky the logo needs 3:1, which the self-test reads from the pixels.
SHADE = 0.45
HERE = os.path.dirname(os.path.abspath(__file__))


def textures():
    art = kit.button_textures()
    art.update(kit.fade_up("riftal_shade_up", 0.97))
    with open(os.path.join(HERE, "pit.png"), "rb") as f:
        art["textures/ui/riftal_bg_pit.png"] = f.read()
    return art


def controls(doc):
    kit.button_base(doc, "riftal_btn_dark", "riftal_btn_dark")
    kit.button_base(doc, "riftal_btn_gold", "riftal_btn_gold")
    kit.button_label(doc, "riftal_wel_gold_content", kit.PIT_RGB)
    kit.button_label(doc, "riftal_wel_dark_content", kit.WHITE)
    is_gold = "(#form_button_text = '%s')" % GOLD_TEXT
    kit.button_item(doc, "riftal_wel_gold_button", "riftal_btn_gold", "riftal_wel_gold_content", is_gold,
                    default_focus_precedence=10)
    kit.button_item(doc, "riftal_wel_dark_button", "riftal_btn_dark", "riftal_wel_dark_content",
                    "(not %s)" % is_gold)
    doc[NAME] = {
        "type": "panel", "size": ["100%", "100%"],
        "bindings": [kit.TITLE],
        "controls": [
            {"picture_box": {"type": "panel", "clips_children": True, "layer": 1, "size": ["100%", "100%"], "controls": [
                {"picture": {"type": "image", "texture": "textures/ui/riftal_bg_pit", "keep_ratio": True, "fill": True,
                             "layer": 1, "size": ["100%", "100%"], "anchor_from": "center", "anchor_to": "center"}}]}},
            {"shade": {"type": "image", "texture": "textures/ui/White", "layer": 2, "color": kit.PIT_RGB, "alpha": SHADE,
                       "size": ["100%", "100%"], **kit.TOP}},
            {"ramp": {"type": "image", "texture": "textures/ui/riftal_shade_up", "layer": 3, "keep_ratio": False,
                      "offset": [0, "30%"], "size": ["100%", "30%"], **kit.TOP}},
            {"flat": {"type": "image", "texture": "textures/ui/White", "layer": 3, "color": kit.PIT_RGB, "alpha": 0.97,
                      "offset": [0, "60%"], "size": ["100%", "40%"], **kit.TOP}},
            {"logo": {"type": "image", "texture": "textures/ui/riftal_logo", "layer": 4, "size": ["40%", "10%x"],
                      "anchor_from": "top_middle", "anchor_to": "top_middle", "offset": [0, "8%"]}},
            {"body_box": {"type": "panel", "layer": 4, "size": ["90%", 40], "offset": ["5%", "92% - 84px"], **kit.TOP,
                          "controls": [{"body": {
                              "type": "label", "text": "#form_text", "layer": 1, "color": kit.WHITE,
                              "text_alignment": "center", "size": ["100%", "default"],
                              "anchor_from": "bottom_middle", "anchor_to": "bottom_middle"}}]}},
            {"gold": kit.button_row(["27.5% - 44px", "92% - 32px"], ["25% + 44px", 32], "riftal_wel_gold_button")},
            {"dark": kit.button_row(["52.5% + 8px", "92% - 32px"], ["20% + 36px", 32], "riftal_wel_dark_button")},
        ],
    }
