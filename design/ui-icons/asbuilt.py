# -*- coding: utf-8 -*-
"""装好之后的版式复核：按 Swift 代码里的真实尺寸与间距还原三个区域。"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_icons as G
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.abspath(__file__))
SS = 3
icons = G.build_icons()
L = G.LIGHT
INK, SUB, CARD, BG, LINE = L["ink"], L["sub"], L["card"], L["bg"], L["line"]
BRAND = G.BRAND


def blend(fg, bg, a):
    f = tuple(int(fg[k:k + 2], 16) for k in (1, 3, 5))
    b = tuple(int(bg[k:k + 2], 16) for k in (1, 3, 5))
    return "#%02X%02X%02X" % tuple(round(b[j] + (f[j] - b[j]) * a) for j in range(3))


def tx(d, xy, s, size, color, bold=False, anchor="la"):
    f = ImageFont.truetype(G.FONTB if bold else G.FONT, int(size * SS))
    d.text((xy[0] * SS, xy[1] * SS), s, font=f, fill=color, anchor=anchor)


W, H = 980, 622


def build():
    img = Image.new("RGBA", (W * SS, H * SS), BG + "FF")
    d = ImageDraw.Draw(img)
    tx(d, (44, 26), "装好之后的版式复核（1:1 实物尺寸）", 21, INK, bold=True)
    tx(d, (44, 62), "尺寸取自 Swift 代码：底栏图标 22 / 间距 2 / 文字 10 / 按钮高 44　"
                    "顶栏图标 18 in 34 圆　入口图标 18 in 30 徽章", 12, SUB)

    # ---------- 1 顶栏 ----------
    tx(d, (44, 96), "1 · 顶栏", 12, SUB, bold=True)
    ty = 116
    d.rounded_rectangle([48 * SS, ty * SS, 166 * SS, (ty + 34) * SS],
                        radius=17 * SS, fill=CARD + "FF", outline=LINE + "FF")
    tx(d, (64, ty + 8), "‹", 17, INK)
    tx(d, (86, ty + 8), "12月", 15, INK, bold=True)
    tx(d, (138, ty + 8), "›", 17, INK)

    def circle_btn(cx, icon, tint, bg):
        d.ellipse([(cx - 17) * SS, ty * SS, (cx + 17) * SS, (ty + 34) * SS], fill=bg + "FF")
        G.draw_icon(img, icons[icon], (cx - 9, ty + 8, 18), tint)

    circle_btn(196, "sync-cloud-check", INK, blend(INK, CARD, 0.05))
    circle_btn(236, "fn-calendar", INK, blend(INK, CARD, 0.05))
    tx(d, (268, ty + 10), "已同步 / 日历（常态）", 11, SUB)

    circle_btn(436, "sync-cloud-alert", "#FF9500", blend("#FF9500", CARD, 0.16))
    tx(d, (462, ty + 10), "同步失败", 11, SUB)
    d.ellipse([(560 - 17) * SS, ty * SS, (560 + 17) * SS, (ty + 34) * SS],
              fill=blend(BRAND, CARD, 0.14) + "FF")
    # 系统循环箭头示意（手绘，避免字体缺字形）：3/4 圆弧 + 箭头
    G.stroke_px(d, [(p[0] * SS, p[1] * SS) for p in G.arc_pts(560, ty + 17, 7.2, -60, 240)],
                1.7 * SS, BRAND)
    G.stroke_px(d, [(p[0] * SS, p[1] * SS) for p in [(560 + 3.2, ty + 8.2), (560 + 7.4, ty + 9.6),
                                                      (560 + 6.0, ty + 13.8)]],
                1.7 * SS, BRAND)
    tx(d, (586, ty + 10), "同步中：仍用系统循环箭头（例外 E1-a）", 11, SUB)

    # ---------- 2 底栏 ----------
    tx(d, (44, 176), "2 · 底栏（图标 22 + 间距 2 + 文字 10，按钮高 44）", 12, SUB, bold=True)
    by, bw, bh = 196, 388, 49
    d.rectangle([48 * SS, by * SS, (48 + bw) * SS, (by + bh) * SS], fill=CARD + "FF")
    d.line([48 * SS, by * SS, (48 + bw) * SS, by * SS], fill=LINE + "FF", width=SS)
    tabs = [("tab-detail", "详情"), ("tab-accounts", "账户"), ("tab-add", "记一笔"),
            ("tab-statistics", "统计"), ("tab-settings", "设置")]
    for i, (name, label) in enumerate(tabs):
        cx = 48 + bw / 5 * (i + 0.5)
        if name == "tab-add":
            r = 21 * SS
            d.ellipse([cx * SS - r, (by + 24) * SS - r, cx * SS + r, (by + 24) * SS + r],
                      fill=BRAND + "FF")
            G.draw_icon(img, icons[name], (cx - 13, by + 11, 26), "#FFFFFF")
        else:
            sel = i == 0
            G.draw_icon(img, icons[name], (cx - 11, by + 3, 22), BRAND if sel else SUB)
            tx(d, (cx, by + 27), label, 10, BRAND if sel else SUB, anchor="ma")
    tx(d, (448, by + 6), "22 + 2 + 12 = 36 ≤ 44", 11, SUB)
    tx(d, (448, by + 24), "竖向不溢出，重心较原版上移 1pt", 11, SUB)

    # ---------- 3 入口 ----------
    tx(d, (44, 268), "3 · AI 入口（图标 18 落在 30 徽章内，四边留白 6）", 12, SUB, bold=True)
    for i, (name, label) in enumerate([("fn-ai-scan", "AI 识图"), ("fn-voice", "语音记账")]):
        ex = 48 + i * 200
        d.rounded_rectangle([ex * SS, 288 * SS, (ex + 188) * SS, 336 * SS], radius=14 * SS, fill=CARD + "FF")
        d.rounded_rectangle([(ex + 12) * SS, 297 * SS, (ex + 42) * SS, 327 * SS],
                            radius=9 * SS, fill=blend(BRAND, CARD, 0.13) + "FF")
        G.draw_icon(img, icons[name], (ex + 18, 303, 18), BRAND)
        tx(d, (ex + 52, 306), label, 14, INK)

    # ---------- 4 3x ----------
    tx(d, (44, 358), "4 · 3× 放大（线宽与留白是否经得起放大）", 12, SUB, bold=True)
    for i, name in enumerate(["tab-detail", "tab-accounts", "tab-add", "tab-statistics",
                              "tab-settings", "fn-ai-scan", "sync-cloud-check"]):
        G.draw_icon(img, icons[name], (62 + i * 76, 380, 64), INK, scale=SS)

    # ---------- 5 汇总卡头部 ----------
    tx(d, (44, 462), "5 · 汇总卡头部与搜索入口（眼睛 18pt / 相框 19pt / 搜索 17pt）",
       12, SUB, bold=True)
    d.rounded_rectangle([48 * SS, 482 * SS, 448 * SS, 540 * SS], radius=16 * SS, fill=CARD + "FF")
    tx(d, (66, 496), "12月", 16, INK, bold=True)
    d.rounded_rectangle([104 * SS, 498 * SS, 140 * SS, 517 * SS], radius=8 * SS,
                        fill=blend("#D0443F", CARD, 0.14) + "FF")
    tx(d, (109, 500), "支出", 12, "#D0443F", bold=True)
    G.draw_icon(img, icons["card-eye-off"], (381, 497, 18), SUB)
    d.rounded_rectangle([406 * SS, 490 * SS, 436 * SS, 520 * SS], radius=8 * SS,
                        fill=blend(INK, CARD, 0.04) + "FF")
    G.draw_icon(img, icons["fn-photo"], (411, 495, 19), blend(INK, CARD, 0.35))

    # 搜索入口行（1:1）
    d.rounded_rectangle([48 * SS, 566 * SS, 448 * SS, 604 * SS], radius=10 * SS,
                        fill=blend(INK, CARD, 0.04) + "FF")
    G.draw_icon(img, icons["fn-search"], (62, 575, 17), SUB)
    tx(d, (88, 578), "搜索备注 / 金额 / 分类 / 账户", 15, SUB)

    img.convert("RGB").resize((W, H), Image.LANCZOS).save(
        os.path.join(ROOT, "preview", "asbuilt.png"), quality=95)


if __name__ == "__main__":
    build()
    print("ok")
