extends "res://tests/test_case.gd"
## Tutorial (M5 T1, godot-ui): the GameController with the real panels, the
## tutorial director / overlay and the scripted opponent, outside the scene
## tree (a stub board view; bots think synchronously). Checks that a player
## who follows every step reaches the end with every step shown and
## finished, that a player who ignores the advice never gets stuck, Skip,
## the first-launch offer, and that the overlay shows nothing of Blue's
## hidden plan.

const GameController = preload("res://scripts/ui/game/game_controller.gd")
const PlanPreview = preload("res://scripts/ui/board/plan_preview.gd")
const TutorialDirector = preload("res://scripts/ui/tutorial/tutorial_director.gd")
const TutorialScript = preload("res://scripts/ui/tutorial/tutorial_script.gd")
const TutorialSteps = preload("res://scripts/ui/tutorial/tutorial_steps.gd")
const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const PlaybackPlayer = preload("res://scripts/ui/playback/playback_player.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const Bots = preload("res://scripts/ai/bots.gd")
const SetupMenu = preload("res://scripts/ui/menu/setup_menu.gd")

const PANELS := [
	["Hud", "res://scenes/game/hud.tscn"],
	["PlacementPanel", "res://scenes/game/placement_panel.tscn"],
	["PlanningPanel", "res://scenes/game/planning_panel.tscn"],
	["ChoicePanel", "res://scenes/game/choice_panel.tscn"],
	["MarketPanel", "res://scenes/game/market_panel.tscn"],
	["Tutorial", ""],
	["HandoffScreen", "res://scenes/game/handoff_screen.tscn"],
]
const HUMAN := 0
const PREFS := "user://test_tutorial_prefs.cfg"


class StubBoard extends Node2D:
	signal cell_clicked(cell: Vector2i, button: int)
	signal cell_hovered(cell: Vector2i, valid: bool)
	const HEX_SIZE := 112.0
	const TOKEN_HEX_SIZE := 256.0
	const MINE_TEXTURE := "res://assets/tokens/terrain_mine.png"
	var camera = null
	var overlay_root := Node2D.new()
	var hover_state: Callable = Callable()

	func _init() -> void:
		add_child(overlay_root)

	func ship_sprite(_i: int):
		return null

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


class Rig:
	var game: Node
	var ctrl
	var dir
	var panels := {}
	var texts: Array = []         # [turn, waiting kind, shown_text] after every driver step
	var public_events: Array = []
	var targets_missing: Array = []

	func free_all() -> void:
		if is_instance_valid(game):
			game.free()


func _rig(overrides: Dictionary = {}) -> Rig:
	Settings.path = PREFS
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PREFS))   # tips shown, nothing remembered
	return _rig_keep(overrides)


## _rig() without clearing the settings file first.
func _rig_keep(overrides: Dictionary = {}) -> Rig:
	Settings.path = PREFS
	var r := Rig.new()
	r.game = Node.new()
	r.ctrl = GameController.new()
	r.ctrl.name = "GameController"
	r.game.add_child(r.ctrl)
	var board := StubBoard.new()
	board.name = "BoardView"
	r.game.add_child(board)
	var holder := Node.new()
	holder.name = "Panels"
	r.game.add_child(holder)
	var preview := PlanPreview.new()
	preview.name = "PlanPreview"
	holder.add_child(preview)
	var ui := Node.new()
	ui.name = "UI"
	r.game.add_child(ui)
	var root := Control.new()
	root.name = "Root"
	ui.add_child(root)
	for spec in PANELS:
		var n: Node = TutorialDirector.new() if spec[1] == "" else load(spec[1]).instantiate()
		n.name = spec[0]
		root.add_child(n)
		n._ready()
		r.panels[spec[0]] = n
	r.dir = r.panels["Tutorial"]
	var cfg := TutorialScript.config()
	cfg["threaded_bots"] = false
	r.ctrl.setup(cfg)
	preview.setup(r.ctrl, board)
	for spec in PANELS:
		r.panels[spec[0]].setup(r.ctrl, board)
	for t in overrides:
		r.dir.opponent.plan_overrides[t] = overrides[t]
	r.ctrl.events_logged.connect(func(ev): r.public_events.append_array(ev))
	r.ctrl.playback_requested.connect(func(ev): r.public_events.append_array(ev))
	return r


