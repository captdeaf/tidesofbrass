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
##     The lobby owner also sees other clients' freeze reports
##     (NetSession.reports(), unverified) with Remove buttons.
##   Paused screen (full, blocks input): who is disconnected; Remove buttons
##     for the lobby owner; "Removing a player..." while a kick is agreed,
##     naming who the removal still waits for, with "Cancel removal" and
##     "Remove <player> instead" for the lobby owner.
##   Frozen screen (designer ruling D3, full, blocks input): a client broke
##     the protocol. "Game frozen: <Colour> sent an invalid move" / "either
##     <A> or <B> lied" / "<Colour>'s sealed cards were lost" (plainly told
##     to the player whose cards they are), the reason in small text; the
##     lobby owner gets "Remove <Colour>" per suspect seat, the kick progress
##     (Cancel removal) and the reports of other clients; the others read
##     "Waiting for the lobby owner". It goes away when the freeze lifts.
##     On an ENet client whose connection to the host dropped it reads
##     "Connection to host lost": the reason, the automatic retries, a
##     Reconnect button, and what it means if the host's game has closed
##     (the game can't continue without the lobby owner).
##   Error screen (fatal only): desync (with the turn), a protocol failure
##     nobody can be blamed for, refused; with Leave and Hide.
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
var _frozen: Control
var _frozen_title: Label
var _frozen_text: Label
var _frozen_reason: Label
var _frozen_buttons: VBoxContainer
var _frozen_kick: Label
var _frozen_cancel: Button
var _frozen_reports: Label
var _pause_kick: Label
var _pause_cancel: Button
var _reports_box: VBoxContainer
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
	_build_frozen()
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
	_reports_box = VBoxContainer.new()
	_reports_box.name = "Reports"
	_reports_box.add_theme_constant_override("separation", 4)
	_reports_box.visible = false
	v.add_child(_reports_box)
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
	_pause_kick = _small_label("KickProgress", 18, COL_WAIT)
	parts[3].add_child(_pause_kick)
	parts[3].add_child(_pause_buttons)
	_pause_cancel = _cancel_button()
	parts[3].add_child(_pause_cancel)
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


func _small_label(node_name: String, font_size: int, col: Color) -> Label:
	var l := Label.new()
	l.name = node_name
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(700, 0)
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", col)
	l.visible = false
	return l


func _cancel_button() -> Button:
	var b := Button.new()
	b.name = "CancelKick"
	b.text = "Cancel removal"
	b.tooltip_text = "Drop the removal: everyone goes on where they are"
	ButtonStyle.apply(b)
	b.pressed.connect(cancel_kick)
	b.visible = false
	return b


func _build_frozen() -> void:
	var parts := _full_screen("FrozenScreen", 0.8)
	_frozen = parts[0]
	_frozen_title = parts[1]
	_frozen_text = parts[2]
	_frozen_title.add_theme_font_size_override("font_size", 34)
	_frozen_title.add_theme_color_override("font_color", COL_WAIT)
	_frozen_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_frozen_title.custom_minimum_size = Vector2(700, 0)
	var v: VBoxContainer = parts[3]
	_frozen_reason = _small_label("Reason", 15, COL_MUTED)
	v.add_child(_frozen_reason)
	_frozen_kick = _small_label("KickProgress", 18, COL_WAIT)
	v.add_child(_frozen_kick)
	_frozen_buttons = VBoxContainer.new()
	_frozen_buttons.name = "RemoveButtons"
	_frozen_buttons.add_theme_constant_override("separation", 8)
	v.add_child(_frozen_buttons)
	_frozen_cancel = _cancel_button()
	v.add_child(_frozen_cancel)
	_frozen_reports = _small_label("Reports", 16, UiTheme.TEXT)
	v.add_child(_frozen_reports)
	var leave := Button.new()
	leave.name = "Leave"
	leave.text = "Leave game"
	ButtonStyle.apply(leave)
	leave.pressed.connect(_on_leave)
	v.add_child(leave)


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
	_fill_frozen(s)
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
				and not s.kick_in_progress() and not s.frozen() and s.state == NetSession.State.PLAYING:
			var waited := (now - int(since.get(step + str(i), now))) / 1000.0
			if i in missing or waited >= stall_seconds:
				h.add_child(_kick_button(i, "Remove"))
			else:
				_stall_pending = true
		_rows.add_child(h)
	if _stall_pending or _notice_left > 0.0:
		set_process(true)
	_fill_reports_box(s)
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
	if s.frozen():
		return "Game frozen"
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
	var on: bool = lost or (s.state == NetSession.State.PLAYING and not s.frozen()
		and (s.paused or s.kick_in_progress()))
	_pause.visible = on
	reconnect_button.visible = lost
	_clear(_pause_buttons)
	if not on or lost:
		_pause_kick.visible = false
		_pause_cancel.visible = false
	else:
		_fill_kick_progress(s, _pause_kick, _pause_cancel, _pause_buttons, [])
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


