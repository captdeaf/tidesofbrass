extends Control
## Settings screen (M5): a full-screen overlay with a centred panel, used by
## the setup menu ("Settings") and in game (HUD Menu > Settings, game_menu.gd).
## Every change is saved at once to the settings file and applied live
## (scripts/ui/common/settings.gd); there is no Apply button.
##   Display:  window mode (windowed / fullscreen / borderless fullscreen),
##             window size preset (windowed only), VSync, UI scale (75-150 %,
##             the root window's content scale factor).
##   Gameplay: playback speed, pause after each tick, show tutorial tips,
##             confirm before lock-in.
##   Audio:    Master / Music / SFX volume (0-100 %) and Mute (Master bus).
##   Online:   default host port (the lobby's port field reads the same
##             setting), "Clear saved online data" (sealed secrets and rejoin
##             records in user://net_secrets, after a confirm; disabled during
##             an online game).
##   "Reset to defaults" and "Back" (also Esc). Emits `closed`; the owner
##   frees or hides it. `setting_changed(key, value)` ("section/key") lets the
##   game forward live changes (playback bar, tutorial tips).
## Controls are named after their keys for tests: controls["audio/master"].
## Use via: const SettingsScreen = preload("res://scripts/ui/settings/settings_screen.gd")

const Settings = preload("res://scripts/ui/common/settings.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")

signal closed
signal setting_changed(key: String, value)

const SPEED_LABELS := ["1x", "2x", "Instant"]
const LABEL_W := 210
const CONTROL_W := 300

## In an online game: "Clear saved online data" is disabled.
var online_game := false

## "section/key" -> the Control showing it.
var controls: Dictionary = {}
var panel: PanelContainer
var status_label: Label
var clear_button: Button
var clear_confirm: ConfirmationDialog
var reset_button: Button
var back_button: Button
var _volume_labels: Dictionary = {}
var _built := false


func _init() -> void:
	name = "SettingsScreen"
	theme = UiTheme.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	build()


func _ready() -> void:
	build()
	refresh()


