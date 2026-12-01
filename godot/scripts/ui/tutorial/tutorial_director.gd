extends Control
## Tutorial director and overlay (M5 T1). Added under UI/Root by game_scene.gd
## when the config holds "tutorial": true (see TutorialScript.config()).
##
## It walks the step list of tutorial_steps.gd (data; format in
## scripts/ui/README.md, "Tutorial"): one main track (shown in order, each
## step waits for its `when`, then for `done` or the Next button; a step
## whose context ends expires, and a step whose turn is past is skipped, so
## the player can never get stuck) and tips (shown once, whenever their
## `when` first holds, one at a time).
##
## What it may read (no rules, no hidden info): the controller's waiting
## state and signals, PUBLIC events (events_logged), the public view
## (m.player_view(-1), or controller.playback_view while a turn plays back),
## the human's own hand and plan (m.player_view(HUMAN).me, the planning and
## choice panels) and m.preview_plan(HUMAN, own plan). It never reads another
## player's hand or plan. Blue's scripted turns are played by
## tutorial_opponent.gd through the normal bot seat.
##
## UI (own CanvasLayer, above the panels): the step card at the left under
## the HUD strips (title, text, Next, Hide tips, Skip tutorial), a tip card
## under it (Got it), a pulsing outline (and arrow) around the step's target,
## "Show tips" while hidden, and the end summary.
## Use via: const TutorialDirector = preload("res://scripts/ui/tutorial/tutorial_director.gd")

const TutorialSteps = preload("res://scripts/ui/tutorial/tutorial_steps.gd")
const TutorialScript = preload("res://scripts/ui/tutorial/tutorial_script.gd")
const TutorialOpponent = preload("res://scripts/ui/tutorial/tutorial_opponent.gd")
const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")
const PlaybackPlayer = preload("res://scripts/ui/playback/playback_player.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")
const Hex = preload("res://scripts/core/hex.gd")
const Bots = preload("res://scripts/ai/bots.gd")

const HUMAN := TutorialScript.HUMAN
const OPP := TutorialScript.OPPONENT
const CARD_W := 430.0
const GLOW := Color(1.0, 0.86, 0.3)

signal step_shown(id: String)
signal step_finished(id: String, how: String)

var controller
var board_view
## name -> node: PlanningPanel, ChoicePanel, MarketPanel, PlacementPanel, Hud, Playback.
var panels: Dictionary = {}
var opponent

## Step dicts (main and tips, in file order).
var steps: Array = []
var main_ids: Array = []
## Index into main_ids of the current main step, and whether it is shown.
var cur := 0
var cur_shown := false
## id -> "shown" | "done" | "expired" | "skipped" | "queued" | "covered"
var status: Dictionary = {}
## Every change, in order: [id, what] (tests read it).
var trail: Array = []
var tip_queue: Array = []
var tip_cur := ""
var _tip_turn := 0
## The player pressed Skip tutorial.
var skipped := false
## "Hide tips": cards and highlights hidden (the steps still progress).
## Starts from Settings > Gameplay > "Show tutorial tips"; the Hide tips /
## Show tutorial tips buttons write that setting back.
var tips_hidden := false
var game_ended := false
## Seen in public events so far: "pushed", "collision", "terrain", "mine",
## "steal", "my_hit", "hit_me".
var flags: Dictionary = {}

var _locked_turn := -1
var _shopped_turn := -1
var _choice_turn := -1
var _buys: Dictionary = {}       # turn -> [card ids the human bought]
var _script_turn := -1           # turn whose start matched the script
var _preview_flags: Dictionary = {}
var _prev_step_mode := false
var _step_mode_set := false
var _poll := 0.0
var _pub_cache: Dictionary = {}
var _hand_cache: Array = []
var _pulse := 0.0

var _layer: CanvasLayer
var _root: Control
var _card: PanelContainer
var _card_title: Label
var _card_text: Label
var _next: Button
var _hide_btn: Button
var _skip_btn: Button
var _skip_row: HBoxContainer
var _normal_row: HBoxContainer
var _tip: PanelContainer
var _tip_title: Label
var _tip_text: Label
var _show_btn: Button
var _glow: Control
var _summary: Control
var _summary_title: Label
var _summary_text: Label


