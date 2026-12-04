# -*- coding: utf-8 -*-
"""
巢记（NestKeep）主页图标 —— 矢量源生成器
规格：24x24pt 画布 / 统一线宽 2.0pt / 圆头端点 / 圆角接头 / 安全区 3..21

产出：
  svg/<name>.svg   预览与二次编辑用
  pdf/<name>.pdf   Xcode Assets.xcassets 直接可用（矢量、透明底）
  preview/*.png    交付对照图
"""
import math
import os

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.abspath(__file__))
CANVAS = 24.0
STROKE = 2.0

# ---------------------------------------------------------------- 基础几何
def arc_pts(cx, cy, r, a0, a1, n=None):
    """角度制；y 轴向下，角度由 +x 转向 +y（即屏幕上顺时针）。"""
    if n is None:
        n = max(10, int(abs(a1 - a0) / 2.5))
    return [(cx + r * math.cos(math.radians(a0 + (a1 - a0) * i / n)),
             cy + r * math.sin(math.radians(a0 + (a1 - a0) * i / n))) for i in range(n + 1)]


def circle_pts(cx, cy, r, n=140):
    return [(cx + r * math.cos(2 * math.pi * i / n),
             cy + r * math.sin(2 * math.pi * i / n)) for i in range(n)]


def rrect_pts(x, y, w, h, r, n=12):
    r = min(r, min(w, h) / 2)
    pts = []
    pts += arc_pts(x + r, y + r, r, 180, 270, n)          # 左上
    pts += arc_pts(x + w - r, y + r, r, 270, 360, n)      # 右上
    pts += arc_pts(x + w - r, y + h - r, r, 0, 90, n)     # 右下
    pts += arc_pts(x + r, y + h - r, r, 90, 180, n)       # 左下
    return pts


def rounded_poly(pts, radii, n=14):
    """按顶点半径做圆角（精确圆弧，非贝塞尔近似）。"""
    out = []
    m = len(pts)
    for i in range(m):
        p, prv, nxt = pts[i], pts[(i - 1) % m], pts[(i + 1) % m]
        r = radii[i]
        if r <= 0:
            out.append(p)
            continue
        v1 = (prv[0] - p[0], prv[1] - p[1]); l1 = math.hypot(*v1)
        v2 = (nxt[0] - p[0], nxt[1] - p[1]); l2 = math.hypot(*v2)
        v1 = (v1[0] / l1, v1[1] / l1); v2 = (v2[0] / l2, v2[1] / l2)
        ang = math.acos(max(-1.0, min(1.0, v1[0] * v2[0] + v1[1] * v2[1])))
        t = r / math.tan(ang / 2)
        t1 = (p[0] + v1[0] * t, p[1] + v1[1] * t)
        t2 = (p[0] + v2[0] * t, p[1] + v2[1] * t)
        bx, by = v1[0] + v2[0], v1[1] + v2[1]
        bl = math.hypot(bx, by) or 1.0
        d = r / math.sin(ang / 2)
        c = (p[0] + bx / bl * d, p[1] + by / bl * d)
        a1 = math.atan2(t1[1] - c[1], t1[0] - c[0])
        a2 = math.atan2(t2[1] - c[1], t2[0] - c[0])
        diff = (a2 - a1) % (2 * math.pi)
        if diff > math.pi:
            diff -= 2 * math.pi
        out += [(c[0] + r * math.cos(a1 + diff * k / n),
                 c[1] + r * math.sin(a1 + diff * k / n)) for k in range(n + 1)]
    return out


def circle_intersect(c1, r1, c2, r2):
    dx, dy = c2[0] - c1[0], c2[1] - c1[1]
    d = math.hypot(dx, dy)
    if d > r1 + r2 or d < abs(r1 - r2) or d == 0:
        return []
    a = (d * d + r1 * r1 - r2 * r2) / (2 * d)
    h2 = r1 * r1 - a * a
    if h2 < 0:
        return []
    h = math.sqrt(h2)
    ux, uy = dx / d, dy / d
    fx, fy = c1[0] + a * ux, c1[1] + a * uy
    return [(fx - h * uy, fy + h * ux), (fx + h * uy, fy - h * ux)]


def angle_on(center, pt):
    return math.degrees(math.atan2(pt[1] - center[1], pt[0] - center[0]))