func _record(r: Rig) -> void:
	r.texts.append([int(r.ctrl.m.turn), str(r.ctrl.waiting_kind), r.dir.shown_text()])
	# Every shown step with a UI target must find it (board hexes need a real board).
	if r.dir.cur_shown:
		var key := str(r.dir.current_step().get("target", ""))
		if key != "" and not key.begins_with("board.") and not key.begins_with("playback.") \
				and r.dir.target_node(key) == null:
			r.targets_missing.append("%s -> %s" % [r.dir.current_id(), key])


## Press Next on Next steps and Got it on tips until none is left.
func _flush(r: Rig) -> void:
	for _k in range(50):
		_record(r)
		var s: Dictionary = r.dir.current_step()
		if r.dir.cur_shown and str(s.get("done", "")) == "next":
			r.dir.press_next()
		elif r.dir.tip_cur != "":
			r.dir.dismiss_tip()
		else:
			return


## Plays the game through the panels. mode: "follow" (does what every step
## says, then plays sensibly with a Normal bot's decisions), "drift" (never
## presses Next, auto-places, locks in empty plans, never buys),
## "random" (presses Next, but plays random plans and buys).
func _drive(r: Rig, mode: String, stop_turn: int = 999, max_steps: int = 3000) -> void:
	var ctrl = r.ctrl
	var pp = r.panels["PlanningPanel"]
	var cp = r.panels["ChoicePanel"]
	var mp = r.panels["MarketPanel"]
	var pl = r.panels["PlacementPanel"]
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var me_bot = Bots.make("normal", 99)
	if not ctrl.running and not ctrl.finished:
		ctrl.start()
	var steps := 0
	while not ctrl.finished and steps < max_steps and int(ctrl.m.turn) < stop_turn:
		steps += 1
		if mode != "drift":
			_flush(r)
		else:
			_record(r)
		var k: String = ctrl.waiting_kind
		var turn := int(ctrl.m.turn)
		var on: bool = TutorialScript.TURNS.has(turn) and r.dir.check(["on_script"])
		match k:
			"placement":
				if mode == "follow":
					check(pl.choose_cell(TutorialScript.RED_PLACE), "pick the marked hex")
					r.dir.evaluate()
					_flush(r)
					pl.set_facing(TutorialScript.RED_FACING)
					r.dir.evaluate()
					pl._on_confirm()
				else:
					pl._on_auto()
			"plan":
				check_eq(pp.player, HUMAN, "planning panel open")
				var plan: Array = ["", "", ""]
				if mode == "follow" and on:
					plan = TutorialScript.TURNS[turn]["red_plan"]
				elif mode == "follow":
					plan = me_bot.plan(ctrl.m, HUMAN)
				elif mode == "random":
					plan = RandomBot.plan(ctrl.m, HUMAN, rng)
				# Card by card in the order the steps ask (tick 3 first in turn 2).
				var order := [2, 0, 1] if turn == 2 else [0, 1, 2]
				for t in order:
					if plan[t] != "":
						check(pp.place_card(plan[t], t), "place %s" % plan[t])
						if mode != "drift":
							_flush(r)
				pp._submit()
			"choice":
				var c: Dictionary = ctrl.m.choice_for(HUMAN)
				check_eq(cp.player, HUMAN, "choice panel open")
				var ans: Dictionary = {}
				if mode == "follow" and TutorialScript.TURNS.has(turn) and TutorialScript.TURNS[turn].has("red_answer") \
						and r.dir.current_id() == "choice":
					ans = TutorialScript.TURNS[turn]["red_answer"]
				elif mode == "follow":
					ans = me_bot.answer(ctrl.m, c)
				elif mode == "random":
					ans = RandomBot.answer(ctrl.m, c, rng)
				if ans.is_empty():
					cp._on_decline()
				else:
					cp.select_card(str(ans["card"]))
					cp.select_slot(int(ans["slot"]))
					cp._on_confirm()
					if ctrl.waiting_kind == "choice":
						cp._on_decline()
			"shopping":
				check_eq(mp.shopper, HUMAN, "market open for the human")
				if mode == "follow" and TutorialScript.TURNS.has(turn) and r.dir.status.get("buy_salvos", "") != "skipped":
					for id in TutorialScript.TURNS[turn]["red_buys"]:
						var row: int = ctrl.m.market_row.find(id)
						if row >= 0 and ctrl.m.buy_error(HUMAN, row) == "":
							mp._try_buy(row)
							_flush(r)
				elif mode != "drift":
					for _n in range(2):
						var ok := []
						for row in range(ctrl.m.market_row.size()):
							if ctrl.m.buy_error(HUMAN, row) == "":
								ok.append(row)
						if ok.is_empty():
							break
						mp._try_buy(ok[rng.randi_range(0, ok.size() - 1)])
					_flush(r)
				mp._on_done()
			"playback":
				ctrl.playback_done()
			"":
				check(false, "stuck with nothing to answer (turn %d)" % turn)
				return
			_:
				check(false, "unexpected request %s" % k)
				return
	if mode != "drift":
		_flush(r)
	_record(r)


