extends "res://tests/test_case.gd"
## Action lg, replay (Match.from_actions / Match.replay), mid-game resume and
## to_dict() snapshots. Games are played by random "players" that use their own
## RandomNumberGenerator (never m.rng), like RandomBot.

const CardDB = preload("res://scripts/core/card_db.gd")
const MAPS := ["map1", "map2", "map3", "blank"]


# ---------------------------------------------------------------- helpers

func _random_plan(m, i: int, rng: RandomNumberGenerator) -> Array:
	var hand: Array = m.players[i].hand.duplicate()
	var out := []
	for _t in range(3):
		if hand.is_empty() or rng.randi_range(0, 5) == 0:
			out.append("")
			continue
		var k := rng.randi_range(0, hand.size() - 1)
		out.append(hand[k])
		hand.remove_at(k)
	return out


## Plays a random game through the public API, including some refused calls
## (which must not reach the lg). Stops after max_turns if nobody has won.
func _play(n: int, match_seed: int, manual: bool = false, limit: bool = false, max_turns: int = 25,
		card_db = null):
	var m = Match.create(n, MAPS[match_seed % MAPS.size()], match_seed, card_db, manual)
	m.use_turn_limit = limit
	var rng := RandomNumberGenerator.new()
	rng.seed = match_seed * 7919 + n
	while m.current_placer() >= 0:
		var i: int = m.current_placer()
		var cells: Array = m.placement_cells(i)
		check_eq(m.place_ship(i, cells[rng.randi_range(0, cells.size() - 1)], rng.randi_range(0, 5)), "", "place")
	for _t in range(max_turns):
		if m.is_over():
			break
		m.start_turn()
		for p in m.alive_players():
			if rng.randi_range(0, 4) == 0:
				check(m.submit_plan(p.index, ["not_a_card", "", ""]) != "", "bad plan refused")
			if rng.randi_range(0, 4) == 0:
				check_eq(m.submit_plan(p.index, _random_plan(m, p.index, rng)), "", "first plan")
			check_eq(m.submit_plan(p.index, _random_plan(m, p.index, rng)), "", "plan")
		m.resolve_turn()
		var guard := 0
		while m.is_choosing() and guard < 20:
			guard += 1
			for c in m.pending_choices():
				if rng.randi_range(0, 3) == 0:
					check_eq(m.resolve_turn(), [], "resolve_turn is a no-op while answers are missing")
				if m.answer_choice(c["player"], random_answer(c, rng)) != "":
					m.answer_choice(c["player"], {})
			m.resolve_turn()
		check(not m.is_choosing(), "not stuck choosing")
		if m.is_over():
			break
		while m.current_shopper() != -1:
			var i: int = m.current_shopper()
			if rng.randi_range(0, 3) == 0:
				check(m.buy(i, 99) != "", "bad buy refused")
			for _b in range(2):
				var affordable := []
				for r in range(m.market_row.size()):
					if int(m.db.get_card(m.market_row[r])["cost"]) <= m.players[i].coin:
						affordable.append(r)
				if affordable.is_empty() or rng.randi_range(0, 4) == 0:
					break
				# Favour choice cards so games exercise Change Orders.
				var choosy := []
				for r in affordable:
					if m.db.get_card(m.market_row[r])["action"]["type"] in Match.CHOICE_KINDS:
						choosy.append(r)
				if not choosy.is_empty() and rng.randi_range(0, 2) > 0:
					affordable = choosy
				check_eq(m.buy(i, affordable[rng.randi_range(0, affordable.size() - 1)]), "", "buy")
			check_eq(m.finish_shopping(i), "", "finish shopping")
		m.end_turn()
	check(m.replayable, "played only through the checked API")
	return m


## The log as it would come back from a file or the network.
func _json(v):
	return JSON.parse_string(JSON.stringify(v))


