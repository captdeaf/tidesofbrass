extends Control
## Online overlay (M4 U1), added by game_scene.gd above the game panels in
## an online game. Reads the OnlineController (and its NetSession) only.
##
##   Status box (right, under the event log):
##     phase line ("Planning turn 3", "Revealing tick 2", ...), then one row
##     per Flagship afloat: name, "locked in" / "planning..." / "thinking..."
##     (bots) / "revealing..." / "disconnected"; no timer. The lobby owner
##     gets a Remove button on a disconnected player, and on a player the
##     game has waited for at one step for `stall_seconds` (a stalled player
##     can be kicked: its Flagship sinks).
##     "Your orders": this player's own real cards for the turn once locked
##     in (NetSession.own_plan(), where the match shows "?"), marking the
##     ticks already played and the one being revealed.
##   Paused screen (full, blocks input): who is disconnected; Remove buttons
##     for the lobby owner; "Removing <player>..." while a kick is agreed.
##     On an ENet client whose connection to the host dropped it reads
##     "Connection to host lost": the reason, the automatic retries, a
##     Reconnect button, and what it means if the host's game has closed
##     (the game can't continue without the lobby owner).
##   Error screen: desync (with the turn), protocol violation (who did
##     what), lost secrets (the lobby owner must remove this player), with
##     Leave and Hide.
##   Notices (top centre, a few seconds): a player was removed, play resumed.
##
## Privacy: shows only this client's own cards; other players appear as
## names and lock-in state.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const NetSession = preload("res://scripts/net/net_session.gd")
const Match = preload("res://scripts/core/match.gd")

const BOX_W := 400.0
const ORDER_CARD_W := 96.0
const NOTICE_SECONDS := 5.0
const COL_OK := Color(0.6, 0.95, 0.6)
const COL_WAIT := Color(1.0, 0.82, 0.45)
const COL_BAD := Color(1.0, 0.5, 0.45)
const COL_MUTED := Color(0.7, 0.7, 0.68)

var controller
var board_view
## Error screen hidden by the player ("Hide": look at the board).
var error_hidden := false
## The lobby owner's Remove button shows on a connected player after the
## game has waited this long for them at one step (seconds).
var stall_seconds := 20.0

var _status_box: PanelContainer
var _phase_label: Label
var _rows: VBoxContainer
var _kick_status: Label
var _orders: VBoxContainer
var _orders_title: Label
var _order_cards: Array = []
var _order_labels: Array = []
var _pause: Control
var _pause_title: Label
var _pause_text: Label
var _pause_buttons: VBoxContainer
var reconnect_button: Button
var _error: Control
var _error_title: Label
var _error_text: Label
var _notice: Label
var _notice_left := 0.0
var _refresh_queued := false
var _awaited_since := {}         # "<step>|<seat>" -> Time.get_ticks_msec() when first awaited
var _stall_pending := false      # an awaited player may become "stalled": refresh every second
var _tick_left := 1.0


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.online_changed.connect(queue_refresh)
	controller.state_changed.connect(queue_refresh)
	controller.waiting_changed.connect(func(_k, _i): queue_refresh())
	controller.notice.connect(show_notice)
	queue_refresh()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	_build_status()
	_build_notice()
	_build_pause()
	_build_error()


# ---------------------------------------------------------------- build

func _build_status() -> void:
	_status_box = UiTheme.panel()
	_status_box.name = "OnlineStatus"
	_status_box.anchor_left = 1.0
	_status_box.anchor_right = 1.0
	_status_box.anchor_top = 0.47
	_status_box.anchor_bottom = 0.47
	_status_box.offset_left = -(BOX_W + 12.0)
	_status_box.offset_right = -12.0
	_status_box.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_status_box.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_status_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	_status_box.add_child(v)
	_phase_label = Label.new()
	_phase_label.name = "Phase"
	_phase_label.add_theme_font_size_override("font_size", 20)
	_phase_label.add_theme_color_override("font_color", UiTheme.ACCENT)
	_phase_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_phase_label.custom_minimum_size = Vector2(BOX_W - 30.0, 0)
	v.add_child(_phase_label)
	_rows = VBoxContainer.new()
	_rows.name = "WaitingList"
	_rows.add_theme_constant_override("separation", 2)
	v.add_child(_rows)
	_kick_status = Label.new()
	_kick_status.add_theme_font_size_override("font_size", 16)
	_kick_status.add_theme_color_override("font_color", COL_BAD)
	_kick_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_kick_status.custom_minimum_size = Vector2(BOX_W - 30.0, 0)
	_kick_status.visible = false
	v.add_child(_kick_status)
	_orders = VBoxContainer.new()
	_orders.name = "YourOrders"
	_orders.add_theme_constant_override("separation", 2)
	v.add_child(_orders)
	_orders_title = Label.new()
	_orders_title.text = "Your orders (sealed)"
	_orders_title.add_theme_font_size_override("font_size", 17)
	_orders.add_child(_orders_title)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	_orders.add_child(row)
	for k in range(3):
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 0)
		row.add_child(col)
		var cv = CardView.make("", ORDER_CARD_W)
		cv.name = "Order%d" % k
		cv.mouse_filter = Control.MOUSE_FILTER_PASS
		col.add_child(cv)
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 15)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(l)
		_order_cards.append(cv)
		_order_labels.append(l)
	_orders.visible = false


