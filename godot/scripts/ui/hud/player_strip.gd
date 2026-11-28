extends PanelContainer
## One player's row in the HUD: seat colour, name, seat kind ("Human",
## "Hard bot"...), "Thinking..." (animated) while its bot thinks, hull track,
## coin and card counts, status chips, First Buyer token, what the player is
## doing now, and which tick slots hold a card. "Discard N" is a button:
## discard piles are public (rules v0.24), so clicking it emits
## discard_pressed(index) and the HUD opens that player's pile.
## Fed only PUBLIC data: one entry of m.player_view(-1)["players"] plus a few
## flags the HUD works out from the controller (see update_from()).
## Use via: const PlayerStrip = preload("res://scripts/ui/hud/player_strip.gd")

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const PipRow = preload("res://scripts/ui/hud/pip_row.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")

const SMALL := 16
const NORMAL := 19

signal discard_pressed(index: int)

var seat_color := Color.WHITE
## This strip's player index (set by the HUD).
var index := -1

var _style: StyleBoxFlat
var _name: Label
var _kind: Label
var _activity: Label
var _first_buyer: Label
var _hull: PipRow
var _hull_num: Label
var _slots_box: HBoxContainer
var _slots: PipRow
var _counts: Label
var _discard: Button
var _chips: HFlowContainer
var _think_base := ""
## Readable for tests and screenshots.
var thinking := false


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style = StyleBoxFlat.new()
	_style.bg_color = Color(0.07, 0.09, 0.13, 0.9)
	_style.set_corner_radius_all(6)
	_style.content_margin_left = 12
	_style.content_margin_right = 8
	_style.content_margin_top = 5
	_style.content_margin_bottom = 5
	_style.border_width_left = 6
	add_theme_stylebox_override("panel", _style)

	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	add_child(v)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 8)
	v.add_child(row1)
	_name = _label(NORMAL)
	row1.add_child(_name)
	_kind = _label(SMALL, Color(0.75, 0.73, 0.67))
	row1.add_child(_kind)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row1.add_child(spacer)
	_activity = _chip_label("", UiTheme.ACCENT, Color(0.08, 0.06, 0.02))
	row1.add_child(_activity.get_parent())
	_first_buyer = _chip_label("First Buyer", Color(0.93, 0.9, 0.82), Color(0.1, 0.1, 0.1))
	_first_buyer.tooltip_text = "First Buyer: shops first in this turn's market"
	row1.add_child(_first_buyer.get_parent())

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	v.add_child(row2)
	_hull = PipRow.new()
	_hull.count = PlayerState.MAX_HULL
	_hull.pip = Vector2(13, 16)
	_hull.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_hull.tooltip_text = "Hull"
	row2.add_child(_hull)
	_hull_num = _label(NORMAL)
	_hull_num.custom_minimum_size = Vector2(26, 0)
	row2.add_child(_hull_num)
	var spacer2 := Control.new()
	spacer2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row2.add_child(spacer2)
	_slots_box = HBoxContainer.new()
	_slots_box.add_theme_constant_override("separation", 4)
	_slots_box.tooltip_text = "Tick slots holding a face-down card"
	row2.add_child(_slots_box)
	var sl := _label(SMALL, Color(0.75, 0.73, 0.67))
	sl.text = "Plan"
	_slots_box.add_child(sl)
	_slots = PipRow.new()
	_slots.count = 3
	_slots.pip = Vector2(11, 15)
	_slots.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slots_box.add_child(_slots)

	_chips = HFlowContainer.new()
	_chips.add_theme_constant_override("h_separation", 6)
	_chips.add_theme_constant_override("v_separation", 2)
	v.add_child(_chips)
	_counts = _label(SMALL, Color(0.85, 0.83, 0.77))
	_chips.add_child(_counts)
	_discard = Button.new()
	_discard.name = "DiscardButton"
	_discard.flat = true
	_discard.focus_mode = Control.FOCUS_NONE
	_discard.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_discard.add_theme_font_size_override("font_size", SMALL)
	_discard.add_theme_color_override("font_color", Color(0.95, 0.85, 0.55))
	_discard.add_theme_color_override("font_hover_color", Color(1.0, 0.95, 0.75))
	_discard.add_theme_constant_override("h_separation", 0)
	var db := StyleBoxFlat.new()
	db.bg_color = Color(1, 1, 1, 0.06)
	db.border_color = Color(0.85, 0.68, 0.3, 0.55)
	db.border_width_bottom = 1
	db.set_corner_radius_all(3)
	db.content_margin_left = 5
	db.content_margin_right = 5
	db.content_margin_top = 0
	db.content_margin_bottom = 0
	_discard.add_theme_stylebox_override("normal", db)
	var dh := db.duplicate()
	dh.bg_color = Color(1, 1, 1, 0.16)
	_discard.add_theme_stylebox_override("hover", dh)
	_discard.add_theme_stylebox_override("pressed", dh)
	_discard.pressed.connect(func(): discard_pressed.emit(index))
	_chips.add_child(_discard)


