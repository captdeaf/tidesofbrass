extends Control
## Planning panel (M2 U2): the private "plan your 3 ticks" tray.
##
## The hand on the left, the three tick slots on the right. Rules v0.26: the
## hand is every card the player owns (6 starters plus purchases, often 10-16
## cards), so it is laid out as a grid: one row of full-size cards while they
## fit, then smaller cards in more rows (sized to the window, see
## _layout_hand()), then a vertical scroll bar. Hovering any card shows it large.
##   - Drag a hand card onto a slot (a card already there goes back to hand),
##     drag between slots to swap them, drag a slot card back to the hand.
##   - Click fallback: click a hand card -> it goes to the selected empty slot
##     (click an empty slot first to select it) or the first empty one; click
##     or right-click a planned card -> back to hand.
##   - Hovering a card shows it large above the tray.
##   - "Lock in" calls controller.submit_plan(); with empty slots it first asks
##     to confirm (empty slots drift Straight 1); with Settings > Gameplay >
##     "Confirm before lock-in" on it always asks. Errors are shown in red.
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
## The info line shows hull, hand size and coin (player_view(i)); there are
## no player decks or discards since rules v0.26.

const Settings = preload("res://scripts/ui/common/settings.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const CardSlot = preload("res://scripts/ui/planning/card_slot.gd")
const HandGrid = preload("res://scripts/ui/common/hand_grid.gd")
const HandOrder = preload("res://scripts/ui/common/hand_order.gd")

const CARD := Vector2(130, 186)
const BIG_W := 300.0
## Smallest hand card width before the hand scrolls instead of shrinking.
const HAND_MIN_W := 84.0
const HAND_SEP := 8
## The hand grid may use at most this share of the window height.
const HAND_MAX_H_FRAC := 0.30
const DRIFT_TEXT := "Drift\n(Straight 1)\n\ndrag a card here"

signal plan_changed(player: int, plan: Array)
signal plan_closed(player: int)

var controller
var board_view
var player := -1
## The plan being built: 3 card ids ("" = drift). Private.
var slots: Array = ["", "", ""]
## Hand cards in display order (a sorted copy of the hand at open, see
## HandOrder). Private.
var hand: Array = []
## Slot chosen by clicking an empty slot (-1 = none): the next clicked hand card goes there.
var target_slot := -1
var collapsed := false

var _box: PanelContainer
var _title: Label
var _info: Label
var _fleet: Label
var _hand_zone: PanelContainer
var _hand_scroll: ScrollContainer
var _hand_row: GridContainer
## Current hand card size and columns (set by _layout_hand(); tests read them).
var hand_card := CARD
var hand_columns := 5
## Window size to lay the hand out for (Vector2.ZERO = the real viewport;
## tests and screenshots outside a window set it).
var viewport_override := Vector2.ZERO
var _slot_box: VBoxContainer
var _arrow: Label
var _act: VBoxContainer
var _slot_row: HBoxContainer
var _body: HBoxContainer
var _hint: Label
var _status: Label
var _lock: Button
var _clear_btn: Button
var _collapse: Button
var _confirm_row: HBoxContainer
var _confirm_label: Label
var _confirm_yes: Button
var _normal_row: HBoxContainer
var _big: TextureRect
var _hand_slots: Array = []
var _tick_slots: Array = []


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.plan_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	_box.resized.connect(_update_inset)
	if is_inside_tree():
		get_viewport().size_changed.connect(_on_viewport_resized)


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
	_hand_zone.set_drag_forwarding(Callable(), _hand_can_drop, _hand_drop)
	hand_box.add_child(_hand_zone)
	_hand_scroll = ScrollContainer.new()
	_hand_scroll.name = "HandScroll"
	_hand_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_hand_scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	_hand_zone.add_child(_hand_scroll)
	_hand_row = GridContainer.new()
	_hand_row.name = "HandGrid"
	_hand_row.add_theme_constant_override("h_separation", HAND_SEP)
	_hand_row.add_theme_constant_override("v_separation", HAND_SEP)
	_hand_row.mouse_filter = Control.MOUSE_FILTER_PASS
	_hand_scroll.add_child(_hand_row)

	_arrow = Label.new()
	_arrow.text = ">"
	_arrow.add_theme_font_size_override("font_size", 44)
	_arrow.add_theme_color_override("font_color", Color(UiTheme.ACCENT, 0.7))
	_arrow.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_body.add_child(_arrow)

	var slot_box := VBoxContainer.new()
	_slot_box = slot_box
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
	_act = act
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
	_lock.set_meta("sfx_click", "")   # lock_in (or a click for the confirm row) from _on_lock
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
	_confirm_yes = yes
	yes.name = "ConfirmLock"
	yes.text = "Lock in anyway"
	yes.pressed.connect(_submit)
	yes.set_meta("sfx_click", "")   # _submit plays lock_in
	ButtonStyle.apply(yes, ButtonStyle.PRIMARY)
	_confirm_row.add_child(yes)
	var no := Button.new()
	no.name = "CancelLock"
	no.text = "Back"
	no.pressed.connect(func(): _show_confirm(false))
	ButtonStyle.apply(no)
	_confirm_row.add_child(no)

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
	# Display order (v0.27): starters first in starter order, then market
	# cards by name, then id. free_hand() keeps it, so a card taken back from
	# a slot returns to its sorted place. Never reorders m state.
	hand = HandOrder.sorted(controller.m.players[i].hand, controller.m.db)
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
	_info.text = "Hull %d   Hand %d   Coin %d" % [int(me["hull"]), int(me["hand_size"]), int(me["coin"])]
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
	_layout_hand()
	for k in range(free.size()):
		var s = CardSlot.make("hand", k, hand_card)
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
	if place_card(slot.card_id, t):
		Sfx.play("card_drop")


func _on_slot_clicked(slot) -> void:
	var t: int = slot.index
	if slots[t] != "":
		unplace(t)
		Sfx.play("card_pick")
	else:
		target_slot = -1 if target_slot == t else t
		Sfx.play("ui_click")
		_rebuild()


func _on_slot_right_clicked(slot) -> void:
	if player >= 0 and slots[slot.index] != "":
		Sfx.play("card_pick")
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
	Sfx.play("card_drop")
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
		if not Settings.confirm_lock_in():
			_submit()
			return
		Sfx.play("ui_click")
		_confirm_label.text = "Lock in these orders?"
		_confirm_yes.text = "Lock in"
		_show_confirm(true)
		return
	var which := "Tick %s is" % empty[0] if empty.size() == 1 else "Ticks %s are" % ", ".join(PackedStringArray(empty))
	_confirm_label.text = "%s empty: your ship drifts Straight 1 there. Lock in anyway?" % which
	_confirm_yes.text = "Lock in anyway"
	Sfx.play("ui_click")
	_show_confirm(true)


func _submit() -> void:
	if player < 0:
		return
	_show_confirm(false)
	var err: String = controller.submit_plan(player, slots.duplicate())
	if err == "":
		Sfx.play("lock_in")   # only this (local) player's own lock-in is ever heard
	elif player >= 0:
		_status.text = err


# ---------------------------------------------------------------- hand layout

## Size the hand grid for the whole hand (not just the free cards, so the
## layout doesn't jump while cards move to the slots) and the window: the
## biggest card width (HAND_MIN_W..CARD.x) at which every card fits in the
## space left of the slots and within HAND_MAX_H_FRAC of the window height;
## at HAND_MIN_W the grid scrolls vertically instead.
func _layout_hand() -> void:
	var vp := viewport_override
	if vp == Vector2.ZERO:
		vp = get_viewport_rect().size if is_inside_tree() else Vector2(1920, 1080)
	var n := maxi(hand.size(), 1)
	var sep := float(HAND_SEP)
	var pad := 12.0 + 12.0   # hand zone content margins + scroll bar room
	var rest := 0.0
	for c in [_arrow, _slot_box, _act]:
		if c != null:
			rest += c.get_combined_minimum_size().x
	rest += 3.0 * 22.0 + 60.0   # body separations + tray margins and border
	# The tray is centred: keep the "Market (M)" tab (bottom left) clear when
	# there is room (always at the project's 1920 px logical width).
	rest += clampf(vp.x - 1620.0, 0.0, 300.0)
	var avail_w := maxf(vp.x - 20.0 - rest - pad, HAND_MIN_W)
	var max_h := maxf(CARD.y, vp.y * HAND_MAX_H_FRAC - 12.0)
	var g := HandGrid.fit(n, avail_w, max_h, CARD, HAND_MIN_W, sep)
	hand_card = g["card"]
	hand_columns = g["columns"]
	_hand_row.columns = hand_columns
	var scrolls: bool = g["scroll"]
	# At least 5 full cards wide so the drop zone stays a good target.
	var min_w := minf(5.0 * CARD.x + 4.0 * sep, avail_w)
	_hand_scroll.custom_minimum_size = Vector2(maxf(g["width"], min_w) + (12.0 if scrolls else 0.0), g["view_h"])
	_hand_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO if scrolls else ScrollContainer.SCROLL_MODE_DISABLED


func _on_viewport_resized() -> void:
	if player >= 0 and visible:
		_rebuild()
		_update_inset.call_deferred()


func _card_name(id: String) -> String:
	if controller != null and controller.m.db.has_card(id):
		return str(controller.m.db.get_card(id).get("name", id))
	return id


func _clear_children(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
