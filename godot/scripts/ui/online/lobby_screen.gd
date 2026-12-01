extends Control
## Online lobby (M4 U2): host or join a live game over direct connect (ENet,
## UDP), then the lobby view until the lobby owner starts. Built in code
## (scenes/online_lobby.tscn is just this root). Reached from the setup menu
## ("Play online").
##
## Pages:
##   start    Host: players, map, seats (Human = an open seat for a remote
##            player; the first human seat is the host's own; or a bot kind,
##            run by the host), turn limit, placement, seed, UDP port
##            (default 52766), "Host game". A port that is already in use is
##            reported in red at the top.
##            Join: address ("host:port", IPv6 in brackets; remembered in
##            user://), "Join". If this PC was in a game at that address and
##            still has its rejoin credentials (SecretStore), "Rejoin game in
##            progress" reclaims the seat: new transport joined with the
##            saved credentials, stored secrets imported, then NetSession.join().
##   joining  "Connecting to ..." (looking up a hostname, connecting, waiting
##            for the lobby), or what went wrong: "Could not connect" (no
##            answer, unknown host...) or "Refused" (version mismatch, game
##            full, already started, wrong rejoin token), with Try again and
##            Cancel.
##   lobby    members, seat assignment, who is seated and connected, Start
##            (lobby owner only, once every human seat has a connected
##            player), Leave. The lobby owner also sees where others can join
##            (this PC's LAN addresses and the port, with Copy buttons), "Try
##            to open port (UPnP)" and "Open another client window" (a second
##            client in its own window joining 127.0.0.1 over ENet).
## When the game starts (or a rejoin lands in a running game) the screen is
## replaced by the game scene with this session (OnlineLauncher).
##
## Ready-up: a seat counts as ready when its player is seated and connected;
## the lobby owner starts when everyone is in.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const Board = preload("res://scripts/core/board.gd")
const NetSession = preload("res://scripts/net/net_session.gd")
const EnetTransport = preload("res://scripts/net/enet_transport.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")

const SEAT_ITEMS := [
	["human", "Human (open seat)"],
	["easy", "Easy bot"],
	["normal", "Normal bot"],
	["hard", "Hard bot"],
	["random", "Random bot"],
]
const MAPS := ["blank", "map1", "map2", "map3"]
const COL_BAD := Color(1.0, 0.5, 0.45)
const COL_OK := Color(0.6, 0.95, 0.6)
const COL_MUTED := Color(0.72, 0.72, 0.7)

## Join this address at once (client windows opened by the host).
var auto_join_address := ""
## Tests: versions this client announces instead of its own (see
## NetSession.local_versions), to see a version refusal.
var versions_override: Dictionary = {}
## Tests: the joining transport's connect timeout (0 = the transport's own).
var connect_timeout_ms := 0
## The session (null on the start page).
var s = null
## Current page: "start" | "joining" | "lobby".
var page := "start"
## On the joining page: "connecting" | "failed" | "refused".
var join_state := ""
## Why joining failed / was refused (shown on the joining page).
var join_error := ""
## Last error shown in red at the top ("" = none).
var message := ""
## Whether the current join is a rejoin with saved credentials.
var rejoining := false
## UPnP result line for the lobby owner ("" = not tried).
var upnp_text := ""
var seat_kinds: Array = ["human", "human", "normal", "normal", "normal", "normal"]

var board
var _started := false
var _refresh_queued := false
var _join_address := ""       # SecretStore.address_key of the address being joined
var _join_text := ""          # what the player typed
var _upnp_busy := false
var _lobby_owners: Array = []  # seat owners (peer ids, -1 = open) at the last lobby_changed

