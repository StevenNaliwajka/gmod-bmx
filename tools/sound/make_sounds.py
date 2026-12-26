#!/usr/bin/env python3
"""Synthesise the addon's own sounds: sound/bmx/*.wav.

    python3 tools/sound/make_sounds.py            # writes sound/bmx/
    python3 tools/sound/make_sounds.py /tmp/x     # writes there instead (to compare)

Nothing here is sampled or lifted from anywhere: every file is computed from
the physics of the thing it is, so the result is original work under the
repository's own licence (see sound/bmx/LICENSE.txt). Re-running writes
byte-identical files (the noise is seeded).

THE BELL is the small, bright "ting" lever bell: a thin, shallow steel dome
about 35 mm across, struck by a sprung hammer. The owner picked the sound
("Bicycle bell 4", Picture to sound, YouTube AsyX2Dbcfjw), and every number in
TING below was MEASURED off that recording: the partials, their levels at the
strike and how fast each one dies away. The audio itself is not used. What it
showed:
  - The bell is not a low "ring" but a high one. Its strongest partial is near
    10.2 kHz, with a few weaker ones down to 1.56 kHz that carry the tail.
  - Every partial is a DOUBLET. The dome is not perfectly round, so each mode
    splits in two and they beat; at 10.2 kHz the twin is about 32 Hz up and
    17 dB down, which is the shimmer.
  - The higher partials die very quickly (10.2 kHz in about 70 ms, 14.4 kHz in
    40 ms), and the low ones ring on for most of a second. That is why it goes
    "ting" and then hums.
  - One press is FOUR hits, not two. The thumb throws the lever twice. Each throw
    is a strike, and then the hammer bounces back off its spring and hits again
    50-140 ms later. The two throws are about 0.25-0.3 s apart. The four variants
    follow the four presses on the recording, each with its own hit timing.

THE HORN (motorbikes) is an electric disc horn: a diaphragm buzzing at ~410 Hz,
which is a rich sawtooth-like wave, through a horn's resonance near 2.4 kHz,
with a twin a minor third up as on a two-tone horn.

THE LOOPS (engines, the motor, tyres) are built to repeat seamlessly. Each is a
whole number of cycles long and filtered CIRCULARLY (in the frequency domain),
so the last sample flows into the first. Each carries a WAV `cue ` chunk at
sample 0, which is how Source knows to loop a file. Their pitch follows the
rpm or the speed in game, so each file states the rpm it was made at, and
sh_sound.lua's `baseRpm` says the same:
  engine_4t   the dirt bike: a 450 cc four-stroke single at 5040 rpm. It fires
              once every TWO turns, so 42 bangs a second, each a pressure pulse
              through the header and the silencer's resonances.
  engine_2t   the moped: a 50 cc two-stroke at 4200 rpm. It fires every turn,
              70 Hz, through an expansion chamber, which gives the nasal
              "ring-ding".
  motor       an e-bike's hub motor and the e-moto's: the three-phase whine (the
              electrical frequency and its 3rd and 6th harmonics), a gear mesh
              above it, and a little bearing hiss.
  roll_tyre   a bicycle tyre on tarmac: low tread hum and road noise.
  roll_wheel  hard urethane wheels on concrete (board, scooter, skates): a
              brighter grit with the texture of the surface in it.

THE FREEWHEEL TICK is one pawl snapping over a ratchet tooth: a click of
filtered noise and the hub shell's ring. There are three, so a coasting tick is
never one file repeated, and a loop of them (freewheel) for when they come too
fast to hear apart.

THE BIKE'S OTHER NOISES: the chain over the chainring while the cranks turn
(chain, a loop), a derailleur shifting (shift), the chain slapping the stay on a
landing (chainslap), and the kickstand going down and up. Each is a few metal
modes rung by short hits at the times the mechanism makes them.

THE CONTACT SOUNDS (22.05 kHz: nothing in them lives above 10 kHz, and half the
rate is half the download). Everything that touches the ground or a rail:
  board_pop, land_wood   a maple deck: the tail snapping down, and four wheels
                         arriving. The same wood modes, so they are one board.
  land_metal             the scooter's alloy deck: the modes ring longer, higher.
  land_skate             two boots: plastic shells and frames, a dull double knock.
  board_push             a shoe scuffing along concrete: a soft step, then grit.
  grind, grind_ledge     loops. Steel on steel is noise ringing a rail's
                         inharmonic modes; a truck or a peg on a concrete ledge is
                         grit with hardly a pitch in it.
  skid, skid_dirt        loops. A tyre on tarmac sticks and slips, so it has a
                         rough note; on dirt it only ploughs: low noise and stones.
  land_soft, land_hard   tyres arriving: an air-filled thump, and the harder it
                         is the more rim and spokes ring. The dirt ones have no
                         ring and a spray of soil in place of the slap.
  hop                    the tyres springing back and the rider's clothes.
  crash (and _moto, _board, _skates)
                         several hits at the times the parts arrive: the bars, a
                         pedal, a wheel that spins on; an engine's weight and
                         plastics; a deck clattering over; a body and two boots.
  engine_start, _stop    the dirt bike's kick starter and its first bangs, and its
                         last ones with the piston rocking back; the moped's
                         (engine2t_) catching off the pedals, and running down.
                         They go through the same exhaust as the loops.
"""
import math
import os
import struct
import sys
import wave

import numpy as np

RATE = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "sound", "bmx")


def write(name, x, loop=False, level=0.89, rate=RATE):
    """`level` is the peak, linear: 0.89 is -1 dBFS; the loops sit lower, since they
    play under everything else. `x` is always made at RATE; a lower `rate` is reached
    in the frequency domain, which keeps a loop seamless."""
    if rate != RATE:
        x = resample(np.asarray(x, dtype=np.float64), rate)
    x = np.asarray(x, dtype=np.float64)
    peak = np.max(np.abs(x))
    if peak > 0:
        x = x / peak * level
    pcm = np.clip(np.round(x * 32767), -32768, 32767).astype("<i2")
    path = os.path.join(OUT, name)
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm.tobytes())
    if loop:
        add_loop_cue(path)
    print("wrote", os.path.relpath(path), f"{len(x) / rate:.2f}s", "(loop)" if loop else "")