func _build_notice() -> void:
	_notice = Label.new()
	_notice.name = "Notice"
	_notice.anchor_left = 0.5
	_notice.anchor_right = 0.5
	_notice.offset_top = 70
	_notice.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_notice.add_theme_font_size_override("font_size", 24)
	_notice.add_theme_color_override("font_color", Color(1, 0.95, 0.8))
	_notice.add_theme_color_override("font_outline_color", Color.BLACK)
	_notice.add_theme_constant_override("outline_size", 6)
	_notice.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_notice.visible = false
	add_child(_notice)


func _full_screen(node_name: String, alpha: float) -> Array:
	var root := Control.new()
	root.name = node_name
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(root)
	var bg := ColorRect.new()
	bg.color = Color(0.02, 0.03, 0.06, alpha)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(bg)
	var c := CenterContainer.new()
	c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(c)
	var p := UiTheme.panel()
	c.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	v.custom_minimum_size = Vector2(720, 0)
	p.add_child(v)
	var t := Label.new()
	t.add_theme_font_size_override("font_size", 40)
	t.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(t)
	var body := Label.new()
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.custom_minimum_size = Vector2(700, 0)
	v.add_child(body)
	root.visible = false
	return [root, t, body, v]


func _build_pause() -> void:
	var parts := _full_screen("PausedScreen", 0.72)
	_pause = parts[0]
	_pause_title = parts[1]
	_pause_text = parts[2]
	_pause_buttons = VBoxContainer.new()
	_pause_buttons.name = "KickButtons"
	_pause_buttons.add_theme_constant_override("separation", 8)
	parts[3].add_child(_pause_buttons)
	reconnect_button = Button.new()
	reconnect_button.name = "Reconnect"
	reconnect_button.text = "Reconnect"
	ButtonStyle.apply(reconnect_button, ButtonStyle.PRIMARY)
	reconnect_button.pressed.connect(func():
		controller.reconnect()
		refresh())
	reconnect_button.visible = false
	parts[3].add_child(reconnect_button)
	var leave := Button.new()
	leave.name = "Leave"
	leave.text = "Leave game"
	ButtonStyle.apply(leave)
	leave.pressed.connect(_on_leave)
	parts[3].add_child(leave)


func _build_error() -> void:
	var parts := _full_screen("ErrorScreen", 0.85)
	_error = parts[0]
	_error_title = parts[1]
	_error_text = parts[2]
	_error_title.add_theme_color_override("font_color", COL_BAD)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 16)
	parts[3].add_child(h)
	var leave := Button.new()
	leave.name = "Leave"
	leave.text = "Leave to menu"
	ButtonStyle.apply(leave, ButtonStyle.PRIMARY)
	leave.pressed.connect(_on_leave)
	h.add_child(leave)
	var hide_b := Button.new()
	hide_b.name = "Hide"
	hide_b.text = "Look at the board"
	ButtonStyle.apply(hide_b)
	hide_b.pressed.connect(func():
		error_hidden = true
		refresh())
	h.add_child(hide_b)


# ---------------------------------------------------------------- refresh

func queue_refresh() -> void:
	if not is_inside_tree():
		refresh()
		return
	if not _refresh_queued:
		_refresh_queued = true
		refresh.call_deferred()


func refresh() -> void:
	_refresh_queued = false
	if controller == null or controller.s == null or _status_box == null:
		return
	var s = controller.s
	# Hidden once the end has been played back (not when the session ends:
	# that would spoil the last turn).
	_status_box.visible = not controller.finished and s.m != null
	if _status_box.visible:
		_fill_status(s)
	_fill_pause(s)
	_fill_error(s)


