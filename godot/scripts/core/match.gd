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
## Use via: const Match = preload("res://scripts/core/match.gd")

const Hex = preload("res://scripts/core/hex.gd")
const CardDB = preload("res://scripts/core/card_db.gd")
const Board = preload("res://scripts/core/board.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
const TickResolver = preload("res://scripts/core/tick_resolver.gd")

const MARKET_ROW_SIZE := 5
const TURN_LIMIT := 15  # optional rule; see docs/RULES.md "Victory"

enum Phase { PLANNING, RESOLVED, MARKET, GAME_OVER, CHOOSING, PLACEMENT }

## Action types that open a player choice after the Act step of their tick.
const CHOICE_KINDS := ["spy", "replan", "scrap"]

var db
var board
var rng := RandomNumberGenerator.new()
var players: Array = []
var market_deck: Array = []   # top = last element
var market_row: Array = []
var market_discard: Array = [] # played market cards; reshuffled into market_deck when it runs out
var scrapped: Array = []      # cards removed from the game by Refit (scrap)
var mines: Dictionary = {}    # Vector2i -> {armed: bool, damage: int}
var turn: int = 0
var first_buyer: int = 0
var phase: int = Phase.PLANNING
var history: Array = []       # every event, in order, for replays
var use_turn_limit := false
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
	players.clear()
	var seats: Array = board.seats_for(player_count)
	for i in range(player_count):
		var p = PlayerState.new()
		p.index = i
		p.color = seats[i]
		p.deck = db.starter_deck()
		PlayerState.shuffle(p.deck, rng)
		players.append(p)
		if not manual_placement:
			auto_place(p)
	market_deck = db.market_deck()
	PlayerState.shuffle(market_deck, rng)
	market_row.clear()
	_refill_row()
	# Rules: Flagships are placed clockwise from Red; the last to place is First Buyer.
	# placement_order() is seat order, so this is the last player who placed.
	# (Manual placement sets it again when the last ship is placed.)
	first_buyer = player_count - 1
	turn = 0
	_placed.clear()
	phase = Phase.PLACEMENT if manual_placement else Phase.PLANNING


## Default placement: a middle hex of the home edge, one row in, facing the centre.
## Used by create() unless manual_placement is set.
func auto_place(p) -> void:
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
	place(p.index, best, _facing_towards_centre(best))


## Unchecked placement anywhere on the board (no turn, edge or phase checks).
## For auto_place(), tests and scripted scenarios only; real setup with player
## input goes through place_ship(). Not recorded in history.
func place(player_index: int, pos: Vector2i, facing: int) -> void:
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
	place(i, c, f)
	_placed.append(i)
	history.append({"type": "place", "player": i, "pos": [c.x, c.y], "facing": f})
	if _placed.size() == players.size():
		first_buyer = i
		phase = Phase.PLANNING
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

func start_turn() -> void:
	if phase == Phase.CHOOSING:
		push_error("start_turn(): choices are still pending; answer them and call resolve_turn()")
		return
	if phase == Phase.PLACEMENT:
		push_error("start_turn(): Flagships are still being placed; see place_ship()")
		return
	turn += 1
	for p in alive_players():
		p.reset_turn_state()
		p.draw(PlayerState.HAND_SIZE, rng)
	phase = Phase.PLANNING


## plan: 3 entries, each a card id from the player's hand or "" to drift.
## Returns "" on success or an error message.
func submit_plan(player_index: int, plan: Array) -> String:
	var p = players[player_index]
	if phase == Phase.CHOOSING:
		return "The turn is resolving"
	if phase == Phase.PLACEMENT:
		return "Flagships are still being placed"
	if not p.alive:
		return "Player is sunk"
	if plan.size() != PlayerState.TICKS:
		return "Plan needs exactly 3 slots"
	var hand_copy: Array = p.hand.duplicate()
	for id in plan:
		if id == "":
			continue
		if not (id in hand_copy):
			return "Card %s is not in hand" % id
		hand_copy.erase(id)
	p.plan = plan.duplicate()
	return ""


func all_plans_submitted() -> bool:
	# A plan of three drifts is legal, so "submitted" is tracked by the caller
	# (UI/netcode). This helper exists for symmetry and future lock-in state.
	return phase == Phase.PLANNING


# ---------------------------------------------------------------- resolving

## Resolve ticks 1-3. Returns the events for playback.
## If a tick opens player choices (Spy, Re-plan, Scrap), resolving pauses after
## that tick: is_choosing() becomes true and the events so far are returned.
## Answer every pending choice with answer_choice(), then call resolve_turn()
## again: it applies all answers together and continues with the next tick.
## While some choice is unanswered, calling it returns [] and changes nothing.
func resolve_turn() -> Array:
	var events: Array = []
	var first_tick := 0
	if phase == Phase.PLACEMENT:
		push_error("resolve_turn(): Flagships are still being placed; see place_ship()")
		return events
	if phase == Phase.CHOOSING:
		if not pending_choices().is_empty():
			return events
		_apply_choices(events)
		first_tick = _next_tick
	for t in range(first_tick, PlayerState.TICKS):
		var live_before := alive_players()
		var tick_events: Array = TickResolver.resolve_tick(self, t)
		events.append_array(tick_events)
		history.append_array(tick_events)
		# Played cards: starters go to the player's discard, market cards to
		# the shared market discard (they still earned their coin this turn).
		for p in live_before:
			var id: String = p.plan[t]
			if id == "":
				continue
			# Cards leave the hand only when played, so a ship that sinks
			# mid-turn keeps its unplayed planned cards in hand.
			p.hand.erase(id)
			if db.is_market_card(id):
				market_discard.append(id)
			else:
				p.discard.append(id)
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
# Spy (Intercepted Signals), Re-plan (Change Orders) and Scrap (Refit) need a
# decision. Every choice opened by a tick is made after that tick's Act step;
# players answer without seeing each other's answers, and all answers take
# effect together when resolve_turn() continues (docs/RULES.md, "Choices").
#
# Answers are plain JSON-safe Dictionaries, and each final answer is recorded
# in history as {"type": "choice", turn, tick, player, kind, answer}. Feeding
# that `answer` back to answer_choice() replays the choice exactly:
#   any kind:  {}                              decline (do nothing)
#   "spy":     {"look": enemy}                 look; then a second answer
#                                              {"swap": [a, b]} or {} / {"swap": []}
#                                              if a swap is possible (ticks a, b > tick)
#              {"look": enemy, "swap": [a, b]} look and swap in one answer
#              {"look": enemy, "swap": []}     look, no swap, in one answer
#                                              ("swap": null also means no swap)
#              When a swap was possible, the recorded answer always has "swap"
#              ([] if declined), so each record replays in a single call.
# Events from choices (choice, spy_look, replan, scrap) carry "private_to":
# the player who may see them. They stay in history for replays.
#   "replan":  {"slot": s, "card": id}         put card id from hand in later
#                                              slot s (its card returns to hand)
#   "scrap":   {"card": id}                    remove card id from the game
# Slots and ticks are 0-based (0, 1, 2), like PlayerState.plan.

## True while the turn is paused waiting for choices.
func is_choosing() -> bool:
	return phase == Phase.CHOOSING


## Open choices that still need an answer, ordered by player. Each entry is a
## copy of the choice (see choice_for()) WITHOUT the private fields `seen` and
## `answer`, so this list is safe to show to every player.
func pending_choices() -> Array:
	var out := []
	if phase != Phase.CHOOSING:
		return out
	var keys := _choices.keys()
	keys.sort()
	for i in keys:
		if not _choices[i]["answered"]:
			var c: Dictionary = _choices[i].duplicate(true)
			c.erase("seen")
			c.erase("answer")
			out.append(c)
	return out


## The choice open for this player in the current pause, answered or not, or
## {} if none. Fields: player, tick, kind, card (the card that opened it),
## answered, answer (so far), and per kind:
##   spy:    stage ("look" | "swap"), targets (living enemy indices),
##           swap_slots ([[a, b]] or []), seen ({} until looked, then
##           {target, card, drift}; card is "" for an empty slot = drift).
##           PRIVATE: `seen` and `answer` belong to this player only. Send
##           choice_for(i) to player i alone (netcode must never broadcast it).
##   replan: slots (later slot indices), cards (hand cards not planned later)
##   scrap:  cards (hand cards not planned later)
func choice_for(player_index: int) -> Dictionary:
	if phase != Phase.CHOOSING or not _choices.has(player_index):
		return {}
	return _choices[player_index].duplicate(true)


## Answer this player's open choice (formats above). Returns "" or an error;
## an invalid answer changes nothing. A Spy look can be followed by a swap
## answer; every other answer completes the choice and cannot be changed.
func answer_choice(player_index: int, answer: Dictionary) -> String:
	if phase != Phase.CHOOSING:
		return "No choices are pending"
	if not _choices.has(player_index):
		return "No choice for this player"
	var c: Dictionary = _choices[player_index]
	if c["answered"]:
		return "Choice already answered"
	match c["kind"]:
		"spy":
			return _answer_spy(c, answer)
		"replan":
			return _answer_replan(c, answer)
		"scrap":
			return _answer_scrap(c, answer)
	return "Unknown choice"


func _answer_spy(c: Dictionary, answer: Dictionary) -> String:
	var allowed := ["look", "swap"] if c["stage"] == "look" else ["swap"]
	var err := _check_keys(answer, allowed)
	if err != "":
		return err
	if answer.is_empty():
		if c["stage"] == "swap" and not c["swap_slots"].is_empty():
			c["answer"]["swap"] = []  # looked, then declined the swap
		c["answered"] = true
		return ""
	if c["stage"] == "look" and not answer.has("look"):
		return "Choose an enemy to look at first"
	var target := -1
	if answer.has("look"):
		target = _to_int(answer["look"])
		if not (target in c["targets"]):
			return "Not a living enemy"
	# "swap": [] or null is an explicit "no swap" and completes the choice.
	var swap_given: bool = answer.has("swap")
	var swap := []
	if swap_given and not _is_no_swap(answer["swap"]):
		swap = _to_slot_pair(answer["swap"])
		if not (swap in c["swap_slots"]):
			return "Can only swap your two later slots"
	if target >= 0:
		var card: String = players[target].plan[int(c["tick"]) + 1]
		c["seen"] = {"target": target, "card": card, "drift": card == ""}
		c["answer"]["look"] = target
		c["stage"] = "swap"
	if c["swap_slots"].is_empty():
		c["answered"] = true
	elif not swap.is_empty() or swap_given:
		# Record "swap" (possibly []) so the history record alone replays the
		# whole choice in one answer_choice() call.
		c["answer"]["swap"] = swap
		c["answered"] = true
	return ""


func _is_no_swap(v) -> bool:
	return typeof(v) == TYPE_NIL or (typeof(v) == TYPE_ARRAY and v.is_empty())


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


func _answer_scrap(c: Dictionary, answer: Dictionary) -> String:
	var err := _check_keys(answer, ["card"])
	if err != "":
		return err
	if not answer.is_empty():
		if typeof(answer["card"]) != TYPE_STRING or not (answer["card"] in c["cards"]):
			return "Card is not in hand (or is already planned)"
		c["answer"] = {"card": answer["card"]}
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


## [a, b] as two sorted ints, or [] if malformed.
func _to_slot_pair(v) -> Array:
	if typeof(v) != TYPE_ARRAY or v.size() != 2:
		return []
	var a := _to_int(v[0])
	var b := _to_int(v[1])
	if a < 0 or b < 0 or a == b:
		return []
	return [mini(a, b), maxi(a, b)]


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
## (Spy and Re-plan in tick 3, no living enemy, no free hand card).
func _make_choice(p, t: int, kind: String, id: String) -> Dictionary:
	var c := {"player": p.index, "tick": t, "kind": kind, "card": id, "answered": false, "answer": {}}
	var later: Array = range(t + 1, PlayerState.TICKS)
	match kind:
		"spy":
			if later.is_empty():
				return {}
			var targets := []
			for q in alive_players():
				if q.index != p.index:
					targets.append(q.index)
			if targets.is_empty():
				return {}
			c["stage"] = "look"
			c["targets"] = targets
			c["swap_slots"] = [later] if later.size() == 2 else []
			c["seen"] = {}
		"replan":
			var free := _free_hand_cards(p, t)
			if later.is_empty() or free.is_empty():
				return {}
			c["slots"] = later
			c["cards"] = free
		"scrap":
			var free := _free_hand_cards(p, t)
			if free.is_empty():
				return {}
			c["cards"] = free
	return c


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
		match c["kind"]:
			"spy":
				if a.has("look"):
					out.append({"type": "spy_look", "tick": t, "player": i, "target": a["look"],
						"card": c["seen"]["card"], "drift": c["seen"]["drift"], "private_to": i})
				if a.has("swap") and not a["swap"].is_empty():
					var s0: int = a["swap"][0]
					var s1: int = a["swap"][1]
					var tmp: String = p.plan[s0]
					p.plan[s0] = p.plan[s1]
					p.plan[s1] = tmp
					out.append({"type": "swap", "tick": t, "player": i, "slots": a["swap"].duplicate()})
			"replan":
				if a.has("slot"):
					p.plan[a["slot"]] = a["card"]
					out.append({"type": "replan", "tick": t, "player": i, "slot": a["slot"], "card": a["card"],
						"private_to": i})
			"scrap":
				if a.has("card"):
					p.hand.erase(a["card"])
					scrapped.append(a["card"])
					# Private pending a designer ruling (see docs/ARCHITECTURE.md).
					out.append({"type": "scrap", "tick": t, "player": i, "card": a["card"], "private_to": i})
		events.append_array(out)
		history.append_array(out)
	_choices.clear()


func _compute_income() -> void:
	for p in alive_players():
		var c: int = p.coin_earned
		for b in board.buoys("trade"):
			if _holds(p, b):
				c += 1
		if p.hull * 2 < PlayerState.MAX_HULL:
			c += 1
		p.coin = c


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


## Buy the card at market_row[row_index]. Returns "" or an error.
func buy(player_index: int, row_index: int) -> String:
	if phase != Phase.MARKET:
		return "Not the market phase"
	if current_shopper() != player_index:
		return "Not your turn to shop"
	if row_index < 0 or row_index >= market_row.size():
		return "No card there"
	var id: String = market_row[row_index]
	var cost := int(db.get_card(id)["cost"])
	var p = players[player_index]
	if p.coin < cost:
		return "Not enough coin"
	p.coin -= cost
	p.discard.append(id)
	market_row.remove_at(row_index)
	_refill_row()
	history.append({"type": "buy", "turn": turn, "player": player_index, "card": id})
	return ""


## Mark this player as done shopping. Returns "" or an error (only allowed in
## the market phase; refused while the turn is still resolving or choosing).
func finish_shopping(player_index: int) -> String:
	if phase != Phase.MARKET:
		return "Not the market phase"
	_shopping_done[player_index] = true
	return ""


## Refill the row to MARKET_ROW_SIZE. When the market deck runs out, the
## market discard is shuffled (with Match.rng) to become the new market deck.
## If both are empty, the remaining slots stay empty.
func _refill_row() -> void:
	while market_row.size() < MARKET_ROW_SIZE:
		if market_deck.is_empty():
			if market_discard.is_empty():
				return
			_reshuffle_market_discard()
		market_row.append(market_deck.pop_back())


func _reshuffle_market_discard() -> void:
	market_deck = market_discard
	market_discard = []
	PlayerState.shuffle(market_deck, rng)
	history.append({"type": "market_reshuffle", "turn": turn, "cards": market_deck.size()})


# ---------------------------------------------------------------- end of turn

func end_turn() -> void:
	if phase == Phase.CHOOSING:
		push_error("end_turn(): choices are still pending; answer them and call resolve_turn()")
		return
	if phase == Phase.PLACEMENT:
		push_error("end_turn(): Flagships are still being placed; see place_ship()")
		return
	for p in alive_players():
		# Port buoy: uncontested Flagship on or next to it repairs 2.
		for b in board.buoys("port"):
			if _holds(p, b):
				p.hull = mini(PlayerState.MAX_HULL, p.hull + 2)
		p.discard.append_array(p.hand)
		p.hand.clear()
		p.coin = 0
	first_buyer = _next_alive(first_buyer)
	# Optional limit: the game ends at the end of turn TURN_LIMIT (turn counts
	# from 1); winners() then gives the living Flagship(s) with the most hull.
	if use_turn_limit and turn >= TURN_LIMIT and phase != Phase.GAME_OVER:
		phase = Phase.GAME_OVER
		history.append({"type": "game_over", "winners": winners(), "turn_limit": true})
	if phase != Phase.GAME_OVER:
		phase = Phase.PLANNING


func _next_alive(from_index: int) -> int:
	var n := players.size()
	for k in range(1, n + 1):
		var i := (from_index + k) % n
		if players[i].alive:
			return i
	return from_index


func is_over() -> bool:
	return phase == Phase.GAME_OVER


## Winners: the last Flagship afloat; if the last ones sank together, all of
## them share the win; with the turn limit, the most hull wins.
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
	return last_tick_sunk


# ---------------------------------------------------------------- helpers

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