var _message_label: Label
var _start_page: Control
var _joining_page: Control
var _lobby_page: Control
var players_opt: OptionButton
var map_opt: OptionButton
var turn_limit_box: CheckBox
var manual_box: CheckBox
var seed_edit: LineEdit
var port_edit: LineEdit
var address_edit: LineEdit
var rejoin_box: Control
var rejoin_button: Button
var _seats_box: VBoxContainer
var _joining_title: Label
var _joining_label: Label
var retry_button: Button
var _lobby_title: Label
var _lobby_info: Label
var _lobby_seats: VBoxContainer
var _lobby_members: Label
var _lobby_status: Label
var _conn_box: Control
var _addr_rows: VBoxContainer
var upnp_button: Button
var _upnp_label: Label
var start_button: Button


func _ready() -> void:
	if is_inside_tree():
		Sfx.install(get_tree())
	board = Board.load_map("blank")
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = UiTheme.get_theme()
	var bg := ColorRect.new()
	bg.color = Color(0.06, 0.08, 0.12)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 14)
	centre.add_child(outer)
	var title := Label.new()
	title.text = "Tides of Brass: play online"
	title.add_theme_font_size_override("font_size", 48)
	title.add_theme_color_override("font_color", UiTheme.ACCENT)
	outer.add_child(title)
	_message_label = Label.new()
	_message_label.name = "Message"
	_message_label.add_theme_color_override("font_color", COL_BAD)
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.custom_minimum_size = Vector2(1200, 0)
	outer.add_child(_message_label)
	_start_page = _build_start()
	outer.add_child(_start_page)
	_joining_page = _build_joining()
	outer.add_child(_joining_page)
	_lobby_page = _build_lobby()
	outer.add_child(_lobby_page)
	_rebuild_seats()
	if auto_join_address != "":
		address_edit.text = auto_join_address
		join_game(false)
	_update_rejoin()
	refresh()


# ---------------------------------------------------------------- build

func _build_start() -> Control:
	var h := HBoxContainer.new()
	h.name = "StartPage"
	# Both panels fit a 1280 px wide canvas (150 % UI scale).
	h.add_theme_constant_override("separation", 24)
	# ---- host
	var hp := UiTheme.panel()
	h.add_child(hp)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	v.custom_minimum_size = Vector2(620, 0)
	hp.add_child(v)
	v.add_child(_heading("Host a game"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 20)
	v.add_child(grid)
	players_opt = OptionButton.new()
	players_opt.name = "Players"
	for n in range(2, 7):
		players_opt.add_item("%d players" % n, n)
	players_opt.item_selected.connect(func(_i): _rebuild_seats())
	_row(grid, "Players", players_opt)
	map_opt = OptionButton.new()
	map_opt.name = "Map"
	for mp in MAPS:
		map_opt.add_item(mp)
	map_opt.select(1)
	_row(grid, "Map", map_opt)
	turn_limit_box = CheckBox.new()
	turn_limit_box.text = "End after turn 15 (most hull wins)"
	_row(grid, "Turn limit", turn_limit_box)
	manual_box = CheckBox.new()
	manual_box.text = "Players place their Flagships"
	manual_box.button_pressed = true
	_row(grid, "Placement", manual_box)
	seed_edit = LineEdit.new()
	seed_edit.placeholder_text = "random"
	seed_edit.custom_minimum_size = Vector2(240, 0)
	_row(grid, "Seed", seed_edit)
	port_edit = LineEdit.new()
	port_edit.name = "Port"
	port_edit.text = str(int(OnlineLauncher.load_setting("host_port", OnlineLauncher.DEFAULT_PORT)))
	port_edit.custom_minimum_size = Vector2(240, 0)
	port_edit.tooltip_text = "UDP port to listen on (default %d)" % OnlineLauncher.DEFAULT_PORT
	_row(grid, "UDP port", port_edit)
	var sl := Label.new()
	sl.text = "Seats (the first Human seat is yours)"
	sl.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(sl)
	_seats_box = VBoxContainer.new()
	_seats_box.name = "Seats"
	v.add_child(_seats_box)
	v.add_child(_button("HostGame", "Host game", host_game, ButtonStyle.PRIMARY,
		"Listen for players on this PC (they join with your address and the port)"))

	# ---- join
	var jp := UiTheme.panel()
	h.add_child(jp)
	var jv := VBoxContainer.new()
	jv.add_theme_constant_override("separation", 12)
	jv.custom_minimum_size = Vector2(560, 0)
	jp.add_child(jv)
	jv.add_child(_heading("Join a game"))
	var note := Label.new()
	note.text = ("Type the address the lobby owner's screen shows:\n"
		+ "on the same network e.g. 192.168.1.20:%d,\nover the internet their public address and port.\n"
		+ "IPv6 goes in brackets: [2001:db8::5]:%d") % [OnlineLauncher.DEFAULT_PORT, OnlineLauncher.DEFAULT_PORT]
	note.add_theme_font_size_override("font_size", 18)
	note.add_theme_color_override("font_color", COL_MUTED)
	jv.add_child(note)
	var jh := HBoxContainer.new()
	jh.add_theme_constant_override("separation", 12)
	jv.add_child(jh)
	address_edit = LineEdit.new()
	address_edit.name = "Address"
	address_edit.placeholder_text = "host:port"
	address_edit.text = str(OnlineLauncher.load_setting("last_address", ""))
	address_edit.custom_minimum_size = Vector2(380, 0)
	address_edit.text_changed.connect(func(_t): _update_rejoin())
	address_edit.text_submitted.connect(func(_t): join_game())
	jh.add_child(address_edit)
	jh.add_child(_button("Join", "Join", join_game, ButtonStyle.PRIMARY))
	rejoin_box = VBoxContainer.new()
	rejoin_box.name = "RejoinBox"
	rejoin_box.add_theme_constant_override("separation", 6)
	jv.add_child(rejoin_box)
	var rl := Label.new()
	rl.text = "This PC was playing a game at this address."
	rl.add_theme_font_size_override("font_size", 18)
	rejoin_box.add_child(rl)
	rejoin_button = _button("Rejoin", "Rejoin game in progress", rejoin_game, ButtonStyle.PRIMARY,
		"Take your seat back (your sealed cards are stored on this PC)")
	rejoin_box.add_child(rejoin_button)
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0, 16)
	jv.add_child(spacer)
	jv.add_child(_button("Back", "Back to menu", leave))
	return h


