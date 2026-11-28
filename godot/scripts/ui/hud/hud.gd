extends Control
## PLACEHOLDER HUD (U1; U6 replaces this file and its scene).
## Top-left: turn, phase, whose action it is, each player's hull / coin.
## Right: log of public events. Game over: winners + "Main menu".
## Seams used: controller.state_changed, waiting_changed, events_logged,
## game_over. Reads only public state (hull, coin, alive, first_buyer).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")

const LOG_MAX := 14

var controller
var board_view

var _status: Label
var _players: VBoxContainer
var _log: Label
var _log_lines: Array[String] = []
var _end: PanelContainer
var _end_label: Label


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.state_changed.connect(_refresh)
	controller.waiting_changed.connect(func(_k, _i): _refresh())
	controller.events_logged.connect(_on_events)
	controller.game_over.connect(_on_game_over)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	var left := UiTheme.panel()
	left.position = Vector2(16, 16)
	add_child(left)
	var v := VBoxContainer.new()
	left.add_child(v)
	_status = Label.new()
	v.add_child(_status)
	_players = VBoxContainer.new()
	v.add_child(_players)
	var menu := Button.new()
	menu.name = "MenuButton"
	menu.text = "Main menu"
	menu.pressed.connect(func(): SceneRouter.goto_menu(get_tree()))
	v.add_child(menu)
	var help := Label.new()
	help.text = "Pan: right/middle drag, WASD\nZoom: wheel   Reset: F"
	help.add_theme_font_size_override("font_size", 16)
	v.add_child(help)
	var right := UiTheme.panel()
	right.anchor_left = 1.0
	right.anchor_right = 1.0
	right.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	right.offset_left = -16
	right.offset_right = -16
	right.offset_top = 16
	right.custom_minimum_size = Vector2(440, 0)
	add_child(right)
	_log = Label.new()
	_log.add_theme_font_size_override("font_size", 17)
	_log.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_log.custom_minimum_size = Vector2(410, 0)
	right.add_child(_log)
	_end = UiTheme.panel()
	_end.set_anchors_preset(Control.PRESET_CENTER)
	_end.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_end.grow_vertical = Control.GROW_DIRECTION_BOTH
	_end.custom_minimum_size = Vector2(520, 0)
	_end.visible = false
	add_child(_end)
	var ev := VBoxContainer.new()
	_end.add_child(ev)
	_end_label = Label.new()
	_end_label.add_theme_font_size_override("font_size", 36)
	_end_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ev.add_child(_end_label)
	var back := Button.new()
	back.text = "Main menu"
	back.pressed.connect(func(): SceneRouter.goto_menu(get_tree()))
	ev.add_child(back)
	_log.text = "Log"


func _refresh() -> void:
	var m = controller.m
	if m == null:
		return
	var who := ""
	var k: String = controller.waiting_kind
	var i: int = controller.waiting_player
	match k:
		"placement": who = "%s is placing" % controller.player_name(i)
		"handoff": who = "Passing to %s" % controller.player_name(i)
		"plan": who = "%s is planning" % controller.player_name(i)
		"choice": who = "%s is choosing" % controller.player_name(i)
		"shopping": who = "%s is shopping" % controller.player_name(i)
		"playback": who = "Resolving..."
		_: who = "Game over" if m.is_over() else ""
	_status.text = "Turn %d%s\n%s" % [m.turn, "/%d" % m.TURN_LIMIT if m.use_turn_limit else "", who]
	for c in _players.get_children():
		_players.remove_child(c)
		c.queue_free()
	for p in m.players:
		var h := HBoxContainer.new()
		var sw := ColorRect.new()
		sw.color = UiTheme.seat_color(m.board, p.color)
		sw.custom_minimum_size = Vector2(22, 22)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		h.add_child(sw)
		var tags := []
		if not p.alive:
			tags.append("SUNK")
		if m.first_buyer == p.index:
			tags.append("First Buyer")
		if i == p.index:
			tags.append("<")
		var cols := [[controller.player_name(p.index), 170], ["hull %d" % p.hull, 90],
			["coin %d" % p.coin, 80], [" ".join(PackedStringArray(tags)), 0]]
		for col in cols:
			var l := Label.new()
			l.text = col[0]
			l.custom_minimum_size = Vector2(col[1], 0)
			h.add_child(l)
		if not p.alive:
			h.modulate = Color(1, 1, 1, 0.5)
		_players.add_child(h)


func _on_events(events: Array) -> void:
	for e in events:
		var line := describe(e)
		if line != "":
			_log_lines.append(line)
	while _log_lines.size() > LOG_MAX:
		_log_lines.pop_front()
	_log.text = "\n".join(PackedStringArray(_log_lines))


## One log line for a PUBLIC event ("" to skip).
func describe(e: Dictionary) -> String:
	var m = controller.m
	var pn := func(k): return m.players[int(k)].color
	match e.get("type", ""):
		"reveal":
			return "T%d %s: %s" % [int(e["tick"]) + 1, pn.call(e["player"]),
				"drift" if e.get("card", "") == "" else m.db.get_card(e["card"]).get("name", e["card"])]
		"hit":
			return "   %s hits %s for %d (%s)" % [pn.call(e["source"]), pn.call(e["target"]), int(e["amount"]), e["side"]]
		"collision":
			var names := []
			for k in e["players"]:
				names.append(pn.call(k))
			return "   collision: %s" % ", ".join(PackedStringArray(names))
		"damage":
			return "   %s takes %d (hull %d)" % [pn.call(e["player"]), int(e["amount"]), int(e["hull"])]
		"mine_hit":
			return "   %s hits a mine" % pn.call(e["player"])
		"steal":
			return "   %s boards %s and steals a card" % [pn.call(e["player"]), pn.call(e["from"])]
		"needs_choice":
			return "   %s must choose (%s)" % [pn.call(e["player"]), e["kind"]]
		"swap":
			return "   %s swapped two planned cards" % pn.call(e["player"])
		"sink":
			return "%s SANK" % pn.call(e["player"])
		"place":
			return "%s placed its Flagship" % pn.call(e["player"])
		"buy":
			return "%s bought %s" % [pn.call(e["player"]), m.db.get_card(e["card"]).get("name", e["card"])]
		"market_reshuffle":
			return "Market discard reshuffled (%d cards)" % int(e["cards"])
		"game_over":
			return "Game over%s" % (" (turn limit)" if e.get("turn_limit", false) else "")
	return ""


func _on_game_over(winners: Array) -> void:
	var names := []
	for w in winners:
		names.append(controller.m.players[w].color)
	_end_label.text = "Game over\nWinner: %s" % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none")
	_end.visible = true
	_refresh()
