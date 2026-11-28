extends Control
## Choice panel (M2 U2): the private answer UI for Intercepted Signals (spy),
## Change Orders (replan) and Refit (scrap). Answer formats: docs/ARCHITECTURE.md,
## "Player choices". Every choice can be declined ({}).
##
##   spy, stage "look": pick a living enemy (buttons, or click their ship on the
##     board), then "Look". If a swap is possible the controller re-asks with
##     stage "swap" and `seen` filled: the panel shows their card (or "Drift")
##     and your two later orders; "Swap them" (or drag one onto the other)
##     then Confirm sends {"swap": [a, b]}, "Keep order" sends {"swap": []}.
##     If no swap is possible (played in tick 2) the look completes the
##     choice: the result is shown on a cover after the request closes (see
##     "Spy result" below).
##   replan: drag a hand card onto a later slot (or click card + click slot),
##     Confirm sends {"slot": s, "card": id}.
##   scrap: click a hand card, Confirm sends {"card": id}.
##
## Seam: controller.choice_requested(i, choice) -> controller.submit_choice(i, answer).
## Privacy: `choice` (m.choice_for(i), with `seen`) and the player's own plan
## and hand (m.player_view(i)["me"]) are shown only between choice_requested(i)
## (sent after the handoff to i) and request_closed("choice", i); on close all
## card nodes are freed and the data dropped.
##
## Spy result: when the look itself completes the choice, `seen` only exists
## after the answer, and the controller moves on at once. On
## request_closed("choice", i) the panel reads m.choice_for(i)["seen"] (still
## there: the turn has not resumed yet) and shows it on a cover (opaque if
## several humans share the screen) until the player clicks "Got it". While it
## is up the panel is in the group "handoff_blockers", so the next
## pass-the-device cover waits for it.
##
## Plan preview hook (U3): `plan_changed(player, plan)` with the player's plan
## as it would be after the answer being built (Change Orders, Spy swap), and
## `plan_closed(player)` on close. While CHOOSING, m.preview_plan() only
## previews ticks after the paused one.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const CardSlot = preload("res://scripts/ui/planning/card_slot.gd")

const CARD := Vector2(120, 172)
const BIG_W := 300.0
const KIND_NAMES := {"spy": "Intercepted Signals", "replan": "Change Orders", "scrap": "Refit"}

signal plan_changed(player: int, plan: Array)
signal plan_closed(player: int)
## The Spy result cover was dismissed (see handoff_blockers).
signal unblocked

var controller
var board_view
var player := -1
var choice: Dictionary = {}
## Player's own plan (from player_view(i).me), private.
var my_plan: Array = []
## Selections being built.
var sel_target := -1
var swap_on := false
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
var _reveal: Control
var _reveal_bg: ColorRect
var _reveal_title: Label
var _reveal_slot
var _final_look := false


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.choice_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	controller.waiting_changed.connect(_on_waiting_changed)
	board_view.cell_clicked.connect(_on_cell_clicked)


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
	_build_reveal()
	_box.visible = false


# ---------------------------------------------------------------- open / close

func _on_requested(i: int, c: Dictionary) -> void:
	_hide_reveal()
	var same: bool = player == i and choice.get("kind", "") == c.get("kind", "")
	player = i
	choice = c.duplicate(true)
	var view: Dictionary = controller.m.player_view(i)
	my_plan = view.get("me", {}).get("plan", ["", "", ""]).duplicate()
	if not same:
		sel_target = -1
	swap_on = false
	sel_slot = -1
	sel_card = ""
	_final_look = false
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
	_emit_plan()


func _on_closed(kind: String, i: int) -> void:
	if kind != "choice":
		return
	var look_done := _final_look and i == player
	var seen: Dictionary = {}
	var tick := int(choice.get("tick", 0))
	if look_done:
		seen = controller.m.choice_for(i).get("seen", {})
	var was := player
	_drop()
	if was >= 0:
		plan_closed.emit(was)
	if look_done and not seen.is_empty():
		_show_reveal(i, seen, tick)