func _build_joining() -> Control:
	var p := UiTheme.panel()
	p.name = "JoiningPage"
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	v.custom_minimum_size = Vector2(760, 0)
	p.add_child(v)
	_joining_title = Label.new()
	_joining_title.name = "JoiningTitle"
	_joining_title.add_theme_font_size_override("font_size", 32)
	_joining_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(_joining_title)
	_joining_label = Label.new()
	_joining_label.name = "JoiningText"
	_joining_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_joining_label.custom_minimum_size = Vector2(740, 0)
	v.add_child(_joining_label)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	v.add_child(h)
	retry_button = _button("TryAgain", "Try again", func():
		if rejoining:
			rejoin_game()
		else:
			join_game(), ButtonStyle.PRIMARY)
	h.add_child(retry_button)
	h.add_child(_button("Cancel", "Cancel", leave_session))
	return p


func _build_lobby() -> Control:
	var p := UiTheme.panel()
	p.name = "LobbyPage"
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	v.custom_minimum_size = Vector2(1000, 0)
	p.add_child(v)
	_lobby_title = Label.new()
	_lobby_title.add_theme_font_size_override("font_size", 32)
	_lobby_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(_lobby_title)
	_lobby_info = Label.new()
	v.add_child(_lobby_info)
	_lobby_seats = VBoxContainer.new()
	_lobby_seats.name = "LobbySeats"
	_lobby_seats.add_theme_constant_override("separation", 6)
	v.add_child(_lobby_seats)
	_lobby_members = Label.new()
	_lobby_members.add_theme_font_size_override("font_size", 18)
	v.add_child(_lobby_members)
	# ---- where to join (lobby owner)
	var cb := VBoxContainer.new()
	cb.name = "ConnectionBox"
	cb.add_theme_constant_override("separation", 6)
	v.add_child(cb)
	_conn_box = cb
	var ct := Label.new()
	ct.text = "Players join at"
	ct.add_theme_color_override("font_color", UiTheme.ACCENT)
	cb.add_child(ct)
	_addr_rows = VBoxContainer.new()
	_addr_rows.name = "Addresses"
	_addr_rows.add_theme_constant_override("separation", 4)
	cb.add_child(_addr_rows)
	var fw := Label.new()
	fw.text = "If Windows asks, allow the game through the firewall (private networks)."
	fw.add_theme_font_size_override("font_size", 18)
	fw.add_theme_color_override("font_color", COL_MUTED)
	cb.add_child(fw)
	var uh := HBoxContainer.new()
	uh.add_theme_constant_override("separation", 12)
	cb.add_child(uh)
	upnp_button = _button("Upnp", "Try to open port (UPnP)", try_upnp, ButtonStyle.SECONDARY,
		"Ask your router to forward the UDP port to this PC, for players over the internet")
	uh.add_child(upnp_button)
	uh.add_child(_button("OpenWindow", "Open another client window", open_client_window, ButtonStyle.SECONDARY,
		"A second player in its own window on this PC (joins 127.0.0.1)"))
	_upnp_label = Label.new()
	_upnp_label.name = "UpnpResult"
	_upnp_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_upnp_label.custom_minimum_size = Vector2(960, 0)
	_upnp_label.add_theme_font_size_override("font_size", 18)
	cb.add_child(_upnp_label)
	_lobby_status = Label.new()
	_lobby_status.name = "LobbyStatus"
	_lobby_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lobby_status.custom_minimum_size = Vector2(960, 0)
	v.add_child(_lobby_status)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	v.add_child(h)
	start_button = _button("StartGame", "Start game", start_game, ButtonStyle.PRIMARY)
	h.add_child(start_button)
	h.add_child(_button("Leave", "Leave lobby", leave_session))
	return p


