"""窺視時布的側邊撥開的那道縫：座標大的那一緣往房間裡、往另一邊拉。座標大的那一端靠鏡頭，兩面牆都看得到縫：面向北、東的人用右手，面向西、南的用左手。
窗和平面的門由 build.py 拿「蓋著」的圖改（gap），旋轉門的模型由 cloth.py 改頂點，兩邊用同一個 field。手捏在哪裡見 scripts/peek_anim.py。
u＝沿牆第幾格、h＝離地幾層樓高"""
import numpy as np

AT, UP, DOWN = .50, .22, .18                     # 手在多高、縫往上往下各開多長（層樓）
ASIDE, AWAY, REACH = .085, .115, .42             # 布邊往旁邊、往房間拉幾格；從布邊往內多寬會跟著動
STEPS = (.5, 1)                                  # 撥到一半、撥到底。Peek.lua 的 STAGES 照它換格


def field(u, h, right, grow, aside=ASIDE, away=AWAY):
    """牆面上的點 → (沿牆往座標小的那邊挪, 離牆多遠)。越靠布邊 right、越靠手的高度，動越多"""
    side = np.clip((u - (right - REACH)) / REACH, 0, 1); tall = np.where(h > AT, (h - AT) / UP, (AT - h) / DOWN)
    bump = np.cos(np.clip(tall, 0, 1) * np.pi / 2) ** 2
    return grow * aside * side ** 2.2 * bump, grow * away * side ** 1.6 * bump


def spot(face, u, d, h):
    """牆面上的點離牆 d 格 → 在圖塊（128x256）的哪裡。東、南是從牆外看，布畫在鄰格的另一面"""
    if face == "N": return 64 + (u - d) * 64, 192 + (u + d) * 32 - h * 192
    if face == "W": return 64 + (d - u) * 64, 192 + (u + d) * 32 - h * 192
    if face == "S": return (u + d) * 64, 224 + (u - d) * 32 - h * 192
    return 128 - (u + d) * 64, 224 + (u - d) * 32 - h * 192


def gap(im, face, a0, a1, h0, h1, grow, n=3):
    """蓋著的圖 → 撥到幾成的圖：攤回牆面、照 field 拉開、再畫回去。im 的寬是 128 的幾倍都可以；a0～a1、h0～h1＝布在牆上的範圍"""
    from PIL import Image                        # Blender 自帶的 Python 沒有，cloth.py 只用 field
    src = np.asarray(im.convert("RGBA")).astype(float); H, W = src.shape[:2]; S = W / 128
    us = np.linspace(a0 - .12, a1 + .12, int((a1 - a0 + .24) * 64 * S)); hs = np.linspace(h1 + .06, h0 - .12, int((h1 - h0 + .18) * 192 * S)); U, Z = np.meshgrid(us, hs)
    x, y = spot(face, U, 0, Z); x, y = x * S - .5, y * S - .5; x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int); fx, fy = x - x0, y - y0
    pre = src.copy(); pre[..., :3] *= src[..., 3:] / 255; tex = 0
    for dx, dy, w in ((0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)):
        X, Y = x0 + dx, y0 + dy; ok = (X >= 0) & (X < W) & (Y >= 0) & (Y < H); tex = tex + np.where(ok[..., None], pre[np.clip(Y, 0, H - 1), np.clip(X, 0, W - 1)], 0) * w[..., None]
    # 從牆外看的只往旁邊拉：往房間拉的話，布邊看起來反而往窗外跑
    aside, away = field(U, Z, a1, grow) if face in "NW" else field(U, Z, a1, grow, .115, .02)
    slope = np.gradient(field(U, Z, a1, grow)[1], axis=1) / np.gradient(U, axis=1)
    tex[..., :3] *= (np.clip(1 - .44 * slope, .55, 1.12) if face in "NS" else np.clip(1 + .30 * slope, .8, 1.15))[..., None]
    X, Y = spot(face, U - aside, away, Z); X, Y = X * S, Y * S; out = np.zeros((H, W, 4)); zb = np.full((H, W), -1.0)
    for i in range(n):
        for j in range(n):                       # 每一小格再切成 n×n 點撒上去，才不會有洞
            p, q = (i + .5) / n, (j + .5) / n; lerp = lambda A: (A[:-1, :-1] * (1 - p) + A[1:, :-1] * p) * (1 - q) + (A[:-1, 1:] * (1 - p) + A[1:, 1:] * p) * q
            xx, yy, zz = np.floor(lerp(X)).astype(int), np.floor(lerp(Y)).astype(int), lerp(away); c = np.stack([lerp(tex[..., k]) for k in range(4)], -1)
            ok = (xx >= 0) & (xx < W) & (yy >= 0) & (yy < H) & (c[..., 3] > 20); xx, yy, zz, c = xx[ok], yy[ok], zz[ok], c[ok]; o = np.argsort(zz, kind="stable"); xx, yy, zz, c = xx[o], yy[o], zz[o], c[o]
            top = zz >= zb[yy, xx] - 1e-3; zb[yy[top], xx[top]] = zz[top]; out[yy[top], xx[top]] = c[top]
    a = out[..., 3:]; rgb = np.where(a > 0, out[..., :3] / np.maximum(a, 1e-6) * 255, 0); out = np.clip(np.concatenate([rgb, a], -1), 0, 255).round()
    # 沒動到的地方照抄原圖：重畫過的會糊一點、邊會胖一點，縫一開整片布都跟著閃一下
    y, x = (np.mgrid[0:H, 0:W] + .5) / S; u = dict(N=x / 64 - 1, W=1 - x / 64, S=x / 64, E=2 - x / 64)[face]; still = field(u, ((192 if face in "NW" else 224) + u * 32 - y) / 192, a1, grow)[1] < 1e-6
    return Image.fromarray(np.where(still[..., None], src, out).astype("uint8"), "RGBA")
