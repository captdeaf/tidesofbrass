# UI layer (`godot/scripts/ui/`)

The hot-seat game (milestone M2). The UI never computes rules. It drives the
`Match` through `GameController` and draws what the match, its events and its
helpers (`m.player_view()`, `m.preview_plan()`, `Hex.arc_cells()`) say.

## Scenes

| Scene | Script | What |
|---|---|---|
| `scenes/menu.tscn` (main scene) | `menu/setup_menu.gd` | "Tutorial" button and a once-only first-launch "New to Tides of Brass?" box (see "Tutorial"). "Settings" opens the Settings screen over the menu (see "Settings"). Applies the saved settings once per run (`Settings.apply_startup()`). Setup: players, map, turn limit, manual placement, seed, seat kind per seat (Human / Easy / Normal / Hard / Random bot; bots default to Normal; read back from `SceneRouter.last_config`, the last game started this session) |
| `scenes/game.tscn` | `game/game_scene.gd` | The game: controller, board view, panels |
| `scenes/debug_viewer.tscn` | `debug/debug_viewer.gd` | Old bot-vs-bot viewer (Space: turn, R: new match, Esc: menu). Shows private info, debug only |
| (none, run with `-s`) | `debug/layout_probe.gd` | Plays the tutorial in a SubViewport at given window sizes (optionally resizing mid-game) and reports any step card, tip, summary or market toast outside the visible rect; `ui_scale=1.5` emulates the UI scale setting; `screen=settings` checks the setup menu, its Settings screen, the in-game Menu and its Settings screen instead; `shots=DIR` saves screenshots (windowed run). Used by `tests/unit/test_ui_layout.gd` |
| `scenes/online_lobby.tscn` | `online/lobby_screen.gd` | M4: host / join an online game over direct connect, lobby view (see "Online play") |

`common/scene_router.gd` switches between them (`goto_menu`, `goto_game(tree, config)`, `goto_tutorial(tree)`, `goto_debug`). A tutorial config does not overwrite `last_config` (the menu keeps its seats).

`game.tscn` layout:

