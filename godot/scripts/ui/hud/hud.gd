extends Control
## In-game HUD (M2 task U6).
##   Top-left:  turn (and turn limit), phase and whose action it is, Menu
##              button; under it one strip per player (player_strip.gd).
##   Menu:      the in-game menu (game_menu.gd: Resume / Settings / Leave
##              game), a layer added to the game node; the game keeps its
##              state. Leave game asks first unless the game is over.
##   Top-right: scrollable event log (event_log.gd), collapsible.
##   End:       end screen (end_screen.gd) with Rematch / Main menu.
## Seams used: controller.state_changed, waiting_changed, events_logged,
## turn_started, game_over; controller.waiting_kind / waiting_player /
## player_name() / is_human() / config. Reads the match ONLY through
## m.player_view(-1) (public info), so no hand, plan or deck order of anybody
## can leak onto the shared screen.
## No spoilers: while the controller plays a turn back (`playback_view` set,
## the public view from before the events), the strips draw that view, and
## each damage / sink the playback shows (controller.playback_shown)
## updates it, so hulls tick down as the shots land.
## Rules v0.26: there are no player decks or discards. A strip shows the hand
## size and, on hover over "Known N", that player's public known cards
## (player_view(-1) known_cards, in hand order), never the hand itself.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")
const PlayerStrip = preload("res://scripts/ui/hud/player_strip.gd")
const EventLog = preload("res://scripts/ui/hud/event_log.gd")
const EndScreen = preload("res://scripts/ui/hud/end_screen.gd")
const GameMenu = preload("res://scripts/ui/hud/game_menu.gd")

const MARGIN := 12
const LEFT_MIN_W := 380
const LOG_MIN_W := 400

const HELP := "Camera: right / middle drag or WASD / arrows to pan,\nwheel to zoom, F or Home to reset.\nEvery card you own is always in your hand; hands are hidden.\nHover \"Known N\" under a player for the cards they are known\nto own (starters, buys, steals, less played market cards)."

var controller
var board_view

var _left: VBoxContainer
var _turn: Label
var _phase: Label
var _menu_button: Button
var _strips: Array = []          # PlayerStrip per player index
var _log: EventLog
var _end: EndScreen
var _confirm: ConfirmationDialog
## The in-game menu (created on first open).
var game_menu: CanvasLayer = null
var _refresh_queued := false
var _sunk_turn := {}             # player index -> turn it sank
var _ended_by_limit := false
var _shown := {}                 # player index -> {hull, alive} shown so far this segment
var _shown_for: Dictionary = {}  # the playback_view _shown applies to

## Last public view used for drawing (tests and screenshots read it).
var last_view: Dictionary = {}


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	_log.m = controller.m
	for i in range(controller.m.players.size()):
		var s := PlayerStrip.new()
		s.seat_color = UiTheme.seat_color(controller.m.board, controller.m.players[i].color)
		s.index = i
		s.card_db = controller.m.db
		_left.add_child(s)
		_strips.append(s)
	controller.state_changed.connect(queue_refresh)
	controller.waiting_changed.connect(func(_k, _i): queue_refresh())
	controller.events_logged.connect(_on_events)
	controller.turn_started.connect(_on_turn_started)
	controller.game_over.connect(_on_game_over)
	if controller.has_signal("playback_shown"):
		controller.playback_shown.connect(_on_playback_shown)
	if controller.has_signal("game_aborted"):
		controller.game_aborted.connect(func(_msg): queue_refresh())
	if controller.has_signal("thinking_changed"):
		controller.thinking_changed.connect(func(_i, _on): queue_refresh())
	if not controller.can_rematch:
		_end.rematch_button.visible = false
	if controller.has_method("leave"):
		_confirm.dialog_text = "Leave this online game and go back to the main menu?
The others wait for you (or the host removes you)."
	queue_refresh()


