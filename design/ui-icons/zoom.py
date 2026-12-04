# -*- coding: utf-8 -*-
"""放大逐个体检：每个图标 120pt 单格，黑白底各一版，用于判断形状是否成立。"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_icons as G
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.abspath(__file__))
SS = 3
CELL = 150


def build(theme, out):
    icons = G.build_icons()
    names = list(icons)
    cols, rows = 4, 3
    W, H = cols * CELL + 80, rows * (CELL + 34) + 60
    img = Image.new("RGBA", (W * SS, H * SS), theme["bg"] + "FF")
    d = ImageDraw.Draw(img)
    for i, name in enumerate(names):
        cx = 40 + (i % cols) * CELL
        cy = 30 + (i // cols) * (CELL + 34)
        d.rounded_rectangle([cx * SS, cy * SS, (cx + CELL - 12) * SS, (cy + CELL - 12) * SS],
                            radius=12 * SS, fill=theme["card"] + "FF",
                            outline=theme["line"] + "FF")
        G.draw_icon(img, icons[name], (cx + 15, cy + 15, CELL - 42), theme["ink"])
        f = ImageFont.truetype(G.FONT, 11 * SS)
        d.text(((cx + 6) * SS, (cy + CELL - 8) * SS), name, font=f, fill=theme["sub"])
    img = img.convert("RGB").resize((W, H), Image.LANCZOS)
    img.save(out, quality=95)


build(G.LIGHT, os.path.join(ROOT, "preview", "zoom-light.png"))
print("ok")
