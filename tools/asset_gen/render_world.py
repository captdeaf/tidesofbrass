import math, os, random, re
from PIL import Image, ImageDraw, ImageFont
from cards import SHIPS

MAX_HULL = SHIPS[0][1]  # Flagship hull (v0.28: 12)

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
BASE = os.path.join(ROOT, "godot", "assets")
for sub in ["tokens", "boards", "mats", "reference"]:
    os.makedirs(f"{BASE}/{sub}", exist_ok=True)
FD = os.environ.get("FONT_DIR", "/usr/share/fonts/truetype/dejavu/").rstrip("/") + "/"
def F(n, s): return ImageFont.truetype(FD + n, int(s))
SB, SBC, SA, SAB, SAC, SACB = ("DejaVuSerif-Bold.ttf", "DejaVuSerifCondensed-Bold.ttf", "DejaVuSans.ttf",
                               "DejaVuSans-Bold.ttf", "DejaVuSansCondensed.ttf", "DejaVuSansCondensed-Bold.ttf")
INK = (40, 34, 28); PARCH = (239, 230, 210); BRASS = (214, 168, 52)
SEA = (58, 104, 128); SEA_LINE = (96, 142, 164)
PLAYERS = {"Red": (178, 50, 44), "Orange": (206, 116, 34), "Yellow": (196, 160, 30),
           "Blue": (40, 92, 170), "Green": (52, 130, 70), "Purple": (110, 62, 150)}
SQ3 = math.sqrt(3)
DIRS = [(0, -1), (1, -1), (1, 0), (0, 1), (-1, 1), (-1, 0)]

def hex_poly(cx, cy, s):
    return [(cx + s * math.cos(math.radians(60 * i)), cy + s * math.sin(math.radians(60 * i))) for i in range(6)]

def arrow(d, cx, cy, L, ang_deg, width, fill):
    a = math.radians(ang_deg)
    ux, uy = math.cos(a), math.sin(a)
    tx, ty = cx + ux * L / 2, cy + uy * L / 2
    bx, by = cx - ux * L / 2, cy - uy * L / 2
    hl = L * 0.32
    d.line([(bx, by), (tx - ux * hl * 0.6, ty - uy * hl * 0.6)], fill=fill, width=int(width))
    px, py = -uy, ux
    d.polygon([(tx, ty), (tx - ux * hl + px * hl * 0.55, ty - uy * hl + py * hl * 0.55),
               (tx - ux * hl - px * hl * 0.55, ty - uy * hl - py * hl * 0.55)], fill=fill)

def ship_shape(cx, cy, s, ang_deg=-90):
    a = math.radians(ang_deg)
    pts = [(0.78, 0), (0.45, 0.24), (-0.1, 0.3), (-0.62, 0.26), (-0.7, 0), (-0.62, -0.26), (-0.1, -0.3), (0.45, -0.24)]
    out = []
    for x, y in pts:
        X, Y = x * s, y * s
        out.append((cx + X * math.cos(a) - Y * math.sin(a), cy + X * math.sin(a) + Y * math.cos(a)))
    return out

