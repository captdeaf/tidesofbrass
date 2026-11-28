extends Control
## Pass-the-device cover (M2 U2). An opaque full-screen cover shown before a
## human's private screen (plan, choice) when more than one human shares the
## PC. "Pass to <colour>"; click anywhere (or the button) when ready.
## It shows no private information, and nothing behind it can be seen or
## clicked (opaque, stops the mouse).
## Clicks in the first HOLD_SECONDS are ignored, so a double-click on the
## previous player's "Lock in" can't skip the cover.
##
## Nodes in the group "handoff_blockers" with `is_blocking() -> bool` and a
## `unblocked` signal can delay the cover: while one is blocking (e.g. the
## choice panel showing a Spy result to the previous player), the cover waits.
## Seam: controller.handoff_requested(i, reason) -> controller.handoff_done(i).
## Also hides on request_closed("handoff", i), whoever answered it.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")

const HOLD_SECONDS := 0.6
const BLOCKER_GROUP := "handoff_blockers"

var controller
var board_view
var player := -1
var reason := ""

var _bg: ColorRect
var _stripe: ColorRect
var _stripe2: ColorRect
var _title: Label
var _sub: Label
var _button: Button
var _shown_at := 0.0
var _pending := false


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.handoff_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	theme = UiTheme.get_theme()
	_bg = ColorRect.new()
	_bg.color = Color(0.03, 0.04, 0.07, 1.0)
	_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)
	# Seat-coloured bars along the top and bottom edges.
	_stripe = ColorRect.new()
	_stripe.anchor_right = 1.0
	_stripe.offset_bottom = 18
	_stripe.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_stripe)
	_stripe2 = ColorRect.new()
	_stripe2.anchor_top = 1.0
	_stripe2.anchor_right = 1.0
	_stripe2.anchor_bottom = 1.0
	_stripe2.offset_top = -18
	_stripe2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_stripe2)
	var v := VBoxContainer.new()
	v.set_anchors_preset(Control.PRESET_CENTER)
	v.grow_horizontal = Control.GROW_DIRECTION_BOTH
	v.grow_vertical = Control.GROW_DIRECTION_BOTH
	v.add_theme_constant_override("separation", 26)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(v)
	_title = Label.new()
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title.add_theme_font_size_override("font_size", 72)
	_title.add_theme_color_override("font_outline_color", Color.BLACK)
	_title.add_theme_constant_override("outline_size", 8)
	v.add_child(_title)
	_sub = Label.new()
	_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_sub.add_theme_font_size_override("font_size", 30)
	_sub.add_theme_color_override("font_color", Color(0.85, 0.86, 0.9))
	v.add_child(_sub)
	_button = Button.new()
	_button.name = "Ready"
	_button.custom_minimum_size = Vector2(380, 76)
	_button.add_theme_font_size_override("font_size", 28)
	_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_button.pressed.connect(_continue)
	ButtonStyle.apply(_button, ButtonStyle.PRIMARY)
	v.add_child(_button)
	var foot := Label.new()
	foot.text = "Everyone else: look away while they play."
	foot.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	foot.add_theme_font_size_override("font_size", 20)
	foot.add_theme_color_override("font_color", Color(0.55, 0.58, 0.64))
	v.add_child(foot)
	visible = false


func _on_requested(i: int, why: String) -> void:
	player = i
	reason = why
	var b = _blocker()
	if b != null:
		_pending = true
		await b.unblocked
		_pending = false
		if player != i:
			return
	_show()


func _show() -> void:
	var p = controller.m.players[player]
	var col: Color = UiTheme.seat_color(controller.m.board, p.color)
	_title.text = "Pass the device to %s" % p.color
	_title.add_theme_color_override("font_color", col.lightened(0.2))
	_stripe.color = col
	_stripe2.color = col
	var what := "plan your orders" if reason == "plan" else "make your choice"
	_sub.text = "%s: click anywhere when you are ready to %s." % [p.color, what]
	_button.text = "I am %s, ready" % p.color
	_shown_at = Time.get_ticks_msec() / 1000.0
	visible = true
	move_to_front()


## The handoff was answered (by us or anyone calling controller.handoff_done()).
func _on_closed(kind: String, _i: int) -> void:
	if kind != "handoff":
		return
	player = -1
	_pending = false
	visible = false


## A visible handoff_blockers node, or null.
func _blocker():
	for n in get_tree().get_nodes_in_group(BLOCKER_GROUP):
		if n.has_method("is_blocking") and n.is_blocking():
			return n
	return null


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb and not mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		_continue()
		accept_event()


func _continue() -> void:
	if player < 0 or not visible:
		return
	if Time.get_ticks_msec() / 1000.0 - _shown_at < HOLD_SECONDS:
		return
	var i := player
	player = -1
	visible = false
	controller.handoff_done(i)


## True while the cover is up (or waiting to go up).
func is_covering() -> bool:
	return visible or _pending