def resample(x, rate):
    """Down to `rate`: the spectrum cut at the new Nyquist (eased off over the last
    tenth, so a click does not ring). The length must divide."""
    n = len(x) * rate // RATE
    assert n * RATE == len(x) * rate, "the length does not divide"
    X = np.fft.rfft(x)[:n // 2 + 1]
    f = np.arange(len(X)) / (len(X) - 1)
    X = X * np.where(f < 0.9, 1.0, 0.5 + 0.5 * np.cos(np.pi * np.clip((f - 0.9) / 0.1, 0, 1)))
    return np.fft.irfft(X, n) * (rate / RATE)


def add_loop_cue(path):
    """Append a `cue ` chunk with one cue at sample 0. Source loops a WAV that has
    a cue point from that point to the end; without one it plays once and stops."""
    with open(path, "rb") as f:
        data = bytearray(f.read())
    cue = struct.pack("<4sI", b"cue ", 4 + 24) + struct.pack("<I", 1) \
        + struct.pack("<II4sIII", 1, 0, b"data", 0, 0, 0)
    data += cue
    struct.pack_into("<I", data, 4, len(data) - 8)
    with open(path, "wb") as f:
        f.write(data)


def onepole_hp(x, fc):
    a = math.exp(-2 * math.pi * fc / RATE)
    y = np.zeros_like(x)
    prev_x = prev_y = 0.0
    for i, v in enumerate(x):
        prev_y = a * (prev_y + v - prev_x)
        prev_x = v
        y[i] = prev_y
    return y


def biquad_bp(x, fc, q):
    w0 = 2 * math.pi * fc / RATE
    alpha = math.sin(w0) / (2 * q)
    b0, b1, b2 = alpha, 0.0, -alpha
    a0, a1, a2 = 1 + alpha, -2 * math.cos(w0), 1 - alpha
    b0, b1, b2, a1, a2 = b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    for i, v in enumerate(x):
        o = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1, y2, y1 = x1, v, y1, o
        y[i] = o
    return y


# --------------------------------------------------------------------------- bell

# The dome's partials, measured (see the header):
#   (frequency Hz, level dB at the strike, decay time s, doublet split Hz, twin's level)
TING = [
    (1564.5, -48.0, 0.71, 4.0, 0.30),
    (1649.0, -50.0, 0.79, 4.0, 0.30),
    (3848.0, -30.0, 0.40, 6.0, 0.25),
    (6603.0, -33.0, 0.21, 9.0, 0.25),
    (6714.0, -28.0, 0.18, 9.0, 0.25),
    (10031.0, -22.0, 0.072, 18.0, 0.20),
    (10231.0, -12.0, 0.065, 32.0, 0.15),
    (14390.0, -23.0, 0.040, 30.0, 0.20),
]

# Each press: (seconds after the first hit, strength 0..1). From the recording's
# four presses: a throw and its bounce, then the second throw and its bounce.
PRESSES = [
    [(0.000, 0.62), (0.120, 0.80), (0.288, 0.55), (0.352, 1.00)],
    [(0.000, 0.85), (0.136, 0.70), (0.180, 1.00)],
    [(0.000, 0.80), (0.052, 0.85), (0.232, 0.90), (0.276, 1.00)],
    [(0.000, 0.60), (0.120, 0.75), (0.256, 0.62), (0.304, 1.00)],
]


def ting(n, strength, rng):
    """One hammer hit on the dome, `n` samples long."""
    t = np.arange(n) / RATE
    y = np.zeros(n)
    for f, db, tau, split, twin in TING:
        # Where the hammer lands moves the balance between the modes a little from
        # hit to hit (+-1.5 dB), and a harder hit is brighter.
        a = 10 ** ((db + rng.uniform(-1.5, 1.5)) / 20) * strength ** (1 + f / 12000)
        ph1, ph2 = rng.uniform(0, 2 * math.pi, 2)
        env = np.exp(-t / tau)
        y += a * env * (np.sin(2 * math.pi * (f - split / 2) * t + ph1)
                        + twin * np.sin(2 * math.pi * (f + split / 2) * t + ph2))
    # The hammer is in contact for about 0.2 ms: a fast but not instant attack.
    y *= np.minimum(1, t / 0.0002)
    # The hammer's tick on top: 1.5 ms of bright noise.
    m = int(0.0015 * RATE)
    click = rng.standard_normal(m) * np.exp(-np.arange(m) / (0.0004 * RATE))
    click = onepole_hp(click, 6000)
    y[:m] += click * 0.05 * strength
    return y


def bell(variant):
    rng = np.random.default_rng(1000 + variant)
    hits = PRESSES[variant - 1]
    dur = hits[-1][0] + 1.25
    n = int(dur * RATE)
    y = np.zeros(n)
    for when, s in hits:
        o = int(when * RATE)
        if o > 0:
            # The hammer meets a dome that is still ringing and damps it for the
            # instant it touches: a short dip before the new hit, which is what
            # makes each hit read as its own and not as one long ring getting louder.
            d = int(0.0015 * RATE)
            y[o - d:o] *= np.linspace(1, 0.55, d)
            y[o:] *= 0.55
        y[o:] += ting(n - o, s, rng)
    tail = int(0.10 * RATE)
    y[-tail:] *= np.linspace(1, 0, tail) ** 2
    return y


# --------------------------------------------------------------------------- horn

def horn(variant):
    rng = np.random.default_rng(2000 + variant)
    dur = 0.55
    n = int(dur * RATE)
    t = np.arange(n) / RATE
    y = np.zeros(n)
    for f0, amp in ((410.0, 1.0), (488.0, 0.8)):
        f = f0 * (1 + 0.004 * (variant - 2))
        # a buzzing diaphragm: a band-limited sawtooth with a little jitter
        jitter = 1 + 0.002 * np.cumsum(rng.standard_normal(n)) / math.sqrt(n)
        ph = 2 * math.pi * np.cumsum(f * jitter) / RATE
        saw = np.zeros(n)
        k = 1
        while f * k < 9000:
            saw += np.sin(k * ph) / k
            k += 1
        y += amp * saw
    y = 0.6 * biquad_bp(y, 2400, 2.2) + 0.4 * biquad_bp(y, 900, 1.2)
    env = np.minimum(1, t / 0.012) * np.minimum(1, (dur - t) / 0.05)
    return y * env


# --------------------------------------------------------------------------- loops

def circular(x, shape):
    """Filter a loop in the frequency domain, so it stays seamless. `shape(f)` is
    the gain at each frequency."""
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / RATE)
    return np.fft.irfft(X * shape(f), len(x))


def resonance(f, fc, q, gain=1.0):
    """The magnitude of a resonance at fc with quality q, at the frequencies f."""
    r = f / fc
    return gain / np.sqrt((1 - r * r) ** 2 + (r / q) ** 2)


