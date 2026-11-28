extends Control
## Planning panel (M2 U2): the private "plan your 3 ticks" tray.
##
## Hand of up to 5 cards on the left, the three tick slots on the right.
##   - Drag a hand card onto a slot (a card already there goes back to hand),
##     drag between slots to swap them, drag a slot card back to the hand.
##   - Click fallback: click a hand card -> it goes to the selected empty slot
##     (click an empty slot first to select it) or the first empty one; click
##     or right-click a planned card -> back to hand.
##   - Hovering a card shows it large above the tray.
##   - "Lock in" calls controller.submit_plan(); with empty slots it first asks
##     to confirm (empty slots drift Straight 1). Errors are shown in red.
##   - "Hide" collapses the tray to a bar so the board under it can be seen.
##
## Seam: controller.plan_requested(i) -> controller.submit_plan(i, [id, id, id]).
## Privacy: the hand and the plan are shown only between plan_requested(i)
## (which the controller sends after the handoff cover) and
## request_closed("plan", i); on close every card node is freed and the
## state dropped.
##
## Hook for the plan preview (U3): `plan_changed(player, plan)` is emitted
## whenever the slots change (and once when the panel opens, with the empty
## plan); `plan_closed(player)` when the panel closes. `plan` is a copy of the
## 3 slots (card id or "" = drift), ready for m.preview_plan(player, plan).
##
## "Your deck (N)" / "Your discard (N)" (RULES "What players can see") open a
## card browser: the deck's contents SORTED by card name (never draw order,
## from player_view(i).me.deck_cards) and the whole discard pile in order
## (player_view(i).me.discard, top card last and outlined). Esc or the
## button closes it. Every player's discard is public (rules v0.24); other
## players' piles open from the HUD strips (discard_browser.gd).
## Like the hand, it exists only while this player's plan request is open.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const CardSlot = preload("res://scripts/ui/planning/card_slot.gd")

const CARD := Vector2(130, 186)
const BIG_W := 300.0
const DRIFT_TEXT := "Drift\n(Straight 1)\n\ndrag a card here"

signal plan_changed(player: int, plan: Array)
signal plan_closed(player: int)

var controller
var board_view
var player := -1
## The plan being built: 3 card ids ("" = drift). Private.
var slots: Array = ["", "", ""]
## Hand cards in display order (a copy of the hand at open). Private.
var hand: Array = []
## Slot chosen by clicking an empty slot (-1 = none): the next clicked hand card goes there.
var target_slot := -1
var collapsed := false

