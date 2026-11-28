extends Node
## Owns the Match and drives the hot-seat turn flow. No rules here: every
## decision is made by the Match (public API only), a bot, or a UI panel.
##
## Flow: placement -> [start_turn -> planning -> resolve (+ choice loop,
## playback after each part) -> market -> end_turn] until m.is_over().
##
## Seams (see scripts/ui/README.md). For a HUMAN seat the controller emits a
## *_requested signal and waits until a panel answers through the matching
## method below. Bot seats are answered here with RandomBot, no signal.
##
##   signal                          answered by
##   handoff_requested(i, reason)    handoff_done(i)          (pass-the-device cover)
##   placement_requested(i)          submit_placement(i, cell, facing) -> ""|error
##   plan_requested(i)               submit_plan(i, plan) -> ""|error
##   choice_requested(i, choice)     submit_choice(i, answer) -> ""|error
##                                   (choice.answered == true: a Spy look result
##                                   to show; answered by choice_acknowledged(i))
##   playback_requested(events)      playback_done()          (events already public)
##   shopping_requested(i)           buy(i, row) -> ""|error (repeatable), finish_shopping(i)
##
## Answering inside the signal handler (synchronously) is fine.
## If nothing is connected to handoff_requested or playback_requested, that
## step is skipped.

const Match = preload("res://scripts/core/match.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const Hex = preload("res://scripts/core/hex.gd")
const EventFilter = preload("res://scripts/ui/game/event_filter.gd")

const SEAT_HUMAN := "human"
const SEAT_BOT := "bot"

## A human must act: show the pass-the-device cover for player i.
## reason: "plan" | "choice".
signal handoff_requested(player: int, reason: String)
signal placement_requested(player: int)
signal plan_requested(player: int)
## `choice` is m.choice_for(player): it holds PRIVATE fields (`seen`), show
## it only after the handoff. Re-emitted for the second step of a Spy
## (stage "swap"). Also re-emitted once with `answered == true` when a Spy
## look completed the choice (no swap possible): show `seen`, then call
## choice_acknowledged(player).
signal choice_requested(player: int, choice: Dictionary)
## Public events (private_to removed) to animate. Answer with playback_done().
signal playback_requested(events: Array)
signal shopping_requested(player: int)
## Public events for logs: everything played back plus history-only events
## (place, buy, market_reshuffle, game_over from the turn limit).
signal events_logged(events: Array)
## Something in the match changed (hull, coin, positions, market, phase...).
## Not emitted between resolve_turn() / end_turn() and the end of the
## playback of their events: while `playback_view` is set, panels showing
## hull / status / coin should draw it instead of the match.
signal state_changed
## Playback has just shown this public event (damage, repair, sink) on the
## board: panels drawing `playback_view` may apply it (hull ticks down).
signal playback_shown(event: Dictionary)
## Whom the game is waiting for. kind: "placement" | "handoff" | "plan" |
## "choice" | "playback" | "shopping" | "" (nobody, e.g. bots thinking or game over).
signal waiting_changed(kind: String, player: int)
## A request was answered (kind as above). Panels close themselves on this.
signal request_closed(kind: String, player: int)
signal turn_started(turn: int)
signal game_over(winners: Array)
## The game cannot go on (e.g. no legal placement hex): the loop has stopped
## (`finished` is true, `aborted` holds the message). The HUD shows it.
signal game_aborted(message: String)

var m = null                     # the Match (read-only for panels!)
var config: Dictionary = {}
var seats: Array = []            # SEAT_HUMAN / SEAT_BOT per player index
var bot_rng := RandomNumberGenerator.new()
var waiting_kind: String = ""
var waiting_player: int = -1
var running := false
var finished := false
## Why the loop stopped early ("" = it did not).
var aborted := ""
## While a playback segment is pending or playing: the public view
## (m.player_view(-1)) from BEFORE the events being played. {} otherwise.
var playback_view: Dictionary = {}

var _answered := false
var _history_seen := 0
signal _responded


## config keys (all optional except seats):
##   player_count: int 2..6 (default seats.size())
##   map: "blank" | "map1" | "map2" | "map3" (default "map1")
##   seed: int (default random)
##   turn_limit: bool (default false)
##   manual_placement: bool (default true)
##   seats: Array of "human" / "bot", one per player
func setup(cfg: Dictionary) -> void:
	config = cfg.duplicate(true)
	seats = config.get("seats", [SEAT_HUMAN, SEAT_BOT])
	var n: int = int(config.get("player_count", seats.size()))
	while seats.size() < n:
		seats.append(SEAT_BOT)
	seats = seats.slice(0, n)
	if not config.has("seed"):
		config["seed"] = randi()  # UI choice of a seed; the game itself stays deterministic
	var match_seed := int(config["seed"])
	m = Match.create(n, str(config.get("map", "map1")), match_seed, null,
		bool(config.get("manual_placement", true)))
	m.use_turn_limit = bool(config.get("turn_limit", false))
	bot_rng.seed = match_seed
	_history_seen = 0


## Start the game loop (call after the panels are connected).
func start() -> void:
	if running or m == null:
		return
	running = true
	_run()


func is_human(i: int) -> bool:
	return i >= 0 and i < seats.size() and seats[i] == SEAT_HUMAN


func human_count() -> int:
	return seats.count(SEAT_HUMAN)


## True when more than one human shares the screen, so private screens
## (hand, plan, choices) must be covered between them.
func needs_handoff() -> bool:
	return human_count() > 1


func player_name(i: int) -> String:
	return "%s%s" % [m.players[i].color, "" if is_human(i) else " (bot)"]


# ---------------------------------------------------------------- answers

func handoff_done(i: int) -> void:
	if waiting_kind == "handoff" and waiting_player == i:
		_answer()


func submit_placement(i: int, cell: Vector2i, facing: int) -> String:
	if waiting_kind != "placement" or waiting_player != i:
		return "Not waiting for that placement"
	var err: String = m.place_ship(i, cell, facing)
	if err == "":
		_answer()
	return err


func submit_plan(i: int, plan: Array) -> String:
	if waiting_kind != "plan" or waiting_player != i:
		return "Not waiting for that plan"
	var err: String = m.submit_plan(i, plan)
	if err == "":
		_answer()
	return err


func submit_choice(i: int, answer: Dictionary) -> String:
	if waiting_kind != "choice" or waiting_player != i:
		return "Not waiting for that choice"
	var err: String = m.answer_choice(i, answer)
	if err == "":
		_answer()
	return err


func playback_done() -> void:
	if waiting_kind == "playback":
		_answer()


## The player has seen the result of a Spy look that completed the choice.
func choice_acknowledged(i: int) -> void:
	if waiting_kind == "choice" and waiting_player == i and m.choice_for(i).get("answered", false):
		_answer()


## Called by the playback as it shows a public event (damage, repair, sink).
func report_shown(e: Dictionary) -> void:
	if not playback_view.is_empty():
		playback_shown.emit(e)


## Buy market_row[row] for the current shopper. Does not end their shopping.
func buy(i: int, row: int) -> String:
	if waiting_kind != "shopping" or waiting_player != i:
		return "Not your turn to shop"
	var err: String = m.buy(i, row)
	if err == "":
		_log_new_history()
		state_changed.emit()
	return err


func finish_shopping(i: int) -> String:
	if waiting_kind != "shopping" or waiting_player != i:
		return "Not your turn to shop"
	var err: String = m.finish_shopping(i)
	if err == "":
		_answer()
	return err


# ---------------------------------------------------------------- the loop

func _run() -> void:
	state_changed.emit()
	var placed_err: String = await _placement_phase()
	if placed_err != "":
		_abort(placed_err)
		return
	while not m.is_over():
		m.start_turn()
		turn_started.emit(m.turn)
		state_changed.emit()
		await _planning_phase()
		await _resolve_phase()
		if m.is_over():
			break
		await _market_phase()
		var before: Dictionary = m.player_view(-1)
		var hist_at: int = m.history.size()
		m.end_turn()
		# Port buoy repairs happen at clean-up (history only): play them too.
		var repairs: Array = []
		for e in m.history.slice(hist_at):
			if e.get("type", "") == "repair":
				repairs.append(e)
		await _play(repairs, before)
	_set_waiting("", -1)
	finished = true
	running = false
	state_changed.emit()
	game_over.emit(m.winners())


## Returns "" when every ship is placed, else why placement cannot finish.
func _placement_phase() -> String:
	while m.current_placer() >= 0:
		var i: int = m.current_placer()
		if m.placement_cells(i).is_empty():
			return "%s has no legal hex to place on" % m.players[i].color
		if is_human(i):
			await _request("placement", i, func(): placement_requested.emit(i))
		else:
			var pick := bot_placement(i)
			var err: String = m.place_ship(i, pick[0], pick[1]) if not pick.is_empty() else "no legal hex"
			if err != "":
				return "%s placement failed: %s" % [m.players[i].color, err]
		_log_new_history()
		state_changed.emit()
	return ""


## Stop the loop for good and tell the UI (visible message + push_error).
func _abort(message: String) -> void:
	push_error("Game stopped: " + message)
	aborted = message
	_set_waiting("", -1)
	finished = true
	running = false
	state_changed.emit()
	game_aborted.emit(message)


func _planning_phase() -> void:
	for p in m.alive_players():
		var i: int = p.index
		if is_human(i):
			await _handoff(i, "plan")
			await _request("plan", i, func(): plan_requested.emit(i))
		else:
			var err: String = m.submit_plan(i, RandomBot.plan(m, i, bot_rng))
			if err != "":
				push_warning("bot plan rejected: " + err)
	state_changed.emit()


func _resolve_phase() -> void:
	var before: Dictionary = m.player_view(-1)
	var events: Array = m.resolve_turn()
	await _play(events, before)
	while m.is_choosing():
		for c in m.pending_choices():
			var i: int = int(c["player"])
			if is_human(i):
				await _handoff(i, "choice")
				# A Spy may need two answers (look, then swap): ask until done.
				var saw := false
				while not m.choice_for(i).is_empty() and not m.choice_for(i).get("answered", false):
					var choice: Dictionary = m.choice_for(i)
					saw = saw or not choice.get("seen", {}).is_empty()
					await _request("choice", i, func(): choice_requested.emit(i, choice))
				# A look that completed the choice: show what was seen until
				# the player acknowledges it (before any handoff).
				var done: Dictionary = m.choice_for(i)
				if not saw and done.get("kind", "") == "spy" and not done.get("seen", {}).is_empty():
					await _request("choice", i, func(): choice_requested.emit(i, done))
			else:
				_bot_answer(c)
		before = m.player_view(-1)
		events = m.resolve_turn()
		await _play(events, before)
	state_changed.emit()


func _bot_answer(c: Dictionary) -> void:
	var i: int = int(c["player"])
	var guard := 0
	while not m.choice_for(i).get("answered", false) and guard < 4:
		guard += 1
		var err: String = m.answer_choice(i, RandomBot.answer(m, m.choice_for(i), bot_rng))
		if err != "":
			push_warning("bot answer rejected (%s): %s" % [c["kind"], err])
			m.answer_choice(i, {})


func _market_phase() -> void:
	while m.current_shopper() != -1:
		var i: int = m.current_shopper()
		if is_human(i):
			await _request("shopping", i, func(): shopping_requested.emit(i))
		else:
			RandomBot.shop(m, i, bot_rng)
		_log_new_history()
		state_changed.emit()


# ---------------------------------------------------------------- helpers

## Plays public events, logs them, and catches up history-only events.
## `before` is the public view from before the events: shown by the HUD (as
## `playback_view`) until the playback ends, so it can't spoil the result.
func _play(events: Array, before: Dictionary = {}) -> void:
	var pub := EventFilter.public(m, events)
	if not pub.is_empty() and playback_requested.get_connections().size() > 0:
		playback_view = before
		await _request("playback", -1, func(): playback_requested.emit(pub))
		playback_view = {}
	_log_new_history()
	state_changed.emit()


func _handoff(i: int, reason: String) -> void:
	if not needs_handoff() or handoff_requested.get_connections().is_empty():
		return
	await _request("handoff", i, func(): handoff_requested.emit(i, reason))


## Emit a request and wait for the answering method to call _answer().
## Safe if the answer arrives synchronously inside `emit_fn`.
func _request(kind: String, i: int, emit_fn: Callable) -> void:
	_answered = false
	_set_waiting(kind, i)
	emit_fn.call()
	while not _answered:
		await _responded
	_set_waiting("", -1)
	request_closed.emit(kind, i)


func _answer() -> void:
	_answered = true
	_responded.emit()


func _set_waiting(kind: String, i: int) -> void:
	waiting_kind = kind
	waiting_player = i
	waiting_changed.emit(kind, i)


## Emits events_logged for public history entries not logged yet.
func _log_new_history() -> void:
	if _history_seen >= m.history.size():
		return
	var fresh: Array = m.history.slice(_history_seen)
	_history_seen = m.history.size()
	var pub := EventFilter.public(m, fresh)
	if not pub.is_empty():
		events_logged.emit(pub)


## A legal default placement for player i: the home hex nearest the board's
## centre line of its edge, facing the neighbour closest to the centre.
## This only picks an input; m.place_ship() checks it. [] when player i has
## no legal hex.
func bot_placement(i: int) -> Array:
	var cells: Array = m.placement_cells(i)
	if cells.is_empty():
		return []
	var best: Vector2i = cells[0]
	var best_d := INF
	var centroid := Vector2.ZERO
	for c in cells:
		centroid += Vector2(c)
	centroid /= cells.size()
	for c in cells:
		var d := (Vector2(c) - centroid).length_squared() + 0.01 * Hex.distance(c)
		if d < best_d:
			best_d = d
			best = c
	return [best, facing_toward_centre(best)]


## The facing whose next hex is closest to the centre (a sensible default).
static func facing_toward_centre(c: Vector2i) -> int:
	var best := 0
	var best_d := INF
	var target := Hex.to_pixel(Vector2i.ZERO, 1.0)
	for f in range(6):
		var d := Hex.to_pixel(c + Hex.dir(f), 1.0).distance_to(target)
		if d < best_d:
			best_d = d
			best = f
	return best
