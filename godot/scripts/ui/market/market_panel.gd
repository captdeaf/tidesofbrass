extends Control
## Market screen (M2 task U5). Shopping is public, so there is no handoff.
##
## Layout (all built in code; the scene is just this root Control):
##   Drawer (bottom centre, collapsible to its header bar):
##     header   [Hide/Show] current shopper + coin | market deck N | [Market discard (N)]
##     body     shopping order (First Buyer token, done / shopping / waiting)
##              and the buys of this turn | 5 row slots (card, Buy button;
##              dimmed with the reason when unaffordable; empty slots) |
##              the shopper's hand (rules v0.26: bought cards go straight
##              to the hand and fly there; shows the last card the shopper
##              bought this turn and the public hand size),
##              feedback / error text, Done shopping
##   Tab "Market (M)" (bottom left) when the drawer is closed: browse the row
##     and the market discard at any time (view only).
##   Discard browser: modal, scrollable grid of the public market discard.
##   Toast (top centre): purchases by other shoppers (bots) and reshuffles.
##   Zoom: hovering a card shows it large.
##
## Keys: M toggles the drawer (collapse while shopping), Esc closes the
## discard browser.
##
## Seam: controller.shopping_requested(i) -> controller.buy(i, row) (any
## number of times) then controller.finish_shopping(i). Reads the match only
## (public fields: market_row, market_deck, market_discard, coin,
## first_buyer, shopping_order(), current_shopper()) and the shopper's
## public hand_size from player_view(-1). Never mutates it.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")
const Match = preload("res://scripts/core/match.gd")

const FIRST_BUYER_TEX := "res://assets/tokens/first_buyer.png"
const ROW_SIZE := Match.MARKET_ROW_SIZE
const CARD_ASPECT := CardView.CARD_H / CardView.CARD_W
const SIDE_W := 270.0
const CARD_W_MAX := 186.0
const CARD_W_MIN := 110.0
const SLOT_SEP := 12
const PILE_W := 104.0
const ZOOM_W := 360.0
const BROWSE_W := 150.0
const TOAST_SECONDS := 5.0
const TOAST_MAX := 6
const FLY_SECONDS := 0.5
const RECENT_MAX := 8

const COL_DIM := Color(0.4, 0.4, 0.42)
const COL_ERR := Color(1.0, 0.5, 0.45)
const COL_OK := Color(0.6, 0.95, 0.6)
const COL_MUTED := Color(0.7, 0.7, 0.68)

var controller
var board_view
## The human whose shopping request is open, else -1.
var shopper := -1
## Drawer opened outside a shopping request (view only).
var browsing := false
## Drawer body hidden (header bar only).
var collapsed := false
var card_w := CARD_W_MAX

var _turn_buys: Array = []     # public buy / market_reshuffle / market_refill events this turn
## Clean-up's market_reshuffle / market_refill (rules v0.25), tagged
## "cleanup": they arrive after end_turn(), so they are carried into the
## next turn's "This turn" list instead of being cleared with the old one.
var _cleanup_events: Array = []
var _flying := 0               # cards in flight (pile updates when they land)
var _flights: Array = []       # their tweens
var _feedback_text := ""
var _feedback_ok := true
var _toast_gen := 0

