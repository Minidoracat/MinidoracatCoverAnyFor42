"""產生平面圖（art.py）在旋轉門上用的模型：長（整片門）／半（只遮門上的玻璃）× 蓋住／掀到一半的六格／掀開，共 16 個 FBX。build.py 的 CLOTH 列到的材料用 cloth.py 的，不用這支。

    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b -t 1 --factory-startup --python scripts/covers/panel_mesh.py

1 單位＝1 門單位；掛點在原點、往 -Z 垂、正面朝 -Y（朝房間）。貼圖左半＝正面、右半＝背面，見 build.py；半款只用上面那一段。
"""
import math, os, sys
import bpy
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sizes import AT, HALF, HALF_WIDTH, LONG, TOP, UNIT, STOREY
from tear import GROW, tear

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/42/media/models_X/IsoObject")
THICK = .008
HIGH, PER = AT / STOREY, UNIT / STOREY                 # 門布上緣在幾層樓高、1 門單位是幾層樓


def make(name, bottom, grow):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    verts, faces, uvs = [], [], []
    height = TOP + bottom; span = height / (TOP + LONG)

    def depth(u, v): return -.024 - .006 * (1 - abs(2 * u - 1)) - .004 * v      # 中間微微鼓出來

    def add(points, front, flipped, uv):               # points：(左右 0..1, 上下 0..1, 往外凸)；uv：貼圖上的 (左右, 上下)
        first = len(verts)
        for (u, v, out), (tu, tv) in zip(points, uv):
            verts.append(((u * 2 - 1) * HALF_WIDTH, depth(u, v) + out, TOP - height * v))
            uvs.append((tu * .5 if front else (1 - tu) * .5 + .5, 1 - tv * span))
        faces.append(list(range(first, len(verts)))[::-1 if flipped else 1])

    left, low = [(.004, 0), (0, .45), (.004, 1)], [(.3, .99), (.6, 1), (.99, .992)]     # 邊緣不要一直線
    if grow:                                           # 剩下的那片：左、下，再沿著洞的邊回到上緣。洞在布的中段時，下半截還在
        down = lambda h: (HIGH - h) / PER / height
        hole, a, b, k = tear(HIGH - PER * height, HIGH, grow); hole = [(min(u, 1), min(down(h), 1)) for u, h in hole]; corner, right, inner = hole
        rest = left + ([*low, corner] if corner[1] < 1 else [p for p in low if p[0] < inner[0]]) + [inner, right, (1, 0)]
    else: rest = left + low + [(1, .5), (.996, .010 / height), (.66, 0), (.33, .012 / height)]
    add([(u, v, 0) for u, v in rest], True, False, rest); add([(u, v, THICK) for u, v in rest], False, True, rest)
    if grow:                                           # 翻起來的那片：沿摺線翻過來，朝人的那面是背面；超出左緣的收在邊上
        wide = HALF_WIDTH * 2; area = lambda ps: sum(p[0] * q[1] - q[0] * p[1] for p, q in zip(ps, ps[1:] + ps[:1]))
        m = lambda p: (p[0] * wide, p[1] * height); a, b = m((a[0], down(a[1]))), m((b[0], down(b[1])))
        n = math.hypot(b[0] - a[0], b[1] - a[1]); tx, ty = (b[0] - a[0]) / n, (b[1] - a[1]) / n; flap = []
        for p in hole:
            x, y = m(p); d = (x - a[0]) * -ty + (y - a[1]) * tx; l = (x - a[0]) * tx + (y - a[1]) * ty
            flap.append((max((a[0] + tx * l + ty * d * k) / wide, 0), (a[1] + ty * l - tx * d * k) / height, -.006 - abs(d) * .10))
        if area(flap) * area(rest) < 0: flap.reverse(); hole.reverse()
        add(flap, False, False, hole); add([(u, v, out + .003) for u, v, out in flap], True, True, hole)

    mesh = bpy.data.meshes.new(name); mesh.from_pydata(verts, [], faces); layer = mesh.uv_layers.new(name="UVMap")
    for loop in mesh.loops: layer.data[loop.index].uv = uvs[loop.vertex_index]
    mesh.update()
    if mesh.polygons[0].normal.y > 0: mesh.flip_normals()
    print(name, "normals y", [round(p.normal.y, 2) for p in mesh.polygons])
    mesh.materials.append(bpy.data.materials.new("cover")); obj = bpy.data.objects.new(name, mesh); bpy.context.collection.objects.link(obj)
    obj.select_set(True); bpy.context.view_layer.objects.active = obj
    obj.modifiers.new("tri", "TRIANGULATE")
    bpy.ops.export_scene.fbx(filepath=os.path.abspath(os.path.join(OUT, name + ".fbx")), use_selection=True, object_types={"MESH"}, use_mesh_modifiers=True,
                             apply_scale_options="FBX_SCALE_UNITS", bake_space_transform=True, axis_forward="-Z", axis_up="Y", mesh_smooth_type="FACE",
                             add_leaf_bones=False, bake_anim=False, path_mode="STRIP")


os.makedirs(OUT, exist_ok=True)
for size, bottom in (("Long", LONG), ("Half", HALF)):
    for state, grow in (("", 0), *((k + 1, g) for k, g in enumerate(GROW)), ("Folded", 1)): make(f"MinidoracatCoverAny{size}{state}", bottom, grow)