```
Game (game/game_scene.gd)
  GameController (game/game_controller.gd)     owns the Match, runs the turn loop
  BoardView (board/board_view.gd)              board PNG, tokens, mines, hover, highlights
    BoardCamera (board/board_camera.gd)        pan / zoom / reset, view insets
  Panels (Node)                                non-visual / board-space panels
    Playback      scenes/game/playback.tscn    -> playback/playback_player.gd
    PlanPreview   (node in game.tscn)          -> board/plan_preview.gd
    GameAudio     (node in game.tscn)          -> game/game_audio.gd (turn, choice, income, game over, online sounds)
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
| Planning | drag cards (or click), right-click a planned card to take it back; buttons for Clear, Lock in, Hide cards; with a big hand the hand grid scrolls (wheel) |
| Change Orders | drag a hand card onto a later slot (or click card, then slot), Confirm; or Decline |
| Playback (while it plays) | 1 / 2 / 3 = speed 1x / 2x / Instant, P = pause each tick on/off, Space = Continue (next tick), Enter = skip the rest of the turn |
| Market | M opens / folds the market drawer (browse it any time), Esc closes the market discard browser |
| Another player's cards (any time) | hover "Known N" in a player strip (top left) or the "N cards" cell on the end screen: the cards they are publicly known to own |
| Handoff cover | click anywhere or the button (clicks in the first 0.6 s are ignored) |
| Tutorial | Next / Got it on the step and tip cards, Hide tips (then "Show tutorial tips"), Skip tutorial (asks first); every normal control keeps working |

## The controller seam (`game/controller_base.gd`)

The seam is declared in `game/controller_base.gd` (signals, readable state,
shared helpers). Two controllers extend it and the panels work with either:
`game/game_controller.gd` (hot-seat, below) and `online/online_controller.gd`
(M4, see "Online play"). Panels that need a player's own plan call
`controller.own_plan_view(i)` and `controller.plan_after_answer(i, answer)`
(never `m.player_view(i).me.plan` / `m.plan_after_answer()` directly: online the
match shows sealed slots as `"?"`).

For a **human** seat the controller emits a `*_requested` signal and waits until a
panel calls the matching answer method. Bot seats are answered inside the
controller by their bot object; no request signal is emitted for them. Answering synchronously
inside the signal handler is fine.

| Request signal | Answer with | Notes |
|---|---|---|
| `placement_requested(i)` | `submit_placement(i, cell, facing) -> ""/error` | legal hexes: `m.placement_cells(i)`; `bot_placement(i)` returns a default `[cell, facing]`, or `[]` when i has no legal hex (never an illegal default) |
| `handoff_requested(i, reason)` | `handoff_done(i)` | pass-the-device cover before `"plan"` / `"choice"`; only when 2+ humans (`needs_handoff()`) |
| `plan_requested(i)` | `submit_plan(i, [id, id, id]) -> ""/error` | `""` = drift. The hand (`m.players[i].hand`) is private: show it only while this request is open |
| `choice_requested(i, choice)` | `submit_choice(i, answer) -> ""/error` | `choice` = `m.choice_for(i)`; rules v0.27: always `kind == "replan"` (Change Orders), holding the private hand (`cards`). One request per choice |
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
with `bot_seed = Bots.seat_seed(match_seed, i)` (`match_seed * 31 + i`; `scripts/ai/bots.gd`, owned by
ai-opponent); it places, plans, answers choices and shops for that seat.

**Thinking without freezing.** Every bot decision is a `game/bot_job.gd`
(`BotJob`): the controller clones the match on the main thread
(for plan, answer and placement `m.clone_for(i, rng)`: only what seat i may
know, with the market deck reshuffled, other players' face-down slots and
answers hidden and a throwaway rng seeded from match seed, turn, seat and
job number; for shopping a full `m.clone()`, since the bought rows are
replayed on the real match and must refill from the real deck order; no
history either way), the bot works on the copy, and the controller applies the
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
→ playback → while `is_choosing()`: choices (handoff + request per human)
→ `resolve_turn` → playback … → market
(`current_shopper()` order) → `end_turn` (nothing to animate; its history-only
events are logged) → repeat.

Privacy: only public events (`m.events_for(-1, events)`, through the thin
wrapper `EventFilter.public(m, events)`) reach playback and the log. A panel may
show private data (hand, plan, `choice.cards`, the plan preview) only between the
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
Rules v0.26: there is no player deck, draw or discard; every card a player owns
is in the hand (6 starters plus purchases), so the hand is a grid sized by
`_layout_hand()` (maths in `common/hand_grid.gd`): one row of full-size cards
(130 px) while they fit beside the slots, then smaller cards (down to 84 px) in
more rows, using at most 30% of the window height, then a vertical scroll bar.
The size is worked out for the whole hand, so it doesn't change while cards move
to the slots, and is redone when the window resizes. The info line reads
"Hull N   Hand N   Coin N" from `player_view(i)`. Readable for tests:
`hand_card` (card size), `hand_columns`, `viewport_override` (lay out for a given
window size). The choice panel's Change Orders hand uses the same grid.

**Hand order** (`common/hand_order.gd`, designer rule since v0.27): wherever a
hand is shown (planning grid, Change Orders hand, "Known N" tooltip, end
screen), the starters come first in starter order (cards.json /
`CardDB.starter_hand()` order: Full Ahead, Bear to Port, Bear to Starboard,
Come About Port, Come About Starboard, Heave To), then the market cards sorted
by card name, then by id (so port / starboard copies sit together). UI
ordering only: `HandOrder.sorted(ids, db)` returns a copy, match state is
never reordered. The planning panel sorts its copy of the hand once at open;
`free_hand()` keeps that order, so a card taken back from a slot returns to
its sorted place.

**Placement** (`placement/placement_panel.gd`, bottom-right box). Legal hexes
highlighted; hovering one shows the ghost; left-click picks it. Facing: Q / E,
mouse wheel over a legal hex (elsewhere the wheel still zooms), or the six-way
compass (`placement/facing_picker.gd`). Confirm / Enter places; Auto-place
uses `controller.bot_placement(i)`.

**Choices** (`choice/choice_panel.gd`, bottom box). Rules v0.27: the only
choice is Change Orders. Drag a hand card (in hand order) onto a later slot
(or click card, then slot), Confirm; Decline is always there. The "plan after
this answer" sent to the preview comes from `m.plan_after_answer(i, answer)`.
On close every card node is freed and the title, status, big card and
selections are cleared.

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
| `UI/Root/ChoicePanel` | `plan_changed(player, plan)` | Change Orders: the plan as it would be after the answer being built |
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
"Changed orders: slot N" from `replan_slot`, a blue
shake + "Current: island / edge" from `move.push_blocked`, sinks, banners),
then calls `board_view.sync()` and `controller.playback_done()`.
Bar at the bottom while playing: speed, "Pause each tick", Continue, Skip turn.
`PlaybackPlayer.speed` / `step_mode` are static live copies of Settings >
Gameplay (set at startup and from the Settings screen); the bar's buttons and
keys write back through `Settings`. "Pause each tick" only waits while a human seat's Flagship
is still afloat (bot-only tables never block). While it plays, the board's hover
label describes ships and mines from the state being animated (`hover_state()`),
never the already resolved match.

## HUD (`hud/`, U6)

`hud.gd` reads the match **only** through `m.player_view(-1)` (or the controller's
`playback_view`, itself a `player_view(-1)`), so no hand or plan can
leak onto the shared screen. Top-left: turn, phase, Menu, one `player_strip.gd`
per player (seat kind "Human" / "Hard bot", hull pips, "Coin N   Hand N" (the
public hand size), a "Known N" chip whose tooltip lists the cards that player is
publicly known to own (`known_cards`: starters + buys + steals - played market
cards, in hand order: starters first, then market cards by name),
status chips, First Buyer, activity or an animated "Thinking..." while its bot
thinks, which slots hold a card). Top-right: `event_log.gd` (public events incl.
`replan_slot` "Red changed orders: slot 3",
`steal` "Red boards Blue and takes Grapeshot": steals are public since v0.26 and
arrive in pick order, clockwise from the victim, since v0.27). Unknown event
types are skipped.
`end_screen.gd`: results, Rematch, Main menu, and each player's hand size
(hover for their known cards).
Menu (top-left) opens `game_menu.gd`, a CanvasLayer (layer 20) added to the
game node: Resume / Settings / Leave game (asks first unless the game is
over; online: `controller.leave()`). Settings shows the shared Settings
screen in place of the menu panel; Esc steps back. The game keeps running and
keeps its state underneath; keys don't reach it while the menu is open. Live
setting changes are forwarded (`hud._on_setting_changed`: playback bar,
tutorial tips).

## Market (`market/market_panel.gd`, U5)

Bottom drawer while a human shops (M folds it), "Market (M)" tab to browse at any
time, market discard browser (Esc closes), toasts for bot purchases and
reshuffles. Answers with `buy` / `finish_shopping`. Whether a row card can be
bought (enabled or dimmed) and the reason shown come from `m.buy_error(i, row)`.
Bought cards go straight to the buyer's hand (v0.26): they fly to the "<Color>'s
hand" box on the right, which shows the shopper's last buy this turn and the
public hand size.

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

## Online play (M4, `online/`)

Online play is direct connect over ENet (UDP; `scripts/net/enet_transport.gd`,
docs/ARCHITECTURE.md "Transport (ENet)"). The lobby owner hosts on a UDP port
(default 52766); the others type the host's address and port.

| Script | What |
|---|---|
| `online/online_launcher.gd` | `OnlineLauncher`: `enet_host(port)` (returns `[transport, error]`; a port in use gets a plain message), `enet_join(address, credentials)` (`"host:port"`, `"[v6]:port"`, bare host = default port), `lan_addresses()` (this PC's private IPv4 addresses, 192.168 first), `load_setting` / `save_setting` (wrappers over `Settings`, section "online": last join address, host port), `make_session(t, address)` (a NetSession that imports stored secrets on `game_started` and remembers the address joined), `close_session(s)` (a host also removes its UPnP mapping, kept polled by an `UpnpCloser` node until the router answers), scene moves (`goto_lobby`, `goto_online_game`, `leave_to_menu`; they work inside a client window too), `open_client_window(tree, address)` (a second client in its own OS window, same process, joining over real ENet) |
| `online/lobby_screen.gd` | Lobby. Start page: host form (players, map, seats Human-open / bot kinds, turn limit, placement, seed, UDP port, "Host game") and join form (address, "Join", and "Rejoin game in progress" when this PC has saved credentials for that address). Joining page: connecting / "Could not connect" (reason) / "The host refused to let you in" (reason), with Try again and Cancel. Lobby page: seats, who is connected, Start for the lobby owner, Leave; the lobby owner also sees "Players join at" (LAN addresses with the port, Copy buttons), "Try to open port (UPnP)" with its result (success adds the internet address; failure says to forward UDP <port> or use the LAN address) and "Open another client window" |
| `online/online_controller.gd` | `OnlineController`: the controller seam driven by a `NetSession`. Presentation queue (playback segments, turn starts, game over shown in order while the session moves on), requests from `s.input_needed(seat)`, Change Orders options from `s.choice_options(seat)`, secrets saved after every lock-in / answer, the rejoin record saved at the start, `kick(i)`, `leave()`, `status_text()` for the HUD. Connection to the host (ENet clients): `connection_state()` (`""` / `"lost"` / `"reconnecting"` / `"failed"`), automatic `reconnect()` attempts (`auto_reconnect_tries` = 2, `reconnect_delay_ms` = 2000), `reconnect()` for the button, `host_gone()` (the rejoin token was refused: the host's game was restarted) |
| `online/online_overlay.gd` | Added on top of the panels online: status box (phase, waiting list with lock-in state, "Your orders" = own sealed cards, Remove for the lobby owner on a disconnected or stalled player), paused screen (also "Connection to host lost" with Reconnect, the retry countdown, and why the game can't go on if the host's game is gone; while a removal is agreed: who it waits for, "Cancel removal" and "Remove <player> instead" for the lobby owner), frozen screen (D3, see "Frozen games"), fatal error screens (desync, an unattributable violation), the lobby owner's view of other clients' freeze reports, notices |
| `online/secret_store.gd` | `user://net_secrets/<session>_seat<k>.json` (session key = digest of host, seed, map and the session nonce that `stamp_session()` puts in the lobby owner's session right after `host()`; the session reaches joiners whole): `save`, `load_into`, `load_key_into` (a restarted client, before `join()`), `erase`. Rejoin records in `user://net_secrets/rejoin.json`: address -> session key, peer id, token (`save_rejoin`, `rejoin_record`, `forget_rejoin`); the token is never shown |

