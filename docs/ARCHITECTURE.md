# Architecture

Three layers, one direction of dependency:

```
  scripts/ui  ─┐
  scripts/ai  ─┼──▶  scripts/core  ──▶  data/*.json  ◀──  tools/export_data.py  ◀──  tools/asset_gen/cards.py
  scripts/net ─┘        (rules)          (generated)
```

- **core** is pure, deterministic GDScript on `RefCounted` objects. It knows nothing about Nodes, input, rendering or networking.
- **ui / ai / net** drive a `Match` through its public API and read the events it returns.
- **data** is generated from the Python tools, which also draw all art and the Tabletop Simulator kit.

## Core scripts (`godot/scripts/core/`)

Load with `const X = preload("res://scripts/core/x.gd")` (no `class_name`; see CLAUDE.md).

| Script | Role |
|---|---|
| `hex.gd` | Static hex math: directions, distance, rotation, pixel conversion, `arc_cells()`, `is_on_bow_line()` |
| `card_db.gd` | Loads `data/cards.json`; `get_card(id)`, `steps_for(maneuver)`, `starter_deck()`, `market_deck()` |
| `board.gd` | Loads `data/board.json` + `data/maps/<name>.json`; terrain queries, home edges, seat sets |
| `player_state.gd` | One admiral: hull, position, facing, deck/hand/discard, 3-slot plan, coin, status effects |
| `tick_resolver.gd` | `resolve_tick(match, tick) -> Array[events]`: the whole simultaneous-resolution rules |
| `match.gd` | Setup, turn flow, market, end of turn, victory; owns RNG, mines, market deck/row, history |

## Match API (the integration contract)

```gdscript
var m = Match.create(player_count, "map1", seed)   # 2..6 players; maps: blank, map1, map2, map3
m.place(i, Vector2i(q, r), facing)                  # optional; setup auto-places on home edges

m.start_turn()                                      # draws 5 for every living player
m.submit_plan(i, ["card_id", "", "card_id"])        # "" = drift; returns "" or an error string
var events = m.resolve_turn()                       # 3 ticks; returns events for playback
# market phase
m.shopping_order()      # clockwise from m.first_buyer
m.current_shopper()     # index or -1 when all done
m.buy(i, row_index)     # returns "" or an error string
m.finish_shopping(i)
m.end_turn()            # port repair, discard hand, pass First Buyer
m.is_over(); m.winners()
```

State worth reading: `m.players[i]` (`hull`, `pos`, `facing`, `hand`, `discard`, `deck`, `plan`, `coin`, `status`, `alive`, `color`), `m.market_row`, `m.market_deck` (top = last element), `m.market_discard` (played market cards, shared; reshuffled into `market_deck` with `m.rng` when the deck runs out during a refill), `m.mines`, `m.board`, `m.history` (all events, purchases and market reshuffles, in order). Since v0.19 there is no `m.removed`: played market cards are no longer removed from the game.

Determinism: given the same `create()` arguments and the same sequence of `place`, `submit_plan`, `buy` and `finish_shopping` calls, a match replays exactly. Async play, replays and AI lookahead all rely on this.

## Events

Every event is a Dictionary with a `type`. The UI animates them in order; tests assert on them.

| type | fields | meaning |
|---|---|---|
| `reveal` | tick, player, card, drift | a card (or a drift) is revealed |
| `move` | tick, player, path (Array of Vector2i), facing | the hexes the ship moved through, ending where it stops |
| `collision` | players [a, b], cell | two ships collided (damage arrives in `damage`) |
| `hit` | tick, source, target, amount, side ("port", "starboard", "board") | an attack landed (before brace/evade) |
| `mine_hit` | player, cell | a ship hit an armed mine |
| `damage` | tick, player, amount, hull | total damage taken this tick after brace/evade, and hull after repairs |
| `sink` | tick, player | a Flagship sank |
| `mine_placed` | tick, cell | a mine was laid (arms next tick) |
| `steal` | player, from, card | Boarding Party took a card |
| `needs_choice` | tick, player, kind ("spy", "replan", "scrap") | a card needs a decision; not implemented yet (ROADMAP M1) |
| `game_over` | winners | match ended |
| `buy` (history only) | turn, player, card | a market purchase |
| `market_reshuffle` (history only) | turn, cards | the market deck ran out during a refill and the market discard (`cards` = its size) was shuffled into a new market deck |

## Data files (`godot/data/`, generated)

`cards.json`
```json
{ "version": "0.18",
  "maneuvers": { "GP": { "label": "Gentle Port", "steps": "FL" }, ... },
  "starter": [ { "id": "full_ahead__s2", "name": "Full Ahead", "maneuver": "S2",
                 "action": { "type": "none" }, "coin": 1, "count": 2,
                 "image": "res://assets/cards/starter/full_ahead__s2.png", ... } ],
  "market":  [ { "id": "raking_pass_port__gp", "cost": 2, "coin": 1, "count": 1,
                 "action": { "type": "fire", "sides": ["port"], "damage": 2 }, ... } ] }
```
Maneuver steps: `F` forward 1, `B` back 1, `L` turn 60° port, `R` turn 60° starboard. Action types: `none, fire, board, ram, mine, repair, brace, evade, head_of_steam, slingshot, spy, replan, scrap` (see `tools/export_data.py: parse_action`).

`board.json`: radius, directions, home cells per colour, seat sets per player count, player colours.
`maps/<name>.json`: list of `{q, r, kind, dir}` terrain entries (`island, reef, current, trade, port`) plus the board image path.

## Assets (`godot/assets/`)

Generated by `tools/asset_gen` and identical to the Tabletop Simulator kit:
- `cards/starter/*.png`, `cards/market/*.png`: one image per card id (409x585); plus the TTS sheets and `back_fleet.png`.
- `tokens/`: ship tokens per colour (drawn for a 256 px hex; scale 112/256 on the board), terrain tokens, First Buyer token.
- `boards/`: blank board and 3 maps (hex size 112 px, origin at image centre).
- `mats/`: command mats per colour with hull track. `reference/`: firing arcs, rules poster.

## Tests (`godot/tests/`)

- `run_tests.gd`: headless runner for `tests/unit/test_*.gd`.
- `test_case.gd`: base class with `check`, `check_eq`, and helpers `duel()` and `run_tick()` for single-tick scenarios on the blank map.
- `sim.gd`: bot-vs-bot simulator printing JSON stats.
