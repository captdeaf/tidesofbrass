extends Control
## End-of-game screen: winner(s) (shared wins), every player's final hull and
## fate, turns played, and Rematch / Main menu buttons. "View board" hides the
## overlay so the final position can be inspected; "Results" brings it back.
## Reads public state only (player_view(-1)). The HUD owns the actions.
## Each player's row ends with their hand size (rules v0.26: every card a
## player owns is in the hand); hovering it lists their public known cards.
## Use via: const EndScreen = preload("res://scripts/ui/hud/end_screen.gd")

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const PipRow = preload("res://scripts/ui/hud/pip_row.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
const PlayerStrip = preload("res://scripts/ui/hud/player_strip.gd")

signal rematch_pressed
signal menu_pressed

var _dim: ColorRect
var _panel: PanelContainer
var _title: Label
var _sub: Label
var _grid: GridContainer
var _reopen: Button
var rematch_button: Button
var menu_button: Button
## CardDB for card names in the known-cards tooltip (set by the HUD).
var card_db = null


func _init() -> void:
	theme = UiTheme.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dim = ColorRect.new()
	_dim.color = Color(0, 0, 0, 0.55)
	_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	_panel = UiTheme.panel()
	_panel.custom_minimum_size = Vector2(560, 0)
	center.add_child(_panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	_panel.add_child(v)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 40)
	_title.add_theme_color_override("font_color", UiTheme.ACCENT)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(_title)
	_sub = Label.new()
	_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_sub.add_theme_font_size_override("font_size", 19)
	v.add_child(_sub)
	v.add_child(HSeparator.new())
	_grid = GridContainer.new()
	_grid.columns = 5
	_grid.add_theme_constant_override("h_separation", 18)
	_grid.add_theme_constant_override("v_separation", 6)
	v.add_child(_grid)
	v.add_child(HSeparator.new())
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 14)
	v.add_child(buttons)
	rematch_button = _button("Rematch", "Same players and settings, new seed")
	rematch_button.pressed.connect(func(): rematch_pressed.emit())
	buttons.add_child(rematch_button)
	menu_button = _button("Main menu", "")
	menu_button.pressed.connect(func(): menu_pressed.emit())
	buttons.add_child(menu_button)
	var view := _button("View board", "Hide this window to look at the final position")
	view.pressed.connect(func(): _set_open(false))
	buttons.add_child(view)

	_reopen = _button("Results", "")
	_reopen.anchor_left = 0.5
	_reopen.anchor_right = 0.5
	_reopen.anchor_top = 1.0
	_reopen.anchor_bottom = 1.0
	_reopen.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_reopen.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_reopen.offset_top = -24
	_reopen.offset_bottom = -24
	_reopen.pressed.connect(func(): _set_open(true))
	add_child(_reopen)
	visible = false


## view: m.player_view(-1). names: display name per player index.
## sunk_turn: player index -> turn it sank (from the log). by_limit: the
## game ended on the turn limit.
func show_results(view: Dictionary, names: Array, sunk_turn: Dictionary, by_limit: bool,
		colors: Array) -> void:
	var winners: Array = view.get("winners", [])
	var wn := []
	for w in winners:
		wn.append(str(view["players"][int(w)]["color"]))
	if wn.is_empty():
		_title.text = "No winner"
	elif wn.size() == 1:
		_title.text = "%s wins!" % wn[0]
	else:
		_title.text = "Shared victory"
	var turns := int(view.get("turn", 0))
	var parts := PackedStringArray()
	if wn.size() > 1:
		parts.append("Winners: " + ", ".join(PackedStringArray(wn)))
	parts.append("%d turn%s played" % [turns, "" if turns == 1 else "s"])
	if by_limit:
		parts.append("turn limit reached")
	_sub.text = "   |   ".join(parts)
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	for h in ["Player", "Hull", "", "Result", "Hand"]:
		var l := Label.new()
		l.text = h
		l.add_theme_font_size_override("font_size", 17)
		l.add_theme_color_override("font_color", Color(0.7, 0.68, 0.62))
		_grid.add_child(l)
	for p in view.get("players", []):
		var i := int(p["index"])
		var col: Color = colors[i]
		var name_l := Label.new()
		name_l.text = names[i]
		name_l.add_theme_color_override("font_color", col.lerp(Color.WHITE, 0.45) if col.get_luminance() < 0.45 else col)
		_grid.add_child(name_l)
		var pips := PipRow.new()
		pips.count = PlayerState.MAX_HULL
		pips.pip = Vector2(12, 16)
		pips.color = col
		pips.filled = int(p["hull"])
		pips.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_grid.add_child(pips)
		var hull_l := Label.new()
		hull_l.text = str(int(p["hull"]))
		_grid.add_child(hull_l)
		var res := Label.new()
		if winners.has(i) or winners.has(float(i)):
			res.text = "Winner"
			res.add_theme_color_override("font_color", UiTheme.ACCENT)
		elif not bool(p["alive"]):
			res.text = "Sunk on turn %d" % sunk_turn[i] if sunk_turn.has(i) else "Sunk"
			res.add_theme_color_override("font_color", Color(0.85, 0.45, 0.4))
		else:
			res.text = "Afloat"
		_grid.add_child(res)
		var hand_l := Label.new()
		hand_l.name = "Hand%d" % i
		hand_l.text = "%d cards" % int(p.get("hand_size", 0))
		hand_l.mouse_filter = Control.MOUSE_FILTER_STOP
		hand_l.tooltip_text = PlayerStrip.known_cards_text(p, card_db)
		_grid.add_child(hand_l)
	visible = true
	_set_open(true)
	rematch_button.grab_focus.call_deferred()


func _set_open(open: bool) -> void:
	_dim.visible = open
	_panel.get_parent().visible = open
	_reopen.visible = not open


func _button(text: String, tip: String) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.custom_minimum_size = Vector2(160, 52)
	return b