`game_scene.gd` goes online when its config holds `"net_session"`: it swaps the
GameController node for an OnlineController and adds the OnlineOverlay; every
other panel is the hot-seat one. No handoff covers online (one human per
machine). The HUD hides Rematch (`can_rematch`), its Menu > Leave game calls
`controller.leave()` (Settings > Clear saved online data is disabled online), and while nothing local is asked it shows
`controller.status_text()` ("Planning: waiting for Blue", "Revealing tick 2",
"Paused: ..."). `match_replaced(m)` (a rejoin rebuilt the match from the log)
makes the scene re-point the board view, the playback and the HUD log.

**Playback never blocks the session.** `events_ready` arrives about once per
tick; the controller queues it with the history size at that point and plays
the segments one by one (`playback_view` = the view from before each segment;
the playback takes its starting positions from it, since the match may be
several ticks further on). Log lines are emitted only up to what has been
played back, and a panel opens only when the queue is empty. While playing
back, the overlay hides the waiting list (it would spoil the result).

**Host bots** run inside `NetSession.poll()` on the lobby owner's machine,
synchronously (a Hard bot can freeze that window for up to ~0.8 s). Other
clients show the bot as "thinking..." while they wait for it. Moving them to a
worker thread needs a hook in `scripts/net` (netcode).

