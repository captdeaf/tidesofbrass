extends RefCounted
## Online plumbing for the UI (M4 U1): creates transports and sessions,
## moves between menu, lobby and game, and opens extra local client windows.
## All Steam-specific work is behind the seams marked "N2" below.
## Use via: const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
##
## Local testing without Steam: every client of one Godot process shares one
## in-memory LoopbackHub (`hub`, stepped every frame by a HubDriver node
## under the tree root). The host is peer 1; joiners take the next free peer
## id (or a given one: a restarted client rejoins with its old id).
## "Open another client window" puts a second lobby in its own OS window
## (same process, same hub), so one PC can play both sides.

const NetSession = preload("res://scripts/net/net_session.gd")
const LoopbackHub = preload("res://scripts/net/loopback_hub.gd")
const LoopbackTransport = preload("res://scripts/net/loopback_transport.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")

const LOBBY_SCENE := "res://scenes/online_lobby.tscn"
const GAME_SCENE := "res://scenes/game.tscn"
const HOST_PEER := 1
const DRIVER_NAME := "LoopbackHubDriver"

## The in-process hub (null until a local game is hosted or joined).
static var hub = null
## Client windows opened so far (for titles).
static var windows_opened := 0
static var _driver: Node = null


## Steps the hub once per frame.
class HubDriver extends Node:
	func _process(_delta: float) -> void:
		var h = load("res://scripts/ui/online/online_launcher.gd").hub
		if h != null:
			h.step()


# ---------------------------------------------------------------- local hub (loopback)

static func local_hub(tree: SceneTree):
	if hub == null:
		hub = LoopbackHub.new(1)
		hub.record_traffic = false
	if tree != null and (_driver == null or not is_instance_valid(_driver)):
		_driver = HubDriver.new()
		_driver.name = DRIVER_NAME
		_driver.process_priority = -100   # deliver before the clients poll
		tree.root.add_child.call_deferred(_driver)
	return hub


## The smallest peer id >= 2 not online on the hub.
static func next_free_peer() -> int:
	var id := 2
	while hub != null and hub.is_online(id):
		id += 1
	return id


## A transport on the local hub for `peer` (-1: the next free id). Returns
## null if that peer is already online.
static func loopback_transport(tree: SceneTree, peer: int = -1):
	var h = local_hub(tree)
	if peer < 0:
		peer = next_free_peer()
	if h.is_online(peer):
		return null
	return h.connect_peer(peer)


# ---------------------------------------------------------------- Steam (N2 seams)

## N2: true once the GodotSteam addon is loaded and the Steam client runs
## (e.g. Engine.has_singleton("Steam") and Steam.isSteamRunning()).
static func steam_available() -> bool:
	return false


## N2: a SteamTransport (scripts/net/steam_transport.gd, implementing
## transport.gd) for a lobby this client created or joined. The lobby screen
## then uses it exactly like a loopback transport: make_session(t), host()
## or join().
static func steam_transport(_lobby_id: int):
	return null


## N2: ask Steam for the open lobbies of this game; calls
## done.call([{"id": int, "name": String, "players": int, "max": int}, ...]).
static func steam_lobbies(done: Callable) -> void:
	done.call([])


## N2: open Steam's invite dialog for the lobby (friends join through it,
## and a join request from an invite should open the lobby screen in join
## mode with steam_transport(lobby)).
static func steam_invite_friends(_lobby_id: int) -> void:
	pass


# ---------------------------------------------------------------- sessions

## A NetSession on `transport` whose secrets stored by an earlier run of this
## client (SecretStore) are imported as soon as its game starts, before the
## first reveal (a restarted client rejoining mid-game).
static func make_session(transport):
	var s = NetSession.new(transport)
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
static func close_session(s) -> void:
	if s == null:
		return
	var t = s.transport
	if t is LoopbackTransport:
		if hub != null:
			hub.disconnect_peer(t.local_id())
	elif t != null and t.has_method("close"):
		t.close()   # N2: SteamTransport leaves the lobby / closes its sessions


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


## Open another client (a lobby in join mode) in its own OS window, on the
## local hub.
static func open_client_window(tree: SceneTree) -> Window:
	local_hub(tree)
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
	lobby.set("auto_join", true)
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