def unwrap(a, lo):
    while a < lo:
        a += 360
    return a


def _dist_to_seg(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / (dx * dx + dy * dy)
    t = max(0.0, min(1.0, t))
    return math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy))


def split_at_cut(pts, cut_line, keepout):
    """把闭合折线在「距 cut_line 小于 keepout」的区段处断开，返回若干段开放折线。

    用途：眼罩斜线压过眼睑时留出缺口（模板图只能是单色，没法画白色描边遮盖，
    只能真的把路径断开）。起手取一个未被切断的点做旋转，保证切口之间不跨环粘连。
    """
    n = len(pts)
    cut = [_dist_to_seg(p, *cut_line) < keepout for p in pts]
    if all(cut) or not any(cut):
        return [list(pts)]
    start = cut.index(False)
    order = list(range(start, n)) + list(range(0, start))
    runs, cur = [], []
    for i in order:
        if cut[i]:
            if len(cur) > 1:
                runs.append(cur)
            cur = []
        else:
            cur.append(pts[i])
    if len(cur) > 1:
        runs.append(cur)
    # order 是环的旋转，末点与首点相邻：若首尾都未被切，合成同一段
    if len(runs) > 1 and not cut[order[-1]] and not cut[order[0]]:
        runs[0] = runs[-1] + runs[0]
        runs.pop()
    return runs


