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


## Id of the test-only card added by add_test_s3().
const TEST_S3 := "test_straight_3__s3"


## Registers a test-only market card in m.db (and so in its clones): Straight
## 3, no action, cost 1, coin 0 (what Full Steam was before rules v0.27 cut
## it). For tests that need a plain 3-hex mover with no ram damage. It is not
## in the market deck. Returns its id (TEST_S3).
func add_test_s3(m) -> String:
	m.db.cards[TEST_S3] = {"id": TEST_S3, "name": "Test Straight 3", "doctrine": "Speed", "kind": "market",
		"maneuver": "S3", "action": {"type": "none"}, "action_text": "", "rules_text": "",
		"cost": 1, "coin": 0, "count": 1}
	return TEST_S3


## Resolve a single tick with the given cards ("" = drift) without hand checks.
func run_tick(m, cards: Array, tick: int = 0) -> Array:
	for i in range(cards.size()):
		var plan := ["", "", ""]
		plan[tick] = cards[i]
		m.players[i].plan = plan
	return TickResolver.resolve_tick(m, tick)


## A random legal answer to a pending choice (see Match.answer_choice()),
## declining about a quarter of the time. Deterministic for a seeded rng.
func random_answer(c: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	if rng.randi_range(0, 3) == 0:
		return {}
	match c["kind"]:
		"replan":
			return {"slot": c["slots"][rng.randi_range(0, c["slots"].size() - 1)],
				"card": c["cards"][rng.randi_range(0, c["cards"].size() - 1)]}
	return {}
