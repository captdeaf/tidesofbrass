extends Node
## Tick-by-tick playback of a turn's PUBLIC resolution events (M2 task U4).
##
## Seam: controller.playback_requested(events) -> controller.playback_done().
## The controller may call it several times per turn (one segment per
## choice pause). After every segment the board is snapped to the match with
## board_view.sync(), so the board always ends exactly like the match state.
##
## What is shown, per tick (events are grouped by their `tick`):
##   reveal       card pop-up over each ship (card art; "Drift" for a drift)
##   move         ships follow the exact `path` hex by hex and turn to face
##                their new heading; a current push (`pushed`: the last hex
##                of the path) is a separate blue slide; `push_blocked`
##                ("island" / "edge"): a blue shake + "Current: island"
##   collision    bump + shake + "Collision" marker ("Current collision" for push)
##   mine_hit     explosion when the ship reaches the mine
##   fire         the firing arc hexes flash red (Hex.arc_cells from the core,
##                from the ship's post-move hex), boarding flashes adjacent hexes
##   hit          cannonball / grapple line + red flash on the target
##   steal        the stolen card flies from the victim to the boarder
##   damage       floating "-N"; "Blocked" when a hit did no damage
##   replan_slot  "Changed orders: slot N" over the ship (never the card)
##   sink         ship sinks (fades, tilts, ripples) + "Sunk!"
##   mine_placed  mine fades in (unarmed, half transparent); mines arm with a
##                pulse at the start of the next tick
##   needs_choice / game_over  banners
## No rules are computed here: everything comes from the events, card data
## (CardDB) and Hex.arc_cells.
##
## Sound (M5, common/sfx.gd): each cue is requested as its event animates,
## with a delay matching the tween it belongs to (scaled by the speed), so
## sounds follow 1x / 2x and "Pause each tick"; skipping or finishing drops
## the cues not started yet. Sfx.begin_tick() at every tick restarts the
## per-cue voice caps. Only public events are heard (private ones are
## dropped before anything plays). Cue per event:
##   move          move_sail (once per tick), turn_creak (a ship turns),
##                 reef_scrape (a path hex is a reef), current_push (any
##                 push this tick), island_scrape (push_blocked island / edge)
##   collision     collision; ram when a ship in it revealed a "ram" card
##   mine_hit      mine_explode;  mine_placed  mine_drop
##   reveal        fire card: cannon_fire (Heavy Broadside: cannon_heavy) and
##                 shot_miss_splash if no hit from that ship this tick;
##                 Smoke Screen: smoke
##   hit           at impact: shot_hit (target took damage this tick) or
##                 shot_miss_splash (blocked); boarding hit: boarding
##   steal         steal;  sink  sink
## As each damage / sink is shown, controller.report_shown(e) lets
## the HUD tick the hull down in step (it draws controller.playback_view).
##
## Controls (bar at the bottom while playing): speed 1x / 2x / Instant,
## "Pause each tick" (wait for Continue between ticks; ignored unless a
## human seat is still afloat, so bot-only games never block), Continue,
## Skip turn.
## Keys while playing: Space = Continue, Enter = Skip turn, 1 / 2 / 3 = speed,
## P = toggle pause each tick.
## `speed` and `step_mode` are the live copies of Settings > Gameplay
## (scripts/ui/common/settings.gd: apply_gameplay() sets them at startup and
## from the Settings screen); the bar's buttons and keys write back to the
## settings file. Tests may set the statics directly (not saved):
## `PlaybackPlayer.speed = PlaybackPlayer.Speed.INSTANT`.

