extends Node
## Game scene root. Wires the controller, the board view and every panel,
## then starts the match. Panels are wired generically: any node under
## UI/Root (or the Panels node) with a `setup(controller, board_view)`
## method gets it, in tree order. Replacing a panel scene needs no change here.
##
## `config` is set by SceneRouter.goto_game() before the node enters the tree
## (see GameController.setup() for its keys). Without one (scene run
## directly from the editor) a Red human vs Blue Normal bot game starts.

@onready var controller = $GameController
@onready var board_view = $BoardView

var config: Dictionary = {}


func _ready() -> void:
	if config.is_empty():
		config = {"player_count": 2, "map": "map1", "seats": ["human", "normal"], "manual_placement": true}
	RenderingServer.set_default_clear_color(Color(0.1, 0.17, 0.24))
	controller.setup(config)
	board_view.setup(controller.m)
	controller.state_changed.connect(_on_state_changed)
	for n in _panels():
		n.setup(controller, board_view)
	controller.start.call_deferred()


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
