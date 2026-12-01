extends Control
## One place a card can sit in the planning / choice UI: a hand position or a
## tick slot. Shows the card art (CardView) or, when empty, a dashed outline
## with `empty_text` (e.g. "Drift (Straight 1)"). Supports drag and drop and
## click. It knows nothing about rules: the owning panel decides what a click
## or a drop means.
## Use via: const CardSlot = preload("res://scripts/ui/planning/card_slot.gd")
##
##   var s = CardSlot.make("slot", 0, Vector2(130, 186))
##   s.card_id = "full_ahead__s2"
##   s.accept_drop = func(slot, data): return true    # may this slot take `data`?
##   s.clicked.connect(...)  s.dropped.connect(...)  s.hovered.connect(...)
##
## Drag data is a Dictionary {"tob_card": true, "zone", "index", "card", "source"}.

const CardView = preload("res://scripts/ui/common/card_view.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")

## Left click (press and release without dragging).
signal clicked(slot)
signal right_clicked(slot)
## Something accepted by `accept_drop` was dropped here.
signal dropped(slot, data: Dictionary)
## Mouse entered (true) or left (false); for the big card preview.
signal hovered(slot, inside: bool)
## A drag started from this slot.
signal drag_started(slot)

var zone: String = "hand"         # "hand" | "slot" (panel-defined)
var index: int = 0
var draggable := true
## Callable(slot, data) -> bool. Null: accept nothing.
var accept_drop: Callable
var empty_text := "":
	set(v):
		empty_text = v
		_sync_empty_label()
var caption := ""                 # small text above the card (e.g. "Tick 1")
var accent := Color(0.85, 0.68, 0.3)
## Visual states.
var selected := false:
	set(v):
		selected = v
		queue_redraw()
var dimmed := false:
	set(v):
		dimmed = v
		_apply_dim()
var danger := false:              # red outline (e.g. a card to warn about)
	set(v):
		danger = v
		queue_redraw()

var card_id: String = "":
	set(v):
		card_id = v
		if _view:
			_view.visible = v != ""
			if v != "":
				_view.card_id = v
		_sync_empty_label()
		tooltip_text = ""
		queue_redraw()

var card_size := Vector2(130, 186)
var _view: TextureRect
var _empty_label: Label
var _drop_hover := false
var _press_pos = null
var _dragging_me := false


static func make(zone_name: String, idx: int, size: Vector2):
	var s = load("res://scripts/ui/planning/card_slot.gd").new()
	s.zone = zone_name
	s.index = idx
	s.card_size = size
	return s


func _ready() -> void:
	custom_minimum_size = card_size
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_view = CardView.make(card_id if card_id != "" else "", card_size.x)
	_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_view)
	_empty_label = Label.new()
	_empty_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_label.add_theme_font_size_override("font_size", 19)
	_empty_label.add_theme_color_override("font_color", Color(0.78, 0.82, 0.88, 0.85))
	_empty_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_empty_label)
	card_id = card_id  # apply visibility
	mouse_entered.connect(func():
		if card_id != "":
			Sfx.play("ui_hover")
		hovered.emit(self, true))
	mouse_exited.connect(func():
		_drop_hover = false
		queue_redraw()
		hovered.emit(self, false))


func set_empty_text(t: String) -> void:
	empty_text = t


## The empty-slot text ("Drift ... drag a card here") must never show over a
## card: hide it AND clear its text when the slot holds one.
func _sync_empty_label() -> void:
	if _empty_label == null:
		return
	var empty := card_id == ""
	_empty_label.visible = empty
	_empty_label.text = empty_text if empty else ""


func _apply_dim() -> void:
	modulate = Color(1, 1, 1, 0.3) if (dimmed or _dragging_me) else Color.WHITE


func _draw() -> void:
	var r := Rect2(Vector2.ZERO, size)
	if card_id == "":
		var bg := Color(0.12, 0.16, 0.22, 0.9)
		draw_rect(r.grow(-2), bg)
		_dashed_rect(r.grow(-3), Color(0.7, 0.75, 0.82, 0.7), 2.0)
	if _drop_hover:
		draw_rect(r.grow(-1), Color(accent, 0.25))
		draw_rect(r.grow(1), Color(1.0, 0.92, 0.55), false, 4.0)
	elif danger:
		draw_rect(r.grow(2), Color(0.95, 0.3, 0.25), false, 5.0)
	elif selected:
		draw_rect(r.grow(2), Color(1.0, 0.9, 0.45), false, 5.0)


func _dashed_rect(r: Rect2, c: Color, w: float) -> void:
	var pts := [r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y), r.position]
	for k in range(4):
		draw_dashed_line(pts[k], pts[k + 1], c, w, 10.0)


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null:
		return
	if mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			_press_pos = mb.position
		elif _press_pos != null:
			var was_click: bool = mb.position.distance_to(_press_pos) < 10.0
			_press_pos = null
			if was_click:
				clicked.emit(self)
				accept_event()
	elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
		right_clicked.emit(self)
		accept_event()


func _get_drag_data(_at: Vector2):
	if not draggable or card_id == "":
		return null
	_press_pos = null
	var holder := Control.new()
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var v = CardView.make(card_id, card_size.x)
	v.position = -card_size / 2.0
	v.size = card_size
	v.modulate = Color(1, 1, 1, 0.85)
	v.rotation_degrees = -3.0
	holder.add_child(v)
	set_drag_preview(holder)
	Sfx.play("card_pick")
	_dragging_me = true
	_apply_dim()
	drag_started.emit(self)
	return {"tob_card": true, "zone": zone, "index": index, "card": card_id, "source": self}


func _can_drop_data(_at: Vector2, data) -> bool:
	var ok: bool = data is Dictionary and data.get("tob_card", false) and data.get("source") != self \
		and accept_drop.is_valid() and accept_drop.call(self, data)
	if ok != _drop_hover:
		_drop_hover = ok
		queue_redraw()
	return ok


func _drop_data(_at: Vector2, data) -> void:
	Sfx.play("card_drop")
	_drop_hover = false
	queue_redraw()
	dropped.emit(self, data)


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END:
		_press_pos = null
		if _dragging_me:
			_dragging_me = false
			_apply_dim()
		if _drop_hover:
			_drop_hover = false
			queue_redraw()
