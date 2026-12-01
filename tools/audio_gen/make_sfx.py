#!/usr/bin/env python3
"""Generate the Tides of Brass sound effects in code (no samples, no licences).

Output: 16-bit mono 44.1 kHz WAVs in godot/assets/audio/sfx/ plus manifest.json.
Standard library only. Every cue has its own fixed random seed (crc32 of its
name), so output is byte-identical between runs and adding a cue does not
change the others.

    python3 tools/audio_gen/make_sfx.py            # generate + check
    python3 tools/audio_gen/make_sfx.py --only ui_click,coin_gain
"""
import argparse
import json
import math
import os
import random
import sys
import zlib
from array import array

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
OUT_DIR = os.path.join(ROOT, "godot", "assets", "audio", "sfx")
RES_DIR = "res://assets/audio/sfx"

SR = 44100
TAU = 2.0 * math.pi


# ---------------------------------------------------------------- primitives

def ns(sec):
    return max(1, int(round(sec * SR)))


def zeros(sec):
    return [0.0] * ns(sec)


def _val(v, t):
    return v(t) if callable(v) else v


def noise(sec, rng):
    u = rng.uniform
    return [u(-1.0, 1.0) for _ in range(ns(sec))]


def brown(sec, rng, leak=0.995):
    out, y = [], 0.0
    u = rng.uniform
    for _ in range(ns(sec)):
        y = leak * y + u(-1.0, 1.0) * 0.1
        out.append(y)
    return out


def osc(sec, freq, shape="sine", phase=0.0):
    """freq: Hz or callable(t)->Hz. Shapes: sine, tri, square, saw."""
    out, ph = [], phase
    n = ns(sec)
    for i in range(n):
        t = i / SR
        f = _val(freq, t)
        if shape == "sine":
            s = math.sin(TAU * ph)
        elif shape == "tri":
            s = 4.0 * abs(ph - math.floor(ph + 0.5)) - 1.0
        elif shape == "square":
            s = 1.0 if (ph % 1.0) < 0.5 else -1.0
        else:  # saw
            s = 2.0 * (ph - math.floor(ph + 0.5))
        out.append(s)
        ph += f / SR
    return out


def env_exp(sec, decay, attack=0.002, delay=0.0):
    """Linear attack then exponential decay (time constant `decay`)."""
    out = []
    for i in range(ns(sec)):
        t = i / SR - delay
        if t < 0:
            out.append(0.0)
        elif t < attack:
            out.append(t / attack)
        else:
            out.append(math.exp(-(t - attack) / decay))
    return out


def env_adsr(sec, a, d, s, r, hold):
    """Attack, decay to sustain level s, hold until `hold`, then release r."""
    out = []
    for i in range(ns(sec)):
        t = i / SR
        if t < a:
            v = t / a
        elif t < a + d:
            v = 1.0 - (1.0 - s) * (t - a) / d
        elif t < hold:
            v = s
        else:
            v = s * math.exp(-(t - hold) / r)
        out.append(v)
    return out


def env_curve(sec, points):
    """Piecewise-linear envelope from [(t, level), ...]."""
    out = []
    j = 0
    for i in range(ns(sec)):
        t = i / SR
        while j < len(points) - 2 and t > points[j + 1][0]:
            j += 1
        (t0, v0), (t1, v1) = points[j], points[j + 1]
        if t <= t0:
            out.append(v0)
        elif t >= t1:
            out.append(v1)
        else:
            out.append(v0 + (v1 - v0) * (t - t0) / (t1 - t0))
    return out


def mul(a, b):
    return [x * y for x, y in zip(a, b)]


def gain(a, g):
    return [x * g for x in a]


def place(dst, src, at=0.0, g=1.0):
    """Add src into dst starting at `at` seconds (dst grows if needed)."""
    o = int(round(at * SR))
    need = o + len(src)
    if need > len(dst):
        dst.extend([0.0] * (need - len(dst)))
    for i, x in enumerate(src):
        dst[o + i] += x * g
    return dst


