extends SceneTree
## Layout probe: plays the tutorial (the real game scene) inside a
## SubViewport sized like a window, following every step card, and checks on
## every frame that each visible notification (tutorial step card, tip card,
## "Show tutorial tips" button, end summary, market toast) lies fully inside
## the visible rect. Run by tests/unit/test_ui_layout.gd; also handy by hand.
##
##   godot --headless --fixed-fps 60 --path godot -s res://scripts/ui/debug/layout_probe.gd -- \
##       sizes=1280x720,2560x1440 stretch=expand cycle=0
##
## Arguments (all optional):
##   sizes=WxH,...   window sizes (default: a spread of common ones)
##   stretch=expand  emulate the project's canvas_items / expand stretch
##                   (the canvas is 1920x1080 grown to the window's aspect);
##                   stretch=disabled uses the window size as the canvas
##                   (HiDPI / no-stretch worst case, canvas below 1920 wide)
##   cycle=N         0: one game per size. N > 0: one game, switching to the
##                   next size every N frames (window resized mid-game)
##   shots=DIR       save a PNG of the viewport whenever the step, the tip or
##                   the toast changes (needs a windowed run, not --headless)
##   max_frames=N    give up after N frames per game (default 60000)
##   time_scale=X    Engine.time_scale while playing (default 6)
##   ui_scale=X      Settings > UI scale as a factor (1.5 = 150 %): the canvas
##                   shrinks by X, like the root window's content_scale_factor
##   screen=settings instead of the tutorial: per size, open the Settings
##                   screen from the setup menu, then in a hot-seat game the
##                   in-game Menu and its Settings screen, and check every
##                   visible control of them lies inside the visible rect
## Output: one "OFFSCREEN|..." line per (size, control, step) found off the
## visible rect, then "PROBE_DONE|games=..|checks=..|unfinished=..".

