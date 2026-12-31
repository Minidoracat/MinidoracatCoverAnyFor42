# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow"]
# ///
"""生化警示篷布這件物品的圖：背包裡的圖示，和放在地上時的貼圖（形狀用原版篷布的模型，貼圖自己畫）。

    uv run scripts/covers/item.py"""
import os
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from prints import biohazard, noise, shade

TEX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/42/media/textures")
NAME, YELLOW, DARK, INK = "MinidoracatCoverAny_BioTarp", (222, 172, 26), (150, 110, 16), (26, 25, 27)


def mark(w, h, cx, cy, size):
    """標誌的遮罩：中心與寬度都用像素"""
    y, x = np.mgrid[0:h, 0:w]; s = size / 49
    return Image.fromarray((biohazard((x - cx) / s, (cy - y) / s + 2.75) * 255).astype("uint8"))


def ground():
    """256×256，照 Tarp.fbx 的 UV：正反面共用左下那塊，左上與最右邊是兩條長邊，中間偏右那條是兩個短邊"""
    k = 4; im = Image.new("RGB", (256 * k, 256 * k), YELLOW); d = ImageDraw.Draw(im); box = lambda *b, fill: d.rectangle([v * k for v in b], fill=fill)
    for y in range(8, 60, 9): box(0, y, 185, y + 1.5, fill=DARK)               # 疊起來的一層層
    for x in (191, 199, 207, 215, 223, 231, 238, 245, 252): box(x, 0, x + 1.5, 256, fill=DARK)
    im.paste(INK, mask=mark(256 * k, 256 * k, 94 * k, 156 * k, 128 * k))
    im = im.resize((256, 256), Image.LANCZOS); shade(im, .90 + .16 * noise(np.random.default_rng(7), 256, 256, 24)).save(f"{TEX}/WorldItems/{NAME}.png")


def icon():
    """32×32：摺好的篷布立著，正面朝你，右邊和上面看得到一層層的摺邊"""
    k = 16; n = 32 * k; P = lambda *p: [(x * k, y * k) for x, y in p]; im = Image.new("RGBA", (n, n)); d = ImageDraw.Draw(im)
    whole = P((3, 7), (7, 3), (29, 3), (29, 25), (25, 29), (3, 29)); d.polygon(whole, fill=YELLOW)
    d.polygon(P((3, 7), (7, 3), (29, 3), (25, 7)), fill=(240, 200, 70)); d.polygon(P((25, 7), (29, 3), (29, 25), (25, 29)), fill=(176, 130, 20))
    for t in (1.33, 2.66): d.line(P((3 + t, 7 - t), (25 + t, 7 - t), (25 + t, 29 - t)), fill=DARK, width=k * 2 // 3)
    im.paste(INK, mask=mark(n, n, 14 * k, 18.2 * k, 20 * k))
    im = im.resize((32, 32), Image.LANCZOS); a = np.asarray(im.getchannel("A")) > 127; near = np.asarray(Image.fromarray(a).convert("L").filter(ImageFilter.MaxFilter(3))) > 0
    out = np.asarray(im).copy(); out[..., 3] = near * 255; out[near & ~a] = (28, 26, 24, 255); Image.fromarray(out).save(f"{TEX}/Item_{NAME}.png")


if __name__ == "__main__":
    os.makedirs(f"{TEX}/WorldItems", exist_ok=True); ground(); icon()