def svf(x, fc, q=0.707, mode="low"):
    """TPT state-variable filter. fc: Hz or callable(t). mode low/band/high."""
    k = 1.0 / q
    ic1 = ic2 = 0.0
    out = []
    a1 = a2 = a3 = 0.0
    dyn = callable(fc)
    for i, v0 in enumerate(x):
        if i == 0 or (dyn and (i & 31) == 0):
            f = min(max(_val(fc, i / SR), 10.0), SR * 0.45)
            g = math.tan(math.pi * f / SR)
            a1 = 1.0 / (1.0 + g * (g + k))
            a2 = g * a1
            a3 = g * a2
        v3 = v0 - ic2
        v1 = a1 * ic1 + a2 * v3
        v2 = ic2 + a2 * ic1 + a3 * v3
        ic1 = 2.0 * v1 - ic1
        ic2 = 2.0 * v2 - ic2
        if mode == "low":
            out.append(v2)
        elif mode == "band":
            out.append(v1)
        else:
            out.append(v0 - k * v1 - v2)
    return out


def lp(x, fc, q=0.707):
    return svf(x, fc, q, "low")


def hp(x, fc, q=0.707):
    return svf(x, fc, q, "high")


def bp(x, fc, q=1.0):
    return svf(x, fc, q, "band")


def soft_clip(x, drive=1.5):
    t = math.tanh(drive)
    return [math.tanh(v * drive) / t for v in x]


def midi(n):
    return 440.0 * 2.0 ** ((n - 69) / 12.0)


# ------------------------------------------------------------ building blocks

def boom(rng, sec, body_hz=60.0, decay=0.25, bright=1800.0, crack=0.5):
    """Cannon / explosion: sine thump + falling low-passed noise + crack."""
    out = zeros(sec)
    thump = osc(sec, lambda t: body_hz * (1.0 + 1.5 * math.exp(-t / 0.03)))
    place(out, mul(thump, env_exp(sec, decay * 0.8, 0.001)), 0, 0.9)
    rumble = lp(noise(sec, rng), lambda t: 120 + bright * math.exp(-t / 0.06), 0.9)
    place(out, mul(rumble, env_exp(sec, decay, 0.002)), 0, 2.2)
    if crack:
        c = hp(noise(0.03, rng), 2500)
        place(out, mul(c, env_exp(0.03, 0.006, 0.0005)), 0, crack)
    return soft_clip(out, 1.3)


def crackles(rng, sec, count, lo=400, hi=2500, start=0.0, spread=None, g=1.0):
    """Splintering wood: many short band-passed noise ticks."""
    out = zeros(sec)
    spread = spread if spread is not None else sec * 0.6
    for _ in range(count):
        at = start + rng.random() ** 1.6 * spread
        d = rng.uniform(0.008, 0.035)
        tick = bp(noise(d * 3, rng), rng.uniform(lo, hi), rng.uniform(2, 5))
        place(out, mul(tick, env_exp(d * 3, d, 0.0005)), at, g * rng.uniform(0.4, 1.0))
    return out[:ns(sec)]


def splash(rng, sec, decay=0.18, lo=900.0, hi=4000.0, drops=8):
    out = zeros(sec)
    hiss = bp(noise(sec, rng), lambda t: hi - (hi - lo) * min(1.0, t / sec), 0.8)
    place(out, mul(hiss, env_exp(sec, decay, 0.015)), 0, 1.4)
    body = lp(noise(sec, rng), 500)
    place(out, mul(body, env_exp(sec, decay * 0.6, 0.005)), 0, 1.2)
    for _ in range(drops):
        place(out, bubble(rng, rng.uniform(700, 1600), rng.uniform(0.02, 0.05)),
              rng.uniform(0.05, sec * 0.7), rng.uniform(0.08, 0.2))
    return out[:ns(sec)]


def bubble(rng, f0, d):
    """Rising-pitch decaying sine (the classic 'bloop')."""
    sec = d * 4
    tone = osc(sec, lambda t: f0 * (1.0 + 6.0 * t))
    return mul(tone, env_exp(sec, d, 0.002))


def metal(rng, sec, f0, decay=0.25, partials=(1.0, 2.32, 4.25, 6.63, 9.38)):
    """Inharmonic struck metal (clang / bell)."""
    out = zeros(sec)
    for i, r in enumerate(partials):
        a = 1.0 / (1.0 + i * 0.7)
        d = decay / (1.0 + i * 0.5)
        place(out, mul(osc(sec, f0 * r * rng.uniform(0.998, 1.002), phase=rng.random()),
                       env_exp(sec, d, 0.0008)), 0, a)
    return out


