extends Control
## PLACEHOLDER pass-the-device cover (U1; U2 may restyle it). An opaque
## full-screen cover shown before a human's private screen (plan, choice)
## when more than one human shares the PC. Click to continue.
## Seam: controller.handoff_requested(i, reason) -> controller.handoff_done(i).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

var controller
var board_view
var player := -1

var _label: Label


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.handoff_requested.connect(_on_requested)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.05, 0.08, 1.0)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	_label = Label.new()
	_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", 44)
	add_child(_label)
	var b := Button.new()
	b.name = "Ready"
	b.text = "I'm ready"
	b.theme = UiTheme.get_theme()
	b.anchor_left = 0.5
	b.anchor_right = 0.5
	b.anchor_top = 0.65
	b.anchor_bottom = 0.65
	b.grow_horizontal = Control.GROW_DIRECTION_BOTH
	b.custom_minimum_size = Vector2(260, 64)
	b.pressed.connect(_on_ready_pressed)
	add_child(b)
	visible = false


func _on_requested(i: int, reason: String) -> void:
	player = i
	var what := "plan your orders" if reason == "plan" else "make your choice"
	_label.text = "Pass the device to %s\nto %s.\n\nEveryone else: look away." % [controller.m.players[i].color, what]
	_label.add_theme_color_override("font_color", UiTheme.seat_color(controller.m.board, controller.m.players[i].color).lightened(0.3))
	visible = true


func _on_ready_pressed() -> void:
	if player < 0:
		return
	var i := player
	player = -1
	visible = false
	controller.handoff_done(i)