var _box: PanelContainer
var _title: Label
var _info: Label
var _fleet: Label
var _hand_zone: PanelContainer
var _hand_row: HBoxContainer
var _slot_row: HBoxContainer
var _body: HBoxContainer
var _hint: Label
var _status: Label
var _lock: Button
var _clear_btn: Button
var _collapse: Button
var _confirm_row: HBoxContainer
var _confirm_label: Label
var _normal_row: HBoxContainer
var _big: TextureRect
var _hand_slots: Array = []
var _tick_slots: Array = []
var _deck_btn: Button
var _discard_btn: Button
var _pile_box: PanelContainer
var _pile_title: Label
var _pile_grid: GridContainer
## Pile browser: "" (closed), "deck" or "discard", and the ids shown (private).
var pile_shown := ""
var pile_cards: Array = []


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.plan_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	_box.resized.connect(_update_inset)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	_box = UiTheme.panel()
	_box.name = "Tray"
	_box.anchor_left = 0.5
	_box.anchor_right = 0.5
	_box.anchor_top = 1.0
	_box.anchor_bottom = 1.0
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_box.offset_top = -10
	_box.offset_bottom = -10
	add_child(_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	_box.add_child(v)

	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 18)
	v.add_child(top)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 26)
	top.add_child(_title)
	_info = Label.new()
	_info.add_theme_color_override("font_color", Color(0.8, 0.82, 0.86))
	_info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(_info)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(spacer)
	_fleet = Label.new()
	_fleet.add_theme_font_size_override("font_size", 18)
	_fleet.add_theme_color_override("font_color", Color(0.8, 0.82, 0.86))
	_fleet.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(_fleet)
	_deck_btn = Button.new()
	_deck_btn.name = "DeckButton"
	_deck_btn.tooltip_text = "What is left in your deck, sorted by name (not in draw order)"
	_deck_btn.pressed.connect(func(): toggle_pile("deck"))
	ButtonStyle.apply(_deck_btn)
	top.add_child(_deck_btn)
	_discard_btn = Button.new()
	_discard_btn.name = "DiscardButton"
	_discard_btn.tooltip_text = "Every card in your discard pile"
	_discard_btn.pressed.connect(func(): toggle_pile("discard"))
	ButtonStyle.apply(_discard_btn)
	top.add_child(_discard_btn)
	_collapse = Button.new()
	_collapse.name = "Collapse"
	_collapse.text = "Hide cards"
	_collapse.tooltip_text = "Fold the tray away to look at the board"
	_collapse.pressed.connect(_toggle_collapse)
	ButtonStyle.apply(_collapse)
	top.add_child(_collapse)

	_body = HBoxContainer.new()
	_body.add_theme_constant_override("separation", 22)
	v.add_child(_body)
	# Hand (also a drop zone: drop a planned card here to take it back).
	var hand_box := VBoxContainer.new()
	_body.add_child(hand_box)
	var hl := Label.new()
	hl.text = "Your hand"
	hl.add_theme_font_size_override("font_size", 18)
	hand_box.add_child(hl)
	_hand_zone = PanelContainer.new()
	_hand_zone.name = "HandZone"
	var hz := StyleBoxFlat.new()
	hz.bg_color = Color(0.04, 0.06, 0.09, 0.6)
	hz.set_corner_radius_all(6)
	hz.set_content_margin_all(6)
	_hand_zone.add_theme_stylebox_override("panel", hz)
	_hand_zone.custom_minimum_size = Vector2(5 * CARD.x + 4 * 8 + 12, CARD.y + 12)
	_hand_zone.set_drag_forwarding(Callable(), _hand_can_drop, _hand_drop)
	hand_box.add_child(_hand_zone)
	_hand_row = HBoxContainer.new()
	_hand_row.add_theme_constant_override("separation", 8)
	_hand_row.mouse_filter = Control.MOUSE_FILTER_PASS
	_hand_zone.add_child(_hand_row)

	var arrow := Label.new()
	arrow.text = ">"
	arrow.add_theme_font_size_override("font_size", 44)
	arrow.add_theme_color_override("font_color", Color(UiTheme.ACCENT, 0.7))
	arrow.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_body.add_child(arrow)

	var slot_box := VBoxContainer.new()
	_body.add_child(slot_box)
	var sl := Label.new()
	sl.text = "Orders: tick 1, 2, 3 (face down)"
	sl.add_theme_font_size_override("font_size", 18)
	slot_box.add_child(sl)
	_slot_row = HBoxContainer.new()
	_slot_row.add_theme_constant_override("separation", 12)
	slot_box.add_child(_slot_row)
	for t in range(3):
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 2)
		_slot_row.add_child(col)
		var s = CardSlot.make("slot", t, CARD)
		s.name = "Slot%d" % (t + 1)
		s.empty_text = DRIFT_TEXT
		s.accept_drop = _slot_accepts
		s.clicked.connect(_on_slot_clicked)
		s.right_clicked.connect(_on_slot_right_clicked)
		s.dropped.connect(_on_slot_dropped)
		s.hovered.connect(_on_hover)
		s.drag_started.connect(_on_drag_started)
		col.add_child(s)
		var cap := Label.new()
		cap.text = "Tick %d" % (t + 1)
		cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cap.add_theme_font_size_override("font_size", 18)
		col.add_child(cap)
		_tick_slots.append(s)

	var act := VBoxContainer.new()
	act.add_theme_constant_override("separation", 10)
	act.size_flags_vertical = Control.SIZE_SHRINK_END
	_body.add_child(act)
	_clear_btn = Button.new()
	_clear_btn.name = "Clear"
	_clear_btn.text = "Clear slots"
	_clear_btn.pressed.connect(_on_clear)
	ButtonStyle.apply(_clear_btn)
	act.add_child(_clear_btn)
	_lock = Button.new()
	_lock.name = "LockIn"
	_lock.text = "Lock in\norders"
	_lock.custom_minimum_size = Vector2(170, 96)
	_lock.add_theme_font_size_override("font_size", 26)
	ButtonStyle.apply(_lock, ButtonStyle.PRIMARY)
	_lock.pressed.connect(_on_lock)
	act.add_child(_lock)

	# Bottom line: hint + error, or the "empty slots" confirmation.
	_normal_row = HBoxContainer.new()
	_normal_row.add_theme_constant_override("separation", 16)
	v.add_child(_normal_row)
	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 17)
	_hint.add_theme_color_override("font_color", Color(0.7, 0.74, 0.8))
	_hint.text = "Drag cards into the tick slots (or click a card). Empty slots drift Straight 1."
	_normal_row.add_child(_hint)
	_status = Label.new()
	_status.name = "Status"
	_status.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))
	_normal_row.add_child(_status)
	_confirm_row = HBoxContainer.new()
	_confirm_row.name = "ConfirmRow"
	_confirm_row.add_theme_constant_override("separation", 14)
	_confirm_row.visible = false
	v.add_child(_confirm_row)
	_confirm_label = Label.new()
	_confirm_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
	_confirm_row.add_child(_confirm_label)
	var yes := Button.new()
	yes.name = "ConfirmLock"
	yes.text = "Lock in anyway"
	yes.pressed.connect(_submit)
	ButtonStyle.apply(yes, ButtonStyle.PRIMARY)
	_confirm_row.add_child(yes)
	var no := Button.new()
	no.name = "CancelLock"
	no.text = "Back"
	no.pressed.connect(func(): _show_confirm(false))
	ButtonStyle.apply(no)
	_confirm_row.add_child(no)

	_build_pile_box()

	_big = CardView.make("", BIG_W)
	_big.name = "BigCard"
	_big.size = _big.custom_minimum_size
	_big.visible = false
	add_child(_big)
	visible = false