def creak(rng, sec, rate=(35, 80, 45), res=(520, 1150), jitter=0.25):
    """Stick-slip wooden creak: jittery pulse train through resonators."""
    n = ns(sec)
    pulses = [0.0] * n
    t = 0.0
    r0, r1, r2 = rate
    while t < sec:
        u = t / sec
        r = r0 + (r1 - r0) * (u * 2) if u < 0.5 else r1 + (r2 - r1) * (u - 0.5) * 2
        i = int(t * SR)
        if i < n:
            pulses[i] = rng.uniform(0.6, 1.0)
        t += (1.0 / r) * (1.0 + rng.uniform(-jitter, jitter))
    out = zeros(sec)
    for k, f in enumerate(res):
        place(out, bp(pulses, f * rng.uniform(0.97, 1.03), 12.0), 0, 1.0 / (k + 1))
    place(out, lp(pulses, 300), 0, 0.6)
    return out


def whoosh(rng, sec, f_lo, f_hi, q=1.2, peak_at=0.5):
    def fc(t):
        u = t / sec
        return f_lo + (f_hi - f_lo) * math.sin(math.pi * min(1.0, u)) ** 1.5
    sig = bp(noise(sec, rng), fc, q)
    e = env_curve(sec, [(0, 0), (sec * peak_at, 1.0), (sec, 0)])
    return mul(sig, e)


def tone(sec, f, shape="sine", decay=0.1, attack=0.003, bright=None):
    s = osc(sec, f, shape)
    if bright:
        s = lp(s, bright)
    return mul(s, env_exp(sec, decay, attack))


def brass(sec, f, hold, bright=2400.0, vib=0.006):
    """Retro brass: saw with vibrato and a filter that opens on the attack."""
    s = osc(sec, lambda t: f * (1.0 + vib * math.sin(TAU * 5.5 * t) * min(1, t / 0.15)), "saw")
    s = lp(s, lambda t: 400 + bright * min(1.0, t / 0.05) * (0.7 + 0.3 * math.exp(-t / 0.2)), 1.2)
    return mul(s, env_adsr(sec, 0.02, 0.08, 0.75, 0.08, hold))


def click(rng, f=3000.0, d=0.004):
    return mul(bp(noise(d * 4, rng), f, 2.0), env_exp(d * 4, d, 0.0003))


# ---------------------------------------------------------------- cue library

def cue_cannon_fire(rng, variant):
    body = [58, 66, 52][variant]
    decay = [0.22, 0.19, 0.26][variant]
    out = boom(rng, 0.85, body_hz=body, decay=decay, bright=[1800, 2200, 1500][variant])
    # short echo off the water
    place(out, lp(out[: ns(0.4)], 700), 0.09 + 0.02 * variant, 0.18)
    return out[: ns(0.85)]


def cue_cannon_heavy(rng):
    out = zeros(1.25)
    place(out, boom(rng, 1.1, 48, 0.32, 1600, 0.6), 0.0, 1.0)
    place(out, boom(rng, 1.0, 55, 0.28, 1900, 0.4), 0.07, 0.8)
    place(out, boom(rng, 0.9, 44, 0.30, 1400, 0.3), 0.15, 0.6)
    place(out, lp(brown(1.25, rng), 160), 0.0, 0.7)
    out = mul(out[: ns(1.25)], env_curve(1.25, [(0, 1), (0.6, 0.8), (1.25, 0)]))
    return soft_clip(out, 1.6)


def cue_shot_hit(rng):
    sec = 0.55
    out = zeros(sec)
    place(out, mul(osc(sec, lambda t: 110 * (1 + math.exp(-t / 0.02))), env_exp(sec, 0.07)), 0, 1.0)
    place(out, mul(lp(noise(sec, rng), 900), env_exp(sec, 0.05)), 0, 1.0)
    place(out, crackles(rng, sec, 34, 350, 2200, 0.005, 0.28), 0, 1.1)
    place(out, crackles(rng, sec, 10, 1500, 4000, 0.03, 0.2), 0, 0.5)
    return out[: ns(sec)]


