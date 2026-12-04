# -*- coding: utf-8 -*-
"""重量校验条：12 个图标同尺寸并排，检查是否有某个「跳出来」。"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_icons as G
from PIL import Image

ROOT = os.path.dirname(os.path.abspath(__file__))
icons = G.build_icons()
names = list(icons)


def strip(theme, scale, tag):
    pad, gap = 18, 16
    W = pad * 2 + len(names) * 24 * scale + (len(names) - 1) * gap * scale
    H = 24 * scale + pad * 2
    img = Image.new("RGBA", (W, H), theme["card"] + "FF")
    for i, n in enumerate(names):
        x = pad + i * (24 + gap) * scale
        G.draw_icon(img, icons[n], (x, pad, 24 * scale), theme["ink"], scale=1)
    img.convert("RGB").save(os.path.join(ROOT, "preview", f"weight-{tag}.png"))


strip(G.LIGHT, 1, "light")
strip(G.LIGHT, 4, "light@4x")
strip(G.DARK, 1, "dark")
print("ok")
