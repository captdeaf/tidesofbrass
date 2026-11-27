extends RefCounted
## One game of Tides of Brass: setup, turn flow, market and victory.
## Pure rules code (no Nodes). The UI, AI and netcode all drive a match through
## this API, so the same seed + the same plans + the same purchases always give
## the same result (needed for async play and replays).
##
## Turn flow:
##   start_turn() -> submit_plan() for each player -> resolve_turn()
##   -> market: buy()/finish_shopping() in shopping_order() -> end_turn()
## Use via: const Match = preload("res://scripts/core/match.gd")

const Hex = preload("res://scripts/core/hex.gd")
const CardDB = preload("res://scripts/core/card_db.gd")
const Board = preload("res://scripts/core/board.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
const TickResolver = preload("res://scripts/core/tick_resolver.gd")

const MARKET_ROW_SIZE := 5
const TURN_LIMIT := 15  # optional rule; see docs/RULES.md "Victory"

enum Phase { PLANNING, RESOLVED, MARKET, GAME_OVER }

var db
var board
var rng := RandomNumberGenerator.new()
var players: Array = []
var market_deck: Array = []   # top = last element
var market_row: Array = []
var market_discard: Array = [] # played market cards; reshuffled into market_deck when it runs out
var mines: Dictionary = {}    # Vector2i -> {armed: bool, damage: int}
var turn: int = 0
var first_buyer: int = 0
var phase: int = Phase.PLANNING
var history: Array = []       # every event, in order, for replays
var use_turn_limit := false
var _shopping_done: Dictionary = {}


## Create a match. player_count 2..6, map "blank" | "map1" | "map2" | "map3".
static func create(player_count: int, map: String = "map1", match_seed: int = 1, card_db = null):
	var m = load("res://scripts/core/match.gd").new()
	m.setup(player_count, map, match_seed, card_db)
	return m


func setup(player_count: int, map: String, match_seed: int, card_db = null) -> void:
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
		auto_place(p)
	market_deck = db.market_deck()
	PlayerState.shuffle(market_deck, rng)
	market_row.clear()
	_refill_row()
	# Rules: Flagships are placed clockwise from Red; the last to place is First Buyer.
	first_buyer = player_count - 1
	turn = 0


## Default placement: a middle hex of the home edge, one row in, facing the centre.
## UI and AI may call place() instead during setup.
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


func place(player_index: int, pos: Vector2i, facing: int) -> void:
	var p = players[player_index]
	assert(board.is_valid(pos) and not board.is_island(pos), "Bad placement")
	p.pos = pos
	p.facing = posmod(facing, 6)


func alive_players() -> Array:
	var out := []
	for p in players:
		if p.alive:
			out.append(p)
	return out


# ---------------------------------------------------------------- planning

func start_turn() -> void:
	turn += 1
	for p in alive_players():
		p.reset_turn_state()
		p.draw(PlayerState.HAND_SIZE, rng)
	phase = Phase.PLANNING


## plan: 3 entries, each a card id from the player's hand or "" to drift.
## Returns "" on success or an error message.
func submit_plan(player_index: int, plan: Array) -> String:
	var p = players[player_index]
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

## Resolve ticks 1-3. Returns all events for playback.
func resolve_turn() -> Array:
	var events: Array = []
	for t in range(PlayerState.TICKS):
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


func finish_shopping(player_index: int) -> void:
	_shopping_done[player_index] = true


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
	for p in alive_players():
		# Port buoy: uncontested Flagship on or next to it repairs 2.
		for b in board.buoys("port"):
			if _holds(p, b):
				p.hull = mini(PlayerState.MAX_HULL, p.hull + 2)
		p.discard.append_array(p.hand)
		p.hand.clear()
		p.coin = 0
	first_buyer = _next_alive(first_buyer)
	if use_turn_limit and turn >= TURN_LIMIT and phase != Phase.GAME_OVER:
		phase = Phase.GAME_OVER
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
