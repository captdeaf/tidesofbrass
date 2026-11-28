extends Control
## Player discard browser (rules v0.24: every discard pile is public, face
## up, and anyone may look through anyone's discard at any time).
##
## A modal window with one tab per player ("Red (7)"): the chosen player's
## whole discard pile in pile order, TOP CARD FIRST (marked "Top"), then
## down to the bottom card. Hover a card to see it large. Esc, the Close
## button or a click outside closes it.
##
## Opened by any sibling panel that has a `discard_requested(player)` signal
## (HUD player strips and end screen, the market drawer's pile); setup()
## connects them all, so no other wiring is needed. Also: open_for(i).
##
## Reads ONLY the `discard` field of player_view(viewer)["players"][j]
## (never hands, decks or deck order). The viewer is the human the UI is
## serving right now (the player planning / choosing / shopping / placing in
## hot-seat, the only human in a game against bots, else -1 = spectator).
## During playback it reads controller.playback_view (the public view from
## before the events) so a steal is not shown before it is played.
## Closes when a handoff cover goes up. Works on the end screen too.

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")

const CARD_W := 150.0
const ZOOM_W := 360.0
const SEP := 12
const COL_MUTED := Color(0.72, 0.71, 0.67)

var controller
var board_view
## Player whose pile is shown (-1 = closed).
var shown_player := -1
## The ids shown, bottom to top (exactly player_view(...)["players"][j]["discard"]).
var shown_cards: Array = []
## Which player_view the cards came from (-1 = public view), for tests.
var shown_viewer := -1
## The view used was the playback "before" view.
var shown_from_playback := false

var _box: PanelContainer
var _title: Label
var _swatch: ColorRect
var _tabs: HBoxContainer
var _hint: Label
var _scroll: ScrollContainer
var _grid: GridContainer
var _zoom: TextureRect


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	var parent := get_parent()
	if parent != null:
		for n in parent.get_children():
			if n != self and n.has_signal("discard_requested"):
				n.discard_requested.connect(open_for)
	controller.state_changed.connect(_on_state)
	controller.waiting_changed.connect(_on_waiting)


func _ready() -> void:
	if _box != null:
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	theme = UiTheme.get_theme()
	visible = false
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.gui_input.connect(_on_dim_input)
	add_child(dim)
	_box = UiTheme.panel()
	_box.name = "Box"
	_box.anchor_left = 0.1
	_box.anchor_right = 0.9
	_box.anchor_top = 0.07
	_box.anchor_bottom = 0.93
	add_child(_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	_box.add_child(v)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 12)
	v.add_child(head)
	_swatch = ColorRect.new()
	_swatch.custom_minimum_size = Vector2(22, 22)
	_swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(_swatch)
	_title = Label.new()
	_title.name = "Title"
	_title.add_theme_font_size_override("font_size", 28)
	_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)
	var close := Button.new()
	close.name = "Close"
	close.text = "Close (Esc)"
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(close_browser)
	ButtonStyle.apply(close)
	head.add_child(close)

	_tabs = HBoxContainer.new()
	_tabs.name = "Tabs"
	_tabs.add_theme_constant_override("separation", 8)
	v.add_child(_tabs)
	_hint = Label.new()
	_hint.text = "Discard piles are public: anyone may look through any player's discard at any time. Top card first, then down to the bottom of the pile. Decks and hands stay hidden."
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.add_theme_font_size_override("font_size", 17)
	_hint.add_theme_color_override("font_color", COL_MUTED)
	v.add_child(_hint)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(_scroll)
	_grid = GridContainer.new()
	_grid.name = "Grid"
	_grid.add_theme_constant_override("h_separation", SEP)
	_grid.add_theme_constant_override("v_separation", SEP)
	_scroll.add_child(_grid)

	_zoom = CardView.make("", ZOOM_W)
	_zoom.name = "Zoom"
	_zoom.visible = false
	add_child(_zoom)
	resized.connect(func(): if visible: _fill())


# ---------------------------------------------------------------- open / close

## Show player i's discard pile (or switch to it if the browser is open).
func open_for(i: int) -> void:
	if controller == null or controller.m == null:
		return
	if i < 0 or i >= controller.m.players.size():
		return
	shown_player = i
	visible = true
	_fill()
	_scroll.scroll_vertical = 0


func close_browser() -> void:
	shown_player = -1
	shown_cards = []
	visible = false
	if _zoom != null:
		_zoom.visible = false
	if _grid != null:
		_clear(_grid)
		_clear(_tabs)


func is_open() -> bool:
	return shown_player >= 0


## The human the UI serves right now (see the header), or -1.
func viewer() -> int:
	if controller == null:
		return -1
	var k: String = controller.waiting_kind
	var w: int = controller.waiting_player
	if k in ["plan", "choice", "shopping", "placement"] and controller.is_human(w):
		return w
	if controller.human_count() == 1:
		for i in range(controller.m.players.size()):
			if controller.is_human(i):
				return i
	return -1


## The view the browser reads: the playback "before" view while a turn is
## played back, else m.player_view(viewer()).
func current_view() -> Dictionary:
	var pv = controller.get("playback_view")
	if pv is Dictionary and not pv.is_empty():
		shown_from_playback = true
		shown_viewer = -1
		return pv
	shown_from_playback = false
	shown_viewer = viewer()
	return controller.m.player_view(shown_viewer)


