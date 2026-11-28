extends Control
## A row of small boxes, the first `filled` of `count` drawn solid.
## Used for the hull track (PlayerState.MAX_HULL pips, set by the caller;
## coloured like the command mat: cream boxes with a seat-colour border, solid
## seat colour while the hull holds) and for the three tick slots.
## Pure drawing, no game logic.
## Use via: const PipRow = preload("res://scripts/ui/hud/pip_row.gd")

var count := 0:
	set(v):
		count = v
		_resize()
var filled := 0:
	set(v):
		if filled != v:
			filled = v
			queue_redraw()
## Per-pip override (Array of bool); when not empty it wins over `filled`.
var mask: Array = []:
	set(v):
		mask = v
		queue_redraw()
var pip := Vector2(14, 16):
	set(v):
		pip = v
		_resize()
var gap := 3.0
var color := Color.WHITE:
	set(v):
		color = v
		queue_redraw()
var empty_color := Color(0.99, 0.97, 0.9, 0.18)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	_resize()


func _resize() -> void:
	custom_minimum_size = Vector2(count * pip.x + max(count - 1, 0) * gap, pip.y)
	queue_redraw()


func is_on(k: int) -> bool:
	if not mask.is_empty():
		return k < mask.size() and bool(mask[k])
	return k < filled


func _draw() -> void:
	var y := (size.y - pip.y) * 0.5
	for k in range(count):
		var r := Rect2(Vector2(k * (pip.x + gap), y), pip)
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(3)
		sb.border_color = color
		sb.set_border_width_all(2)
		sb.bg_color = color if is_on(k) else empty_color
		draw_style_box(sb, r)
