extends RefCounted
## One admiral and their Flagship. Plain data plus small helpers; rules live in
## tick_resolver.gd and match.gd.
## Use via: const PlayerState = preload("res://scripts/core/player_state.gd")

const MAX_HULL := 8
const HAND_SIZE := 5
const TICKS := 3

var index: int = 0
var color: String = "Red"
var hull: int = MAX_HULL
var alive: bool = true
var pos: Vector2i = Vector2i.ZERO
var facing: int = 0

var deck: Array = []      # card ids, top of deck = last element
var hand: Array = []
## Face up and fully public (rules v0.24): anyone may look through it.
var discard: Array = []   # top = last element
var plan: Array = ["", "", ""]  # card id per tick, "" = drift
## Cards played (revealed) this turn, in tick order: they stay on the command
## mat until clean-up (Match.end_turn()), then starters go to `discard` and
## market cards to Match.market_discard. Never in `discard` during the turn,
## so Boarding Party can't steal a card played this turn.
var played: Array = []

var coin_earned: int = 0  # coin from cards played this turn
var coin: int = 0         # coin available in this turn's market phase

## Temporary effects. Keys used by the resolver:
## "evade": Array of remaining reductions per tick, e.g. [1, 1] for Smoke.
## "slowed": true for the rest of the turn (Chain Shot).
## "head_of_steam": extra forward hexes for the next card this turn.
var status: Dictionary = {}


func reset_turn_state() -> void:
	plan = ["", "", ""]
	coin_earned = 0
	coin = 0
	status.erase("slowed")
	status.erase("head_of_steam")


func draw(n: int, rng: RandomNumberGenerator) -> void:
	for _i in range(n):
		if deck.is_empty():
			if discard.is_empty():
				return
			deck = discard.duplicate()
			discard.clear()
			shuffle(deck, rng)
		hand.append(deck.pop_back())


## Put a card on top of the discard pile.
func discard_add(id: String) -> void:
	discard.append(id)


## Take the top card of the discard pile ("" if empty).
func discard_take_top() -> String:
	if discard.is_empty():
		return ""
	return discard.pop_back()


## An independent deep copy (Match.clone()).
func copy():
	var p = get_script().new()
	p.index = index
	p.color = color
	p.hull = hull
	p.alive = alive
	p.pos = pos
	p.facing = facing
	p.deck = deck.duplicate()
	p.hand = hand.duplicate()
	p.discard = discard.duplicate()
	p.plan = plan.duplicate()
	p.played = played.duplicate()
	p.coin_earned = coin_earned
	p.coin = coin
	p.status = status.duplicate(true)
	return p


## Deterministic Fisher-Yates using the match RNG (never use Array.shuffle():
## it uses the global RNG and breaks replays and netcode).
static func shuffle(arr: Array, rng: RandomNumberGenerator) -> void:
	for i in range(arr.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp = arr[i]
		arr[i] = arr[j]
		arr[j] = tmp


func to_dict() -> Dictionary:
	return {
		"index": index, "color": color, "hull": hull, "alive": alive,
		"pos": [pos.x, pos.y], "facing": facing,
		"deck": deck.duplicate(), "hand": hand.duplicate(), "discard": discard.duplicate(),
		"plan": plan.duplicate(), "played": played.duplicate(), "coin_earned": coin_earned, "coin": coin,
		"status": status.duplicate(true),
	}
