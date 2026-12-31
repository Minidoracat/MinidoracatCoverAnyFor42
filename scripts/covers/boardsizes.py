"""木板、鐵板、鐵條的尺寸與樣子。boards.py（在 Blender 裡跑）與 build.py 用，所以只靠標準函式庫"""
import hashlib, os
from sizes import RECT, STOREY

PAD = .03                                        # 比開口左右各多一點，釘在框上
# 尺寸：(左, 右, 下, 上)，單位同 sizes.py 的 RECT。旋轉門照門片量，推拉門照玻璃量。順序就是圖塊裡的順序，也是 Boards.lua 的 HOLES
BOARDS = {**{o: (a0 - PAD, a1 + PAD, h0, h1) for o, (a0, a1, h0, h1) in RECT.items()}, "door": (.03, .875, .0, .79), "slide": (-.07, .95, .02, .93)}
# 樣子：w<幾片><段>、m<段>（鐵板）、b<段>（鐵條）；段 0 完好、1 裂、2 快斷
LOOKS = [f"w{n}{s}" for n in range(1, 5) for s in range(3)] + [f"{k}{s}" for k in "mb" for s in range(3)]


def stamp():
    """畫圖程式與用到的尺寸的雜湊：認成品是不是現在這版算的"""
    here = os.path.dirname(os.path.abspath(__file__))
    code = b"".join(open(f"{here}/{f}", "rb").read().replace(b"\r", b"") for f in ("boards.py", "boardsizes.py"))
    return hashlib.sha256(code + repr((BOARDS, STOREY)).encode()).hexdigest()