# ---------------------------------------------------------------- 图标定义
# 每个图标 -> dict(strokes=[(pts, width, closed)], fills=[pts])
def build_icons():
    I = {}

    # 1 详情：三行「圆点 + 横线」，表达账单明细
    st, fl = [], []
    for y in (6.6, 12.0, 17.4):
        fl.append(circle_pts(4.3, y, 1.15))
        st.append(([(8.8, y), (20.0, y)], STROKE, False))
    I["tab-detail"] = dict(strokes=st, fills=fl, cn="详情")

    # 2 账户：钱包（主体 + 右侧扣袋与主体右缘共线合并 + 实心扣）
    #   光学尺寸比其余图标小 6%（圆角矩形的周长远大于线条图标，同尺寸会显重）
    st = [(rrect_pts(3.2, 6.9, 17.6, 12.6, 3.2), STROKE, True),
          (rrect_pts(13.2, 11.1, 7.6, 4.9, 2.2), STROKE, True)]
    fl = [circle_pts(17.4, 13.55, 1.1)]
    I["tab-accounts"] = dict(strokes=st, fills=fl, cn="账户")

    # 3 加号：线宽 2.6（压在 42pt 渐变圆钮上，需压得住底色）
    st = [([(4.2, 12), (19.8, 12)], 2.6, False),
          ([(12, 4.2), (12, 19.8)], 2.6, False)]
    I["tab-add"] = dict(strokes=st, fills=[], cn="记一笔")

    # 4 统计：三柱 + 基线（柱高递进，底部落在基线上）
    st = [([(4.0, 20.0), (20.0, 20.0)], STROKE, False),
          ([(6.9, 20.0), (6.9, 13.6)], STROKE, False),
          ([(12.0, 20.0), (12.0, 9.6)], STROKE, False),
          ([(17.1, 20.0), (17.1, 5.0)], STROKE, False)]
    I["tab-statistics"] = dict(strokes=st, fills=[], cn="统计")

    # 5 设置：8 齿齿轮（齿高 1.6、齿顶半角 9.5°、收腰 6°）
    #   8 齿/18° 齿宽是 22pt 下仍能读出「齿轮」而非「花」的下限；齿再少就成花瓣
    cy = cx = 12.0
    body_r, tip_r, teeth = 6.2, 7.7, 8
    step = 360.0 / teeth
    gear = []
    for i in range(1440):
        th = i * 0.25
        d = abs(((th + step / 2) % step) - step / 2)   # 距最近齿中心的角距
        if d <= 9.5:
            r = tip_r
        elif d <= 15.5:
            u = (d - 9.5) / 6.0
            r = tip_r + (body_r - tip_r) * (u * u * (3 - 2 * u))
        else:
            r = body_r
        gear.append((cx + r * math.cos(math.radians(th)), cy + r * math.sin(math.radians(th))))
    st = [(gear, STROKE, True), (circle_pts(cx, cy, 2.85), STROKE, True)]
    I["tab-settings"] = dict(strokes=st, fills=[], cn="设置")

    # 6 AI 识图：相机（机身+取景凸台一体轮廓）+ 镜头 + 中心点
    #   光学尺寸比画布内框小 2%（周长密集，同尺寸会压住同排的云与放大镜）
    body = rounded_poly(
        [(3.2, 7.6), (8.8, 7.6), (9.8, 5.2), (14.2, 5.2), (15.2, 7.6),
         (20.8, 7.6), (20.8, 19.8), (3.2, 19.8)],
        [3.2, 1.2, 1.0, 1.0, 1.2, 3.2, 3.2, 3.2])
    st = [(body, STROKE, True), (circle_pts(12, 13.6, 3.7, 120), STROKE, True)]
    fl = [circle_pts(12, 13.6, 1.1)]
    I["fn-ai-scan"] = dict(strokes=st, fills=fl, cn="AI 识图")

    # 7 语音记账：麦克风（胶囊 + 托架 + 立柱 + 底座）
    #   音头加宽到 6.0、托架 r5.3，把 12.1 的外廓拉到 13.4，缩小与相机/日历的宽度落差
    st = [(rrect_pts(9.0, 3.9, 6.0, 10.2, 3.0), STROKE, True),
          (arc_pts(12.0, 11.6, 5.3, 0, 180), STROKE, False),
          ([(12.0, 16.9), (12.0, 19.4)], STROKE, False),
          ([(9.3, 19.4), (14.7, 19.4)], STROKE, False)]
    I["fn-voice"] = dict(strokes=st, fills=[], cn="语音记账")

    # 8 搜索：放大镜（镜圈 r6.1 + 45° 柄）
    st = [(circle_pts(10.5, 10.3, 6.1, 130), STROKE, True),
          ([(14.6, 14.4), (19.1, 18.9)], STROKE, False)]
    I["fn-search"] = dict(strokes=st, fills=[], cn="搜索")

    # 9 日历：外框 + 表头线 + 双挂钩 + 三个日期点
    #   光学尺寸收 6%（外框+表头+挂钩+三点，是全家最密的轮廓）
    st = [(rrect_pts(3.6, 5.8, 16.8, 14.0, 2.9), STROKE, True),
          ([(3.6, 10.6), (20.4, 10.6)], STROKE, False),
          ([(8.6, 3.6), (8.6, 7.0)], STROKE, False),
          ([(15.4, 3.6), (15.4, 7.0)], STROKE, False)]
    fl = [circle_pts(x, 15.2, 1.05) for x in (8.4, 12.0, 15.6)]
    I["fn-calendar"] = dict(strokes=st, fills=fl, cn="日历")

    # 10-12 云同步三态：三段圆弧 + 底边，解析求出切点（无近似）
    # 顶部隆起抬到 3pt（低于此值三团会被视觉融成一个胶囊）
    A = ((6.9, 13.6), 3.4)      # 左
    B = ((12.0, 11.9), 5.3)     # 上
    C = ((17.1, 13.4), 3.6)     # 右
    yb = 17.0                   # 底边（各圆的下切点）
    p1 = min(circle_intersect(A[0], A[1], B[0], B[1]), key=lambda p: p[0])
    p2 = max(circle_intersect(B[0], B[1], C[0], C[1]), key=lambda p: p[0])
    cloud = (arc_pts(A[0][0], A[0][1], A[1], 90, unwrap(angle_on(A[0], p1), 90))
             + arc_pts(B[0][0], B[0][1], B[1], unwrap(angle_on(B[0], p1), 0),
                       unwrap(angle_on(B[0], p2), 0))
             + arc_pts(C[0][0], C[0][1], C[1], unwrap(angle_on(C[0], p2), 0), 450)
             + [(A[0][0], yb)])
    cloud[0] = (A[0][0], yb)

    I["sync-cloud"] = dict(strokes=[(cloud, STROKE, True)], fills=[], cn="未同步")
    # 已同步：对勾（体内，靠上收敛以避开底边内壁）
    check = [[(9.4, 12.8), (11.3, 14.7), (15.0, 11.0)]]
    I["sync-cloud-check"] = dict(strokes=[(cloud, STROKE, True),
                                          (check[0], STROKE, False)],
                                 fills=[], cn="同步成功")
    # 同步失败：感叹号
    I["sync-cloud-alert"] = dict(strokes=[(cloud, STROKE, True),
                                          ([(12.0, 10.9), (12.0, 13.7)], STROKE, False)],
                                 fills=[circle_pts(12.0, 15.0, 0.9)], cn="同步失败")

    # 13 换背景图：相框 + 太阳 + 山脊（山脊两端落在相框内沿，读作地平线）
    st = [(rrect_pts(2.9, 5.4, 18.2, 13.2, 2.8), STROKE, True),
          ([(3.6, 17.6), (8.8, 11.6), (12.2, 14.8), (14.6, 12.4), (20.4, 17.6)], STROKE, False)]
    fl = [circle_pts(16.4, 9.4, 1.5)]
    I["fn-photo"] = dict(strokes=st, fills=fl, cn="换背景图")

    # 14-15 金额显隐：杏形眼睑（上下两段圆弧，交点精确落在两端角）
    eye_y, half = 12.4, 8.9          # 半弦长 8.9 → 左右角 x = 3.1 / 20.9
    bulge = 6.2
    R = (half ** 2 + bulge ** 2) / (2 * bulge)
    up_cy = eye_y + (R - bulge)
    lo_cy = eye_y - (R - bulge)
    corner_dx = half
    corner_dy = -(R - bulge)
    a_up = math.degrees(math.atan2(corner_dy, -corner_dx)) % 360     # 左角
    a_up2 = math.degrees(math.atan2(corner_dy, corner_dx)) % 360     # 右角
    lid = (arc_pts(12.0, up_cy, R, a_up, a_up2)
           + arc_pts(12.0, lo_cy, R, 360 - a_up2, 360 - a_up))
    I["card-eye"] = dict(strokes=[(lid, STROKE, True)],
                         fills=[circle_pts(12.0, eye_y, 2.3)], cn="显示金额")
    # 斜线压过处把眼睑断开：模板图无法用白色描边遮盖，只能真断路径
    slash = [(4.2, 4.6), (19.8, 19.4)]
    st = [(seg, STROKE, False) for seg in split_at_cut(lid, slash, 2.1)]
    st.append((slash, STROKE, False))
    I["card-eye-off"] = dict(strokes=st, fills=[], cn="隐藏金额")
    return I


