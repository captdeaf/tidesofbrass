import math, os
from PIL import Image, ImageDraw, ImageFont
from cards import *

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT = os.path.join(ROOT, "godot", "assets", "cards")
os.makedirs(OUT, exist_ok=True)
CW, CH = 409, 585  # per-card size (10 x 7 sheet fits in 4096)
SCALE = 2          # draw at 2x then downsample for crisp edges
W, H = CW * SCALE, CH * SCALE

FD = os.environ.get("FONT_DIR", "/usr/share/fonts/truetype/dejavu/").rstrip("/") + "/"
def F(name, size):
    return ImageFont.truetype(FD + name, size * SCALE)
SERIF_B = "DejaVuSerif-Bold.ttf"
SERIF_BC = "DejaVuSerifCondensed-Bold.ttf"
SANS = "DejaVuSans.ttf"
SANS_B = "DejaVuSans-Bold.ttf"
SANS_C = "DejaVuSansCondensed.ttf"
SANS_CB = "DejaVuSansCondensed-Bold.ttf"

PARCH = (239, 230, 210)
INK = (40, 34, 28)
COLORS = {
    "Gunnery": (170, 52, 40), "Speed": (40, 98, 168), "Engineering": (168, 124, 36),
    "Deception": (104, 62, 156), "Starter": (84, 96, 106), "Damage": (52, 48, 46),
}
STEAM_C = (88, 110, 124)
COIN_C = (214, 168, 52)

def S(v):
    return int(v * SCALE)

def wrap(draw, text, font, width):
    words, lines, cur = text.split(), [], ""
    for w in words:
        t = (cur + " " + w).strip()
        if draw.textlength(t, font=font) <= width:
            cur = t
        else:
            if cur:
                lines.append(cur)
            cur = w
    if cur:
        lines.append(cur)
    return lines

def fit_text(draw, text, fontname, size, width, max_h, min_size=11, spacing=1.18):
    while size >= min_size:
        f = F(fontname, size)
        lines = wrap(draw, text, f, width)
        lh = S(size * spacing)
        if lh * len(lines) <= max_h:
            return f, lines, lh
        size -= 1
    f = F(fontname, min_size)
    return f, wrap(draw, text, f, width), S(min_size * spacing)

def fit_one_line(draw, text, fontname, size, width, min_size=12):
    while size > min_size and draw.textlength(text, font=F(fontname, size)) > width:
        size -= 1
    return F(fontname, size)

# ---------- hex maneuver diagrams (flat-top, facing 0 = north) ----------
DIRS = [(0, -1), (1, -1), (1, 0), (0, 1), (-1, 1), (-1, 0)]

def hex_px(q, r, s):
    return (1.5 * s * q, math.sqrt(3) * s * (r + q / 2))

def hex_poly(cx, cy, s):
    return [(cx + s * math.cos(math.radians(60 * i)), cy + s * math.sin(math.radians(60 * i))) for i in range(6)]

def ship_poly(cx, cy, s, facing, k=0.62):
    a = math.radians(-90 + 60 * facing)
    def p(ang, d):
        return (cx + d * math.cos(a + ang), cy + d * math.sin(a + ang))
    L = s * k
    return [p(0, L), p(math.radians(140), L * 0.8), p(math.radians(180), L * 0.35), p(math.radians(-140), L * 0.8)]

def run_steps(steps):
    pos, f = (0, 0), 0
    cells, pts = [pos], [(pos, f)]
    for st in steps:
        if st == "F":
            pos = (pos[0] + DIRS[f][0], pos[1] + DIRS[f][1])
        elif st == "B":
            pos = (pos[0] - DIRS[f][0], pos[1] - DIRS[f][1])
        elif st == "L":
            f = (f - 1) % 6
        elif st == "R":
            f = (f + 1) % 6
        if pos not in cells:
            cells.append(pos)
        pts.append((pos, f))
    return cells, pts, pos, f

FIRE_RANGE = 2
FIRE_FILL = (238, 170, 156)
FIRE_LINE = (176, 58, 44)