var _drawer: PanelContainer
var _toggle: Button
var _swatch: ColorRect
var _shopper_label: Label
var _deck_label: Label
var _discard_btn: Button
var _body: HBoxContainer
var _order_box: VBoxContainer
var _recent_label: Label
var _row: HBoxContainer
var _slot_cards: Array = []    # CardView per row index (null for empty)
var _pile_title: Label
var _pile: TextureRect
var _pile_count: Label
var _feedback: Label
var _done: Button
var _close_browse: Button
var _tab: Button
var _overlay: Control
var _overlay_title: Label
var _grid: GridContainer
var _scroll: ScrollContainer
var _toast: PanelContainer
var _toast_box: VBoxContainer
var _zoom: TextureRect
var _fly_layer: Control
var _first_buyer_tex: Texture2D


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.shopping_requested.connect(_on_requested)
	controller.request_closed.connect(_on_closed)
	controller.state_changed.connect(_refresh)
	controller.waiting_changed.connect(func(_k, _i): _refresh())
	controller.events_logged.connect(_on_events)
	controller.turn_started.connect(_on_turn_started)
	controller.game_over.connect(func(_w): _on_game_over())
	_refresh()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = UiTheme.get_theme()
	_first_buyer_tex = load(FIRST_BUYER_TEX)
	_build_drawer()
	_build_tab()
	_build_toast()
	_build_overlay()
	_zoom = CardView.make("", ZOOM_W)
	_zoom.visible = false
	add_child(_zoom)
	_fly_layer = Control.new()
	_fly_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fly_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_fly_layer)
	resized.connect(_on_resized)
	_on_resized()


# ---------------------------------------------------------------- building

func _build_drawer() -> void:
	_drawer = UiTheme.panel()
	_drawer.name = "Drawer"
	_drawer.anchor_left = 0.5
	_drawer.anchor_right = 0.5
	_drawer.anchor_top = 1.0
	_drawer.anchor_bottom = 1.0
	_drawer.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_drawer.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_drawer.offset_top = -8
	_drawer.offset_bottom = -8
	# Opaque, so a panel underneath (e.g. planning, while browsing) doesn't show through.
	var sb: StyleBoxFlat = UiTheme.get_theme().get_stylebox("panel", "PanelContainer").duplicate()
	sb.bg_color.a = 1.0
	_drawer.add_theme_stylebox_override("panel", sb)
	add_child(_drawer)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	_drawer.add_child(v)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 14)
	v.add_child(head)
	_toggle = Button.new()
	_toggle.name = "Toggle"
	_toggle.tooltip_text = "Collapse / expand the market (M)"
	_toggle.custom_minimum_size = Vector2(90, 0)
	_toggle.pressed.connect(_on_toggle)
	head.add_child(_toggle)
	var title := Label.new()
	title.text = "Market"
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", UiTheme.ACCENT)
	head.add_child(title)
	_swatch = ColorRect.new()
	_swatch.custom_minimum_size = Vector2(18, 18)
	_swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(_swatch)
	_shopper_label = Label.new()
	_shopper_label.name = "Shopper"
	_shopper_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_shopper_label)
	_deck_label = Label.new()
	_deck_label.name = "Deck"
	_deck_label.tooltip_text = "Cards left in the face-down market deck"
	_deck_label.mouse_filter = Control.MOUSE_FILTER_PASS
	head.add_child(_deck_label)
	_discard_btn = Button.new()
	_discard_btn.name = "DiscardButton"
	_discard_btn.tooltip_text = "Browse the public market discard pile"
	_discard_btn.pressed.connect(_open_discard)
	head.add_child(_discard_btn)
	_close_browse = Button.new()
	_close_browse.name = "Close"
	_close_browse.text = "Close"
	_close_browse.pressed.connect(func(): browsing = false; _refresh())
	head.add_child(_close_browse)

	_body = HBoxContainer.new()
	_body.add_theme_constant_override("separation", 18)
	v.add_child(_body)

	# Left: shopping order + this turn's purchases.
	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(SIDE_W, 0)
	_body.add_child(left)
	var ol := Label.new()
	ol.text = "Shopping order"
	ol.add_theme_color_override("font_color", UiTheme.ACCENT)
	left.add_child(ol)
	_order_box = VBoxContainer.new()
	_order_box.name = "Order"
	_order_box.add_theme_constant_override("separation", 2)
	left.add_child(_order_box)
	left.add_child(HSeparator.new())
	_recent_label = Label.new()
	_recent_label.name = "Recent"
	_recent_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_recent_label.custom_minimum_size = Vector2(SIDE_W, 0)
	_recent_label.add_theme_font_size_override("font_size", 16)
	_recent_label.add_theme_color_override("font_color", COL_MUTED)
	left.add_child(_recent_label)

	# Middle: the row.
	_row = HBoxContainer.new()
	_row.name = "Row"
	_row.add_theme_constant_override("separation", SLOT_SEP)
	_body.add_child(_row)

	# Right: the shopper's hand (where bought cards go), feedback, Done.
	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(SIDE_W, 0)
	right.add_theme_constant_override("separation", 6)
	_body.add_child(right)
	_pile_title = Label.new()
	_pile_title.add_theme_font_size_override("font_size", 18)
	right.add_child(_pile_title)
	var ph := HBoxContainer.new()
	ph.add_theme_constant_override("separation", 10)
	right.add_child(ph)
	_pile = CardView.make("", PILE_W)
	_pile.name = "Pile"
	_pile.mouse_filter = Control.MOUSE_FILTER_STOP
	_pile.mouse_entered.connect(_on_pile_hover)
	_pile.mouse_exited.connect(_hide_zoom)
	ph.add_child(_pile)
	_pile_count = Label.new()
	_pile_count.add_theme_font_size_override("font_size", 16)
	_pile_count.add_theme_color_override("font_color", COL_MUTED)
	_pile_count.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_pile_count.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ph.add_child(_pile_count)
	_feedback = Label.new()
	_feedback.name = "Feedback"
	_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_feedback.custom_minimum_size = Vector2(SIDE_W, 0)
	_feedback.add_theme_font_size_override("font_size", 18)
	_feedback.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(_feedback)
	_done = Button.new()
	_done.name = "Done"
	_done.text = "Done shopping"
	_done.custom_minimum_size = Vector2(0, 48)
	_done.pressed.connect(_on_done)
	right.add_child(_done)


