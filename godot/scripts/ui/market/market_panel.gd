extends Control
## PLACEHOLDER market panel (U1; U5 replaces this file and its scene).
## Shows the market row for the human whose shopping turn it is; click a
## card to buy it, "Done" ends their shopping.
## Seam: controller.shopping_requested(i) -> controller.buy(i, row) (any number
## of times) then controller.finish_shopping(i).

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")

const THUMB_W := 170.0

var controller
var board_view
var player := -1

var _box: PanelContainer
var _title: Label
var _row: HBoxContainer
var _status: Label


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.shopping_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	controller.state_changed.connect(func(): if player >= 0: _rebuild())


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
	_row = HBoxContainer.new()
	v.add_child(_row)
	var h := HBoxContainer.new()
	v.add_child(h)
	var done := Button.new()
	done.name = "Done"
	done.text = "Done shopping"
	done.pressed.connect(_on_done)
	h.add_child(done)
	_status = Label.new()
	h.add_child(_status)
	visible = false


func _on_requested(i: int) -> void:
	player = i
	_status.text = ""
	_rebuild()
	visible = true


func _on_closed(kind: String, _i: int) -> void:
	if kind == "shopping":
		visible = false
		player = -1


func _rebuild() -> void:
	var m = controller.m
	_title.text = "%s: market (coin %d). Click a card to buy." % [controller.player_name(player), m.players[player].coin]
	for c in _row.get_children():
		_row.remove_child(c)
		c.queue_free()
	for k in range(m.market_row.size()):
		var id: String = m.market_row[k]
		var card: Dictionary = m.db.get_card(id)
		var col := VBoxContainer.new()
		col.add_child(CardView.make(id, THUMB_W))
		var b := Button.new()
		b.name = "Buy%d" % k
		b.text = "Buy (%d)" % int(card.get("cost", 0))
		b.tooltip_text = str(card.get("name", id))
		b.disabled = int(card.get("cost", 0)) > m.players[player].coin
		b.pressed.connect(_on_buy.bind(k))
		col.add_child(b)
		_row.add_child(col)


func _on_buy(k: int) -> void:
	if player < 0:
		return
	var err: String = controller.buy(player, k)
	_status.text = err


func _on_done() -> void:
	if player < 0:
		return
	var err: String = controller.finish_shopping(player)
	if err != "":
		_status.text = err
