extends Control
## Choice panel (M2 U2): the private answer UI for Change Orders (replan),
## the only choice kind since rules v0.27. Answer format: docs/ARCHITECTURE.md,
## "Player choices". The choice can be declined ({}).
##
##   replan: drag a hand card onto a later slot (or click card + click slot),
##     Confirm sends {"slot": s, "card": id}. The hand is shown in hand order
##     (HandOrder: starters first in starter order, then market cards by
##     name, then id); `choice.cards` itself is never reordered.
##
## Seam: controller.choice_requested(i, choice) -> controller.submit_choice(i, answer).
## Privacy: `choice` (with the free hand cards in `cards`) and the
## player's own plan (controller.own_plan_view(i)) are shown only between
## choice_requested(i) (sent after the handoff to i) and
## request_closed("choice", i); on close all card nodes are freed and the
## data dropped.
##
## While open, the box reserves its height at the bottom of the board view
## (BoardCamera view inset, key "choice").
##
## Plan preview hook (U3): `plan_changed(player, plan)` with the player's plan
## as it would be after the answer being built, and `plan_closed(player)` on
## close. While CHOOSING, m.preview_plan() only previews ticks after the
## paused one.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const CardSlot = preload("res://scripts/ui/planning/card_slot.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")
const HandGrid = preload("res://scripts/ui/common/hand_grid.gd")
const HandOrder = preload("res://scripts/ui/common/hand_order.gd")

const CARD := Vector2(120, 172)
const BIG_W := 300.0
const NL := "\n"
const KIND_NAMES := {"replan": "Change Orders"}

signal plan_changed(player: int, plan: Array)
signal plan_closed(player: int)

var controller
var board_view
var player := -1
var choice: Dictionary = {}
## Player's own plan (from player_view(i).me), private.
var my_plan: Array = []
## Selections being built.
var sel_slot := -1
var sel_card := ""

var _box: PanelContainer
var _card_view: TextureRect
var _title: Label
var _sub: Label
var _rule: Label
var _body: VBoxContainer
var _status: Label
var _decline: Button
var _confirm: Button
var _big: TextureRect


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.choice_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	controller.waiting_changed.connect(_on_waiting_changed)
	_box.resized.connect(_update_inset)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	_box = UiTheme.panel()
	_box.name = "Box"
	_box.anchor_left = 0.5
	_box.anchor_right = 0.5
	_box.anchor_top = 1.0
	_box.anchor_bottom = 1.0
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_box.offset_top = -10
	_box.offset_bottom = -10
	_box.custom_minimum_size = Vector2(900, 0)
	add_child(_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	_box.add_child(v)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	v.add_child(head)
	_card_view = CardView.make("", 84)
	_card_view.mouse_filter = Control.MOUSE_FILTER_STOP
	_card_view.mouse_entered.connect(func(): _show_big(_card_view.card_id, _card_view))
	_card_view.mouse_exited.connect(func(): _big.visible = false)
	head.add_child(_card_view)
	var hv := VBoxContainer.new()
	hv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(hv)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 26)
	hv.add_child(_title)
	_sub = Label.new()
	_sub.add_theme_font_size_override("font_size", 18)
	_sub.add_theme_color_override("font_color", Color(0.75, 0.78, 0.84))
	hv.add_child(_sub)
	_rule = Label.new()
	_rule.add_theme_font_size_override("font_size", 18)
	_rule.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rule.custom_minimum_size = Vector2(740, 0)
	_rule.add_theme_color_override("font_color", Color(0.95, 0.85, 0.6))
	hv.add_child(_rule)
	_body = VBoxContainer.new()
	_body.name = "Body"
	_body.add_theme_constant_override("separation", 8)
	v.add_child(_body)
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 14)
	v.add_child(foot)
	_status = Label.new()
	_status.name = "Status"
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	foot.add_child(_status)
	_decline = Button.new()
	_decline.name = "Decline"
	_decline.text = "Decline"
	_decline.custom_minimum_size = Vector2(150, 52)
	_decline.pressed.connect(_on_decline)
	ButtonStyle.apply(_decline)
	foot.add_child(_decline)
	_confirm = Button.new()
	_confirm.name = "Confirm"
	_confirm.custom_minimum_size = Vector2(280, 52)
	_confirm.pressed.connect(_on_confirm)
	ButtonStyle.apply(_confirm, ButtonStyle.PRIMARY)
	foot.add_child(_confirm)

	_big = CardView.make("", BIG_W)
	_big.size = _big.custom_minimum_size
	_big.visible = false
	add_child(_big)
	_box.visible = false


# ---------------------------------------------------------------- open / close

