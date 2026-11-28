"""Export game data from tools/asset_gen/cards.py (the single source of truth for cards)
into JSON for Godot, and slice the TTS card sheets into one PNG per card.

Run from the repo root:  python3 tools/export_data.py
Re-run after any change to cards.py or the map generator, then run the Godot tests.
"""
import json, os, re, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
GEN = os.path.join(ROOT, "tools", "asset_gen")
sys.path.insert(0, GEN)

import cards as C  # noqa: E402

GODOT = os.path.join(ROOT, "godot")
DATA = os.path.join(GODOT, "data")
ASSETS = os.path.join(GODOT, "assets")
os.makedirs(os.path.join(DATA, "maps"), exist_ok=True)



def slug(s):
    return re.sub(r"[^a-z0-9]+", "_", s.lower()).strip("_")


def parse_action(card):
    """Turn the printed action line into a structured action the engine can run."""
    a = (card["action"] or "").strip()
    low = a.lower()
    m = re.search(r"(\d+)\s*dmg", low)
    dmg = int(m.group(1)) if m else 0
    name = card["name"]
    if low.startswith("fire both"):
        act = {"type": "fire", "sides": ["port", "starboard"], "damage": dmg}
        if name == "Crossing the T":
            act["bow_bonus_damage"] = 4
        if name == "Chain Shot":
            act["slow_target"] = True
        return act
    if low.startswith("fire port"):
        return {"type": "fire", "sides": ["port"], "damage": dmg}
    if low.startswith("fire starboard"):
        return {"type": "fire", "sides": ["starboard"], "damage": dmg}
    if low.startswith("board"):
        return {"type": "board", "damage": dmg, "steal_hand_market": True}
    if low.startswith("ram"):
        return {"type": "ram", "damage": dmg, "self_damage": 1}
    if low.startswith("drop a mine"):
        return {"type": "mine", "damage": dmg}
    if low == "brace":
        return {"type": "brace"}
    if low == "evade":
        return {"type": "evade", "reduce": 1, "ticks": 1}
    if low == "smoke":
        return {"type": "evade", "reduce": 1, "ticks": 2}
    if low == "build speed":
        return {"type": "head_of_steam", "extra": 1}
    if low == "ride the current":
        return {"type": "slingshot", "distance": 4}
    if low == "spy":
        return {"type": "spy"}
    if low == "re-plan":
        return {"type": "replan"}
    if low == "scrap":
        return {"type": "scrap"}
    if a == "":
        return {"type": "none"}
    raise ValueError(f"Unparsed action on {name}: {a!r}")


def export_cards():
    out = {"version": "0.26", "maneuvers": {}, "starter": [], "market": []}
    for code, (label, steps) in C.MANEUVERS.items():
        out["maneuvers"][code] = {"label": label, "steps": steps}
    # Individual images are sliced from the sheets in the same order as expand().
    for group, cards, sheet_cols in (("starter", C.STARTER, C.STARTER_COLS), ("market", C.MARKET, C.MARKET_COLS)):
        idx = 0
        seen = {}
        for c in cards:
            base = slug(c["name"]) + "__" + c["man"].lower()
            seen[base] = seen.get(base, 0) + 1
            cid = base if seen[base] == 1 else f"{base}_{seen[base]}"
            entry = {
                "id": cid,
                "name": c["name"],
                "doctrine": c["doctrine"],
                "kind": c["kind"],
                "maneuver": c["man"],
                "action": parse_action(c),
                "action_text": c["action"],
                "rules_text": c["text"],
                "coin": int(c["coin"]),
                "count": int(c["count"]),
                "image": f"res://assets/cards/{group}/{cid}.png",
                "sheet_index": idx,
            }
            if c["cost"] is not None:
                entry["cost"] = int(c["cost"])
            act = entry["action"]
            if group == "market" and act["type"] == "fire":
                want = 0 if len(act["sides"]) == 2 else 1
                assert entry["coin"] == want, f"{cid}: coin {entry['coin']}, coin rule says {want}"
            out[group].append(entry)
            idx += c["count"]
    with open(os.path.join(DATA, "cards.json"), "w") as f:
        json.dump(out, f, indent=2)
    return out


def slice_sheets(data):
    from PIL import Image
    CW, CH = 409, 585
    sheets = {"starter": (C.STARTER_SHEET, C.STARTER_COLS), "market": (C.MARKET_SHEET, C.MARKET_COLS)}
    for group, (fname, cols) in sheets.items():
        sheet = Image.open(os.path.join(ASSETS, "cards", fname))
        os.makedirs(os.path.join(ASSETS, "cards", group), exist_ok=True)
        for e in data[group]:
            i = e["sheet_index"]
            box = ((i % cols) * CW, (i // cols) * CH, (i % cols + 1) * CW, (i // cols + 1) * CH)
            sheet.crop(box).save(os.path.join(ASSETS, "cards", group, e["id"] + ".png"))


def export_board_and_maps():
    import render_world as W
    board = {
        "radius": W.R,
        "hex_convention": "flat-top, axial (q, r); facing 0 = north (0,-1), clockwise",
        "directions": [list(d) for d in W.DIRS],
        "sides": [{"player": p, "index": i} for i, (p, _) in enumerate(W.SIDES)],
        "seat_sets": {
            "2": ["Red", "Blue"], "3": ["Red", "Yellow", "Green"],
            "4": ["Red", "Orange", "Blue", "Green"],
            "5": ["Red", "Orange", "Yellow", "Blue", "Green"],
            "6": ["Red", "Orange", "Yellow", "Blue", "Green", "Purple"],
        },
        "home_cells": {p: [] for p, _ in W.SIDES},
        "player_colors": {p: "#%02x%02x%02x" % W.PLAYERS[p] for p in W.PLAYERS},
    }
    for c in W.cells():
        h = W.home(*c)
        if h:
            board["home_cells"][h].append(list(c))
    with open(os.path.join(DATA, "board.json"), "w") as f:
        json.dump(board, f, indent=1)
    maps = {"blank": {}}
    for i, seed in enumerate([11, 23, 47], 1):
        maps[f"map{i}"] = W.gen_map(seed)
    for name, terrain in maps.items():
        items = [{"q": q, "r": r, "kind": k, "dir": d} for (q, r), (k, d) in sorted(terrain.items())]
        assert all(it["kind"] != "port" for it in items), f"{name}: port buoy was removed in v0.24"
        with open(os.path.join(DATA, "maps", name + ".json"), "w") as f:
            json.dump({"name": name, "terrain": items,
                       "image": f"res://assets/boards/board_{'blank' if name == 'blank' else name}.png"}, f, indent=1)


if __name__ == "__main__":
    os.chdir(GEN)  # generators import each other relative to this folder
    d = export_cards()
    slice_sheets(d)
    export_board_and_maps()
    print("starter", sum(c["count"] for c in d["starter"]), "market", sum(c["count"] for c in d["market"]))
