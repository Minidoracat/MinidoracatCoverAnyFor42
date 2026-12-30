# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow", "scipy", "imagequant"]
# ///
"""產生 MOD 裡全部的圖、圖塊定義、模型腳本與開口尺寸表。這些檔都不手改，改這裡再重跑（約 4 分鐘）：

    uv run scripts/covers/build.py [--preview]        --preview 另存預覽圖到 temp/

開口尺寸先跑 openings.py；圖和旋轉門的模型先跑 cloth.py（Blender），這裡只縮小、搬進 MOD。
CLOTH 沒列的材料用 art.py 畫的平面圖，門布模型另跑 panel_mesh.py（Blender）。

圖塊（每 8 張一組，順序同原版窗簾：西、東、北、南蓋住，再西、東、北、南掀開）：
  MinidoracatCoverAny_<材料>       窗：(尺寸*2+花樣)*8
  MinidoracatCoverAny_fit          窗上的原版床單，編號同上：蓋著和床單同一張圖，打開是收到旁邊
  MinidoracatCoverAny_door_<材料>  推拉門與車庫門的圖，只在圖包裡：(哪一種*2+花樣)*8，種類見 FLAT
  MinidoracatCoverAny_swing／_north／_west  門的「槽位」：3D 旋轉門、北向平面、西向平面；內容在遊戲裡才換
  MinidoracatCoverAny_lift_<材料>  窺視時窗上的布掀到一半，8 張空的，內容在遊戲裡才換；屬性都照蓋著的，透光才不會跳
掀到一半的六格只在圖包裡：窗 <材料>_<蓋著那張的編號>_<第幾格>、推拉門與車庫門 door_<材料>_<編號>_<第幾格>。
門的 0 和 7 是蓋著、打開的圖換到另一邊的位置：窺視時引擎的開合和畫面會差半拍（Look.lua 的 M.lift）。
圖塊用的圖一進世界就全部載入；只在圖包裡的，用到哪一頁才載入哪一頁，所以照材料、照窗和門分頁
  MinidoracatCoverAny_depth        深度圖，上面每一張都借它的；遊戲裡沒有這種圖塊
"""
import argparse, glob, json, os, shutil
import imagequant
import numpy as np
from PIL import Image
import pzfmt
from art import MATS, lift, panel
from openings import MEDIA as GAME
from sizes import FLAT, FLAT_RECT, JOBS, LARGE, PAPER, PRINTED, RECT, SHRINK, cloth_stamp, door_moves
from tear import GROW

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = HERE + "/../.."
MOD = ROOT + "/MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42"
MEDIA, COMMON = MOD + "/42/media", MOD + "/common/media"
NAME = "MinidoracatCoverAny"
CLOTH, ART = MATS, ROOT + "/temp/cloth"          # 用 cloth.py 的圖的材料、成品放在哪
WEST_LIGHT = .85                                 # 西向的牆比北向暗，同原版窗簾（原版約 .80）
SLOTS = 64                                       # 每種門同時能換圖的扇數；64*8＝512，一個圖塊組的上限
STOREY = 2.45                                    # 一層樓幾公尺（畫材料用）
# 深度圖：每個像素離鏡頭多遠（1～255），引擎靠它排前後，沒有值的地方不畫（media/shaders/tileWithDepth.frag）。不借原版窗簾的：
# 它只有原版窗簾那麼大，布多出來的邊會被切掉。我們的做滿整格，當成一面平的布：往下一格差 170，往右一格差 170（方向見第二個數）。
# 起點量自原版門上的床單（fixtures_windows_curtains_01_16、17、18、3），順序是西、東、北、南。不照窗簾那組：北向的普通窗比它還靠近鏡頭，窗框會畫到布上。
# 每組是沿牆兩端的起點。連著的窗，相鄰兩塊布會疊一小條；一樣遠的話那一條會一行一行交錯，所以西、北斜一點，讓後面那格的永遠在前：
# 斜 1.75 階，減掉一格本來就差的 63.75 剛好是整數，每個像素都差一樣多（東、南不排深度，不用斜）。
# 西、北還要比護牆板近至少 1 階（walls_detailing_01_80、81，它比牆面近 9 階），一樣近的話布的下緣會一點一點露出牆板：西邊從量到的 24.95 再近 1 階
PLANES = ((23.95, 25.7, 1), (-126.9, -126.9, 1), (191.5, 193.25, -1), (40.7, 40.7, -1))
# 報紙透一點暖光；床單和旗子不寫，用引擎給窗簾的預設；其他全黑（LightingJNI.java:672-701）
LIGHT = dict(news=dict(LightFilterIntensity="55", LightFilterR="210", LightFilterG="190", LightFilterB="150"),
             card=dict(LightFilterIntensity="0"), bag=dict(LightFilterIntensity="0"), tarp=dict(LightFilterIntensity="0"), sheet={}, flagus={}, flagky={}, fit={})