# ---------------------------------------------------------------- open / close

func _on_requested(i: int) -> void:
	player = i
	slots = ["", "", ""]
	hand = controller.m.players[i].hand.duplicate()
	target_slot = -1
	var col: Color = UiTheme.seat_color(controller.m.board, controller.m.players[i].color)
	_title.text = "%s: plan your orders" % controller.m.players[i].color
	_title.add_theme_color_override("font_color", col.lightened(0.25))
	_refresh_info()
	_status.text = ""
	_show_confirm(false)
	_set_collapsed(false)
	_rebuild()
	visible = true
	_update_inset()
	_emit_plan()


func _on_closed(kind: String, i: int) -> void:
	if kind != "plan":
		return
	var was := player
	visible = false
	player = -1
	slots = ["", "", ""]
	hand = []
	target_slot = -1
	_big.visible = false
	_big.card_id = ""
	for s in _tick_slots:
		s.card_id = ""
		s.selected = false
	_clear_children(_hand_row)
	_hand_slots.clear()
	_status.text = ""
	_info.text = ""
	_fleet.text = ""
	_deck_btn.text = ""
	_discard_btn.text = ""
	close_pile()
	_update_inset()
	if was >= 0 or i >= 0:
		plan_closed.emit(was if was >= 0 else i)


## Keep the fitted board view above the tray while it is open
## (BoardCamera view inset, key "planning").
func _update_inset() -> void:
	if board_view == null or board_view.camera == null or not board_view.camera.has_method("set_view_inset"):
		return
	if visible and player >= 0:
		board_view.camera.set_view_inset("planning", _box.get_combined_minimum_size().y + 20.0)
	else:
		board_view.camera.clear_view_inset("planning")


## The plan as it stands (copy). [] when the panel is closed.
func current_plan() -> Array:
	return slots.duplicate() if player >= 0 else []


func _refresh_info() -> void:
	var view: Dictionary = controller.m.player_view(player)
	var me: Dictionary = view["players"][player]
	_info.text = "Hull %d   Deck %d   Discard %d" % [int(me["hull"]), int(me["deck_size"]), int(me["discard_size"])]
	_deck_btn.text = "Your deck (%d)" % int(me["deck_size"])
	_discard_btn.text = "Your discard (%d)" % int(me["discard_size"])
	# Other players: whether each slot holds a card (field may not exist yet).
	var parts := []
	for p in view["players"]:
		if int(p["index"]) == player or not p["alive"]:
			continue
		if p.has("slots_filled"):
			var marks := ""
			for f in p["slots_filled"]:
				marks += "#" if f else "-"
			parts.append("%s [%s]" % [p["color"], marks])
	_fleet.text = ("Planned: " + "  ".join(PackedStringArray(parts))) if not parts.is_empty() else ""


# ---------------------------------------------------------------- model edits

## Hand cards not in a slot, in display order (handles duplicate ids).
func free_hand() -> Array:
	var free: Array = hand.duplicate()
	for id in slots:
		if id != "":
			free.erase(id)
	return free


## Put `id` (from the free hand) into slot t; a card already there returns to hand.
func place_card(id: String, t: int) -> bool:
	if player < 0 or t < 0 or t > 2 or not (id in free_hand()):
		return false
	slots[t] = id
	target_slot = -1
	_changed()
	return true


