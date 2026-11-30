# Roadmap

Each milestone lists tasks with an owner agent and an acceptance check. Use `/plan-sprint M1` (etc.) to turn a milestone into parallel work.

## M0 — Bootstrap (do first)

The starter code was written and checked outside Godot (GDScript parser plus a Python mirror of the resolver), but **has not yet been run in Godot**.

| Task | Owner | Done when |
|---|---|---|
| Open `godot/` in Godot 4.7, let it import, fix any parse/type errors | rules-engine | Editor shows no script errors |
| Run the test suite; fix failures | rules-engine | `run_tests.gd` reports 0 failed |
| Run the debug viewer, check ships sit on hex centres and turn correctly | godot-ui | Space plays turns; tokens line up with the board art |
| Run `sim.gd` for 200 games, 2 and 6 players | ai-opponent | JSON summary printed; note how many games hit the turn limit |
| `git init`, first commit | (you) | Clean tree |

## M1 — Rules complete

| Task | Owner | Done when | Status |
|---|---|---|---|
| Player choices: implement `spy`, `replan`, `scrap` via a pending-choice API on Match (e.g. `pending_choices()`, `answer_choice()`), keeping determinism | rules-engine | Tests for Intercepted Signals, Change Orders, Refit | Done |
| Bots, sim and debug viewer answer choices | ai-opponent, godot-ui | Sims finish with no stuck games | Done |
| Tests for Head of Steam, Slingshot, Smoke (2 ticks), Evasive Zigzag path | rules-engine | Tests pass | Done |
| Placement phase: clockwise from Red on the home edge, any facing | rules-engine | API + test; auto_place stays as default | Done |
| Optional turn-15 limit (most hull wins) | rules-engine | Test | Done |
| Serialization: `to_dict()` / `from_actions(seed, actions)` replay | rules-engine (with netcode) | Replay test reproduces final state | Done |
| Rules audit | rules-reviewer | `/rules-check` table all ok | Done |

## M2 — Hotseat playable

Designer decisions: hotseat on one PC with "pass the device" cover screens before each human's planning and private choices (shopping is public); any seat can be Human or Bot (RandomBot); mouse only; 1920x1080, scaling.

| Task | Owner | Done when | Status |
|---|---|---|---|
| R1: `m.preview_plan(i, plan)` (solo ghost path, facing, arcs per tick, reusing resolver code) and `m.player_view(i)` / `m.events_for(i, events)` (hidden info stripped) | rules-engine | Preview matches resolved movement for a lone ship; no leaks | Done |
| U1: Setup menu (players, map, turn limit, Human/Bot seats), game shell, GameController with seams for the panels below, board view: camera pan/zoom, hex hover with coordinates | godot-ui | A full game plays end to end with placeholder panels | Done |
| U2: Planning UI: hand of 5 cards, drag into 3 tick slots, empty slot = drift, lock in; placement and choice prompts; pass-the-device screens | godot-ui | Two players can plan on one PC without seeing each other's cards | Done |
| U3: Plan preview: ghost path and red fire arcs for the slotted cards | godot-ui (uses R1) | Preview matches resolved movement | Done |
| U4: Resolution playback: tick-by-tick, card pop-ups over ships, collisions, pushes, hit flashes, mines, sink; pauses for choices | godot-ui | Plays every event type from `resolve_turn()` | Done |
| U5: Market screen: row of 5, coin, shopping order, First Buyer token, market discard | godot-ui | Buying works in clockwise order | Done |
| U6: HUD: hull tracks, coin, turn, deck/discard counts, end screen, rematch | godot-ui | Manual check | Done |
| Q: Review (no rules in UI, no private-info leaks) and scripted full hotseat games | rules-reviewer + main session | No leaks; full games play through | Done |

## M3 — AI opponent

Designer decisions: bots never cheat at any level (only public info; hidden cards are guessed from public card tracking); one-turn lookahead (the 3 planned ticks) plus a position score; at most ~1 s per bot turn on Hard (6-player turn under ~3 s); default bot seat Normal, Random kept for testing; balance reports only suggest card changes, the designer approves every change.

| Task | Owner | Done when | Status |
|---|---|---|---|
| R1: `Match.clone()`, `clone_for(viewer, rng)` (hidden cards redealt from public card tracking), fast unlogged turn simulation for search | rules-engine | Clone resolves identically; `clone_for` never exposes real hidden cards | Done |
| A1: HeuristicBot (plan search vs sampled enemy plans, shop heuristic, choice answers); `sim.gd` bot type per seat + timing | ai-opponent | Beats RandomBot > 90% over 500 games | Done |
| A2: Difficulty levels Easy / Normal / Hard by search width and sampling | ai-opponent | 3 levels with measured win rates | Done (v0.24, 2p, 200 games, no limit: Normal beats Easy 72% / loses 12.5%; Hard beats Normal 60.5% / loses 28%) |
| A3: Balance report: seat win rates, game length, card buy and win-contribution rates, suggested changes | ai-opponent | `docs/balance/` report | Done (v0.27, docs/balance/v0.27.md) |
| U1: Seat types Human / Easy / Normal / Hard / Random in the setup menu; bots think without freezing the UI | godot-ui | 6-player Hard game stays responsive | Done |
| Q: Review: no hidden-info use by bots, determinism, time budget | rules-reviewer | No findings || Done (no blockers; 6 minor + 4 nits fixed) |

## M4 — Online

| Task | Owner | Done when |
|---|---|---|
| Async protocol: commit-reveal plans, action log, replay | netcode | Two headless clients reach the same state |
| Hosting choice (relay server vs Steam) | netcode, ask the user | Decision in DECISIONS.md |
| Live mode with 45 s timer | netcode + godot-ui | Playable over LAN |

## M5 — Content and polish

| Task | Owner | Done when |
|---|---|---|
| Final art direction pass, audio, settings menu, tutorial | godot-ui + content-pipeline | Vertical slice |
| Steam page assets and trailer capture from real playback | content-pipeline | Assets exported |
| Build-your-own map (RULES Setup step 1): place islands, reefs, currents and trade buoys in turn (no port buoy since v0.24); deferred from M2 by the designer | rules-engine + godot-ui | Players can build a map and play on it |
