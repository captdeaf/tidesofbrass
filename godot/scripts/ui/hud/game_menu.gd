extends CanvasLayer
## In-game menu (M5): what the HUD's Menu button opens. A CanvasLayer above
## the game UI (and the handoff cover) holding a small panel - Resume,
## Settings, Leave game - and, on Settings, the shared Settings screen
## (settings/settings_screen.gd) in its place. The game keeps running and
## keeps its state underneath: nothing here touches the controller or the
## match; the HUD owns "Leave game" (leave_pressed).
## Esc closes the settings screen, then the menu. While open, keys don't
## reach the game behind (playback Space / Enter, camera WASD).
## Use via: const GameMenu = preload("res://scripts/ui/hud/game_menu.gd")

const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const SettingsScreen = preload("res://scripts/ui/settings/settings_screen.gd")

signal leave_pressed
signal setting_changed(key: String, value)

const LAYER := 20

var root: Control
var menu_panel: Control
var resume_button: Button
var settings_button: Button
var leave_button: Button
var settings: Control = null
## In an online game (Settings can't clear the online data then).
var online_game := false


func _init() -> void:
	name = "GameMenu"
	layer = LAYER
	visible = false
	root = Control.new()
	root.name = "Root"
	root.theme = UiTheme.get_theme()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	menu_panel = Control.new()
	menu_panel.name = "Menu"
	menu_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(menu_panel)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		var mb := e as InputEventMouseButton
		if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			close())
	menu_panel.add_child(dim)
	var c := CenterContainer.new()
	c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	menu_panel.add_child(c)
	var p := UiTheme.panel()
	p.name = "Panel"
	c.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	v.custom_minimum_size = Vector2(320, 0)
	p.add_child(v)
	var t := Label.new()
	t.text = "Menu"
	t.add_theme_font_size_override("font_size", 34)
	t.add_theme_color_override("font_color", UiTheme.ACCENT)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(t)
	resume_button = _button(v, "Resume", "Resume", ButtonStyle.PRIMARY, close)
	settings_button = _button(v, "Settings", "Settings", ButtonStyle.SECONDARY, open_settings)
	leave_button = _button(v, "Leave", "Leave game", ButtonStyle.DANGER, func(): leave_pressed.emit())


func _button(v: VBoxContainer, node_name: String, text: String, style: Color, cb: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.custom_minimum_size = Vector2(0, 52)
	ButtonStyle.apply(b, style)
	b.pressed.connect(cb)
	v.add_child(b)
	return b


func is_open() -> bool:
	return visible


func open() -> void:
	close_settings()
	visible = true


func close() -> void:
	close_settings()
	visible = false


func open_settings() -> void:
	visible = true
	if settings == null:
		settings = SettingsScreen.new()
		settings.online_game = online_game
		settings.closed.connect(close_settings)
		settings.setting_changed.connect(func(k, val): setting_changed.emit(k, val))
		root.add_child(settings)
	settings.refresh()
	settings.visible = true
	menu_panel.visible = false


## Back from Settings to the menu panel.
func close_settings() -> void:
	if settings != null:
		settings.visible = false
		settings.queue_free()   # deferred: this may run inside its own input callback
		settings = null
	menu_panel.visible = true


func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	var k := event as InputEventKey
	if k == null:
		return
	if k.pressed and not k.echo and k.keycode == KEY_ESCAPE:
		if settings != null:
			close_settings()
		else:
			close()
	get_viewport().set_input_as_handled()