func _init() -> void:
	steps = TutorialSteps.STEPS.duplicate(true)
	for s in steps:
		if str(s.get("track", "main")) == "main":
			main_ids.append(s["id"])


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	var root := get_parent()
	for n in ["PlanningPanel", "ChoicePanel", "MarketPanel", "PlacementPanel", "Hud"]:
		if not panels.has(n) and root != null and root.get_node_or_null(n) != null:
			panels[n] = root.get_node(n)
	if not panels.has("Playback") and root != null:
		var game := root.get_parent().get_parent() if root.get_parent() != null else null
		if game != null and game.get_node_or_null("Panels/Playback") != null:
			panels["Playback"] = game.get_node("Panels/Playback")
	# Blue plays the scripted opening, then as an Easy bot.
	opponent = TutorialOpponent.new(Bots.seat_seed(int(controller.config.get("seed", TutorialScript.SEED)), OPP))
	if controller.get("bots") is Array and controller.bots.size() > OPP:
		controller.bots[OPP] = opponent
	controller.can_rematch = false
	controller.waiting_changed.connect(_on_waiting_changed)
	controller.request_closed.connect(_on_request_closed)
	controller.events_logged.connect(_on_events)
	controller.turn_started.connect(_on_turn_started)
	controller.game_over.connect(_on_game_over)
	controller.state_changed.connect(evaluate)
	for n in ["PlanningPanel", "ChoicePanel"]:
		if panels.has(n) and panels[n].has_signal("plan_changed"):
			panels[n].plan_changed.connect(_on_plan_changed)
	tips_hidden = not TutorialPrefs.tips_shown()
	# Pause between ticks during the scripted turns, so each tick can be read.
	_prev_step_mode = PlaybackPlayer.step_mode
	PlaybackPlayer.step_mode = true
	_step_mode_set = true
	evaluate()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()


func _notification(what: int) -> void:
	if what == NOTIFICATION_EXIT_TREE or what == NOTIFICATION_PREDELETE:
		_restore_step_mode()


func _restore_step_mode() -> void:
	if _step_mode_set:
		_step_mode_set = false
		PlaybackPlayer.step_mode = _prev_step_mode


# ---------------------------------------------------------------- signals

func _on_waiting_changed(kind: String, _i: int) -> void:
	# A closing request (kind "") is followed by request_closed, which
	# records what was answered before the steps are checked.
	if kind != "":
		evaluate()


func _on_request_closed(kind: String, i: int) -> void:
	if i == HUMAN:
		match kind:
			"plan":
				_locked_turn = int(controller.m.turn)
			"shopping":
				_shopped_turn = int(controller.m.turn)
			"choice":
				_choice_turn = int(controller.m.turn)
	evaluate()


func _on_turn_started(t: int) -> void:
	_script_turn = t if TutorialScript.positions_match(controller.m.player_view(-1), t) else -1
	_preview_flags = {}
	if t > TutorialScript.LAST_SCRIPTED_TURN:
		_restore_step_mode()
	evaluate()


func _on_game_over(_w: Array) -> void:
	game_ended = true
	_restore_step_mode()
	evaluate()


## Public events only (events_logged): flags for the tips, the human's buys.
func _on_events(events: Array) -> void:
	var by_tick := {}
	for e in events:
		if e.has("private_to"):
			continue   # never happens (the controller sends public events); be safe
		var t := str(e.get("type", ""))
		match t:
			"move":
				if bool(e.get("pushed", false)):
					flags["pushed"] = true
				if str(e.get("push_blocked", "")) != "":
					flags["terrain"] = true
			"collision":
				flags["collision"] = true
			"mine_hit", "mine_placed":
				flags["mine"] = true
			"steal":
				flags["steal"] = true
			"hit":
				if int(e.get("source", -1)) == HUMAN:
					flags["my_hit"] = true
				if int(e.get("target", -1)) == HUMAN:
					flags["hit_me"] = true
			"buy":
				if int(e.get("player", -1)) == HUMAN:
					var turn := int(e.get("turn", 0))
					if not _buys.has(turn):
						_buys[turn] = []
					_buys[turn].append(str(e.get("card", "")))
		if e.has("tick") and t in ["hit", "collision", "mine_hit", "damage"]:
			var k := int(e["tick"])
			if not by_tick.has(k):
				by_tick[k] = []
			by_tick[k].append(e)
	# Damage nobody's shot, collision or mine explains: terrain (island,
	# reef, board edge). Read from the events, not worked out from rules.
	for k in by_tick:
		var explained := {}
		for e in by_tick[k]:
			match str(e["type"]):
				"hit":
					explained[int(e["target"])] = true
				"collision":
					for p in e.get("players", []):
						explained[int(p)] = true
				"mine_hit":
					explained[int(e["player"])] = true
		for e in by_tick[k]:
			if str(e["type"]) == "damage" and not explained.has(int(e["player"])):
				flags["terrain"] = true
	evaluate()