## Take slot t's card back to the hand.
func unplace(t: int) -> void:
	if player < 0 or slots[t] == "":
		return
	slots[t] = ""
	_changed()


## Swap two slots (either may be empty).
func swap_slots(a: int, b: int) -> void:
	if player < 0 or a == b:
		return
	var x = slots[a]
	slots[a] = slots[b]
	slots[b] = x
	_changed()


func _changed() -> void:
	_status.text = ""
	_show_confirm(false)
	_rebuild()
	_emit_plan()


func _emit_plan() -> void:
	if player >= 0:
		plan_changed.emit(player, slots.duplicate())


# ---------------------------------------------------------------- view

func _rebuild() -> void:
	_clear_children(_hand_row)
	_hand_slots.clear()
	var free := free_hand()
	for k in range(free.size()):
		var s = CardSlot.make("hand", k, CARD)
		s.name = "Hand%d" % (k + 1)
		s.card_id = free[k]
		s.accept_drop = _hand_accepts
		s.clicked.connect(_on_hand_clicked)
		s.dropped.connect(_on_hand_card_dropped)
		s.hovered.connect(_on_hover)
		s.drag_started.connect(_on_drag_started)
		_hand_row.add_child(s)
		_hand_slots.append(s)
	for t in range(3):
		_tick_slots[t].card_id = slots[t]
		_tick_slots[t].selected = (t == target_slot and slots[t] == "")
	var empties := slots.count("")
	_lock.text = "Lock in\norders" if empties == 0 else "Lock in\n(%d drift)" % empties


func _set_collapsed(c: bool) -> void:
	collapsed = c
	_body.visible = not c
	_normal_row.visible = not c and not _confirm_row.visible
	_collapse.text = "Show cards" if c else "Hide cards"
	_big.visible = false
	if c:
		close_pile()
	_update_inset.call_deferred()


func _toggle_collapse() -> void:
	_set_collapsed(not collapsed)


func _show_confirm(on: bool) -> void:
	_confirm_row.visible = on
	_normal_row.visible = not on and not collapsed


func _on_hover(slot, inside: bool) -> void:
	if not inside or slot.card_id == "" or get_viewport().gui_is_dragging():
		_big.visible = false
		return
	_big.card_id = slot.card_id
	var r: Rect2 = slot.get_global_rect()
	var top: float = _box.get_global_rect().position.y
	var x := clampf(r.get_center().x - BIG_W / 2.0, 8.0, get_viewport_rect().size.x - BIG_W - 8.0)
	_big.global_position = Vector2(x, top - _big.size.y - 8.0)
	_big.visible = true


func _on_drag_started(_slot) -> void:
	_big.visible = false


# ---------------------------------------------------------------- input

func _on_hand_clicked(slot) -> void:
	var t := target_slot if target_slot >= 0 and slots[target_slot] == "" else slots.find("")
	if t < 0:
		_status.text = "All 3 slots are full: click a planned card to take it back."
		return
	place_card(slot.card_id, t)


func _on_slot_clicked(slot) -> void:
	var t: int = slot.index
	if slots[t] != "":
		unplace(t)
	else:
		target_slot = -1 if target_slot == t else t
		_rebuild()


func _on_slot_right_clicked(slot) -> void:
	unplace(slot.index)


func _slot_accepts(_slot, data: Dictionary) -> bool:
	return data["zone"] == "hand" or data["zone"] == "slot"


func _on_slot_dropped(slot, data: Dictionary) -> void:
	if data["zone"] == "hand":
		place_card(data["card"], slot.index)
	elif data["zone"] == "slot":
		swap_slots(int(data["index"]), slot.index)


func _hand_accepts(_slot, data: Dictionary) -> bool:
	return data["zone"] == "slot"


func _on_hand_card_dropped(_slot, data: Dictionary) -> void:
	unplace(int(data["index"]))


func _hand_can_drop(_at: Vector2, data) -> bool:
	return data is Dictionary and data.get("tob_card", false) and data.get("zone") == "slot"


func _hand_drop(_at: Vector2, data) -> void:
	unplace(int(data["index"]))


func _on_clear() -> void:
	if player < 0:
		return
	slots = ["", "", ""]
	target_slot = -1
	_changed()


