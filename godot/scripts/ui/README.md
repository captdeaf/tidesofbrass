# UI layer (`godot/scripts/ui/`)

The hot-seat game shell (M2 task U1). The UI never computes rules. It drives
the `Match` through `GameController` and draws what the match and its events say.

## Scenes

| Scene | Script | What |
|---|---|---|
| `scenes/menu.tscn` (main scene) | `menu/setup_menu.gd` | Setup: players, map, turn limit, manual placement, seed, Human/Bot per seat |
| `scenes/game.tscn` | `game/game_scene.gd` | The game: controller, board view, panels |
| `scenes/debug_viewer.tscn` | `debug/debug_viewer.gd` | Old bot-vs-bot viewer (Space: turn, R: new match, Esc: menu). Shows private info, debug only |

`common/scene_router.gd` switches between them (`goto_menu`, `goto_game(tree, config)`, `goto_debug`).

`game.tscn` layout:

```
Game (game_scene.gd)
  GameController (game/game_controller.gd)   owns the Match, runs the turn loop
  BoardView (board/board_view.gd)            board PNG, tokens, mines, hover, highlights
    BoardCamera (board/board_camera.gd)      pan / zoom / reset
  Panels (Node)
    Playback      scenes/game/playback.tscn          -> playback/playback_player.gd
  UI (CanvasLayer, layer 2) / Root (Control, full rect, mouse ignore)
    Hud           scenes/game/hud.tscn               -> hud/hud.gd
    PlacementPanel scenes/game/placement_panel.tscn  -> placement/placement_panel.gd
    PlanningPanel scenes/game/planning_panel.tscn    -> planning/planning_panel.gd
    ChoicePanel   scenes/game/choice_panel.tscn      -> choice/choice_panel.gd
    MarketPanel   scenes/game/market_panel.tscn      -> market/market_panel.gd
    HandoffScreen scenes/game/handoff_screen.tscn    -> handoff/handoff_screen.gd
```

`game_scene.gd` calls `setup(controller, board_view)` on **every child of `Panels`
and `UI/Root` that has a `setup` method**, in tree order, and then starts the
controller (deferred). To replace a panel, replace its `.tscn` and script. To add one,
instance it under `UI/Root` (or `Panels` for non-visual nodes). Nothing else needs
changing. Children later in `UI/Root` draw on top (the handoff cover is last).

## The controller seam (`game/game_controller.gd`)

For a **human** seat the controller emits a `*_requested` signal and waits until a
panel calls the matching answer method. Bot seats are answered inside the
controller with `RandomBot`; no signal is emitted for them. Answering synchronously
inside the signal handler is fine.

| Request signal | Answer with | Notes |
|---|---|---|
| `placement_requested(i)` | `submit_placement(i, cell, facing) -> ""/error` | legal hexes: `m.placement_cells(i)`; `bot_placement(i)` returns a default `[cell, facing]` |
| `handoff_requested(i, reason)` | `handoff_done(i)` | pass-the-device cover before `"plan"` / `"choice"`; only when 2+ humans (`needs_handoff()`) |
| `plan_requested(i)` | `submit_plan(i, [id, id, id]) -> ""/error` | `""` = drift. The hand (`m.players[i].hand`) is private: show it only while this request is open |
| `choice_requested(i, choice)` | `submit_choice(i, answer) -> ""/error` | `choice` = `m.choice_for(i)` (holds private `seen`). Re-emitted for a Spy's second step (`stage == "swap"`) |
| `playback_requested(events)` | `playback_done()` | events are already **public** (`private_to` removed). Skipped if nothing is connected |
| `shopping_requested(i)` | `buy(i, row) -> ""/error` (any number of times), then `finish_shopping(i)` | `buy` emits `state_changed` |

Other signals:

| Signal | When |
|---|---|
| `waiting_changed(kind, i)` | the request now open: `"placement" "handoff" "plan" "choice" "playback" "shopping"`, or `""` (nobody) |
| `request_closed(kind, i)` | a request was answered: panels hide on this (and must drop private info) |
| `state_changed` | anything in the match may have changed: redraw HUD / board |
| `events_logged(events)` | public events for logs: everything played back plus history-only ones (`place`, `buy`, `market_reshuffle`, turn-limit `game_over`) |
| `turn_started(turn)` | after `m.start_turn()` |
| `game_over(winners)` | the loop ended (`m.is_over()`) |

Readable state: `controller.m` (the Match: **read only**, never call its mutators from a
panel), `seats` (`"human"` / `"bot"`), `is_human(i)`, `player_name(i)`,
`waiting_kind`, `waiting_player`, `finished`.

Turn loop: placement (manual: one request per human, in `m.placement_order()`) →
`start_turn` → plans (humans in seat order, each behind a handoff) → `resolve_turn`
→ playback → while `is_choosing()`: choices (handoff + request per human) →
`resolve_turn` → playback … → market (`current_shopper()` order) → `end_turn` → repeat.

Privacy: only `EventFilter.public()` events reach playback and the log. A panel may
show private data (hand, plan, `choice.seen`) only between the handoff for player i
and `request_closed(kind, i)`. When the core's `m.events_for(i, events)` /
`m.player_view(i)` land, switch `game/event_filter.gd` to use them.

## Private panels (U2): planning, placement, choices, handoff