func _fill_status(s) -> void:
	var m = s.m
	_phase_label.text = phase_text()
	# While a turn is played back the session may already be further on:
	# show only that, so the list can't spoil what the playback is about to show.
	var presenting: bool = not controller.presentation_idle() and s.state == NetSession.State.PLAYING
	_rows.visible = not presenting
	if presenting:
		_phase_label.text = "Turn %d: playing back" % controller.shown_turn()
		_kick_status.visible = false
	for c in _rows.get_children():
		_rows.remove_child(c)
		c.queue_free()
	var waiting: Array = controller.waiting_for()
	var locked: Array = controller.locked_in()
	var missing: Array = s.missing_seats()
	var ph: String = s.phase()
	var step := "%s|%d|%d|" % [ph, m.turn, m.next_tick()]
	var now := Time.get_ticks_msec()
	var since := {}
	for i in waiting:
		var key := step + str(i)
		since[key] = _awaited_since.get(key, now)
	_awaited_since = since
	_stall_pending = false
	for p in m.players:
		var i: int = p.index
		if not p.alive:
			continue
		var h := HBoxContainer.new()
		h.name = "Seat%d" % i
		h.add_theme_constant_override("separation", 8)
		var sw := ColorRect.new()
		sw.color = UiTheme.seat_color(m.board, p.color)
		sw.custom_minimum_size = Vector2(16, 16)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
		h.add_child(sw)
		var name_l := Label.new()
		name_l.text = controller.player_name(i)
		name_l.add_theme_font_size_override("font_size", 18)
		name_l.custom_minimum_size = Vector2(170, 0)
		h.add_child(name_l)
		var st := _seat_status(i, ph, waiting, locked, missing)
		var st_l := Label.new()
		st_l.name = "Status"
		st_l.text = st[0]
		st_l.add_theme_font_size_override("font_size", 18)
		st_l.add_theme_color_override("font_color", st[1])
		st_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(st_l)
		if controller.is_host() and i != controller.seat and (i in waiting or i in missing) \
				and not s.kick_in_progress() and s.state == NetSession.State.PLAYING:
			var waited := (now - int(since.get(step + str(i), now))) / 1000.0
			if i in missing or waited >= stall_seconds:
				h.add_child(_kick_button(i, "Remove"))
			else:
				_stall_pending = true
		_rows.add_child(h)
	if _stall_pending or _notice_left > 0.0:
		set_process(true)
	_fill_orders(s)


## [text, colour] for seat i's row.
func _seat_status(i: int, ph: String, waiting: Array, locked: Array, missing: Array) -> Array:
	if i in missing:
		return ["disconnected", COL_BAD]
	var bot: bool = not controller.is_human(i)
	if i in waiting:
		if bot:
			return ["thinking...", COL_WAIT]
		match ph:
			"placement": return ["placing...", COL_WAIT]
			"planning": return ["planning..." if not (i in locked) else "sealing...", COL_WAIT]
			"revealing": return ["revealing...", COL_WAIT]
			"choosing": return ["choosing..." if not (i in locked) else "revealing...", COL_WAIT]
			"shopping": return ["shopping...", COL_WAIT]
		return ["waiting...", COL_WAIT]
	match ph:
		"planning", "choosing":
			if i in locked:
				return ["locked in", COL_OK]
		"revealing":
			return ["ready", COL_OK]
	return ["", COL_MUTED]


func _kick_button(i: int, label: String) -> Button:
	var b := Button.new()
	b.name = "Kick%d" % i
	b.text = label
	b.tooltip_text = "Remove this player from the game: their Flagship sinks"
	b.add_theme_font_size_override("font_size", 16)
	ButtonStyle.apply(b, ButtonStyle.DANGER)
	b.pressed.connect(func(): kick(i))
	return b


## The phase line of the status box.
func phase_text() -> String:
	var s = controller.s
	if s.state == NetSession.State.FAILED:
		return "Stopped"
	var m = s.m
	if s.kick_in_progress():
		return "Removing a player..."
	if s.paused:
		return "Paused"
	match s.phase():
		"placement":
			return "Placement"
		"planning":
			return "Planning turn %d" % m.turn
		"revealing":
			return "Turn %d: revealing tick %d" % [m.turn, m.next_tick() + 1]
		"choosing":
			return "Turn %d: Change Orders" % m.turn
		"shopping":
			return "Turn %d: market" % m.turn
	return ""


func _fill_orders(s) -> void:
	var seat: int = controller.seat
	var ph: String = s.phase()
	var own: Array = s.own_plan(seat) if seat >= 0 else []
	var show: bool = own.size() == 3 and ph in ["planning", "revealing", "choosing"] \
		and controller.open_request != "plan"
	_orders.visible = show
	if not show:
		for cv in _order_cards:
			cv.card_id = ""
		return
	var m = s.m
	var done: int = m.next_tick() if ph in ["revealing", "choosing"] else 0
	for k in range(3):
		var id: String = str(own[k])
		var cv = _order_cards[k]
		cv.card_id = id
		cv.modulate = Color(1, 1, 1, 0.45) if k < done else Color.WHITE
		var what := "Tick %d" % (k + 1)
		if id == "":
			what += ": drift"
		if k < done:
			what += " (played)"
		elif ph == "revealing" and k == done:
			what += " (now)"
		_order_labels[k].text = what


