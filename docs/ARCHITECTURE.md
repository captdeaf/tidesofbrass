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
| `hex.gd` | Static hex math: directions, distance, rotation, pixel conversion, `arc_cells()`, `bow_points_toward()` (Crossing the T, v0.21) |
| `card_db.gd` | Loads `data/cards.json`; `get_card(id)`, `steps_for(maneuver)`, `starter_hand()` (v0.26: the 6 starters, one each; was `starter_deck()`), `market_deck()` |
| `board.gd` | Loads `data/board.json` + `data/maps/<name>.json`; terrain queries, home edges, seat sets |
| `player_state.gd` | One admiral: hull, position, facing, `hand` (v0.26: every card owned that is not on the mat; there is no deck or discard), 3-slot plan, `played` (cards on the command mat this turn), coin, status effects, `copy()`; static `shuffle()` (Match.rng Fisher-Yates, now only used for the market deck and by `clone_for()`). v0.26 removed `deck`, `discard`, `draw()`, `discard_add()`, `discard_take_top()` and `HAND_SIZE` |
| `tick_resolver.gd` | `resolve_tick(match, tick) -> Array[events]`: the whole simultaneous-resolution rules; shared movement helpers (`make_order`, `walk_order`, `push_target`, `reef_hurts`, `drops_mine`, `brace_total`), Boarding Party helpers (`stealable_cards`, `boarding_order`, v0.27; `pick_steals`, v0.29) and `preview_solo()` (behind `Match.preview_plan()`) |
| `match.gd` | Setup, turn flow (whole-plan and, v0.29, sealed slot-by-slot turns), player choices (Change Orders only since v0.27), removing a player (v0.29), market, end of turn, victory; owns RNG, mines, market deck/row, history, the action log (`actions`, `from_actions`, `to_dict`); search support (`clone`, `public_holdings`, `clone_for`, `simulate_turn`) |

## Match API (the integration contract)

```gdscript
var m = Match.create(player_count, "map1", seed)   # 2..6 players; maps: blank, map1, map2, map3
                                                    # ships auto-placed on home edges, ready to plan
var m = Match.create(player_count, "map1", seed, null, true)  # manual placement (Phase.PLACEMENT)
while m.current_placer() >= 0:                      # clockwise from Red = player 0, 1, ...
    var i = m.current_placer()
    m.place_ship(i, cell, facing)                   # cell in m.placement_cells(i); returns "" or an error
m.place(i, Vector2i(q, r), facing)                  # UNCHECKED helper for tests / scripted scenarios

m.start_turn()                                      # v0.26: no draw (every card is already in hand)
m.submit_plan(i, ["card_id", "", "card_id"])        # "" = drift; returns "" or an error string
var events = m.resolve_turn()                       # 3 ticks; returns events for playback
# or, online (v0.29, see "Sealed turns"): seal_plan(i, [bool, bool, bool]), then per tick
# reveal_slot(i, card) / disclose_steal(v, cards) and resolve_turn() (Phase.REVEALING between ticks)
while m.is_choosing():                              # paused: Change Orders choices (v0.27: the only kind)
    for c in m.pending_choices():                   # copies; see "Player choices" below
        m.answer_choice(c["player"], answer)        # returns "" or an error string
    events.append_array(m.resolve_turn())           # applies all answers, continues the turn
# market phase
m.shopping_order()      # clockwise from m.first_buyer
m.current_shopper()     # index or -1 when all done
m.buy(i, row_index)     # returns "" or an error string
m.buy_error(i, row_index)  # "" if buy() would succeed now, else buy()'s error; no side effects, not logged
m.finish_shopping(i)    # returns "" or an error (market phase only)
m.end_turn()            # clean-up: played starters back to hand, market cards to the market discard, pass First Buyer
m.is_over(); m.winners()
m.remove_player(i)      # v0.29 online kick: i's Flagship sinks now; "" or an error (see "Removing a player")
m.removals_this_turn()  # v0.29: players removed this turn (netcode's disclosure epoch)

# UI helpers (read only: never change the match, never use m.rng)
m.preview_plan(i, ["id", "", "id"])   # solo ghost path, facing, arcs per tick (see "Plan preview")
m.player_view(i)                        # JSON-safe state as player i may see it (i = -1: spectator)
m.events_for(i, events)                 # drop events private to other players
m.plan_after_answer(i, answer)          # player i's plan as it would be after this choice answer (see "Player choices")

# search support for bots (see "Search support")
var c = m.clone()                       # exact independent copy (hidden state + rng), empty action log
m.public_holdings(i)                    # per player: cards known to be owned, from public info (i = viewer)
var d = m.clone_for(i, rng)             # copy with everything i can't see redealt using rng (not m.rng)
d.simulate_turn(plans, answer = null)   # resolve the whole turn fast, unlogged; returns a summary

# saving, replays, async play (see "Action log")
m.actions                                   # JSON-safe input log, entry 0 = config
var m2 = Match.from_actions(log)            # replay a whole log; null if it doesn't apply
var m3 = Match.from_actions(log, null, k)   # replay log[0..k-1]: a live match to continue
var r = Match.replay(log, null, k)          # {"match", "error", "index"} without push_error
m.apply_action(entry)                       # apply one log entry; "" or an error
m.action_error(entry)                       # "" if apply_action(entry) would accept it; no side effects

# lockstep / online play (see "Lockstep support")
m.state_hash()                              # SHA-256 hex of everything that affects future play
m.plan_error(i, plan)                       # "" if submit_plan(i, plan) would accept it; no side effects
m.answer_error(i, answer)                   # "" if answer_choice(i, answer) would accept it
m.place_error(i, pos, facing)               # "" if place_ship(i, pos, facing) would accept it
m.finish_shopping_error(i)                  # "" if finish_shopping(i) would accept it
m.seal_error(i, filled); m.reveal_error(i, card); m.disclose_error(v, cards); m.remove_player_error(i)  # v0.29
m.to_dict()                                 # JSON-safe snapshot of the whole state (secret!)
Match.to_json_safe(events)                  # Vector2i -> [q, r] etc., for sending events
```

Refusals: `start_turn()`, `resolve_turn()` and `end_turn()` refuse with `push_error` and change nothing while placing, while choosing or revealing (`resolve_turn()` while answers, reveals or disclosures are missing just returns `[]`, no error, nothing logged) and after the game is over; `resolve_turn()` also refuses in the market phase (the turn is already resolved). `submit_plan()` returns an error after the game is over, for a bad player index or for a slot that is not a String; `finish_shopping()` returns an error for a bad player index.

State worth reading: `m.players[i]` (`hull`, `pos`, `facing`, `hand`, `plan`, `played`, `coin`, `status`, `alive`, `color`), `m.market_row`, `m.market_deck` (top = last element), `m.market_discard` (played market cards, shared; rules v0.25: reshuffled into `market_deck` with `m.rng` as soon as the deck is empty, see "Market settling" under Events), `m.mines`, `m.board`, `m.history` (all events, purchases, market reshuffles and clean-up refills, in order). Since v0.19 there is no `m.removed`: played market cards are no longer removed from the game. v0.27 removed `m.scrapped` and `m.scrapped_by` (Refit was cut): a card only leaves the game with a sunk player's hand.