## The controller rebuilt its match (online rejoin): read the new one.
func rebind_match(nm) -> void:
	_log.m = nm
	queue_refresh()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()

	# ---- left column: header + player strips
	_left = VBoxContainer.new()
	_left.name = "Players"
	_left.position = Vector2(MARGIN, MARGIN)
	_left.custom_minimum_size = Vector2(LEFT_MIN_W, 0)
	_left.add_theme_constant_override("separation", 5)
	_left.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_left)

	var head := UiTheme.panel()
	head.add_theme_stylebox_override("panel", _head_style())
	_left.add_child(head)
	var hv := VBoxContainer.new()
	hv.add_theme_constant_override("separation", 0)
	head.add_child(hv)
	var hrow := HBoxContainer.new()
	hrow.add_theme_constant_override("separation", 10)
	hv.add_child(hrow)
	_turn = Label.new()
	_turn.add_theme_font_size_override("font_size", 26)
	_turn.add_theme_color_override("font_color", UiTheme.ACCENT)
	_turn.mouse_filter = Control.MOUSE_FILTER_PASS
	hrow.add_child(_turn)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hrow.add_child(sp)
	var help := Button.new()
	help.text = "?"
	help.tooltip_text = HELP
	help.focus_mode = Control.FOCUS_NONE
	help.add_theme_font_size_override("font_size", 17)
	hrow.add_child(help)
	_menu_button = Button.new()
	_menu_button.name = "MenuButton"
	_menu_button.text = "Menu"
	_menu_button.focus_mode = Control.FOCUS_NONE
	_menu_button.add_theme_font_size_override("font_size", 17)
	_menu_button.pressed.connect(_on_menu_pressed)
	hrow.add_child(_menu_button)
	_phase = Label.new()
	_phase.add_theme_font_size_override("font_size", 18)
	_phase.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hv.add_child(_phase)

	# ---- right column: event log (top half of the screen)
	_log = EventLog.new()
	_log.name = "EventLog"
	_log.anchor_left = 1.0
	_log.anchor_right = 1.0
	_log.anchor_top = 0.0
	_log.anchor_bottom = 0.45
	_log.offset_left = -(LOG_MIN_W + MARGIN)
	_log.offset_right = -MARGIN
	_log.offset_top = MARGIN
	_log.offset_bottom = 0
	_log.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	add_child(_log)

	# ---- end screen and the leave-game confirmation
	_end = EndScreen.new()
	_end.name = "EndScreen"
	_end.rematch_pressed.connect(rematch)
	_end.menu_pressed.connect(goto_menu)
	add_child(_end)
	_confirm = ConfirmationDialog.new()
	_confirm.title = "Leave game"
	_confirm.dialog_text = "Leave this game and go back to the main menu?\nThe game will be lost."
	_confirm.ok_button_text = "Leave"
	_confirm.cancel_button_text = "Keep playing"
	_confirm.theme = UiTheme.get_theme()
	_confirm.confirmed.connect(goto_menu)
	add_child(_confirm)


# ---------------------------------------------------------------- actions

func goto_menu() -> void:
	if controller != null and controller.has_method("leave"):
		controller.leave()   # online: closes the connection, then the scene
		return
	SceneRouter.goto_menu(get_tree())


## Same settings and seats, new seed.
func rematch() -> void:
	var cfg: Dictionary = controller.config.duplicate(true)
	cfg.erase("seed")
	SceneRouter.goto_game(get_tree(), cfg)


func _on_menu_pressed() -> void:
	open_game_menu()


## The in-game menu layer, added to the game node (next to the controller)
## so it draws over every panel and gets keys before the game.
func open_game_menu() -> CanvasLayer:
	if game_menu == null:
		game_menu = GameMenu.new()
		game_menu.online_game = controller != null and controller.has_method("leave")
		game_menu.leave_pressed.connect(_on_leave_pressed)
		game_menu.setting_changed.connect(_on_setting_changed)
		var host: Node = controller.get_parent() if controller != null and controller.get_parent() != null else self
		host.add_child(game_menu)
	game_menu.open()
	return game_menu


func close_game_menu() -> void:
	if game_menu != null:
		game_menu.close()


func _on_leave_pressed() -> void:
	close_game_menu()
	if controller == null or controller.finished:
		goto_menu()
	elif is_inside_tree():
		_confirm.popup_centered()


