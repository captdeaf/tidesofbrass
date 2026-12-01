extends "res://tests/test_case.gd"
## Sound effects (godot-ui, M5 audio): scripts/ui/common/sfx.gd and the cues
## wired into playback, planning, market and game flow. Sfx.record = true
## makes Sfx.play() append to Sfx.recorded instead of playing (works
## headless); every test restores it. The playback runs with dry_run (a
## segment straight through, outside the scene tree, tweens never run).

const Sfx = preload("res://scripts/ui/common/sfx.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const PlaybackPlayer = preload("res://scripts/ui/playback/playback_player.gd")
const GameController = preload("res://scripts/ui/game/game_controller.gd")
const GameAudio = preload("res://scripts/ui/game/game_audio.gd")

const SETTINGS_FILE := "user://test_ui_audio.cfg"

## Every cue some UI script requests (the report's cue table).
const WIRED := ["cannon_fire", "cannon_heavy", "shot_hit", "shot_miss_splash", "collision", "ram",
	"island_scrape", "reef_scrape", "mine_explode", "mine_drop", "sink", "current_push", "move_sail",
	"turn_creak", "smoke", "boarding", "steal", "coin_gain", "catch_up_coin", "buy_card",
	"market_refill", "market_shuffle", "ui_click", "ui_hover", "card_pick", "card_drop", "lock_in",
	"choice_open", "turn_start", "game_over_win", "game_over_lose", "notify"]


## Board view stand-in: real Sprite2D tokens (the playback moves them), no rendering.
class StubBoard extends Node2D:
	signal cell_clicked(cell: Vector2i, button: int)
	signal cell_hovered(cell: Vector2i, valid: bool)
	const HEX_SIZE := 112.0
	const TOKEN_HEX_SIZE := 256.0
	const MINE_TEXTURE := "res://assets/tokens/terrain_mine.png"
	var camera = null
	var overlay_root := Node2D.new()
	var ships := {}
	var hover_state: Callable = Callable()

	func _init(n: int = 0) -> void:
		add_child(overlay_root)
		for i in range(n):
			var s := Sprite2D.new()
			add_child(s)
			ships[i] = s

	func ship_sprite(i: int):
		return ships.get(i)

	func set_highlight(_cells: Array, _c: Color = Color.WHITE) -> void:
		pass

	func clear_highlight() -> void:
		pass

	func set_ghost(_i, _c, _f) -> void:
		pass

	func clear_ghost() -> void:
		pass

	func sync() -> void:
		pass

	func set_mines_visible(_on: bool) -> void:
		pass

	func cell_to_world(c: Vector2i) -> Vector2:
		return Hex.to_pixel(c, HEX_SIZE)


## The playback's controller seam, nothing more.
class StubCtrl extends Node:
	signal playback_requested(events: Array)
	signal turn_started(turn: int)
	var m
	var playback_view := {}
	var waiting_kind := ""
	var done := 0

	func is_human(_i: int) -> bool:
		return true

	func player_name(i: int) -> String:
		return m.players[i].color

	func report_shown(_e: Dictionary) -> void:
		pass

	func playback_done() -> void:
		done += 1


## Online controller stand-in for GameAudio.local_seats().
class StubOnline extends Node:
	signal online_changed
	signal state_changed
	signal turn_started(turn: int)
	signal choice_requested(player: int, choice: Dictionary)
	signal shopping_requested(player: int)
	signal events_logged(events: Array)
	signal game_over(winners: Array)
	signal notice(text: String)
	var seat := 1
	var m = null
	var finished := false
	var s = null
	var locked: Array = []
	var idle := true

	func locked_in() -> Array:
		return locked

	func presentation_idle() -> bool:
		return idle


class StubMatch extends RefCounted:
	var turn := 1
	var tick := 0

	func next_tick() -> int:
		return tick


class StubSession extends RefCounted:
	var m := StubMatch.new()
	var ph := "plan"

	func phase() -> String:
		return ph


var _saved := {}


func _begin() -> void:
	_saved = {"record": Sfx.record, "speed": PlaybackPlayer.speed, "step": PlaybackPlayer.step_mode}
	Sfx.record = true
	Sfx.reset_recording()
	Sfx.begin_tick()


func _end() -> void:
	Sfx.record = _saved["record"]
	Sfx.reset_recording()
	PlaybackPlayer.speed = _saved["speed"]
	PlaybackPlayer.step_mode = _saved["step"]


func _cues(list: Array = Sfx.recorded) -> Array:
	var out := []
	for r in list:
		out.append(str(r["cue"]))
	return out


# ---------------------------------------------------------------- loading

func test_ui_audio_sfx_loads_every_cue_in_the_manifest() -> bool:
	var raw = JSON.parse_string(FileAccess.get_file_as_string(Sfx.MANIFEST))
	check(raw is Dictionary and raw.get("cues") is Dictionary, "manifest parses")
	var cues: Dictionary = raw["cues"]
	check(cues.size() >= 30, "manifest lists the cues (%d)" % cues.size())
	var names: Array = cues.keys()
	names.sort()
	check_eq(Sfx.cues(), names, "Sfx reads every manifest cue")
	var streams: Dictionary = Sfx.load_streams()
	for cue in cues:
		var files: Array = cues[cue]["files"]
		var got: Array = streams.get(cue, [])
		check_eq(got.size(), files.size(), "%s: every file loaded" % cue)
		for s in got:
			check(s is AudioStream, "%s: an AudioStream" % cue)
	check_eq(streams.get("cannon_fire", []).size(), 3, "cannon_fire has its 3 variants")
	for cue in WIRED:
		check(Sfx.has_cue(cue), "wired cue %s is in the manifest" % cue)
	return true


# ---------------------------------------------------------------- caps

func test_ui_audio_voice_cap_per_cue_and_tick() -> bool:
	_begin()
	var accepted := 0
	for k in range(6):
		if Sfx.play("cannon_fire"):
			accepted += 1
	check_eq(accepted, 3, "6 cannons in one tick: 3 voices")
	var delays := []
	for r in Sfx.recorded:
		delays.append(snappedf(float(r["delay"]), 0.001))
	check_eq(delays, [0.0, snappedf(Sfx.STAGGER, 0.001), snappedf(2 * Sfx.STAGGER, 0.001)], "staggered")
	for r in Sfx.recorded:
		check(absf(float(r["pitch"]) - 1.0) <= Sfx.PITCH_JITTER + 0.0001, "combat pitch within 3 %")
	check(Sfx.play("shot_hit"), "another cue has its own cap")
	Sfx.begin_tick()
	check(Sfx.play("cannon_fire"), "a new tick: cannons again")
	check(Sfx.play("move_sail") and not Sfx.play("move_sail"), "move_sail: once per tick")
	check(not Sfx.play("no_such_cue"), "unknown cue: nothing")
	Sfx.reset_recording()
	Sfx.play("ui_click", {"volume_db": -6.0, "delay": 0.5})
	check_eq(Sfx.recorded[0]["volume_db"], -6.0, "volume option")
	check_eq(Sfx.recorded[0]["pitch"], 1.0, "UI cues are not pitched")
	check(absf(float(Sfx.recorded[0]["delay"]) - 0.5) < 0.0001, "delay option")
	_end()
	return true


# ---------------------------------------------------------------- silence

func test_ui_audio_headless_is_silent() -> bool:
	var was: bool = Sfx.record
	Sfx.record = false
	Sfx.reset_recording()
	check(not Sfx.enabled(), "script run / headless: disabled")
	check(not Sfx.play("cannon_fire"), "play does nothing")
	check(not Sfx.play("no_such_cue"), "unknown cue: nothing, no error")
	Sfx.install(null)
	Sfx.install(Engine.get_main_loop() as SceneTree)
	check(Sfx._pool == null, "no player pool or hooks are made")
	check(Sfx.recorded.is_empty(), "nothing recorded")
	Sfx.cancel_pending()   # safe without a pool
	Sfx.record = was
	return true


# ---------------------------------------------------------------- settings

func test_ui_audio_sfx_bus_volume_follows_settings() -> bool:
	var saved_path: String = Settings.path
	Settings.path = SETTINGS_FILE
	Settings.set_value("audio", "sfx", 40)
	Settings.set_value("audio", "master", 100)
	Settings.apply_audio()
	var bus := AudioServer.get_bus_index(Sfx.BUS)
	check(bus >= 0, "SFX bus exists")
	check(absf(AudioServer.get_bus_volume_db(bus) - Settings.percent_to_db(40)) < 0.01, "SFX bus at 40 %")
	var p := Sfx.make_player()
	check_eq(str(p.bus), Sfx.BUS, "pool players play on the SFX bus")
	p.free()
	Settings.set_value("audio", "sfx", 0)
	Settings.apply_audio()
	check(AudioServer.get_bus_volume_db(bus) <= Settings.MUTE_DB + 0.01, "0 % mutes the bus")
	if FileAccess.file_exists(SETTINGS_FILE):
		DirAccess.remove_absolute(SETTINGS_FILE)
	Settings.path = saved_path
	Settings.apply_audio()
	return true


# ---------------------------------------------------------------- playback

## A playback node on stubs, ready for dry runs. Returns [pb, ctrl, board].
func _playback(m) -> Array:
	var ctrl := StubCtrl.new()
	ctrl.m = m
	var board := StubBoard.new(m.players.size())
	var pb = load("res://scenes/game/playback.tscn").instantiate()
	pb._ready()
	pb.setup(ctrl, board)
	pb.dry_run = true
	return [pb, ctrl, board]


func _free(nodes: Array) -> void:
	for n in nodes:
		if is_instance_valid(n):
			n.free()


## Cues of each tick, in the order the playback asked for them.
func _by_tick() -> Dictionary:
	var out := {}
	var tick := -1
	var seen_gen := {}
	for r in Sfx.recorded:
		var g := int(r["gen"])
		if not seen_gen.has(g):
			seen_gen[g] = seen_gen.size()
		tick = seen_gen[g]
		if not out.has(tick):
			out[tick] = []
		out[tick].append(str(r["cue"]))
	return out


func _pos(m, i: int, c: Vector2i, f: int) -> void:
	m.players[i].pos = c
	m.players[i].facing = f


## A scripted 3-tick turn (events as resolve_turn() returns them), private
## events included: the cues come in animation order, tick by tick.
func test_ui_audio_playback_of_a_scripted_turn() -> bool:
	_begin()
	PlaybackPlayer.speed = PlaybackPlayer.Speed.NORMAL
	PlaybackPlayer.step_mode = false
	var m = Match.create(2, "blank", 11)
	_pos(m, 0, Vector2i(0, 2), 0)
	_pos(m, 1, Vector2i(2, -1), 0)
	var events := [
		# Tick 1: Heavy Broadside hits a ship under sail.
		{"type": "reveal", "tick": 0, "player": 0, "card": "heavy_broadside__hold", "drift": false},
		{"type": "reveal", "tick": 0, "player": 1, "card": "full_ahead__s2", "drift": false},
		{"type": "move", "tick": 0, "player": 0, "path": [Vector2i(0, 2)], "facing": 0, "pushed": false, "push_blocked": ""},
		{"type": "move", "tick": 0, "player": 1, "path": [Vector2i(2, -1), Vector2i(2, -2), Vector2i(2, -3)],
			"facing": 0, "pushed": false, "push_blocked": ""},
		{"type": "hit", "tick": 0, "source": 0, "target": 1, "amount": 3, "side": "starboard"},
		{"type": "damage", "tick": 0, "player": 1, "amount": 3, "hull": 9},
		# Tick 2: both turn, they collide, a mine is laid; Change Orders (private parts).
		{"type": "reveal", "tick": 1, "player": 0, "card": "come_about_port__hp", "drift": false},
		{"type": "reveal", "tick": 1, "player": 1, "card": "lay_mines__gp", "drift": false},
		{"type": "move", "tick": 1, "player": 0, "path": [Vector2i(0, 2), Vector2i(0, 1)], "facing": 5,
			"pushed": false, "push_blocked": ""},
		{"type": "move", "tick": 1, "player": 1, "path": [Vector2i(2, -3), Vector2i(2, -4)], "facing": 5,
			"pushed": false, "push_blocked": ""},
		{"type": "collision", "tick": 1, "players": [0, 1], "cell": Vector2i(1, 0), "push": false},
		{"type": "damage", "tick": 1, "player": 0, "amount": 1, "hull": 11},
		{"type": "damage", "tick": 1, "player": 1, "amount": 1, "hull": 8},
		{"type": "mine_placed", "tick": 1, "cell": Vector2i(2, -3)},
		{"type": "choice", "turn": 1, "tick": 1, "player": 1, "kind": "replan", "answer": {"slot": 2, "card": "x"}, "private_to": 1},
		{"type": "replan", "tick": 1, "player": 1, "slot": 2, "card": "heavy_broadside__hold", "private_to": 1},
		{"type": "replan_slot", "tick": 1, "player": 1, "slot": 2},
		# Tick 3: a missed broadside; the rammer sets off a mine, rams and sinks.
		{"type": "reveal", "tick": 2, "player": 0, "card": "raking_pass_port__gp", "drift": false},
		{"type": "reveal", "tick": 2, "player": 1, "card": "ramming_speed__s3", "drift": false},
		{"type": "move", "tick": 2, "player": 0, "path": [Vector2i(0, 1)], "facing": 5, "pushed": false, "push_blocked": ""},
		{"type": "move", "tick": 2, "player": 1, "path": [Vector2i(2, -4), Vector2i(1, -3), Vector2i(0, -2)],
			"facing": 4, "pushed": false, "push_blocked": ""},
		{"type": "mine_hit", "tick": 2, "player": 1, "cell": Vector2i(1, -3)},
		{"type": "collision", "tick": 2, "players": [0, 1], "cell": Vector2i(0, 1), "push": false},
		{"type": "damage", "tick": 2, "player": 1, "amount": 8, "hull": 0},
		{"type": "sink", "tick": 2, "player": 1},
		{"type": "game_over", "winners": [0]},
	]
	var rig := _playback(m)
	var pb = rig[0]
	pb._play(events)
	check(not pb.playing, "the dry run played the whole segment")
	var ticks := _by_tick()
	check_eq(ticks.get(0, []), ["move_sail", "cannon_heavy", "shot_hit"], "tick 1 cues")
	check_eq(ticks.get(1, []), ["move_sail", "turn_creak", "collision", "turn_creak", "mine_drop"], "tick 2 cues")
	# (Player 0 is processed first and is in the collision: the ram is asked
	# for with its delay before player 1's moves are.)
	check_eq(ticks.get(2, []), ["move_sail", "ram", "turn_creak", "mine_explode", "cannon_fire",
		"shot_miss_splash", "sink"], "tick 3 cues")
	check_eq(ticks.size(), 3, "nothing for the tick-less game_over")
	# Within a tick the delays follow the tweens: the shot lands after its flight.
	for r in Sfx.recorded:
		if r["cue"] == "shot_hit":
			check(float(r["delay"]) >= PlaybackPlayer.SHOT_TIME - 0.001, "hit sound at impact")
	_free(rig)
	# 2x halves the delays.
	Sfx.reset_recording()
	PlaybackPlayer.speed = PlaybackPlayer.Speed.FAST
	rig = _playback(m)
	rig[0]._play(events.slice(0, 6))
	var hit_delay := -1.0
	for r in Sfx.recorded:
		if r["cue"] == "shot_hit":
			hit_delay = float(r["delay"])
	check(absf(hit_delay - PlaybackPlayer.SHOT_TIME * 0.5) < 0.001, "2x: the hit sound comes twice as soon")
	_free(rig)
	# Instant: nothing is animated, nothing is heard.
	Sfx.reset_recording()
	PlaybackPlayer.speed = PlaybackPlayer.Speed.INSTANT
	rig = _playback(m)
	rig[0]._play(events)
	check(Sfx.recorded.is_empty(), "instant playback is silent")
	_free(rig)
	_end()
	return true


## Boarding, steals, smoke, reefs, currents and an island push.
func test_ui_audio_playback_boarding_currents_and_terrain() -> bool:
	_begin()
	PlaybackPlayer.speed = PlaybackPlayer.Speed.NORMAL
	PlaybackPlayer.step_mode = false
	var m = Match.create(2, "map1", 4)
	var reef := Vector2i(99, 99)
	var from := Vector2i(99, 99)
	for c in m.board.all_cells():
		if m.board.is_reef(c):
			for n in Hex.neighbors(c):
				if m.board.is_valid(n) and not m.board.is_island(n) and not m.board.is_reef(n):
					reef = c
					from = n
					break
		if from != Vector2i(99, 99):
			break
	check(from != Vector2i(99, 99), "map1 has a reef with open water next to it")
	var f0: int = Hex.DIRS.find(reef - from)
	_pos(m, 0, from, f0)
	var p1 := Vector2i(0, 0) if Hex.distance(Vector2i(0, 0), reef) > 2 else Vector2i(-3, 3)
	_pos(m, 1, p1, 0)
	var stolen := "lay_mines__gp"
	var events := [
		{"type": "reveal", "tick": 0, "player": 0, "card": "boarding_party__gp", "drift": false},
		{"type": "reveal", "tick": 0, "player": 1, "card": "smoke_screen__gp", "drift": false},
		{"type": "move", "tick": 0, "player": 0, "path": [from, reef], "facing": f0, "pushed": false,
			"push_blocked": "island"},
		{"type": "move", "tick": 0, "player": 1, "path": [p1, p1 + Hex.DIRS[2]], "facing": 0, "pushed": true,
			"push_blocked": ""},
		{"type": "hit", "tick": 0, "source": 0, "target": 1, "amount": 1, "side": "board"},
		{"type": "steal", "tick": 0, "player": 0, "from": 1, "card": stolen},
		{"type": "damage", "tick": 0, "player": 1, "amount": 1, "hull": 11},
		{"type": "damage", "tick": 0, "player": 0, "amount": 2, "hull": 10},
	]
	var rig := _playback(m)
	rig[0]._play(events)
	check_eq(_cues(), ["move_sail", "reef_scrape", "current_push", "island_scrape", "smoke", "boarding", "steal"],
		"terrain, current, smoke, boarding, steal")
	_free(rig)
	_end()
	return true


# ---------------------------------------------------------------- privacy

## A hot-seat rig (controller + planning panel + game audio + market +
## handoff cover), no playback node (the controller then skips playback).
func _hotseat(seats: Array) -> Dictionary:
	var game := Node.new()
	var ctrl = GameController.new()
	ctrl.name = "GameController"
	game.add_child(ctrl)
	var board := StubBoard.new()
	game.add_child(board)
	var audio = GameAudio.new()
	game.add_child(audio)
	var root := Control.new()
	game.add_child(root)
	var panels := {}
	for k in ["PlanningPanel", "MarketPanel", "HandoffScreen"]:
		var file: String = {"PlanningPanel": "planning_panel", "MarketPanel": "market_panel",
			"HandoffScreen": "handoff_screen"}[k]
		var n: Node = load("res://scenes/game/%s.tscn" % file).instantiate()
		n.name = k
		root.add_child(n)
		n._ready()
		panels[k] = n
	ctrl.setup({"player_count": seats.size(), "map": "blank", "seed": 21, "seats": seats,
		"manual_placement": false, "threaded_bots": false})
	audio.setup(ctrl, board)
	for k in panels:
		panels[k].setup(ctrl, board)
	return {"game": game, "ctrl": ctrl, "audio": audio, "panels": panels}


## Two humans and a bot, through one turn's planning: the only sounds are
## the turn bell and each human's own lock-in, heard when that human locks
## in. Handoff covers, the bot's plan and the resolution behind them make
## none, and the cues don't change when the bot's (hidden) plan does.
func test_ui_audio_no_cue_for_hidden_plans() -> bool:
	var trails := []
	for bot in ["normal", "random"]:
		_begin()
		var r := _hotseat(["human", "human", bot])
		var ctrl = r["ctrl"]
		var pp = r["panels"]["PlanningPanel"]
		var trail := []
		ctrl.start()
		check_eq(ctrl.waiting_kind, "handoff", "%s: handoff cover for the first human" % bot)
		check_eq(_cues(), ["turn_start"], "%s: the turn bell, once" % bot)
		trail.append(_cues())
		for i in [0, 1]:
			Sfx.reset_recording()
			check_eq(ctrl.waiting_player, i, "%s: handoff to %d" % [bot, i])
			ctrl.handoff_done(i)
			check(Sfx.recorded.is_empty(), "%s: the handoff makes no sound" % bot)
			check_eq(pp.player, i, "%s: planning open for %d" % [bot, i])
			var free: Array = pp.free_hand()
			for t in range(3):
				pp.place_card(free[t], t)
			pp._submit()
			if i == 0:
				check_eq(_cues(), ["lock_in"], "%s: the human's own lock-in" % bot)
				trail.append(_cues())
		# Human 1's lock-in; behind it (synchronously) the bot plans, the turn
		# resolves (no playback node here) and the market runs until a human
		# shops: only that lock-in, public market buys and the income.
		var after: Array = _cues()
		check_eq(after.count("lock_in"), 1, "%s: second human's lock-in, once" % bot)
		for c in after:
			check(c in ["lock_in", "buy_card", "market_refill", "market_shuffle", "coin_gain", "catch_up_coin"],
				"%s: no cue from hidden plans (%s)" % [bot, c])
		check_eq(ctrl.waiting_kind, "shopping", "%s: the market opened" % bot)
		trail.append(["lock_in"])
		trails.append(trail)
		r["game"].free()
		_end()
	check_eq(trails[0], trails[1], "the same cues whatever the bot planned")
	return true


# ---------------------------------------------------------------- market, game over

func test_ui_audio_market_and_turn_cues() -> bool:
	_begin()
	var r := _hotseat(["human", "normal"])
	var ctrl = r["ctrl"]
	ctrl.start()
	check_eq(_cues(), ["turn_start"], "turn bell")
	ctrl.turn_started.emit(ctrl.m.turn)
	check_eq(_cues(), ["turn_start"], "never twice for one turn")
	Sfx.reset_recording()
	var market = r["panels"]["MarketPanel"]
	var id: String = ctrl.m.market_row[0]
	market._on_events([{"type": "buy", "turn": 1, "player": 1, "card": id},
		{"type": "market_reshuffle", "turn": 1, "cards": 4},
		{"type": "market_refill", "turn": 1, "slots": [0], "cards": [id]}])
	check_eq(_cues(), ["buy_card", "market_shuffle", "market_refill"], "market cues")
	Sfx.reset_recording()
	r["audio"]._on_logged([{"type": "player_removed", "turn": 1, "player": 1}])
	check_eq(_cues(), ["notify"], "a removed player: notify")
	r["game"].free()
	_end()
	return true


func test_ui_audio_game_over_win_or_lose() -> bool:
	_begin()
	var r := _hotseat(["human", "normal", "human"])
	var audio = r["audio"]
	check(audio.local_won([2]), "hot-seat: any human seat winning is a win")
	check(not audio.local_won([1]), "a bot winning is a loss")
	audio._on_game_over([1])
	audio._on_game_over([0])
	check_eq(_cues(), ["game_over_lose"], "one game-over cue")
	r["game"].free()
	Sfx.reset_recording()
	var online := StubOnline.new()
	var a2 = GameAudio.new()
	a2.setup(online, null)
	check_eq(a2.local_seats(), [1], "online: this client's seat")
	check(a2.local_won([1, 3]), "online: own seat in a shared win")
	check(not a2.local_won([0]), "online: another seat won")
	online.game_over.emit([1])
	online.notice.emit("The game goes on.")
	check_eq(_cues(), ["game_over_win", "notify"], "online win, then a notice")
	a2.free()
	online.free()
	_end()
	return true


## Online: another seat locking in is public (the waiting list shows it): a
## soft notify, never for this client's own seat, never during playback,
## and nothing for the seats already locked in when a step is first seen.
func test_ui_audio_online_lock_ins_notify_softly() -> bool:
	_begin()
	var online := StubOnline.new()
	online.s = StubSession.new()
	var a = GameAudio.new()
	a.setup(online, null)
	online.locked = [2]
	online.online_changed.emit()
	check(Sfx.recorded.is_empty(), "first look at a step: no sound")
	online.locked = [2, 1]
	online.online_changed.emit()
	check(Sfx.recorded.is_empty(), "own lock-in: the planning panel plays lock_in instead")
	online.idle = false
	online.locked = [2, 1, 0]
	online.online_changed.emit()
	check(Sfx.recorded.is_empty(), "nothing while a playback is shown")
	online.idle = true
	online.state_changed.emit()
	check_eq(_cues(), ["notify"], "seat 0 locked in: notify")
	check(float(Sfx.recorded[0]["volume_db"]) < 0.0, "a soft one")
	online.state_changed.emit()
	check_eq(_cues(), ["notify"], "not twice")
	Sfx.reset_recording()
	online.s.m.turn = 2
	online.locked = [0]
	online.online_changed.emit()
	check(Sfx.recorded.is_empty(), "a new step starts silently")
	a.free()
	online.free()
	_end()
	return true
