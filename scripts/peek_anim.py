# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy"]
# ///
"""窺視的姿勢：由原版 Bob_Idle.x 改作的循環動畫（.x）和播它的動作節點（AnimSets）。產物不手改，改這裡再重跑：

    uv run scripts/peek_anim.py                 寫進 MOD
    uv run scripts/peek_anim.py --check         和重新產生的不一樣就回傳 1（遊戲更新後、改過這裡之後用）
    uv run scripts/peek_anim.py --src DIR ...   原版 anims_X/Bob 的位置（或環境變數 PZ_BOB_ANIMS）

空間（xanim.pose）：+X 是角色左邊、+Y 上、-Z 前面；身高約 0.98。遊戲裡放大 1.5 倍，所以站在格子中央時，
前面那道牆在 z＝-1/3，一層樓高 1.633，掀開的洞在 0.82～1.34（窗）或 0.69～1.18（門）。
每支動畫是一組目標：腳踩哪裡、手掌放哪裡、上身多彎、臉朝哪裡。每個影格各解一次，所以呼吸、左右張望時手腳不會滑。
"""
import argparse
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from xanim import articulate, pose, quat, read_anim, turn_matrix, write_loop  # noqa: E402

GAME = os.environ.get("PZ_BOB_ANIMS", "D:/SteamLibrary/steamapps/common/ProjectZomboid/media/anims_X/Bob")
MEDIA = os.path.join(HERE, "..", "MOD", "MinidoracatCoverAnyFor42", "Contents", "mods", "MinidoracatCoverAnyFor42", "42", "media")
NODE = "MinidoracatCoverAny_Peek"                # Peek.lua 的 setActionAnim
WALL = -1 / 3
SECONDS, KEYS, RATE = 5.0, 25, 4800              # 一圈幾秒、幾個影格；RATE 是原版 .x 每秒幾格
FOOT = 0.065                                     # 腳踝離地

# 位置都是模型空間。shift＝骨盆移多少；yaw＝整個人轉幾度（正的往角色右邊）；lean＝上身前傾；tilt＝上身往右歪；
# face＝(頭往右幾度, 往下幾度, 往右歪幾度)，朝前方那道牆算；feet、hands＝左、右的腳踝與手腕；palms＝(手指方向, 手掌朝哪)；
# None＝手自然垂著；look＝左右張望幾度
POSES = {
    # 雙手撐在洞的兩邊，整個人往前靠，臉湊到洞口
    "brace": dict(shift=(-.11, -.03, -.055), yaw=0, lean=27, tilt=5, face=(0, -2, 0), look=14,
                  feet=((-.01, FOOT, -.06), (-.17, FOOT, .13)),
                  hands=((.05, .835, WALL + .045), (-.29, .835, WALL + .045)),
                  palms=(((.25, .95, -.1), (0, 0, -1)), ((-.25, .95, -.1), (0, 0, -1))), elbow=(1, -.9, .1)),
    # 右手撥著布角，歪頭從縫裡看，左手扶在膝上
    "lift": dict(shift=(-.085, -.035, -.06), yaw=0, lean=25, tilt=7, face=(4, 0, 16), look=11,
                 feet=((.01, FOOT, -.07), (-.15, FOOT, .10)),
                 hands=((.02, .43, -.14), (-.25, .845, WALL + .08)),
                 palms=(((-.25, -.75, -.6), (0, -.6, .75)), ((.35, .5, -.8), (.8, 0, -.6))), elbow=(1, -.6, .25)),
    # 側身貼著牆，只探頭
    "side": dict(shift=(-.075, -.02, -.13), yaw=62, lean=17, tilt=-4, face=(14, 0, 10), look=9,
                 feet=((-.10, FOOT, -.20), (.01, FOOT, -.07)),
                 hands=((-.29, .80, WALL + .045), None),
                 palms=(((-.75, .65, -.1), (0, 0, -1)), None), elbow=(-.4, -1, .1)),
}
DEFAULT = "brace"


def unit(v):
    v = np.asarray(v, float)
    return v / np.linalg.norm(v)


def turn(bones, G, bone, frm, to):
    """把 bone 轉到方向 frm 對上 to，轉最少的角度"""
    a, b = unit(frm), unit(to)
    axis = np.cross(a, b)
    if np.linalg.norm(axis) < 1e-6:
        return G
    return articulate(bones, G, [(bone, float(np.degrees(np.arccos(np.clip(a @ b, -1, 1)))), axis)])


def roll(bones, G, bone, frm, to, axis):
    """繞 axis 轉，讓 frm 盡量朝向 to"""
    axis = unit(axis)
    a, b = unit(frm - axis * (frm @ axis)), unit(to - axis * (to @ axis))
    return articulate(bones, G, [(bone, float(np.degrees(np.arctan2(np.cross(a, b) @ axis, a @ b))), axis)])


