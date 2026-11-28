extends Control
## Six-way facing picker: a flat-top hexagon whose six edge segments are
## buttons (N, NE, SE, S, SW, NW, matching Hex facings 0..5). The chosen
## facing is lit in `color`; the ship token is drawn in the middle, rotated.
## Pure view: emits facing_picked(f); the owner sets `facing`.
## Use via: const FacingPicker = preload("res://scripts/ui/placement/facing_picker.gd")

const Hex = preload("res://scripts/core/hex.gd")

const NAMES := ["N", "NE", "SE", "S", "SW", "NW"]

signal facing_picked(facing: int)

var facing := 0:
	set(v):
		facing = posmod(v, 6)
		queue_redraw()
var color := Color(0.85, 0.68, 0.3)
var token: Texture2D:
	set(v):
		token = v
		queue_redraw()

var _hover := -1


func _ready() -> void:
	custom_minimum_size = Vector2(170, 170)
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	mouse_exited.connect(func():
		_hover = -1
		queue_redraw())


func _radius() -> float:
	return minf(size.x, size.y) * 0.5 - 4.0


## Corner k of a flat-top hexagon (k = 0 is east, clockwise on screen).
func _corner(c: Vector2, r: float, k: int) -> Vector2:
	var a := deg_to_rad(60.0 * k)
	return c + Vector2(cos(a), sin(a)) * r


## The two corners bounding the edge that facing f points through.
## Facing 0 (north) is the top edge: corners 4 (240 deg) and 5 (300 deg).
func _edge_corners(f: int) -> Array:
	return [posmod(4 + f, 6), posmod(5 + f, 6)]


func _draw() -> void:
	var c := size / 2.0
	var R := _radius()
	var r := R * 0.58
	draw_colored_polygon(_hexagon(c, R), Color(0.05, 0.07, 0.1, 0.9))
	for f in range(6):
		var ks := _edge_corners(f)
		var quad := PackedVector2Array([_corner(c, R, ks[0]), _corner(c, R, ks[1]),
			_corner(c, r, ks[1]), _corner(c, r, ks[0])])
		var fill := Color(0.2, 0.25, 0.32)
		if f == facing:
			fill = color
		elif f == _hover:
			fill = Color(0.35, 0.42, 0.52)
		draw_colored_polygon(quad, fill)
		quad.append(quad[0])
		draw_polyline(quad, Color(0, 0, 0, 0.7), 2.0)
		var mid := c + Vector2.UP.rotated(Hex.facing_to_radians(f)) * (R + r) * 0.5 * 0.866
		var font := get_theme_default_font()
		var fs := 15
		var txt: String = NAMES[f]
		var w := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		draw_string(font, mid + Vector2(-w / 2.0, fs * 0.35), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
			Color.BLACK if f == facing else Color(0.9, 0.9, 0.9))
	if token:
		var s := r * 1.7
		draw_set_transform(c, Hex.facing_to_radians(facing), Vector2.ONE)
		draw_texture_rect(token, Rect2(-Vector2(s, s) / 2.0, Vector2(s, s)), false)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _hexagon(c: Vector2, r: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for k in range(6):
		pts.append(_corner(c, r, k))
	return pts


## Facing under a local point, or -1 (centre or outside).
func facing_at(p: Vector2) -> int:
	var d := p - size / 2.0
	if d.length() < _radius() * 0.3 or d.length() > _radius() + 2.0:
		return -1
	# Angle clockwise from north, in 60 degree sectors centred on each facing.
	var a := fposmod(rad_to_deg(atan2(d.x, -d.y)) + 30.0, 360.0)
	return int(a / 60.0) % 6


func _gui_input(event: InputEvent) -> void:
	var mm := event as InputEventMouseMotion
	if mm:
		var h := facing_at(mm.position)
		if h != _hover:
			_hover = h
			queue_redraw()
		return
	var mb := event as InputEventMouseButton
	if mb and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		var f := facing_at(mb.position)
		if f >= 0:
			facing_picked.emit(f)
			accept_event()
	elif mb and mb.pressed and mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		facing_picked.emit(posmod(facing + (1 if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1), 6))
		accept_event()
