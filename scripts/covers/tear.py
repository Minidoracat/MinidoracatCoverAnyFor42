"""掀開一角的樣子：下角往上翻。純幾何，平面圖（art.py）、門的模型（panel_mesh.py）、布料模擬（cloth.py）共用。
u＝0..1 由左到右（房間裡看）、h＝離地幾層樓高"""
STEPS = (5, 7, 9, 11, 13, 15)                    # 窺視時掀到一半的六格：布角從頭撥到底分 20 步，取這幾步。Peek.lua 的 STAGES 照它換格
GROW = tuple((f / 20) ** 2 * (3 - f / 10) for f in STEPS)      # 那六格的洞各長到幾成（起步和收尾慢、中間快）


def tear(h0, h1, grow=1):
    """布從 h0 到 h1 高。回傳 (洞的多邊形, 摺線起點, 摺線終點, 翻起來的那片縮成幾倍)"""
    lo = h0 if h0 > .28 else .30                 # 布太長就橫切一刀，只翻上面那截。洞和一般的窗一樣高：窺視的姿勢只有一種，手才搭得到布邊
    at = (1.02, lo - .02 * (lo == h0)); a, b = (.18, at[1]), (1.02, min(lo + .43, h1 - .03))
    out = lambda p: tuple(q + (r - q) * grow for q, r in zip(at, p))       # 洞從那一角往外長大
    return [at, out(b), out(a)], out(a), out(b), .92