def fire_kind(action):
    a = (action or "").lower()
    if a.startswith("fire both"): return "both"
    if a.startswith("fire port"): return "port"
    if a.startswith("fire starboard"): return "stbd"
    if a.startswith("board"): return "adj"
    return None

def fire_cells(end, f, kind):
    if kind == "adj":
        return [(end[0] + dq, end[1] + dr) for dq, dr in DIRS]
    sides = []
    if kind in ("port", "both"): sides.append(((f - 1) % 6, (f - 2) % 6))
    if kind in ("stbd", "both"): sides.append(((f + 1) % 6, (f + 2) % 6))
    out = []
    for a, b in sides:
        for di in (a, b):
            for n in range(1, FIRE_RANGE + 1):
                out.append((end[0] + DIRS[di][0] * n, end[1] + DIRS[di][1] * n))
        # the hex between the two far hexes, straight out to the side
        out.append((end[0] + DIRS[a][0] + DIRS[b][0], end[1] + DIRS[a][1] + DIRS[b][1]))
    return out

def draw_maneuver(d, box, code, accent, fire=None):
    x0, y0, x1, y1 = box
    label, steps = MANEUVERS[code]
    special = steps == "W"
    if special:
        steps = "F"
    cells, pts, end, fend = run_steps(steps)
    fcells = set(fire_cells(end, fend, fire)) if fire else set()
    show = set(fcells)
    for c in cells:
        show.add(c)
        for dq, dr in DIRS:
            show.add((c[0] + dq, c[1] + dr))
    pxs = [hex_px(q, r, 1) for q, r in show]
    minx = min(p[0] for p in pxs) - 1; maxx = max(p[0] for p in pxs) + 1
    miny = min(p[1] for p in pxs) - 0.87; maxy = max(p[1] for p in pxs) + 0.87
    bw, bh = x1 - x0, (y1 - y0) - S(26)
    s = min(bw / (maxx - minx), bh / (maxy - miny), S(40))
    ox = x0 + (bw - (maxx - minx) * s) / 2 - minx * s
    oy = y0 + (bh - (maxy - miny) * s) / 2 - miny * s
    def P(c):
        x, y = hex_px(c[0], c[1], s)
        return ox + x, oy + y
    for c in show:
        cx, cy = P(c)
        if c in fcells:
            d.polygon(hex_poly(cx, cy, s * 0.97), fill=FIRE_FILL, outline=FIRE_LINE, width=S(2))
            r = s * 0.16
            d.line([cx - r, cy - r, cx + r, cy + r], fill=FIRE_LINE, width=S(2.5))
            d.line([cx - r, cy + r, cx + r, cy - r], fill=FIRE_LINE, width=S(2.5))
            continue
        fill = (226, 214, 188) if c in cells else (232, 223, 203)
        d.polygon(hex_poly(cx, cy, s * 0.97), fill=fill, outline=(190, 176, 148), width=S(1.5))
    # path
    path = []
    for (c, f) in pts:
        pp = P(c)
        if not path or path[-1] != pp:
            path.append(pp)
    if len(path) > 1:
        d.line(path, fill=accent, width=S(5), joint="curve")
        for pp in path[1:-1]:
            d.ellipse([pp[0] - S(4), pp[1] - S(4), pp[0] + S(4), pp[1] + S(4)], fill=accent)
    sx, sy = P((0, 0))
    if code != "HOLD":
        d.polygon(ship_poly(sx, sy, s, 0), outline=(120, 110, 96), width=S(2))
    ex, ey = P(end)
    d.polygon(ship_poly(ex, ey, s, fend), fill=INK)
    if special:
        f = F(SANS_B, 13)
        d.text(((x0 + x1) / 2, y0 + S(10)), "turn to face downwind first", font=f, fill=accent, anchor="mt")
    f = F(SANS_CB, 17)
    d.text(((x0 + x1) / 2, y1 - S(4)), label.upper(), font=f, fill=INK, anchor="mb")

