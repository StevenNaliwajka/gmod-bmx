"""Shoot a vehicle's spawn-menu picture without the game, until it can be shot in it.

    lua5.1 tools/bike/export.lua kind=trail > trail.txt
    python3 tools/icons/vehicle_offline.py trail.txt bmx_trail Green RAW_DIR
    python3 tools/icons/compose.py RAW_DIR [OUT_DIR]

The built model (tools/bike/export.lua) from the studio's own direction (studio_cl.lua:
VEHDIR, 30 degrees), in the paint it is registered with (a BMX.Palette name), shaded by
the gallery's renderer (tools/bike/showcase.py), written as the pair the studio writes:
<class>_k.png on black and <class>_w.png on white. The shape is the game's; the light is
only like it, so list the class in pending.txt until it is shot.

Needs numpy and Pillow. Build-time only.
"""
import sys, math, os, pathlib
import numpy as np
from PIL import Image

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "bike"))
import showcase as S

SRC, CLS, PAINT, OUT = sys.argv[1], sys.argv[2], sys.argv[3], pathlib.Path(sys.argv[4])
OUT.mkdir(parents=True, exist_ok=True)
SZ, SS, FOV = 512, 2, 30
VEHDIR = (0.42, -1.0, 0.32)
az = math.degrees(math.atan2(VEHDIR[1], VEHDIR[0]))
el = math.degrees(math.atan2(VEHDIR[2], math.hypot(VEHDIR[0], VEHDIR[1])))

n = SZ * SS
sun = np.array([0.45, -0.62, 0.72])
sun /= np.linalg.norm(sun)
spec = {"models": [{"file": os.path.abspath(SRC), "paint": PAINT, "steer": 0, "crank": 0}]}
T, TN, TM, TUV, names, mats, items = S.build_scene(spec, "/", {})
P = items[0]["P"]
lo, hi = P.min(0), P.max(0)
centre = (lo + hi) / 2
reach = max(hi[0] - lo[0], hi[1] - lo[1]) / 2 + 10
cam = S.look(centre, az, el, S.fit_camera(P[::5], centre, az, el, n, n, FOV, 0.96), n, n, FOV)
gb = S.gbuffer(T, TN, TM, TUV, names, mats, cam, sun, reach, centre)
img = S.shade(gb, names, mats, cam, sun, centre, reach) * 255
item = np.zeros((n, n), bool)
item[gb["hit"]] = gb["mid"] >= 0                       # (the rest of what was hit is the floor)
for tag, bg in (("k", 0), ("w", 255)):
    full = np.where(item[..., None], img, bg).astype(np.uint8)
    Image.fromarray(full).resize((SZ, SZ), Image.BOX).save(OUT / f"{CLS}_{tag}.png")
print(CLS, "->", OUT)