# ---------------- terrain art ----------------
def draw_terrain(d, cx, cy, s, kind, direction=0, rng=None):
    rng = rng or random.Random(hash((kind, round(cx), round(cy))) & 0xffff)
    poly = hex_poly(cx, cy, s * 0.98)
    lw = max(2, int(s * 0.03))
    if kind == "island":
        d.polygon(poly, fill=(214, 196, 150), outline=INK, width=lw)
        pts = []
        for i in range(10):
            a = math.radians(i * 36 + rng.uniform(-10, 10))
            r = s * rng.uniform(0.45, 0.68)
            pts.append((cx + r * math.cos(a), cy + r * 0.92 * math.sin(a)))
        d.polygon(pts, fill=(92, 132, 70), outline=(60, 90, 46), width=lw)
        for _ in range(4):
            x, y = cx + rng.uniform(-0.25, 0.25) * s, cy + rng.uniform(-0.25, 0.25) * s
            d.ellipse([x - s * .08, y - s * .08, x + s * .08, y + s * .08], fill=(60, 96, 46))
        d.text((cx, cy + s * 0.7), "ISLAND", font=F(SAB, s * 0.15), fill=INK, anchor="mm")
    elif kind == "reef":
        d.polygon(poly, fill=(96, 150, 160), outline=INK, width=lw)
        for _ in range(16):
            x, y = cx + rng.uniform(-0.55, 0.55) * s, cy + rng.uniform(-0.5, 0.45) * s
            r = s * rng.uniform(0.05, 0.11)
            d.ellipse([x - r, y - r * .8, x + r, y + r * .8], fill=(140, 120, 96), outline=(90, 74, 58), width=max(1, lw // 2))
        d.text((cx, cy + s * 0.7), "REEF", font=F(SAB, s * 0.15), fill=(255, 255, 255), anchor="mm")
    elif kind == "fog":
        d.polygon(poly, fill=(200, 206, 210), outline=INK, width=lw)
        for i in range(4):
            y = cy - s * 0.42 + i * s * 0.26
            for k in range(3):
                x = cx - s * 0.55 + k * s * 0.4
                d.arc([x, y - s * .1, x + s * .4, y + s * .12], 180, 360, fill=(150, 158, 166), width=lw * 2)
        d.text((cx, cy + s * 0.7), "FOG", font=F(SAB, s * 0.15), fill=INK, anchor="mm")
    elif kind == "current":
        d.polygon(poly, fill=(70, 140, 176), outline=INK, width=lw)
        ang = -90 + 60 * direction
        arrow(d, cx, cy, s * 1.1, ang, s * 0.14, (230, 244, 250))
        d.text((cx, cy + s * 0.72), "CURRENT", font=F(SAB, s * 0.12), fill=(230, 244, 250), anchor="mm")
    elif kind in ("trade", "treasure"):
        if kind != "treasure":
            d.polygon(poly, fill=SEA, outline=INK, width=lw)
        else:
            d.polygon(poly, fill=SEA, outline=BRASS, width=lw * 2)
        col = {"trade": BRASS, "treasure": (230, 120, 40)}[kind]
        r = s * 0.42
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=col, outline=INK, width=lw * 2)
        label = {"trade": "TRADE", "treasure": "TREASURE"}[kind]
        sym = {"trade": "+1", "treasure": "★"}[kind]
        d.text((cx, cy - s * 0.05), sym, font=F(SB, s * 0.36), fill=INK, anchor="mm")
        d.text((cx, cy + s * 0.68), label, font=F(SAB, s * 0.14), fill=(255, 255, 255), anchor="mm")
    elif kind == "mine":
        r = s * 0.34
        for i in range(8):
            a = math.radians(i * 45)
            d.line([cx, cy, cx + r * 1.5 * math.cos(a), cy + r * 1.5 * math.sin(a)], fill=(30, 30, 30), width=lw * 3)
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(30, 30, 30))
        d.ellipse([cx - r * .3, cy - r * .5, cx + r * .05, cy - r * .15], fill=(120, 120, 120))
    elif kind == "smoke":
        for _ in range(9):
            x, y = cx + rng.uniform(-0.4, 0.4) * s, cy + rng.uniform(-0.35, 0.35) * s
            r = s * rng.uniform(0.22, 0.34)
            d.ellipse([x - r, y - r, x + r, y + r], fill=(110, 110, 114), outline=(70, 70, 74), width=lw)
        d.text((cx, cy), "SMOKE", font=F(SAB, s * 0.16), fill=(240, 240, 240), anchor="mm")

def token(kind, path, size=256, direction=0):
    W, H = int(size * 2) + 8, int(size * SQ3) + 8
    im = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    if kind in ("mine", "smoke"):
        d.ellipse([W / 2 - size * .62, H / 2 - size * .62, W / 2 + size * .62, H / 2 + size * .62], fill=SEA, outline=INK, width=6)
    draw_terrain(d, W / 2, H / 2, size, kind, direction, random.Random(7))
    im.save(path)

