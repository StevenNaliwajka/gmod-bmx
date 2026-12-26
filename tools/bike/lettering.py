#!/usr/bin/env python3
# The bikes' lettering without the game: draws the sheets an export carries (the T, R, P
# and W lines tools/bike/export.lua writes from lua/bmx/cl_livery.lua) into pictures, the
# way cl_bikemesh.lua draws them into render targets. showcase.py, sides.py and preview.py
# put them on the model with the vertices' own u and v, so a render shows what is written,
# where, and whether it reads the right way round.
#
#   python3 tools/bike/lettering.py road.txt out.png      the two sheets, on a frame colour
#
# The game's font (Coolvetica) is not here, so a plain sans stands in: what a picture proves
# is the words, their place and their direction. The letters' own shapes and spacing are
# what the one look in game is for. (Words wider than their box are squeezed to it in both.)
import sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

FACES = {
    (True, False): ["/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
                    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"],
    (True, True): ["/usr/share/fonts/truetype/liberation/LiberationSans-BoldItalic.ttf",
                   "/usr/share/fonts/truetype/dejavu/DejaVuSans-BoldOblique.ttf"],
}
FACES[(False, False)], FACES[(False, True)] = FACES[(True, False)], FACES[(True, True)]
SS = 2                                           # drawn this much bigger, then shrunk


def face(height, weight, italic):
    """A font whose line is `height` pixels tall, which is how the game sizes one."""
    for path in FACES[(weight >= 600, bool(italic))]:
        try:
            f = ImageFont.truetype(path, 100)
            asc, desc = f.getmetrics()
            return ImageFont.truetype(path, max(4, round(100 * height / (asc + desc))))
        except OSError:
            continue
    return ImageFont.load_default()


def read(lines):
    """{role: {"w", "h", "regions": [(rect, vw, vh, ops)]}} from an export's lines."""
    out, sheet, region = {}, None, None
    for l in lines:
        tag = l[:2]
        if tag == "T ":
            _, role, w, h = l.split()
            sheet = out[role] = dict(w=int(w), h=int(h), regions=[])
        elif sheet is None:
            continue
        elif tag == "R ":
            q = [float(x) for x in l.split()[1:]]
            region = (q[:4], q[4], q[5], [])
            sheet["regions"].append(region)
        elif tag == "P ":
            q = [float(x) for x in l.split()[1:]]
            region[3].append(("P", tuple(int(c) for c in q[:3]), q[3:]))
        elif tag == "W ":
            q = l.split(" ", 15)
            region[3].append(("W", tuple(int(c) for c in q[1:4]), [float(x) for x in q[4:12]],
                              tuple(int(c) for c in q[12:15]), q[15]))
    return out


def draw(sheet):
    """The sheet as an (h, w, 4) array, 0..1, alpha 0 where nothing is drawn."""
    im = Image.new("RGBA", (sheet["w"] * SS, sheet["h"] * SS), (0, 0, 0, 0))
    for (x, y, w, h), vw, vh, ops in sheet["regions"]:
        # in the region's own units, then stretched onto its rectangle as the game does
        art = Image.new("RGBA", (max(1, round(vw * SS)), max(1, round(vh * SS))), (0, 0, 0, 0))
        d = ImageDraw.Draw(art)
        for op in ops:
            if op[0] == "P":
                d.polygon([(op[2][i] * SS, op[2][i + 1] * SS) for i in range(0, len(op[2]), 2)], fill=op[1] + (255,))
                continue
            _, colour, (size, weight, italic, tx, ty, maxw, align, outline), edge, words = op
            f = face(size * SS, weight, italic)
            o = round(outline * SS)
            asc, desc = f.getmetrics()
            tw = max(1, round(f.getlength(words)))
            pad = o + round(size * SS * 0.2)     # an italic letter leans past its own width
            word = Image.new("RGBA", (tw + 2 * pad, asc + desc + 2 * o), (0, 0, 0, 0))
            ImageDraw.Draw(word).text((pad, o), words, font=f, fill=colour + (255,), stroke_width=o, stroke_fill=edge + (255,))
            s = min(1.0, maxw * SS / tw)
            if s < 1:
                word = word.resize((max(1, round(word.width * s)), word.height), Image.LANCZOS)
            left = tx * SS - pad * s - (tw * s / 2 if align == 1 else 0)
            art.alpha_composite(word, (max(0, round(left)), max(0, round(ty * SS - word.height / 2))),
                                (max(0, -round(left)), max(0, -round(ty * SS - word.height / 2))))
        art = art.resize((round(w * SS), round(h * SS)), Image.LANCZOS)
        im.alpha_composite(art, (round(x * SS), round(y * SS)))
    return np.asarray(im.resize((sheet["w"], sheet["h"]), Image.LANCZOS), float) / 255


def sample(tex, uv):
    """(colour, whether there is any ink) at each u, v. No mirror, no wrap: as laid out."""
    h, w = tex.shape[:2]
    xi = np.clip((uv[:, 0] * w).astype(int), 0, w - 1)
    yi = np.clip((uv[:, 1] * h).astype(int), 0, h - 1)
    px = tex[yi, xi]
    return px[:, :3], px[:, 3] >= 0.5


if __name__ == "__main__":
    sheets = read(open(sys.argv[1]).read().split("\n"))
    pics = []
    for role in ("decal", "tyretext"):
        t = draw(sheets[role])
        back = np.array([0.15, 0.35, 0.75]) if role == "decal" else np.array([0.5, 0.36, 0.2])
        a = t[..., 3:]
        pics.append(Image.fromarray(((t[..., :3] * a + back * (1 - a)) * 255).astype(np.uint8)))
    im = Image.new("RGB", (max(p.width for p in pics), sum(p.height + 8 for p in pics)), (30, 30, 30))
    y = 0
    for p in pics:
        im.paste(p, (0, y))
        y += p.height + 8
    im.save(sys.argv[2])
    print("wrote", sys.argv[2])