## Live changes from the in-game Settings screen.
func _on_setting_changed(key: String, value) -> void:
	var game: Node = controller.get_parent() if controller != null else null
	if game == null:
		return
	match key:
		"gameplay/playback_speed", "gameplay/pause_each_tick":
			var pb := game.get_node_or_null("Panels/Playback")
			if pb != null and pb.has_method("_refresh_bar"):
				pb._refresh_bar()
		"gameplay/tutorial_tips":
			var t := game.get_node_or_null("UI/Root/Tutorial")
			if t != null and t.has_method("set_tips_hidden") and not t.skipped:
				t.set_tips_hidden(not bool(value), false)


# ---------------------------------------------------------------- refresh

## Coalesce the many state_changed signals of a turn into one redraw per frame.
func queue_refresh() -> void:
	if not _refresh_queued:
		_refresh_queued = true
		_refresh.call_deferred()


func _refresh() -> void:
	_refresh_queued = false
	if controller == null or controller.m == null:
		return
	var v: Dictionary = shown_view()
	last_view = v
	var k: String = controller.waiting_kind
	var wi: int = controller.waiting_player
	var phase: String = v.get("phase_name", "")
	var limit: int = controller.m.TURN_LIMIT
	var turn := int(v.get("turn", 0))

	if phase == "PLACEMENT" or turn == 0:
		_turn.text = "Setup"
		_turn.tooltip_text = ""
	elif v.get("use_turn_limit", false):
		_turn.text = "Turn %d / %d" % [turn, limit]
		_turn.tooltip_text = "Turn limit: the game ends after turn %d (highest hull wins)." % limit
		_turn.add_theme_color_override("font_color",
			Color(1.0, 0.55, 0.35) if turn >= limit - 2 else UiTheme.ACCENT)
	else:
		_turn.text = "Turn %d" % turn
		_turn.tooltip_text = ""
	_phase.text = _phase_text(v, k, wi)
	if k == "" and not v.get("is_over", false) and controller.has_method("status_text"):
		# Online: who the game waits for, revealing tick k, paused...
		var st: String = controller.status_text()
		if st != "":
			_phase.text = st
	elif k == "" and not v.get("is_over", false):
		var tt := _thinking_text()
		if tt != "":
			_phase.text = tt if _phase.text == "" else "%s: %s" % [_phase.text, tt]
	var aborted: String = str(controller.get("aborted")) if controller.get("aborted") != null else ""
	if aborted != "":
		_phase.text = "Game stopped: %s" % aborted
		_phase.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))

	var players: Array = v.get("players", [])
	for i in range(mini(players.size(), _strips.size())):
		var p: Dictionary = players[i]
		var act := _activity(v, i, k, wi)
		var slots = p.get("slots_filled", null)
		if not (slots is Array) or phase in ["PLACEMENT", "GAME_OVER"]:
			slots = null
		_strips[i].update_from(p, {
			"human": controller.is_human(i),
			"kind": _kind_label(i),
			"thinking": _is_thinking(i) and not v.get("is_over", false),
			"activity": act,
			"active": (act != "" and act != "Done") or _is_thinking(i),
			"first_buyer": int(v.get("first_buyer", -1)) == i and bool(p.get("alive", true)) and phase != "PLACEMENT",
			"slots": slots,
		})


func _name(i: int) -> String:
	return str(controller.m.players[i].color)


## "Human" / "Hard bot" ... for the strip and the end screen.
func _kind_label(i: int) -> String:
	if controller.has_method("seat_kind"):
		return controller.seat_label(controller.seat_kind(i))
	return "Human" if controller.is_human(i) else "Bot"


func _is_thinking(i: int) -> bool:
	return controller.has_method("is_thinking") and controller.is_thinking(i)


## The public view to draw: the match, or during playback the view from
## before the events with what the playback has shown so far applied.
func shown_view() -> Dictionary:
	var pv = controller.get("playback_view")
	if not (pv is Dictionary) or pv.is_empty():
		_shown.clear()
		_shown_for = {}
		return controller.m.player_view(-1)
	if not is_same(pv, _shown_for):
		_shown.clear()
		_shown_for = pv
	var v: Dictionary = pv.duplicate(true)
	var players: Array = v.get("players", [])
	for i in _shown:
		if i < players.size():
			for k in _shown[i]:
				players[i][k] = _shown[i][k]
	return v


