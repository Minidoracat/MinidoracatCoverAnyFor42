# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow"]
# ///
"""報紙、三種紙箱、旗子、生化警示篷布上印的東西（全部自己畫，不用原版素材）。cloth.py 要用時自己叫這支，也可以單獨看：

    uv run scripts/covers/prints.py <材料> <花樣> <寬公尺> <高公尺> <輸出的檔名開頭>

旗子、篷布出一張 <開頭>.png；報紙、紙箱是一張張拼起來的，每張出正面 <開頭>_<第幾張>f.png、背面 …b.png（左右翻過，從背後看字才是正的），
位置寫在 <開頭>.json；破爛的紙箱的裂口要補膠帶，裂口的位置寫在 <開頭>_rips.json。字型都是 OFL 授權，在 fonts/。
報紙、紙箱有六款，破爛的紙箱四款：材料名尾巴加 b 的是第三、四款，加 c 的是第五、六款，在這裡就是花樣 2 到 5。"""
import json, math, os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter
from sizes import look_of

PPM = 640                                        # 一公尺幾個像素
FONTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fonts")


def font(name, px): return ImageFont.truetype(f"{FONTS}/{name}.ttf", max(6, int(px)))


def fit(d, text, name, wide, tall):
    """最大不超過 wide×tall 的字"""
    f = font(name, tall)
    while d.textlength(text, f) > wide: f = font(name, f.size - 1)
    return f


def noise(rng, h, w, cell):
    """平滑雜訊 0..1"""
    g = rng.random((int(h / cell) + 3, int(w / cell) + 3)); im = Image.fromarray((g * 255).astype("uint8"))
    return np.asarray(im.resize((w, h), Image.BICUBIC, (.5, .5, .5 + w / cell, .5 + h / cell)), float) / 255


def shade(im, f):
    a = np.asarray(im, float); return Image.fromarray((a * f[..., None]).clip(0, 255).astype("uint8"), "RGB")


# 報紙 --------------------------------------------------------------------------------
HEADS = ["ROADS SHUT", "STAY INSIDE", "FAIR CALLED OFF", "RAIN ALL WEEK", "MILK PRICE UP", "BRIDGE CLOSED", "NO SCHOOL", "WHERE IS HELP", "TROOPS ARRIVE", "PHONES DEAD", "FLU SPREADS", "RIVER RISING"]
NAMES = ["The Valley Ledger", "The River Courier", "The County Post"]
ADS = ["SALE", "TIRES", "USED CARS", "HALF OFF", "SHOES", "FRESH MEAT", "CARPET", "OPEN SUNDAY"]
INK, GREY = (44, 42, 40), (138, 130, 118)


def printed(p): return Image.merge("RGB", [p.point(lambda v, k=k: int(v * k)) for k in (1, .955, .865)])      # 灰階印在泛黃的紙上


def photo(rng, w, h):
    """新聞照片：灰階、有顆粒"""
    a = np.zeros((h, w)); y, x = np.mgrid[0:h, 0:w]; y, x = y / h, x / w; kind = rng.integers(4)
    if kind == 0:                                                        # 公路上一排車
        a[:] = 205 - 60 * y; a[y > .42 + .05 * np.sin(x * 9 + 2)] = 92; road = (y > .45) & (abs(x - .5) < .06 + (y - .45) * .9); a[road] = 150
        for k in range(5): s = .05 + .045 * k; cy = .50 + .10 * k; cx = .5 + (.02 + .05 * k) * (1 if k % 2 else -1); a[(abs(x - cx) < s) & (abs(y - cy) < s * .8)] = 48; a[(abs(x - cx) < s * .7) & (abs(y - cy + s * .3) < s * .25)] = 190
    elif kind == 1:                                                      # 人像
        a[:] = 120 + 50 * noise(rng, h, w, w / 3); q = np.hypot((x - .5) / .20, (y - .40) / .27); a[(y > .66 + (x - .5) ** 2 * 1.6)] = 52; a[q < 1] = 200; a[(q < 1.12) & (y < .30)] = 40; a[(q < 1) & (x > .56)] *= .75
        a[(abs(x - .5) < .035) & (y > .68)] = 210
    elif kind == 2:                                                      # 房子與人群
        a[:] = 215 - 40 * y; a[(abs(x - .55) < .34) & (y > .22) & (y < .75)] = 128
        for i in range(5):
            for j in range(2): a[(abs(x - .29 - i * .13) < .03) & (abs(y - .36 - j * .19) < .055)] = 60
        for k in range(16): cx = rng.random(); s = rng.uniform(.03, .05); a[(np.hypot((x - cx), (y - .72)) < s) | ((abs(x - cx) < s * 1.3) & (y > .75))] = rng.choice([38, 66, 150])
    else:                                                                # 直升機在樹上
        a[:] = 190 - 30 * y; a[y > .68 + .06 * np.sin(x * 14) + .03 * np.sin(x * 37)] = 58; a[(np.hypot((x - .45) / .17, (y - .36) / .10) < 1) | ((abs(y - .34) < .018) & (x > .5) & (x < .86)) | ((abs(y - .22) < .012) & (x > .16) & (x < .74)) | ((abs(x - .85) < .015) & (abs(y - .30) < .07))] = 45
    a = a + rng.normal(0, 9, a.shape); lo, hi = 46, 206; return Image.fromarray((lo + (hi - lo) * a.clip(0, 255) / 255).astype("uint8"), "L")


def column(d, rng, x, y0, y1, w, small=False):
    """一欄內文：字太小看不出筆畫，畫成斷斷續續的細行；段落的最後一行短、偶爾有小標"""
    step = PPM * (.0052 if small else .0066); y = y0
    while y < y1 - step:
        if not small and rng.random() < .025 and y > y0 + step * 4: d.rectangle((x, y + step * .3, x + w * rng.uniform(.5, .95), y + step * 1.5), INK); y += step * 2.2; continue
        end = rng.random() < .13; wide = w * (rng.uniform(.25, .8) if end else 1); a = x + (w * .05 if rng.random() < .13 else 0)
        while a < x + wide: b = min(x + wide, a + rng.uniform(.008, .024) * PPM); d.rectangle((a, y, b, y + step * .52), GREY); a = b + .0024 * PPM
        y += step * (1.35 if end else 1)


def ad(im, d, rng, t, x, y, w, h):
    dark = rng.random() < .35; d.rectangle((x, y, x + w, y + h), INK if dark else None, INK, 3); ink = (214, 207, 188) if dark else INK
    f = fit(d, t, "Anton-Regular", w * .86, h * .42); d.text((x + w / 2, y + h * .06), t, ink, f, anchor="ma"); z = y + h * .10 + f.size * 1.25
    if h - (z - y) > h * .3: p = photo(rng, int(w * .40), int(h - (z - y) - h * .08)); im.paste(printed(p), (int(x + w * .07), int(z))); column(d, rng, x + w * .54, z, y + h * .92, w * .38)