def cue_shot_miss_splash(rng):
    sec = 0.8
    out = zeros(sec)
    place(out, mul(hp(noise(0.05, rng), 1500), env_exp(0.05, 0.01)), 0, 0.3)  # whistle-in tick
    place(out, splash(rng, sec - 0.02, 0.17, 900, 4200, 10), 0.02, 1.0)
    return out[: ns(sec)]


def cue_collision(rng):
    sec = 0.6
    out = zeros(sec)
    place(out, mul(osc(sec, lambda t: 72 * (1 + 0.6 * math.exp(-t / 0.03))), env_exp(sec, 0.12)), 0, 1.0)
    place(out, mul(lp(noise(sec, rng), 400), env_exp(sec, 0.08, 0.004)), 0, 1.3)
    place(out, crackles(rng, sec, 8, 250, 900, 0.01, 0.15), 0, 0.5)
    place(out, creak(rng, 0.3, (60, 40, 30), (380, 820)), 0.12, 0.15)
    return out[: ns(sec)]


def cue_ram(rng):
    sec = 0.95
    out = zeros(sec)
    place(out, mul(osc(sec, lambda t: 58 * (1 + 0.8 * math.exp(-t / 0.04))), env_exp(sec, 0.18)), 0, 1.0)
    place(out, mul(lp(noise(sec, rng), 600), env_exp(sec, 0.14, 0.004)), 0, 1.4)
    place(out, crackles(rng, sec, 60, 300, 2600, 0.01, 0.5), 0, 1.0)
    place(out, creak(rng, 0.5, (70, 35, 25), (420, 900)), 0.3, 0.25)
    return soft_clip(out[: ns(sec)], 1.4)


def cue_island_scrape(rng):
    sec = 0.85
    grit = [0.0] * ns(sec)
    for i in range(len(grit)):
        if rng.random() < 0.012:
            grit[i] = rng.uniform(-1, 1)
    out = zeros(sec)
    rough = bp(noise(sec, rng), lambda t: 500 - 200 * t, 1.5)
    place(out, rough, 0, 0.8)
    place(out, bp(grit, 900, 1.5), 0, 3.0)
    place(out, lp(brown(sec, rng), 200), 0, 0.8)
    wob = [0.6 + 0.4 * abs(math.sin(TAU * 7 * i / SR)) for i in range(ns(sec))]
    out = mul(mul(out, wob), env_curve(sec, [(0, 0), (0.05, 1), (0.55, 0.8), (sec, 0)]))
    return out


def cue_reef_scrape(rng):
    sec = 0.75
    grit = [0.0] * ns(sec)
    for i in range(len(grit)):
        if rng.random() < 0.02:
            grit[i] = rng.uniform(-1, 1)
    out = zeros(sec)
    place(out, bp(noise(sec, rng), lambda t: 2200 + 500 * math.sin(TAU * 3 * t), 2.5), 0, 0.7)
    place(out, bp(grit, 3000, 1.2), 0, 2.5)
    place(out, crackles(rng, sec, 25, 1500, 5000, 0.02, 0.6), 0, 0.5)
    place(out, splash(rng, sec, 0.2, 600, 2500, 3), 0, 0.25)
    out = mul(out, env_curve(sec, [(0, 0), (0.03, 1), (0.45, 0.7), (sec, 0)]))
    return out


def cue_mine_explode(rng):
    sec = 1.35
    out = zeros(sec)
    place(out, boom(rng, sec, 42, 0.38, 2600, 0.7), 0, 1.0)
    place(out, boom(rng, 1.0, 36, 0.3, 1200, 0.0), 0.05, 0.7)
    place(out, crackles(rng, sec, 40, 800, 5000, 0.02, 0.5), 0, 0.35)
    place(out, splash(rng, 1.0, 0.35, 500, 3000, 14), 0.25, 0.45)  # water column falls back
    out = mul(out[: ns(sec)], env_curve(sec, [(0, 1), (0.9, 0.7), (sec, 0)]))
    return soft_clip(out, 1.7)


def cue_mine_drop(rng):
    sec = 0.5
    out = zeros(sec)
    place(out, mul(osc(0.2, lambda t: 420 * math.exp(-t / 0.06) + 120), env_exp(0.2, 0.05)), 0, 0.9)
    place(out, splash(rng, 0.45, 0.07, 600, 2500, 4), 0.01, 0.5)
    place(out, metal(rng, 0.3, 310, 0.06), 0.0, 0.15)  # chain clink
    return out[: ns(sec)]


