extends Node2D
## Debug viewer: shows the board and Flagships and plays bot-vs-bot turns.
##   Space = play one turn (random bots)   R = new match   Esc = back to menu
## Shows ALL information, private events included (debug only). The real
## hot-seat game is scenes/game.tscn (scripts/ui/game/).

const Match = preload("res://scripts/core/match.gd")
const Hex = preload("res://scripts/core/hex.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const SceneRouter = preload("res://scripts/ui/common/scene_router.gd")

## Must match S_HEX in tools/asset_gen/render_world.py (board images).
const HEX_SIZE := 112.0
## Ship tokens are drawn for a hex of size 256 px.
const TOKEN_HEX_SIZE := 256.0

@export var player_count := 2
@export var map_name := "map1"
@export var match_seed := 42

var m
var ships := {}
var bot_rng := RandomNumberGenerator.new()
var busy := false
var hud: Label
var board_sprite: Sprite2D
## Recent playback log lines (choices, swaps, scraps...). Debug viewer: all info is shown.
var log_lines: Array[String] = []
const LOG_MAX := 8


func _ready() -> void:
	var cam := Camera2D.new()
	cam.zoom = Vector2(0.31, 0.31)
	add_child(cam)
	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	hud.position = Vector2(16, 12)
	hud.add_theme_font_size_override("font_size", 20)
	layer.add_child(hud)
	_new_match()


func _new_match() -> void:
	for s in ships.values():
		s.queue_free()
	ships.clear()
	if board_sprite:
		board_sprite.queue_free()
	log_lines.clear()
	m = Match.create(player_count, map_name, match_seed)
	bot_rng.seed = match_seed
	board_sprite = Sprite2D.new()
	board_sprite.texture = load(m.board.map_image)
	add_child(board_sprite)
	move_child(board_sprite, 0)
	for p in m.players:
		var s := Sprite2D.new()
		s.texture = load("res://assets/tokens/ship_%s_flagship.png" % p.color.to_lower())
		s.scale = Vector2.ONE * (HEX_SIZE / TOKEN_HEX_SIZE)
		s.position = Hex.to_pixel(p.pos, HEX_SIZE)
		s.rotation = Hex.facing_to_radians(p.facing)
		add_child(s)
		ships[p.index] = s
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key and key.pressed and not key.echo:
		match key.keycode:
			KEY_SPACE:
				if not busy:
					_play_turn()
			KEY_R:
				if not busy:
					match_seed += 1
					_new_match()
			KEY_ESCAPE:
				SceneRouter.goto_menu(get_tree())


func _play_turn() -> void:
	if m.is_over():
		return
	busy = true
	m.start_turn()
	for p in m.alive_players():
		m.submit_plan(p.index, RandomBot.plan(m, p.index, bot_rng))
	var events: Array = m.resolve_turn()
	while m.is_choosing():
		for c in m.pending_choices():
			var err: String = m.answer_choice(c["player"], RandomBot.answer(m, c, bot_rng))
			if err != "":
				push_warning("bot answer rejected (%s): %s" % [c["kind"], err])
				m.answer_choice(c["player"], {})
		events.append_array(m.resolve_turn())
	await _playback(events)
	if not m.is_over():
		while m.current_shopper() != -1:
			RandomBot.shop(m, m.current_shopper(), bot_rng)
		var hist_start: int = m.history.size()
		m.end_turn()
		# end_turn() can append history-only events (market_reshuffle, market_refill,
		# game_over on turn limit).
		for i in range(hist_start, m.history.size()):
			_log_event(m.history[i])
	_update_hud()
	busy = false


func _playback(events: Array) -> void:
	for e in events:
		match e["type"]:
			"move":
				var s: Sprite2D = ships[e["player"]]
				var tw := create_tween()
				for c in e["path"]:
					tw.tween_property(s, "position", Hex.to_pixel(c, HEX_SIZE), 0.12)
				tw.tween_property(s, "rotation", Hex.facing_to_radians(e["facing"]), 0.1)
				await tw.finished
			"hit":
				var t: Sprite2D = ships[e["target"]]
				var flash := create_tween()
				flash.tween_property(t, "modulate", Color(1, 0.4, 0.4), 0.08)
				flash.tween_property(t, "modulate", Color.WHITE, 0.15)
				await flash.finished
			"sink":
				ships[e["player"]].modulate = Color(1, 1, 1, 0.25)
				_log_event(e)
			_:
				_log_event(e)


func _pname(i) -> String:
	return m.players[int(i)].color


## Adds a HUD log line for events worth reading; ignores the rest.
func _log_event(e: Dictionary) -> void:
	var line := ""
	match e.get("type", ""):
		"needs_choice":
			line = "%s must choose (%s, %s)" % [_pname(e["player"]), e["kind"], e["card"]]
		"choice":
			line = "%s chose %s: %s" % [_pname(e["player"]), e["kind"], JSON.stringify(e["answer"])]
		"spy_look":
			var seen: String = e["card"] if e["card"] != "" else "empty (drift %s)" % str(e.get("drift", ""))
			line = "%s spied on %s: %s" % [_pname(e["player"]), _pname(e["target"]), seen]
		"swap":
			line = "%s swapped slots %s" % [_pname(e["player"]), str(e["slots"])]
		"replan":
			line = "%s re-planned slot %d: %s" % [_pname(e["player"]), int(e["slot"]), e["card"]]
		"scrap":
			line = "%s scrapped %s" % [_pname(e["player"]), e["card"]]
		"market_reshuffle":
			line = "Market discard (%d) reshuffled into market deck" % int(e["cards"])
		"market_refill":
			var names := []
			for id in e.get("cards", []):
				names.append(str(m.db.get_card(str(id)).get("name", id)) if m.db.has_card(str(id)) else str(id))
			line = "Market refills: %s" % ", ".join(PackedStringArray(names))
		"sink":
			line = "%s sank" % _pname(e["player"])
		"game_over":
			line = "Game over%s" % (" (turn limit)" if e.get("turn_limit", false) else "")
	if line == "":
		return
	log_lines.append(line)
	while log_lines.size() > LOG_MAX:
		log_lines.pop_front()
	_update_hud()


func _update_hud() -> void:
	var lines := ["Turn %d   (Space: play a turn, R: new match, Esc: menu)" % m.turn]
	for p in m.players:
		lines.append("%s  hull %d%s" % [p.color, p.hull, "" if p.alive else "  SUNK"])
	if m.is_over():
		var names := []
		for w in m.winners():
			names.append(m.players[w].color)
		lines.append("Game over. Winner: %s" % ", ".join(PackedStringArray(names)))
	if not log_lines.is_empty():
		lines.append("")
		lines.append_array(log_lines)
	hud.text = "\n".join(PackedStringArray(lines))