def ship_token(color_name, ship, path, size=256):
    name, hull, code, _ = ship
    col = PLAYERS[color_name]
    W, H = int(size * 2) + 8, int(size * SQ3) + 8
    im = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    cx, cy = W / 2, H / 2
    d.polygon(hex_poly(cx, cy, size * 0.98), fill=col, outline=INK, width=8)
    d.polygon(hex_poly(cx, cy, size * 0.86), outline=BRASS, width=6)
    # bow marker on the top (north) edge
    d.polygon([(cx - size * 0.22, cy - size * 0.86 + 4), (cx + size * 0.22, cy - size * 0.86 + 4), (cx, cy - size * 0.62)], fill=BRASS)
    hull_pts = ship_shape(cx, cy - size * 0.04, size * 0.82)
    d.polygon(hull_pts, fill=PARCH, outline=INK, width=6)
    # guns on both sides
    for k in (-0.24, -0.04, 0.16):
        y = cy + k * size * 0.9
        d.rectangle([cx - size * 0.31, y - 6, cx - size * 0.24, y + 6], fill=INK)
        d.rectangle([cx + size * 0.24, y - 6, cx + size * 0.31, y + 6], fill=INK)
    d.text((cx, cy + size * 0.02), code, font=F(SB, size * 0.24), fill=INK, anchor="mm")
    d.text((cx, cy + size * 0.72), name.upper(), font=F(SACB, size * 0.12), fill=(255, 255, 255), anchor="mm")
    im.save(path)