## p: one entry of player_view(-1)["players"].
## info: {name, human: bool, kind: String ("Hard bot"; default Human / Bot),
##        thinking: bool, activity: String, active: bool, first_buyer: bool,
##        slots: Array of 3 bools or null (field missing / not shown)}
func update_from(p: Dictionary, info: Dictionary) -> void:
	var alive := bool(p.get("alive", true))
	var hull := int(p.get("hull", 0))
	_style.border_color = seat_color
	if info.get("active", false):
		_style.border_width_top = 2
		_style.border_width_right = 2
		_style.border_width_bottom = 2
		_style.border_color = seat_color.lerp(Color.WHITE, 0.35)
		_style.bg_color = Color(0.13, 0.15, 0.2, 0.95)
	else:
		_style.border_width_top = 0
		_style.border_width_right = 0
		_style.border_width_bottom = 0
		_style.bg_color = Color(0.07, 0.09, 0.13, 0.9)
	_name.text = str(p.get("color", "?"))
	_name.add_theme_color_override("font_color", _readable(seat_color))
	_kind.text = str(info.get("kind", "Human" if info.get("human", false) else "Bot"))
	var act: String = info.get("activity", "")
	thinking = bool(info.get("thinking", false))
	if thinking and act == "":
		act = "Thinking"
	_think_base = act if thinking else ""
	set_process(thinking)
	_activity.text = act + (_dots() if thinking else "")
	_activity.tooltip_text = "This bot is choosing its move" if thinking else ""
	_activity.get_parent().visible = act != ""
	_first_buyer.get_parent().visible = info.get("first_buyer", false)

	_hull.color = seat_color
	_hull.filled = hull
	_hull_num.text = str(hull)
	_hull.tooltip_text = "Hull %d / %d" % [hull, PlayerState.MAX_HULL]

	var slots = info.get("slots", null)
	_slots_box.visible = alive and slots is Array
	if slots is Array:
		_slots.color = seat_color
		_slots.mask = slots

	_counts.text = "Coin %d   Hand %d   Deck %d" % [int(p.get("coin", 0)),
		int(p.get("hand_size", 0)), int(p.get("deck_size", 0))]
	var nd := int(p.get("discard_size", 0))
	_discard.text = "Discard %d" % nd
	_discard.tooltip_text = "Look through %s's discard pile (public, face up)" % str(p.get("color", "?"))
	for c in _chips.get_children():
		if c != _counts and c != _discard:
			_chips.remove_child(c)
			c.queue_free()
	for chip in status_chips(p):
		_chips.add_child(_chip(chip[0], chip[1], chip[2], chip[3]))
	modulate = Color(1, 1, 1, 1) if alive else Color(1, 1, 1, 0.6)


func _process(_delta: float) -> void:
	if thinking:
		_activity.text = _think_base + _dots()


## Animated "." / ".." / "..." (fixed width so the chip doesn't jump).
static func _dots() -> String:
	var n := int(Time.get_ticks_msec() / 350) % 4
	return ".".repeat(n) + " ".repeat(3 - n)


## [text, bg, fg, tooltip] for each public status of a player-view entry.
static func status_chips(p: Dictionary) -> Array:
	var out := []
	if not bool(p.get("alive", true)):
		out.append(["SUNK", Color(0.55, 0.1, 0.1), Color.WHITE, "This Flagship has sunk"])
		return out
	var st: Dictionary = p.get("status", {})
	if st.get("slowed", false):
		out.append(["Slowed", Color(0.45, 0.47, 0.52), Color.WHITE,
			"Chain Shot: later maneuvers this turn are Straight 1"])
	var ev: Array = st.get("evade", [])
	if not ev.is_empty():
		var parts := []
		for x in ev:
			parts.append("-%d" % int(x))
		out.append(["Evade " + "/".join(PackedStringArray(parts)), Color(0.3, 0.45, 0.6), Color.WHITE,
			"Evade / Smoke: each attack deals less damage (per tick: %s)" % ", ".join(PackedStringArray(parts))])
	if int(st.get("head_of_steam", 0)) > 0:
		out.append(["Steam +%d" % int(st["head_of_steam"]), Color(0.75, 0.45, 0.15), Color.WHITE,
			"Head of Steam: the next card played this turn moves %d extra hex" % int(st["head_of_steam"])])
	return out


func _label(fs: int, col = null) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", fs)
	if col != null:
		l.add_theme_color_override("font_color", col)
	return l


## A chip whose Label is returned (its parent PanelContainer is the chip).
func _chip_label(text: String, bg: Color, fg: Color) -> Label:
	var c := _chip(text, bg, fg, "")
	return c.get_child(0)


func _chip(text: String, bg: Color, fg: Color, tip: String) -> PanelContainer:
	var pc := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 0
	sb.content_margin_bottom = 0
	pc.add_theme_stylebox_override("panel", sb)
	pc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pc.tooltip_text = tip
	pc.mouse_filter = Control.MOUSE_FILTER_PASS
	var l := _label(SMALL, fg)
	l.text = text
	pc.add_child(l)
	return pc


## Seat colours like dark purple are hard to read on the dark panel.
static func _readable(c: Color) -> Color:
	return c.lerp(Color.WHITE, 0.45) if c.get_luminance() < 0.45 else c
