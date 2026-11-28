extends Control
## PLACEHOLDER planning panel (U1; U2 replaces this file and its scene).
## Click a hand card to put it in the first empty tick slot, click a slot to
## take its card back, "Lock in" submits. Empty slots drift.
## Seam: controller.plan_requested(i) -> controller.submit_plan(i, [id, id, id]).
## The hand is private: this panel only exists on screen between the handoff
## for player i and the request_closed("plan", i) signal.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")

const THUMB_W := 150.0

var controller
var board_view
var player := -1
var slots: Array = ["", "", ""]

var _box: PanelContainer
var _title: Label
var _status: Label
var _hand_row: HBoxContainer
var _slot_row: HBoxContainer
var _lock: Button


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.plan_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box = UiTheme.panel()
	_box.anchor_left = 0.5
	_box.anchor_right = 0.5
	_box.anchor_top = 1.0
	_box.anchor_bottom = 1.0
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_box.offset_top = -16
	_box.offset_bottom = -16
	add_child(_box)
	var v := VBoxContainer.new()
	_box.add_child(v)
	_title = Label.new()
	v.add_child(_title)
	var rows := HBoxContainer.new()
	rows.add_theme_constant_override("separation", 40)
	v.add_child(rows)
	var hand_box := VBoxContainer.new()
	rows.add_child(hand_box)
	var hl := Label.new()
	hl.text = "Hand (click to plan)"
	hand_box.add_child(hl)
	_hand_row = HBoxContainer.new()
	hand_box.add_child(_hand_row)
	var slot_box := VBoxContainer.new()
	rows.add_child(slot_box)
	var sl := Label.new()
	sl.text = "Ticks 1-2-3 (click to clear)"
	slot_box.add_child(sl)
	_slot_row = HBoxContainer.new()
	slot_box.add_child(_slot_row)
	var h := HBoxContainer.new()
	v.add_child(h)
	_lock = Button.new()
	_lock.name = "LockIn"
	_lock.text = "Lock in plan"
	_lock.pressed.connect(_on_lock)
	h.add_child(_lock)
	_status = Label.new()
	h.add_child(_status)
	visible = false


func _on_requested(i: int) -> void:
	player = i
	slots = ["", "", ""]
	_title.text = "%s: plan your 3 ticks" % controller.player_name(i)
	_status.text = ""
	_rebuild()
	visible = true


func _on_closed(kind: String, _i: int) -> void:
	if kind == "plan":
		visible = false
		player = -1
		_clear(_hand_row)
		_clear(_slot_row)


## Hand cards not yet in a slot (handles duplicate ids).
func free_hand() -> Array:
	var free: Array = controller.m.players[player].hand.duplicate()
	for id in slots:
		if id != "":
			free.erase(id)
	return free


func _rebuild() -> void:
	_clear(_hand_row)
	_clear(_slot_row)
	for id in free_hand():
		_hand_row.add_child(_card_button(id, _on_hand_pressed.bind(id)))
	for t in range(3):
		var b := _card_button(slots[t], _on_slot_pressed.bind(t))
		if slots[t] == "":
			b.text = "Drift"
		_slot_row.add_child(b)


func _card_button(id: String, cb: Callable) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(THUMB_W + 8, THUMB_W * CardView.CARD_H / CardView.CARD_W + 8)
	if id != "":
		var cv = CardView.make(id, THUMB_W)
		cv.set_anchors_preset(Control.PRESET_FULL_RECT)
		b.add_child(cv)
		b.tooltip_text = id
	b.pressed.connect(cb)
	return b


func _on_hand_pressed(id: String) -> void:
	var t := slots.find("")
	if t < 0:
		_status.text = "All 3 slots are full"
		return
	slots[t] = id
	_rebuild()


func _on_slot_pressed(t: int) -> void:
	slots[t] = ""
	_rebuild()


func _on_lock() -> void:
	if player < 0:
		return
	var err: String = controller.submit_plan(player, slots.duplicate())
	if err != "":
		_status.text = err


func _clear(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