**Trying it on one PC:** menu, "Play online", set seats (e.g. Human, Human,
Normal bot), "Host game", then "Open another client window" in the lobby: the
new window joins 127.0.0.1:<port> over real ENet as peer 2. Start in the first
window. To see the connection-lost screen, run a second copy of the game
(`godot --path godot`), join 127.0.0.1:52766 from it, and close the host's
copy, or pull the network. To try a restarted client, close the joining copy
mid-game and start it again: the join form offers "Rejoin game in progress"
for the same address (credentials and sealed cards come from `user://`).

**Rejoin.** A client that joined over ENet saves a rejoin record when the game
starts: the address it typed, its transport credentials (peer id and token)
and the key of its stored secrets. A restarted client typing that address gets
"Rejoin game in progress": the lobby joins with the saved credentials, imports
the stored secrets (`SecretStore.load_key_into`) and then calls
`NetSession.join()`. If the host refuses the token (its game was restarted or
the game is over), the record is dropped and the joining page says why. The
records and secrets are erased when the game ends.

**Frozen games (designer ruling D3).** A client that catches another breaking
the protocol freezes (`NetSession.frozen()`) instead of stopping. Its overlay
shows "Game frozen: <Colour> sent an invalid move" (or "either <A> or <B>
lied" for two suspects, or "<Colour>'s sealed cards were lost"; the player
whose own cards were lost reads "your sealed cards were lost" and that the
lobby owner has to remove them), the reason in small text, and "Waiting for
the lobby owner". The lobby owner gets "Remove <Colour>" per suspect seat, the
kick progress with "Cancel removal", and the other clients' reports
(`reports()`, unverified). A lobby owner that is not frozen itself sees those
reports in the status box with Remove buttons. Open panels stay open under the
screen; the freeze lifts on `frozen_changed(false, ...)` with a notice. Only a
true desync (or an unattributable failure) still ends the game on the error
screen.