def reach(bones, G, upper, lower, end, target, bend, hinge=False):
    """兩節骨頭伸到 target，關節往 bend 那邊彎。hinge：骨頭自己的 Y 軸要對齊彎曲的軸（手肘只會繞它彎）"""
    root = G[upper][3, :3]
    a, b = np.linalg.norm(G[lower][3, :3] - root), np.linalg.norm(G[end][3, :3] - G[lower][3, :3])
    way = np.asarray(target, float) - root
    d = min(np.linalg.norm(way), (a + b) * .999)
    way = unit(way)
    side = unit(np.asarray(bend, float) - way * (np.asarray(bend, float) @ way))
    along = (a * a - b * b + d * d) / (2 * d)
    joint = root + way * along + side * np.sqrt(max(a * a - along * along, 0))
    end_at = root + way * d
    G = turn(bones, G, upper, G[upper][0, :3], joint - root)
    if hinge:
        G = roll(bones, G, upper, G[upper][1, :3], np.cross(joint - root, end_at - joint), joint - root)
    return turn(bones, G, lower, G[lower][0, :3], end_at - joint)


def frame(bones, idle, p, t):
    """一個影格；t＝0..1 走一圈"""
    wave = lambda turns, phase=0: np.sin(2 * np.pi * (turns * t + phase))
    breath, glance = wave(2), wave(1)
    G = {b: m.copy() for b, m in idle.items()}
    move = np.asarray(p["shift"], float) + (.004 * glance, .0015 * breath, 0)
    for b in G:
        if b not in ("Dummy01", "Translation_Data"):
            G[b][3, :3] += move
    G = articulate(bones, G, [("Bip01", p["yaw"], (0, 1, 0))])
    fwd = unit(G["Bip01_Head"][2, :3] * (1, 0, 1))      # 頭骨的 +Z 是臉的前方
    right = unit(np.cross((0, 1, 0), fwd))
    G = articulate(bones, G, [("Bip01_Spine", p["lean"] * .55 + .5 * breath, right), ("Bip01_Spine1", p["lean"] * .45 + .8 * breath, right),
                              ("Bip01_Spine", -p["tilt"], fwd)])
    # 腿：膝蓋往身體前面彎，腳掌踩平
    for s, at in zip("LR", p["feet"]):
        flat = idle[f"Bip01_{s}_Foot"][:3, :3] @ turn_matrix((0, 1, 0), p["yaw"])
        G = reach(bones, G, f"Bip01_{s}_Thigh", f"Bip01_{s}_Calf", f"Bip01_{s}_Foot", at, fwd)
        G = face_bone(bones, G, f"Bip01_{s}_Foot", flat)
    # 頭：朝牆外看，慢慢左右張望
    yaw, down, tilt = p["face"]
    look = turn_matrix((1, 0, 0), -down) @ turn_matrix((0, 1, 0), yaw + p["look"] * glance)
    want = np.array([[0, 1, 0], [1, 0, 0], [0, 0, -1]], float)     # 頭正對前方時，三根軸的方向
    ahead = unit(want[2] @ look)
    head = want @ look @ turn_matrix(ahead, -tilt)
    neck = G["Bip01_Neck"][:3, :3]
    G = face_bone(bones, G, "Bip01_Neck", half(neck, head_to_neck(idle, head)))
    G = face_bone(bones, G, "Bip01_Head", head)
    # 手
    for k, s in enumerate("LR"):
        if p["hands"][k] is None:
            continue
        out, down, back = p["elbow"]
        G = reach(bones, G, f"Bip01_{s}_UpperArm", f"Bip01_{s}_Forearm", f"Bip01_{s}_Hand", p["hands"][k], (out if s == "L" else -out, down, back), True)
        fingers, palm = unit(p["palms"][k][0]), np.asarray(p["palms"][k][1], float)
        palm = unit(palm - fingers * (palm @ fingers))
        G = face_bone(bones, G, f"Bip01_{s}_Hand", np.array([fingers, np.cross(palm, fingers), palm]))
    return G


def head_to_neck(idle, head):
    """頭是這個方向時，脖子照站立時的相對角度該是什麼方向"""
    return idle["Bip01_Neck"][:3, :3] @ np.linalg.inv(idle["Bip01_Head"][:3, :3]) @ head


def half(a, b):
    """兩個方向的中間"""
    u, _, v = np.linalg.svd(a + b)
    return u @ v


