# Tides of Brass

A simultaneous-turn naval deckbuilder for 2–6 players. Plan three face-down cards, then every Flagship moves and fires at once. Last ship afloat wins.

This repo is set up for development in **Godot 4.7+** with **Claude Code** and a team of specialised agents.

## What's here

- `godot/`: the Godot project. It contains a rules engine with unit tests (`scripts/core`), a random bot, a debug viewer that plays bot turns on the real board art, a headless test suite and a balance simulator.
- `godot/assets/`: all art from the Tabletop Simulator kit (cards, one PNG per card, ship and terrain tokens, boards, command mats, reference sheets).
- `godot/data/`: cards, board and maps as JSON, generated from `tools/`.
- `tools/`: the Python generators that draw every card, token and board, plus `export_data.py`.
- `docs/`: rules (v0.20), design doc, architecture, roadmap, decisions log, agent workflow.
- `CLAUDE.md` and `.claude/`: project instructions, 6 subagents, 5 slash-command skills and permissions for Claude Code.

## Quick start

1. Install Godot 4.7 or later and make sure `godot` runs from your terminal (on macOS, add an alias to `/Applications/Godot.app/Contents/MacOS/Godot`; on Windows, add the folder with `Godot_v4.x.exe` to PATH and rename or alias it to `godot`).
2. Install Claude Code: see https://code.claude.com/docs/en/overview
3. Unzip, then:
   ```bash
   cd tides-of-brass
   git init && git add -A && git commit -m "Tides of Brass starter"
   godot --headless --path godot --import          # first-time asset import
   godot --headless --path godot -s res://tests/run_tests.gd
   godot --path godot                               # debug viewer: Space plays a bot turn
   claude
   ```
4. First prompt to Claude: **"Do milestone M0 from docs/ROADMAP.md, starting with the tests."**

The code was checked with a GDScript parser and a Python mirror of the rules, but it has not been run inside Godot yet, so expect M0 to fix a few small engine-version issues.

## Regenerating art and data

Needs Python 3 with Pillow (`pip install pillow`) and the DejaVu fonts (set `FONT_DIR` if they aren't in `/usr/share/fonts/truetype/dejavu/`).

```bash
cd tools/asset_gen && python3 render_cards.py && python3 render_world.py && cd ../..
python3 tools/export_data.py
```

Or just ask Claude: `/change-card Heavy Broadside costs 4`.
