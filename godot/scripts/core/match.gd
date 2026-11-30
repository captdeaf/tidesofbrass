extends RefCounted
## One game of Tides of Brass: setup, turn flow, market and victory.
## Pure rules code (no Nodes). The UI, AI and netcode all drive a match through
## this API, so the same seed + the same plans + the same purchases always give
## the same result (needed for async play and replays).
##
## Setup: create() places every Flagship automatically. With
## create(..., manual_placement = true) the match starts in Phase.PLACEMENT:
##   while current_placer() >= 0: place_ship(current_placer(), pos, facing)
## Turn flow:
##   start_turn() -> submit_plan() for each player -> resolve_turn()
##   -> while is_choosing(): answer_choice() for each pending_choices() entry,
##      then resolve_turn() again to continue the turn
##   -> market: buy()/finish_shopping() in shopping_order() -> end_turn()
## Every successful input is appended to `actions` (a JSON-safe log; see
## "Action log" below). Match.from_actions(log) rebuilds the match from it,
## and to_dict() is a JSON-safe snapshot of the whole state.
## Use via: const Match = preload("res://scripts/core/match.gd")

const Hex = preload("res://scripts/core/hex.gd")
const CardDB = preload("res://scripts/core/card_db.gd")
const Board = preload("res://scripts/core/board.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
const TickResolver = preload("res://scripts/core/tick_resolver.gd")

const MARKET_ROW_SIZE := 5
const LOG_VERSION := 5           # format and rules of the `actions` log (see "Action log"); 5 = rules v0.28 (hull 12, catch-up at 6, Heavy Broadside 3, Hard to Port/Starboard 1 coin)
const MAX_JSON_INT := 9007199254740992  # 2^53: larger ints don't survive a JSON round trip
const TURN_LIMIT := 15  # optional rule; see docs/RULES.md "Victory"
const CATCH_UP_HULL := 6  # +1 coin at income while hull <= this (rules "Income"; v0.28, was 4)

enum Phase { PLANNING, RESOLVED, MARKET, GAME_OVER, CHOOSING, PLACEMENT }

## Action types that open a player choice after the Act step of their tick.
## Rules v0.27: only Change Orders ("replan"); Spy and Scrap were cut.
const CHOICE_KINDS := ["replan"]

var db
var board
var rng := RandomNumberGenerator.new()
var players: Array = []
var market_deck: Array = []   # top = last element
var market_row: Array = []
var market_discard: Array = [] # played market cards; reshuffled into market_deck as soon as it is empty
var mines: Dictionary = {}    # Vector2i -> {armed: bool, damage: int}
var turn: int = 0
var first_buyer: int = 0
var phase: int = Phase.PLANNING
var history: Array = []       # every event (outputs), in order
var actions: Array = []       # every successful input, in order (see "Action log")
## Optional turn-15 limit. Part of the match config: set it right after
## create(), before any input; later changes are refused (push_error), since
## the action log replays it from the start.
var use_turn_limit := false:
	set(value):
		if value == use_turn_limit:
			return
		if actions.size() > 1:
			push_error("use_turn_limit: set it before the first action (it is part of the match config)")
			return
		use_turn_limit = value
		if not actions.is_empty():
			actions[0]["use_turn_limit"] = value
## False once the match was changed through an unchecked helper (place() or
## auto_place() called from outside), so the action log no longer reproduces
## it. Direct edits of state (tests do this) can't be detected.
var replayable := true
var _shopping_done: Dictionary = {}
var _next_tick: int = 0          # tick to resolve next when a paused turn resumes
var _choices: Dictionary = {}    # player index -> open choice (see _make_choice)
var _placed: Array = []          # player indices that placed, in placement order (manual placement)


## Create a match. player_count 2..6, map "blank" | "map1" | "map2" | "map3".
## manual_placement = false: every Flagship is auto-placed (see auto_place()).
## manual_placement = true: ships start unplaced and the match is in
## Phase.PLACEMENT until every player has called place_ship().
static func create(player_count: int, map: String = "map1", match_seed: int = 1, card_db = null,
		manual_placement: bool = false):
	var m = load("res://scripts/core/match.gd").new()
	m.setup(player_count, map, match_seed, card_db, manual_placement)
	return m


func setup(player_count: int, map: String, match_seed: int, card_db = null,
		manual_placement: bool = false) -> void:
	assert(player_count >= 2 and player_count <= 6, "2 to 6 players")
	rng.seed = match_seed
	db = card_db if card_db != null else CardDB.load_default()
	board = Board.load_map(map)
	history.clear()
	mines.clear()
	market_discard.clear()
	_choices.clear()
	_shopping_done.clear()
	_next_tick = 0
	replayable = true
	actions = []
	use_turn_limit = false  # actions is empty here, so this is never refused
	# Big seeds are stored as a decimal string so they survive JSON exactly.
	var seed_entry = match_seed if absi(match_seed) < MAX_JSON_INT else str(match_seed)
	actions = [{"type": "config", "log_version": LOG_VERSION, "player_count": player_count,
		"map": map, "seed": seed_entry, "manual_placement": manual_placement,
		"use_turn_limit": false, "cards_version": str(db.version)}]
	players.clear()
	var seats: Array = board.seats_for(player_count)
	for i in range(player_count):
		var p = PlayerState.new()
		p.index = i
		p.color = seats[i]
		# Rules v0.26: no deck; the hand is the 6 starters (never shuffled).
		p.hand = db.starter_hand()
		players.append(p)
		if not manual_placement:
			_auto_place(p)
	market_deck = db.market_deck()
	PlayerState.shuffle(market_deck, rng)
	market_row.clear()
	_settle_market()
	# Rules: Flagships are placed clockwise from Red; the last to place is First Buyer.
	# placement_order() is seat order, so this is the last player who placed.
	# (Manual placement sets it again when the last ship is placed.)
	first_buyer = player_count - 1
	turn = 0
	_placed.clear()
	phase = Phase.PLACEMENT if manual_placement else Phase.PLANNING


## Default placement: a middle hex of the home edge, one row in, facing the centre.
## Used by create() unless manual_placement is set. Calling it yourself is an
## unchecked, unrecorded change (sets replayable = false).
func auto_place(p) -> void:
	replayable = false
	_auto_place(p)


func _auto_place(p) -> void:
	var cells: Array = board.home_cells[p.color]
	var inner: Array = []
	for c in cells:
		if Hex.distance(c) == board.radius - 1:
			inner.append(c)
	if inner.is_empty():
		inner = cells
	var best: Vector2i = inner[0]
	for c in inner:
		if _edge_middle_score(c, cells) < _edge_middle_score(best, cells):
			best = c
	_put(p.index, best, _facing_towards_centre(best))


## Unchecked placement anywhere on the board (no turn, edge or phase checks).
## For auto_place(), tests and scripted scenarios only; real setup with player
## input goes through place_ship(). Not recorded in history or actions, so it
## sets replayable = false.
func place(player_index: int, pos: Vector2i, facing: int) -> void:
	replayable = false
	_put(player_index, pos, facing)


func _put(player_index: int, pos: Vector2i, facing: int) -> void:
	var p = players[player_index]
	assert(board.is_valid(pos) and not board.is_island(pos), "Bad placement")
	p.pos = pos
	p.facing = posmod(facing, 6)


# ---------------------------------------------------------------- placement
#
# Rules (Setup step 3): going clockwise from Red, each player places their
# Flagship in any hex of their home edge, facing any direction; the last
# player to place gets the First Buyer token. Placement is public and uses
# no randomness, so a manual setup consumes Match.rng exactly like auto.

## Player indices in placement order: clockwise from Red. board.seats_for()
## lists the seat colours clockwise starting at Red (Red, Orange, Yellow,
## Blue, Green, Purple, skipping unused seats), and player i sits at seat i,
## so this is simply 0..n-1.
func placement_order() -> Array:
	return range(players.size())


## Whose turn it is to place, or -1 when not in the placement phase.
func current_placer() -> int:
	if phase != Phase.PLACEMENT:
		return -1
	var order := placement_order()
	if _placed.size() >= order.size():
		return -1
	return order[_placed.size()]


## Legal hexes for player i's Flagship: their home edge minus islands and
## hexes holding an already placed ship. [] outside the placement phase or if
## player i has already placed (it may be called for a player who is waiting,
## e.g. to preview their edge).
func placement_cells(player_index: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if phase != Phase.PLACEMENT or player_index < 0 or player_index >= players.size():
		return out
	if player_index in _placed:
		return out
	for c in board.home_cells[players[player_index].color]:
		if board.is_island(c) or _placed_ship_at(c) >= 0:
			continue
		out.append(c)
	return out


## Place player i's Flagship during Phase.PLACEMENT. pos: Vector2i or [q, r]
## (whole floats from JSON accepted); facing 0..5 (int or whole float).
## Returns "" or an error; an invalid call changes nothing. Recorded in
## history as {"type": "place", "player", "pos": [q, r], "facing"}.
## After the last player places, first_buyer is set to that player and the
## phase becomes PLANNING (ready for start_turn()).
func place_ship(player_index, pos, facing) -> String:
	var err := place_error(player_index, pos, facing)
	if err != "":
		return err
	var i := _to_int(player_index)
	var c: Vector2i = _to_cell(pos)
	var f := _to_int(facing)
	_put(i, c, f)
	_placed.append(i)
	history.append({"type": "place", "player": i, "pos": [c.x, c.y], "facing": f})
	actions.append({"type": "place", "player": i, "pos": [c.x, c.y], "facing": f})
	if _placed.size() == players.size():
		first_buyer = i
		phase = Phase.PLANNING
	return ""


## "" if place_ship(player_index, pos, facing) would accept these arguments
## now, else the error it would return. Same argument types as place_ship().
## No side effects, nothing logged (netcode: check a remote input first).
func place_error(player_index, pos, facing) -> String:
	if phase != Phase.PLACEMENT:
		return "Not the placement phase"
	if not _is_whole(player_index):
		return "No such player"
	var i := _to_int(player_index)
	if i < 0 or i >= players.size():
		return "No such player"
	if i != current_placer():
		return "Not your turn to place"
	var cell = _to_cell(pos)
	if cell == null:
		return "Bad position"
	var c: Vector2i = cell
	if not _is_whole(facing):
		return "Facing must be 0 to 5"
	var f := _to_int(facing)
	if f < 0 or f > 5:
		return "Facing must be 0 to 5"
	if not board.is_valid(c) or not (c in board.home_cells[players[i].color]):
		return "Not a hex of your home edge"
	if board.is_island(c):
		return "Can't place on an island"
	if _placed_ship_at(c) >= 0:
		return "Hex is occupied"
	return ""


## Vector2i, or [q, r] of ints / whole floats, as a Vector2i; null if malformed.
func _to_cell(v):
	if typeof(v) == TYPE_VECTOR2I:
		return v
	if typeof(v) != TYPE_ARRAY or v.size() != 2:
		return null
	if not _is_whole(v[0]) or not _is_whole(v[1]):
		return null
	return Vector2i(int(v[0]), int(v[1]))


func _is_whole(v) -> bool:
	return typeof(v) == TYPE_INT or (typeof(v) == TYPE_FLOAT and v == floor(v))


func _placed_ship_at(c: Vector2i) -> int:
	for j in _placed:
		if players[j].pos == c:
			return j
	return -1


func alive_players() -> Array:
	var out := []
	for p in players:
		if p.alive:
			out.append(p)
	return out


# ---------------------------------------------------------------- planning

## Start the next turn (rules v0.26: there is no draw; every card a player
## owns is already in hand). Clears last turn's plan, coin and turn-long
## statuses. Refused (push_error, nothing changes) while placing, choosing or
## after the game is over.
func start_turn() -> void:
	var err := _start_turn_error()
	if err != "":
		push_error("start_turn(): " + err)
		return
	turn += 1
	for p in alive_players():
		p.reset_turn_state()
	phase = Phase.PLANNING
	actions.append({"type": "start_turn", "turn": turn})


func _start_turn_error() -> String:
	if phase == Phase.CHOOSING:
		return "choices are still pending; answer them and call resolve_turn()"
	if phase == Phase.PLACEMENT:
		return "Flagships are still being placed; see place_ship()"
	if phase == Phase.GAME_OVER:
		return "the game is over"
	return ""


## plan: 3 entries, each a card id from the player's hand or "" to drift.
## Returns "" on success or an error message.
## A later call replaces the earlier plan (both are recorded in `actions`).
func submit_plan(player_index: int, plan: Array) -> String:
	var err := plan_error(player_index, plan)
	if err != "":
		return err
	var p = players[player_index]
	p.plan = plan.duplicate()
	actions.append({"type": "plan", "turn": turn, "player": player_index, "plan": plan.duplicate(),
		"private_to": player_index})
	return ""


## "" if submit_plan(player_index, plan) would accept this plan now, else the
## error it would return. No side effects, nothing logged.
func plan_error(player_index: int, plan: Array) -> String:
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	var p = players[player_index]
	if phase == Phase.CHOOSING:
		return "The turn is resolving"
	if phase == Phase.PLACEMENT:
		return "Flagships are still being placed"
	if phase == Phase.GAME_OVER:
		return "The game is over"
	if not p.alive:
		return "Player is sunk"
	if plan.size() != PlayerState.TICKS:
		return "Plan needs exactly 3 slots"
	var hand_copy: Array = p.hand.duplicate()
	for id in plan:
		if typeof(id) != TYPE_STRING:
			return "Plan slots must be card ids or \"\""
		if id == "":
			continue
		if not (id in hand_copy):
			return "Card %s is not in hand" % id
		hand_copy.erase(id)
	return ""


func all_plans_submitted() -> bool:
	# A plan of three drifts is legal, so "submitted" is tracked by the caller
	# (UI/netcode). This helper exists for symmetry and future lock-in state.
	return phase == Phase.PLANNING


# ---------------------------------------------------------------- resolving

## Resolve ticks 1-3. Returns the events for playback.
## If a tick opens player choices (Change Orders), resolving pauses after
## that tick: is_choosing() becomes true and the events so far are returned.
## Answer every pending choice with answer_choice(), then call resolve_turn()
## again: it applies all answers together and continues with the next tick.
## While some choice is unanswered, calling it returns [] and changes nothing.
func resolve_turn() -> Array:
	var events: Array = []
	var first_tick := 0
	if phase == Phase.CHOOSING and not pending_choices().is_empty():
		return events  # waiting for answers: not an error, nothing changes
	var err := _resolve_error()
	if err != "":
		push_error("resolve_turn(): " + err)
		return events
	actions.append({"type": "resolve_turn", "turn": turn})
	if phase == Phase.CHOOSING:
		_apply_choices(events)
		first_tick = _next_tick
	for t in range(first_tick, PlayerState.TICKS):
		var live_before := alive_players()
		var tick_events: Array = TickResolver.resolve_tick(self, t)
		events.append_array(tick_events)
		history.append_array(tick_events)
		_after_tick(live_before, t)
		if _check_game_over(events):
			break
		if _open_choices(t, live_before, events):
			_next_tick = t + 1
			phase = Phase.CHOOSING
			return events
	phase = Phase.MARKET if phase != Phase.GAME_OVER else Phase.GAME_OVER
	if phase == Phase.MARKET:
		_compute_income()
		_shopping_done.clear()
	return events


## "" if resolve_turn() would do something now, else why not.
func _resolve_error() -> String:
	match phase:
		Phase.PLACEMENT:
			return "Flagships are still being placed; see place_ship()"
		Phase.CHOOSING:
			if not pending_choices().is_empty():
				return "choices are still pending"
		Phase.MARKET:
			return "the turn is already resolved (market phase); call end_turn()"
		Phase.GAME_OVER:
			return "the game is over"
	return ""


## After tick t: the cards revealed this tick leave the hand and stay on the
## command mat (PlayerState.played) until clean-up in end_turn(). A ship that
## sank this tick is out: its hand leaves the game for good (rules v0.26
## "Victory"); its played cards stay on the mat for clean-up.
func _after_tick(live_before: Array, t: int) -> void:
	for p in live_before:
		var id: String = p.plan[t]
		if id != "":
			p.hand.erase(id)
			p.played.append(id)
		if not p.alive:
			p.hand.clear()


func _check_game_over(events: Array) -> bool:
	var live := alive_players()
	if live.size() <= 1:
		phase = Phase.GAME_OVER
		var e := {"type": "game_over", "winners": winners()}
		events.append(e)
		history.append(e)
		return true
	return false


# ---------------------------------------------------------------- choices
#
# Change Orders (action type "replan") needs a decision; since rules v0.27 it
# is the only choice (Intercepted Signals / Spy and Refit / Scrap were cut).
# Every choice opened by a tick is made after that tick's Act step; players
# answer without seeing each other's answers, and all answers take effect
# together when resolve_turn() continues (docs/RULES.md, "Choices").
#
# Answers are plain JSON-safe Dictionaries, and each final answer is recorded
# in history as {"type": "choice", turn, tick, player, kind, answer}. Feeding
# that `answer` back to answer_choice() replays the choice exactly:
#   {}                              decline (do nothing)
#   {"slot": s, "card": id}         put card id from hand in later slot s
#                                   (its card returns to hand)
# The choice and replan events carry "private_to": the player who may see
# them. They stay in history for replays. The public replan_slot event (rules
# v0.22) shows others which slot changed.
# Slots and ticks are 0-based (0, 1, 2), like PlayerState.plan.

## True while the turn is paused waiting for choices.
func is_choosing() -> bool:
	return phase == Phase.CHOOSING


## Open choices that still need an answer, ordered by player. Each entry is a
## copy of the choice (see choice_for()) WITHOUT the private field `answer`.
## Not fully public: `cards` lists that player's free hand cards.
func pending_choices() -> Array:
	var out := []
	if phase != Phase.CHOOSING:
		return out
	var keys := _choices.keys()
	keys.sort()
	for i in keys:
		if not _choices[i]["answered"]:
			var c: Dictionary = _choices[i].duplicate(true)
			c.erase("answer")
			out.append(c)
	return out


## The choice open for this player in the current pause, answered or not, or
## {} if none. Fields: player, tick, kind ("replan"), card (the card that
## opened it), answered, answer (so far), slots (later slot indices), cards
## (hand cards not planned later). `answer` is private to this player.
func choice_for(player_index: int) -> Dictionary:
	if phase != Phase.CHOOSING or not _choices.has(player_index):
		return {}
	return _choices[player_index].duplicate(true)


## Answer this player's open choice (formats above). Returns "" or an error;
## an invalid answer changes nothing. An answer completes the choice and
## cannot be changed.
func answer_choice(player_index: int, answer: Dictionary) -> String:
	var err := answer_error(player_index, answer)
	if err != "":
		return err
	var c: Dictionary = _choices[player_index]
	err = _answer_by_kind(c, answer)
	if err == "":
		# Logged normalised (ints): exactly the `answer` of the history
		# `choice` record.
		actions.append({"type": "choice", "turn": turn, "tick": c["tick"], "player": c["player"],
			"kind": c["kind"], "answer": c["answer"].duplicate(true), "private_to": c["player"]})
	return err


## "" if answer_choice(player_index, answer) would accept this answer now, else
## the error it would return. No side effects, nothing logged.
func answer_error(player_index: int, answer: Dictionary) -> String:
	if phase != Phase.CHOOSING:
		return "No choices are pending"
	if not _choices.has(player_index):
		return "No choice for this player"
	var c: Dictionary = _choices[player_index]
	if c["answered"]:
		return "Choice already answered"
	return _answer_by_kind(c.duplicate(true), answer)


## Validate `answer` and record it in choice c (c is changed only on success).
func _answer_by_kind(c: Dictionary, answer: Dictionary) -> String:
	match c["kind"]:
		"replan":
			return _answer_replan(c, answer)
	return "Unknown choice"


## Pure: player i's plan (a new Array of 3 slots) as it would be once `answer`
## to their open choice (Change Orders) is applied, without changing anything
## (not logged, the choice stays open). Uses the same validation and plan
## update as answer_choice() / resolve_turn(). Returns a copy of the current
## plan for a decline, an invalid answer, an already answered choice, or when
## no choice is open for i; [] for a bad player index.
func plan_after_answer(player_index: int, answer: Dictionary) -> Array:
	if player_index < 0 or player_index >= players.size():
		return []
	var plan: Array = players[player_index].plan.duplicate()
	if phase != Phase.CHOOSING or not _choices.has(player_index):
		return plan
	var c: Dictionary = _choices[player_index].duplicate(true)
	if c["answered"] or _answer_by_kind(c, answer) != "":
		return plan
	_apply_answer_to_plan(plan, c["kind"], c["answer"])
	return plan


## The plan change of a choice answer `a` (normalised, as stored in the
## choice), applied to `plan` in place. Shared by _apply_choices() and
## plan_after_answer().
static func _apply_answer_to_plan(plan: Array, kind: String, a: Dictionary) -> void:
	if kind == "replan" and a.has("slot"):
		plan[a["slot"]] = a["card"]


func _answer_replan(c: Dictionary, answer: Dictionary) -> String:
	var err := _check_keys(answer, ["slot", "card"])
	if err != "":
		return err
	if not answer.is_empty():
		if not (answer.has("slot") and answer.has("card")):
			return "Re-plan needs a slot and a card"
		var slot := _to_int(answer["slot"])
		if not (slot in c["slots"]):
			return "Can only re-plan a later slot"
		if typeof(answer["card"]) != TYPE_STRING or not (answer["card"] in c["cards"]):
			return "Card is not in hand (or is already planned)"
		c["answer"] = {"slot": slot, "card": answer["card"]}
	c["answered"] = true
	return ""


func _check_keys(answer: Dictionary, allowed: Array) -> String:
	for k in answer.keys():
		if not (k in allowed):
			return "Unexpected answer field: %s" % str(k)
	return ""


## Accepts ints and whole floats (JSON numbers parse as floats); else -1.
func _to_int(v) -> int:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_FLOAT and v == floor(v):
		return int(v)
	return -1


## After tick t: open a choice for every surviving player whose card this tick
## is a choice card that can still do something. Returns true if any opened.
func _open_choices(t: int, live_before: Array, events: Array) -> bool:
	_choices.clear()
	for p in live_before:
		if not p.alive:
			continue  # a ship that sank this tick is out; its choice is lost
		var id: String = p.plan[t]
		if id == "":
			continue
		var kind: String = db.get_card(id)["action"]["type"]
		if not (kind in CHOICE_KINDS):
			continue
		var c := _make_choice(p, t, kind, id)
		if c.is_empty():
			continue
		_choices[p.index] = c
		var e := {"type": "needs_choice", "tick": t, "player": p.index, "kind": kind, "card": id}
		events.append(e)
		history.append(e)
	return not _choices.is_empty()


## The choice dictionary, or {} when the card has nothing it could do
## (Change Orders in tick 3 or with no free hand card).
func _make_choice(p, t: int, kind: String, id: String) -> Dictionary:
	if kind != "replan":
		return {}
	var later: Array = range(t + 1, PlayerState.TICKS)
	var free := _free_hand_cards(p, t)
	if later.is_empty() or free.is_empty():
		return {}
	return {"player": p.index, "tick": t, "kind": kind, "card": id, "answered": false, "answer": {},
		"slots": later, "cards": free}


## Cards in hand that are not face down in a slot after tick t.
func _free_hand_cards(p, t: int) -> Array:
	var planned := []
	for s in range(t + 1, PlayerState.TICKS):
		if p.plan[s] != "":
			planned.append(p.plan[s])
	var out := []
	for id in p.hand:
		if id in planned:
			planned.erase(id)
		else:
			out.append(id)
	return out


## Apply every answer at once (in player order) and clear the choices.
func _apply_choices(events: Array) -> void:
	var keys := _choices.keys()
	keys.sort()
	for i in keys:
		var c: Dictionary = _choices[i]
		var p = players[i]
		var t: int = c["tick"]
		var a: Dictionary = c["answer"]
		# private_to: only player i may see this event (netcode must filter it
		# out for everyone else). Replays need it, so it stays in history.
		var out: Array = [{"type": "choice", "turn": turn, "tick": t, "player": i, "kind": c["kind"],
			"answer": a.duplicate(true), "private_to": i}]
		_apply_answer_to_plan(p.plan, c["kind"], a)
		if c["kind"] == "replan" and a.has("slot"):
			out.append({"type": "replan", "tick": t, "player": i, "slot": a["slot"], "card": a["card"],
				"private_to": i})
			# Public (rules v0.22): everyone sees that Change Orders was used
			# and on which slot, never which card.
			out.append({"type": "replan_slot", "tick": t, "player": i, "slot": a["slot"]})
		events.append_array(out)
		history.append_array(out)
	_choices.clear()


func _compute_income() -> void:
	for p in alive_players():
		var c: int = p.coin_earned
		for b in board.buoys("trade"):
			if _holds(p, b):
				c += 1
		c += _catch_up_coin(p)
		p.coin = c


## The catch-up coin in p's income (rules "Income", v0.28): 1 while hull <=
## CATCH_UP_HULL (a fixed threshold of 6 hull, not half of MAX_HULL), else 0.
## _compute_income() pays it and simulate_turn() reports it (`catch_up`).
func _catch_up_coin(p) -> int:
	return 1 if p.hull <= CATCH_UP_HULL else 0


func _holds(p, cell: Vector2i) -> bool:
	if Hex.distance(p.pos, cell) > 1:
		return false
	for q in alive_players():
		if q.index != p.index and Hex.distance(q.pos, cell) <= 1:
			return false
	return true


# ---------------------------------------------------------------- market

## Players shop one after another, clockwise from the First Buyer.
func shopping_order() -> Array:
	var order := []
	var n := players.size()
	for k in range(n):
		var i := (first_buyer + k) % n
		if players[i].alive:
			order.append(i)
	return order


## Whose shopping turn it is, or -1 when everyone has finished.
func current_shopper() -> int:
	if phase == Phase.CHOOSING or phase == Phase.PLACEMENT:
		return -1
	for i in shopping_order():
		if not _shopping_done.get(i, false):
			return i
	return -1


## "" if buy(player_index, row_index) would succeed now, otherwise the error
## buy() would return. No side effects, nothing logged (for the market UI).
func buy_error(player_index: int, row_index: int) -> String:
	if phase != Phase.MARKET:
		return "Not the market phase"
	if current_shopper() != player_index:
		return "Not your turn to shop"
	if row_index < 0 or row_index >= market_row.size():
		return "No card there"
	if players[player_index].coin < int(db.get_card(market_row[row_index])["cost"]):
		return "Not enough coin"
	return ""


## Buy the card at market_row[row_index]. Returns "" or an error (buy_error()).
func buy(player_index: int, row_index: int) -> String:
	var err := buy_error(player_index, row_index)
	if err != "":
		return err
	var id: String = market_row[row_index]
	var p = players[player_index]
	p.coin -= int(db.get_card(id)["cost"])
	p.hand.append(id)  # rules v0.26: straight into the hand (playable next turn)
	market_row.remove_at(row_index)
	_settle_market()
	history.append({"type": "buy", "turn": turn, "player": player_index, "card": id})
	actions.append({"type": "buy", "turn": turn, "player": player_index, "row": row_index, "card": id})
	return ""


## Mark this player as done shopping. Returns "" or an error (only allowed in
## the market phase; refused while the turn is still resolving or choosing).
func finish_shopping(player_index: int) -> String:
	var err := finish_shopping_error(player_index)
	if err != "":
		return err
	_shopping_done[player_index] = true
	actions.append({"type": "finish_shopping", "turn": turn, "player": player_index})
	return ""


## "" if finish_shopping(player_index) would succeed now, else its error. No
## side effects. Note: it does not require player_index to be the current
## shopper (a player may pass early); netcode should only accept it from
## that player's own seat.
func finish_shopping_error(player_index: int) -> String:
	if phase != Phase.MARKET:
		return "Not the market phase"
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	return ""


## Settle the market (rules v0.25), after every step that changes it: setup,
## a purchase and clean-up. Deterministic:
## 1. If the market deck is empty and the market discard is not, the discard
##    is shuffled once (Match.rng) to become the new market deck (logged as
##    `market_reshuffle`), even when the row is full.
## 2. Empty row slots are filled from the top of the deck, left to right
##    (the row is kept packed, so new cards are appended at the end). If the
##    deck runs out part-way, step 1 runs again; when the deck and the discard
##    are both empty, the remaining slots stay empty.
## Full slots are never swept. log_refill = true records the filled slots as
## a `market_refill` history event (clean-up); a purchase's refill is implied
## by its `buy` event and setup's deal is not logged.
func _settle_market(log_refill: bool = false) -> void:
	if market_deck.is_empty() and not market_discard.is_empty():
		_reshuffle_market_discard()
	var slots := []
	var cards := []
	while market_row.size() < MARKET_ROW_SIZE:
		if market_deck.is_empty():
			if market_discard.is_empty():
				break
			_reshuffle_market_discard()
		var id: String = market_deck.pop_back()
		slots.append(market_row.size())
		cards.append(id)
		market_row.append(id)
	if market_deck.is_empty() and not market_discard.is_empty():
		_reshuffle_market_discard()
	if log_refill and not slots.is_empty():
		history.append({"type": "market_refill", "turn": turn, "slots": slots, "cards": cards})


func _reshuffle_market_discard() -> void:
	market_deck = market_discard
	market_discard = []
	PlayerState.shuffle(market_deck, rng)
	history.append({"type": "market_reshuffle", "turn": turn, "cards": market_deck.size()})


# ---------------------------------------------------------------- end of turn

## Clean-up (rules v0.26): every player's played cards leave the command
## mat in tick order: starters back to the owner's hand, market cards to the
## market discard. Unplayed cards simply stay in hand (no hand limit). A sunk
## player's played market cards still go to the market discard (they
## resolved); their played starters leave the game. Players are cleaned up in
## seat order. Then the market settles (rules v0.25, _settle_market()): an
## empty market deck takes the reshuffled market discard and empty row slots
## refill (history: `market_reshuffle`, `market_refill`). Then the First Buyer
## token passes. Refused (push_error, nothing changes) while placing,
## choosing or after game over.
func end_turn() -> void:
	var err := _end_turn_error()
	if err != "":
		push_error("end_turn(): " + err)
		return
	actions.append({"type": "end_turn", "turn": turn})
	for p in players:
		_clean_up_played(p)
		# Clean-up empties every command mat, so no slot holds a card until
		# the next plan (player_view "slots_filled" is all false).
		p.plan = ["", "", ""]
	# Rules v0.25: played market cards (sunk players' too) are now in the
	# market discard: reshuffle it if the market deck is empty, then refill
	# any empty row slots.
	_settle_market(true)
	for p in alive_players():
		p.coin = 0
	first_buyer = _next_alive(first_buyer)
	# Optional limit: the game ends at the end of turn TURN_LIMIT (turn counts
	# from 1); winners() then gives the living Flagship(s) with the most hull.
	if use_turn_limit and turn >= TURN_LIMIT and phase != Phase.GAME_OVER:
		phase = Phase.GAME_OVER
		history.append({"type": "game_over", "winners": winners(), "turn_limit": true})
	if phase != Phase.GAME_OVER:
		phase = Phase.PLANNING


## Move a player's played cards off the command mat (see end_turn()).
func _clean_up_played(p) -> void:
	for id in p.played:
		if db.is_market_card(id):
			market_discard.append(id)
		elif p.alive:
			p.hand.append(id)  # a played starter returns to its owner's hand
		# else: a sunk player's played starter leaves the game
	p.played.clear()


func _end_turn_error() -> String:
	if phase == Phase.CHOOSING:
		return "choices are still pending; answer them and call resolve_turn()"
	if phase == Phase.PLACEMENT:
		return "Flagships are still being placed; see place_ship()"
	if phase == Phase.GAME_OVER:
		return "the game is over"
	return ""


func _next_alive(from_index: int) -> int:
	var n := players.size()
	for k in range(1, n + 1):
		var i := (from_index + k) % n
		if players[i].alive:
			return i
	return from_index


func is_over() -> bool:
	return phase == Phase.GAME_OVER


## Winners (player indices, sorted): the last Flagship afloat; if the last
## ones sank together, all of them share the win; with the turn limit, the
## most hull wins.
func winners() -> Array:
	var live := alive_players()
	if live.size() == 1:
		return [live[0].index]
	if live.size() > 1:
		var best := -1
		var out := []
		for p in live:
			if p.hull > best:
				best = p.hull
				out = [p.index]
			elif p.hull == best:
				out.append(p.index)
		return out
	# Everyone sank: the ones who sank in the last tick share the win.
	var last_tick_sunk := []
	for i in range(history.size() - 1, -1, -1):
		var e: Dictionary = history[i]
		if e["type"] == "sink":
			last_tick_sunk.append(e["player"])
		elif e["type"] == "reveal" and not last_tick_sunk.is_empty():
			break
	last_tick_sunk.sort()
	return last_tick_sunk


# ---------------------------------------------------------------- UI helpers
#
# Read-only helpers for the planning UI and for per-player views (hotseat,
# netcode). None of them change the match or use rng.

## Planning preview: what player i's ship would do with this plan if it were
## alone at sea (docs/ARCHITECTURE.md, "Plan preview"). plan is 3 slots like
## submit_plan() (card id or "" = drift); cards are not checked against the
## hand, so "what if" previews work. Simulates the ticks still to come: ticks
## 0..2 in PLANNING (and any phase other than CHOOSING), the ticks after the
## paused one while CHOOSING (earlier slots are ignored). Starts from the
## ship's current position, facing and status (Chain Shot slowed, a stored
## Head of Steam bonus), so in PLANNING call it after start_turn().
## Returns [] for a bad player index, a sunk player, a plan that is not 3
## Strings, or an unknown card id. Never changes the match, never uses rng.
func preview_plan(player_index: int, plan: Array) -> Array:
	if player_index < 0 or player_index >= players.size() or not players[player_index].alive:
		return []
	if plan.size() != PlayerState.TICKS:
		return []
	for id in plan:
		if typeof(id) != TYPE_STRING or (id != "" and not db.has_card(id)):
			return []
	var from_tick := _next_tick if phase == Phase.CHOOSING else 0
	return TickResolver.preview_solo(self, players[player_index], plan, from_tick)


## Filter a list of events (from resolve_turn() or history) for player i:
## events with a "private_to" field for another player are dropped. i = -1
## (a spectator) drops every private event. Returns deep copies.
func events_for(player_index: int, events: Array) -> Array:
	var out: Array = []
	for e in events:
		if typeof(e) == TYPE_DICTIONARY and e.has("private_to") and _to_int(e["private_to"]) != player_index:
			continue
		out.append(e.duplicate(true) if (e is Dictionary or e is Array) else e)
	return out


## The match as player i may see it, JSON-safe (docs/ARCHITECTURE.md,
## "Player view"). i = -1 gives a spectator view (no "me" section, no private
## events). Never holds the seed, rng state, the action log, other players'
## hands, plan card ids or choice details; which slots hold a card is public
## ("slots_filled"), and so is each hand's size. Each player entry also has
## known_cards (public_holdings(i)): since rules v0.27 every holding is
## public, so this is exactly the player's hand + played cards.
func player_view(player_index: int) -> Dictionary:
	var me := player_index if player_index >= 0 and player_index < players.size() else -1
	var holdings := public_holdings(me)
	var ps := []
	for p in players:
		var h: Dictionary = holdings[p.index]
		ps.append({
			"index": p.index, "color": p.color, "hull": p.hull, "alive": p.alive,
			"pos": p.pos, "facing": p.facing, "status": p.status.duplicate(true),
			"coin_earned": p.coin_earned, "coin": p.coin,
			"played": p.played.duplicate(),
			"hand_size": p.hand.size(),
			"known_cards": h["known_cards"].duplicate(),
			"slots_filled": _slots_filled(p),
		})
	var mine_list := []
	for cell in mines:
		mine_list.append({"cell": cell, "armed": mines[cell]["armed"], "damage": mines[cell]["damage"]})
	var others_choices := []
	if phase == Phase.CHOOSING:
		var keys := _choices.keys()
		keys.sort()
		for k in keys:
			var c: Dictionary = _choices[k]
			others_choices.append({"player": c["player"], "tick": c["tick"], "kind": c["kind"],
				"card": c["card"], "answered": c["answered"]})
	var cfg: Dictionary = actions[0].duplicate() if not actions.is_empty() else {}
	cfg.erase("seed")
	var view := {
		"viewer": me,
		"config": cfg,
		"turn": turn, "phase": phase, "phase_name": Phase.keys()[phase],
		"next_tick": _next_tick if phase == Phase.CHOOSING else 0,
		"first_buyer": first_buyer, "use_turn_limit": use_turn_limit,
		"current_placer": current_placer(), "placed": _placed.duplicate(),
		"current_shopper": current_shopper(),
		"shopping_order": shopping_order() if phase == Phase.MARKET else [],
		"is_over": is_over(), "winners": winners() if is_over() else [],
		"players": ps,
		"market_row": market_row.duplicate(), "market_deck_size": market_deck.size(),
		"market_discard": market_discard.duplicate(),
		"mines": mine_list,
		"choices": others_choices,
		"history": events_for(me, history),
	}
	if me >= 0:
		var p = players[me]
		view["me"] = {
			"index": me, "hand": p.hand.duplicate(), "plan": p.plan.duplicate(),
			"choice": choice_for(me),
		}
	return to_json_safe(view)


## Which of p's 3 tick slots hold a card (public, like face-down cards on a
## real command mat): true when the slot holds a card, face down or already
## revealed (a revealed card is also in `played`); false for a drift. Follows
## the current plan, so Change Orders shows once applied. All
## false before a plan is submitted this turn and after clean-up.
func _slots_filled(p) -> Array:
	var out := []
	for s in range(PlayerState.TICKS):
		out.append(p.plan[s] != "")
	return out


# ---------------------------------------------------------------- action log
#
# `actions` is the match's input log: every successful input, in order, as
# JSON-safe Dictionaries (docs/ARCHITECTURE.md, "Action log"). Entry 0 is the
# config; then one entry per successful call:
#   {"type": "config", "log_version", "player_count", "map", "seed",
#    "manual_placement", "use_turn_limit", "cards_version"}
#   {"type": "place", "player", "pos": [q, r], "facing"}
#   {"type": "start_turn", "turn"}           turn = the turn it starts
#   {"type": "plan", "turn", "player", "plan": [id, id, id], "private_to"}
#   {"type": "resolve_turn", "turn"}         also each continue after a pause
#   {"type": "choice", "turn", "tick", "player", "kind", "answer", "private_to"}
#   {"type": "buy", "turn", "player", "row", "card"}
#   {"type": "finish_shopping", "turn", "player"}
#   {"type": "end_turn", "turn"}
# Failed or no-op calls (an error string, push_error refusals, resolve_turn()
# while answers are missing) record nothing. The log never changes an earlier
# entry, so it can be streamed. Turn-flow calls are recorded explicitly, so a
# replay never has to guess when a turn was resolved or ended.


## Rebuild a match by replaying an action log through the public API.
## stop_at: apply only actions[0 .. stop_at - 1] (-1 = all), leaving a live
## match that accepts the next action (e.g. resume an async game mid-turn).
## Returns null if the log does not apply cleanly (push_error with the reason;
## use replay() to get the reason without the error).
static func from_actions(entries: Array, card_db = null, stop_at: int = -1):
	var r := replay(entries, card_db, stop_at)
	if r["error"] != "":
		push_error("Match.from_actions(): " + str(r["error"]))
		return null
	return r["match"]


## Like from_actions(), returning {"match": Match or null, "error": String
## ("" on success), "index": index of the action that failed, or -1}.
static func replay(entries: Array, card_db = null, stop_at: int = -1) -> Dictionary:
	var out := {"match": null, "error": "", "index": 0}
	if entries.is_empty() or typeof(entries[0]) != TYPE_DICTIONARY or str(entries[0].get("type", "")) != "config":
		out["error"] = "Action 0: the log must start with a config entry"
		return out
	var cfg: Dictionary = entries[0]
	var err := _config_error(cfg)
	if err != "":
		out["error"] = "Action 0 (config): " + err
		return out
	var m = load("res://scripts/core/match.gd").new()
	m.setup(_whole(cfg["player_count"]), str(cfg["map"]), _seed_from(cfg["seed"]), card_db,
		bool(cfg["manual_placement"]))
	if cfg.has("cards_version") and str(cfg["cards_version"]) != str(m.db.version):
		out["error"] = "Action 0 (config): log was recorded with cards v%s, this card database is v%s" % [
			str(cfg["cards_version"]), str(m.db.version)]
		return out
	m.use_turn_limit = bool(cfg.get("use_turn_limit", false))
	var end := entries.size() if stop_at < 0 else mini(stop_at, entries.size())
	for k in range(1, end):
		err = m.apply_action(entries[k])
		if err != "":
			var t := str(entries[k].get("type", "?")) if typeof(entries[k]) == TYPE_DICTIONARY else "?"
			out["error"] = "Action %d (%s): %s" % [k, t, err]
			out["index"] = k
			return out
	out["match"] = m
	out["index"] = -1
	return out


static func _config_error(cfg: Dictionary) -> String:
	for k in ["log_version", "player_count", "map", "seed", "manual_placement"]:
		if not cfg.has(k):
			return "missing \"%s\"" % k
	if _whole(cfg["log_version"]) != LOG_VERSION:
		return "unsupported log_version %s" % str(cfg["log_version"])
	var n := _whole(cfg["player_count"])
	if n < 2 or n > 6:
		return "player_count must be 2 to 6"
	var map = cfg["map"]
	if typeof(map) != TYPE_STRING or not map.is_valid_identifier() \
			or not FileAccess.file_exists("res://data/maps/%s.json" % map):
		return "unknown map %s" % str(map)
	var sd = cfg["seed"]
	var seed_ok: bool = typeof(sd) == TYPE_INT \
		or (typeof(sd) == TYPE_FLOAT and sd == floor(sd) and absf(sd) < MAX_JSON_INT) \
		or (typeof(sd) == TYPE_STRING and sd.is_valid_int())
	if not seed_ok:
		return "bad seed"
	if typeof(cfg["manual_placement"]) != TYPE_BOOL:
		return "manual_placement must be true or false"
	if typeof(cfg.get("use_turn_limit", false)) != TYPE_BOOL:
		return "use_turn_limit must be true or false"
	return ""


static func _whole(v) -> int:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_FLOAT and v == floor(v):
		return int(v)
	return -1


static func _seed_from(v) -> int:
	if typeof(v) == TYPE_STRING:
		return v.to_int()
	return int(v)


## Apply one logged input (any entry except the config) through the public
## API. Returns "" or an error; on error nothing changes. Numbers may be whole
## floats (JSON). The optional fields "turn", "tick", "kind" and (buy) "card"
## are checked against the match, so a log from another game or out of order
## is caught early. Extra fields (e.g. private_to) are ignored. Netcode can use
## this to apply a remote input; it is recorded like a direct call.
func apply_action(a) -> String:
	var err := action_error(a)
	if err != "":
		return err
	var atype := str(a.get("type", ""))
	var i := _to_int(a.get("player", -1))
	match atype:
		"place":
			return place_ship(i, a.get("pos"), a.get("facing"))
		"start_turn":
			start_turn()
		"plan":
			return submit_plan(i, a["plan"])
		"resolve_turn":
			resolve_turn()
		"choice":
			return answer_choice(i, a["answer"])
		"buy":
			return buy(i, _to_int(a["row"]))
		"finish_shopping":
			return finish_shopping(i)
		"end_turn":
			end_turn()
	return ""


## "" if apply_action(a) would accept entry `a` now, else the error it would
## return. No side effects, nothing logged: netcode can check a revealed
## remote input (in the log entry format) before applying it.
func action_error(a) -> String:
	if typeof(a) != TYPE_DICTIONARY:
		return "Action must be a Dictionary"
	var atype := str(a.get("type", ""))
	if a.has("turn"):
		var want := turn + 1 if atype == "start_turn" else turn
		if not _is_whole(a["turn"]) or _to_int(a["turn"]) != want:
			return "Action is for turn %s, the match is on turn %d" % [str(a["turn"]), want]
	var i := -1
	if atype in ["place", "plan", "choice", "buy", "finish_shopping"]:
		if not a.has("player") or not _is_whole(a["player"]):
			return "No such player"
		i = _to_int(a["player"])
		if i < 0 or i >= players.size():
			return "No such player"
	match atype:
		"config":
			return "Config must be the first action only"
		"place":
			return place_error(i, a.get("pos"), a.get("facing"))
		"start_turn":
			return _start_turn_error()
		"plan":
			var plan = a.get("plan")
			if typeof(plan) != TYPE_ARRAY:
				return "Plan must be an Array"
			return plan_error(i, plan)
		"resolve_turn":
			return _resolve_error()
		"choice":
			if typeof(a.get("answer")) != TYPE_DICTIONARY:
				return "Answer must be a Dictionary"
			if phase == Phase.CHOOSING and _choices.has(i):
				var c: Dictionary = _choices[i]
				if a.has("tick") and (not _is_whole(a["tick"]) or _to_int(a["tick"]) != int(c["tick"])):
					return "Choice is for tick %s, the open choice is tick %d" % [str(a["tick"]), c["tick"]]
				if a.has("kind") and str(a["kind"]) != str(c["kind"]):
					return "Choice is %s, the open choice is %s" % [str(a["kind"]), c["kind"]]
			return answer_error(i, a["answer"])
		"buy":
			if not a.has("row") or not _is_whole(a["row"]):
				return "No card there"
			var row := _to_int(a["row"])
			if a.has("card") and phase == Phase.MARKET and row >= 0 and row < market_row.size() 					and str(a["card"]) != str(market_row[row]):
				return "Market row %d holds %s, not %s" % [row, market_row[row], str(a["card"])]
			return buy_error(i, row)
		"finish_shopping":
			return finish_shopping_error(i)
		"end_turn":
			return _end_turn_error()
	return "Unknown action type \"%s\"" % atype


## JSON-safe snapshot of the whole match (hidden information included, so
## never send it to a player as is). Two matches with equal to_dict() are in
## the same state, RNG included, so they continue identically.
## There is no from_dict(): the action log is the save format.
func to_dict() -> Dictionary:
	var ps := []
	for p in players:
		ps.append(p.to_dict())
	var mine_list := []
	for cell in mines:  # insertion order (the resolver walks mines in this order)
		mine_list.append({"cell": [cell.x, cell.y], "armed": mines[cell]["armed"],
			"damage": mines[cell]["damage"]})
	var choice_list := []
	var keys := _choices.keys()
	keys.sort()
	for k in keys:
		choice_list.append(_choices[k])
	var done := []
	for k in _shopping_done:
		if _shopping_done[k]:
			done.append(k)
	done.sort()
	return to_json_safe({
		"log_version": LOG_VERSION,
		"config": actions[0] if not actions.is_empty() else {},
		"turn": turn, "phase": phase, "phase_name": Phase.keys()[phase],
		"first_buyer": first_buyer, "use_turn_limit": use_turn_limit, "replayable": replayable,
		"players": ps,
		"market_deck": market_deck, "market_row": market_row, "market_discard": market_discard,
		"mines": mine_list,
		"placed": _placed, "next_tick": _next_tick, "choices": choice_list, "shopping_done": done,
		"rng_seed": str(rng.seed), "rng_state": str(rng.state),
		"history": history, "actions": actions,
	})


## SHA-256 (64 lowercase hex chars) of everything that affects future play,
## for lockstep desync checks: map and card data version, phase, turn, next
## tick, first buyer, turn-limit setting, placement progress, every player
## (index, colour, hull, alive, pos, facing, status, coin_earned, coin, hand
## as a sorted multiset, plan, played), mines (sorted by cell), market deck /
## row / discard (in order), open choices (answers included, `cards` sorted),
## who has finished shopping, the rng state and the history length.
## Not covered: the action log, `replayable`, the rng seed (only the state
## drives future draws) and history contents. Equal states give equal hashes
## on every machine: the input is a canonical string (Dictionary keys sorted,
## type-tagged, whole floats written as ints), never Godot's hash().
## Read-only; safe in any phase. It includes hidden state (plans, answers),
## so compare it only between matches that applied the same inputs.
func state_hash() -> String:
	var parts := PackedStringArray()
	_canon_into(parts, [
		"tob-state-1", board.map_name, str(db.version), phase, turn, _next_tick, first_buyer,
		use_turn_limit, _placed, str(rng.state), history.size(),
	])
	for p in players:
		var hand: Array = p.hand.duplicate()
		hand.sort()
		_canon_into(parts, [p.index, p.color, p.hull, p.alive, p.pos, p.facing, p.status,
			p.coin_earned, p.coin, hand, p.plan, p.played])
	var cells: Array = mines.keys()
	cells.sort()
	var mine_list := []
	for cell in cells:
		mine_list.append([cell, mines[cell]["armed"], mines[cell]["damage"]])
	_canon_into(parts, mine_list)
	_canon_into(parts, [market_deck, market_row, market_discard])
	var keys := _choices.keys()
	keys.sort()
	for k in keys:
		var c: Dictionary = _choices[k].duplicate(true)
		if c.has("cards"):
			c["cards"].sort()
		_canon_into(parts, [k, c])
	var done := []
	for k in _shopping_done:
		if _shopping_done[k]:
			done.append(_to_int(k))
	done.sort()
	_canon_into(parts, done)
	return "".join(parts).sha256_text()


## Append a canonical, type-tagged text form of v to parts (state_hash()).
## Strings are length-prefixed, so no two different values share a form.
static func _canon_into(parts: PackedStringArray, v) -> void:
	match typeof(v):
		TYPE_NIL:
			parts.append("n;")
		TYPE_BOOL:
			parts.append("T;" if v else "F;")
		TYPE_INT:
			parts.append("i%d;" % v)
		TYPE_FLOAT:
			if is_finite(v) and v == floor(v) and absf(v) < MAX_JSON_INT:
				parts.append("i%d;" % int(v))
			else:
				parts.append("f%s;" % var_to_str(v))
		TYPE_STRING, TYPE_STRING_NAME:
			var t := str(v)
			parts.append("s%d:%s" % [t.length(), t])
		TYPE_VECTOR2I:
			parts.append("v%d,%d;" % [v.x, v.y])
		TYPE_DICTIONARY:
			var ks: Array = []
			var by_key := {}
			for k in v:
				var kp := PackedStringArray()
				_canon_into(kp, k)
				var ks_str := "".join(kp)
				ks.append(ks_str)
				by_key[ks_str] = v[k]
			ks.sort()
			parts.append("{%d" % ks.size())
			for ks_str in ks:
				parts.append(ks_str)
				_canon_into(parts, by_key[ks_str])
			parts.append("}")
		TYPE_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY:
			parts.append("[%d" % v.size())
			for x in v:
				_canon_into(parts, x)
			parts.append("]")
		_:
			parts.append("?%d:%s;" % [typeof(v), var_to_str(v)])


## Deep copy of v that JSON can carry: Vector2i / Vector2 -> [x, y], packed
## arrays -> Arrays, StringName and non-String Dictionary keys -> Strings.
## Events (which hold Vector2i paths and cells) can be sent through this.
static func to_json_safe(v):
	match typeof(v):
		TYPE_VECTOR2I, TYPE_VECTOR2:
			return [v.x, v.y]
		TYPE_DICTIONARY:
			var d := {}
			for k in v:
				d[k if typeof(k) == TYPE_STRING else str(k)] = to_json_safe(v[k])
			return d
		TYPE_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, \
				TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY:
			var arr := []
			for x in v:
				arr.append(to_json_safe(x))
			return arr
		TYPE_STRING_NAME:
			return str(v)
	return v


# ---------------------------------------------------------------- search support
#
# For bots that search (docs/ARCHITECTURE.md, "Search support"):
#   clone()                  an exact, independent copy (hidden state included)
#   public_holdings(viewer)  what each player is known to own, from public info
#   clone_for(viewer, rng)   a copy where everything viewer can't see is redealt
#   simulate_turn(plans)     resolve a whole turn fast, no action log
# None of them read or advance the original's rng. Clones share the read-only
# `db` and `board` with the original (never change those), have an empty
# action log and replayable = false: a clone is a scratch board, never a save.


## An independent deep copy: players (hand, plan, played, status), board
## state (mines), market deck / row / discard, open choices, phase, turn, turn-limit setting and the rng state, so the
## copy continues exactly like the original would. Changing one never changes
## the other. `history` is copied only with with_history = true or when the
## game is over (winners() reads it); otherwise the clone starts with an empty
## history and records its own events. `actions` is always empty.
func clone(with_history: bool = false):
	var c = get_script().new()
	c.db = db
	c.board = board
	c.rng = RandomNumberGenerator.new()
	c.rng.seed = rng.seed
	c.rng.state = rng.state
	for p in players:
		c.players.append(p.copy())
	c.market_deck = market_deck.duplicate()
	c.market_row = market_row.duplicate()
	c.market_discard = market_discard.duplicate()
	c.mines = mines.duplicate(true)
	c.turn = turn
	c.first_buyer = first_buyer
	c.phase = phase
	c.use_turn_limit = use_turn_limit  # c.actions is empty, so never refused
	c.history = history.duplicate(true) if with_history or phase == Phase.GAME_OVER else []
	c.actions = []
	c.replayable = false
	c._shopping_done = _shopping_done.duplicate()
	c._next_tick = _next_tick
	c._choices = _choices.duplicate(true)
	c._placed = _placed.duplicate()
	return c


## What every player owns, as anyone can work it out from public information
## (RULES.md "What players can see", rules v0.27): the 6 starters + buys +
## Boarding Party steals gained (both public, the stolen card is revealed) -
## steals lost - played market cards cleaned up to the market discard -
## everything, once the player has sunk. Since v0.27 (Refit cut) nothing is
## ever removed in secret, so this is exact for every player: known_cards is
## always the real hand + played cards. Hands stay hidden only as a matter of
## presentation (show `hand_size` and `known_cards`, not the hand order).
## One entry per player:
##   player, alive
##   known_cards     {id: count}: every card the player owns (hand + mat)
##   played          cards on the command mat this turn (revealed)
##   hand_size       cards in hand (public); the hand includes cards face down
##                   in later plan slots (they leave the hand when revealed)
##   hidden          {id: count}: known_cards - played = the hand's contents
##   hidden_count    hand_size
## The viewer's own entry (viewer >= 0) also has: hand (in order), plan.
## viewer = -1: every entry is the public one.
func public_holdings(viewer: int) -> Array:
	var out := []
	for p in players:
		var known := {}
		for arr in [p.hand, p.played]:
			for id in arr:
				known[id] = int(known.get(id, 0)) + 1
		var hidden := known.duplicate()
		for id in p.played:
			_take(hidden, id)
		var e := {
			"player": p.index, "alive": p.alive,
			"known_cards": known,
			"played": p.played.duplicate(),
			"hand_size": p.hand.size(), "hidden": hidden, "hidden_count": p.hand.size(),
		}
		if p.index == viewer:
			e["hand"] = p.hand.duplicate()
			e["plan"] = p.plan.duplicate()
		out.append(e)
	return out


## Remove one copy of id from a {id: count} multiset; false if absent.
static func _take(ms: Dictionary, id) -> bool:
	var n: int = int(ms.get(id, 0))
	if n <= 0:
		return false
	if n == 1:
		ms.erase(id)
	else:
		ms[id] = n - 1
	return true


## Determinization for a bot: a clone (see clone()) in which everything
## `viewer` can't see is redealt at random with `rng` (never this match's
## rng, which is neither read nor advanced). Since rules v0.27 every holding
## is public, so the only hidden information is face-down plans and the
## market deck order:
## - Every other player keeps exactly their cards (public_holdings(viewer));
##   only the order of their hand is reshuffled.
## - Their plans: revealed slots stay; while PLANNING the rest is empty (not
##   submitted: the bot samples them); while CHOOSING a later slot that holds a
##   card (public) gets a random card of their hand. Their open choices are
##   reset to unanswered. Sunk players' plans are emptied.
## - The viewer's own cards and choice stay exactly.
## - The market deck keeps its contents (they are public: every market card
##   not in the row, the market discard or anyone's holdings) and is reshuffled.
## - clone.rng is reseeded from `rng`, so the original's rng state can't be
##   read through the clone. history: [] (or events_for(viewer, history) with
##   with_history = true or when the game is over).
## viewer = -1 redeals every player.
func clone_for(viewer: int, rng: RandomNumberGenerator, with_history: bool = false):
	var c = clone(false)
	c.rng = RandomNumberGenerator.new()
	c.rng.seed = (rng.randi() << 32) | rng.randi()
	c.history = events_for(viewer, history) if with_history or phase == Phase.GAME_OVER else []
	# Sort first, so the clone's deck order depends only on rng, never on the
	# real (hidden) order.
	c.market_deck.sort()
	PlayerState.shuffle(c.market_deck, rng)
	var revealed := _revealed_ticks()
	for p in c.players:
		if p.index == viewer:
			continue
		_redeal(p, players[p.index], revealed, rng)
	if c.phase == Phase.CHOOSING:
		for k in c._choices:
			if k == viewer:
				continue
			var ch: Dictionary = c._choices[k]
			ch["answered"] = false
			ch["answer"] = {}
			if ch["kind"] == "replan":
				ch["cards"] = c._free_hand_cards(c.players[k], int(ch["tick"]))
	return c


## Ticks whose cards are already revealed: 0 while planning, the paused tick
## + 1 while choosing, all 3 once the turn is resolved.
func _revealed_ticks() -> int:
	match phase:
		Phase.PLANNING, Phase.PLACEMENT:
			return 0
		Phase.CHOOSING:
			return _next_tick
	return PlayerState.TICKS


## clone_for(): player p (the clone's copy; orig is the original) keeps the
## cards of their hand, in a new random order; the unrevealed plan slots are
## hidden (see clone_for()).
func _redeal(p, orig, revealed: int, rng: RandomNumberGenerator) -> void:
	var pool: Array = orig.hand.duplicate()
	pool.sort()  # start from a fixed order, so the result depends only on rng
	PlayerState.shuffle(pool, rng)
	p.hand = pool
	if not p.alive:
		p.plan = ["", "", ""]
		return
	var free: Array = p.hand.duplicate()
	for s in range(revealed, PlayerState.TICKS):
		if phase != Phase.CHOOSING or orig.plan[s] == "":
			p.plan[s] = ""
		else:
			p.plan[s] = free.pop_back() if not free.is_empty() else ""


## Resolve this turn's 3 ticks in one call, for search (use it on a clone):
## the PLANNING phase, plans[i] = player i's 3 slots (card id or "") for every
## living player (null or [] = all drifts; entries for sunk players are
## ignored). Cards are checked against the hand like submit_plan(). Choices
## are declined, or answered by `answer` (a Callable (match, choice) ->
## answer Dictionary, called with choice_for(i); an invalid answer counts as a
## decline). Ends exactly like
## submit_plan() for every player + resolve_turn() (+ the same answers) would:
## MARKET phase with coin counted, or GAME_OVER; history gets the events; but
## nothing is added to `actions` (replayable becomes false).
## Returns {"error": ""} plus, per player index: hull, hull_before, alive,
## pos, facing, coin_earned, coin, catch_up (1 if `coin` includes the
## catch-up coin, else 0; always 0 when the game ended or the player is
## sunk, since no income is counted then), damage_taken (sum of `damage` events, after
## Brace / Evade, terrain and collisions included), damage_dealt (sum of `hit`
## amounts it caused, before Brace / Evade); and sunk (indices that sank this
## turn), game_over, winners ([] unless over), events (only with
## with_events = true). On a bad call: {"error": "..."} and nothing changes.
func simulate_turn(plans: Array, answer = null, with_events: bool = false) -> Dictionary:
	if phase != Phase.PLANNING:
		return {"error": "Not the planning phase"}
	if plans.size() != players.size():
		return {"error": "Need one plan per player"}
	var use: Array = []
	for p in players:
		var plan = plans[p.index]
		if not p.alive or typeof(plan) == TYPE_NIL or (plan is Array and plan.is_empty()):
			use.append(["", "", ""])
			continue
		if not (plan is Array) or plan.size() != PlayerState.TICKS:
			return {"error": "Plan of player %d needs exactly 3 slots" % p.index}
		var hand_copy: Array = p.hand.duplicate()
		for id in plan:
			if typeof(id) != TYPE_STRING:
				return {"error": "Plan slots must be card ids or \"\""}
			if id == "":
				continue
			if not hand_copy.has(id):
				return {"error": "Card %s is not in the hand of player %d" % [id, p.index]}
			hand_copy.erase(id)
		use.append(plan.duplicate())
	replayable = false
	var n := players.size()
	var hull_before := []
	for p in players:
		hull_before.append(p.hull)
		if p.alive:
			p.plan = use[p.index]
	var events: Array = []
	for t in range(PlayerState.TICKS):
		var live_before := alive_players()
		var tick_events: Array = TickResolver.resolve_tick(self, t)
		events.append_array(tick_events)
		history.append_array(tick_events)
		_after_tick(live_before, t)
		if _check_game_over(events):
			break
		if _open_choices(t, live_before, events):
			_next_tick = t + 1
			phase = Phase.CHOOSING
			var keys := _choices.keys()
			keys.sort()
			for i in keys:
				var c: Dictionary = _choices[i]
				var a = {}
				if answer != null:
					a = answer.call(self, c.duplicate(true))
				if typeof(a) != TYPE_DICTIONARY or _answer_by_kind(c, a) != "":
					_answer_by_kind(c, {})
			_apply_choices(events)
			phase = Phase.PLANNING
	if phase != Phase.GAME_OVER:
		phase = Phase.MARKET
		_compute_income()
		_shopping_done.clear()
	var out := {"error": "", "hull": [], "hull_before": hull_before, "alive": [], "pos": [], "facing": [],
		"coin_earned": [], "coin": [], "catch_up": [], "damage_taken": [], "damage_dealt": [], "sunk": [],
		"game_over": phase == Phase.GAME_OVER, "winners": winners() if phase == Phase.GAME_OVER else []}
	for p in players:
		out["hull"].append(p.hull)
		out["alive"].append(p.alive)
		out["pos"].append(p.pos)
		out["facing"].append(p.facing)
		out["coin_earned"].append(p.coin_earned)
		out["coin"].append(p.coin)
		# Same helper _compute_income() paid it with; income is only counted
		# for living players when the game goes on to the market.
		out["catch_up"].append(_catch_up_coin(p) if phase == Phase.MARKET and p.alive else 0)
	var taken := []
	var dealt := []
	taken.resize(n)
	taken.fill(0)
	dealt.resize(n)
	dealt.fill(0)
	for e in events:
		match e["type"]:
			"damage":
				taken[e["player"]] += int(e["amount"])
			"hit":
				dealt[e["source"]] += int(e["amount"])
			"sink":
				out["sunk"].append(e["player"])
	out["damage_taken"] = taken
	out["damage_dealt"] = dealt
	if with_events:
		out["events"] = events
	return out


# ---------------------------------------------------------------- helpers

## Auto placement's facing: the neighbour closest to the centre. Ties go to
## the lower facing (first found, strict <), so auto placement is one-sided:
## a ship with two equally central neighbours always turns the same way. The
## designer kept this as is (M3 review
## finding #4); balance sims should use manual bot placement, not auto.
func _facing_towards_centre(c: Vector2i) -> int:
	var best := 0
	var best_d := 999
	for f in range(6):
		var d := Hex.distance(c + Hex.dir(f))
		if d < best_d:
			best_d = d
			best = f
	return best


func _edge_middle_score(c: Vector2i, cells: Array) -> float:
	# Distance from the average position of the edge's cells: lower = more central.
	var sum := Vector2.ZERO
	for x in cells:
		sum += Vector2(x)
	var mid := sum / cells.size()
	return (Vector2(c) - mid).length()
