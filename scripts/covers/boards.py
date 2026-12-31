"""木板、鐵板、鐵條的圖：9 種開口 × 18 種樣子 × 4 個方向，成品 temp/boards/<開口>_<方向>_<樣子>.png（圖塊的兩倍大），build.py 再縮小、搬進 MOD。

    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b -t 8 --factory-startup --python scripts/covers/boards.py [-- 開口…] [樣子=w10,m0] [方向=NS]

一種開口約 45 秒（8 條執行緒）。只算一部分樣子或方向的不記戳記，build.py 不會收。相機與光照用 cloth.py 的，改了那邊的 stage、shoot 要自己重算。
裂痕只畫在編號最大的那一片：引擎每次都扣那一片（IsoBarricade.java 的 Damage）。先打傷再補釘的，裡面那片有舊傷也畫成完好，等它變成最外面才看得到。"""
import math, os, sys
import bpy
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import cloth as C
from boardsizes import BOARDS, LOOKS, stamp
from sizes import STOREY

WEST = -.031                                     # 原版西向的圖整張偏 2 px（openings.py）

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []; OPT = dict(a.split("=") for a in ARGS if "=" in a)
OUT = HERE + "/../../temp/boards"; os.makedirs(OUT, exist_ok=True)


def nodes(m): m.use_nodes = True; return m.node_tree, m.node_tree.nodes["Principled BSDF"]


def wood(i):
    """一片木板一種顏色：沿長邊的木紋、深色的節、邊緣髒；fresh＝斷口露出來的新木頭"""
    m = bpy.data.materials.get(f"wood{i}")
    if m: return m
    m = bpy.data.materials.new(f"wood{i}"); T, b = nodes(m); N, L = T.nodes, T.links
    co = N.new("ShaderNodeTexCoord"); mp = N.new("ShaderNodeMapping"); mp.inputs["Scale"].default_value = (1.1, 9, 9); mp.inputs["Location"].default_value = (i * 3.1, i * 1.7, 0); L.new(co.outputs["Object"], mp.inputs[0])
    wave = N.new("ShaderNodeTexWave"); wave.bands_direction = "Z"; wave.inputs["Scale"].default_value = .22; wave.inputs["Distortion"].default_value = 5; wave.inputs["Detail"].default_value = 4; wave.inputs["Detail Scale"].default_value = .8; L.new(mp.outputs[0], wave.inputs[0])
    grain = N.new("ShaderNodeTexNoise"); grain.inputs["Scale"].default_value = 1.9; grain.inputs["Detail"].default_value = 2; L.new(mp.outputs[0], grain.inputs[0])
    mix = N.new("ShaderNodeMath"); mix.operation = "ADD"; soft = N.new("ShaderNodeMath"); soft.operation = "MULTIPLY"; soft.inputs[1].default_value = .09; L.new(wave.outputs[1], soft.inputs[0]); L.new(soft.outputs[0], mix.inputs[0]); L.new(grain.outputs[0], mix.inputs[1])
    ramp = N.new("ShaderNodeValToRGB"); L.new(mix.outputs[0], ramp.inputs[0]); t = (.97, 1.06, .92, 1.02)[i % 4]; dark, light = np.array([.17, .098, .050]) * t, np.array([.43, .285, .165]) * t
    ramp.color_ramp.elements[0].position = .30; ramp.color_ramp.elements[0].color = (*dark, 1); ramp.color_ramp.elements[1].position = .74; ramp.color_ramp.elements[1].color = (*light, 1)
    at = N.new("ShaderNodeAttribute"); at.attribute_name = "fresh"; new = N.new("ShaderNodeMix"); new.data_type = "RGBA"; L.new(at.outputs["Fac"], new.inputs[0]); L.new(ramp.outputs[0], new.inputs[6]); new.inputs[7].default_value = (.86, .66, .40, 1)
    ao = N.new("ShaderNodeAmbientOcclusion"); ao.inputs["Distance"].default_value = .08; mul = N.new("ShaderNodeMix"); mul.data_type = "RGBA"; mul.blend_type = "MULTIPLY"; mul.inputs[0].default_value = .7; L.new(new.outputs[2], mul.inputs[6]); L.new(ao.outputs[0], mul.inputs[7]); L.new(mul.outputs[2], b.inputs["Base Color"])
    bump = N.new("ShaderNodeBump"); bump.inputs["Strength"].default_value = .3; bump.inputs["Distance"].default_value = .006; L.new(mix.outputs[0], bump.inputs["Height"]); L.new(bump.outputs[0], b.inputs["Normal"]); b.inputs["Roughness"].default_value = .8
    return m