def warp(art, axis, back, a0, a1, h0, h1, out=(128, 256), scale=1, ss=3):
    """平面圖貼到牆面：a 沿牆 0..1、h 高 0..1（一層樓）。back＝畫在鄰格、從背面看"""
    W, H = out
    yy, xx = np.mgrid[0:H * ss, 0:W * ss]; su = (xx + .5) / ss * scale; sv = (yy + .5) / ss * scale
    a = (su - (0 if back else 64)) / 64 if axis == "N" else ((128 if back else 64) - su) / 64
    h = ((224 if back else 192) + 32 * a - sv) / 192
    p = (a - a0) / (a1 - a0); q = (h1 - h) / (h1 - h0)
    if axis == "W": p = 1 - p
    ok = (p >= 0) & (p < 1) & (q >= 0) & (q < 1); ah, aw = art.shape[:2]
    c = np.zeros((H * ss, W * ss, 4)); c[ok] = art[(q[ok] * ah).astype(int), (p[ok] * aw).astype(int)]
    al = c[..., 3:4] / 255; pre = np.dstack([c[..., :3] * al, al]).reshape(H, ss, W, ss, 4).mean((1, 3)); al = pre[..., 3:4]
    rgb = np.where(al > 0, pre[..., :3] / np.maximum(al, 1e-6), 0) * (.90 if axis == "W" else 1)
    return Image.fromarray(np.dstack([rgb, al * 255]).round().clip(0, 255).astype("uint8"), "RGBA")


def faces(mat, v, r):
    """平面圖 (背面, 洞長到幾成)：0 蓋著、1 掀開，中間是窺視時的六格。先縮到貼圖附近的解析度，免得取樣跳點"""
    a0, a1, h0, h1 = r; out = {}
    for back in (False, True):
        whole = panel(mat, v, a1 - a0, (h1 - h0) * STOREY, back)
        for grow in (0, *GROW, 1):
            im = lift(whole, mat, back, h0, h1, grow) if grow else whole
            out[back, grow] = np.asarray(im.resize((max(8, int((a1 - a0) * 192)), max(8, int((h1 - h0) * 576))), Image.LANCZOS), float)
    return out


def cloth(name, i, size=(128, 256)):
    """cloth.py 算的圖縮到圖塊的大小；i＝每 8 張裡的第幾張"""
    a = np.asarray(Image.open(f"{ART}/{NAME}_{name}.png").resize(size, Image.BOX)).copy()
    if i % 4 < 2: a[..., :3] = (a[..., :3] * WEST_LIGHT).round()
    return Image.fromarray(a, "RGBA")


def crisp(im):
    """西、北的布會寫深度，邊上半透明的像素擋住後面的窗、露出一圈黑點。所以邊要就有、不要就沒有，同原版"""
    a = np.asarray(im).copy(); a[..., 3] = np.where(a[..., 3] > 127, 255, 0)
    return Image.fromarray(a, "RGBA")


