extends Node
## Owns the Match and drives the hot-seat turn flow. No rules here: every
## decision is made by the Match (public API only), a bot, or a UI panel.
##
## Flow: placement -> [start_turn -> planning -> resolve (+ choice loop,
## playback after each part) -> market -> end_turn] until m.is_over().
##
## Seams (see scripts/ui/README.md). For a HUMAN seat the controller emits a
## *_requested signal and waits until a panel answers through the matching
## method below. Bot seats are answered here by one bot object per seat
## (Bots.make(kind, bot_seed(seed, i))), no signal.
##
## Bots think on a copy of the match taken on the main thread: for plan,
## answer and placement m.clone_for(i, rng) (only what seat i may know: the
## market deck reshuffled, other plans hidden, a fresh rng), for shopping a
## full m.clone() (see _job_match()). In the scene tree that runs on a
## WorkerThreadPool task, so the UI keeps drawing. The result is applied to the real match on the main thread,
## in seat order. Nothing but this controller mutates the match.
##
##   signal                          answered by
##   handoff_requested(i, reason)    handoff_done(i)          (pass-the-device cover)
##   placement_requested(i)          submit_placement(i, cell, facing) -> ""|error
##   plan_requested(i)               submit_plan(i, plan) -> ""|error
##   choice_requested(i, choice)     submit_choice(i, answer) -> ""|error
##   playback_requested(events)      playback_done()          (events already public)
##   shopping_requested(i)           buy(i, row) -> ""|error (repeatable), finish_shopping(i)
##
## Answering inside the signal handler (synchronously) is fine.
## If nothing is connected to handoff_requested or playback_requested, that
## step is skipped.

const Match = preload("res://scripts/core/match.gd")
const Bots = preload("res://scripts/ai/bots.gd")
const BotJob = preload("res://scripts/ui/game/bot_job.gd")
const Hex = preload("res://scripts/core/hex.gd")
const EventFilter = preload("res://scripts/ui/game/event_filter.gd")

const SEAT_HUMAN := "human"
## Legacy seat value (configs before M3): read as DEFAULT_BOT.
const SEAT_BOT := "bot"
## Seat kinds in menu order.
const SEAT_KINDS := ["human", "easy", "normal", "hard", "random"]
const DEFAULT_BOT := "normal"

## A human must act: show the pass-the-device cover for player i.
## reason: "plan" | "choice".
signal handoff_requested(player: int, reason: String)
signal placement_requested(player: int)
signal plan_requested(player: int)
## `choice` is m.choice_for(player) (rules v0.27: always kind "replan",
## Change Orders). It holds the player's PRIVATE hand (`cards`): show it only
## after the handoff.
signal choice_requested(player: int, choice: Dictionary)
## Public events (private_to removed) to animate. Answer with playback_done().
signal playback_requested(events: Array)
signal shopping_requested(player: int)
## Public events for logs: everything played back plus history-only events
## (place, buy, market_reshuffle, market_refill, game_over from the turn limit).
signal events_logged(events: Array)
## Something in the match changed (hull, coin, positions, market, phase...).
## Not emitted between resolve_turn() / end_turn() and the end of the
## playback of their events: while `playback_view` is set, panels showing
## hull / status / coin should draw it instead of the match.
signal state_changed
## Playback has just shown this public event (damage, sink) on the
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
## A bot seat started (on = true) or stopped thinking. `thinking` holds the
## players whose bot is thinking now (several at once while planning).
signal thinking_changed(player: int, on: bool)

var m = null                     # the Match (read-only for panels!)
var config: Dictionary = {}
var seats: Array = []            # one of SEAT_KINDS per player index
var bots: Array = []             # bot object per player index (null for humans)
## Think on WorkerThreadPool tasks (only while in the scene tree, or with
## force_threads). Config key "threaded_bots" (default true).
var threaded_bots := true
## Tests: use threads outside the scene tree too (they pump poll_jobs()).
var force_threads := false
## Players whose bot is thinking now: player index -> true.
var thinking: Dictionary = {}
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
var _jobs: Array = []            # BotJobs on the thread pool, not yet collected
var _quitting := false
var _match_seed := 0
var _job_serial := 0             # bot jobs started so far (seeds the clone_for rng)
## Tests: give every bot job a full m.clone() (the pre-clone_for behaviour),
## to check clone_for() changes no bot decision.
var full_clone_jobs := false
signal _responded
signal _job_finished