func _on_plan_changed(player: int, plan: Array) -> void:
	if player != HUMAN:
		return
	_preview_flags = {}
	for e in controller.m.preview_plan(HUMAN, plan):
		if e.get("pushed_to") != null:
			_preview_flags["push"] = true
		if not e.get("hazards", []).is_empty():
			_preview_flags["hazard"] = true
		if not e.get("fire_sides", []).is_empty():
			_preview_flags["fires"] = true
	evaluate()


# ---------------------------------------------------------------- state readers

## Public view: the pre-playback view while a turn plays back (no spoilers).
## Cached for one evaluate() (player_view() copies the whole history).
func _public() -> Dictionary:
	if controller.playback_view is Dictionary and not controller.playback_view.is_empty():
		return controller.playback_view
	if _pub_cache.is_empty():
		_pub_cache = controller.m.player_view(-1)
	return _pub_cache


## The human's own hand (private to the human, who is the only one at the
## screen): a copy, never another player's.
func _own_hand() -> Array:
	if _hand_cache.is_empty():
		_hand_cache = controller.m.players[HUMAN].hand.duplicate()
	return _hand_cache


func _turn() -> int:
	return int(controller.m.turn)


func _waiting(kind: String) -> bool:
	return controller.waiting_kind == kind and (kind == "playback" or controller.waiting_player == HUMAN)


func _player_pub(view: Dictionary, i: int) -> Dictionary:
	var ps: Array = view.get("players", [])
	return ps[i] if i < ps.size() else {}


## Evaluates one condition (see scripts/ui/README.md, "Tutorial").
func check(c) -> bool:
	if not (c is Array) or c.is_empty():
		return true
	var name := str(c[0])
	match name:
		"not":
			return not check(c[1])
		"any":
			for k in range(1, c.size()):
				if check(c[k]):
					return true
			return false
		"never":
			return false
		"waiting":
			return _waiting(str(c[1]))
		"phase":
			return str(_public().get("phase_name", "")) == str(c[1])
		"turn":
			return _turn() == int(c[1])
		"turn_min":
			return _turn() >= int(c[1])
		"on_script":
			if _script_turn != _turn() or not TutorialScript.TURNS.has(_turn()):
				return false
			var hand := _own_hand()
			for id in TutorialScript.TURNS[_turn()].get("red_needs", []):
				if not (id in hand):
					return false
			return opponent == null or opponent.scripted
		"slot":
			var pp = panels.get("PlanningPanel")
			return pp != null and pp.player == HUMAN and pp.slots[int(c[1])] == str(c[2])
		"cell_chosen":
			var pl = panels.get("PlacementPanel")
			return pl != null and pl.player == HUMAN and pl.cell != null
		"placed":
			return HUMAN in _public().get("placed", []) or float(HUMAN) in _public().get("placed", [])
		"locked":
			return _locked_turn == _turn()
		"shopped":
			return _shopped_turn == _turn()
		"choice_done":
			return _choice_turn == _turn()
		"bought":
			return str(c[1]) in _buys.get(_turn(), [])
		"bought_any":
			return not _buys.get(_turn(), []).is_empty()
		"coin_min":
			return int(_player_pub(_public(), HUMAN).get("coin", 0)) >= int(c[1])
		"in_row":
			return str(c[1]) in _public().get("market_row", [])
		"has_choice_card":
			# The human's own open choice (private to the human, the only
			# player at this screen).
			return _waiting("choice") and str(c[1]) in controller.m.choice_for(HUMAN).get("cards", [])
		"seen":
			return flags.has(str(c[1]))
		"preview":
			return _waiting("plan") and _preview_flags.has(str(c[1]))
		"hull_le":
			for p in _public().get("players", []):
				if bool(p.get("alive", false)) and int(p.get("hull", 99)) <= int(c[1]):
					return true
			return false
		"game_over":
			return game_ended
		"step_shown":
			return str(status.get(str(c[1]), "")) in ["shown", "done", "expired"]
	push_warning("tutorial: unknown condition %s" % str(c))
	return false


func check_all(conds) -> bool:
	if not (conds is Array):
		return true
	for c in conds:
		if not check(c):
			return false
	return true


func _step(id: String) -> Dictionary:
	for s in steps:
		if s["id"] == id:
			return s
	return {}