## "" if a and b are equal (ints and floats compare by value), else the path
## of the first difference.
func _diff(a, b, path: String = "") -> String:
	var num := [TYPE_INT, TYPE_FLOAT]
	if typeof(a) in num and typeof(b) in num:
		return "" if float(a) == float(b) else "%s: %s != %s" % [path, str(a), str(b)]
	if typeof(a) != typeof(b):
		return "%s: type %d != %d" % [path, typeof(a), typeof(b)]
	if a is Dictionary:
		if a.size() != b.size():
			return "%s: keys %s != %s" % [path, str(a.keys()), str(b.keys())]
		for k in a:
			if not b.has(k):
				return "%s: missing key %s" % [path, str(k)]
			var d := _diff(a[k], b[k], "%s.%s" % [path, str(k)])
			if d != "":
				return d
		return ""
	if a is Array:
		if a.size() != b.size():
			return "%s: size %d != %d" % [path, a.size(), b.size()]
		for i in range(a.size()):
			var d := _diff(a[i], b[i], "%s[%d]" % [path, i])
			if d != "":
				return d
		return ""
	return "" if a == b else "%s: %s != %s" % [path, str(a), str(b)]


## "" if v holds only JSON types (null, bool, int < 2^53, float, String, Array,
## Dictionary with String keys), else the path of the first offender.
func _not_json(v, path: String = "") -> String:
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_FLOAT, TYPE_STRING:
			return ""
		TYPE_INT:
			return "" if absi(v) < Match.MAX_JSON_INT else path + ": int too big for JSON"
		TYPE_ARRAY:
			for i in range(v.size()):
				var e := _not_json(v[i], "%s[%d]" % [path, i])
				if e != "":
					return e
			return ""
		TYPE_DICTIONARY:
			for k in v:
				if typeof(k) != TYPE_STRING:
					return "%s: key %s is not a String" % [path, str(k)]
				var e := _not_json(v[k], "%s.%s" % [path, k])
				if e != "":
					return e
			return ""
	return "%s: type %d is not JSON" % [path, typeof(v)]


func _replay_same(m, label: String) -> void:
	var r: Dictionary = Match.replay(_json(m.actions))
	check_eq(r["error"], "", label + ": replay error")
	if r["match"] == null:
		return
	check_eq(_diff(m.to_dict(), r["match"].to_dict()), "", label + ": replayed state")
	check(m.to_dict() == r["match"].to_dict(), label + ": to_dict() exactly equal (ints stay ints)")


func _types(m) -> Array:
	var out := []
	for a in m.actions:
		out.append(a["type"])
	return out


# ---------------------------------------------------------------- full games

func test_full_random_games_replay_identically() -> bool:
	var seen := {}
	for n in [2, 3, 6]:
		for s in [1, 2, 3, 4]:
			var m = _play(n, s)
			_replay_same(m, "%dp seed %d" % [n, s])
			for t in _types(m):
				seen[t] = true
			for a in m.actions:
				if a["type"] == "choice" and a["answer"].has("slot"):
					seen["replan_answer"] = true
			if m.is_over():
				seen["game_over"] = true
	for t in ["config", "start_turn", "plan", "resolve_turn", "choice", "buy", "finish_shopping",
			"end_turn", "replan_answer", "game_over"]:
		check(seen.has(t), "random games covered " + t)
	return true


func test_manual_placement_and_turn_limit_games_replay() -> bool:
	var ended := 0
	for n in [2, 3, 6]:
		for s in [5, 6]:
			var m = _play(n, s, true, true, 20)
			check_eq(m.actions[0]["manual_placement"], true, "config has manual placement")
			check_eq(m.actions[0]["use_turn_limit"], true, "config has the turn limit")
			check_eq(m.actions[1]["type"], "place", "placements come first")
			check(m.is_over() and m.turn <= Match.TURN_LIMIT, "turn-limit game ends by turn 15")
			if m.is_over():
				ended += 1
			_replay_same(m, "manual+limit %dp seed %d" % [n, s])
	check_eq(ended, 6, "all limit games ended")
	return true


func test_from_actions_returns_live_match() -> bool:
	var m = _play(2, 7)
	var r = Match.from_actions(_json(m.actions))
	check(r != null, "from_actions succeeded")
	check_eq(r.to_dict(), m.to_dict(), "same state")
	return true


