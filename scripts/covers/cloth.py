"""每種材料的圖與旋轉門的布：床單、旗子、篷布、垃圾袋用 Blender 模擬布料，報紙、紙箱板照圓柱算捲起來的樣子；照遊戲的視角（正交、仰角 30 度、方位 45 度）算圖。

    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b -t 8 --factory-startup --python scripts/covers/cloth.py -- <材料,...> [工作,...]

-t 8 不能改：執行緒數不同，布料模擬的結果就差一點，算出來的圖和選定的對不上。
工作不寫就全做（清單是 sizes.py 的 JOBS）。可以每種材料各開幾個行程。中斷了再跑一次會接著做。表面有印刷的材料會叫 prints.py（要有 uv）。
成品放 temp/cloth（不進版控），圖是圖塊的 SS 倍大；build.py 讀進來縮小、放進 MOD。每做完一項留一個戳記，用到的程式改過、還沒重算，build.py 會停下來。
座標：u 沿牆往右（站在房間裡看）、d 離牆往房間、z 離地，單位都是一格（約 1 公尺）；陣列 V[列, 欄] = (u, d, z)，第 0 列是上緣。
"""
import json, math, os, subprocess, sys, time
import bmesh, bpy
import numpy as np
from mathutils import Vector
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gap import STEPS, field
from sizes import AT, FLAT, FLAT_RECT, HALF, HALF_WIDTH, JOBS, LONG, PAPER, PRINTED, RECT, STOREY, TOP, UNIT, cloth_stamp, door_moves, look_of

OUT = os.path.dirname(os.path.abspath(__file__)) + "/../../temp/cloth"
NAME = "MinidoracatCoverAny"
PX = 90.51                                       # 一格幾個像素（斜著看之前）
SS = 2
TARPS = ("tarp", "tarpbio")                      # 篷布：比較硬，釘子穿過扣眼；生化警示的只多了印刷
DRAPED = ("sheet", "flagus", "flagky", *TARPS)   # 只釘上緣、垂下來的布
# 布比開口多出多少（左、右、下、上）：布離牆會看到縫，床單釘子之間會往下垂
GROW = dict(sheet=(.020, .045, .008, .018), bag=(.028, .028, .010, .010), **dict.fromkeys(("flagus", "flagky", *TARPS), (.020, .030, .008, .014)), **dict.fromkeys(PAPER, (.030, .030, .012, .012)))
STEP = dict(sheet=.020, **dict.fromkeys(TARPS, .022), bag=.018, flagus=.020, flagky=.020, **dict.fromkeys(PAPER, .020))     # 布的網格多密
FULL = dict(sheet=1.13, flagus=1.035, flagky=1.035, **dict.fromkeys(TARPS, 1.05))     # 垂下來的布比窗寬幾倍，多的收成褶
PHYS = {**dict.fromkeys(DRAPED, dict(mass=.22, tension=25, shear=8, bend=.22, damp=2.0)), **dict.fromkeys(TARPS, dict(mass=.45, tension=60, shear=30, bend=1.2, damp=3.0)), "bag": dict(mass=.08, tension=30, shear=12, bend=.12, damp=3.0)}
THICK = dict(sheet=.004, **dict.fromkeys(TARPS, .004), bag=.002, flagus=.003, flagky=.003, **{m: .0015 if m.startswith("news") else .007 for m in PAPER})

sc = COL = None


def link(ob): COL.objects.link(ob); return ob


def reset():
    global sc, COL
    bpy.ops.wm.read_factory_settings(use_empty=True); sc = bpy.context.scene; COL = sc.collection


def flip(V): V = np.array(V, float); V[..., 1] *= -1; return V          # d 朝房間 ↔ Blender 的 −Y


def tear(h0, h1):
    """掀開一角的摺線：從下緣的哪一點拉到右緣的哪一點，下角沿著它往上翻。u＝0..1 由左到右、h＝離地幾層樓高；布從 h0 到 h1 高"""
    lo = h0 if h0 > .28 else .30                 # 布太長就橫切一刀，只翻上面那截，洞和一般的窗一樣高
    return (.18, lo - .02 * (lo == h0)), (1.02, min(lo + .43, h1 - .03))


def grid(V, uv=None, cut=None):
    """V → 網格物件資料，uv＝(欄, 列) 的比例。cut＝(列, 欄)：那一列有兩份，到那一欄為止連著、右邊切開"""
    nz, nx = V.shape[0] - 1, V.shape[1] - 1; idx = np.arange((nz + 1) * (nx + 1)).reshape(nz + 1, nx + 1); rows = np.arange(nz)
    if cut: idx[cut[0] + 1, :cut[1] + 1] = idx[cut[0], :cut[1] + 1]; rows = np.delete(rows, cut[0])
    F = np.stack([idx[:-1, :-1], idx[1:, :-1], idx[1:, 1:], idx[:-1, 1:]], -1)[rows].reshape(-1, 4)
    me = bpy.data.meshes.new("c"); me.from_pydata(flip(V).reshape(-1, 3).tolist(), [], F.tolist())
    u, v = np.meshgrid(*(uv or (np.linspace(0, 1, nx + 1), np.linspace(0, 1, nz + 1)))); me.uv_layers.new(name="uv").data.foreach_set("uv", np.stack([u, v], -1).reshape(-1, 2)[F.reshape(-1)].reshape(-1).astype("f4"))
    me.polygons.foreach_set("use_smooth", [True] * len(F)); me.update(); return me


def noise(rng, shape, cell):
    """平滑雜訊 −1～1，cell＝幾格網格變一次"""
    H, W = shape; g = rng.uniform(-1, 1, (int(H / cell) + 3, int(W / cell) + 3)); y, x = np.arange(H) / cell, np.arange(W) / cell; i, j = y.astype(int), x.astype(int)
    f = lambda t: t * t * (3 - 2 * t); fy, fx = f(y - i)[:, None], f(x - j)[None]; a = lambda p, q: g[np.ix_(i + p, j + q)]
    return (a(0, 0) * (1 - fx) + a(0, 1) * fx) * (1 - fy) + (a(1, 0) * (1 - fx) + a(1, 1) * fx) * fy


def normals(V, cut=None):
    """每一點朝房間那面的法線"""
    if cut: return np.concatenate([normals(V[:cut[0] + 1]), normals(V[cut[0] + 1:])])
    n = np.cross(np.gradient(V, axis=1), np.gradient(V, axis=0)); return n / np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-9)


def prints(c):
    """叫 prints.py 畫這塊布的印刷圖案（Blender 自帶的 Python 沒有 PIL）。回傳檔名開頭"""
    stem = f"{OUT}/print_{c.mat}{c.var}_{c.w * 100:.0f}x{c.h * 100:.0f}"; subprocess.run(["uv", "run", "--no-project", os.path.dirname(os.path.abspath(__file__)) + "/prints.py", c.mat, str(c.var), f"{c.w:.4f}", f"{c.h:.4f}", stem], check=True); return stem