def badge(d, cx, cy, r, color, value, label):
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=color, outline=INK, width=S(2))
    d.text((cx, cy - S(1)), str(value), font=F(SERIF_B, 22), fill=(255, 255, 255) if color != COIN_C else INK, anchor="mm")
    d.text((cx, cy + r + S(2)), label, font=F(SANS_CB, 10), fill=INK, anchor="mt")

def render_card(c):
    img = Image.new("RGB", (W, H), PARCH)
    d = ImageDraw.Draw(img)
    col = COLORS[c["doctrine"]]
    # frame
    d.rectangle([0, 0, W - 1, H - 1], fill=col)
    d.rounded_rectangle([S(12), S(12), W - S(12), H - S(12)], radius=S(14), fill=PARCH)
    # title bar
    d.rounded_rectangle([S(12), S(12), W - S(12), S(66)], radius=S(14), fill=col)
    d.rectangle([S(12), S(40), W - S(12), S(66)], fill=col)
    name_w = W - S(40) - (S(60) if c["cost"] is not None else 0)
    fn = fit_one_line(d, c["name"], SERIF_BC, 25, name_w)
    d.text((S(26), S(39)), c["name"], font=fn, fill=(255, 255, 255), anchor="lm")
    if c["cost"] is not None:
        cx, cy, r = W - S(44), S(39), S(21)
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=COIN_C, outline=(255, 255, 255), width=S(3))
        d.text((cx, cy), str(c["cost"]), font=F(SERIF_B, 22), fill=INK, anchor="mm")
    # maneuver panel
    mp = (S(24), S(76), W - S(24), S(300))
    d.rounded_rectangle(mp, radius=S(10), fill=(244, 238, 224), outline=(200, 186, 158), width=S(2))
    draw_maneuver(d, (mp[0] + S(48), mp[1] + S(6), mp[2] - S(48), mp[3] - S(2)), c["man"], col, fire_kind(c["action"]))
    if c["kind"] != "damage":
        badge(d, mp[2] - S(30), mp[1] + S(32), S(19), COIN_C, c["coin"], "COIN")
    else:
        badge(d, mp[2] - S(30), mp[1] + S(32), S(19), COIN_C, 0, "COIN")
    # action
    y = S(316)
    act = c["action"] or "No action"
    fa = fit_one_line(d, act.upper(), SERIF_BC, 23, W - S(60))
    d.text((W / 2, y), act.upper(), font=fa, fill=col if c["action"] else (150, 140, 124), anchor="mt")
    y += S(34)
    d.line([S(60), y, W - S(60), y], fill=(200, 186, 158), width=S(2))
    y += S(10)
    ally = None
    text_bottom = S(500) if ally else S(540)
    if c["text"]:
        f, lines, lh = fit_text(d, c["text"], SANS_C, 17, W - S(64), text_bottom - y)
        for ln in lines:
            d.text((W / 2, y), ln, font=f, fill=INK, anchor="mt")
            y += lh
    if ally:
        ay = S(502)
        d.rounded_rectangle([S(24), ay, W - S(24), S(546)], radius=S(8), fill=col)
        f, lines, lh = fit_text(d, "ALLY: " + ally, SANS_CB, 13, W - S(70), S(40), min_size=10)
        ty = ay + (S(44) - lh * len(lines)) / 2
        for ln in lines:
            d.text((W / 2, ty), ln, font=f, fill=(255, 255, 255), anchor="mt")
            ty += lh
    # footer
    foot = c["doctrine"].upper()
    if c["kind"] == "officer":
        foot += "  -  OFFICER"
    if c["kind"] == "damage":
        foot = "DAMAGE"
    if c["kind"] == "market":
        foot += "  -  ONE USE: REMOVE AFTER PLAY"
    if c.get("tag"):
        foot += "  -  " + c["tag"].upper()
    d.text((W / 2, H - S(22)), foot, font=F(SANS_B, 11), fill=col, anchor="mm")
    d.text((W - S(26), H - S(22)), "v0.18", font=F(SANS, 9), fill=(150, 140, 124), anchor="rm")
    return img.resize((CW, CH), Image.LANCZOS)