const Hex = preload("res://scripts/core/hex.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const Sfx = preload("res://scripts/ui/common/sfx.gd")

enum Speed { NORMAL, FAST, INSTANT }

## Playback speed (live copy of the setting).
static var speed: int = Speed.NORMAL
## Wait for Continue between ticks (only when at least one human is seated).
static var step_mode := false

## Base timings in seconds at 1x (2x halves them).
const STEP_TIME := 0.30         # one hex of movement
const TURN_TIME := 0.20         # one 60 degree turn
const PUSH_TIME := 0.45         # a current push slide
const REVEAL_HOLD := 1.1        # card pop-ups at full size
const TICK_PAUSE := 0.55        # auto pause between ticks
const SHOT_TIME := 0.32         # cannonball flight
const END_HOLD := 0.35
const CARD_WIDTH := 170.0       # pop-up card width on a 1920x1080 canvas
const CARD_SHRUNK := 0.42       # pop-up scale after the reveal

const RED := Color(0.95, 0.2, 0.15)
const ORANGE := Color(1.0, 0.6, 0.15)
const CURRENT_TINT := Color(0.65, 0.85, 1.0)

const CHOICE_NAMES := {"replan": "Change Orders"}

var controller
var board_view
var m
## True while a segment is being animated.
var playing := false
## Tests: play a segment straight through, outside the scene tree, without
## waiting (no frames, tweens never run). Used to record its sound cues.
var dry_run := false

var _skip := false
var _skip_turn := -1
var _continue := false
var _waiting_continue := false
var _tweens: Array = []

# State before the events being played (the match itself is already resolved).
var _pos := {}       # player -> Vector2i
var _facing := {}    # player -> int
var _hull := {}      # player -> int
var _alive := {}     # player -> bool
var _mines := {}     # Vector2i -> armed (bool)
var _tick_ram := {}  # player -> true: revealed a "ram" card this tick (for the ram sound)

var _fx_under: Node2D        # world fx below the tokens (arcs, mines)
var _fx_over: Node2D         # world fx above the tokens (shots, blasts)
var _mine_sprites := {}      # Vector2i -> Sprite2D
var _popups := {}            # player -> _Follow (card pop-up)
var _screen_layer: CanvasLayer
var _screen_root: Control    # pop-ups, floating numbers, flying cards
var _ui_layer: CanvasLayer
var _bar: PanelContainer
var _bar_label: Label
var _speed_buttons: Array = []
var _step_check: CheckBox
var _continue_button: Button
var _banner: Label


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	m = controller.m
	controller.playback_requested.connect(_on_requested)
	if controller.has_signal("turn_started"):
		controller.turn_started.connect(func(_t): _take_snapshot())
	_ensure_nodes()
	_take_snapshot()
	board_view.hover_state = hover_state


## What the board's hover label may say about ships and mines (no spoilers):
## while a segment plays, the state being animated; while the controller
## holds a playback_view without a playback running, that view; else {}
## (the board view then reads the match).
func hover_state() -> Dictionary:
	if playing:
		var ships := {}
		for i in _pos:
			ships[i] = {"pos": _pos[i], "alive": _alive.get(i, true)}
		var mines := {}
		for c in _mines:
			mines[c] = bool(_mines[c])
		return {"ships": ships, "mines": mines}
	var view: Dictionary = controller.playback_view if controller != null else {}
	if view.is_empty() and not (controller != null and controller.waiting_kind == "playback"):
		return {}
	if view.is_empty():
		return {"ships": {}, "mines": {}}
	var ships2 := {}
	for p in view.get("players", []):
		ships2[int(p["index"])] = {"pos": _cell(p["pos"]), "alive": bool(p["alive"])}
	var mines2 := {}
	for mn in view.get("mines", []):
		mines2[_cell(mn["cell"])] = bool(mn.get("armed", false))
	return {"ships": ships2, "mines": mines2}


func _ready() -> void:
	_build_ui()


# ---------------------------------------------------------------- entry

func _on_requested(events: Array) -> void:
	if playing:
		push_warning("Playback: new events while playing; snapping to the match")
		_skip = true
		return
	_play(events)


func _play(events: Array) -> void:
	playing = true
	_skip = speed == Speed.INSTANT or _skip_turn == m.turn
	var pub := []
	for e in events:
		if typeof(e) == TYPE_DICTIONARY and not e.has("private_to"):
			pub.append(e)
	if not _skip and (is_inside_tree() or dry_run):
		_ensure_nodes()
		_snapshot_from_view()
		_restore_snapshot()
		_bar.visible = true
		_refresh_bar()
		var groups := _group_by_tick(pub)
		for gi in range(groups.size()):
			if _skip:
				break
			await _play_group(groups[gi])
			if gi < groups.size() - 1 and not _skip and groups[gi + 1]["tick"] >= 0:
				await _between_ticks()
		if not _skip:
			await _sleep(END_HOLD)
	_finish()


## Clean up, snap the board to the match and answer the controller.
func _finish() -> void:
	Sfx.cancel_pending()
	for tw in _tweens:
		if tw.is_valid():
			tw.kill()
	_tweens.clear()
	_clear_fx()
	if board_view != null:
		board_view.set_mines_visible(true)
		for i in board_view.ships:
			var s: Sprite2D = board_view.ship_sprite(i)
			s.scale = Vector2.ONE * (board_view.HEX_SIZE / board_view.TOKEN_HEX_SIZE)
			s.offset = Vector2.ZERO
		board_view.sync()
	_take_snapshot()
	_waiting_continue = false
	if _bar:
		_bar.visible = false
	playing = false
	_skip = false
	# Leaving the game (scene freed mid-playback): don't wake the controller.
	if is_inside_tree() and is_instance_valid(controller):
		controller.playback_done()


## Ends the current segment now and skips the rest of this turn.
func skip_turn() -> void:
	if playing:
		_skip_turn = m.turn
		_skip = true


func continue_playback() -> void:
	_continue = true


func set_speed(s: int) -> void:
	speed = s
	Settings.set_playback_speed(s)
	if speed == Speed.INSTANT and playing:
		_skip = true
	_refresh_bar()


# ---------------------------------------------------------------- state snapshot

func _take_snapshot() -> void:
	if m == null:
		return
	for p in m.players:
		_pos[p.index] = p.pos
		_facing[p.index] = p.facing
		_hull[p.index] = p.hull
		_alive[p.index] = p.alive
	_mines.clear()
	for c in m.mines:
		_mines[c] = bool(m.mines[c].get("armed", false))


## The state from before the events, from the controller's playback_view
## when it has one. Online the match may already be several ticks further
## on (the session never waits for playback), so the snapshot taken from the
## match at the end of the previous segment can be too new.
func _snapshot_from_view() -> void:
	var view: Dictionary = controller.playback_view if controller != null else {}
	if view.is_empty() or not view.has("players"):
		return
	for p in view["players"]:
		var i := int(p["index"])
		_pos[i] = _cell(p["pos"])
		_facing[i] = int(p["facing"])
		_hull[i] = int(p["hull"])
		_alive[i] = bool(p["alive"])
	_mines.clear()
	for mn in view.get("mines", []):
		_mines[_cell(mn["cell"])] = bool(mn.get("armed", false))


## The controller rebuilt its match (online rejoin): read the new one.
func rebind_match(nm) -> void:
	m = nm
	_take_snapshot()


## Put the tokens back where they were before these events (the board view
## may already show the resolved state) and draw our own mines.
func _restore_snapshot() -> void:
	for i in board_view.ships:
		var s: Sprite2D = board_view.ship_sprite(i)
		if _pos.has(i):
			s.position = board_view.cell_to_world(_pos[i])
			s.rotation = Hex.facing_to_radians(_facing[i])
		s.modulate = Color.WHITE if _alive.get(i, true) else Color(1, 1, 1, 0.25)
	board_view.set_mines_visible(false)
	for c in _mines:
		_add_mine_sprite(c, _mines[c], false)


# ---------------------------------------------------------------- one tick

func _group_by_tick(events: Array) -> Array:
	var groups: Array = []
	var index := {}
	var tail := {"tick": -1, "events": []}
	for e in events:
		if not e.has("tick"):
			tail["events"].append(e)
			continue
		var t := int(e["tick"])
		if not index.has(t):
			index[t] = groups.size()
			groups.append({"tick": t, "events": []})
		groups[index[t]]["events"].append(e)
	if not tail["events"].is_empty():
		groups.append(tail)
	return groups


func _play_group(g: Dictionary) -> void:
	var t: int = g["tick"]
	var by := {}
	for e in g["events"]:
		var k := str(e.get("type", ""))
		if not by.has(k):
			by[k] = []
		by[k].append(e)
	var reveals: Array = by.get("reveal", [])
	_refresh_bar(t)
	Sfx.begin_tick()
	_tick_ram.clear()
	for e in reveals:
		if str(_card_action(str(e.get("card", ""))).get("type", "")) == "ram":
			_tick_ram[int(e["player"])] = true

	# Mines laid in an earlier tick are live from the start of this one.
	if not reveals.is_empty():
		_arm_mines()

	# 1. Reveal
	if not reveals.is_empty():
		for e in reveals:
			_show_card_popup(int(e["player"]), str(e.get("card", "")), bool(e.get("drift", false)))
		await _sleep(REVEAL_HOLD)
		if _skip:
			return
		for i in _popups:
			var pop: Control = _popups[i]
			_tween_to(pop, "scale", Vector2.ONE * CARD_SHRUNK, 0.25)
			_tween_to(pop, "modulate", Color(1, 1, 1, 0.85), 0.25)

	# 2. Move (natural paths, then current pushes)
	await _animate_moves(by.get("move", []), by.get("collision", []), by.get("mine_hit", []))
	if _skip:
		return

	# 3. Act: arcs, shots, boarding, steals
	if await _flash_actions(reveals, by.get("hit", [])):
		await _sleep(0.15)
	await _animate_hits(by.get("hit", []), by.get("damage", []))
	if _skip:
		return
	await _animate_steals(by.get("steal", []))
	if _skip:
		return

	# 4. Damage, sinking
	await _animate_damage(by.get("damage", []), by.get("hit", []))
	if _skip:
		return
	await _animate_sinks(by.get("sink", []))
	if _skip:
		return

	# 5. Delayed effects
	for e in by.get("mine_placed", []):
		var c := _cell(e["cell"])
		_mines[c] = false
		_add_mine_sprite(c, false, true)
		_float_text_world(board_view.cell_to_world(c), "Mine laid", ORANGE, 22)
		_sfx("mine_drop")
	if by.has("mine_placed"):
		await _sleep(0.45)

	# Choices, game over
	for e in by.get("needs_choice", []):
		var kind := str(e.get("kind", ""))
		await _show_banner("%s is choosing: %s" % [_name(int(e["player"])), CHOICE_NAMES.get(kind, kind)], 1.1)
	if by.has("replan_slot"):
		for e in by["replan_slot"]:
			_float_text_ship(int(e["player"]), "Changed orders: slot %d" % (int(e.get("slot", 0)) + 1),
				Color(0.75, 0.85, 1.0), 24, 0.9)
		await _sleep(1.3)
	for e in by.get("game_over", []):
		await _show_banner(_game_over_text(e), 2.0)

	_clear_popups()


## True while at least one human seat's Flagship is still afloat (in the
## state being shown), so "Pause each tick" never blocks a bot-only table.
func _human_afloat() -> bool:
	if controller == null or not controller.has_method("is_human"):
		return false
	for p in m.players:
		if controller.is_human(p.index) and _alive.get(p.index, p.alive):
			return true
	return false


func _between_ticks() -> void:
	if dry_run:
		return
	if step_mode and _human_afloat():
		_continue = false
		_waiting_continue = true
		_refresh_bar()
		while not _continue and not _skip:
			if not is_inside_tree():
				_skip = true
				break
			await get_tree().process_frame
		_waiting_continue = false
		_refresh_bar()
	else:
		await _sleep(TICK_PAUSE)


# ---------------------------------------------------------------- movement

func _animate_moves(moves: Array, collisions: Array, mine_hits: Array) -> void:
	if moves.is_empty():
		return
	var move_coll := {}     # player -> collision event (during movement)
	var push_coll := {}     # player -> collision event (blocked current push)
	for c in collisions:
		for i in c.get("players", []):
			if c.get("push", false):
				push_coll[int(i)] = c
			else:
				move_coll[int(i)] = c
	var hit_at := {}        # player -> [cell, ...] mines it set off
	for h in mine_hits:
		var i := int(h["player"])
		if not hit_at.has(i):
			hit_at[i] = []
		hit_at[i].append(_cell(h["cell"]))

	var labelled := {}
	var heard := {}          # collisions already given a sound
	var pushes: Array = []   # [player, from, to]
	var blocked_push: Array = []
	var tweens: Array = []
	# One quiet sail sound per tick, not one per ship.
	for e in moves:
		var n_path: int = e.get("path", []).size() - (1 if bool(e.get("pushed", false)) else 0)
		if n_path >= 2 and board_view.ship_sprite(int(e["player"])) != null:
			_sfx("move_sail")
			break
	for e in moves:
		var i := int(e["player"])
		var s: Sprite2D = board_view.ship_sprite(i)
		if s == null:
			continue
		var path: Array = []
		for c in e["path"]:
			path.append(_cell(c))
		if path.is_empty():
			continue
		var final_f := int(e["facing"])
		var pushed := bool(e.get("pushed", false)) and path.size() >= 2
		var natural: Array = path.slice(0, path.size() - 1) if pushed else path
		if pushed:
			pushes.append([i, path[path.size() - 2], path[path.size() - 1]])
		var pb := str(e.get("push_blocked", ""))
		if pb != "":
			blocked_push.append([i, pb])  # the current pushed it into an island / the edge
		var tw: Tween = null
		var cur_f: int = _facing.get(i, final_f)
		var ang := s.rotation
		var at := 0.0            # seconds into this ship's tween (for its sounds)
		var creaked := false
		for k in range(1, natural.size()):
			var d: Vector2i = natural[k] - natural[k - 1]
			var dir_f: int = Hex.DIRS.find(d)
			if tw == null:
				tw = _new_tween()
			if dir_f >= 0 and dir_f != cur_f and dir_f != posmod(cur_f + 3, 6):
				ang += wrapf(Hex.facing_to_radians(dir_f) - ang, -PI, PI)
				tw.tween_property(s, "rotation", ang, _d(TURN_TIME)).set_trans(Tween.TRANS_SINE)
				cur_f = dir_f
				if not creaked:
					creaked = true
					_sfx("turn_creak", at)
				at += _d(TURN_TIME)
			tw.tween_property(s, "position", board_view.cell_to_world(natural[k]), _d(STEP_TIME)) \
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			if m.board.is_reef(natural[k]):
				_sfx("reef_scrape", at + _d(STEP_TIME) * 0.6)
			at += _d(STEP_TIME)
			if hit_at.has(i) and natural[k] in hit_at[i]:
				hit_at[i].erase(natural[k])
				tw.tween_callback(_mine_blast.bind(natural[k], i))
				_sfx("mine_explode", at)
		var end_ang := ang + wrapf(Hex.facing_to_radians(final_f) - ang, -PI, PI)
		if not is_equal_approx(end_ang, ang):
			if tw == null:
				tw = _new_tween()
			var turns := maxf(1.0, roundf(absf(end_ang - ang) / (PI / 3.0)))
			tw.tween_property(s, "rotation", end_ang, _d(TURN_TIME) * turns).set_trans(Tween.TRANS_SINE)
			if not creaked:
				creaked = true
				_sfx("turn_creak", at)
			at += _d(TURN_TIME) * turns
		if move_coll.has(i):
			if tw == null:
				tw = _new_tween()
			var c: Dictionary = move_coll[i]
			_append_bump(tw, s, natural[natural.size() - 1], _cell(c["cell"]))
			tw.tween_callback(_collision_marker.bind(c, labelled))
			_collision_sound(c, heard, at + _d(0.12))
		if tw != null:
			tweens.append(tw)
		if dry_run:
			# Tweens never run outside the tree: put the token where they would.
			s.rotation = end_ang
			s.position = board_view.cell_to_world(natural[natural.size() - 1])
		_pos[i] = path[path.size() - 1]
		_facing[i] = final_f
	await _await_tweens(tweens)
	if _skip:
		return

	# Current pushes, all together.
	tweens = []
	if not pushes.is_empty() or not push_coll.is_empty() or not blocked_push.is_empty():
		_sfx("current_push")
	for pu in pushes:
		var i: int = pu[0]
		var s: Sprite2D = board_view.ship_sprite(i)
		var tw := _new_tween()
		tw.tween_property(s, "modulate", CURRENT_TINT, _d(0.12))
		tw.tween_property(s, "position", board_view.cell_to_world(pu[2]), _d(PUSH_TIME)) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
		tw.tween_property(s, "modulate", Color.WHITE, _d(0.12))
		var landed := _d(0.12) + _d(PUSH_TIME)
		if m.board.is_reef(pu[2]):
			_sfx("reef_scrape", landed - _d(PUSH_TIME) * 0.3)
		if hit_at.has(i) and pu[2] in hit_at[i]:
			hit_at[i].erase(pu[2])
			tw.tween_callback(_mine_blast.bind(pu[2], i))
			_sfx("mine_explode", landed + _d(0.12))
		tweens.append(tw)
		_ripple(board_view.cell_to_world(pu[1]), CURRENT_TINT)
		_float_text_world(board_view.cell_to_world(pu[1]), "Current", CURRENT_TINT, 20)
	for i in push_coll:
		var c: Dictionary = push_coll[i]
		var s: Sprite2D = board_view.ship_sprite(i)
		var tw := _new_tween()
		var here: Vector2i = _pos.get(i, Vector2i.ZERO)
		var toward := _cell(c["cell"])
		if toward == here:
			_append_shake(tw, s)
			_collision_sound(c, heard, 0.0)
		else:
			tw.tween_property(s, "modulate", CURRENT_TINT, _d(0.1))
			_append_bump(tw, s, here, toward)
			tw.tween_property(s, "modulate", Color.WHITE, _d(0.1))
			_collision_sound(c, heard, _d(0.1) + _d(0.12))
		tw.tween_callback(_collision_marker.bind(c, labelled))
		tweens.append(tw)
	for bp in blocked_push:
		var i: int = bp[0]
		var s: Sprite2D = board_view.ship_sprite(i)
		if s == null:
			continue
		var tw := _new_tween()
		tw.tween_property(s, "modulate", CURRENT_TINT, _d(0.1))
		_append_shake(tw, s)
		_sfx("island_scrape", _d(0.1))   # "island" or "edge": the hull grinds either way
		tw.tween_property(s, "modulate", Color.WHITE, _d(0.1))
		tweens.append(tw)
		_float_text_ship(i, "Current: %s" % ("edge" if bp[1] == "edge" else "island"), CURRENT_TINT, 22)
	await _await_tweens(tweens)
	if _skip:
		return
	# Any mine hit not matched to an animated hex (defensive).
	var extra := false
	for i in hit_at:
		for c in hit_at[i]:
			_mine_blast(c, i)
			_sfx("mine_explode")
			extra = true
	if extra:
		await _sleep(0.4)


func _append_bump(tw: Tween, s: Sprite2D, from: Vector2i, toward: Vector2i) -> void:
	var a: Vector2 = board_view.cell_to_world(from)
	var b: Vector2 = board_view.cell_to_world(toward)
	var mid: Vector2 = a.lerp(b, 0.35) if a != b else a + Vector2(10, 0)
	tw.tween_property(s, "position", mid, _d(0.12)).set_ease(Tween.EASE_OUT)
	tw.tween_property(s, "position", a, _d(0.16)).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_append_shake(tw, s)


func _append_shake(tw: Tween, s: Sprite2D) -> void:
	for k in range(4):
		var amp := 10.0 * (1.0 - k / 4.0)
		tw.tween_property(s, "offset", Vector2(amp if k % 2 == 0 else -amp, 0) / s.scale.x, _d(0.04))
	tw.tween_property(s, "offset", Vector2.ZERO, _d(0.04))


## One sound per collision event: "ram" when a ship in it revealed a ram
## card this tick (Ramming Speed), else "collision".
func _collision_sound(c: Dictionary, heard: Dictionary, delay: float) -> void:
	var key := str(c.get("players", [])) + str(c.get("push", false))
	if heard.has(key):
		return
	heard[key] = true
	var ram := false
	for i in c.get("players", []):
		if _tick_ram.has(int(i)):
			ram = true
	_sfx("ram" if ram else "collision", delay)


func _collision_marker(c: Dictionary, labelled: Dictionary) -> void:
	var key := str(c.get("players", [])) + str(c.get("push", false))
	if labelled.has(key):
		return
	labelled[key] = true
	var w: Vector2 = board_view.cell_to_world(_cell(c["cell"]))
	_burst(w, ORANGE, 50.0)
	_float_text_world(w, "Current collision" if c.get("push", false) else "Collision!", ORANGE, 26)


# ---------------------------------------------------------------- acting

## Flash firing arcs and boarding reach for revealed cards. Returns true if
## anything flashed.
func _flash_actions(reveals: Array, hits: Array = []) -> bool:
	var any := false
	var shooters := {}
	for h in hits:
		shooters[int(h.get("source", -1))] = true
	for e in reveals:
		var id := str(e.get("card", ""))
		if id == "" or not m.db.has_card(id):
			continue
		var i := int(e["player"])
		if not _alive.get(i, true) or not _pos.has(i):
			continue
		var card: Dictionary = m.db.get_card(id)
		var a: Dictionary = card.get("action", {})
		# Sounds as the arcs flash (what the player sees the ship do).
		match str(a.get("type", "")):
			"fire":
				_sfx("cannon_heavy" if str(card.get("name", "")) == "Heavy Broadside" else "cannon_fire")
				if not shooters.has(i):
					_sfx("shot_miss_splash", _d(0.45))   # nobody in the arc: into the water
			"evade":
				if str(card.get("name", "")) == "Smoke Screen":
					_sfx("smoke")
		var cells: Array = []
		var col := RED
		match str(a.get("type", "")):
			"fire":
				for side in a.get("sides", []):
					cells.append_array(Hex.arc_cells(_pos[i], _facing[i], str(side)))
			"board":
				cells = Hex.neighbors(_pos[i])
				col = ORANGE
		var valid: Array = []
		for c in cells:
			if m.board.is_valid(c):
				valid.append(c)
		if valid.is_empty():
			continue
		any = true
		var layer := _HexFlash.new()
		layer.name = "Arc"
		layer.cells = valid
		layer.color = col
		layer.modulate.a = 0.0
		_fx_under.add_child(layer)
		var tw := _new_tween()
		tw.tween_property(layer, "modulate:a", 1.0, _d(0.15))
		tw.tween_interval(_d(0.45))
		tw.tween_property(layer, "modulate:a", 0.0, _d(0.3))
		tw.tween_callback(layer.queue_free)
	if any:
		await _sleep(0.35)
	return any


func _animate_hits(hits: Array, damages: Array = []) -> void:
	if hits.is_empty():
		return
	var damaged := {}
	for d in damages:
		damaged[int(d.get("player", -1))] = true
	var tweens: Array = []
	for e in hits:
		var src := int(e["source"])
		var dst := int(e["target"])
		if str(e.get("side", "")) == "board":
			_sfx("boarding", _d(SHOT_TIME))
		else:
			_sfx("shot_hit" if damaged.has(dst) else "shot_miss_splash", _d(SHOT_TIME))
		var a: Vector2 = board_view.cell_to_world(_pos.get(src, Vector2i.ZERO))
		var b: Vector2 = board_view.cell_to_world(_pos.get(dst, Vector2i.ZERO))
		var tw := _new_tween()
		if str(e.get("side", "")) == "board":
			var line := Line2D.new()
			line.width = 6.0
			line.default_color = Color(0.55, 0.38, 0.2)
			line.points = PackedVector2Array([a, a])
			_fx_over.add_child(line)
			tw.tween_method(_line_to.bind(line, a, b), 0.0, 1.0, _d(SHOT_TIME))
			tw.tween_callback(_impact.bind(dst, b))
			tw.tween_interval(_d(0.3))
			tw.tween_callback(line.queue_free)
		else:
			var ball := _Ball.new()
			ball.name = "Cannonball"
			ball.position = a
			_fx_over.add_child(ball)
			tw.tween_method(_ball_at.bind(ball, a, b), 0.0, 1.0, _d(SHOT_TIME))
			tw.tween_callback(ball.queue_free)
			tw.tween_callback(_impact.bind(dst, b))
		tweens.append(tw)
	await _await_tweens(tweens)
	await _sleep(0.3)


## tween_method passes the tweened value first, then the bound arguments.
func _ball_at(t: float, ball: Node2D, a: Vector2, b: Vector2) -> void:
	# A short arc: the ball rises over the water and drops on the target.
	ball.position = a.lerp(b, t) + Vector2(0, -sin(t * PI) * 60.0)


func _line_to(t: float, line: Line2D, a: Vector2, b: Vector2) -> void:
	line.points = PackedVector2Array([a, a.lerp(b, t)])


func _impact(target: int, at: Vector2) -> void:
	_burst(at, Color(1, 0.75, 0.3), 36.0)
	var s: Sprite2D = board_view.ship_sprite(target)
	if s == null:
		return
	var tw := _new_tween()
	tw.tween_property(s, "modulate", Color(1, 0.3, 0.3, s.modulate.a), _d(0.08))
	_append_shake(tw, s)
	tw.tween_property(s, "modulate", Color(1, 1, 1, s.modulate.a), _d(0.2))


func _animate_steals(steals: Array) -> void:
	if steals.is_empty():
		return
	var k := 0
	for e in steals:
		var thief := int(e["player"])
		var victim := int(e["from"])
		var id := str(e.get("card", ""))
		var card: Control = CardView.make(id, 70.0)
		card.size = card.custom_minimum_size
		card.pivot_offset = card.size * 0.5
		_screen_root.add_child(card)
		var a := _ship_screen(victim) - card.size * 0.5
		var b := _ship_screen(thief) - card.size * 0.5
		card.position = a
		card.scale = Vector2.ONE * 0.4
		var tw := _new_tween()
		tw.tween_interval(_d(0.15 * k))
		tw.tween_property(card, "scale", Vector2.ONE, _d(0.2))
		tw.tween_property(card, "position", b, _d(0.55)).set_trans(Tween.TRANS_SINE)
		tw.tween_property(card, "modulate:a", 0.0, _d(0.25))
		tw.tween_callback(card.queue_free)
		_sfx("steal", _d(0.15 * k) + _d(0.2))
		var nm := id
		if m.db.has_card(id):
			nm = str(m.db.get_card(id).get("name", id))
		_float_text_ship(thief, "Stole %s" % nm, ORANGE, 22, 0.9)
		k += 1
	await _sleep(0.9 + 0.15 * k)


func _animate_damage(damages: Array, hits: Array) -> void:
	var shown := false
	var damaged := {}
	for e in damages:
		var i := int(e["player"])
		damaged[i] = true
		_float_text_ship(i, "-%d" % int(e["amount"]), RED, 40)
		_flash_ship(i, RED)
		_report(e)
		_hull[i] = int(e["hull"])
		shown = true
	# A hit that did no damage at all (Evade / Smoke / Brace).
	var blocked := {}
	for e in hits:
		var i := int(e["target"])
		if not damaged.has(i) and not blocked.has(i):
			blocked[i] = true
			_float_text_ship(i, "Blocked", Color(0.8, 0.85, 0.9), 26)
			shown = true
	if shown:
		await _sleep(0.9)


## Tell the controller (HUD) that an event is now on screen.
func _report(e: Dictionary) -> void:
	if controller != null and controller.has_method("report_shown"):
		controller.report_shown(e)


func _animate_sinks(sinks: Array) -> void:
	if sinks.is_empty():
		return
	for e in sinks:
		var i := int(e["player"])
		_alive[i] = false
		_report(e)
		_sfx("sink")
		var s: Sprite2D = board_view.ship_sprite(i)
		if s == null:
			continue
		var tw := _new_tween().set_parallel(true)
		tw.tween_property(s, "modulate", Color(0.45, 0.55, 0.75, 0.25), _d(1.0))
		tw.tween_property(s, "rotation", s.rotation + 0.45, _d(1.0)).set_trans(Tween.TRANS_SINE)
		tw.tween_property(s, "scale", s.scale * 0.8, _d(1.0))
		_ripple(s.position, Color(0.8, 0.9, 1.0))
		_float_text_ship(i, "Sunk!", Color(0.85, 0.9, 1.0), 40, 0.2)
	await _sleep(1.2)


# ---------------------------------------------------------------- mines

func _add_mine_sprite(c: Vector2i, armed: bool, fade_in: bool) -> void:
	if _mine_sprites.has(c):
		_mine_sprites[c].queue_free()
	var s := Sprite2D.new()
	s.texture = load(board_view.MINE_TEXTURE)
	s.scale = Vector2.ONE * (board_view.HEX_SIZE / board_view.TOKEN_HEX_SIZE) * 0.8
	s.position = board_view.cell_to_world(c)
	var target := Color(1, 1, 1, 1.0 if armed else 0.5)
	_fx_under.add_child(s)
	_mine_sprites[c] = s
	if fade_in:
		s.modulate = Color(1, 1, 1, 0)
		s.scale *= 1.6
		var tw := _new_tween().set_parallel(true)
		tw.tween_property(s, "modulate", target, _d(0.4))
		tw.tween_property(s, "scale", s.scale / 1.6, _d(0.4)).set_trans(Tween.TRANS_BACK)
	else:
		s.modulate = target


func _arm_mines() -> void:
	for c in _mines:
		if _mines[c]:
			continue
		_mines[c] = true
		var s: Sprite2D = _mine_sprites.get(c)
		if s == null:
			continue
		var base := s.scale
		var tw := _new_tween()
		tw.tween_property(s, "modulate", Color(1, 0.6, 0.4, 1), _d(0.15))
		tw.parallel().tween_property(s, "scale", base * 1.3, _d(0.15))
		tw.tween_property(s, "modulate", Color.WHITE, _d(0.2))
		tw.parallel().tween_property(s, "scale", base, _d(0.2))
		_float_text_world(s.position, "Armed", ORANGE, 18)


func _mine_blast(c: Vector2i, _player: int) -> void:
	_mines.erase(c)
	if _mine_sprites.has(c):
		_mine_sprites[c].queue_free()
		_mine_sprites.erase(c)
	var w: Vector2 = board_view.cell_to_world(c)
	_burst(w, Color(1, 0.55, 0.1), 110.0)
	_burst(w, Color(1, 0.9, 0.4), 60.0)
	_float_text_world(w, "Mine!", ORANGE, 30)


# ---------------------------------------------------------------- effects

func _show_card_popup(i: int, id: String, drift: bool) -> void:
	if _popups.has(i):
		_popups[i].queue_free()
	var f := _Follow.new()
	f.pb = self
	f.ship = i
	f.gap = 0.55
	f.managed = true
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.07, 0.09, 0.13, 0.9)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(5)
	sb.border_color = _seat_color(i)
	sb.set_border_width_all(4)
	panel.add_theme_stylebox_override("panel", sb)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	f.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	panel.add_child(v)
	var name_label := _label(m.players[i].color, 18, _seat_color(i))
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(name_label)
	var card: Control = CardView.make("" if drift else id, CARD_WIDTH)
	v.add_child(card)
	if drift:
		var d := _label("Drift", 34, Color(0.95, 0.92, 0.8))
		d.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		d.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		card.add_child(d)
	f.size = panel.get_combined_minimum_size()
	f.pivot_offset = Vector2(f.size.x * 0.5, f.size.y)
	f.scale = Vector2.ONE * 0.2
	f.modulate.a = 0.0
	_screen_root.add_child(f)
	f.update_position()
	_popups[i] = f
	var tw := _new_tween().set_parallel(true)
	tw.tween_property(f, "scale", Vector2.ONE, _d(0.22)).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_property(f, "modulate:a", 1.0, _d(0.15))