## config keys (all optional except seats):
##   player_count: int 2..6 (default seats.size())
##   map: "blank" | "map1" | "map2" | "map3" (default "map1")
##   seed: int (default random)
##   turn_limit: bool (default false)
##   manual_placement: bool (default true)
##   seats: Array of SEAT_KINDS ("human" / "easy" / "normal" / "hard" /
##          "random"), one per player; legacy "bot" (and anything unknown)
##          reads as "normal"; missing seats are "normal" bots
##   threaded_bots: bool (default true): bots think on a worker thread
func setup(cfg: Dictionary) -> void:
	config = cfg.duplicate(true)
	var raw: Array = config.get("seats", [SEAT_HUMAN, DEFAULT_BOT])
	var n: int = int(config.get("player_count", raw.size()))
	seats = normalize_seats(raw, n)
	config["seats"] = seats.duplicate()   # rematch keeps the kinds
	threaded_bots = bool(config.get("threaded_bots", true))
	if not config.has("seed"):
		config["seed"] = randi()  # UI choice of a seed; the game itself stays deterministic
	var match_seed := int(config["seed"])
	_match_seed = match_seed
	_job_serial = 0
	m = Match.create(n, str(config.get("map", "map1")), match_seed, null,
		bool(config.get("manual_placement", true)))
	m.use_turn_limit = bool(config.get("turn_limit", false))
	bots = []
	for i in range(n):
		bots.append(null if seats[i] == SEAT_HUMAN else Bots.make(seats[i], bot_seed(match_seed, i)))
	_history_seen = 0


## One seat value as a SEAT_KINDS entry ("bot" and unknown values -> "normal").
static func normalize_seat(v) -> String:
	var s := str(v).strip_edges().to_lower()
	return s if s in SEAT_KINDS else DEFAULT_BOT


## `raw` normalized and padded (with "normal" bots) or cut to n seats.
static func normalize_seats(raw: Array, n: int) -> Array:
	var out := []
	for i in range(n):
		out.append(normalize_seat(raw[i]) if i < raw.size() else DEFAULT_BOT)
	return out


## The bot seed for seat i: derived only from the match seed and the seat.
static func bot_seed(match_seed: int, i: int) -> int:
	return Bots.seat_seed(match_seed, i)


## "Human", "Easy bot", "Normal bot", "Hard bot", "Random bot".
static func seat_label(kind: String) -> String:
	return "Human" if kind == SEAT_HUMAN else "%s bot" % kind.capitalize()


func seat_kind(i: int) -> String:
	return seats[i] if i >= 0 and i < seats.size() else ""


func is_thinking(i: int) -> bool:
	return thinking.has(i)


## Start the game loop (call after the panels are connected).
func start() -> void:
	if running or m == null:
		return
	running = true
	if is_inside_tree():
		BotJob.ensure_reaper(get_tree())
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
	return "%s%s" % [m.players[i].color, "" if is_human(i) else " (%s)" % seat_label(seat_kind(i))]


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


## Called by the playback as it shows a public event (damage, sink).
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
		m.end_turn()
		# Clean-up has nothing to animate; log any history-only events.
		_log_new_history()
		state_changed.emit()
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
			var pick = await _think(i, BotJob.PLACE)
			var err := "no pick"
			if pick is Array and pick.size() == 2:
				err = m.place_ship(i, pick[0], pick[1])
			if err != "":
				# The bot's pick was refused: fall back to the default placement.
				push_warning("bot placement rejected (%s): %s" % [m.players[i].color, err])
				var d := bot_placement(i)
				err = m.place_ship(i, d[0], d[1]) if not d.is_empty() else "no legal hex"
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


## Every bot starts thinking at once, each on a clone of the match taken
## before anybody submits (so the result never depends on timing or on the
## order of human input). Humans plan meanwhile (in seat order); then the
## bots' plans are submitted in seat order.
func _planning_phase() -> void:
	var alive: Array = m.alive_players()
	var jobs := {}
	for p in alive:
		if not is_human(p.index):
			jobs[p.index] = _start_job(p.index, BotJob.PLAN)
	for p in alive:
		var i: int = p.index
		if is_human(i):
			await _handoff(i, "plan")
			await _request("plan", i, func(): plan_requested.emit(i))
	for p in alive:
		var i: int = p.index
		if not is_human(i):
			var plan = await _await_job(jobs[i])
			var err: String = m.submit_plan(i, plan) if plan is Array else "no plan"
			if err != "":
				push_warning("bot plan rejected (%s): %s; drifting" % [m.players[i].color, err])
				m.submit_plan(i, ["", "", ""])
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
				# One answer per choice (Change Orders); ask again only if the
				# panel's answer was refused and the choice is still open.
				while not m.choice_for(i).is_empty() and not m.choice_for(i).get("answered", false):
					var choice: Dictionary = m.choice_for(i)
					await _request("choice", i, func(): choice_requested.emit(i, choice))
			else:
				await _bot_answer(c)
		before = m.player_view(-1)
		events = m.resolve_turn()
		await _play(events, before)
	state_changed.emit()