func _heading(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", 30)
	l.add_theme_color_override("font_color", UiTheme.ACCENT)
	return l


func _row(grid: GridContainer, label: String, ctl: Control) -> void:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	grid.add_child(ctl)


func _button(node_name: String, text: String, cb: Callable, style: Color = ButtonStyle.SECONDARY,
		tip: String = "") -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.tooltip_text = tip
	ButtonStyle.apply(b, style)
	b.pressed.connect(cb)
	return b


func player_count() -> int:
	return players_opt.get_selected_id()


func _rebuild_seats() -> void:
	for c in _seats_box.get_children():
		_seats_box.remove_child(c)
		c.queue_free()
	var colors: Array = board.seats_for(player_count())
	for i in range(colors.size()):
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 12)
		var sw := ColorRect.new()
		sw.color = UiTheme.seat_color(board, colors[i])
		sw.custom_minimum_size = Vector2(28, 28)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		h.add_child(sw)
		var l := Label.new()
		l.text = colors[i]
		l.custom_minimum_size = Vector2(110, 0)
		h.add_child(l)
		var opt := OptionButton.new()
		opt.name = "Seat%d" % i
		opt.custom_minimum_size = Vector2(240, 0)
		for k in range(SEAT_ITEMS.size()):
			opt.add_item(SEAT_ITEMS[k][1], k)
		opt.select(_seat_index(seat_kinds[i]))
		opt.item_selected.connect(func(k): seat_kinds[i] = SEAT_ITEMS[k][0])
		h.add_child(opt)
		_seats_box.add_child(h)


static func _seat_index(kind: String) -> int:
	for k in range(SEAT_ITEMS.size()):
		if SEAT_ITEMS[k][0] == kind:
			return k
	return 0


# ---------------------------------------------------------------- actions

## The config for NetSession.host().
func build_host_config() -> Dictionary:
	var n := player_count()
	var kinds := []
	for i in range(n):
		kinds.append(seat_kinds[i])
	var cfg := {"seats": kinds, "map": MAPS[map_opt.selected],
		"use_turn_limit": turn_limit_box.button_pressed, "manual_placement": manual_box.button_pressed}
	var sd := seed_edit.text.strip_edges()
	if sd.is_valid_int():
		cfg["seed"] = sd.to_int()
	elif sd != "":
		cfg["seed"] = sd.hash()
	else:
		cfg["seed"] = randi()   # the lobby owner picks the seed (a UI choice)
	return cfg