func _drop() -> void:
	_box.visible = false
	_big.visible = false
	player = -1
	choice = {}
	my_plan = []
	sel_target = -1
	swap_on = false
	sel_slot = -1
	sel_card = ""
	_final_look = false
	_card_view.card_id = ""
	_rule.text = ""
	_clear_children(_body)
	board_view.clear_highlight()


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
	match choice.get("kind", ""):
		"spy":
			if choice.get("stage", "look") == "look":
				_build_spy_look()
			else:
				_build_spy_swap()
		"replan":
			_build_replan()
		"scrap":
			_build_scrap()
	_update_buttons()


func _build_spy_look() -> void:
	var l := Label.new()
	l.text = "Pick an enemy whose next order (tick %d) you want to see. Click a button or their ship." % (int(choice["tick"]) + 2)
	_body.add_child(l)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_body.add_child(row)
	var view: Dictionary = controller.m.player_view(player)
	var cells := []
	for j in choice.get("targets", []):
		var pj: Dictionary = view["players"][int(j)]
		var b := Button.new()
		b.name = "Target_%s" % pj["color"]
		b.toggle_mode = true
		b.button_pressed = int(j) == sel_target
		b.text = "%s  (hull %d)" % [pj["color"], int(pj["hull"])]
		b.custom_minimum_size = Vector2(200, 52)
		var col: Color = UiTheme.seat_color(controller.m.board, str(pj["color"]))
		ButtonStyle.apply(b)
		b.add_theme_color_override("font_color", col.lightened(0.35))
		b.add_theme_color_override("font_pressed_color", Color.BLACK)
		b.add_theme_color_override("font_hover_pressed_color", Color.BLACK)
		var sb := ButtonStyle.box(col, Color(1.0, 0.95, 0.7))
		b.add_theme_stylebox_override("pressed", sb)
		b.add_theme_stylebox_override("hover_pressed", sb)
		b.pressed.connect(select_target.bind(int(j)))
		row.add_child(b)
		var pos = pj["pos"]
		if int(j) == sel_target or sel_target < 0:
			cells.append(Vector2i(int(pos[0]), int(pos[1])))
	board_view.set_highlight(cells, Color(0.6, 0.85, 1.0, 0.35))
	if choice.get("swap_slots", []).is_empty():
		var n := Label.new()
		n.text = "Nothing to swap after this tick: you only look."
		n.add_theme_font_size_override("font_size", 17)
		n.add_theme_color_override("font_color", Color(0.7, 0.74, 0.8))
		_body.add_child(n)


func _build_spy_swap() -> void:
	var seen: Dictionary = choice.get("seen", {})
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 40)
	_body.add_child(row)
	var left := VBoxContainer.new()
	row.add_child(left)
	var target := int(seen.get("target", -1))
	var tname: String = controller.m.players[target].color if target >= 0 else "?"
	var lt := Label.new()
	lt.text = "%s's order for tick %d:" % [tname, int(choice["tick"]) + 2]
	left.add_child(lt)
	var s = CardSlot.make("seen", 0, CARD)
	s.name = "SeenCard"
	s.draggable = false
	s.empty_text = "Drift\n(empty slot)"
	s.card_id = str(seen.get("card", ""))
	s.hovered.connect(_on_hover)
	left.add_child(s)
	var right := VBoxContainer.new()
	row.add_child(right)
	var rt := Label.new()
	rt.text = "Your later orders (you may swap them):"
	right.add_child(rt)
	var srow := HBoxContainer.new()
	srow.add_theme_constant_override("separation", 12)
	right.add_child(srow)
	var pair: Array = choice.get("swap_slots", [[1, 2]])[0]
	var shown := _plan_after()
	for t in pair:
		var col := VBoxContainer.new()
		srow.add_child(col)
		var cs = CardSlot.make("slot", int(t), CARD)
		cs.name = "Later%d" % (int(t) + 1)
		cs.empty_text = "Drift\n(empty)"
		cs.card_id = shown[int(t)]
		cs.selected = swap_on
		cs.accept_drop = func(_s, d): return d.get("zone") == "slot"
		cs.dropped.connect(func(_s, _d): toggle_swap())
		cs.clicked.connect(func(_s): toggle_swap())
		cs.hovered.connect(_on_hover)
		col.add_child(cs)
		var cap := Label.new()
		cap.text = "Tick %d" % (int(t) + 1)
		cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(cap)
	var b := Button.new()
	b.name = "SwapToggle"
	b.text = "Undo swap" if swap_on else "Swap them"
	b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b.custom_minimum_size = Vector2(160, 52)
	b.pressed.connect(toggle_swap)
	ButtonStyle.apply(b)
	srow.add_child(b)