func _clear(box: Node) -> void:
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()


## The kick being agreed: who is removed and (lobby owner) who it still waits
## for, with "Cancel removal" and "Remove <player> instead" for those silent
## members' seats (retargets the removal). `skip`: seats with a button already.
func _fill_kick_progress(s, label: Label, cancel: Button, buttons: Container, skip: Array) -> void:
	var on: bool = s.state == NetSession.State.PLAYING and s.kick_in_progress()
	label.visible = on
	cancel.visible = false
	if not on:
		return
	var target: int = controller.kick_seat()
	var t := ("Removing %s..." % controller.player_name(target)) if target >= 0 \
		else "The lobby owner is removing a player..."
	if controller.is_host():
		var waiting: Array = s.kick_waiting_for()
		if not waiting.is_empty():
			var names := PackedStringArray()
			for p in waiting:
				names.append(controller.peer_name(int(p)))
			t += " Waiting for %s to report where their game is. If they never answer, cancel the removal or remove them instead." % ", ".join(names)
			cancel.visible = true
			for p in waiting:
				for i in controller.seats_of_peer(int(p)):
					if i != target and not (i in skip) and s.m.players[i].alive and s.m.remove_player_error(i) == "":
						buttons.add_child(_kick_button(i, "Remove %s instead" % controller.player_name(i)))
	label.text = t


## The frozen screen (D3).
func _fill_frozen(s) -> void:
	var on: bool = s.state == NetSession.State.PLAYING and s.frozen() and controller.connection_state() == ""
	_frozen.visible = on
	_clear(_frozen_buttons)
	if not on:
		_frozen_kick.visible = false
		_frozen_cancel.visible = false
		return
	var seats: Array = s.offender_seats()
	var kind: String = s.freeze_kind()
	var mine: bool = controller.seat >= 0 and controller.seat in seats
	var who := _or_names(seats)
	_frozen_title.text = frozen_title()
	var t := ""
	if kind == "secret_lost" and mine:
		t = ("This game was restarted without the cards you had sealed, so it can't reveal them, and the "
			+ "other players can't go on without them. The lobby owner has to remove you: your Flagship "
			+ "sinks, and you can keep watching the game.")
	elif kind == "secret_lost":
		t = ("%s's game was restarted without the cards it had sealed, so it can't reveal them. The game "
			+ "can't go on until the lobby owner removes %s (their Flagship sinks).") % [who, who]
	elif seats.size() >= 2:
		t = ("One of them showed different moves to different players, and nobody can tell which. "
			+ "Nothing of it was applied. Removing either one lets the rest play on (their Flagship sinks).")
		if mine:
			t += " You are one of the two: if your game is unmodified, the other one lied."
	else:
		t = ("%s's game sent a move the rules or the protocol do not allow (a modified or broken game). "
			+ "Nothing of it was applied. Removing %s lets the rest play on (their Flagship sinks).") % [who, who]
	var missing: Array = s.missing_seats()
	if not missing.is_empty():
		t += "\n\n%s %s disconnected." % [_and_names(missing), "is" if missing.size() == 1 else "are"]
	if controller.is_host():
		t += "\n\nAs the lobby owner, remove %s to go on." % ("one of them" if seats.size() >= 2 else who)
	else:
		t += "\n\nWaiting for the lobby owner."
	_frozen_text.text = t
	_frozen_reason.text = "Details: " + s.freeze_reason()
	_frozen_reason.visible = s.freeze_reason() != ""
	if controller.is_host():
		var target: int = controller.kick_seat()
		for i in seats:
			if s.m.players[i].alive and i != target:
				var b := _kick_button(i, "Remove %s" % controller.player_name(i))
				b.add_theme_font_size_override("font_size", 22)
				_frozen_buttons.add_child(b)
	_fill_kick_progress(s, _frozen_kick, _frozen_cancel, _frozen_buttons, seats)
	var rep_lines := _report_lines(s)
	_frozen_reports.visible = not rep_lines.is_empty()
	_frozen_reports.text = "Reports from other players (not checked):\n" + "\n".join(rep_lines)


