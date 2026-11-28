extends Control
## PLACEHOLDER choice panel (U1; U2 replaces it). Shows the private choice of
## one human player (Spy / Re-plan / Scrap) and only offers "Decline".
## Seam: controller.choice_requested(i, choice) -> controller.submit_choice(i, answer).
## `choice` is m.choice_for(i) and may hold private fields (`seen`): it is
## only shown after the handoff to player i, and hidden on request_closed.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

var controller
var board_view
var player := -1

var _box: PanelContainer
var _text: Label
var _status: Label


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.choice_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box = UiTheme.panel()
	_box.set_anchors_preset(Control.PRESET_CENTER)
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.grow_vertical = Control.GROW_DIRECTION_BOTH
	_box.custom_minimum_size = Vector2(640, 0)
	add_child(_box)
	var v := VBoxContainer.new()
	_box.add_child(v)
	_text = Label.new()
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(_text)
	var b := Button.new()
	b.name = "Decline"
	b.text = "Decline"
	b.pressed.connect(_on_decline)
	v.add_child(b)
	_status = Label.new()
	v.add_child(_status)
	visible = false


func _on_requested(i: int, choice: Dictionary) -> void:
	player = i
	var lines := ["%s: choice from %s (%s)" % [controller.player_name(i), choice.get("card", ""), choice.get("kind", "")]]
	var seen: Dictionary = choice.get("seen", {})
	if not seen.is_empty():
		var card: String = seen.get("card", "")
		lines.append("You saw %s's next card: %s" % [controller.m.players[int(seen["target"])].color,
			card if card != "" else "nothing (drift)"])
	lines.append("(Placeholder: the real choice UI comes with the planning task.)")
	_text.text = "\n".join(PackedStringArray(lines))
	_status.text = ""
	visible = true


func _on_closed(kind: String, _i: int) -> void:
	if kind == "choice":
		visible = false
		player = -1
		_text.text = ""


func _on_decline() -> void:
	if player < 0:
		return
	var err: String = controller.submit_choice(player, {})
	if err != "":
		_status.text = err