class Cloth:
    """一塊布：起始形狀、釘點、模擬、垃圾袋的硬摺、釘上去貼上去的釘子扣眼膠帶"""

    def __init__(self, mat, var, w, h, top, right=False):
        self.mat, self.var, self.w, self.h, self.top, self.right = mat, var, w, h, top, right; self.rng = np.random.default_rng([["sheet", "tarp", "bag", "flagus", "flagky", "tarpbio"].index(mat), var, int(w * 100), int(h * 100)])      # 位置就是亂數種子，新的加在最後
        self.V0, self.pins = self.sheet() if mat in DRAPED else self.taut(); nz, nx = self.nz, self.nx = self.V0.shape[0] - 1, self.V0.shape[1] - 1
        # 掀開的樣子照 tear()：摺線從下緣（布太長就是切口）第 ic 欄拉到右緣第 jh 列，右下角在第 jc 列、往上翻過去
        a, b = tear((top - h) / STOREY, top / STOREY); row = lambda y: int(np.clip(round((top - y * STOREY) / h * nz), 0, nz)); self.jc, self.jh, self.ic = row(a[1]), row(b[1]), round(a[0] * nx)
        if mat == "bag": self.tapes = self.place_tapes()
        if mat in PRINTED: self.print = prints(self) + ".png"

    def sheet(self):
        """上緣收成幾道褶，釘子釘在貼牆的地方；褶的寬窄深淺都不同"""
        r, w, h, step = self.rng, self.w, self.h, STEP[self.mat]; n = max(2, round(w / .27)); e = np.cumsum(r.uniform(.8, 1.2, n)); e = np.concatenate([[0], e / e[-1]]) * w; slack = r.uniform(.7, 1.35, n)
        x = np.linspace(0, w, 4000); k = np.clip(np.searchsorted(e, x, side="right") - 1, 0, n - 1); t = (x - e[k]) / (e[k + 1] - e[k]); lo, hi = 0, .4
        for _ in range(30):                                                  # 褶多深，整條布剛好比窗寬這麼多
            A = (lo + hi) / 2; y = A * slack[k] * (e[k + 1] - e[k]) / .27 * (1 - np.cos(2 * np.pi * t)) / 2; s = np.concatenate([[0], np.cumsum(np.hypot(np.diff(x), np.diff(y)))]); lo, hi = (A, hi) if s[-1] < w * FULL[self.mat] else (lo, A)
        nx, nz = int(s[-1] / step), int(h * 1.02 / step); ss = np.linspace(0, s[-1], nx + 1); V = np.zeros((nz + 1, nx + 1, 3))
        V[..., 0] = np.interp(ss, s, x); V[..., 1] = np.interp(ss, s, y) + .012; V[..., 2] = (self.top - np.linspace(0, h * 1.02, nz + 1))[:, None]
        V[..., 1] += .012 * (noise(r, V.shape[:2], 9) + 1) * np.linspace(0, 1, nz + 1)[:, None] + .004 * (noise(r, V.shape[:2], 3) + 1)
        return V, [(0, int(np.argmin(abs(V[0, :, 0] - p)))) for p in e]

    def taut(self):
        """垃圾袋：四邊固定，比開口大一點點，才會有鬆的地方"""
        r, w, h, step = self.rng, self.w, self.h, STEP[self.mat]; nx, nz = int(w * 1.03 / step), int(h * 1.03 / step); u, v = np.meshgrid(np.linspace(0, 1, nx + 1), np.linspace(0, 1, nz + 1))
        V = np.stack([u * w, .010 + .012 * (noise(r, u.shape, 14) + 1) + .004 * (noise(r, u.shape, 5) + 1), self.top - v * h], -1)
        gx, gy = max(1, round(w / .24)), max(1, round(h / .28)); return V, sorted({(j, round(i * nx / gx)) for i in range(gx + 1) for j in (0, nz)} | {(round(j * nz / gy), i) for j in range(1, gy) for i in (0, nx)})

    def slit(self, V):
        """V 切開了沒：(切口在第幾列, 從第幾欄切到右緣)；切口那一列有上下兩份"""
        return (self.jc, self.ic) if len(V) > self.nz + 1 else None

    def rows(self, V):
        """V 的每一列是布的第幾列"""
        r = np.arange(self.nz + 1); return np.insert(r, self.jc, self.jc) if self.slit(V) else r

    def simulate(self, V, pins, frames, move=None):
        """從 V 開始模擬到第 frames 格的形狀；move＝{(列, 欄): [(影格, 位移), ...]}，被手拿著走的點"""
        nx = self.nx; at = lambda p: p[0] * (nx + 1) + p[1]; move = move or {}; cut = self.slit(V); me = grid(V, cut=cut); ob = link(bpy.data.objects.new("sim", me)); ph = PHYS[self.mat]
        ob.vertex_groups.new(name="pin").add([at(p) for p in set(pins) | set(move)], 1, "REPLACE")
        if move:                                                             # 每個時間點一個形狀鍵，線性接起來
            ob.shape_key_add(name="b"); base = flip(V).reshape(-1, 3); times = sorted({f for path in move.values() for f, _ in path})
            for i, f in enumerate(times):
                k = ob.shape_key_add(name=str(f)); P = base.copy()
                for p, path in move.items(): fs = [q[0] for q in path]; o = np.array([q[1] for q in path], float); P[at(p)] += [np.interp(f, fs, o[:, 0]), -np.interp(f, fs, o[:, 1]), np.interp(f, fs, o[:, 2])]
                k.data.foreach_set("co", P.reshape(-1).astype("f4")); marks = ([(times[i - 1], 0)] if i else []) + [(f, 1)] + ([(times[i + 1], 0)] if i + 1 < len(times) else [])
                for t, val in marks: k.value = val; k.keyframe_insert("value", frame=t)
            for fc in ob.data.shape_keys.animation_data.action.layers[0].strips[0].channelbags[0].fcurves:
                for q in fc.keyframe_points: q.interpolation = "LINEAR"
        wall = link(bpy.data.objects.new("wall", bpy.data.meshes.new("wall"))); wall.data.from_pydata([(-3, 0, -2), (4, 0, -2), (4, 0, 5), (-3, 0, 5)], [], [(0, 1, 2, 3)]); wall.modifiers.new("col", "COLLISION"); wall.collision.thickness_outer = .003; wall.collision.cloth_friction = 12
        m = ob.modifiers.new("cloth", "CLOTH"); s, c = m.settings, m.collision_settings; s.quality = 8; s.mass = ph["mass"]; s.air_damping = ph["damp"]; s.tension_stiffness = s.compression_stiffness = ph["tension"]; s.shear_stiffness = ph["shear"]; s.bending_stiffness = ph["bend"]
        s.tension_damping = s.compression_damping = s.shear_damping = 8; s.bending_damping = .8; s.vertex_group_mass = "pin"; c.distance_min = .003; c.use_self_collision = True; c.self_distance_min = .006; c.collision_quality = 3
        m.point_cache.frame_start, m.point_cache.frame_end = 1, frames; sc.frame_start, sc.frame_end = 1, frames
        for f in range(1, frames + 1): sc.frame_set(f)
        q = np.empty(len(me.vertices) * 3, "f4"); ob.evaluated_get(bpy.context.evaluated_depsgraph_get()).data.vertices.foreach_get("co", q); got = flip(q.reshape(V.shape))
        if cut: got[cut[0] + 1, :cut[1] + 1] = got[cut[0], :cut[1] + 1]
        bpy.data.objects.remove(ob); bpy.data.objects.remove(wall); return got

    def gather(self, shut):
        """中段收成一束，綁在左邊；兩扇一組的右邊那扇綁在右邊"""
        row = int(self.nz * .56); mv = {}
        for i in range(self.nx + 1):
            p = shut[row, i]; q = 1 - i / self.nx if self.right else i / self.nx; x = .02 + .10 * self.w * q + .015 * math.sin(i * 1.3)
            mv[(row, i)] = [(1, (0, 0, 0)), (36, ((self.w - x if self.right else x) - p[0], .03 + .055 * (.5 + .5 * math.sin(i * .9)) - p[1], .10 * self.h * q ** 1.5))]
        V = self.simulate(shut, self.pins, 70, mv).copy(); x = self.w - V[..., 0] if self.right else V[..., 0]; k = .12
        x = x + (np.where(x < k, k * np.exp((x - k) / k), x) - x) * np.clip(np.arange(self.nz + 1) / row * 5 - 4, 0, 1)[:, None]      # 綁住的地方以下會往外張、超出開口，壓回框裡
        V[..., 0] = self.w - x if self.right else x; return V

    def states(self, aside):
        """蓋著、打開、（床單）收到旁邊。垂下來的布在門、落地窗這種長的開口上，打開也是收到旁邊"""
        shut = self.simulate(self.V0, self.pins, dict(**dict.fromkeys(TARPS, 40), bag=30).get(self.mat, 60)); out = {"shut": shut}; nz, nx, w, h, top = self.nz, self.nx, self.w, self.h, self.top
        if self.mat in DRAPED and self.jc < nz: out["open"] = self.gather(shut); return {**out, "aside": out["open"]} if aside else out
        jc, jh, ic = self.jc, self.jh, self.ic; keep = {p for p in self.pins if p[1] <= ic or not jh < p[0] <= jc} | {(jh, nx), (jc, ic)}; start = shut
        if jc < nz: start = np.insert(shut, jc, shut[jc], 0); keep = {(q + (q > jc), i) for q, i in keep} | {(jc + 1, nx)}      # 切開，下半截的右端釘在框上
        z = top - jc / nz * h; A, B, C = np.array([w * ic / nx, z]), np.array([w, top - jh / nz * h]), np.array([w, z]); foot = A + (B - A) * ((C - A) @ (B - A)) / ((B - A) @ (B - A)); go = (foot - C) * min(1.92, .98 * w / (C - foot)[0])       # 窄的布翻過去會超出左緣，停在邊上
        ease = lambda t: t * t * (3 - 2 * t); N = 20; path = [(1 + f, (go[0] * ease(f / N), .04 * f / N + .26 * math.sin(math.pi * f / N), go[1] * ease(f / N))) for f in range(N + 1)]        # 手捏著那一角，離開牆再翻過去
        out["open"] = self.simulate(start, keep, 80, {(jc, nx): path})
        if aside: out["aside"] = self.gather(shut)
        return {k: self.detail(V) for k, V in out.items()}

    def detail(self, V):
        """垃圾袋：模擬做不出來的硬摺，沿布的法線加上去。同一塊布每個狀態都一樣，才不會跳"""
        if self.mat in DRAPED: return V
        r = np.random.default_rng([7, self.var, int(self.w * 100), int(self.h * 100)]); w, h = self.w, self.h; u, v = np.meshgrid(np.linspace(0, 1, self.nx + 1), np.linspace(0, 1, self.nz + 1)); d = np.zeros_like(u); X, Z = u * w, v * h
        for _ in range(int(70 * w * h) + 14):                                # 很多道長長的亂摺；寬的窗用兩個袋子斜疊
            cx, cz, a, long, wide = r.uniform(0, w), r.uniform(0, h), np.pi / 2 + r.normal(0, .55), r.uniform(.10, .38), r.uniform(.010, .024); q = (X - cx) * np.sin(a) - (Z - cz) * np.cos(a); p = (X - cx) * np.cos(a) + (Z - cz) * np.sin(a)
            d += r.choice([-1, 1]) * r.uniform(.004, .011) * np.exp(-abs(q + .15 * p * p / long) / wide) * np.exp(-(p / long) ** 2)
        if self.seam: d += .008 / (1 + np.exp((u - self.seam(v)) * w / .006))
        return V + normals(V, self.slit(V)) * d[self.rows(V)][..., None]

    @property
    def seam(self): return None if self.w <= .7 else (lambda v: (.40 if self.var else .60) + (.07 if self.var else -.07) * (v - .5) * 2)

    def place_tapes(self):
        """膠帶貼在布的哪裡：(沿寬, 沿高, 長, 角度)，前三個是公尺"""
        r, w, h = self.rng, self.w, self.h; out = [(.065, .065, .27, 45), (w - .065, .065, .27, -45), (.065, h - .065, .27, -45), (w - .065, h - .065, .27, 45), (w * r.uniform(.4, .6), .02, .20, 90), (w * r.uniform(.4, .6), h - .02, .20, 90)]
        if self.seam:
            cut = self.jc / self.nz * h
            for q in (.24, .54, .82): z = h * q; out.append((w * self.seam(q), cut - .10 if abs(z - cut) < .07 else z, .16, 0))     # 避開切口，不然膠帶會被扯長
        return [(x, z, l, a + r.uniform(-9, 9)) for x, z, l, a in out]

    # 貼在布上的東西 ----------------------------------------------------------------
    def spot(self, V, x, z):
        """布上量過去 x、量下來 z 的那一點；超出布邊就沿著邊緣的方向伸出去"""
        j, i = z / self.h * self.nz, x / self.w * self.nx; cj, ci = np.clip(j, 0, self.nz - 1e-6), np.clip(i, 0, self.nx - 1e-6); a, b = int(cj), int(ci); s, t = cj - a, ci - b; a += bool(self.slit(V)) and a >= self.jc
        p = (V[a, b] * (1 - t) + V[a, b + 1] * t) * (1 - s) + (V[a + 1, b] * (1 - t) + V[a + 1, b + 1] * t) * s; return p + (V[a, b + 1] - V[a, b]) * (i - ci) + (V[a + 1, b] - V[a, b]) * (j - cj)

    def tape(self, V, x, z, long, deg, wide=.066):
        a = math.radians(deg); n, k = 12, 3; P = np.array([[self.spot(V, x + (i / n - .5) * long * math.cos(a) + (j / k - .5) * wide * math.sin(a), z - (i / n - .5) * long * math.sin(a) + (j / k - .5) * wide * math.cos(a)) for i in range(n + 1)] for j in range(k + 1)])
        ob = link(bpy.data.objects.new("tape", grid(P + normals(P) * .005))); ob.modifiers.new("t", "SOLIDIFY").thickness = .004; return ob

    def parts(self, V):
        """要算圖的全部物件"""
        cut = self.slit(V); ob = link(bpy.data.objects.new("cloth", grid(V, (np.linspace(0, 1, self.nx + 1), self.rows(V) / self.nz), cut))); ob.data.materials.append(shader(self.mat, self, getattr(self, "print", None))); ob.modifiers.new("s", "SUBSURF").render_levels = 1; ob.modifiers.new("t", "SOLIDIFY").thickness = THICK[self.mat]; out = [ob]
        if self.mat in DRAPED:
            for j, i in self.pins: p = V[2, i]; bpy.ops.mesh.primitive_uv_sphere_add(segments=12, ring_count=8, radius=.014, location=(p[0], -p[1] - .008, p[2])); o = bpy.context.object; o.scale[1] = .6; o.data.materials.append(plain("nail", (.06, .055, .05))); out.append(o)
            for j, i in self.pins if self.mat in TARPS else ():              # 扣眼
                ii = int(np.clip(i, 2, self.nx - 2)); n = normals(V[1:4, ii - 1:ii + 2])[1, 1]; q = V[2, ii] + n * .006
                bpy.ops.mesh.primitive_torus_add(major_radius=.019, minor_radius=.007, major_segments=16, minor_segments=6, location=(q[0], -q[1], q[2]), rotation=Vector((n[0], -n[1], n[2])).to_track_quat("Z", "Y").to_euler()); bpy.context.object.data.materials.append(plain("metal", (.45, .43, .38), .7)); out.append(bpy.context.object)
        else:
            for t in self.tapes: o = self.tape(V, *t); o.data.materials.append(shader("bagtape", self)); out.append(o)
        return out