func _build_tab() -> void:
	_tab = Button.new()
	_tab.name = "MarketTab"
	_tab.text = "Market (M)"
	_tab.tooltip_text = "Look at the market row and the market discard"
	_tab.anchor_top = 1.0
	_tab.anchor_bottom = 1.0
	_tab.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_tab.offset_left = 16
	_tab.offset_top = -16
	_tab.offset_bottom = -16
	_tab.pressed.connect(func(): browsing = true; collapsed = false; _refresh())
	_tab.visible = false
	add_child(_tab)


func _build_toast() -> void:
	_toast = UiTheme.panel()
	_toast.name = "Toast"
	_toast.anchor_left = 0.5
	_toast.anchor_right = 0.5
	_toast.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_toast.offset_top = 16
	_toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast.visible = false
	add_child(_toast)
	_toast_box = VBoxContainer.new()
	_toast_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast.add_child(_toast_box)


func _build_overlay() -> void:
	_overlay = Control.new()
	_overlay.name = "DiscardBrowser"
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_overlay.visible = false
	add_child(_overlay)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.gui_input.connect(_on_dim_input)
	_overlay.add_child(dim)
	var box := UiTheme.panel()
	box.anchor_left = 0.12
	box.anchor_right = 0.88
	box.anchor_top = 0.08
	box.anchor_bottom = 0.92
	_overlay.add_child(box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	box.add_child(v)
	var h := HBoxContainer.new()
	v.add_child(h)
	_overlay_title = Label.new()
	_overlay_title.add_theme_font_size_override("font_size", 28)
	_overlay_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	_overlay_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(_overlay_title)
	var close := Button.new()
	close.name = "CloseDiscard"
	close.text = "Close (Esc)"
	close.pressed.connect(_close_discard)
	h.add_child(close)
	var hint := Label.new()
	hint.text = "Market cards played in earlier turns, newest first. When the market deck runs out, this pile is shuffled into a new market deck."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 17)
	hint.add_theme_color_override("font_color", COL_MUTED)
	v.add_child(hint)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(_scroll)
	_grid = GridContainer.new()
	_grid.name = "Grid"
	_grid.add_theme_constant_override("h_separation", 12)
	_grid.add_theme_constant_override("v_separation", 12)
	_scroll.add_child(_grid)


