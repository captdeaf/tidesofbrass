extends Control
## Placement panel (M2 U2). Shown when a human must place their Flagship.
##   - Legal hexes (m.placement_cells(i)) are highlighted on the board.
##   - Hovering a legal hex shows the ghost token there; left-click picks it
##     (click another legal hex to move it).
##   - Facing: Q / E (port = counterclockwise / starboard = clockwise), the
##     mouse wheel while the pointer is on a legal hex (elsewhere the wheel
##     still zooms), or the six buttons of the facing picker.
##   - Confirm (or Enter) places it; "Auto-place" uses the controller's default.
## Placement is public, so no handoff is needed.
## Seam: controller.placement_requested(i) -> controller.submit_placement(i, cell, facing).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const FacingPicker = preload("res://scripts/ui/placement/facing_picker.gd")

const HIGHLIGHT := Color(1.0, 0.86, 0.3, 0.4)

var controller
var board_view
var player := -1
var cell = null            # chosen hex (Vector2i) or null
var facing := 0
var legal: Array = []

var _box: PanelContainer
var _title: Label
var _status: Label
var _picker
var _confirm: Button
var _hover_cell = null


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.placement_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	board_view.cell_clicked.connect(_on_cell_clicked)
	board_view.cell_hovered.connect(_on_cell_hovered)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	_box = UiTheme.panel()
	_box.name = "Box"
	_box.anchor_left = 1.0
	_box.anchor_right = 1.0
	_box.anchor_top = 1.0
	_box.anchor_bottom = 1.0
	_box.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_box.offset_left = -16
	_box.offset_right = -16
	_box.offset_top = -16
	_box.offset_bottom = -16
	_box.custom_minimum_size = Vector2(440, 0)
	add_child(_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	_box.add_child(v)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 26)
	v.add_child(_title)
	var help := Label.new()
	help.text = "Click a highlighted hex on your home edge.\nTurn: Q / E, mouse wheel on the hex, or the compass."
	help.add_theme_font_size_override("font_size", 17)
	help.add_theme_color_override("font_color", Color(0.75, 0.78, 0.84))
	v.add_child(help)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	v.add_child(row)
	_picker = FacingPicker.new()
	_picker.name = "FacingPicker"
	_picker.facing_picked.connect(set_facing)
	row.add_child(_picker)
	var btns := VBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	btns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(btns)
	var turns := HBoxContainer.new()
	btns.add_child(turns)
	for spec in [["< Port (Q)", -1], ["Stbd (E) >", 1]]:
		var b := Button.new()
		b.text = spec[0]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func(): set_facing(facing + spec[1]))
		ButtonStyle.apply(b)
		turns.add_child(b)
	_confirm = Button.new()
	_confirm.name = "Confirm"
	_confirm.text = "Confirm placement"
	_confirm.custom_minimum_size = Vector2(0, 56)
	_confirm.disabled = true
	_confirm.pressed.connect(_on_confirm)
	ButtonStyle.apply(_confirm, ButtonStyle.PRIMARY)
	btns.add_child(_confirm)
	var auto := Button.new()
	auto.name = "AutoPlace"
	auto.text = "Auto-place"
	auto.pressed.connect(_on_auto)
	ButtonStyle.apply(auto)
	btns.add_child(auto)
	_status = Label.new()
	_status.name = "Status"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(400, 0)
	v.add_child(_status)
	visible = false


func _on_requested(i: int) -> void:
	player = i
	cell = null
	_hover_cell = null
	legal = controller.m.placement_cells(i)
	var p = controller.m.players[i]
	var col: Color = UiTheme.seat_color(controller.m.board, p.color)
	_title.text = "%s: place your Flagship" % p.color
	_title.add_theme_color_override("font_color", col.lightened(0.25))
	_picker.color = col
	_picker.token = board_view.ship_sprite(i).texture if board_view.ship_sprite(i) else null
	facing = controller.facing_toward_centre(legal[0]) if not legal.is_empty() else 0
	_picker.facing = facing
	_confirm.disabled = true
	_set_status("No hex chosen yet.", false)
	board_view.set_highlight(legal, HIGHLIGHT)
	board_view.clear_ghost()
	visible = true


func _on_closed(kind: String, _i: int) -> void:
	if kind != "placement":
		return
	visible = false
	player = -1
	cell = null
	_hover_cell = null
	legal = []
	board_view.clear_highlight()
	board_view.clear_ghost()
	board_view.sync()


## Pick hex c (must be legal). Returns false if it is not.
func choose_cell(c: Vector2i) -> bool:
	if player < 0:
		return false
	if not (c in legal):
		_set_status("Not one of your home hexes.", true)
		return false
	if cell == null:
		facing = controller.facing_toward_centre(c)
		_picker.facing = facing
	cell = c
	_confirm.disabled = false
	_set_status("Hex (%d, %d), facing %s. Confirm when ready." % [c.x, c.y, FacingPicker.NAMES[facing]], false)
	_update_ghost()
	return true


func set_facing(f: int) -> void:
	if player < 0:
		return
	facing = posmod(f, 6)
	_picker.facing = facing
	if cell != null:
		_set_status("Hex (%d, %d), facing %s. Confirm when ready." % [cell.x, cell.y, FacingPicker.NAMES[facing]], false)
	_update_ghost()


func _update_ghost() -> void:
	var at = cell if cell != null else _hover_cell
	if at == null:
		board_view.clear_ghost()
	else:
		board_view.set_ghost(player, at, facing)


func _on_cell_hovered(c: Vector2i, valid: bool) -> void:
	if player < 0:
		return
	_hover_cell = c if (valid and c in legal) else null
	if cell == null:
		_update_ghost()


func _on_cell_clicked(c: Vector2i, button: int) -> void:
	if player < 0 or button != MOUSE_BUTTON_LEFT:
		return
	choose_cell(c)


func _input(event: InputEvent) -> void:
	if player < 0 or not visible:
		return
	# Wheel over a legal hex turns the ship instead of zooming.
	var mb := event as InputEventMouseButton
	if mb and mb.pressed and mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		if get_viewport().gui_get_hovered_control() != null:
			return
		var local: Vector2 = board_view.get_global_transform_with_canvas().affine_inverse() * mb.position
		var c: Vector2i = board_view.world_to_cell(local)
		if c in legal:
			set_facing(facing + (1 if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1))
			get_viewport().set_input_as_handled()
		return
	var k := event as InputEventKey
	if k and k.pressed and not k.echo:
		if k.keycode == KEY_Q:
			set_facing(facing - 1)
			get_viewport().set_input_as_handled()
		elif k.keycode == KEY_E:
			set_facing(facing + 1)
			get_viewport().set_input_as_handled()
		elif (k.keycode == KEY_ENTER or k.keycode == KEY_KP_ENTER) and cell != null:
			_on_confirm()
			get_viewport().set_input_as_handled()


func _on_confirm() -> void:
	if player < 0 or cell == null:
		return
	var err: String = controller.submit_placement(player, cell, facing)
	if err != "" and player >= 0:
		_set_status(err, true)


func _on_auto() -> void:
	if player < 0:
		return
	var pick: Array = controller.bot_placement(player)
	if pick.is_empty():
		_set_status("No legal hex left on your home edge.", true)
		return
	var err: String = controller.submit_placement(player, pick[0], pick[1])
	if err != "" and player >= 0:
		_set_status(err, true)


func _set_status(t: String, error: bool) -> void:
	_status.text = t
	_status.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4) if error else Color(0.93, 0.9, 0.82))