def render_captain(name, text):
    img = Image.new("RGB", (W, H), PARCH)
    d = ImageDraw.Draw(img)
    col = (60, 50, 40)
    d.rectangle([0, 0, W - 1, H - 1], fill=col)
    d.rounded_rectangle([S(12), S(12), W - S(12), H - S(12)], radius=S(14), fill=PARCH)
    d.text((W / 2, S(60)), "CAPTAIN", font=F(SANS_B, 16), fill=COIN_C, anchor="mm")
    fn = fit_one_line(d, name, SERIF_BC, 30, W - S(50))
    d.text((W / 2, S(100)), name, font=fn, fill=INK, anchor="mm")
    # emblem: brass wheel
    cx, cy, r = W / 2, S(250), S(90)
    for i in range(8):
        a = math.radians(i * 45)
        d.line([cx, cy, cx + (r + S(22)) * math.cos(a), cy + (r + S(22)) * math.sin(a)], fill=COIN_C, width=S(10))
        ex, ey = cx + (r + S(26)) * math.cos(a), cy + (r + S(26)) * math.sin(a)
        d.ellipse([ex - S(10), ey - S(10), ex + S(10), ey + S(10)], fill=COIN_C)
    d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=COIN_C, width=S(12))
    d.ellipse([cx - S(24), cy - S(24), cx + S(24), cy + S(24)], fill=COIN_C)
    f, lines, lh = fit_text(d, text, SANS_C, 21, W - S(70), S(170))
    y = S(400)
    for ln in lines:
        d.text((W / 2, y), ln, font=f, fill=INK, anchor="mt")
        y += lh
    d.text((W / 2, H - S(22)), "PASSIVE ABILITY", font=F(SANS_B, 11), fill=col, anchor="mm")
    return img.resize((CW, CH), Image.LANCZOS)

def render_back(title, sub, col):
    img = Image.new("RGB", (W, H), col)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([S(16), S(16), W - S(16), H - S(16)], radius=S(16), outline=COIN_C, width=S(5))
    d.rounded_rectangle([S(30), S(30), W - S(30), H - S(30)], radius=S(12), outline=COIN_C, width=S(2))
    cx, cy = W / 2, H / 2 - S(20)
    for i in range(12):
        a = math.radians(i * 30)
        d.line([cx, cy, cx + S(120) * math.cos(a), cy + S(120) * math.sin(a)], fill=COIN_C, width=S(6))
    d.ellipse([cx - S(95), cy - S(95), cx + S(95), cy + S(95)], fill=col, outline=COIN_C, width=S(8))
    d.ellipse([cx - S(30), cy - S(30), cx + S(30), cy + S(30)], fill=COIN_C)
    d.text((W / 2, S(110)), "TIDES OF", font=F(SERIF_B, 26), fill=COIN_C, anchor="mm")
    d.text((W / 2, S(150)), "BRASS", font=F(SERIF_B, 44), fill=COIN_C, anchor="mm")
    d.text((W / 2, H - S(100)), sub, font=F(SANS_B, 18), fill=COIN_C, anchor="mm")
    return img.resize((CW, CH), Image.LANCZOS)

def sheet(imgs, cols, rows, path):
    s = Image.new("RGB", (cols * CW, rows * CH), (20, 20, 20))
    for i, im in enumerate(imgs):
        s.paste(im, ((i % cols) * CW, (i // cols) * CH))
    s.save(path, optimize=True)
    return path

if __name__ == "__main__":
    st = [render_card(c) for c in expand(STARTER)]
    sheet(st, 5, 2, f"{OUT}/deck_starter_5x2_10cards.png")
    mk = [render_card(c) for c in expand(MARKET)]
    sheet(mk, 9, 5, f"{OUT}/deck_market_9x5_45cards.png")
    render_back("", "FLEET DECK", (28, 40, 52)).save(f"{OUT}/back_fleet.png")
    print(len(st), len(mk))