func _clear_popups() -> void:
	for i in _popups:
		var pop: Control = _popups[i]
		var tw := _new_tween()
		tw.tween_property(pop, "modulate:a", 0.0, _d(0.2))
		tw.tween_callback(pop.queue_free)
	_popups.clear()


## Floating text above ship i (rises and fades).
func _float_text_ship(i: int, text: String, col: Color, font: int, hold: float = 0.4, delay: float = 0.0) -> void:
	var f := _Follow.new()
	f.pb = self
	f.ship = i
	f.gap = 0.2
	_float(f, text, col, font, hold, delay)


func _float_text_world(w: Vector2, text: String, col: Color, font: int) -> void:
	var f := _Follow.new()
	f.pb = self
	f.world = w
	f.gap = 0.1
	_float(f, text, col, font, 0.4, 0.0)


func _float(f: _Follow, text: String, col: Color, font: int, hold: float, delay: float) -> void:
	var l := _label(text, font, col)
	f.add_child(l)
	f.size = l.get_combined_minimum_size()
	f.modulate.a = 0.0
	_screen_root.add_child(f)
	f.update_position()
	var tw := _new_tween()
	if delay > 0.0:
		tw.tween_interval(_d(delay))
	tw.tween_property(f, "modulate:a", 1.0, _d(0.1))
	tw.parallel().tween_property(f, "lift", 46.0, _d(0.9 + hold)).set_ease(Tween.EASE_OUT)
	tw.tween_property(f, "modulate:a", 0.0, _d(0.3))
	tw.tween_callback(f.queue_free)


