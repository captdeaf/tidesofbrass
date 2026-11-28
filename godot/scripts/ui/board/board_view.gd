extends Node2D
## Board view: the board PNG, Flagship tokens, mines, hover outline + label,
## highlighted cells. Draws the Match state; never changes it.
##
## World units: board image pixels, origin at the image centre,
## cell centre = Hex.to_pixel(cell, HEX_SIZE).
##
## API for panels:
##   setup(m)                       build sprites for a match
##   sync()                         snap every token / mine to the match state
##   ship_sprite(i) -> Sprite2D     token of player i (for playback tweens)
##   cell_to_world(c) / world_to_cell(p)
##   set_highlight(cells, color)    fill cells (e.g. legal placement hexes)
##   clear_highlight()
##   set_ghost(i, cell, facing)     translucent token preview; clear_ghost()
##   set_mines_visible(on)          hide / show the mine tokens (playback draws its own)
##   mines_visible() -> bool
##   signal cell_hovered(cell, valid)   cell under the mouse changed
##   signal cell_clicked(cell, button)  left/right click on a valid cell
##                                       (only when not over a GUI control)
## Overlays for later tasks (U3 ghost paths / fire arcs): add Node2D children
## to `overlay_root` (drawn above the board, below the tokens).

const Hex = preload("res://scripts/core/hex.gd")
const BoardCamera = preload("res://scripts/ui/board/board_camera.gd")

## Must match S_HEX in tools/asset_gen/render_world.py (board images).
const HEX_SIZE := 112.0
## Ship and terrain tokens are drawn for a hex of size 256 px.
const TOKEN_HEX_SIZE := 256.0
const MINE_TEXTURE := "res://assets/tokens/terrain_mine.png"

signal cell_hovered(cell: Vector2i, valid: bool)
signal cell_clicked(cell: Vector2i, button: int)

var m = null
var camera: Camera2D
var board_sprite: Sprite2D
var overlay_root: Node2D
var ships := {}            # player index -> Sprite2D
var hovered := Vector2i(999, 999)
var hover_valid := false
## Shows the hover label (axial coords + terrain). Panels may turn it off.
var show_hover_label := true
## No spoilers: while set and returning a non-empty Dictionary, the hover
## label describes ships and mines from it instead of the (already resolved)
## match: {"ships": {i: {"pos": Vector2i, "alive": bool}}, "mines": {Vector2i: armed}}.
## The playback sets it to the state it is showing.
var hover_state: Callable = Callable()

var _mine_root: Node2D
var _ship_root: Node2D
var _draw_layer: _CellLayer     # highlighted cells (below tokens)
var _hover_draw: _CellLayer     # hover outline (above tokens)
var _hover_label: Label
var _hover_layer: CanvasLayer
var _ghost: Sprite2D


func _ready() -> void:
	board_sprite = Sprite2D.new()
	board_sprite.name = "Board"
	add_child(board_sprite)
	_draw_layer = _CellLayer.new()
	_draw_layer.name = "Cells"
	add_child(_draw_layer)
	overlay_root = Node2D.new()
	overlay_root.name = "Overlays"
	add_child(overlay_root)
	_mine_root = Node2D.new()
	_mine_root.name = "Mines"
	add_child(_mine_root)
	_ship_root = Node2D.new()
	_ship_root.name = "Ships"
	add_child(_ship_root)
	_hover_draw = _CellLayer.new()
	_hover_draw.name = "Hover"
	add_child(_hover_draw)
	_ghost = Sprite2D.new()
	_ghost.modulate = Color(1, 1, 1, 0.55)
	_ghost.scale = Vector2.ONE * (HEX_SIZE / TOKEN_HEX_SIZE)
	_ghost.visible = false
	add_child(_ghost)
	camera = get_node_or_null("BoardCamera")
	if camera == null:
		camera = BoardCamera.new()
		camera.name = "BoardCamera"
		add_child(camera)
	_hover_layer = CanvasLayer.new()
	_hover_layer.layer = 1
	add_child(_hover_layer)
	_hover_label = Label.new()
	_hover_label.add_theme_font_size_override("font_size", 20)
	_hover_label.add_theme_color_override("font_color", Color(1, 0.97, 0.88))
	_hover_label.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	_hover_label.add_theme_constant_override("outline_size", 6)
	_hover_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hover_label.visible = false
	_hover_layer.add_child(_hover_label)


func setup(match_obj) -> void:
	m = match_obj
	board_sprite.texture = load(m.board.map_image)
	for s in ships.values():
		s.queue_free()
	ships.clear()
	for p in m.players:
		var s := Sprite2D.new()
		s.name = "Ship_%s" % p.color
		s.texture = load("res://assets/tokens/ship_%s_flagship.png" % p.color.to_lower())
		s.scale = Vector2.ONE * (HEX_SIZE / TOKEN_HEX_SIZE)
		_ship_root.add_child(s)
		ships[p.index] = s
	if camera.has_method("fit_to"):
		camera.fit_to(board_size())
	sync()


func board_size() -> Vector2:
	return board_sprite.texture.get_size() if board_sprite.texture else Vector2(2900, 3250)


func ship_sprite(i: int) -> Sprite2D:
	return ships.get(i)


func cell_to_world(c: Vector2i) -> Vector2:
	return Hex.to_pixel(c, HEX_SIZE)


func world_to_cell(p: Vector2) -> Vector2i:
	return Hex.from_pixel(p, HEX_SIZE)