func _bot_answer(c: Dictionary) -> void:
	var i: int = int(c["player"])
	var guard := 0
	while not m.choice_for(i).is_empty() and not m.choice_for(i).get("answered", false) and guard < 4:
		guard += 1
		var a = await _think(i, BotJob.ANSWER)
		var err: String = m.answer_choice(i, a) if a is Dictionary else "no answer"
		if err != "":
			push_warning("bot answer rejected (%s): %s" % [c["kind"], err])
			m.answer_choice(i, {})


func _market_phase() -> void:
	while m.current_shopper() != -1:
		var i: int = m.current_shopper()
		if is_human(i):
			await _request("shopping", i, func(): shopping_requested.emit(i))
		else:
			# The bot shops on a clone; its purchases (rows, in order) are
			# made again on the real match, which gives the same cards.
			var rows = await _think(i, BotJob.SHOP)
			for row in (rows if rows is Array else []):
				var err: String = m.buy(i, int(row))
				if err != "":
					push_warning("bot buy rejected (%s): %s" % [m.players[i].color, err])
					break
			m.finish_shopping(i)
		_log_new_history()
		state_changed.emit()


# ---------------------------------------------------------------- bot thinking

func _use_threads() -> bool:
	return threaded_bots and not _quitting and (is_inside_tree() or force_threads)


## Start bot i on `op` (BotJob.PLAN / ANSWER / SHOP / PLACE) against a clone
## of the match made now, on this (the main) thread. With threads the job
## runs on the WorkerThreadPool; otherwise it runs here at once.
func _start_job(i: int, op: String) -> BotJob:
	var job := BotJob.new(bots[i], _job_match(i, op), i, op)
	if _use_threads():
		job.start()
		_jobs.append(job)
		_set_thinking(i, true)
		set_process(true)
	else:
		job.run()
	return job


## The match copy a bot job gets (made on the main thread).
## PLAN / ANSWER / PLACE: m.clone_for(i, rng): only what seat i may know (the
## market deck sorted then reshuffled, other players' unrevealed plan slots
## and Change Orders answers hidden, a fresh rng), so secrecy never depends
## on bot code. `rng` is a throwaway generator seeded from the match seed,
## turn, seat and job number (never the clock, never m.rng), so games stay
## reproducible. The bots call clone_for(i, bot.rng) on what they get and
## read only public info, so their decisions are the same as on a full clone.
## SHOP: a full m.clone(), because the controller replays the bought rows on
## the real match: the clone must refill the row from the REAL market deck
## order with the real rng state, or the rows would name different cards.
func _job_match(i: int, op: String):
	_job_serial += 1
	if op == BotJob.SHOP or full_clone_jobs:
		return m.clone()
	var rng := RandomNumberGenerator.new()
	rng.seed = job_rng_seed(_match_seed, m.turn, i, _job_serial)
	return m.clone_for(i, rng)


## Seed of the throwaway rng for a bot job's clone_for() copy.
static func job_rng_seed(match_seed: int, turn: int, i: int, serial: int) -> int:
	return hash([match_seed, turn, i, serial])


## The job's result, once it is done (awaits _job_finished while it runs).
func _await_job(job: BotJob):
	while job.task_id >= 0 and not job.is_done():
		await _job_finished
	if job.task_id >= 0:
		job.collect()
		_jobs.erase(job)
	_set_thinking(job.player, false)
	return job.result


func _think(i: int, op: String):
	return await _await_job(_start_job(i, op))


func _set_thinking(i: int, on: bool) -> void:
	if on == thinking.has(i):
		return
	if on:
		thinking[i] = true
	else:
		thinking.erase(i)
	thinking_changed.emit(i, on)


func _process(_delta: float) -> void:
	poll_jobs()


## Notice finished jobs (called every frame; tests call it by hand).
func poll_jobs() -> void:
	if _jobs.is_empty():
		set_process(false)
		return
	var any := false
	for job in _jobs:
		if not job.reported and job.is_done():
			job.reported = true
			any = true
			_set_thinking(job.player, false)
	if any:
		_job_finished.emit()


## True while a bot task is running or waits to be collected.
func has_jobs() -> bool:
	return not _jobs.is_empty()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_CLOSE_REQUEST:
			_quitting = true
		NOTIFICATION_EXIT_TREE, NOTIFICATION_PREDELETE:
			_release_jobs()


## Leaving the game (menu, rematch, quit) while bots think: the loop is
## abandoned (its await never resumes). Finished tasks are collected now;
## running ones are handed to BotJob.adopt(): the session's reaper node
## collects them on a later frame, or, when there will be no more frames
## (quitting, not in a tree), they are waited for here.
func _release_jobs() -> void:
	for job in _jobs:
		if job.is_done() or _quitting or not is_inside_tree():
			job.collect()
		else:
			BotJob.adopt(job)
	_jobs.clear()
	thinking.clear()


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
