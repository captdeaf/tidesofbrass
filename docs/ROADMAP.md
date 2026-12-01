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

## M4 — Online (direct connect, live)

Designer decisions: plain networking (Godot ENet, direct connect by IP and port; Steam was cut); **live play only** for now (async later, likely with a small server; the action log is already the save format); deterministic **lockstep with commit-reveal** (every client runs the same Match; plans and Change Orders answers are sent as hashes first and revealed only when every commit is in, plan slots one tick at a time); no planning timer: a phase proceeds as soon as every player has locked in; a disconnect **pauses the whole game** until the player reconnects. Plans are sealed and revealed slot by slot, one tick at a time; the lobby owner may kick a stalled player (their Flagship sinks). Known limit: every client knows the seed, so a modified client could predict market refills (accepted for now; revisit with a server).

| Task | Owner | Done when | Status |
|---|---|---|---|
| R1: `Match.state_hash()` (cheap, deterministic digest of the full state) for desync checks; any small API the protocol needs (e.g. plan/answer validation without applying) | rules-engine | Equal states hash equal; any state change changes the hash; tested || Done |
| N1: Transport-agnostic protocol in `scripts/net/`: session setup (seed, map, seats, rules/log version), commit-reveal for plans and answers, shopping and placement in turn order, per-turn state-hash check, pause on disconnect, rejoin by action-log replay, bot seats run by the lobby owner. In-memory loopback transport for headless tests | netcode | Headless test: 2–6 simulated clients play full games to the same state hash; a client that changes its plan after committing is rejected; disconnect pauses, rejoin resumes identically || Done |
| N2: `ENetTransport` (host on a port, join by address and port, UPnP attempt, connect/disconnect/reconnect mapped to the Transport interface) | netcode (+ you: two PCs for the manual test) | Headless test over localhost; two PCs finish a live game || Done (two-PC test passed 2026-11-30) |
| U1: Online UI: host (port) / join (address and port), seat setup incl. bots, ready-up, "waiting for N players" (who has locked in), paused overlay with who is disconnected, rejoin, desync error screen | godot-ui | A full live game plays through the UI over loopback, then over the network | Done (two-PC test passed 2026-11-30) |
| Q: Review: no hidden info on the wire before reveal, commit-reveal correctness, determinism across clients, pause/rejoin | rules-reviewer | No blockers || Done (3 major + 6 minor + nits fixed; designer rulings D1-D3) |

## M5 — Content and polish

Designer decisions: the tutorial goes first; store-page assets are dropped for now (Steam is cut; revisit when a store is chosen). Then the settings menu, then audio: sound effects are generated in code (no outside files or licences), no music for now.

| Task | Owner | Done when | Status |
|---|---|---|---|
| T1: Tutorial: a guided first game vs a scripted, then Easy, bot on a fixed seed; step-by-step prompts that point at the UI (placement, planning and drifts, preview and arcs, playback, hull and catch-up, coin and the market, Change Orders, winning); skippable, replayable from the menu | godot-ui | A new player finishes it without outside help | Built; designer play-through pending |
| Final art direction pass, audio, settings menu | godot-ui + content-pipeline | Vertical slice |
| Build-your-own map (RULES Setup step 1): place islands, reefs, currents and trade buoys in turn (no port buoy since v0.24); deferred from M2 by the designer | rules-engine + godot-ui | Players can build a map and play on it |