func _build_replan() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 30)
	_body.add_child(row)
	var left := VBoxContainer.new()
	row.add_child(left)
	var lt := Label.new()
	lt.text = "Your hand: drag a card onto a later order (or click card, then slot)"
	left.add_child(lt)
	var hrow := HBoxContainer.new()
	hrow.add_theme_constant_override("separation", 8)
	left.add_child(hrow)
	var cards: Array = choice.get("cards", [])
	var picked_once := false
	for k in range(cards.size()):
		var s = CardSlot.make("hand", k, CARD)
		s.name = "Hand%d" % (k + 1)
		s.card_id = cards[k]
		if not picked_once and cards[k] == sel_card:
			s.selected = true
			picked_once = true
		s.clicked.connect(func(sl): select_card(sl.card_id))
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
		cs.clicked.connect(func(sl): select_slot(sl.index))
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


func _build_scrap() -> void:
	var lt := Label.new()
	lt.text = "Click a card in your hand to remove it from the game for good (nobody else sees which)."
	_body.add_child(lt)
	var hrow := HBoxContainer.new()
	hrow.add_theme_constant_override("separation", 8)
	_body.add_child(hrow)
	var cards: Array = choice.get("cards", [])
	var picked_once := false
	for k in range(cards.size()):
		var s = CardSlot.make("hand", k, CARD)
		s.name = "Hand%d" % (k + 1)
		s.draggable = false
		s.card_id = cards[k]
		if not picked_once and cards[k] == sel_card:
			s.danger = true
			picked_once = true
		s.clicked.connect(func(sl): select_card(sl.card_id))
		s.hovered.connect(_on_hover)
		hrow.add_child(s)


## The player's plan as it would be after the answer being built.
func _plan_after() -> Array:
	var plan := my_plan.duplicate()
	match choice.get("kind", ""):
		"spy":
			if swap_on and not choice.get("swap_slots", []).is_empty():
				var pair: Array = choice["swap_slots"][0]
				var x = plan[pair[0]]
				plan[pair[0]] = plan[pair[1]]
				plan[pair[1]] = x
		"replan":
			if sel_slot >= 0 and sel_card != "":
				plan[sel_slot] = sel_card
	return plan


func _emit_plan() -> void:
	if player >= 0 and choice.get("kind", "") in ["spy", "replan"]:
		plan_changed.emit(player, _plan_after())


func _update_buttons() -> void:
	var kind: String = choice.get("kind", "")
	_decline.text = "Decline"
	_confirm.disabled = true
	match kind:
		"spy":
			if choice.get("stage", "look") == "look":
				if sel_target >= 0:
					_confirm.text = "Look at %s's order" % controller.m.players[sel_target].color
					_confirm.disabled = false
				else:
					_confirm.text = "Pick an enemy"
			else:
				_decline.text = "Keep order"
				_confirm.text = "Swap tick %d and %d" % [int(choice["swap_slots"][0][0]) + 1, int(choice["swap_slots"][0][1]) + 1] \
					if swap_on else "Pick \"Swap them\""
				_confirm.disabled = not swap_on
		"replan":
			if sel_card != "" and sel_slot >= 0:
				_confirm.text = "Put %s in tick %d" % [_card_name(sel_card), sel_slot + 1]
				_confirm.disabled = false
			else:
				_confirm.text = "Pick a card and a slot"
		"scrap":
			if sel_card != "":
				_confirm.text = "Scrap %s" % _card_name(sel_card)
				_confirm.disabled = false
			else:
				_confirm.text = "Pick a card"


# ---------------------------------------------------------------- selections

func select_target(j: int) -> void:
	if player < 0 or choice.get("kind", "") != "spy" or not (j in choice.get("targets", [])):
		return
	sel_target = j
	_status.text = ""
	_rebuild()