**Connection lost.** On `connection_lost` the client's overlay shows
"Connection to host lost"; the controller retries twice on its own, then waits
for the Reconnect button (`t.reconnect()`, same transport and session). A host
that has closed or crashed can't be replaced: peer ids and tokens live only in
its memory, so the overlay explains that the game can't continue and offers
Leave.

## Tutorial (M5 T1, `tutorial/`)

A guided first game: Red (the player) against Blue on **map1, seed 1**,
manual placement, no turn limit. `SceneRouter.goto_tutorial(tree)` starts it
with `TutorialScript.config()` (`"tutorial": true`); `game_scene.gd` then adds
the `TutorialDirector` node under `UI/Root` just before `HandoffScreen` and
turns Rematch off. Everything else is the normal hot-seat game.

| Script | What |
|---|---|
| `tutorial/tutorial_script.gd` | The fixed game: config, card ids, the recommended placement, and per turn 1-3 the public start positions, Red's recommended plan / buys / Change Orders answer and Blue's scripted plan / buys. `positions_match(view, turn)` (public positions only) |
| `tutorial/tutorial_opponent.gd` | Blue's bot object (normal bot API, run by the controller like any bot seat, on `clone_for` copies, results applied with `submit_plan` / `buy` / `place_ship`, so the game stays replayable). Plays the script while `positions_match` holds at the start of each scripted turn; the first mismatch (or Skip tutorial, `drop_script()`) drops it for good: from then on it is an Easy bot |
| `tutorial/tutorial_steps.gd` | **The step cards, as data** (format below). Edit the text here |
| `tutorial/tutorial_director.gd` | Evaluates the steps and draws the overlay on its own CanvasLayer (4): step card at the left under the HUD strips (Next, Hide tips, Skip tutorial with a confirm), tip card under it (or at the right, under the log, when the bottom panel leaves no room), a pulsing outline around the target (arrow only on small targets), "Show tutorial tips" while hidden, and the end summary (Setup menu, Tutorial again, Results). Sets "Pause each tick" on for turns 1-3 and restores the player's setting afterwards (or on Skip / exit) |
| `tutorial/tutorial_prefs.gd` | Wrappers over `Settings`: `offered` (first-launch box shown), `finished` (section "tutorial"), `tips_shown()` / `set_tips_shown()` (gameplay/tutorial_tips: the director starts with tips hidden when off; Hide tips / Show tutorial tips write it). Tests set `Settings.path` |

**Why map1 / seed 1** (found by simulating every plan pair, scratch scripts):
the starting market row is Heavy Broadside, Opening Salvo Starboard, Opening
Salvo Port, Change Orders, Hard to Starboard (a cheap gun for each side and
Change Orders); each home edge has a trade buoy two moves in (turn 1 earns
5 coin); on the recommended route a current pushes Red into range in turn 2,
both broadsides land in turn 2, Blue runs into the centre island in turn 3,
the ships collide in turn 3 tick 3, and Blue ends turn 3 on 6 hull
(catch-up coin). Turn 4 on, Blue is an Easy bot.

**No hidden info.** The director reads only the controller's waiting state
and signals, public events (`events_logged`), the public view
(`m.player_view(-1)`, or `controller.playback_view` during playback, so
nothing is spoiled), the human's own hand / plan / choice and
`m.preview_plan(human, own plan)`. It never reads Blue's hand or plan: the
"on script" test uses public positions, and step text never depends on
Blue's face-down cards (`test_ui_tutorial_shows_no_hidden_info`).

### Step format (`tutorial_steps.gd`)

`STEPS` is an Array of Dictionaries, in order:

| Field | Meaning |
|---|---|
| `id` | unique name (tests and `step_shown` conditions use it) |
| `track` | `"main"` (default): shown one after another in file order. `"tip"`: shown once, whenever its `when` first holds, one tip at a time in the tip card ("Got it"); a tip still showing a turn after it came up expires |
| `turn` | (main) the turn the step belongs to: once the game is past that turn the step is skipped |
| `title`, `text` | what the card says. Placeholders: `{coin}`, `{hull}` (the player's), `{opp_hull}` (Blue's), all public |
| `when` | conditions (all must hold) for the step to show. A shown step whose `when` stops holding **expires** (e.g. the planning it was about was locked in) |
| `if` | (main) checked once, the moment `when` first holds: false -> the step is skipped. Used for variants: the scripted advice uses `["on_script"]`, the general advice `["not", ["step_shown", "<scripted step>"]]` |
| `done` | `"next"` (a Next button) or conditions (all must hold) that finish the step |
| `unless` | (tip) if these hold the tip is "covered" and never shown (e.g. the main track already taught it) |
| `target` | what to outline (below); `"a|b"` = the first one showing; `""` = none |
| `variant` | `"off"` marks general advice shown only when the player left the script (tests) |