class Shape(np.ndarray): folded = False         # 掀開了沒，Stiff 畫一張張的時候要用


class Stiff(Cloth):
    """報紙、紙箱板：一張張硬片疊著貼。不用模擬：掀開＝整疊沿摺線捲過去，照圓柱算"""
    WIDE = dict(news=.038, card=.058, cardlarge=.085, cardtorn=.066)         # 膠帶多寬

    def __init__(self, mat, var, w, h, top, right=False):
        self.mat, self.var, self.w, self.h, self.top = mat, var, w, h, top; self.kind, self.look = look_of(mat, var)
        self.rng = r = np.random.default_rng([7, dict(news=0, card=1, cardlarge=2, cardtorn=4)[self.kind], self.look, int(w * 100), int(h * 100)]); self.nx, self.nz = round(w / STEP[mat]), round(h / STEP[mat])
        low = top - h; a, b = tear(low / STOREY, top / STOREY); z = max(a[1] * STOREY, low); self.cut = z if z > low else None; self.jc, self.ic = round((top - z) / h * self.nz), round(a[0] * self.nx); self.A, self.B, self.C = np.array([a[0] * w, z]), np.array([w, b[1] * STOREY]), np.array([w, z])
        self.stem = prints(self); self.layout = json.load(open(self.stem + ".json")); self.lift, bend = (.004 if self.look < 3 else .003, .046) if self.kind == "news" else (.010, .044); self.creases = [(r.uniform(.1, .9) * w, r.uniform(.1, .9) * h, r.uniform(-.9, .9), r.uniform(.12, .32)) for _ in range(round(5 * h))] if self.kind == "cardtorn" else []; self.thick = .021 + self.lift * (len(self.layout) - 1); self.bend = max(bend, self.thick + .004)       # 一層疊多高、整疊多厚（起伏算進去）、捲起來的半徑
        self.wave = [(r.uniform(2, 5) * r.choice([-1, 1]), r.uniform(2, 5), r.uniform(0, 6), a) for a in (.004, .003)] + [(r.uniform(14, 26) * r.choice([-1, 1]), r.uniform(10, 22), r.uniform(0, 6), a) for a in (.0016, .0012)]
        self.curls = [[(sx, sy) for sx in (-1, 1) for sy in (-1, 1) if self.kind == "news" and r.random() < .7 and self.loose(k, sx, sy) and not any(self.inside(q, *self.world(k, sx * p[2] * .49, sy * p[3] * .49)) for q in range(k + 1, len(self.layout)))] for k, p in enumerate(self.layout)]; self.tapes = self.place_tapes()

    def loose(self, k, sx, sy):
        """那一角沒有貼在開口的四個角上，才會翹"""
        u, v = self.world(k, sx * self.layout[k][2] / 2, sy * self.layout[k][3] / 2); return min(u, self.w - u) > .08 or min(v, self.h - v) > .08

    def world(self, k, x, y): cx, cy, _, _, deg = self.layout[k]; a = math.radians(deg); return cx + x * math.cos(a) + y * math.sin(a), cy - x * math.sin(a) + y * math.cos(a)

    def local(self, k, u, v): cx, cy, _, _, deg = self.layout[k]; a = math.radians(deg); return (u - cx) * math.cos(a) - (v - cy) * math.sin(a), (u - cx) * math.sin(a) + (v - cy) * math.cos(a)

    def inside(self, k, u, v): x, y = self.local(k, u, v); return (abs(x) < self.layout[k][2] / 2) & (abs(y) < self.layout[k][3] / 2)

    def depth(self, k, u, v):
        """第 k 張在那一點離牆多遠：一層層往上疊，加上起伏、摺痕、翹起來的角"""
        x, y = self.local(k, u, v); _, _, w, h, _ = self.layout[k]; d = .008 + self.lift * k + sum(a * (1 + np.sin(p * u + q * v + f)) for p, q, f, a in self.wave)
        for cx, cy, a, long in self.creases:                                 # 壓過的摺痕：一條稜線，越往兩端越淺
            s, t = (u - cx) * np.cos(a) + (v - cy) * np.sin(a), -(u - cx) * np.sin(a) + (v - cy) * np.cos(a); d = d + .026 * np.exp(-abs(t) / .034) * np.exp(-(s / long) ** 2)
        if self.kind == "news":
            if w > h * .9: d = d + .006 * np.exp(-abs(x) / .012)         # 攤開的兩頁中間、對摺的地方
            d = d + .003 * np.exp(-abs(y) / .010)
            for sx, sy in self.curls[k]: q = ((w / 2 - sx * x) + (h / 2 - sy * y)) / math.sqrt(2); d = d + .75 * np.maximum(0, .075 - q) ** 2 / .075
        else: d = d + .010 * np.sin(np.pi * np.clip(x / w + .5, 0, 1)) * np.sin(np.pi * np.clip(y / h + .5, 0, 1))
        return d

    def over(self, u, v): return np.max([np.where(self.inside(k, u, v), self.depth(k, u, v), .002) for k in range(len(self.layout))], 0)

    def fold(self, P):
        """沿摺線捲過去。翻過去的那片墊在底下那層上面，原本貼在最外面的變成最靠近底下"""
        A, B = self.A, self.B; t = (B - A) / np.linalg.norm(B - A); n = np.array([t[1], -t[0]]); q = P[..., [0, 2]] - A; s, along, d = q @ n, q @ t, P[..., 1]; far = (self.C - A) @ n
        r = self.bend * (1 + .12 * np.sin(along * 6 + self.var)); end = math.pi + (2 * (self.bend - self.thick) - .004) / (far - 3.2 * self.bend); a = np.clip(s / r, 0, end); rest = np.maximum(s - r * end, 0)
        S, D = (r - d) * np.sin(a) + rest * np.cos(a), r - (r - d) * np.cos(a) + rest * np.sin(a); out = P.copy(); out[..., [0, 2]] = np.where((s > 0)[..., None], A + along[..., None] * t + S[..., None] * n, out[..., [0, 2]])
        over = lambda Q: self.over(Q[..., 0], self.top - Q[..., 2]); out[..., 1] = np.where(a > 2.6, np.maximum(D, over(out) + over(P) - d + .004), np.where(s > 0, D, d)); return out

    def shape(self, folded):
        u, v = np.meshgrid(np.linspace(0, self.w, self.nx + 1), np.linspace(0, self.h, self.nz + 1)); V = np.stack([u, self.over(u, v), self.top - v], -1)
        if folded:
            if self.cut: V = np.insert(V, self.jc, V[self.jc], 0); V[:self.jc + 1] = self.fold(V[:self.jc + 1])
            else: V = self.fold(V)
        V = V.view(Shape); V.folded = folded; return V

    def states(self, aside): return {"shut": self.shape(False), "open": self.shape(True)}

    def hang(self, me, folded):
        """平的一片 → 掀開的樣子：切口上面的沿摺線捲過去，下面的留在原地"""
        if not folded: return [me]
        def half(above):
            bm = bmesh.new(); bm.from_mesh(me); bmesh.ops.bisect_plane(bm, geom=[*bm.verts, *bm.edges, *bm.faces], plane_co=(0, 0, self.cut), plane_no=(0, 0, 1), clear_inner=above, clear_outer=not above); out = bpy.data.meshes.new("half"); bm.to_mesh(out); bm.free(); return out
        parts = [half(True), half(False)] if self.cut else [me]
        for i, m in enumerate(parts):
            q = np.empty(len(m.vertices) * 3, "f4"); m.vertices.foreach_get("co", q); P = flip(q.reshape(-1, 3))
            if self.cut: edge = (abs(P[:, 2] - self.cut) < 1e-4) & (P[:, 0] > self.A[0]); P[edge, 2] += (.006 * np.sin(P[:, 0] * 61) + .005 * np.sin(P[:, 0] * 143 + 1))[edge]       # 撕的，邊不齊
            if i == 0: P = self.fold(P)
            m.vertices.foreach_set("co", flip(P).reshape(-1).astype("f4")); m.update()
        return [m for m in parts if len(m.vertices)]

    def flat(self, k):
        _, _, w, h, _ = self.layout[k]; n, m = math.ceil(w / .012), math.ceil(h / .012); x, y = np.meshgrid(np.linspace(-w / 2, w / 2, n + 1), np.linspace(-h / 2, h / 2, m + 1)); u, v = self.world(k, x, y); return grid(np.stack([u, self.depth(k, u, v), self.top - v], -1))

    def place_tapes(self):
        """(沿寬, 離上緣, 長, 角度)：四個外角斜貼、每張的邊各貼一兩條。大紙箱只有一片：四角、長邊中間，和提把孔；破爛的紙箱另外補裂口。第三款以後貼得比較歪"""
        r, w, h = self.rng, self.w, self.h
        if self.kind == "cardlarge":
            short = h < 1.3; top, low = h * (.17 if short else .15), h * (.86 if short else .84); side = w * (.28 if self.var else .72); mid, wide = ((side + w) / 2, w - side) if self.var else (side / 2, side)      # 提把孔的位置同 prints.py 的 cardlarge
            hole = mid, top + (low - top) * .13, wide * .50, r.uniform(-5, 5); e, q = .10, .34; out = [(e, e, q, 45), (w - e, e, q, -45), (e, h - e, q, -45), (w - e, h - e, q, 45), hole]
            out += [(w * r.uniform(.42, .58), .01, .24, 90)] if w > .7 else []; out += [(x, h * f, .24, 0) for x in (.01, w - .01) for f in ((.5,) if h < 1.6 else (.34, .68))]
            return [(x, y, l, a + r.uniform(-7, 7)) for x, y, l, a in out if not (self.cut and abs(self.top - y - self.cut) < .07)]
        news = self.kind == "news"; loose = self.look > 1; long = .15 if news else .22; e = .045 if news else .06; out = [(e, e, long, 45), (w - e, e, long, -45), (e, h - e, long, -45), (w - e, h - e, long, 45)]
        for k, (_, _, pw, ph, _) in enumerate(self.layout):
            for x, y, a in ((r.uniform(-.22, .22) * pw, -ph / 2, 90), (r.choice([-1, 1]) * pw / 2, r.uniform(-.2, .2) * ph, 0)):
                u, v = self.world(k, x, y); u, v = np.clip(u, .02, w - .02), np.clip(v, .02, h - .02)
                if self.cut and abs(self.top - v - self.cut) < .09 or any(math.hypot(u - q[0], v - q[1]) < .22 for q in out): continue
                out.append((u, v, long * r.uniform(.75, 1.35 if loose else 1), a))
        if self.kind == "cardtorn": out += [(x, y, .26, a) for x, y, a in json.load(open(self.stem + "_rips.json"))]
        return [(x, y, l, a + r.uniform(-1, 1) * (20 if loose else 9)) for x, y, l, a in out]

    def strip(self, x, y, long, deg, d=None):
        """膠帶：貼在最上面那層，跨過高低差的地方拉平"""
        a = math.radians(deg); wide = self.WIDE[self.kind]; n, k = max(16, round(long / .02)), 3; s, t = np.meshgrid((np.linspace(0, 1, n + 1) - .5) * long, (np.linspace(0, 1, k + 1) - .5) * wide); u, v = x + s * math.cos(a) + t * math.sin(a), y - s * math.sin(a) + t * math.cos(a)
        if d is None: d = self.over(u, v); d = np.max([np.roll(d, i, 1) if abs(i) < 1 else np.pad(d, ((0, 0), (max(i, 0), max(-i, 0))), "edge")[:, max(-i, 0):][:, :n + 1] for i in (-1, 0, 1)], 0)
        else: d = d(s)
        return grid(np.stack([u, d + .003, self.top - v], -1))

    def parts(self, V):
        out = []
        def add(meshes, mats, thick):
            for me in meshes:
                o = link(bpy.data.objects.new("piece", me)); m = o.modifiers.new("t", "SOLIDIFY"); m.thickness = thick; m.material_offset, m.material_offset_rim = 1, 2; out.append(o)
                for q in mats: me.materials.append(q)
        for k in range(len(self.layout)):
            n = len(out); add(self.hang(self.flat(k), V.folded), [shader(self.mat, self, f"{self.stem}_{k}{side}.png") for side in "fb"] + [shader(self.mat, self, f"{self.stem}_{k}f.png") if self.kind == "cardtorn" else plain("rim" + self.kind, dict(news=(.50, .47, .38), card=(.52, .34, .18), cardlarge=(.42, .29, .19))[self.kind])], THICK[self.mat])      # 破掉的地方是透明的，側邊也要跟著透明
            for o in out[n:]: o["layer"] = k
        glue = [shader("masking" if self.kind == "news" and self.look != 3 else "tape", self)] * 3
        for t in self.tapes: add(self.hang(self.strip(*t), V.folded), glue, .002)
        if V.folded:                                                        # 翻過去的那一角用一條膠帶黏住
            u, v = self.w - .03, self.top - self.C[1] - .03; low = min(float(self.depth(k, u, v)) for k in range(len(self.layout)) if self.inside(k, u, v)); tip = self.fold(np.array([[u, low, self.C[1] + .03]]))[0]; t = (self.B - self.A) / np.linalg.norm(self.B - self.A); up = np.array([-t[1], t[0]]); u, v = tip[0], self.top - tip[2]; under = float(self.over(np.array([u + up[0] * .06]), np.array([v - up[1] * .06]))[0])
            add([self.strip(u, v, .17, math.degrees(math.atan2(up[1], up[0])), lambda s: np.interp(s, (-.09, .02, .05, .09), (tip[1] + .012, tip[1] + .006, under + .004, under)))], glue, .002)
        return out


