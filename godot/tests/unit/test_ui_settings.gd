extends "res://tests/test_case.gd"
## Settings (godot-ui, M5): the one settings store (scripts/ui/common/settings.gd),
## the Settings screen (scripts/ui/settings/settings_screen.gd) and the
## in-game menu (scripts/ui/hud/game_menu.gd). Every test uses its own scratch
## files (Settings.path, SecretStore.base_dir) and restores the statics.
## The on-screen checks (1280x720, 150 % UI scale) are in test_ui_layout.gd.

const Settings = preload("res://scripts/ui/common/settings.gd")
const SettingsScreen = preload("res://scripts/ui/settings/settings_screen.gd")
const PlaybackPlayer = preload("res://scripts/ui/playback/playback_player.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")
const GameController = preload("res://scripts/ui/game/game_controller.gd")
const EnetTransport = preload("res://scripts/net/enet_transport.gd")

const FILE := "user://test_ui_settings.cfg"
const LEGACY_TUT := "user://test_ui_settings_legacy_tutorial.cfg"
const LEGACY_NET := "user://test_ui_settings_legacy_online.cfg"
const SECRETS := "user://test_ui_settings_secrets"

var _saved := {}


func _begin() -> void:
	_saved = {"path": Settings.path, "legacy": Settings.legacy_files, "mig": Settings.migrate_in_scripts,
		"speed": PlaybackPlayer.speed, "step": PlaybackPlayer.step_mode, "secrets": SecretStore.base_dir}
	Settings.path = FILE
	_rm(FILE)


func _end() -> void:
	_rm(FILE)
	Settings.path = _saved["path"]
	Settings.legacy_files = _saved["legacy"]
	Settings.migrate_in_scripts = _saved["mig"]
	PlaybackPlayer.speed = _saved["speed"]
	PlaybackPlayer.step_mode = _saved["step"]
	SecretStore.base_dir = _saved["secrets"]
	Settings.apply_audio()   # back to the defaults of a scratch-free file


func _rm(p: String) -> void:
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)


func _raw(section: String, key: String):
	var cf := ConfigFile.new()
	cf.load(FILE)
	return cf.get_value(section, key, null)


## Move a slider / spin box as a drag or typing would (Range only emits
## value_changed inside the tree).
func _set_range(r: Range, v: float) -> void:
	r.set_value_no_signal(v)
	r.value_changed.emit(r.value)


func _opt_index(opt: OptionButton, text: String) -> int:
	for k in range(opt.item_count):
		if opt.get_item_text(k) == text:
			return k
	return -1


# ---------------------------------------------------------------- store

func test_ui_settings_defaults() -> bool:
	_begin()
	var all := Settings.all_values()
	for s in Settings.DEFAULTS:
		for k in Settings.DEFAULTS[s]:
			check_eq(all["%s/%s" % [s, k]], Settings.DEFAULTS[s][k], "default %s/%s" % [s, k])
	check(not FileAccess.file_exists(FILE), "reading never creates the file")
	check_eq(Settings.ui_scale(), 1.0, "UI scale 100 %")
	check_eq(Settings.playback_speed(), PlaybackPlayer.Speed.NORMAL, "1x")
	check_eq(Settings.pause_each_tick(), false, "no pause each tick (as before)")
	check_eq(Settings.tutorial_tips(), true, "tutorial tips shown")
	check_eq(Settings.confirm_lock_in(), false, "no extra lock-in confirm")
	check_eq(Settings.host_port(), EnetTransport.DEFAULT_PORT, "default port = the transport's")
	check_eq(Settings.DEFAULT_PORT, OnlineLauncher.DEFAULT_PORT, "one default port")
	check_eq(str(Settings.get_value("display", "window_mode")), Settings.WINDOWED, "windowed")
	check_eq(str(Settings.get_value("display", "window_size")), "1600x900", "project's window size")
	# The screen shows the defaults.
	var sc = SettingsScreen.new()
	check_eq((sc.controls["display/ui_scale"] as OptionButton).get_item_text(sc.controls["display/ui_scale"].selected), "100%", "screen: 100 %")
	check_eq((sc.controls["audio/master"] as HSlider).value, 100.0, "screen: master 100")
	check_eq((sc.controls["online/host_port"] as SpinBox).value, float(EnetTransport.DEFAULT_PORT), "screen: port")
	check((sc.controls["display/window_size"] as OptionButton).disabled == false, "size enabled when windowed")
	sc.free()
	_end()
	return true