## The port typed in the host form (-1 if it is not a number).
func host_port() -> int:
	var txt := port_edit.text.strip_edges()
	return txt.to_int() if txt.is_valid_int() else -1


## Host on the UDP port from the form.
func host_game() -> void:
	message = ""
	var cfg := build_host_config()
	if not ("human" in cfg["seats"]):
		_fail("Keep at least one Human seat for yourself.")
		return
	var port := host_port()
	var r: Array = OnlineLauncher.enet_host(port)
	if r[0] == null:
		_fail(r[1])
		return
	OnlineLauncher.save_setting("host_port", port)
	_use_session(OnlineLauncher.make_session(r[0]))
	var err: String = s.host(cfg)
	if err != "":
		leave_session()
		_fail("Can't host: " + err)
		return
	# A per-game nonce in the session (it reaches every joiner with it), so
	# stored secrets of an earlier game with the same seed and map are never
	# imported (SecretStore.session_key()).
	SecretStore.stamp_session(s)
	upnp_text = ""
	_upnp_busy = false
	s.transport.upnp_finished.connect(_on_upnp_finished)
	page = "lobby"
	refresh()


## Join the address typed in the join form as a new player.
func join_game(remember: bool = true) -> void:
	message = ""
	close_connection()
	rejoining = false
	_join_text = address_edit.text.strip_edges()
	var r: Array = OnlineLauncher.enet_join(_join_text, {}, connect_timeout_ms)
	_join_address = SecretStore.address_key(r[1], r[2])
	if r[0] == null:
		_join_failed("failed", r[3])
		return
	if remember:
		OnlineLauncher.save_setting("last_address", _join_text)
	_begin_join(r[0])


## Rejoin the game in progress at the typed address with the saved
## credentials and sealed secrets (a restarted client).
func rejoin_game() -> void:
	message = ""
	close_connection()
	_join_text = address_edit.text.strip_edges()
	var hp: Array = EnetTransport.split_address(_join_text, OnlineLauncher.DEFAULT_PORT)
	_join_address = SecretStore.address_key(hp[0], hp[1])
	var rec := SecretStore.rejoin_record(_join_address)
	if rec.is_empty():
		_fail("Nothing to rejoin at %s." % _join_text)
		_update_rejoin()
		return
	rejoining = true
	var r: Array = OnlineLauncher.enet_join(_join_text, {"peer": rec["peer"], "token": rec["token"]},
		connect_timeout_ms)
	if r[0] == null:
		_join_failed("failed", r[3])
		return
	_begin_join(r[0], rec["key"])


func _begin_join(t, secrets_key: String = "") -> void:
	_use_session(OnlineLauncher.make_session(t, _join_address))
	s.local_versions.merge(versions_override, true)
	if secrets_key != "":
		SecretStore.load_key_into(s, secrets_key)
	t.status_changed.connect(func(_st, _d): queue_refresh())
	t.connection_failed.connect(_on_connection_failed)
	t.connection_lost.connect(_on_connection_lost)
	page = "joining"
	join_state = "connecting"
	join_error = ""
	s.join()
	refresh()


func _join_failed(state: String, why: String) -> void:
	close_connection()
	page = "joining"
	join_state = state
	join_error = why
	refresh()


func start_game() -> void:
	if s == null:
		return
	var err: String = s.start_game()
	if err != "":
		_lobby_status.text = err
		_lobby_status.add_theme_color_override("font_color", COL_BAD)


## Lobby owner: a second client in its own window, joining this host at 127.0.0.1.
func open_client_window() -> void:
	if is_inside_tree() and s != null and s.is_host:
		OnlineLauncher.open_client_window(get_tree(), "127.0.0.1:%d" % s.transport.port())