# 材質 --------------------------------------------------------------------------------
BASE = dict(sheet=((214, 205, 184), (200, 199, 192)), tarp=((160, 122, 72),) * 2, bag=((15, 16, 19),) * 2, tape=((92, 95, 100),) * 2, bagtape=((158, 162, 168),) * 2, masking=((198, 176, 126),) * 2)


def plain(name, color, metallic=0):
    m = bpy.data.materials.get(name)
    if not m: m = bpy.data.materials.new(name); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]; b.inputs["Base Color"].default_value = (*color, 1); b.inputs["Metallic"].default_value = metallic; b.inputs["Roughness"].default_value = .4
    return m


def shader(kind, cloth, image=None):
    """image＝印在上面的圖案；沒有就是 BASE 的單色"""
    name = os.path.basename(image)[-60:] if image else kind; m = bpy.data.materials.get(name)
    if m: return m
    m = bpy.data.materials.new(name); m.use_nodes = True; T = m.node_tree; b = T.nodes["Principled BSDF"]; put = lambda k, v: setattr(b.inputs[k], "default_value", v)
    def node(t, *links, **k):
        n = T.nodes.new(t)
        for a, v in k.items(): setattr(n, a, v)
        for i, x in links: T.links.new(x, n.inputs[i])
        return n
    def value(n, **k):
        for i, v in k.items(): n.inputs[i.replace("_", " ")].default_value = v
        return n
    uv = node("ShaderNodeTexCoord").outputs["UV"]; size = node("ShaderNodeVectorMath", (0, uv), operation="MULTIPLY"); size.inputs[1].default_value = (cloth.w, cloth.h, 1)       # 跟著布走的公尺座標：布動了花紋也跟著動
    def cloud(scale, detail, stretch=1): mp = node("ShaderNodeMapping", (0, size.outputs[0])); mp.inputs["Scale"].default_value = (1, stretch, 1); return value(node("ShaderNodeTexNoise", (0, mp.outputs[0])), Scale=scale, Detail=detail).outputs[0]
    def ramp(x, lo, hi, a, z):
        r = node("ShaderNodeMapRange", (0, x))
        for i, v in enumerate((lo, hi, a, z)): r.inputs[i + 1].default_value = v
        return r.outputs[0]
    mul = lambda a, z: node("ShaderNodeMath", (0, a), (1, z), operation="MULTIPLY").outputs[0]
    ao = value(node("ShaderNodeAmbientOcclusion"), Distance=dict(sheet=.10, **dict.fromkeys(TARPS, .08), bag=.05, tape=.03, masking=.03).get(kind, .07)); f = mul(ramp(ao.outputs["AO"], .25, 1, dict(sheet=.42, **dict.fromkeys(TARPS, .48), bag=.5, tape=.6).get(kind, .5), 1), ramp(cloud(2.2, 3), .3, .7, .90, 1.06))
    if kind == "sheet": f = mul(f, ramp(node("ShaderNodeSeparateXYZ", (0, uv)).outputs[1], .55, 1, 1, .90)); put("Roughness", .92); put("Specular IOR Level", .1); put("Sheen Weight", .15); bump = cloud(9, 4, .35), .5, .012
    elif kind in TARPS: put("Roughness", .55); put("Specular IOR Level", .35); bump = cloud(14, 5), .35, .008
    elif image: put("Roughness", .9); put("Specular IOR Level", .15); bump = (cloud(9, 4, .35), .4, .010) if kind in DRAPED else (cloud(16, 5), .35, .006)
    elif kind == "bag": put("Roughness", .24); put("Specular IOR Level", .55); bump = cloud(9, 6), .5, .012
    else: put("Roughness", .6); bump = cloud(30, 2), .2, .004
    c = node("ShaderNodeCombineColor", *((i, f) for i in range(3))).outputs[0]; mix = node("ShaderNodeMix", (7, c), data_type="RGBA", blend_type="MULTIPLY"); mix.inputs[0].default_value = 1; mix.inputs[6].default_value = [(k / 255) ** 2.2 for k in BASE.get(kind, ((255,) * 3,) * 2)[cloth.var]] + [1]; T.links.new(mix.outputs[2], b.inputs["Base Color"])
    if image: mp = node("ShaderNodeMapping", (0, uv)); mp.name = "print" if kind.startswith("flag") else ""; mp.inputs["Location"].default_value = (0, 1, 0); mp.inputs["Scale"].default_value = (1, -1, 1); im = node("ShaderNodeTexImage", (0, mp.outputs[0]), extension="EXTEND"); im.image = bpy.data.images.load(image); T.links.new(im.outputs[0], mix.inputs[6]); T.links.new(im.outputs[1], b.inputs["Alpha"])
    n = node("ShaderNodeBump", ("Height", bump[0])); n.inputs["Strength"].default_value, n.inputs["Distance"].default_value = bump[1:]; T.links.new(n.outputs[0], b.inputs["Normal"]); return m