def first_buyer_token(path, R=300):
    im = Image.new("RGBA", (2 * R + 8, 2 * R + 8), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    c = R + 4
    d.ellipse([4, 4, 2 * R + 4, 2 * R + 4], fill=BRASS, outline=INK, width=12)
    d.ellipse([36, 36, 2 * R - 28, 2 * R - 28], outline=INK, width=5)
    d.text((c, c - R * 0.22), "FIRST", font=F(SB, R * 0.28), fill=INK, anchor="mm")
    d.text((c, c + R * 0.14), "BUYER", font=F(SB, R * 0.28), fill=INK, anchor="mm")
    d.text((c, c + R * 0.5), "pass after each turn", font=F(SAB, R * 0.08), fill=INK, anchor="mm")
    im.save(path)

def wind_token(path, R=300):
    im = Image.new("RGBA", (2 * R + 8, 2 * R + 8), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    c = R + 4
    d.ellipse([4, 4, 2 * R + 4, 2 * R + 4], fill=PARCH, outline=INK, width=10)
    d.ellipse([28, 28, 2 * R - 20, 2 * R - 20], outline=BRASS, width=6)
    arrow(d, c, c + 10, R * 1.15, -90, R * 0.12, (40, 92, 140))
    d.text((c, c + R * 0.62), "WIND BLOWS THIS WAY", font=F(SAB, R * 0.075), fill=INK, anchor="mm")
    d.text((c, c - R * 0.0), "WIND", font=F(SB, R * 0.16), fill=INK, anchor="mm", stroke_width=6, stroke_fill=PARCH)
    im.save(path)

# ---------------- boards ----------------
# Hexagonal board of flat-top hexes, axial coords (q, r), s = -q - r, radius R.
R = 7
# Home sides, clockwise from the left edge. Each entry: (player, coordinate test).
SIDES = [
    ("Red",    lambda q, r, s: -q),   # left
    ("Orange", lambda q, r, s: s),    # upper left
    ("Yellow", lambda q, r, s: -r),   # upper right
    ("Blue",   lambda q, r, s: q),    # right
    ("Green",  lambda q, r, s: -s),   # lower right
    ("Purple", lambda q, r, s: r),    # lower left
]
def cells():
    return [(q, r) for q in range(-R, R + 1) for r in range(-R, R + 1) if abs(q + r) <= R]
def valid(q, r): return max(abs(q), abs(r), abs(q + r)) <= R
def dist(a, b=(0, 0)):
    dq, dr = a[0] - b[0], a[1] - b[1]
    return max(abs(dq), abs(dr), abs(dq + dr))
def home(q, r):
    s = -q - r
    hits = [p for p, f in SIDES if f(q, r, s) >= R - 1]
    return hits[0] if len(hits) == 1 else None
def rot(cell, k=1):
    q, r = cell
    for _ in range(k):
        s = -q - r
        q, r = -r, -s
    return (q, r)
def step(cell, d, n=1): return (cell[0] + DIRS[d][0] * n, cell[1] + DIRS[d][1] * n)
def neighbors(cell): return [step(cell, d) for d in range(6) if valid(*step(cell, d))]

S_HEX = 112; MARGIN = 170
BW = int(MARGIN * 2 + S_HEX * (3 * R + 2))
BH = int(MARGIN * 2 + SQ3 * S_HEX * (2 * R + 1))
def hex_center(q, r):
    return (BW / 2 + 1.5 * S_HEX * q, BH / 2 + SQ3 * S_HEX * (r + q / 2))
def label(q, r):
    col = chr(65 + q + R)
    top = max(-R, -R - q)
    return f"{col}{r - top + 1}"

def open_water_connected(terrain, extra_islands=()):
    """True if every non-island hex can reach every other (with extra_islands added)."""
    blocked = {c for c, (k, _) in terrain.items() if k == "island"} | set(extra_islands)
    water = [c for c in cells() if c not in blocked]
    seen, todo = {water[0]}, [water[0]]
    while todo:
        for n in neighbors(todo.pop()):
            if n not in blocked and n not in seen:
                seen.add(n); todo.append(n)
    return len(seen) == len(water)

def gen_map(seed):
    """6-fold rotationally symmetric map, fair from every home edge."""
    rng = random.Random(seed)
    taken = {(0, 0): ("island", 0)}  # v0.24: the centre is an island (no port buoy)
    sector = [c for c in cells() if 2 <= dist(c) <= R - 2 and c[0] > 0 and c[1] < 0 and c[0] + c[1] >= 0]
    def orbit(c): return [rot(c, k) for k in range(6)]
    def free(c):
        if c not in sector and not valid(*c): return False
        return all(valid(*o) and not home(*o) and o not in taken and
                   not any(n in taken for n in neighbors(o)) for o in orbit(c))
    def place(c, kind, d=0):
        for k, o in enumerate(orbit(c)):
            taken[o] = (kind, (d + k) % 6)
    def pick():
        for _ in range(400):
            c = rng.choice(sector)
            if free(c): return c
    c = pick()
    if c: place(c, "trade")
    c = pick()
    if c:
        place(c, "island")
        ext = [n for n in neighbors(c) if all(valid(*o) and o not in taken and not home(*o) for o in orbit(n))]
        if ext and rng.random() < 0.6:
            ok = lambda e: dist(e) >= 2 and open_water_connected(taken, orbit(e))
            n = rng.choice(ext)
            if not ok(n):
                # Keep the hexes next to the central island clear and never wall
                # off part of the sea (e.g. a full island ring around the centre).
                safe = [e for e in ext if ok(e)]
                n = rng.choice(safe) if safe else None
            if n: place(n, "island")
    c = pick()
    if c: place(c, "reef")
    if rng.random() < 0.7:
        for _ in range(200):
            c0, d = rng.choice(sector), rng.randrange(6)
            c1 = step(c0, d)
            if free(c0) and valid(*c1) and all(valid(*o) and not home(*o) and o not in taken for o in orbit(c1)):
                place(c0, "current", d); place(c1, "current", d)
                break
    return taken

def board(path, terrain=None, title="Blank"):
    im = Image.new("RGB", (BW, BH), (34, 62, 80))
    d = ImageDraw.Draw(im)
    for (q, r) in cells():
        cx, cy = hex_center(q, r)
        h = home(q, r)
        fill = SEA
        if h:
            pc = PLAYERS[h]
            fill = tuple(int(SEA[i] * 0.45 + pc[i] * 0.55) for i in range(3))
        d.polygon(hex_poly(cx, cy, S_HEX), fill=fill, outline=SEA_LINE, width=4)
        if terrain and (q, r) in terrain:
            k, dirn = terrain[(q, r)]
            draw_terrain(d, cx, cy, S_HEX, k, dirn, random.Random(q * 31 + r))
        d.text((cx, cy - S_HEX * 0.7), label(q, r), font=F(SA, 19), fill=(200, 222, 232), anchor="mm")
    # home edge names, placed just outside the middle of each side
    for k, (p, f) in enumerate(SIDES):
        mid = [c for c in cells() if home(*c) == p and dist(c) == R]
        mx = sum(hex_center(*c)[0] for c in mid) / len(mid)
        my = sum(hex_center(*c)[1] for c in mid) / len(mid)
        vx, vy = mx - BW / 2, my - BH / 2
        n = math.hypot(vx, vy)
        tx, ty = mx + vx / n * 120, my + vy / n * 120
        d.text((tx, ty), p.upper(), font=F(SAB, 46), fill=PLAYERS[p], anchor="mm", stroke_width=4, stroke_fill=(20, 30, 40))
    d.text((40, 50), f"TIDES OF BRASS  -  {title}", font=F(SB, 34), fill=BRASS, anchor="lm")
    d.text((40, BH - 50), "2 players: Red & Blue  |  3: Red, Yellow, Green  |  4: Red, Orange, Blue, Green  |  5: all but Purple  |  6: all",
           font=F(SA, 28), fill=(200, 222, 232), anchor="lm")
    im.save(path, optimize=True)

# ---------------- mats ----------------
CARD_W, CARD_H = 290, 415
def slot(d, x, y, label, col=(180, 168, 140)):
    d.rounded_rectangle([x, y, x + CARD_W, y + CARD_H], radius=18, outline=col, width=5)
    d.text((x + CARD_W / 2, y + CARD_H / 2), label, font=F(SACB, 30), fill=col, anchor="mm")

def command_mat(color_name, path):
    col = PLAYERS[color_name]
    Wm, Hm = 2600, 1330
    im = Image.new("RGB", (Wm, Hm), PARCH)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, Wm - 1, Hm - 1], outline=col, width=24)
    d.rectangle([24, 24, Wm - 24, 120], fill=col)
    d.text((60, 72), f"COMMAND MAT  -  {color_name.upper()} ADMIRAL", font=F(SB, 48), fill=(255, 255, 255), anchor="lm")
    for i, t_ in enumerate(["TICK 1", "TICK 2", "TICK 3"]):
        d.text((380 + i * 320 + CARD_W / 2, 150), t_, font=F(SAB, 34), fill=INK, anchor="mm")
    y = 185
    d.rounded_rectangle([50, y, 340, y + CARD_H], radius=18, fill=col)
    d.text((195, y + CARD_H / 2), "FLAGSHIP", font=F(SBC, 38), fill=(255, 255, 255), anchor="mm")
    for i in range(3):
        slot(d, 380 + i * 320, y, "face down")
    # No player deck or discard pile: every card you own is in your hand.
    x0 = 1420
    d.rounded_rectangle([x0, y, Wm - 60, y + CARD_H], radius=18, outline=(180, 168, 140), width=5)
    d.text((x0 + 40, y + 40), "YOUR CARDS", font=F(SAB, 34), fill=col)
    for i, ln in enumerate(["Every card you own is always in your hand.",
                            "No deck, no draw, no discard pile.",
                            "Clean up: played starter cards return to your hand;",
                            "played market cards go to the market discard.",
                            "Bought cards go straight into your hand."]):
        d.text((x0 + 40, y + 110 + i * 50), ln, font=F(SA, 30), fill=INK)
    # hull track
    hy = 640
    d.text((60, hy + 55), "HULL", font=F(SAB, 40), fill=col, anchor="lm")
    for i in range(MAX_HULL + 1):
        x = 200 + i * 112
        box_fill = (255, 250, 238) if i else (232, 205, 198)
        d.rounded_rectangle([x, hy, x + 100, hy + 110], radius=12, outline=col, width=5, fill=box_fill)
        d.text((x + 50, hy + 55), str(i), font=F(SB, 44), fill=col if i else (150, 40, 34), anchor="mm")
    d.text((200 + (MAX_HULL + 1) * 112 + 20, hy + 30), f"Start at {MAX_HULL}.", font=F(SA, 30), fill=INK, anchor="lm")
    d.text((200 + (MAX_HULL + 1) * 112 + 20, hy + 80), "At 0 your Flagship sinks.", font=F(SA, 30), fill=INK, anchor="lm")
    cols_text = [
        (60, ["TURN", "1  Plan: one card per tick from your hand, face down.",
              "2  Lock in, resolve ticks 1-2-3",
              "3  Market: coin = cards played + buoys + wounded bonus;",
              "    shop clockwise from the First Buyer",
              "4  Clean up: starters back to hand; market cards to",
              "    market discard; pass First Buyer"]),
        (1420, ["TICK", "Reveal > Move > Act > Damage > Delayed", "Empty slot = drift: Straight 1, no action"]),
    ]
    for x, lines in cols_text:
        yy = 820
        for ln in lines:
            bold = ln in ("TURN", "TICK")
            d.text((x, yy), ln, font=F(SAB if bold else SA, 34 if bold else 30), fill=col if bold else INK)
            yy += 56 if bold else 46
    im.save(path, optimize=True)