## Lobby owner: ask the router to forward the port (best effort).
func try_upnp() -> void:
	if s == null or not s.is_host or _upnp_busy:
		return
	var err: int = s.transport.upnp_open(s.transport.port())
	if err != OK:
		upnp_text = "Could not start UPnP (%s)." % error_string(err)
	else:
		_upnp_busy = true
		upnp_text = "Asking the router to forward UDP port %d..." % s.transport.port()
	refresh()


func _on_upnp_finished(op: String, ok: bool, msg: String, external_ip: String) -> void:
	if op != "open":
		return
	_upnp_busy = false
	var port: int = s.transport.port() if s != null else 0
	if ok:
		upnp_text = "Router forwarded UDP port %d. Players over the internet join at %s." % [port,
			_with_port(external_ip, port) if external_ip != "" else "your public address and port %d" % port]
		if external_ip != "":
			_add_address_row(_with_port(external_ip, port), "Internet", "CopyExternal")
	else:
		var lan: Array = OnlineLauncher.lan_addresses()
		upnp_text = ("UPnP did not work: %s. For players over the internet, forward UDP port %d on your "
			+ "router to this PC%s, or play with people on your network using the address above.") % [msg, port,
			" (%s)" % lan[0] if not lan.is_empty() else ""]
	refresh()


## Leave the lobby (or stop joining): back to the start page.
func leave_session() -> void:
	close_connection()
	page = "start"
	join_state = ""
	_update_rejoin()
	refresh()


## Back to the menu (or close this client window).
func leave() -> void:
	close_connection()
	OnlineLauncher.leave_to_menu(self)


func close_connection() -> void:
	if s != null:
		OnlineLauncher.close_session(s)
		s = null
	_upnp_busy = false
	upnp_text = ""


func _use_session(session) -> void:
	s = session
	_started = false
	_lobby_owners = []
	s.lobby_changed.connect(_on_lobby_changed)
	s.state_changed.connect(queue_refresh)
	s.join_refused.connect(_on_refused)
	s.game_started.connect(_on_game_started)


## Seats changed. A joiner that left before the start frees its seat (unless
## it was reserved for it): say so.
func _on_lobby_changed(_sess: Dictionary) -> void:
	var owners := []
	if s != null:
		for i in range(s.session.get("seats", []).size()):
			owners.append(s.seat_owner(i) if s.seat_kind(i) == "human" else -2)
	if owners.size() == _lobby_owners.size():
		var colors: Array = board.seats_for(owners.size()) if board != null else []
		for i in range(owners.size()):
			var was: int = _lobby_owners[i]
			if was >= 0 and owners[i] < 0 and was != s.local_id():
				var col: String = str(colors[i]) if i < colors.size() else "seat %d" % i
				message = "Player (peer %d) left: the %s seat is open again." % [was, col]
	_lobby_owners = owners
	queue_refresh()


func _on_refused(reason: String) -> void:
	_join_failed("refused", reason)


func _on_connection_failed(reason: String) -> void:
	if page != "joining":
		return
	var refused := reason.begins_with("Refused")
	if refused and rejoining and reason.contains("token"):
		# The host does not know this seat: the game is over, or the lobby
		# owner's game was restarted (a host can't be restarted).
		SecretStore.forget_rejoin(_join_address)
		reason += ("\n\nThe host no longer has your seat: that game has ended, or the lobby owner's "
			+ "game was restarted (then it can't continue). Join as a new player instead.")
	_join_failed("refused" if refused else "failed", reason)


func _on_connection_lost(reason: String) -> void:
	if _started:
		return   # the game scene (OnlineController) handles it from here
	close_connection()
	page = "start"
	_fail("Lost the connection to the lobby owner: %s" % reason)


func _on_game_started() -> void:
	if _started:
		return
	_started = true
	if is_inside_tree():
		_enter_game.call_deferred()


func _enter_game() -> void:
	OnlineLauncher.goto_online_game(self, s)


func _fail(text: String) -> void:
	message = text
	refresh()