func test_large_seed_survives_json() -> bool:
	var big := 1152921504606846979  # > 2^53
	var m = Match.create(3, "map1", big)
	check_eq(typeof(m.actions[0]["seed"]), TYPE_STRING, "big seed stored as a string")
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for _t in range(3):
		m.start_turn()
		for p in m.alive_players():
			m.submit_plan(p.index, _random_plan(m, p.index, rng))
		m.resolve_turn()
		while m.is_choosing():
			for c in m.pending_choices():
				m.answer_choice(c["player"], {})
			m.resolve_turn()
		if m.is_over():
			break
		for i in m.shopping_order():
			m.finish_shopping(i)
		m.end_turn()
	_replay_same(m, "big seed")
	var small = Match.create(2, "map1", 42)
	check_eq(typeof(small.actions[0]["seed"]), TYPE_INT, "normal seed stored as an int")
	return true


# ---------------------------------------------------------------- the log itself

func test_only_successful_calls_are_recorded() -> bool:
	var m = Match.create(2, "map1", 3, null, true)
	check_eq(m.actions.size(), 1, "just the config")
	check(m.place_ship(1, Vector2i.ZERO, 0) != "", "out of turn")
	m.start_turn()  # refused: placing (push_error)
	check_eq(m.actions.size(), 1, "refused calls not logged")
	var c: Vector2i = m.placement_cells(0)[0]
	check_eq(m.place_ship(0, c, 2), "", "place 0")
	check_eq(m.actions[1], {"type": "place", "player": 0, "pos": [c.x, c.y], "facing": 2}, "place entry")
	m.place_ship(1, m.placement_cells(1)[0], 0)
	m.start_turn()
	check_eq(m.actions[3], {"type": "start_turn", "turn": 1}, "start_turn entry")
	var size: int = m.actions.size()
	check(m.submit_plan(0, ["nope", "", ""]) != "", "bad plan")
	check(m.buy(0, 0) != "", "not market")
	check(m.finish_shopping(0) != "", "not market")
	check(m.answer_choice(0, {}) != "", "no choice")
	check_eq(m.actions.size(), size, "failed calls not logged")
	var plan := [m.players[0].hand[0], "", ""]
	check_eq(m.submit_plan(0, plan), "", "plan")
	check_eq(m.actions[size], {"type": "plan", "turn": 1, "player": 0, "plan": plan, "private_to": 0}, "plan entry")
	m.resolve_turn()
	if m.phase == Match.Phase.MARKET:
		size = m.actions.size()
		m.resolve_turn()  # refused: already resolved
		check_eq(m.actions.size(), size, "second resolve refused and not logged")
		check(m.finish_shopping(9) != "", "no such player")
		check_eq(m.actions.size(), size, "bad finish not logged")
	return true


func test_choice_entries_combine_to_history_records() -> bool:
	for s in [1, 2, 3, 4]:
		var m = _play(3, s)
		var combined := {}  # "turn/tick/player" -> answer so far
		for a in m.actions:
			if a["type"] != "choice":
				continue
			check_eq(a.get("private_to"), a["player"], "choice entry is private to its player")
			var key := "%d/%d/%d" % [a["turn"], a["tick"], a["player"]]
			var acc: Dictionary = combined.get(key, {})
			acc.merge(a["answer"])
			combined[key] = acc
		var records := 0
		for e in m.history:
			if e["type"] == "choice":
				records += 1
				var key := "%d/%d/%d" % [e["turn"], e["tick"], e["player"]]
				check_eq(combined.get(key), e["answer"], "log entries add up to the history record " + key)
		check_eq(records, combined.size(), "one history record per logged choice")
	return true


func test_private_entries_are_marked() -> bool:
	var m = _play(3, 2)
	for a in m.actions:
		var private: bool = a["type"] in ["plan", "choice"]
		check_eq(a.has("private_to"), private, "private_to only on plan and choice entries (%s)" % a["type"])
	return true


func test_turn_limit_is_config_only() -> bool:
	var m = Match.create(2, "map1", 1)
	m.use_turn_limit = true
	check_eq(m.actions[0]["use_turn_limit"], true, "config follows the flag before play")
	m.use_turn_limit = false
	check_eq(m.actions[0]["use_turn_limit"], false, "and can be turned off again")
	m.start_turn()
	m.use_turn_limit = true  # refused (push_error): play has started
	check(not m.use_turn_limit, "change refused after the first action")
	check_eq(m.actions[0]["use_turn_limit"], false, "config unchanged")
	return true


