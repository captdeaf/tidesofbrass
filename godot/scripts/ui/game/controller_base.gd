extends Node
## What every game controller shares: the seam the panels talk to (signals,
## readable state, answer methods) and the helpers that don't depend on how
## the match is driven. Two controllers extend it:
##   GameController   (game/game_controller.gd)   hot-seat: owns the Match, runs the loop, bots
##   OnlineController (online/online_controller.gd) M4: a NetSession drives the Match
## Panels only use what is declared here (see scripts/ui/README.md), so the
## same panels serve both. No rules here.
## Use via: const ControllerBase = preload("res://scripts/ui/game/controller_base.gd")

const Hex = preload("res://scripts/core/hex.gd")
const EventFilter = preload("res://scripts/ui/game/event_filter.gd")

const SEAT_HUMAN := "human"

## A human must act: show the pass-the-device cover for player i.
## reason: "plan" | "choice". (Hot-seat only; never emitted online.)
signal handoff_requested(player: int, reason: String)
signal placement_requested(player: int)
signal plan_requested(player: int)
## `choice` holds the player's PRIVATE free hand cards (`cards`) for Change
## Orders: show it only to that player (after the handoff, hot-seat).
## Keys: player, tick, kind ("replan"), card, slots, cards, answered.
signal choice_requested(player: int, choice: Dictionary)
## Public events (private_to removed) to animate. Answer with playback_done().
signal playback_requested(events: Array)
signal shopping_requested(player: int)
## Public events for logs: everything played back plus history-only events
## (place, buy, market_reshuffle, market_refill, player_removed, game_over).
signal events_logged(events: Array)
## Something in the match changed (hull, coin, positions, market, phase...).
## While `playback_view` is set, panels showing hull / status / coin should
## draw it instead of the match.
signal state_changed
## Playback has just shown this public event (damage, sink) on the
## board: panels drawing `playback_view` may apply it (hull ticks down).
signal playback_shown(event: Dictionary)
## Whom the game is waiting for. kind: "placement" | "handoff" | "plan" |
## "choice" | "playback" | "shopping" | "" (nobody local, e.g. bots thinking,
## other players online, game over).
signal waiting_changed(kind: String, player: int)
## A request was answered (kind as above). Panels close themselves on this.
signal request_closed(kind: String, player: int)
signal turn_started(turn: int)
signal game_over(winners: Array)
## The game cannot go on: the loop has stopped (`finished` is true,
## `aborted` holds the message). The HUD shows it.
signal game_aborted(message: String)
## A bot seat started (on = true) or stopped thinking.
signal thinking_changed(player: int, on: bool)
## The controller's Match object was replaced (online: a rejoin rebuilt it
## from the log). Holders of `m` must re-read controller.m.
signal match_replaced(m)

var m = null                     # the Match (read-only for panels!)
var config: Dictionary = {}
var seats: Array = []            # seat kind per player index ("human", "normal", ...)
## Players whose bot is thinking now: player index -> true.
var thinking: Dictionary = {}
var waiting_kind: String = ""
var waiting_player: int = -1
var running := false
var finished := false
## Why the loop stopped early ("" = it did not).
var aborted := ""
## While a playback segment is pending or playing: the view from BEFORE the
## events being played. {} otherwise.
var playback_view: Dictionary = {}
## The end screen offers "Rematch" (hot-seat only).
var can_rematch := true

var _history_seen := 0


## "Human", "Easy bot", "Normal bot", "Hard bot", "Random bot".
static func seat_label(kind: String) -> String:
	return "Human" if kind == SEAT_HUMAN else "%s bot" % kind.capitalize()


func seat_kind(i: int) -> String:
	return seats[i] if i >= 0 and i < seats.size() else ""


func is_thinking(i: int) -> bool:
	return thinking.has(i)


func is_human(i: int) -> bool:
	return i >= 0 and i < seats.size() and seats[i] == SEAT_HUMAN


func human_count() -> int:
	return seats.count(SEAT_HUMAN)


## True when more than one human shares the screen, so private screens
## (hand, plan, choices) must be covered between them.
func needs_handoff() -> bool:
	return human_count() > 1


func player_name(i: int) -> String:
	return "%s%s" % [m.players[i].color, "" if is_human(i) else " (%s)" % seat_label(seat_kind(i))]


## The turn of what the screen shows now (for logs: "sunk on turn N").
## Hot-seat: the match's turn. Online the match may be further on than the
## playback.
func shown_turn() -> int:
	return int(m.turn)


## Player i's own plan as that player may see it (3 card ids, "" = drift).
## Hot-seat: the match knows it (player_view(i).me.plan).
func own_plan_view(i: int) -> Array:
	return m.player_view(i).get("me", {}).get("plan", ["", "", ""]).duplicate()


## Player i's plan as it will be after `answer` (Change Orders), for the
## preview. Hot-seat: the core's m.plan_after_answer().
func plan_after_answer(i: int, answer: Dictionary) -> Array:
	return m.plan_after_answer(i, answer)


## Called by the playback as it shows a public event (damage, sink).
func report_shown(e: Dictionary) -> void:
	if not playback_view.is_empty():
		playback_shown.emit(e)


func _set_waiting(kind: String, i: int) -> void:
	waiting_kind = kind
	waiting_player = i
	waiting_changed.emit(kind, i)


func _set_thinking(i: int, on: bool) -> void:
	if on == thinking.has(i):
		return
	if on:
		thinking[i] = true
	else:
		thinking.erase(i)
	thinking_changed.emit(i, on)


## Emits events_logged for public history entries not logged yet (up to
## `upto`, default all).
func _log_new_history(upto: int = -1) -> void:
	var end: int = m.history.size() if upto < 0 else mini(upto, m.history.size())
	if _history_seen >= end:
		return
	var fresh: Array = m.history.slice(_history_seen, end)
	_history_seen = end
	var pub := EventFilter.public(m, fresh)
	if not pub.is_empty():
		events_logged.emit(pub)


## A legal default placement for player i: the home hex nearest the board's
## centre line of its edge, facing the neighbour closest to the centre.
## This only picks an input; the match checks it. [] when player i has
## no legal hex.
func bot_placement(i: int) -> Array:
	var cells: Array = m.placement_cells(i)
	if cells.is_empty():
		return []
	var best: Vector2i = cells[0]
	var best_d := INF
	var centroid := Vector2.ZERO
	for c in cells:
		centroid += Vector2(c)
	centroid /= cells.size()
	for c in cells:
		var d := (Vector2(c) - centroid).length_squared() + 0.01 * Hex.distance(c)
		if d < best_d:
			best_d = d
			best = c
	return [best, facing_toward_centre(best)]


## The facing whose next hex is closest to the centre (a sensible default).
static func facing_toward_centre(c: Vector2i) -> int:
	var best := 0
	var best_d := INF
	var target := Hex.to_pixel(Vector2i.ZERO, 1.0)
	for f in range(6):
		var d := Hex.to_pixel(c + Hex.dir(f), 1.0).distance_to(target)
		if d < best_d:
			best_d = d
			best = f
	return best
