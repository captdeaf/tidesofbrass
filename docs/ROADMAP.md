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

| Task | Owner | Done when |
|---|---|---|
| Board view: camera pan/zoom, hex hover with coordinates | godot-ui | Manual check |
| Planning UI: hand of 5 cards, drag into 3 tick slots, empty slot = drift, lock in | godot-ui | Two players can plan on one PC with a "pass the device" screen |
| Plan preview: ghost path and red fire arcs for the slotted cards | godot-ui (+ rules-engine preview helper) | Preview matches resolved movement |
| Resolution playback: tick-by-tick, card pop-ups over ships, hit flashes, sink | godot-ui | Plays the events from `resolve_turn()` |
| Market screen: row of 5, coin, shopping order, First Buyer token | godot-ui | Buying works in clockwise order |
| HUD: hull tracks, coin, turn, end screen | godot-ui | Manual check |

## M3 — AI opponent

| Task | Owner | Done when |
|---|---|---|
| Heuristic bot using cloned-match lookahead | ai-opponent (+ rules-engine for `clone()`) | Beats RandomBot > 90% over 500 games |
| Difficulty levels | ai-opponent | 3 levels with measured win rates |
| Balance report: card buy and win-contribution rates | ai-opponent | `docs/balance/` report |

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