func test_unchecked_place_marks_match_not_replayable() -> bool:
	var m = Match.create(2, "blank", 1)
	check(m.replayable, "fresh match is replayable")
	m.place(0, Vector2i.ZERO, 0)
	check(not m.replayable, "place() is not logged")
	check(not m.to_dict()["replayable"], "snapshot says so")
	return true


func test_flow_refused_after_game_over() -> bool:
	var m = _play(2, 1, false, true, 20)
	check(m.is_over(), "game over")
	var size: int = m.actions.size()
	var t: int = m.turn
	m.start_turn()
	m.resolve_turn()
	m.end_turn()
	check(m.submit_plan(0, ["", "", ""]) != "", "no plans after game over")
	check_eq(m.turn, t, "no new turn")
	check_eq(m.actions.size(), size, "nothing logged")
	return true


# ---------------------------------------------------------------- resume

## Replays lg[0 .. k-1], checks the live match, then applies the rest one
## action at a time (as netcode would) and compares with the original.
func _resume(m, lg: Array, k: int, label: String, expect_phase: int = -1) -> void:
	var r: Dictionary = Match.replay(lg, m.db, k)
	check_eq(r["error"], "", label + ": partial replay")
	var live = r["match"]
	if live == null:
		return
	check_eq(live.actions.size(), k, label + ": partial log length")
	if expect_phase >= 0:
		check_eq(live.phase, expect_phase, label + ": paused in the expected phase")
	for j in range(k, lg.size()):
		var err: String = live.apply_action(lg[j])
		if err != "":
			check(false, "%s: action %d: %s" % [label, j, err])
			return
	check_eq(_diff(m.to_dict(), live.to_dict()), "", label + ": resumed game ends identically")


## The default card database with 8 copies of each Change Orders.
func _replan_heavy_db():
	var db = CardDB.load_default()
	for id in ["change_orders__gp", "change_orders__gs"]:
		db.cards[id]["count"] = 8
	return db


func test_resume_mid_game_from_partial_log() -> bool:
	var points := {}
	# The first four games always run; more seeded games are tried only until
	# every resume point is covered (which seed covers what depends on the rules).
	# Rules v0.27: Change Orders is the only choice and the market has two, so
	# two choices in one pause ("between") are rare; the extra games use a
	# card database with more copies of Change Orders (same version, so its
	# logs replay with that database).
	var games: Array = [[3, 1], [3, 2], [6, 3], [6, 4]]
	for extra in range(5, 40):
		games.append([6, extra])
	var heavy = _replan_heavy_db()
	for game in games:
		if int(game[1]) > 4 and points.has("choosing") and points.has("market") and points.has("between"):
			break
		var s: int = game[1]
		var m = _play(game[0], s, true, false, 25, heavy if s > 4 else null)
		var lg: Array = _json(m.actions)
		var t: Array = _types(m)
		_resume(m, lg, 1, "seed %d after config" % s, Match.Phase.PLACEMENT)
		_resume(m, lg, 2, "seed %d mid placement" % s, Match.Phase.PLACEMENT)
		var first_plan := t.find("plan")
		_resume(m, lg, first_plan + 1, "seed %d mid planning" % s, Match.Phase.PLANNING)
		for k in range(1, t.size()):
			# Right after a resolve_turn that paused for choices.
			if t[k - 1] == "resolve_turn" and t[k] == "choice" and not points.has("choosing%d" % s):
				points["choosing%d" % s] = true
				points["choosing"] = true
				_resume(m, lg, k, "seed %d in CHOOSING" % s, Match.Phase.CHOOSING)
			# Between two answers of the same pause (one answered, one open).
			if t[k - 1] == "choice" and t[k] == "choice" and not points.has("between%d" % s):
				points["between%d" % s] = true
				points["between"] = true
				_resume(m, lg, k, "seed %d between answers" % s, Match.Phase.CHOOSING)
			# In the market after a purchase.
			if t[k - 1] == "buy" and not points.has("market%d" % s):
				points["market%d" % s] = true
				points["market"] = true
				_resume(m, lg, k, "seed %d in the market" % s, Match.Phase.MARKET)
		_resume(m, lg, lg.size(), "seed %d whole log" % s)
	for key in ["choosing", "market", "between"]:
		check(points.has(key), "resume point covered: " + key)
	return true