func toggle_swap() -> void:
	if player < 0 or choice.get("stage", "") != "swap":
		return
	swap_on = not swap_on
	_rebuild()
	_emit_plan()


func select_card(id: String) -> void:
	if player < 0 or not (id in choice.get("cards", [])):
		return
	sel_card = "" if (sel_card == id and choice["kind"] == "scrap") else id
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


func _on_cell_clicked(c: Vector2i, button: int) -> void:
	if player < 0 or button != MOUSE_BUTTON_LEFT or choice.get("kind", "") != "spy" \
			or choice.get("stage", "") != "look":
		return
	var view: Dictionary = controller.m.player_view(player)
	for j in choice.get("targets", []):
		var pos = view["players"][int(j)]["pos"]
		if Vector2i(int(pos[0]), int(pos[1])) == c:
			select_target(int(j))
			return


# ---------------------------------------------------------------- answers

## The answer the current selections make ({} if nothing chosen).
func build_answer() -> Dictionary:
	match choice.get("kind", ""):
		"spy":
			if choice.get("stage", "look") == "look":
				return {"look": sel_target} if sel_target >= 0 else {}
			return {"swap": choice["swap_slots"][0].duplicate() if swap_on else []}
		"replan":
			if sel_card != "" and sel_slot >= 0:
				return {"slot": sel_slot, "card": sel_card}
		"scrap":
			if sel_card != "":
				return {"card": sel_card}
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
	if choice.get("kind", "") == "spy" and choice.get("stage", "") == "swap":
		_send({"swap": []})
	else:
		_send({})


func _send(answer: Dictionary) -> void:
	_final_look = choice.get("kind", "") == "spy" and answer.has("look") \
		and choice.get("swap_slots", []).is_empty()
	var i := player
	var err: String = controller.submit_choice(i, answer)
	if err != "":
		_final_look = false
		if player == i:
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


# ---------------------------------------------------------------- spy result cover

func _build_reveal() -> void:
	_reveal = Control.new()
	_reveal.name = "SpyResult"
	_reveal.set_anchors_preset(Control.PRESET_FULL_RECT)
	_reveal.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_reveal)
	_reveal_bg = ColorRect.new()
	_reveal_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_reveal_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_reveal.add_child(_reveal_bg)
	var box := UiTheme.panel()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	_reveal.add_child(box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	box.add_child(v)
	_reveal_title = Label.new()
	_reveal_title.add_theme_font_size_override("font_size", 28)
	_reveal_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(_reveal_title)
	_reveal_slot = CardSlot.make("seen", 0, Vector2(260, 372))
	_reveal_slot.draggable = false
	_reveal_slot.empty_text = "Drift\n(empty slot)"
	_reveal_slot.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	v.add_child(_reveal_slot)
	var ok := Button.new()
	ok.name = "GotIt"
	ok.text = "Got it"
	ok.custom_minimum_size = Vector2(220, 56)
	ok.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	ok.pressed.connect(_hide_reveal)
	ButtonStyle.apply(ok, ButtonStyle.PRIMARY)
	v.add_child(ok)
	_reveal.visible = false


func _show_reveal(i: int, seen: Dictionary, tick: int) -> void:
	var target := int(seen.get("target", -1))
	var tname: String = controller.m.players[target].color if target >= 0 else "?"
	_reveal_title.text = "%s: %s's order for tick %d" % [controller.m.players[i].color, tname, tick + 2]
	_reveal_slot.card_id = str(seen.get("card", ""))
	# Opaque when several humans share the screen (play goes on behind it).
	_reveal_bg.color = Color(0.03, 0.04, 0.07, 1.0) if controller.needs_handoff() else Color(0, 0, 0, 0.55)
	_reveal.visible = true
	visible = true
	move_to_front()  # above the market panel; the handoff cover waits for us
	add_to_group("handoff_blockers")


func _hide_reveal() -> void:
	if not _reveal.visible:
		return
	_reveal.visible = false
	_reveal_slot.card_id = ""
	_reveal_title.text = ""
	if is_in_group("handoff_blockers"):
		remove_from_group("handoff_blockers")
	unblocked.emit()


func is_blocking() -> bool:
	return _reveal.visible


func _clear_children(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
