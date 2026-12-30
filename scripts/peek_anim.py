# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy"]
# ///
"""窺視的動作：由原版 Bob_Idle.x 改作的兩支動畫（.x）和播它們的動作節點（AnimSets）。產物不手改，改這裡再重跑：

    uv run scripts/peek_anim.py                 寫進 MOD
    uv run scripts/peek_anim.py --check         和重新產生的不一樣就回傳 1（遊戲更新後、改過這裡之後用）
    uv run scripts/peek_anim.py --src DIR ...   原版 anims_X/Bob 的位置（或環境變數 PZ_BOB_ANIMS）

兩支：
  PeekLift  自己看到的：伸手到布角、把布角撥上去、停著左右張望，接成一支。播到哪由 Peek.lua 每格指定，布也照同一個時間換圖，
            所以手和布一定同步；放下時倒著播
  PeekLoop  隊友看到的：只有停著張望那段，一直循環（隊友那邊布是蓋著的，也收不到播到哪）

空間（xanim.pose）：+X 是角色左邊、+Y 上、-Z 前面；身高約 0.98。遊戲裡放大 1.5 倍，所以站在離牆半格的地方時，
前面那道牆在 z＝-1/3，一層樓高 1.633。布的右下角往上翻；Peek.lua 開始時把人沿牆挪到布角在 x＝CORNER 的位置，
這樣不管哪種窗、門，翻到底的摺線都經過 TIP 附近，手就捏在那裡，臉在底下的洞口。
動畫是一組目標：腳踩哪裡、手掌放哪裡、上身多彎、臉朝哪裡。每個影格各解一次，所以呼吸、左右張望時手腳不會滑。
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
REACH, LIFT, LOOK, PAD = 350, 600, 5000, 100     # PeekLift 各段幾毫秒：伸手、撥開、張望一圈、墊著不播的尾巴（播到底引擎會當成播完）。前三個和 Peek.lua 一樣
CORNER, TIP = (-.27, .49), (-.10, .986, WALL + .042)      # 布角在哪；撥到底時指尖捏著的地方（POSE 的右手算出來的）
HAND = .10                                       # 手腕到指尖
AWAY = (16, .02, .045)                           # 撥到一半時上身少彎幾度、站高多少、離牆多遠
FOOT = 0.065                                     # 腳踝離地

# 右手捏著翻起來的布角往上撩，歪頭從底下看，左手扶在膝上。位置都是模型空間。
# shift＝骨盆移多少；lean＝上身前傾；tilt＝上身往右歪；face＝(頭往右幾度, 往下幾度, 往右歪幾度)，朝前方那道牆算；look＝左右張望幾度；
# feet、hands＝左、右的腳踝與手腕；palms＝(手指方向, 手掌朝哪)；elbow＝手肘往 (外, 上, 後) 彎
POSE = dict(shift=(-.085, -.03, -.075), lean=25, tilt=7, face=(4, 2, 14), look=11,
            feet=((.01, FOOT, -.07), (-.15, FOOT, .10)),
            hands=((.02, .43, -.155), (-.16, .925, WALL + .075)),
            palms=(((-.25, -.75, -.6), (0, -.6, .75)), ((.62, .7, -.38), (.45, -.15, -.85))), elbow=(1, -.45, .2))
# 剛捏到布角的那一刻：彎下去、看著布角。右手由 hand() 算
GRAB = dict(POSE, shift=(-.075, -.045, -.06), lean=31, tilt=5, face=(16, 27, 5), look=0,
            hands=((.05, .44, -.13), None), palms=(POSE["palms"][0], ((-.10, -.62, -.78), (.85, -.30, .10))), elbow=(1, -.3, .5))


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


def ease(t):
    return t * t * (3 - 2 * t)


def mix(a, b, s):
    """兩組目標的中間"""
    if isinstance(a, dict):
        return {k: mix(a[k], b[k], s) for k in a}
    return tuple(mix(x, y, s) for x, y in zip(a, b)) if isinstance(a, tuple) else a + (b - a) * s


def lifting(g):
    """布角撥到幾成時的目標。洞從布角等比長大，所以摺線上捏著的那一點走直線，途中布鼓起來、離牆遠一點。
    上身中途往後讓（手才有地方往上撥），布離開了臉才湊過去"""
    p = mix({k: v for k, v in GRAB.items() if k != "hands"}, {k: v for k, v in POSE.items() if k != "hands"}, g)
    back = np.sin(np.pi * g)
    p = dict(p, lean=p["lean"] - AWAY[0] * back, shift=tuple(np.add(p["shift"], (0, AWAY[1] * back, AWAY[2] * back))))
    tip = np.array(mix((*CORNER, WALL + .02), TIP, g)) + (0, 0, .05 * np.sin(np.pi * g))
    rest = np.array(mix(GRAB["hands"][0], POSE["hands"][0], g)) + (0, .03 * back, .05 * back)      # 左手跟著腿
    return dict(p, hands=(tuple(rest), tuple(tip - unit(p["palms"][1][0]) * HAND)))


def reaching(idle, e):
    """從站著到捏住布角：腳跨半步，手往前伸"""
    at = lambda bone: tuple(idle[bone][3, :3])
    axes = lambda s: (tuple(idle[f"Bip01_{s}_Hand"][0, :3]), tuple(idle[f"Bip01_{s}_Hand"][2, :3]))
    stand = dict(shift=(0, 0, 0), lean=0, tilt=0, face=(0, 0, 0), look=0, feet=(at("Bip01_L_Foot"), at("Bip01_R_Foot")),
                 hands=(at("Bip01_L_Hand"), at("Bip01_R_Hand")), palms=(axes("L"), axes("R")), elbow=(.3, -.3, 1))
    p = mix(stand, lifting(0), e)
    step = .03 * np.sin(np.pi * e)
    return dict(p, feet=tuple((x, y + step, z) for x, y, z in p["feet"]))


def frame(bones, idle, p, t=0):
    """一個影格：身體照 p 擺；t＝0..1，呼吸和張望走到一圈的哪裡"""
    wave = lambda turns, phase=0: np.sin(2 * np.pi * (turns * t + phase))
    breath, glance = wave(2), wave(1)
    G = {b: m.copy() for b, m in idle.items()}
    move = np.asarray(p["shift"], float) + (.004 * glance, .0015 * breath, 0)
    for b in G:
        if b not in ("Dummy01", "Translation_Data"):
            G[b][3, :3] += move
    fwd = unit(G["Bip01_Head"][2, :3] * (1, 0, 1))      # 頭骨的 +Z 是臉的前方
    right = unit(np.cross((0, 1, 0), fwd))
    G = articulate(bones, G, [("Bip01_Spine", p["lean"] * .55 + .5 * breath, right), ("Bip01_Spine1", p["lean"] * .45 + .8 * breath, right),
                              ("Bip01_Spine", -p["tilt"], fwd)])
    # 腿：膝蓋往身體前面彎，腳掌踩平
    for s, at in zip("LR", p["feet"]):
        G = reach(bones, G, f"Bip01_{s}_Thigh", f"Bip01_{s}_Calf", f"Bip01_{s}_Foot", at, fwd)
        G = face_bone(bones, G, f"Bip01_{s}_Foot", idle[f"Bip01_{s}_Foot"][:3, :3])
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


def loop(bones, idle):
    """隊友看到的那支 → [(毫秒, 骨架)]"""
    return [(i * SECONDS * 1000 / (KEYS - 1), frame(bones, idle, POSE, i / (KEYS - 1))) for i in range(KEYS)]


def lift(bones, idle):
    """自己看到的那支 → [(毫秒, 骨架)]"""
    out = [(REACH * k / 4, frame(bones, idle, reaching(idle, ease(k / 4))) if k else idle) for k in range(4)]
    out += [(REACH + LIFT * k / 10, frame(bones, idle, lifting(ease(k / 10)))) for k in range(10)]
    out += [(REACH + LIFT + LOOK * k / 12, frame(bones, idle, POSE, k / 12)) for k in range(13)]
    return out + [(REACH + LIFT + LOOK + PAD, out[-1][1])]


def check(name, Gs, hands):
    """眼睛從洞看得出去、手腳沒穿牆、手碰得到目標。hands＝每個影格左右手腕該在哪；手差太多就停"""
    eyes = np.array([(np.array((.091, 0, .05, 1)) @ G["Bip01_Head"])[:3] for G in Gs])
    joints = np.array([[G[b][3, :3] for b in G if "Nub" not in b and "Dress" not in b] for G in Gs])
    miss = max(np.linalg.norm(G[f"Bip01_{s}_Hand"][3, :3] - at[k]) for G, at in zip(Gs, hands) for k, s in enumerate("LR"))
    near = (joints[..., 2] - WALL).min()
    print(f"{name}：眼睛高 {eyes[:, 1].min():.3f}～{eyes[:, 1].max():.3f}、離牆 {(eyes[:, 2] - WALL).min():.3f}、左右 {eyes[:, 0].min():.3f}～{eyes[:, 0].max():.3f}；"
          f"最靠牆的關節 {near:.3f}；手差 {miss:.3f}")
    if miss > .025 or near < 0:
        raise SystemExit("手伸不到，或是穿牆了：改 POSE、GRAB")


def write_clip(src, dst, name, bones, frames):
    parent = dict(bones)
    local = [{b: G[b] @ np.linalg.inv(G[parent[b]]) if parent[b] else G[b] for b, _ in bones} for _, G in frames]
    write_loop(os.path.join(src, "Bob_Idle.x"), dst, name, [round(ms * RATE / 1000) for ms, _ in frames],
               {b: [quat(L[b][:3, :3]) for L in local] for b, _ in bones}, {"Bip01": [L["Bip01"][3, :3] for L in local]})


def node_xml(name, clip, blend, extra=()):
    """extra＝自己這邊那支多的設定：多一個條件，引擎就優先選它（AnimState.java:40-55）"""
    condition = lambda name, kind, value: ["\t<m_Conditions>", f"\t\t<m_Name>{name}</m_Name>", f"\t\t<m_Type>{kind}</m_Type>", f"\t\t<m_Value>{value}</m_Value>", "\t</m_Conditions>"]
    return "\n".join([
        '<?xml version="1.0" encoding="utf-8"?>', "<!-- scripts/peek_anim.py -->", "<animNode>",
        f"\t<m_Name>{name}</m_Name>", f"\t<m_AnimName>{clip}</m_AnimName>",
        f"\t<m_BlendTime>{blend}</m_BlendTime>", "\t<m_SpeedScale>1.00</m_SpeedScale>", "\t<m_SyncTrackingEnabled>false</m_SyncTrackingEnabled>",
        *(["\t<m_Looped>false</m_Looped>", f"\t<m_TrackTimeToVariable>{NODE}At</m_TrackTimeToVariable>"] if extra else []),
        *condition("PerformingAction", "STRING", NODE), *(line for c in extra for line in condition(*c)),
        # 不寫的話只套到上背和手臂，而且只有一半（AnimNode.java:249-254）：人站得直直的
        *(f"\t<m_SubStateBoneWeights>\n\t\t<boneName>{bone}</boneName>\n\t</m_SubStateBoneWeights>" for bone in ("Dummy01", "Translation_Data")),
        "</animNode>", ""])


def write(src, media):
    """寫動畫和節點；回傳寫了哪些檔"""
    anim = read_anim(os.path.join(src, "Bob_Idle.x"))
    bones, idle = anim[0], pose(anim, 0)
    loops, lifts = loop(bones, idle), lift(bones, idle)
    check("張望", [G for _, G in loops], [POSE["hands"]] * KEYS)
    check("撥開", [G for ms, G in lifts if REACH <= ms <= REACH + LIFT], [lifting(ease(k / 10))["hands"] for k in range(10)] + [POSE["hands"]])
    xs, xmls = os.path.join(media, "anims_X", "Bob"), os.path.join(media, "AnimSets", "player", "actions")
    for path in (xs, xmls):
        os.makedirs(path, exist_ok=True)
    write_clip(src, os.path.join(xs, NODE + "Loop.x"), NODE + "Loop", bones, loops)
    write_clip(src, os.path.join(xs, NODE + "Lift.x"), NODE + "Lift", bones, lifts)
    for name, body in ((NODE, node_xml(NODE, NODE + "Loop", 0.45)), (NODE + "Lift", node_xml(NODE + "Lift", NODE + "Lift", 0.15, [(NODE + "Here", "BOOL", "true")]))):
        with open(os.path.join(xmls, name + ".xml"), "w", encoding="utf-8", newline="\n") as f:
            f.write(body)
    return [os.path.join(xs, NODE + "Loop.x"), os.path.join(xs, NODE + "Lift.x"), os.path.join(xmls, NODE + ".xml"), os.path.join(xmls, NODE + "Lift.xml")]


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--src", default=GAME)
    args = ap.parse_args()
    if not args.check:
        write(args.src, MEDIA)
        sys.exit()
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        text = lambda path: open(path, "rb").read().replace(b"\r\n", b"\n") if os.path.exists(path) else None
        stale = [f for f in write(args.src, d) if text(f) != text(os.path.join(MEDIA, os.path.relpath(f, d)))]
    print("和重新產生的不一樣，重跑一次：" + "、".join(map(os.path.basename, stale)) if stale else "動畫和節點都是最新的")
    sys.exit(1 if stale else 0)
