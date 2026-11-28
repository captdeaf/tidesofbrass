extends Camera2D
## Board camera: pan with middle/right mouse drag or WASD / arrow keys,
## zoom with the mouse wheel (toward the cursor, clamped), F or Home resets.

const PAN_SPEED := 900.0        # screen pixels per second for keys
const ZOOM_STEP := 1.12
const MAX_ZOOM := 1.5

var board_size := Vector2(2900, 3250)
var fit_zoom := 0.3
## Set false to freeze the camera (e.g. while a full-screen panel is up).
var input_enabled := true

var _dragging := false


func _ready() -> void:
	get_viewport().size_changed.connect(_on_size_changed)


## Frame the whole board and remember that as the reset view.
func fit_to(size: Vector2) -> void:
	board_size = size
	var vp := get_viewport_rect().size
	fit_zoom = minf(vp.x / size.x, vp.y / size.y) * 0.95
	reset_view()


func reset_view() -> void:
	zoom = Vector2.ONE * fit_zoom
	position = Vector2.ZERO


func _on_size_changed() -> void:
	var was_fit := is_equal_approx(zoom.x, fit_zoom)
	var vp := get_viewport_rect().size
	fit_zoom = minf(vp.x / board_size.x, vp.y / board_size.y) * 0.95
	if was_fit:
		reset_view()


func _min_zoom() -> float:
	return fit_zoom * 0.6


func _process(delta: float) -> void:
	if not input_enabled or _typing():
		return
	var v := Vector2.ZERO
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		v.x -= 1
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		v.x += 1
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		v.y -= 1
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		v.y += 1
	if v != Vector2.ZERO:
		position += v.normalized() * PAN_SPEED * delta / zoom.x
		_clamp()


func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit


func _unhandled_input(event: InputEvent) -> void:
	if not input_enabled:
		return
	var mb := event as InputEventMouseButton
	if mb:
		if mb.button_index == MOUSE_BUTTON_MIDDLE or mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_at(ZOOM_STEP, mb.position)
			get_viewport().set_input_as_handled()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_at(1.0 / ZOOM_STEP, mb.position)
			get_viewport().set_input_as_handled()
		return
	var mm := event as InputEventMouseMotion
	if mm and _dragging:
		position -= mm.relative / zoom.x
		_clamp()
		return
	var key := event as InputEventKey
	if key and key.pressed and not key.echo and (key.keycode == KEY_F or key.keycode == KEY_HOME):
		reset_view()


func _zoom_at(factor: float, screen_pos: Vector2) -> void:
	var before := get_global_mouse_position()
	var z := clampf(zoom.x * factor, _min_zoom(), MAX_ZOOM)
	zoom = Vector2.ONE * z
	# Keep the world point under the cursor fixed.
	var vp_centre := get_viewport_rect().size / 2.0
	position = before - (screen_pos - vp_centre) / z
	_clamp()


func _clamp() -> void:
	var half := board_size / 2.0
	position = position.clamp(-half, half)
