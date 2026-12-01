#!/usr/bin/env python3
"""Sanity-check the generated SFX WAVs (no listening required).

Checks each WAV for: valid 16-bit mono 44.1 kHz header, duration, peak and
RMS level (dBFS), DC offset, silence, clicks at the start/end, and that
manifest.json lists exactly the files on disk. Exit code 1 on any failure.

    python3 tools/audio_gen/check_sfx.py [sfx_dir]
"""
import json
import math
import os
import sys
import wave
from array import array

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_DIR = os.path.normpath(os.path.join(HERE, "..", "..", "godot", "assets", "audio", "sfx"))

MAX_DC = 0.002        # |mean| as fraction of full scale
MIN_RMS_DB = -45.0    # anything quieter counts as silent
MAX_PEAK_DB = -0.5    # headroom
MAX_EDGE = 0.01       # first/last sample magnitude (click check)


def db(v):
    return 20.0 * math.log10(v) if v > 0 else -999.0


def analyse(path):
    with wave.open(path, "rb") as w:
        ch, sw, sr, n = w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()
        raw = w.readframes(n)
    problems = []
    if (ch, sw, sr) != (1, 2, 44100):
        problems.append(f"format {ch}ch/{sw * 8}bit/{sr}Hz")
    data = array("h")
    data.frombytes(raw)
    if sys.byteorder == "big":
        data.byteswap()
    xs = [v / 32768.0 for v in data]
    if not xs:
        return {"dur": 0, "peak": -999, "rms": -999, "dc": 0, "problems": ["empty"]}
    peak = max(abs(v) for v in xs)
    rms = math.sqrt(sum(v * v for v in xs) / len(xs))
    dc = sum(xs) / len(xs)
    if abs(dc) > MAX_DC:
        problems.append(f"DC {dc:+.4f}")
    if db(rms) < MIN_RMS_DB:
        problems.append("silent")
    if db(peak) > MAX_PEAK_DB:
        problems.append("too hot")
    if abs(xs[0]) > MAX_EDGE or abs(xs[-1]) > MAX_EDGE:
        problems.append("edge click")
    return {"dur": len(xs) / sr, "peak": db(peak), "rms": db(rms), "dc": dc,
            "bytes": os.path.getsize(path), "problems": problems}


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    d = argv[0] if argv else DEFAULT_DIR
    files = sorted(f for f in os.listdir(d) if f.lower().endswith(".wav"))
    fails = 0
    total = 0
    print(f"\n{'file':28} {'dur s':>6} {'peak dB':>8} {'rms dB':>7} {'DC':>8} {'KB':>6}  status")
    print("-" * 78)
    for f in files:
        r = analyse(os.path.join(d, f))
        total += r.get("bytes", 0)
        status = "ok" if not r["problems"] else "FAIL: " + ", ".join(r["problems"])
        fails += bool(r["problems"])
        print(f"{f:28} {r['dur']:6.3f} {r['peak']:8.2f} {r['rms']:7.2f} {r['dc']:+8.5f} "
              f"{r.get('bytes', 0) / 1024:6.1f}  {status}")
    print("-" * 78)
    print(f"{len(files)} files, {total / 1024:.1f} KB total, {fails} failing")

    mpath = os.path.join(d, "manifest.json")
    if os.path.exists(mpath):
        with open(mpath, encoding="utf-8") as fh:
            m = json.load(fh)
        listed = {p.rsplit("/", 1)[-1] for c in m["cues"].values() for p in c["files"]}
        missing = listed - set(files)
        extra = set(files) - listed
        if missing or extra:
            fails += 1
            print(f"manifest mismatch: missing={sorted(missing)} unlisted={sorted(extra)}")
        else:
            print(f"manifest ok: {len(m['cues'])} cues, {len(listed)} files")
    else:
        fails += 1
        print("manifest.json missing")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
