extends Node
## PLACEHOLDER playback (U1; U4 replaces this file and its scene).
## Tweens ship moves, flashes hits and fades sunk ships, like the debug
## viewer. Events arrive already filtered to public ones.
## Seam: controller.playback_requested(events) -> controller.playback_done().
## Set `instant = true` to skip animation (tests, fast bot games).

const Hex = preload("res://scripts/core/hex.gd")

var controller
var board_view
## Seconds per hex step; other timings scale with it.
var step_time := 0.12
var instant := false
var playing := false


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	controller.playback_requested.connect(_on_requested)


func _on_requested(events: Array) -> void:
	_play(events)


func _play(events: Array) -> void:
	playing = true
	if not instant:
		for e in events:
			await _play_event(e)
	board_view.sync()
	playing = false
	controller.playback_done()


func _play_event(e: Dictionary) -> void:
	match e.get("type", ""):
		"move":
			var s: Sprite2D = board_view.ship_sprite(int(e["player"]))
			var tw := create_tween()
			for c in e["path"]:
				tw.tween_property(s, "position", board_view.cell_to_world(c), step_time)
			tw.tween_property(s, "rotation", Hex.facing_to_radians(int(e["facing"])), step_time)
			await tw.finished
		"hit":
			var t: Sprite2D = board_view.ship_sprite(int(e["target"]))
			var flash := create_tween()
			flash.tween_property(t, "modulate", Color(1, 0.4, 0.4), step_time * 0.7)
			flash.tween_property(t, "modulate", Color.WHITE, step_time * 1.2)
			await flash.finished
		"sink":
			var s: Sprite2D = board_view.ship_sprite(int(e["player"]))
			var tw := create_tween()
			tw.tween_property(s, "modulate", Color(1, 1, 1, 0.25), step_time * 3)
			await tw.finished
		"mine_placed", "mine_hit":
			board_view.sync_mines()