def cue_sink(rng):
    sec = 1.9
    out = zeros(sec)
    place(out, creak(rng, 0.75, (25, 55, 18), (330, 700, 1300)), 0.0, 0.7)
    place(out, mul(lp(brown(sec, rng), lambda t: 200 + 500 * math.sin(math.pi * t / sec)),
                   env_curve(sec, [(0, 0), (0.5, 1), (1.4, 0.9), (sec, 0)])), 0, 1.2)
    t = 0.45
    while t < 1.6:
        place(out, bubble(rng, rng.uniform(180, 520), rng.uniform(0.03, 0.07)), t, rng.uniform(0.25, 0.6))
        t += rng.uniform(0.02, 0.09)
    place(out, splash(rng, 0.7, 0.2, 500, 2500, 6), 1.15, 0.6)
    return out[: ns(sec)]


def cue_current_push(rng):
    sec = 0.9
    out = zeros(sec)
    place(out, whoosh(rng, sec, 300, 1300, 1.0), 0, 1.0)
    place(out, whoosh(rng, sec, 900, 2600, 2.0, 0.6), 0, 0.4)
    place(out, lp(brown(sec, rng), 180), 0, 0.4)
    for _ in range(5):
        place(out, bubble(rng, rng.uniform(500, 900), 0.03), rng.uniform(0.2, 0.7), 0.06)
    return mul(out[: ns(sec)], env_curve(sec, [(0, 0), (0.3, 1), (sec, 0)]))


def cue_move_sail(rng):
    sec = 0.65
    out = whoosh(rng, sec, 250, 900, 0.8, 0.45)
    flap = mul(lp(noise(0.12, rng), 600), env_exp(0.12, 0.03))
    place(out, flap, 0.08, 0.5)
    return out[: ns(sec)]


def cue_turn_creak(rng):
    sec = 0.6
    out = creak(rng, sec, (30, 70, 40), (480, 1050, 1900))
    return mul(out, env_curve(sec, [(0, 0), (0.04, 1), (0.45, 0.8), (sec, 0)]))


def cue_smoke(rng):
    sec = 0.55
    out = zeros(sec)
    place(out, mul(bp(noise(sec, rng), lambda t: 700 - 400 * t / sec, 0.7), env_exp(sec, 0.12, 0.02)), 0, 1.0)
    place(out, mul(lp(noise(sec, rng), 250), env_exp(sec, 0.08, 0.01)), 0, 0.7)
    return out


def cue_boarding(rng):
    sec = 1.05
    out = zeros(sec)
    for _ in range(9):  # footsteps / scuffle
        at = rng.uniform(0.0, 0.8)
        place(out, mul(lp(noise(0.08, rng), rng.uniform(300, 700)), env_exp(0.08, 0.02)), at, rng.uniform(0.3, 0.6))
    place(out, whoosh(rng, 0.3, 600, 2200, 1.0), 0.05, 0.3)
    for at, f in ((0.18, 880), (0.42, 1040), (0.63, 930)):  # cutlass clangs
        place(out, metal(rng, 0.4, f * rng.uniform(0.98, 1.02), 0.12, (1.0, 2.76, 5.4, 8.93)), at, 0.55)
        place(out, click(rng, 5000, 0.003), at, 0.4)
    return out[: ns(sec)]


def cue_steal(rng):
    sec = 0.32
    out = whoosh(rng, sec, 1500, 6000, 1.5, 0.35)
    place(out, click(rng, 2500, 0.004), 0.0, 0.5)
    place(out, click(rng, 1800, 0.006), 0.22, 0.5)
    return out[: ns(sec)]


def coin_blip(rng, notes, step, sec):
    out = zeros(sec)
    for k, n in enumerate(notes):
        f = midi(n)
        s = mul(osc(sec - k * step, f, "square"), env_exp(sec - k * step, 0.09, 0.002))
        place(out, lp(s, 5000), k * step, 0.35)
        place(out, metal(rng, sec - k * step, f, 0.12, (1.0, 2.0, 3.01, 4.2)), k * step, 0.5)
    return out[: ns(sec)]


def cue_coin_gain(rng):
    return coin_blip(rng, [83, 88], 0.07, 0.4)  # B5 -> E6


