#!/usr/bin/env python3
# Both sides of each vehicle, square on, with its lettering: the contact sheet to look at
# after changing a livery (lua/bmx/cl_livery.lua) or a decal. No perspective, no shadows,
# so it takes seconds, not minutes, and a word on the frame can be read and measured.
#
#   python3 tools/bike/sides.py out.png road.txt fixie.txt ...     exports of export.lua
#       width=900      one view's width in pixels
#       paint=Blue     a BMX.Palette colour
#       box=-10,0,20,30     only this part: x and z from the axles' middle, in units
#       front=1        a third view, from the front (number plates)
#
# It also prints the shape of every region of every sheet as it lies on the vehicle, how
# many times longer than tall: the number cl_livery.lua draws each graphic with.
import sys, os
import numpy as np
from PIL import Image, ImageDraw
import showcase as S

SS = 2


def view(mdl, P, N, M, paint, d, width, box):
    """One view along -d (d points at the camera), orthographic."""
    right = np.cross(-d, [0, 0, 1.0])
    right /= np.linalg.norm(right)
    up = np.array([0, 0, 1.0])
    q = np.stack([P @ right, P @ up], -1)
    lo, hi = q.min(0) - 1.0, q.max(0) + 1.0
    if box is not None and abs(d[1]) > 0.5:
        xs = sorted([box[0] * right[0], box[2] * right[0]])
        lo, hi = np.array([xs[0], box[1]]), np.array([xs[1], box[3]])
    k = width * SS / (hi[0] - lo[0])
    w, h = width * SS, int(round((hi[1] - lo[1]) * k))
    mid = right * (lo[0] + hi[0]) / 2 + up * (lo[1] + hi[1]) / 2
    cam = dict(eye=mid + d * 200, fwd=-d, right=right, up=up, w=w, h=h, ortho=k)
    names, mats = list(S.MAT), dict(S.MAT)
    mats["paint"] = (S.paint_rgb(paint),) + S.MAT["paint"][1:]
    for role, sheet in mdl["sheets"].items():
        mats[role] = S.MAT[role] + (S.lettering.draw(sheet),)
    T, TN, TUV = P.reshape(-1, 3, 3), N.reshape(-1, 3, 3), mdl["UV"].reshape(-1, 3, 2)
    TM = np.array([names.index(x) for x in M[::3]])
    # only what can be seen: facing this way, and inside the picture
    x, y = T @ right, T @ up
    seen = ((TN.sum(1) @ d) > -1e-6) & (x.max(1) > lo[0]) & (x.min(1) < hi[0]) & (y.max(1) > lo[1]) & (y.min(1) < hi[1])
    T, TN, TUV, TM = T[seen], TN[seen], TUV[seen], TM[seen]
    solid = np.nonzero(~np.isin(TM, [names.index(k) for k in S.INK]))[0]
    zb, ib, bw = S.raster(T[solid], cam, budget=400000)       # (small batches: little memory)
    ib[ib >= 0] = solid[ib[ib >= 0]]
    ink = S.ink_over(T, TN, TM, TUV, names, mats, cam, zb, ib, bw)
    hit = ib >= 0
    t = ib[hit]
    n = (TN[t] * bw[hit][..., None]).sum(1)
    n /= np.linalg.norm(n, axis=1, keepdims=True) + 1e-9
    n[(n * d).sum(1) < 0] *= -1
    base = np.array([mats[k][0] for k in names])[TM[t]]
    c = ink[hit]
    on = ~np.isnan(c[:, 0])
    base[on] = c[on]
    light = d + np.array([0, 0, 0.9])
    light /= np.linalg.norm(light)
    img = np.full((h, w, 3), 0.80)
    img[hit] = base * (0.35 + 0.75 * np.clip((n * light).sum(1), 0, 1))[:, None] + 0.04
    im = Image.fromarray((np.clip(img, 0, 1) ** (1 / 1.3) * 255).astype(np.uint8))
    return im.resize((w // SS, h // SS), Image.LANCZOS)


def shapes(mdl):
    """{(role, region number): how many times longer than tall it is on the vehicle}."""
    out = {}
    for g, mat, arr in mdl["buckets"]:
        if arr.shape[1] != 8 or mat not in mdl["sheets"]:
            continue
        sh = mdl["sheets"][mat]
        P, uv = arr[:, :3].reshape(-1, 3, 3), arr[:, 6:].reshape(-1, 3, 2) * [sh["w"], sh["h"]]
        c = uv.mean(1)
        for i, ((x, y, w, h), vw, vh, ops) in enumerate(sh["regions"]):
            q = (c[:, 0] > x) & (c[:, 0] < x + w) & (c[:, 1] > y) & (c[:, 1] < y + h)
            if not q.any():
                continue
            # units a pixel, along u and along v, over the patch's triangles
            e1, e2 = P[q, 1] - P[q, 0], P[q, 2] - P[q, 0]
            f1, f2 = uv[q, 1] - uv[q, 0], uv[q, 2] - uv[q, 0]
            det = f1[:, 0] * f2[:, 1] - f1[:, 1] * f2[:, 0]
            ok = np.abs(det) > 1e-9
            du = (e1 * f2[:, 1:2] - e2 * f1[:, 1:2])[ok] / det[ok, None]
            dv = (e2 * f1[:, 0:1] - e1 * f2[:, 0:1])[ok] / det[ok, None]
            out[(mat, g, i)] = (np.median(np.linalg.norm(du, axis=1)) * w, np.median(np.linalg.norm(dv, axis=1)) * h, vw / vh)
    return out


def main():
    out, files, opt = sys.argv[1], [], dict(width="900", paint="Blue", box="", front="")
    for a in sys.argv[2:]:
        k, eq, v = a.partition("=")
        if eq:
            opt[k] = v
        else:
            files.append(a)
    box = [float(x) for x in opt["box"].split(",")] if opt["box"] else None
    rows = []
    for f in files:
        mdl = S.load(f)
        P, N, M, shift = S.pose(mdl, 0, 0)
        P = P + shift
        name = os.path.splitext(os.path.basename(f))[0]
        for (mat, g, i), (a, b, vs) in shapes(mdl).items():
            print("%-10s %-8s %-7s region %d: %.2f x %.2f u, %.2f times longer than tall (drawn at %.2f)"
                  % (name, mat, g, i, a, b, a / b, vs))
        dirs = [np.array([0, -1.0, 0]), np.array([0, 1.0, 0])] + ([np.array([1.0, 0, 0])] if opt["front"] else [])
        ims = [view(mdl, P, N, M, opt["paint"], d, int(opt["width"]), box) for d in dirs]
        row = Image.new("RGB", (sum(i.width for i in ims), max(i.height for i in ims)), (205, 205, 205))
        x = 0
        for i in ims:
            row.paste(i, (x, 0))
            x += i.width
        ImageDraw.Draw(row).text((8, 6), name + ": right side, left side", fill=(20, 20, 20), font=S.font(16))
        rows.append(row)
    sheet = Image.new("RGB", (max(r.width for r in rows), sum(r.height for r in rows)), (205, 205, 205))
    y = 0
    for r in rows:
        sheet.paste(r, (0, y))
        y += r.height
    sheet.save(out)
    print("wrote", out)


if __name__ == "__main__":
    main()