## The current main step ({} once past the end).
func current_step() -> Dictionary:
	return _step(main_ids[cur]) if cur < main_ids.size() else {}


func current_id() -> String:
	return str(current_step().get("id", "")) if cur_shown else ""


# ---------------------------------------------------------------- evaluation

func evaluate() -> void:
	if controller == null or controller.m == null:
		return
	_pub_cache = {}
	_hand_cache = []
	_eval_main()
	_eval_tips()
	_refresh_view()


func _mark(id: String, what: String) -> void:
	status[id] = what
	trail.append([id, what])
	if what == "shown":
		step_shown.emit(id)
	elif what in ["done", "expired", "skipped", "covered"]:
		step_finished.emit(id, what)


## A step whose turn is past (or any step but the game-over ones once the
## game is over) can no longer happen: it is skipped.
func _stale(s: Dictionary) -> bool:
	if game_ended and not _mentions(s.get("when", []), "game_over"):
		return true
	return s.has("turn") and _turn() > int(s["turn"])


func _mentions(conds: Array, name: String) -> bool:
	for c in conds:
		if c is Array and not c.is_empty() and str(c[0]) == name:
			return true
	return false


func _eval_main() -> void:
	var guard := 0
	while cur < main_ids.size() and guard < 500:
		guard += 1
		var s := current_step()
		var id := str(s["id"])
		if not cur_shown:
			if _stale(s):
				_advance(id, "skipped")
				continue
			if not check_all(s.get("when", [])):
				# A step only waits while no later step is ready: if the game
				# has moved past its moment (e.g. the planning it belongs to
				# closed), it is skipped.
				if _later_ready():
					_advance(id, "skipped")
					continue
				return
			if not check_all(s.get("if", [])):
				_advance(id, "skipped")
				continue
			cur_shown = true
			_mark(id, "shown")
			if id == "end":
				_on_end_shown()
			continue
		var done = s.get("done", "next")
		if done is Array and check_all(done):
			_advance(id, "done")
			continue
		if not check_all(s.get("when", [])):
			_advance(id, "expired")
			continue
		return


## True when a main step after the current one could show now.
func _later_ready() -> bool:
	for j in range(cur + 1, main_ids.size()):
		var s := _step(main_ids[j])
		if not _stale(s) and check_all(s.get("when", [])):
			return true
	return false


func _advance(id: String, how: String) -> void:
	_mark(id, how)
	cur += 1
	cur_shown = false


func _eval_tips() -> void:
	for s in steps:
		if str(s.get("track", "main")) != "tip" or status.has(s["id"]):
			continue
		if s.has("unless") and check_all(s["unless"]):
			_mark(s["id"], "covered")
		elif check_all(s.get("when", [])):
			_mark(s["id"], "queued")
			tip_queue.append(s["id"])
	if tip_cur != "" and _turn() > _tip_turn + 1:
		_mark(tip_cur, "expired")
		tip_cur = ""
	if tip_cur == "" and not tip_queue.is_empty():
		tip_cur = tip_queue.pop_front()
		_tip_turn = _turn()
		_mark(tip_cur, "shown")


## Next button of the current main step (only for `done: "next"` steps).
func press_next() -> bool:
	var s := current_step()
	if not cur_shown or not (str(s.get("done", "")) == "next"):
		return false
	_advance(str(s["id"]), "done")
	evaluate()
	return true


## "Got it" on the tip card.
func dismiss_tip() -> bool:
	if tip_cur == "":
		return false
	_mark(tip_cur, "done")
	tip_cur = ""
	evaluate()
	return true


## Skip tutorial: hide everything for good; Blue becomes an Easy bot.
func skip_tutorial() -> void:
	if skipped:
		return
	skipped = true
	if opponent != null:
		opponent.drop_script()
	_restore_step_mode()
	trail.append(["tutorial", "skipped"])
	_refresh_view()


func set_tips_hidden(on: bool, remember: bool = true) -> void:
	tips_hidden = on
	if remember:
		TutorialPrefs.set_tips_shown(not on)
	_refresh_view()


## Placeholders in step text.
func fill_text(t: String) -> String:
	_pub_cache = {}
	var v := _public()
	return t.replace("{coin}", str(int(_player_pub(v, HUMAN).get("coin", 0)))) \
		.replace("{hull}", str(int(_player_pub(v, HUMAN).get("hull", 0)))) \
		.replace("{opp_hull}", str(int(_player_pub(v, OPP).get("hull", 0))))