# ---------------------------------------------------------------- 写出 SVG / PDF
def to_svg(icon):
    w = CANVAS
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w:g}" height="{w:g}" '
             f'viewBox="0 0 {w:g} {w:g}">']
    for pts in icon["fills"]:
        d = "M " + " L ".join(f"{x:.3f},{y:.3f}" for x, y in pts) + " Z"
        parts.append(f'<path d="{d}" fill="#000" stroke="none"/>')
    for pts, sw, closed in icon["strokes"]:
        d = "M " + " L ".join(f"{x:.3f},{y:.3f}" for x, y in pts) + (" Z" if closed else "")
        parts.append(f'<path d="{d}" fill="none" stroke="#000" stroke-width="{sw:g}" '
                     f'stroke-linecap="round" stroke-linejoin="round"/>')
    parts.append("</svg>")
    return "\n".join(parts)


def content_stream(icon):
    ops = [f"{STROKE:g} w 1 J 1 j 0 G 0 g"]
    for pts in icon["fills"]:
        seg = [f"{pts[0][0]:.3f} {CANVAS - pts[0][1]:.3f} m"]
        seg += [f"{x:.3f} {CANVAS - y:.3f} l" for x, y in pts[1:]]
        ops.append("\n".join(seg) + "\nh f")
    for pts, sw, closed in icon["strokes"]:
        seg = [f"{sw:g} w", f"{pts[0][0]:.3f} {CANVAS - pts[0][1]:.3f} m"]
        seg += [f"{x:.3f} {CANVAS - y:.3f} l" for x, y in pts[1:]]
        ops.append("\n".join(seg) + ("\nh S" if closed else "\nS"))
    return "\n".join(ops).encode("ascii")


