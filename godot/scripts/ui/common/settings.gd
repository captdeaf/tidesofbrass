extends RefCounted
## The one store for player settings (M5): display, gameplay, audio, online
## and the small things the UI remembers (tutorial offered / finished, last
## join address). Everything is in one ConfigFile, user://settings.cfg, read
## and written through this script only; TutorialPrefs and
## OnlineLauncher.load_setting / save_setting are thin wrappers over it.
## Use via: const Settings = preload("res://scripts/ui/common/settings.gd")
##
##   Settings.get_value("audio", "master")      stored value or the default
##   Settings.set_value("audio", "master", 80)  saves at once
##   Settings.apply_startup(tree)               once per process (setup menu)
##   Settings.apply_display(window) / apply_audio() / apply_gameplay()
##
## Migration: when the file does not exist yet, the values of the older files
## (user://tutorial.cfg, user://online_settings.cfg) are copied in and the old
## files removed. PlaybackPlayer.speed / step_mode are the live copies of the
## gameplay settings (apply_gameplay() sets them; the playback bar writes back
## through set_value()).
##
## Script runs (`godot -s ...`: tests, the layout probe, the balance sim) never
## touch the player's file: while `path` is still DEFAULT_PATH they use
## SCRIPT_RUN_PATH, emptied on first use, and never migrate (tests that do
## set `path` / `legacy_*` / `migrate_in_scripts` themselves). apply_startup()
## does nothing in a script run. `-- settings_file=PATH` on the command line
## points the game at another file (cmdline_file()); migration is skipped then.

const DEFAULT_PATH := "user://settings.cfg"
const SCRIPT_RUN_PATH := "user://settings_script_run.cfg"

## Window modes (display/window_mode).
const WINDOWED := "windowed"
const FULLSCREEN := "fullscreen"      # exclusive fullscreen
const BORDERLESS := "borderless"      # borderless fullscreen (Godot's MODE_FULLSCREEN)
const WINDOW_MODES := [[WINDOWED, "Windowed"], [FULLSCREEN, "Fullscreen"], [BORDERLESS, "Borderless fullscreen"]]
const WINDOW_SIZES := ["1280x720", "1366x768", "1600x900", "1920x1080", "2560x1440"]
## UI scale presets in percent (window content scale factor).
const UI_SCALES := [75, 90, 100, 110, 125, 150]
const MIN_UI_SCALE := 75
const MAX_UI_SCALE := 150
## Playback speeds by name, in PlaybackPlayer.Speed order (NORMAL, FAST, INSTANT).
const SPEEDS := ["normal", "fast", "instant"]
## Audio buses (scenes/default_bus_layout.tres; ensure_buses() adds any missing).
const BUSES := [["Master", "master"], ["Music", "music"], ["SFX", "sfx"]]
const MUTE_DB := -80.0
const DEFAULT_PORT := 52766   # EnetTransport.DEFAULT_PORT (kept equal by a test)

const DEFAULTS := {
	"display": {"window_mode": WINDOWED, "window_size": "1600x900", "vsync": true, "ui_scale": 100},
	"gameplay": {"playback_speed": "normal", "pause_each_tick": false, "tutorial_tips": true,
		"confirm_lock_in": false},
	"audio": {"master": 100, "music": 100, "sfx": 100, "mute": false},
	"online": {"host_port": DEFAULT_PORT, "last_address": ""},
	"tutorial": {"offered": false, "finished": false},
}
## What "Reset to defaults" resets (the rest is memory, not a setting).
const RESETTABLE := {
	"display": ["window_mode", "window_size", "vsync", "ui_scale"],
	"gameplay": ["playback_speed", "pause_each_tick", "tutorial_tips", "confirm_lock_in"],
	"audio": ["master", "music", "sfx", "mute"],
	"online": ["host_port"],
}

## The settings file (tests point it elsewhere).
static var path := DEFAULT_PATH
## Older files migrated into `path` when it does not exist yet: [file, section].
static var legacy_files: Array = [["user://tutorial.cfg", "tutorial"], ["user://online_settings.cfg", "online"]]
## Script runs skip migration unless a test turns this on.
static var migrate_in_scripts := false

static var _script_file_reset := false
static var _startup_applied := false


# ---------------------------------------------------------------- file

## True when Godot runs a main-loop script (`-s` / `--script`), as the tests,
## the layout probe and the sim do. (The main loop itself is still null while
## such a script's _init() runs, so the command line is checked.)
static func is_script_run() -> bool:
	var args := OS.get_cmdline_args()
	if "-s" in args or "--script" in args:
		return true
	var ml := Engine.get_main_loop()
	return ml != null and ml.get_script() != null