## What the cards show now ("" when nothing): for tests.
func shown_text() -> String:
	var parts := []
	if not skipped:
		if cur_shown:
			var s := current_step()
			parts.append("%s: %s" % [s["title"], fill_text(str(s["text"]))])
		if tip_cur != "":
			var t := _step(tip_cur)
			parts.append("%s: %s" % [t["title"], fill_text(str(t["text"]))])
		if _summary != null and _summary.visible:
			parts.append("%s: %s" % [_summary_title.text, _summary_text.text])
	return "\n".join(PackedStringArray(parts))


# ---------------------------------------------------------------- targets

## The Control a target key points at (null if none / not showing).
## "a|b": the first alternative that is showing.
func target_node(key: String) -> Control:
	if key == "":
		return null
	if key.contains("|"):
		for alt in key.split("|"):
			var found := target_node(alt)
			if found != null:
				return found
		return null
	var head := key.get_slice(":", 0)
	var arg := key.substr(head.length() + 1) if key.contains(":") else ""
	var n: Control = null
	match head:
		"planning.hand":
			n = _prop(panels.get("PlanningPanel"), "_hand_zone")
		"planning.slots":
			n = _prop(panels.get("PlanningPanel"), "_slot_row")
		"planning.slot":
			var ts = _prop(panels.get("PlanningPanel"), "_tick_slots")
			n = ts[int(arg)] if ts is Array and ts.size() > int(arg) else null
		"planning.card":
			var hs = _prop(panels.get("PlanningPanel"), "_hand_slots")
			for s in (hs if hs is Array else []):
				if is_instance_valid(s) and s.card_id == arg:
					n = s
					break
		"planning.lock":
			n = _prop(panels.get("PlanningPanel"), "_lock")
		"placement.compass":
			n = _prop(panels.get("PlacementPanel"), "_picker")
		"placement.confirm":
			n = _prop(panels.get("PlacementPanel"), "_confirm")
		"market.card":
			var mp = panels.get("MarketPanel")
			var cards = _prop(mp, "_slot_cards")
			var k: int = controller.m.market_row.find(arg)
			n = cards[k] if cards is Array and k >= 0 and k < cards.size() and cards[k] != null else null
		"market.row":
			n = _prop(panels.get("MarketPanel"), "_row")
		"market.done":
			n = _prop(panels.get("MarketPanel"), "_done")
		"market.order":
			n = _prop(panels.get("MarketPanel"), "_order_box")
		"market.shopper":
			n = _prop(panels.get("MarketPanel"), "_shopper_label")
		"market.discard":
			n = _prop(panels.get("MarketPanel"), "_discard_btn")
		"choice.card":
			var cp = panels.get("ChoicePanel")
			if cp != null:
				for c in cp.find_children("Hand*", "", true, false):
					if c.get("card_id") == arg:
						n = c
						break
		"choice.confirm":
			n = _prop(panels.get("ChoicePanel"), "_confirm")
		"hud.players":
			n = _prop(panels.get("Hud"), "_left")
		"playback.bar":
			n = _prop(panels.get("Playback"), "_bar")
	if n != null and (not is_instance_valid(n) or not _showing(n)):
		return null
	return n


## Visible on screen (outside the tree, as in tests: every ancestor visible).
static func _showing(n: CanvasItem) -> bool:
	if n.is_inside_tree():
		return n.is_visible_in_tree()
	var x: Node = n
	while x != null:
		if x is CanvasItem and not x.visible:
			return false
		x = x.get_parent()
	return true


## A board hex target "board.cell:q,r" -> the cell, else null.
func target_cell(key: String):
	key = key.get_slice("|", 0)
	if not key.begins_with("board.cell:"):
		return null
	var p := key.substr(11).split(",")
	return Vector2i(int(p[0]), int(p[1])) if p.size() == 2 else null


func _prop(obj, prop: String):
	if obj == null or not is_instance_valid(obj):
		return null
	return obj.get(prop)


# ---------------------------------------------------------------- view