func _flash_ship(i: int, col: Color) -> void:
	var s: Sprite2D = board_view.ship_sprite(i)
	if s == null:
		return
	var a := s.modulate.a
	var tw := _new_tween()
	tw.tween_property(s, "modulate", Color(col, a), _d(0.12))
	tw.tween_property(s, "modulate", Color(1, 1, 1, a), _d(0.35))


func _burst(w: Vector2, col: Color, radius: float) -> void:
	var b := _Blast.new()
	b.position = w
	b.color = col
	b.radius = radius
	_fx_over.add_child(b)
	var tw := _new_tween()
	tw.tween_property(b, "t", 1.0, _d(0.45)).set_ease(Tween.EASE_OUT)
	tw.tween_callback(b.queue_free)


func _ripple(w: Vector2, col: Color) -> void:
	var r := _Blast.new()
	r.position = w
	r.color = col
	r.radius = 90.0
	r.ring = true
	_fx_under.add_child(r)
	var tw := _new_tween()
	tw.tween_property(r, "t", 1.0, _d(0.7)).set_ease(Tween.EASE_OUT)
	tw.tween_callback(r.queue_free)


func _show_banner(text: String, hold: float) -> void:
	_banner.text = text
	_banner.visible = true
	_banner.modulate.a = 0.0
	var tw := _new_tween()
	tw.tween_property(_banner, "modulate:a", 1.0, _d(0.15))
	await _await_tweens([tw])
	await _sleep(hold)
	_banner.visible = false


