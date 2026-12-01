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
## Online (rules v0.29) a turn can instead be sealed and resolved slot by slot:
##   seal_plan() -> resolve_turn() -> per tick reveal_slot() / disclose_steal()
##   then resolve_turn() (see "sealed turns" below). remove_player() kicks a
##   player (their Flagship sinks) at any time.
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
const LOG_VERSION := 6           # format and rules of the `actions` log (see "Action log"); 6 = rules v0.29 (sealed slot-by-slot turns, remove_player, one rng draw per boarder)
const MAX_JSON_INT := 9007199254740992  # 2^53: larger ints don't survive a JSON round trip
const TURN_LIMIT := 15  # optional rule; see docs/RULES.md "Victory"
const CATCH_UP_HULL := 6  # +1 coin at income while hull <= this (rules "Income"; v0.28, was 4)

enum Phase { PLANNING, RESOLVED, MARKET, GAME_OVER, CHOOSING, PLACEMENT, REVEALING }

## A plan slot that holds a face-down card this match does not know yet
## (sealed turns, see seal_plan()). Never a card id.
const SEALED := "?"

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
# Sealed (slot-by-slot) turns, see seal_plan(). All reset by start_turn() / end_turn().
var _stepwise := false           # this turn resolves slot by slot (some living plan held SEALED)
var _seal_ticks: Dictionary = {} # player -> [per slot: -1 sealed while planning, t = filled by Change Orders after tick t]
var _turn_gains: Array = []      # [player, card, tick]: cards gained by Boarding Party this turn
var _disclosed: Dictionary = {}  # victim -> cards it disclosed for the tick about to resolve
var _steal_claims: Array = []    # disclosed steals waiting to be checked against later reveals
var _steal_probe = null          # dry-run bookkeeping (only ever set on a scratch clone)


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
	_reset_sealed()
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


## Whose turn it is to place, or -1 when not in the placement phase. A
## removed player (remove_player()) who has not placed yet is skipped.
func current_placer() -> int:
	if phase != Phase.PLACEMENT:
		return -1
	for i in placement_order():
		if players[i].alive and not (i in _placed):
			return i
	return -1


## Placement ends once every living player has placed: the last living
## player who placed gets the First Buyer token and planning starts.
func _finish_placement_if_done() -> void:
	if phase != Phase.PLACEMENT or current_placer() >= 0:
		return
	for k in range(_placed.size() - 1, -1, -1):
		if players[_placed[k]].alive:
			first_buyer = _placed[k]
			break
	phase = Phase.PLANNING


