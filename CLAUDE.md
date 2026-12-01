# Tides of Brass

Simultaneous-turn naval deckbuilder for 2–6 players, built in **Godot 4.7+ with GDScript**. Each player commands one Flagship, plans 3 face-down cards per turn, and every ship moves and fires at the same time. The last Flagship afloat wins.

- Rules (source of truth for gameplay): `docs/RULES.md` (v0.29)
- Design intent, pillars, risks: `docs/GDD.md`
- What was cut and why (do not reintroduce without asking): `docs/DECISIONS.md`
- Code structure and the core API: `docs/ARCHITECTURE.md`
- Work plan by milestone and owner: `docs/ROADMAP.md`
- How the agent team works together: `docs/AGENT_WORKFLOW.md`

## Repo map

```
godot/                 Godot project root (open this folder in the editor)
  scripts/core/        Pure rules engine. No Nodes, no rendering, deterministic.
  scripts/ai/          Bots (RandomBot today; real AI is milestone M3)
  scripts/ui/          Scenes' scripts: board view, planning UI, playback
  scripts/net/         (M4) async/online play
  scenes/              .tscn files
  data/                cards.json, board.json, maps/*.json  (GENERATED, see below)
  assets/              Art exported from the Tabletop Simulator kit
  tests/               Headless test runner, unit tests, balance simulator
tools/
  asset_gen/cards.py   SINGLE SOURCE OF TRUTH for card stats and text
  asset_gen/render_*.py  Draws card sheets, tokens, boards, mats, rules poster
  export_data.py       cards.py + map generator -> godot/data/*.json, per-card PNGs
docs/                  Rules, design doc, architecture, roadmap, agent workflow
```

## Commands

Godot must be on PATH as `godot` (Godot 4.7 or later; 4.4+ likely works).

```bash
# First time after cloning: import assets so textures load
godot --headless --path godot --import

# Run all unit tests (exit code 1 on failure). Optional filter: -- combat
godot --headless --path godot -s res://tests/run_tests.gd

# Balance simulation (bot vs bot)
godot --headless --path godot -s res://tests/sim.gd -- games=200 players=2 map=map1

# Run the game (opens the setup menu; "Debug viewer" there: Space plays a bot turn)
godot --path godot

# After changing cards.py or the map generator
python3 tools/export_data.py
cd tools/asset_gen && python3 render_cards.py && python3 render_world.py && cd ../..
python3 tools/export_data.py   # re-slice card images after re-rendering

# Regenerate sound effects (stdlib only), then re-import
python3 tools/audio_gen/make_sfx.py
godot --headless --path godot --import
```

The Python tools need Pillow (`pip install pillow`) and DejaVu fonts; set `FONT_DIR` if the fonts are not in `/usr/share/fonts/truetype/dejavu/`. On Windows, unzip the DejaVu 2.37 release's `ttf/` folder into `tools/fonts/dejavu/` (git-ignored) and set `FONT_DIR` to that folder.

## Rules for working in this repo

1. **Rules live in `scripts/core/` only.** UI, AI and netcode call the `Match` API and read its events. Never compute damage, movement or coin in UI code.
2. **Determinism is required.** Core code uses the match's `RandomNumberGenerator` (`Match.rng`) and `PlayerState.shuffle()`. Never call `randi()`, `randf()` or `Array.shuffle()` in core or AI code paths that affect game state. Same seed + same plans + same purchases must produce the same game (async play and replays depend on it).
3. **Cards are data.** To change a card, edit `tools/asset_gen/cards.py`, run the export and re-render (see Commands). Never hand-edit `godot/data/*.json` or card PNGs.
4. **Every rules change needs a test** in `godot/tests/unit/`. Tests extend `res://tests/test_case.gd`, are named `test_*`, and must end with `return true` (that's how the runner detects a test that crashed part-way).
5. **Use `preload` constants, not `class_name`**, for core scripts (e.g. `const Match = preload("res://scripts/core/match.gd")`). This keeps headless runs working on a fresh clone without an editor-generated class cache.
6. **Keep `docs/RULES.md` and the code in step.** If you change a rule, update RULES.md in the same change and add a line to `docs/DECISIONS.md`. Gameplay changes need the user's approval first.
7. Run the full test suite before saying a task is done. If Godot is not available, say so plainly rather than claiming tests pass.

## Hex conventions (shared by code, data and art)

- Flat-top hexes, axial coordinates `Vector2i(q, r)`, `s = -q - r`. Board is a hexagon of radius 7 (169 hexes).
- Facing `0..5`: 0 = north `(0,-1)`, then clockwise (1 = NE `(1,-1)`, 2 = SE `(1,0)`, 3 = S, 4 = SW, 5 = NW).
- Port = counterclockwise (`facing - 1`), starboard = clockwise (`facing + 1`).
- Broadside arc (one side) = 5 hexes: see `Hex.arc_cells()`. Bow and stern lines are never in an arc.
- Pixel position: `Hex.to_pixel(c, 112.0)` relative to the centre of a board PNG.

## Gotchas

- `JSON.parse_string` returns floats for numbers; `CardDB` converts the fields the rules use to `int`. Do the same for any new numeric field.
- Rules v0.26: players have **no deck, draw or discard pile**. Every card a player owns is in `PlayerState.hand` (6 starters at setup, buys go straight to it), except cards on the command mat this turn (`PlayerState.played`); at clean-up played starters return to the hand. A sunk player's hand is cleared right after the tick it sinks. Others see only `hand_size` plus `public_holdings()`; never expose another player's `hand`.
- Boarding Party steals a random **market** card from the victim's hand (`TickResolver.stealable_cards()`; uses `Match.rng`, so it is part of replays). Starters and cards on the mat can't be stolen.
- Played market cards go to the shared **market discard** (`Match.market_discard`), not back to the player's hand. Rules v0.25: the market settles at once (`Match._settle_market()`, after setup, every buy and clean-up): an empty market deck immediately takes the market discard, shuffled with `Match.rng`, and empty row slots fill left to right. Full slots are never swept.
- Card ids look like `raking_pass_port__gp` (name + maneuver code); paired port/starboard copies have different ids, and true duplicates get `_2`.

## Agent team

Specialised subagents live in `.claude/agents/`. Delegate to them by file ownership:

| Agent | Owns | Use for |
|---|---|---|
| `rules-engine` | `godot/scripts/core/`, `godot/tests/unit/` | Rules, turn flow, determinism, replays |
| `godot-ui` | `godot/scripts/ui/`, `godot/scenes/` | Planning UI, board view, market UI, playback |
| `ai-opponent` | `godot/scripts/ai/`, `godot/tests/sim.gd` | Bots and balance simulations |
| `netcode` | `godot/scripts/net/` | Async and online play |
| `content-pipeline` | `tools/`, `godot/data/`, `godot/assets/` | Card changes, art regeneration, data export |
| `rules-reviewer` | read-only | Reviews changes against `docs/RULES.md`, finds missing tests |

An agent may read anything but should only edit files it owns. Changes to the `Match` / `TickResolver` public API go through `rules-engine`, and the change must be noted in `docs/ARCHITECTURE.md`.