func _build() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 4
	add_child(_layer)
	_root = Control.new()
	_root.name = "TutorialRoot"
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.theme = UiTheme.get_theme()
	_layer.add_child(_root)

	_glow = _Glow.new()
	_glow.director = self
	_glow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_glow)

	_card = _panel(Color(0.85, 0.68, 0.3))
	_card.name = "StepCard"
	_root.add_child(_card)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	_card.add_child(v)
	var head := HBoxContainer.new()
	v.add_child(head)
	var tag := Label.new()
	tag.text = "TUTORIAL"
	tag.add_theme_font_size_override("font_size", 14)
	tag.add_theme_color_override("font_color", Color(0.7, 0.66, 0.56))
	head.add_child(tag)
	_card_title = Label.new()
	_card_title.name = "Title"
	_card_title.add_theme_font_size_override("font_size", 26)
	_card_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(_card_title)
	_card_text = Label.new()
	_card_text.name = "Text"
	_card_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_card_text.custom_minimum_size = Vector2(CARD_W - 32, 0)
	_card_text.add_theme_font_size_override("font_size", 19)
	v.add_child(_card_text)
	_normal_row = HBoxContainer.new()
	_normal_row.add_theme_constant_override("separation", 8)
	v.add_child(_normal_row)
	_next = Button.new()
	_next.name = "Next"
	_next.text = "Next"
	_next.custom_minimum_size = Vector2(96, 40)
	_next.focus_mode = Control.FOCUS_NONE
	ButtonStyle.apply(_next, ButtonStyle.PRIMARY)
	_next.pressed.connect(press_next)
	_normal_row.add_child(_next)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_normal_row.add_child(sp)
	_hide_btn = Button.new()
	_hide_btn.name = "HideTips"
	_hide_btn.text = "Hide tips"
	_hide_btn.focus_mode = Control.FOCUS_NONE
	_hide_btn.add_theme_font_size_override("font_size", 17)
	_hide_btn.tooltip_text = "Fold the tutorial away (it keeps following the game)"
	ButtonStyle.apply(_hide_btn)
	_hide_btn.pressed.connect(func(): set_tips_hidden(true))
	_normal_row.add_child(_hide_btn)
	_skip_btn = Button.new()
	_skip_btn.name = "SkipTutorial"
	_skip_btn.text = "Skip tutorial"
	_skip_btn.focus_mode = Control.FOCUS_NONE
	_skip_btn.add_theme_font_size_override("font_size", 17)
	ButtonStyle.apply(_skip_btn)
	_skip_btn.pressed.connect(func(): _show_skip_confirm(true))
	_normal_row.add_child(_skip_btn)
	_skip_row = HBoxContainer.new()
	_skip_row.add_theme_constant_override("separation", 8)
	_skip_row.visible = false
	v.add_child(_skip_row)
	var q := Label.new()
	q.text = "Skip? Blue plays on as an Easy bot."
	q.add_theme_font_size_override("font_size", 17)
	q.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	q.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_skip_row.add_child(q)
	var yes := Button.new()
	yes.name = "ConfirmSkip"
	yes.text = "Skip"
	yes.focus_mode = Control.FOCUS_NONE
	ButtonStyle.apply(yes, ButtonStyle.PRIMARY)
	yes.pressed.connect(skip_tutorial)
	_skip_row.add_child(yes)
	var no := Button.new()
	no.text = "Keep it"
	no.focus_mode = Control.FOCUS_NONE
	ButtonStyle.apply(no)
	no.pressed.connect(func(): _show_skip_confirm(false))
	_skip_row.add_child(no)

	_tip = _panel(Color(0.45, 0.75, 0.95))
	_tip.name = "TipCard"
	_root.add_child(_tip)
	var tv := VBoxContainer.new()
	tv.add_theme_constant_override("separation", 6)
	_tip.add_child(tv)
	_tip_title = Label.new()
	_tip_title.add_theme_font_size_override("font_size", 22)
	_tip_title.add_theme_color_override("font_color", Color(0.6, 0.85, 1.0))
	tv.add_child(_tip_title)
	_tip_text = Label.new()
	_tip_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tip_text.custom_minimum_size = Vector2(CARD_W - 32, 0)
	_tip_text.add_theme_font_size_override("font_size", 18)
	tv.add_child(_tip_text)
	var got := Button.new()
	got.name = "GotIt"
	got.text = "Got it"
	got.focus_mode = Control.FOCUS_NONE
	got.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	ButtonStyle.apply(got)
	got.pressed.connect(dismiss_tip)
	tv.add_child(got)

	_show_btn = Button.new()
	_show_btn.name = "ShowTips"
	_show_btn.text = "Show tutorial tips"
	_show_btn.focus_mode = Control.FOCUS_NONE
	ButtonStyle.apply(_show_btn, ButtonStyle.PRIMARY)
	_show_btn.pressed.connect(func(): set_tips_hidden(false))
	_root.add_child(_show_btn)

	_build_summary()
	_refresh_view()