## Legal hexes for player i's Flagship: their home edge minus islands and
## hexes holding an already placed ship. [] outside the placement phase or if
## player i has already placed (it may be called for a player who is waiting,
## e.g. to preview their edge).
func placement_cells(player_index: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if phase != Phase.PLACEMENT or player_index < 0 or player_index >= players.size():
		return out
	if player_index in _placed or not players[player_index].alive:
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
	_finish_placement_if_done()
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
		if players[j].alive and players[j].pos == c:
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
	_reset_sealed()
	phase = Phase.PLANNING
	actions.append({"type": "start_turn", "turn": turn})


func _start_turn_error() -> String:
	if phase == Phase.CHOOSING:
		return "choices are still pending; answer them and call resolve_turn()"
	if phase == Phase.REVEALING:
		return "the turn is resolving slot by slot; reveal_slot() and resolve_turn()"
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
	if phase == Phase.CHOOSING or phase == Phase.REVEALING:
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


# ---------------------------------------------------------------- sealed turns
#
# Online play reveals plans slot by slot (rules v0.29, docs/ARCHITECTURE.md
# "Sealed turns"): a player seals which slots hold a card (public) without
# naming the cards; before each tick the card in that tick's slot is revealed.
#   start_turn() -> seal_plan(i, [bool, bool, bool]) for each player
#   -> resolve_turn()        (phase REVEALING, next_tick 0)
#   -> per tick: reveal_slot(i, card) for every reveal_needed() player,
#      disclose_steal(v, cards) for every steals_needed() victim,
#      resolve_turn()        (resolves that tick; may pause for choices)
# The whole-plan path (submit_plan() + resolve_turn()) is unchanged. A turn is
# sealed ("stepwise") when some living plan holds a SEALED slot when it starts
# resolving; then every tick waits for its reveals and every Change Orders
# answer names only the slot ({"slot": s}): its card is revealed at tick s.

## Seal player i's plan: filled[s] is true when slot s holds a face-down card
## (public, like face-down cards on a table), false for a drift. The cards are
## named later, one tick at a time, by reveal_slot(). Replaces any earlier
## plan or seal of this player this turn. Returns "" or an error.
func seal_plan(player_index: int, filled: Array) -> String:
	var err := seal_error(player_index, filled)
	if err != "":
		return err
	var p = players[player_index]
	for s in range(PlayerState.TICKS):
		p.plan[s] = SEALED if filled[s] else ""
	_seal_ticks[player_index] = [-1, -1, -1]
	actions.append({"type": "seal", "turn": turn, "player": player_index, "filled": filled.duplicate()})
	return ""


## "" if seal_plan(player_index, filled) would succeed now, else its error.
## No side effects, nothing logged.
func seal_error(player_index: int, filled) -> String:
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	if phase != Phase.PLANNING:
		return "Not the planning phase"
	var p = players[player_index]
	if not p.alive:
		return "Player is sunk"
	if typeof(filled) != TYPE_ARRAY or filled.size() != PlayerState.TICKS:
		return "Seal needs exactly 3 slots"
	var n := 0
	for f in filled:
		if typeof(f) != TYPE_BOOL:
			return "Sealed slots must be true or false"
		if f:
			n += 1
	if n > p.hand.size():
		return "Only %d cards in hand" % p.hand.size()
	return ""


## The tick (0..2) the paused turn resolves next: while REVEALING the tick
## waiting for its reveals, while CHOOSING the tick after the choices; else 0.
func next_tick() -> int:
	return _next_tick if (phase == Phase.REVEALING or phase == Phase.CHOOSING) else 0


## Players who must still reveal their card for the tick about to resolve
## (sorted), while REVEALING; [] otherwise.
func reveal_needed() -> Array:
	if phase != Phase.REVEALING:
		return []
	return _unrevealed(_next_tick)


func _unrevealed(t: int) -> Array:
	var out := []
	for p in alive_players():
		if p.plan[t] == SEALED:
			out.append(p.index)
	return out


## Reveal player i's card for the tick about to resolve (`next_tick`) in a
## sealed turn. card must be in i's hand now (so a card already played this
## turn is refused) and must not have been gained (Boarding Party) after the
## slot was sealed. Returns "" or an error. Once every reveal (and steal
## disclosure) for the tick is in, resolve_turn() resolves it.
func reveal_slot(player_index: int, card) -> String:
	var err := reveal_error(player_index, card)
	if err != "":
		return err
	var t := _next_tick
	players[player_index].plan[t] = card
	for cl in _steal_claims:
		if cl["open"] and cl["victim"] == player_index and t in cl["pending"]:
			cl["mat"].append(card)
			cl["pending"].erase(t)
			if cl["pending"].is_empty():
				cl["open"] = false  # reveal_error() checked it: the disclosure held
	actions.append({"type": "reveal_slot", "turn": turn, "tick": t, "player": player_index, "card": card})
	return ""


## "" if reveal_slot(player_index, card) would succeed now, else its error.
## Also refuses a reveal that contradicts a steal disclosure this player made
## (see disclose_steal()). No side effects, nothing logged.
func reveal_error(player_index: int, card) -> String:
	if phase != Phase.REVEALING:
		return "Not waiting for reveals"
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	var p = players[player_index]
	if not p.alive:
		return "Player is sunk"
	var t := _next_tick
	if p.plan[t] != SEALED:
		return "Slot %d is not sealed (a drift, a known card or already revealed)" % t
	if typeof(card) != TYPE_STRING or card == "" or card == SEALED or not db.has_card(card):
		return "Reveal a card id"
	if not (card in p.hand):
		return "Card %s is not in hand (already played this turn, or not owned)" % card
	var committed: int = _seal_ticks.get(player_index, [-1, -1, -1])[t]
	for g in _turn_gains:
		if g[0] == player_index and g[1] == card and int(g[2]) > committed:
			return "Card %s was gained after slot %d was sealed" % [card, t]
	for cl in _steal_claims:
		if cl["open"] and cl["victim"] == player_index and t in cl["pending"] and cl["pending"].size() == 1:
			var cand: Array = cl["candidates"].duplicate()
			for x in cl["mat"] + [card]:
				cand.erase(x)
			if TickResolver.pick_steals(cand, cl["draws"]) != cl["cards"]:
				return "Card %s contradicts the steal disclosure of tick %d" % [card, cl["tick"]]
	return ""


## Victims that must still disclose a Boarding Party steal before the tick
## about to resolve can resolve (sorted), while REVEALING and once every
## reveal of that tick is in; [] otherwise. A victim must disclose when it is
## boarded by a steal card, holds a market card that could be taken, and has
## a sealed later slot (so nobody else knows which cards are on its mat).
func steals_needed() -> Array:
	if phase != Phase.REVEALING or not _unrevealed(_next_tick).is_empty():
		return []
	var out: Array = _disclosures_needed(_next_tick).keys()
	out.sort()
	return out


## What victim i must disclose (pure): the cards its boarders take this tick,
## in pick order, worked out from i's own full plan (`plan`: 3 Strings, the
## cards behind its sealed slots; other slots are ignored). [] when no
## disclosure is needed from i (or nothing can be taken). Only i knows `plan`,
## so only i's client can call this usefully; feed the result to
## disclose_steal(i, cards).
func steal_disclosure(player_index: int, plan: Array) -> Array:
	if not (player_index in steals_needed()) or plan.size() != PlayerState.TICKS:
		return []
	for id in plan:
		if typeof(id) != TYPE_STRING:
			return []
	var probe := _steal_dry_run(_next_tick, player_index, plan)
	return probe["picks"].get(player_index, []).duplicate()


## Disclose which market cards victim i's boarders take this tick (in pick
## order: the boarders in TickResolver.boarding_order()). Public; checked
## against i's later reveals (a lie is refused there). Returns "" or an error.
func disclose_steal(player_index: int, cards) -> String:
	var err := disclose_error(player_index, cards)
	if err != "":
		return err
	_disclosed[player_index] = cards.duplicate()
	actions.append({"type": "disclose", "turn": turn, "tick": _next_tick, "player": player_index,
		"cards": cards.duplicate()})
	return ""


## "" if disclose_steal(player_index, cards) would succeed now, else its
## error. Checks what can be checked before the later reveals: distinct
## market cards of i's hand that could be taken (not starters, not known to be
## on the mat), and a count that fits the number of boarders and of sealed
## later slots. No side effects, nothing logged.
func disclose_error(player_index: int, cards) -> String:
	if phase != Phase.REVEALING:
		return "Not waiting for reveals"
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	if not _unrevealed(_next_tick).is_empty():
		return "Tick %d is not fully revealed yet" % _next_tick
	if _disclosed.has(player_index):
		return "Steal already disclosed"
	var need := _disclosures_needed(_next_tick)
	if not need.has(player_index):
		return "No steal disclosure is needed from this player"
	if typeof(cards) != TYPE_ARRAY:
		return "Cards must be an Array"
	var p = players[player_index]
	var t := _next_tick
	var cand := TickResolver.stealable_cards(self, p, t)
	var f := 0
	for s in range(t + 1, PlayerState.TICKS):
		if p.plan[s] == SEALED:
			f += 1
	var b: int = need[player_index]
	var seen := {}
	for id in cards:
		if typeof(id) != TYPE_STRING or not (id in cand):
			return "Card %s can't be taken from this hand" % str(id)
		if seen.has(id):
			return "Card %s is listed twice" % id
		seen[id] = true
	if cards.size() > mini(b, cand.size()) or cards.size() < mini(b, maxi(0, cand.size() - f)):
		return "Wrong number of cards taken"
	return ""


## Victims (-> number of boarders) that must disclose before tick t, not yet
## disclosed. {} unless some living player still has a sealed slot after t.
func _disclosures_needed(t: int) -> Dictionary:
	var any := false
	for p in alive_players():
		for s in range(t + 1, PlayerState.TICKS):
			if p.plan[s] == SEALED:
				any = true
	if not any:
		return {}
	var out := {}
	var unc: Dictionary = _steal_dry_run(t)["uncertain"]
	for v in unc:
		if not _disclosed.has(v):
			out[v] = unc[v]
	return out


## Resolve tick t on a scratch clone to find the Boarding Party steals:
## returns {"uncertain": {victim: boarders}, "picks": {victim: cards}}.
## fill_player's sealed later slots are first filled from fill_plan (for
## steal_disclosure()). Never changes this match or its rng.
func _steal_dry_run(t: int, fill_player: int = -1, fill_plan: Array = []) -> Dictionary:
	var c = clone(false)
	if fill_player >= 0:
		var cp = c.players[fill_player]
		for s in range(t + 1, PlayerState.TICKS):
			if cp.plan[s] == SEALED:
				cp.plan[s] = fill_plan[s]
	c._steal_probe = {"uncertain": {}, "picks": {}}
	TickResolver.resolve_tick(c, t)
	return c._steal_probe


## True when nobody but victim v can know which market cards it could lose
## this tick: it holds a candidate and has a sealed later slot.
func _steal_uncertain(v: int, tick: int) -> bool:
	var p = players[v]
	var sealed_later := false
	for s in range(tick + 1, PlayerState.TICKS):
		if p.plan[s] == SEALED:
			sealed_later = true
	return sealed_later and not TickResolver.stealable_cards(self, p, tick).is_empty()


## Called by TickResolver._apply_steals(): the cards victim v's boarders take
## (in boarding order), given one rng draw per boarder. Computed from the hand
## when its mat is known; otherwise the victim's disclosure, recorded so its
## later reveals can check it.
func _steal_cards(v: int, tick: int, draws: Array) -> Array:
	var p = players[v]
	var cand := TickResolver.stealable_cards(self, p, tick)
	if _steal_probe != null:
		if _steal_uncertain(v, tick):
			_steal_probe["uncertain"][v] = draws.size()
			return []
		var picks := TickResolver.pick_steals(cand, draws)
		_steal_probe["picks"][v] = picks.duplicate()
		return picks
	if not _steal_uncertain(v, tick):
		return TickResolver.pick_steals(cand, draws)
	var cards: Array = _disclosed.get(v, []).duplicate()
	var pending := []
	for s in range(tick + 1, PlayerState.TICKS):
		if p.plan[s] == SEALED:
			pending.append(s)
	_steal_claims.append({"tick": tick, "victim": v, "candidates": cand, "draws": draws.duplicate(),
		"cards": cards.duplicate(), "pending": pending, "mat": [], "open": true})
	return cards


## True when tick t can resolve now: every living player's slot t is known
## and every needed steal disclosure is in. Always true in whole-plan turns.
func _tick_ready(t: int) -> bool:
	return _unrevealed(t).is_empty() and _disclosures_needed(t).is_empty()


func _any_sealed() -> bool:
	for p in alive_players():
		if SEALED in p.plan:
			return true
	return false


func _reset_sealed() -> void:
	_stepwise = false
	_seal_ticks = {}
	_turn_gains = []
	_disclosed = {}
	_steal_claims = []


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
##
## Sealed turns (seal_plan()): resolving goes one tick at a time. Before tick
## t, every living player's slot t must be known (reveal_slot()) and every
## needed steal disclosure in (disclose_steal()); until then the match waits
## in Phase.REVEALING with next_tick = t, and calling resolve_turn() returns
## [] and changes nothing (like a choice pause). The first call (from
## PLANNING) only moves to REVEALING if tick 0 is not ready yet.
func resolve_turn() -> Array:
	var events: Array = []
	var first_tick := 0
	if phase == Phase.CHOOSING and not pending_choices().is_empty():
		return events  # waiting for answers: not an error, nothing changes
	if phase == Phase.REVEALING and not _tick_ready(_next_tick):
		return events  # waiting for reveals: not an error, nothing changes
	var err := _resolve_error()
	if err != "":
		push_error("resolve_turn(): " + err)
		return events
	actions.append({"type": "resolve_turn", "turn": turn})
	if phase == Phase.CHOOSING:
		_apply_choices(events)
		first_tick = _next_tick
	elif phase == Phase.REVEALING:
		first_tick = _next_tick
	else:
		_stepwise = _any_sealed()
	for t in range(first_tick, PlayerState.TICKS):
		if not _tick_ready(t):
			_next_tick = t
			phase = Phase.REVEALING
			return events
		var live_before := alive_players()
		var tick_events: Array = TickResolver.resolve_tick(self, t)
		_disclosed.clear()
		if _stepwise:
			for e in tick_events:
				if e["type"] == "steal":
					_turn_gains.append([e["player"], e["card"], t])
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
	_next_tick = 0  # the turn is resolved; both paths end here the same way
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
		Phase.REVEALING:
			if not _tick_ready(_next_tick):
				return "waiting for reveals or steal disclosures of tick %d" % _next_tick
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
## A sealed answer ({"slot": s}, sealed turns) leaves SEALED in the slot: its
## card is revealed at tick s.
static func _apply_answer_to_plan(plan: Array, kind: String, a: Dictionary) -> void:
	if kind == "replan" and a.has("slot"):
		plan[a["slot"]] = a.get("card", SEALED)


func _answer_replan(c: Dictionary, answer: Dictionary) -> String:
	if c.get("sealed", false):
		# Sealed turn: name only the slot; the new card stays face down
		# until reveal_slot() at that tick.
		if answer.has("card"):
			return "Sealed turn: answer {\"slot\": s} only; the card is revealed at its tick"
		var serr := _check_keys(answer, ["slot"])
		if serr != "":
			return serr
		if not answer.is_empty():
			if not _is_whole(answer["slot"]) or not (_to_int(answer["slot"]) in c["slots"]):
				return "Can only re-plan a later slot"
			c["answer"] = {"slot": _to_int(answer["slot"])}
		c["answered"] = true
		return ""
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
	if _stepwise:
		# Sealed turn: the cards behind sealed later slots are unknown, but
		# each is a distinct hand card, so the number of free cards is known.
		# `cards` is then every hand card not known to be in a later slot
		# (it may include sealed ones); the owner's client knows which.
		var filled := 0
		for s in later:
			if p.plan[s] != "":
				filled += 1
		if later.is_empty() or p.hand.size() - filled <= 0:
			return {}
		return {"player": p.index, "tick": t, "kind": kind, "card": id, "answered": false, "answer": {},
			"slots": later, "cards": free, "sealed": true}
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
		if c["kind"] == "replan" and a.has("slot") and not a.has("card"):
			# Sealed answer: the slot now holds a new face-down card, sealed
			# after tick t (cards gained up to tick t may go in it). The card
			# that was there is back in hand at once (it never left `hand`).
			# A steal disclosure still waiting for that slot's old card can
			# no longer be checked.
			if not _seal_ticks.has(i):
				_seal_ticks[i] = [-1, -1, -1]
			_seal_ticks[i][a["slot"]] = t
			for cl in _steal_claims:
				if cl["open"] and cl["victim"] == i and a["slot"] in cl["pending"]:
					cl["open"] = false
					cl["unverifiable"] = true
		elif c["kind"] == "replan" and a.has("slot"):
			out.append({"type": "replan", "tick": t, "player": i, "slot": a["slot"], "card": a["card"],
				"private_to": i})
		if c["kind"] == "replan" and a.has("slot"):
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
	if phase == Phase.CHOOSING or phase == Phase.PLACEMENT or phase == Phase.REVEALING:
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
	_reset_sealed()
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
	if phase == Phase.REVEALING:
		return "the turn is resolving slot by slot; reveal_slot() and resolve_turn()"
	if phase == Phase.PLACEMENT:
		return "Flagships are still being placed; see place_ship()"
	if phase == Phase.GAME_OVER:
		return "the game is over"
	return ""


# ---------------------------------------------------------------- removing a player
#
# Online play (rules v0.29, "Online play: removed players"): the lobby owner
# may remove (kick) a stalled player at any time; their Flagship sinks at
# once. Who may do it is a protocol rule; the engine only checks the target.

## Remove player i from the game now: their Flagship sinks (hull 0) with the
## usual sunk-player clean-up: their hand leaves the game at once, their
## unrevealed plan slots are emptied (revealed ones stay on the mat), their
## open choice is dropped, and at the next clean-up their played market cards
## go to the market discard and their played starters leave the game.
## Placement and shopping order skip them. Then the normal win check: if one
## Flagship (or none) is left afloat, the game is over. History gets a public
## {"type": "player_removed", "turn", "player"} event (and "game_over" if
## the game ends). Returns "" or an error (remove_player_error()).
## Timing (designer ruling D2, 2026-11-30): a tick resolves atomically inside
## resolve_turn(), so a removal always lands between ticks; while REVEALING
## (waiting before tick k) the ship takes no part in tick k or later.
## Ruling D1: a card of i already revealed for tick k (REVEALING) does not
## resolve but counts as played: it stays on the mat (plan[k], `played`).
## Every steal disclosure for tick k (all victims') is dropped, since the
## boarders changed: steals_needed() recomputes and the victims disclose again
## (removals_this_turn() lets netcode tell the new round from the old one).
func remove_player(player_index: int) -> String:
	var err := remove_player_error(player_index)
	if err != "":
		return err
	var p = players[player_index]
	p.alive = false
	p.hull = 0
	var revealed := _revealed_ticks()
	if phase == Phase.REVEALING:
		var card: String = p.plan[_next_tick]
		if card != "" and card != SEALED:
			# D1: revealed for the pending tick, never resolves, counts as played.
			p.played.append(card)
			revealed = _next_tick + 1
		_disclosed.clear()
		# Claims of earlier ticks on i's later reveals can never be checked now.
		for cl in _steal_claims:
			if cl["open"] and cl["victim"] == player_index:
				cl["open"] = false
				cl["unverifiable"] = true
	p.hand.clear()
	for s in range(revealed, PlayerState.TICKS):
		p.plan[s] = ""
	_choices.erase(player_index)
	_disclosed.erase(player_index)
	actions.append({"type": "remove_player", "turn": turn, "player": player_index})
	history.append({"type": "player_removed", "turn": turn, "player": player_index})
	var events: Array = []
	if _check_game_over(events):
		_choices.clear()
		return ""
	_finish_placement_if_done()
	return ""


## "" if remove_player(player_index) would succeed now, else its error. No
## side effects, nothing logged.
func remove_player_error(player_index: int) -> String:
	if phase == Phase.GAME_OVER:
		return "The game is over"
	if player_index < 0 or player_index >= players.size():
		return "No such player"
	if not players[player_index].alive:
		return "Player is already sunk"
	return ""


## How many players were removed during the current turn (counted from the
## public `player_removed` history events whose `turn` is the current turn).
## A removal while REVEALING drops every steal disclosure of the pending tick,
## so netcode can key a disclosure by (turn, tick, removals_this_turn()) and
## accept a fresh one from the same seat once this number has grown. Needs the
## history (a clone(false) has none, so it reads 0 there). Read-only.
func removals_this_turn() -> int:
	var n := 0
	for k in range(history.size() - 1, -1, -1):
		var e: Dictionary = history[k]
		if e.get("type", "") != "player_removed":
			continue
		if int(e.get("turn", -1)) == turn:
			n += 1
		elif int(e.get("turn", -1)) < turn:
			break
	return n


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
	var from_tick := _next_tick if (phase == Phase.CHOOSING or phase == Phase.REVEALING) else 0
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
		"next_tick": _next_tick if (phase == Phase.CHOOSING or phase == Phase.REVEALING) else 0,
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
		# Sealed turns (v0.29): who must still reveal / disclose before the
		# tick next_tick resolves (both public).
		"stepwise": _stepwise,
		"awaiting_reveal": reveal_needed(),
		"awaiting_disclosure": steals_needed(),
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
#   {"type": "seal", "turn", "player", "filled": [b, b, b]}         (v0.29)
#   {"type": "reveal_slot", "turn", "tick", "player", "card"}       (v0.29)
#   {"type": "disclose", "turn", "tick", "player", "cards"}         (v0.29)
#   {"type": "remove_player", "turn", "player"}                     (v0.29)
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
		"seal":
			return seal_plan(i, a["filled"])
		"reveal_slot":
			return reveal_slot(i, a["card"])
		"disclose":
			return disclose_steal(i, a["cards"])
		"remove_player":
			return remove_player(i)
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
	if atype in ["place", "plan", "choice", "buy", "finish_shopping", "seal", "reveal_slot", "disclose",
			"remove_player"]:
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
		"seal":
			if not a.has("filled"):
				return "Seal needs exactly 3 slots"
			return seal_error(i, a["filled"])
		"reveal_slot", "disclose":
			if a.has("tick") and phase == Phase.REVEALING \
					and (not _is_whole(a["tick"]) or _to_int(a["tick"]) != _next_tick):
				return "Action is for tick %s, the match is on tick %d" % [str(a["tick"]), _next_tick]
			if atype == "reveal_slot":
				return reveal_error(i, a.get("card"))
			return disclose_error(i, a.get("cards"))
		"remove_player":
			return remove_player_error(i)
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
		"sealed": _sealed_state(),
		"rng_seed": str(rng.seed), "rng_state": str(rng.state),
		"history": history, "actions": actions,
	})