def steel(name, color, rust):
    m = bpy.data.materials.get(name)
    if m: return m
    m = bpy.data.materials.new(name); T, b = nodes(m); N, L = T.nodes, T.links; co = N.new("ShaderNodeTexCoord")
    n = N.new("ShaderNodeTexNoise"); n.inputs["Scale"].default_value = 3.2; n.inputs["Detail"].default_value = 9; n.inputs["Roughness"].default_value = .7; L.new(co.outputs["Object"], n.inputs[0])
    r = N.new("ShaderNodeValToRGB"); L.new(n.outputs[0], r.inputs[0]); r.color_ramp.elements[0].position = .40; r.color_ramp.elements[0].color = (*rust, 1); r.color_ramp.elements[1].position = .56; r.color_ramp.elements[1].color = (*color, 1); L.new(r.outputs[0], b.inputs["Base Color"])
    b.inputs["Metallic"].default_value = .55; b.inputs["Roughness"].default_value = .5; bump = N.new("ShaderNodeBump"); bump.inputs["Strength"].default_value = .25; bump.inputs["Distance"].default_value = .006; L.new(n.outputs[0], bump.inputs["Height"]); L.new(bump.outputs[0], b.inputs["Normal"])
    return m


def nail(u, d, z, r=.013):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=12, ring_count=8, radius=r, location=(u, -d, z)); o = bpy.context.object; o.scale[1] = .5; o.data.materials.append(C.plain("nail", (.07, .065, .06), .6)); return o


def skin(V, keep, fresh, mat, thick, name):
    """格點 V（列, 行, xyz）→ 有厚度的板子，keep＝哪幾格留著"""
    nz, nx = keep.shape; idx = np.arange((nz + 1) * (nx + 1)).reshape(nz + 1, nx + 1)
    F = np.stack([idx[:-1, :-1], idx[1:, :-1], idx[1:, 1:], idx[:-1, 1:]], -1)[keep]
    used, F = np.unique(F, return_inverse=True); F = F.reshape(-1, 4)
    me = bpy.data.meshes.new(name); me.from_pydata(C.flip(V).reshape(-1, 3)[used].tolist(), [], F.tolist())
    me.attributes.new("fresh", "FLOAT", "POINT").data.foreach_set("value", fresh.reshape(-1)[used].astype("f4")); me.update()
    o = C.link(bpy.data.objects.new(name, me)); me.materials.append(mat); s = o.modifiers.new("t", "SOLIDIFY"); s.thickness = thick; s.offset = -1; return o


class Hole:
    """一種開口：多寬（格）、下緣上緣離地幾格。高的開口一片木板畫成上下兩條，一條太寬就不像木板了"""
    def __init__(s, name): s.a0, s.a1, h0, h1 = BOARDS[name]; s.w, s.z0, s.z1 = s.a1 - s.a0, h0 * STOREY, h1 * STOREY; s.h = s.z1 - s.z0; s.rows = 1 if s.h < 1.7 else 2


# 補釘的順序：中間偏上、下面、最上、中間偏下；四片加起來蓋掉大半，留幾條縫
ROWS = [(.60, .030), (.14, -.035), (.87, -.018), (.37, .022)]


def plank(o, i, stage):
    """第 i 片；高的開口上下兩條，上面那條壞得比較重"""
    at, tilt = ROWS[i]; wide = o.h * .224
    if o.rows == 1: return board(o, i, stage, o.z0 + at * o.h, wide, tilt)
    return board(o, i, stage, o.z0 + at * o.h + wide * .26, wide * .47, tilt * .8) + board(o, i + 4, min(stage, 1), o.z0 + at * o.h - wide * .26, wide * .47, tilt * .8 - .008)