def to_pdf(icon):
    stream = content_stream(icon)
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        (f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {CANVAS:g} {CANVAS:g}] "
         f"/Resources << >> /Contents 4 0 R >>").encode("ascii"),
        b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n" + stream + b"\nendstream",
    ]
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, body in enumerate(objs, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n".encode()
    out += b"0000000000 65535 f \n"
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += (f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n").encode()
    return bytes(out)


# ---------------------------------------------------------------- 预览渲染
FONT = "C:/Windows/Fonts/msyh.ttc"
FONTB = "C:/Windows/Fonts/msyhbd.ttc"
SS = 3  # 超采样倍数

LIGHT = dict(bg="#F2F2F7", card="#FFFFFF", ink="#1F2937", sub="#8A8F98", line="#E4E4EA")
DARK = dict(bg="#1C1C1E", card="#252530", ink="#E8EAED", sub="#8E8E93", line="#33333F")
BRAND = "#26A69A"


def stroke_px(d, pts, w, color, closed=False):
    if len(pts) < 2:
        return
    seq = list(pts) + ([pts[0]] if closed else [])
    d.line(seq, fill=color, width=max(1, int(round(w))), joint="curve")
    r = w / 2.0
    for p in ([pts[0], pts[-1]] if not closed else [pts[0]]):
        d.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=color)


def draw_icon(img, icon, box, color, scale=SS):
    """在 box=(x,y,size) 的方形内绘制；size 为逻辑 pt。"""
    x, y, size = box
    k = size * scale / CANVAS
    ox, oy = x * scale, y * scale
    layer = Image.new("RGBA", (int(size * scale) + 4, int(size * scale) + 4), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for pts in icon["fills"]:
        d.polygon([(p[0] * k, p[1] * k) for p in pts], fill=color)
    for pts, sw, closed in icon["strokes"]:
        stroke_px(d, [(p[0] * k, p[1] * k) for p in pts], sw * k, color, closed)
    img.alpha_composite(layer, (int(ox), int(oy)))


def text(d, xy, s, size, color, bold=False, anchor="la"):
    f = ImageFont.truetype(FONTB if bold else FONT, int(size * SS))
    d.text((xy[0] * SS, xy[1] * SS), s, font=f, fill=color, anchor=anchor)


def build_sheet(icons, theme, out_path):
    W, H = 1040, 1030
    img = Image.new("RGBA", (W * SS, H * SS), theme["bg"] + "FF")
    d = ImageDraw.Draw(img)

    def card(x, y, w, h, r=16):
        d.rounded_rectangle([x * SS, y * SS, (x + w) * SS, (y + h) * SS],
                            radius=r * SS, fill=theme["card"] + "FF")

    text(d, (44, 36), "巢记 · 主页图标重设计", 27, theme["ink"], bold=True)
    text(d, (44, 78),
         "24×24pt 画布　统一线宽 2.0pt　圆头端点 / 圆角接头　安全区 3–21pt　单色可染色",
         14, theme["sub"])

    # ---------- 1 : 1:1 真实尺寸模拟 ----------
    card(44, 122, 952, 210)
    text(d, (68, 146), "1 · 真实尺寸（1:1）", 14, theme["ink"], bold=True)
    text(d, (68, 168), "左：底栏　图标 22pt / 文字 10pt　　右：功能入口　图标 18pt / 徽章 30pt",
         12, theme["sub"])

    tabs = [("tab-detail", "详情"), ("tab-accounts", "账户"),
            ("tab-add", "记一笔"), ("tab-statistics", "统计"), ("tab-settings", "设置")]
    bx, by, bw, bh = 68, 196, 392, 62
    d.rounded_rectangle([bx * SS, by * SS, (bx + bw) * SS, (by + bh) * SS],
                        radius=10 * SS, fill=theme["card"] + "FF",
                        outline=theme["line"] + "FF", width=int(1 * SS))
    d.line([(bx) * SS, (by + 0.6) * SS, (bx + bw) * SS, (by + 0.6) * SS],
           fill=theme["line"] + "FF", width=SS)
    for i, (name, label) in enumerate(tabs):
        cx = bx + bw / len(tabs) * (i + 0.5)
        if name == "tab-add":
            r = 21 * SS
            d.ellipse([cx * SS - r, (by + 29) * SS - r, cx * SS + r, (by + 29) * SS + r],
                      fill=BRAND + "FF")
            draw_icon(img, icons[name], (cx - 11, by + 18, 22), "#FFFFFF")
        else:
            sel = (i == 0)
            draw_icon(img, icons[name], (cx - 11, by + 8, 22),
                      BRAND if sel else theme["sub"])
            text(d, (cx, by + 38), label, 10, BRAND if sel else theme["sub"], anchor="ma")

    def blend(fg, bg, a):
        f = tuple(int(fg[k:k + 2], 16) for k in (1, 3, 5))
        b = tuple(int(bg[k:k + 2], 16) for k in (1, 3, 5))
        return "#%02X%02X%02X" % tuple(round(b[j] + (f[j] - b[j]) * a) for j in range(3))

    for i, (name, label) in enumerate([("fn-ai-scan", "AI 识图"), ("fn-voice", "语音记账")]):
        ex = 500 + i * 244
        d.rounded_rectangle([ex * SS, 200 * SS, (ex + 220) * SS, 248 * SS],
                            radius=14 * SS, fill=theme["line"] + "FF")
        d.rounded_rectangle([(ex + 12) * SS, 209 * SS, (ex + 42) * SS, 239 * SS],
                            radius=9 * SS, fill=blend(BRAND, theme["line"], 0.13) + "FF")
        draw_icon(img, icons[name], (ex + 18, 215, 18), BRAND)
        text(d, (ex + 52, 218), label, 14, theme["ink"])
    text(d, (500, 272), "选中 = 主色 100%　未选中 = 次级灰　徽章底 = 主色 13% 叠在卡片上",
         12, theme["sub"])

    # ---------- 2 · 3× 网格 ----------
    card(44, 348, 952, 444)
    text(d, (68, 372), "2 · 全套 15 枚（3× 放大）", 14, theme["ink"], bold=True)
    text(d, (68, 394), "同一线宽 / 同一安全区 / 同一圆头规范 —— 这是「家族同源」的验收视图",
         12, theme["sub"])
    cols = 6
    cw = (952 - 24) / cols
    for i, (name, ic) in enumerate(icons.items()):
        cx = 56 + cw * (i % cols) + cw / 2
        cy = 424 + (i // cols) * 122
        draw_icon(img, ic, (cx - 36, cy, 72), theme["ink"], scale=SS)
        text(d, (cx, cy + 82), ic["cn"], 11, theme["ink"], anchor="ma")
        text(d, (cx, cy + 98), name, 9, theme["sub"], anchor="ma")

    # ---------- 3 · 尺寸阶梯 ----------
    card(44, 816, 952, 152)
    text(d, (68, 840), "3 · 尺寸阶梯", 14, theme["ink"], bold=True)
    text(d, (68, 862), "以齿形最密的「设置」为例：14pt 是 22pt 的 64%，齿槽已开始并拢，"
                       "28pt 以下不建议再放大细节", 12, theme["sub"])
    ladder = [(36, "36"), (28, "28"), (22, "22"), (18, "18"), (16, "16"), (14, "14")]
    x = 92
    for size, lab in ladder:
        draw_icon(img, icons["tab-settings"], (x, 888 + (36 - size) / 2, size), theme["ink"])
        text(d, (x + size / 2, 932), lab + "pt", 10, theme["sub"], anchor="ma")
        x += size + 54

    img = img.convert("RGB").resize((W, H), Image.LANCZOS)
    img.save(out_path, quality=95)
    return out_path

# ---------------------------------------------------------------- main
def main():
    icons = build_icons()
    for name, ic in icons.items():
        with open(os.path.join(ROOT, "svg", name + ".svg"), "w", encoding="utf-8") as f:
            f.write(to_svg(ic))
        with open(os.path.join(ROOT, "pdf", name + ".pdf"), "wb") as f:
            f.write(to_pdf(ic))

    build_sheet(icons, LIGHT, os.path.join(ROOT, "preview", "sheet-light.png"))
    build_sheet(icons, DARK, os.path.join(ROOT, "preview", "sheet-dark.png"))
    print("icons:", len(icons))
    for n in icons:
        p = os.path.join(ROOT, "pdf", n + ".pdf")
        print(f"  {n:22s} {os.path.getsize(p):6d} B")


if __name__ == "__main__":
    main()
