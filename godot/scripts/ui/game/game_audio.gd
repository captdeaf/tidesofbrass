extends Node
## Game sounds that belong to no single panel (M5 audio). A non-visual panel
## under Panels in game.tscn; reads controller signals only (hot-seat,
## online and the tutorial share them). Playback, market, planning and
## choice sounds live in their panels; common/sfx.gd plays everything.
##
##   turn_started            turn_start (once per turn number, never per handoff)
##   choice_requested        choice_open (only sent to a local human, after
##                           the handoff in hot-seat)
##   shopping_requested(i)   income, once per turn and shopper: coin_gain when
##                           i has coin, plus catch_up_coin when i's hull is
##                           at or under Match.CATCH_UP_HULL (the HUD then
##                           shows the coin; both are public)
##   events_logged           player_removed -> notify
##   game_over(winners)      game_over_win if a local human won (hot-seat: any
##                           human seat; online: this client's seat), else
##                           game_over_lose
##   online notice           notify
##   online lock-ins         a soft notify when another seat locks in (the
##                           waiting list shows it to everyone anyway); only
##                           while nothing is being played back, never for
##                           this client's own seat (its planning panel plays
##                           lock_in), and never in hot-seat, where a sound
##                           for another player's plan would give away timing
## Privacy: nothing here reacts to a plan, a hand or a private event.
## Use via: const GameAudio = preload("res://scripts/ui/game/game_audio.gd")

const Sfx = preload("res://scripts/ui/common/sfx.gd")
const Match = preload("res://scripts/core/match.gd")

const LOCK_NOTIFY_DB := -8.0

var controller
var _last_turn := -1
var _income_heard := {}      # "turn:player" -> true
var _over := false
var _lock_step := ""         # online: the step _locked_seen belongs to
var _locked_seen: Array = []


func setup(ctrl, _bv) -> void:
	controller = ctrl
	controller.turn_started.connect(_on_turn_started)
	controller.choice_requested.connect(func(_i, _c): Sfx.play("choice_open"))
	controller.shopping_requested.connect(_on_shopping)
	controller.events_logged.connect(_on_logged)
	controller.game_over.connect(_on_game_over)
	if controller.has_signal("notice"):
		controller.notice.connect(func(_t): Sfx.play("notify"))
	if controller.has_signal("online_changed"):
		controller.online_changed.connect(_check_lock_ins)
		controller.state_changed.connect(_check_lock_ins)


func _on_turn_started(turn: int) -> void:
	if turn == _last_turn:
		return
	_last_turn = turn
	Sfx.play("turn_start")


func _on_shopping(i: int) -> void:
	var m = controller.m
	if m == null or i < 0 or i >= m.players.size():
		return
	var key := "%d:%d" % [int(m.turn), i]
	if _income_heard.has(key):
		return
	_income_heard[key] = true
	var p = m.players[i]
	if int(p.coin) > 0:
		Sfx.play("coin_gain")
	if p.alive and int(p.hull) <= Match.CATCH_UP_HULL:
		Sfx.play("catch_up_coin", {"delay": 0.35})


func _on_logged(events: Array) -> void:
	for e in events:
		if str(e.get("type", "")) == "player_removed":
			Sfx.play("notify")


func _on_game_over(winners: Array) -> void:
	if _over:
		return
	_over = true
	Sfx.play("game_over_win" if local_won(winners) else "game_over_lose")


## The seats this screen plays: online, this client's seat; hot-seat (and
## the tutorial), every human seat.
func local_seats() -> Array:
	if controller == null:
		return []
	if controller.has_signal("online_changed"):
		var s := int(controller.get("seat"))
		return [s] if s >= 0 else []
	var out := []
	for i in range(controller.seats.size()):
		if controller.is_human(i):
			out.append(i)
	return out


func local_won(winners: Array) -> bool:
	var mine := local_seats()
	for w in winners:
		if int(w) in mine:
			return true
	return false


## Online only: a soft notify for each other seat that newly shows as
## locked in for the current step, while nothing is being played back.
func _check_lock_ins() -> void:
	if controller == null or controller.get("s") == null or controller.finished:
		return
	if not controller.presentation_idle():
		return
	var s = controller.s
	if s.m == null:
		return
	var step := "%s|%d|%d" % [str(s.phase()), int(s.m.turn), int(s.m.next_tick())]
	var locked: Array = controller.locked_in()
	if step != _lock_step:
		_lock_step = step
		_locked_seen = locked.duplicate()
		return
	for i in locked:
		if i in _locked_seen:
			continue
		_locked_seen.append(i)
		if int(i) != int(controller.seat):
			Sfx.play("notify", {"volume_db": LOCK_NOTIFY_DB})