## `godot --path godot -- settings_file=PATH` runs the game on another
## settings file (dev runs, screenshots); "" if not given.
static func cmdline_file() -> String:
	for a in OS.get_cmdline_user_args():
		if str(a).begins_with("settings_file="):
			return str(a).substr("settings_file=".length())
	return ""


## The file actually used (see "Script runs" above).
static func file_path() -> String:
	if path == DEFAULT_PATH and cmdline_file() != "":
		return cmdline_file()
	if path == DEFAULT_PATH and is_script_run():
		if not _script_file_reset:
			_script_file_reset = true
			_remove(SCRIPT_RUN_PATH)
		return SCRIPT_RUN_PATH
	return path


static func _load() -> ConfigFile:
	var cf := ConfigFile.new()
	var p := file_path()
	if FileAccess.file_exists(p):
		cf.load(p)
	elif (not is_script_run() and cmdline_file() == "") or migrate_in_scripts:
		_migrate(cf, p)
	return cf


## Copy the older files' values in (first run of this version), save, and
## remove the old files.
static func _migrate(cf: ConfigFile, p: String) -> void:
	var found: Array = []
	for lf in legacy_files:
		var old := ConfigFile.new()
		if not FileAccess.file_exists(lf[0]) or old.load(lf[0]) != OK:
			continue
		found.append(lf[0])
		if not old.has_section(lf[1]):
			continue
		for k in old.get_section_keys(lf[1]):
			if DEFAULTS.get(lf[1], {}).has(k):
				cf.set_value(lf[1], k, _coerce(lf[1], k, old.get_value(lf[1], k)))
	if found.is_empty():
		return
	if cf.save(p) == OK:
		for f in found:
			_remove(f)


static func _remove(p: String) -> void:
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)


static func default_value(section: String, key: String):
	return DEFAULTS.get(section, {}).get(key)


## Stored value (converted to the default's type) or the default.
static func get_value(section: String, key: String):
	var d = default_value(section, key)
	return _coerce(section, key, _load().get_value(section, key, d))


static func set_value(section: String, key: String, value) -> void:
	var cf := _load()
	cf.set_value(section, key, _coerce(section, key, value))
	cf.save(file_path())


## Several values in one write: {"section/key": value}.
static func set_values(values: Dictionary) -> void:
	var cf := _load()
	for sk in values:
		var p := str(sk).split("/")
		cf.set_value(p[0], p[1], _coerce(p[0], p[1], values[sk]))
	cf.save(file_path())


## Every value as {"section/key": value} (defaults for missing ones).
static func all_values() -> Dictionary:
	var cf := _load()
	var out := {}
	for s in DEFAULTS:
		for k in DEFAULTS[s]:
			out["%s/%s" % [s, k]] = _coerce(s, k, cf.get_value(s, k, DEFAULTS[s][k]))
	return out


## "Reset to defaults": the settings on the Settings screen only (the tutorial
## flags and the last join address stay).
static func reset_to_defaults() -> void:
	var cf := _load()
	for s in RESETTABLE:
		for k in RESETTABLE[s]:
			cf.set_value(s, k, DEFAULTS[s][k])
	cf.save(file_path())


## Values of the right type and range (JSON-ish files, hand edits, old files).
static func _coerce(section: String, key: String, v):
	var d = default_value(section, key)
	if d == null:
		return v
	match typeof(d):
		TYPE_BOOL:
			if v is String:
				return v.to_lower() in ["true", "1", "yes", "on"]
			return bool(v) if (v is bool or v is int or v is float) else d
		TYPE_INT:
			var n: int = int(v) if (v is int or v is float or (v is String and v.is_valid_int())) else d
			match "%s/%s" % [section, key]:
				"display/ui_scale": n = clampi(n, MIN_UI_SCALE, MAX_UI_SCALE)
				"audio/master", "audio/music", "audio/sfx": n = clampi(n, 0, 100)
				"online/host_port": n = n if n >= 1 and n <= 65535 else d
			return n
		TYPE_STRING:
			var s := str(v)
			match "%s/%s" % [section, key]:
				"display/window_mode":
					return s if s in [WINDOWED, FULLSCREEN, BORDERLESS] else d
				"display/window_size":
					return s if s.split("x").size() == 2 and s.get_slice("x", 0).is_valid_int() \
						and s.get_slice("x", 1).is_valid_int() else d
				"gameplay/playback_speed":
					if v is int or v is float:
						return SPEEDS[clampi(int(v), 0, SPEEDS.size() - 1)]
					return s if s in SPEEDS else d
			return s
	return v


