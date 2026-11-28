# UI layer (`godot/scripts/ui/`)

The hot-seat game (milestone M2). The UI never computes rules. It drives the
`Match` through `GameController` and draws what the match, its events and its
helpers (`m.player_view()`, `m.preview_plan()`, `Hex.arc_cells()`) say.

## Scenes

| Scene | Script | What |
|---|---|---|
| `scenes/menu.tscn` (main scene) | `menu/setup_menu.gd` | Setup: players, map, turn limit, manual placement, seed, playback speed (1x / 2x / Instant) and "Pause each tick", seat kind per seat (Human / Easy / Normal / Hard / Random bot; bots default to Normal; read back from `SceneRouter.last_config`, the last game started this session) |
| `scenes/game.tscn` | `game/game_scene.gd` | The game: controller, board view, panels |
| `scenes/debug_viewer.tscn` | `debug/debug_viewer.gd` | Old bot-vs-bot viewer (Space: turn, R: new match, Esc: menu). Shows private info, debug only |

`common/scene_router.gd` switches between them (`goto_menu`, `goto_game(tree, config)`, `goto_debug`).

`game.tscn` layout:

```
Game (game/game_scene.gd)
  GameController (game/game_controller.gd)     owns the Match, runs the turn loop
  BoardView (board/board_view.gd)              board PNG, tokens, mines, hover, highlights
    BoardCamera (board/board_camera.gd)        pan / zoom / reset, view insets
  Panels (Node)                                non-visual / board-space panels
    Playback      scenes/game/playback.tscn    -> playback/playback_player.gd
    PlanPreview   (node in game.tscn)          -> board/plan_preview.gd
  UI (CanvasLayer, layer 2) / Root (Control, full rect, mouse ignore)
    Hud           scenes/game/hud.tscn              -> hud/hud.gd (+ player_strip, pip_row, event_log, end_screen)
    PlacementPanel scenes/game/placement_panel.tscn -> placement/placement_panel.gd (+ facing_picker)
    PlanningPanel scenes/game/planning_panel.tscn   -> planning/planning_panel.gd (+ card_slot, button_style)
    ChoicePanel   scenes/game/choice_panel.tscn     -> choice/choice_panel.gd
    MarketPanel   scenes/game/market_panel.tscn     -> market/market_panel.gd
    HandoffScreen scenes/game/handoff_screen.tscn   -> handoff/handoff_screen.gd
```

`game_scene.gd` calls `setup(controller, board_view)` on **every child of `Panels`
and `UI/Root` that has a `setup` method**, in tree order (Panels first), then
starts the controller (deferred). To replace a panel, replace its `.tscn` and
script. To add one, instance it under `UI/Root` (or `Panels` for non-visual
nodes). Children later in `UI/Root` draw on top: the handoff cover is last and
must stay last (no panel calls `move_to_front()`).

## Keys and mouse

