#!/usr/bin/env python3
"""Paint the HUD to pictures without a game: the real client files' own draw calls.

    tools/hud/render.py [-o DIR] [--size 1280x720 --size 1920x1080] [SCENE ...]

dump.lua boots the client in the test shim and records one frame of the HUD
(surface.DrawPoly, DrawRect, draw.RoundedBox, draw.SimpleText with their places,
colours and fonts); this paints that list with Pillow over a plain daylight scene, so
the readability over something bright can be judged too.

Scenes: guide:<vehicle id>[:page]   the controls and trick guide (cl_tricks.lua)
        start open clock landed bailed   the trick and combo strip (cl_trickhud.lua)
        glyphs                           its glyphs, big (use --size 1280x200)

The letters are Liberation Sans, whose widths the layout was given (tests/lib/hud.lua);
the game draws Roboto, a little narrower. Nothing here ships.
"""
import argparse
import json
import os
import shutil
import subprocess

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = "/usr/share/fonts/truetype/liberation/LiberationSans-"
AA = 2          # painted at twice the size and scaled down, for the slanted edges
SCENES = ["guide:stock", "guide:skateboard", "guide:skateboard:2", "guide:penny",
          "start", "open", "clock", "landed", "bailed"]


def dump(scene, w, h):
    lua = shutil.which("bmx-luajit") or shutil.which("luajit") or shutil.which("lua5.1")
    out = subprocess.run([lua, os.path.join(HERE, "dump.lua"), scene, str(w), str(h)],
                         capture_output=True, text=True, check=False)
    if out.returncode:
        raise SystemExit(out.stderr)
    return json.loads(out.stdout.splitlines()[-1])


def backdrop(w, h):
    """A bright sky over pale concrete: the hardest thing to read a HUD on."""
    im = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(im)
    for y in range(h):
        t = y / h
        d.line([(0, y), (w, y)], fill=(int(120 + 110 * t), int(170 + 60 * t), 235) if t < 0.5
               else (int(205 - 60 * (t - 0.5)), int(200 - 60 * (t - 0.5)), int(190 - 60 * (t - 0.5))))
    return im


def paint(data):
    w, h = data["w"], data["h"]
    w, h = int(w), int(h)
    im = backdrop(w * AA, h * AA).convert("RGBA")
    cache = {}
    for c in data.get("calls") or []:
        col = tuple(int(max(0, min(255, v))) for v in c.get("col", (255, 255, 255, 255)))
        if col[3] == 0:
            continue
        # Only the piece of the picture a call touches is composited: a whole layer for each
        # of a hundred calls took a minute.
        if c["op"] == "poly":
            pts = [(x * AA, y * AA) for x, y in c["v"]]
            box = [min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts)]
        else:
            box = [c["x"] * AA, c["y"] * AA, (c["x"] + c["w"]) * AA, (c["y"] + c["h"]) * AA]
        if box[2] <= box[0] or box[3] <= box[1]:
            continue
        ox, oy = int(box[0]) - 4, int(box[1]) - 4
        lay = Image.new("RGBA", (int(box[2]) - ox + 8, int(box[3]) - oy + 8), (0, 0, 0, 0))
        d = ImageDraw.Draw(lay)
        if c["op"] == "poly":
            d.polygon([(x - ox, y - oy) for x, y in pts], fill=col)
        elif c["op"] in ("rect", "box"):
            d.rounded_rectangle([box[0] - ox, box[1] - oy, box[2] - ox - 1, box[3] - oy - 1],
                                radius=c.get("r", 0) * AA, fill=col)
        else:
            spec = data["fonts"].get(c["font"], {"size": 13, "weight": 500})
            key = (spec["size"], spec.get("weight", 500) >= 600)
            if key not in cache:
                cache[key] = ImageFont.truetype(FONTS + ("Bold" if key[1] else "Regular") + ".ttf",
                                                max(4, round(key[0] / 1.17 * AA)))
            d.text((box[0] - ox, box[1] - oy), c["text"], font=cache[key], fill=col)
        whole = Image.new("RGBA", lay.size, (0, 0, 0, 0))
        whole.paste(im.crop((ox, oy, ox + lay.width, oy + lay.height)))
        whole.alpha_composite(lay)
        im.paste(whole, (ox, oy))
    return im.convert("RGB").resize((w, h), Image.LANCZOS)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-o", "--out", default="/tmp/bmx-hud")
    ap.add_argument("--size", action="append")
    ap.add_argument("scenes", nargs="*")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for size in a.size or ["1280x720", "1920x1080"]:
        w, h = map(int, size.split("x"))
        for scene in a.scenes or SCENES:
            p = os.path.join(a.out, f"{scene.replace(':', '-')}-{size}.png")
            paint(dump(scene, w, h)).save(p)
            print("wrote", p)


if __name__ == "__main__":
    main()