func test_ui_settings_round_trip_through_the_file() -> bool:
	_begin()
	Settings.set_value("display", "window_mode", Settings.BORDERLESS)
	Settings.set_value("display", "ui_scale", 125)
	Settings.set_value("display", "vsync", false)
	Settings.set_value("audio", "music", 35)
	Settings.set_value("audio", "mute", true)
	Settings.set_playback_speed(PlaybackPlayer.Speed.INSTANT)
	Settings.set_value("gameplay", "pause_each_tick", true)
	Settings.set_value("online", "host_port", 40001)
	OnlineLauncher.save_setting("last_address", "10.0.0.5:40001")
	TutorialPrefs.mark_offered()
	# In the file as plain values...
	check_eq(_raw("display", "window_mode"), "borderless", "file: window mode")
	check_eq(_raw("display", "ui_scale"), 125, "file: ui scale")
	check_eq(_raw("audio", "music"), 35, "file: music")
	check_eq(_raw("gameplay", "playback_speed"), "instant", "file: speed by name")
	check_eq(_raw("online", "host_port"), 40001, "file: port")
	check_eq(_raw("online", "last_address"), "10.0.0.5:40001", "file: address (OnlineLauncher wrapper)")
	check_eq(_raw("tutorial", "offered"), true, "file: tutorial offered (TutorialPrefs wrapper)")
	# ...and back through every reader.
	check_eq(Settings.ui_scale(), 1.25, "ui scale back")
	check_eq(Settings.get_value("display", "vsync"), false, "vsync back")
	check_eq(Settings.playback_speed(), PlaybackPlayer.Speed.INSTANT, "speed back")
	check_eq(int(OnlineLauncher.load_setting("host_port", 1)), 40001, "lobby reads the same port")
	check_eq(str(OnlineLauncher.load_setting("last_address", "")), "10.0.0.5:40001", "lobby address")
	check(TutorialPrefs.was_offered(), "tutorial flag back")
	# A new screen shows the stored values.
	var sc = SettingsScreen.new()
	check_eq(sc.controls["display/window_mode"].get_item_text(sc.controls["display/window_mode"].selected),
		"Borderless fullscreen", "screen: mode")
	check(sc.controls["display/window_size"].disabled, "size disabled when not windowed")
	check_eq(sc.controls["display/ui_scale"].get_item_text(sc.controls["display/ui_scale"].selected), "125%", "screen: scale")
	check_eq(sc.controls["audio/music"].value, 35.0, "screen: music")
	check(sc.controls["audio/mute"].button_pressed, "screen: mute")
	check(sc.controls["gameplay/pause_each_tick"].button_pressed, "screen: pause each tick")
	check_eq(sc.controls["online/host_port"].value, 40001.0, "screen: port")
	# Changing a control writes the file.
	var us: OptionButton = sc.controls["display/ui_scale"]
	us.select(_opt_index(us, "150%"))
	us.item_selected.emit(us.selected)
	check_eq(_raw("display", "ui_scale"), 150, "control -> file")
	_set_range(sc.controls["online/host_port"], 41000)
	check_eq(_raw("online", "host_port"), 41000, "port control -> file")
	sc.controls["gameplay/confirm_lock_in"].button_pressed = true
	check_eq(_raw("gameplay", "confirm_lock_in"), true, "confirm lock-in -> file")
	sc.free()
	# Junk in the file falls back to defaults / ranges.
	var cf := ConfigFile.new()
	cf.load(FILE)
	cf.set_value("display", "ui_scale", 900)
	cf.set_value("display", "window_mode", "huge")
	cf.set_value("audio", "sfx", -5)
	cf.set_value("online", "host_port", 99999)
	cf.save(FILE)
	check_eq(Settings.get_value("display", "ui_scale"), Settings.MAX_UI_SCALE, "scale clamped")
	check_eq(Settings.get_value("display", "window_mode"), Settings.WINDOWED, "bad mode -> default")
	check_eq(Settings.get_value("audio", "sfx"), 0, "volume clamped")
	check_eq(Settings.get_value("online", "host_port"), Settings.DEFAULT_PORT, "bad port -> default")
	_end()
	return true


