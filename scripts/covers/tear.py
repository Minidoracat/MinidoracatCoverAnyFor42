"""撕開一角的樣子。純幾何，art.py（平面圖）和 panel_mesh.py（門的模型）共用。
u＝0..1 由左到右（房間裡看）、h＝離地幾層樓高。回傳 [(洞的多邊形, 摺線起點, 摺線終點, 翻起來的那片縮成幾倍)]"""
STYLE = "drop"                                   # drop 上角垂下來、up 下角往上翻、rip 從旁邊撕出一道口子
GROW = (.40, .65, .85)                           # 窺視時掀到一半的三格，洞各長到幾成


def tear(h0, h1, grow=1):
    if STYLE == "drop":                          # 上角鬆開，往下垂
        lo = max(h0 + .02, .33)                  # 站著的眼睛在 .53：洞在那個高度要還有三分之一寬
        at = (1.02, h1 + .02); holes = [([at, (1.02, lo), (.15, h1 + .02)], (1.02, lo), (.15, h1 + .02), .92)]
    elif STYLE == "up":                          # 下角掀起來，往上翻；布太長就在眼睛下面橫切一刀
        lo = h0 if h0 > .28 else .43
        hi = min(lo + .43, h1 - .03); b = lo - (.02 if lo == h0 else 0)
        at = (1.02, b); holes = [([at, (1.02, hi), (.18, b)], (.18, b), (1.02, hi), .92)]
    else:                                        # 從旁邊撕出一道口子，上下兩片捲開
        m = min(.58, h1 - .17); tip = (.16, m - .005); at = (1.02, m)
        top, low = (1.02, m + .145), (1.02, m - .135)
        holes = [([tip, at, top], tip, top, .62), ([tip, at, low], tip, low, .80)]
    out = lambda p: tuple(a + (b - a) * grow for a, b in zip(at, p))       # 洞從那一角往外長大
    return [([out(p) for p in poly], out(a), out(b), k) for poly, a, b, k in holes]