All four are built in code (their `.tscn` is a full-rect Control with the script).
Shared widgets: `planning/card_slot.gd` (`CardSlot`: a card place with drag and
drop, click, hover; used by planning and choice panels) and
`planning/button_style.gd` (button looks).

**Planning** (`planning/planning_panel.gd`, bottom tray). Hand on the left, tick
slots 1-3 on the right. Drag hand -> slot (the card already there returns to
hand), slot -> slot (swap), slot -> hand (unplan). Click fallback: click an empty
slot to target it, click a hand card to fill the target (or the first empty
slot), click / right-click a planned card to take it back. Hover shows the card
large. "Lock in" asks to confirm if a slot is empty (drift Straight 1); the
`submit_plan` error, if any, is shown in red. "Hide cards" folds the tray.

Plan preview hook (for U3):

| Node | Signal | When |
|---|---|---|
| `UI/Root/PlanningPanel` | `plan_changed(player, plan)` | every slot change, and once on open (`["", "", ""]`) |
| `UI/Root/PlanningPanel` | `plan_closed(player)` | the panel closed (`request_closed("plan")`): clear the preview |
| `UI/Root/ChoicePanel` | `plan_changed(player, plan)` | Change Orders / Spy swap: the plan as it would be after the answer being built |
| `UI/Root/ChoicePanel` | `plan_closed(player)` | the choice closed |

`plan` is a copy of the 3 slots (`""` = drift), ready for `m.preview_plan(player, plan)`
(while choosing it only previews ticks after the paused one). `PlanningPanel.current_plan()`
returns the same (`[]` when closed). Both are private to `player`: only draw them
while that panel is open.

**Placement** (`placement/placement_panel.gd`, bottom-right box). Legal hexes
highlighted; hovering one shows the ghost; left-click picks it. Facing: Q / E,
mouse wheel over a legal hex (elsewhere the wheel still zooms), or the six-way
compass (`placement/facing_picker.gd`). Confirm / Enter places; Auto-place
uses `controller.bot_placement(i)`.

**Choices** (`choice/choice_panel.gd`, bottom box). Spy: pick a living enemy
(buttons or click their ship), Look; with a swap possible the second request
shows their card (or "Drift") and your two later orders: "Swap them" (or drag
one onto the other) then Confirm, or "Keep order". Change Orders: drag a hand
card onto a later slot (or click card, then slot), Confirm. Refit: click a hand
card, Confirm. Decline is always there.

Spy look that completes the choice (Spy in tick 2: nothing to swap): the card
seen only exists after the answer and the controller moves on at once, so on
`request_closed("choice", i)` the panel reads `m.choice_for(i)["seen"]` (the turn
has not resumed yet) and shows it on a cover (opaque when 2+ humans share the
screen) until "Got it". While that cover is up the panel is in the group
`handoff_blockers`; the handoff screen waits for any node of that group whose
`is_blocking()` is true to emit `unblocked` before covering the screen.

**Handoff** (`handoff/handoff_screen.gd`). Opaque full-screen "Pass the device
to <colour>", click anywhere or the button. Clicks in the first 0.6 s are
ignored (a double-click on "Lock in" can't skip it). It also hides on
`request_closed("handoff", i)`, so calling `controller.handoff_done(i)` from
elsewhere (tests, a future auto-skip) takes the cover down too. Shows no private data;
the planning and choice panels free their card nodes and drop their data on
`request_closed`, before the next handoff is requested.

## Board view (`board/board_view.gd`)

`setup(m)`, `sync()` (snap tokens and mines to the match), `sync_mines()`,
`ship_sprite(i)`, `cell_to_world(c)` / `world_to_cell(p)` (`Hex.to_pixel(c, 112)`),
`set_highlight(cells, color)` / `clear_highlight()`, `set_ghost(i, cell, facing)` /
`clear_ghost()`, `describe_cell(c)`, `show_hover_label`, `overlay_root` (add Node2D
overlays such as ghost paths and fire arcs here: above the board, below the tokens),
`camera`. Signals: `cell_hovered(cell, valid)`, `cell_clicked(cell, button)` (not
emitted when the mouse is over a GUI control).

Camera: right / middle drag or WASD / arrows pan, wheel zooms toward the cursor
(clamped), F or Home resets. `camera.input_enabled = false` freezes it.

## Shared helpers (`common/`)

- `card_view.gd`: `CardView.make(id, width)` (TextureRect with the card art),
  `CardView.texture_for(id)` (cached), `CardView.back_texture()`.
- `ui_theme.gd`: `UiTheme.get_theme()`, `UiTheme.panel()`, `UiTheme.seat_color(board, "Red")`.
- `scene_router.gd`: scene switching.

## Who owns what next (M2)

| Task | Replace / add | Keep |
|---|---|---|
| U2 planning (done) | `planning/`, `placement/`, `choice/`, `handoff/` and their scenes | answer via `submit_plan`, `submit_choice`, `handoff_done` |
| U3 preview | new overlay node(s) under `board_view.overlay_root`, driven by `plan_changed` / `plan_closed` of the planning and choice panels | `m.preview_plan()`, never re-implement movement |
| U4 playback | `playback/` and `scenes/game/playback.tscn` | call `playback_done()` when finished; end with `board_view.sync()` |
| U5 market | `market/` and its scene | `buy` / `finish_shopping` |
| U6 HUD | `hud/` and its scene (end screen included) | listen to `state_changed`, `waiting_changed`, `events_logged`, `game_over` |