# 光與相機 -----------------------------------------------------------------------------
# 牆的朝向 → (轉幾度, 從房間看往右的方向, 朝鏡頭那面的法線)；S、E 是從牆外看背面
FACE = dict(N=(0, (1, 0, 0), (0, -1, 0)), W=(90, (0, 1, 0), (1, 0, 0)), S=(180, (1, 0, 0), (0, -1, 0)), E=(-90, (0, 1, 0), (1, 0, 0)))
TO_CAMERA = Vector((math.cos(math.radians(30)) * math.sqrt(.5), -math.cos(math.radians(30)) * math.sqrt(.5), .5))


def stage(mat, soft=1):
    """相機、天光、太陽；soft＝太陽剩幾成。回傳換方向時要叫的函式"""
    sc.render.engine = "CYCLES"; c = sc.cycles; c.device = "CPU"; c.samples = 56; c.use_denoising = True; sc.render.film_transparent = True; sc.render.use_persistent_data = True; sc.view_settings.view_transform = "Standard"; sc.render.image_settings.file_format = "PNG"; sc.render.image_settings.color_mode = "RGBA"
    cam = link(bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))); sc.camera = cam; cam.data.type = "ORTHO"; cam.data.ortho_scale = 256 / PX; cam.data.sensor_fit = "VERTICAL"; cam.location = Vector((0, 0, 64 / (PX * math.cos(math.radians(30))))) + TO_CAMERA * 10; cam.rotation_euler = (-TO_CAMERA).to_track_quat("-Z", "Y").to_euler()
    wd = bpy.data.worlds.new("w"); sc.world = wd; wd.use_nodes = True; T = wd.node_tree; bg = T.nodes["Background"]; bg.inputs[0].default_value = (1, 1, 1, 1); bg.inputs[1].default_value = dict(sheet=.42, news=.42, bag=.2).get(look_of(mat, 0)[0], .46) + .45 * (1 - soft); sky = None
    if mat == "bag":                                                         # 黑的東西只看得到反光：四周暗，一片亮的天光
        sky = T.nodes.new("ShaderNodeVectorMath"); sky.operation = "DOT_PRODUCT"; T.links.new(T.nodes.new("ShaderNodeTexCoord").outputs["Generated"], sky.inputs[0]); r = T.nodes.new("ShaderNodeMapRange"); T.links.new(sky.outputs["Value"], r.inputs[0]); T.links.new(r.outputs[0], bg.inputs[1])
        for i, v in enumerate((.72, .97, .15, 3.0)): r.inputs[i + 1].default_value = v
    sun = link(bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))); sun.data.energy = dict(sheet=3.1, news=3.1, bag=1.2).get(look_of(mat, 0)[0], 3.2) * soft; sun.data.angle = math.radians(14)
    def turn(face):
        _, right, n = FACE[face]; right, n, up = Vector(right), Vector(n), Vector((0, 0, 1))
        if mat == "bag": h = (n + up * .62 + right * (.18 if face in "WE" else -.18)).normalized(); l = 2 * h.dot(TO_CAMERA) * h - TO_CAMERA; sky.inputs[1].default_value = l.normalized()       # 讓往上翻的摺面反光
        else: l = n * .55 - right * .70 + up * .50
        sun.rotation_euler = l.to_track_quat("Z", "Y").to_euler()
        for m in bpy.data.materials:                                         # 旗子從牆外看也要是正的：圖左右翻
            mp = m.node_tree and m.node_tree.nodes.get("print")
            if mp: mp.inputs["Location"].default_value[0], mp.inputs["Scale"].default_value[0] = (1, -1) if face in "ES" else (0, 1)
    return turn