const TutorialScript = preload("res://scripts/ui/tutorial/tutorial_script.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const PlaybackPlayer = preload("res://scripts/ui/playback/playback_player.gd")
const Bots = preload("res://scripts/ai/bots.gd")

const DESIGN := Vector2(1920, 1080)
const DEFAULT_SIZES := ["1920x1080", "1600x900", "1280x720", "2560x1440", "1366x768", "3440x1440", "900x1400"]
const HUMAN := 0
## Frames to wait after any action before the next one (layout settles and
## is checked in between).
const SETTLE := 3

var sizes: Array = []
var stretch := "expand"
var cycle := 0
var shots := ""
var max_frames := 60000
var time_scale := 6.0
var ui_scale := 1.0
var screen := "tutorial"

var checks := 0
var offscreen := {}     # "size|name|step" -> line
var unfinished: Array = []

var _sv: SubViewport
var _game: Node
var _canvas := DESIGN
var _size_tag := ""
var _queue: Array = []
var _new_request := false
var _last_shot := ""
var _me_bot


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := str(a).split("=", true, 1)
		if kv.size() != 2:
			continue
		match kv[0]:
			"sizes": sizes = Array(kv[1].split(",", false))
			"stretch": stretch = kv[1]
			"cycle": cycle = int(kv[1])
			"shots": shots = kv[1]
			"max_frames": max_frames = int(kv[1])
			"time_scale": time_scale = float(kv[1])
			"ui_scale": ui_scale = maxf(0.25, float(kv[1]))
			"screen": screen = kv[1]
	if sizes.is_empty():
		sizes = DEFAULT_SIZES.duplicate()
	Settings.path = "user://layout_probe_settings.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.path))   # defaults
	PlaybackPlayer.speed = PlaybackPlayer.Speed.FAST
	Engine.time_scale = time_scale
	_main.call_deferred()


func _main() -> void:
	var games := 0
	if screen == "settings":
		for sz in sizes:
			await _probe_settings(sz)
		var ks := offscreen.keys()
		ks.sort()
		for k in ks:
			print(offscreen[k])
		print("PROBE_DONE|games=0|checks=%d|offscreen=%d|unfinished=" % [checks, ks.size()])
		quit(0)
		return
	if cycle > 0:
		games += 1
		await _play_game(sizes)
	else:
		for s in sizes:
			games += 1
			await _play_game([s])
	var keys := offscreen.keys()
	keys.sort()
	for k in keys:
		print(offscreen[k])
	print("PROBE_DONE|games=%d|checks=%d|offscreen=%d|unfinished=%s" % [games, checks, keys.size(), ",".join(unfinished)])
	quit(0)


static func parse_size(s: String) -> Vector2i:
	var p := s.split("x")
	return Vector2i(int(p[0]), int(p[1])) if p.size() == 2 else Vector2i(1920, 1080)


## The canvas (visible rect) a window of `win` px shows with the project's
## stretch settings (canvas_items, aspect expand, base 1920x1080).
## `scale` is the UI scale factor (content_scale_factor).
static func canvas_for(win: Vector2i, mode: String, scale: float = 1.0) -> Vector2:
	if mode != "expand":
		return (Vector2(win) / scale).round()
	var k := minf(win.x / DESIGN.x, win.y / DESIGN.y) * scale
	return (Vector2(win) / k).round()


func _set_size(s: String) -> void:
	var win := parse_size(s)
	_canvas = canvas_for(win, stretch, ui_scale)
	_size_tag = "%s/%s" % [s, stretch]
	if not is_equal_approx(ui_scale, 1.0):
		_size_tag += "/ui%d" % roundi(ui_scale * 100)
	_sv.size = win
	if stretch == "expand" or not is_equal_approx(ui_scale, 1.0):
		_sv.size_2d_override = Vector2i(_canvas)
		_sv.size_2d_override_stretch = true
	else:
		_sv.size_2d_override = Vector2i.ZERO
		_sv.size_2d_override_stretch = false


func _play_game(game_sizes: Array) -> void:
	_sv = SubViewport.new()
	_sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_sv.handle_input_locally = true
	get_root().add_child(_sv)
	_set_size(game_sizes[0])
	var cfg := TutorialScript.config()
	cfg["threaded_bots"] = false
	_game = load("res://scenes/game.tscn").instantiate()
	_game.config = cfg
	_sv.add_child(_game)
	_me_bot = Bots.make("normal", 99)
	_queue = []
	_new_request = false
	var ctrl = _game.controller
	ctrl.waiting_changed.connect(func(k, _i): if k != "": _new_request = true)
	var frame := 0
	var idle := 0
	var size_i := 0
	var end_frames := 0
	while frame < max_frames:
		await process_frame
		frame += 1
		if cycle > 0 and frame % cycle == 0 and game_sizes.size() > 1:
			size_i = (size_i + 1) % game_sizes.size()
			_set_size(game_sizes[size_i])
			idle = 0
			continue
		_check()
		idle += 1
		if idle < SETTLE:
			continue
		if ctrl.finished:
			end_frames += 1
			if end_frames > 20:
				break
			continue
		if _act():
			idle = 0
	if not ctrl.finished:
		unfinished.append(_size_tag)
	var d = _dir()
	var done := 0
	if d != null:
		for id in d.status:
			if str(d.status[id]) == "done":
				done += 1
	print("GAME|%s|turns=%d|frames=%d|steps_done=%d|summary=%s" % [_size_tag, int(ctrl.m.turn), frame, done, str(d != null and d._summary.visible)])
	_sv.queue_free()
	_sv = null
	_game = null
	await process_frame


func _dir():
	return _game.get_node_or_null("UI/Root/Tutorial")


## One driver action, the way a player following every step would; false
## when waiting (playback, a bot).
func _act() -> bool:
	var ctrl = _game.controller
	var d = _dir()
	if d != null and d.cur_shown and not d.tips_hidden and str(d.current_step().get("done", "")) == "next":
		return d.press_next()
	if d != null and d.tip_cur != "" and not d.tips_hidden:
		return d.dismiss_tip()
	var k: String = ctrl.waiting_kind
	if k == "playback":
		var pb = _game.get_node("Panels/Playback")
		if pb._waiting_continue:
			pb.continue_playback()
			return true
		return false
	if _new_request:
		_new_request = false
		_queue = _plan_actions(k)
	if not _queue.is_empty():
		var c: Callable = _queue.pop_front()
		c.call()
		return true
	return false


func _plan_actions(k: String) -> Array:
	var ctrl = _game.controller
	var ui := _game.get_node("UI/Root")
	var turn := int(ctrl.m.turn)
	var d = _dir()
	var on: bool = TutorialScript.TURNS.has(turn) and d != null and d.check(["on_script"])
	var out := []
	match k:
		"placement":
			var pl = ui.get_node("PlacementPanel")
			out.append(func(): pl.choose_cell(TutorialScript.RED_PLACE))
			out.append(func(): pl.set_facing(TutorialScript.RED_FACING))
			out.append(func(): pl._on_confirm())
		"plan":
			var pp = ui.get_node("PlanningPanel")
			var plan: Array = TutorialScript.TURNS[turn]["red_plan"] if on else _me_bot.plan(ctrl.m, HUMAN)
			var order := [2, 0, 1] if turn == 2 else [0, 1, 2]
			for t in order:
				if plan[t] != "":
					var id: String = plan[t]
					out.append(func(): pp.place_card(id, t))
			out.append(func(): pp._submit())
		"choice":
			var cp = ui.get_node("ChoicePanel")
			var ans: Dictionary = {}
			if on and TutorialScript.TURNS[turn].has("red_answer"):
				ans = TutorialScript.TURNS[turn]["red_answer"]
			else:
				ans = _me_bot.answer(ctrl.m, ctrl.m.choice_for(HUMAN))
			if ans.is_empty():
				out.append(func(): cp._on_decline())
			else:
				out.append(func(): cp.select_card(str(ans["card"])))
				out.append(func(): cp.select_slot(int(ans["slot"])))
				out.append(func(): cp._on_confirm())
				out.append(func(): if ctrl.waiting_kind == "choice": cp._on_decline())
		"shopping":
			var mp = ui.get_node("MarketPanel")
			var buys: Array = TutorialScript.TURNS[turn]["red_buys"] if on else []
			if not on:
				var row := _best_row(ctrl.m)
				if row >= 0:
					buys = [ctrl.m.market_row[row]]
			for id in buys:
				var cid: String = id
				out.append(func():
					var row: int = ctrl.m.market_row.find(cid)
					if row >= 0 and ctrl.m.buy_error(HUMAN, row) == "":
						mp._try_buy(row))
			out.append(func(): mp._on_done())
	return out


## The dearest affordable market card (a simple, deterministic shopper).
static func _best_row(m) -> int:
	var best := -1
	var best_cost := -1
	for row in range(m.market_row.size()):
		if m.buy_error(HUMAN, row) == "":
			var c := int(m.db.cards[m.market_row[row]].get("cost", 0))
			if c > best_cost:
				best = row
				best_cost = c
	return best


## The notification and overlay controls to keep on screen: [name, Control].
func _notes() -> Array:
	var out := []
	var d = _dir()
	if d != null:
		out.append(["StepCard", d._card])
		out.append(["TipCard", d._tip])
		out.append(["ShowTips", d._show_btn])
		if d._summary.visible:
			for c in d._summary.find_children("*", "PanelContainer", true, false):
				out.append(["Summary", c])
	var mp = _game.get_node_or_null("UI/Root/MarketPanel")
	if mp != null and mp._toast != null:
		out.append(["MarketToast", mp._toast])
	return out


func _check() -> void:
	var vr := Rect2(Vector2.ZERO, _canvas)
	var d = _dir()
	var step: String = d.current_id() if d != null else "?"
	if step == "":
		step = "turn%d" % int(_game.controller.m.turn)
	if d != null and d.tip_cur != "":
		step += "+" + str(d.tip_cur)
	var shot_key := step
	for spec in _notes():
		var c: Control = spec[1]
		if c == null or not c.is_visible_in_tree():
			continue
		checks += 1
		var r := c.get_global_rect()
		if spec[0] == "MarketToast":
			shot_key += "|toast%d" % int(r.position.x)
		if not vr.grow(0.5).encloses(r):
			var key := "%s|%s|%s" % [_size_tag, spec[0], step]
			if not offscreen.has(key):
				offscreen[key] = "OFFSCREEN|%s|%s|%s|rect=%s|visible=%s" % [_size_tag, spec[0], step, str(r), str(vr)]
	if shots != "" and shot_key != _last_shot:
		_last_shot = shot_key
		_save_shot(step + ("_toast" if shot_key.contains("|toast") else ""))


func _save_shot(step: String) -> void:
	await process_frame   # let the frame render first
	if _sv == null:
		return
	var tex := _sv.get_texture()
	if tex == null:
		return
	var img := tex.get_image()
	if img == null:
		return
	DirAccess.make_dir_recursive_absolute(shots)
	var fn := "%s/%s_%05d_%s.png" % [shots, _size_tag.replace("/", "_"), Time.get_ticks_msec() % 100000, step.replace("+", "_").replace("|", "_")]
	img.save_png(fn)


# ---------------------------------------------------------------- settings screen

func _wait(n: int) -> void:
	for _k in range(n):
		await process_frame


## Every visible Control under `top` (itself included) must lie inside the
## visible rect; full-screen dims and containers are checked too.
func _check_tree(top: Control, step: String) -> void:
	var vr := Rect2(Vector2.ZERO, _canvas)
	var all: Array = [top]
	all.append_array(top.find_children("*", "Control", true, false))
	for c in all:
		if not (c as Control).is_visible_in_tree():
			continue
		checks += 1
		var r: Rect2 = c.get_global_rect()
		if not vr.grow(0.5).encloses(r):
			var path := str(top.get_path_to(c))
			var key := "%s|%s|%s" % [_size_tag, path, step]
			if not offscreen.has(key):
				offscreen[key] = "OFFSCREEN|%s|%s|%s|rect=%s|visible=%s" % [_size_tag, path, step, str(r), str(vr)]
	if shots != "":
		await _save_shot(step)


func _probe_settings(sz: String) -> void:
	_sv = SubViewport.new()
	_sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_sv.handle_input_locally = true
	get_root().add_child(_sv)
	_set_size(sz)
	# From the setup menu.
	var menu: Control = load("res://scenes/menu.tscn").instantiate()
	_sv.add_child(menu)
	await _wait(SETTLE)
	menu.close_offer()
	await _wait(SETTLE)
	await _check_tree(menu.find_child("Outer", true, false), "menu")
	var st: Control = menu.open_settings()
	await _wait(SETTLE * 2)
	await _check_tree(st.panel, "menu_settings")
	menu.queue_free()
	await _wait(2)
	# In a hot-seat game: the Menu, then Settings.
	_game = load("res://scenes/game.tscn").instantiate()
	_game.config = {"player_count": 2, "map": "map1", "seats": ["human", "normal"],
		"manual_placement": true, "threaded_bots": false, "seed": 7}
	_sv.add_child(_game)
	await _wait(30)
	var hud = _game.get_node("UI/Root/Hud")
	var gm = hud.open_game_menu()
	await _wait(SETTLE * 2)
	await _check_tree(gm.menu_panel.find_child("Panel", true, false), "game_menu")
	gm.open_settings()
	await _wait(SETTLE * 2)
	await _check_tree(gm.settings.panel, "game_settings")
	gm.close()
	await _wait(2)
	print("SETTINGS|%s|checks=%d" % [_size_tag, checks])
	_sv.queue_free()
	_sv = null
	_game = null
	await process_frame