## Snap tokens and mines to the match state (no animation).
func sync() -> void:
	if m == null:
		return
	var placed := placed_players()
	for p in m.players:
		var s: Sprite2D = ships[p.index]
		s.visible = placed.has(p.index)
		s.position = cell_to_world(p.pos)
		s.rotation = Hex.facing_to_radians(p.facing)
		s.modulate = Color.WHITE if p.alive else Color(1, 1, 1, 0.25)
	sync_mines()


func sync_mines() -> void:
	for c in _mine_root.get_children():
		c.queue_free()
	var tex: Texture2D = load(MINE_TEXTURE)
	for cell in m.mines:
		var info: Dictionary = m.mines[cell]
		var s := Sprite2D.new()
		s.texture = tex
		s.scale = Vector2.ONE * (HEX_SIZE / TOKEN_HEX_SIZE) * 0.8
		s.position = cell_to_world(cell)
		s.modulate = Color.WHITE if info.get("armed", false) else Color(1, 1, 1, 0.5)
		_mine_root.add_child(s)


## Hide or show the mine tokens drawn from the match (the playback hides
## them and animates its own while it replays a turn).
func set_mines_visible(on: bool) -> void:
	_mine_root.visible = on


func mines_visible() -> bool:
	return _mine_root.visible


## Players whose Flagship is on the board. With manual placement, ships
## appear as they are placed (public "place" events in the history).
func placed_players() -> Dictionary:
	var out := {}
	if m.current_placer() < 0:
		for p in m.players:
			out[p.index] = true
		return out
	for e in m.history:
		if e.get("type", "") == "place":
			out[int(e["player"])] = true
	return out


func set_highlight(cells: Array, color: Color = Color(1, 0.85, 0.3, 0.35)) -> void:
	_draw_layer.highlight = cells.duplicate()
	_draw_layer.highlight_color = color
	_draw_layer.queue_redraw()


func clear_highlight() -> void:
	set_highlight([])


func set_ghost(i: int, cell: Vector2i, facing: int) -> void:
	_ghost.texture = ships[i].texture
	_ghost.position = cell_to_world(cell)
	_ghost.rotation = Hex.facing_to_radians(facing)
	_ghost.visible = true


func clear_ghost() -> void:
	_ghost.visible = false


func _process(_delta: float) -> void:
	if m == null:
		return
	var over_gui := get_viewport().gui_get_hovered_control() != null
	var cell := world_to_cell(get_local_mouse_position())
	var valid: bool = m.board.is_valid(cell) and not over_gui
	if cell != hovered or valid != hover_valid:
		hovered = cell
		hover_valid = valid
		_hover_draw.hover = cell if valid else null
		_hover_draw.queue_redraw()
		cell_hovered.emit(cell, valid)
	_hover_label.visible = valid and show_hover_label
	if _hover_label.visible:
		_hover_label.text = describe_cell(cell)
		_hover_label.position = get_viewport().get_mouse_position() + Vector2(22, 18)


func _unhandled_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb and mb.pressed and (mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT):
		var cell := world_to_cell(get_local_mouse_position())
		if m != null and m.board.is_valid(cell):
			cell_clicked.emit(cell, mb.button_index)


const _DIR_NAMES := ["N", "NE", "SE", "S", "SW", "NW"]


## "(q, r)  terrain" text for the hover label (public information only).
func describe_cell(c: Vector2i) -> String:
	var parts := ["(%d, %d)" % [c.x, c.y]]
	var kind: String = m.board.kind_at(c)
	if kind == "current":
		parts.append("current -> %s" % _DIR_NAMES[m.board.current_dir(c)])
	elif kind != "":
		parts.append(kind)
	else:
		parts.append("open sea")
	var home: String = m.board.home_of(c)
	if home != "":
		parts.append("%s home edge" % home)
	var shown: Dictionary = hover_state.call() if hover_state.is_valid() else {}
	if not shown.is_empty():
		var mines: Dictionary = shown.get("mines", {})
		if mines.has(c):
			parts.append("mine%s" % ("" if mines[c] else " (unarmed)"))
		var ships_at: Dictionary = shown.get("ships", {})
		for p in m.players:
			var st: Dictionary = ships_at.get(p.index, {})
			if not st.is_empty() and st.get("pos") == c:
				parts.append("%s Flagship%s" % [p.color, "" if st.get("alive", true) else " (sunk)"])
		return "  ".join(PackedStringArray(parts))
	if m.mines.has(c):
		parts.append("mine%s" % ("" if m.mines[c].get("armed", false) else " (unarmed)"))
	var placed := placed_players()
	for p in m.players:
		if placed.has(p.index) and p.pos == c:
			parts.append("%s Flagship%s" % [p.color, "" if p.alive else " (sunk)"])
	return "  ".join(PackedStringArray(parts))


## Draws highlighted cells and the hover outline in board space.
class _CellLayer extends Node2D:
	var highlight: Array = []
	var highlight_color := Color(1, 0.85, 0.3, 0.35)
	var hover = null

	func _draw() -> void:
		for c in highlight:
			var pts := _corners(c)
			draw_colored_polygon(pts, highlight_color)
			pts.append(pts[0])
			draw_polyline(pts, Color(highlight_color, 0.9), 4.0)
		if hover != null:
			var pts := _corners(hover)
			pts.append(pts[0])
			draw_polyline(pts, Color(1, 1, 1, 0.95), 6.0)

	func _corners(c: Vector2i) -> PackedVector2Array:
		var centre := Hex.to_pixel(c, HEX_SIZE)
		var out := PackedVector2Array()
		for k in range(6):
			var a := deg_to_rad(60.0 * k)
			out.append(centre + Vector2(cos(a), sin(a)) * (HEX_SIZE - 3.0))
		return out
