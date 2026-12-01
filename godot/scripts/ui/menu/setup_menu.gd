extends Control
## Main menu / game setup: players, map, seats (Human / Easy / Normal / Hard /
## Random bot; remembered for the session), options and seed.
## "Start game" builds the config for GameController.setup() and switches to
## the game scene; "Play online" opens the online lobby (online/lobby_screen.gd);
## "Settings" opens the Settings screen over the menu (settings/settings_screen.gd;
## playback speed and pause each tick live there now); "Debug viewer" opens
## the old bot-vs-bot viewer. "Tutorial" starts the guided first game
## (scripts/ui/tutorial/); on the very first launch a small box suggests it
## once (remembered in the settings file, TutorialPrefs).
## The menu is the main scene: its _ready applies the saved settings once per
## run (Settings.apply_startup(): window, UI scale, audio, playback).

const Board = preload("res://scripts/core/board.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")
const SettingsScreen = preload("res://scripts/ui/settings/settings_screen.gd")
const GameController = preload("res://scripts/ui/game/game_controller.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")
const ButtonStyle = preload("res://scripts/ui/planning/button_style.gd")

## Seat menu entries: [seat kind, label, tooltip], in menu order.
const SEAT_ITEMS := [
	["human", "Human", "A player at this screen"],
	["easy", "Easy bot", "The weakest bot"],
	["normal", "Normal bot", "The default bot"],
	["hard", "Hard bot", "The strongest bot (may think for about a second)"],
	["random", "Random bot", "Plays random cards (for testing)"],
]

const MAPS := ["blank", "map1", "map2", "map3"]
## Map preview size on a 1920x1080 canvas; smaller canvases (UI scale) shrink it.
const PREVIEW_SIZE := Vector2(620, 690)
const PREVIEW_MIN_W := 240.0

var board  # for seat sets and colours (data/board.json)
var seat_kinds: Array = ["human", "normal", "normal", "normal", "normal", "normal"]

var players_opt: OptionButton
var map_opt: OptionButton
var turn_limit_box: CheckBox
var manual_box: CheckBox
var seed_edit: LineEdit
var seats_box: VBoxContainer
var map_preview: TextureRect
var _left_panel: PanelContainer
var start_button: Button
var tutorial_button: Button
## The first-launch "try the tutorial" box (null once closed or never shown).
var offer: Control
## The Settings screen while open (null otherwise).
var settings_screen: Control


