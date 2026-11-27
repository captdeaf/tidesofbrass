extends RefCounted
## Minimal base class for unit tests (no addon needed).
## Each test file extends this and defines methods named test_*.
## Run all tests: godot --headless --path godot -s res://tests/run_tests.gd

const Hex = preload("res://scripts/core/hex.gd")
const Match = preload("res://scripts/core/match.gd")
const TickResolver = preload("res://scripts/core/tick_resolver.gd")

var failures: Array = []


func reset() -> void:
	failures = []


func check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)


func check_eq(actual, expected, msg: String) -> void:
	if actual != expected:
		failures.append("%s: expected %s, got %s" % [msg, str(expected), str(actual)])


## A 2-player match on the blank map with both ships placed by hand.
func duel(p0_pos: Vector2i, p0_facing: int, p1_pos: Vector2i, p1_facing: int):
	var m = Match.create(2, "blank", 7)
	m.place(0, p0_pos, p0_facing)
	m.place(1, p1_pos, p1_facing)
	return m


## Resolve a single tick with the given cards ("" = drift) without hand checks.
func run_tick(m, cards: Array, tick: int = 0) -> Array:
	for i in range(cards.size()):
		var plan := ["", "", ""]
		plan[tick] = cards[i]
		m.players[i].plan = plan
	return TickResolver.resolve_tick(m, tick)