func _panel(border: Color) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.08, 0.12, 0.97)
	sb.set_corner_radius_all(10)
	sb.set_content_margin_all(16)
	sb.border_color = border
	sb.set_border_width_all(3)
	sb.shadow_color = Color(0, 0, 0, 0.5)
	sb.shadow_size = 8
	p.add_theme_stylebox_override("panel", sb)
	p.custom_minimum_size = Vector2(CARD_W, 0)
	p.size = Vector2(CARD_W, 0)
	return p


func _build_summary() -> void:
	_summary = Control.new()
	_summary.name = "Summary"
	_summary.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_summary.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_summary)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_summary.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_summary.add_child(center)
	var p := _panel(UiTheme.ACCENT)
	p.custom_minimum_size = Vector2(640, 0)
	center.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 16)
	p.add_child(v)
	_summary_title = Label.new()
	_summary_title.add_theme_font_size_override("font_size", 40)
	_summary_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	_summary_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(_summary_title)
	_summary_text = Label.new()
	_summary_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary_text.custom_minimum_size = Vector2(600, 0)
	_summary_text.add_theme_font_size_override("font_size", 21)
	v.add_child(_summary_text)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	v.add_child(row)
	var menu := Button.new()
	menu.name = "SetupMenu"
	menu.text = "Setup menu"
	menu.custom_minimum_size = Vector2(180, 52)
	ButtonStyle.apply(menu, ButtonStyle.PRIMARY)
	menu.pressed.connect(func(): SceneRouter.goto_menu(get_tree()))
	row.add_child(menu)
	var again := Button.new()
	again.name = "Again"
	again.text = "Tutorial again"
	again.custom_minimum_size = Vector2(180, 52)
	ButtonStyle.apply(again)
	again.pressed.connect(func(): SceneRouter.goto_tutorial(get_tree()))
	row.add_child(again)
	var board := Button.new()
	board.name = "ViewResults"
	board.text = "Results"
	board.tooltip_text = "Close this and look at the results and the final position"
	board.custom_minimum_size = Vector2(140, 52)
	ButtonStyle.apply(board)
	board.pressed.connect(func(): _summary.visible = false)
	row.add_child(board)
	_summary.visible = false


func _on_end_shown() -> void:
	TutorialPrefs.mark_finished()
	var v: Dictionary = controller.m.player_view(-1)
	var winners: Array = v.get("winners", [])
	var won := winners.has(HUMAN) or winners.has(float(HUMAN))
	if won and winners.size() == 1:
		_summary_title.text = "Victory!"
	elif won:
		_summary_title.text = "Shared victory"
	elif winners.is_empty():
		_summary_title.text = "Both sunk"
	else:
		_summary_title.text = "Blue wins this time"
	var lead := "Blue's Flagship is the last one afloat." if not won else "Yours is the last Flagship afloat."
	_summary_text.text = lead + "\n\nYou've played a whole game: placing, planning three ticks, arcs, the market and Change Orders.\n\nYou're ready: start a game against Normal bots, or play online with friends."
	_summary.visible = not skipped


func _show_skip_confirm(on: bool) -> void:
	_skip_row.visible = on
	_normal_row.visible = not on


func _process(delta: float) -> void:
	_poll += delta
	_pulse += delta
	if _poll >= 0.2:
		_poll = 0.0
		evaluate()
	else:
		_place_cards()
	if _glow != null:
		_glow.queue_redraw()


func _refresh_view() -> void:
	if _card == null:
		return
	var showing := not skipped and not tips_hidden
	var s := current_step()
	var main_on := showing and cur_shown and str(s.get("id", "")) != "end"
	_card.visible = main_on
	if main_on:
		_card_title.text = str(s["title"])
		_card_text.text = fill_text(str(s["text"]))
		_next.visible = str(s.get("done", "")) == "next"
	_tip.visible = showing and tip_cur != ""
	if _tip.visible:
		var t := _step(tip_cur)
		_tip_title.text = str(t["title"])
		_tip_text.text = fill_text(str(t["text"]))
	_show_btn.visible = not skipped and tips_hidden and not game_ended
	if _summary.visible and skipped:
		_summary.visible = false
	_place_cards()