func _ready() -> void:
	if is_inside_tree():
		Settings.apply_startup(get_tree())
		Sfx.install(get_tree())   # sound pool + button click / hover hook (once per run)
	# Seat kinds of the last game started (this session), e.g. back from a game.
	var last: Array = SceneRouter.last_config.get("seats", [])
	for i in range(mini(last.size(), seat_kinds.size())):
		seat_kinds[i] = GameController.normalize_seat(last[i])
	board = Board.load_map("blank")
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = UiTheme.get_theme()
	var bg := ColorRect.new()
	bg.color = Color(0.06, 0.08, 0.12)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	# Scrolls only if the window is too small (e.g. 6 seats at 150 % UI scale).
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(scroll)
	var centre := CenterContainer.new()
	centre.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	centre.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(centre)
	var outer := HBoxContainer.new()
	outer.name = "Outer"
	outer.add_theme_constant_override("separation", 48)
	centre.add_child(outer)

	var panel := UiTheme.panel()
	_left_panel = panel
	outer.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	v.custom_minimum_size = Vector2(620, 0)
	panel.add_child(v)
	var title := Label.new()
	title.text = "Tides of Brass"
	title.add_theme_font_size_override("font_size", 56)
	title.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(title)
	var sub := Label.new()
	sub.text = "Hot-seat game setup"
	v.add_child(sub)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 20)
	v.add_child(grid)
	players_opt = OptionButton.new()
	players_opt.name = "Players"
	for n in range(2, 7):
		players_opt.add_item("%d players" % n, n)
	players_opt.item_selected.connect(func(_i): _rebuild_seats())
	_row(grid, "Players", players_opt)
	map_opt = OptionButton.new()
	map_opt.name = "Map"
	for mp in MAPS:
		map_opt.add_item(mp)
	map_opt.select(1)
	map_opt.item_selected.connect(func(_i): _update_preview())
	_row(grid, "Map", map_opt)
	turn_limit_box = CheckBox.new()
	turn_limit_box.text = "End after turn 15 (most hull wins)"
	_row(grid, "Turn limit", turn_limit_box)
	manual_box = CheckBox.new()
	manual_box.text = "Humans place their Flagships"
	manual_box.button_pressed = true
	_row(grid, "Placement", manual_box)
	seed_edit = LineEdit.new()
	seed_edit.placeholder_text = "random"
	seed_edit.custom_minimum_size = Vector2(240, 0)
	_row(grid, "Seed", seed_edit)

	var sl := Label.new()
	sl.text = "Seats"
	sl.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(sl)
	seats_box = VBoxContainer.new()
	v.add_child(seats_box)

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 16)
	v.add_child(buttons)
	start_button = Button.new()
	start_button.name = "Start"
	start_button.text = "Start game"
	start_button.custom_minimum_size = Vector2(220, 56)
	start_button.pressed.connect(_on_start)
	buttons.add_child(start_button)
	tutorial_button = Button.new()
	tutorial_button.name = "Tutorial"
	tutorial_button.text = "Tutorial"
	tutorial_button.tooltip_text = "A guided first game against a bot"
	tutorial_button.custom_minimum_size = Vector2(0, 56)
	tutorial_button.pressed.connect(_on_tutorial)
	buttons.add_child(tutorial_button)
	var online := Button.new()
	online.name = "PlayOnline"
	online.text = "Play online"
	online.tooltip_text = "Host or join a live game (lobby)"
	online.custom_minimum_size = Vector2(0, 56)
	online.pressed.connect(func(): OnlineLauncher.goto_lobby(self))
	buttons.add_child(online)
	var st := Button.new()
	st.name = "Settings"
	st.text = "Settings"
	st.tooltip_text = "Display, gameplay, audio and online settings"
	st.pressed.connect(open_settings)
	buttons.add_child(st)
	var dbg := Button.new()
	dbg.name = "DebugViewer"
	dbg.text = "Debug viewer"
	dbg.pressed.connect(func(): SceneRouter.goto_debug(get_tree()))
	buttons.add_child(dbg)
	var quit := Button.new()
	quit.text = "Quit"
	quit.pressed.connect(func(): get_tree().quit())
	buttons.add_child(quit)

	map_preview = TextureRect.new()
	map_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	map_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	map_preview.custom_minimum_size = PREVIEW_SIZE
	outer.add_child(map_preview)
	resized.connect(_fit_preview)
	_fit_preview.call_deferred()

	_rebuild_seats()
	_update_preview()
	if not TutorialPrefs.was_offered():
		TutorialPrefs.mark_offered()
		_show_offer()


## First launch: a gentle "new here?" box over the menu (shown once).
func _show_offer() -> void:
	offer = Control.new()
	offer.name = "TutorialOffer"
	offer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(offer)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.5)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	offer.add_child(dim)
	var c := CenterContainer.new()
	c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	offer.add_child(c)
	var p := UiTheme.panel()
	c.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 16)
	v.custom_minimum_size = Vector2(560, 0)
	p.add_child(v)
	var t := Label.new()
	t.text = "New to Tides of Brass?"
	t.add_theme_font_size_override("font_size", 34)
	t.add_theme_color_override("font_color", UiTheme.ACCENT)
	v.add_child(t)
	var body := Label.new()
	body.text = "The tutorial is a guided first game against a bot. Short tips show you each step. You can skip it at any time, and find it again under \"Tutorial\"."
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(body)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	v.add_child(row)
	var go := Button.new()
	go.name = "PlayTutorial"
	go.text = "Play the tutorial"
	go.custom_minimum_size = Vector2(220, 52)
	ButtonStyle.apply(go, ButtonStyle.PRIMARY)
	go.pressed.connect(_on_tutorial)
	row.add_child(go)
	var later := Button.new()
	later.name = "NotNow"
	later.text = "Not now"
	later.custom_minimum_size = Vector2(140, 52)
	ButtonStyle.apply(later)
	later.pressed.connect(close_offer)
	row.add_child(later)