## Build the controls (once; tests outside the tree get them from _init).
func build() -> void:
	if _built:
		return
	_built = true
	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.color = Color(0.02, 0.03, 0.05, 0.78)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(centre)
	panel = UiTheme.panel()
	panel.name = "Panel"
	centre.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	panel.add_child(v)
	var title := Label.new()
	title.text = "Settings"
	title.add_theme_font_size_override("font_size", 36)
	title.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(title)

	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 40)
	v.add_child(cols)
	var left := _column(cols)
	var right := _column(cols)

	# ---- display
	var g := _section(left, "Display")
	var wm := OptionButton.new()
	for k in range(Settings.WINDOW_MODES.size()):
		wm.add_item(Settings.WINDOW_MODES[k][1], k)
	wm.tooltip_text = "Fullscreen takes over the screen; borderless fullscreen is a window the size of the screen"
	wm.item_selected.connect(func(k): change_setting("display/window_mode", Settings.WINDOW_MODES[k][0]))
	_row(g, "Window mode", wm, "display/window_mode", "WindowMode")
	var ws := OptionButton.new()
	for k in range(Settings.WINDOW_SIZES.size()):
		ws.add_item(str(Settings.WINDOW_SIZES[k]).replace("x", " x "), k)
	ws.tooltip_text = "Window size when windowed (never bigger than the screen)"
	ws.item_selected.connect(func(k): change_setting("display/window_size", Settings.WINDOW_SIZES[k]))
	_row(g, "Window size", ws, "display/window_size", "WindowSize")
	var vs := _check("On")
	vs.toggled.connect(func(on): change_setting("display/vsync", on))
	_row(g, "VSync", vs, "display/vsync", "VSync")
	var us := OptionButton.new()
	for k in range(Settings.UI_SCALES.size()):
		us.add_item("%d%%" % Settings.UI_SCALES[k], k)
	us.tooltip_text = "Size of the whole interface (and the board)"
	us.item_selected.connect(func(k): change_setting("display/ui_scale", Settings.UI_SCALES[k]))
	_row(g, "UI scale", us, "display/ui_scale", "UiScale")

	# ---- gameplay
	g = _section(left, "Gameplay")
	var sp := OptionButton.new()
	for k in range(SPEED_LABELS.size()):
		sp.add_item(SPEED_LABELS[k], k)
	sp.tooltip_text = "How fast each turn is played back (also keys 1 / 2 / 3 while it plays)"
	sp.item_selected.connect(func(k): change_setting("gameplay/playback_speed", Settings.SPEEDS[k]))
	_row(g, "Playback speed", sp, "gameplay/playback_speed", "PlaybackSpeed")
	var pt := _check("Space continues")
	pt.tooltip_text = "Wait for Continue between ticks (also P while it plays). Ignored in all-bot games."
	pt.toggled.connect(func(on): change_setting("gameplay/pause_each_tick", on))
	_row(g, "Pause each tick", pt, "gameplay/pause_each_tick", "PauseEachTick")
	var tt := _check("In the tutorial")
	tt.tooltip_text = "Show the tutorial's step cards and tips (Hide tips in the tutorial turns this off)"
	tt.toggled.connect(func(on): change_setting("gameplay/tutorial_tips", on))
	_row(g, "Tutorial tips", tt, "gameplay/tutorial_tips", "TutorialTips")
	var cl := _check("Ask first")
	cl.tooltip_text = "Ask \"Lock in these orders?\" even when all three ticks are planned"
	cl.toggled.connect(func(on): change_setting("gameplay/confirm_lock_in", on))
	_row(g, "Confirm lock-in", cl, "gameplay/confirm_lock_in", "ConfirmLockIn")

	# ---- audio
	g = _section(right, "Audio")
	for b in [["Master", "master", "MasterVolume"], ["Music", "music", "MusicVolume"], ["Sound effects", "sfx", "SfxVolume"]]:
		var key: String = "audio/" + b[1]
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 10)
		var s := HSlider.new()
		s.name = b[2]
		s.min_value = 0
		s.max_value = 100
		s.step = 5
		s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		s.value_changed.connect(func(x): change_setting(key, int(x)))
		h.add_child(s)
		var l := Label.new()
		l.custom_minimum_size = Vector2(64, 0)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		h.add_child(l)
		_volume_labels[key] = l
		_row(g, b[0], h, "", "")
		controls[key] = s
	var mu := _check("All sound off")
	mu.toggled.connect(func(on): change_setting("audio/mute", on))
	_row(g, "Mute", mu, "audio/mute", "Mute")

	# ---- online
	g = _section(right, "Online")
	var port := SpinBox.new()
	port.min_value = 1
	port.max_value = 65535
	port.step = 1
	port.rounded = true
	port.tooltip_text = "UDP port to host on (default %d); the lobby's port field starts with it" % Settings.DEFAULT_PORT
	port.value_changed.connect(func(x): change_setting("online/host_port", int(x)))
	_row(g, "Host port (UDP)", port, "online/host_port", "HostPort")
	clear_button = Button.new()
	clear_button.name = "ClearOnline"
	clear_button.text = "Clear saved online data"
	clear_button.tooltip_text = "Delete this PC's saved secrets and rejoin records of online games"
	ButtonStyle.apply(clear_button, ButtonStyle.DANGER)
	clear_button.pressed.connect(ask_clear_online_data)
	_row(g, "Saved games", clear_button, "", "")
	clear_confirm = ConfirmationDialog.new()
	clear_confirm.name = "ClearConfirm"
	clear_confirm.title = "Clear saved online data"
	clear_confirm.dialog_text = ("Delete the saved data of your online games?\n"
		+ "You won't be able to rejoin a game in progress from this PC.")
	clear_confirm.ok_button_text = "Delete"
	clear_confirm.cancel_button_text = "Keep"
	clear_confirm.theme = UiTheme.get_theme()
	clear_confirm.confirmed.connect(clear_online_data)
	add_child(clear_confirm)

	status_label = Label.new()
	status_label.name = "Status"
	status_label.add_theme_font_size_override("font_size", 18)
	status_label.add_theme_color_override("font_color", Color(0.75, 0.8, 0.86))
	v.add_child(status_label)

	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 16)
	v.add_child(foot)
	reset_button = Button.new()
	reset_button.name = "ResetDefaults"
	reset_button.text = "Reset to defaults"
	reset_button.custom_minimum_size = Vector2(0, 52)
	ButtonStyle.apply(reset_button)
	reset_button.pressed.connect(reset_to_defaults)
	foot.add_child(reset_button)
	var fill := Control.new()
	fill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	foot.add_child(fill)
	back_button = Button.new()
	back_button.name = "Back"
	back_button.text = "Back"
	back_button.custom_minimum_size = Vector2(180, 52)
	ButtonStyle.apply(back_button, ButtonStyle.PRIMARY)
	back_button.pressed.connect(close)
	foot.add_child(back_button)
	refresh()