def window_tiles(mat):
    """一種材料的 112 張窗圖與屬性，加上掀到一半的 336 張"""
    tiles, props, half = [], [], []
    for s, r in enumerate(RECT.values()):
        for v in (0, 1):
            f = None if mat in (*CLOTH, "fit") else faces(mat, v, r)
            for i in range(8):
                e, folded = "WENS"[i % 4], i >= 4; back = e in "ES"; n = (s * 2 + v) * 8 + i
                def draw(grow, name):
                    im = warp(f[back, grow], "N" if e in "NS" else "W", back, *r) if f else cloth(name, i)
                    # 窄窗翻起來的那一角會超出開口。從牆外看，超出的被牆擋住
                    if back and mat in PRINTED: im.paste((0, 0, 0, 0), (round(64 * (1.07 + (1 - r[0] if e == "E" else r[1] - 1))), 0, 128, 256))
                    return im if back else crisp(im)
                im = draw(int(folded), f"{'sheet' if mat == 'fit' and not folded else mat}_{n}")
                tiles.append((f"{NAME}_{mat}_{n}", im, 0, 0))
                props.append({"curtain" + e: "", "attached" + e: "", "CurtainSound": "Sheet", **LIGHT[mat], **({} if folded else {"IsClosedState": ""})})
                if mat == "fit": props[-1].update(CustomName="Curtain", Facing="EWSN"[i % 4], **({} if folded else {"MaterialType": "Fabric"}))      # 其餘屬性照原版床單
                elif not folded: half += [(f"{NAME}_{mat}_{n}_{k + 1}", draw(g, f"{mat}_{n}_{k + 1}"), 0, 0) for k, g in enumerate(GROW)]
    return tiles, props, half


def door_tiles(mat):
    """推拉門與車庫門關著的圖 → (蓋著與打開, 掀到一半)。引擎畫門布時會縮小、再移一段寫死的距離，這裡先抵銷；
    布蓋著和掀開移的距離不同，窺視時兩種都用得到，所以每一格各要兩份（同一張圖，只差位置）。
    開著的門不做圖：車庫門開著引擎不畫布；推拉門開著，原版圖裡門片滑走看不見，布跟著不見才對"""
    still, half = [], []; looks = (0, *GROW, 1)
    for g, (axis, top) in enumerate(FLAT):
        r = (*FLAT_RECT, top)
        for v in (0, 1):
            f = None if mat in CLOTH else faces(mat, v, r)
            for i, (_, _, back, along) in door_moves(axis, False).items():
                n = (g * 2 + v) * 8 + i
                for k, grow in enumerate(looks):
                    src = {0: n, len(looks) - 1: n + 4}.get(k, f"{n}_{k}")
                    im = warp(f[back, grow], axis, back, r[0] + along, r[1] + along, *r[2:], out=(160, 320), scale=SHRINK) if f else cloth(f"door_{mat}_{src}", i, (160, 320))
                    for folded in (False, True):
                        dx, dy = door_moves(axis, folded)[i][:2]; at = f"{NAME}_door_{mat}_{n + 4 * folded}"
                        for name in (f"{at}_{k}", *((at,) if grow == folded else ())): (still if grow in (0, 1) else half).append((name, im, round(-dx / SHRINK), round(-dy / SHRINK)))
    return still, half


def trim(name, im, ox, oy):
    """裁掉透明邊。門的圖不能裁：引擎把深度圖照沒縮的尺寸套上去，整張圖才對得齊，裁了布會少一塊（tileDepth/TileDepthModifier.java:18-50）"""
    box = (0, 0, *im.size) if f"{NAME}_door_" in name else im.getbbox()
    return name, im.crop(box), ox + box[0], oy + box[1], im.size


def depth_sheet():
    y, x = np.mgrid[0:256, 0:128] + .5
    d = np.hstack([a + (b - a) * way * (64 - x) / 64 + way * x * 170 / 128 + y * 170 / 256 for a, b, way in PLANES]).clip(1, 255).astype("uint8")
    return Image.fromarray(np.dstack([d, d, d, np.full_like(d, 255)]), "RGBA")


