# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy"]
# ///
"""窺視的動作：由原版 Bob_Idle.x 改作的四支動畫（.x）和播它們的動作節點（AnimSets）。產物不手改，改這裡再重跑：

    uv run scripts/peek_anim.py                 寫進 MOD
    uv run scripts/peek_anim.py --check         和重新產生的不一樣就回傳 1（遊戲更新後、改過這裡之後用）
    uv run scripts/peek_anim.py --src DIR ...   原版 anims_X/Bob 的位置（或環境變數 PZ_BOB_ANIMS）

站在布的側邊，一手把那一邊撥開一條小縫，歪頭湊上去看。縫開在靠鏡頭的那一端（covers/gap.py），所以面向北、東用右手，
面向西、南用左手（名稱多 Left）；左手版是右手版的目標左右翻過來。每一邊兩支：
  PeekLift  自己看到的：伸手到布邊、撥開、停著左右張望，接成一支。播到哪由 Peek.lua 每格指定，布也照同一個時間換圖，
            所以手和布一定同步；放下時倒著播
  PeekLoop  隊友看到的：只有停著張望那段，一直循環（隊友那邊布是蓋著的，也收不到播到哪）
另有一個什麼都不播的節點 PeekWait：手還沒碰到布之前隊友看到的，人偶照常走路、轉身，走到我們滑過去的位置（Peek.lua 的 open）。

空間（xanim.pose）：+X 是角色左邊、+Y 上、-Z 前面；身高約 0.98。遊戲裡放大 SCALE 倍，所以站在離牆半格的地方時，
前面那道牆在 z＝-1/3，一層樓高 STOREY。Peek.lua 開始時把人沿牆挪到布邊離他 EDGE 的位置，不管哪種窗、門，手都剛好捏在布邊。
動畫是一組目標：腳踩哪裡、手掌放哪裡、眼睛在哪、上身多彎、臉朝哪裡。每個影格各解一次，所以呼吸、左右張望時手腳不會滑。
"""
import argparse
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "covers")]
from gap import field  # noqa: E402
from xanim import articulate, pose, quat, read_anim, turn_matrix, write_loop  # noqa: E402

GAME = os.environ.get("PZ_BOB_ANIMS", "D:/SteamLibrary/steamapps/common/ProjectZomboid/media/anims_X/Bob")
MEDIA = os.path.join(HERE, "..", "MOD", "MinidoracatCoverAnyFor42", "Contents", "mods", "MinidoracatCoverAnyFor42", "42", "media")
NODE = "MinidoracatCoverAny_Peek"                # Peek.lua 的 setActionAnim
WALL, SCALE, STOREY = -1 / 3, 1.5, 1.633
RATE = 4800                                      # 原版 .x 每秒幾格
with open(os.path.join(MEDIA, "lua", "client", "MinidoracatCoverAny", "Peek.lua"), encoding="utf-8") as f:
    PEEK = f.read()
# PeekLift 各段幾毫秒：伸手、撥開、張望一圈、整支（最後墊一小段不播：播到底引擎會當成播完）
REACH, LIFT, LOOK, TOTAL = map(int, re.search(r"^local REACH, LIFT, LOOK, TOTAL = (\d+), (\d+), (\d+), (\d+)$", PEEK, re.M).groups())
EDGE = float(re.search(r"^local SIDE, SLIDE = ([\d.]+),", PEEK, re.M)[1]) / SCALE      # 布邊離人的中線多遠
GRIP = .735                                      # 手捏在多高
FOOT = 0.065                                     # 腳踝離地
EYE = np.array((.091, 0, .05, 1))                # 兩眼中間，頭骨自己的座標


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
    """兩組目標的中間；None＝那隻手不管"""
    if a is None or b is None:
        return None
    if isinstance(a, dict):
        return {k: mix(a[k], b[k], s) for k in a}
    return tuple(mix(x, y, s) for x, y in zip(a, b)) if isinstance(a, tuple) else a + (b - a) * s


def holding(g):
    """布邊撥到幾成時的目標（右手版）：右手捏著布邊跟它一起走，頭歪著湊到縫前面，左手垂著。
    eye＝眼睛在哪；lean＝上身前傾；tilt＝上身往右歪；face＝(頭往右幾度, 往下幾度, 往右歪幾度)，朝前方那道牆算；look＝左右張望幾度；
    feet、hands＝左、右的腳踝與手腕；palms＝(手指方向, 手掌朝哪)；elbow＝手肘往 (外, 上, 後) 彎"""
    aside, away = field(0, GRIP / STOREY, 0, g)
    s = ease(g)
    return dict(eye=(-.185 - .058 * s, .865 - .020 * s, WALL + .175 - .050 * s), lean=13 + 7 * s, tilt=11 + 9 * s, face=(6 - 12 * s, 8 - 4 * s, 10 + 10 * s), look=9,
                feet=((.05, FOOT, -.06), (-.10, FOOT, .10)), hands=(None, (-EDGE + aside / SCALE - .045, .655, WALL + .012 + away / SCALE + .055)),
                palms=(None, ((.35, .85, -.40), (.55, -.5, -.65))), elbow=(1, -.8, .3))