func _column(parent: Control) -> VBoxContainer:
	var c := VBoxContainer.new()
	c.add_theme_constant_override("separation", 10)
	c.custom_minimum_size = Vector2(LABEL_W + CONTROL_W + 16, 0)
	parent.add_child(c)
	return c


func _section(col: VBoxContainer, title: String) -> GridContainer:
	var l := Label.new()
	l.text = title
	l.add_theme_font_size_override("font_size", 26)
	l.add_theme_color_override("font_color", UiTheme.ACCENT)
	col.add_child(l)
	var g := GridContainer.new()
	g.name = title
	g.columns = 2
	g.add_theme_constant_override("h_separation", 16)
	g.add_theme_constant_override("v_separation", 8)
	col.add_child(g)
	return g


func _row(g: GridContainer, label: String, ctl: Control, key: String, node_name: String) -> void:
	var l := Label.new()
	l.text = label
	l.custom_minimum_size = Vector2(LABEL_W, 0)
	g.add_child(l)
	ctl.custom_minimum_size = Vector2(CONTROL_W, ctl.custom_minimum_size.y)
	if node_name != "":
		ctl.name = node_name
	g.add_child(ctl)
	if key != "":
		controls[key] = ctl


func _check(text: String) -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	# The default unchecked box is near-invisible on the dark panel.
	c.add_theme_icon_override("checked", box_icon(true))
	c.add_theme_icon_override("unchecked", box_icon(false))
	c.add_theme_icon_override("checked_disabled", box_icon(true))
	c.add_theme_icon_override("unchecked_disabled", box_icon(false))
	return c


static var _icons := {}