func open_settings() -> Control:
	if settings_screen == null:
		settings_screen = SettingsScreen.new()
		settings_screen.closed.connect(close_settings)
		add_child(settings_screen)
	return settings_screen


func close_settings() -> void:
	if settings_screen != null:
		settings_screen.visible = false
		settings_screen.queue_free()   # deferred: may run inside its own input callback
		settings_screen = null


func close_offer() -> void:
	if offer != null:
		offer.queue_free()
		offer = null


func _on_tutorial() -> void:
	SceneRouter.goto_tutorial(get_tree())


func _row(grid: GridContainer, label: String, ctl: Control) -> void:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	grid.add_child(ctl)


func player_count() -> int:
	return players_opt.get_selected_id()


func _rebuild_seats() -> void:
	for c in seats_box.get_children():
		seats_box.remove_child(c)
		c.queue_free()
	var colors: Array = board.seats_for(player_count())
	for i in range(colors.size()):
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 12)
		var sw := ColorRect.new()
		sw.color = UiTheme.seat_color(board, colors[i])
		sw.custom_minimum_size = Vector2(28, 28)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		h.add_child(sw)
		var l := Label.new()
		l.text = colors[i]
		l.custom_minimum_size = Vector2(110, 0)
		h.add_child(l)
		var opt := OptionButton.new()
		opt.name = "Seat%d" % i
		opt.custom_minimum_size = Vector2(190, 0)
		for k in range(SEAT_ITEMS.size()):
			opt.add_item(SEAT_ITEMS[k][1], k)
			opt.set_item_tooltip(k, SEAT_ITEMS[k][2])
		opt.select(seat_index(seat_kinds[i]))
		opt.item_selected.connect(func(k): set_seat(i, SEAT_ITEMS[k][0]))
		h.add_child(opt)
		seats_box.add_child(h)


## Menu index of a seat kind (legacy "bot" -> Normal).
static func seat_index(kind) -> int:
	var k := GameController.normalize_seat(kind)
	for n in range(SEAT_ITEMS.size()):
		if SEAT_ITEMS[n][0] == k:
			return n
	return 2


func set_seat(i: int, kind: String) -> void:
	seat_kinds[i] = GameController.normalize_seat(kind)
	var opt := seats_box.find_child("Seat%d" % i, true, false) as OptionButton
	if opt != null and opt.selected != seat_index(kind):
		opt.select(seat_index(kind))


## Shrink the map preview to the room left of the setup panel (hidden when
## there is too little), so the menu fits at large UI scales.
func _fit_preview() -> void:
	if map_preview == null or _left_panel == null:
		return
	var room_w := size.x - _left_panel.get_combined_minimum_size().x - 48.0 - 40.0
	var room_h := size.y - 40.0
	var w := minf(PREVIEW_SIZE.x, minf(room_w, room_h * PREVIEW_SIZE.x / PREVIEW_SIZE.y))
	map_preview.visible = w >= PREVIEW_MIN_W
	map_preview.custom_minimum_size = Vector2(w, w * PREVIEW_SIZE.y / PREVIEW_SIZE.x).floor() 		if map_preview.visible else Vector2.ZERO


func _update_preview() -> void:
	map_preview.texture = load("res://assets/boards/board_%s.png" % MAPS[map_opt.selected])


## The config passed to GameController.setup().
func build_config() -> Dictionary:
	var n := player_count()
	var cfg := {
		"player_count": n,
		"map": MAPS[map_opt.selected],
		"turn_limit": turn_limit_box.button_pressed,
		"manual_placement": manual_box.button_pressed,
		"seats": GameController.normalize_seats(seat_kinds, n),
	}
	var s := seed_edit.text.strip_edges()
	if s.is_valid_int():
		cfg["seed"] = s.to_int()
	elif s != "":
		cfg["seed"] = s.hash()  # any text works as a seed
	return cfg


func _on_start() -> void:
	SceneRouter.goto_game(get_tree(), build_config())