def cue_catch_up_coin(rng):
    return coin_blip(rng, [76, 79, 84], 0.065, 0.5)  # E5 G5 C6, warmer "help" chime


def cue_buy_card(rng):
    sec = 0.55
    out = zeros(sec)
    place(out, coin_blip(rng, [79, 86], 0.05, 0.35), 0.0, 0.8)  # coins paid
    place(out, whoosh(rng, 0.22, 1200, 4500, 1.4, 0.4), 0.2, 0.7)  # card slides in
    place(out, click(rng, 1500, 0.005), 0.42, 0.6)
    return out[: ns(sec)]


def card_flip(rng):
    sec = 0.09
    s = whoosh(rng, sec, 1500, 5000, 1.5, 0.3)
    place(s, click(rng, 2200, 0.004), 0.06, 0.8)
    return s[: ns(sec)]


def cue_market_refill(rng):
    sec = 0.42
    out = zeros(sec)
    for k in range(3):
        place(out, card_flip(rng), k * 0.1, 1.0 - 0.15 * k)
    return out[: ns(sec)]


def cue_market_shuffle(rng):
    sec = 0.85
    out = zeros(sec)
    t = 0.03
    while t < 0.7:  # riffle: accelerating tiny clicks
        place(out, click(rng, rng.uniform(2500, 4500), 0.0015), t, rng.uniform(0.4, 0.8))
        t += 0.028 * (1.0 - 0.6 * t / 0.7) * rng.uniform(0.7, 1.3)
    place(out, whoosh(rng, 0.7, 2000, 5000, 1.0, 0.7), 0.02, 0.25)
    place(out, mul(lp(noise(0.1, rng), 800), env_exp(0.1, 0.02)), 0.72, 0.6)  # squared up
    return out[: ns(sec)]


def cue_ui_click(rng):
    sec = 0.06
    out = zeros(sec)
    place(out, click(rng, 3500, 0.002), 0, 0.6)
    place(out, tone(0.05, 1250, "tri", 0.012, 0.001), 0, 0.6)
    return out[: ns(sec)]


def cue_ui_hover(rng):
    return tone(0.05, 2100, "sine", 0.012, 0.003)


def cue_card_pick(rng):
    sec = 0.16
    out = whoosh(rng, 0.14, 1800, 4500, 1.5, 0.3)
    place(out, tone(0.08, lambda t: 700 + 3000 * t, "tri", 0.02), 0.0, 0.25)
    return out[: ns(sec)] + [0.0] * max(0, ns(sec) - len(out))


def cue_card_drop(rng):
    sec = 0.16
    out = zeros(sec)
    place(out, mul(lp(noise(sec, rng), 900), env_exp(sec, 0.02, 0.001)), 0, 1.0)
    place(out, tone(0.1, 180, "sine", 0.025, 0.001), 0, 0.6)
    place(out, click(rng, 2500, 0.003), 0, 0.4)
    return out[: ns(sec)]


def cue_lock_in(rng):
    sec = 0.4
    out = zeros(sec)
    place(out, mul(lp(noise(0.08, rng), 700), env_exp(0.08, 0.015)), 0, 0.8)  # clunk
    place(out, tone(0.1, 110, "sine", 0.03, 0.001), 0, 0.6)
    place(out, lp(tone(0.3, midi(67), "square", 0.06), 3000), 0.04, 0.25)
    place(out, lp(tone(0.3, midi(74), "square", 0.09), 3000), 0.12, 0.3)
    return out[: ns(sec)]


def cue_choice_open(rng):
    sec = 0.35
    out = zeros(sec)
    for k, n in enumerate([72, 76, 79, 84]):
        place(out, tone(0.25, midi(n), "tri", 0.07, 0.004), k * 0.045, 0.4)
    place(out, whoosh(rng, 0.2, 800, 3000, 1.2, 0.5), 0, 0.3)
    return out[: ns(sec)]


def cue_turn_start(rng):
    """Ship's bell, two strikes ('ding-ding')."""
    sec = 1.3
    out = zeros(sec)
    partials = (0.5, 1.0, 1.183, 1.506, 2.0, 2.514, 2.662, 3.011)
    for at, g in ((0.0, 1.0), (0.32, 0.85)):
        b = metal(rng, sec - at, 780, 0.4, partials)
        place(out, b, at, g)
        place(out, click(rng, 4000, 0.002), at, 0.3)
    return out[: ns(sec)]