A main step that is not showing yet is also skipped as soon as a **later**
main step's `when` holds (its moment has passed), and once the game is over
everything but the game-over steps is skipped. So no step can wait forever:
every step ends as `done`, `expired` or `skipped` (`director.status`,
`director.trail`).

Conditions (`["name", args...]`):

| Condition | True when |
|---|---|
| `["waiting", kind]` | the controller waits for the player's `placement` / `plan` / `choice` / `shopping` (or any `playback`) |
| `["turn", n]`, `["turn_min", n]` | the match turn is n / at least n (0 while placing) |
| `["phase", "PLANNING"]` | public phase name |
| `["on_script"]` | this turn started with both ships where the script says (public), the player holds the cards the turn's advice needs, and Blue still follows the script |
| `["slot", t, id]` | the open planning tray has card `id` in tick slot t (0-based) |
| `["cell_chosen"]`, `["placed"]` | a placement hex is picked / the player has placed |
| `["locked"]`, `["shopped"]`, `["choice_done"]` | the player locked in / finished shopping / answered Change Orders this turn |
| `["bought", id]`, `["bought_any"]` | the player bought card `id` / anything this turn |
| `["coin_min", n]`, `["in_row", id]` | the player has at least n coin / `id` is in the market row |
| `["has_choice_card", id]` | the player's open Change Orders choice can use `id` |
| `["seen", flag]` | a public event so far: `pushed`, `collision`, `terrain` (damage no shot, collision or mine explains, or a blocked push), `mine`, `steal`, `my_hit`, `hit_me` |
| `["preview", kind]` | while planning, the player's plan preview has a `push`, a `hazard` or `fires` |
| `["hull_le", n]` | a Flagship afloat has n hull or less (public) |
| `["game_over"]` | the game ended (after its playback) |
| `["step_shown", id]` | step id has been shown |
| `["not", c]`, `["any", c1, c2, ...]`, `["never"]` | logic |

Targets: `planning.hand`, `planning.slots`, `planning.slot:<t>`,
`planning.card:<id>`, `planning.lock`, `placement.compass`,
`placement.confirm`, `market.card:<id>`, `market.row`, `market.done`,
`market.order`, `market.shopper`, `market.discard`, `choice.card:<id>`,
`choice.confirm`, `hud.players`, `playback.bar`, `board.cell:<q>,<r>` (a hex
outline on the board). A target that is not showing is simply not outlined.

The step list (main track): welcome, place_hex, place_facing (placement);
hand, slots, drag_full_ahead, ghost, fill_turn1 / plan_free_1, lock_1,
playback, coin, first_buyer, buy_salvos / buy_free_1, done_shopping_1
(turn 1); arc, arc_rule, fill_turn2 / arc_free, lock_2, watch_fire, hull,
buy_change_orders, done_shopping_2 (turn 2); plan_change_orders /
plan_free_3, choice (turn 3); on_your_own (turn 4+); end (summary). Tips:
currents, islands / reefs / edge, collision, catch-up coin, Change Orders
(if not met in turn 3), boarding, mines.

## Settings (M5)

`common/settings.gd` is the one store for player settings, `user://settings.cfg`
(ConfigFile). Sections: `display` (window_mode windowed / fullscreen /
borderless, window_size preset, vsync, ui_scale 75-150), `gameplay`
(playback_speed normal / fast / instant, pause_each_tick, tutorial_tips,
confirm_lock_in), `audio` (master / music / sfx 0-100, mute), `online`
(host_port, last_address), `tutorial` (offered, finished). Read and write only
through `Settings.get_value` / `set_value` (or the TutorialPrefs /
OnlineLauncher wrappers). The first run migrates `user://tutorial.cfg` and
`user://online_settings.cfg` into it and removes them.
Apply: `apply_display(window)` (mode, size, VSync, `content_scale_factor` =
UI scale on top of the canvas_items stretch), `apply_audio()` (bus dB from
percent, 0 % = -80 dB; mute = Master bus mute; buses Master / Music / SFX from
`scenes/default_bus_layout.tres`, `ensure_buses()` adds missing ones),
`apply_gameplay()` (PlaybackPlayer statics). `apply_startup(tree)` runs once,
from the setup menu.
Script runs (`-s`: tests, probe, sim) never use the player's file: with the
default path they use `user://settings_script_run.cfg` (emptied on first use),
skip migration and skip `apply_startup`. `godot --path godot --
settings_file=PATH` runs the game on another file.