# ---------------------------------------------------------------- signals

func _on_requested(i: int) -> void:
	_clear_flights()
	shopper = i
	browsing = false
	collapsed = false
	_set_feedback("", true)
	_refresh()


func _on_closed(kind: String, i: int) -> void:
	if kind == "shopping" and i == shopper:
		_clear_flights()
		shopper = -1
		_set_feedback("", true)
		_hide_zoom()
		_refresh()


func _on_game_over() -> void:
	shopper = -1
	browsing = false
	_close_discard()
	_refresh()


func _on_turn_started(_t: int) -> void:
	_turn_buys = _cleanup_events
	_cleanup_events = []
	_refresh()


func _on_events(events: Array) -> void:
	var lines := []
	# Buys (and their reshuffles) happen in the market phase; any other
	# market event comes from clean-up (end_turn(), rules v0.25).
	var cleanup: bool = controller.m.phase != Match.Phase.MARKET
	for e in events:
		match str(e.get("type", "")):
			"buy":
				_turn_buys.append(e)
				Sfx.play("buy_card")   # own buys and others' (capped and staggered)
				# The open human shopper sees their own buy fly to the pile.
				if int(e["player"]) != shopper:
					lines.append(e)
			"market_reshuffle", "market_refill":
				Sfx.play("market_shuffle" if e["type"] == "market_reshuffle" else "market_refill")
				var ev: Dictionary = e.duplicate()
				if cleanup:
					ev["cleanup"] = true
					_cleanup_events.append(ev)
				else:
					_turn_buys.append(ev)
				lines.append(ev)
	if not lines.is_empty():
		_show_toast(lines)
	_refresh()


func _on_resized() -> void:
	# Fit five cards and the two side columns into the window; cap the
	# drawer at about a third of the height so the board stays visible.
	var by_w := (size.x - 2.0 * SIDE_W - 2.0 * 18.0 - 60.0) / ROW_SIZE - SLOT_SEP
	var by_h := (size.y * 0.30) / CARD_ASPECT
	card_w = clampf(minf(by_w, by_h), CARD_W_MIN, CARD_W_MAX)
	if controller != null:
		_refresh()
	if _overlay != null and _overlay.visible:
		_fill_discard()


func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if controller == null or controller.m == null:
		return
	match event.keycode:
		KEY_ESCAPE:
			if _overlay.visible:
				_close_discard()
				get_viewport().set_input_as_handled()
		KEY_M:
			if _game_done():
				return
			if shopper >= 0:
				_on_toggle()
			else:
				browsing = not browsing
				collapsed = false
				_refresh()
			get_viewport().set_input_as_handled()


func _on_toggle() -> void:
	collapsed = not collapsed
	_hide_zoom()
	_refresh()


# ---------------------------------------------------------------- refresh

func _game_done() -> bool:
	return controller.finished or controller.m.is_over()


func _refresh() -> void:
	if controller == null or controller.m == null or _drawer == null:
		return
	var m = controller.m
	if _game_done():
		browsing = false
	_drawer.visible = not _game_done() and (shopper >= 0 or browsing)
	_tab.visible = not _game_done() and not _drawer.visible
	if _overlay.visible:
		_fill_discard()
	if not _drawer.visible:
		_hide_zoom()
		return
	_body.visible = not collapsed
	_toggle.text = "Show" if collapsed else "Hide"
	_close_browse.visible = shopper < 0
	_deck_label.text = "Market deck: %d" % m.market_deck.size()
	_discard_btn.text = "Market discard (%d)" % m.market_discard.size()
	if shopper >= 0:
		var p = m.players[shopper]
		_swatch.visible = true
		_swatch.color = UiTheme.seat_color(m.board, p.color)
		_shopper_label.text = "%s is shopping: %d coin" % [controller.player_name(shopper), p.coin]
	else:
		_swatch.visible = false
		_shopper_label.text = "(view only)"
	if collapsed:
		return
	_fill_order()
	_fill_recent()
	_fill_row()
	_fill_pile()
	_done.visible = shopper >= 0
	_feedback.text = _feedback_text
	_feedback.add_theme_color_override("font_color", COL_OK if _feedback_ok else COL_ERR)