## The frozen screen's title.
func frozen_title() -> String:
	var s = controller.s
	var seats: Array = s.offender_seats()
	if s.freeze_kind() == "secret_lost":
		if controller.seat >= 0 and controller.seat in seats:
			return "Game frozen: your sealed cards were lost"
		return "Game frozen: %s's sealed cards were lost" % _or_names(seats)
	if seats.size() >= 2:
		return "Game frozen: either %s lied" % _or_names(seats)
	return "Game frozen: %s sent an invalid move" % _or_names(seats)


func _or_names(seats: Array) -> String:
	var names := PackedStringArray()
	for i in seats:
		names.append(controller.player_name(int(i)))
	return " or ".join(names)


func _and_names(seats: Array) -> String:
	var names := PackedStringArray()
	for i in seats:
		names.append(controller.player_name(int(i)))
	return ", ".join(names)


## Lobby owner: one line per freeze report of another client (unverified).
func _report_lines(s) -> PackedStringArray:
	var out := PackedStringArray()
	if not controller.is_host():
		return out
	for r in s.reports():
		var line := "%s's game froze, blaming %s" % [controller.peer_name(int(r["peer"])), _or_names(r["seats"])]
		if str(r["reason"]) != "":
			line += ": " + str(r["reason"])
		out.append(line)
	return out


## Lobby owner, not frozen itself: other clients' freeze reports in the
## status box, with Remove buttons for the seats they blame.
func _fill_reports_box(s) -> void:
	_clear(_reports_box)
	var show: bool = controller.is_host() and not s.frozen() and not s.reports().is_empty() \
		and s.state == NetSession.State.PLAYING
	_reports_box.visible = show
	if not show:
		return
	var title := Label.new()
	title.text = "Another player's game froze (not checked):"
	title.add_theme_font_size_override("font_size", 17)
	title.add_theme_color_override("font_color", COL_BAD)
	_reports_box.add_child(title)
	var l := Label.new()
	l.name = "ReportText"
	l.text = "\n".join(_report_lines(s))
	l.add_theme_font_size_override("font_size", 15)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(BOX_W - 30.0, 0)
	_reports_box.add_child(l)
	if s.kick_in_progress():
		return
	var done := []
	for r in s.reports():
		for x in r["seats"]:
			var i := int(x)
			if not (i in done) and i < s.m.players.size() and s.m.players[i].alive:
				done.append(i)
				var b := _kick_button(i, "Remove %s" % controller.player_name(i))
				b.name = "ReportKick%d" % i
				_reports_box.add_child(b)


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
			_error_text.text = "Something happened that the protocol does not allow and no single player can be blamed for (a malformed removal from the lobby owner's game, or a failure inside this game), so the game stopped.\n\n%s" % s.error
		_:
			_error_title.text = "Can't play"
			_error_text.text = s.error


# ---------------------------------------------------------------- actions

func kick(i: int) -> void:
	var err: String = controller.kick(i)
	_kick_status.text = err
	_kick_status.visible = err != ""
	refresh()


func cancel_kick() -> void:
	var err: String = controller.cancel_kick()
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
