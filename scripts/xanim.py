"""DirectX .x animation text files (PZ characters): the keys, the pose at a tick, turning bones, and writing a copy of
an animation with new keys (numpy only). Copied from MinidoracatMiniMapWatchFor42 scripts/xanim.py and cut down to what
scripts/peek_anim.py needs; write_loop is new."""
import re
import numpy as np

NUM = re.compile(r"-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?")


def read_anim(path):
    t = open(path, encoding="latin-1").read()
    a = re.search(r"\nAnimationSet \w+", t).start()
    frames = [(m[2], len(m[1])) for m in re.finditer(r"\n( *)Frame (\w+)", t[:a])]
    bones = [(b, next((frames[j][0] for j in range(i - 1, -1, -1) if frames[j][1] < d), None)) for i, (b, d) in enumerate(frames)]
    keys = {}
    for m in re.finditer(r"Animation\s*\{\s*\{\s*(\w+)\s*\}((?:\s*AnimationKey \w \{[^}]*\})+)", t[a:]):
        keys[m[1]] = {}
        for k in re.finditer(r"AnimationKey (\w) \{([^}]*)\}", m[2]):
            n = np.array(NUM.findall(k[2]), float)
            arr = n[2:].reshape(int(n[1]), -1)
            keys[m[1]][k[1]] = (arr[:, 0], arr[:, 2:])
    return bones, keys


def pose(anim, tick=0):
    """{bone: model matrix} (row vectors, the space of the SkinWeights inverse bind matrices)"""
    bones, keys = anim
    G = {}
    for b, parent in bones:
        L = np.eye(4)
        if b in keys:
            q, s, p = (np.array([np.interp(tick, keys[b][c][0], keys[b][c][1][:, i]) for i in range(keys[b][c][1].shape[1])])
                       for c in "RST")
            w, x, y, z = q / np.linalg.norm(q)
            L[:3, :3] = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                                  [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                                  [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]]) * s[:, None]
            L[3, :3] = p
        G[b] = L @ G[parent] if parent else L
    return G


def quat(m):
    """3x3 rotation (pose()'s layout) -> unit quaternion (w, x, y, z)"""
    t = np.trace(m)
    if t > 0:
        s = np.sqrt(t + 1) * 2
        q = [s / 4, (m[2, 1] - m[1, 2]) / s, (m[0, 2] - m[2, 0]) / s, (m[1, 0] - m[0, 1]) / s]
    else:
        i = int(np.argmax(np.diag(m)))
        j, k = (i + 1) % 3, (i + 2) % 3
        s = np.sqrt(1 + m[i, i] - m[j, j] - m[k, k]) * 2
        q = [0.0] * 4
        q[0], q[1 + i], q[1 + j], q[1 + k] = (m[k, j] - m[j, k]) / s, s / 4, (m[j, i] + m[i, j]) / s, (m[k, i] + m[i, k]) / s
    q = np.array(q)
    return q / np.linalg.norm(q) * (1 if q[0] >= 0 else -1)


def turn_matrix(axis, deg):
    """3x3 right-handed turn about `axis`, for row vectors (v' = v M)"""
    k = np.asarray(axis, float)
    k = k / np.linalg.norm(k)
    K = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]])
    return (np.eye(3) + np.sin(np.radians(deg)) * K + (1 - np.cos(np.radians(deg))) * K @ K).T


def articulate(bones, G, edits):
    """pose() matrices with rigid model-space turns: `edits` [(bone, deg, axis)], in order, each turns the bone and
    everything under it about the model-space `axis` through the bone's joint, right-handed"""
    parent, G = dict(bones), dict(G)
    for bone, deg, axis in edits:
        p = G[bone][3, :3].copy()
        M = np.eye(4)
        M[:3, :3] = turn_matrix(axis, deg)
        M[3, :3] = p - p @ M[:3, :3]                      # turn about p
        for b, _ in bones:
            a = b
            while a and a != bone:
                a = parent[a]
            if a:
                G[b] = G[b] @ M
    return G


def write_loop(src, dst, name, ticks, rot, pos):
    """copy the animation .x `src` to `dst` as the clip `name` with new keys at `ticks` on every bone: rotations `rot`
    ({bone: [(w, x, y, z) per tick]}), positions `pos` ({bone: [(x, y, z) per tick]}); what is not listed (scales, the
    other positions) holds the source's first key"""
    t = open(src, encoding="latin-1", newline="").read()
    start = re.search(r"\nAnimationSet \w+ \{", t)
    head, t = t[:start.start()], re.sub(r"\nAnimationSet \w+ \{", f"\nAnimationSet {name} {{", t[start.start():], count=1)
    nl = "\r\n" if "\r\n" in t else "\n"

    def block(m):
        bone, body = m[1], m[0]

        def keys(k):
            kind, n = k[1], {"R": 4, "S": 3, "T": 3}[k[1]]
            table = {"R": rot, "T": pos}.get(kind, {})
            if bone in table:
                at, vs = ticks, table[bone]
            else:
                first = NUM.findall(k[2])[4:4 + n]
                at, vs = (ticks[0], ticks[-1]), ([float(v) for v in first],) * 2
            rows = ("," + nl).join(f"   {tick};{n};" + ",".join(f"{v:.6f}" for v in q) + ";;" for tick, q in zip(at, vs))
            return f"AnimationKey {kind} {{{nl}   {'RST'.index(kind)};{nl}   {len(at)};{nl}{rows};{nl}  }}"
        return re.sub(r"AnimationKey (\w) \{([^}]*)\}", keys, body)
    t = re.sub(r"Animation\s*\{\s*\{\s*(\w+)\s*\}(?:\s*AnimationKey \w \{[^}]*\})+", block, t)
    open(dst, "w", encoding="latin-1", newline="").write(head + t)
