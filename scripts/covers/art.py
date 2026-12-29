"""每種材料的平面圖（全部自己畫，不用原版素材）。
panel(材料, 花樣, 寬公尺, 高公尺, 背面, 州徽) → 蓋著的樣子；lift(那張圖, 材料, 背面, 下緣, 上緣, 幾成) → 掀開的樣子。州徽＝肯塔基州旗的圖案在多高（0＝上緣）。
畫在 PX 像素／公尺的平面上，貼到牆面時縮成約 64 像素／公尺，所以線條故意畫粗。字用 PT Serif（OFL，fonts/）。"""
import os
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter
from tear import tear
PX = 300
HEAD = ["ROADS SHUT", "STAY INSIDE", "FAIR CALLED OFF", "RAIN ALL WEEK", "MILK PRICE UP", "BRIDGE CLOSED", "NO SCHOOL", "WHERE IS HELP"]   # 自己編的標題
MATS = ("news", "card", "bag", "sheet", "tarp", "flagus", "flagky")   # 新的加在最後：花樣的亂數用順序當種子
TAPE = {"news": (203, 183, 128), "card": (150, 153, 156), "bag": (158, 161, 165)}


def font(px):
    return ImageFont.truetype(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fonts", "PTSerif-Bold.ttf"), max(6, int(px)))


def noise(rng, h, w, cell):
    """平滑雜訊 0..1"""
    g = rng.random((max(2, int(h / cell) + 2), max(2, int(w / cell) + 2)))
    return np.asarray(Image.fromarray((g * 255).astype("uint8")).resize((w, h), Image.BICUBIC), float) / 255


def tint(img, rng, amount, cell):
    a = np.asarray(img, float).copy(); n = noise(rng, a.shape[0], a.shape[1], cell)
    a[..., :3] *= (1 - amount / 2 + amount * n)[..., None]
    return Image.fromarray(a.clip(0, 255).astype("uint8"), "RGBA")


def news_page(rng, w, h):
    """一張攤開的報紙頁（公尺）"""
    W, H = int(w * PX), int(h * PX); tone = rng.uniform(.93, 1.04); warm = rng.uniform(0, 14)
    paper = tuple(int(min(255, c * tone)) for c in (216, 209, 188 - warm))
    im = Image.new("RGBA", (W, H), paper + (255,)); d = ImageDraw.Draw(im); m = int(.022 * PX); y = m
    ink, grey = (52, 50, 48), (134, 130, 120)
    if rng.random() < .75:
        t = HEAD[rng.integers(len(HEAD))]; f = font(.085 * PX)
        while d.textlength(t, f) > W - 2 * m: f = font(f.size - 1)
        d.text((m, y - f.size * .15), t, ink, f); y += int(f.size * 1.15)
        d.rectangle((m, y, W - m, y + 3), ink); y += 14
    cols = 2 if w < .34 else 3; gap = int(.018 * PX); cw = (W - 2 * m - gap * (cols - 1)) // cols
    pc = rng.integers(cols - 1) if cols > 1 else 0; pw = cw * 2 + gap; ph = int(H * rng.uniform(.2, .32)); py = y + int(H * rng.uniform(0, .25))
    for c in range(cols):
        x = m + c * (cw + gap); yy = y
        while yy < H - m:
            if pc <= c <= pc + 1 and py - 8 < yy < py + ph + 8: yy += 13; continue
            if rng.random() < .04: d.rectangle((x, yy, x + int(cw * .8), yy + 9), ink); yy += 20; continue
            d.rectangle((x, yy, x + int(cw * (rng.uniform(.4, .8) if rng.random() < .15 else 1)), yy + 5), grey); yy += 13
    x = m + pc * (cw + gap)
    if py + ph < H - m:
        d.rectangle((x, py, x + pw, py + ph), (120, 117, 108))
        d.polygon([(x, py + ph), (x + pw * .3, py + ph * .45), (x + pw * .55, py + ph * .75), (x + pw * .8, py + ph * .35), (x + pw, py + ph)], (82, 80, 74))
        d.ellipse((x + pw * .68, py + ph * .12, x + pw * .82, py + ph * .12 + pw * .14), (188, 183, 168))
    d.line((W // 2, 0, W // 2, H), tuple(int(c * .93) for c in paper), 4)
    return tint(im, rng, .10, .12 * PX)


def card_piece(rng, w, h, back):
    W, H = int(w * PX), int(h * PX); tone = rng.uniform(.92, 1.06)
    base = tuple(int(c * tone) for c in ((168, 128, 84) if not back else (156, 119, 79)))
    im = Image.new("RGBA", (W, H), base + (255,)); d = ImageDraw.Draw(im); dark = tuple(int(c * .72) for c in base); mid = tuple(int(c * .90) for c in base)
    for x in range(0, W, 18): d.line((x, 0, x, H), tuple(int(c * .955) for c in base), 5)   # 瓦楞
    fy = int(H * rng.uniform(.22, .32)); d.rectangle((0, fy, W, fy + 6), dark); d.rectangle((0, fy + 6, W, fy + 11), tuple(min(255, int(c * 1.1)) for c in base))   # 摺痕
    if h > .9: gy = int(H * rng.uniform(.68, .78)); d.rectangle((0, gy, W, gy + 6), dark)
    if not back:
        s = min(W, H) * .30; x, y = W * rng.uniform(.14, .28), fy + H * .08; ink = (92, 62, 38)
        for k in (0, 1):   # 朝上箭頭
            cx = x + k * s * .75
            d.polygon([(cx, y + s * .45), (cx + s * .28, y), (cx + s * .56, y + s * .45)], ink); d.rectangle((cx + s * .18, y + s * .42, cx + s * .38, y + s), ink)
        d.rectangle((x, y + s * 1.10, x + s * 1.31, y + s * 1.18), ink)
        f = font(s * .34); d.text((x, y + s * 1.2), "THIS SIDE UP", ink, f)
    d.rectangle((0, 0, W - 1, H - 1), outline=dark, width=6)
    im = tint(im, rng, .14, .25 * PX)
    return im


def bag_piece(rng, w, h):
    """垃圾袋：黑底、皺褶反光"""
    W, H = int(w * PX), int(h * PX); y, x = np.mgrid[0:H, 0:W] / PX
    warp = noise(rng, H, W, .30 * PX) * .8 + noise(rng, H, W, .09 * PX) * .18
    z = np.zeros((H, W))
    for _ in range(5):
        th = rng.uniform(-.9, .9); fq = rng.uniform(5, 13)
        z += (1 - np.abs(np.sin((x * np.cos(th) + y * np.sin(th) * .55) * fq + warp * rng.uniform(2, 5) + rng.uniform(0, 6)))) ** 3 * rng.uniform(.5, 1)
    z = np.asarray(Image.fromarray((z / z.max() * 255).astype("uint8")).filter(ImageFilter.GaussianBlur(4)), float) / 255
    gy, gx = np.gradient(z); lit = np.clip((-gx * .8 - gy) * 26, -1, 1.6)
    v = 34 + 16 * noise(rng, H, W, .4 * PX) + 26 * np.clip(lit, -1, .5) + 95 * np.clip(lit - .55, 0, 1) ** 1.1
    c = np.dstack([v * .96, v * .985, v * 1.07, np.full((H, W), 255.)])
    return Image.fromarray(c.clip(8, 255).astype("uint8"), "RGBA")


def drape(rng, w, h, bands, depth):
    """直的垂褶；bands＝粗到細每種每公尺幾道"""
    W, H = int(w * PX), int(h * PX); y, x = np.mgrid[0:H, 0:W] / PX
    drift = noise(rng, H, W, .55 * PX); z = np.zeros((H, W))
    for f in [rng.uniform(*b) for b in bands]:
        z += np.cos(2 * np.pi * x * f + rng.uniform(0, 6) + (drift - .5) * 5 + y * rng.uniform(-.7, .7)) * (depth / f)
    return z


def hem(rng, w, h):
    """布的輪廓：上緣在釘子之間往下垂，其他三邊微微不齊"""
    W, H = int(w * PX), int(h * PX); y, x = np.mgrid[0:H, 0:W] / PX
    edge = lambda n, amp: (noise(rng, 4, n, .10 * PX)[1] - .5) * 2 * amp
    return (y > .004 + .010 * np.abs(np.sin(np.pi * x / w * round(w / .3 + 1)))) & (y < h - .012 + edge(W, .012)[None, :]) & (x > .006 + edge(H, .006)[:, None]) & (x < w - .006 + edge(H, .006)[:, None])


def sheet_piece(rng, w, h, striped):
    """床單：直的垂褶、上下緣有車線；striped＝下襬兩條藍邊"""
    W, H = int(w * PX), int(h * PX); y = np.mgrid[0:H, 0:W][0] / PX
    z = drape(rng, w, h, ((4.2, 5.2), (7, 9), (12, 15)), 4.6)
    v = 1 + .125 * z * np.clip(.45 + y / h, 0, 1) + .10 * (noise(rng, H, W, .35 * PX) - .5)
    c = np.dstack([np.full((H, W), k, float) for k in (216, 210, 194)])
    for a, b, col in ((.045, .052, (168, 160, 142)), (h - .052, h - .045, (168, 160, 142))) + (((h - .17, h - .135, (96, 122, 158)), (h - .115, h - .095, (96, 122, 158))) if striped else ()):
        c[(y >= a) & (y < b)] = col
    return Image.fromarray(np.dstack([(c * v[..., None]).clip(0, 255), hem(rng, w, h) * 255.]).astype("uint8"), "RGBA")


def us_flag(W, H):
    """美國國旗直著掛：條紋直的，星區在看的人左上（兩面都是）"""
    im = Image.new("RGBA", (W, H), (226, 220, 208, 255)); d = ImageDraw.Draw(im)
    for k in range(0, 13, 2): d.rectangle((W * k / 13, 0, W * (k + 1) / 13, H), (178, 40, 52))
    cw, ch = W * 7 / 13, H * .40; r = min(ch / 12, cw / 10) * .82
    d.rectangle((0, 0, cw, ch), (44, 52, 104))
    for col in range(9):                                                                 # 六與五交錯共 50 顆
        for row in range(6 - col % 2):
            x, y = cw * (col + 1) / 10, ch * (2 * row + 1 + col % 2) / 12
            d.polygon([(x + q * np.sin(np.pi * k / 5), y - q * np.cos(np.pi * k / 5)) for k in range(10) for q in (r if k % 2 == 0 else r * .42,)], fill=(236, 232, 224))
    return im


def ky_flag(W, H, seal):
    """肯塔基州旗：整面藍底，州徽正著、不變形；seal＝州徽的高度（0＝上緣）"""
    im = Image.new("RGBA", (W, H), (36, 62, 120, 255)); d = ImageDraw.Draw(im); gold = (214, 172, 58)
    R = min(W * .33, H * .34); cx, cy = W / 2, H * seal if H > W else H * .54
    for k in range(26):                                                                  # 上半圈是文字的位置
        a = np.pi * (1.08 + .84 * k / 25); u, v = np.cos(a), np.sin(a); s = R * .035
        if k not in (12, 15): d.polygon([(cx + R * q * u - t * s * v, cy + R * q * v + t * s * u) for q, t in ((1.10, -1), (1.10, 1), (1.26, 1), (1.26, -1))], fill=gold)
    for k in range(60):                                                                  # 下半圈是一枝黃花
        a = np.pi * (.05 + .90 * k / 59); j = 1.10 + .07 * np.sin(k * 2.4); x, y = cx + R * j * np.cos(a), cy + R * j * np.sin(a); s = R * (.085 if k % 3 else .11)
        d.ellipse((x - s, y - s, x + s, y + s), gold if k % 3 else (92, 128, 66))
    d.ellipse((cx - R, cy - R, cx + R, cy + R), gold); q = R * .94; d.ellipse((cx - q, cy - q, cx + q, cy + q), (222, 218, 202))
    box = lambda x0, y0, x1, y1, col: d.rectangle((cx + R * x0, cy + R * y0, cx + R * x1, cy + R * y1), col)
    for s, coat in ((-.27, (70, 60, 52)), (.27, (150, 110, 62))):                        # 兩個人握手
        legs = tuple(int(c * .7) for c in coat)
        d.ellipse((cx + R * (s - .11), cy - R * .62, cx + R * (s + .11), cy - R * .38), (196, 152, 118))
        d.polygon([(cx + R * (s + x), cy + R * y) for x, y in ((-.20, -.34), (.20, -.34), (.17, .16), (-.17, .16))], coat)
        box(s - .15, .14, s - .03, .62, legs); box(s + .03, .14, s + .15, .62, legs)
    box(-.20, -.20, .20, -.08, (120, 92, 66)); box(-.62, .60, .62, .67, (96, 116, 72))
    return im


def flag_piece(rng, w, h, im):
    """旗子：把畫好的圖案變成垂著的布"""
    W, H = im.size; y = np.mgrid[0:H, 0:W][0] / PX; a = np.asarray(im, float).copy()
    z = drape(rng, w, h, ((3.2, 4.2), (6, 8)), 3.6)
    a[..., :3] *= (1 + .13 * z * np.clip(.35 + y / h, 0, 1) + .12 * (noise(rng, H, W, .35 * PX) - .5))[..., None]
    a[..., 3] = hem(rng, w, h) * 255.
    return Image.fromarray(a.clip(0, 255).astype("uint8"), "RGBA")


def tarp_piece(rng, w, h, back):
    """防水布：橘黃底、摺過的格線、包邊和雞眼扣"""
    W, H = int(w * PX), int(h * PX); base = np.array((176, 142, 90) if back else (204, 146, 58), float); y, x = np.mgrid[0:H, 0:W] / PX
    warp = noise(rng, H, W, .34 * PX) * .9 + noise(rng, H, W, .11 * PX) * .22; z = np.zeros((H, W))
    for _ in range(4):
        th = rng.uniform(-1.2, 1.2); z += (1 - np.abs(np.sin((x * np.cos(th) + y * np.sin(th) * .6) * rng.uniform(4, 8) + warp * rng.uniform(2, 4) + rng.uniform(0, 6)))) ** 4 * rng.uniform(.5, 1)
    z = np.asarray(Image.fromarray((z / z.max() * 255).astype("uint8")).filter(ImageFilter.GaussianBlur(4)), float) / 255
    gy, gx = np.gradient(z); v = 1 + np.clip((-gx * .8 - gy) * 13, -.24, .34) + .10 * (noise(rng, H, W, .5 * PX) - .5)
    def crease(t, n, px):                          # 收在店裡時摺出來的格線：一暗一亮
        d = t * n - np.round(t * n); on = (np.abs(d) * px / n < 4) & (t > .06) & (t < .94)
        return .13 * (on & (d >= 0)) - .16 * (on & (d < 0))
    v = v + crease(x / w, max(2, round(w / .42)), W) + crease(y / h, max(2, round(h / .46)), H)
    c = base * v[..., None]; e = np.minimum(np.minimum(x, w - x), np.minimum(y, h - y)); c[e < .045] *= .80; c[(e >= .045) & (e < .056)] *= .62
    im = Image.fromarray(np.dstack([c.clip(0, 255), np.full((H, W), 255.)]).astype("uint8"), "RGBA"); d = ImageDraw.Draw(im); r = .030 * PX
    nx, ny = max(2, round(w / .32) + 1), max(2, round(h / .36) + 1)
    for i in range(nx):
        for j in range(ny):
            if i in (0, nx - 1) or j in (0, ny - 1):
                a, b = (.042 + (w - .084) * i / (nx - 1)) * PX, (.042 + (h - .084) * j / (ny - 1)) * PX
                d.ellipse((a - r, b - r, a + r, b + r), (214, 210, 196)); d.ellipse((a - r * .45, b - r * .45, a + r * .45, b + r * .45), (52, 42, 30))
    return im


def put(canvas, piece, cx, cy, deg, shadow=70):
    """貼一塊（中心點，公尺），帶影子"""
    p = piece.rotate(deg, Image.BICUBIC, expand=True); x, y = int(cx * PX - p.width / 2), int(cy * PX - p.height / 2)
    if shadow:
        s = Image.new("RGBA", (p.width + 40, p.height + 40)); s.paste((0, 0, 0, shadow), (20, 20), p.split()[3])
        s = s.filter(ImageFilter.GaussianBlur(7)); lay = Image.new("RGBA", canvas.size); lay.paste(s, (x - 14, y - 10)); lay.putalpha(Image.fromarray(np.minimum(np.asarray(lay.split()[3]), np.asarray(canvas.split()[3]))))
        canvas.alpha_composite(lay)
    lay = Image.new("RGBA", canvas.size); lay.paste(p, (x, y), p); canvas.alpha_composite(lay)


def tape(canvas, mat, rng, cx, cy, length, deg, width=.055):
    W, H = int(length * PX), int(width * PX); base = TAPE[mat]
    im = Image.new("RGBA", (W, H), base + (255,)); d = ImageDraw.Draw(im)
    d.rectangle((0, 0, W, 3), tuple(min(255, c + 34) for c in base)); d.rectangle((0, H - 4, W, H), tuple(int(c * .7) for c in base))
    for _ in range(int(length * 14)): x = rng.integers(W); d.line((x, 0, x + rng.integers(-6, 6), H), tuple(int(c * rng.uniform(.85, 1.1)) for c in base), 2)
    put(canvas, im, cx, cy, deg, 60)


def panel(mat, var, w, h, back=False, seal=.5):
    rng = np.random.default_rng([MATS.index(mat), var, int(w * 100), int(h * 100)])
    c = Image.new("RGBA", (int(w * PX), int(h * PX)))
    if mat == "news":
        pw, ph = .39, .58; nx, ny = max(1, round((w - .03) / (pw - .05))), max(1, round((h - .03) / (ph - .07)))
        pw, ph = (w + .05 * (nx - 1)) / nx * .985, (h + .07 * (ny - 1)) / ny * .985
        spots = [(i, j) for j in range(ny) for i in range(nx)]
        c.alpha_composite(Image.new("RGBA", c.size, (0, 0, 0, 0)))
        fill = Image.new("RGBA", (int(w * .93 * PX), int(h * .95 * PX)), (176, 169, 148, 255)); put(c, fill, w / 2, h / 2, 0, 0)   # 底下還有一層，縫不透光
        for k in rng.permutation(len(spots)):
            i, j = spots[k]; land = rng.random() < .25 and nx > 1 and ny > 1
            pg = news_page(rng, *((pw, ph) if not land else (ph, pw)))
            if land: pg = pg.rotate(90, expand=True)
            put(c, pg, pw / 2 + i * (w - pw) / max(1, nx - 1) if nx > 1 else w / 2, ph / 2 + j * (h - ph) / max(1, ny - 1) if ny > 1 else h / 2, rng.uniform(-2.6, 2.6))
        if not back:
            for j in range(ny + 1):
                for i in range(nx): tape(c, mat, rng, w * (i + .5 + rng.uniform(-.2, .2)) / nx, np.clip(h * j / ny, .03, h - .03), rng.uniform(.15, .22), rng.uniform(-8, 8))
            for s in (.03, w - .03):
                for j in range(ny): tape(c, mat, rng, s, h * (j + .5) / ny, .16, 90 + rng.uniform(-8, 8))
    elif mat == "card":
        if (var == 0) == (h > 1.2):
            cut = h * rng.uniform(.44, .56)
            put(c, card_piece(rng, w * .97, h - cut + .05, back), w / 2, cut + (h - cut) / 2 - .02, rng.uniform(-.8, .8)); put(c, card_piece(rng, w * .99, cut + .04, back), w / 2, cut / 2 + .01, rng.uniform(-1, 1))
            seams = [(w * .5, cut + .02, w * .9, 0)]
        else:
            cut = w * rng.uniform(.42, .58)
            put(c, card_piece(rng, w - cut + .05, h * .98, back), cut + (w - cut) / 2 - .02, h / 2, rng.uniform(-.8, .8)); put(c, card_piece(rng, cut + .04, h * .99, back), cut / 2 + .01, h / 2, rng.uniform(-1, 1))
            seams = [(cut + .02, h * .5, h * .9, 90)]
        if not back:
            for s in seams: tape(c, mat, rng, *s, .07)
            for x in (.07, w - .07):
                for y, a in ((.05, 45 if x < w / 2 else -45), (h - .05, -45 if x < w / 2 else 45)): tape(c, mat, rng, x, y, .24, a, .07)
    elif mat in ("sheet", "flagus", "flagky"):
        put(c, sheet_piece(rng, w, h, var == 1) if mat == "sheet" else flag_piece(rng, w, h, us_flag(*c.size) if mat == "flagus" else ky_flag(*c.size, seal)), w / 2, h / 2, 0)
        if not back:
            d = ImageDraw.Draw(c); n = max(2, round(w / .3) + 1)
            for i in range(n): a, b = (.05 + (w - .10) * i / (n - 1)) * PX, .028 * PX; d.ellipse((a - 7, b - 7, a + 7, b + 7), (62, 58, 52))      # 釘子
    elif mat == "tarp":
        put(c, tarp_piece(rng, w * .985, h * .985, back), w / 2, h / 2, rng.uniform(-.5, .5))
    else:
        put(c, bag_piece(rng, w * .985, h * .985), w / 2, h / 2, rng.uniform(-.6, .6))
        if not back:
            x = w * rng.uniform(.4, .6) if w > .7 else None
            if x: tape(c, mat, rng, x, h / 2, h * .96, 90 + rng.uniform(-1.5, 1.5), .06)
            n = max(2, round(w / .3)); m = max(2, round(h / .42))
            for y in (.035, h - .035):
                for i in range(n): tape(c, mat, rng, w * (i + .5) / n, y, .17, rng.uniform(-9, 9), .06)
            for s in (.035, w - .035):
                for j in range(m): tape(c, mat, rng, s, h * (j + .5) / m, .17, 90 + rng.uniform(-9, 9), .06)
    return c


BACK = {"news": (201, 194, 173), "card": (204, 166, 118), "bag": (74, 78, 86), "sheet": (226, 221, 207), "tarp": (200, 164, 108), "flagus": (206, 170, 164), "flagky": (70, 98, 156)}
KEEP = {"news": .45, "card": .80, "bag": .50, "sheet": .40, "tarp": .70, "flagus": .42, "flagky": .60}     # 背面的顏色蓋掉幾成正面
PAPER = ("news", "card", "bag")                  # 撕開的邊是毛的；其他是布，邊是順的


def lift(c, mat, back, h0, h1, grow=1):
    """掀開：照 tear() 的形狀挖洞，挖下來的那片沿摺線翻過來，露出背面。從牆外看（back）只有洞，左右相反。grow＝洞長到幾成"""
    W, H = c.size; a = np.asarray(c, float).copy(); yy, xx = np.mgrid[0:H, 0:W].astype(float)
    rng = np.random.default_rng([MATS.index(mat), W, H, 7]); rough = 5.5 if mat in PAPER else 1.2
    wob = lambda cell: noise(rng, H, W, cell) - .5
    jx, jy = wob(14) * rough * 2.2 + wob(5) * rough * 1.2, wob(14) * rough * 2.2 + wob(5) * rough * 1.2
    soft = 0 if mat in PAPER else 10
    jx = jx + wob(90) * soft; jy = jy + wob(90) * soft
    px = lambda p: np.array([(1 - p[0] if back else p[0]) * W, (h1 - p[1]) / (h1 - h0) * H])
    parts = [([px(p) for p in poly], px(f0), px(f1), k) for poly, f0, f1, k in tear(h0, h1, grow)]
    masks = [np.asarray(_poly(c.size, poly)) > 0 for poly, *_ in parts]
    take = lambda m, x, y: m[np.clip(y, 0, H - 1).astype(int), np.clip(x, 0, W - 1).astype(int)] & (x >= 0) & (x < W) & (y >= 0) & (y < H)
    hole = np.zeros((H, W), bool)
    for m in masks: hole |= m[np.clip(yy + jy, 0, H - 1).astype(int), np.clip(xx + jx, 0, W - 1).astype(int)]
    out = a.copy(); out[hole] = 0
    if back: return Image.fromarray(out.clip(0, 255).astype("uint8"), "RGBA")
    base = np.array(BACK[mat], float); blend = KEEP[mat]
    for m, (poly, f0, f1, k) in zip(masks, parts):
        t = (f1 - f0) / np.linalg.norm(f1 - f0); n = np.array([-t[1], t[0]])
        far = max(((p - f0) @ n for p in poly), key=abs); n = n * np.sign(far); far = abs(far)      # n＝摺線到洞那邊；翻過來在另一邊
        d = -((xx - f0[0]) * n[0] + (yy - f0[1]) * n[1]); along = (xx - f0[0]) * t[0] + (yy - f0[1]) * t[1]
        curl = d / k; sx = f0[0] + t[0] * along + n[0] * curl; sy = f0[1] + t[1] * along + n[1] * curl
        flap = (d >= -1.5) & take(m, sx + jx, sy + jy)
        if not flap.any(): continue
        # 影子：往右下偏一點，貼著摺線深、遠處淡
        s = Image.fromarray((flap * 210).astype("uint8")).filter(ImageFilter.GaussianBlur(11))
        s = np.roll(np.asarray(s, float), (16, 9), (0, 1)); s[:16] = 0; s[:, :9] = 0
        out[..., :3] *= (1 - .85 * s / 255 * (~hole))[..., None]
        ix, iy = np.clip(sx, 0, W - 1).astype(int), np.clip(sy, 0, H - 1).astype(int)
        tex = a[iy, ix, :3] * (1 - blend) + base * blend
        r = np.clip(d / (far * k), 0, 1)
        light = 1.16 - .34 * r ** 1.4 - .20 * np.exp(-((r - .10) / .05) ** 2) * (mat in PAPER)          # 摺線後面一道暗的凹痕
        if mat not in PAPER: light = light + .10 * np.sin(along / W * 17 + r * 3)                        # 布垂著的褶
        light = np.where(d < 6, 1.38, light)                                                             # 摺線反光
        inner = np.asarray(Image.fromarray((flap * 255).astype("uint8")).filter(ImageFilter.MinFilter(7)), float) > 0
        light = np.where(flap & ~inner & (d >= 6), .62, light)                                           # 邊緣厚度
        out[flap, :3] = (tex * light[..., None])[flap]; out[flap, 3] = 255
    return Image.fromarray(out.clip(0, 255).astype("uint8"), "RGBA")


def _poly(size, pts):
    m = Image.new("L", size); ImageDraw.Draw(m).polygon([(float(x), float(y)) for x, y in pts], fill=255); return m