def ship_mat(ship, path):
    name, hull, code, quirk = ship
    Wm, Hm = 1600, 460
    im = Image.new("RGB", (Wm, Hm), PARCH)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, Wm - 1, Hm - 1], outline=INK, width=16)
    d.rectangle([16, 16, Wm - 16, 110], fill=(60, 50, 40))
    d.text((50, 63), f"{name.upper()}  ({code})", font=F(SB, 50), fill=BRASS, anchor="lm")
    d.text((Wm - 50, 63), f"HULL {hull}", font=F(SAB, 40), fill=(255, 255, 255), anchor="rm")
    words, lines, cur = quirk.split(), [], ""
    for w in words:
        t = (cur + " " + w).strip()
        if d.textlength(t, font=F(SAC, 32)) < 1200: cur = t
        else: lines.append(cur); cur = w
    lines.append(cur)
    for i, ln in enumerate(lines):
        d.text((50, 135 + i * 42), ln, font=F(SAC, 32), fill=INK)
    def track(y, label, n, col):
        d.text((50, y + 40), label, font=F(SAB, 32), fill=col, anchor="lm")
        for i in range(n + 1):
            x = 200 + i * 78
            d.rounded_rectangle([x, y, x + 68, y + 80], radius=10, outline=col, width=4,
                                fill=(255, 250, 238))
            d.text((x + 34, y + 40), str(i), font=F(SB, 32), fill=col, anchor="mm")
    track(300, "HULL", hull, (170, 52, 40))
    # draw slot smaller than mat height
    im.save(path, optimize=True)