func _on_playback_shown(e: Dictionary) -> void:
	var pv = controller.get("playback_view")
	if not (pv is Dictionary) or pv.is_empty():
		return
	if not is_same(pv, _shown_for):
		_shown.clear()
		_shown_for = pv
	var i := int(e.get("player", -1))
	if i < 0:
		return
	if not _shown.has(i):
		_shown[i] = {}
	match e.get("type", ""):
		"damage":
			_shown[i]["hull"] = maxi(0, int(e.get("hull", 0)))
		"sink":
			_shown[i]["alive"] = false
			_shown[i]["hull"] = 0
	queue_refresh()


## One line under the turn: phase and who acts now.
func _phase_text(v: Dictionary, k: String, wi: int) -> String:
	if v.get("is_over", false):
		var wn := PackedStringArray()
		for w in v.get("winners", []):
			wn.append(_name(int(w)))
		if wn.is_empty():
			return "Game over"
		return "Game over: %s win%s" % [", ".join(wn), "" if wn.size() > 1 else "s"]
	match k:
		"placement": return "Placement: %s places" % _name(wi)
		"handoff": return "Pass the device to %s" % _name(wi)
		"plan": return "Planning: %s plans" % _name(wi)
		"choice": return "Choices: %s chooses" % _name(wi)
		"shopping": return "Market: %s shops" % _name(wi)
		"playback":
			return "Resolving the turn..."
	match v.get("phase_name", ""):
		"PLACEMENT": return "Placement"
		"PLANNING": return "Planning"
		"CHOOSING": return "Choices"
		"RESOLVED", "MARKET": return "Market"
	return ""


## "Blue, Green thinking..." while bots think and nobody else is asked.
func _thinking_text() -> String:
	var who := PackedStringArray()
	for i in range(controller.m.players.size()):
		if _is_thinking(i):
			who.append(_name(i))
	return "" if who.is_empty() else "%s thinking..." % ", ".join(who)


## Short activity chip for player i ("" = idle).
func _activity(v: Dictionary, i: int, k: String, wi: int) -> String:
	if v.get("is_over", false):
		return ""
	if wi == i:
		match k:
			"placement": return "Placing"
			"handoff": return "Next up"
			"plan": return "Planning"
			"choice": return "Choosing"
			"shopping": return "Shopping"
	match v.get("phase_name", ""):
		"PLACEMENT":
			if int(v.get("current_placer", -1)) == i:
				return "Placing"
		"MARKET":
			if int(v.get("current_shopper", -1)) == i:
				return "Shopping"
		"CHOOSING":
			for c in v.get("choices", []):
				if int(c["player"]) == i and not c.get("answered", false):
					return "Choosing"
	return ""


# ---------------------------------------------------------------- log, end

func _on_turn_started(turn: int) -> void:
	_log.add_heading("Turn %d" % turn)
	queue_refresh()


func _on_events(events: Array) -> void:
	for e in events:
		match e.get("type", ""):
			"sink":
				_sunk_turn[int(e["player"])] = controller.shown_turn()
			"game_over":
				if e.get("turn_limit", false):
					_ended_by_limit = true
	_log.add_events(events)
	queue_refresh()


func _on_game_over(_winners: Array) -> void:
	var m = controller.m
	var view: Dictionary = m.player_view(-1)
	var names := []
	var colors := []
	for i in range(m.players.size()):
		names.append("%s  (%s)" % [m.players[i].color, _kind_label(i)])
		colors.append(UiTheme.seat_color(m.board, m.players[i].color))
	_end.card_db = m.db
	_end.show_results(view, names, _sunk_turn, _ended_by_limit, colors)
	queue_refresh()


func _head_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = UiTheme.PANEL_BG
	sb.set_corner_radius_all(6)
	sb.content_margin_left = 12
	sb.content_margin_right = 8
	sb.content_margin_top = 4
	sb.content_margin_bottom = 6
	sb.border_color = Color(UiTheme.ACCENT, 0.6)
	sb.set_border_width_all(2)
	return sb


## Public accessors for scripted checks.
func log_text() -> String:
	return _log.plain_text()


func end_screen() -> Control:
	return _end
