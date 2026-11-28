extends Control
## PLACEHOLDER placement panel (U1). Shown when a human must place their
## Flagship. Legal hexes (m.placement_cells) are highlighted on the board;
## left-click one to pick it, Q / E (or the buttons) turn the ghost, Confirm
## places it. "Auto-place" uses the controller's default pick.
## Seam: controller.placement_requested(i) -> controller.submit_placement(i, cell, facing).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

var controller
var board_view
var player := -1
var cell = null
var facing := 0

var _box: PanelContainer
var _title: Label
var _status: Label
var _confirm: Button


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.placement_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	board_view.cell_clicked.connect(_on_cell_clicked)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box = UiTheme.panel()
	_box.anchor_left = 0.5
	_box.anchor_right = 0.5
	_box.anchor_top = 1.0
	_box.anchor_bottom = 1.0
	_box.offset_top = -24
	_box.offset_bottom = -24
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_box.custom_minimum_size = Vector2(660, 0)
	add_child(_box)
	var v := VBoxContainer.new()
	_box.add_child(v)
	_title = Label.new()
	v.add_child(_title)
	_status = Label.new()
	_status.text = "Click a highlighted hex. Q / E turn the ship."
	v.add_child(_status)
	var h := HBoxContainer.new()
	v.add_child(h)
	for spec in [["Turn port (Q)", -1], ["Turn starboard (E)", 1]]:
		var b := Button.new()
		b.text = spec[0]
		b.pressed.connect(_turn.bind(spec[1]))
		h.add_child(b)
	_confirm = Button.new()
	_confirm.text = "Confirm"
	_confirm.disabled = true
	_confirm.pressed.connect(_on_confirm)
	h.add_child(_confirm)
	var auto := Button.new()
	auto.name = "AutoPlace"
	auto.text = "Auto-place"
	auto.pressed.connect(_on_auto)
	h.add_child(auto)
	visible = false


func _on_requested(i: int) -> void:
	player = i
	cell = null
	facing = 0
	_title.text = "%s: place your Flagship" % controller.player_name(i)
	_confirm.disabled = true
	board_view.set_highlight(controller.m.placement_cells(i), Color(1.0, 0.86, 0.3, 0.45))
	visible = true


func _on_closed(kind: String, _i: int) -> void:
	if kind != "placement":
		return
	visible = false
	player = -1
	board_view.clear_highlight()
	board_view.clear_ghost()
	board_view.sync()


func _on_cell_clicked(c: Vector2i, button: int) -> void:
	if player < 0 or button != MOUSE_BUTTON_LEFT:
		return
	if not (c in controller.m.placement_cells(player)):
		_status.text = "Not one of your home hexes."
		return
	if cell == null:
		facing = controller.facing_toward_centre(c)
	cell = c
	_confirm.disabled = false
	_status.text = "Hex (%d, %d). Q / E turn, then Confirm." % [c.x, c.y]
	board_view.set_ghost(player, c, facing)


func _turn(d: int) -> void:
	facing = posmod(facing + d, 6)
	if cell != null:
		board_view.set_ghost(player, cell, facing)


func _unhandled_key_input(event: InputEvent) -> void:
	if player < 0:
		return
	var k := event as InputEventKey
	if k and k.pressed and not k.echo:
		if k.keycode == KEY_Q:
			_turn(-1)
		elif k.keycode == KEY_E:
			_turn(1)
		elif k.keycode == KEY_ENTER and cell != null:
			_on_confirm()


func _on_confirm() -> void:
	if player < 0 or cell == null:
		return
	var err: String = controller.submit_placement(player, cell, facing)
	if err != "":
		_status.text = err


func _on_auto() -> void:
	if player < 0:
		return
	var pick: Array = controller.bot_placement(player)
	var err: String = controller.submit_placement(player, pick[0], pick[1])
	if err != "":
		_status.text = err
