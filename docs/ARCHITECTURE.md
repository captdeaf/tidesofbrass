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
| `match.gd` | Setup, turn flow, player choices (Spy, Re-plan, Scrap), market, end of turn, victory; owns RNG, mines, market deck/row, history |

## Match API (the integration contract)

```gdscript
var m = Match.create(player_count, "map1", seed)   # 2..6 players; maps: blank, map1, map2, map3
                                                    # ships auto-placed on home edges, ready to plan
var m = Match.create(player_count, "map1", seed, null, true)  # manual placement (Phase.PLACEMENT)
while m.current_placer() >= 0:                      # clockwise from Red = player 0, 1, ...
    var i = m.current_placer()
    m.place_ship(i, cell, facing)                   # cell in m.placement_cells(i); returns "" or an error
m.place(i, Vector2i(q, r), facing)                  # UNCHECKED helper for tests / scripted scenarios

m.start_turn()                                      # draws 5 for every living player
m.submit_plan(i, ["card_id", "", "card_id"])        # "" = drift; returns "" or an error string
var events = m.resolve_turn()                       # 3 ticks; returns events for playback
while m.is_choosing():                              # paused: Spy / Re-plan / Scrap choices
    for c in m.pending_choices():                   # copies; see "Player choices" below
        m.answer_choice(c["player"], answer)        # returns "" or an error string
    events.append_array(m.resolve_turn())           # applies all answers, continues the turn
# market phase
m.shopping_order()      # clockwise from m.first_buyer
m.current_shopper()     # index or -1 when all done
m.buy(i, row_index)     # returns "" or an error string
m.finish_shopping(i)    # returns "" or an error (market phase only)
m.end_turn()            # port repair, discard hand, pass First Buyer
m.is_over(); m.winners()
```

State worth reading: `m.players[i]` (`hull`, `pos`, `facing`, `hand`, `discard`, `deck`, `plan`, `coin`, `status`, `alive`, `color`), `m.market_row`, `m.market_deck` (top = last element), `m.market_discard` (played market cards, shared; reshuffled into `market_deck` with `m.rng` when the deck runs out during a refill), `m.scrapped` (cards removed from the game by Refit), `m.mines`, `m.board`, `m.history` (all events, purchases and market reshuffles, in order). Since v0.19 there is no `m.removed`: played market cards are no longer removed from the game.

## Placement

`Match.create(n, map, seed)` auto-places every Flagship (a middle hex of its home edge, one row in, facing the centre) and starts in `PLANNING`; this is unchanged and is what tests, `sim.gd`, the debug viewer and `RandomBot` use. `Match.create(n, map, seed, card_db, true)` (`manual_placement`) leaves the ships unplaced and starts in `Phase.PLACEMENT` (appended to the enum, so earlier values keep their numbers). Players place one at a time in `placement_order()`, clockwise from Red; since `board.seats_for(n)` lists the seat colours clockwise from Red and player i sits in seat i, the order is simply `0..n-1` (2 players: Red, Blue; 3: Red, Yellow, Green). After the last placement `first_buyer` is that player (always `n - 1`, the same as auto placement) and the phase becomes `PLANNING`, ready for `start_turn()`.

| method | returns |
|---|---|
| `current_placer()` | index of the player who must place now, or -1 when not in `PLACEMENT` |
| `placement_order()` | player indices in placement order (`0..n-1`) |
| `placement_cells(i)` | `Array[Vector2i]`: player i's home-edge hexes (`board.home_cells[color]`) that are not islands and hold no placed ship; `[]` outside `PLACEMENT` or once i has placed. Callable for a player who is still waiting (preview). |
| `place_ship(i, pos, facing)` | `""` or an error (`"Not the placement phase"`, `"No such player"`, `"Not your turn to place"`, `"Bad position"`, `"Facing must be 0 to 5"`, `"Not a hex of your home edge"`, `"Can't place on an island"`, `"Hex is occupied"`); an invalid call changes nothing. `pos` is a `Vector2i` or `[q, r]`, `i`/`facing` ints; whole floats from JSON are accepted. Any facing 0..5 is legal. |

While in `PLACEMENT`: `start_turn()`, `resolve_turn()` and `end_turn()` refuse with `push_error` (`resolve_turn()` returns `[]`), `submit_plan()` returns an error, `buy()` / `finish_shopping()` return "Not the market phase" and `current_shopper()` is -1. Placement is public (no `private_to`) and uses no randomness: setup consumes `m.rng` identically with or without manual placement, so placing the same hexes and facings as `auto_place()` gives exactly the auto game. Each placement is recorded in `m.history` as `{"type": "place", "player", "pos": [q, r], "facing"}` (ints); feeding `player`, `pos`, `facing` back to `place_ship()` replays it. Auto placement records nothing.

Determinism: given the same `create()` arguments and the same sequence of `place_ship` (or `place`), `submit_plan`, `answer_choice`, `buy` and `finish_shopping` calls, a match replays exactly. Async play, replays and AI lookahead all rely on this.

## Player choices