def comics(rng, w, h):
    """星期天的漫畫版：一格一格，印得很淡的彩色"""
    W, H = int(w * PPM), int(h * PPM); im = Image.new("RGB", (W, H), (222, 212, 184)); d = ImageDraw.Draw(im); m = int(.018 * PPM); y = m; g = int(.007 * PPM)
    f = fit(d, "FUNNIES", "Anton-Regular", (W - 2 * m) * .6, .05 * PPM); d.text((m, y), "FUNNIES", (150, 58, 44), f); y += int(f.size * 1.35)
    while y < H - .06 * PPM:
        tall = min(int(PPM * rng.uniform(.10, .15)), H - m - y); n = int(rng.integers(2, 4)); cut = np.cumsum(rng.uniform(.7, 1.3, n)); cut = [0, *(cut / cut[-1])]
        for a, b in zip(cut, cut[1:]):
            x0, x1 = m + (W - 2 * m) * a + g * (a > 0), m + (W - 2 * m) * b; sky = ((196, 178, 104), (138, 164, 172), (190, 140, 118), (150, 166, 120), (214, 204, 178))[rng.integers(5)]
            d.rectangle((x0, y, x1, y + tall), sky, INK, 4); d.rectangle((x0 + 4, y + tall * .78, x1 - 4, y + tall - 4), tuple(int(c * .72) for c in sky))
            for k in range(int(rng.integers(1, 3))):                     # 人：圓頭、方身體
                cx = x0 + (x1 - x0) * rng.uniform(.25, .75); r = tall * .11; d.rectangle((cx - r * 1.1, y + tall * .56, cx + r * 1.1, y + tall * .88), ((150, 58, 44), (56, 78, 122), INK)[rng.integers(3)]); d.ellipse((cx - r, y + tall * .34, cx + r, y + tall * .34 + 2 * r), (224, 186, 150), INK, 2)
            bx = x0 + (x1 - x0) * rng.uniform(.08, .30); d.ellipse((bx, y + tall * .06, bx + (x1 - x0) * .58, y + tall * .30), (230, 224, 206), INK, 2)
        y += tall + g
    return shade(im.filter(ImageFilter.GaussianBlur(.6)), .95 + .10 * noise(rng, H, W, .10 * PPM))


