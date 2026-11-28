extends RefCounted
## Button looks shared by the U2 panels (planning, placement, choice, handoff).
## Use via: const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
##   ButtonStyle.apply(button, ButtonStyle.PRIMARY)

const PRIMARY := Color(0.55, 0.38, 0.1)     # main action (Lock in, Confirm)
const SECONDARY := Color(0.2, 0.25, 0.32)   # everything else
const DANGER := Color(0.55, 0.16, 0.13)     # destructive (Scrap)


static func box(c: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = c
	sb.set_corner_radius_all(8)
	sb.border_color = border
	sb.set_border_width_all(2)
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


static func apply(b: Button, base: Color = SECONDARY) -> void:
	var border := Color(1.0, 0.85, 0.45) if base == PRIMARY else Color(0.55, 0.6, 0.68)
	b.add_theme_stylebox_override("normal", box(base, border))
	b.add_theme_stylebox_override("hover", box(base.lightened(0.18), border.lightened(0.2)))
	b.add_theme_stylebox_override("pressed", box(base.darkened(0.2), border))
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_stylebox_override("disabled", box(Color(0.14, 0.16, 0.2), Color(0.3, 0.32, 0.36)))
	b.add_theme_color_override("font_color", Color(0.96, 0.93, 0.86))
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_disabled_color", Color(0.5, 0.52, 0.56))