## The step card at the left, under the HUD's player strips. The tip card
## goes under it when there is room above the bottom panels (planning tray,
## market drawer, choice box, playback bar), else at the right, under the
## log or over its lower part, so it never covers the controls.
func _place_cards() -> void:
	if _card == null:
		return
	# The visible rect of the canvas (1920x1080 grown to the window's aspect
	# with the project's canvas_items / expand stretch; follows resizes, as
	# this runs every frame).
	var vp := get_viewport_rect().size if is_inside_tree() else Vector2(1920, 1080)
	var top := 300.0
	var hud = panels.get("Hud")
	var left = _prop(hud, "_left")
	if left is Control and left.is_inside_tree():
		top = left.get_global_rect().end.y + 14.0
	var x := 12.0
	_card.reset_size()
	_card.position = Vector2(x, top)
	_show_btn.reset_size()
	_show_btn.position = Vector2(x, top)
	_tip.reset_size()
	var limit := _bottom_limit(vp.y)
	var below := top + (_card.size.y + 12.0 if _card.visible else 0.0)
	if below + _tip.size.y <= limit - 8.0:
		_tip.position = Vector2(x, below)
	else:
		var log_bottom := 0.45 * vp.y
		var log_node = _prop(hud, "_log")
		if log_node is Control and log_node.is_inside_tree():
			log_bottom = log_node.get_global_rect().end.y
		var ty := minf(log_bottom + 12.0, limit - 8.0 - _tip.size.y)
		_tip.position = Vector2(vp.x - 12.0 - _tip.size.x, maxf(12.0, ty))
	for c in [_card, _show_btn, _tip]:
		_keep_inside(c, vp)


## Keep control c inside the visible rect (8 px margin) whatever the window
## size: a card that would cross an edge is pushed back in.
static func _keep_inside(c: Control, vp: Vector2) -> void:
	var m := 8.0
	c.position = Vector2(
		clampf(c.position.x, m, maxf(m, vp.x - m - c.size.x)),
		clampf(c.position.y, m, maxf(m, vp.y - m - c.size.y)))


## Top of the highest open panel along the bottom of the screen.
func _bottom_limit(h: float) -> float:
	var limit := h
	for spec in [["PlanningPanel", "_box"], ["MarketPanel", "_drawer"], ["ChoicePanel", "_box"], ["Playback", "_bar"]]:
		var n = _prop(panels.get(spec[0]), spec[1])
		if n is Control and n.is_inside_tree() and n.is_visible_in_tree():
			limit = minf(limit, n.get_global_rect().position.y)
	return limit


## The highlight: a pulsing outline around the step's target (a Control or a
## board hex) and a small arrow above it.
class _Glow extends Control:
	var director

	func _draw() -> void:
		var d = director
		if d == null or d.skipped or d.tips_hidden or not d.cur_shown:
			return
		var key := str(d.current_step().get("target", ""))
		var a := 0.7 + 0.3 * sin(d._pulse * 5.0)
		var col := Color(d.GLOW, a)
		var cell = d.target_cell(key)
		if cell != null:
			var bv = d.board_view
			if bv == null or not bv.is_inside_tree():
				return
			var xf: Transform2D = bv.get_global_transform_with_canvas()
			var centre: Vector2 = xf * Hex.to_pixel(cell, 112.0)
			var r: float = 112.0 * xf.get_scale().x
			var pts := PackedVector2Array()
			for k in range(7):
				var ang := deg_to_rad(60.0 * k)
				pts.append(centre + Vector2(cos(ang), sin(ang)) * r * 0.95)
			# White, so it stands out on the gold placement highlight.
			var hc := Color(1, 1, 1, a)
			draw_colored_polygon(pts.slice(0, 6), Color(1, 1, 1, 0.18 * a))
			draw_polyline(pts, hc, 7.0, true)
			_arrow(centre - Vector2(0, r * 0.9 + 4), hc)
			return
		var n: Control = d.target_node(key)
		if n == null:
			return
		var rect := n.get_global_rect().grow(6)
		draw_rect(rect, col, false, 5.0)
		draw_rect(rect.grow(5), Color(d.GLOW, a * 0.35), false, 4.0)
		# The arrow only for small targets (buttons): over a card or a
		# panel it would hide the label above it; the outline is enough.
		if rect.size.x < 260.0 and rect.size.y < 130.0 and rect.position.y > 60.0:
			_arrow(Vector2(rect.get_center().x, rect.position.y - 6), col)

	func _arrow(tip: Vector2, col: Color) -> void:
		var bob := 6.0 * sin(director._pulse * 4.0)
		var t := tip + Vector2(0, -bob)
		draw_colored_polygon(PackedVector2Array([t, t + Vector2(-16, -24), t + Vector2(16, -24)]), col)
