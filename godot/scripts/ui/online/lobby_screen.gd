extends Control
## Online lobby (M4 U1): host or join a live game, then the lobby view until
## the lobby owner starts. Built in code (scenes/online_lobby.tscn is just
## this root). Reached from the setup menu ("Play online").
##
## Pages:
##   start    Host: players, map, seats (Human = an open seat for a remote
##            player; the first human seat is the host's own; or a bot kind,
##            run by the host), turn limit, placement, seed.
##            "Host on this PC" uses the in-process loopback hub (local
##            testing); "Host on Steam" is the N2 seam (disabled until a
##            SteamTransport exists).
##            Join: "Join on this PC" connects to the local hub (as a new
##            peer, or with a given peer id to rejoin as a restarted client);
##            the Steam lobby list and friend invites are N2 seams.
##            "Open another client window" starts a second client (a lobby
##            in join mode) in its own window, same process, same hub.
##   joining  waiting for the host's welcome (or a refusal: version
##            mismatch, game full, already started; shown in red).
##   lobby    members, seat assignment, who is seated and connected, Start
##            (lobby owner only, once every human seat has a connected
##            player), Leave.
## When the game starts (or a rejoin lands in a running game) the screen is
## replaced by the game scene with this session (OnlineLauncher).
##
## Ready-up: the protocol (NetSession) has no "ready" message yet, so a seat
## counts as ready when its player is seated and connected; the lobby owner
## starts when everyone is in. A real ready toggle needs a lobby message in
## scripts/net (see the M4 U1 notes).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const Board = preload("res://scripts/core/board.gd")
const NetSession = preload("res://scripts/net/net_session.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")

const SEAT_ITEMS := [
	["human", "Human (open seat)"],
	["easy", "Easy bot"],
	["normal", "Normal bot"],
	["hard", "Hard bot"],
	["random", "Random bot"],
]
const MAPS := ["blank", "map1", "map2", "map3"]

## Join the local hub at once (client windows).
var auto_join := false
## Tests: versions this client announces instead of its own (see
## NetSession.local_versions), to see a version refusal.
var versions_override: Dictionary = {}
## The session (null on the start page).
var s = null
## Current page: "start" | "joining" | "lobby".
var page := "start"
## Last error / refusal shown in red ("" = none).
var message := ""
var seat_kinds: Array = ["human", "human", "normal", "normal", "normal", "normal"]

var board
var _started := false
var _refresh_queued := false

var _message_label: Label
var _start_page: Control
var _joining_page: Control
var _lobby_page: Control
var players_opt: OptionButton
var map_opt: OptionButton
var turn_limit_box: CheckBox
var manual_box: CheckBox
var seed_edit: LineEdit
var peer_edit: LineEdit
var _seats_box: VBoxContainer
var _joining_label: Label
var _lobby_title: Label
var _lobby_info: Label
var _lobby_seats: VBoxContainer
var _lobby_members: Label
var _lobby_status: Label
var start_button: Button
var _window_buttons: Array = []


func _ready() -> void:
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
	_message_label.add_theme_color_override("font_color", Color(1.0, 0.5, 0.45))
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
	if auto_join:
		join_local()
	refresh()


# ---------------------------------------------------------------- build

