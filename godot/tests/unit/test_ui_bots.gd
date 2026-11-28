extends "res://tests/test_case.gd"
## Bot seats in the hot-seat controller (godot-ui, M3 U1): seat kinds (incl.
## the legacy "bot"), one Bots.make() bot per seat with deterministic seeds,
## all-bot games that replay, threaded thinking (pumped by hand: the test
## runner has no frames) giving the same game as synchronous thinking, the
## HUD's kind label and "Thinking" chip, and freeing the controller while a
## bot thinks.

const GameController = preload("res://scripts/ui/game/game_controller.gd")
const BotJob = preload("res://scripts/ui/game/bot_job.gd")
const Bots = preload("res://scripts/ai/bots.gd")
const SetupMenu = preload("res://scripts/ui/menu/setup_menu.gd")


func _cfg(seats: Array, seed_v: int, map: String = "map1") -> Dictionary:
	return {"player_count": seats.size(), "map": map, "seed": seed_v, "seats": seats,
		"manual_placement": true, "turn_limit": true}


## A controller alone (no panels: playback and handoffs are skipped).
func _ctrl(cfg: Dictionary) -> Node:
	var c = GameController.new()
	c.setup(cfg)
	return c


## Wait for the running bot tasks (busy wait) and let the controller notice.
func _pump(c, max_seconds: float = 300.0) -> void:
	var t0 := Time.get_ticks_msec()
	while not c.finished:
		if Time.get_ticks_msec() - t0 > max_seconds * 1000.0:
			check(false, "threaded game timed out (turn %d)" % c.m.turn)
			return
		if not c.has_jobs():
			check(false, "threaded game stalled without a bot task (waiting for '%s')" % c.waiting_kind)
			return
		var any := false
		for job in c._jobs:
			if job.is_done():
				any = true
		if not any:
			OS.delay_usec(200)
			continue
		c.poll_jobs()


func _replays(m) -> bool:
	var r = Match.from_actions(JSON.parse_string(JSON.stringify(Match.to_json_safe(m.actions))))
	return r != null and r.to_dict() == m.to_dict()


# ---------------------------------------------------------------- seat kinds

func test_ui_bots_seat_kinds_and_legacy_bot() -> bool:
	check_eq(GameController.normalize_seat("bot"), "normal", "legacy bot -> normal")
	check_eq(GameController.normalize_seat("Hard"), "hard", "case-insensitive")
	check_eq(GameController.normalize_seat("nonsense"), "normal", "unknown -> normal")
	for k in GameController.SEAT_KINDS:
		check_eq(GameController.normalize_seat(k), k, "kept: " + k)
	check_eq(GameController.normalize_seats(["human", "bot"], 4), ["human", "normal", "normal", "normal"],
		"padded with normal bots")
	check_eq(GameController.normalize_seats(["easy", "hard", "random"], 2), ["easy", "hard"], "cut to n")
	var c = _ctrl({"player_count": 3, "map": "blank", "seed": 3, "seats": ["human", "bot", "hard"]})
	check_eq(c.seats, ["human", "normal", "hard"], "controller seats")
	check_eq(c.config["seats"], ["human", "normal", "hard"], "config keeps the normalized kinds (rematch)")
	check(c.is_human(0) and not c.is_human(1) and not c.is_human(2), "is_human")
	check_eq(c.player_name(2), "%s (Hard bot)" % c.m.players[2].color, "name shows the kind")
	check_eq(GameController.seat_label("human"), "Human", "label human")
	check_eq(GameController.seat_label("easy"), "Easy bot", "label easy")
	# The menu maps the legacy value to its Normal entry.
	check_eq(SetupMenu.SEAT_ITEMS[SetupMenu.seat_index("bot")][0], "normal", "menu: bot -> Normal")
	check_eq(SetupMenu.SEAT_ITEMS[SetupMenu.seat_index("hard")][0], "hard", "menu: hard")
	c.free()
	return true


func test_ui_bots_one_bot_per_seat_with_deterministic_seeds() -> bool:
	var seats := ["human", "easy", "normal", "hard", "random"]
	var c = _ctrl({"player_count": 5, "map": "map2", "seed": 77, "seats": seats, "manual_placement": false})
	check_eq(c.bots.size(), 5, "one entry per seat")
	check(c.bots[0] == null, "no bot for the human")
	check_eq(GameController.bot_seed(77, 3), 77 * 31 + 3, "seed = match seed * 31 + seat")
	c.m.start_turn()
	for i in range(1, 5):
		check(c.bots[i] != null, "bot for seat %d" % i)
		if c.bots[i] == null:
			continue
		# Same kind + same seed: the same decision on the same state.
		var twin = Bots.make(seats[i], GameController.bot_seed(77, i))
		check_eq(c.bots[i].plan(c.m.clone(true), i), twin.plan(c.m.clone(true), i),
			"seat %d bot is Bots.make(%s, bot_seed)" % [i, seats[i]])
	c.free()
	return true


