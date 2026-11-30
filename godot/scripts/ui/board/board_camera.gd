extends Camera2D
## Board camera: pan with middle/right mouse drag or WASD / arrow keys,
## zoom with the mouse wheel (toward the cursor, clamped), F or Home resets.
##
## View insets: a panel that covers part of the screen (the planning tray, the
## choice box) calls set_view_inset(key, bottom_px) while it is open and
## clear_view_inset(key) when it closes. The fitted view (reset, F / Home)
## then frames the whole board in the screen area above the largest bottom
## inset. If the player has not panned or zoomed away from the fitted view,
## the camera refits at once when an inset changes.

const PAN_SPEED := 900.0        # screen pixels per second for keys
const ZOOM_STEP := 1.12
const MAX_ZOOM := 1.5

var board_size := Vector2(2900, 3250)
var fit_zoom := 0.3
## Set false to freeze the camera (e.g. while a full-screen panel is up).
var input_enabled := true

var _dragging := false
var _insets := {}          # key -> bottom inset in screen pixels
## True while the view is the fitted one (no pan / zoom since the last reset).
var _at_fit := true


func _ready() -> void:
	get_viewport().size_changed.connect(_on_size_changed)


## Frame the whole board and remember that as the reset view.
func fit_to(size: Vector2) -> void:
	board_size = size
	_update_fit_zoom()
	reset_view()


func reset_view() -> void:
	if not is_inside_tree():
		return   # e.g. a client window closing: no viewport to fit
	_update_fit_zoom()
	zoom = Vector2.ONE * fit_zoom
	# Centre the board in the visible area above the bottom inset: the camera
	# centre moves down by half the inset (in world units).
	position = Vector2(0, bottom_inset() * 0.5 / fit_zoom)
	_at_fit = true


## Reserve `bottom_px` screen pixels at the bottom (0 clears it).
func set_view_inset(key: String, bottom_px: float) -> void:
	var old := bottom_inset()
	if bottom_px <= 0.0:
		_insets.erase(key)
	else:
		_insets[key] = bottom_px
	if not is_equal_approx(old, bottom_inset()) and _at_fit:
		reset_view()


func clear_view_inset(key: String) -> void:
	set_view_inset(key, 0.0)


## The largest bottom inset in screen pixels.
func bottom_inset() -> float:
	var b := 0.0
	for k in _insets:
		b = maxf(b, float(_insets[k]))
	return b


func _update_fit_zoom() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0 or board_size.x <= 0.0 or board_size.y <= 0.0:
		return
	var h := maxf(vp.y * 0.3, vp.y - bottom_inset())
	fit_zoom = minf(vp.x / board_size.x, h / board_size.y) * 0.95


func _on_size_changed() -> void:
	if _at_fit:
		reset_view()
	else:
		_update_fit_zoom()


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
		_at_fit = false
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
		_at_fit = false
		_clamp()
		return
	var key := event as InputEventKey
	if key and key.pressed and not key.echo and (key.keycode == KEY_F or key.keycode == KEY_HOME):
		reset_view()


func _zoom_at(factor: float, screen_pos: Vector2) -> void:
	var before := get_global_mouse_position()
	var z := clampf(zoom.x * factor, _min_zoom(), MAX_ZOOM)
	zoom = Vector2.ONE * z
	_at_fit = false
	# Keep the world point under the cursor fixed.
	var vp_centre := get_viewport_rect().size / 2.0
	position = before - (screen_pos - vp_centre) / z
	_clamp()


func _clamp() -> void:
	var half := board_size / 2.0
	position = position.clamp(-half, half + Vector2(0, bottom_inset() / maxf(zoom.y, 0.01)))