func _update_rejoin() -> void:
	if rejoin_box == null:
		return
	var hp: Array = EnetTransport.split_address(address_edit.text, OnlineLauncher.DEFAULT_PORT)
	var key := SecretStore.address_key(hp[0], hp[1])
	rejoin_box.visible = key != "" and not SecretStore.rejoin_record(key).is_empty()


func _process(_delta: float) -> void:
	poll()


## Poll the session until the game starts (the game scene polls after that).
func poll() -> void:
	if s != null and not _started:
		s.poll()
		if s != null and s.state == NetSession.State.FAILED and page != "start" and join_state != "refused":
			var why: String = s.error
			close_connection()
			page = "start"
			_fail(why)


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
	if _message_label == null:
		return
	_message_label.text = message
	_message_label.visible = message != ""
	if page == "joining" and join_state == "connecting" and s != null and s.state == NetSession.State.LOBBY:
		page = "lobby"
	_start_page.visible = page == "start"
	_joining_page.visible = page == "joining"
	_lobby_page.visible = page == "lobby"
	if page == "joining":
		_fill_joining()
	if page == "lobby":
		_fill_lobby()


func _fill_joining() -> void:
	var where := _join_text if _join_text != "" else _join_address
	retry_button.visible = join_state != "connecting"
	_joining_title.remove_theme_color_override("font_color")
	_joining_title.add_theme_color_override("font_color", UiTheme.ACCENT if join_state == "connecting" else COL_BAD)
	match join_state:
		"failed":
			_joining_title.text = "Could not connect"
			_joining_label.text = "%s\n\nCheck the address and port, that the lobby owner is hosting, and that their firewall or router lets UDP port %d through." % [
				join_error, _port_of(where)]
		"refused":
			_joining_title.text = "The host refused to let you in"
			_joining_label.text = join_error
		_:
			var t = s.transport if s != null else null
			var st: int = t.status if t != null else EnetTransport.Status.IDLE
			_joining_title.text = ("Rejoining %s..." if rejoining else "Connecting to %s...") % where
			match st:
				EnetTransport.Status.RESOLVING:
					_joining_label.text = "Looking up the address..."
				EnetTransport.Status.CONNECTED:
					_joining_label.text = "Connected. Waiting for the lobby owner's game to let you in."
				_:
					_joining_label.text = "Waiting for an answer from the host (this can take a few seconds)."


func _port_of(addr: String) -> int:
	return int(EnetTransport.split_address(addr, OnlineLauncher.DEFAULT_PORT)[1])


static func _with_port(host: String, port: int) -> String:
	return ("[%s]:%d" if host.contains(":") else "%s:%d") % [host, port]