func _build_start() -> Control:
	var h := HBoxContainer.new()
	h.name = "StartPage"
	h.add_theme_constant_override("separation", 32)
	# ---- host
	var hp := UiTheme.panel()
	h.add_child(hp)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	v.custom_minimum_size = Vector2(640, 0)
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
	var sl := Label.new()
	sl.text = "Seats (the first Human seat is yours)"
	sl.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(sl)
	_seats_box = VBoxContainer.new()
	_seats_box.name = "Seats"
	v.add_child(_seats_box)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	v.add_child(hb)
	hb.add_child(_button("HostLocal", "Host on this PC", host_local, ButtonStyle.PRIMARY,
		"Host on the in-process test network (join it from another client window)"))
	var steam_host := _button("HostSteam", "Host on Steam", func(): pass, ButtonStyle.SECONDARY,
		"Steam lobbies come with the Steam transport (M4 N2)")
	steam_host.disabled = not OnlineLauncher.steam_available()
	hb.add_child(steam_host)

	# ---- join
	var jp := UiTheme.panel()
	h.add_child(jp)
	var jv := VBoxContainer.new()
	jv.add_theme_constant_override("separation", 12)
	jv.custom_minimum_size = Vector2(520, 0)
	jp.add_child(jv)
	jv.add_child(_heading("Join a game"))
	var note := Label.new()
	note.text = "On this PC (test network): join a game hosted in another\nwindow of this program. To rejoin after a restart, enter\nthe peer id you had (2, 3, ...); empty = a new player."
	note.add_theme_font_size_override("font_size", 18)
	jv.add_child(note)
	var jh := HBoxContainer.new()
	jh.add_theme_constant_override("separation", 12)
	jv.add_child(jh)
	peer_edit = LineEdit.new()
	peer_edit.name = "PeerId"
	peer_edit.placeholder_text = "peer id (auto)"
	peer_edit.custom_minimum_size = Vector2(200, 0)
	jh.add_child(peer_edit)
	jh.add_child(_button("JoinLocal", "Join on this PC", join_local, ButtonStyle.PRIMARY))
	var wb := _button("OpenWindow", "Open another client window", open_client_window, ButtonStyle.SECONDARY,
		"A second player in its own window (same program, test network)")
	jv.add_child(wb)
	_window_buttons.append(wb)
	jv.add_child(_heading("Steam"))
	var steam_list := ItemList.new()
	steam_list.name = "SteamLobbies"
	steam_list.custom_minimum_size = Vector2(480, 140)
	steam_list.add_item("Steam lobbies: coming in M4 N2")
	steam_list.set_item_disabled(0, true)
	jv.add_child(steam_list)
	var sh := HBoxContainer.new()
	sh.add_theme_constant_override("separation", 12)
	jv.add_child(sh)
	var refresh_b := _button("RefreshLobbies", "Refresh", func():
		OnlineLauncher.steam_lobbies(func(list): _fill_steam_list(steam_list, list)))
	refresh_b.disabled = not OnlineLauncher.steam_available()
	sh.add_child(refresh_b)
	jv.add_child(_button("Back", "Back to menu", leave))
	return h


func _build_joining() -> Control:
	var p := UiTheme.panel()
	p.name = "JoiningPage"
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	v.custom_minimum_size = Vector2(640, 0)
	p.add_child(v)
	_joining_label = Label.new()
	_joining_label.text = "Connecting..."
	_joining_label.add_theme_font_size_override("font_size", 28)
	v.add_child(_joining_label)
	var sub := Label.new()
	sub.text = "Waiting for the lobby owner to let you in."
	v.add_child(sub)
	v.add_child(_button("Cancel", "Cancel", leave_session))
	return p


func _build_lobby() -> Control:
	var p := UiTheme.panel()
	p.name = "LobbyPage"
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	v.custom_minimum_size = Vector2(900, 0)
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
	_lobby_status = Label.new()
	_lobby_status.name = "LobbyStatus"
	_lobby_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lobby_status.custom_minimum_size = Vector2(860, 0)
	v.add_child(_lobby_status)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	v.add_child(h)
	start_button = _button("StartGame", "Start game", start_game, ButtonStyle.PRIMARY)
	h.add_child(start_button)
	var inv := _button("Invite", "Invite Steam friends", func(): OnlineLauncher.steam_invite_friends(0),
		ButtonStyle.SECONDARY, "Steam invites come with M4 N2")
	inv.disabled = not OnlineLauncher.steam_available()
	h.add_child(inv)
	var wb := _button("OpenWindow2", "Open another client window", open_client_window)
	h.add_child(wb)
	_window_buttons.append(wb)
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


func _fill_steam_list(list: ItemList, lobbies: Array) -> void:
	list.clear()
	for l in lobbies:
		list.add_item("%s  (%d / %d)" % [l.get("name", "?"), int(l.get("players", 0)), int(l.get("max", 0))])
	if lobbies.is_empty():
		list.add_item("No lobbies found.")
		list.set_item_disabled(0, true)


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