func _fill_order() -> void:
	var m = controller.m
	_clear(_order_box)
	var in_market: bool = m.phase == Match.Phase.MARKET
	var order: Array = m.shopping_order()
	var cur: int = m.current_shopper() if in_market else -2
	var cur_pos: int = order.find(cur) if cur >= 0 else (order.size() if cur == -1 else -1)
	for k in range(order.size()):
		var i: int = order[k]
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 6)
		var tok := TextureRect.new()
		tok.custom_minimum_size = Vector2(26, 26)
		tok.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tok.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		if i == m.first_buyer:
			tok.texture = _first_buyer_tex
			tok.tooltip_text = "First Buyer: shops first this turn"
		h.add_child(tok)
		var sw := ColorRect.new()
		sw.custom_minimum_size = Vector2(14, 14)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		sw.color = UiTheme.seat_color(m.board, m.players[i].color)
		h.add_child(sw)
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 18)
		var status := ""
		if in_market and cur_pos >= 0:
			if k < cur_pos:
				status = "done"
			elif k == cur_pos:
				status = "shopping (%d coin)" % m.players[i].coin
			else:
				status = "waiting"
		l.text = "%s  %s" % [controller.player_name(i), status]
		if status == "done":
			l.add_theme_color_override("font_color", COL_MUTED)
		elif status.begins_with("shopping"):
			l.add_theme_color_override("font_color", UiTheme.ACCENT)
		h.add_child(l)
		_order_box.add_child(h)
	if not in_market:
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 16)
		l.add_theme_color_override("font_color", COL_MUTED)
		l.text = "(next market phase)"
		_order_box.add_child(l)


func _fill_recent() -> void:
	var lines := []
	for e in _turn_buys:
		lines.append(_event_text(e))
	if lines.is_empty():
		_recent_label.text = "No purchases yet this turn."
	else:
		if lines.size() > RECENT_MAX:
			lines = lines.slice(lines.size() - RECENT_MAX)
		_recent_label.text = "This turn:\n" + "\n".join(lines)


func _fill_row() -> void:
	var m = controller.m
	_clear(_row)
	_slot_cards.clear()
	var coin: int = m.players[shopper].coin if shopper >= 0 else 0
	var card_h := card_w * CARD_ASPECT
	for k in range(ROW_SIZE):
		var col := VBoxContainer.new()
		col.name = "Slot%d" % k
		col.custom_minimum_size = Vector2(card_w, 0)
		col.add_theme_constant_override("separation", 6)
		_row.add_child(col)
		if k >= m.market_row.size():
			_slot_cards.append(null)
			col.add_child(_empty_slot(Vector2(card_w, card_h)))
			var l := Label.new()
			l.text = "Empty"
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			l.add_theme_color_override("font_color", COL_MUTED)
			l.custom_minimum_size = Vector2(0, 44)
			col.add_child(l)
			continue
		var id: String = m.market_row[k]
		var cost := int(m.db.get_card(id).get("cost", 0))
		# Whether it can be bought now comes from the core (m.buy_error).
		var why: String = m.buy_error(shopper, k) if shopper >= 0 else "Not the market phase"
		var afford := why == ""
		var card = CardView.make(id, card_w)
		card.name = "Card"
		card.mouse_filter = Control.MOUSE_FILTER_STOP
		card.tooltip_text = ""
		if shopper >= 0:
			card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			if not afford:
				card.modulate = COL_DIM
		card.gui_input.connect(_on_card_input.bind(k))
		card.mouse_entered.connect(_show_zoom.bind(id, card))
		card.mouse_exited.connect(_hide_zoom)
		col.add_child(card)
		_slot_cards.append(card)
		var b := Button.new()
		b.name = "Buy"
		b.custom_minimum_size = Vector2(0, 44)
		b.clip_text = true
		b.add_theme_font_size_override("font_size", 19)
		if shopper < 0:
			b.text = "Cost %d" % cost
			b.disabled = true
		elif afford:
			b.text = "Buy: %d coin" % cost
			b.tooltip_text = "Buy %s for %d coin (goes to your hand)" % [_card_name(id), cost]
		else:
			b.text = _buy_error_text(why, cost, coin)
			b.tooltip_text = "%s (costs %d coin; %s has %d)" % [why, cost, controller.player_name(shopper), coin]
			b.disabled = true
		b.pressed.connect(_try_buy.bind(k))
		col.add_child(b)