## Sealed-turn bookkeeping (to_dict(), state_hash()); all empty outside a
## sealed turn and after clean-up. Dictionary keys in seat order.
func _sealed_state() -> Dictionary:
	var ticks := []
	var tk: Array = _seal_ticks.keys()
	tk.sort()
	for k in tk:
		ticks.append([k, _seal_ticks[k]])
	var disc := []
	var dk: Array = _disclosed.keys()
	dk.sort()
	for k in dk:
		disc.append([k, _disclosed[k]])
	return {"stepwise": _stepwise, "seal_ticks": ticks, "gains": _turn_gains, "disclosed": disc,
		"claims": _steal_claims}


## SHA-256 (64 lowercase hex chars) of everything that affects future play,
## for lockstep desync checks: map and card data version, phase, turn, next
## tick, first buyer, turn-limit setting, placement progress, every player
## (index, colour, hull, alive, pos, facing, status, coin_earned, coin, hand
## as a sorted multiset, plan, played), mines (in insertion order), market deck /
## row / discard (in order), open choices (answers included, `cards` sorted),
## who has finished shopping, the sealed-turn bookkeeping (v0.29), the rng
## state and the history length. In a sealed turn the match holds no secret
## (sealed slots are SEALED on every client), so it may be compared anytime.
## Not covered: the action log, `replayable`, the rng seed (only the state
## drives future draws) and history contents. Equal states give equal hashes
## on every machine: the input is a canonical string (Dictionary keys sorted,
## type-tagged, whole floats written as ints), never Godot's hash().
## Read-only; safe in any phase. It includes hidden state (plans, answers),
## so compare it only between matches that applied the same inputs.
func state_hash() -> String:
	var parts := PackedStringArray()
	_canon_into(parts, [
		"tob-state-3", board.map_name, str(db.version), phase, turn, _next_tick, first_buyer,
		use_turn_limit, _placed, str(rng.state), history.size(),
	])
	for p in players:
		var hand: Array = p.hand.duplicate()
		hand.sort()
		_canon_into(parts, [p.index, p.color, p.hull, p.alive, p.pos, p.facing, p.status,
			p.coin_earned, p.coin, hand, p.plan, p.played])
	# Insertion order, as the resolver and to_dict() walk them, so a
	# divergence in mine order is caught too (tob-state-3).
	var mine_list := []
	for cell in mines:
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
	_canon_into(parts, _sealed_state())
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
	c._stepwise = _stepwise
	c._seal_ticks = _seal_ticks.duplicate(true)
	c._turn_gains = _turn_gains.duplicate(true)
	c._disclosed = _disclosed.duplicate(true)
	c._steal_claims = _steal_claims.duplicate(true)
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
## Sealed turns (rules v0.29): this match never knows the cards behind SEALED
## slots, so they can't leak; in the clone every SEALED slot of another
## player is treated like an unrevealed slot above (a random hand card while
## REVEALING or CHOOSING, empty while PLANNING), and the cards revealed for the
## tick about to resolve stay. The viewer's own SEALED slots take own_plan[s]
## (the viewer's real cards, which only its client knows; pass them), or are
## treated like another player's when own_plan is not given. The clone has no
## SEALED slot left and is an ordinary whole-plan match: its choices take
## {"slot", "card"} answers (a held sealed answer of the viewer is reset to
## unanswered) and it needs no reveals or disclosures.
func clone_for(viewer: int, rng: RandomNumberGenerator, with_history: bool = false, own_plan: Array = []):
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
			_fill_own_sealed(p, revealed, own_plan, rng)
			continue
		_redeal(p, players[p.index], revealed, rng)
	c._reset_sealed()
	if c.phase == Phase.CHOOSING:
		for k in c._choices:
			var ch: Dictionary = c._choices[k]
			var sealed: bool = ch.get("sealed", false)
			ch.erase("sealed")
			if k == viewer and not sealed:
				continue  # the viewer's own whole-plan choice stays exactly
			# Another player's choice, or the viewer's sealed one: a held
			# {"slot"} answer has no card in a whole-plan clone.
			if k != viewer or (ch["answer"].has("slot") and not ch["answer"].has("card")):
				ch["answered"] = false
				ch["answer"] = {}
			if ch["kind"] == "replan":
				ch["cards"] = c._free_hand_cards(c.players[k], int(ch["tick"]))
	return c


