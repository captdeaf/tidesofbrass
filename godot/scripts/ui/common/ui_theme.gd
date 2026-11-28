extends RefCounted
## Shared look for the placeholder UI. Panels may ignore it.
## Use via: const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

const FONT_SIZE := 22
const PANEL_BG := Color(0.07, 0.09, 0.13, 0.92)
const TEXT := Color(0.93, 0.9, 0.82)
const ACCENT := Color(0.85, 0.68, 0.3)

static var _theme: Theme


## A Theme with a readable default font size for a 1920x1080 canvas.
static func get_theme() -> Theme:
	if _theme == null:
		_theme = Theme.new()
		_theme.default_font_size = FONT_SIZE
		var sb := StyleBoxFlat.new()
		sb.bg_color = PANEL_BG
		sb.set_corner_radius_all(8)
		sb.set_content_margin_all(14)
		sb.border_color = Color(ACCENT, 0.6)
		sb.set_border_width_all(2)
		_theme.set_stylebox("panel", "PanelContainer", sb)
		_theme.set_color("font_color", "Label", TEXT)
	return _theme


## Seat colour from board.json ("Red" -> Color). White if unknown.
static func seat_color(board, color_name: String) -> Color:
	var hex: String = str(board.player_colors.get(color_name, "#ffffff"))
	return Color.html(hex)


static func panel() -> PanelContainer:
	var p := PanelContainer.new()
	p.theme = get_theme()
	return p