def shoot(parts, turn, face, a0, a1, out, res):
    """把布掛到牆上算一張，大小是 res 的 SS 倍。a0、a1＝沿牆從哪到哪（圖塊座標：北牆往東、西牆往南）"""
    root = link(bpy.data.objects.new("root", None)); deg = FACE[face][0]; root.rotation_euler = (0, 0, math.radians(deg)); root.location = dict(N=(a0, 0, 0), W=(0, -a1, 0), S=(a1, -1, 0), E=(1, -a0, 0))[face]
    for o in parts: o.parent = root
    turn(face); sc.render.resolution_x, sc.render.resolution_y = res[0] * SS, res[1] * SS; sc.render.filepath = out; bpy.ops.render.render(write_still=True)
    for o in parts: o.parent = None
    bpy.data.objects.remove(root)


def draw(c, mat, wall, name, res):
    """一塊布每個狀態、四個方向各一張。name(狀態, 第幾張) → 圖塊名；wall(第幾張) → 沿牆從哪到哪"""
    st = c.states(mat == "sheet" and res[0] == 128); turn = stage(mat)
    for key, V in st.items():
        parts = c.parts(V)
        for i, face in enumerate("WENS"): shoot(parts, turn, face, *wall(i), f"{OUT}/{NAME}_{name(key, i)}.png", res)
        for o in parts: bpy.data.objects.remove(o)