# ---------------------------------------------------------------- whole games

func test_ui_bots_all_bot_games_finish_replay_and_repeat() -> bool:
	for setup in [[["hard", "random"], 21, "map1"], [["easy", "random", "random", "bot", "random", "random"], 22, "map3"]]:
		var cfg := _cfg(setup[0], setup[1], setup[2])
		var a = _ctrl(cfg)
		a.start()
		var label := str(setup[0])
		check(a.finished and a.m.is_over(), label + ": game over (synchronous bots)")
		check(a.m.replayable, label + ": played through the API only")
		check(_replays(a.m), label + ": replay matches")
		var b = _ctrl(cfg)
		b.start()
		check_eq(Match.to_json_safe(b.m.actions), Match.to_json_safe(a.m.actions), label + ": same seed, same game")
		a.free()
		b.free()
	return true


func test_ui_bots_threaded_thinking_matches_synchronous() -> bool:
	var cfg := _cfg(["normal", "random", "easy", "random"], 31, "map2")
	var sync_c = _ctrl(cfg)
	sync_c.start()
	check(sync_c.finished, "synchronous game over")
	var t = _ctrl(cfg)
	t.force_threads = true
	var saw := {}
	var max_parallel := [0]
	t.thinking_changed.connect(func(i, on):
		if on:
			saw[i] = true
		max_parallel[0] = maxi(max_parallel[0], t.thinking.size()))
	t.start()
	check(not t.finished and t.has_jobs(), "start() returns while a bot thinks")
	check(not t.thinking.is_empty(), "thinking reported")
	_pump(t)
	check(t.finished and t.m.is_over(), "threaded game over")
	check_eq(saw.keys().size(), 4, "every bot seat was reported thinking")
	check(max_parallel[0] >= 2, "bots plan in parallel")
	check(t.thinking.is_empty() and not t.has_jobs(), "nothing left running")
	check_eq(Match.to_json_safe(t.m.actions), Match.to_json_safe(sync_c.m.actions),
		"threaded actions == synchronous actions")
	check(_replays(t.m), "replay matches")
	sync_c.free()
	t.free()
	return true


# ---------------------------------------------------------------- HUD and leaving

func test_ui_bots_hud_kind_and_thinking_chip() -> bool:
	var c = _ctrl({"player_count": 2, "map": "blank", "seed": 4, "seats": ["hard", "human"],
		"manual_placement": false})
	c.force_threads = true
	var game := Node.new()
	game.add_child(c)
	var hud = load("res://scenes/game/hud.tscn").instantiate()
	game.add_child(hud)
	hud._ready()
	hud.setup(c, null)
	c.start()
	check(c.is_thinking(0), "the Hard bot plans while the human plans")
	check_eq(c.waiting_kind, "plan", "the human is asked at the same time")
	hud._refresh()
	var strips: Array = hud._strips
	check_eq(strips[0]._kind.text, "Hard bot", "strip shows the bot kind")
	check_eq(strips[1]._kind.text, "Human", "strip shows Human")
	check(strips[0].thinking, "Thinking chip on the bot")
	check(strips[0]._activity.text.begins_with("Thinking"), "chip text: " + strips[0]._activity.text)
	check(not strips[1].thinking, "no chip on the human")
	# Let the bot finish: the chip goes away.
	var job = c._jobs[0]
	while not job.is_done():
		OS.delay_usec(200)
	c.poll_jobs()
	hud._refresh()
	check(not strips[0].thinking, "chip cleared when the bot is done")
	game.free()
	check_eq(job.task_id, -1, "task collected")
	return true


func test_ui_bots_free_controller_while_thinking() -> bool:
	var c = _ctrl(_cfg(["hard", "normal", "easy", "hard", "random", "normal"], 41, "map1"))
	c.force_threads = true
	c.start()
	# Drive into the first planning phase (all six bots thinking at once).
	var rounds := 0
	while c.m.turn < 1 and rounds < 10000:
		rounds += 1
		for job in c._jobs:
			while not job.is_done():
				OS.delay_usec(200)
		c.poll_jobs()
	check_eq(c.m.turn, 1, "reached planning")
	var jobs: Array = c._jobs.duplicate()
	check(jobs.size() >= 1, "bots are thinking (%d tasks)" % jobs.size())
	c.free()   # leave mid-think: waits for / collects the tasks
	for job in jobs:
		check_eq(job.task_id, -1, "task collected on free")
	return true