func test_ui_settings_reset_keeps_memory() -> bool:
	_begin()
	Settings.set_value("display", "ui_scale", 75)
	Settings.set_value("audio", "master", 10)
	Settings.set_value("gameplay", "tutorial_tips", false)
	Settings.set_value("online", "host_port", 40002)
	Settings.set_value("online", "last_address", "host.example:1")
	TutorialPrefs.mark_finished()
	var sc = SettingsScreen.new()
	sc.reset_to_defaults()
	for s in Settings.RESETTABLE:
		for k in Settings.RESETTABLE[s]:
			check_eq(Settings.get_value(s, k), Settings.DEFAULTS[s][k], "reset %s/%s" % [s, k])
	check_eq(Settings.get_value("online", "last_address"), "host.example:1", "last address kept")
	check(TutorialPrefs.get_flag("finished"), "tutorial finished kept")
	check_eq(sc.controls["audio/master"].value, 100.0, "screen shows the reset values")
	sc.free()
	_end()
	return true


## The old files (tutorial.cfg, online_settings.cfg) move into the new one.
func test_ui_settings_migrates_old_files() -> bool:
	_begin()
	var t := ConfigFile.new()
	t.set_value("tutorial", "offered", true)
	t.set_value("tutorial", "finished", true)
	t.save(LEGACY_TUT)
	var o := ConfigFile.new()
	o.set_value("online", "host_port", 40555)
	o.set_value("online", "last_address", "192.168.1.20:40555")
	o.save(LEGACY_NET)
	Settings.legacy_files = [[LEGACY_TUT, "tutorial"], [LEGACY_NET, "online"]]
	Settings.migrate_in_scripts = true
	check(TutorialPrefs.was_offered(), "tutorial offered migrated")
	check(TutorialPrefs.get_flag("finished"), "tutorial finished migrated")
	check_eq(Settings.host_port(), 40555, "port migrated")
	check_eq(str(OnlineLauncher.load_setting("last_address", "")), "192.168.1.20:40555", "address migrated")
	check(FileAccess.file_exists(FILE), "new file written")
	check(not FileAccess.file_exists(LEGACY_TUT) and not FileAccess.file_exists(LEGACY_NET), "old files removed")
	_rm(LEGACY_TUT)
	_rm(LEGACY_NET)
	_end()
	return true


# ---------------------------------------------------------------- apply

func test_ui_settings_volume_sets_bus_db() -> bool:
	_begin()
	for b in ["Master", "Music", "SFX"]:
		check(AudioServer.get_bus_index(b) >= 0, "bus %s exists" % b)
	check_eq(AudioServer.get_bus_send(AudioServer.get_bus_index("Music")), &"Master", "Music -> Master")
	check_eq(AudioServer.get_bus_send(AudioServer.get_bus_index("SFX")), &"Master", "SFX -> Master")
	var sc = SettingsScreen.new()
	_set_range(sc.controls["audio/master"], 50)
	check(absf(AudioServer.get_bus_volume_db(AudioServer.get_bus_index("Master")) - linear_to_db(0.5)) < 0.01,
		"master 50 percent = %.2f dB" % linear_to_db(0.5))
	_set_range(sc.controls["audio/music"], 0)
	check_eq(AudioServer.get_bus_volume_db(AudioServer.get_bus_index("Music")), Settings.MUTE_DB, "music 0 % = -80 dB")
	_set_range(sc.controls["audio/sfx"], 100)
	check_eq(AudioServer.get_bus_volume_db(AudioServer.get_bus_index("SFX")), 0.0, "sfx 100 % = 0 dB")
	check(not AudioServer.is_bus_mute(AudioServer.get_bus_index("Master")), "not muted")
	sc.controls["audio/mute"].button_pressed = true
	check(AudioServer.is_bus_mute(AudioServer.get_bus_index("Master")), "mute mutes Master")
	sc.controls["audio/mute"].button_pressed = false
	check(not AudioServer.is_bus_mute(AudioServer.get_bus_index("Master")), "unmuted")
	# Startup-style apply from the file.
	Settings.set_value("audio", "sfx", 25)
	Settings.apply_audio()
	check(absf(AudioServer.get_bus_volume_db(AudioServer.get_bus_index("SFX")) - linear_to_db(0.25)) < 0.01, "apply_audio from file")
	sc.free()
	_end()
	check_eq(AudioServer.get_bus_volume_db(AudioServer.get_bus_index("Master")), 0.0, "restored")
	return true