func _fill_lobby() -> void:
	if s == null or s.session.is_empty():
		return
	var sess: Dictionary = s.session
	_lobby_title.text = "Lobby: you are the lobby owner" if s.is_host else "Lobby"
	_lobby_info.text = "Map %s, %d players, turn limit %s, %s placement.   You are peer %d." % [
		str(sess["map"]), int(sess["player_count"]), "on" if sess.get("use_turn_limit", false) else "off",
		"manual" if sess.get("manual_placement", true) else "automatic", s.local_id()]
	for c in _lobby_seats.get_children():
		_lobby_seats.remove_child(c)
		c.queue_free()
	var colors: Array = board.seats_for(int(sess["player_count"]))
	var connected: Array = s.transport.peers()
	var all_in := true
	for i in range(sess["seats"].size()):
		var kind: String = s.seat_kind(i)
		var owner: int = s.seat_owner(i)
		var h := HBoxContainer.new()
		h.name = "LobbySeat%d" % i
		h.add_theme_constant_override("separation", 14)
		var sw := ColorRect.new()
		sw.color = UiTheme.seat_color(board, colors[i])
		sw.custom_minimum_size = Vector2(26, 26)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		h.add_child(sw)
		var who := ""
		var status := ""
		var ok := true
		if kind != "human":
			who = "%s bot (run by the lobby owner)" % kind.capitalize()
			status = "ready"
		elif owner < 0:
			who = "Open: waiting for a player"
			status = "open"
			ok = false
		elif owner == s.local_id():
			who = "You (peer %d)" % owner
			status = "ready"
		else:
			who = "Player (peer %d)" % owner
			ok = owner in connected
			status = "ready" if ok else "disconnected"
		all_in = all_in and ok
		for t in [[colors[i], 110], [who, 470], [status, 160]]:
			var l := Label.new()
			l.text = str(t[0])
			l.custom_minimum_size = Vector2(t[1], 0)
			h.add_child(l)
		h.get_child(h.get_child_count() - 1).add_theme_color_override("font_color",
			COL_OK if ok else Color(1.0, 0.82, 0.45))
		_lobby_seats.add_child(h)
	var peers := PackedStringArray()
	for p in s.members():
		peers.append(str(p))
	_lobby_members.text = "Members (peer ids): %s.   Connected to you: %s." % [", ".join(peers),
		", ".join(PackedStringArray(connected.map(func(x): return str(x)))) if not connected.is_empty() else "nobody"]
	start_button.visible = s.is_host
	start_button.disabled = not all_in
	_conn_box.visible = s.is_host
	if s.is_host:
		_fill_addresses()
		upnp_button.disabled = _upnp_busy
		_upnp_label.text = upnp_text
		_upnp_label.visible = upnp_text != ""
	var host_peer: int = str(sess.get("host", "-1")).to_int()
	if s.is_host:
		_lobby_status.text = "Everyone is in: start when you are ready." if all_in \
			else "Waiting for players to take the open seats."
		_lobby_status.add_theme_color_override("font_color", UiTheme.TEXT)
	elif s.state == NetSession.State.JOINING:
		_lobby_status.text = "Reconnecting to the lobby owner: asking for a seat again..."
		_lobby_status.add_theme_color_override("font_color", Color(1.0, 0.82, 0.45))
	elif not (host_peer in connected):
		_lobby_status.text = "The lobby owner has left. Leave the lobby."
		_lobby_status.add_theme_color_override("font_color", COL_BAD)
	else:
		_lobby_status.text = "Waiting for the lobby owner to start the game."
		_lobby_status.add_theme_color_override("font_color", UiTheme.TEXT)


## The lobby owner's "Players join at" rows: LAN addresses with the port.
func _fill_addresses() -> void:
	if _addr_rows.get_child_count() > 0 or not s.transport.has_method("port"):
		return
	var port: int = s.transport.port()
	var lan: Array = OnlineLauncher.lan_addresses()
	for k in range(lan.size()):
		_add_address_row(_with_port(lan[k], port), "Same network", "Copy%d" % k)
	if lan.is_empty():
		var l := Label.new()
		l.text = "No local network address found. On this PC: 127.0.0.1:%d" % port
		l.add_theme_color_override("font_color", COL_MUTED)
		_addr_rows.add_child(l)


## All addresses shown to the lobby owner (tests).
func shown_addresses() -> Array:
	var out := []
	for r in _addr_rows.get_children():
		if r.has_meta("address"):
			out.append(r.get_meta("address"))
	return out


func _add_address_row(addr: String, kind: String, node_name: String) -> void:
	if addr in shown_addresses():
		return
	var h := HBoxContainer.new()
	h.name = "Row" + node_name
	h.set_meta("address", addr)
	h.add_theme_constant_override("separation", 12)
	var l := Label.new()
	l.text = addr
	l.custom_minimum_size = Vector2(360, 0)
	l.add_theme_font_size_override("font_size", 26)
	h.add_child(l)
	var k := Label.new()
	k.text = kind
	k.custom_minimum_size = Vector2(170, 0)
	k.add_theme_color_override("font_color", COL_MUTED)
	h.add_child(k)
	var b := _button(node_name, "Copy", func(): DisplayServer.clipboard_set(addr), ButtonStyle.SECONDARY,
		"Copy %s to the clipboard" % addr)
	h.add_child(b)
	_addr_rows.add_child(h)