# ---------------- reference ----------------
def arcs_reference(path):
    s = 72
    Wm, Hm = 1400, 1250
    im = Image.new("RGB", (Wm, Hm), PARCH)
    d = ImageDraw.Draw(im)
    d.text((Wm / 2, 60), "FIRING ARCS  (ship faces north)", font=F(SB, 46), fill=INK, anchor="mm")
    ox, oy = Wm / 2, Hm / 2 - 10
    def P(q, r): return (ox + 1.5 * s * q, oy + SQ3 * s * (r + q / 2))
    arcs = {}
    for d_i, col in ((5, "port"), (4, "port"), (1, "stbd"), (2, "stbd")):
        for n in range(1, 3):
            arcs[(DIRS[d_i][0] * n, DIRS[d_i][1] * n)] = col
    arcs[(DIRS[5][0] + DIRS[4][0], DIRS[5][1] + DIRS[4][1])] = "port"
    arcs[(DIRS[1][0] + DIRS[2][0], DIRS[1][1] + DIRS[2][1])] = "stbd"
    for q in range(-4, 5):
        for r in range(-5, 6):
            if max(abs(q), abs(r), abs(q + r)) > 3: continue
            cx, cy = P(q, r)
            k = arcs.get((q, r))
            fill = {"port": (226, 150, 140), "stbd": (150, 182, 226), "bow": (220, 200, 140)}.get(k, (232, 223, 203))
            d.polygon(hex_poly(cx, cy, s * 0.97), fill=fill, outline=(180, 166, 138), width=3)
    cx, cy = P(0, 0)
    d.polygon(ship_shape(cx, cy, s * 1.0), fill=INK)
    d.text((P(-3, 0)[0], 170), "PORT", font=F(SAB, 40), fill=(170, 52, 40), anchor="mm")
    d.text((P(3, 0)[0], 170), "STARBOARD", font=F(SAB, 40), fill=(40, 92, 170), anchor="mm")
    notes = ["A broadside covers 5 hexes on its side: the 2 beside the ship and the 3 beyond.",
             "If the enemy is in any of them, it takes 2 damage.",
             "Nothing blocks a shot. Ahead and astern are blind spots."]
    for i, n in enumerate(notes):
        d.text((Wm / 2, Hm - 150 + i * 44), n, font=F(SA, 30), fill=INK, anchor="mm")
    im.save(path)

