extends RefCounted
## Online plumbing for the UI (M4 U2): creates ENet transports and sessions,
## moves between menu, lobby and game, opens extra local client windows and
## keeps the player's online settings (last address, port) in the settings
## file (scripts/ui/common/settings.gd, section "online").
## Use via: const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
##
## Online play is direct connect over ENet (scripts/net/enet_transport.gd,
## docs/ARCHITECTURE.md "Transport (ENet)"): the lobby owner hosts on a UDP
## port (default 52766), the others join "address:port". Peer ids are handed
## out by the host's transport (host = 1, joiners 2, 3, ...); a client keeps
## its credentials (peer id + rejoin token) with its sealed secrets
## (SecretStore) so a restarted client can rejoin.
##
## Local testing: "Open another client window" (lobby page, host only) puts a
## second client in its own OS window of the same process; it joins the host
## at 127.0.0.1:<port> over real ENet, exactly like another PC would. The
## in-memory LoopbackHub is no longer used by the UI (headless tests only).

const NetSession = preload("res://scripts/net/net_session.gd")
const EnetTransport = preload("res://scripts/net/enet_transport.gd")
const LoopbackTransport = preload("res://scripts/net/loopback_transport.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")

const LOBBY_SCENE := "res://scenes/online_lobby.tscn"
const GAME_SCENE := "res://scenes/game.tscn"
const DEFAULT_PORT := EnetTransport.DEFAULT_PORT
## Joiners the host's transport admits (the session refuses extras itself).
const MAX_CLIENTS := 5

## Client windows opened so far (for titles).
static var windows_opened := 0


# ---------------------------------------------------------------- transports

## Host on UDP `port`. Returns [transport, ""] or [null, error text].
static func enet_host(port: int, max_clients: int = MAX_CLIENTS) -> Array:
	if port < 1 or port > 65535:
		return [null, "The port must be a number from 1 to 65535."]
	var t = EnetTransport.new()
	var err: int = t.host(port, max_clients)
	if err == ERR_CANT_CREATE:
		return [null, ("Can't host on UDP port %d: it is already in use (is another copy of the game "
			+ "hosting?). Close that game or pick another port.") % port]
	if err != OK:
		return [null, "Can't host on UDP port %d (%s)." % [port, error_string(err)]]
	return [t, ""]


## Start joining `address` ("host:port", "[v6]:port", or a bare host: the
## default port). `credentials` reclaim a seat (rejoin). Returns
## [transport, host, port, ""] or [null, host, port, error text].
static func enet_join(address: String, credentials: Dictionary = {}, connect_timeout_ms: int = 0) -> Array:
	var hp: Array = EnetTransport.split_address(address, DEFAULT_PORT)
	var host: String = hp[0]
	var port: int = hp[1]
	if host == "":
		return [null, host, port, "Type the host's address, e.g. 192.168.1.20:%d" % DEFAULT_PORT]
	if port < 1 or port > 65535:
		return [null, host, port, "The port must be a number from 1 to 65535."]
	var t = EnetTransport.new()
	if connect_timeout_ms > 0:
		t.connect_timeout_ms = connect_timeout_ms
	var err: int = t.join(host, port, credentials)
	if err != OK:
		var why: String = t.error_reason if t.error_reason != "" else error_string(err)
		return [null, host, port, "Can't join %s: %s" % [address.strip_edges(), why]]
	return [t, host, port, ""]


## This PC's IPv4 addresses in the private ranges (10/8, 172.16/12,
## 192.168/16), 192.168 first: what LAN players type to join.
static func lan_addresses() -> Array:
	var out := []
	for a in IP.get_local_addresses():
		if is_private_ipv4(a) and not (a in out):
			out.append(a)
	out.sort_custom(func(x, y):
		var px := 0 if x.begins_with("192.168.") else 1
		var py := 0 if y.begins_with("192.168.") else 1
		return px < py if px != py else x < y)
	return out


static func is_private_ipv4(a: String) -> bool:
	if not a.is_valid_ip_address() or a.contains(":"):
		return false
	var p := a.split(".")
	if p.size() != 4:
		return false
	var b0 := p[0].to_int()
	var b1 := p[1].to_int()
	return b0 == 10 or (b0 == 172 and b1 >= 16 and b1 <= 31) or (b0 == 192 and b1 == 168)


# ---------------------------------------------------------------- settings

## "host_port" / "last_address" (Settings, section "online"; tests point
## Settings.path elsewhere). `default` is used only for keys Settings does
## not know.
static func load_setting(key: String, default):
	var v = Settings.get_value("online", key)
	return default if v == null else v