def board(o, i, stage, z0, wide, tilt):
    """一條木板。stage 0 完好；1 沿著木紋從兩頭裂進來；2 中間斷開、兩截往下垂、往房間裡凸"""
    W = o.w; r = np.random.default_rng(50 + i); L = W - .012 - .01 * (i % 3); d = .030 + .010 * (i % 2); side = 1 if i % 2 else -1
    nx, nz = 300, 64; x = np.linspace(-L / 2, L / 2, nx + 1); s = r.uniform(0, 6, 4); wave = lambda k: .006 * (np.sin(x * 9 + s[k]) * .6 + np.sin(x * 23 + s[k + 1]) * .4)
    top, low = wide / 2 + wave(0), -wide / 2 + wave(1); t = np.linspace(0, 1, nz + 1)[:, None]; Z = top * (1 - t) + low * t; X = np.broadcast_to(x, Z.shape).copy(); D = .004 * C.noise(r, Z.shape, 70)
    cx, cz = (X[:-1, :-1] + X[1:, 1:]) / 2, (Z[:-1, :-1] + Z[1:, 1:]) / 2; keep = np.ones(cx.shape, bool); fresh = np.zeros(X.shape); back = []

    def split(end, z, run, wide_at, drift):
        """從一頭（end＝±1）沿木紋裂進去：run 多長、開口多寬。後面墊一片黑的，看起來是裂縫不是洞"""
        jag = np.cumsum(r.normal(0, .0022, nx + 1)); jag -= np.linspace(0, jag[-1], nx + 1); path = lambda q: z + drift * (L / 2 - end * q) + np.interp(q, x, jag)
        open_ = lambda q: wide_at * np.clip(1 - (L / 2 - end * q) / run, 0, 1) ** .65
        keep[np.abs(cz - path(cx)) < open_(cx) / 2] = False; near = np.abs(Z - path(X)) - open_(X) / 2
        fresh[:] = np.maximum(fresh, np.where(open_(X) > 0, .55 * np.exp(-np.maximum(near, 0) / .006), 0)); back.append((path, open_))

    if stage == 1: split(side, wide * .10, L * .66, .034, .05); split(-side, -wide * .20, L * .34, .024, -.03)
    halves = [(keep, 0)]
    if stage == 2:
        count = 9 if wide > .28 else 5; mid = side * L * .06; teeth = r.uniform(-1, 1, count); edge = np.interp(np.linspace(0, 1, 2 * count + 1), np.linspace(0, 1, count), teeth); saw = np.interp(cz, np.linspace(-wide / 2, wide / 2, len(edge)), edge * np.where(np.arange(len(edge)) % 2, 1, -.6)) * .095
        split(side, wide * .16, L * .40, .026, .02); split(-side, -wide * .14, L * .36, .022, -.04); sawP = np.interp(Z, np.linspace(-wide / 2, wide / 2, len(edge)), edge * np.where(np.arange(len(edge)) % 2, 1, -.6)) * .095
        gap = .050 + .060 * (cz / wide + .5); fresh = np.maximum(fresh, np.exp(-np.abs(X - mid - sawP) / (.035 if count == 9 else .055))); D = D + .080 * np.clip(1 - np.abs(X - mid) / (L / 2), 0, 1) ** 1.5
        halves = [(keep & (cx < mid + saw - gap / 2), -1), (keep & (cx > mid + saw + gap / 2), 1)]
    out, mat = [], wood(i)
    for part, way in halves:
        V = np.stack([X, D + .016, Z], -1); hinge = way * (L / 2 - .05); sag = way * .115                 # 兩截各自繞著釘子往下垂
        if way: q = (V[..., 0] - hinge, V[..., 2].copy()); V[..., 0], V[..., 2] = hinge + q[0] * math.cos(sag) - q[1] * math.sin(sag), q[0] * math.sin(sag) + q[1] * math.cos(sag)
        p = skin(V, part, fresh, mat, .032, f"plank{i}{way}"); p.rotation_euler = (0, tilt, 0); p.location = (W / 2, -d, z0); out.append(p)
        for path, open_ in back:
            use = (open_(x) > .002) & ((x < 0) if way < 0 else (x > 0) if way > 0 else True)
            if use.sum() < 3: continue
            q = x[use]; B = np.stack([np.stack([q, 0 * q + .002, path(q) + k * (open_(q) / 2 + .006)], -1) for k in (1, -1)])
            if way: p = (B[..., 0] - hinge, B[..., 2].copy()); B[..., 0], B[..., 2] = hinge + p[0] * math.cos(sag) - p[1] * math.sin(sag), p[0] * math.sin(sag) + p[1] * math.cos(sag)
            p = skin(B, np.ones((1, len(q) - 1), bool), np.zeros(B.shape[:2]), C.plain("crack", (.012, .008, .005)), .004, "crack"); p.rotation_euler = (0, tilt, 0); p.location = (W / 2, -d, z0); out.append(p)
    for u in (.06, W - .06):
        for k in (-.25, .25): out.append(nail(u + r.uniform(-.012, .012), d + .017, z0 + k * wide - (u - W / 2) * math.tan(tilt)))
    return out


DENTS = {0: (), 1: ((.36, .40, .15, .050), (.68, .66, .13, .042)), 2: ((.62, .42, .20, .095), (.30, .68, .15, .070), (.78, .80, .12, .055))}