## Short button text for a buy_error() reason.
func _buy_error_text(why: String, cost: int, coin: int) -> String:
	if why == "Not enough coin":
		return "Need %d more" % maxi(1, cost - coin)
	return why


func _empty_slot(sz: Vector2) -> Control:
	var p := PanelContainer.new()
	p.custom_minimum_size = sz
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.03)
	sb.border_color = Color(UiTheme.ACCENT, 0.35)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(10)
	p.add_theme_stylebox_override("panel", sb)
	var l := Label.new()
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 16)
	l.add_theme_color_override("font_color", COL_MUTED)
	# Rules v0.25: the market settles after every purchase, so a slot is only
	# empty here when the market deck and discard are both empty. Market
	# cards played this turn reach the market discard at clean-up, which
	# then refills the row.
	l.text = "Empty slot\n\nRefills at clean-up if market cards are played"
	p.add_child(l)
	return p


func _fill_pile() -> void:
	if _flying > 0:
		return  # updated when the flying card lands
	if shopper < 0:
		_pile_title.text = "Market cards bought go straight to the buyer's hand."
		_pile_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_pile.visible = false
		_pile_count.text = ""
		return
	_pile_title.autowrap_mode = TextServer.AUTOWRAP_OFF
	_pile.visible = true
	# Rules v0.26: bought cards go to the hand. Hands are hidden but their
	# size is public, and so is every purchase: show the shopper's last buy
	# this turn (or a card back) and the hand size.
	var p: Dictionary = controller.m.player_view(-1)["players"][shopper]
	var last := ""
	var bought := 0
	for e in _turn_buys:
		if str(e.get("type", "")) == "buy" and int(e.get("player", -1)) == shopper:
			last = str(e["card"])
			bought += 1
	_pile_title.text = "%s's hand" % p["color"]
	_pile.card_id = last
	_pile.tooltip_text = ("Last bought: %s" % _card_name(last)) if last != "" else "Bought cards go to the hand"
	var n := int(p.get("hand_size", 0))
	_pile_count.text = "%d card%s in hand\n%s" % [n, "" if n == 1 else "s",
		"bought %d this turn" % bought if bought > 0 else "Bought cards go here"]


# ---------------------------------------------------------------- buying

func _on_card_input(event: InputEvent, k: int) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_try_buy(k)
		accept_event()


## Buy row slot k for the open shopper. Unaffordable cards still go through
## controller.buy() so its error text is what the player sees.
func _try_buy(k: int) -> void:
	if shopper < 0 or controller == null:
		return
	var m = controller.m
	if k < 0 or k >= m.market_row.size():
		return
	var id: String = m.market_row[k]
	var from := Rect2()
	if k < _slot_cards.size() and _slot_cards[k] != null:
		from = _slot_cards[k].get_global_rect()
	var who := shopper
	_flying += 1
	var err: String = controller.buy(who, k)
	if err != "":
		_flying -= 1
		_set_feedback(err, false)
		_refresh()
		return
	_set_feedback("Bought %s for %d coin." % [_card_name(id), int(m.db.get_card(id).get("cost", 0))], true)
	_refresh()
	_fly(id, from)