`settings/settings_screen.gd`: the screen (menu overlay, or inside the in-game
menu). Two columns: Display, Gameplay | Audio, Online; "Reset to defaults"
(only the on-screen settings; tutorial flags and the last address stay) and
Back / Esc. Each change is saved and applied at once (`change_setting(key,
value)`, signal `setting_changed`). "Clear saved online data" asks, then
`SecretStore.clear_all()` (all of `user://net_secrets`); disabled during an
online game (`online_game`). Controls are in `controls["section/key"]`.
Confirm lock-in: the planning panel asks "Lock in these orders?" even with
all three ticks planned.

## Sound effects (M5)

`common/sfx.gd` plays the generated cues of `assets/audio/sfx/manifest.json`
(see `tools/audio_gen/README.md`; no music). Static API, no autoload:
`Sfx.play(cue, {delay, volume_db, pitch})`, `Sfx.begin_tick()`,
`Sfx.cancel_pending()`, `Sfx.install(tree)`. `install()` (called by the setup
menu, the game scene and the lobby; idempotent) adds a pool of 14
AudioStreamPlayers on the **SFX** bus under the tree root and hooks
`SceneTree.node_added`, so every BaseButton clicks (`ui_click`) and hovers
(`ui_hover`, throttled, enabled buttons only). Per button:
`set_meta("sfx_click", "")` silences the click (or names another cue),
`set_meta("sfx_hover", false)` the hover. Multi-file cues pick a file at
random and combat cues get +-3 % pitch, from Sfx's own RandomNumberGenerator
(cosmetic; never `Match.rng`). Voice caps per cue (`Sfx.LIMITS`: max voices
per tick or per short window, the n-th voice STAGGER * n later), so six
cannons in one tick are three staggered booms. Silent and error-free headless,
with the Dummy driver, in script runs, and for unknown cues. Tests set
`Sfx.record = true`: `play()` appends to `Sfx.recorded` instead.

Where each cue is requested (sounds follow what the player sees):

| Cue | Trigger |
|---|---|
| `move_sail` | playback: once per tick when a ship moves under its own steam |
| `turn_creak` | playback: a ship turns (once per ship, at most 2 per tick) |
| `reef_scrape` | playback: a ship's path (or current push) enters a reef hex |
| `current_push` | playback: once per tick with any current push (done, blocked by a ship, or into an island / the edge) |
| `island_scrape` | playback: `move.push_blocked` is "island" or "edge" |
| `collision` / `ram` | playback: a `collision` event, `ram` when a ship in it revealed a "ram" card this tick |
| `mine_explode` | playback: `mine_hit`, as the ship reaches the mine |
| `mine_drop` | playback: `mine_placed` |
| `cannon_fire` / `cannon_heavy` | playback: a revealed "fire" card as its arcs flash (Heavy Broadside: `cannon_heavy`) |
| `shot_miss_splash` | playback: a fire card with no `hit` from that ship this tick; a broadside `hit` whose target took no damage (blocked) |
| `shot_hit` | playback: a broadside `hit` lands on a ship that took damage this tick |
| `smoke` | playback: Smoke Screen revealed |
| `boarding` / `steal` | playback: a boarding `hit` lands / a `steal` card flies |
| `sink` | playback: `sink` |
| `turn_start` | GameAudio: `turn_started` (once per turn number) |
| `choice_open` | GameAudio: `choice_requested` (a local human, after the handoff) |
| `coin_gain` / `catch_up_coin` | GameAudio: the market opens for a local human shopper with coin / with hull at or under `Match.CATCH_UP_HULL` |
| `buy_card` / `market_refill` / `market_shuffle` | market panel: `buy` / `market_refill` / `market_reshuffle` events (own and others') |
| `card_pick` / `card_drop` | card slots: drag start / drop; planning and Change Orders clicks |
| `lock_in` | planning panel: this player's plan accepted (never for other seats) |
| `game_over_win` / `game_over_lose` | GameAudio: `game_over`; win if a local human won (hot-seat: any human seat; online: this client's seat) |
| `notify` | GameAudio: `player_removed`, online notices, and (soft, online only, not during playback) another seat locking in |
| `ui_click` / `ui_hover` | every button (hook); `ui_hover` also on cards (slots, market) |

The playback requests each cue when its event animates, with a delay matching
its tween at the current speed, calls `Sfx.begin_tick()` per tick and
`Sfx.cancel_pending()` when the segment ends or is skipped (Instant plays
nothing). Privacy: private events are dropped before playback, no sound is
made for another seat's plan, choice or hand in hot-seat, and handoff covers
make none.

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

`godot/tests/unit/test_ui_online.gd`: loopback games with one UI per client
(OnlineController, real panels, overlay, stub board), humans played through
the panels with net_test_case's scripted deciders: a 3-client game equal to
the local reference game (same hashes), one client playing back slowly; own
sealed cards in the overlay, the waiting list, privacy of other players'
sealed slots in every client's UI; Change Orders through the choice box (real
options and preview); pause, then a restarted client rejoining with secrets
from `user://`; the host's kick from the paused screen; lost secrets (the
restarted client's frozen screen, the host removes it from the report and it
watches to the end); a cheating client (frozen screens on the host and a third
client, Remove from the frozen screen, play resumes and ends equal to the
reference with that seat removed); Cancel removal while a member stays
silent; the desync screen; lobby seats freed by a joiner that leaves and taken
again when it comes back (loopback lobby screens, the session nonce reaches
joiners); a stale secret file of a game with the same seed and map is not
imported. Over
real ENet on 127.0.0.1 (random high ports), through the lobby screens: a full
game with 2 clients and a bot seat equal to the reference (join addresses,
UPnP result text, a version refusal, the rejoin record saved and erased);
port in use and a join to a closed port ("Could not connect", Try again,
Cancel); connection lost -> Reconnect (and an automatic retry) -> resume,
then a restarted client using "Rejoin game in progress".