def standing(idle):
    """站著不動時的目標"""
    at = lambda bone: tuple(idle[bone][3, :3])
    axes = lambda s: (tuple(idle[f"Bip01_{s}_Hand"][0, :3]), tuple(idle[f"Bip01_{s}_Hand"][2, :3]))
    return dict(shift=(0, 0, 0), lean=0, tilt=0, face=(0, 0, 0), look=0, feet=(at("Bip01_L_Foot"), at("Bip01_R_Foot")),
                hands=(at("Bip01_L_Hand"), at("Bip01_R_Hand")), palms=(axes("L"), axes("R")), elbow=(.3, -.3, 1))


def mirror(p):
    """左右翻過來"""
    flip = lambda v: v and (-v[0], *v[1:])
    return dict(p, shift=flip(p["shift"]), tilt=-p["tilt"], face=(-p["face"][0], p["face"][1], -p["face"][2]), feet=tuple(map(flip, p["feet"][::-1])),
                hands=tuple(map(flip, p["hands"][::-1])), palms=tuple(v and tuple(map(flip, v)) for v in p["palms"][::-1]))


def eyes(G):
    return (EYE @ G["Bip01_Head"])[:3]


def solve(bones, idle, p):
    """挪骨盆，讓眼睛落在 p["eye"]"""
    at = p.pop("eye")
    p["shift"] = (0, 0, 0)
    for _ in range(4):
        p["shift"] = tuple(np.add(p["shift"], np.subtract(at, eyes(frame(bones, idle, p)))))
    return p


def at(bones, idle, left, ms):
    """第幾毫秒 → (目標, 骨架)"""
    held = max(0, ms - REACH - LIFT)
    p = solve(bones, idle, holding(min(1, max(0, ms - REACH) / LIFT)))
    if left:
        p = mirror(p)
    if ms < REACH:                               # 從站著到捏住布邊：腳跨半步，手往前伸
        e = ease(ms / REACH)
        p = mix(standing(idle), p, e)
        p["feet"] = tuple((x, y + .035 * np.sin(np.pi * e), z) for x, y, z in p["feet"])
    return p, frame(bones, idle, p, held / LOOK % 1)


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


def check(name, keys):
    """手碰得到布邊、腳踩得到地、沒穿牆；差太多就停。keys＝[(目標, 骨架)]"""
    see = np.array([eyes(G) for _, G in keys])
    miss = lambda bone, part: max(np.linalg.norm(G[f"Bip01_{s}_{bone}"][3, :3] - p[part][k]) for p, G in keys for k, s in enumerate("LR") if p[part][k] is not None)
    hand, foot = miss("Hand", "hands"), miss("Foot", "feet")
    near = min(G[b][3, 2] for _, G in keys for b in G if "Nub" not in b and "Dress" not in b) - WALL
    print(f"{name}：眼睛高 {see[:, 1].min():.3f}～{see[:, 1].max():.3f}、離牆 {(see[:, 2] - WALL).min():.3f}、左右 {see[:, 0].min():.3f}～{see[:, 0].max():.3f}；"
          f"最靠牆的關節 {near:.3f}；手差 {hand:.3f}、腳差 {foot:.3f}")
    if max(hand, foot) > .025 or near < 0:
        raise SystemExit("手腳伸不到，或是穿牆了：改 holding()")


def write_clip(src, dst, name, bones, frames):
    parent = dict(bones)
    local = [{b: G[b] @ np.linalg.inv(G[parent[b]]) if parent[b] else G[b] for b, _ in bones} for _, G in frames]
    write_loop(os.path.join(src, "Bob_Idle.x"), dst, name, [round(ms * RATE / 1000) for ms, _ in frames],
               {b: [quat(L[b][:3, :3]) for L in local] for b, _ in bones}, {"Bip01": [L["Bip01"][3, :3] for L in local]})