def cue_game_over_win(rng):
    sec = 1.6
    out = zeros(sec)
    seq = [(0.00, 67, 0.13), (0.15, 67, 0.08), (0.25, 72, 0.13), (0.40, 76, 0.13), (0.55, 79, 0.85)]
    for at, n, hold in seq:
        d = min(sec - at, hold + 0.4)
        place(out, brass(d, midi(n), hold), at, 0.5)
        place(out, brass(d, midi(n - 12), hold, 1200), at, 0.25)
    place(out, metal(rng, 1.0, midi(91), 0.35, (1.0, 2.76, 5.4)), 0.55, 0.1)  # cymbal-ish shimmer
    return out[: ns(sec)]


def cue_game_over_lose(rng):
    sec = 1.7
    out = zeros(sec)
    seq = [(0.00, 67, 0.25), (0.30, 66, 0.25), (0.60, 65, 0.25), (0.90, 64, 0.4)]
    for at, n, hold in seq:
        d = min(sec - at, hold + 0.4)
        f = midi(n)
        last = n == 64
        fr = (lambda t, f=f: f * (1.0 - 0.03 * min(1.0, t / 0.6))) if last else f
        s = osc(d, fr, "saw")
        s = lp(s, 900, 1.0)
        place(out, mul(s, env_adsr(d, 0.03, 0.1, 0.7, 0.15, hold)), at, 0.5)
        place(out, mul(lp(osc(d, f / 2, "tri"), 600), env_adsr(d, 0.03, 0.1, 0.7, 0.15, hold)), at, 0.3)
    return out[: ns(sec)]


def cue_notify(rng):
    sec = 0.45
    out = zeros(sec)
    place(out, metal(rng, 0.4, midi(81), 0.12, (1.0, 2.0, 3.0)), 0.0, 0.5)
    place(out, metal(rng, 0.35, midi(88), 0.14, (1.0, 2.0, 3.0)), 0.1, 0.5)
    return out[: ns(sec)]


# name -> (builder, variants, peak dBFS, description)
CUES = {
    "cannon_fire": (cue_cannon_fire, 3, -3.0, "Single broadside cannon shot. Pick a variant at random."),
    "cannon_heavy": (cue_cannon_heavy, 1, -3.0, "Heavy Broadside: rolling triple boom."),
    "shot_hit": (cue_shot_hit, 1, -3.0, "Shot strikes a hull: thud and splintering wood."),
    "shot_miss_splash": (cue_shot_miss_splash, 1, -3.0, "Shot misses and lands in the water."),
    "collision": (cue_collision, 1, -3.0, "Two ships bump: dull hull thud."),
    "ram": (cue_ram, 1, -3.0, "Ram: bigger thud with heavy wood crunch."),
    "island_scrape": (cue_island_scrape, 1, -3.0, "Hull grinds against an island (low, rocky)."),
    "reef_scrape": (cue_reef_scrape, 1, -3.0, "Hull scrapes over a reef (higher, gritty, wet)."),
    "mine_explode": (cue_mine_explode, 1, -3.0, "Mine detonates: deep boom and falling water."),
    "mine_drop": (cue_mine_drop, 1, -3.0, "Mine dropped overboard: plop and chain clink."),
    "sink": (cue_sink, 1, -3.0, "Flagship sinks: creak, gurgling bubbles, final splash."),
    "current_push": (cue_current_push, 1, -3.0, "Current pushes a ship: water swoosh."),
    "move_sail": (cue_move_sail, 1, -12.0, "Ship moves under sail: soft whoosh (quiet; plays often)."),
    "turn_creak": (cue_turn_creak, 1, -3.0, "Ship turns: wooden creak."),
    "smoke": (cue_smoke, 1, -3.0, "Smoke cloud: soft puff."),
    "boarding": (cue_boarding, 1, -3.0, "Boarding party: scuffle and cutlass clangs."),
    "steal": (cue_steal, 1, -3.0, "Card stolen: quick card swipe."),
    "coin_gain": (cue_coin_gain, 1, -3.0, "Coin gained (buoy or card coin): two-note blip."),
    "catch_up_coin": (cue_catch_up_coin, 1, -3.0, "Catch-up coin: warmer three-note chime."),
    "buy_card": (cue_buy_card, 1, -3.0, "Card bought: coins paid, card slides in."),
    "market_refill": (cue_market_refill, 1, -3.0, "Market slots refill: three card flips."),
    "market_shuffle": (cue_market_shuffle, 1, -3.0, "Market discard shuffled into the deck: riffle."),
    "ui_click": (cue_ui_click, 1, -6.0, "UI button press."),
    "ui_hover": (cue_ui_hover, 1, -20.0, "UI hover tick (very quiet)."),
    "card_pick": (cue_card_pick, 1, -6.0, "Pick up a card while planning."),
    "card_drop": (cue_card_drop, 1, -6.0, "Place a card on a mat slot."),
    "lock_in": (cue_lock_in, 1, -3.0, "Plan locked in: clunk and confirm tone."),
    "choice_open": (cue_choice_open, 1, -6.0, "A choice dialog opens: rising arpeggio."),
    "turn_start": (cue_turn_start, 1, -3.0, "New turn: ship's bell, two strikes."),
    "game_over_win": (cue_game_over_win, 1, -3.0, "Victory: short brass fanfare."),
    "game_over_lose": (cue_game_over_lose, 1, -3.0, "Defeat: falling minor phrase."),
    "notify": (cue_notify, 1, -6.0, "General notification chime."),
}