`godot/tests/unit/test_ui_audio.gd`: every manifest cue loads (and every
wired cue exists); voice caps, stagger and pitch range; headless silence (no
pool); the SFX bus follows Settings; dry-run playbacks of scripted turns give
the expected cues per tick in order (and none at Instant, halved delays at
2x); a hot-seat turn with two humans and a bot makes only the turn bell, each
human's own lock-in, public market buys and income (the same whatever the
bot planned); market and turn cues; game over win / lose for hot-seat and
online; online lock-in notifies.

`godot/tests/unit/test_ui_settings.gd`: defaults; round trip through the file
(and the TutorialPrefs / OnlineLauncher wrappers, the screen's controls, junk
values clamped); Reset to defaults keeps the remembered values; migration of
the old files; volume -> bus dB and mute; playback speed and pause each tick
reach PlaybackPlayer (and the bar writes back); UI scale -> content scale,
no startup apply in script runs; Clear saved online data (and not during an
online game); the in-game menu and its Settings open and close without
changing the match or the planning panel; confirm before lock-in.
`godot/tests/unit/test_ui_layout.gd` also runs the probe's settings mode at
100 %, 150 % and 75 % UI scale and the tutorial at 150 %.

`godot/tests/unit/test_ui_tutorial.gd`: the tutorial with the real panels
(stub board, synchronous bots): a player following every step (every main
step shown and done in order, the scripted moments happen, tips for
currents, terrain, collision and catch-up come up, the summary, targets
found, replayable), a player locking in drifts and never pressing Next, a
player playing randomly (general advice, never stuck), Skip, Hide tips, no
hidden info (two games differing only in Blue's secret turn-2 plan show the
same tutorial text until the reveal), the first-launch offer.

`godot/tests/unit/test_ui_flow.gd` (run with the rest: `-s res://tests/run_tests.gd -- test_ui`)
drives `GameController` with the real HUD, planning, choice, market and handoff
panels and the plan preview, outside the scene tree (a stub board view). It
checks the request order (handoff, plan, Change Orders choice), that panels drop private data on close, that no event with
`private_to` reaches `events_logged` / `playback_requested`, the HUD's
pre-playback hulls, game over in tick 2, the placement abort, the hand grid
(every owned card shown, 15 cards at 1920x1080 and 1600x900, 59 cards scroll;
hand order after buys, steals and slot drags, and in the Change Orders hand),
strips showing hand size and only public known cards, the steal log line, and
full hot-seat games (every plan checks the panel shows the whole hand) (2, 3 and 6 seats, mixed and
all-human) to game over with a replay check. The placement abort test prints
one expected `push_error`.