def few(sheet):
    """轉成 256 色，檔案小到三成。只用在過程那幾格：一閃而過，看不出差別。空的地方還要是空的、實的還要是實的，不然排前後會出錯；半透明的邊只有東、南才有，濃淡差一點沒關係"""
    out = imagequant.quantize_pil_image(sheet, dithering_level=0, max_colors=256); a, p = np.asarray(sheet)[..., 3], out.getpalette("RGBA")
    for k in np.unique(np.asarray(out)[a == 255]).tolist(): p[k * 4 + 3] = 255        # 實的顏色會和邊上半透明的平均，變成不到 255，補回來
    out.putpalette(p, "RGBA")
    if np.asarray(out.convert("RGBA"))[a == 0, 3].any(): raise SystemExit("轉成 256 色之後，空的地方有東西了")
    return out


def pages(tiles, first, side=2046):
    """由高到低一排一排放進圖包，頁碼從 first 起；一模一樣的圖只放一份"""
    items = [trim(*t) for t in tiles]
    items.sort(key=lambda t: (-t[1].height, t[0])); out = []; row = None; placed = {}
    for name, im, ox, oy, full in items:
        w, h = im.size; key = (w, im.tobytes())
        if key in placed: entries, x, y = placed[key]; entries.append((name, im, x, y, w, h, ox, oy, *full)); continue
        if row and row[0] + w > side: row = (0, row[1] + row[2] + 2, h) if row[1] + row[2] + 2 + h <= side else None
        if not row: out.append([[], 0]); row = (0, 0, h)
        x, y, tall = row; out[-1][0].append((name, im, x, y, w, h, ox, oy, *full)); out[-1][1] = y + tall; row = (x + w + 2, y, tall); placed[key] = (out[-1][0], x, y)
    result = []
    for k, (entries, height) in enumerate(out):
        sheet = Image.new("RGBA", (side, height))
        for e in entries: sheet.paste(e[1], e[2:4])
        result.append((f"{NAME}{first + k}", sheet, [(e[0], *e[2:]) for e in entries]))
    return result


def text(path, body):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f: f.write(body)


def tileset_block(name, tiles):
    return f"    tileset\n    {{\n        name = {name},\n\n" + "".join(tiles) + "    }\n"