def flyer(rng, w, h, other=False):
    """報紙裡的超市特價廣告頁：和內頁同一種灰黃的紙，只多套一個暗紅色"""
    W, H = int(w * PPM), int(h * PPM); red, cream, gray, pale = (140, 62, 52), (214, 206, 182), (92, 89, 82), (196, 184, 158); im = Image.new("RGB", (W, H), cream); d = ImageDraw.Draw(im); top = int(min(H * .24, W * .34)); d.rectangle((0, 0, W, top), INK if other else red)
    for t, y, tall, ink in ((("BIG" if other else "SUPER"), .05, .46, pale), (("SAVINGS" if other else "SAVER"), .48, .46, cream)): f = fit(d, t, "Anton-Regular", W * .86, top * tall); d.text((W / 2, top * y), t, ink, f, anchor="ma")
    m = int(W * .035); cols = 2; rows = max(1, round((H - top) / (W / 2 * .95))); cw, ch = (W - m * (cols + 1)) / cols, (H - top - m * (rows + 1)) / rows; goods = list(rng.permutation(4)); prices = list(rng.permutation(["99c", "$1.49", "2/$1", "79c", "$2.99", "3/$5", "59c", "$3.49"]))
    for k in range(rows * cols):
        x, y = m + (k % cols) * (cw + m), top + m + (k // cols) * (ch + m); d.rectangle((x, y, x + cw, y + ch), (pale, cream)[(k + k // cols) % 2], gray, max(3, int(W * .006))); s = min(cw * .46, ch * .62); a, b = x + cw * .08, y + ch * .10; q = lambda u, v: (a + u * s, b + v * s); ink = (gray, INK)[k % 2]; what = goods[k % 4]
        if what == 0: d.rectangle((*q(.16, .14), *q(.84, .94)), ink); d.ellipse((*q(.16, .04), *q(.84, .24)), (170, 166, 154)); d.rectangle((*q(.16, .40), *q(.84, .70)), cream)       # 罐頭
        elif what == 1: mark(d, "apple", a, b, s, ink)
        elif what == 2: d.polygon([q(.38, .02), q(.62, .02), q(.62, .26), q(.80, .44), q(.80, .98), q(.20, .98), q(.20, .44), q(.38, .26)], ink); d.rectangle((*q(.20, .54), *q(.80, .80)), cream)       # 瓶子
        else: d.rounded_rectangle((*q(.02, .30), *q(.98, .90)), s * .22, gray); [d.line((q(u, .36), q(u + .10, .52)), cream, max(2, int(s * .05))) for u in (.18, .40, .62)]        # 麵包
        r = min(cw * .27, ch * .34); u, v = x + cw - r * 1.12, y + ch - r * 1.12; d.ellipse((u - r, v - r, u + r, v + r), red); f = fit(d, prices[k % 8], "Anton-Regular", r * 1.65, r * .95); d.text((u, v), prices[k % 8], cream, f, anchor="mm")
    return shade(im.filter(ImageFilter.GaussianBlur(.6)), .93 + .12 * noise(rng, H, W, .10 * PPM))


def aged(rng, im):
    """在窗邊曬了很久的舊報紙：整張黃褐色，邊上更深"""
    W, H = im.size; y, x = np.mgrid[0:H, 0:W]; e = np.minimum.reduce([x, y, W - 1 - x, H - 1 - y]) / PPM; f = (1 - .22 * np.exp(-e / .03)) * (.94 + .12 * noise(rng, H, W, .14 * PPM)); return Image.fromarray((np.asarray(im, float) * f[..., None] * (.93, .81, .60)).clip(0, 255).astype("uint8"), "RGB")


def page(rng, w, h, kind, heads):
    """報紙的一頁（公尺）。heads＝洗過的頭條，用一條少一條；kind 的 big＝半版大照片的頭版"""
    if kind == "comics": return comics(rng, w, h)
    W, H = int(w * PPM), int(h * PPM); tone = rng.uniform(.95, 1.03); warm = rng.uniform(0, 12); im = Image.new("RGB", (W, H), tuple(int(c * tone) for c in (222, 212, 188 - warm))); d = ImageDraw.Draw(im); m = int(.020 * PPM); y = m; inner = W - 2 * m
    rule = lambda y, t=2: d.rectangle((m, y, W - m, y + t), INK)
    big = kind == "big"; kind = "front" if big else kind
    if kind == "front":
        t = NAMES[rng.integers(len(NAMES))]; f = fit(d, t, "PirataOne-Regular", inner * .94, .066 * PPM); d.text((W / 2, y - f.size * .12), t, INK, f, anchor="ma"); y += int(f.size * 1.08); rule(y, 3); rule(y + .013 * PPM); y += int(.020 * PPM)
    if kind in ("front", "news"):
        t = heads.pop() if heads else HEADS[rng.integers(len(HEADS))]; words = t.split(); two = kind == "front" and len(words) > 1; face = ("Anton-Regular", "PTSerif-Bold")[int(rng.random() < .5)]
        for t in ((" ".join(words[:len(words) // 2]), " ".join(words[len(words) // 2:])) if two else (t,)): f = fit(d, t, face, inner, (.105 if two else .085) * PPM); b = d.textbbox((W / 2, y), t, f, anchor="ma"); d.text((W / 2, y - (b[1] - y)), t, INK, f, anchor="ma"); y += int(b[3] - b[1] + .012 * PPM)
        rule(y); y += int(.010 * PPM)
    n = dict(front=4, news=4, ads=4, small=7)[kind]; gap = .009 * PPM; cw = (inner - gap * (n - 1)) / n; at = lambda c: m + c * (cw + gap); low = [y] * n; bottom = H - m
    if kind == "small": d.text((m, y), "CLASSIFIEDS", INK, fit(d, "CLASSIFIEDS", "PTSerif-Bold", inner * .7, .032 * PPM)); y += int(.040 * PPM); rule(y - 5); low = [y] * n
    ads = list(rng.permutation(ADS))
    def block(c, k, top, tall, what):
        x = at(c); wide = cw * k + gap * (k - 1)
        if what == "photo": im.paste(printed(photo(rng, int(wide), int(tall))), (int(x), int(top))); d.rectangle((x, top + tall + 5, x + wide * .8, top + tall + 9), GREY); tall += 16
        else: ad(im, d, rng, ads.pop(), x, top, wide, tall)
        return tall + gap
    if kind in ("front", "news"): k = 4 if big else 2 if kind == "news" else 3; c = int(rng.integers(0, n - k + 1)); t = block(c, k, y, (bottom - y) * .66 if big else H * rng.uniform(.20, .28), "photo"); low = [y + t if c <= i < c + k else y for i in range(n)]
    if kind == "ads":
        for c in (0, 2): bottoms = H * rng.uniform(.40, .62); low[c] = low[c + 1] = y + block(c, 2, y, bottoms, "ad")
    ends = [bottom] * n
    if kind == "news" and rng.random() < .7: c = int(rng.integers(0, 3)); t = H * rng.uniform(.18, .28); ends[c] = ends[c + 1] = bottom - t - gap; ad(im, d, rng, ads.pop(), at(c), bottom - t, cw * 2 + gap, t)
    for c in range(n):
        column(d, rng, at(c), low[c], ends[c], cw, kind == "small")
        if kind == "small" and c: d.rectangle((at(c) - gap / 2, y, at(c) - gap / 2 + 1, bottom), (120, 116, 108))
    return shade(im.filter(ImageFilter.GaussianBlur(.6)), .95 + .10 * noise(rng, H, W, .10 * PPM))


def spread(rng, w, h, kinds, heads):
    """攤開的一大張：左右兩頁，中間一道摺"""
    half = w / 2; im = Image.new("RGB", (int(w * PPM), int(h * PPM)))
    for i, k in enumerate(kinds): im.paste(page(rng, half + .002, h, k, heads), (int(i * half * PPM), 0))
    return im


def news(rng, var, w, h):
    """一張一張由下到上、由左到右貼，後貼的壓在上面。回傳 [(中心 x, 離上緣, 寬, 高, 角度, 正面, 背面)]"""
    if var > 3: return old_news(rng, var, w, h)
    if var > 1: return loose_news(rng, var, w, h)
    out, heads = [], list(rng.permutation(HEADS)); back = lambda pw, ph: spread(rng, pw, ph, rng.choice(["news", "ads", "small"], 2), []) if pw > ph * .8 else page(rng, pw, ph, rng.choice(["news", "ads", "small"]), [])
    if var == 1:                                                         # 第二款：兩直欄的大版面，廣告多，左右的接縫錯開
        n = max(1, round(h / .72)); cuts = np.linspace(0, h, n + 1), np.array([0, *(np.arange(n) + .5) * h / n, h]); sheets = [(i, a, b) for i, c in enumerate(cuts) for a, b in zip(c, c[1:])]; front = int(rng.integers(n))
        for k in reversed(range(len(sheets))):
            i, a, b = sheets[k]; a, b = max(0, a - .03), min(h, b + .03); pw = w / 2 + .03; f = page(rng, pw, b - a, "front" if k == front else "news" if b - a < .5 else "ads", heads); out.append((pw / 2 if i == 0 else w - pw / 2, (a + b) / 2, pw, b - a, rng.uniform(-1.8, 1.8), f, back(pw, b - a)))
        return out
    rows = max(2, round(h / .50)); tall = (h + .07 * (rows - 1)) / rows; fronts = 0
    for j in reversed(range(rows)):
        cz = tall / 2 + j * (h - tall) / (rows - 1); x = 0; row = []
        wide = [.76, .40] if j % 2 else [.40, .76]
        if w < .72: wide = [[.40, .40], [.76]][j % 2]
        s = (w + .05 * (len(wide) - 1)) / sum(wide)
        for p in wide: pw = p * s; row.append((x + pw / 2, pw)); x += pw - .05
        for k in rng.permutation(len(row)):
            cx, pw = row[k]; big = pw > tall * .9; ph = tall * rng.uniform(1.0, 1.04)
            if big: f = spread(rng, pw, ph, [rng.choice(["news", "ads", "small"]), "front" if fronts < 1 + (rows > 3) else "news"], heads); fronts += 1
            else: kind = "front" if rng.random() < .6 else rng.choice(["news", "small"]); f = page(rng, pw, ph, kind, heads)
            out.append((cx, cz, pw, ph, rng.uniform(-2.2, 2.2), f, back(pw, ph)))
    return out


def loose_news(rng, var, w, h):
    """第三、四款：底下先直直鋪滿一層。第三款上面是半版大照片的頭版，加一張橫過來貼的；第四款是好幾張小的歪七扭八亂貼，有漫畫版"""
    out, heads = [], list(rng.permutation(HEADS)); n = max(1, round(h / .75)); dull = lambda: rng.choice(["ads", "small"])
    def put(cx, cz, pw, ph, deg, kind, turn=0):
        a, b = (ph, pw) if turn else (pw, ph); f, r = (page(rng, a, b, k, heads) for k in (kind, dull())); out.append((cx, cz, pw, ph, deg, *((i.transpose(Image.ROTATE_90) if turn else i) for i in (f, r))))
    for j in range(n): ph = h / n + .04; cz = min(max(h * (j + .5) / n, ph / 2), h - ph / 2); out.append((w / 2, cz, w, ph, 0, spread(rng, w, ph, [dull(), dull()], []), spread(rng, w, ph, [dull(), dull()], [])))
    if var == 2:
        for j in range(n):
            t = h / n; z = t * j; side = 1 if j % 2 else -1; put(w * (.5 + .02 * side), z + t * .21, w * .93, t * .40, side * rng.uniform(1.5, 3), rng.choice(["news", "ads"]), 1)
            put(w * (.5 - .05 * side), z + t * .66, w * .80, t * .64, -side * rng.uniform(2.5, 4.5), "big")
    else:
        rows, cols = max(2, round(h / .40)), 2; kinds = ["comics", "front", "ads", "news", "small", "comics", "ads", "front", "news", "small"]
        for k in rng.permutation(rows * cols):
            j, i = divmod(int(k), cols); pw, ph = w * rng.uniform(.54, .62), h / rows * rng.uniform(1.10, 1.25); a = math.radians(9); mx, mz = (pw * math.cos(a) + ph * math.sin(a)) / 2, (ph * math.cos(a) + pw * math.sin(a)) / 2       # 歪了也不超出開口
            put(min(max(w * (i + .5) / cols + rng.uniform(-.04, .04), mx - .02), w - mx + .02), min(max(h * (j + .5) / rows + rng.uniform(-.03, .03), mz - .02), h - mz + .02), pw, ph, rng.choice([-1, 1]) * rng.uniform(3.5, 9), kinds[len(out) % len(kinds)])
    return out


def old_news(rng, var, w, h):
    """第五款：曬黃的舊報紙，全部橫著貼，一條一條疊下來；第六款：超市特價廣告頁，一大張佔滿，旁邊補一小張內頁"""
    out, heads = [], [t for t in rng.permutation(HEADS) if len(t.split()) > 1]
    if var == 4:
        n = max(2, round(h / .46)); tall = h / n + .05
        for j in reversed(range(n)):
            cz = min(max(h * (j + .5) / n, tall / 2), h - tall / 2); f, b = (aged(rng, page(rng, tall, w, k, heads).transpose(turn)) for k, turn in (("front" if j % 2 == 0 else "ads", Image.ROTATE_90 if j % 2 else Image.ROTATE_270), ("small", Image.ROTATE_90)))
            out.append((w / 2, cz, w, tall, (-1) ** j * rng.uniform(1.2, 2.6), f, b))
        return out
    n = max(1, round(h / .95)); out.append((w / 2, h / 2, w, h, 0, *(spread(rng, w, h, ["ads", "small"], []) for _ in range(2))))
    for j in range(n): t = h / n; pw, ph = w * .90, t * .93; out.append((w * (.5 + (.02, -.02)[j % 2]), t * (j + .5), pw, ph, (-1) ** j * rng.uniform(2.2, 3.6), flyer(rng, pw, ph, j % 2 == 1), flyer(rng, pw, ph, j % 2 == 0)))
    pw, ph = w * .42, min(.44, h * .30); out.append((w - pw * .52, h * (.36 if n > 1 else .84), pw, ph, rng.uniform(-9, -6), page(rng, pw, ph, "news", heads), page(rng, pw, ph, "small", []))); return out


# 紙箱 --------------------------------------------------------------------------------
KRAFT = (176, 134, 88)


def kraft(rng, w, h, tone, color=KRAFT):
    """牛皮紙：直的瓦楞隱約透出來、一點髒"""
    W, H = int(w * PPM), int(h * PPM); im = Image.new("RGB", (W, H), tuple(int(c * tone) for c in color)); x = np.arange(W) / PPM
    f = 1 + .030 * np.sin(2 * np.pi * x / .021)[None] + .10 * (noise(rng, H, W, .16 * PPM) - .5) + .05 * (noise(rng, H, W, .008 * PPM) - .5); f = f + .05 * (noise(rng, 4, W, .03 * PPM)[1] - .5)[None]
    return shade(im, np.broadcast_to(f, (H, W)))


def mark(d, kind, x, y, s, ink, paper=KRAFT):
    """紙箱上的圖示，一格 s 見方"""
    q = lambda *p: [(x + a * s, y + b * s) for a, b in p]; r = lambda a, b, c, e, col=ink: d.rectangle((x + a * s, y + b * s, x + c * s, y + e * s), col); o = lambda a, b, k, col=ink: d.ellipse((x + (a - k) * s, y + (b - k) * s, x + (a + k) * s, y + (b + k) * s), col)
    if kind == "up":
        for k in (0, .5): d.polygon(q((k + .02, .42), (k + .24, .04), (k + .46, .42)), ink); r(k + .16, .40, k + .32, .84)
        r(.02, .90, .96, .98)
    elif kind == "glass": d.polygon(q((.20, .04), (.80, .04), (.72, .44), (.56, .56), (.44, .56), (.28, .44)), ink); r(.46, .54, .54, .86); r(.28, .86, .72, .95); d.polygon(q((.52, .04), (.60, .04), (.50, .22), (.60, .28), (.46, .46), (.50, .30), (.40, .24)), paper)
    elif kind == "truck": r(.02, .18, .62, .72); d.polygon(q((.66, .34), (.84, .34), (.98, .52), (.98, .72), (.66, .72)), ink); d.polygon(q((.71, .40), (.82, .40), (.90, .52), (.71, .52)), paper); [(o(k, .76, .12, paper), o(k, .76, .09)) for k in (.20, .78)]
    else: o(.36, .58, .30); o(.62, .58, .30); r(.47, .10, .53, .36, (74, 48, 30)); d.polygon(q((.53, .22), (.70, .04), (.88, .08), (.74, .24)), (52, 104, 52))


# 各款紙箱：(圖示, 大字, 小字, 圖示的墨, 大字的墨, 紙的顏色)。前三款給花樣 0、1，後三款給 2、3
BOXES = ((("up", "glass"), "FRAGILE", "HANDLE WITH CARE", (74, 48, 30), (150, 52, 36), KRAFT), (("truck",), "MOVING", "LOCAL & LONG DISTANCE", (34, 62, 124), (34, 62, 124), KRAFT), (("apple",), "APPLES", "FRESH FROM THE ORCHARD", (164, 40, 34), (44, 96, 48), KRAFT),
         (("up",), "THIS END UP", "DO NOT STACK", (40, 32, 26), (40, 32, 26), (158, 116, 72)), (("glass",), "PAPER PLATES", "500 COUNT", (40, 74, 132), (40, 74, 132), (196, 186, 166)), (("apple",), "TOMATOES", "PRODUCT OF KENTUCKY", (170, 46, 34), (170, 46, 34), (190, 150, 102)))


def board(rng, w, h, inside, kind, label=True):
    """拆開的紙箱的一片：摺線、摺片之間的開口、印刷、貨運標籤（label）。inside＝箱子內側（沒有印刷，都是牛皮紙）；kind＝BOXES 的第幾款"""
    paper = KRAFT if inside else BOXES[kind][5]; tone = rng.uniform(.95, 1.05) * (.93 if inside else 1); im = kraft(rng, w, h, tone, paper); d = ImageDraw.Draw(im); W, H = im.size; base = np.array(paper) * tone; dark, light = tuple(int(c * .62) for c in base), tuple(int(min(255, c * 1.14)) for c in base)
    def fold(y): d.rectangle((0, y, W, y + 5), dark); d.rectangle((0, y + 6, W, y + 10), light)
    top = H * rng.uniform(.20, .26) if h > .6 else 0; low = H * rng.uniform(.78, .84) if h > .9 else H
    if top: fold(top)
    if low < H: fold(low)
    if w > .5:                                                           # 箱角的直摺線；上下的摺片在這裡是切開的
        cx = W * rng.uniform(.58, .68)
        for y0, y1, cut in ((0, top, 1), (top, low, 0), (low, H, 1)):
            if y1 - y0 < 4: continue
            if cut: d.polygon([(cx - 5, y0), (cx + 5, y0), (cx + 3, y1), (cx - 3, y1)], (52, 38, 26)); d.rectangle((cx + 5, y0, cx + 8, y1), light)
            else: d.rectangle((cx, y0, cx + 4, y1), dark); d.rectangle((cx + 5, y0, cx + 8, y1), light)
    else: cx = W
    if inside: return im
    icons, big, small, ink, red, _ = BOXES[kind]; room = low - top; s = min(cx * (.36 if len(icons) > 1 else .50), room * .30); x, y = cx * .10, top + room * .12
    for k, icon in enumerate(icons): mark(d, icon, x + s * 1.25 * k, y, s, ink, tuple(int(c) for c in base))
    f = fit(d, big, "BarlowCondensed-Bold", cx * .80, room * .26); d.text((cx * .10, y + s * 1.12), big, red, f)
    f2 = fit(d, small, "BarlowCondensed-Bold", cx * .80, room * .10); d.text((cx * .10, y + s * 1.18 + f.size * 1.02), small, ink, f2)
    if label and W - cx > .22 * PPM:                                     # 旁邊那面貼著貨運標籤
        lw = min((W - cx) * .72, .22 * PPM); lh = lw * .74; lx, ly = cx + (W - cx - lw) / 2, top + room * rng.uniform(.18, .34); d.rectangle((lx, ly, lx + lw, ly + lh), (224, 220, 208)); d.rectangle((lx + lw * .06, ly + lh * .08, lx + lw * .60, ly + lh * .16), INK)
        for k in range(3): d.rectangle((lx + lw * .06, ly + lh * (.24 + .09 * k), lx + lw * rng.uniform(.5, .8), ly + lh * (.27 + .09 * k)), (120, 116, 110))
        a = lx + lw * .08
        while a < lx + lw * .92: b = rng.uniform(.006, .022) * lw * 1.6; d.rectangle((a, ly + lh * .56, a + b, ly + lh * .92), INK); a += b + rng.uniform(.008, .024) * lw * 1.4
    return im


def turned(rng, w, h, kind, quarter, label=True):
    """轉過再貼的一片（正面, 背面）；quarter＝逆時針轉幾個直角"""
    a, b = (h, w) if quarter % 2 else (w, h); return tuple(board(rng, a, b, s, kind, label).rotate(90 * quarter, expand=True) for s in (False, True))


def banded(rng, w, h, inside, words, ink):
    """整面印了一條大色塊的蔬果箱，字是留白的"""
    im = kraft(rng, w, h, rng.uniform(.98, 1.05) * (.93 if inside else 1), KRAFT); d = ImageDraw.Draw(im); W, H = im.size; dark = tuple(int(c * .62) for c in KRAFT)
    for y in (H * .13, H * .88): d.rectangle((0, y, W, y + 5), dark); d.rectangle((0, y + 6, W, y + 10), (206, 160, 108))
    if inside: return im
    a, b = H * .29, H * .73; d.rectangle((0, a, W, b), ink); gold = (190, 150, 74)
    for y in (a - H * .035, b + H * .015): d.rectangle((0, y, W, y + H * .02), gold)
    each = (b - a) / len(words)
    for i, t in enumerate(words): f = fit(d, t, "BarlowCondensed-Bold", W * .74, each * .84); d.text((W / 2, a + each * (i + .5)), t, (210, 188, 146), f, anchor="mm")
    f = fit(d, "PRODUCT OF KENTUCKY", "BarlowCondensed-Bold", W * .70, H * .05); d.text((W / 2, H * .82), "PRODUCT OF KENTUCKY", (60, 44, 32), f, anchor="mm"); rub = noise(rng, H, W, .05 * PPM) * .6 + noise(rng, H, W, .012 * PPM) * .4; base = np.asarray(kraft(rng, w, h, 1), float); q = np.asarray(im, float)       # 色塊磨掉一點，露出紙的顏色
    return Image.fromarray(np.where((rub > .64)[..., None], q * .35 + base * .65, q * .84 + base * .16).astype("uint8"), "RGB")


def card(rng, var, w, h):
    """兩三片拆開的紙箱疊著貼。第三款：整片橫過來貼，上面歪著補一小片；第四款：上半片倒著貼，下半片是白色的箱子，都歪得比較多。
    第五款：印了大色塊的蔬果箱；第六款：翻過來貼，沒有字的小片拼起來，深淺不一"""
    if var == 4:
        n = 2 if h > 1.7 else 1; out = []; kinds = ((["SWEET", "CORN"], (52, 88, 62)), (["GREEN", "BEANS"], (128, 56, 44)))
        for j in reversed(range(n)): ph = h / n + .05 * (n - 1); out.append((w / 2, ph / 2 if j == 0 else h - ph / 2, w, ph, (-1) ** j * rng.uniform(.8, 1.8), *(banded(rng, w, ph, s, *kinds[j]) for s in (False, True))))
        return out
    if var == 5:
        rows = 2 if h <= 1.7 else 3; tones = [(204, 164, 116), (146, 106, 68), (182, 140, 94), (160, 128, 98), (212, 178, 132), (138, 98, 62)]; out = [(w / 2, h / 2, w, h, 0, *(kraft(rng, w, h, .74) for _ in range(2)))]
        for k in rng.permutation(rows * 2):
            j, i = divmod(int(k), 2); split = (.60, .42, .56)[j]; x0, x1 = (0, split) if i == 0 else (split, 1); pw, ph = (x1 - x0) * w + .05, h / rows + .06; cx, cz = np.clip(w * (x0 + x1) / 2, pw / 2, w - pw / 2), np.clip(h * (j + .5) / rows, ph / 2, h - ph / 2); lie = (i + j) % 2
            f, b = (kraft(rng, *((ph, pw) if lie else (pw, ph)), 1, tones[k]) for _ in range(2)); d = ImageDraw.Draw(f); c = tuple(int(v * .66) for v in tones[k]); W, H = f.size; at = H * rng.uniform(.3, .7); d.rectangle((0, at, W, at + 5), c); d.rectangle((0, at + 6, W, at + 10), tuple(int(min(255, v * 1.12)) for v in tones[k]))
            out.append((cx, cz, pw, ph, rng.uniform(-3.4, 3.4), *((v.transpose(Image.ROTATE_90) if lie else v) for v in (f, b))))
        return out
    if var == 2:
        n = 2 if h > 1.7 else 1; out = []
        for j in range(n): ph = h / n + .05 * (n - 1); out.append((w / 2, ph / 2 if j == 0 else h - ph / 2, w, ph, rng.uniform(-.8, .8), *turned(rng, w, ph, (5, 1)[j], 1 + 2 * j)))
        pw, ph = w * .54, min(.52, h * .36); out.append((w * .68, h * (.5 if n > 1 else .26), pw, ph, rng.uniform(8, 12), *turned(rng, pw, ph, 3, 0, False))); return out
    if var == 3:
        cut = [0, .52, 1] if h <= 1.7 else [0, .34, .66, 1]; kinds = ((3, 2), (4, 0), (5, 2)); out = [(w / 2, h / 2, w, h, 0, *(kraft(rng, w, h, .80) for _ in range(2)))]
        for j in rng.permutation(len(cut) - 1): z0, z1 = max(0, cut[j] * h - .02), min(h, cut[j + 1] * h + .06); kind, q = kinds[j]; out.append((w * (.5 + (.02, -.02)[j % 2]), (z0 + z1) / 2, w * .96, z1 - z0, (-1) ** j * rng.uniform(2.6, 4.2), *turned(rng, w * .96, z1 - z0, kind, q)))
        return out
    out = []; piece = lambda pw, ph: (board(rng, pw, ph, False, (len(out) + var) % 3), board(rng, pw, ph, True, 0))      # 同一扇窗每片不同款
    if var == 0 and h > 1.7:
        a, b = h * rng.uniform(.34, .40), h * rng.uniform(.66, .72)
        for z0, z1 in ((b - .05, h), (0, a + .05), (a - .03, b + .03)): out.append((w / 2, (z0 + z1) / 2, w * rng.uniform(.985, 1.0), z1 - z0, rng.uniform(-.9, .9), *piece(w, z1 - z0)))
    elif var == 0:
        c = h * rng.uniform(.54, .60)
        for z0, z1 in ((c - .05, h), (0, c + .03)): out.append((w / 2, (z0 + z1) / 2, w * rng.uniform(.985, 1.0), z1 - z0, rng.uniform(-1.1, 1.1), *piece(w, z1 - z0)))
    else:                                                                # 左右拼；長的開口右邊再分上下
        c = w * rng.uniform(.56, .62); cut = h * .46
        for x0, x1, z0, z1 in (*(((c - .05, w, cut - .05, h), (c - .05, w, 0, cut + .03)) if h > 1.7 else ((c - .05, w, 0, h),)), (0, c + .03, 0, h)): out.append(((x0 + x1) / 2, (z0 + z1) / 2, x1 - x0, (z1 - z0) * rng.uniform(.985, 1.0), rng.uniform(-1.0, 1.0), *piece(x1 - x0, z1 - z0)))
    return out


# 大紙箱、破爛的紙箱 ----------------------------------------------------------------------
TAUPE = (158, 122, 94)      # 大紙箱的顏色：比小紙箱深、偏紅（量自原版圖塊）


def cardlarge(rng, var, w, h):
    """一整片攤開的大紙箱：摺線、搬運用的手孔、紅色朝上箭頭、搬家箱的尺寸字"""
    def sheet(inside):
        tone = .93 if inside else 1; W, H = int(w * PPM), int(h * PPM); im = Image.new("RGB", (W, H), tuple(int(c * tone) for c in TAUPE)); x = np.arange(W) / PPM
        f = 1 + .028 * np.sin(2 * np.pi * x / .021)[None] + .16 * (noise(rng, H, W, .22 * PPM) - .5) + .06 * (noise(rng, H, W, .010 * PPM) - .5); f = f + .05 * (noise(rng, 4, W, .03 * PPM)[1] - .5)[None]
        im = shade(im, np.broadcast_to(f, (H, W))); d = ImageDraw.Draw(im); base = np.array(TAUPE) * tone; dark, light = tuple(int(c * .55) for c in base), tuple(int(min(255, c * 1.16)) for c in base)
        top, low = H * (.17 if h < 1.3 else .15), H * (.86 if h < 1.3 else .84); cx = W * (.72 if var == 0 else .28)
        for y in (top, low): d.rectangle((0, y, W, y + 6), dark); d.rectangle((0, y + 7, W, y + 12), light)
        for y0, y1, cut in ((0, top, 1), (top, low, 0), (low, H, 1)):
            if cut: d.polygon([(cx - 6, y0), (cx + 6, y0), (cx + 4, y1), (cx - 4, y1)], (46, 34, 26)); d.rectangle((cx + 6, y0, cx + 9, y1), light)
            else: d.rectangle((cx, y0, cx + 5, y1), dark); d.rectangle((cx + 6, y0, cx + 10, y1), light)
        if inside: return im
        x0, x1 = (0, cx) if var == 0 else (cx, W); room = low - top; wide = x1 - x0; mid = (x0 + x1) / 2
        hw, hh = wide * .15, room * .032; hy = top + room * .13; d.rounded_rectangle((mid - hw, hy - hh, mid + hw, hy + hh), hh, (38, 28, 22)); d.arc((mid - hw, hy - hh, mid + hw, hy + hh), 20, 160, light, 3)      # 手孔
        ink, red = (70, 50, 38), (150, 48, 36); f1 = fit(d, "LARGE", "BarlowCondensed-Bold", wide * .62, room * .17); y = top + room * .30
        tw = d.textlength("LARGE", f1); d.text((mid - tw / 2, y), "LARGE", ink, f1); y += f1.size * 1.08; f2 = fit(d, "4.5 CU. FT.", "BarlowCondensed-Bold", wide * .50, room * .075); d.text((mid - d.textlength("4.5 CU. FT.", f2) / 2, y), "4.5 CU. FT.", ink, f2); y += f2.size * 1.6
        s = min(wide * .34, room * .24); mark(d, "up", mid - s / 2, y, s, red, tuple(int(c) for c in base)); return im
    return [(w / 2, h / 2, w, h, 0, sheet(False), sheet(True))]


def jag(rng, n, cell, amp):
    """一條不齊的撕邊，n 個點，±amp 像素"""
    return amp * (1.4 * noise(rng, 2, n, cell)[0] + .8 * noise(rng, 2, n, cell / 4)[0] + .5 * noise(rng, 2, n, max(2, cell / 14))[0] - 1.35)


def batter(rng, im, edge, corners, stains, rip=None):
    """把一片紙板弄破：邊不齊、扯掉的角、扯開的裂口、水漬、髒。扯掉的地方是透明的，底下還有一層；edge＝邊緣撕掉多深（公尺），corners＝[(左右, 上下, 多大)]"""
    a = np.asarray(im.convert("RGB"), float).copy(); H, W, _ = a.shape; y, x = np.mgrid[0:H, 0:W].astype("float32")
    d = np.minimum.reduce([y - np.abs(jag(rng, W, .10 * PPM, edge * PPM))[None], H - 1 - y - np.abs(jag(rng, W, .10 * PPM, edge * PPM))[None], x - np.abs(jag(rng, H, .10 * PPM, edge * PPM))[:, None], W - 1 - x - np.abs(jag(rng, H, .10 * PPM, edge * PPM))[:, None]])
    for sx, sy, big in corners:
        u, v = (x if sx < 0 else W - 1 - x), (y if sy < 0 else H - 1 - y); k = rng.uniform(.7, 1.5); q = (u + v * k) / math.hypot(1, k); line = jag(rng, W + H, .07 * PPM, .055 * PPM); d = np.minimum(d, q - big * PPM + line[np.clip((u - v + H).astype(int), 0, W + H - 1)])
    if rip:                                                              # 裂口：中間寬、兩頭尖
        x0, y0, long, deg = rip; r = math.radians(deg); s, t = (x - x0 * PPM) * math.cos(r) + (y - y0 * PPM) * math.sin(r), -(x - x0 * PPM) * math.sin(r) + (y - y0 * PPM) * math.cos(r); wob = jag(rng, W + H, .06 * PPM, .030 * PPM)[np.clip((s + (W + H) / 2).astype(int), 0, W + H - 1)]
        d = np.minimum(d, abs(t - wob) - .034 * PPM * np.clip(1 - abs(s) / (long * PPM / 2), 0, 1) ** .7 + np.where(abs(s) > long * PPM / 2, 99, 0))
    f = np.ones((H, W))
    for cx, cy, r0 in stains:                                            # 水漬：裡面暗一點、邊上一圈最暗
        q = np.hypot(x - cx * PPM, (y - cy * PPM) * .8) / (r0 * PPM) + .55 * (noise(rng, H, W, .11 * PPM) - .5); f *= 1 - .30 * np.clip((1 - q) * 6, 0, 1) - .22 * np.exp(-((q - .97) / .055) ** 2)
    f *= 1 - .30 * np.clip(noise(rng, H, W, .20 * PPM) * 1.7 - .85, 0, 1) - .14 * np.clip(noise(rng, H, W, .035 * PPM) * 2 - 1.1, 0, 1)
    a *= f[..., None] ** np.array([.85, 1.0, 1.15])
    side = np.minimum.reduce([x, y, W - 1 - x, H - 1 - y]); rough = np.where(side > .05 * PPM, 1, np.clip(noise(rng, H, W, .16 * PPM) * 5 - 2.6, 0, 1))      # 原本裁好的邊大多是齊的，只有幾段起毛
    band = (d > 0) & (d < .024 * PPM * (.5 + noise(rng, H, W, .05 * PPM)) * rough); a[band] = np.array([206, 176, 134]) * (.92 + .16 * noise(rng, H, W, 3)[band][:, None])      # 扯開的地方露出裡層的毛邊，顏色比較淺
    a[(d > 0) & (d < .003 * PPM)] *= .45
    return Image.fromarray(np.dstack([a, np.where(d > 0, 255, 0)]).clip(0, 255).astype("uint8"), "RGBA")


RIPS = []


def cardtorn(rng, var, w, h):
    """破爛的紙箱：最底下墊一整片箱子內側（所以破洞看不穿），上面一到三片都是破的。四款缺的角、裂口、排法都不同"""
    RIPS.clear(); tall = h > 1.7; out = [(w / 2, h / 2, w, h, 0, batter(rng, kraft(rng, w, h, .70), .012, [], []), batter(rng, kraft(rng, w, h, .80), .012, [], [(w * .6, h * .3, .20)]))]
    def piece(cx, cz, pw, ph, deg, corners, rip, kind, quarter=0, wet=(.13, .24)):
        stains = [(rng.uniform(.15, .85) * pw, rng.uniform(.3, 1.0) * ph, rng.uniform(*wet)) for _ in range(2)]
        if rip: x, y, long, a = rip; RIPS.append((cx - pw / 2 + x, cz - ph / 2 + y, a + 90))
        front, back = turned(rng, pw, ph, kind, quarter); out.append((cx, cz, pw, ph, deg, batter(rng, front, .014, corners, stains, rip), batter(rng, back, .014, [(-a, b, c) for a, b, c in corners], stains)))
    if var == 0:                                                         # 上下疊，缺右上角
        c = [0, .57, 1] if not tall else [0, .36, .70, 1]; n = len(c) - 1
        for j in reversed(range(n)): z0, z1 = max(0, c[j] * h - .04), min(h, c[j + 1] * h + .04); piece(w / 2, (z0 + z1) / 2, w * .99, z1 - z0, (-1) ** j * rng.uniform(1.4, 2.6), [(1, -1, .21)] if j == 0 else [(-1, 1, .10)], (w * (.36, .62)[j % 2], (z1 - z0) * .6, .32, (-30, 16)[j % 2]), j)
    elif var == 1:                                                       # 左右各一條，缺左下角
        c = w * .55; piece((c - .05 + w) / 2, h / 2, w - c + .05, h * .99, rng.uniform(1.0, 1.9), [(1, -1, .10)], ((w - c) * .5, h * .38, .28, 20), 2)
        piece((c + .04) / 2, h / 2, c + .04, h * .99, rng.uniform(-1.9, -1.0), [(-1, 1, .24)], (c * .55, h * .30, .36, -26), 1)
        if tall: RIPS.append((w * .35, h * .66, 80))
    elif var == 2:                                                       # 整片橫過來，從中間裂成兩半再黏回去，缺左上角，大片水漬
        n = 2 if tall else 1
        for j in range(n): ph = h / n + .04 * (n - 1); cz = ph / 2 if j == 0 else h - ph / 2; piece(w / 2, cz, w * .99, ph, rng.uniform(-1.2, 1.2), [(-1, -1, .25)] if j == 0 else [(1, 1, .16)], (w * .52, ph * .56, w * .92, -24 if j == 0 else 28), (5, 3)[j], 1, (.24, .34)); x, z, a = RIPS.pop(); RIPS.extend((x + s * w * .26 * math.cos(math.radians(a - 90)), z + s * w * .26 * math.sin(math.radians(a - 90)), a) for s in (-1, 0, 1))
    else:                                                                # 歪得最多的碎片，缺右下角
        c = [0, .46, 1] if not tall else [0, .30, .64, 1]; n = len(c) - 1
        for j in range(n): z0, z1 = max(0, c[j] * h - .05), min(h, c[j + 1] * h + .05); piece(w * (.5 + (.02, -.02)[j % 2]), (z0 + z1) / 2, w * .96, z1 - z0, (-1) ** j * rng.uniform(3.0, 4.6), [(1, 1, .24)] if j == n - 1 else [(-1, 1, .15)], (w * (.60, .34)[j % 2], (z1 - z0) * .45, .30, (-14, 34)[j % 2]), (3, 4, 0)[j], (0, 2, 0)[j])
    return out


# 旗子 --------------------------------------------------------------------------------
# cloth.py 從牆外看時會把旗子的圖左右翻，兩面看都是正的
def cloth_edge(im, d, W, H, seam):
    """旗面的車邊：上緣是縫在旗桿那頭的白帆布與兩個銅扣眼，另外三邊摺起來車兩道線"""
    t = .036 * PPM; d.rectangle((0, 0, W, t), (214, 208, 194)); d.rectangle((0, t, W, t + 2), (150, 144, 132))
    for x in (.035 * PPM, W - .035 * PPM): r = .012 * PPM; d.ellipse((x - r, t / 2 - r, x + r, t / 2 + r), (150, 116, 52)); r *= .5; d.ellipse((x - r, t / 2 - r, x + r, t / 2 + r), (40, 34, 26))
    a = np.asarray(im, float).copy(); y, x = np.mgrid[0:H, 0:W]; e = np.minimum(np.minimum(x, W - 1 - x), H - 1 - y) / PPM
    f = np.where(abs(e - .017) < .0022, seam, 1) * np.where(e < .015, .94, 1); a[int(t) + 3:] *= f[int(t) + 3:, :, None]; return Image.fromarray(a.clip(0, 255).astype("uint8"), "RGB")


def flagus(rng, var, w, h):
    """美國國旗直著掛：條紋直的，星區在看的人左上（兩面都是）。星區照規格佔 7/13 寬、2/5 高"""
    W, H = int(w * PPM), int(h * PPM); im = Image.new("RGB", (W, H), (222, 217, 206)); d = ImageDraw.Draw(im); t = .036 * PPM; L = H - t
    for k in range(13):
        if k % 2 == 0: d.rectangle((W * k / 13, 0, W * (k + 1) / 13, H), (166, 34, 46))
        if k: d.rectangle((W * k / 13 - 1, 0, W * k / 13 + 1, H), (128, 60, 62))                       # 條紋是一條條車起來的
    cw, ch = W * 7 / 13, L * .40; d.rectangle((0, t, cw, t + ch), (38, 44, 92)); r = min(ch / 12, cw / 10) * .80; r = max(r, .0165 * PPM)
    for col in range(9):                                                 # 六與五交錯共 50 顆
        for row in range(6 - col % 2):
            x, y = cw * (col + 1) / 10, t + ch * (2 * row + 1 + col % 2) / 12; d.polygon([(x + q * math.sin(math.pi * k / 5), y - q * math.cos(math.pi * k / 5)) for k in range(10) for q in (r if k % 2 == 0 else r * .40,)], fill=(232, 228, 218))
    return cloth_edge(im, d, W, H, .80)


def ring_text(im, text, name, size, cx, cy, R, mid, span, ink, below=False):
    """沿著圓弧排字；mid＝中間在幾度（90＝正上方）、span＝總共幾度"""
    f = font(name, size); d = ImageDraw.Draw(im); wide = [d.textlength(c, f) for c in text]; total = sum(wide); a = mid + span / 2 * (-1 if below else 1)
    for c, q in zip(text, wide):
        step = span * q / total * (1 if below else -1); m = math.radians(a + step / 2); a += step; g = Image.new("L", (int(size * 2), int(size * 2))); ImageDraw.Draw(g).text((size, size), c, 255, f, anchor="mm")
        g = g.rotate(math.degrees(m) - 90 + (180 if below else 0), Image.BICUBIC); im.paste(Image.new("RGB", g.size, ink), (int(cx + R * math.cos(m) - size), int(cy - R * math.sin(m) - size)), g)


def flagky(rng, var, w, h, seal=.47):
    """肯塔基州旗：整面藍底，州徽正著、不變形；seal＝州徽的高度（0＝上緣）"""
    W, H = int(w * PPM), int(h * PPM); im = Image.new("RGB", (W, H), (26, 40, 98)); d = ImageDraw.Draw(im); gold, green = (222, 172, 44), (74, 132, 96)
    R = min(W * .315, H * .30); cx, cy = W / 2, H * seal if H > W * 1.1 else H * .50
    ring_text(im, "COMMONWEALTH OF KENTUCKY", "BarlowCondensed-Bold", R * .34, cx, cy, R * 1.24, 90, 158, gold)
    for side in (-1, 1):                                                 # 兩枝黃花，在正下方交叉：下半截綠葉、上半截黃花
        P = lambda a, r: (cx + side * r * R * math.cos(a), cy + r * R * math.sin(a))
        stem = [P(math.radians(a), 1.24 + .05 * math.sin(a * .1)) for a in range(8, 99, 3)]; d.line(stem, green, max(2, int(R * .025)))
        for k, a in enumerate(np.linspace(96, 44, 11)): 
            for q in (-1, 1): p, e = P(math.radians(a), 1.24), P(math.radians(a - 13), 1.24 + q * .17); n = np.array([p[1] - e[1], e[0] - p[0]]) * .16; m = ((p[0] + e[0]) / 2, (p[1] + e[1]) / 2); d.polygon([p, (m[0] + n[0], m[1] + n[1]), e, (m[0] - n[0], m[1] - n[1])], green)
        for a in np.linspace(46, 3, 10):
            for q in (-1, 1): p, e = P(math.radians(a), 1.24), P(math.radians(a - 5), 1.24 + q * .19); n = np.array([p[1] - e[1], e[0] - p[0]]) * .26; m = ((p[0] + e[0]) / 2, (p[1] + e[1]) / 2); d.polygon([p, (m[0] + n[0], m[1] + n[1]), e, (m[0] - n[0], m[1] - n[1])], gold)
    d.ellipse((cx - R, cy - R, cx + R, cy + R), gold); q = R * .95; d.ellipse((cx - q, cy - q, cx + q, cy + q), (228, 225, 214)); blue = (30, 42, 100)
    ring_text(im, "UNITED WE STAND", "BarlowCondensed-Bold", R * .22, cx, cy, R * .79, 90, 92, blue); ring_text(im, "DIVIDED WE FALL", "BarlowCondensed-Bold", R * .22, cx, cy, R * .79, 270, 88, blue, True)
    g = lambda pts, col, edge=(40, 34, 30): d.polygon([(cx + R * x, cy + R * y) for x, y in pts], col, edge); skin = (206, 160, 126); tan, coat, legs, boot = (178, 138, 70), (74, 82, 100), (92, 100, 118), (98, 58, 40)
    g([(-.24, .24), (-.02, .24), (-.05, .60), (-.02, .68), (-.24, .68)], (164, 128, 72)); g([(-.27, -.36), (-.07, -.40), (.0, -.20), (-.01, .26), (-.27, .26), (-.29, -.10)], tan)       # 左：鹿皮裝
    g([(.07, .10), (.26, .10), (.25, .62), (.28, .69), (.02, .69), (.08, .60)], legs); g([(.06, -.40), (.24, -.38), (.30, -.12), (.29, .30), (.20, .24), (.07, .02)], coat)                   # 右：長外套
    g([(-.16, -.30), (.14, -.24), (.14, -.15), (-.16, -.19)], tan); g([(.16, -.30), (-.12, -.20), (-.12, -.11), (.18, -.18)], coat); g([(-.10, .0), (.02, -.03), (.10, .0), (.02, .05)], skin); g([(-.24, .60), (-.02, .60), (-.02, .70), (-.26, .70)], (150, 116, 66)); g([(.04, .62), (.27, .62), (.28, .70), (.0, .70)], boot)
    for x, hair in ((-.14, (206, 164, 60)), (.13, (92, 56, 38))): d.ellipse((cx + R * (x - .085), cy + R * -.63, cx + R * (x + .085), cy + R * -.40), hair); s = .03 if x < 0 else -.03; d.ellipse((cx + R * (x + s - .06), cy + R * -.60, cx + R * (x + s + .06), cy + R * -.40), skin)
    return cloth_edge(im, d, W, H, .78)


# 生化警示篷布 --------------------------------------------------------------------------
def biohazard(a, b):
    """生化標誌（公有領域），照公開的比例畫：整個 49 寬、46.5 高，原點在三支角的中心，b 往上"""
    r = np.hypot(a, b); big, hole, inner, cut = (np.zeros(a.shape, bool) for _ in range(4))
    for deg in (90, 210, 330):
        c, s = math.cos(math.radians(deg)), math.sin(math.radians(deg)); along, across = a * c + b * s, abs(b * c - a * s); q = np.hypot(along - 15, across)
        big |= np.hypot(along - 11, across) < 15; hole |= q < 10.5; inner |= q < 9.5; cut |= (across < 2) & (along > 15) | (across < .5) & (along > 0) & (along < 6)
    return big & ~hole & ~cut & (r > 3) | inner & (abs(r - 11.75) < 1.75)


def tarpbio(rng, var, w, h):
    """黃底黑字：中間生化標誌，上下各一排斜紋。標誌左右對稱，從牆外看不用翻"""
    y, x = np.mgrid[0:int(h * PPM), 0:int(w * PPM)] / PPM; s = min(w * .70, h * .46) / 49; edge = np.minimum(y, h - y)
    ink = biohazard((x - w / 2) / s, (h * (.42 if h > 1.7 else .5) - y) / s + 2.75) | (edge > .070) & (edge < .175) & (abs(x - w / 2) < w / 2 - .070) & ((x + y) / .15 % 1 < .5)
    im = Image.fromarray(np.where(ink[..., None], (26, 25, 27), (222, 172, 26)).astype("uint8"), "RGB")
    return shade(im.filter(ImageFilter.GaussianBlur(1)), .92 + .13 * noise(rng, *ink.shape, .12 * PPM))


def make(mat, var, w, h, stem):
    mat, var = look_of(mat, var)
    rng = np.random.default_rng([dict(news=0, card=1, flagus=2, flagky=3, tarpbio=4, cardlarge=5, cardtorn=7)[mat], var, int(w * 100), int(h * 100)])      # 數字就是亂數種子，改了圖就變
    if mat.startswith(("flag", "tarp")): globals()[mat](rng, var, w, h).save(stem + ".png"); return
    out = []
    for k, (x, z, pw, ph, deg, front, back) in enumerate(globals()[mat](rng, var, w, h)): front.save(f"{stem}_{k}f.png"); back.transpose(Image.FLIP_LEFT_RIGHT).save(f"{stem}_{k}b.png"); out.append([x, z, pw, ph, deg])
    with open(stem + ".json", "w") as f: json.dump(out, f)
    with open(stem + "_rips.json", "w") as f: json.dump(RIPS, f)


if __name__ == "__main__": make(sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), sys.argv[5])