Intercepted Signals (`spy`), Change Orders (`replan`) and Refit (`scrap`) open a choice after the Act step of their tick (rules: `docs/RULES.md`, "Choices"). `resolve_turn()` then stops after that tick, returns the events so far and sets the phase to `CHOOSING` (`m.is_choosing()`). Each player answers with `answer_choice()`; answers are held, not applied, so the order in which players answer never matters. When no choice is left unanswered, the next `resolve_turn()` applies every answer at once (in player order), emits the choice events and continues with the next tick (or goes to the market after tick 3). Calling `resolve_turn()` while a choice is unanswered returns `[]` and changes nothing. While choosing, `submit_plan()`, `buy()` and `finish_shopping()` return errors, `current_shopper()` is -1, and `start_turn()` / `end_turn()` refuse with `push_error`.

A choice only opens if the card can do something: no choice for Spy or Change Orders in tick 3, Spy with no living enemy, Change Orders or Refit with no free hand card, or a ship that sank that tick.

| method | returns |
|---|---|
| `is_choosing()` | true while the turn is paused for choices |
| `pending_choices()` | Array of copies of the choices still waiting for an answer, ordered by player, **without** the private `seen` and `answer` fields (safe to show to everyone) |
| `choice_for(i)` | player i's choice in this pause, answered or not (`{}` if none), including the private `seen` and `answer`. **Send it only to player i.** |
| `answer_choice(i, answer)` | `""` or an error string; an invalid answer changes nothing; a completed answer cannot be changed |

Choice fields: `player, tick, kind, card` (the card that opened it), `answered`, `answer` (so far), plus
- `spy`: `stage` (`"look"` then `"swap"`), `targets` (living enemy indices), `swap_slots` (`[[a, b]]` in tick 1, else `[]`), `seen` (`{}` until the look, then `{target, card, drift}`; `card` is `""` for an empty slot). **`seen` and `answer` are private to that player** (only in `choice_for(i)`).
- `replan`: `slots` (later slot indices), `cards` (hand cards not face down in a later slot)
- `scrap`: `cards` (same as above)

Answers are JSON-safe Dictionaries (slots and ticks are 0-based; whole floats are accepted for numbers, so answers parsed from JSON work):

| kind | answer | effect |
|---|---|---|
| any | `{}` | decline (for Spy before the look: no look and no swap) |
| `spy` | `{"look": j}` | look at enemy j's next card; if `swap_slots` is not empty, a second answer `{"swap": [a, b]}`, `{"swap": []}` or `{}` completes it |
| `spy` | `{"look": j, "swap": [a, b]}` | look and swap in one answer (used for replays and bots) |
| `spy` | `{"look": j, "swap": []}` | look and decline the swap in one answer (`"swap": null` also means no swap) |
| `replan` | `{"slot": s, "card": id}` | put `id` from hand into later slot s; the card that was there stays in hand |
| `scrap` | `{"card": id}` | remove `id` from hand and the game (to `m.scrapped`) |

**Replays:** every completed choice is recorded in `m.history` as a `choice` event whose `answer` is the full, normalised answer (Spy look and swap combined; when a swap was possible the record always has `"swap"`, `[]` if declined), so each record completes its choice in exactly one `answer_choice()` call. To replay a turn, call `resolve_turn()`, then while `is_choosing()`, feed the recorded `choice` answers (they appear in player order per pause, matching `pending_choices()` order) to `answer_choice(player, answer)` and call `resolve_turn()` again. A future `from_actions(seed, actions)` can use the `choice` records directly as its answer actions. Choices use no randomness.

## Events

Every event is a Dictionary with a `type`. The UI animates them in order; tests assert on them.

**Private events:** an event with a `private_to` field (an int player index) holds hidden information that only that player may see. They stay in `m.history` and in the returned events because replays need them. **Netcode must filter them out before sending events or history to any other player** (for `replan`, it may send others a redacted copy without `card`, so they see that a slot changed). The local debug viewer (`scripts/ui/main.gd`) shows everything; a hot-seat UI must also filter by the viewing player.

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
| `needs_choice` | tick, player, kind ("spy", "replan", "scrap"), card | emitted by `Match` (not `TickResolver`) when a choice opens after this tick; `resolve_turn()` returns right after it |
| `choice` | turn, tick, player, kind, answer, private_to | **private to `player`**: a completed choice, recorded for replays (first events of the continued `resolve_turn()`) |
| `spy_look` | tick, player, target, card, drift, private_to | **private to `player`**: the enemy's planned card for the next tick (`""` / drift for an empty slot) |
| `swap` | tick, player, slots [a, b] | Spy swapped two of the player's later slots (public; the cards stay hidden) |
| `replan` | tick, player, slot, card, private_to | **private to `player`**: Change Orders put `card` in `slot` |
| `scrap` | tick, player, card, private_to | **private to `player`** (rules v0.20: the scrapped card is secret): Refit removed `card` from the game |
| `game_over` | winners, turn_limit (only when true) | match ended; with `m.use_turn_limit`, `end_turn()` of turn 15 appends one to history (not returned by `resolve_turn`), so check `m.is_over()` after `end_turn()` |
| `place` (history only) | player, pos [q, r], facing | a Flagship was placed with `place_ship()` (manual placement only; public) |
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