func test_ui_settings_playback_speed_reaches_player() -> bool:
	_begin()
	PlaybackPlayer.speed = PlaybackPlayer.Speed.NORMAL
	PlaybackPlayer.step_mode = false
	var sc = SettingsScreen.new()
	var sp: OptionButton = sc.controls["gameplay/playback_speed"]
	sp.select(_opt_index(sp, "2x"))
	sp.item_selected.emit(sp.selected)
	check_eq(PlaybackPlayer.speed, PlaybackPlayer.Speed.FAST, "screen -> PlaybackPlayer.speed")
	check_eq(_raw("gameplay", "playback_speed"), "fast", "saved")
	sc.controls["gameplay/pause_each_tick"].button_pressed = true
	check_eq(PlaybackPlayer.step_mode, true, "screen -> step_mode")
	sc.free()
	# The playback bar writes back to the same store.
	var pb = PlaybackPlayer.new()
	pb.set_speed(PlaybackPlayer.Speed.INSTANT)
	check_eq(Settings.playback_speed(), PlaybackPlayer.Speed.INSTANT, "bar -> settings")
	pb._on_step_toggled(false)
	check_eq(Settings.pause_each_tick(), false, "bar step toggle -> settings")
	pb.free()
	# Startup apply sets the live copies from the file.
	Settings.set_playback_speed(PlaybackPlayer.Speed.FAST)
	Settings.set_value("gameplay", "pause_each_tick", true)
	PlaybackPlayer.speed = PlaybackPlayer.Speed.NORMAL
	PlaybackPlayer.step_mode = false
	Settings.apply_gameplay()
	check_eq(PlaybackPlayer.speed, PlaybackPlayer.Speed.FAST, "apply_gameplay speed")
	check_eq(PlaybackPlayer.step_mode, true, "apply_gameplay step")
	_end()
	return true


func test_ui_settings_ui_scale_sets_content_scale() -> bool:
	_begin()
	var w := Window.new()
	Settings.set_value("display", "ui_scale", 150)
	Settings.apply_display(w)
	check_eq(w.content_scale_factor, 1.5, "150 % -> content scale 1.5")
	Settings.set_value("display", "ui_scale", 75)
	Settings.apply_ui_scale(w)
	check_eq(w.content_scale_factor, 0.75, "75 %")
	w.free()
	check(Settings.is_script_run(), "test runs count as script runs")
	var before_scale := 1.0
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		before_scale = tree.root.content_scale_factor
	Settings.apply_startup(tree)   # never in a script run
	check(tree == null or tree.root.content_scale_factor == before_scale, "startup apply skipped in tests")
	_end()
	return true


func test_ui_settings_clear_online_data() -> bool:
	_begin()
	SecretStore.base_dir = SECRETS
	DirAccess.make_dir_recursive_absolute(SECRETS)
	for f in ["abc_seat0.json", "abc_seat1.json", "rejoin.json"]:
		var fa := FileAccess.open(SECRETS + "/" + f, FileAccess.WRITE)
		fa.store_string("{}")
		fa.close()
	check_eq(SecretStore.file_count(), 3, "three files stored")
	# Not during an online game.
	var busy = SettingsScreen.new()
	busy.online_game = true
	busy.refresh()
	check(busy.clear_button.disabled, "button disabled in an online game")
	busy.clear_online_data()
	check_eq(SecretStore.file_count(), 3, "nothing removed in an online game")
	busy.free()
	var sc = SettingsScreen.new()
	check(not sc.clear_button.disabled, "button enabled from the menu")
	sc.ask_clear_online_data()   # outside the tree the confirm is skipped
	check_eq(SecretStore.file_count(), 0, "files removed")
	check(not DirAccess.dir_exists_absolute(SECRETS), "folder removed")
	check(sc.status_label.text.contains("3 files"), "status: %s" % sc.status_label.text)
	sc.clear_online_data()
	check(sc.status_label.text.contains("no saved"), "nothing left: %s" % sc.status_label.text)
	sc.free()
	_end()
	return true


# ---------------------------------------------------------------- in game

## Minimal board view: what the HUD and the planning panel touch.
class StubBoard extends Node2D:
	signal cell_clicked(cell: Vector2i, button: int)
	signal cell_hovered(cell: Vector2i, valid: bool)
	var camera = null
	var overlay_root := Node2D.new()

	func _init() -> void:
		add_child(overlay_root)

	func set_highlight(_cells: Array, _c: Color = Color.WHITE) -> void:
		pass

	func clear_highlight() -> void:
		pass

	func set_ghost(_i, _c, _f) -> void:
		pass

	func clear_ghost() -> void:
		pass

	func sync() -> void:
		pass