func _main_steps() -> Array:
	var out := []
	for s in TutorialSteps.STEPS:
		if str(s.get("track", "main")) == "main":
			out.append(s)
	return out


func _no_private(r: Rig) -> void:
	for e in r.public_events:
		check(not e.has("private_to"), "a private event reached the shared screen")


# ---------------------------------------------------------------- tests

## Follow every step: every main step (except the off-script variants)
## triggers and finishes as "done", in order; the tips for currents,
## terrain, collisions and catch-up all come up and are dismissed; the game
## reaches game over and the summary.
func test_ui_tutorial_follow_every_step() -> bool:
	var r := _rig()
	_drive(r, "follow")
	var d = r.dir
	check(r.ctrl.finished and r.ctrl.m.is_over(), "the game reached game over")
	var order := []
	for e in d.trail:
		if e[1] == "shown":
			order.append(e[0])
	for s in _main_steps():
		var id: String = s["id"]
		var st := str(d.status.get(id, ""))
		if str(s.get("variant", "")) == "off":
			check_eq(st, "skipped", "%s: off-script variant skipped" % id)
		elif id == "end":
			check_eq(st, "shown", "end shown")
		else:
			check_eq(st, "done", "%s finished as done" % id)
			check(id in order, "%s was shown" % id)
	# Main steps were shown in file order.
	var main_order := []
	for id in order:
		if id in d.main_ids:
			main_order.append(id)
	var expected := []
	for id in d.main_ids:
		if id in main_order:
			expected.append(id)
	check_eq(main_order, expected, "main steps shown in order")
	for id in ["tip_current", "tip_terrain", "tip_collision", "tip_catch_up"]:
		check_eq(str(d.status.get(id, "")), "done", "%s came up and was dismissed" % id)
	check_eq(str(d.status.get("tip_change_orders", "")), "covered", "Change Orders tip covered by the main step")
	# The scripted moments happened.
	check(d.flags.has("my_hit"), "a broadside of yours landed")
	check(d.flags.has("hit_me"), "Blue's broadside landed")
	check_eq(d.opponent.scripted_turns, [1, 2, 3], "Blue followed its script for turns 1-3")
	check(not d.opponent.scripted, "then Blue is an Easy bot")
	check(d._summary.visible, "the summary is shown")
	check(d.shown_text().contains("You're ready"), "summary text")
	check(r.targets_missing.is_empty(), "every step target found: %s" % str(r.targets_missing))
	check(TutorialPrefs.get_flag("finished"), "finished remembered")
	check(r.ctrl.m.replayable, "played through the Match API only")
	_no_private(r)
	r.free_all()
	check_eq(PlaybackPlayer.step_mode, false, "pause-each-tick restored")
	return true