func _on_lock() -> void:
	if player < 0:
		return
	var empty := []
	for t in range(3):
		if slots[t] == "":
			empty.append(str(t + 1))
	if empty.is_empty():
		_submit()
		return
	var which := "Tick %s is" % empty[0] if empty.size() == 1 else "Ticks %s are" % ", ".join(PackedStringArray(empty))
	_confirm_label.text = "%s empty: your ship drifts Straight 1 there. Lock in anyway?" % which
	_show_confirm(true)


func _submit() -> void:
	if player < 0:
		return
	_show_confirm(false)
	var err: String = controller.submit_plan(player, slots.duplicate())
	if err != "" and player >= 0:
		_status.text = err


# ---------------------------------------------------------------- deck / discard

func _build_pile_box() -> void:
	_pile_box = UiTheme.panel()
	_pile_box.name = "PileBrowser"
	_pile_box.anchor_left = 0.5
	_pile_box.anchor_right = 0.5
	_pile_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_pile_box.offset_top = 150   # below the market toasts
	_pile_box.visible = false
	add_child(_pile_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	_pile_box.add_child(v)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	v.add_child(head)
	_pile_title = Label.new()
	_pile_title.add_theme_font_size_override("font_size", 24)
	_pile_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_pile_title)
	var close := Button.new()
	close.name = "ClosePile"
	close.text = "Close (Esc)"
	close.pressed.connect(close_pile)
	ButtonStyle.apply(close)
	head.add_child(close)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(8 * 112 + 7 * 8 + 24, 2 * 160 + 8)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(scroll)
	_pile_grid = GridContainer.new()
	_pile_grid.columns = 8
	_pile_grid.add_theme_constant_override("h_separation", 8)
	_pile_grid.add_theme_constant_override("v_separation", 8)
	scroll.add_child(_pile_grid)


## Open (or close, if already open) the browser for "deck" or "discard".
## Reads only m.player_view(player).me, and only while the plan is open.
func toggle_pile(which: String) -> void:
	if player < 0 or controller == null or controller.waiting_kind != "plan" 			or controller.waiting_player != player:
		close_pile()
		return
	if pile_shown == which:
		close_pile()
		return
	var me: Dictionary = controller.m.player_view(player).get("me", {})
	var ids: Array = []
	var title := ""
	if which == "deck":
		ids = sort_by_name(me.get("deck_cards", []))
		title = "Your deck: %d cards (sorted by name, not in draw order)" % ids.size()
	elif which == "discard":
		ids = me.get("discard", []).duplicate()
		title = "Your discard: %d cards (bottom first, top card last, outlined)" % ids.size()
	else:
		close_pile()
		return
	_clear_children(_pile_grid)
	pile_shown = which
	pile_cards = ids
	_pile_title.text = title
	for k in range(ids.size()):
		var id = ids[k]
		var c: TextureRect = CardView.make(str(id), 112.0)
		c.mouse_filter = Control.MOUSE_FILTER_STOP
		c.tooltip_text = _card_name(str(id))
		if which == "discard" and k == ids.size() - 1:
			c.tooltip_text = "Top card: " + c.tooltip_text
			c.add_child(_top_frame())
		_pile_grid.add_child(c)
	if ids.is_empty():
		var l := Label.new()
		l.text = "(empty)"
		_pile_grid.add_child(l)
	_pile_box.visible = true


## Gold outline marking the top card of a discard pile.
func _top_frame() -> Panel:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.border_color = UiTheme.ACCENT
	sb.set_border_width_all(3)
	sb.set_corner_radius_all(6)
	var f := Panel.new()
	f.name = "TopFrame"
	f.mouse_filter = Control.MOUSE_FILTER_IGNORE
	f.add_theme_stylebox_override("panel", sb)
	f.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return f


func close_pile() -> void:
	pile_shown = ""
	pile_cards = []
	if _pile_box == null:
		return
	_pile_box.visible = false
	_pile_title.text = ""
	_clear_children(_pile_grid)


## Card ids sorted by card name (then id), so the order says nothing about the deck.
func sort_by_name(ids: Array) -> Array:
	var out: Array = ids.duplicate()
	out.sort_custom(func(a, b):
		var na := _card_name(str(a))
		var nb := _card_name(str(b))
		return na < nb if na != nb else str(a) < str(b))
	return out


func _card_name(id: String) -> String:
	if controller != null and controller.m.db.has_card(id):
		return str(controller.m.db.get_card(id).get("name", id))
	return id


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k and k.pressed and not k.echo and k.keycode == KEY_ESCAPE and pile_shown != "":
		close_pile()
		get_viewport().set_input_as_handled()


func _clear_children(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