| Where | Keys |
|---|---|
| Board (any time) | right / middle drag or WASD / arrows pan, wheel zooms toward the cursor, F or Home resets the view |
| Placement | click a highlighted hex, Q / E (or wheel over a legal hex, or the compass) turn, Enter confirms |
| Planning | drag cards (or click), right-click a planned card to take it back; buttons for Clear, Lock in, Hide cards, "Your deck (N)" / "Your discard (N)" (Esc closes the browser) |
| Spy result | "Got it" (ignores clicks in the first 0.6 s, so a double-click on "Look" can't skip the result) |
| Playback (while it plays) | 1 / 2 / 3 = speed 1x / 2x / Instant, P = pause each tick on/off, Space = Continue (next tick), Enter = skip the rest of the turn |
| Market | M opens / folds the market drawer (browse it any time), Esc closes the market discard browser; click the shopper's discard pile to look through it |
| Any player's discard (any time) | click "Discard N" in a player strip (top left) or "Discard (N)" on the end screen; tabs switch player, Esc / Close / click outside closes |
| Handoff cover | click anywhere or the button (clicks in the first 0.6 s are ignored) |

## The controller seam (`game/game_controller.gd`)

For a **human** seat the controller emits a `*_requested` signal and waits until a
panel calls the matching answer method. Bot seats are answered inside the
controller by their bot object; no request signal is emitted for them. Answering synchronously
inside the signal handler is fine.

| Request signal | Answer with | Notes |
|---|---|---|
| `placement_requested(i)` | `submit_placement(i, cell, facing) -> ""/error` | legal hexes: `m.placement_cells(i)`; `bot_placement(i)` returns a default `[cell, facing]`, or `[]` when i has no legal hex (never an illegal default) |
| `handoff_requested(i, reason)` | `handoff_done(i)` | pass-the-device cover before `"plan"` / `"choice"`; only when 2+ humans (`needs_handoff()`) |
| `plan_requested(i)` | `submit_plan(i, [id, id, id]) -> ""/error` | `""` = drift. The hand (`m.players[i].hand`) is private: show it only while this request is open |
| `choice_requested(i, choice)` | `submit_choice(i, answer) -> ""/error` | `choice` = `m.choice_for(i)` (holds private `seen`). Re-emitted for a Spy's second step (`stage == "swap"`) |
| `choice_requested(i, choice)` with `choice.answered == true` | `choice_acknowledged(i)` | a Spy look that completed the choice (no swap possible, e.g. Spy in tick 2): show `choice.seen` until the player acknowledges. The request stays open, so the next handoff waits for it |
| `playback_requested(events)` | `playback_done()` | events are already **public** (`private_to` removed). Skipped if nothing is connected |
| `shopping_requested(i)` | `buy(i, row) -> ""/error` (any number of times), then `finish_shopping(i)` | `buy` emits `state_changed` |

Other signals:

| Signal | When |
|---|---|
| `waiting_changed(kind, i)` | the request now open: `"placement" "handoff" "plan" "choice" "playback" "shopping"`, or `""` (nobody) |
| `request_closed(kind, i)` | a request was answered: panels hide on this (and must drop private info) |
| `state_changed` | anything in the match may have changed: redraw HUD / board. **Not** emitted between `resolve_turn()` / `end_turn()` and the end of the playback of their events |
| `playback_shown(event)` | the playback has just shown this public `damage` or `sink` (the playback calls `controller.report_shown(e)`) |
| `events_logged(events)` | public events for logs, after their playback: everything played back plus history-only ones (`place`, `buy`, `market_reshuffle`, `market_refill` (v0.25 clean-up), turn-limit `game_over`) |
| `turn_started(turn)` | after `m.start_turn()` |
| `game_over(winners)` | the loop ended (`m.is_over()`) |
| `game_aborted(message)` | the loop cannot go on (a player has no legal placement hex): `finished` is true, `aborted` holds the message, `push_error` was called; the HUD shows "Game stopped: ..." |

Readable state: `controller.m` (the Match: **read only**, never call its mutators from a
panel), `seats` (one of `SEAT_KINDS` per player), `seat_kind(i)`, `seat_label(kind)`
("Human", "Hard bot"), `is_human(i)`, `player_name(i)` ("Blue (Hard bot)"),
`thinking` / `is_thinking(i)`, `waiting_kind`, `waiting_player`, `finished`,
`aborted`, and `playback_view`.

### Seat kinds and bots (M3 U1)

`config.seats` holds one of `SEAT_KINDS = ["human", "easy", "normal", "hard",
"random"]` per player. `setup()` normalizes it (`normalize_seats()`): the legacy
`"bot"` and unknown values read as `"normal"`, missing seats are Normal bots,
and the normalized list is written back to `config.seats` so Rematch keeps the
kinds. Each bot seat gets one bot object, `Bots.make(kind, bot_seed(seed, i))`
with `bot_seed = match_seed * 31 + i` (`scripts/ai/bots.gd`, owned by
ai-opponent); it places, plans, answers choices and shops for that seat.

**Thinking without freezing.** Every bot decision is a `game/bot_job.gd`
(`BotJob`): the controller clones the match on the main thread
(`m.clone()`, without history: bots read public state, not the log), the bot works on the clone, and the controller applies the
result to the real match on the main thread (`submit_plan`, `answer_choice`,
`place_ship`; for shopping the rows the bot bought on the clone are bought
again on the real match, which gives the same cards). Only the controller
mutates the match, and nothing reads the clone while the bot works, so panels
may keep reading `controller.m` at any time.

- In the scene tree (and `threaded_bots`, config key, default true) jobs run
  on the `WorkerThreadPool`; `_process` polls them. Outside the tree (the unit
  tests) they run synchronously, unless `force_threads` is set (tests then
  pump `poll_jobs()`).
- Planning: all bots start at once on clones taken at the start of the
  planning phase, before anybody submits, and humans plan meanwhile; plans are
  submitted in seat order. So threaded and synchronous games are identical
  (same `m.actions`), whatever the timing.
- Choices, shopping and placement: one job at a time, in the match's order.
- `thinking_changed(player, on)` and `thinking` (player -> true): the HUD
  shows an animated "Thinking..." chip on the strip (and "Blue, Green
  thinking..." in the phase line when nobody else is asked).
- Leaving mid-think (Menu, Rematch): on exit the controller collects
  finished tasks and hands running ones to `BotJob.adopt()`: the session's
  `BotJobReaper` node under the tree root (added by `start()`) collects them
  on later frames, so the main thread never waits. The abandoned turn loop
  never resumes. Quitting (window close, `quit()` while the tree is torn
  down), or no tree: the tasks are waited for at once, so no task outlives
  the scripts.

**No spoilers during playback.** `controller.playback_view` is the public view
(`m.player_view(-1)`) taken **before** the events being played; it is set while a
playback segment is pending or playing and `{}` otherwise. Any panel that shows
hull, status, coin or sunk state must draw `playback_view` while it is set and
apply `playback_shown` events as they arrive (the HUD does: hulls tick down as
each hit lands). The match itself is already resolved at that point.

Turn loop: placement (manual: one request per human, in `m.placement_order()`) →
`start_turn` → plans (every bot starts thinking; humans plan in seat order, each
behind a handoff; then the bots' plans are submitted in seat order) → `resolve_turn`
→ playback → while `is_choosing()`: choices (handoff + request per human, plus the
Spy result acknowledgement) → `resolve_turn` → playback … → market
(`current_shopper()` order) → `end_turn` (nothing to animate; its history-only
events are logged) → repeat.

Privacy: only public events (`m.events_for(-1, events)`, through the thin
wrapper `EventFilter.public(m, events)`) reach playback and the log. A panel may
show private data (hand, plan, `choice.seen`, the plan preview) only between the
handoff for player i and `request_closed(kind, i)`.

## Private panels: planning, placement, choices, handoff (U2)

All four are built in code (their `.tscn` is a full-rect Control with the script).
Shared widgets: `planning/card_slot.gd` (`CardSlot`: a card place with drag and
drop, click, hover; its empty text, e.g. "Drift (Straight 1) drag a card here",
is hidden and cleared whenever it holds a card) and `planning/button_style.gd`.

**Planning** (`planning/planning_panel.gd`, bottom tray). Hand on the left, tick
slots 1-3 on the right. Drag hand -> slot (the card already there returns to
hand), slot -> slot (swap), slot -> hand (unplan). Click fallback: click an empty
slot to target it, click a hand card to fill the target (or the first empty
slot), click / right-click a planned card to take it back. Hover shows the card
large. "Lock in" asks to confirm if a slot is empty (drift Straight 1); the
`submit_plan` error, if any, is shown in red. "Hide cards" folds the tray.
"Your deck (N)" opens a card browser with the deck's contents **sorted by card
name** (`player_view(i).me.deck_cards`, never draw order); "Your discard (N)"
shows the whole discard pile in order (`me.discard`, top card last and
outlined). Other players' discards (all public since rules v0.24) open from the
HUD (see "Discard browser" below). Both read
only `m.player_view(player)`, open only while that player's plan request is
open (`toggle_pile()` refuses otherwise), and are closed and freed on
`request_closed("plan")` and when the tray is folded. Readable for tests:
`pile_shown` (`""` / `"deck"` / `"discard"`), `pile_cards`.

**Placement** (`placement/placement_panel.gd`, bottom-right box). Legal hexes
highlighted; hovering one shows the ghost; left-click picks it. Facing: Q / E,
mouse wheel over a legal hex (elsewhere the wheel still zooms), or the six-way
compass (`placement/facing_picker.gd`). Confirm / Enter places; Auto-place
uses `controller.bot_placement(i)`.

**Choices** (`choice/choice_panel.gd`, bottom box). Spy: pick a living enemy
(buttons or click their ship), Look; with a swap possible the second request
shows their card (or "Drift") and your two later orders: "Swap them" (or drag
one onto the other) then Confirm, or "Keep order". Spy in tick 2 (nothing to
swap): the controller's acknowledgement request (`answered == true`) shows the
card seen and a separate "Got it" button (Confirm is hidden) that calls
`choice_acknowledged` via `acknowledge_result()`; it ignores clicks for
`hold_seconds` (0.6 s, like the handoff cover) after the result appears.
The "plan after this answer" sent to the preview comes from
`m.plan_after_answer(i, answer)`. On close every card node is freed and the
title, status, big card and selections are cleared. Change Orders: drag a hand card
onto a later slot (or click card, then slot), Confirm. Refit: click a hand card,
Confirm. Decline is always there (not on the Spy result).

**Handoff** (`handoff/handoff_screen.gd`). Opaque full-screen "Pass the device
to <colour>", click anywhere or the button. Clicks in the first 0.6 s are
ignored (a double-click on "Lock in" can't skip it). It also hides on
`request_closed("handoff", i)`, so calling `controller.handoff_done(i)` from
elsewhere (tests, a future auto-skip) takes the cover down too. Shows no private
data; the planning and choice panels free their card nodes and drop their data on
`request_closed`, and the plan preview is cleared, before the next handoff is
requested.

### Plan preview hooks

| Node | Signal | When |
|---|---|---|
| `UI/Root/PlanningPanel` | `plan_changed(player, plan)` | every slot change, and once on open (`["", "", ""]`) |
| `UI/Root/PlanningPanel` | `plan_closed(player)` | the panel closed (`request_closed("plan")`) |
| `UI/Root/ChoicePanel` | `plan_changed(player, plan)` | Spy / Change Orders: the plan as it would be after the answer being built |
| `UI/Root/ChoicePanel` | `plan_closed(player)` | the choice closed |

`plan` is a copy of the 3 slots (`""` = drift), ready for `m.preview_plan(player, plan)`
(while choosing it only previews ticks after the paused one). `PlanningPanel.current_plan()`
returns the same (`[]` when closed). Both are private to `player`.

## Plan preview (`board/plan_preview.gd`, U3)

`PlanPreview` (under `Panels`) connects to `plan_changed` / `plan_closed` of every
node under `UI/Root` that has them and draws into `board_view.overlay_root`,
using **only** `controller.m.preview_plan(player, plan)` (docs/ARCHITECTURE.md,
"Plan preview"): per tick a colour-coded path (1 gold, 2 cyan, 3 pink) with an
arrow, a ghost ship at `end_pos` / `facing_after` with a numbered badge, a dashed
blue hop for a current push, red fire-arc hexes (outlined in the tick colour)
for ticks that fire, orange boarding reach and the hex where a mine would drop,
a red outline on an island / edge stop hex, "-N reef / mine / island stop / edge
stop" labels from `hazards`, orange dots on Head of Steam hexes and "+N steam" /
"steam lost" (the steam hexes are exactly the preview's `steam_cells`). Line widths and text grow when zoomed out (`view_scale()`).
It is a solo preview: other ships are ignored.

It draws only while the controller waits for that player's `plan` or `choice`,
and clears on `plan_closed`, on every `request_closed`, on `handoff_requested`
and on any `waiting_changed` to another request or player. Readable for tests:
`is_showing()`, `player`, `plan`, `entries`, `describe(entry)`.

## Playback (`playback/playback_player.gd`, U4)

Animates each public segment tick by tick (reveal pop-ups, moves along `path`
with `pushed` current hops, collisions, mines, arcs, shots, steals, `-N` damage,
"Changed orders: slot N" from `replan_slot`,
"Scrapped a card" from the public `scrapped` event (never the card), a blue
shake + "Current: island / edge" from `move.push_blocked`, sinks, banners),
then calls `board_view.sync()` and `controller.playback_done()`.
Bar at the bottom while playing: speed, "Pause each tick", Continue, Skip turn.
Settings are static (`PlaybackPlayer.speed`, `PlaybackPlayer.step_mode`) and set
from the setup menu. "Pause each tick" only waits while a human seat's Flagship
is still afloat (bot-only tables never block). While it plays, the board's hover
label describes ships and mines from the state being animated (`hover_state()`),
never the already resolved match.

## HUD (`hud/`, U6)

`hud.gd` reads the match **only** through `m.player_view(-1)` (or the controller's
`playback_view`, itself a `player_view(-1)`), so no hand, plan or deck order can
leak onto the shared screen. Top-left: turn, phase, Menu, one `player_strip.gd`
per player (seat kind "Human" / "Hard bot", hull pips, coin and card counts,
status chips, First Buyer, activity or an animated "Thinking..." while its bot
thinks, which slots hold a card). Top-right: `event_log.gd` (public events incl.
`replan_slot` "Red changed orders: slot 3", `scrapped` "Red scrapped a card"). Unknown event types are skipped. Under the phase line: "Cards scrapped (Refit): N"
(`scrapped_count`) once any card was scrapped.
`end_screen.gd`: results, Rematch, Main menu, and a "Discard (N)" button per player.

## Discard browser (`hud/discard_browser.gd`, scene `scenes/game/discard_browser.tscn`)

Rules v0.24: every player's discard pile is public and face up; anyone may look
through anyone's discard at any time. Opened by clicking "Discard N" in a HUD
player strip, a player's "Discard (N)" on the end screen, or the shopper's pile
in the market drawer (all emit `discard_requested(i)`; the browser's `setup()`
connects every sibling under `UI/Root` that has that signal). A modal with a tab
per player ("Red (7)"), the cards top first (outlined, captioned "Top") down to
the bottom card, hover to zoom; Esc / Close / click outside closes it, and it
closes when a handoff cover goes up. Works in every phase and on the end screen.
Reads only `player_view(viewer)["players"][j]["discard"]`, where the viewer is the
human being served now (planning / choosing / shopping / placing seat, or the
only human), else -1; during playback it reads `controller.playback_view` (the
view from before the events) so steals aren't spoiled. Never reads hands, decks
or deck order. Readable for tests: `shown_player`, `shown_cards` (bottom to
top), `shown_viewer`, `drawn_ids()` (top first). It sits after `MarketPanel` and
before `HandoffScreen` in `UI/Root`.

## Market (`market/market_panel.gd`, U5)

Bottom drawer while a human shops (M folds it), "Market (M)" tab to browse at any
time, market discard browser (Esc closes), toasts for bot purchases and
reshuffles. Answers with `buy` / `finish_shopping`. Whether a row card can be
bought (enabled or dimmed) and the reason shown come from `m.buy_error(i, row)`.

## Board view and camera (`board/`)

`board_view.gd`: `setup(m)`, `sync()` (snap tokens and mines to the match),
`sync_mines()`, `set_mines_visible(on)` / `mines_visible()` (the playback hides
the match's mine tokens while it animates its own), `ship_sprite(i)`,
`cell_to_world(c)` / `world_to_cell(p)` (`Hex.to_pixel(c, 112)`),
`set_highlight(cells, color)` / `clear_highlight()`, `set_ghost(i, cell, facing)` /
`clear_ghost()`, `describe_cell(c)`, `show_hover_label`, `hover_state` (a
Callable; when it returns a non-empty `{"ships", "mines"}` the hover label uses
it instead of the match: the playback sets it so hovering can't spoil a turn), `overlay_root` (Node2D
overlays: above the board, below the tokens; use `z_index` to draw above them),
`camera`. Signals: `cell_hovered(cell, valid)`, `cell_clicked(cell, button)` (not
emitted when the mouse is over a GUI control).

`board_camera.gd`: `fit_to(size)`, `reset_view()`, `input_enabled`.
**View insets:** a panel covering the bottom of the screen calls
`camera.set_view_inset(key, bottom_px)` while open and `clear_view_inset(key)` on
close (the planning tray uses `"planning"`, the choice box `"choice"`, both
updated when they resize or fold). The fitted view frames the whole board above
the largest inset; if the player has not panned or zoomed, the camera refits at
once.

## Shared helpers (`common/`)

- `card_view.gd`: `CardView.make(id, width)` (TextureRect with the card art),
  `CardView.texture_for(id)` (cached), `CardView.back_texture()`.
- `ui_theme.gd`: `UiTheme.get_theme()`, `UiTheme.panel()`, `UiTheme.seat_color(board, "Red")`.
- `scene_router.gd`: scene switching.
- `game/event_filter.gd`: `EventFilter.public(m, events)` / `for_viewer(m, events, i)`,
  thin wrappers over `m.events_for()` (the one privacy filter, in the core).

## Tests

`godot/tests/unit/test_ui_bots.gd`: seat kinds (legacy `"bot"`), one
`Bots.make()` bot per seat with deterministic seeds, all-bot games that
finish, replay and repeat, threaded thinking (pumped by hand) giving the same
actions as synchronous thinking with bots planning in parallel, the HUD kind
label and Thinking chip, and freeing the controller mid-think.

`godot/tests/unit/test_ui_flow.gd` (run with the rest: `-s res://tests/run_tests.gd -- test_ui`)
drives `GameController` with the real HUD, planning, choice, market and handoff
panels and the plan preview, outside the scene tree (a stub board view). It
checks the request order (handoff, plan, Spy look / swap / result and its
acknowledgement), that panels drop private data on close, that no event with
`private_to` reaches `events_logged` / `playback_requested`, the HUD's
pre-playback hulls, game over in tick 2, the placement abort, the deck /
discard browser, and full hot-seat games (2, 3 and 6 seats, mixed and
all-human) to game over with a replay check. The placement abort test prints
one expected `push_error`.