## Ignore the advice: auto-place, lock in drifts every turn, never press
## Next, never buy. The game still ends, the end step shows, and no step is
## left hanging.
func test_ui_tutorial_ignoring_player_never_stuck() -> bool:
	var r := _rig()
	_drive(r, "drift")
	var d = r.dir
	check(r.ctrl.finished, "the game reached game over")
	check_eq(d.current_id(), "end", "the end step is showing")
	for id in d.main_ids:
		var st := str(d.status.get(id, ""))
		if id == "end":
			check_eq(st, "shown", "end shown")
		else:
			check(st in ["done", "expired", "skipped"], "%s resolved (%s)" % [id, st])
	check(d._summary.visible, "summary shown")
	_no_private(r)
	r.free_all()
	return true


## Sail elsewhere: random plans and buys, Next pressed. The script is
## dropped, the off-script variants show, and the game ends.
func test_ui_tutorial_off_script_player_gets_general_advice() -> bool:
	var r := _rig()
	_drive(r, "random")
	var d = r.dir
	check(r.ctrl.finished, "the game reached game over")
	check(not d.opponent.scripted, "Blue dropped the script")
	var off_shown := 0
	for s in _main_steps():
		if str(s.get("variant", "")) == "off" and str(d.status.get(s["id"], "")) in ["done", "expired"]:
			off_shown += 1
	check(off_shown >= 1, "general advice shown instead of the scripted steps (%d)" % off_shown)
	for id in d.main_ids:
		var st := str(d.status.get(id, ""))
		check(st in ["done", "expired", "skipped"] or id == "end", "%s resolved (%s)" % [id, st])
	check_eq(d.current_id(), "end", "end step")
	r.free_all()
	return true


## Skip tutorial: the cards go away for good, Blue drops its script, the
## game goes on to the end without a summary.
func test_ui_tutorial_skip() -> bool:
	var r := _rig()
	r.ctrl.start()
	check(r.dir.shown_text().contains("Welcome"), "welcome shown")
	r.dir._skip_btn.pressed.emit()
	check(r.dir._skip_row.visible, "skip asks first")
	r.dir.skip_tutorial()
	check(r.dir.skipped, "skipped")
	check_eq(r.dir.shown_text(), "", "nothing shown after skip")
	check(not r.dir._card.visible and not r.dir._tip.visible and not r.dir._show_btn.visible, "cards hidden")
	check(not r.dir.opponent.scripted, "Blue is an Easy bot")
	check_eq(PlaybackPlayer.step_mode, false, "pause-each-tick restored at once")
	_drive(r, "drift")
	check(r.ctrl.finished, "game over")
	check_eq(r.dir.shown_text(), "", "still nothing shown at the end")
	check(not r.dir._summary.visible, "no summary after skip")
	r.free_all()
	return true


## Hide tips: cards hidden, "Show tutorial tips" shown, the steps still
## follow the game; showing again brings the current step back.
func test_ui_tutorial_hide_tips() -> bool:
	var r := _rig()
	r.ctrl.start()
	r.dir.set_tips_hidden(true)
	check(not r.dir._card.visible and r.dir._show_btn.visible, "hidden, show button")
	r.dir.press_next()   # Welcome
	var pl = r.panels["PlacementPanel"]
	pl.choose_cell(TutorialScript.RED_PLACE)
	r.dir.evaluate()
	check_eq(r.dir.current_id(), "place_facing", "steps still progress while hidden")
	r.dir.set_tips_hidden(false)
	check(r.dir._card.visible, "card back")
	check(r.dir.shown_text().contains("Facing"), "current step shown")
	r.free_all()
	return true