func _clear_fx() -> void:
	for n in [_fx_under, _fx_over, _screen_root]:
		if n == null:
			continue
		for c in n.get_children():
			c.queue_free()
	_mine_sprites.clear()
	_popups.clear()
	if _banner:
		_banner.visible = false


# ---------------------------------------------------------------- timing

func _factor() -> float:
	return 0.5 if speed == Speed.FAST else 1.0


func _d(t: float) -> float:
	return maxf(0.01, t * _factor())


func _new_tween() -> Tween:
	var tw := create_tween()
	_tweens.append(tw)
	return tw


func _tween_to(obj: Object, prop: String, value, t: float) -> void:
	_new_tween().tween_property(obj, prop, value, _d(t))


## Wait up to t seconds (at the current speed); returns early on skip.
func _sleep(t: float) -> void:
	if dry_run:
		return
	var left := t * _factor()
	while left > 0.0 and not _skip:
		if not is_inside_tree():
			_skip = true   # the game scene is going away
			return
		await get_tree().process_frame
		left -= get_process_delta_time()


func _await_tweens(tweens: Array) -> void:
	while not _skip and not dry_run:
		if not is_inside_tree():
			_skip = true
			break
		var running := false
		for tw in tweens:
			if tw.is_valid() and tw.is_running():
				running = true
				break
		if not running:
			break
		await get_tree().process_frame
	# Drop finished tweens from the bookkeeping list.
	_tweens = _tweens.filter(func(tw): return tw.is_valid())