func _fill_pause(s) -> void:
	var lost: bool = s.state == NetSession.State.PLAYING and controller.connection_state() != ""
	var on: bool = lost or (s.state == NetSession.State.PLAYING and (s.paused or s.kick_in_progress()))
	_pause.visible = on
	reconnect_button.visible = lost
	for c in _pause_buttons.get_children():
		_pause_buttons.remove_child(c)
		c.queue_free()
	if not on:
		return
	if lost:
		_fill_lost()
		return
	if s.kick_in_progress():
		_pause_title.text = "Removing a player..."
		_pause_text.text = "The lobby owner is removing a player (their Flagship sinks). Waiting for every connected player to agree where it applies."
		return
	var names := PackedStringArray()
	for i in s.missing_seats():
		names.append(controller.player_name(i))
	_pause_title.text = "Game paused"
	var t := "Waiting for %s to reconnect. The game goes on as soon as they are back." % ", ".join(names)
	if controller.is_host():
		t += "\n\nAs the lobby owner you can remove a player who does not come back: their Flagship sinks."
		for i in s.missing_seats():
			if s.m.players[i].alive:
				var b := _kick_button(i, "Remove %s" % controller.player_name(i))
				b.add_theme_font_size_override("font_size", 22)
				_pause_buttons.add_child(b)
	else:
		t += "\n\nOnly the lobby owner can remove a player."
	_pause_text.text = t


## The connection to the host dropped (ENet client).
func _fill_lost() -> void:
	var st: String = controller.connection_state()
	_pause_title.text = "Connection to host lost"
	var t := ""
	match st:
		"reconnecting":
			t = "Reconnecting to the host..."
		"failed":
			t = "Could not reconnect: %s" % controller.conn_reason
		_:
			t = "Your connection to the lobby owner's game dropped."
			if controller.conn_reason != "" and not controller.conn_reason.begins_with("The connection to the host was lost"):
				t += " (%s)" % controller.conn_reason
	var wait: int = controller.next_retry_seconds()
	if wait > 0 and st != "reconnecting":
		t += "
Trying again in %d s." % wait
		set_process(true)
		_stall_pending = true
	if controller.host_gone():
		t += ("

The host no longer knows this seat: the lobby owner's game was restarted. "
			+ "A game can't continue without the lobby owner's original game, so this one is over. Leave the game.")
		reconnect_button.disabled = true
	else:
		t += ("

The game is paused for everyone until you are back. Press Reconnect when your network "
			+ "is up again. If the lobby owner's game was closed or crashed, this game can't continue "
			+ "(a host can't be restarted): leave the game.")
		reconnect_button.disabled = st == "reconnecting"
	_pause_text.text = t


func _fill_error(s) -> void:
	var kind: String = controller.error_kind()
	_error.visible = kind != "" and not error_hidden
	if kind == "":
		return
	match kind:
		"desync":
			var turn: int = controller.desync_turn if controller.desync_turn >= 0 else s.m.turn
			_error_title.text = "Desync on turn %d" % turn
			_error_text.text = "This client's game no longer matches the other players' game, so it stopped.\n\n%s" % s.error
		"violation":
			_error_title.text = "Protocol violation"
			_error_text.text = "Another client sent something the rules or the protocol do not allow, so the game stopped.\n\n%s" % s.error
		"secret_lost":
			_error_title.text = "Your sealed cards are lost"
			_error_text.text = "This client was restarted without the cards it had sealed, so it can't reveal them. The other players are waiting: the lobby owner has to remove you.\n\n%s" % s.error
		_:
			_error_title.text = "Can't play"
			_error_text.text = s.error


# ---------------------------------------------------------------- actions

func kick(i: int) -> void:
	var err: String = controller.kick(i)
	_kick_status.text = err
	_kick_status.visible = err != ""
	refresh()


func show_notice(text: String) -> void:
	_notice.text = text
	_notice.visible = true
	_notice_left = NOTICE_SECONDS
	set_process(true)


func notice_text() -> String:
	return _notice.text if _notice.visible else ""


func _process(delta: float) -> void:
	if _notice_left > 0.0:
		_notice_left -= delta
		if _notice_left <= 0.0:
			_notice.visible = false
	if _stall_pending:
		_tick_left -= delta
		if _tick_left <= 0.0:
			_tick_left = 1.0
			queue_refresh()
	if _notice_left <= 0.0 and not _stall_pending:
		set_process(false)


func _on_leave() -> void:
	controller.leave()


## Every text this overlay shows now (tests).
func shown_text() -> String:
	var out := PackedStringArray()
	for n in find_children("*", "Label", true, false):
		if shows(n):
			out.append(n.text)
	return "\n".join(out)


## Whether `n` (a node under this overlay) is shown: it and every parent up
## to the overlay are visible (works outside the scene tree too).
func shows(n: Node) -> bool:
	while n != null and n != self:
		if n is CanvasItem and not n.visible:
			return false
		n = n.get_parent()
	return visible