## Settings > Gameplay > "Show tutorial tips": off -> the tutorial starts with
## its cards hidden (the steps still progress); Hide tips / Show tutorial tips
## write the setting back (one store, scripts/ui/common/settings.gd).
func test_ui_tutorial_tips_setting() -> bool:
	var r := _rig()
	check(TutorialPrefs.tips_shown(), "tips shown by default")
	check(not r.dir.tips_hidden, "default: tips shown")
	r.dir.set_tips_hidden(true)
	check(not TutorialPrefs.tips_shown(), "Hide tips saved")
	check_eq(bool(Settings.get_value("gameplay", "tutorial_tips")), false, "in the settings file")
	r.free_all()
	# _rig() clears the file; _rig_keep() keeps the setting (off) this time.
	TutorialPrefs.set_tips_shown(false)
	r = _rig_keep()
	r.ctrl.start()
	check(r.dir.tips_hidden, "setting off: starts hidden")
	check(not r.dir._card.visible and r.dir._show_btn.visible, "card hidden, Show tutorial tips button")
	r.dir.set_tips_hidden(false)
	check(TutorialPrefs.tips_shown(), "Show tutorial tips saved")
	check(r.dir._card.visible, "card back")
	r.free_all()
	return true


## No hidden info: two games identical in public up to turn 2's planning,
## where Blue's (still secret) turn-2 plans differ. Everything the tutorial
## showed until the reveal is identical.
func test_ui_tutorial_shows_no_hidden_info() -> bool:
	var other := [TutorialScript.COME_PORT, TutorialScript.FULL_AHEAD, TutorialScript.HEAVY_BROADSIDE]
	var a := _rig()
	var b := _rig({2: other})
	_drive(a, "follow", 2)
	_drive(b, "follow", 2)
	# Both now wait for turn 2's plan; play it the same way and compare up
	# to (not including) the reveal.
	for r in [a, b]:
		check_eq(r.ctrl.waiting_kind, "plan", "turn 2 planning")
		var pp = r.panels["PlanningPanel"]
		var plan: Array = TutorialScript.TURNS[2]["red_plan"]
		for t in [2, 0, 1]:
			pp.place_card(plan[t], t)
			_flush(r)
		_record(r)
	check_eq(a.texts, b.texts, "the tutorial showed the same thing whatever Blue planned")
	check_eq(a.dir.trail, b.dir.trail, "same steps")
	# The overlay never names a card of Blue's face-down plan that the human
	# isn't told about anyway.
	check(not a.dir.shown_text().contains("Heavy Broadside"), "Blue's planned Heavy Broadside not named")
	# After the reveal the games differ (sanity: the override took effect).
	a.panels["PlanningPanel"]._submit()
	b.panels["PlanningPanel"]._submit()
	check(a.ctrl.m.players[1].pos != b.ctrl.m.players[1].pos or a.ctrl.m.players[1].facing != b.ctrl.m.players[1].facing,
		"Blue's other plan was really played")
	a.free_all()
	b.free_all()
	return true


## The scripted opponent keeps to the bot API: its turns are logged actions
## and the game replays from the log.
func test_ui_tutorial_game_replays() -> bool:
	var r := _rig()
	_drive(r, "follow", 4)
	var m = r.ctrl.m
	check(m.replayable, "API only")
	var replay = Match.from_actions(JSON.parse_string(JSON.stringify(Match.to_json_safe(m.actions))))
	check(replay != null and replay.to_dict() == m.to_dict(), "replay matches")
	r.free_all()
	return true


## The setup menu suggests the tutorial once, on the first launch.
func test_ui_tutorial_first_launch_offer() -> bool:
	Settings.path = PREFS
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PREFS))
	var m1 = SetupMenu.new()
	m1._ready()
	check(m1.offer != null, "offered on first launch")
	check(m1.tutorial_button != null and m1.tutorial_button.text == "Tutorial", "Tutorial button")
	check(TutorialPrefs.was_offered(), "remembered")
	m1.close_offer()
	m1.free()
	var m2 = SetupMenu.new()
	m2._ready()
	check(m2.offer == null, "not offered again")
	m2.free()
	return true