def engine(period, cycles, seed, res, strokes, rasp):
    """A single-cylinder engine loop: one pressure pulse per firing, `period`
    samples apart, through the exhaust's resonances `res` [(fc, q, gain)]. Each
    bang differs a little in strength and in timing, which is what makes a real
    engine sound alive and a pulse train sound like a buzzer. `rasp` adds the
    broadband roughness of the gas leaving the port."""
    rng = np.random.default_rng(seed)
    n = period * cycles
    x = np.zeros(n)
    for c in range(cycles):
        at = c * period + int(rng.normal(0, period * 0.012))
        amp = 1 + rng.normal(0, 0.09)
        # The pulse: a sharp rise and a ~2 ms fall, the gas leaving the exhaust port.
        m = int(0.004 * RATE)
        p = np.exp(-np.arange(m) / (0.0012 * RATE)) * amp
        for i in range(m):
            x[(at + i) % n] += p[i]
        # A four-stroke's other turn: the valve train and the intake, much softer,
        # half a cycle on.
        if strokes == 4:
            x[(at + period // 2) % n] += 0.12 * amp
    noise = rng.standard_normal(n)
    # The noise rides the bangs: loud right after each, quiet between.
    env = np.zeros(n)
    for c in range(cycles):
        at = c * period
        m = period // 2
        env[[(at + i) % n for i in range(m)]] += np.exp(-np.arange(m) / (period * 0.15))
    x = x + rasp * noise * env

    def shape(f):
        g = np.zeros_like(f)
        for fc, q, gain in res:
            g += resonance(f, fc, q, gain)
        # Nothing below 25 Hz (the speaker cannot) and the air rounds off the top.
        return g * (f > 25) / (1 + (f / 6000) ** 2)
    return circular(x, shape)


def engine_4t():
    # 5040 rpm, fires every other turn: 42 Hz, a 1050-sample period; 84 bangs is 2 s.
    return engine(1050, 84, 3001, [(95, 1.4, 1.0), (240, 2.5, 0.8), (620, 3.0, 0.45),
                                   (1450, 2.5, 0.18), (3200, 2.0, 0.06)], 4, 0.35)


def engine_2t():
    # 4200 rpm, fires every turn: 70 Hz, a 630-sample period; 140 bangs is 2 s.
    return engine(630, 140, 3002, [(180, 2.0, 0.5), (520, 4.0, 0.9), (1100, 5.0, 0.7),
                                   (2300, 3.5, 0.35), (4200, 2.5, 0.12)], 2, 0.6)


def motor():
    """The electric whine, 2 s. Every tone is a multiple of 0.5 Hz, so each one
    fits the loop a whole number of times."""
    rng = np.random.default_rng(3003)
    n = 2 * RATE
    t = np.arange(n) / RATE
    y = np.zeros(n)
    f0 = 400.0                     # the electrical frequency at the file's speed
    for mult, amp in ((1, 0.55), (2, 0.18), (3, 0.30), (6, 0.22), (9, 0.06), (12, 0.08)):
        y += amp * np.sin(2 * math.pi * f0 * mult * t + rng.uniform(0, 2 * math.pi))
    # The cogging of the magnets over the slots: a slow wobble in the whine.
    y *= 1 + 0.08 * np.sin(2 * math.pi * 12.5 * t)
    # The gear mesh of a geared hub, an inharmonic tone above.
    y += 0.16 * np.sin(2 * math.pi * 1736.5 * t) * (1 + 0.3 * np.sin(2 * math.pi * 6.5 * t))
    # Bearings and air: a soft hiss.
    y += circular(rng.standard_normal(n), lambda f: 0.02 * resonance(f, 3500, 0.8))
    return y


def roll(seed, res, grit):
    """A rolling loop, 2 s: shaped noise, and `grit`, sparse little impacts of the
    surface's texture."""
    rng = np.random.default_rng(seed)
    n = 2 * RATE
    x = rng.standard_normal(n)
    if grit:
        g = np.zeros(n)
        k = rng.integers(0, n, int(grit * 2))
        g[k] = rng.uniform(2, 6, len(k)) * rng.choice([-1, 1], len(k))
        x = x + g

    def shape(f):
        s = np.zeros_like(f)
        for fc, q, gain in res:
            s += resonance(f, fc, q, gain)
        return s * (f > 30)
    return circular(x, shape)


def tick(variant):
    """One pawl over one tooth: a click and the hub shell's ring."""
    rng = np.random.default_rng(4000 + variant)
    n = int(0.05 * RATE)
    t = np.arange(n) / RATE
    click = rng.standard_normal(n) * np.exp(-t / 0.0006)
    y = onepole_hp(click, 2500) * 0.6
    for f, a, tau in ((3150, 0.5, 0.006), (4870, 0.35, 0.004), (7420, 0.25, 0.003)):
        f *= 1 + 0.03 * (variant - 2)
        y += a * np.exp(-t / tau) * np.sin(2 * math.pi * f * t + rng.uniform(0, 6.28))
    y *= np.minimum(1, t / 0.0001)
    tail = int(0.01 * RATE)
    y[-tail:] *= np.linspace(1, 0, tail)
    return y


def freewheel():
    """The freewheel at speed, a loop: 60 pawl clicks a second for 1 s. Past about
    25 clicks a second the ear stops hearing ticks and hears a buzz, and one
    EmitSound per click can no longer keep up anyway; cl_sound.lua plays this loop
    there, pitched to the real click rate (100 % = 60 a second)."""
    rng = np.random.default_rng(4100)
    n = RATE
    per = RATE // 60                   # 735 samples: exactly 60 clicks in the loop
    y = np.zeros(n)
    clicks = [tick(1 + (c % 3)) for c in range(3)]
    for c in range(60):
        at = c * per + int(rng.integers(-15, 16))
        k = clicks[c % 3] * (0.8 + 0.4 * rng.random())
        idx = (at + np.arange(len(k))) % n
        np.add.at(y, idx, k)
    return y


def chain():
    """The drivetrain while the cranks turn, a loop: the chain's rollers seating on
    the chainring's teeth (a 25-tooth ring at 120 rpm meshes 50 times a second,
    100 % on this file) and the links rattling over the cog. Quiet: a clean chain
    is mostly a soft whirr."""
    rng = np.random.default_rng(4200)
    n = 2 * RATE
    per = RATE // 50                   # 882 samples: 100 meshes in 2 s
    x = np.zeros(n)
    for c in range(100):
        at = c * per + int(rng.integers(-20, 21))
        x[at % n] += 0.8 + 0.4 * rng.random()
    noise = rng.standard_normal(n) * 0.25
    y = circular(x + noise, lambda f: (resonance(f, 2200, 2.0, 1.0) + resonance(f, 4800, 3.0, 0.6)
                                       + resonance(f, 600, 1.0, 0.15)) * (f > 80))
    return y


def metal_hits(seed, hits, modes, noise_hp=2000):
    """A short metal event: each hit (s, strength) rings `modes` [(f, a, tau)] with a
    click of noise on top. A derailleur shifting, a kickstand, a chain slapping."""
    rng = np.random.default_rng(seed)
    n = int((hits[-1][0] + 0.25) * RATE)
    t = np.arange(n) / RATE
    y = np.zeros(n)
    for when, a0 in hits:
        o = int(when * RATE)
        tt = t[: n - o]
        h = np.zeros(n - o)
        for f, a, tau in modes:
            f *= 1 + rng.uniform(-0.03, 0.03)
            h += a * np.exp(-tt / tau) * np.sin(2 * math.pi * f * tt + rng.uniform(0, 6.28))
        m = int(0.004 * RATE)
        cl = onepole_hp(rng.standard_normal(m) * np.exp(-np.arange(m) / (0.0008 * RATE)), noise_hp)
        h[:m] += cl * 0.8
        y[o:] += a0 * h * np.minimum(1, tt / 0.0002)
    tail = int(0.02 * RATE)
    y[-tail:] *= np.linspace(1, 0, tail)
    return y


CHAIN_MODES = [(2900, 0.5, 0.012), (4600, 0.4, 0.008), (6800, 0.3, 0.006), (1300, 0.2, 0.02)]


def shift(variant):
    # The derailleur moves the chain: a lever click, then the chain clattering onto
    # the next cog over a few teeth, then the clunk as it seats.
    base = [(0.0, 0.5), (0.035, 0.35), (0.05, 0.3), (0.065, 0.3), (0.085, 1.0)]
    return metal_hits(4300 + variant, [(w * (1 + 0.1 * (variant - 1)), a) for w, a in base],
                      CHAIN_MODES + [(820, 0.5, 0.03)])


def chainslap(variant):
    # Landing: the chain whips down onto the chainstay and bounces, a few links at once.
    hits = [[(0.0, 1.0), (0.018, 0.6), (0.05, 0.45), (0.09, 0.25)],
            [(0.0, 1.0), (0.025, 0.5), (0.06, 0.4)],
            [(0.0, 0.9), (0.012, 0.7), (0.04, 0.5), (0.075, 0.3), (0.11, 0.15)]][variant - 1]
    return metal_hits(4400 + variant, hits, CHAIN_MODES)


def kickstand(down):
    # A steel leg on a spring: the snap of the spring, the leg swinging to its stop,
    # and (down) the foot meeting the ground.
    if down:
        hits = [(0.0, 0.5), (0.06, 1.0), (0.075, 0.4)]
    else:
        hits = [(0.0, 0.7), (0.045, 1.0), (0.07, 0.3)]
    return metal_hits(4500 + (1 if down else 0), hits,
                      [(1650, 0.6, 0.05), (3100, 0.4, 0.03), (5200, 0.25, 0.015), (720, 0.3, 0.06)])


# --------------------------------------------------------------------------- contacts

LOW = 22050                 # the rate the contact sounds are written at


def samples(seconds):
    """A length in samples, even, so it halves exactly to LOW."""
    return int(seconds * RATE / 2) * 2


def finish(y, tail=0.03, low=45):
    """A one-shot's ends: nothing under `low` Hz (so no offset), in from silence at
    the first sample, and out to silence at the last. The filter is applied with
    silence after the sound, so its tail cannot wrap round to the start."""
    n = len(y)
    X = np.fft.rfft(np.concatenate([y, np.zeros(n)]))
    f = np.fft.rfftfreq(2 * n, 1 / RATE)
    y = np.fft.irfft(X * (f / low) ** 2 / (1 + (f / low) ** 2), 2 * n)[:n]
    k = 24
    y[:k] *= np.linspace(0, 1, k)
    m = int(tail * RATE)
    y[-m:] *= 0.5 + 0.5 * np.cos(np.linspace(0, np.pi, m))
    return y


def burst(rng, n, at, shape, attack, tau, amp):
    """Noise through `shape(f)`, rising over `attack` seconds and dying over `tau`,
    `at` seconds in: a slap, a scuff, a spray of soil."""
    t = np.arange(n) / RATE - at
    env = np.where(t < 0, 0, np.minimum(1, np.maximum(t, 0) / attack) * np.exp(-np.maximum(t, 0) / tau))
    x = circular(rng.standard_normal(n), shape)
    return amp * env * x / np.sqrt(np.mean(x * x))


def bands(*res):
    """A filter shape: resonances (fc, q, gain) added, nothing under 40 Hz."""
    def shape(f):
        g = np.zeros_like(f)
        for fc, q, gain in res:
            # A resonance passes everything under its own frequency: rolled off here,
            # so a hiss has no rumble in it.
            r = f / (fc * 0.5)
            g += resonance(f, fc, q, gain) * r * r / (1 + r * r)
        return g * (f > 40)
    return shape


def grains(rng, n, start, tau, count, amp):
    """Little stones: single samples scattered after `start`, thinning out over `tau`,
    the late ones smaller, so none is left clicking on its own in the silence."""
    x = np.zeros(n)
    for d in rng.exponential(tau, count):
        i = int((start + d) * RATE)
        if i < n:
            x[i] += amp * np.exp(-1.6 * d / tau) * rng.uniform(0.3, 1) * rng.choice([-1, 1])
    return x


def squash(x, over=3.2):
    """Take the spikes off a scrape: sparse grit is all peak and no loudness, and the
    peak is what a file's level is set by. Sample by sample, so a loop stays a loop."""
    s = over * np.sqrt(np.mean(x * x))
    return np.tanh(x / s) * s


def struck(rng, n, hits, modes, spread=0.02):
    """Something hit: each hit (seconds, strength, contact ms) rings `modes` [(f, a,
    tau)]. The contact time is what makes a hit soft or hard: it is a half-sine push
    that long, and it cannot ring a mode much faster than itself. The modes keep
    their frequencies between the hits of one event (one object), moved a little
    from variant to variant by `spread`."""
    t = np.arange(n) / RATE
    tuned = [(f * (1 + rng.uniform(-spread, spread)), a, tau) for f, a, tau in modes]
    y = np.zeros(n)
    for when, strength, ms in hits:
        o = int(when * RATE)
        m = max(int(ms / 1000 * RATE), 2)
        push = np.sin(np.pi * (np.arange(m) + 0.5) / m)
        push /= push.sum()
        ring = np.zeros(n - o)
        for f, a, tau in tuned:
            # Where it is hit changes the balance of the modes from hit to hit.
            ring += a * rng.uniform(0.7, 1.3) * np.exp(-t[:n - o] / tau) * np.sin(2 * np.pi * f * t[:n - o])
        y[o:] += strength * np.convolve(ring, push)[:n - o]
    return y


def thump(n, at, f0, f1, tau, amp):
    """A low knock whose pitch falls from f0 to f1 as it dies: a tyre squashing, a
    body, the ground."""
    t = np.maximum(np.arange(n) / RATE - at, 0)
    f = f1 + (f0 - f1) * np.exp(-t / (tau * 0.5))
    ph = 2 * np.pi * np.cumsum(f * (t > 0)) / RATE
    return amp * np.exp(-t / tau) * np.sin(ph) * np.minimum(1, t / 0.002)


# What each thing rings at: (Hz, level, decay s).
MAPLE = [(215, 0.7, 0.020), (520, 1.0, 0.014), (985, 0.9, 0.010), (1620, 0.7, 0.007),
         (2480, 0.5, 0.005), (3650, 0.35, 0.003)]
ALLOY = [(335, 0.6, 0.050), (870, 0.9, 0.045), (1730, 0.8, 0.034), (2660, 0.6, 0.024),
         (3900, 0.45, 0.016), (5650, 0.3, 0.010)]
SHELL = [(240, 0.8, 0.016), (610, 1.0, 0.010), (1140, 0.7, 0.008), (1880, 0.45, 0.005),
         (3100, 0.25, 0.004)]
TRUCK = [(2350, 0.5, 0.016), (3880, 0.4, 0.011), (5300, 0.25, 0.007)]
WHEEL = [(420, 0.5, 0.045), (1340, 0.6, 0.060), (2380, 0.5, 0.050), (3720, 0.35, 0.036),
         (5150, 0.2, 0.024)]                                     # a rim and its spokes
FRAME = [(390, 0.7, 0.070), (910, 0.9, 0.080), (1470, 0.7, 0.060), (2260, 0.6, 0.050),
         (3340, 0.45, 0.034), (4720, 0.3, 0.022)]                # tubes, the bars
MOTO = [(130, 1.0, 0.060), (295, 0.9, 0.070), (560, 0.8, 0.060), (930, 0.6, 0.050),
        (1540, 0.45, 0.036), (2420, 0.3, 0.024)]                 # an engine in a cradle


def board_pop(v):
    # The tail's edge on the ground: one hard knock, and the deck springing off it.
    rng = np.random.default_rng(6000 + v)
    n = samples(0.24)
    y = struck(rng, n, [(0.004, 1.0, 0.25), (0.021 + 0.004 * v, 0.25, 0.5)], MAPLE)
    y += thump(n, 0.004, 190, 120, 0.022, 0.5)
    y += burst(rng, n, 0.004, bands((3400, 0.9, 1.0)), 0.0004, 0.0035, 0.35)
    return finish(y)


def land_wood(v):
    # Two axles, a few milliseconds apart, on urethane: softer hits than the pop, more
    # weight under them, and the trucks rattle.
    rng = np.random.default_rng(6010 + v)
    n = samples(0.36)
    gap = [0.012, 0.026, 0.019][v - 1]
    y = struck(rng, n, [(0.004, 1.0, 0.7), (0.004 + gap, 0.8, 0.8), (0.075 + gap, 0.18, 0.6)], MAPLE)
    y += 0.35 * struck(rng, n, [(0.004, 1.0, 0.2), (0.004 + gap, 0.7, 0.2), (0.04 + gap, 0.3, 0.2)], TRUCK)
    y += thump(n, 0.004, 130, 78, 0.045, 0.9)
    y += burst(rng, n, 0.004, bands((1500, 0.8, 1.0)), 0.001, 0.012, 0.25)
    return finish(y)


def land_metal(v):
    rng = np.random.default_rng(6020 + v)
    n = samples(0.48)
    gap = [0.022, 0.014, 0.031][v - 1]
    y = struck(rng, n, [(0.004, 1.0, 0.4), (0.004 + gap, 0.75, 0.5), (0.085 + gap, 0.15, 0.3)], ALLOY)
    y += thump(n, 0.004, 135, 80, 0.040, 0.9)
    y += burst(rng, n, 0.004, bands((1700, 0.8, 1.0)), 0.001, 0.010, 0.22)
    return finish(y)


def land_skate(v):
    # One boot, then the other.
    rng = np.random.default_rng(6030 + v)
    n = samples(0.32)
    gap = [0.024, 0.038, 0.015][v - 1]
    y = struck(rng, n, [(0.004, 1.0, 0.8), (0.004 + gap, 0.85, 0.9)], SHELL)
    y += 0.18 * struck(rng, n, [(0.004, 1.0, 0.25), (0.004 + gap, 0.8, 0.25)], TRUCK)
    y += thump(n, 0.004, 140, 85, 0.034, 0.7) + thump(n, 0.004 + gap, 140, 85, 0.034, 0.55)
    y += burst(rng, n, 0.004, bands((1200, 0.8, 1.0)), 0.001, 0.014, 0.22)
    return finish(y)


def board_push(v):
    # A sole landing softly, then dragged back: the grit under it, not the shoe.
    rng = np.random.default_rng(6040 + v)
    n = samples(0.30)
    y = thump(n, 0.004, 150, 95, 0.022, 0.5)
    scrape = burst(rng, n, 0.012, bands((900, 0.8, 0.7), (2600, 0.8, 1.0)), 0.030 + 0.006 * v, 0.055, 1.0)
    # The sole catches and lets go some 60 times a second.
    t = np.arange(n) / RATE
    scrape *= 1 + 0.45 * np.sin(2 * np.pi * (52 + 9 * v) * t + rng.uniform(0, 6.28))
    y += 0.3 * scrape
    y += circular(grains(rng, n, 0.012, 0.07, 60, 5.0), bands((3000, 1.2, 1.0)))
    return finish(y, tail=0.06)


def wander(rng, n, lo, hi, depth):
    """A slow random swell round 1 that fits the loop, between `lo` and `hi` Hz: what
    keeps two seconds of a steady scrape from sounding like a machine."""
    x = circular(rng.standard_normal(n), lambda f: ((f >= lo) & (f <= hi)) * 1.0)
    x /= np.max(np.abs(x))
    return 1 + depth * x


def grind_metal():
    """Steel on steel, 2 s: rough noise ringing a rail's bending modes, which are not
    harmonics of anything, with a chatter over it."""
    rng = np.random.default_rng(6050)
    n = 2 * RATE
    x = rng.standard_normal(n)
    k = rng.integers(0, n, 1400)
    np.add.at(x, k, rng.uniform(3, 8, len(k)) * rng.choice([-1, 1], len(k)))
    modes = [(430, 14, 0.35), (765, 30, 0.8), (1235, 38, 1.0), (2140, 45, 0.85), (3365, 45, 0.6),
             (4880, 40, 0.4), (6900, 30, 0.22)]
    y = np.zeros(n)
    for fc, q, gain in modes:
        # Each mode swells on its own, as the contact moves along the rail.
        m = circular(x, lambda f: resonance(f, fc, q, gain / q ** 0.5) * (f / fc) / (1 + (f / fc) ** 2))
        y += m * wander(rng, n, 2, 14, 0.55)
    y /= np.sqrt(np.mean(y * y))
    hiss = circular(x, bands((2600, 0.7, 1.0)))
    y += 0.55 * hiss / np.sqrt(np.mean(hiss * hiss))
    y *= wander(rng, n, 18, 45, 0.45)
    return circular(y, lambda f: (f > 120) * 1.0)


def grind_ledge():
    """An axle, a peg or a plate on a concrete ledge, 2 s: the grit of the edge,
    crumbling, over a hollow rumble."""
    rng = np.random.default_rng(6060)
    n = 2 * RATE
    x = 0.7 * rng.standard_normal(n)
    k = rng.integers(0, n, 5200)
    np.add.at(x, k, rng.exponential(4.0, len(k)) * rng.choice([-1, 1], len(k)))
    y = circular(x, bands((340, 1.6, 0.8), (980, 1.3, 1.0), (2100, 1.1, 0.8), (4300, 1.0, 0.45)))
    y *= wander(rng, n, 9, 38, 0.5) * wander(rng, n, 1, 5, 0.2)
    return circular(squash(y), lambda f: (f > 90) * 1.0)


def skid(dirt):
    rng = np.random.default_rng(6071 if dirt else 6070)
    n = 2 * RATE
    if dirt:
        x = rng.standard_normal(n)
        k = rng.integers(0, n, 700)
        np.add.at(x, k, rng.uniform(8, 26, len(k)) * rng.choice([-1, 1], len(k)))
        y = circular(x, bands((260, 0.9, 1.0), (820, 0.8, 0.6), (2300, 0.8, 0.3)))
        y *= wander(rng, n, 5, 30, 0.45)
        return circular(squash(y), lambda f: (f > 70) * 1.0)
    # Tarmac: the tread sticks and slips. The slip rate is a tone that will not hold
    # still: a phase that wanders, but comes back to where it began after the 2 s.
    t = np.arange(n) / RATE
    drift = circular(rng.standard_normal(n), lambda f: ((f > 0) & (f < 7)) / np.maximum(f, 1))
    drift /= np.max(np.abs(drift))
    ph = 2 * np.pi * 385 * t + 9 * drift
    tone = np.zeros(n)
    for h, a in ((1, 0.55), (2, 1.0), (3, 0.6), (4, 0.35), (5, 0.2), (7, 0.1)):
        tone += a * np.sin(h * ph + rng.uniform(0, 6.28))
    tone *= wander(rng, n, 8, 45, 0.8)
    rub = circular(rng.standard_normal(n), bands((750, 0.9, 1.0), (2100, 0.8, 0.8)))
    y = 0.55 * tone / np.std(tone) + 0.8 * rub / np.std(rub) * wander(rng, n, 10, 60, 0.6)
    return circular(y, lambda f: (f > 100) * 1.0)


def tyre_landing(v, hard, dirt):
    """Two wheels arriving. One seed per variant, so a soft one and a hard one are the
    same bike landing the same way, only further."""
    rng = np.random.default_rng(6100 + v)
    n = samples(0.46 if hard else 0.32)
    gap = [0.030, 0.018, 0.045][v - 1] * (0.7 if hard else 1)
    y = np.zeros(n)
    for at, s in ((0.004, 1.0), (0.004 + gap, 0.75)):
        # The tyre: squashed air and rubber, deeper and longer the harder it is.
        y += thump(n, at, 165 if hard else 140, 68 if hard else 82, 0.055 if hard else 0.038, s)
        y += thump(n, at, 330, 215, 0.018, 0.35 * s)
    hits = [(0.004, 1.0, 0.7), (0.004 + gap, 0.7, 0.7)]
    if dirt:
        soil = bands((420, 0.8, 1.0), (1500, 0.8, 0.45))
        y += burst(rng, n, 0.004, soil, 0.004, 0.050 if hard else 0.030, 0.55 if hard else 0.40)
        y += circular(grains(rng, n, 0.02, 0.09 if hard else 0.05, 90 if hard else 40, 5.0),
                      bands((2300, 1.1, 1.0)))
        # What little of the wheel is left to hear, damped by the ground it is in.
        y += 0.05 * struck(rng, n, hits, WHEEL)
    else:
        y += burst(rng, n, 0.004, bands((1100, 0.8, 1.0), (2600, 0.9, 0.4)), 0.0008,
                   0.011 if hard else 0.007, 0.55 if hard else 0.22)
        y += (0.50 if hard else 0.14) * struck(rng, n, hits, WHEEL)
    return finish(y, tail=0.06)


def hop(v):
    # The tyres let go of the ground: a springy knock going up in pitch, not down,
    # then a breath of cloth as the rider comes up with it.
    rng = np.random.default_rng(6200 + v)
    n = samples(0.28)
    y = thump(n, 0.006, 88, 150 + 8 * v, 0.030, 1.0)
    y += thump(n, 0.006, 210, 300, 0.014, 0.35)
    y += burst(rng, n, 0.006, bands((900, 0.8, 1.0)), 0.001, 0.008, 0.18)
    y += burst(rng, n, 0.030, bands((700, 0.7, 1.0), (1900, 0.8, 0.5)), 0.035, 0.040, 0.16)
    y += 0.05 * struck(rng, n, [(0.02, 1.0, 0.3), (0.047, 0.7, 0.3)], WHEEL)
    return finish(y, tail=0.06)


def crash(v):
    """A bicycle going down: the wheel, then the bars and a pedal, then it slides and
    settles. The rim keeps ringing under it."""
    rng = np.random.default_rng(6300 + v)
    n = samples(0.95)
    bars = [[(0.055, 1.0, 0.25), (0.190, 0.55, 0.3), (0.330, 0.25, 0.3)],
            [(0.030, 0.9, 0.25), (0.120, 0.7, 0.3), (0.270, 0.4, 0.3), (0.420, 0.2, 0.3)],
            [(0.085, 1.0, 0.25), (0.235, 0.45, 0.3), (0.400, 0.3, 0.3)]][v - 1]
    y = 0.9 * struck(rng, n, bars, FRAME)
    y += 0.6 * struck(rng, n, [(0.004, 1.0, 0.6), (bars[-1][0] + 0.06, 0.35, 0.5)], WHEEL)
    y += thump(n, 0.004, 170, 75, 0.050, 1.0) + thump(n, bars[0][0], 210, 100, 0.035, 0.6)
    y += burst(rng, n, 0.004, bands((1300, 0.8, 1.0)), 0.001, 0.016, 0.4)
    y += burst(rng, n, bars[0][0] + 0.02, bands((1500, 0.9, 0.8), (3300, 1.0, 1.0)), 0.04, 0.12, 0.13)
    y += 0.3 * struck(rng, n, [(bars[0][0] + d, 0.6 - 0.12 * i, 0.12) for i, d in
                               enumerate((0.02, 0.06, 0.11, 0.18))], CHAIN_MODES)
    return finish(y, tail=0.15)


def crash_moto(v):
    """A motorbike: a hundred kilos on its side, the plastics cracking, a lever, the
    footpeg dragging."""
    rng = np.random.default_rng(6400 + v)
    n = samples(1.15)
    hits = [[(0.004, 1.0, 0.9), (0.110, 0.7, 0.7), (0.300, 0.4, 0.6)],
            [(0.004, 0.9, 0.9), (0.075, 0.9, 0.8), (0.230, 0.5, 0.6), (0.420, 0.25, 0.6)]][v - 1]
    y = 1.1 * struck(rng, n, hits, MOTO)
    y += 0.35 * struck(rng, n, [(a + 0.012, s, 0.25) for a, s, _ in hits], FRAME)
    y += 0.5 * struck(rng, n, [(a + 0.004, s, 0.4) for a, s, _ in hits[:2]], SHELL)
    for a, s, _ in hits:
        y += thump(n, a, 125, 52, 0.080, 1.3 * s)
        y += burst(rng, n, a, bands((800, 0.8, 1.0), (2300, 0.9, 0.5)), 0.001, 0.022, 0.45 * s)
    y += burst(rng, n, hits[1][0], bands((520, 0.9, 1.0), (1700, 0.9, 0.7)), 0.06, 0.20, 0.22)
    return finish(y, tail=0.2)


def crash_board(v):
    # The rider is gone and the deck flips over: wood, wood, and it rocks still.
    rng = np.random.default_rng(6500 + v)
    n = samples(0.80)
    hits = [[(0.004, 1.0, 0.35), (0.130, 0.7, 0.4), (0.225, 0.45, 0.4), (0.290, 0.3, 0.4), (0.335, 0.2, 0.4)],
            [(0.004, 0.9, 0.35), (0.085, 0.9, 0.35), (0.240, 0.5, 0.4), (0.330, 0.3, 0.4), (0.385, 0.2, 0.4)]][v - 1]
    y = struck(rng, n, hits, MAPLE)
    y += 0.4 * struck(rng, n, [(a + 0.004, s, 0.2) for a, s, _ in hits], TRUCK)
    for a, s, _ in hits:
        y += thump(n, a, 150, 88, 0.034, 0.7 * s)
        y += burst(rng, n, a, bands((1900, 0.8, 1.0)), 0.0005, 0.007, 0.28 * s)
    return finish(y, tail=0.12)


def crash_skates(v):
    # A body down, the boots knocking after it, cloth sliding along the ground.
    rng = np.random.default_rng(6600 + v)
    n = samples(0.80)
    knock = [[(0.050, 1.0, 0.6), (0.135, 0.7, 0.6), (0.300, 0.35, 0.6)],
             [(0.028, 0.8, 0.6), (0.095, 1.0, 0.6), (0.250, 0.4, 0.6)]][v - 1]
    y = thump(n, 0.004, 120, 58, 0.075, 1.3) + thump(n, 0.115, 115, 62, 0.055, 0.6)
    y += 0.7 * struck(rng, n, knock, SHELL)
    y += 0.14 * struck(rng, n, [(a, s, 0.2) for a, s, _ in knock], TRUCK)
    y += burst(rng, n, 0.004, bands((600, 0.8, 1.0)), 0.003, 0.025, 0.35)
    y += burst(rng, n, 0.090, bands((850, 0.7, 1.0), (2200, 0.8, 0.5)), 0.05, 0.15, 0.16)
    return finish(y, tail=0.15)


EXHAUST = {4: [(95, 1.4, 1.0), (240, 2.5, 0.8), (620, 3.0, 0.45), (1450, 2.5, 0.18), (3200, 2.0, 0.06)],
           2: [(180, 2.0, 0.5), (520, 4.0, 0.9), (1100, 5.0, 0.7), (2300, 3.5, 0.35), (4200, 2.5, 0.12)]}


def bangs(rng, n, times, strokes, rasp):
    """Single firings (seconds, strength) through the engine loop's own exhaust, with
    silence behind them so nothing wraps. Scaled to a peak of 1."""
    x = np.zeros(2 * n)
    m = int(0.004 * RATE)
    pulse = np.exp(-np.arange(m) / (0.0012 * RATE))
    gas = samples(0.02)
    for when, amp in times:
        o = int(when * RATE)
        x[o:o + m] += amp * pulse
        x[o:o + gas] += amp * rasp * rng.standard_normal(gas) * np.exp(-np.arange(gas) / (0.005 * RATE))

    def shape(f):
        g = np.zeros_like(f)
        for fc, q, gain in EXHAUST[strokes]:
            g += resonance(f, fc, q, gain)
        return g * (f > 25) / (1 + (f / 6000) ** 2)
    # The shape is a gain only: turned back to front it would ring before each bang, so
    # it is given the phase of a filter that answers after (minimum phase).
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / RATE)
    log = np.log(np.maximum(shape(f), 1e-4))
    c = np.fft.irfft(log, len(x))
    c[1:n] *= 2
    c[n + 1:] = 0
    y = np.fft.irfft(X * np.exp(np.fft.rfft(c)), len(x))[:n]
    return y / np.max(np.abs(y))


def engine_start(strokes):
    if strokes == 4:
        # The kick: the lever's ratchet going round, one lazy bang as the piston goes
        # over the top, and then it catches and settles to its idle.
        rng = np.random.default_rng(6700)
        n = samples(0.95)
        times = [(0.20, 0.45), (0.36, 0.8), (0.46, 1.0), (0.535, 1.0), (0.605, 0.95),
                 (0.675, 0.85), (0.75, 0.75), (0.825, 0.6)]
        y = bangs(rng, n, times, 4, 0.35)
        teeth = [(0.010 + 0.0145 * i, 0.45 + 0.03 * i, 0.15) for i in range(12)]
        y += 0.12 * struck(rng, n, teeth, CHAIN_MODES)
        y += 0.09 * struck(rng, n, [(0.215, 1.0, 0.5)], MOTO)
    else:
        # Bumped off the pedals: it is already turning, so it coughs twice and takes.
        rng = np.random.default_rng(6701)
        n = samples(0.75)
        times, at, gap = [(0.02, 0.4), (0.13, 0.6)], 0.20, 0.046
        while at < 0.66:
            times.append((at, min(1.0, 0.7 + at) * rng.uniform(0.85, 1.0)))
            at += gap
            gap = max(gap * 0.92, 0.026)
        y = bangs(rng, n, times, 2, 0.6)
    return finish(y, tail=0.16, low=35)


def engine_stop(strokes):
    if strokes == 4:
        rng = np.random.default_rng(6710)
        n = samples(0.85)
        times = [(0.01, 0.9), (0.10, 0.8), (0.20, 0.6), (0.32, 0.4), (0.47, 0.2)]
        y = bangs(rng, n, times, 4, 0.3)
        # Not enough left to get over the top: the piston rocks back, a dull clunk.
        y += 0.13 * struck(rng, n, [(0.585, 1.0, 1.2), (0.665, 0.35, 1.2)], MOTO)
    else:
        rng = np.random.default_rng(6711)
        n = samples(0.65)
        times, at, gap, amp = [], 0.01, 0.036, 0.95
        while at < 0.50:
            times.append((at, amp))
            at, gap, amp = at + gap, gap * 1.22, amp * 0.80
        y = bangs(rng, n, times, 2, 0.5)
        y += 0.05 * struck(rng, n, [(0.53, 1.0, 0.8)], MOTO)
    return finish(y, tail=0.12, low=35)


def contacts():
    """Every contact sound, at 22.05 kHz. The metal grind keeps the full rate: its top
    is what makes it steel."""
    for name, make, count in (("board_pop", board_pop, 3), ("land_wood", land_wood, 3),
                              ("land_metal", land_metal, 3), ("land_skate", land_skate, 3),
                              ("board_push", board_push, 3), ("hop", hop, 3), ("crash", crash, 3),
                              ("crash_moto", crash_moto, 2), ("crash_board", crash_board, 2),
                              ("crash_skates", crash_skates, 2)):
        for v in range(1, count + 1):
            write(f"{name}{v}.wav", make(v), rate=LOW)
    for v in (1, 2, 3):
        for hard in (False, True):
            for dirt in (False, True):
                write(f"land_{'hard' if hard else 'soft'}{'_dirt' if dirt else ''}{v}.wav",
                      tyre_landing(v, hard, dirt), rate=LOW)
    write("grind.wav", grind_metal(), loop=True, level=0.63)
    write("grind_ledge.wav", grind_ledge(), loop=True, level=0.63, rate=LOW)
    write("skid.wav", skid(False), loop=True, level=0.63, rate=LOW)
    write("skid_dirt.wav", skid(True), loop=True, level=0.63, rate=LOW)
    write("engine_start.wav", engine_start(4), rate=LOW)
    write("engine_stop.wav", engine_stop(4), rate=LOW)
    write("engine2t_start.wav", engine_start(2), rate=LOW)
    write("engine2t_stop.wav", engine_stop(2), rate=LOW)
# ---------------------------------------------------------------- the trick HUD's three cues
#
# Heard by the rider alone, over everything the ride itself makes, many times a minute: so
# they are short, soft at the front, and made of the park's own materials rather than a
# game's jingles. The landing is a wooden knock with a small struck bar over it; the bank is
# three bars going up a pentatonic step at a time (E, G, B) with a bright last one; the loss
# is a slack bar sliding down over a dull thud.

def bar_note(f, dur, tau, bright=0.35):
    """A small struck metal bar: a free bar's partials (1, 2.756, 5.404), the high ones short."""
    t = np.arange(int(dur * RATE)) / RATE
    y = np.sin(2 * math.pi * f * t) * np.exp(-t / tau)
    y += bright * np.sin(2 * math.pi * f * 2.756 * t + 0.4) * np.exp(-t / (tau * 0.35))
    y += bright * 0.4 * np.sin(2 * math.pi * f * 5.404 * t + 1.1) * np.exp(-t / (tau * 0.14))
    return y * np.minimum(1, t / 0.0015)


def thud(f, dur, tau, seed):
    """A dull knock: a low tone falling a little in pitch, and a breath of low noise."""
    rng = np.random.default_rng(seed)
    t = np.arange(int(dur * RATE)) / RATE
    phase = 2 * math.pi * f * (t + 0.35 * 0.02 * (1 - np.exp(-t / 0.02)))
    n = rng.standard_normal(len(t))
    n = n - onepole_hp(n, 700)
    return (np.sin(phase) * np.exp(-t / tau) + 0.5 * n * np.exp(-t / (tau * 0.4))) * np.minimum(1, t / 0.001)


def mixed(dur, parts):
    """`parts` is [(start s, gain, sound)]; every part's end is faded, so none clicks."""
    y = np.zeros(int(dur * RATE))
    tail = int(0.03 * RATE)
    for at, gain, x in parts:
        o = int(at * RATE)
        x = x[: len(y) - o].copy()
        x[-tail:] *= np.linspace(1, 0, tail)
        y[o: o + len(x)] += gain * x
    return y


def trick_landed():
    return mixed(0.22, [(0.0, 0.8, thud(210, 0.12, 0.028, 6001)), (0.012, 0.55, bar_note(987.8, 0.2, 0.055))])


def combo_bank():
    return mixed(0.72, [(0.0, 0.7, bar_note(659.3, 0.4, 0.11)), (0.085, 0.75, bar_note(784.0, 0.4, 0.12)),
                        (0.17, 1.0, bar_note(987.8, 0.55, 0.17, 0.5)), (0.17, 0.35, bar_note(1975.5, 0.5, 0.12))])


def combo_lost():
    t = np.arange(int(0.42 * RATE)) / RATE
    f = 330 * np.exp(-t * 1.9)
    slide = np.sin(2 * math.pi * np.cumsum(f) / RATE) + 0.3 * np.sin(2 * math.pi * np.cumsum(f * 2.756) / RATE)
    slide *= np.exp(-t / 0.13) * np.minimum(1, t / 0.003)
    return mixed(0.5, [(0.0, 1.0, thud(95, 0.3, 0.07, 6003)), (0.02, 0.6, slide)])


def trick_cues():
    write("trick_landed.wav", trick_landed(), level=0.63)
    write("combo_bank.wav", combo_bank(), level=0.71)
    write("combo_lost.wav", combo_lost(), level=0.71)


def main():
    global OUT
    if len(sys.argv) > 1:
        OUT = sys.argv[1]
    os.makedirs(OUT, exist_ok=True)
    # The old ring-ring had three; this one has four.
    for v in range(1, 5):
        write(f"bell{v}.wav", bell(v))
    for v in (1, 2):
        write(f"horn{v}.wav", horn(v))
    for v in (1, 2, 3):
        write(f"tick{v}.wav", tick(v))
    write("freewheel.wav", freewheel(), loop=True, level=0.71)
    write("chain.wav", chain(), loop=True, level=0.63)
    for v in (1, 2):
        write(f"shift{v}.wav", shift(v))
    for v in (1, 2, 3):
        write(f"chainslap{v}.wav", chainslap(v))
    write("kickstand_down.wav", kickstand(True))
    write("kickstand_up.wav", kickstand(False))
    write("engine_4t.wav", engine_4t(), loop=True, level=0.71)
    write("engine_2t.wav", engine_2t(), loop=True, level=0.71)
    write("motor.wav", motor(), loop=True, level=0.71)
    write("roll_tyre.wav", roll(5001, [(110, 1.2, 1.0), (420, 1.0, 0.35), (1500, 0.9, 0.06)], 0),
          loop=True, level=0.63)
    write("roll_wheel.wav", roll(5002, [(160, 1.0, 0.6), (900, 0.8, 0.5), (2600, 1.0, 0.25)], 900),
          loop=True, level=0.63)
    contacts()
    trick_cues()


if __name__ == "__main__":
    sys.exit(main())