## clone_for(): the viewer's own SEALED slots get own_plan[s] when given (a
## String), else what an unrevealed slot of another player gets.
func _fill_own_sealed(p, revealed: int, own_plan: Array, rng: RandomNumberGenerator) -> void:
	if not p.alive:
		return
	var free: Array = p.hand.duplicate()
	for s in range(PlayerState.TICKS):
		if p.plan[s] != SEALED:
			free.erase(p.plan[s])
	for s in range(PlayerState.TICKS):
		if p.plan[s] != SEALED:
			continue
		if own_plan.size() == PlayerState.TICKS and typeof(own_plan[s]) == TYPE_STRING and own_plan[s] != SEALED:
			p.plan[s] = own_plan[s]
			free.erase(own_plan[s])
		elif (phase == Phase.CHOOSING or phase == Phase.REVEALING) and s >= revealed:
			free.sort()
			PlayerState.shuffle(free, rng)
			p.plan[s] = free.pop_back() if not free.is_empty() else ""
		else:
			p.plan[s] = ""


## Ticks whose cards are already revealed: 0 while planning, the paused tick
## + 1 while choosing, all 3 once the turn is resolved. While REVEALING:
## next_tick (the tick about to resolve, whose slot may be revealed only for
## some players: see _redeal()).
func _revealed_ticks() -> int:
	match phase:
		Phase.PLANNING, Phase.PLACEMENT:
			return 0
		Phase.CHOOSING, Phase.REVEALING:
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
	var keep := {}
	if phase == Phase.REVEALING and orig.plan[revealed] != SEALED:
		# Sealed turn: this tick's slot is revealed (or a drift): public.
		keep[revealed] = true
		free.erase(orig.plan[revealed])
	for s in range(revealed, PlayerState.TICKS):
		if keep.has(s):
			p.plan[s] = orig.plan[s]
		elif (phase != Phase.CHOOSING and phase != Phase.REVEALING) or orig.plan[s] == "":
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
	_next_tick = 0  # the turn is resolved (same as resolve_turn())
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