# ---------------------------------------------------------------- typed getters

static func ui_scale() -> float:
	return int(get_value("display", "ui_scale")) / 100.0


## PlaybackPlayer.Speed value (0 = NORMAL, 1 = FAST, 2 = INSTANT).
static func playback_speed() -> int:
	return SPEEDS.find(str(get_value("gameplay", "playback_speed")))


static func set_playback_speed(speed: int) -> void:
	set_value("gameplay", "playback_speed", SPEEDS[clampi(speed, 0, SPEEDS.size() - 1)])


static func pause_each_tick() -> bool:
	return bool(get_value("gameplay", "pause_each_tick"))


static func tutorial_tips() -> bool:
	return bool(get_value("gameplay", "tutorial_tips"))


static func confirm_lock_in() -> bool:
	return bool(get_value("gameplay", "confirm_lock_in"))


static func host_port() -> int:
	return int(get_value("online", "host_port"))


static func parse_size(s: String) -> Vector2i:
	var p := s.split("x")
	return Vector2i(int(p[0]), int(p[1])) if p.size() == 2 else Vector2i(1600, 900)


## 0..100 % -> bus dB (0 % = MUTE_DB).
static func percent_to_db(pct: int) -> float:
	if pct <= 0:
		return MUTE_DB
	return maxf(linear_to_db(pct / 100.0), MUTE_DB)


# ---------------------------------------------------------------- apply

## Once per process, from the setup menu (the main scene). Not in script runs.
static func apply_startup(tree: SceneTree) -> void:
	if _startup_applied or tree == null or is_script_run():
		return
	_startup_applied = true
	apply_all(tree.root)


static func apply_all(win: Window) -> void:
	apply_display(win)
	apply_audio()
	apply_gameplay()


## Window mode, size (windowed), VSync and UI scale (content scale factor of
## `win`, on top of the project's canvas_items stretch). On a headless display
## only the scale is applied.
static func apply_display(win: Window) -> void:
	if win == null:
		return
	apply_ui_scale(win)
	if DisplayServer.get_name() == "headless":
		return
	var vs: bool = get_value("display", "vsync")
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vs else DisplayServer.VSYNC_DISABLED)
	match str(get_value("display", "window_mode")):
		FULLSCREEN:
			win.mode = Window.MODE_EXCLUSIVE_FULLSCREEN
		BORDERLESS:
			win.mode = Window.MODE_FULLSCREEN
		_:
			if win.mode != Window.MODE_WINDOWED:
				win.mode = Window.MODE_WINDOWED
			_apply_window_size(win)


static func _apply_window_size(win: Window) -> void:
	var want := parse_size(str(get_value("display", "window_size")))
	var screen := win.current_screen
	var usable := DisplayServer.screen_get_usable_rect(screen)
	var sz := Vector2i(mini(want.x, usable.size.x), mini(want.y, usable.size.y))
	if win.size == sz:
		return
	win.size = sz
	win.position = usable.position + (usable.size - sz) / 2


static func apply_ui_scale(win: Window) -> void:
	if win == null:
		return
	var f := ui_scale()
	if not is_equal_approx(win.content_scale_factor, f):
		win.content_scale_factor = f
		win.size_changed.emit()   # the visible rect changed: let cameras and panels relayout


## Add any missing bus of BUSES (sending to Master).
static func ensure_buses() -> void:
	for b in BUSES:
		if AudioServer.get_bus_index(b[0]) == -1:
			AudioServer.add_bus()
			var i := AudioServer.bus_count - 1
			AudioServer.set_bus_name(i, b[0])
			AudioServer.set_bus_send(i, "Master")


## Bus volumes from the sliders; mute mutes the Master bus.
static func apply_audio() -> void:
	ensure_buses()
	var vals := all_values()
	for b in BUSES:
		var i := AudioServer.get_bus_index(b[0])
		AudioServer.set_bus_volume_db(i, percent_to_db(int(vals["audio/" + b[1]])))
	AudioServer.set_bus_mute(AudioServer.get_bus_index("Master"), bool(vals["audio/mute"]))


## Playback speed and "pause each tick" into PlaybackPlayer's live copies.
static func apply_gameplay() -> void:
	var pp = load("res://scripts/ui/playback/playback_player.gd")
	pp.speed = playback_speed()
	pp.step_mode = pause_each_tick()
