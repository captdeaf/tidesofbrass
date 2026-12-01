extends "res://tests/test_case.gd"
## Match.state_hash() (M4 lockstep desync check) and the side-effect-free
## validation helpers netcode uses on revealed inputs: plan_error(),
## answer_error(), place_error(), buy_error(), finish_shopping_error(),
## action_error().

const CardDB = preload("res://scripts/core/card_db.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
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


func _replan_heavy_db():
	var db = CardDB.load_default()
	for id in ["change_orders__gp", "change_orders__gs"]:
		db.cards[id]["count"] = 8
	return db


## Lockstep: every new entry of a.actions is sent "over the wire" (JSON) and
## applied to b; then both must hash equal. Also checks action_error() agrees.
func _sync(a, b, label: String) -> void:
	var wire: Array = JSON.parse_string(JSON.stringify(a.actions.slice(b.actions.size())))
	for e in wire:
		check_eq(b.action_error(e), "", label + ": action_error on a valid entry")
		check_eq(b.apply_action(e), "", label + ": apply_action")
	check_eq(b.state_hash(), a.state_hash(), label + ": lockstep hash")
	check_eq(a.clone(true).state_hash(), a.state_hash(), label + ": clone(true) hash")


## Plays a random game on `a`, mirroring every input to a second match.
## Returns [a, b, hashes] (hashes: every hash seen after each sync).
func _lockstep_game(n: int, s: int, db = null, max_turns: int = 20) -> Array:
	var a = Match.create(n, MAPS[s % MAPS.size()], s, db, true)
	var b = Match.create(n, MAPS[s % MAPS.size()], s, db if db != null else a.db, true)
	var rng := RandomNumberGenerator.new()
	rng.seed = s * 31 + n
	var hashes := []
	_sync(a, b, "setup")
	while a.current_placer() >= 0:
		var i: int = a.current_placer()
		var cells: Array = a.placement_cells(i)
		a.place_ship(i, cells[rng.randi_range(0, cells.size() - 1)], rng.randi_range(0, 5))
		_sync(a, b, "place")
		hashes.append(a.state_hash())
	for _t in range(max_turns):
		if a.is_over():
			break
		a.start_turn()
		_sync(a, b, "start_turn")
		for p in a.alive_players():
			a.submit_plan(p.index, _random_plan(a, p.index, rng))
			_sync(a, b, "plan")
			hashes.append(a.state_hash())
		a.resolve_turn()
		_sync(a, b, "resolve")
		hashes.append(a.state_hash())
		var guard := 0
		while a.is_choosing() and guard < 20:
			guard += 1
			for c in a.pending_choices():
				if a.answer_choice(c["player"], random_answer(c, rng)) != "":
					a.answer_choice(c["player"], {})
				_sync(a, b, "choice")
				hashes.append(a.state_hash())
			a.resolve_turn()
			_sync(a, b, "continue")
			hashes.append(a.state_hash())
		if a.is_over():
			break
		while a.current_shopper() != -1:
			var i: int = a.current_shopper()
			for r in range(a.market_row.size()):
				if a.buy_error(i, r) == "" and rng.randi_range(0, 2) == 0:
					a.buy(i, r)
					_sync(a, b, "buy")
					hashes.append(a.state_hash())
					break
			a.finish_shopping(i)
			_sync(a, b, "finish_shopping")
			hashes.append(a.state_hash())
		a.end_turn()
		_sync(a, b, "end_turn")
		hashes.append(a.state_hash())
	return [a, b, hashes]


## A 2-player match in the market phase of turn 1, with some state everywhere.
func _market_match():
	var m = Match.create(2, "map1", 11)
	m.start_turn()
	for p in m.players:
		m.submit_plan(p.index, [p.hand[0], p.hand[1], ""])
	m.resolve_turn()
	return m


func _replan_id(m) -> String:
	for id in m.db.cards:
		if m.db.get_card(id)["action"]["type"] == "replan":
			return id
	return ""


## A 2-player match paused for Change Orders choices (both players).
func _choosing_match(s: int = 3):
	var m = Match.create(2, "blank", s)
	var co := _replan_id(m)
	m.start_turn()
	for p in m.players:
		p.hand.append(co)
		check_eq(m.submit_plan(p.index, [co, p.hand[0], ""]), "", "plan with Change Orders")
	m.resolve_turn()
	check(m.is_choosing(), "paused for choices")
	return m


# ---------------------------------------------------------------- state_hash

func test_hash_format_and_stability() -> bool:
	var m = Match.create(3, "map2", 99)
	var h: String = m.state_hash()
	check_eq(h.length(), 64, "SHA-256 hex length")
	check(h.is_valid_hex_number(), "hex digits")
	check_eq(m.state_hash(), h, "same call, same hash")
	check_eq(Match.create(3, "map2", 99).state_hash(), h, "same setup, same hash")
	check(Match.create(3, "map2", 98).state_hash() != h, "other seed, other hash")
	check(Match.create(3, "map1", 99).state_hash() != h, "other map, other hash")
	check(Match.create(4, "map2", 99).state_hash() != h, "other player count, other hash")
	return true


func test_state_hash_has_no_side_effects() -> bool:
	var m = _choosing_match()
	var before: Dictionary = m.to_dict()
	m.state_hash()
	check(m.to_dict() == before, "state_hash() changes nothing (rng included)")
	return true


func test_clone_and_replay_hash_equal() -> bool:
	for s in [1, 2]:
		var r: Array = _lockstep_game(2 + s * 2, s)
		var a = r[0]
		check_eq(a.clone(true).state_hash(), a.state_hash(), "clone(true)")
		var re = Match.from_actions(JSON.parse_string(JSON.stringify(a.actions)), a.db)
		check(re != null, "replays")
		if re != null:
			check_eq(re.state_hash(), a.state_hash(), "from_actions replay")
	return true


func test_lockstep_games_hash_equal_after_every_phase() -> bool:
	# 2..6 players; the heavy database makes Change Orders pauses common.
	var heavy = _replan_heavy_db()
	var saw_choice := false
	for n in range(2, 7):
		var r: Array = _lockstep_game(n, 40 + n, heavy if n % 2 == 0 else null)
		var hashes: Array = r[2]
		# Successive states should almost always differ (each input changes
		# the log-driven state: plan, shopping progress, history ...).
		var distinct := {}
		for h in hashes:
			distinct[h] = true
		check(distinct.size() > hashes.size() / 2, "%dp: hashes track the state (%d distinct of %d)" % [
			n, distinct.size(), hashes.size()])
		for e in r[0].actions:
			if e["type"] == "choice":
				saw_choice = true
	check(saw_choice, "some game exercised a choice pause")
	return true


func test_hand_order_does_not_change_hash() -> bool:
	var m = _market_match()
	var h: String = m.state_hash()
	var c = m.clone(true)
	c.players[0].hand.reverse()
	check(c.players[0].hand != m.players[0].hand, "hand order really differs")
	check_eq(c.state_hash(), h, "hand is hashed as a multiset")
	return true


func test_whole_floats_hash_like_ints() -> bool:
	var m = _market_match()
	var a = m.clone(true)
	var b = m.clone(true)
	a.players[0].status["head_of_steam"] = 2
	b.players[0].status["head_of_steam"] = 2.0
	check_eq(a.state_hash(), b.state_hash(), "2 and 2.0 hash the same")
	return true


func test_dictionary_insertion_order_does_not_matter() -> bool:
	var m = _market_match()
	var a = m.clone(true)
	var b = m.clone(true)
	a.mines[Vector2i(1, 1)] = {"armed": true, "damage": 2}
	a.mines[Vector2i(-2, 0)] = {"damage": 2, "armed": false}
	b.mines[Vector2i(1, 1)] = {"damage": 2, "armed": true}
	b.mines[Vector2i(-2, 0)] = {"armed": false, "damage": 2}
	a.players[1].status["slowed"] = true
	a.players[1].status["evade"] = [1, 1]
	b.players[1].status["evade"] = [1, 1]
	b.players[1].status["slowed"] = true
	check_eq(a.state_hash(), b.state_hash(), "status and a mine's own keys hash independent of insertion order")
	return true


## The resolver and to_dict() walk mines in insertion order, so the hash
## follows that order: two matches whose mines were laid in a different order
## must not hash equal (review nit 11, tob-state-3).
func test_mine_order_changes_the_hash() -> bool:
	var m = _market_match()
	var a = m.clone(true)
	var b = m.clone(true)
	a.mines[Vector2i(1, 1)] = {"armed": true, "damage": 2}
	a.mines[Vector2i(-2, 0)] = {"armed": false, "damage": 2}
	b.mines[Vector2i(-2, 0)] = {"armed": false, "damage": 2}
	b.mines[Vector2i(1, 1)] = {"armed": true, "damage": 2}
	check(a.state_hash() != b.state_hash(), "mine insertion order changes the hash")
	check_eq(a.clone(true).state_hash(), a.state_hash(), "clone keeps the mine order")
	return true


## Every kind of state change changes the hash.
func test_every_field_changes_hash() -> bool:
	var m = _market_match()
	var base: String = m.state_hash()
	var changes := {
		"phase": func(c): c.phase = Match.Phase.PLANNING,
		"turn": func(c): c.turn += 1,
		"next_tick": func(c): c._next_tick += 1,
		"first_buyer": func(c): c.first_buyer = 1 - c.first_buyer,
		"use_turn_limit": func(c): c.use_turn_limit = not c.use_turn_limit,
		"placed": func(c): c._placed.append(0),
		"hull": func(c): c.players[0].hull -= 1,
		"alive": func(c): c.players[1].alive = false,
		"pos": func(c): c.players[0].pos += Vector2i(1, 0),
		"facing": func(c): c.players[0].facing = (c.players[0].facing + 1) % 6,
		"status slowed": func(c): c.players[0].status["slowed"] = true,
		"status evade": func(c): c.players[0].status["evade"] = [1],
		"status steam": func(c): c.players[1].status["head_of_steam"] = 1,
		"coin": func(c): c.players[0].coin += 1,
		"coin_earned": func(c): c.players[1].coin_earned += 1,
		"hand add": func(c): c.players[0].hand.append(c.market_row[0]),
		"hand remove": func(c): c.players[0].hand.pop_back(),
		"hand moved to other player": func(c): c.players[1].hand.append(c.players[0].hand.pop_back()),
		"plan": func(c): c.players[0].plan = ["", "", c.players[0].hand[0]],
		"played": func(c): c.players[0].played.reverse(),
		"mine added": func(c): c.mines[Vector2i(0, 0)] = {"armed": false, "damage": 2},
		"market row order": func(c): c.market_row.reverse(),
		"market row card": func(c): c.market_row[0] = "zzz_other_card",
		"market deck order": func(c): c.market_deck.reverse(),
		"market discard": func(c): c.market_discard.append(c.market_deck.pop_back()),
		"rng state": func(c): c.rng.randi(),
		"shopping done": func(c): c._shopping_done[c.current_shopper()] = true,
		"history length": func(c): c.history.append({"type": "x"}),
		"choice opened": func(c): c._choices[0] = {"player": 0, "tick": 0, "kind": "replan", "card": "x",
			"answered": false, "answer": {}, "slots": [1, 2], "cards": ["y"]},
	}
	for key in changes:
		var c = m.clone(true)
		check_eq(c.state_hash(), base, key + ": clone hashes equal first")
		changes[key].call(c)
		check(c.state_hash() != base, key + ": changes the hash")
	# Mine fields.
	var mm = m.clone(true)
	mm.mines[Vector2i(0, 0)] = {"armed": false, "damage": 2}
	var mh: String = mm.state_hash()
	var arm = mm.clone(true)
	arm.mines[Vector2i(0, 0)]["armed"] = true
	check(arm.state_hash() != mh, "mine armed changes the hash")
	var dmg = mm.clone(true)
	dmg.mines[Vector2i(0, 0)]["damage"] = 3
	check(dmg.state_hash() != mh, "mine damage changes the hash")
	# Choice answers (private) and answered flag.
	var ch = _choosing_match()
	var chh: String = ch.state_hash()
	var cc = ch.clone(true)
	var c0: Dictionary = cc.choice_for(0)
	check_eq(cc.answer_choice(0, {}), "", "decline")
	var declined: String = cc.state_hash()
	check(declined != chh, "answering changes the hash")
	var cd = ch.clone(true)
	check_eq(cd.answer_choice(0, {"slot": c0["slots"][0], "card": c0["cards"][0]}), "", "replan answer")
	check(cd.state_hash() != declined, "different answers hash differently")
	return true


func test_hash_cost() -> bool:
	for n in [2, 6]:
		var r: Array = _lockstep_game(n, 7, null, 6)
		var m = r[0]
		var reps := 200
		var t0 := Time.get_ticks_usec()
		for _k in range(reps):
			m.state_hash()
		var ms := float(Time.get_ticks_usec() - t0) / 1000.0 / reps
		print("    state_hash() %dp, turn %d, %d history events: %.3f ms" % [n, m.turn, m.history.size(), ms])
		check(ms < 20.0, "%dp state_hash() is cheap (%.3f ms)" % [n, ms])
	return true


# ---------------------------------------------------------------- validation helpers

func _junk(rng: RandomNumberGenerator, pool: Array):
	match rng.randi_range(0, 7):
		0: return 7
		1: return null
		2: return "no_such_card"
		3: return 1.0
	return pool[rng.randi_range(0, pool.size() - 1)] if not pool.is_empty() else ""


func test_plan_error_agrees_with_submit_plan() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var states := [Match.create(3, "map1", 2), _market_match(), _choosing_match(),
		Match.create(2, "map1", 4, null, true)]
	var s0 = Match.create(2, "map1", 6)
	s0.start_turn()
	s0.players[1].alive = false
	states.append(s0)
	var over = Match.create(2, "map1", 8)
	over.phase = Match.Phase.GAME_OVER
	states.append(over)
	var tried := 0
	for m in states:
		for _k in range(150):
			var i := rng.randi_range(-1, m.players.size())
			var pool: Array = m.players[clampi(i, 0, m.players.size() - 1)].hand.duplicate()
			pool.append("")
			pool.append("")
			var size := 3 if rng.randi_range(0, 5) > 0 else rng.randi_range(0, 4)
			var plan := []
			for _s in range(size):
				plan.append(_junk(rng, pool) if rng.randi_range(0, 4) == 0 else pool[rng.randi_range(0, pool.size() - 1)])
			var h: String = m.state_hash()
			var n_actions: int = m.actions.size()
			var e: String = m.plan_error(i, plan)
			check_eq(m.state_hash(), h, "plan_error has no side effects")
			check_eq(m.actions.size(), n_actions, "plan_error logs nothing")
			var c = m.clone(true)
			check_eq(c.submit_plan(i, plan), e, "plan_error == submit_plan for %s" % str(plan))
			if e == "":
				check_eq(c.players[i].plan, plan, "accepted plan stored")
			tried += 1
	check(tried > 500, "many inputs tried")
	return true


func test_answer_error_agrees_with_answer_choice() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var states := [_choosing_match(3), _choosing_match(4), _market_match()]
	var half = _choosing_match(5)
	half.answer_choice(0, {})
	states.append(half)
	var accepted := 0
	for m in states:
		for _k in range(200):
			var i := rng.randi_range(-1, 2)
			var ans := {}
			var c: Dictionary = m.choice_for(clampi(i, 0, 1))
			var slots: Array = c.get("slots", [1, 2])
			var cards: Array = c.get("cards", ["x"])
			match rng.randi_range(0, 6):
				0:
					pass  # decline
				1:
					ans = {"slot": slots[rng.randi_range(0, slots.size() - 1)]}
				2:
					ans = {"slot": rng.randi_range(-1, 3), "card": cards[rng.randi_range(0, cards.size() - 1)]}
				3:
					ans = {"slot": float(slots[0]), "card": cards[0], "look": 1}
				4:
					ans = {"slot": 2.5, "card": cards[0]}
				5:
					ans = {"slot": slots[0], "card": m.players[clampi(i, 0, 1)].plan[0]}
				_:
					ans = {"slot": slots[rng.randi_range(0, slots.size() - 1)],
						"card": cards[rng.randi_range(0, cards.size() - 1)]}
			var h: String = m.state_hash()
			var e: String = m.answer_error(i, ans)
			check_eq(m.state_hash(), h, "answer_error has no side effects")
			var cl = m.clone(true)
			check_eq(cl.answer_choice(i, ans), e, "answer_error == answer_choice for %s" % str(ans))
			if e == "":
				accepted += 1
	check(accepted > 10, "some answers accepted (%d)" % accepted)
	return true


func test_place_error_agrees_with_place_ship() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 13
	var m = Match.create(4, "map1", 21, null, true)
	var accepted := 0
	var guard := 0
	while m.current_placer() >= 0 and guard < 5000:
		guard += 1
		var i = rng.randi_range(-1, 4)
		if rng.randi_range(0, 9) == 0:
			i = float(i)
		var legal: Array = m.placement_cells(clampi(int(i), 0, 3))
		var pos
		match rng.randi_range(0, 5):
			0:
				pos = Vector2i(rng.randi_range(-8, 8), rng.randi_range(-8, 8))
			1:
				pos = [rng.randi_range(-8, 8), rng.randi_range(-8, 8)]
			2:
				pos = [0.5, 1]
			3:
				pos = "nope"
			_:
				var c: Vector2i = legal[rng.randi_range(0, legal.size() - 1)] if not legal.is_empty() else Vector2i.ZERO
				pos = [float(c.x), float(c.y)] if rng.randi_range(0, 1) == 0 else c
		var facing = rng.randi_range(-1, 6) if rng.randi_range(0, 3) == 0 else rng.randi_range(0, 5)
		if rng.randi_range(0, 9) == 0:
			facing = 1.5
		var h: String = m.state_hash()
		var e: String = m.place_error(i, pos, facing)
		check_eq(m.state_hash(), h, "place_error has no side effects")
		var cl = m.clone(true)
		check_eq(cl.place_ship(i, pos, facing), e, "place_error == place_ship(%s, %s, %s)" % [str(i), str(pos), str(facing)])
		if e == "" and rng.randi_range(0, 9) < 3:
			check_eq(m.place_ship(i, pos, facing), "", "real placement")
			accepted += 1
	check(m.current_placer() < 0, "everyone placed")
	check_eq(m.place_error(0, Vector2i.ZERO, 0), "Not the placement phase", "after placement")
	check(accepted == 4, "4 placements")
	return true


func test_buy_and_finish_errors_agree() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 17
	var states := [_market_match(), _choosing_match(), Match.create(2, "map1", 3)]
	var rich = _market_match()
	for p in rich.players:
		p.coin = 6
	states.append(rich)
	for m in states:
		for _k in range(100):
			var i := rng.randi_range(-1, 2)
			var row := rng.randi_range(-1, 6)
			var h: String = m.state_hash()
			var e: String = m.buy_error(i, row)
			var f: String = m.finish_shopping_error(i)
			check_eq(m.state_hash(), h, "buy_error / finish_shopping_error have no side effects")
			var cl = m.clone(true)
			check_eq(cl.buy(i, row), e, "buy_error == buy")
			var cl2 = m.clone(true)
			check_eq(cl2.finish_shopping(i), f, "finish_shopping_error == finish_shopping")
	return true


## action_error() is apply_action() without the effect: compare them on every
## entry of real logs, on tampered copies and on entries from the wrong place.
func test_action_error_agrees_with_apply_action() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 23
	var r: Array = _lockstep_game(3, 9, _replan_heavy_db(), 8)
	var src = r[0]
	var lg: Array = JSON.parse_string(JSON.stringify(src.actions))
	var m = Match.from_actions(lg, src.db, 1)
	var compared := 0
	for k in range(1, lg.size()):
		var variants := [lg[k], lg[rng.randi_range(1, lg.size() - 1)]]
		var t: Dictionary = lg[k].duplicate(true)
		match rng.randi_range(0, 5):
			0: t["turn"] = float(t.get("turn", 0)) + 1
			1: t["player"] = rng.randi_range(-1, 3)
			2: t["type"] = "bogus"
			3: t["row"] = rng.randi_range(-1, 6)
			4: t["plan"] = ["", "x"]
			5: t["answer"] = {"slot": 9}
		variants.append(t)
		variants.append("not a dict")
		for v in variants:
			var h: String = m.state_hash()
			var e: String = m.action_error(v)
			check_eq(m.state_hash(), h, "action_error has no side effects")
			var cl = m.clone(true)
			check_eq(cl.apply_action(v), e, "action_error == apply_action for %s" % str(v))
			compared += 1
		check_eq(m.apply_action(lg[k]), "", "log entry %d applies" % k)
	check_eq(m.state_hash(), src.state_hash(), "replayed to the same state")
	check(compared > 100, "many entries compared")
	return true


## Rejoin path: a client replays the log up to the current point (any phase,
## mid-shopping or mid-choice included) and continues in lockstep.
func test_rejoin_by_log_replay_mid_phase() -> bool:
	var r: Array = _lockstep_game(4, 12, _replan_heavy_db(), 6)
	var src = r[0]
	var lg: Array = JSON.parse_string(JSON.stringify(src.actions))
	var phases := {}
	for k in range(1, lg.size() + 1):
		var re: Dictionary = Match.replay(lg, src.db, k)
		check_eq(re["error"], "", "prefix %d replays" % k)
		if re["match"] == null:
			continue
		var live = re["match"]
		phases[live.phase] = true
		# Resume: apply the rest and compare with the original.
		if k % 7 == 0 or live.phase == Match.Phase.CHOOSING or (live.phase == Match.Phase.MARKET and k % 2 == 0):
			for j in range(k, lg.size()):
				live.apply_action(lg[j])
			check_eq(live.state_hash(), src.state_hash(), "rejoined at %d ends identically" % k)
	for ph in [Match.Phase.PLACEMENT, Match.Phase.PLANNING, Match.Phase.MARKET, Match.Phase.CHOOSING]:
		check(phases.has(ph), "rejoin covered phase %d" % ph)
	return true