func _fly(id: String, from: Rect2) -> void:
	var t := TextureRect.new()
	t.texture = CardView.texture_for(id)
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fly_layer.add_child(t)
	var to := _pile.get_global_rect() if _pile.is_visible_in_tree() else Rect2(from.position + Vector2(0, from.size.y), Vector2.ZERO)
	if from.size == Vector2.ZERO:
		from = Rect2(to.position - Vector2(0, 200), to.size)
	t.global_position = from.position
	t.size = from.size
	var tw := create_tween().set_parallel(true).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	_flights.append(tw)
	tw.tween_property(t, "global_position", to.position, FLY_SECONDS)
	tw.tween_property(t, "size", to.size, FLY_SECONDS)
	tw.chain().tween_callback(_on_fly_landed.bind(t))


func _on_fly_landed(t: Control) -> void:
	t.queue_free()
	_flights = _flights.filter(func(x): return x.is_valid() and x.is_running())
	_flying = maxi(_flying - 1, 0)
	if _flying == 0 and _drawer.visible and not collapsed:
		_fill_pile()
		_pile.modulate = Color(1.6, 1.5, 1.1)
		create_tween().tween_property(_pile, "modulate", Color.WHITE, 0.35)


## Drop any cards still in flight (a new shopper, or the request closed).
func _clear_flights() -> void:
	for tw in _flights:
		if tw.is_valid():
			tw.kill()
	_flights.clear()
	_flying = 0
	if _fly_layer != null:
		_clear(_fly_layer)
	if _pile != null:
		_pile.modulate = Color.WHITE


func _on_done() -> void:
	if shopper < 0:
		return
	var err: String = controller.finish_shopping(shopper)
	if err != "":
		_set_feedback(err, false)
		_refresh()


func _set_feedback(text: String, ok: bool) -> void:
	_feedback_text = text
	_feedback_ok = ok


# ---------------------------------------------------------------- discard browser

func _open_discard() -> void:
	_hide_zoom()
	_overlay.visible = true
	_fill_discard()
	_scroll.scroll_vertical = 0


func _on_dim_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
		_close_discard()


func _on_pile_hover() -> void:
	if _pile.card_id != "":
		_show_zoom(_pile.card_id, _pile)


func _close_discard() -> void:
	if _overlay != null:
		_overlay.visible = false
	_hide_zoom()


func _fill_discard() -> void:
	var m = controller.m
	_clear(_grid)
	var pile: Array = m.market_discard
	_overlay_title.text = "Market discard (%d)" % pile.size()
	var avail := maxf(size.x * 0.76 - 60.0, BROWSE_W)
	_grid.columns = maxi(1, int(avail / (BROWSE_W + 12.0)))
	if pile.is_empty():
		var l := Label.new()
		l.text = "The market discard is empty."
		l.add_theme_color_override("font_color", COL_MUTED)
		_grid.add_child(l)
		return
	for k in range(pile.size() - 1, -1, -1):
		var id: String = pile[k]
		var c = CardView.make(id, BROWSE_W)
		c.mouse_filter = Control.MOUSE_FILTER_PASS
		c.tooltip_text = ""
		c.mouse_entered.connect(_show_zoom.bind(id, c))
		c.mouse_exited.connect(_hide_zoom)
		_grid.add_child(c)


# ---------------------------------------------------------------- zoom, toast

