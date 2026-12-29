"""產生報紙、紙板、旗子在旋轉門上用的模型：長（整片門）／半（只遮門上的玻璃）× 蓋住／掀開，共 4 個 FBX。床單、防水布、垃圾袋的由 cloth.py 做。

    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b -t 1 --factory-startup --python scripts/covers/panel_mesh.py

1 單位＝1 門單位；掛點在原點、往 -Z 垂、正面朝 -Y（朝房間）。貼圖左半＝正面、右半＝背面，見 build.py；半款只用上面那一段。
"""
import os, sys
import bpy
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sizes import HALF, HALF_WIDTH, LONG, TOP

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/42/media/models_X/IsoObject")
THICK = .008
LEFT, RIGHT, SILL = .14, .86, .74                      # 掀開的洞：左右緣、下緣離門布上緣幾單位（約離地 0.42 層樓；門玻璃頂只到 0.71）


def make(name, bottom, folded):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    verts, faces, uvs = [], [], []
    height = TOP + bottom; span = height / (TOP + LONG); q = SILL / height

    def depth(u, v): return -.024 - .006 * (1 - abs(2 * u - 1)) - .004 * v      # 中間微微鼓出來

    def add(points, front, flipped, uv):               # points：(左右 0..1, 上下 0..1, 往外凸)；uv：貼圖上的 (左右, 上下)
        first = len(verts)
        for (u, v, out), (tu, tv) in zip(points, uv):
            verts.append(((u * 2 - 1) * HALF_WIDTH, depth(u, v) + out, TOP - height * v))
            uvs.append((tu * .5 if front else (1 - tu) * .5 + .5, 1 - tv * span))
        faces.append(list(range(first, len(verts)))[::-1 if flipped else 1])

    if folded:                                         # 左條、右條、下半，三塊拼成ㄩ字
        parts = [[(.004, 0), (0, .45), (.004, 1), (LEFT, .992), (LEFT, .006)], [(RIGHT, .004), (RIGHT, .992), (.99, .994), (1, .5), (.996, .008)],
                 [(LEFT, q), (LEFT, .992), (.5, 1), (RIGHT, .992), (RIGHT, q)]]
    else:                                              # 邊緣不要一直線
        parts = [[(.004, 0), (0, .45), (.004, 1), (.3, .99), (.6, 1), (.99, .992), (1, .5), (.996, .010 / height), (.66, 0), (.33, .012 / height)]]
    for p in parts:
        add([(u, v, 0) for u, v in p], True, False, p); add([(u, v, THICK) for u, v in p], False, True, p)
    if folded:                                         # 折片：從洞的下緣往房間這側垂下來，朝人的那面是背面
        drop = min(q * .60, 1.02 - q)
        flap = [(LEFT, q, -.005), (LEFT - .02, q + drop, -.05), (RIGHT + .02, q + drop, -.05), (RIGHT, q, -.005)]
        uv = [(LEFT, q), (LEFT, q - drop), (RIGHT, q - drop), (RIGHT, q)]
        add(flap, False, False, uv); add([(u, v, out + .003) for u, v, out in flap], True, True, uv)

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
    for folded in (False, True): make("MinidoracatCoverAny" + size + ("Folded" if folded else ""), bottom, folded)