func _on_state() -> void:
	if visible and shown_player >= 0:
		_fill()


func _on_waiting(kind: String, _i: int) -> void:
	if kind == "handoff":
		close_browser()
	elif visible and shown_player >= 0:
		_fill()


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k and k.pressed and not k.echo and k.keycode == KEY_ESCAPE and visible:
		close_browser()
		get_viewport().set_input_as_handled()


func _on_dim_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
		close_browser()


# ---------------------------------------------------------------- drawing

func _fill() -> void:
	if shown_player < 0 or controller == null:
		return
	var m = controller.m
	var view := current_view()
	var players: Array = view.get("players", [])
	if shown_player >= players.size():
		close_browser()
		return
	var p: Dictionary = players[shown_player]
	var pile: Array = p.get("discard", [])
	shown_cards = pile.duplicate()
	_swatch.color = UiTheme.seat_color(m.board, str(p.get("color", "")))
	var who: String = controller.player_name(shown_player)
	_title.text = "%s's discard pile: %d card%s" % [who, pile.size(), "" if pile.size() == 1 else "s"]

	_clear(_tabs)
	for q in players:
		var j := int(q.get("index", 0))
		var b := Button.new()
		b.name = "Tab%d" % j
		b.text = "%s (%d)" % [str(q.get("color", "?")), (q.get("discard", []) as Array).size()]
		b.tooltip_text = "Look through %s's discard pile" % controller.player_name(j)
		b.focus_mode = Control.FOCUS_NONE
		b.toggle_mode = true
		b.button_pressed = j == shown_player
		ButtonStyle.apply(b, ButtonStyle.PRIMARY if j == shown_player else ButtonStyle.SECONDARY)
		b.pressed.connect(open_for.bind(j))
		var sw := UiTheme.seat_color(m.board, str(q.get("color", "")))
		b.add_theme_color_override("font_color", sw.lerp(Color.WHITE, 0.45) if sw.get_luminance() < 0.45 else sw)
		_tabs.add_child(b)

	_clear(_grid)
	_zoom.visible = false
	var avail := maxf(size.x * 0.8 - 60.0, CARD_W)
	_grid.columns = maxi(1, int(avail / (CARD_W + SEP)))
	if pile.is_empty():
		var l := Label.new()
		l.text = "This discard pile is empty."
		l.add_theme_color_override("font_color", COL_MUTED)
		_grid.add_child(l)
		return
	for k in range(pile.size() - 1, -1, -1):
		var id: String = str(pile[k]) if pile[k] != null else ""
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 2)
		var c = CardView.make(id, CARD_W)
		c.name = "Card"
		c.mouse_filter = Control.MOUSE_FILTER_PASS
		c.tooltip_text = ""
		if id != "":
			c.mouse_entered.connect(_show_zoom.bind(id, c))
			c.mouse_exited.connect(func(): _zoom.visible = false)
		col.add_child(c)
		var cap := Label.new()
		cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cap.add_theme_font_size_override("font_size", 16)
		var pos := pile.size() - k
		if k == pile.size() - 1:
			cap.text = "Top"
			cap.add_theme_color_override("font_color", UiTheme.ACCENT)
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(0, 0, 0, 0)
			sb.border_color = UiTheme.ACCENT
			sb.set_border_width_all(3)
			sb.set_corner_radius_all(8)
			var frame := Panel.new()
			frame.name = "TopFrame"
			frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
			frame.add_theme_stylebox_override("panel", sb)
			frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			frame.offset_left = -3
			frame.offset_top = -3
			frame.offset_right = 3
			frame.offset_bottom = 3
			c.add_child(frame)
		elif k == 0:
			cap.text = "%d (bottom)" % pos
			cap.add_theme_color_override("font_color", COL_MUTED)
		else:
			cap.text = str(pos)
			cap.add_theme_color_override("font_color", COL_MUTED)
		col.add_child(cap)
		_grid.add_child(col)


## The card ids drawn in the grid, top first ("" for a face-down card).
func drawn_ids() -> Array:
	var out := []
	if _grid == null:
		return out
	for col in _grid.get_children():
		var c = col.get_node_or_null("Card")
		if c != null:
			out.append(str(c.card_id))
	return out


func _show_zoom(id: String, anchor: Control) -> void:
	if id == "" or anchor == null or not anchor.is_visible_in_tree():
		return
	_zoom.card_id = id
	_zoom.tooltip_text = ""
	var zs := Vector2(ZOOM_W, ZOOM_W * CardView.CARD_H / CardView.CARD_W)
	_zoom.size = zs
	var r := anchor.get_global_rect()
	var pos := Vector2(r.end.x + 12.0, r.get_center().y - zs.y / 2.0)
	if pos.x + zs.x > size.x - 8.0:
		pos.x = r.position.x - zs.x - 12.0
	pos.x = clampf(pos.x, 8.0, maxf(8.0, size.x - zs.x - 8.0))
	# Keep the title and player tabs readable: zoom no higher than the grid.
	var min_y := _scroll.get_global_rect().position.y if _scroll.is_inside_tree() else 8.0
	pos.y = clampf(pos.y, min_y, maxf(min_y, size.y - zs.y - 8.0))
	_zoom.global_position = pos
	_zoom.visible = true


func _clear(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()