# ---------------------------------------------------------------- helpers

## Request a sound cue `delay` seconds from now (already scaled by _d()).
func _sfx(cue: String, delay: float = 0.0) -> void:
	Sfx.play(cue, {"delay": delay} if delay > 0.0 else {})


## The action of card `id` ({} for a drift or an unknown id).
func _card_action(id: String) -> Dictionary:
	if id == "" or m == null or not m.db.has_card(id):
		return {}
	return m.db.get_card(id).get("action", {})


func _cell(v) -> Vector2i:
	if v is Vector2i:
		return v
	if v is Array and v.size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	return Vector2i.ZERO


func _seat_color(i: int) -> Color:
	return UiTheme.seat_color(m.board, m.players[i].color)


func _name(i: int) -> String:
	if controller.has_method("player_name"):
		return controller.player_name(i)
	return m.players[i].color


func _game_over_text(e: Dictionary) -> String:
	var w: Array = e.get("winners", [])
	if w.is_empty():
		return "Game over"
	var names := []
	for i in w:
		names.append(m.players[int(i)].color)
	if names.size() == 1:
		return "Game over: %s wins!" % names[0]
	return "Game over: %s share the win" % " and ".join(PackedStringArray(names))


func _label(text: String, font: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", font)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	l.add_theme_constant_override("outline_size", maxi(4, font / 5))
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## Screen (canvas) position of ship i's token, shake included.
func _ship_screen(i: int) -> Vector2:
	var s: Sprite2D = board_view.ship_sprite(i)
	if s == null or not s.is_inside_tree():
		return Vector2.ZERO
	return s.get_global_transform_with_canvas() * (s.offset * 1.0)


func world_to_screen(w: Vector2) -> Vector2:
	if not board_view.is_inside_tree():
		return w
	return board_view.get_global_transform_with_canvas() * w


func hex_screen_size() -> float:
	return board_view.HEX_SIZE * board_view.get_global_transform_with_canvas().get_scale().x


# ---------------------------------------------------------------- nodes

func _ensure_nodes() -> void:
	if board_view == null or board_view.overlay_root == null:
		return
	if _fx_under == null or not is_instance_valid(_fx_under):
		_fx_under = Node2D.new()
		_fx_under.name = "PlaybackUnder"
		board_view.overlay_root.add_child(_fx_under)
	if _fx_over == null or not is_instance_valid(_fx_over):
		_fx_over = Node2D.new()
		_fx_over.name = "PlaybackOver"
		_fx_over.z_index = 20   # above the ship tokens
		board_view.overlay_root.add_child(_fx_over)


func _build_ui() -> void:
	_screen_layer = CanvasLayer.new()
	_screen_layer.layer = 1
	add_child(_screen_layer)
	_screen_root = Control.new()
	_screen_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_screen_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_screen_layer.add_child(_screen_root)

	_ui_layer = CanvasLayer.new()
	_ui_layer.layer = 3
	add_child(_ui_layer)
	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.theme = UiTheme.get_theme()
	_ui_layer.add_child(root)

	_banner = _label("", 40, Color(1, 0.93, 0.75))
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_banner.offset_top = 90
	_banner.add_theme_constant_override("outline_size", 10)
	_banner.visible = false
	root.add_child(_banner)

	_bar = UiTheme.panel()
	_bar.name = "PlaybackBar"
	_bar.anchor_left = 0.5
	_bar.anchor_right = 0.5
	_bar.anchor_top = 1.0
	_bar.anchor_bottom = 1.0
	_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_bar.offset_bottom = -14
	_bar.visible = false
	root.add_child(_bar)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	_bar.add_child(h)
	_bar_label = Label.new()
	_bar_label.custom_minimum_size = Vector2(230, 0)
	h.add_child(_bar_label)
	var group := ButtonGroup.new()
	for k in [[Speed.NORMAL, "1x"], [Speed.FAST, "2x"], [Speed.INSTANT, "Instant"]]:
		var b := Button.new()
		b.text = k[1]
		b.toggle_mode = true
		b.button_group = group
		b.focus_mode = Control.FOCUS_NONE
		b.tooltip_text = "Playback speed (keys 1 / 2 / 3)"
		b.pressed.connect(set_speed.bind(k[0]))
		h.add_child(b)
		_speed_buttons.append(b)
	_step_check = CheckBox.new()
	_step_check.text = "Pause each tick"
	_step_check.focus_mode = Control.FOCUS_NONE
	_step_check.tooltip_text = "Wait for Continue between ticks (P). Ignored in all-bot games."
	_step_check.toggled.connect(_on_step_toggled)
	h.add_child(_step_check)
	_continue_button = Button.new()
	_continue_button.text = "Continue"
	_continue_button.focus_mode = Control.FOCUS_NONE
	_continue_button.tooltip_text = "Next tick (Space)"
	_continue_button.pressed.connect(continue_playback)
	h.add_child(_continue_button)
	var skip := Button.new()
	skip.text = "Skip turn"
	skip.focus_mode = Control.FOCUS_NONE
	skip.tooltip_text = "Jump to the end of this turn (Enter)"
	skip.pressed.connect(skip_turn)
	h.add_child(skip)


func _on_step_toggled(on: bool) -> void:
	step_mode = on
	Settings.set_value("gameplay", "pause_each_tick", on)
	_refresh_bar()


func _refresh_bar(tick: int = -2) -> void:
	if _bar == null:
		return
	if tick != -2:
		_bar_label.text = "Turn %d   Tick %d / 3" % [m.turn, tick + 1] if tick >= 0 else "Turn %d" % m.turn
	for k in range(_speed_buttons.size()):
		_speed_buttons[k].set_pressed_no_signal(k == speed)
	_step_check.set_pressed_no_signal(step_mode)
	_continue_button.disabled = not _waiting_continue


func _unhandled_input(event: InputEvent) -> void:
	if not playing:
		return
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_SPACE:
			continue_playback()
		KEY_ENTER, KEY_KP_ENTER:
			skip_turn()
		KEY_1:
			set_speed(Speed.NORMAL)
		KEY_2:
			set_speed(Speed.FAST)
		KEY_3:
			set_speed(Speed.INSTANT)
		KEY_P:
			_on_step_toggled(not step_mode)
		_:
			return
	get_viewport().set_input_as_handled()


## Card pop-ups follow their ships but must not cover each other: place
## each above its ship, then push overlapping ones apart sideways.
func _process(_delta: float) -> void:
	if _popups.is_empty():
		return
	var pops: Array = []
	for i in _popups:
		var f = _popups[i]
		if is_instance_valid(f) and f.is_inside_tree():
			f.update_position()
			pops.append(f)
	if pops.size() < 2:
		return
	var vp: Vector2 = _screen_root.get_viewport_rect().size
	for _iter in range(8):
		var moved := false
		for a in range(pops.size()):
			for b in range(a + 1, pops.size()):
				var ra: Rect2 = _visual_rect(pops[a]).grow(4.0)
				var rb: Rect2 = _visual_rect(pops[b]).grow(4.0)
				if not ra.intersects(rb):
					continue
				var push := minf(ra.end.x, rb.end.x) - maxf(ra.position.x, rb.position.x)
				var left = pops[a] if ra.get_center().x <= rb.get_center().x else pops[b]
				var right = pops[b] if left == pops[a] else pops[a]
				left.position.x -= push * 0.5 + 1.0
				right.position.x += push * 0.5 + 1.0
				moved = true
		for f in pops:
			f.position.x = clampf(f.position.x, 4.0, maxf(4.0, vp.x - f.size.x - 4.0))
		if not moved:
			break


## On-screen rectangle of a Control, its scale (around the pivot) included.
func _visual_rect(c: Control) -> Rect2:
	var sz := c.size * c.scale
	var pos := c.position + c.pivot_offset - c.pivot_offset * c.scale
	return Rect2(pos, sz)


# ---------------------------------------------------------------- inner classes

## A screen-space Control that stays above a ship token (ship >= 0) or a
## board position (world), `gap` hexes above it plus `lift` pixels.
class _Follow extends Control:
	var pb
	var ship := -1
	var world := Vector2.ZERO
	var gap := 0.5
	var lift := 0.0
	## Positioned by the playback node (card pop-ups are spread apart there).
	var managed := false

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _process(_delta: float) -> void:
		if not managed:
			update_position()

	func update_position() -> void:
		if pb == null or pb.board_view == null or not is_inside_tree():
			return
		var anchor: Vector2 = pb._ship_screen(ship) if ship >= 0 else pb.world_to_screen(world)
		var p := anchor - Vector2(size.x * 0.5, size.y) - Vector2(0, pb.hex_screen_size() * gap + lift)
		# Keep it on screen.
		var vp := get_viewport_rect().size
		p.x = clampf(p.x, 4.0, maxf(4.0, vp.x - size.x - 4.0))
		p.y = clampf(p.y, 4.0, maxf(4.0, vp.y - size.y - 4.0))
		position = p


## Filled hexes (firing arcs, boarding reach).
class _HexFlash extends Node2D:
	var cells: Array = []
	var color := Color(0.95, 0.2, 0.15)

	func _draw() -> void:
		for c in cells:
			var centre := Hex.to_pixel(c, 112.0)
			var pts := PackedVector2Array()
			for k in range(6):
				var a := deg_to_rad(60.0 * k)
				pts.append(centre + Vector2(cos(a), sin(a)) * 106.0)
			draw_colored_polygon(pts, Color(color, 0.38))
			pts.append(pts[0])
			draw_polyline(pts, Color(color, 0.95), 5.0)


## A cannonball.
class _Ball extends Node2D:
	func _draw() -> void:
		draw_circle(Vector2(3, 4), 11.0, Color(0, 0, 0, 0.35))
		draw_circle(Vector2.ZERO, 10.0, Color(0.12, 0.12, 0.14))
		draw_circle(Vector2(-3, -3), 3.5, Color(0.6, 0.6, 0.65))


## Expanding burst (filled) or ring; `t` goes 0 -> 1.
class _Blast extends Node2D:
	var color := Color.ORANGE
	var radius := 60.0
	var ring := false
	var t := 0.0:
		set(v):
			t = v
			queue_redraw()

	func _draw() -> void:
		var r := radius * (0.25 + 0.75 * t)
		var a := 1.0 - t
		if ring:
			draw_arc(Vector2.ZERO, r, 0, TAU, 48, Color(color, a * 0.9), 6.0)
			draw_arc(Vector2.ZERO, r * 0.65, 0, TAU, 40, Color(color, a * 0.6), 4.0)
		else:
			draw_circle(Vector2.ZERO, r, Color(color, a * 0.75))
			draw_circle(Vector2.ZERO, r * 0.55, Color(1, 1, 0.85, a * 0.9))
