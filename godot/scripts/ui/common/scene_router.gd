extends RefCounted
## Switches between the top-level scenes (menu, game, debug viewer).
## Use via: const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")

const MENU_SCENE := "res://scenes/menu.tscn"
const GAME_SCENE := "res://scenes/game.tscn"
const DEBUG_SCENE := "res://scenes/debug_viewer.tscn"

## The config of the last game started this session (the setup menu reads
## its seat kinds back). The HUD keeps this script loaded during a game.
static var last_config: Dictionary = {}


static func goto_menu(tree: SceneTree) -> void:
	tree.change_scene_to_file(MENU_SCENE)


static func goto_debug(tree: SceneTree) -> void:
	tree.change_scene_to_file(DEBUG_SCENE)


## Start a game. `config` is the setup dictionary described in
## scripts/ui/game/game_controller.gd (start()).
static func goto_game(tree: SceneTree, config: Dictionary) -> Node:
	if not config.get("tutorial", false):
		last_config = config.duplicate(true)   # the tutorial doesn't change the menu's seats
	var game: Node = load(GAME_SCENE).instantiate()
	game.config = config
	var old := tree.current_scene
	tree.root.add_child(game)
	tree.current_scene = game
	if old:
		old.queue_free()
	return game


## Start the tutorial game (scripts/ui/tutorial/: fixed map and seed, a
## scripted then Easy Blue, step cards).
static func goto_tutorial(tree: SceneTree) -> Node:
	var TutorialScript = load("res://scripts/ui/tutorial/tutorial_script.gd")
	return goto_game(tree, TutorialScript.config())