## A 26 px check box: light border; checked = accent fill with a tick.
static func box_icon(on: bool) -> Texture2D:
	if _icons.has(on):
		return _icons[on]
	const N := 26
	var img := Image.create(N, N, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var border := Color(0.78, 0.8, 0.84) if not on else UiTheme.ACCENT.lightened(0.2)
	var fill := Color(0.1, 0.12, 0.16) if not on else UiTheme.ACCENT
	for y in range(N):
		for x in range(N):
			var edge := x < 2 or y < 2 or x >= N - 2 or y >= N - 2
			img.set_pixel(x, y, border if edge else fill)
	if on:
		var ink := Color(0.08, 0.06, 0.03)
		# Tick: (6,13) -> (11,18) -> (20,8), 3 px thick.
		for t in range(60):
			var a := Vector2(6, 13).lerp(Vector2(11, 18), t / 59.0)
			var b := Vector2(11, 18).lerp(Vector2(20, 8), t / 59.0)
			for p in [a, b]:
				for dy in range(-1, 2):
					for dx in range(-1, 1):
						img.set_pixel(clampi(int(p.x) + dx, 0, N - 1), clampi(int(p.y) + dy, 0, N - 1), ink)
	_icons[on] = ImageTexture.create_from_image(img)
	return _icons[on]


# ---------------------------------------------------------------- values

## Show the stored values (no signals, nothing saved).
func refresh() -> void:
	var vals := Settings.all_values()
	(controls["display/window_mode"] as OptionButton).select(
		maxi(0, _mode_index(str(vals["display/window_mode"]))))
	var wsel: int = Settings.WINDOW_SIZES.find(str(vals["display/window_size"]))
	(controls["display/window_size"] as OptionButton).select(wsel if wsel >= 0 else Settings.WINDOW_SIZES.find("1600x900"))
	(controls["display/window_size"] as OptionButton).disabled = str(vals["display/window_mode"]) != Settings.WINDOWED
	(controls["display/vsync"] as CheckBox).set_pressed_no_signal(bool(vals["display/vsync"]))
	(controls["display/ui_scale"] as OptionButton).select(_scale_index(int(vals["display/ui_scale"])))
	(controls["gameplay/playback_speed"] as OptionButton).select(maxi(0, Settings.SPEEDS.find(str(vals["gameplay/playback_speed"]))))
	for k in ["gameplay/pause_each_tick", "gameplay/tutorial_tips", "gameplay/confirm_lock_in", "audio/mute"]:
		(controls[k] as CheckBox).set_pressed_no_signal(bool(vals[k]))
	for k in ["audio/master", "audio/music", "audio/sfx"]:
		(controls[k] as HSlider).set_value_no_signal(int(vals[k]))
		_volume_labels[k].text = "%d%%" % int(vals[k])
	(controls["online/host_port"] as SpinBox).set_value_no_signal(int(vals["online/host_port"]))
	clear_button.disabled = online_game
	clear_button.tooltip_text = ("Not during an online game (its saved data is in use)" if online_game
		else "Delete this PC's saved secrets and rejoin records of online games")


func _mode_index(mode: String) -> int:
	for k in range(Settings.WINDOW_MODES.size()):
		if Settings.WINDOW_MODES[k][0] == mode:
			return k
	return 0


## Nearest preset (a hand-edited 115 shows as 110).
func _scale_index(pct: int) -> int:
	var best := 0
	for k in range(Settings.UI_SCALES.size()):
		if absi(Settings.UI_SCALES[k] - pct) < absi(Settings.UI_SCALES[best] - pct):
			best = k
	return best


## Save one setting, apply it, tell the owner.
func change_setting(key: String, value) -> void:
	var p := key.split("/")
	Settings.set_value(p[0], p[1], value)
	value = Settings.get_value(p[0], p[1])
	status_label.text = ""
	match p[0]:
		"display":
			if is_inside_tree():
				Settings.apply_display(get_tree().root)
			(controls["display/window_size"] as OptionButton).disabled = \
				str(Settings.get_value("display", "window_mode")) != Settings.WINDOWED
		"audio":
			Settings.apply_audio()
			if _volume_labels.has(key):
				_volume_labels[key].text = "%d%%" % int(value)
		"gameplay":
			var pp = load("res://scripts/ui/playback/playback_player.gd")
			if key == "gameplay/playback_speed":
				pp.speed = Settings.playback_speed()
			elif key == "gameplay/pause_each_tick":
				pp.step_mode = bool(value)
	setting_changed.emit(key, value)


func reset_to_defaults() -> void:
	Settings.reset_to_defaults()
	if is_inside_tree():
		Settings.apply_display(get_tree().root)
	Settings.apply_audio()
	Settings.apply_gameplay()
	refresh()
	status_label.text = "Settings reset to their defaults."
	for s in Settings.RESETTABLE:
		for k in Settings.RESETTABLE[s]:
			setting_changed.emit("%s/%s" % [s, k], Settings.get_value(s, k))


func ask_clear_online_data() -> void:
	if online_game:
		return
	if is_inside_tree():
		clear_confirm.popup_centered()
	else:
		clear_online_data()


## Confirmed: remove the stored secrets and rejoin records.
func clear_online_data() -> void:
	if online_game:
		return
	var n := SecretStore.clear_all()
	status_label.text = "Saved online data cleared (%d file%s)." % [n, "" if n == 1 else "s"] if n > 0 \
		else "There was no saved online data."


func close() -> void:
	closed.emit()


func _unhandled_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	var k := event as InputEventKey
	if k == null:
		return
	if k.pressed and not k.echo and k.keycode == KEY_ESCAPE:
		close()
	# While open, keys never reach the game behind (playback, camera).
	get_viewport().set_input_as_handled()
