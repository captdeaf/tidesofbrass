extends Node
## Game scene root. Wires the controller, the board view and every panel,
## then starts the match. Panels are wired generically: any node under
## UI/Root (or the Panels node) with a `setup(controller, board_view)`
## method gets it, in tree order. Replacing a panel scene needs no change here.
##
## `config` is set by SceneRouter.goto_game() (hot-seat) or
## OnlineLauncher.goto_online_game() (online) before the node enters the
## tree. Hot-seat: see GameController.setup() for its keys. Online: the
## config holds "net_session" (a started NetSession); the GameController node
## is then replaced by an OnlineController (same seam, same panels) and the
## OnlineOverlay (waiting list, own orders, paused / error screens) is added
## on top. Without a config (scene run directly from the editor) a Red human
## vs Blue Normal bot game starts.

const OnlineController = preload("res://scripts/ui/online/online_controller.gd")
const OnlineOverlay = preload("res://scripts/ui/online/online_overlay.gd")
const TutorialDirector = preload("res://scripts/ui/tutorial/tutorial_director.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")

@onready var controller = $GameController
@onready var board_view = $BoardView

var config: Dictionary = {}


func _ready() -> void:
	if config.is_empty():
		config = {"player_count": 2, "map": "map1", "seats": ["human", "normal"], "manual_placement": true}
	RenderingServer.set_default_clear_color(Color(0.1, 0.17, 0.24))
	if is_inside_tree():
		Sfx.install(get_tree())   # no-op if the menu already did (or headless)
	if config.has("net_session"):
		_go_online()
	controller.setup(config)
	if bool(config.get("tutorial", false)) and not config.has("net_session"):
		_add_tutorial()
	board_view.setup(controller.m)
	controller.state_changed.connect(_on_state_changed)
	controller.match_replaced.connect(_on_match_replaced)
	for n in _panels():
		n.setup(controller, board_view)
	controller.start.call_deferred()


## Online: swap in the OnlineController and add the online overlay.
func _go_online() -> void:
	var old: Node = controller
	var oc := OnlineController.new()
	oc.name = "GameController"
	remove_child(old)
	old.free()
	add_child(oc)
	move_child(oc, 0)
	controller = oc
	var ov := OnlineOverlay.new()
	ov.name = "OnlineOverlay"
	get_node("UI/Root").add_child(ov)


## Tutorial (M5 T1): the director / overlay goes under UI/Root just before
## the handoff cover (which must stay last); its setup() swaps Blue's bot for
## the scripted tutorial opponent. No rematch (it would pick a new seed).
func _add_tutorial() -> void:
	controller.can_rematch = false
	var t := TutorialDirector.new()
	t.name = "Tutorial"
	var root := get_node("UI/Root")
	root.add_child(t)
	var handoff := root.get_node_or_null("HandoffScreen")
	if handoff != null:
		root.move_child(t, handoff.get_index())


## Panels in wiring order.
func _panels() -> Array:
	var out := []
	for root in [get_node_or_null("Panels"), get_node_or_null("UI/Root")]:
		if root == null:
			continue
		for c in root.get_children():
			if c.has_method("setup"):
				out.append(c)
	return out


func _on_state_changed() -> void:
	# Keep tokens in step outside playback (placement, end of turn).
	if controller.waiting_kind != "playback":
		board_view.sync()


## Online rejoin rebuilt the match from the log: every holder re-reads it.
func _on_match_replaced(nm) -> void:
	board_view.m = nm
	for n in _panels():
		if n.has_method("rebind_match"):
			n.rebind_match(nm)
	if controller.waiting_kind != "playback":
		board_view.sync()