class Rig:
	var game: Node
	var ctrl
	var hud
	var planning

	func free_all() -> void:
		if is_instance_valid(game):
			game.free()


func _game_rig() -> Rig:
	var r := Rig.new()
	r.game = Node.new()
	r.game.name = "Game"
	r.ctrl = GameController.new()
	r.ctrl.name = "GameController"
	r.game.add_child(r.ctrl)
	var board := StubBoard.new()
	board.name = "BoardView"
	r.game.add_child(board)
	var ui := Node.new()
	ui.name = "UI"
	r.game.add_child(ui)
	var root := Control.new()
	root.name = "Root"
	ui.add_child(root)
	r.hud = load("res://scenes/game/hud.tscn").instantiate()
	r.hud.name = "Hud"
	root.add_child(r.hud)
	r.hud._ready()
	r.planning = load("res://scenes/game/planning_panel.tscn").instantiate()
	r.planning.name = "PlanningPanel"
	root.add_child(r.planning)
	r.planning._ready()
	r.ctrl.setup({"player_count": 2, "map": "blank", "seed": 11, "seats": ["human", "normal"],
		"manual_placement": false, "threaded_bots": false})
	r.hud.setup(r.ctrl, board)
	r.planning.setup(r.ctrl, board)
	r.ctrl.start()
	return r


## The Menu opens the in-game menu and its Settings over the game; closing
## them leaves the match, the controller and the panels exactly as they were.
func test_ui_settings_in_game_overlay_keeps_match() -> bool:
	_begin()
	var r := _game_rig()
	check_eq(r.ctrl.waiting_kind, "plan", "waiting for the human's plan")
	var before: Dictionary = r.ctrl.m.to_dict()
	var hand_before: Array = r.planning.hand.duplicate()
	r.hud._on_menu_pressed()
	var gm = r.hud.game_menu
	check(gm != null and gm.is_open(), "menu open")
	check_eq(gm.get_parent(), r.game, "menu layer on the game node")
	check(gm.layer > 2, "menu above the game UI layer")
	gm.open_settings()
	check(gm.settings != null and gm.settings.visible, "settings open in game")
	check(not gm.menu_panel.visible, "menu panel hidden behind settings")
	check(not gm.settings.online_game, "hot-seat: clear online data allowed")
	var sp: OptionButton = gm.settings.controls["gameplay/playback_speed"]
	sp.select(2)
	sp.item_selected.emit(2)
	check_eq(PlaybackPlayer.speed, PlaybackPlayer.Speed.INSTANT, "setting applied live")
	gm.settings.close()   # Back
	check(gm.settings == null and gm.menu_panel.visible, "back to the menu panel")
	gm.close()
	check(not gm.is_open(), "menu closed")
	check_eq(r.ctrl.m.to_dict(), before, "match unchanged")
	check_eq(r.ctrl.waiting_kind, "plan", "still waiting for the plan")
	check_eq(r.planning.player, 0, "planning panel still open for Red")
	check_eq(r.planning.hand, hand_before, "hand unchanged")
	# Reopen: the same layer is reused.
	r.hud.open_game_menu()
	check_eq(r.hud.game_menu, gm, "one menu layer")
	gm.close()
	r.free_all()
	_end()
	return true


func test_ui_settings_confirm_lock_in() -> bool:
	_begin()
	var r := _game_rig()
	var pp = r.planning
	for t in range(3):
		check(pp.place_card(pp.free_hand()[0], t), "place a card in tick %d" % (t + 1))
	pp._on_lock()
	check(r.ctrl.waiting_kind != "plan", "off: full plan locks in at once")
	r.free_all()
	Settings.set_value("gameplay", "confirm_lock_in", true)
	r = _game_rig()
	pp = r.planning
	for t in range(3):
		check(pp.place_card(pp.free_hand()[0], t), "place a card in tick %d" % (t + 1))
	pp._on_lock()
	check_eq(r.ctrl.waiting_kind, "plan", "on: asks first")
	check(pp._confirm_row.visible, "confirm row shown")
	check_eq(pp._confirm_yes.text, "Lock in", "plain Lock in button")
	pp._confirm_yes.pressed.emit()
	check(r.ctrl.waiting_kind != "plan", "locked in after confirming")
	r.free_all()
	_end()
	return true