func _on_requested(i: int, c: Dictionary) -> void:
	player = i
	choice = c.duplicate(true)
	# The real cards (online the match shows sealed slots as "?").
	my_plan = controller.own_plan_view(i)
	sel_slot = -1
	sel_card = ""
	var p = controller.m.players[i]
	var col: Color = UiTheme.seat_color(controller.m.board, p.color)
	var kind: String = c.get("kind", "")
	_title.text = "%s: %s" % [p.color, KIND_NAMES.get(kind, kind)]
	_title.add_theme_color_override("font_color", col.lightened(0.25))
	_sub.text = "Played in tick %d. Your choice is secret; you may decline." % (int(c.get("tick", 0)) + 1)
	var card_id: String = c.get("card", "")
	_card_view.card_id = card_id
	_rule.text = _card_text(card_id)
	_status.text = ""
	_rebuild()
	_box.visible = true
	visible = true
	_update_inset()
	_emit_plan()


func _on_closed(kind: String, _i: int) -> void:
	if kind != "choice":
		return
	var was := player
	_drop()
	if was >= 0:
		plan_closed.emit(was)


func _drop() -> void:
	_box.visible = false
	_big.visible = false
	player = -1
	choice = {}
	my_plan = []
	sel_slot = -1
	sel_card = ""
	_card_view.card_id = ""
	_big.card_id = ""
	_title.text = ""
	_sub.text = ""
	_rule.text = ""
	_status.text = ""
	_confirm.text = ""
	_clear_children(_body)
	board_view.clear_highlight()
	_update_inset()


## Keep the fitted board view above the box while it is open.
func _update_inset() -> void:
	if board_view == null or board_view.camera == null or not board_view.camera.has_method("set_view_inset"):
		return
	if _box.visible and player >= 0:
		board_view.camera.set_view_inset("choice", _box.get_combined_minimum_size().y + 20.0)
	else:
		board_view.camera.clear_view_inset("choice")


func _on_waiting_changed(kind: String, _i: int) -> void:
	# Safety: never leave private data up when the game moves to another request.
	if kind != "" and kind != "choice" and _box.visible:
		var was := player
		_drop()
		if was >= 0:
			plan_closed.emit(was)


func _card_text(id: String) -> String:
	if id == "" or not controller.m.db.has_card(id):
		return ""
	var card: Dictionary = controller.m.db.get_card(id)
	var t := str(card.get("rules_text", ""))
	return t if t != "" else str(card.get("action_text", ""))


func _card_name(id: String) -> String:
	if id == "":
		return "Drift"
	if controller.m.db.has_card(id):
		return str(controller.m.db.get_card(id).get("name", id))
	return id


# ---------------------------------------------------------------- body

func _rebuild() -> void:
	_clear_children(_body)
	board_view.clear_highlight()
	if choice.get("kind", "") == "replan":
		_build_replan()
	_update_buttons()


func _build_replan() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 30)
	_body.add_child(row)
	var left := VBoxContainer.new()
	row.add_child(left)
	var lt := Label.new()
	lt.text = "Your hand: drag a card onto a later order (or click card, then slot)"
	left.add_child(lt)
	var cards: Array = sorted_cards()
	# Room left of the later-order slots (2 slots + gaps + margins).
	var hrow := _hand_grid(cards.size(), _hand_avail_w() - 2.0 * (CARD.x + 12.0) - 60.0)
	left.add_child(hrow.get_parent())
	var hsize: Vector2 = hrow.get_meta("card")
	var picked_once := false
	for k in range(cards.size()):
		var s = CardSlot.make("hand", k, hsize)
		s.name = "Hand%d" % (k + 1)
		s.card_id = cards[k]
		if not picked_once and cards[k] == sel_card:
			s.selected = true
			picked_once = true
		s.clicked.connect(func(sl):
			Sfx.play("card_pick")
			select_card(sl.card_id))
		s.hovered.connect(_on_hover)
		hrow.add_child(s)
	var right := VBoxContainer.new()
	row.add_child(right)
	var rt := Label.new()
	rt.text = "Later orders"
	right.add_child(rt)
	var srow := HBoxContainer.new()
	srow.add_theme_constant_override("separation", 12)
	right.add_child(srow)
	var shown := _plan_after()
	for t in choice.get("slots", []):
		var col := VBoxContainer.new()
		srow.add_child(col)
		var cs = CardSlot.make("slot", int(t), CARD)
		cs.name = "Later%d" % (int(t) + 1)
		cs.draggable = false
		cs.empty_text = "Drift\n(empty)\n\ndrop a card"
		cs.card_id = shown[int(t)]
		cs.selected = int(t) == sel_slot
		cs.accept_drop = func(_s, d): return d.get("zone") == "hand"
		cs.dropped.connect(func(sl, d):
			sel_card = d["card"]
			select_slot(sl.index))
		cs.clicked.connect(func(sl):
			if sel_card != "":
				Sfx.play("card_drop")
			select_slot(sl.index))
		cs.hovered.connect(_on_hover)
		col.add_child(cs)
		var cap := Label.new()
		cap.text = "Tick %d" % (int(t) + 1)
		cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(cap)
	if sel_slot >= 0 and my_plan[sel_slot] != "" and sel_card != "":
		var n := Label.new()
		n.text = "%s goes back to your hand." % _card_name(my_plan[sel_slot])
		n.add_theme_color_override("font_color", Color(0.75, 0.78, 0.84))
		right.add_child(n)