def build():
    stale = [f"{m} {j}" for m in CLOTH for j in JOBS if not os.path.exists(p := f"{ART}/{m}_{j}.txt") or open(p).read() != cloth_stamp(m)]
    if stale: raise SystemExit("先跑 cloth.py，這幾項還沒用現在這版算過：" + "、".join(stale))
    sets = (*MATS, "fit"); windows = {m: window_tiles(m) for m in sets}; doors = {m: door_tiles(m) for m in MATS}
    mark = (f"{NAME}_depth_0", Image.new("RGBA", (1, 1), "black"), 0, 0)       # 圖包裡沒有這一組的圖，引擎就不讀它的深度圖（tileDepth/TileDepthTextures.java:83-85、105-121）
    sheets = pages([t for m in sets for t in windows[m][0]] + [mark], 0)
    for m in MATS:
        sheets += pages(doors[m][0], len(sheets))
        for tiles in (windows[m][2], doors[m][1]): sheets += [(name, few(im), entries) for name, im, entries in pages(tiles, len(sheets))]
    count = len(RECT) * 2 * 8; shown = [*((m, count) for m in sets), *((f"lift_{m}", 8) for m in MATS)]
    os.makedirs(MEDIA + "/texturepacks", exist_ok=True)
    with open(f"{MEDIA}/texturepacks/{NAME}.pack", "wb") as f: f.write(pzfmt.write_pack(sheets))
    n = SLOTS * 8; tilesets = [(f"{NAME}_{m}", windows[m][1]) for m in MATS] + [(f"{NAME}_{k}", [{}] * n) for k in ("swing", "north", "west")]
    tilesets += [(f"{NAME}_fit", windows["fit"][1]), *((f"{NAME}_lift_{m}", windows[m][1][:4] * 2) for m in MATS)]
    with open(f"{MEDIA}/{NAME}_tiles.tiles", "wb") as f:
        f.write(pzfmt.write_tiles([dict(name=k, image=k + ".png", w=8, h=len(p) // 8, number=i + 1, tiles=p) for i, (k, p) in enumerate(tilesets)]))
    # 從牆外看的東、南才照原版窗簾標 Translucent。標了就不寫深度，同一格裡後加的蓋在最上面；西、北標了會蓋住擺在窗前的家具。
    # 西、北標 OpaquePixelsOnly：畫面縮放時邊上又會取到半透明，不畫那些（media/shaders/opaqueWithDepth.frag）
    text(COMMON + "/tileGeometry.txt", "tileGeometry\n{\n    VERSION = 2,\n\n" + "\n".join(tileset_block(f"{NAME}_{m}", (
        f"        tile\n        {{\n            xy = {i % 8}x{i // 8},\n\n            properties\n            {{\n                {('OpaquePixelsOnly', 'Translucent')[i % 2]} = true,\n            }}\n        }}\n" for i in range(c))) for m, c in shown) + "}\n")
    os.makedirs(COMMON + "/depthmaps", exist_ok=True); depth_sheet().save(f"{COMMON}/depthmaps/DEPTH_{NAME}_depth.png", optimize=True)
    # 槽位 8 張都要：別的 MOD 的推拉門打開時，原版會改畫另一個方向的床單（IsoDoor.java:303-477）
    depth = [f"    {NAME}_{m}_{i} = {NAME}_depth_{i % 4},\n" for m, c in (*shown, *((k, n) for k in ("swing", "north", "west"))) for i in range(c)]
    text(COMMON + "/tileDepthTextureAssignments.txt", "tileDepthTextureAssignments\n{\n    VERSION = 1,\n\n" + "".join(depth) + "}\n")
    # 槽位平常是原版床單的模型；位置、角度、大小照原版 fixtures_windows_curtains_01_16～23
    text(COMMON + "/spriteModels.txt", "spriteModel\n{\n    VERSION = 1,\n\n" + tileset_block(f"{NAME}_swing", (
        f"        tile\n        {{\n            xy = {i % 8} {i // 8},\n            modelScript = Base.{'SheetDoorClosed' if i % 8 < 4 else 'SheetDoorOpen'},\n            translate = 0.0000 1.9137 -0.4531,\n"
        f"            rotate = 180.0000 0.0000 180.0000,\n            scale = 1.7000,\n        }}\n" for i in range(n))) + "}\n")
    models = ""; skins, meshes = f"{MEDIA}/textures/{NAME}", MEDIA + "/models_X/IsoObject"; os.makedirs(skins, exist_ok=True)
    old = {os.path.normcase(f) for f in glob.glob(skins + "/*.png") + glob.glob(f"{meshes}/{NAME}*.fbx")}      # 全部換好才刪用不到的：中途缺檔停下來，原本的還在
    for m in sets:
        src = "sheet" if m == "fit" else m
        for v in (0, 1):
            if src not in CLOTH:
                t = Image.new("RGB", (512, 512))   # 左半正面、右半背面。州徽放高一點：半玻璃門只用得到上面 55%
                for back in (0, 1): t.paste(panel(m, v, .88, 2.18, bool(back), seal=.27).convert("RGB").resize((256, 512), Image.LANCZOS), (256 * back, 0))
                t.save(f"{skins}/{m}{v}.png", optimize=True); old.discard(os.path.normcase(f"{skins}/{m}{v}.png"))
            for shape in ("Long", "Half"):
                for state in ("", *(() if m == "fit" else range(1, len(GROW) + 1)), "Folded"):
                    mesh, skin = f"{NAME}{shape}{state}", f"{m}{v}"; old.discard(os.path.normcase(f"{meshes}/{mesh}.fbx") if src not in CLOTH else "")
                    if src in CLOTH:               # 每個狀態各有模型，貼圖六格共用蓋著的那張；兩款花樣只有床單的顏色、紙上印的東西不同
                        pose = {"": "shut", "Folded": "aside" if m == "fit" else "open"}.get(state, state)
                        mesh = f"{NAME}{shape}_{src}_{pose}"; skin = f"{shape}_{src}_{'shut' if isinstance(state, int) else pose}{v if src in ('sheet', *PAPER) else 0}"
                        shutil.copy(f"{ART}/{mesh}.fbx", meshes); Image.open(f"{ART}/{NAME}{skin}.png").convert("RGB").resize((256, 512), Image.BOX).save(f"{skins}/{skin}.png", optimize=True)
                        old -= {os.path.normcase(f"{meshes}/{mesh}.fbx"), os.path.normcase(f"{skins}/{skin}.png")}
                    models += f"    model {NAME}{shape}{state}_{m}{v}\n    {{\n        mesh = IsoObject/{mesh}|{mesh},\n        texture = {NAME}/{skin},\n        static = true,\n        scale = 0.6667,\n        undoCoreScale = true,\n    }}\n"
    text(f"{MEDIA}/scripts/{NAME}_models.txt", "module Base\n{\n" + models + "}\n")
    for f in old: os.remove(f)
    order = list(RECT); by = {}
    for name, s in json.load(open(HERE + "/openings.json", encoding="utf-8")).items():
        ts, i = name.rsplit("_", 1); by.setdefault(ts, {})[int(i)] = order.index(s)
    lua = f"-- 由 scripts/covers/build.py 產生，不要手改\n{NAME} = {NAME} or {{}}\nlocal M = {NAME}\n\n-- 遮蔽物的尺寸，順序同圖塊\nM.SHAPES = {{ " + ", ".join(f'"{s}"' for s in order) + " }\n"
    lua += "-- 每種尺寸的左緣、右緣在那一格的哪裡（北向的牆由西到東、西向的由北到南）；門不在這裡\nM.SPAN = { " + ", ".join(f"{s} = {{ {r[0]:g}, {r[1]:g} }}" for s, r in RECT.items()) + " }\n"
    lua += "-- 算大開口的尺寸\nM.LARGE = { " + ", ".join(f"{s} = true" for s in LARGE) + " }\n"
    lua += "-- 窗與空窗框的圖塊組（原版，加上 openings.py 列的圖塊包）：第 n 格的數字＝SHAPES 的第幾個（從 0 起）；沒列的都是 small\nM.OPENINGS = {\n"
    key = lambda ts: ts if ts.isidentifier() else f'["{ts}"]'
    lua += "".join(f'    {key(ts)} = "' + "".join(str(by[ts].get(i, 0)) for i in range(max(by[ts]) + 1)) + '",\n' for ts in sorted(by)) + "}\n"
    text(f"{MEDIA}/lua/shared/{NAME}/Openings.lua", lua)
    print("窗圖", sum(len(windows[m][0]) for m in sets), "門圖", sum(len(d) for m in MATS for d in doors[m]), "圖包頁", [(s.height, s.mode) for _, s, _ in sheets], "MB", round(os.path.getsize(f"{MEDIA}/texturepacks/{NAME}.pack") / 1e6, 1))
    return {name: im for m in sets for name, im, _, _ in windows[m][0]}


def preview(tiles):
    """把遮蔽物疊回原版的窗，檢查對位；原版圖只看，不進 MOD"""
    from openings import sprites, vanilla_packs
    want = dict(small=("fixtures_windows_01_25", "walls_exterior_house_01_9"), mid=("walls_commercial_01_81",), tall=("walls_commercial_01_17",), full=("walls_commercial_01_97",),
                high=("walls_commercial_01_113",), wideL=("fixtures_windows_01_50",), wideR=("fixtures_windows_01_51",))
    game = sprites(vanilla_packs(GAME), {n for p in want.values() for n in p}); cols = len(MATS) + 1
    out = Image.new("RGBA", (len(RECT) * cols * 72, 2 * 260), (88, 104, 124, 255))
    for s, shape in enumerate(RECT):
        for k in range(cols):
            for folded in (0, 1):
                c = Image.new("RGBA", (128, 256))
                for n in reversed(want[shape]): c.alpha_composite(game[n])
                if k: c.alpha_composite(tiles[f"{NAME}_{MATS[k - 1]}_{(s * 2 + s % 2) * 8 + 2 + 4 * folded}"])
                out.alpha_composite(c.crop((58, 0, 128, 256)), ((s * cols + k) * 72, folded * 260))
    os.makedirs(ROOT + "/temp", exist_ok=True); out.save(ROOT + "/temp/preview_windows.png")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--preview", action="store_true"); args = ap.parse_args()
    made = build()
    if args.preview: preview(made)
