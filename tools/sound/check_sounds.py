#!/usr/bin/env python3
"""Check the WAVs by numbers, and draw them.

    python3 tools/sound/check_sounds.py [dir] [--sheet out.png] [names...]

`dir` is sound/bmx/ unless given; `names` are the starts of file names. For each file:
peak, offset, loudness (A-weighted, over the loudest 50 ms for a one-shot, over the
whole of a loop), brightness (spectral centroid), how it begins and ends, and for a
loop the step from the last sample to the first against the largest step inside it.
Exits 1 when a file is clipped, has an offset, or clicks at an end or at its seam.
The sheet is a waveform over a spectrogram (0 to 11 kHz, 70 dB) per file; it needs
Pillow, the numbers need only numpy.
"""
import os
import sys
import wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))


def load(path):
    raw = open(path, "rb").read()
    with wave.open(path, "rb") as w:
        x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2") / 32768
        return x, w.getframerate(), b"cue " in raw


def a_weight(f):
    f2 = np.maximum(f, 1) ** 2
    return (1.2589 * 12194 ** 2 * f2 * f2 / ((f2 + 20.6 ** 2) * (f2 + 12194 ** 2)
            * np.sqrt((f2 + 107.7 ** 2) * (f2 + 737.9 ** 2))))


def measure(x, rate, loop):
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / rate)
    p = np.abs(X) ** 2
    w = np.fft.irfft(X * a_weight(f), len(x)) ** 2
    if loop:
        loud = w.mean()
    else:
        m = int(0.05 * rate)
        loud = np.max(np.convolve(w, np.ones(m) / m, "valid")) if len(w) > m else w.mean()
    return {
        "peak": np.max(np.abs(x)), "dc": x.mean(), "loud": 10 * np.log10(loud + 1e-12),
        "bright": (f * p).sum() / p.sum(), "first": abs(x[0]), "last": abs(x[-1]),
        "seam": abs(x[0] - x[-1]) / np.max(np.abs(np.diff(x))),
        "full": int(np.sum(np.abs(x) >= 0.999)),
    }


def faults(m, loop):
    bad = []
    if m["full"] or m["peak"] > 0.95:
        bad.append("clipped")
    if abs(m["dc"]) > 0.002:
        bad.append("offset")
    if loop and m["seam"] > 1:
        bad.append("seam")
    # A sound may begin with a small step (it is a hit); it may not end with one.
    if not loop and (m["first"] > 0.1 or m["last"] > 0.005):
        bad.append("ends")
    return bad


def panel(x, rate, name, w=300, h=170):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (w, h), (12, 12, 16))
    d = ImageDraw.Draw(img)
    top, ph = 58, h - 58
    cols = np.array_split(x, w)
    for i, c in enumerate(cols):
        d.line([(i, 36 - 20 * c.max()), (i, 36 - 20 * c.min())], fill=(120, 200, 255))
    N = 256 if rate < 30000 else 512
    win = np.hanning(N)
    pad = np.concatenate([np.zeros(N // 2), x, np.zeros(N // 2)])
    at = np.linspace(0, len(x) - 1, w).astype(int)
    S = np.array([np.abs(np.fft.rfft(pad[a:a + N] * win)) for a in at]).T
    S = S[: int(11025 / (rate / N)) + 1]
    db = 20 * np.log10(S / max(S.max(), 1e-9) + 1e-6)
    v = np.clip((db + 70) / 70, 0, 1)
    rows = np.linspace(v.shape[0] - 1, 0, ph).astype(int)
    v = v[rows]
    rgb = np.stack([np.clip(v * 2, 0, 1), np.clip(v * 2 - 0.7, 0, 1), np.clip(0.35 + v - 1.2 * v * v, 0, 1)], -1)
    img.paste(Image.fromarray((rgb * 255).astype("uint8")), (0, top))
    d.text((4, 1), f"{name}  {len(x) / rate:.2f}s", fill=(255, 255, 255))
    return img


def main():
    args, sheet = sys.argv[1:], None
    if "--sheet" in args:
        i = args.index("--sheet")
        sheet = args[i + 1]
        del args[i:i + 2]
    where = os.path.join(HERE, "..", "..", "sound", "bmx")
    if args and os.path.isdir(args[0]):
        where = args.pop(0)
    names = sorted(n for n in os.listdir(where) if n.endswith(".wav")
                   and (not args or any(n.startswith(a) for a in args)))
    failed, panels, total = 0, [], 0
    print(f"{'file':24}{'rate':>6}{'s':>6}{'peak':>6}{'offset':>9}{'dB(A)':>7}{'Hz':>6}{'seam':>6}")
    for n in names:
        path = os.path.join(where, n)
        x, rate, loop = load(path)
        m = measure(x, rate, loop)
        bad = faults(m, loop)
        failed += bool(bad)
        total += os.path.getsize(path)
        seam = f"{m['seam']:6.2f}" if loop else "     -"
        print(f"{n:24}{rate:6}{len(x) / rate:6.2f}{m['peak']:6.2f}{m['dc']:9.5f}{m['loud']:7.1f}"
              f"{m['bright']:6.0f}{seam} {' '.join(bad)}")
        if sheet:
            panels.append(panel(x, rate, n))
    print(f"{len(names)} files, {total} bytes, {failed} with faults")
    if sheet:
        from PIL import Image
        cols = 4
        w, h = panels[0].size
        rows = (len(panels) + cols - 1) // cols
        img = Image.new("RGB", (cols * (w + 6), rows * (h + 6)), (60, 60, 60))
        for i, p in enumerate(panels):
            img.paste(p, (i % cols * (w + 6), i // cols * (h + 6)))
        img.save(sheet)
        print("drew", sheet)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