## Host on the in-process test network (peer 1).
func host_local() -> void:
	message = ""
	var cfg := build_host_config()
	if not ("human" in cfg["seats"]):
		_fail("Keep at least one Human seat for yourself.")
		return
	var t = OnlineLauncher.loopback_transport(_tree(), OnlineLauncher.HOST_PEER)
	if t == null:
		_fail("A game is already hosted on this PC (peer %d is connected)." % OnlineLauncher.HOST_PEER)
		return
	_use_session(OnlineLauncher.make_session(t))
	var err: String = s.host(cfg)
	if err != "":
		leave_session()
		_fail("Can't host: " + err)
		return
	page = "lobby"
	refresh()


## Join the in-process test network (peer id from the field, else the next free one).
func join_local() -> void:
	message = ""
	var peer := -1
	var txt := peer_edit.text.strip_edges() if peer_edit != null else ""
	if txt.is_valid_int():
		peer = txt.to_int()
		if peer == OnlineLauncher.HOST_PEER and OnlineLauncher.hub != null \
				and OnlineLauncher.hub.is_online(OnlineLauncher.HOST_PEER):
			_fail("Peer %d is the lobby owner." % peer)
			return
	var t = OnlineLauncher.loopback_transport(_tree(), peer)
	if t == null:
		_fail("Peer %d is already connected." % peer)
		return
	_use_session(OnlineLauncher.make_session(t))
	s.local_versions.merge(versions_override, true)
	page = "joining"
	s.join()
	refresh()


func start_game() -> void:
	if s == null:
		return
	var err: String = s.start_game()
	if err != "":
		_lobby_status.text = err
		_lobby_status.add_theme_color_override("font_color", Color(1.0, 0.5, 0.45))


func open_client_window() -> void:
	if is_inside_tree():
		OnlineLauncher.open_client_window(get_tree())


## Leave the lobby (or stop joining): back to the start page.
func leave_session() -> void:
	close_connection()
	page = "start"
	refresh()


## Back to the menu (or close this client window).
func leave() -> void:
	close_connection()
	OnlineLauncher.leave_to_menu(self)


func close_connection() -> void:
	if s != null:
		OnlineLauncher.close_session(s)
		s = null


func _use_session(session) -> void:
	s = session
	_started = false
	s.lobby_changed.connect(func(_sess): queue_refresh())
	s.state_changed.connect(queue_refresh)
	s.join_refused.connect(_on_refused)
	s.game_started.connect(_on_game_started)


func _on_refused(reason: String) -> void:
	close_connection()
	page = "start"
	_fail(reason)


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


func _tree() -> SceneTree:
	return get_tree() if is_inside_tree() else null


func _process(_delta: float) -> void:
	poll()


## Poll the session until the game starts (the game scene polls after that).
func poll() -> void:
	if s != null and not _started:
		s.poll()
		if s != null and s.state == NetSession.State.FAILED and page != "start":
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
	_start_page.visible = page == "start"
	_joining_page.visible = page == "joining"
	if page == "joining" and s != null and s.state == NetSession.State.LOBBY:
		page = "lobby"
	_lobby_page.visible = page == "lobby"
	if page == "lobby":
		_fill_lobby()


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
			Color(0.6, 0.95, 0.6) if ok else Color(1.0, 0.82, 0.45))
		_lobby_seats.add_child(h)
	var peers := PackedStringArray()
	for p in s.members():
		peers.append(str(p))
	_lobby_members.text = "Members (peer ids): %s.   Connected to you: %s." % [", ".join(peers),
		", ".join(PackedStringArray(connected.map(func(x): return str(x)))) if not connected.is_empty() else "nobody"]
	start_button.visible = s.is_host
	start_button.disabled = not all_in
	var host_peer: int = str(sess.get("host", "-1")).to_int()
	if s.is_host:
		_lobby_status.text = "Everyone is in: start when you are ready." if all_in \
			else "Waiting for players to take the open seats."
		_lobby_status.add_theme_color_override("font_color", UiTheme.TEXT)
	elif not (host_peer in connected):
		_lobby_status.text = "The lobby owner has left. Leave the lobby."
		_lobby_status.add_theme_color_override("font_color", Color(1.0, 0.5, 0.45))
	else:
		_lobby_status.text = "Waiting for the lobby owner to start the game."
		_lobby_status.add_theme_color_override("font_color", UiTheme.TEXT)
	for b in _window_buttons:
		b.visible = OnlineLauncher.hub != null or page == "start"