def window(mat, shape, v):
    """窗：西內、東（從外看西牆那種窗）、北內、南"""
    a0, a1, h0, h1 = np.array(RECT[shape]) + np.array(GROW[mat]) * (-1, 1, -1, 1); n = (list(RECT).index(shape) * 2 + v) * 8
    names = dict(shut=lambda i: f"{mat}_{n + i}", open=lambda i: f"{mat}_{n + i + 4}", aside=lambda i: f"fit_{n + i + 4}")
    draw((Stiff if mat in PAPER else Cloth)(mat, v, a1 - a0, (h1 - h0) * STOREY, h1 * STOREY, shape == "wideR"), mat, lambda i: (a0, a1), lambda key, i: names[key](i), (128, 256))


def flat(mat, which, v):
    """推拉門、車庫門關著時的布，大小是圖塊的 160x320（build.py 的 SHRINK）"""
    left, right, low = FLAT_RECT; g = 0 if which == "slide" else 2; top = FLAT[g][1]
    def name(key, i): return f"door_{mat}_{((g + (i < 2)) * 2 + v) * 8 + i + 4 * (key == 'open')}"
    along = lambda i: door_moves("W" if i < 2 else "N", False)[i][3]; draw((Stiff if mat in PAPER else Cloth)(mat, v, right - left, (top - low) * STOREY, top * STOREY), mat, lambda i: (left + along(i), right + along(i)), name, (160, 320))


def swing(mat, kind):
    """旋轉門的布：每個狀態一個減面的模型；蓋著、打開、收到旁邊各烘一張貼圖，左半正面、右半背面。窺視時側邊撥開的縫（右手 R、左手 L 各兩格）用蓋著的貼圖。
    報紙、紙箱兩款花樣各烘一套貼圖，模型共用第一款的"""
    w, h = 2 * HALF_WIDTH * UNIT, (TOP + dict(Long=LONG, Half=HALF)[kind]) * UNIT; make = Stiff if mat in PAPER else Cloth; pick = lambda n, k: np.unique(np.linspace(0, n, k + 1).round().astype(int))
    for var in (0, 1) if mat in PAPER else (0,):
        c = make(mat, var, w, h, AT); st = c.states(mat == "sheet"); turn = stage(mat, .5); shut = None
        for key, V in st.items():
            name = f"{NAME}{kind}_{mat}_{key}"
            if var == 0:
                fine = .7 if key == "open" else 1; rows, cols = pick(c.nz, round(h / .085 / fine)), pick(c.nx, round(c.nx * STEP[mat] / .065 / fine))       # 掀開的會一直掛著，摺線是斜的，格子要密一點
                cut, r = c.slit(V), c.rows(V); js, ks = np.flatnonzero(np.isin(r, rows)), cols
                if cut: js, ks = np.flatnonzero(np.isin(r, [*rows, cut[0]])), np.union1d(cols, cut[1]); cut = np.searchsorted(js, cut[0]), np.searchsorted(ks, cut[1])
                low, uv = V[np.ix_(js, ks)], (ks / c.nx, 1 - r[js] / c.nz); export(name, low, uv, cut)
                for hand, way in (("R", -1), ("L", 1)) if key == "shut" else ():
                    for k, grow in enumerate(STEPS, 1):
                        aside, away = field(low[..., 0] if hand == "R" else w - low[..., 0], low[..., 2] / STOREY, w, grow); export(f"{NAME}{kind}_{mat}_{hand}{k}", low + np.stack([way * aside, away, 0 * away], -1), uv, cut)
            t = bake(c, V, turn); shut = t if shut is None else shut; t = np.maximum(t, shut * .4)       # 模型減過面，摺子不深，太黑會像破洞
            for v, color in enumerate(dict.fromkeys(BASE.get(mat, ((255,) * 3,)))):      # 床單兩款花樣只差顏色
                im = bpy.data.images.new("out", t.shape[1], t.shape[0]); im.pixels.foreach_set((t * [*np.divide(color, BASE.get(mat, (color,))[0]), 1]).astype("f4").reshape(-1)); im.filepath_raw = f"{OUT}/{name}{var + v}.png"; im.file_format = "PNG"; im.save(); bpy.data.images.remove(im)


