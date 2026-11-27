extends RefCounted
## The hexagonal sea: shape, home edges and terrain.
## Loaded from res://data/board.json and res://data/maps/<name>.json.
## Use via: const Board = preload("res://scripts/core/board.gd")

const Hex = preload("res://scripts/core/hex.gd")

var radius: int = 7
var terrain: Dictionary = {}      # Vector2i -> {"kind": String, "dir": int}
var home_cells: Dictionary = {}   # player color -> Array of Vector2i
var seat_sets: Dictionary = {}    # "2".."6" -> Array of player colors
var player_colors: Dictionary = {} # color name -> "#rrggbb"
var map_name: String = "blank"
var map_image: String = ""


static func load_map(map: String = "map1"):
	var b = load("res://scripts/core/board.gd").new()
	b.load_board("res://data/board.json")
	b.load_terrain("res://data/maps/%s.json" % map)
	return b


func load_board(path: String) -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	assert(data is Dictionary, "Bad board json")
	radius = int(data["radius"])
	seat_sets = data["seat_sets"]
	player_colors = data.get("player_colors", {})
	home_cells.clear()
	for color in data["home_cells"]:
		var arr := []
		for c in data["home_cells"][color]:
			arr.append(Vector2i(int(c[0]), int(c[1])))
		home_cells[color] = arr


func load_terrain(path: String) -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	assert(data is Dictionary, "Bad map json")
	map_name = str(data.get("name", ""))
	map_image = str(data.get("image", ""))
	terrain.clear()
	for t in data["terrain"]:
		terrain[Vector2i(int(t["q"]), int(t["r"]))] = {"kind": str(t["kind"]), "dir": int(t["dir"])}


func is_valid(c: Vector2i) -> bool:
	return Hex.distance(c) <= radius


func all_cells() -> Array:
	var out := []
	for q in range(-radius, radius + 1):
		for r in range(-radius, radius + 1):
			var c := Vector2i(q, r)
			if is_valid(c):
				out.append(c)
	return out


func kind_at(c: Vector2i) -> String:
	if not terrain.has(c):
		return ""
	return terrain[c]["kind"]


func is_island(c: Vector2i) -> bool:
	return kind_at(c) == "island"


func is_reef(c: Vector2i) -> bool:
	return kind_at(c) == "reef"


func current_dir(c: Vector2i) -> int:
	## Returns the current's facing, or -1 if c is not a current hex.
	if kind_at(c) == "current":
		return int(terrain[c]["dir"])
	return -1


func buoys(kind: String) -> Array:
	var out := []
	for c in terrain:
		if terrain[c]["kind"] == kind:
			out.append(c)
	return out


func home_of(c: Vector2i) -> String:
	for color in home_cells:
		if c in home_cells[color]:
			return color
	return ""


func seats_for(player_count: int) -> Array:
	return seat_sets[str(player_count)]