static func save_setting(key: String, value) -> void:
	Settings.set_value("online", key, value)


# ---------------------------------------------------------------- sessions

## A NetSession on `transport` whose secrets stored by an earlier run of this
## client (SecretStore) are imported as soon as its game starts, before the
## first reveal (a restarted client rejoining mid-game). `address` (a
## SecretStore.address_key) is what the client joined; it is kept on the
## session (meta "join_address") so the controller can save a rejoin record.
static func make_session(transport, address: String = ""):
	var s = NetSession.new(transport)
	if address != "":
		s.set_meta("join_address", address)
	var w: WeakRef = weakref(s)   # no reference cycle through the signal
	s.game_started.connect(func():
		var ss = w.get_ref()
		if ss != null:
			restore_secrets(ss))
	return s


## Import this client's stored secrets for the session (see SecretStore).
static func restore_secrets(s) -> int:
	return SecretStore.load_into(s)


## Disconnect the session's transport (the others pause until we are back).
## A host also removes its UPnP port mapping; that runs on a thread, so the
## transport is kept polled (UpnpCloser) until the router answers.
static func close_session(s) -> void:
	if s == null:
		return
	var t = s.transport
	if t is LoopbackTransport:
		var hub = t._hub()
		if hub != null:
			hub.disconnect_peer(t.local_id())
	elif t is EnetTransport:
		var closing: bool = t.is_host() and t.upnp_close() == OK
		t.close()
		if closing:
			UpnpCloser.keep(t)
	elif t != null and t.has_method("close"):
		t.close()


## Keeps a closed host transport polled until its UPnP close finishes (or
## 10 s pass), so the router mapping is removed after the lobby is gone.
class UpnpCloser extends Node:
	var t
	var until := 0

	static func keep(transport) -> void:
		var tree = Engine.get_main_loop()
		if not (tree is SceneTree):
			return
		var n := UpnpCloser.new()
		n.name = "UpnpCloser"
		n.t = transport
		n.until = Time.get_ticks_msec() + 10000
		transport.upnp_finished.connect(func(op, _ok, _msg, _ip):
			if op == "close" and is_instance_valid(n):
				n.queue_free())
		tree.root.add_child.call_deferred(n)

	func _process(_delta: float) -> void:
		t.poll()
		if Time.get_ticks_msec() > until:
			queue_free()


# ---------------------------------------------------------------- scenes

## Replace `from` (the menu, a lobby, a game) with the lobby screen. Works in
## the main window and in a client window.
static func goto_lobby(from: Node, options: Dictionary = {}) -> Node:
	var lobby: Node = load(LOBBY_SCENE).instantiate()
	for k in options:
		lobby.set(k, options[k])
	_swap(from, lobby)
	return lobby


## Replace `from` with the game scene, driven by the started session `s`.
static func goto_online_game(from: Node, s) -> Node:
	var game: Node = load(GAME_SCENE).instantiate()
	game.config = {"net_session": s}
	_swap(from, game)
	return game


## Back to the main menu, or close the client window `from` is in.
static func leave_to_menu(from: Node) -> void:
	if not from.is_inside_tree():
		return
	var tree := from.get_tree()
	var w := from.get_window()
	if w != tree.root:
		w.queue_free()
		return
	SceneRouter.goto_menu(tree)


## Open another client (a lobby that joins `address` at once) in its own OS
## window of this process: a second player on one PC, over real ENet.
static func open_client_window(tree: SceneTree, address: String) -> Window:
	windows_opened += 1
	tree.root.gui_embed_subwindows = false
	var w := Window.new()
	w.title = "Tides of Brass: local client %d" % (windows_opened + 1)
	w.size = Vector2i(1280, 720)
	w.position = Vector2i(60 + 40 * windows_opened, 60 + 40 * windows_opened)
	w.content_scale_size = Vector2i(1920, 1080)
	w.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	w.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	w.close_requested.connect(func(): _close_window(w))
	tree.root.add_child(w)
	var lobby: Node = load(LOBBY_SCENE).instantiate()
	lobby.set("auto_join_address", address)
	w.add_child(lobby)
	return w


static func _close_window(w: Window) -> void:
	for n in w.find_children("*", "", true, false):
		if n.has_method("close_connection"):
			n.close_connection()
	w.queue_free()


static func _swap(old: Node, new: Node) -> void:
	var tree := old.get_tree()
	if old == tree.current_scene:
		tree.root.add_child(new)
		tree.current_scene = new
	else:
		old.get_parent().add_child(new)
	old.queue_free()
