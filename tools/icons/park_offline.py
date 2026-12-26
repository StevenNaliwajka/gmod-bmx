"""Shoot the park pieces' spawn-menu pictures without the game.

    lua5.1 tools/icons/park_offline.lua > park.txt
    python3 tools/icons/park_offline.py park.txt RAW_DIR
    python3 tools/icons/compose.py RAW_DIR [OUT_DIR]

A park piece is drawn in game with no lighting and no texture: flat triangles in the
colours lua bakes into them (cl_park.lua). So the same triangles through the studio's
camera (studio_cl.lua: 30 degrees, from PARKDIR, set by the group's box) are the same
picture, and this writes the pairs the studio does, <class>_k.png on black and
<class>_w.png on white. Vehicles have materials and light: they still need the studio.

Needs numpy and Pillow. Build-time only.
"""
import sys, math, pathlib
import numpy as np
from PIL import Image

SRC, OUT = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
OUT.mkdir(parents=True, exist_ok=True)
SZ, SS, FOV = 512, 2, 30
PARKDIR = np.array([-0.85, -0.7, 0.75])


def camera(lo, hi):
    """studio_cl.lua's camFor."""
    d = PARKDIR / np.linalg.norm(PARKDIR)
    eye = (lo + hi) / 2 + d * (np.linalg.norm(hi - lo) / 2 / math.sin(math.radians(FOV / 2)) * 1.02)
    right = np.cross(-d, [0, 0, 1.0])
    right /= np.linalg.norm(right)
    return eye, right, np.cross(right, -d), -d


def shoot(P, C, cam):
    n = SZ * SS
    eye, right, up, fwd = cam
    rel = P - eye
    z = rel @ fwd
    f = n / 2 / math.tan(math.radians(FOV / 2))
    X, Y = (n / 2 + rel @ right * f / z).reshape(-1, 3), (n / 2 - rel @ up * f / z).reshape(-1, 3)
    iz = (1 / z).reshape(-1, 3)
    depth, img, hit = np.zeros((n, n)), np.zeros((n, n, 3)), np.zeros((n, n), bool)
    for t in range(len(X)):
        x, y = X[t], Y[t]
        x0, x1 = max(0, int(x.min())), min(n, int(x.max()) + 2)
        y0, y1 = max(0, int(y.min())), min(n, int(y.max()) + 2)
        area = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0])
        if x0 >= x1 or y0 >= y1 or abs(area) < 1e-9:
            continue
        # each corner's weight, and 1/depth, runs straight across the screen: a row plus a column
        gx, gy = np.arange(x0, x1) + 0.5, (np.arange(y0, y1) + 0.5)[:, None]
        on, qx, qy = True, 0.0, 0.0
        for i in range(3):
            j, k = (i + 1) % 3, (i + 2) % 3
            ax, ay = (y[j] - y[k]) / area, (x[k] - x[j]) / area
            wx, wy = ax * (gx - x[j]), ay * (gy - y[j])
            on = on & (wx + wy >= 0)
            qx, qy = qx + wx * iz[t, i], qy + wy * iz[t, i]
        q = qx + qy
        win = depth[y0:y1, x0:x1]
        on &= q >= win
        win[on] = q[on]
        img[y0:y1, x0:x1][on] = C[t * 3]
        hit[y0:y1, x0:x1][on] = True
    return img, hit


boxes, count = {}, 0
with open(SRC) as fh:
    for line in fh:
        w = line.split()
        if w[0] == "G":
            v = np.array([float(x) for x in w[2:8]])
            boxes[w[1]] = camera(v[:3], v[3:])
        elif w[0] == "P":
            rows = np.array([next(fh).split() for _ in range(int(w[3]))], dtype=float)
            img, hit = shoot(rows[:, :3], rows[:, 3:], boxes[w[2]])
            for tag, bg in (("k", 0), ("w", 255)):
                full = np.where(hit[..., None], img, bg).astype(np.uint8)
                Image.fromarray(full).resize((SZ, SZ), Image.BOX).save(OUT / f"{w[1]}_{tag}.png")
            count += 1
print(count, "classes ->", OUT)