## Width the choice box can give a row of hand cards.
func _hand_avail_w() -> float:
	var vw := get_viewport_rect().size.x if is_inside_tree() else 1920.0
	return vw - 120.0


## A scrollable grid for `n` hand cards (rules v0.26: the hand can hold
## 15+ cards) that fits `avail_w` and about a third of the window height.
## Returns the GridContainer (inside a ScrollContainer: add its parent);
## meta "card" is the card size to use.
func _hand_grid(n: int, avail_w: float) -> GridContainer:
	var vh := get_viewport_rect().size.y if is_inside_tree() else 1080.0
	var g := HandGrid.fit(n, avail_w, maxf(CARD.y, vh * 0.32), CARD, 84.0, 8.0)
	var sc := ScrollContainer.new()
	sc.name = "HandScroll"
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO if g["scroll"] else ScrollContainer.SCROLL_MODE_DISABLED
	sc.custom_minimum_size = Vector2(g["width"] + (12.0 if g["scroll"] else 0.0), g["view_h"])
	sc.mouse_filter = Control.MOUSE_FILTER_PASS
	var grid := GridContainer.new()
	grid.name = "HandGrid"
	grid.columns = g["columns"]
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 8)
	grid.mouse_filter = Control.MOUSE_FILTER_PASS
	grid.set_meta("card", g["card"])
	sc.add_child(grid)
	return grid


## The player's plan as it would be after the answer being built, from the
## core (controller.plan_after_answer(): m.plan_after_answer(), online on a
## clone_for() copy that holds the player's real cards): no plan rules are
## applied here.
func _plan_after() -> Array:
	if player < 0:
		return my_plan.duplicate()
	var answer := build_answer()
	var plan: Array = controller.plan_after_answer(player, answer)
	return plan if plan.size() == 3 else my_plan.duplicate()


func _emit_plan() -> void:
	if player >= 0 and choice.get("kind", "") == "replan":
		plan_changed.emit(player, _plan_after())


func _update_buttons() -> void:
	_decline.text = "Decline"
	_confirm.disabled = true
	if choice.get("kind", "") == "replan":
		if sel_card != "" and sel_slot >= 0:
			_confirm.text = "Put %s in tick %d" % [_card_name(sel_card), sel_slot + 1]
			_confirm.disabled = false
		else:
			_confirm.text = "Pick a card and a slot"


## The choice's hand cards in display order (HandOrder). A sorted copy:
## `choice.cards` (and the match) are never reordered.
func sorted_cards() -> Array:
	return HandOrder.sorted(choice.get("cards", []), controller.m.db)


# ---------------------------------------------------------------- selections

func select_card(id: String) -> void:
	if player < 0 or not (id in choice.get("cards", [])):
		return
	sel_card = id
	_status.text = ""
	_rebuild()
	_emit_plan()


func select_slot(t: int) -> void:
	if player < 0 or not (t in choice.get("slots", [])):
		return
	sel_slot = t
	_status.text = ""
	_rebuild()
	_emit_plan()


# ---------------------------------------------------------------- answers

## The answer the current selections make ({} if nothing chosen).
func build_answer() -> Dictionary:
	if choice.get("kind", "") == "replan" and sel_card != "" and sel_slot >= 0:
		return {"slot": sel_slot, "card": sel_card}
	return {}


func _on_confirm() -> void:
	if player < 0:
		return
	var answer := build_answer()
	if answer.is_empty():
		return
	_send(answer)


func _on_decline() -> void:
	if player < 0:
		return
	_send({})


func _send(answer: Dictionary) -> void:
	var i := player
	var err: String = controller.submit_choice(i, answer)
	if err != "" and player == i:
		_status.text = err
		_status.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))


# ---------------------------------------------------------------- big card

func _on_hover(slot, inside: bool) -> void:
	if not inside or slot.card_id == "" or get_viewport().gui_is_dragging():
		_big.visible = false
		return
	_show_big(slot.card_id, slot)


func _show_big(id: String, over: Control) -> void:
	if id == "":
		return
	_big.card_id = id
	var r: Rect2 = over.get_global_rect()
	var top: float = _box.get_global_rect().position.y
	var x := clampf(r.get_center().x - BIG_W / 2.0, 8.0, get_viewport_rect().size.x - BIG_W - 8.0)
	_big.global_position = Vector2(x, top - _big.size.y - 8.0)
	_big.visible = true


func _clear_children(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
