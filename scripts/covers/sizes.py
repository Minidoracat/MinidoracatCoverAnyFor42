"""開口與門布的尺寸。build.py、openings.py 用，也給在 Blender 裡跑的 cloth.py 用，所以只靠標準函式庫"""
import hashlib, os

STOREY = 2.44949                                 # 一層樓幾格高（引擎的比例）
# 尺寸：(左, 右, 下, 上)，沿牆一格＝1、一層樓高＝1，北向座標。順序就是圖塊裡的順序，只能往後加
RECT = dict(small=(.17, .76, .32, .77), mid=(.00, .94, .30, .87), tall=(.00, .94, .02, .93), full=(-.06, .94, -.02, .985),
            high=(-.06, .94, .33, .985), wideL=(.20, .94, .33, .775), wideR=(-.06, .73, .33, .775))
LARGE = ("mid", "tall", "full", "high")          # 算「大開口」的尺寸，其他是小開口

FLAT = (("N", .925), ("W", .925), ("N", .80), ("W", .80))     # 推拉門北、推拉門西、車庫門北、車庫門西：(朝向, 上緣)
FLAT_RECT = (.02, .98, .035)                     # 推拉門與車庫門的布：左、右、下
SHRINK = .8                                      # 引擎畫這兩種門布時縮成幾倍（IsoDoor.java:2222-2239）


def door_moves(axis, folded):
    """引擎畫平面門布時挪多遠（IsoDoor.java:334-477）：每組第幾張 → (右, 下, 畫在鄰格, 沿牆挪一點避開深度圖沒畫到的邊)"""
    if axis == "N": return {2: (20, 20, False, -.04), 3: (3, 30, True, .012)}
    return {0: (5, 20, False, 0), 1: (*((22, 28) if folded else (26, 31)), True, 0)}


# 旋轉門的布，單位是門單位：掛點在原點、往 -Z 垂、正面朝 -Y（朝房間）。上緣在掛點上面多少、長的（整片門）與半的（只遮門上的玻璃）垂多長、半個寬
TOP, LONG, HALF, HALF_WIDTH = .035, 1.82, .99, .375
UNIT, AT = .466 * STOREY, .765 * STOREY          # 1 門單位是幾格、布的上緣離地幾格

# 硬片，一張張疊著貼。每個名字是一套圖、兩款花樣；尾巴的 b、c＝同一種材料的第三四款、第五六款（哪一格用哪一套由 Look.lua 挑）
PAPER = ("news", "card", "newsb", "cardb", "newsc", "cardc", "cardlarge", "cardtorn", "cardtornb")
PRINTED = (*PAPER, "flagus", "flagky", "tarpbio")     # 表面有印刷的材料，圖案由 prints.py 畫
# cloth.py 的工作：窗的尺寸＋花樣、推拉門與車庫門＋花樣、旋轉門的長短
JOBS = [f"{k}{v}" for k in (*RECT, "slide", "garage") for v in (0, 1)] + ["Long", "Half"]


def look_of(mat, var):
    """圖的名字與花樣 → (哪一種材料, 第幾款，從 0 起)"""
    k = "bc".find(mat[-1]) + 1; return (mat[:-1], var + 2 * k) if k else (mat, var)


def cloth_stamp(mat, job):
    """這一項用到的程式的雜湊：認 temp/cloth 裡的成品是不是現在這版算的"""
    here = os.path.dirname(os.path.abspath(__file__)); files = ("cloth.py", "sizes.py", *(("gap.py",) if job in ("Long", "Half") else ()), *(("prints.py",) if mat in PRINTED else ()))
    return hashlib.sha256(b"".join(open(f"{here}/{f}", "rb").read().replace(b"\r", b"") for f in files)).hexdigest()