func test_resumed_match_continues_live() -> bool:
	# Stop inside a choice pause and finish the game with live API calls (not
	# apply_action) by different code: the result must match the logged game.
	var m
	var t: Array = []
	var k := -1
	for s in range(1, 10):
		m = _play(2, s)
		t = _types(m)
		for j in range(1, t.size()):
			if t[j - 1] == "resolve_turn" and t[j] == "choice":
				k = j
				break
		if k > 0:
			break
	check(k > 0, "found a choice pause")
	var lg: Array = _json(m.actions)
	var live = Match.from_actions(lg, null, k)
	check(live != null and live.is_choosing(), "paused in CHOOSING")
	for j in range(k, lg.size()):
		var a: Dictionary = lg[j]
		var p := int(a.get("player", -1))
		match a["type"]:
			"choice":
				check_eq(live.answer_choice(p, a["answer"]), "", "answer")
			"resolve_turn":
				live.resolve_turn()
			"start_turn":
				live.start_turn()
			"plan":
				check_eq(live.submit_plan(p, a["plan"]), "", "plan")
			"buy":
				check_eq(live.buy(p, int(a["row"])), "", "buy")
			"finish_shopping":
				check_eq(live.finish_shopping(p), "", "finish")
			"end_turn":
				live.end_turn()
	check_eq(live.to_dict(), m.to_dict(), "live continuation reaches the same state")
	return true


# ---------------------------------------------------------------- tampering

func _fails(lg: Array, label: String, at: int = -2) -> void:
	var r: Dictionary = Match.replay(lg)
	check(r["error"] != "", label + ": rejected")
	check(r["match"] == null, label + ": no match returned")
	if at >= -1:
		check_eq(r["index"], at, label + ": failing action index")


func test_tampered_logs_fail_cleanly() -> bool:
	var m = _play(6, 2)
	var lg: Array = _json(m.actions)
	var t: Array = _types(m)

	var bad: Array = lg.duplicate(true)
	var pi := -1
	for j in range(bad.size()):
		if bad[j]["type"] == "plan" and bad[j]["plan"][0] != "":
			pi = j
			break
	bad[pi]["plan"][0] = "no_such_card"
	_fails(bad, "bad card id in a plan", pi)

	bad = lg.duplicate(true)
	var bi := t.find("buy")
	var row := int(bad[bi]["row"])
	bad[bi]["card"] = "no_such_card"
	_fails(bad, "buy names a different card", bi)

	bad = lg.duplicate(true)
	var si := t.find("start_turn")
	bad.remove_at(si)
	_fails(bad, "missing start_turn", si)

	bad = lg.duplicate(true)
	var ri := t.find("resolve_turn")
	bad.insert(ri + 1, bad[ri].duplicate())
	_fails(bad, "turn resolved twice", ri + 1)

	bad = lg.duplicate(true)
	bad[t.find("plan")]["turn"] = 2
	_fails(bad, "plan for the wrong turn", t.find("plan"))

	# A shopper buying before the player ahead of them has finished.
	var moved := false
	for g in range(t.size()):
		if t[g] != "buy" or moved:
			continue
		for f in range(g - 1, 0, -1):
			if t[f] == "end_turn" or t[f] == "resolve_turn":
				break
			if t[f] == "finish_shopping" and int(lg[f]["player"]) != int(lg[g]["player"]):
				bad = lg.duplicate(true)
				var entry = bad[g]
				bad.remove_at(g)
				bad.insert(f, entry)
				_fails(bad, "buy out of shopping order", f)
				moved = true
				break
	check(moved, "found a market to reorder")

	bad = lg.duplicate(true)
	bad[0]["seed"] = 999
	_fails(bad, "different seed")

	bad = lg.duplicate(true)
	bad[0]["player_count"] = 5
	_fails(bad, "different player count")

	bad = lg.duplicate(true)
	bad[0]["map"] = "../cards"
	_fails(bad, "bad map", 0)

	bad = lg.duplicate(true)
	bad[0]["log_version"] = 99
	_fails(bad, "future log version", 0)

	bad = lg.duplicate(true)
	bad[0]["cards_version"] = "0.1"
	_fails(bad, "other card database", 0)

	bad = lg.duplicate(true)
	bad.remove_at(0)
	_fails(bad, "no config", 0)
	_fails([], "empty log", 0)

	bad = lg.duplicate(true)
	bad[3] = "start_turn"
	_fails(bad, "entry is not a Dictionary", 3)

	bad = lg.duplicate(true)
	bad[t.find("plan")]["type"] = "cheat"
	_fails(bad, "unknown action type", t.find("plan"))

	bad = lg.duplicate(true)
	bad.insert(2, bad[0].duplicate())
	_fails(bad, "second config", 2)

	bad = lg.duplicate(true)
	bad[t.find("plan")]["player"] = 17
	_fails(bad, "no such player", t.find("plan"))

	check(Match.from_actions(bad) == null, "from_actions returns null on a bad log")
	check_eq(row >= 0, true, "row read")
	return true