## Show card `id` large next to `anchor` (above it if there is room, else
## beside it), kept inside the window.
func _show_zoom(id: String, anchor: Control) -> void:
	if id == "" or anchor == null or not anchor.is_visible_in_tree():
		return
	Sfx.play("ui_hover")
	_zoom.card_id = id
	_zoom.tooltip_text = ""
	var zs := Vector2(ZOOM_W, ZOOM_W * CARD_ASPECT)
	_zoom.size = zs
	var r := anchor.get_global_rect()
	# Cards in the drawer zoom above the whole drawer (keeps its header readable).
	var top := r.position.y
	if _drawer.is_ancestor_of(anchor):
		top = _drawer.get_global_rect().position.y
	var pos := Vector2(r.get_center().x - zs.x / 2.0, top - zs.y - 10.0)
	if pos.y < 8.0:
		pos = Vector2(r.end.x + 12.0, r.get_center().y - zs.y / 2.0)
		if pos.x + zs.x > size.x - 8.0:
			pos.x = r.position.x - zs.x - 12.0
	pos.x = clampf(pos.x, 8.0, maxf(8.0, size.x - zs.x - 8.0))
	pos.y = clampf(pos.y, 8.0, maxf(8.0, size.y - zs.y - 8.0))
	_zoom.global_position = pos
	_zoom.visible = true


func _hide_zoom() -> void:
	if _zoom != null:
		_zoom.visible = false


func _show_toast(events: Array) -> void:
	for e in events:
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 10)
		h.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if e["type"] == "buy":
			var c = CardView.make(str(e["card"]), 38)
			c.tooltip_text = ""
			h.add_child(c)
			var sw := ColorRect.new()
			sw.custom_minimum_size = Vector2(14, 14)
			sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			sw.color = UiTheme.seat_color(controller.m.board, controller.m.players[int(e["player"])].color)
			h.add_child(sw)
		var l := Label.new()
		l.text = _event_text(e)
		l.add_theme_font_size_override("font_size", 19)
		l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		h.add_child(l)
		_toast_box.add_child(h)
	while _toast_box.get_child_count() > TOAST_MAX:
		var old := _toast_box.get_child(0)
		_toast_box.remove_child(old)
		old.queue_free()
	_toast.visible = true
	_fit_toast()
	_toast_gen += 1
	var gen := _toast_gen
	if not is_inside_tree():
		return   # leaving the game (or a headless test): nothing to time
	await get_tree().create_timer(TOAST_SECONDS).timeout
	if gen == _toast_gen and is_instance_valid(_toast):
		_hide_toast()


func _hide_toast() -> void:
	_toast.visible = false
	_clear(_toast_box)
	_fit_toast()


## Size the toast to its lines, centred at the top of the panel. Sets the
## offsets explicitly (symmetric around the 0.5 anchors) instead of
## reset_size(): reset_size() keeps the current left edge, and with
## GROW_DIRECTION_BOTH every grow-then-shrink cycle moved the toast half its
## width further left, until it went off the screen (M5 T1 fix). The anchors
## keep it centred when the window is resized.
func _fit_toast() -> void:
	var w := _toast.get_combined_minimum_size().x
	_toast.offset_left = -w / 2.0
	_toast.offset_right = w / 2.0
	_toast.offset_top = 16
	_toast.offset_bottom = 16


# ---------------------------------------------------------------- helpers

func _event_text(e: Dictionary) -> String:
	match str(e.get("type", "")):
		"buy":
			var id := str(e["card"])
			return "%s bought %s (%d)" % [controller.player_name(int(e["player"])), _card_name(id),
				int(controller.m.db.get_card(id).get("cost", 0))]
		"market_reshuffle":
			return "%sMarket discard (%d) shuffled into a new market deck" % [
				"Clean-up: " if e.get("cleanup", false) else "", int(e.get("cards", 0))]
		"market_refill":
			var names := []
			for id in e.get("cards", []):
				names.append(_card_name(str(id)))
			return "%sMarket refills: %s" % ["Clean-up: " if e.get("cleanup", false) else "",
				", ".join(PackedStringArray(names))]
	return ""


func _card_name(id: String) -> String:
	return str(controller.m.db.get_card(id).get("name", id))


func _clear(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
