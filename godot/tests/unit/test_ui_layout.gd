extends "res://tests/test_case.gd"
## Notifications stay on screen (godot-ui, M5 T1 fix): the tutorial step
## card, tip card, "Show tutorial tips" button, end summary and the market
## toast must lie fully inside the visible rect at every window size, also
## when the window is resized mid-game.
##
## Layout needs a live scene tree (deferred container sorting, minimum size
## updates, timers), which the synchronous test runner does not have, so the
## test runs scripts/ui/debug/layout_probe.gd in a headless Godot subprocess:
## it plays the whole tutorial (following every step) in a SubViewport of
## each size and reports every visible notification that crosses an edge.
## M5 settings: the setup menu, its Settings screen, the in-game Menu and its
## Settings screen must be on screen at 1280x720 and at 150 % UI scale
## (probe screen=settings, ui_scale=1.5 shrinks the canvas like the root
## window's content_scale_factor), and the tutorial's notifications too.
## The bug this guards: the market toast drifted half its width to the left
## on every show / hide (reset_size() with GROW_DIRECTION_BOTH) until it was
## off the left of the screen by turn 7.

const PROBE := "res://scripts/ui/debug/layout_probe.gd"


func _probe(args: Array) -> Dictionary:
	var cmd := ["--headless", "--fixed-fps", "60", "--path", ProjectSettings.globalize_path("res://"),
		"-s", PROBE, "--"]
	cmd.append_array(args)
	var out := []
	var code := OS.execute(OS.get_executable_path(), cmd, out, true)
	var text := "\n".join(out)
	var res := {"code": code, "offscreen": [], "done": "", "text": text}
	for raw in text.split("\n"):
		var line := str(raw).strip_edges()
		if line.begins_with("OFFSCREEN|"):
			res["offscreen"].append(line)
		elif line.begins_with("PROBE_DONE|"):
			res["done"] = line
	return res


func _check_probe(res: Dictionary, games: int, what: String) -> void:
	check_eq(res["code"], 0, "%s: probe exit code" % what)
	var done: String = res["done"]
	check(done != "", "%s: probe finished (output: %s)" % [what, str(res["text"]).right(600)])
	if done == "":
		return
	check(done.contains("games=%d|" % games), "%s: %d games played: %s" % [what, games, done])
	check(done.ends_with("unfinished="),"%s: every game reached game over: %s" % [what, done])
	var n := int(done.get_slice("checks=", 1).get_slice("|", 0))
	check(n > 300 * games, "%s: enough on-screen checks made (%d)" % [what, n])
	check(res["offscreen"].is_empty(), "%s: notifications off screen:\n          %s" % [what, "\n          ".join(res["offscreen"])])


## Whole tutorial at fixed window sizes with the project's stretch
## (canvas_items, aspect expand): 16:9 small and HiDPI, ultrawide, tall.
func test_ui_layout_tutorial_notifications_on_screen() -> bool:
	var res := _probe(["stretch=expand", "sizes=1280x720,2560x1440,3440x1440,900x1400"])
	_check_probe(res, 4, "expand")
	return true


## No stretch (canvas = window, below the 1920x1080 design size) and the
## window resized every few frames mid-game.
func test_ui_layout_resized_mid_game_on_screen() -> bool:
	var res := _probe(["stretch=disabled", "cycle=7", "sizes=1280x720,1920x1080,1366x768,2560x1440"])
	_check_probe(res, 1, "resize")
	return true


## Settings probe result: every size probed, enough controls checked, none
## off screen. (With aspect expand the smallest canvas at 150 % is
## 1920x1080 / 1.5 = 1280x720, whatever the window size.)
func _check_settings_probe(res: Dictionary, sizes: int, what: String) -> void:
	check_eq(res["code"], 0, "%s: probe exit code" % what)
	var done: String = res["done"]
	check(done != "", "%s: probe finished (output: %s)" % [what, str(res["text"]).right(600)])
	if done == "":
		return
	var n := int(done.get_slice("checks=", 1).get_slice("|", 0))
	check(n >= 120 * sizes, "%s: enough controls checked (%d)" % [what, n])
	check_eq(str(res["text"]).count("SETTINGS|"), sizes, "%s: every size probed" % what)
	check(res["offscreen"].is_empty(), "%s: off screen:
          %s" % [what, "
          ".join(res["offscreen"])])


func test_ui_layout_settings_on_screen_1280x720() -> bool:
	var res := _probe(["screen=settings", "stretch=expand", "sizes=1280x720,1920x1080,900x1400"])
	_check_settings_probe(res, 3, "settings 100%")
	return true


func test_ui_layout_settings_on_screen_ui_scale_150() -> bool:
	var res := _probe(["screen=settings", "stretch=expand", "ui_scale=1.5", "sizes=1280x720,2560x1440,3440x1440"])
	_check_settings_probe(res, 3, "settings 150%")
	res = _probe(["screen=settings", "stretch=expand", "ui_scale=0.75", "sizes=1280x720"])
	_check_settings_probe(res, 1, "settings 75%")
	return true


## The whole tutorial at 150 % UI scale (the smallest canvas the settings
## allow: 1280x720) keeps every notification on screen.
func test_ui_layout_tutorial_at_ui_scale_150() -> bool:
	var res := _probe(["stretch=expand", "ui_scale=1.5", "sizes=1280x720"])
	_check_probe(res, 1, "ui150")
	return true