# ------------------------------------------------------------------ finishing

def finish(x, peak_db, fade_in=0.002, fade_out=None):
    # DC-blocking high-pass (one pole, ~20 Hz)
    R = 1.0 - TAU * 20.0 / SR
    y, x1, y1 = [], 0.0, 0.0
    for v in x:
        y1 = v - x1 + R * y1
        x1 = v
        y.append(y1)
    m = sum(y) / len(y)
    y = [v - m for v in y]
    n = len(y)
    if fade_out is None:  # ~10% of the length, 5-120 ms
        fade_out = min(0.12, max(0.005, 0.1 * n / SR))
    fi, fo = ns(fade_in), ns(fade_out)
    for i in range(min(fi, n)):
        y[i] *= i / fi
    for i in range(min(fo, n)):
        y[n - 1 - i] *= i / fo
    peak = max(abs(v) for v in y) or 1.0
    g = 10.0 ** (peak_db / 20.0) / peak
    return [v * g for v in y]


def write_wav(path, samples):
    import wave
    data = array("h", (max(-32767, min(32767, int(round(v * 32767.0)))) for v in samples))
    if sys.byteorder == "big":
        data.byteswap()
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(data.tobytes())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", help="comma-separated cue names to regenerate")
    ap.add_argument("--no-check", action="store_true", help="skip the WAV check table")
    args = ap.parse_args()
    only = set(args.only.split(",")) if args.only else None

    os.makedirs(OUT_DIR, exist_ok=True)
    manifest_path = os.path.join(OUT_DIR, "manifest.json")
    manifest = {"sample_rate": SR, "format": "wav pcm16 mono", "cues": {}}
    if only and os.path.exists(manifest_path):
        with open(manifest_path, encoding="utf-8") as f:
            manifest = json.load(f)

    for name, (fn, variants, peak_db, desc) in CUES.items():
        if only and name not in only:
            continue
        files, durs = [], []
        for v in range(variants):
            rng = random.Random(zlib.crc32(f"{name}:{v}".encode()))
            raw = fn(rng, v) if variants > 1 else fn(rng)
            samples = finish(raw, peak_db)
            fname = f"{name}_{v + 1}.wav" if variants > 1 else f"{name}.wav"
            write_wav(os.path.join(OUT_DIR, fname), samples)
            files.append(f"{RES_DIR}/{fname}")
            durs.append(round(len(samples) / SR, 3))
            print(f"  wrote {fname}")
        manifest["cues"][name] = {
            "files": files,
            "duration": max(durs),
            "peak_db": peak_db,
            "description": desc,
        }

    with open(manifest_path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    print(f"  wrote manifest.json ({len(manifest['cues'])} cues)")

    if not args.no_check:
        sys.path.insert(0, HERE)
        import check_sfx
        return check_sfx.main([OUT_DIR])
    return 0


if __name__ == "__main__":
    sys.exit(main())