def sheet(o, stage):
    W, H, Z0, Z1 = o.w, o.h, o.z0, o.z1; n = 160; nz = round(n * max(1, H / 1.4)); x, z = np.linspace(0, W, n), np.linspace(Z1 + .01, Z0 - .01, nz); X, Z = np.meshgrid(x, z); d = np.full_like(X, .020) + .010 * np.sin(X * 38) ** 2      # 浪板
    for cu, cv, r, a in DENTS[stage]: q = np.hypot((X / W - cu) * W, ((Z1 - Z) / H - cv) * H); d += a * np.exp(-(q / r) ** 2) - a * .45 * np.exp(-((q - r * 1.3) / (r * .4)) ** 2)
    keep = np.ones((nz - 1, n - 1), bool); cx, cz = (X[:-1, :-1] + X[1:, 1:]) / 2, (Z[:-1, :-1] + Z[1:, 1:]) / 2
    if stage == 2:
        c = np.clip(1 - ((W - X) / W + (Z1 - Z) / min(H, 1.4)) / .38, 0, 1); d += .22 * c ** 1.6               # 右上角翹起來
        u = (cx - .50 * W) / (.24 * W); keep[(np.abs(u) < 1) & (np.abs(cz - (Z1 - .47 * H) - .05 * u - .012 * np.sin(cx * 60)) < .020 * (1 - u * u))] = False      # 中間被打穿一道
    d = np.maximum(d, .006); ob = skin(np.stack([X, d, Z], -1), keep, np.zeros(X.shape), steel(f"sheet{stage}", (.40, .42, .43), ((.30, .25, .21), (.27, .19, .14), (.24, .13, .075))[stage]), .004, "sheet"); out = [ob]
    for u in (.05, W / 2, W - .05):
        for v in np.linspace(.05, .95, 3 if H < 1.7 else 5):
            if stage == 2 and u > W - .1 and v < .1 or .1 < v < .9 and u == W / 2: continue
            out.append(nail(u, .036, Z1 - v * H, .012))
    return out


# 鐵條彎多少：從中間數第幾根 → (往旁邊, 往房間, 在多高, 斷掉)
BENT = {0: {}, 1: {-2: (.030, .06, .55, False), -1: (-.022, .05, .48, False)}, 2: {-2: (.075, .13, .56, False), -1: (.040, .10, .50, True), 0: (-.055, .12, .45, False), 1: (-.020, .05, .60, False)}}


def bars(o, stage):
    W, H, Z0, Z1 = o.w, o.h, o.z0, o.z1; m = steel("bar", (.33, .34, .35), (.22, .12, .07)); out = []; count = max(4, round(W / .167)); tall = H > 1.7
    rails = [(Z0 + .07 * H, 1), (Z1 - .07 * H, 0)] + ([(Z0 + .40 * H, 0)] if tall else [])                    # 高的開口多一根橫的
    for z, low in rails:
        bpy.ops.mesh.primitive_cube_add(size=1, location=(W / 2, -.026, z - (.030 if stage == 2 and low else 0))); p = bpy.context.object; p.scale = (W, .022, .055); p.rotation_euler = (0, .045 if stage == 2 and low else 0, 0); p.data.materials.append(m); out.append(p)
    for i in range(count):
        side, push, at, snapped = BENT[stage].get(i - count // 2, (0, 0, .5, False)); size = .17
        if tall: at, size = .68 + (at - .5) * .6, .11
        t = np.linspace(.015, .985, 90); g = np.exp(-((t - at) / size) ** 2); u = (i + .5) / count * W
        for piece in ((t < at - .05, t > at + .07) if snapped else (t > 0,)):
            c = bpy.data.curves.new("bar", "CURVE"); c.dimensions = "3D"; c.bevel_depth = .017; c.bevel_resolution = 4; c.use_fill_caps = True; p = c.splines.new("POLY"); pts = np.stack([u + side * g, -(.045 + push * g), Z0 + t * H, 1 + 0 * t], -1)[piece]
            p.points.add(len(pts) - 1); p.points.foreach_set("co", pts.reshape(-1).astype("f4")); c.materials.append(m); out.append(C.link(bpy.data.objects.new("bar", c)))
    for u in (.04, W - .04): out += [nail(u, .040, z, .012) for z, _ in rails]
    return out


def look(o, name):
    s = int(name[-1])
    if name[0] == "w": n = int(name[1]); return [p for i in range(n) for p in plank(o, i, s if i == n - 1 else 0)]
    return (sheet if name[0] == "m" else bars)(o, s)


if __name__ == "__main__":
    C.reset(); turn = C.stage("tarp"); mark = stamp()
    bpy.context.scene.render.use_persistent_data = False     # 開著會快一點，可是材質離開畫面再回來時偶爾會丟掉，那一片變全黑（648 張壞過 60 張）
    for hole in [a for a in ARGS if "=" not in a] or BOARDS:
        o = Hole(hole); done = f"{OUT}/{hole}.txt"
        if os.path.exists(done): os.remove(done)     # 只算一部分、或算到一半停掉，舊戳記都不能留
        for name in OPT.get("樣子", ",".join(LOOKS)).split(","):
            parts = look(o, name)
            for face in OPT.get("方向", "WENS"): shift = -WEST if face in "WE" else 0; C.shoot(parts, turn, face, o.a0 + shift, o.a1 + shift, f"{OUT}/{hole}_{face}_{name}.png", (128, 256))
            for p in parts: bpy.data.objects.remove(p)
        if not OPT: open(done, "w").write(mark)
        print("boards", hole, flush=True)