**Played cards (v0.21).** When a tick resolves, each living player's card for that tick leaves `hand` and is appended to `players[i].played` (the command mat), in tick order. They stay there through the market phase. `end_turn()` (clean-up) then, for every player in seat order (sunk players included), moves `played` in order: starters back to that player's `hand` (v0.26; a sunk player's starters leave the game), market cards to `m.market_discard`. Consequences: Boarding Party can never steal a card played this turn; this turn's played market cards are not in `m.market_discard` during shopping (a reshuffle while shopping doesn't include them); a sunk player's played market cards reach the market discard at the next clean-up, its played starters leave the game. If the game ends mid-turn, `played` is left as is. `winners()` returns sorted player indices.

## Plan preview

`m.preview_plan(i, plan) -> Array` shows the planning UI where player i's ship would go with `plan` (3 slots, card id or `""` = drift, like `submit_plan()`). It is a **solo** preview: other ships are ignored (no collisions, no attacks or Chain Shot from enemies, nobody else sets off a mine first), so it equals real resolution whenever no other ship interferes (fuzz-tested on every map in `tests/unit/test_preview.gd`). Terrain, currents and mines are public, so they count: every mine on the board is treated as armed (all mines arm at the start of a tick), a mine the ship hits is gone for later ticks, and a mine it lays arms from the next tick. It uses the resolver's own helpers (`TickResolver.make_order`, `walk_order`, `push_target`, `reef_hurts`, `drops_mine`, `brace_total`), so it can't drift from the rules.

- Starts from the ship's current position, facing and status (Chain Shot `slowed`, a stored Head of Steam bonus). In `PLANNING` call it after `start_turn()` (which clears last turn's slowed / Head of Steam).
- Ticks: 0..2, except while `CHOOSING` or `REVEALING` (v0.29), when it previews only the ticks from `next_tick()` on (earlier slots are ignored), from where the ship is now. A slot holding `Match.SEALED` is not a card id (returns `[]`): in a sealed turn the client passes its own cards. Pass the plan as it will be after your answer (e.g. a Change Orders card in its new slot).
- Cards are **not** checked against the hand ("what if" previews work). Returns `[]` for a bad player index, a sunk player, a plan that is not 3 Strings, or an unknown card id.
- Never changes the match and never uses `m.rng` (`to_dict()` is identical before and after).

One entry per previewed tick:

| field | meaning |
|---|---|
| `tick` | 0..2 |
| `card`, `drift` | the card id (`""` = drift) |
| `action` | the card's action type (`"none"` for a drift) |
| `maneuver`, `steps` | maneuver code after Chain Shot (`"S1"` when slowed, except `"HOLD"`), and the step string the ship tries (Slingshot ride and Head of Steam hexes included). Rules v0.22: once an island or the edge stops it (`blocked`), the remaining `F` / `B` steps are skipped but the remaining `L` / `R` turns are still made |
| `start` | where the ship starts the tick |
| `path` | Array of Vector2i, **start hex included**, then every hex entered in order, then the current push hex if pushed: exactly the `move` event's `path` |
| `end_pos`, `facing_after` | where the ship ends (after the push) and its facing: the `move` event's last hex and `facing` |
| `blocked` | `"island"`, `"edge"` or `""`: the maneuver was stopped by terrain (1 damage); `facing_after` includes the turns made after the stop (v0.22) |
| `pushed_to`, `push_blocked` | the hex a current pushed it into (or `null`); `"island"` / `"edge"` if the push was stopped (1 damage) |
| `hazards` | Array of `{cause ("island", "edge", "reef", "mine"), cell, amount}` for this tick |
| `damage` | total hazard damage this tick, halved if the card is Brace (Feint): what the `damage` event would say with no enemy around |
| `slowed`, `hold`, `slingshot` | Chain Shot applied; a Hold maneuver; the Slingshot rode the current |
| `steam_cells` | `Array[Vector2i]`: the Head of Steam extra hexes actually entered this tick (the hexes entered by the last `steam_extra` forward steps, in order; always the end of the walk, before any current push hex). `[]` with no bonus, when it was wasted on a Hold, or when an island / the edge stopped the ship before them (the bonus is lost) |
| `steam_extra`, `steam_lost`, `steam_next` | Head of Steam hexes added to `steps` this tick (not walked if `blocked` stopped the ship first: the bonus is then lost, v0.22); a bonus wasted by a Hold card; the bonus stored for the next card after this tick |
| `fire_sides`, `arcs` | sides that fire (`[]` if the card doesn't fire) and `{"port": [...], "starboard": [...]}`: `Hex.arc_cells()` from `end_pos` / `facing_after` for the firing sides, `[]` for the others |
| `board_cells` | Boarding Party: the on-board hexes next to `end_pos` (else `[]`) |
| `mine_cell` | Lay Mines: the hex where the mine drops (`null` if none, e.g. the ship ended where it started) |

Example (blank map, ship at (0, 0) facing north, plan `["raking_pass_port__gp", "", "heave_to__hold"]`), first entry:

```gdscript
{"tick": 0, "card": "raking_pass_port__gp", "drift": false, "action": "fire", "maneuver": "GP", "steps": "FL",
 "start": Vector2i(0, 0), "path": [Vector2i(0, 0), Vector2i(0, -1)], "end_pos": Vector2i(0, -1), "facing_after": 5,
 "blocked": "", "pushed_to": null, "push_blocked": "", "hazards": [], "damage": 0,
 "slowed": false, "hold": false, "slingshot": false, "steam_cells": [], "steam_extra": 0, "steam_lost": 0, "steam_next": 0,
 "fire_sides": ["port"],
 "arcs": {"port": [Vector2i(-1, 0), Vector2i(-2, 1), Vector2i(0, 0), Vector2i(0, 1), Vector2i(-1, 1)], "starboard": []},
 "board_cells": [], "mine_cell": null}
```

Entries hold Vector2i; pass them through `Match.to_json_safe()` to send them.

## Player view

`m.player_view(i) -> Dictionary` is the match as player i may see it, already JSON-safe (cells are `[q, r]`). `i = -1` is a spectator (no `me`, no private events). It never holds the seed, the RNG state, the action log, another player's hand, the card ids in another player's plan, or another player's choice details. v0.26: there are no player decks or discards; another player's hand shows only as `hand_size` plus the public holdings. It changes nothing.

| key | contents |
|---|---|
| `viewer` | i (or -1) |
| `config` | the log's config entry **without `seed`** |
| `turn`, `phase`, `phase_name`, `next_tick` (while choosing or revealing, else 0), `first_buyer`, `use_turn_limit`, `current_placer`, `placed`, `current_shopper`, `shopping_order` (market phase only), `is_over`, `winners` (only once over) | public turn state |
| `players` | per player: `index, color, hull, alive, pos, facing, status` (evade / slowed / head_of_steam: all from revealed cards), `coin_earned, coin, played` (cards revealed this turn, on the command mat), `hand_size`, `known_cards` (from `public_holdings(i)`, see "Search support"; exact since v0.27), `slots_filled` (see below). Exactly these 13 keys. v0.26 removed `deck_size`, `discard_size`, `discard_top` and `discard`; v0.27 removed `unknown_removed` |
| `market_row`, `market_deck_size`, `market_discard` (full, public since v0.19) | market (v0.27 removed `scrapped_count`) |
| `mines` | `[{cell, armed, damage}]` (mine tokens are on the board) |
| `choices` | while choosing: every open choice as `{player, tick, kind, card, answered}` only (the card that opened it was revealed) |
| `stepwise`, `awaiting_reveal`, `awaiting_disclosure` | v0.29 sealed turns: whether this turn resolves slot by slot; `reveal_needed()` and `steals_needed()` (players the tick `next_tick` still waits for; `[]` outside `REVEALING`) |
| `history` | `events_for(i, m.history)` |
| `me` (i >= 0) | `index, hand, plan` (own face-down cards; the hand still lists cards face down in later slots; in a sealed turn the match does not know them either, so unrevealed slots show `"?"` = `Match.SEALED` and the client fills in its own cards), `choice` (`choice_for(i)`, with its private `answer`). v0.26 removed `deck_cards` and `discard`; v0.27 removed `scrapped` |

What counts as public follows RULES.md "What players can see" (v0.27): hands are held hidden and their size is public, but what each player owns is always exactly known from public info (`known_cards`: starters + buys + steals − played market cards − stolen; nothing leaves a hand in secret since Refit was cut). Showing hands as a count plus `known_cards` (not as the hand itself) is presentation, not secrecy; the real secrets are face-down plan cards, choice answers and the market deck order.

`slots_filled: [bool, bool, bool]` (every player's entry, the viewer's own included): slot s is `true` when `plan[s]` holds a card, whether still face down or already revealed (a revealed card is also in `played`), and `false` for a drift. It reads the current plan, so Change Orders shows once the answers are applied (the next `resolve_turn()` call; held answers change nothing), consistent with the public `replan_slot` event (v0.22: using Change Orders is public, which slot but not which card; the `replan` event with the card stays private). All `false` after `start_turn()` until that player submits a plan, and again after `end_turn()`, which now empties every player's plan at clean-up (sunk players included). A submitted all-drift plan is also all `false`. Card ids of unrevealed slots never appear.

`m.events_for(i, events) -> Array` returns deep copies of `events` without those whose `private_to` is another player (`private_to` may be an int or a whole float from JSON; `i = -1` drops every private event). Use it on `resolve_turn()` results and on `m.history` before showing them to player i.

## Search support

For bots that search (M3). None of these read or advance the original's `m.rng`; clones share the read-only `db` and `board` with the original (never change those).

**`m.clone(with_history = false) -> Match`**: a full, independent deep copy: every player (hand, plan, played, coin, status), mines, market deck / row / discard, open choices (with their private `answer`), phase, turn, First Buyer, `use_turn_limit`, shopping state and the **rng seed and state**, so the clone continues exactly like the original (same steals, same reshuffles). Changing either never changes the other. `history` is empty unless `with_history` is true or the game is over (`winners()` reads it); the clone records its own events from then on. `actions` is always **empty** and `replayable` is false: a clone is a scratch board, never a save (its `to_dict()` has `config: {}`).

**`m.public_holdings(viewer) -> Array`**: for every player, what they own, worked out only from public information (v0.27): the 6 starters + buys + Boarding Party steals gained (the stolen card is revealed) − steals lost − played market cards cleaned up to the market discard; a sunk player holds nothing. Since v0.27 (Refit cut) this is **exact** for every player and every viewer: `known_cards` always equals the real hand + `played` (tested through whole games in `test_clone.gd`). One Dictionary per player index:

| key | meaning |
|---|---|
| `player`, `alive` | index, still afloat |
| `known_cards` | `{id: count}`: every card they own (hand + mat), exactly |
| `played` | cards on their command mat this turn (revealed) |
| `hand_size` | public count. The hand includes cards face down in later slots |
| `hidden` | `{id: count}` = `known_cards` − `played`: exactly the hand's contents |
| `hidden_count` | `hand_size` (the counts in `hidden` add up to it) |
| viewer only | `hand` (in order), `plan` |

`viewer = -1` gives the public entry for everyone. v0.26 removed `deck_size`, `discard_size`, `discard_top`, `discard` and `deck_cards`; v0.27 removed `unknown_removed` and the viewer's `scrapped`.

**`m.clone_for(viewer, rng, with_history = false) -> Match`** (determinization): a `clone()` in which everything `viewer` can't see is redealt at random using `rng` (the caller's generator, never `m.rng`). Since v0.27 every holding is public, so **the only hidden information is face-down plans (and choice answers) and the market deck order**:
- Other players keep exactly their cards (`public_holdings(viewer)` is exact); only their hand order is reshuffled. The mat stays exactly as it is. (v0.26 sampled secret Refit scraps here; that is gone.)
- Their plans: revealed slots stay. While `PLANNING` the unrevealed slots are empty (not submitted: the bot samples them). While `CHOOSING`, an unrevealed slot that holds a card (public: `slots_filled`) gets a random card of their hand. Their open choices are reset to unanswered (`answer` {}, Change Orders `cards` recomputed from the clone's plan). Sunk players' plans are emptied.
- The viewer's own cards, plan and choice stay exact (v0.26: there is no deck order to reshuffle).
- The market deck keeps its contents (they are public: every market card not in the row, the market discard or anyone's `known_cards`) and is sorted, then reshuffled, so its order depends only on `rng`, never on the real order (other players' hands are likewise sorted before their shuffle); row and market discard stay.
- `clone.rng` is reseeded from `rng`, so the original's seed and state can't be read through the clone. `history` is `[]` (with `with_history`, or when the game is over: `events_for(viewer, m.history)`); `actions` is empty.
- Approximations: while choosing, the cards put in an enemy's unrevealed slots are uniform over their hand; nothing weighs which cards they were more likely to plan.
- **Sealed turns (v0.29)**: `clone_for(viewer, rng, with_history = false, own_plan = [])`. The match never knows the cards behind `SEALED` slots, so they can't leak (tested: matches that differ only in the cards behind sealed slots are identical, hash equal and give identical clones). In the clone, another player's `SEALED` slot is an unrevealed slot as above (a random hand card while `REVEALING` or `CHOOSING`, empty while `PLANNING`); cards already revealed for the tick about to resolve stay. The viewer's own `SEALED` slots take `own_plan[s]` (its client's real cards: pass them), else they are treated like another player's. The clone has no `SEALED` slot and no sealed bookkeeping left: it is an ordinary whole-plan match (its choices take `{"slot", "card"}`; a held sealed answer of the viewer is reset to unanswered), so bots can search on it unchanged.

**`m.simulate_turn(plans, answer = null, with_events = false) -> Dictionary`**: resolves the whole turn (3 ticks) in one call, for search; use it on a clone in `PLANNING` after `start_turn()`. `plans[i]` is player i's 3 slots (card ids from the hand or `""`) for every player index (`null` or `[]` = three drifts; sunk players are ignored). Choices are declined, or answered by `answer`, a `Callable (match, choice) -> Dictionary` called once with `choice_for(i)` for each open choice in player order (an invalid answer counts as a decline). The match ends exactly as `submit_plan()` for every living player + `resolve_turn()` (+ the same answers) would leave it, `history` included: `MARKET` with coin counted, or `GAME_OVER`. Nothing is added to `actions` (`replayable` becomes false). Returns:

| key | meaning |
|---|---|
| `error` | `""`, or why the call was refused (not planning, wrong number of plans, a slot that is not 3 Strings, a card not in hand); then nothing changed and no other key is present |
| `hull`, `hull_before`, `alive`, `pos`, `facing`, `coin_earned`, `coin` | per player index, after the turn (before shopping and `end_turn()`; v0.24: clean-up never changes hull) |
| `catch_up` | per player: `1` if its `coin` includes the catch-up coin (hull <= `Match.CATCH_UP_HULL` after the turn), else `0`; always `0` for a sunk player or when the game ended (no income is counted then). Computed by the same helper (`_catch_up_coin`) that `_compute_income()` pays it with, so `coin - catch_up` is the income before catch-up; bots should read this instead of re-deriving it (M3 review) |
| `damage_taken` | per player: sum of its `damage` events (after Brace / Evade; terrain, collisions and mines included) |
| `damage_dealt` | per player: sum of the `hit` amounts it caused (before Brace / Evade) |
| `sunk` | players that sank this turn; `game_over`, `winners` (`[]` unless over) |
| `events` | the turn's events (only with `with_events = true`) |

Measured headless (Godot 4.7.2, this machine, mid-game turn 6 on map1, average of 500 calls): 2 players: `clone()` 0.03 ms, `clone_for()` 0.11 ms, `simulate_turn()` 0.33 ms; 6 players (5 afloat): 0.06 ms, 0.31 ms, 0.78 ms. Tested in `tests/unit/test_clone.gd` (clone continues identically, independence, holdings, redeal consistency, `simulate_turn()` against the normal path on many seeds, `catch_up`, and no leak through `clone_for()`: matches that differ only in an enemy's face-down plan slots or hidden choice answer give identical clones for the same caller seed, while planning and while choosing).

## Bots (`godot/scripts/ai/`)

`bots.gd` is the only entry point the UI and `sim.gd` use: `Bots.make(kind, seed)` with `kind` in `KINDS = ["random", "easy", "normal", "hard"]` (default seat `"normal"`; unknown kinds give `"random"`). `Bots.seat_seed(match_seed, seat)` returns the seed for the bot in a seat, `match_seed * 31 + seat`; the UI and `sim.gd` both use it, so a sim game and the same game in the UI give every bot the same rng stream (M3 review: `sim.gd` used `s * 7919 + seat * 104729 + 17` before, so `bots=` sim numbers from before the change are not seed-for-seed comparable). Every bot has its own seeded `rng` and:

| Method | Does |
|---|---|
| `plan(m, i) -> Array` | 3 card ids from `i`'s hand or `""` (drift) |
| `shop(m, i)` | calls `m.buy()` zero or more times when `i` is the current shopper; never `finish_shopping()` |
| `answer(m, choice) -> Dictionary` | answer for `m.choice_for(i)` (v0.27: always a Change Orders choice; one call) |
| `place(m, i) -> Array` | `[cell, facing]` from `m.placement_cells(i)`, or `[]` |

Bots never change `m` (all search runs on `clone()` / `clone_for(i, bot.rng)`) and use public information only (tested in `tests/unit/test_bot_api.gd`: `plan()` is unchanged by the opponent's face-down plan, the market deck order and `m.rng`'s state, Hard included; `answer()` is unchanged by the opponent's face-down cards and held answer; `shop()` by the order of the undrawn market deck). `plan()` is safe on a WorkerThreadPool thread; the UI (`ui/game/bot_job.gd`) runs it on a copy of the match and submits plans in seat order, so results do not depend on timing. `random_bot_adapter.gd` wraps `random_bot.gd` in the same API.

`heuristic_bot.gd` (Easy / Normal / Hard) builds candidate plans from the hand (starters plus the best `max_hand_market` market cards by a one-card preview), ranks them by a solo preview prefilter, keeps the top `width`, simulates them (`simulate_turn()` on `clone_for()` copies) against `samples` sampled enemy plans, and scores the result (`_eval`; the catch-up coin is taken from `simulate_turn()`'s `catch_up`). Levels differ only in search size and enemy model, never in information:

| Level | First pass (2p) | Refine | Enemy model | Change Orders |
|---|---|---|---|---|
| Easy | 2 samples x 10 plans, noise 2 | none | 1 random plan | 1 rollout, top 4 cards |
| Normal | 6 x 40 (`max_sims` 360) | none | best of 3 by solo score | 4 rollouts, top 6 cards |
| Hard | 6 x 80 (`max_sims` 480) | top 10 get 30 more samples | best of 10, `aim` on own paths | 8 rollouts, top 8 cards |

- Bigger tables: `max_sims` scales by 2 / ships afloat (samples cut first, to `min_samples` 3, then width: Hard is 3 x 53 at 6 ships), refine samples by (2 / ships afloat)^2 (13 at 3 ships, 7 at 4). Since the M3 review the refine stage is off at 5-6 ships afloat (`refine_max_alive` 4): it gave only 3-4 extra samples there and cost about 14% of `plan()`.
- Change Orders (`answer()`): options are decline or (later slot, free card); only the best `choice_cards` distinct free cards by a one-card solo preview are rolled out, and `choice_samples` scales by 2 / ships afloat.
- Ties: `_rank` and `_pick_best` share one rule: sort by the raw score, then shuffle each run of neighbours within `TIE_EPS` (1e-6) with the bot's rng, so list order (port cards before starboard) never decides.

Measured (Godot 4.7.2 headless, this machine, one process, bots run one after another; `sim.gd` reports these per kind and per turn). The UI runs the bots of a turn in parallel, so the wait a player sees is about the slowest single bot, not the 6-bot sum.

| What | Avg | Worst | Source |
|---|---|---|---|
| Hard `plan()`, 2p (vs Normal) | 542 ms | 807 ms | 10 games, 109 calls |
| Normal `plan()`, 2p | 235-280 ms | 418 ms | 10 + 10 games |
| Hard `plan()`, 6p table | 404 ms | 775 ms (2 afloat) | 3 games, 154 calls |
| 6-Hard-bot turn, sum of `plan()` | 1.64 s | 2.17 s (4 afloat, turn 6) | 3 games, 38 turns |
| same, 6 ships afloat | 1.69 s | 2.08 s | 10 turns |
| 6-Hard-bot turn, slowest single bot | 0.51 s | 0.78 s | same run |
| `answer()` Hard, 2p, ~20 free cards | 59 ms | 61 ms | bench, 4 positions (145 / 160 ms unpruned) |
| `answer()` Hard, 6p | 37 ms | 42 ms | bench, 3 positions |
| `answer()` Normal, 2p | 26 ms | 28 ms | bench |
| `shop()` any level | 1.3-1.5 ms | 3.6 ms | all runs |

Before the refine cut the worst 6-Hard-bot turn was 2.64 s (6 afloat, turn 5; 3 games), so the 3 s budget had little margin. The remaining cost that grows with the game is the solo prefilter (about 0.1 s at a 9-card hand, 0.37 s at 16).

## Placement

`Match.create(n, map, seed)` auto-places every Flagship (a middle hex of its home edge, one row in, facing the centre) and starts in `PLANNING`; this is unchanged and is what tests, `sim.gd`, the debug viewer and `RandomBot` use. `Match.create(n, map, seed, card_db, true)` (`manual_placement`) leaves the ships unplaced and starts in `Phase.PLACEMENT` (appended to the enum, so earlier values keep their numbers). Players place one at a time in `placement_order()`, clockwise from Red; since `board.seats_for(n)` lists the seat colours clockwise from Red and player i sits in seat i, the order is simply `0..n-1` (2 players: Red, Blue; 3: Red, Yellow, Green). After the last placement `first_buyer` is that player (always `n - 1`, the same as auto placement) and the phase becomes `PLANNING`, ready for `start_turn()`.

| method | returns |
|---|---|
| `current_placer()` | index of the player who must place now, or -1 when not in `PLACEMENT` |
| `placement_order()` | player indices in placement order (`0..n-1`) |
| `placement_cells(i)` | `Array[Vector2i]`: player i's home-edge hexes (`board.home_cells[color]`) that are not islands and hold no placed ship; `[]` outside `PLACEMENT` or once i has placed. Callable for a player who is still waiting (preview). |
| `place_ship(i, pos, facing)` | `""` or an error (`"Not the placement phase"`, `"No such player"`, `"Not your turn to place"`, `"Bad position"`, `"Facing must be 0 to 5"`, `"Not a hex of your home edge"`, `"Can't place on an island"`, `"Hex is occupied"`); an invalid call changes nothing. `pos` is a `Vector2i` or `[q, r]`, `i`/`facing` ints; whole floats from JSON are accepted. Any facing 0..5 is legal. |

While in `PLACEMENT`: `start_turn()`, `resolve_turn()` and `end_turn()` refuse with `push_error` (`resolve_turn()` returns `[]`), `submit_plan()` returns an error, `buy()` / `finish_shopping()` return "Not the market phase" and `current_shopper()` is -1. Removed players (v0.29, `remove_player()`): a removed player who has not placed is skipped by `current_placer()`; one who has placed frees its hex; placement ends once every living player has placed, and `first_buyer` is then the last **living** player who placed (removing the last player still to place ends placement at once). With 2 players, a removal during placement ends the game. Placement is public (no `private_to`) and uses no randomness: setup consumes `m.rng` identically with or without manual placement, so placing the same hexes and facings as `auto_place()` gives exactly the auto game. Each placement is recorded in `m.history` as `{"type": "place", "player", "pos": [q, r], "facing"}` (ints); feeding `player`, `pos`, `facing` back to `place_ship()` replays it. Auto placement records nothing.

Determinism: given the same `create()` arguments and the same sequence of `place_ship` (or `place`), `submit_plan`, `answer_choice`, `buy` and `finish_shopping` calls, a match replays exactly. Async play, replays and AI lookahead all rely on this. `m.actions` records exactly that sequence (see "Action log"); `place()` and an outside call of `auto_place()` are not recorded and set `m.replayable = false`.

## Player choices

Change Orders (`replan`) opens a choice after the Act step of its tick; since v0.27 it is the only choice (`Match.CHOICE_KINDS == ["replan"]`: Intercepted Signals / `spy` and Refit / `scrap` were cut, and a card with one of those action types now does nothing and opens no choice) (rules: `docs/RULES.md`, "Choices"). `resolve_turn()` then stops after that tick, returns the events so far and sets the phase to `CHOOSING` (`m.is_choosing()`). Each player answers with `answer_choice()`; answers are held, not applied, so the order in which players answer never matters. When no choice is left unanswered, the next `resolve_turn()` applies every answer at once (in player order), emits the choice events and continues with the next tick (or goes to the market after tick 3). Calling `resolve_turn()` while a choice is unanswered returns `[]` and changes nothing. While choosing, `submit_plan()`, `buy()` and `finish_shopping()` return errors, `current_shopper()` is -1, and `start_turn()` / `end_turn()` refuse with `push_error`.

A choice only opens if the card can do something: no choice for Change Orders in tick 3, with no free hand card, or for a ship that sank that tick.

| method | returns |
|---|---|
| `is_choosing()` | true while the turn is paused for choices |
| `pending_choices()` | Array of copies of the choices still waiting for an answer, ordered by player, **without** the private `answer` field. Not fully public: `cards` lists that player's free hand cards, so show other players `player_view(i)["choices"]` instead |
| `choice_for(i)` | player i's choice in this pause, answered or not (`{}` if none), including the private `answer`. **Send it only to player i.** |
| `answer_choice(i, answer)` | `""` or an error string; an invalid answer changes nothing; a completed answer cannot be changed |
| `plan_after_answer(i, answer)` | **pure**: a new Array of 3 slots, player i's plan as it will be once `answer` (Change Orders) is applied, for previews (feed it to `preview_plan()`). Validates `answer` exactly like `answer_choice()` (on a copy of the choice) and changes the plan with the same helper `resolve_turn()` uses to apply answers. Returns a copy of the current plan for a decline, an invalid answer, an already answered choice, or when i has no open choice (any phase); `[]` for a bad player index. Changes nothing, logs nothing |

Choice fields: `player, tick, kind` (`"replan"`), `card` (the card that opened it), `answered`, `answer` (so far; **private to that player**, only in `choice_for(i)`), `slots` (later slot indices), `cards` (hand cards not face down in a later slot). v0.27 removed the Spy fields `stage`, `targets`, `swap_slots` and `seen`.

Answers are JSON-safe Dictionaries (slots and ticks are 0-based; whole floats are accepted for numbers, so answers parsed from JSON work):

| kind | answer | effect |
|---|---|---|
| `replan` | `{}` | decline |
| `replan` | `{"slot": s, "card": id}` | put `id` from hand into later slot s; the card that was there stays in hand |
| `replan`, sealed (`choice["sealed"]`, v0.29) | `{}` or `{"slot": s}` | sealed turns only: name the slot; the new card stays face down and is revealed by `reveal_slot()` at tick s (see "Sealed turns"). A `card` field is refused |

Any other field (the old Spy `look` / `swap`, a Refit `card` without a `slot`) is refused with an error, and so is a logged `choice` entry whose `kind` is `spy` or `scrap`.

**Replays:** every completed choice is recorded in `m.history` as a `choice` event whose `answer` is the normalised answer (ints), so each record completes its choice in exactly one `answer_choice()` call. To replay a turn, call `resolve_turn()`, then while `is_choosing()`, feed the recorded `choice` answers (they appear in player order per pause, matching `pending_choices()` order) to `answer_choice(player, answer)` and call `resolve_turn()` again. `m.actions` logs the same answers as `choice` entries (see "Action log"). Choices use no randomness.

## Action log (saves, replays, async play)

`m.actions` is the match's **input** log: every successful input, in call order, as JSON-safe Dictionaries (ints, Strings, bools, Arrays, Dictionaries). `m.history` is the **output** log (events). The action log is the save format: `Match.from_actions(log)` rebuilds the match by feeding each entry through the public API, which re-checks every input, so a replayed match is exactly the original (`to_dict()` equal, RNG state included). There is no `from_dict()`.

Entry 0 is always the config (the seed lives inside the log, so the roadmap's `from_actions(seed, actions)` is `from_actions(actions)`):

| type | fields | recorded by |
|---|---|---|
| `config` | `log_version` (6; v0.29), `player_count`, `map`, `seed`, `manual_placement`, `use_turn_limit`, `cards_version` | `create()` / `setup()`; `use_turn_limit` follows `m.use_turn_limit` until the first input |
| `place` | `player`, `pos` [q, r], `facing` | `place_ship()` |
| `start_turn` | `turn` (the turn it starts) | `start_turn()` |
| `plan` | `turn`, `player`, `plan` [id, id, id], `private_to` | `submit_plan()` (a re-submitted plan is logged again; the last one counts) |
| `resolve_turn` | `turn` | `resolve_turn()`: the first call of the turn and every continuation after a choice pause |
| `choice` | `turn`, `tick`, `player`, `kind`, `answer`, `private_to` | `answer_choice()` |
| `buy` | `turn`, `player`, `row`, `card` (the id that was in that row) | `buy()` |
| `finish_shopping` | `turn`, `player` | `finish_shopping()` |
| `end_turn` | `turn` | `end_turn()` |
| `seal` (v0.29) | `turn`, `player`, `filled` [bool, bool, bool] | `seal_plan()` (public) |
| `reveal_slot` (v0.29) | `turn`, `tick`, `player`, `card` | `reveal_slot()` (public: the card is revealed for that tick) |
| `disclose` (v0.29) | `turn`, `tick`, `player`, `cards` | `disclose_steal()` (public: those cards are stolen in that tick) |
| `remove_player` (v0.29) | `turn`, `player` | `remove_player()` (public) |

Rules of the log:
- **Only successful calls are recorded.** A call that returns an error, a `push_error` refusal, and `resolve_turn()` while answers are missing (a no-op) record nothing. Entries are only ever appended, never edited, so the log can be streamed.
- **Turn flow is explicit.** `start_turn`, `resolve_turn` and `end_turn` are entries, not implied: plans can be re-submitted, a player may never submit (three drifts), and `end_turn()` does not require everyone to finish shopping, so inferring them would be ambiguous.
- **Choice entries.** Each successful `answer_choice()` logs its normalised answer (ints), exactly the `answer` of the history `choice` record (since v0.27 every choice is answered in one call; the two-step Spy entries are gone).
- **Log version.** `log_version` 6 (rules v0.29) added the `seal`, `reveal_slot`, `disclose` and `remove_player` entries and sealed `choice` answers `{"slot": s}`, and changed how Boarding Party uses `m.rng` (one draw per boarder, see the `steal` event), so v0.28 logs (log_version 5) are refused. `log_version` 5 (rules v0.28) changed no field, only the rules: max hull 12, catch-up coin at 6 hull or less, Heavy Broadside 3 damage, Hard to Port / Starboard earn 1 coin (with the card data at version 0.28). `log_version` 4 (rules v0.27) changed no field, only the rules: Spy and Refit choices no longer exist and several boarders on one ship pick clockwise from the victim with no "one contested card stays" exception (different `m.rng` use). `log_version` 3 (rules v0.26) changed no field, only the rules a log replays under: no player decks (setup no longer shuffles starter decks, so `m.rng` is consumed differently), no draw, bought cards to the hand, and Boarding Party steals a random market card from the hand (consumes `m.rng`). `log_version` 2 (rules v0.25) changed the market: clean-up can reshuffle the market discard and refill the row. Logs with an older `log_version` (1 to 5) are refused (`"unsupported log_version 5"`) rather than replayed into a different game. There are no stored saves yet, so nothing is migrated.
- **Config is fixed.** `m.use_turn_limit` can only change before the first logged input (later changes are refused with `push_error`). Seeds with absolute value 2^53 or more are stored as a decimal String so they survive JSON exactly; `from_actions` accepts an int, a whole float or a String of digits. `cards_version` must match the card database used for the replay.
- **Checks on replay.** Numbers may be whole floats (JSON). `turn` (and for `choice`: `tick` and `kind`; for `buy`: `card`) are compared with the match, so a log from another game, with a missing or reordered entry, or with a different seed fails at the first entry that doesn't fit. Extra fields (`private_to`) are ignored.

Example (2 players, map1, manual placement; card ids and hexes are illustrative):

```json
[
  {"type": "config", "log_version": 6, "player_count": 2, "map": "map1", "seed": 42,
   "manual_placement": true, "use_turn_limit": false, "cards_version": "0.18"},
  {"type": "place", "player": 0, "pos": [-2, 7], "facing": 0},
  {"type": "place", "player": 1, "pos": [2, -7], "facing": 3},
  {"type": "start_turn", "turn": 1},
  {"type": "plan", "turn": 1, "player": 0, "plan": ["full_ahead__s2", "", "heave_to__hold"], "private_to": 0},
  {"type": "plan", "turn": 1, "player": 1, "plan": ["change_orders__gp", "bear_to_port__gp", ""], "private_to": 1},
  {"type": "resolve_turn", "turn": 1},
  {"type": "choice", "turn": 1, "tick": 0, "player": 1, "kind": "replan", "answer": {"slot": 2, "card": "heave_to__hold"}, "private_to": 1},
  {"type": "resolve_turn", "turn": 1},
  {"type": "buy", "turn": 1, "player": 1, "row": 3, "card": "raking_pass_port__gp"},
  {"type": "finish_shopping", "turn": 1, "player": 1},
  {"type": "finish_shopping", "turn": 1, "player": 0},
  {"type": "end_turn", "turn": 1}
]
```

| method | returns |
|---|---|
| `Match.from_actions(log, card_db = null, stop_at = -1)` | the replayed match, or `null` (with `push_error`) if any entry fails. `stop_at = k` applies only `log[0 .. k-1]` |
| `Match.replay(log, card_db = null, stop_at = -1)` | `{"match": Match or null, "error": "" or "Action k (type): reason", "index": k or -1}`, without `push_error` (tests, netcode) |
| `m.apply_action(entry)` | `""` or an error; applies one non-config entry through the public API (and logs it like a direct call); on error nothing changes |
| `m.to_dict()` | JSON-safe snapshot of the whole state (below) |
| `Match.to_json_safe(v)` | deep copy with `Vector2i`/`Vector2` -> `[x, y]`, packed arrays -> Arrays, non-String keys -> Strings |

**Mid-game resume.** `from_actions(log, null, k)` stops after `k` entries and returns a live match in whatever phase that is (placement, planning with some plans in, a `CHOOSING` pause with some answers in, or the market part-way through shopping). It accepts the next input through the normal API or `apply_action()`, and continuing with the rest of the original log gives the identical final state. An async server stores the log; on each request it replays the log and applies the new input with `apply_action()` (on `""`, append the new last entry of `m.actions` to the stored log).

**`to_dict()`** holds: `config`, `turn`, `phase` (int) and `phase_name`, `first_buyer`, `use_turn_limit`, `replayable`, `players` (`PlayerState.to_dict()`: index, color, hull, alive, pos, facing, hand in order, plan, played, coin_earned, coin, status with evade/slowed/head_of_steam), `market_deck` / `market_row` / `market_discard` (in order), `mines` (Array of `{cell, armed, damage}` in insertion order), `placed`, `next_tick`, `choices` (the open choices **with** the private `answer`), `shopping_done` (sorted player indices), `sealed` (v0.29: sealed-turn bookkeeping `{stepwise, seal_ticks, gains, disclosed, claims}`, all empty outside a sealed turn), `rng_seed` and `rng_state` (decimal Strings: 64-bit values don't survive JSON as numbers), `history` (JSON-safe) and `actions`. v0.27 removed `scrapped` and `scrapped_by`. It holds every secret (plans, choices, RNG state; hands too, though their contents are public since v0.27): use it for comparisons, debugging and the server, never send it to a player.

### Privacy of the log

The log holds secret inputs. Netcode must filter it like events:

| entry | who may see it | when it becomes public |
|---|---|---|
| `config` | everyone, **except `seed`** | `seed` only after the game is over: the seed plus the public log lets anyone compute every shuffle and random pick, i.e. the market deck order and every future Boarding Party steal |
| `place`, `start_turn`, `resolve_turn`, `buy`, `finish_shopping`, `end_turn`, `seal`, `reveal_slot`, `disclose`, `remove_player` (v0.29) | everyone | at once (a `reveal_slot` only once every reveal of its tick is in: see "Sealed turns") |
| `plan` (`private_to`) | that player | not during the game: the `reveal` events publish the cards actually played, but the submitted plan can expose what Change Orders changed. Others may get a redacted copy `{type, turn, player}` ("locked in") |
| `choice` (`private_to`) | that player | not during the game (like the `choice` / `replan` events). Others may get `{type, turn, tick, player, kind}` ("answered") |

Consequences for netcode. The table describes what a *player* may be shown. M4 live play is lockstep (see "Online play (lockstep protocol)"), so every client holds the whole log and the seed; that is accepted (DECISIONS v0.28). Online turns are sealed (v0.29, "Sealed turns"), so the online log never holds a `plan` entry and no secret at all: `seal` entries carry only which slots hold a card, `reveal_slot` entries are written for tick k only once every card of tick k is in (each card appears in the log, and on the wire, only at its own tick), `disclose` entries are public steal disclosures, and `choice` entries name only the slot (`{"slot": s}`; the new card appears as that slot's `reveal_slot` at tick s, the replaced card never). Each client keeps its own sealed cards and salts outside the match. No unrevealed card is ever written to any client's log or sent before its tick (tested in `test_net_sealed.gd` and `test_net_games.gd`). What the protocol cannot hide is the seed (the market order and Boarding Party picks are predictable to a modified client); see the open questions there for the engine's disclosure limits. A future server-authoritative mode (async, spectators) would go back to the table: hold the log on the server and send `m.player_view(i)` and `m.events_for(i, events)` only. Publishing the whole log after the game ends gives everyone a full replay.

## Lockstep support (M4)

Online play is deterministic lockstep: every client runs the same `Match` and applies the same inputs in the same order. Turns are sealed (v0.29, "Sealed turns"): each plan slot is committed separately and its card is applied (`reveal_slot()`) only at its own tick; Change Orders answers name only the slot. The core gives netcode three things.

**`m.state_hash() -> String`**: 64 lowercase hex chars, SHA-256 (`String.sha256_text()`) of a canonical text form of the state. It covers everything that affects future play:

- map name, card database `version`, `phase`, `turn`, `_next_tick`, `first_buyer`, `use_turn_limit`, placement progress (`_placed`, in order);
- every player: index, colour, hull, alive, pos, facing, `status` (evade / slowed / head_of_steam), coin_earned, coin, **hand as a sorted multiset** (hand order never affects the rules), plan (`"?"` for a sealed slot), played (in order: it decides the market discard order);
- mines (in insertion order, the order the resolver and `to_dict()` walk them: cell, armed, damage); market deck, row and discard (in order);
- open choices with their private answers (each choice's `cards` sorted); who has finished shopping (sorted indices); the sealed-turn bookkeeping (v0.29, `to_dict()["sealed"]`: `stepwise`, seal ticks, cards gained this turn, disclosures, steal claims);
- `rng.state` and `history.size()`.

Not covered: the action log, `replayable`, `rng.seed` (only the state drives future draws) and history contents (only its length). The serialisation is type-tagged and length-prefixed, Dictionary keys are sorted, Vector2i is written as ints and whole floats hash like ints (`2.0` = `2`, so a status value that came through JSON doesn't cause a false desync); it never uses Godot's `hash()`. Consequences: `m.clone(true)`, `Match.from_actions(m.actions)` and a second match fed the same inputs all hash equal; `m.clone()` (no history) does **not** (history length differs).

It is read-only and safe to call in any phase. It includes hidden state (every plan, open answers), so compare it only between clients that have applied the same inputs: e.g. after `end_turn` (the per-turn check), or after any input that all clients have applied. Do not compare while some clients have applied an input (a `reveal_slot`, a disclosure, an answer) and others have not. **Sealed turns (v0.29):** the match holds no secret at all while slots are sealed (sealed slots are `"?"` on every client, sealed answers name only the slot), so every client hashes equal after the same public inputs, at any point of the turn (tick by tick, during a choice pause); a client's own sealed cards live outside the match. The hash tag is `tob-state-3` (v0.29, mines in insertion order; `tob-state-2` sorted them by cell, so a mine-order divergence went unnoticed), so hashes differ from earlier ones. Cost (measured in `test_state_hash.gd`, turn 6): about 0.25 ms for 2 players, 0.4 to 0.65 ms for 6 players.

**Validation without side effects.** Each returns `""` exactly when the mutating call would succeed now, else the same error string; none changes the match or logs anything (tested against the mutating call on many random inputs):

| helper | agrees with |
|---|---|
| `m.place_error(i, pos, facing)` | `place_ship(i, pos, facing)` (same loose types: whole floats, `[q, r]`) |
| `m.plan_error(i: int, plan: Array)` | `submit_plan(i, plan)` |
| `m.answer_error(i: int, answer: Dictionary)` | `answer_choice(i, answer)` |
| `m.buy_error(i: int, row: int)` | `buy(i, row)` |
| `m.finish_shopping_error(i: int)` | `finish_shopping(i)` |
| `m.seal_error(i: int, filled)` | `seal_plan(i, filled)` (v0.29) |
| `m.reveal_error(i: int, card)` | `reveal_slot(i, card)` (v0.29) |
| `m.disclose_error(i: int, cards)` | `disclose_steal(i, cards)` (v0.29) |
| `m.remove_player_error(i: int)` | `remove_player(i)` (v0.29) |
| `m.action_error(entry)` | `apply_action(entry)`: any log entry (JSON-parsed, whole floats ok), including the `turn` / `tick` / `kind` / `card` cross-checks. The simplest check for a revealed remote input |

These check the rules only, not the sender: netcode must check that an input for player `i` came from seat `i` (or from the host, for bot seats). Note that `finish_shopping(i)` does not require `i` to be the current shopper (a player may pass early); only `buy()` enforces turn order. `submit_plan()` is also accepted in the market phase (the plan is then wiped by `end_turn()` / `start_turn()`); the protocol should only send plans in `PLANNING`.

**Rejoin.** `Match.from_actions(log)` (or `Match.replay(log)` for the error text) followed by `apply_action()` for later inputs is the supported rejoin path. Every state change goes through a logged input, so the log alone resumes at any point: placement, planning with some plans in, a `CHOOSING` pause with some answers in, or the market part-way through shopping (tested in `test_replay.gd` and `test_state_hash.gd`). After the replay, the rejoined client's `state_hash()` must equal the others'. Never use the unchecked `place()` / `auto_place()` in online play (they are not logged; `replayable` becomes false). In sealed turns the log also resumes mid-turn: in `REVEALING` with some cards of a tick revealed, or with some steal disclosures in. The replayed match holds `"?"` in every sealed slot, exactly like the others' matches, so the hashes still agree; but a rejoining client can only reveal its own sealed slots if it still has its cards and salts (`NetSession.export_secrets()` / `import_secrets()`; otherwise `"secret_lost"`). In lockstep every client holds the full log, which has no secrets in sealed turns (see "Privacy of the log"); the table above applies to spectators and to a future server mode.

## Sealed turns (slot-by-slot reveal, v0.29)

Designer ruling (DECISIONS v0.29): online, each slot is sealed separately and revealed only at its own tick, like face-down cards at a table. The protocol commits one hash per slot and, before tick k, reveals slot k for every player; a Change Orders replacement is committed and revealed as a new slot commitment. The engine side is a second way to drive a turn, in which **the match never holds an unrevealed card**: every client's `Match` is identical (and hashes equal) at every point, and each client keeps its own sealed cards outside the match. The whole-plan path (`submit_plan()` + `resolve_turn()`) is unchanged and stays the path for hotseat, bots, sims and replays.

```gdscript
m.start_turn()
m.seal_plan(i, [true, true, false])     # public: which slots hold a card (slots_filled); no card ids
var ev = m.resolve_turn()                # -> Phase.REVEALING, m.next_tick() == 0 (logged)
while m.phase == Match.Phase.REVEALING or m.is_choosing():
    if m.phase == Match.Phase.REVEALING:
        for i in m.reveal_needed():          # living players whose slot next_tick() is still sealed
            m.reveal_slot(i, my_cards[i][m.next_tick()])   # public; "" or an error
        for v in m.steals_needed():          # only after every reveal of the tick is in
            m.disclose_steal(v, m.steal_disclosure(v, my_cards[v]))   # victim's client only
    else:
        for c in m.pending_choices():        # c["sealed"] == true
            m.answer_choice(c["player"], {"slot": s})   # or {}; the new card is sealed, revealed at tick s
    ev.append_array(m.resolve_turn())        # resolves the next tick once ready; else [] (not logged)
```

| method | returns |
|---|---|
| `Match.SEALED` | `"?"`: the plan value of a slot holding a card the match does not know. Never a card id |
| `Phase.REVEALING` | appended to the enum (value 6): the turn is resolving slot by slot and waits for tick `next_tick()` |
| `seal_plan(i, filled: Array) -> String` / `seal_error(i, filled)` | `PLANNING` only; `filled` is 3 bools (JSON bools); no more `true` than cards in hand; i alive. Sets `plan[s]` to `SEALED` or `""`; replaces an earlier plan or seal of i this turn. Errors: `"No such player"`, `"Not the planning phase"`, `"Player is sunk"`, `"Seal needs exactly 3 slots"`, `"Sealed slots must be true or false"`, `"Only N cards in hand"` |
| `resolve_turn()` | as before, plus: before tick t it checks that every living player's slot t is known and every needed disclosure is in; if not, it stops with `phase = REVEALING`, `next_tick() = t` and returns the events so far. A call while waiting returns `[]` and logs nothing (`apply_action` of a `resolve_turn` entry then errors, like for choices). In a whole-plan turn every tick is always ready, so nothing changes there |
| `next_tick() -> int` | the tick the paused turn resolves next (`REVEALING`: waiting for its reveals; `CHOOSING`: after the choices); else 0 |
| `reveal_needed() -> Array` | sorted living players whose slot `next_tick()` is `SEALED` (`[]` outside `REVEALING`) |
| `reveal_slot(i, card) -> String` / `reveal_error(i, card)` | `REVEALING` only, for slot `next_tick()`, which must be `SEALED` (a drift, a known card or an already revealed slot is refused: drifts are never revealed). `card` must be a card id **in i's hand now**; since played cards leave the hand after their tick and card ids in a hand are unique, a card already played this turn is refused (`"Card X is not in hand (already played this turn, or not owned)"`). Also refused: a card i gained by Boarding Party after that slot was sealed (`"Card X was gained after slot s was sealed"`; a slot sealed while planning counts from before tick 0, a slot filled by Change Orders after tick t accepts cards gained up to tick t), and a reveal that contradicts i's steal disclosure (below) |
| `steals_needed() -> Array` | once every reveal of tick `next_tick()` is in: sorted victims that must disclose before the tick can resolve. A victim must disclose when a steal card boards it, it holds a market card that could be taken, and it has a `SEALED` later slot (so nobody else knows which cards are on its mat). Found by resolving the tick on a scratch `clone()` |
| `steal_disclosure(v, plan) -> Array` | pure: what v must disclose, computed from v's own full plan (3 Strings: the cards behind its sealed slots), i.e. exactly the cards the whole-plan resolver would steal from v, in boarding order. `[]` if v need not disclose |
| `disclose_steal(v, cards) -> String` / `disclose_error(v, cards)` | public; once per victim per tick. Checks what can be checked now: distinct market cards of v's hand not known to be on the mat, and a count between `min(boarders, candidates - sealed later slots)` and `min(boarders, candidates)` |

**Steals and the rng (engine change, v0.29).** Boarding Party now makes **exactly one** `m.rng.randi()` draw per boarder of each victim (victims in seat order, boarders in `boarding_order()`), before looking at the hand; boarder j takes the card at index `draw mod (cards left)` of the sorted candidates (`TickResolver.pick_steals(cand, draws)`). Before, `randi_range(0, n - 1)` drew a number of values that depended on n (none for n = 1). Since the draws no longer depend on the victim's mat, the rng stays identical whether the mat is known or sealed, and a victim's client can work out the picks alone. A disclosure is stored as a claim `{tick, victim, candidates, draws, cards, pending slots}`; when the victim's last pending slot is revealed, `reveal_error()` recomputes `pick_steals(candidates - revealed mat cards, draws)` and refuses the reveal if it differs from the disclosed cards. A lie that hands over a card which is really on the mat is caught by the "not in hand" check when that card is revealed.

**Change Orders in a sealed turn (semantics).** A choice opened in a sealed turn has `"sealed": true`.
- It opens exactly when the whole-plan choice would: in tick 1 or 2, for a ship still afloat, when the player has a free hand card. The free cards are unknown, but every card behind a later slot is a distinct hand card, so their number is known: `hand_size - (later slots that hold a card)`; the choice opens when it is above 0. `cards` is then every hand card not *known* to be in a later slot (it may include sealed ones; the owner's client knows which), `slots` the later slots.
- The answer is `{}` (decline) or `{"slot": s}` with s a later slot. It names the slot only: the new card is committed by the protocol as a new slot commitment and revealed by `reveal_slot()` at tick s. A `card` field is refused.
- When answers are applied (the next `resolve_turn()`), the slot becomes `SEALED` again (or is filled, if it was a drift: `slots_filled` shows it at once), sealed "after tick t". The card that was in the slot is back in the hand **at once**, exactly as in the whole-plan path and at a table: it was never taken out of `hand` (cards face down in later slots are listed in the hand), so from the next tick on it can be stolen. The replaced card is never revealed.
- Events: the private `choice` event (answer `{"slot": s}`) and the public `replan_slot`; there is **no** `replan` event (the match does not know the card; the slot's `reveal` event shows it at its tick).
- What is refused, and when: the new card must be in hand when it is revealed and not gained after the answer. A card that was also face down in another later slot is caught at the second of the two reveals ("not in hand"); so is a card used in an earlier tick. Replacing a card with **the same card** (the slot already held it) cannot be detected without revealing the replaced card; it is accepted and acts like a decline that is shown as a use (see the open security questions).

**Equivalence.** For the same cards and answers, both paths give the same game: identical `to_dict()` (rng state included) at the end of every turn, identical public events (`events_for(-1, ...)`) and public history. Only the private choice events differ (sealed: `choice` answer `{"slot": s}`, no `replan`), so `state_hash()` (which counts history entries) and `history` differ between the two paths; all clients use the same path. Mid-turn the sealed match holds `"?"` where the whole-plan match holds cards. Tested on 30 random games of 2 to 6 players (Change Orders, Boarding Party steals with disclosures, removals) in `test_sealed_turns.gd`, with replay and mid-turn resume of the sealed logs.

**For netcode.** Per turn: commit each slot; when every commit is in, apply `seal_plan()` for every seat (the filled flags are public), `resolve_turn()`; then for each tick k: reveal-step for slot k of the seats in `reveal_needed()` (validate with `reveal_error()` / `action_error()`), apply in seat order; then the victims in `steals_needed()` send `disclose` (a public, non-secret input from the victim's own seat, like a buy; validate with `disclose_error()`); `resolve_turn()`. A Change Orders step reveals answers `{}` / `{"slot": s}` and carries a new commitment for slot s. Use `clone_for(i, rng, false, own_plan)` for bot seats. A refused `reveal_slot` is a violation by that seat.

## Removing a player (v0.29)

Designer ruling: the lobby owner may kick a stalled player at any time, and that player's Flagship is sunk (RULES "Online play: removed players"). Who may do it is a protocol rule; the engine only checks the target.

| method | returns |
|---|---|
| `remove_player(i) -> String` | `""` or an error. Logged as `{"type": "remove_player", "turn", "player"}`; history gets the public `{"type": "player_removed", "turn", "player"}` (and `game_over` if the game ends) |
| `remove_player_error(i)` | `"The game is over"`, `"No such player"`, `"Player is already sunk"` (a removed player, or one that sank in play); else `""`. Allowed in every other phase, placement included |
| `removals_this_turn() -> int` | read-only: how many players were removed during the current turn (counted from the `player_removed` history events with the current `turn`; 0 on a `clone(false)`, which has no history). The **disclosure epoch** for netcode: a removal while `REVEALING` drops every disclosure of the pending tick, so key a `disclose` by `(turn, tick, removals_this_turn())` and accept a fresh one from the same seat once it has grown. Every client applies the same `remove_player` at the same log position, so all agree on it |

Effect, at the current point: `alive = false`, `hull = 0`, the hand leaves the game at once (`hand = []`), unrevealed plan slots are emptied (slots from `next_tick()` on while `CHOOSING` / `REVEALING`, all while `PLANNING`; resolved cards stay in `played`; for the card revealed for the pending tick see below), the open choice of i is dropped. At the next clean-up its played market cards go to the market discard and its played starters leave the game (the usual sunk-player rule). Then the normal win check: one Flagship left afloat wins and the game ends (`game_over` event); a removal never leaves none (with one left the game is already over). Edge cases (tested in `test_remove_player.gd`):
- **Planning:** its plan or seal is discarded; the turn resolves without it.
- **Timing (designer ruling D2, 2026-11-30):** "the kick waits until the tick being resolved finishes, then the player is removed before the next tick". A tick resolves atomically inside `resolve_turn()`, so `remove_player()` can only ever land between ticks: while `REVEALING` (waiting before tick k) or `CHOOSING` (after tick k-1) the removal applies before tick k, and the removed ship takes no part in tick k or later. Nothing is deferred.
- **Mid-turn between ticks (sealed turn):** nobody waits for its reveals; `resolve_turn()` continues.
- **Card already revealed for the pending tick (ruling D1):** while `REVEALING`, if i's slot `next_tick()` was already revealed (`reveal_slot()`; or holds a known card), that card does **not** resolve but counts as played: it stays in `plan[next_tick()]` (`slots_filled` shows it) and is appended to `played`, so at clean-up a market card goes to the market discard and a starter leaves the game. Unrevealed sealed cards leave with the hand.
- **Steal disclosures (review fix):** a removal while `REVEALING` drops **every** disclosure of the pending tick (all victims', not only i's), because the boarders may have changed. `steals_needed()` recomputes from the remaining boarders and the remaining victims disclose again (possibly fewer cards, or none if i was the only boarder); claims are only built when the tick resolves, so the later-reveal check uses only the new disclosures. Open claims from earlier ticks whose victim is i are closed as unverifiable (i never reveals again). Netcode tells the new round from the old one with `removals_this_turn()`.
- **During a Change Orders pause:** its pending choice is dropped; if it was the last unanswered one, `resolve_turn()` continues.
- **Shopping:** `shopping_order()` skips it; if it was the current shopper, the next player shops. The First Buyer token passes at clean-up as usual (to the next living player clockwise), as for a ship that sank.
- **Placement:** see "Placement" (skipped if it hasn't placed; its hex is freed if it has; the last living placer is First Buyer).
- Removing the second-last Flagship ends the game; a player already sunk can't be removed.

## Online play (lockstep protocol, `godot/scripts/net/`)

M4 (protocol version 3: removal epochs on `disclose` and `hash`, the `sealed` check, `blame`). Transport-agnostic: online play runs on `EnetTransport` (Godot ENet over UDP, direct connect by IP address or hostname and port; DECISIONS v0.29 "Steam is cut"), tests on the loopback hub. Every client runs the same `Match` from the same session config and applies the same inputs in engine order. Turns are **sealed** (rules v0.29 "Online play", engine: "Sealed turns" above): each plan slot is committed separately and its card is revealed only at its own tick; a Change Orders answer is commit-revealed and refills a slot with a new commitment; a Boarding Party victim discloses its losses. Public inputs (placement, buys, finish shopping, disclosures) are broadcast in engine order. After every turn each client broadcasts `state_hash()`. The lobby owner may remove (kick) a player at any time. The whole-plan path (`submit_plan()` + `resolve_turn()` with every card known) is **not** used online at all: no card of tick 2 or 3 ever crosses the wire before its tick.

| Script | Role |
|---|---|
| `transport.gd` | Interface: `local_id()`, `peers()`, `send_all(msg)`, `send_to(peer, msg)`, `poll()`, and for the host of a star `drop_peer(peer)` and `set_relay_filter(f)` (no-ops elsewhere); signals `message_received(from, msg)`, `peer_connected(peer)`, `peer_disconnected(peer)`. Messages are JSON-safe Dictionaries. Contract: reliable while connected, **order not assumed**, a lost connection is reported as a disconnect |
| `loopback_hub.gd`, `loopback_transport.gd` | In-memory network for N clients in one process (tests, UI work without a network). Every message goes through JSON (numbers come back as floats). Options: `min_delay` / `max_delay` (steps), `reorder`, `drop_filter`, `mutate` (a cheating client), `disconnect_peer()`, `reconnect_peer()` (same client) or `connect_peer()` again (a restarted client); `traffic` records every message for inspection |
| `enet_transport.gd` | `EnetTransport`: the online transport. Godot ENet (UDP); the host listens on a port and the others connect to it (a star: the host relays client-to-client messages and stamps the sender); join handshake with peer ids and rejoin tokens; size limit and malformed-packet dropping; optional UPnP. See "Transport (ENet)" below |
| `protocol.gd` | Message types, step ids, keys, shape checks, versions, `slot_hash()`, `commit_hash()` (answers), `seen_entry()`, salts |
| `net_bots.gd` | Bot seats: `Bots.make(kind, Bots.seat_seed(seed, seat))`; plan / place on `clone_for(i, rng)`, Change Orders on `clone_for(i, rng, false, own_plan)`, shop on `clone()` (like GameController), with the clone rng seeded from SHA-256 of (seed, turn, seat, op, tick) |
| `net_session.gd` | `NetSession`: lobby, the lockstep state machine, pause / rejoin, kick, hash checks. The UI's only entry point |

### API for the UI

```gdscript
var s = NetSession.new(transport)
s.host({"seats": ["human", "normal", "human"], "seed": 123, "map": "map1",
        "use_turn_limit": false, "manual_placement": true})   # lobby owner; or s.join()
s.start_game()                    # host, once every human seat has a connected player
s.poll()                          # every frame: delivers messages, advances, runs bot seats (host)
s.place(cell, facing) / s.submit_plan(plan) / s.buy(row) / s.finish_shopping()
s.answer({}) / s.answer({"slot": s, "card": id})   # Change Orders: slot from choice_options().slots,
                                  # card from choice_options().cards; all "" or an error; optional
                                  # last arg `seat` (default: view_seat())
s.kick(seat)                      # lobby owner only, any time (also while paused or frozen); "" or an error.
                                  # While a removal still waits for reports, kick(other seat) retargets it
s.cancel_kick()                   # lobby owner: drop a removal that still waits for reports; "" or an error
s.kick_waiting_for()              # lobby owner: peers the pending removal waits for (a silent one: retarget or cancel)
s.input_needed(seat)              # "" | "place" | "plan" | "choice" | "shop" (reveals and disclosures are automatic)
s.phase()                         # "idle" | "joining" | "lobby" | "placement" | "planning" | "revealing" |
                                  # "choosing" | "shopping" | "frozen" | "over" | "failed"
s.locked_in(); s.waiting_for()    # seats locked in / still awaited (to lock in, seal, reveal a card, disclose, answer)
s.own_plan(seat)                  # the seat's real cards this turn ([] before lock-in); m shows them as "?"
s.choice_options(seat)            # {tick, card, slots, cards}: the real free hand cards for Change Orders
s.kicked_seats(); s.kick_in_progress()
s.paused; s.missing_peers(); s.missing_seats()
s.frozen(); s.offender_seats(); s.offender_peers(); s.freeze_reason(); s.freeze_kind()
                                  # D3 freeze: kind "violation" (another seat broke the protocol) or "secret_lost"
                                  # (this client can't reveal its own seat); lifts when one offender seat is removed
s.reports()                       # lobby owner: [{peer, seats, reason}] other clients that froze (unverified claims)
s.error; s.error_kind             # fatal only: "refused" | "desync" | "violation" (the lobby owner's own kick
                                  # messages malformed, or an internal failure)
s.stranger_timeout_ms             # host: a connected peer without a seat is cut after this (10000)
s.view()                          # m.player_view(view_seat()): what the UI may show (overlay own_plan())
s.m                               # the local Match: read-only, for preview_plan(); it never holds an unrevealed card
s.export_secrets() / s.import_secrets(d)   # store locally (never send) so a restarted client can still reveal
s.session; s.local_seats(); s.view_seat(); s.seat_owner(i); s.seat_kind(i); s.hashes
```

Signals: `lobby_changed(session)`, `join_refused(reason)`, `game_started`, `state_changed`, `input_requested(kind, seat)`, `events_ready(events, before_view)` (filtered with `events_for(view_seat)`; `before_view` is the view from before them, for playback; in a sealed turn usually one segment per tick, since the turn waits for reveals between ticks), `turn_started(turn)`, `paused_changed(paused, missing_peers)`, `player_kicked(seat)` (on every client, also on one that rejoins after the removal), `desync_detected(turn, message)`, `protocol_violation(message)` (a violation that froze the game), `frozen_changed(frozen, seats, reason)` (on, and again with `false, [], ""` when it lifts), `game_over(winners)`. The session does not wait for playback: the UI queues `events_ready` and plays them while the game may already be further on. Seat kinds: `"human"`, `"easy"`, `"normal"`, `"hard"`, `"random"`. Bot seats belong to the host and are computed synchronously inside `poll()` (a Hard bot takes up to ~0.8 s; moving them to a worker thread is a follow-up).

### Session and messages

The session config is chosen by the lobby owner: `{proto, log_version, cards_version, seed, map, player_count, use_turn_limit, manual_placement, host, seats: [{kind, peer}]}`. Peer ids and the seed travel as decimal Strings (any 64-bit id survives JSON that way). Bot seats are owned by the host's peer. Human seats are reserved for a peer (`cfg.peers = {seat: peer}`) or taken by joiners in hello order. A joiner that disconnects before the start frees its seat (unless it was reserved for it), so a fresh joiner can take it; a joiner that comes back says hello again and gets a free seat or is refused.

**Members and strangers.** A *member* is a peer that owns a seat (the host owns the bots; a removed player stays a member and may watch). Every client ignores (with a warning) anything a non-member sends except a `hello`: inputs, hashes, `resumed`, `welcome`, `lobby`, kicks. Before the match exists, inputs that overtook the start wait in a queue, only from members once the seats are known, capped at 256 per peer and 1024 in all. The host also cuts the transport connection of a non-member whose hello it refused (version, full, already started), that sends anything but a hello, or that has not taken a seat within `stranger_timeout_ms` (`Transport.drop_peer()`); and over ENet it relays only members' messages (`Transport.set_relay_filter()`), so a stranger can reach the host alone. While joining, a lobby `welcome` is taken only from the lobby owner it names, a resync `welcome` only from a seat owner of the game it describes.

Steps of turn T, in order: `"T:plan"`, then for each tick k that needs it `"T:tick:k"`, and after a tick t with Change Orders `"T:choice:t"` (k, t = 0..2).

| `t` | from -> to | fields | meaning |
|---|---|---|---|
| `hello` | joiner -> all | `proto, log_version, cards_version` | join; also sent to a reconnected player to start a resync |
| `refuse` | host / provider -> joiner | `reason` | version mismatch, game full, game already started |
| `welcome` | host / provider -> joiner | `session, started` (+ `log, pool, actions, hash` once started) | lobby admission, or a resync: the action log, the pending inputs and the provider's state hash |
| `lobby` | host -> all | `session` | seats changed |
| `start` | host -> all | `session` | everyone creates the match (`Match.create(n, map, seed, null, manual_placement)`) |
| `commit` (plan) | seat owner -> all | `step "T:plan", turn, seat, slots [h0, h1, h2]` | one hash per slot, drifts included: `h = slot_hash(step, seat, slot, card or "", salt)` = SHA-256 of `"tob-slot-3\|<step>\|<seat>\|<slot>\|<len>:<card>\|<salt>"` |
| `seal` | seat owner -> all | `step "T:plan", turn, seat, filled [b, b, b], salts [s, s, s], seen` | after every commit of the step is in: which slots hold a card (public), and the salt of each **drift** slot (it opens that slot's commitment to `""`; a filled slot's salt is `""` and stays secret) |
| `slot` | seat owner -> all | `step "T:tick:k", turn, seat, card, salt` | slot k's card, sent once the sender is revealing tick k; opens the slot's current commitment |
| `disclose` | victim's owner -> all | `step "T:tick:k", turn, seat, epoch, cards` | public; `m.steal_disclosure(v, own_plan)`, once the victim is in `steals_needed()`. `epoch` = `m.removals_this_turn()`: a removal while revealing drops every disclosure of the pending tick, and the victims disclose again under the next epoch (a new key, so not an equivocation; an older-epoch disclosure arriving late is stale and dropped) |
| `commit` (answer) | seat owner -> all | `step "T:choice:t", turn, seat, hash, slot` | `hash` = SHA-256 of `"tob-answer-3\|<step>\|<seat>\|<A or A<slot>>\|<salt>"`; `slot` = the new slot commitment `slot_hash(step, seat, s, card, salt2)` (a decline commits to `""` in slot 0 and never opens it, so the two look alike) |
| `reveal` | seat owner -> all | `step "T:choice:t", turn, seat, input, salt, seen` | the answer `{}` or `{"slot": s}`, after every commit of the step is in |
| `place` | seat owner -> all | `seat, cell [q, r], facing` | public, in placement order |
| `buy` / `finish` | seat owner -> all | `turn, seat, n, row, card` / `turn, seat, n` | public; `n` = the seat's input number this market (so order survives reordering) |
| `sealed` | every client -> all | `turn, peer, seals {"<seat>": digest}` | once every seal of the turn is in and checked: a digest of each seal (filled flags and drift salts). Seals are applied only when every connected member's list equals this client's |
| `hash` | every client -> all | `turn, peer, hash, actions, epoch` | `state_hash()` after the turn's clean-up (or at game over); `actions` = the log size it was taken at; `epoch` = the `remove_player` entries in the log then. Hashes are compared only at equal epochs |
| `resumed` | rejoiner -> all | `peer, actions, hash` | resync done; peers resend their recent inputs to it and unpause |
| `blame` | member -> host | `seats, reason` | this client froze on a violation by these seats (for the lobby owner's `reports()`; not verified) |
| `kick` | host -> all | `id, seat, from` | removal requested: stop advancing and report your position (`from` = the host's log size) |
| `kick_ack` | member -> host | `id, peer, actions, log` | this client's log size, and its log entries from `from` on |
| `kick_go` | host -> all | `id, seat, at, from, log, cancel` | the removal applies at log size `at`; `log` = the host's entries `[from, at)` so anyone behind can catch up |

`seen` = `{"<seat>": seen_entry(commit)}` for every commit of the step the sender holds: receivers compare it with their own commits (a seat removed meanwhile is compared only if they hold its commit too), so a peer that showed different commits to different players is caught. Canonical answer: `{}` or exactly `{"slot": 0..2}` (whole floats from JSON are made ints before hashing; a `card` field is refused). Salts are 16 bytes from `Crypto.generate_random_bytes` (they never touch game state).

### State machine (each client, in `_advance()`)

Inputs are pooled by key (`c|step|seat` commit, `e|step|seat` seal, `r|step|seat` answer reveal, `v|step|seat` slot card, `d|step|seat` disclosure, `p|seat`, `s|turn|seat|n`, `h|turn|peer`) and the driver applies **at most one engine input per step**, only in engine order, so arrival order cannot change the result. A repeated key with the same content is a harmless resend; different content is a violation. Inputs for finished steps are ignored (commits are kept until the turn ends: later reveals are checked against them).

1. **Placement**: apply `place|current_placer()` (`place_error()` first), in `placement_order()`.
2. **Planning** (`start_turn()` is applied by every client right after placement / clean-up): local seats commit (bots at once, humans through `submit_plan()`). When every living seat has committed **and** the previous turn's hash check is complete (every connected member has reported its hash), each client sends `seal` for its seats. When every seal is in, each is checked (drift salts open their commitments, `seen`, `seal_error()`); then every client sends `sealed` (a digest of each seal it holds) and waits until every connected member's list equals its own, so a seat that sealed differently towards different players is caught before anything is applied; then `seal_plan()` for each seat in seat order, and `resolve_turn()`.
3. **Revealing** (`Phase.REVEALING`, tick k = `next_tick()`): every seat in `reveal_needed()` sends `slot` for slot k from its stored secret. When all are in, each is checked against the slot's **current** commitment (the plan's, or the `slot` field of the last Change Orders answer of this turn that named slot k) and with `reveal_error()`; then `reveal_slot()` in seat order. Then each victim in `steals_needed()` sends `disclose` (keyed by the removal epoch `m.removals_this_turn()`); when all are in, `disclose_error()`, `disclose_steal()` in seat order. Then `resolve_turn()`.
4. **Choosing**: commit-reveal for the seats with a choice in this pause (bots answer on `clone_for(i, rng, false, own_plan)`), checked (`commit_hash`, `seen`, `answer_error()`), then `answer_choice(i, {} | {"slot": s})` in seat order and `resolve_turn()`. A turn can pause more than once.
5. **Market**: apply `shop|turn|current_shopper()|n` one at a time (`buy` through `apply_action()`, which also checks the row still holds `card`). When `current_shopper()` is -1: `end_turn()`, then record and broadcast `state_hash()`.
6. **Game over**: broadcast the final hash; `game_over`.

Every input must come from the peer that owns its seat (`seat_owner(i)`; the host for bots), and a `hash` or `sealed` from the peer it names, or it is a violation. Inputs from non-members are ignored (see "Members and strangers"). **Bounds:** an input more than one turn ahead (or with a removal epoch above the number of seats) is dropped, hashes older than two turns are stale, `n` of a buy / finish is below `Protocol.MAX_SHOP_N` (64), card ids are at most 96 characters, a `seen` / `seals` map has at most 6 seats, a disclosure at most 8 cards; every pooled input is stripped to its known fields (`Protocol.strip()`), so unknown fields are never stored or relayed and a resync `welcome` stays small.

**Privacy.** The match never holds an unrevealed card: sealed slots are `"?"` on every client and each client keeps its own cards and salts in `_secrets` (export them with `export_secrets()`). On the wire: commits carry only hashes; a `seal` or answer `reveal` is sent only after every commit of its step; a card is sent only by a client that is revealing its tick, i.e. after every seal of the turn, every Change Orders answer of an earlier tick and every card of the previous tick (checked message by message on the loopback traffic in `check_privacy()`, and at every Change Orders pause in `test_net_sealed.gd`: no card of a later tick is anywhere on the wire). A seal, answer or card that reaches a client before it may open it (delays, reordering) is held **unopened** (stored as received, not checked, applied or exposed) until its step is reached and every commit is in. The replaced card of a Change Orders answer is never revealed. Steal disclosures, buys, placements and the log (`welcome`, `kick_go`) are public.

**Errors and the freeze (designer ruling D3).** A seal, answer or card that doesn't open its commitment, an invalid or malformed input (`seal_error`, `reveal_error`, `disclose_error`, `answer_error`, ...), an input for a seat the sender doesn't own, two different messages for one key, a `seen` or `sealed` mismatch, a rejoiner whose state differs from this client's, or a resync for another game is a **violation**: it no longer ends the game. The client that sees it **freezes** (`frozen()`, `phase()` = `"frozen"`, `frozen_changed`, `protocol_violation`): nothing is applied and no input is asked for until the lobby owner removes one of `offender_seats()`, the suspects. Usually that is one seat (the sender, or the seat whose input failed); a `seen` / `sealed` mismatch names two (the seat whose commit or seal differs, and the seat that reported it), because nobody can tell which of them lied; removing either lifts the freeze, and the driver then checks again (and freezes again if something is still wrong). A violation that names only seats already out is ignored. A frozen non-host client sends `blame` to the host (`reports()`), since not every client necessarily sees every violation. Nothing of a step is applied until every input of the step has passed its checks, so the clients that have not frozen stay in step with the ones that have, and the removal (see Kick) brings everyone to the same point. A client that can't reveal its own seat (`"secret_lost"`) freezes the same way with its own seat named; the others just wait for that seat, and once the host removes it the client thaws and watches. A lying steal disclosure passes `disclose_error()` and is caught at the victim's later reveal ("contradicts the steal disclosure" or "not in hand", tested in `test_net_sealed.gd`). **Fatal** (`state = FAILED`, `error_kind`): a hash that differs from this client's for the same turn at the same removal epoch (`"desync"`, `desync_detected(turn, ...)`: nobody to blame), logs that disagree during a removal or a resync (`"desync"`), a malformed `kick_go` from the lobby owner and internal failures (`"violation"`), and refused joins (`"refused"`). Because the next turn's seals wait for the hash check, no client gets more than one step past a desync. Tested: a bad card reveal freezes the host and the third client naming the cheater, the host removes it and both finish equal to a reference game in which that seat was removed before that tick (`test_net_faults.gd`); bad seal, invalid plan, equivocated commit and seal, a forged seat, lost secrets.

**Pause and rejoin.** When a member whose ship is still afloat disconnects, every other client pauses (`paused`, `missing_peers()`): local inputs are refused and nothing is applied until it is back (or kicked). A sunk player's disconnect does not pause. On reconnect the peers send `hello` both ways; the *provider* (the host if connected, else the lowest-numbered connected member) answers with `welcome {log, pool, hash}`. The rejoiner checks that the log agrees with its own up to the shorter one (else a desync; a `remove_player` entry it missed is taken as the host's call), replays the longer one with `Match.replay()` (a restarted client builds its match from it), merges the pool, computes its hash for the last finished turn, checks the provider's hash, and broadcasts `resumed`. Everyone then resends its own inputs for the current and previous turn to the rejoiner (and the rejoiner its own to everyone), so inputs lost in flight at the disconnect are recovered; duplicates are ignored. **A restarted client must call `import_secrets()` with what it stored** (its per-slot cards and salts, its answers and their new cards), or it stops with `"secret_lost"` at its next reveal while the others wait (the host can then kick it). Tested mid-planning, mid-reveal (same client; restarted with and without stored secrets), mid-choice (a restarted client), mid-shopping (an input lost in flight) and with the host (who runs the bots) dropping.

**Kick (host only).** `kick(seat)` checks `remove_player_error()` and that the caller is the lobby owner (others get `"Only the lobby owner can remove a player"`; `kick` / `kick_go` messages from anyone but the host are ignored). Because clients may be at different log positions, the removal is agreed in one round trip: the host sends `kick` and stops advancing; every other connected member stops too and answers `kick_ack` with its log size and its log entries past the host's position (the target's owner is not waited for when that seat is all it plays). **The host never trusts those entries:** it catches up only with entries it can verify itself, i.e. exactly the next engine input its own driver would apply from its own pool (the pooled input from the seat's owner, opened against its commitment, `seen` and the rules, in engine order); a `remove_player`, a `plan`, a forged reveal or seal, a non-Dictionary or anything it does not hold stops the catch-up there (a warning, nothing more: it may just be an input that has not reached the host yet). It then applies `remove_player(seat)` (log size `at`) and sends `kick_go` with **its own** entries from the lowest reported position (at most back to the previous turn's start) to `at`; each client catches up with `apply_action()` (emitting the usual events, turn starts and hashes), applies the removal at exactly `at`, and continues. A client past `at` (the target, a client that was away, or one that had applied an input the host could not verify) rewinds with `Match.replay(log, null, at)`. A removal lands between ticks, never inside one (rulings D1/D2: a tick resolves atomically); while revealing it drops every disclosure of the pending tick, `steals_needed()` recomputes and the victims disclose again under the next removal epoch. **Silent members:** `kick_waiting_for()` lists the members that have not reported; while it is not empty the host can `cancel_kick()` (a `kick_go` with `cancel`: everyone is released where it is) or retarget with `kick(other seat)` (e.g. the silent member's own seat, which is then not waited for); there is no timeout. If the seat sank on its own meanwhile, `kick_go.cancel` releases everyone too. The removal runs while paused or frozen: kicking the missing player ends the pause unless another living seat is missing too, and kicking an offender lifts the freeze. A kicked player's peer stays a session member: it can reconnect and watch (its seat is dead, so `input_needed()` is always `""` and inputs are refused), and its state hashes, `sealed` lists and `resumed` states are no longer compared or waited for (its client may have had to rewind). **Rewinds and hashes:** a `hash` carries its removal epoch and is compared only with hashes of the same epoch, so a client that hashed a turn and then rewound into it (or took a resync log with a removal) hashes the turn again under the new epoch without a false desync; on any rewind or replacement of `m` the client drops its own hashes, and its hash messages, of turns that did not end inside the shared part of the log. The host re-asks or re-sends the removal point to a member that rejoins during or after it. Tested during planning, revealing (the target ahead of the others, rewinds), choosing and shopping, removing the last opponent, while two players are disconnected, forged kicks from a non-host, forged `kick_ack` entries, a silent member (cancel, retarget), a rewind and a resync across a finished turn, and a removal while revealing after a victim's disclosure (it discloses again; the game equals the reference, `test_net_hostile.gd`).

**Versions.** `hello` carries `proto` (`Protocol.PROTOCOL_VERSION`: 2 since sealed turns, 3 since removal epochs and the `sealed` check), `log_version` (`Match.LOG_VERSION`) and `cards_version` (the card database's version); any difference is refused at join or rejoin, naming the field.

### Transport (ENet)

`EnetTransport` (`enet_transport.gd`) implements `transport.gd` like the loopback transport, plus the two host hooks of a star (`drop_peer()`, `set_relay_filter()`; no-ops on the loopback mesh, where `drop_peer()` disconnects the peer from the hub). Godot ENet over UDP, **one channel, reliable and ordered**.

- **Topology.** A star: each client has one ENet connection, to the host. The host relays client-to-client messages and stamps the sender itself. To `NetSession` it looks like a full mesh: a client's `peers()` is the host plus every other admitted client, and it gets `peer_connected` / `peer_disconnected` for them as the host sees them come and go. If its connection to the host drops, a client loses every peer at once (and pauses).
- **Port.** `EnetTransport.DEFAULT_PORT` = **52766** (UDP, dynamic range); the host may pick another. The host binds every interface, IPv4 and IPv6.
- **Addresses.** `join()` takes an IPv4 or IPv6 literal (brackets allowed) or a hostname; hostnames resolve on Godot's resolver thread (`IP.resolve_hostname_queue_item`), never blocking a frame. `EnetTransport.split_address("host:port")` parses what a player types (`"[v6]:port"` too).
- **Handshake and peer ids.** After the ENet connect the client sends `{"x":"hi", "v": WIRE_VERSION, "id": 0 | old id, "token": "" | token}`. The host is peer 1; a new client (`id` 0) gets the next id (2, 3, ...) and a fresh random token in `{"x":"ok", "id", "token", "peers"}`; a returning client claims its old id with its token. A wrong or missing token, an id never handed out, a different `WIRE_VERSION`, or a full game (`max_clients` admitted) gets `{"x":"no", "reason"}` and is cut. A correct claim for an id that still looks connected (a crashed client the host hasn't timed out yet) replaces the old connection. Until admitted, a connection may send nothing but `hi` (anything else is dropped), and it is cut after `handshake_timeout_ms`. `NetSession`'s own `hello` / `welcome` (versions, seats, resync) runs on top, unchanged; sends made before admission (the `hello` of `NetSession.join()`) are queued and go out right after it.
- **Messages.** Each packet is one UTF-8 JSON object: `{"x":"m", "to": -1 | peer, "m": msg}` client to host, `{"x":"m", "from": peer, "m": msg}` host to client, `{"x":"on" | "off", "peer"}` for other clients coming and going. Numbers come back as floats, as on the loopback hub. No `bytes_to_var`. Incoming packets over `max_packet_bytes` (1 MiB; a resync `welcome` early in a game is ~8 KB), invalid UTF-8 or JSON, non-objects, wrong field types, messages naming an unknown sender and anything before the handshake are dropped with a warning (`dropped_packets` counts them); more than 50 bad packets from one connection cut it. Sends over the limit are refused with an error at the sender.
- **Relay filter and cuts.** NetSession on the host sets `set_relay_filter()`: a client's message is relayed to the others only if the sender holds a seat (it still reaches the host). `drop_peer(id)` cuts a client after its queued packets (`peer_disconnect_later`); the others see it leave at once. NetSession uses both for strangers (see "Members and strangers").
- **Disconnects.** A dropped ENet peer is `peer_disconnected` (NetSession pauses); its return is `peer_connected` (NetSession resyncs). ENet peer timeouts are `peer_timeout_min_ms` / `peer_timeout_max_ms` (5 s / 15 s): a vanished peer (crash, pulled cable) is noticed within that window, a clean `close()` at once.
- **Rejoin.** Same process after `connection_lost`: `t.reconnect()` (same transport, same `NetSession`). Restarted process: a new transport, `t.join(address, port, saved_credentials)`, a new `NetSession.new(t)`, `import_secrets(saved_secrets)`, `join()`. The client stores `t.credentials()` (`{"peer", "token"}`, JSON-safe) next to `export_secrets()`.
- **Host restart is not supported.** Peer ids and tokens live only in the host's memory, so if the host's process dies the game cannot continue. A host network blip is fine: its transport keeps listening and the clients `reconnect()`.
- **UPnP (optional).** `t.upnp_open(port)` asks the router (UPnP IGD) to forward the UDP port to this PC; it runs on a thread and answers with `upnp_finished("open", ok, message, external_ip)` from `poll()`. `t.upnp_close()` removes the mapping (`upnp_finished("close", ...)`). Best effort: many routers have UPnP off, and it can't help behind carrier-grade NAT; then the host forwards the port by hand. Only argument handling is tested automatically; the router round trip runs with `NET_TEST_UPNP=1` (untested so far).

```gdscript
const EnetTransport = preload("res://scripts/net/enet_transport.gd")
var t = EnetTransport.new()
t.host(port, max_clients)                 # lobby owner: OK, or ERR_CANT_CREATE (port in use) etc.
t.join(address, port, credentials = {})   # others: OK, then signals; credentials reclaim a seat
t.poll()                                  # every frame; NetSession.poll() calls it once it owns t
t.reconnect()                             # client, after connection_lost
t.close()
t.credentials()                           # {"peer", "token"}: store with export_secrets()
t.status; t.error_reason                  # EnetTransport.Status: IDLE RESOLVING CONNECTING CONNECTED HOSTING LOST FAILED CLOSED
t.upnp_open(port); t.upnp_close()
# signals: status_changed(status, detail), connected(local_id), connection_failed(reason),
#          connection_lost(reason), upnp_finished(op, ok, message, external_ip)
# settings (before host/join): connect_timeout_ms (8000), handshake_timeout_ms (10000),
#          peer_timeout_min_ms / peer_timeout_max_ms, max_packet_bytes, upnp_discover_ms
```

Tested in `test_net_enet.gd` on real sockets (127.0.0.1, random ports in the dynamic range): a 3-client game with a bot seat matches the local reference; a client that vanishes mid-turn pauses the host, and a restarted client reclaims its id with the token and its stored secrets; a dropped connection and `reconnect()`; wrong-token and unknown-id claims refused; malformed, oversized and pre-handshake packets dropped; `join()` to a closed port and to an unknown host fail in time; hostnames, IPv6 and `split_address()`.

### Open security questions

- **Seed (accepted, DECISIONS v0.28).** Every client knows the seed, so a modified client can predict market refills and Boarding Party picks. Fix: a server, or a commit-reveal of per-turn randomness from every player, for the market and steal draws.
- **Steal disclosures are checked late, and sometimes never (engine limits, v0.29).** A disclosure is checked only when the victim's slots that were sealed at the steal are revealed. If one of them is replaced by Change Orders before its reveal, or the victim sinks or is removed first, the disclosure is never checked: the victim could have chosen which card it lost. A lie that is caught stops the game at the later reveal, not at the steal. Change Orders replacing a sealed card with **the same card** is undetectable (harmless: a decline shown as a use). All of these could be closed by publishing every salt and slot card at the end of the game and auditing them.
- **What the seal reveals.** Which slots hold a card is public once everyone has locked in (as at a table), and so is each drift slot's salt; the number of cards behind sealed slots and every disclosure narrow down a player's hand, exactly as the rules allow.
- **The host sees its bots' plans** (it computes them). The bots themselves only use public information (`clone_for`).
- **Relayed data.** A `welcome` (log and pool) is accepted from the provider without signatures; a malicious provider could inject public log entries (a fake buy, a fake card reveal: log entries carry no salt), which the hash check against the others only catches at the end of the turn, as a desync. Pool entries it relays are still checked like direct inputs, and a bad one names both the claimed sender and the provider. The kick catch-up is no longer trusted from members: the host rebuilds it from its own pool (see Kick). The host's own `kick_go` log is trusted (the host is trusted anyway, see "Transport authentication"). Fix for the welcome: per-message signatures, or cross-check `resumed` hashes from several peers.
- **Public inputs can be equivocated** (a different `buy` or `disclose` to different peers); this is caught only by the end-of-turn hash, as a desync, and not attributed to the cheater. Secret inputs are covered by the `seen` lists, seals by the `sealed` check (both name two suspects). A member that sends a wrong `hash` ends the game for everyone as a desync (a hash mismatch can't be attributed without a third opinion; majority voting is a possible follow-up).
- **Unverified freezes.** A client freezes on what it sees; a lying member can't make others freeze (they check for themselves), but its own `blame` reports to the host are claims only. A frozen client and an unaware one stay in step because nothing unchecked is applied; if the host is not frozen it learns of the freeze from `reports()` and from the game waiting on the frozen client.
- **A rewind can invalidate a buy.** A client that applied the removed seat's buy (which never reached the host) and then bought itself rewinds past both; its own buy is then replayed on a different market row and may be refused, freezing the game against an honest seat. Needs the removed seat's input to reach some clients but not the host during a removal in the market; not handled.
- **A restarted client loses its secrets** unless the UI stores `export_secrets()` locally (they change at every lock-in and Change Orders answer) and calls `import_secrets()` on restart; else `error_kind = "secret_lost"` and the host must kick it. A commit that was in flight at the crash and reached only some peers, followed by a different commit after the restart, is reported as a violation.
- **Kick is the lobby owner's alone.** A malicious host can remove anyone at any time (by design), and could withhold or forge the catch-up log in `kick_go`. A member that never answers `kick` (a modified client) would block the removal; the host sees it in `kick_waiting_for()` and can cancel or retarget the removal at that member. A removed player whose client had run ahead rewinds; its earlier messages from past the removal point are ignored, and its state hashes, `sealed` lists and `resumed` states are not compared (a removed peer can no longer cause or be told of a desync).
- **Stalling.** There is no timer and a disconnect pauses until the player returns or is kicked (designer ruling v0.29). A connected player who simply never acts holds the game until the host kicks them.
- **Transport authentication (ENet).** The protocol trusts the transport's sender id. Nothing outside the game vouches for anyone (there are no accounts or platform identities). Instead the sender id is bound to the ENet connection that sent the packet plus the rejoin token: the host maps each admitted connection to its peer id and stamps `from` itself when it relays, so a **client** cannot speak for another peer, and a seat can only be reclaimed with its token. The **host** is trusted completely: it relays everything, so it can forge any client's message, drop or delay messages, and it knows every token. Secret inputs stay safe from it (commit-reveal: it only sees hashes, and cards that are already being revealed), but forged public inputs and relayed logs are only caught by the end-of-turn hashes, and then as a desync, not attributed (see "Relayed data is trusted"). Player identity is only "whoever holds this connection or token": there are no accounts. The session config, seat owners and bot kinds are set by the host with no consent step beyond the lobby. The loopback hub authenticates nothing (tests only).
- **No encryption, no authentication of the host.** ENet traffic is plain UDP: anyone on the path (same Wi-Fi, ISP) can read it, including the rejoin token in the handshake and every message. Secrets stay safe only in the sense that cards travel at their reveal and commitments are salted hashes. An on-path attacker can also inject or alter packets, or steal a seat with a sniffed token, and a player who mistypes the address could join an impostor host. Fix if needed: DTLS (`ENetConnection.dtls_server_setup()` / `dtls_client_setup()`) with the host's certificate fingerprint shown in the lobby and typed or pasted by joiners.
- **Rejoin tokens** are 128 random bits per peer id (`Crypto.generate_random_bytes`), made by the host at first admission and compared in constant time. They live only in the host's memory, so a restarted host can't admit anyone back (see "Transport (ENet)"). A client must store its token with its secrets and never show it: whoever has it can take over that seat while the game runs (the old connection is cut).
- **Denial of service.** Anyone who can reach the host's port can open ENet connections (capped at `max_clients + 2`) and hold a slot for up to `handshake_timeout_ms` (10 s) before the transport handshake, then up to `stranger_timeout_ms` (10 s) before taking a seat; a connection that sends a game message without a seat, or whose hello is refused, is cut at once, and its messages are never relayed. Bad packets are dropped and a connection that sends more than 50 is cut. A member's spam is bounded (see "Bounds": inputs more than a turn ahead are dropped, unknown fields stripped, sequence numbers and epochs capped), and a malformed input from a member freezes the game naming it. There is still no rate limit, ENet reassembles a packet up to its own 32 MiB limit before the transport's 1 MiB check runs, and peer ids are capped at 64 per session (`MAX_ISSUED_IDS`), so a stranger that reconnects over and over eventually keeps new players out. A determined attacker can stall a game by flooding the host. Acceptable for games between friends; a public server would need more.

## Events

Every event is a Dictionary with a `type`. The UI animates them in order; tests assert on them.

**Market settling (v0.25).** `Match._settle_market()` runs after setup, after every `buy()` and in `end_turn()` right after the played cards leave the mats (sunk players' included), before the First Buyer token passes. In order: if `market_deck` is empty and `market_discard` is not, reshuffle once (`market_reshuffle`); fill `market_row` to 5 from the top of the deck, appending (the row stays packed, so this is left to right), reshuffling again if the deck runs out part-way; finally reshuffle if the deck is empty and the discard is not. Cards already in the row are never moved or swept. Invariants outside clean-up: an empty market deck means an empty market discard, and a row of fewer than 5 cards means both are empty. So `clone_for()` (market deck reshuffled with the bot's rng) and `simulate_turn()` (stops in MARKET, never cleans up) need no change; a clone's `end_turn()` settles with the clone's own rng.

v0.24: the `repair` event (added in v0.22) is gone. No card repairs and there is no port buoy, so the engine never emits it, in `resolve_turn()` events or in `history`; hull only ever goes down. `PlayerState.MAX_HULL` is 12 (v0.28; 8 in v0.24-v0.27) and the catch-up coin threshold is `Match.CATCH_UP_HULL` (6 since v0.28, 4 before; a fixed number, not `MAX_HULL / 2`).

v0.27: the `spy_look`, `swap`, `scrap` and `scrapped` events are gone (Intercepted Signals and Refit were cut); the engine never emits them.

**Private events:** an event with a `private_to` field (an int player index) holds hidden information that only that player may see. They stay in `m.history` and in the returned events because replays need them. **Netcode must filter them out before sending events or history to any other player** (for `replan`, the public `replan_slot` event already tells others which slot changed). The local debug viewer (`scripts/ui/debug/debug_viewer.gd`) shows everything; a hot-seat UI must also filter by the viewing player.

| type | fields | meaning |
|---|---|---|
| `reveal` | tick, player, card, drift | a card (or a drift) is revealed |
| `move` | tick, player, path (Array of Vector2i), facing, pushed, push_blocked | the hexes the ship moved through, ending where it stops; a successful current push is the last hex of the path (a blocked push adds nothing). `pushed` (bool, always present since v0.22): true only when the last hex of `path` is a current push. `facing` is the final facing: a ship stopped by anything (an island, the edge or a collision) still makes all of the card's remaining turns (rules v0.23), so it is always the facing after every turn of the card. `push_blocked` (String, always present): `"island"` / `"edge"` when the ship ended its move on a current whose push was stopped by an island / the board edge (it stays and takes 1 for it), else `""` (no current, a completed push, or a push stopped only by a ship, which is a `collision` with `push: true`). If another ship is pushed into the hex of a ship whose own push is stopped by an island, that ship still reports `"island"` (it takes the island 1 and the collision 1) |
| `collision` | tick, players (sorted, 2 or more), cell, push | ships collided (damage arrives in `damage`). `push: false`: during movement; all `players` stopped short and `cell` is where the first of them tried to go. `push: true`: a current push was blocked by a ship or another push (v0.21); the pushed ships stay where they ended their move, and `cell` is the hex the first pushed ship was pushed toward. In a push collision a Ramming ship only deals ram damage to a ship in the hex ahead of its bow that it meets head-on (it is pushed bow-first into it, or that ship is pushed into it from there); others take 1. A Ramming ship that deals no ram damage in a collision takes the normal 1 (its once-per-tick self-damage only covers collisions where it rams). Chained pushes (A into B, B into C) form one collision |
| `hit` | tick, source, target, amount, side ("port", "starboard", "board") | an attack landed (before brace/evade) |
| `mine_hit` | tick, player, cell | a ship hit an armed mine (while moving or when pushed into it) |
| `damage` | tick, player, amount, hull | total damage taken this tick after brace/evade (only when > 0), and hull after it, never below 0 (the stored `players[i].hull` is never below 0 either) |
| `sink` | tick, player | a Flagship sank |
| `mine_placed` | tick, cell | a mine was laid (arms next tick) |
| `steal` | tick, player, from, card | **public** (v0.26: the stolen card is revealed to everyone). Boarding Party took `card`, a market card, from `from`'s hand into `player`'s hand. All steals of a tick are applied together, after every `hit` and before damage, from the hands as they were before any card moved; candidates are the victim's hand minus cards in plan slots `tick..2` (on the mat), starters excluded, sorted by id. Victims are handled in seat order; each victim's boarders pick one after another in seat order **clockwise starting from the victim** (v0.27: `TickResolver.boarding_order(n, victim, boarders)` sorts them by `(boarder - victim) mod n`), each taking a different card chosen with `m.rng` (v0.29: exactly one `randi()` per boarder, drawn before the hand is looked at; the boarder takes index `draw mod (cards left)`, `TickResolver.pick_steals()`; it was `randi_range` over the remaining candidates) until none is left; later boarders get none (one candidate and 2+ boarders: the first boarder clockwise gets it; the v0.26 "no steal" exception is gone). Events come in pick order (victim seat, then boarder order). Helper: `TickResolver.stealable_cards(m, p, tick)` |
| `needs_choice` | tick, player, kind (`"replan"`; v0.27 removed `"spy"` and `"scrap"`), card | emitted by `Match` (not `TickResolver`) when a choice opens after this tick; `resolve_turn()` returns right after it |
| `choice` | turn, tick, player, kind, answer, private_to | **private to `player`**: a completed choice, recorded for replays (first events of the continued `resolve_turn()`); in a sealed turn the answer is `{}` or `{"slot": s}` |
| `replan` | tick, player, slot, card, private_to | **private to `player`**: Change Orders put `card` in `slot` (not emitted in a sealed turn, v0.29: the card is shown by the slot's `reveal` at its tick) |
| `replan_slot` | tick, player, slot | **public** (rules v0.22): Change Orders put a card into `slot` (emitted right after `replan` whenever an answer is applied, not when declined; never holds the card) |
| `player_removed` (history only, v0.29) | turn, player | **public**: `remove_player()` sank this Flagship (no `sink` or `damage` event; hull is 0). Followed by `game_over` if one Flagship is left |
| `game_over` | winners, turn_limit (only when true) | match ended; with `m.use_turn_limit`, `end_turn()` of turn 15 appends one to history (not returned by `resolve_turn`), so check `m.is_over()` after `end_turn()` |
| `place` (history only) | player, pos [q, r], facing | a Flagship was placed with `place_ship()` (manual placement only; public) |
| `buy` (history only) | turn, player, card | a market purchase |
| `market_reshuffle` (history only) | turn, cards | the market deck was empty and the market discard (`cards` = its size) was shuffled into a new market deck. Since v0.25 this happens as soon as the deck is empty: during a purchase's refill, or at clean-up (`end_turn()`), even with a full row |
| `market_refill` (history only, v0.25) | turn, slots, cards | clean-up (`end_turn()`) filled empty row slots: `slots` are the `market_row` indices filled, ascending (left to right), `cards` the ids now in them (parallel). Not emitted for a purchase's refill (implied by `buy`) or the setup deal. Comes after that clean-up's `market_reshuffle`, if any, and before a turn-limit `game_over` |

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
Maneuver steps: `F` forward 1, `B` back 1, `L` turn 60° port, `R` turn 60° starboard. Action types: `none, fire, board, ram, mine, brace, evade, head_of_steam, slingshot, replan` (see `tools/export_data.py: parse_action`; v0.27 removed `spy` and `scrap`).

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
- `test_case.gd`: base class with `check`, `check_eq`, and helpers `duel()` and `run_tick()` for single-tick scenarios on the blank map, `random_answer()` for choices, and `add_test_s3(m)` (v0.27: registers a test-only plain Straight 3 card in `m.db`, what Full Steam was, for movement tests that must not ram).
- `unit/test_currents.gd`: simultaneous current pushes, push collisions and terrain in the pushed-into hex.
- `unit/test_preview.gd`: `preview_plan()` fuzzed against real resolution on every map (random positions, plans, mines, terrain, slowed and Head of Steam states), targeted preview cases, `player_view()` leaks and `events_for()`.
- `unit/test_clone.gd`: `clone()`, `public_holdings()`, `clone_for()` and `simulate_turn()` (search support).
- `unit/test_market_refill.gd`: rules v0.25 market settling (clean-up reshuffle and refill, 6-player buy-out, empty market, full row kept, determinism, clone, replay, old log versions refused).
- `unit/test_sealed_turns.gd`: sealed slot-by-slot turns (v0.29): tick-by-tick resolution equals whole-plan resolution on 30 random 2-6 player games (Change Orders, steal disclosures, removals), replay and mid-turn resume of sealed logs, refused reveals (a card already used, a card gained after sealing, a lie about a steal), `clone_for()` / `state_hash()` with sealed slots, validation helpers.
- `unit/test_remove_player.gd`: `remove_player()` in planning, mid-turn, during a choice, shopping and placement; the game ends at one Flagship; already sunk refused; replays. Removal while `REVEALING` (rulings D1/D2): a removed boarder after a disclosure (every disclosure dropped, the victim discloses again, steals equal the whole-plan game, honest later reveal accepted), the only boarder removed, a victim that had disclosed removed, a revealed market card / starter counts as played; each replayed via `from_actions`.
- `unit/test_replay.gd`: random 2/3/6-player games (auto and manual placement, turn limit) replayed from their JSON round-tripped action log, mid-game resume, tampered logs, `to_dict()` JSON safety.
- `net_test_case.gd`: base for the netcode tests: loopback games of `NetSession`s (`start_net()`, `pump()`), scripted "human" deciders that are pure functions of the state, a local reference game fed the same inputs, and a traffic privacy check. Set `NET_TEST_VERBOSE=1` to print each game's length and winners.
- `unit/test_net_transport.gd`: loopback hub (JSON round trip, delay, reordering, disconnects, stale endpoints), commit hash binding, version checks.
- `unit/test_net_games.gd`: full 2-, 3- and 6-client games with human and bot seats; every client equals the local reference every turn (state hash) and at the end; delay and reordering change nothing; nothing secret on the wire before every commit of its step; lock-in state for the UI.
- `unit/test_net_faults.gd`: a reveal that differs from its commit, an invalid plan, equivocating commits, inputs for someone else's seat, version mismatch at join and at rejoin, desync detection, and disconnects mid-planning / mid-choice (restarted client) / mid-shopping (lost input) / of the host, which pause everyone and resume identically.
- `sim.gd`: bot-vs-bot simulator printing JSON stats.