def back(me): me.flip_normals(); return me


def export(name, low, uv, cut):
    """正面、背面各一層，合成一個 FBX。貼圖左半給正面、右半給背面"""
    M = lambda V: np.stack([V[..., 0] / UNIT - HALF_WIDTH, .018 + V[..., 1] / UNIT, TOP - (AT - V[..., 2]) / UNIT], -1)
    f, b = (link(bpy.data.objects.new(name, me)) for me in (grid(M(low), (uv[0] * .5, uv[1]), cut), back(grid(M(low - normals(low, cut) * .005), (.5 + uv[0] * .5, uv[1]), cut))))
    f.data.materials.append(plain("cover", (1, 1, 1))); b.data.materials.append(plain("cover", (1, 1, 1))); bpy.ops.object.select_all(action="DESELECT"); f.select_set(True); b.select_set(True); bpy.context.view_layer.objects.active = f; bpy.ops.object.join(); f.modifiers.new("tri", "TRIANGULATE")
    bpy.ops.export_scene.fbx(filepath=f"{OUT}/{name}.fbx", use_selection=True, object_types={"MESH"}, use_mesh_modifiers=True, apply_scale_options="FBX_SCALE_UNITS", bake_space_transform=True, axis_forward="-Z", axis_up="Y", mesh_smooth_type="OFF", add_leaf_bones=False, bake_anim=False, path_mode="STRIP")
    bpy.data.objects.remove(f)


def shift(a, by, axis):
    """整張挪一格；邊上那排維持原樣，不從對邊繞回來"""
    b = np.roll(a, by, axis); e = [slice(None)] * 2; e[axis] = 0 if by > 0 else -1; b[tuple(e)] = a[tuple(e)]; return b


def bake(c, V, turn, size=(256, 512)):
    """把布的明暗、扣眼、膠帶烘成貼圖。烘在細的網格上：減面的那片離摺子太遠，射線會打空，留下黑塊"""
    for m in list(bpy.data.materials): bpy.data.materials.remove(m)
    parts, cut = c.parts(V), c.slit(V); uv = np.linspace(0, 1, c.nx + 1), 1 - c.rows(V) / c.nz; deep = max(.045, c.shape(False)[..., 1].max() + .005) if c.mat in PAPER else .012       # 紙疊了好幾層、還有翹起來的角，從背面看射線要從整疊的外面出發，不然從夾層裡開始，烘出來一塊黑
    def one(side, face):                                                     # side＝布的哪一面，face＝站在哪邊看時的光
        reach = deep if side == "S" else min(deep, .045); im = bpy.data.images.new("bake", *size); m = bpy.data.materials.new("target"); m.use_nodes = True; n = m.node_tree.nodes.new("ShaderNodeTexImage"); n.image = im; m.node_tree.nodes.active = n
        me = grid(V, uv, cut); target = link(bpy.data.objects.new("low", me if side == "N" else back(me))); target.data.materials.append(m); root = link(bpy.data.objects.new("root", None)); root.rotation_euler = (0, 0, math.radians(FACE[face][0]))
        for o in (*parts, target): o.parent = root
        turn(face); bpy.ops.object.select_all(action="DESELECT")
        for o in (*parts, target): o.select_set(True)
        bpy.context.view_layer.objects.active = target; sc.render.bake.view_from = "ACTIVE_CAMERA"
        def shot():
            bpy.ops.object.bake(type="COMBINED", use_selected_to_active=True, cage_extrusion=reach, max_ray_distance=reach * 2.5, use_clear=True, **(dict(margin=24, margin_type="EXTEND") if c.mat in PAPER else dict(margin=6))); q = np.empty(size[0] * size[1] * 4, "f4"); im.pixels.foreach_get(q); return q.reshape(size[1], size[0], 4)      # 紙的邊不齊，打空的地方用旁邊的顏色補，不然是黑邊
        near = ((1, 0), (-1, 0), (1, 1), (-1, 1)); black = lambda q: np.any([shift(q[..., :3].max(-1) < .055, *k) for k in ((0, 0), *near)], 0)
        q = shot()
        if c.mat.startswith("cardtorn"):                                     # 射線打到破掉的地方就停，烘出來是黑的：換成只烘最底下墊的那片
            gap = black(q)
            if side == "N":
                for o in parts: o.select_set(o.get("layer") == 0)
                under = shot(); q[gap] = under[gap]; gap &= black(under)
            while gap.any() and not gap.all():                               # 撕掉的邊後面沒有東西，用旁邊的顏色。整面都黑就留著，build.py 會擋
                for k in near: n, ok = shift(q, *k), gap & ~shift(gap, *k); q[ok] = n[ok]; gap &= ~ok
        for o in parts: o.parent = None
        for o in (target, root): bpy.data.objects.remove(o)
        bpy.data.images.remove(im); return q
    r = ((1 - (np.arange(size[1]) + .5) / size[1]) * c.nz).astype(int); r += (r >= c.jc) if cut else 0       # 貼圖的每一格在布的第幾列、第幾欄
    over = (normals(V, cut)[..., 1] < 0)[np.ix_(r, ((np.arange(size[0]) + .5) / size[0] * c.nx).astype(int))][..., None]
    both = np.concatenate([np.where(over, one(a, b), one(a, a)) if over.any() else one(a, a) for a, b in ("NS", "SN")], 1)       # 翻過來的那片，背面才朝房間：光要跟著換邊，不然一片黑
    for o in parts: bpy.data.objects.remove(o)
    both[..., 3] = 1; return both


if __name__ == "__main__":
    if "-t 8 " not in " ".join(sys.argv): sys.exit("要加 -t 8（原因在檔頭）")
    mats, *want = sys.argv[sys.argv.index("--") + 1:]; os.makedirs(OUT, exist_ok=True)
    # 戳記一開始就全部算好：途中改了程式，後面幾項用的還是剛才載入的這版
    for mat, job, mark in [(m, j, cloth_stamp(m, j)) for m in mats.split(",") for j in (want[0].split(",") if want else JOBS)]:
        done = f"{OUT}/{mat}_{job}.txt"
        if os.path.exists(done) and open(done).read() == mark: continue
        t = time.time(); reset(); kind, v = job[:-1], job[-1]
        if job in ("Long", "Half"): swing(mat, job)
        elif kind in RECT: window(mat, kind, int(v))
        else: flat(mat, kind, int(v))
        with open(done, "w") as f: f.write(mark)
        print(f"{mat} {job} {time.time() - t:.0f} 秒", flush=True)
