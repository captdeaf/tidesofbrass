extends PanelContainer
## Scrollable log of PUBLIC events (the controller's events_logged already
## dropped private ones; describe() also refuses any event with private_to).
## Player names in seat colours, card display names from CardDB.
## Header button collapses the log to a single line.
## Use via: const EventLog = preload("res://scripts/ui/hud/event_log.gd")

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

const MAX_LINES := 400
const FONT := 17

var m = null           # Match, read only
var collapsed := false:
	set(v):
		collapsed = v
		if _text:
			_text.visible = not v
			_toggle.text = "Show" if v else "Hide"

var _text: RichTextLabel
var _toggle: Button
var _lines: Array[String] = []


func _init() -> void:
	theme = UiTheme.get_theme()
	mouse_filter = Control.MOUSE_FILTER_STOP
	var v := VBoxContainer.new()
	add_child(v)
	var head := HBoxContainer.new()
	v.add_child(head)
	var title := Label.new()
	title.text = "Log"
	title.add_theme_font_size_override("font_size", 18)
	title.add_theme_color_override("font_color", UiTheme.ACCENT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	_toggle = Button.new()
	_toggle.text = "Hide"
	_toggle.add_theme_font_size_override("font_size", 15)
	_toggle.focus_mode = Control.FOCUS_NONE
	_toggle.pressed.connect(func(): collapsed = not collapsed)
	head.add_child(_toggle)
	_text = RichTextLabel.new()
	_text.bbcode_enabled = true
	_text.scroll_following = true
	_text.selection_enabled = false
	_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_text.custom_minimum_size = Vector2(0, 120)
	_text.add_theme_font_size_override("normal_font_size", FONT)
	_text.add_theme_font_size_override("bold_font_size", FONT)
	_text.add_theme_font_size_override("italics_font_size", FONT)
	_text.add_theme_font_size_override("bold_italics_font_size", FONT)
	_text.add_theme_color_override("default_color", UiTheme.TEXT)
	v.add_child(_text)


func add_heading(text: String) -> void:
	_push("[color=#%s][b]%s[/b][/color]" % [UiTheme.ACCENT.to_html(false), text])


func add_events(events: Array) -> void:
	for e in events:
		var line := describe(e)
		if line != "":
			_push(line)


func line_count() -> int:
	return _lines.size()


func plain_text() -> String:
	return _text.get_parsed_text()


func _push(line: String) -> void:
	_lines.append(line)
	if _lines.size() > MAX_LINES:
		_lines = _lines.slice(_lines.size() - MAX_LINES)
		_text.text = "\n".join(PackedStringArray(_lines))
	else:
		if _lines.size() > 1:
			_text.append_text("\n")
		_text.append_text(line)


## One BBCode line for a PUBLIC event ("" to skip).
func describe(e: Dictionary) -> String:
	if m == null or e.has("private_to"):
		return ""
	match e.get("type", ""):
		"reveal":
			var what := "drifts" if e.get("drift", false) or str(e.get("card", "")) == "" \
				else "plays %s" % _card(e["card"])
			return "Tick %d  %s %s" % [int(e["tick"]) + 1, _pn(e["player"]), what]
		"hit":
			if e.get("side", "") == "board":
				return "    %s boards %s (%d)" % [_pn(e["source"]), _pn(e["target"]), int(e["amount"])]
			return "    %s hits %s for %d (%s)" % [_pn(e["source"]), _pn(e["target"]), int(e["amount"]), e.get("side", "")]
		"collision":
			var names := []
			for k in e.get("players", []):
				names.append(_pn(k))
			return "    Collision%s: %s" % [" (current)" if e.get("push", false) else "",
				", ".join(PackedStringArray(names))]
		"damage":
			return "    %s takes %d, hull %d" % [_pn(e["player"]), int(e["amount"]), maxi(0, int(e["hull"]))]
		"mine_hit":
			return "    %s strikes a mine" % _pn(e["player"])
		"mine_placed":
			return "    A mine is laid"
		"steal":
			# Public (v0.26): the stolen card is revealed to everyone.
			return "    %s boards %s and takes %s" % [_pn(e["player"]), _pn(e["from"]), _card(e.get("card", "?"))]
		"needs_choice":
			return "    %s must choose (%s)" % [_pn(e["player"]), _card(e.get("card", e.get("kind", "")))]
		"swap":
			return "    %s's planned cards were swapped" % _pn(e["player"])
		"replan_slot":
			return "    %s changed orders: slot %d" % [_pn(e["player"]), int(e.get("slot", 0)) + 1]
		"scrapped":
			# Public: that a card was scrapped, never which one.
			return "    %s scrapped a card" % _pn(e["player"])
		"sink":
			return "[b]%s's Flagship sinks![/b]" % _pn(e["player"])
		"place":
			return "%s places its Flagship" % _pn(e["player"])
		"buy":
			return "%s buys %s" % [_pn(e["player"]), _card(e["card"])]
		"market_reshuffle":
			return "Market discard reshuffled into the deck (%d cards)" % int(e.get("cards", 0))
		"market_refill":
			# Rules v0.25: empty row slots refill at clean-up.
			var names := []
			for id in e.get("cards", []):
				names.append(_card(id))
			if names.is_empty():
				return ""
			return "Market refills: %s" % ", ".join(PackedStringArray(names))
		"game_over":
			var names := []
			for w in e.get("winners", []):
				names.append(_pn(w))
			return "[b]Game over%s. Winner%s: %s[/b]" % [" (turn limit)" if e.get("turn_limit", false) else "",
				"s" if names.size() > 1 else "", ", ".join(PackedStringArray(names)) if not names.is_empty() else "none"]
	return ""


func _pn(k) -> String:
	var i := int(k)
	if i < 0 or i >= m.players.size():
		return "?"
	var p = m.players[i]
	var c := UiTheme.seat_color(m.board, p.color)
	if c.get_luminance() < 0.45:
		c = c.lerp(Color.WHITE, 0.45)
	return "[color=#%s]%s[/color]" % [c.to_html(false), p.color]


func _card(id) -> String:
	var s := str(id)
	if s == "":
		return "drift"
	if not m.db.has_card(s):
		return s
	return "[i]%s[/i]" % str(m.db.get_card(s).get("name", s))
