# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""量每款窗與空窗框的洞有多大，挑出蓋得住的遮蓋尺寸，寫 openings.json（build.py 讀它產生 Lua 表）。量原版，加上地圖常用的三包圖塊。

    uv run scripts/covers/openings.py [--media <遊戲的 media 資料夾>] [--workshop <Workshop 的 108600 資料夾>]

遊戲或那三包更新、多了窗的款式時重跑。沒列進表的一律當 small，所以只寫不是 small 的。
"""
import argparse, collections, io, json, os, re, struct
import numpy as np
from PIL import Image
from scipy import ndimage
import pzfmt

HERE = os.path.dirname(os.path.abspath(__file__))
MEDIA = "D:/SteamLibrary/steamapps/common/ProjectZomboid/media"
WORKSHOP = "D:/SteamLibrary/steamapps/workshop/content/108600"
# Unofficial Mappers Community Tile Pack、Pert's Party Tiles、EN_Newburbs
PACKS = ("3628736763/mods/CommunityTilePack", "2837923608/mods/Perts Party Tiles", "3520263838/mods/EN_Newburbs")
# 尺寸：(左, 右, 下, 上)，沿牆一格＝1、一層樓高＝1，北向座標。順序就是圖塊裡的順序，只能往後加
RECT = dict(small=(.17, .76, .32, .77), mid=(.00, .94, .30, .87), tall=(.00, .94, .02, .93), full=(-.06, .94, -.02, .985),
            high=(-.06, .94, .33, .985), wideL=(.20, .94, .33, .775), wideR=(-.06, .73, .33, .775))
LARGE = ("mid", "tall", "full", "high")          # 算「大開口」的尺寸，其他是小開口
WEST = -.031                                     # 原版西向圖整張偏 2 px，換算成和北向同一把尺


def fit(g):
    """洞 (左, 右, 下, 上) → 尺寸名。先找剛好貼合的；沒有就在蓋得住的裡面挑多蓋最少的"""
    def leak(c): return max(c[0] - g[0], g[1] - c[1], c[2] - g[2], g[3] - c[3])
    def excess(c):
        overlap = lambda a, b: max(0, min(c[b], g[b]) - max(c[a], g[a]))
        return (c[1] - c[0]) * (c[3] - c[2]) - overlap(0, 1) * overlap(2, 3)
    snug = {}
    for k, c in RECT.items():
        side, height = max(g[0] - c[0], c[1] - g[1]), max(g[2] - c[2], c[3] - g[3])
        if leak(c) <= .045 and side <= .16 and height <= .13: snug[k] = max(leak(c), 0) * 3 + side + height
    if snug: return min(snug, key=snug.get)
    covers = [k for k, c in RECT.items() if leak(c) <= min(.065, .15 * (g[3] - g[2]))]     # 洞越矮，露一條越明顯
    if covers: return min(covers, key=lambda k: excess(RECT[k]))
    return min(RECT, key=lambda k: 4 * max(leak(RECT[k]), 0) + excess(RECT[k]))


def vanilla_packs(media):
    """原版的圖包只讀檔名有 2x 的（另一套是縮小版）"""
    return [f"{media}/texturepacks/{f}" for f in sorted(os.listdir(media + "/texturepacks")) if f.endswith(".pack") and "2x" in f]


def registered(mod):
    """一包圖塊自己登記的圖包與圖塊定義。照 mod.info 讀，不掃資料夾：下載不完整、少了檔會直接停下來，不會默默少量一整組"""
    info = open(next(f for f in (f"{mod}/42/mod.info", f"{mod}/common/mod.info") if os.path.exists(f)), encoding="utf-8").read()
    media = f"{mod}/common/media"; have = {f.lower(): f"{d}/{f}" for d in (media, media + "/texturepacks") for f in os.listdir(d)}   # 登記的大小寫和檔名不一定一樣
    names = lambda key, ext: [have[n.lower() + ext] for n in re.findall(rf"^{key}=(\S+)", info, re.M)]
    return names("pack", ".pack"), names("tiledef", ".tiles")


def sprites(packs, want):
    """圖包（沒有檔頭的 v0，或 PZPK v1）裡要的圖塊，還原成 128x256 全圖"""
    out = {}
    for pack in packs:
        b = open(pack, "rb").read(); p = 8 if b[:4] == b"PZPK" else 0; v1 = p > 0
        def num():
            nonlocal p; p += 4; return struct.unpack_from("<i", b, p - 4)[0]
        def text():
            nonlocal p; n = num(); p += n; return b[p - n:p].decode("utf8")
        for _ in range(num()):
            text(); count = num(); num(); hits = []
            for _ in range(count):
                name = text(); box = struct.unpack_from("<8i", b, p); p += 32
                if name in want and name not in out: hits.append((name, box))
            if v1: n = num(); png = b[p:p + n]; p += n
            else: end = b.index(b"\xef\xbe\xad\xde", p); png = b[p:end]; p = end + 4
            if not hits: continue
            sheet = Image.open(io.BytesIO(png)).convert("RGBA")
            for name, (x, y, w, h, ox, oy, fw, fh) in hits:
                full = Image.new("RGBA", (fw, fh)); full.paste(sheet.crop((x, y, x + w, y + h)), (ox, oy)); out[name] = full
    return out


YY, XX = np.mgrid[0:256, 0:128]
ALONG = {"N": (XX + .5 - 64) / 64, "W": (64 - XX - .5) / 64}
UP = {e: (192 + 32 * a - YY - .5) / 192 for e, a in ALONG.items()}


def extent(mask, edge, low):
    a, h = ALONG[edge][mask], UP[edge][mask]; s = WEST if edge == "W" else 0; q = lambda v, p: float(np.quantile(v, p))
    return q(a, .004) - .008 + s, q(a, .996) + .008 + s, q(h, low) - .003, q(h, .996) + .003


def glass(alpha, edge):
    m = (alpha >= 40) & (alpha <= 215)           # 玻璃是半透明的
    return extent(m, edge, .004) if m.sum() >= 40 else None


def hole(alpha, edge):
    """空窗框的洞：四周圍起來的透明塊；洞開到圖邊的，只看有畫牆的那幾直行"""
    clear = alpha < 60
    def big(m, share):
        blobs, n = ndimage.label(m)
        if not n: return m
        size = ndimage.sum(m, blobs, range(1, n + 1)); return np.isin(blobs, [i + 1 for i in range(n) if size[i] >= max(60, share * size.max())])
    blobs, _ = ndimage.label(np.pad(clear, 1, constant_values=True)); blobs = blobs[1:-1, 1:-1]
    m = big((blobs > 0) & (blobs != blobs[0, 0]), .12); closed = m.sum() >= 500
    if not closed:
        face = (UP[edge] > .03) & (UP[edge] < .955) & (ALONG[edge] > 0) & (ALONG[edge] < 1)
        m = big(face & clear & (~clear & face).any(axis=0)[None, :], .2)
    if m.sum() < 300: return None
    g = extent(m, edge, .01)
    if not closed and g[2] > .6: return None     # 教堂山牆那種：透明的是屋頂外面，不是洞
    return g if min(g[1], 1) - max(g[0], 0) >= .25 else None     # 洞不在牆面上：圖和它寫的方向對不上


def openings(label, packs, files):
    """一套圖塊的窗與空窗框 → 尺寸名；量不到的不列"""
    props = {}
    for path in files:
        for ts in pzfmt.read_tiles(open(path, "rb").read(), 100000, 100000):
            for i, p in enumerate(ts["tiles"]):
                if p: props.setdefault(f"{ts['name']}_{i}", {}).update(p)      # patch 檔只補幾個屬性
    kind = {}
    for n, p in props.items():
        for flag, measure in (("window", glass), ("Window", hole)):     # windowN＝有玻璃的窗，WindowN＝空窗框
            for e in "NW":
                if flag + e in p: kind.setdefault(n, (measure, e))
    out, missing, images = {}, 0, sprites(packs, kind.keys())
    for n, im in images.items():
        alpha = np.asarray(im)[..., 3]; measure, edge = kind[n]
        g = measure(alpha, edge) if alpha.shape == (256, 128) else None
        if g: out[n] = fit(g)
        else: missing += 1
    for n in list(out):                          # 開著、打破、清掉玻璃的都照完好的那張：玻璃只剩碎片時會量得太小
        ts, i = n.rsplit("_", 1)
        for key in ("OpenTileOffset", "SmashedTileOffset", "GlassRemovedOffset"):
            if props[n].get(key): out[f"{ts}_{int(i) + int(props[n][key])}"] = out[n]
    print(label, "量到", len(out), "量不到（當 small）", missing, "有定義沒有圖", len(kind) - len(images), dict(collections.Counter(out.values())))
    return out


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--media", default=MEDIA); ap.add_argument("--workshop", default=WORKSHOP); args = ap.parse_args()
    out = openings("原版", vanilla_packs(args.media), [f"{args.media}/tile_definitions/{n}.tiles" for n in ("newtiledefinitions", "tiledefinitions_noiseworks.patch")])
    for pack in PACKS:
        new = openings(pack, *registered(f"{args.workshop}/{pack}"))
        assert new and not new.keys() & out.keys(), f"{pack} 沒量到半張，或和前面的圖塊同名"
        out |= new
    keep = {n: s for n, s in sorted(out.items()) if s != "small"}
    with open(HERE + "/openings.json", "w", encoding="utf-8", newline="\n") as f: json.dump(keep, f, indent=0)


if __name__ == "__main__": main()