def face_bone(bones, G, bone, want):
    """把 bone 的三根軸轉成 want"""
    R = (np.linalg.inv(G[bone][:3, :3]) @ want).T
    deg = np.degrees(np.arccos(np.clip((np.trace(R) - 1) / 2, -1, 1)))
    if deg < 1e-4:
        return G
    return articulate(bones, G, [(bone, deg, (R[2, 1] - R[1, 2], R[0, 2] - R[2, 0], R[1, 0] - R[0, 1]))])


def frames(src, name):
    anim = read_anim(os.path.join(src, "Bob_Idle.x"))
    idle = pose(anim, 0)
    return anim[0], [frame(anim[0], idle, POSES[name], i / (KEYS - 1)) for i in range(KEYS)]


def check(name, Gs):
    """眼睛從洞看得出去、手腳沒穿牆、手碰得到目標"""
    p = POSES[name]
    eyes = np.array([(np.array((.091, 0, .05, 1)) @ G["Bip01_Head"])[:3] for G in Gs])
    joints = np.array([[G[b][3, :3] for b in G if "Nub" not in b and "Dress" not in b] for G in Gs])
    miss = max((np.linalg.norm(G[f"Bip01_{s}_Hand"][3, :3] - p["hands"][k]) for G in Gs for k, s in enumerate("LR") if p["hands"][k]), default=0)
    print(f"{name}: 眼睛高 {eyes[:, 1].min():.3f}～{eyes[:, 1].max():.3f}、離牆 {(eyes[:, 2] - WALL).min():.3f}、左右 {eyes[:, 0].min():.3f}～{eyes[:, 0].max():.3f}；"
          f"最靠牆的關節 {(joints[..., 2] - WALL).min():.3f}；手差 {miss:.3f}")
    return eyes


def clip(src, dst, name, clip_name):
    bones, Gs = frames(src, name)
    check(name, Gs)
    parent = dict(bones)
    local = [{b: G[b] @ np.linalg.inv(G[parent[b]]) if parent[b] else G[b] for b, _ in bones} for G in Gs]
    ticks = [round(i * SECONDS * RATE / (KEYS - 1)) for i in range(KEYS)]
    write_loop(os.path.join(src, "Bob_Idle.x"), dst, clip_name, ticks,
               {b: [quat(L[b][:3, :3]) for L in local] for b, _ in bones}, {"Bip01": [L["Bip01"][3, :3] for L in local]})


def node_xml(node, clip_name):
    return "\n".join([
        '<?xml version="1.0" encoding="utf-8"?>', "<!-- scripts/peek_anim.py -->", "<animNode>",
        f"\t<m_Name>{node}</m_Name>", f"\t<m_AnimName>{clip_name}</m_AnimName>",
        "\t<m_BlendTime>0.45</m_BlendTime>", "\t<m_SpeedScale>1.00</m_SpeedScale>", "\t<m_SyncTrackingEnabled>false</m_SyncTrackingEnabled>",
        "\t<m_Conditions>", "\t\t<m_Name>PerformingAction</m_Name>", "\t\t<m_Type>STRING</m_Type>", f"\t\t<m_Value>{node}</m_Value>", "\t</m_Conditions>",
        # 不寫的話只套到上背和手臂，而且只有一半（AnimNode.java:249-254）：人站得直直的
        *(f"\t<m_SubStateBoneWeights>\n\t\t<boneName>{bone}</boneName>\n\t</m_SubStateBoneWeights>" for bone in ("Dummy01", "Translation_Data")),
        "</animNode>", ""])


def write(src, media, name, node):
    """一個姿勢的動畫和節點；回傳寫了哪兩個檔"""
    x, xml = os.path.join(media, "anims_X", "Bob", node + "Loop.x"), os.path.join(media, "AnimSets", "player", "actions", node + ".xml")
    for path in (x, xml):
        os.makedirs(os.path.dirname(path), exist_ok=True)
    clip(src, x, name, node + "Loop")
    with open(xml, "w", encoding="utf-8", newline="\n") as f:
        f.write(node_xml(node, node + "Loop"))
    return x, xml


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--src", default=GAME)
    args = ap.parse_args()
    if not args.check:
        write(args.src, MEDIA, DEFAULT, NODE)
        sys.exit()
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        text = lambda path: open(path, "rb").read().replace(b"\r\n", b"\n") if os.path.exists(path) else None
        stale = [f for f in write(args.src, d, DEFAULT, NODE) if text(f) != text(os.path.join(MEDIA, os.path.relpath(f, d)))]
    print("和重新產生的不一樣，重跑一次：" + "、".join(map(os.path.basename, stale)) if stale else "動畫和節點都是最新的")
    sys.exit(1 if stale else 0)