def rules_poster(md_path, path):
    text = open(md_path).read().splitlines()
    Wm, colw, pad = 3000, 1380, 80
    fonts = {"h1": F(SB, 64), "h2": F(SB, 44), "p": F(SA, 30), "pb": F(SAB, 30)}
    tmp = Image.new("RGB", (10, 10)); td = ImageDraw.Draw(tmp)
    def wrapw(s, f, w):
        out, cur = [], ""
        for word in s.split():
            t = (cur + " " + word).strip()
            if td.textlength(t, font=f) <= w: cur = t
            else: out.append(cur); cur = word
        if cur: out.append(cur)
        return out
    items = []  # (kind, lines)
    for ln in text:
        ln = ln.replace("**", "")
        if ln.startswith("# "): items.append(("h1", [ln[2:]]))
        elif ln.startswith("## "): items.append(("h2", [ln[3:]]))
        elif ln.startswith("- "): items.append(("li", wrapw(ln[2:], fonts["p"], colw - 50)))
        elif re.match(r"^\d+\. ", ln):
            num, rest = ln.split(" ", 1)
            items.append(("ol", [num] + wrapw(rest, fonts["p"], colw - 60)))
        elif ln.strip(): items.append(("p", wrapw(ln, fonts["p"], colw)))
    def h(it):
        k, ls = it
        if k == "h1": return 100
        if k == "h2": return 80
        if k == "ol": return (len(ls) - 1) * 40 + 12
        return len(ls) * 40 + 12
    title = items[0]; body = items[1:]
    total = sum(h(i) for i in body)
    split, acc = len(body), 0
    for i, it in enumerate(body):
        if acc > total / 2 and it[0] == "h2": split = i; break
        acc += h(it)
    colh = max(sum(h(i) for i in body[:split]), sum(h(i) for i in body[split:]))
    Hm = int(colh + 260)
    im = Image.new("RGB", (Wm, Hm), PARCH); d = ImageDraw.Draw(im)
    d.text((pad, 60), title[1][0], font=fonts["h1"], fill=INK)
    for ci, part in enumerate((body[:split], body[split:])):
        x, y = pad + ci * (colw + 120), 190
        for k, ls in part:
            if k == "h2":
                y += 14; d.text((x, y), ls[0], font=fonts["h2"], fill=(170, 52, 40)); y += 66
            elif k == "li":
                d.ellipse([x + 8, y + 14, x + 20, y + 26], fill=INK)
                for l in ls: d.text((x + 40, y), l, font=fonts["p"], fill=INK); y += 40
                y += 12
            elif k == "ol":
                d.text((x, y), ls[0], font=fonts["pb"], fill=INK)
                for l in ls[1:]: d.text((x + 50, y), l, font=fonts["p"], fill=INK); y += 40
                y += 12
            else:
                for l in ls: d.text((x, y), l, font=fonts["p"], fill=INK); y += 40
                y += 12
    im.save(path, optimize=True)

if __name__ == "__main__":
    for kind in ["island", "reef", "current", "trade", "treasure", "mine"]:
        token(kind, f"{BASE}/tokens/terrain_{kind}.png")
    for cn in PLAYERS:
        for sh in SHIPS:
            ship_token(cn, sh, f"{BASE}/tokens/ship_{cn.lower()}_{sh[0].lower()}.png")
    first_buyer_token(f"{BASE}/tokens/first_buyer.png")
    board(f"{BASE}/boards/board_blank.png", None, "Blank board")
    for i, seed in enumerate([11, 23, 47], 1):
        board(f"{BASE}/boards/board_map{i}.png", gen_map(seed), f"Map {i}")
    for cn in PLAYERS:
        command_mat(cn, f"{BASE}/mats/command_mat_{cn.lower()}.png")
    arcs_reference(f"{BASE}/reference/firing_arcs.png")
    rules_poster(os.path.join(ROOT, "docs", "RULES.md"), f"{BASE}/reference/rules_poster.png")
    print("ok", BW, BH)
