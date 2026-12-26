#!/usr/bin/env python3
# Draw tools/bike/export_effects.lua's scenes as one sheet: the tyre marks and the
# particles, in perspective on a flat floor, wheels as black discs for the scale.
#   python3 tools/bike/effects_sheet.py effects.txt out.png
# The floor, the soft round dust sprite and the light are stand-ins: this shows where
# things are, how wide, how many and how strong, not what the engine's sprites look like.
# Needs numpy and Pillow.
import sys, math
import numpy as np
from PIL import Image, ImageDraw

W, H, SS = 640, 400, 2


def scenes(path):
    out = []
    for line in open(path):
        f = line.split()
        if f[0] == "S":
            out.append({"name": f[1], "ground": [int(v) for v in f[2:5]], "cam": [float(v) for v in f[5:11]],
                        "Q": [], "P": [], "W": []})
        else:
            out[-1][f[0]].append([float(v) for v in f[1:]])
    return out


def camera(c):
    eye, at = np.array(c[:3]), np.array(c[3:])
    f = at - eye
    f /= np.linalg.norm(f)
    r = np.cross(f, [0, 1, 0] if abs(f[2]) > 0.98 else [0, 0, 1])
    r /= np.linalg.norm(r)
    u = np.cross(r, f)
    k = W * SS / 2 / math.tan(math.radians(35))

    def project(p):
        d = np.asarray(p, float) - eye
        z = max(d @ f, 1.0)
        return W * SS / 2 + d @ r / z * k, H * SS / 2 - d @ u / z * k, k / z
    return project


def over(img, layer):
    img.alpha_composite(layer)


def draw(s):
    rng = np.random.default_rng(1)
    base = np.array(s["ground"], float) + rng.normal(0, 5, (H * SS, W * SS, 1))
    img = Image.fromarray(np.clip(base, 0, 255).astype("uint8"), "RGB").convert("RGBA")
    proj = camera(s["cam"])
    layer = Image.new("RGBA", img.size)
    d = ImageDraw.Draw(layer)
    for q in s["Q"]:
        pts = [proj(q[i:i + 3])[:2] for i in (0, 4, 8, 12)]
        alpha = int((q[3] + q[7] + q[11] + q[15]) / 4)
        d.polygon(pts, fill=(int(q[16]), int(q[17]), int(q[18]), alpha))
    over(img, layer)
    layer = Image.new("RGBA", img.size)
    d = ImageDraw.Draw(layer)
    for x, y, z, r, yaw in s["W"]:
        c, sn = math.cos(math.radians(yaw)), math.sin(math.radians(yaw))
        ring = [proj((x + c * r * math.cos(a), y + sn * r * math.cos(a), r + r * math.sin(a)))[:2]
                for a in np.linspace(0, 2 * math.pi, 40)]
        d.line(ring, fill=(15, 15, 17, 255), width=2 * SS)
    over(img, layer)
    for x, y, z, size, alpha, r, g, b, length in s["P"]:
        px, py, k = proj((x, y, z))
        R = max(int(size * k), 1)
        if length:
            ImageDraw.Draw(img).line([px, py, px + 3 * SS, py - length * k], fill=(int(r), int(g), int(b), 255), width=max(1, R // 2))
            continue
        yy, xx = np.mgrid[-R:R + 1, -R:R + 1] / R
        soft = np.clip(1 - np.hypot(xx, yy), 0, 1) if size > 1.6 else (np.hypot(xx, yy) <= 1).astype(float)
        a = np.zeros((2 * R + 1, 2 * R + 1, 4), "uint8")
        a[..., 0], a[..., 1], a[..., 2] = r, g, b
        a[..., 3] = soft * alpha
        x0, y0 = int(px) - R, int(py) - R
        cx, cy = max(-x0, 0), max(-y0, 0)
        if x0 < img.width and y0 < img.height and cx <= 2 * R and cy <= 2 * R:
            img.alpha_composite(Image.fromarray(a[cy:, cx:].copy(), "RGBA"), (max(x0, 0), max(y0, 0)))
    ImageDraw.Draw(img).text((10 * SS, 8 * SS), s["name"], fill=(255, 255, 255, 255), stroke_width=2, stroke_fill=(0, 0, 0, 255), font_size=16 * SS)
    return img.convert("RGB").resize((W, H), Image.LANCZOS)


def main():
    all_ = [draw(s) for s in scenes(sys.argv[1])]
    cols = 2
    rows = (len(all_) + cols - 1) // cols
    sheet = Image.new("RGB", (W * cols, H * rows))
    for i, im in enumerate(all_):
        sheet.paste(im, (i % cols * W, i // cols * H))
    sheet.save(sys.argv[2])


main()