func test_tampered_choice_fails_cleanly() -> bool:
	# Which seeded game reaches a choice depends on the rules: use the first.
	var m
	var ci := -1
	for s in range(1, 30):
		m = _play(3, s)
		ci = _types(m).find("choice")
		if ci > 0:
			break
	check(ci > 0, "some game has a choice")
	if ci <= 0:
		return true
	var lg: Array = _json(m.actions)
	var bad: Array = lg.duplicate(true)
	bad[ci]["tick"] = int(bad[ci]["tick"]) + 1
	_fails(bad, "choice for the wrong tick", ci)
	bad = lg.duplicate(true)
	bad[ci]["answer"] = {"card": "no_such_card", "look": 99, "slot": 9}
	_fails(bad, "illegal answer", ci)
	bad = lg.duplicate(true)
	bad.remove_at(ci)
	var r: Dictionary = Match.replay(bad)
	check(r["error"] != "", "missing answer: the next resolve_turn or action fails")
	return true


# ---------------------------------------------------------------- to_dict

func test_to_dict_is_json_safe() -> bool:
	var has_mines := false
	var has_status := false
	# Seeded random games: keep playing seeds until a snapshot holds a status
	# or a mine (which seed does depends on the rules, so try several).
	for game_seed in [3, 5, 7, 9, 11]:
		var m = _play(6, game_seed, true, false, 12)
		var lg: Array = _json(m.actions)
		var t: Array = _types(m)
		var states := [m, Match.from_actions(lg, null, 1)]
		if t.find("choice") >= 0:
			states.append(Match.from_actions(lg, null, t.find("choice")))
			check_eq(states[2].to_dict()["phase_name"], "CHOOSING", "snapshot taken while choosing")
			check(not states[2].to_dict()["choices"].is_empty(), "open choices are in the snapshot")
		for k in range(t.size()):
			if t[k] == "buy":
				states.append(Match.from_actions(lg, null, k))
				break
		for s in states:
			var d: Dictionary = s.to_dict()
			check_eq(_not_json(d), "", "only JSON types")
			check_eq(_diff(d, _json(d)), "", "stringify/parse round trip")
			for p in d["players"]:
				if not p["status"].is_empty():
					has_status = true
			if not d["mines"].is_empty():
				has_mines = true
		if has_status or has_mines:
			break
	check(has_status or has_mines, "snapshots include statuses or mines")
	return true


func test_to_dict_differs_when_state_differs() -> bool:
	var a = Match.create(2, "map1", 5)
	var b = Match.create(2, "map1", 5)
	check_eq(a.to_dict(), b.to_dict(), "same seed, same snapshot")
	a.start_turn()
	b.start_turn()
	check_eq(a.to_dict(), b.to_dict(), "same draws")
	var c = Match.create(2, "map1", 6)
	check(a.to_dict()["rng_state"] != c.to_dict()["rng_state"], "rng state is captured")
	b.mines[Vector2i(1, 1)] = {"armed": false, "damage": 3}
	check(a.to_dict() != b.to_dict(), "mines are captured")
	return true