def node_xml(name, clip, blend, hand=None, own=False):
    """hand＝哪隻手，不寫的是 PeekWait：一根骨頭也不套，看到的是底下走路、站著的動作。不能省：沒有符合的節點，引擎改播舉手投降
    （actions/default-fallback.xml）。own＝自己這邊那支：播到哪由變數決定。引擎先試條件多的（AnimState.java:40-55、AnimNode.java:358-370）"""
    condition = lambda name, kind, value: ["\t<m_Conditions>", f"\t\t<m_Name>{name}</m_Name>", f"\t\t<m_Type>{kind}</m_Type>", f"\t\t<m_Value>{value}</m_Value>", "\t</m_Conditions>"]
    return "\n".join([
        '<?xml version="1.0" encoding="utf-8"?>', "<!-- scripts/peek_anim.py -->", "<animNode>",
        f"\t<m_Name>{name}</m_Name>", f"\t<m_AnimName>{clip}</m_AnimName>",
        f"\t<m_BlendTime>{blend}</m_BlendTime>", "\t<m_SpeedScale>1.00</m_SpeedScale>", "\t<m_SyncTrackingEnabled>false</m_SyncTrackingEnabled>",
        *(["\t<m_Looped>false</m_Looped>", f"\t<m_TrackTimeToVariable>{NODE}At</m_TrackTimeToVariable>"] if own else []),
        *condition("PerformingAction", "STRING", NODE), *(condition(NODE + "Hand", "STRING", hand) if hand else []), *(condition(NODE + "Here", "BOOL", "true") if own else []),
        # 不寫的話只套到上背和手臂，而且只有一半（AnimNode.java:249-254）：人站得直直的
        *(f"\t<m_SubStateBoneWeights>\n\t\t<boneName>{bone}</boneName>\n\t\t<weight>{weight}</weight>\n\t</m_SubStateBoneWeights>"
          for bone, weight in ([("Dummy01", "1.00"), ("Translation_Data", "1.00")] if hand else [("Bip01_Prop2", "0.00")])),
        "</animNode>", ""])


def write(src, media):
    """寫動畫和節點；回傳寫了哪些檔"""
    anim = read_anim(os.path.join(src, "Bob_Idle.x"))
    bones, idle = anim[0], pose(anim, 0)
    xs, xmls = os.path.join(media, "anims_X", "Bob"), os.path.join(media, "AnimSets", "player", "actions")
    for path in (xs, xmls):
        os.makedirs(path, exist_ok=True)
    held, done = REACH + LIFT, [os.path.join(xmls, NODE + "Wait.xml")]
    with open(done[0], "w", encoding="utf-8", newline="\n") as f:
        f.write(node_xml(NODE + "Wait", "Bob_Idle", 0.15))
    look = [held + LOOK * k / 16 for k in range(17)]
    move = [REACH * k / 6 for k in range(1, 6)] + [REACH + LIFT * k / 6 for k in range(6)]
    for side in ("", "Left"):
        keys = {ms: at(bones, idle, side != "", ms) for ms in move + look}
        check("左手" if side else "右手", list(keys.values()))
        lift = [(0, idle), *((ms, G) for ms, (_, G) in keys.items()), (TOTAL, keys[look[-1]][1])]
        for own, clip, blend, frames in ((True, "Lift", 0.15, lift), (False, "Loop", 0.45, [(ms - held, keys[ms][1]) for ms in look])):
            name, node = NODE + clip + side, NODE + ("Lift" if own else "") + side
            done += [os.path.join(xs, name + ".x"), os.path.join(xmls, node + ".xml")]
            write_clip(src, done[-2], name, bones, frames)
            with open(done[-1], "w", encoding="utf-8", newline="\n") as f:
                f.write(node_xml(node, name, blend, "left" if side else "right", own))
    return done


KEY = re.compile(r"(?<=;[34];)[-\d.,]+(?=;;)")   # 一個影格的旋轉（4 個數）或位置、大小（3 個數）


def same(a, b):
    """比數值，不比文字：換一顆 CPU 算，最後一位會差一點，剛好轉 180 度的骨頭四個數會整組正負相反，姿勢都一樣"""
    if a is None or b is None or KEY.sub("", a) != KEY.sub("", b):
        return False
    keys = lambda text: [np.array(k.split(","), dtype=float) for k in KEY.findall(text)]
    return all(abs(p - q).max() < 1e-5 or len(p) == 4 and abs(p + q).max() < 1e-5 for p, q in zip(keys(a), keys(b)))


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
        text = lambda path: open(path, encoding="latin-1").read() if os.path.exists(path) else None
        stale = [f for f in write(args.src, d) if not same(text(f), text(os.path.join(MEDIA, os.path.relpath(f, d))))]
    print("和重新產生的不一樣，重跑一次：" + "、".join(map(os.path.basename, stale)) if stale else "動畫和節點都是最新的")
    sys.exit(1 if stale else 0)
