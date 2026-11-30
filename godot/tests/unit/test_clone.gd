extends "res://tests/test_case.gd"
## Search support (M3 R1): Match.clone(), public_holdings(), clone_for() and
## simulate_turn(). See docs/ARCHITECTURE.md "Search support".

const PlayerState = preload("res://scripts/core/player_state.gd")

const MAPS := ["map1", "map2", "map3", "blank"]
const BOARD := "boarding_party__gp"
const REPLAN := "change_orders__gp"
const REPLAN_2 := "change_orders__gs"
const MARKET_CARD := "hard_to_port__hp2"
const A := "heave_to__hold"
const B := "full_ahead__s2"
const C := "bear_to_port__gp"
const D := "bear_to_starboard__gs"
const E := "come_about_starboard__hs"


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


func _all_plans(m, rng: RandomNumberGenerator) -> Array:
	var plans := []
	for p in m.players:
		plans.append(_random_plan(m, p.index, rng) if p.alive else [])
	return plans


## Answer every open choice like simulate_turn() does with `answer`: sorted by
## player, asked once, an error falls back to a decline.
func _answer_all(m, answer: Callable) -> void:
	for c in m.pending_choices():
		var i: int = c["player"]
		if m.answer_choice(i, answer.call(m, m.choice_for(i))) != "":
			m.answer_choice(i, {})


## The slow path: submit_plan for every living player, resolve_turn, answer.
func _slow_turn(m, plans: Array, answer: Callable) -> void:
	for p in m.alive_players():
		check_eq(m.submit_plan(p.index, plans[p.index]), "", "slow path plan")
	m.resolve_turn()
	var guard := 0
	while m.is_choosing() and guard < 10:
		guard += 1
		_answer_all(m, answer)
		m.resolve_turn()


func _decline(_m, _c: Dictionary) -> Dictionary:
	return {}


## A deterministic answer function: a random legal answer from its own rng.
func _answerer(answer_seed: int) -> Callable:
	var rng := RandomNumberGenerator.new()
	rng.seed = answer_seed
	return func(_m, c: Dictionary) -> Dictionary:
		return random_answer(c, rng)


func _shop(m, rng: RandomNumberGenerator) -> void:
	while m.current_shopper() != -1:
		var i: int = m.current_shopper()
		for _b in range(2):
			var affordable := []
			var interesting := []
			for r in range(m.market_row.size()):
				var card: Dictionary = m.db.get_card(m.market_row[r])
				if int(card["cost"]) <= m.players[i].coin:
					affordable.append(r)
					if card["action"]["type"] in ["replan", "board"]:
						interesting.append(r)
			if affordable.is_empty():
				break
			if not interesting.is_empty() and rng.randi_range(0, 2) > 0:
				affordable = interesting
			m.buy(i, affordable[rng.randi_range(0, affordable.size() - 1)])
		m.finish_shopping(i)


## A random game through the public API: `turns` full turns, then
## start_turn() (PLANNING, hands drawn) unless the game is over.
func _game(n: int, game_seed: int, turns: int):
	var m = Match.create(n, MAPS[game_seed % MAPS.size()], game_seed)
	var rng := RandomNumberGenerator.new()
	rng.seed = game_seed * 104729 + n
	var answer := _answerer(game_seed)
	for _t in range(turns):
		if m.is_over():
			return m
		m.start_turn()
		_slow_turn(m, _all_plans(m, rng), answer)
		if m.is_over():
			return m
		_shop(m, rng)
		m.end_turn()
	if not m.is_over():
		m.start_turn()
	return m


## to_dict() without the parts a clone does not copy.
func _state(m) -> Dictionary:
	var d: Dictionary = m.to_dict()
	for k in ["history", "actions", "replayable", "config"]:
		d.erase(k)
	return d


func _ms(arr: Array) -> Dictionary:
	var out := {}
	for id in arr:
		out[id] = int(out.get(id, 0)) + 1
	return out


## Multiset ms minus one copy of each id in arr.
func _sub(ms: Dictionary, arr: Array) -> Dictionary:
	var out: Dictionary = ms.duplicate()
	for id in arr:
		Match._take(out, id)
	return out


## Every card id the match knows about, as a multiset (for conservation).
func _all_market_cards(m) -> Dictionary:
	var all: Array = m.market_deck + m.market_row + m.market_discard
	for p in m.players:
		all += p.hand + p.played
	var out := {}
	for id in all:
		if m.db.is_market_card(id):
			out[id] = int(out.get(id, 0)) + 1
	return out


# ---------------------------------------------------------------- clone()

func test_clone_copies_everything_and_continues_identically() -> bool:
	for n in [2, 3, 6]:
		for s in range(1, 9):
			var m = _game(n, s, s % 5)
			var c = m.clone()
			check_eq(_state(c), _state(m), "n%d s%d: clone equals original" % [n, s])
			check(not c.replayable and c.actions.is_empty(), "clone is not a save")
			# Play both on with identical inputs: they must stay equal.
			var r1 := RandomNumberGenerator.new()
			var r2 := RandomNumberGenerator.new()
			r1.seed = s * 31 + n
			r2.seed = s * 31 + n
			for _t in range(3):
				if m.is_over():
					break
				_slow_turn(m, _all_plans(m, r1), _answerer(s))
				_slow_turn(c, _all_plans(c, r2), _answerer(s))
				check_eq(_state(c), _state(m), "n%d s%d: same after resolving" % [n, s])
				if m.is_over():
					break
				_shop(m, r1)
				_shop(c, r2)
				m.end_turn()
				c.end_turn()
				m.start_turn()
				c.start_turn()
				check_eq(_state(c), _state(m), "n%d s%d: same after drawing (rng copied)" % [n, s])
	return true


func test_clone_mid_choice_continues_identically() -> bool:
	var found := 0
	for s in range(1, 60):
		var m = _game(3, s, 2)
		if m.is_over():
			continue
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		for p in m.alive_players():
			m.submit_plan(p.index, _random_plan(m, p.index, rng))
		m.resolve_turn()
		if not m.is_choosing():
			continue
		found += 1
		var c = m.clone()
		check_eq(_state(c), _state(m), "s%d: clone while choosing" % s)
		var guard := 0
		while m.is_choosing() and guard < 10:
			guard += 1
			_answer_all(m, _answerer(s))
			_answer_all(c, _answerer(s))
			m.resolve_turn()
			c.resolve_turn()
		check_eq(_state(c), _state(m), "s%d: same after the choices" % s)
	check(found >= 3, "some games paused for a choice (%d)" % found)
	return true


func test_mutating_clone_leaves_original_unchanged() -> bool:
	for s in range(1, 6):
		var m = _game(4, s, 3)
		var before: Dictionary = m.to_dict()
		var c = m.clone(true)
		# Edit everything reachable by hand...
		for p in c.players:
			p.hand.append("x")
			p.hand.pop_front()
			p.plan[0] = "z"
			p.played.append("w")
			p.status["evade"] = [9]
			p.status["slowed"] = true
			p.pos = Vector2i(9, 9)
			p.hull = 1
		c.market_row.clear()
		c.market_deck.append("q")
		c.market_discard.append("r")
		c.mines[Vector2i(0, 0)] = {"armed": true, "damage": 99}
		for cell in c.mines:
			c.mines[cell]["damage"] = 77
		c.history.append({"type": "bogus"})
		c.rng.randi()
		c.turn += 5
		check_eq(m.to_dict(), before, "s%d: hand edits don't leak back" % s)
		# ... and by playing on.
		var c2 = m.clone()
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		if not c2.is_over():
			_slow_turn(c2, _all_plans(c2, rng), _answerer(s))
			if not c2.is_over():
				_shop(c2, rng)
				c2.end_turn()
		check_eq(m.to_dict(), before, "s%d: playing a clone doesn't change the original" % s)
	return true


# ---------------------------------------------------------------- holdings

func test_holdings_track_buys() -> bool:
	var m = Match.create(2, "blank", 5)
	m.start_turn()
	var start: Array = m.public_holdings(1)
	check_eq(start[0]["known_cards"], _ms(m.db.starter_hand()), "starts with the 6 starters")
	check(not start[0].has("unknown_removed"), "no unknown_removed (rules v0.27: nothing is secret)")
	check_eq(start[0]["hidden_count"], 6, "all 6 in the hidden hand")
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 99
	var id: String = m.market_row[0]
	check_eq(m.buy(shopper, 0), "", "buy")
	var h: Dictionary = m.public_holdings(1 - shopper)[shopper]
	var want := _ms(m.db.starter_hand())
	want[id] = 1
	check_eq(h["known_cards"], want, "bought card is known")
	check_eq(h["hidden"], want, "it went into the (hidden) hand")
	check_eq(h["hand_size"], 7, "hand size grows")
	check(not h.has("discard") and not h.has("deck_size"), "no discard or deck fields (rules v0.26)")
	return true


func test_holdings_track_plays_and_clean_up() -> bool:
	var m = Match.create(2, "blank", 5)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	var p = m.players[0]
	m.market_row.erase(MARKET_CARD)
	m.market_deck.erase(MARKET_CARD)
	p.hand = [MARKET_CARD, A, B, C, D]  # D replaces a starter: holdings follow the cards
	var base: Dictionary = m.public_holdings(1)[0]["known_cards"].duplicate()
	m.submit_plan(0, [MARKET_CARD, A, ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var h: Dictionary = m.public_holdings(1)[0]
	check_eq(h["played"], [MARKET_CARD, A], "played cards on the mat")
	check_eq(h["known_cards"], base, "still owned during the turn")
	check(not h["hidden"].has(MARKET_CARD), "a played card is not hidden")
	check_eq(h["hidden_count"], 3, "B, C, D in hand")
	m.finish_shopping(m.current_shopper())
	m.finish_shopping(m.current_shopper())
	m.end_turn()
	h = m.public_holdings(1)[0]
	var want: Dictionary = base.duplicate()
	want.erase(MARKET_CARD)
	check_eq(h["known_cards"], want, "played market card left at clean-up")
	check(m.market_discard.has(MARKET_CARD), "to the market discard")
	# Rules v0.26: the played starter A returns to the hand; B, C, D stay.
	check_eq(p.hand, [B, C, D, A], "real hand")
	check_eq(h["hidden"], want, "everything owned is in the hidden hand")
	check_eq(h["hidden_count"], 4, "hand size")
	var me: Dictionary = m.public_holdings(0)[0]
	check_eq(me["hand"], [B, C, D, A], "own hand exact")
	return true


func test_holdings_track_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.start_turn()
	m.market_row.erase(BOARD)
	m.market_deck.erase(BOARD)
	m.players[0].hand = [BOARD, A, B, C, D]
	m.market_row.erase(MARKET_CARD)
	m.market_deck.erase(MARKET_CARD)
	m.players[1].hand.append(MARKET_CARD)     # the only market card it holds
	var h0: Dictionary = m.public_holdings(1)[0]["known_cards"].duplicate()
	var h1: Dictionary = m.public_holdings(0)[1]["known_cards"].duplicate()
	m.submit_plan(0, [BOARD, "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var after0: Dictionary = m.public_holdings(1)[0]
	var after1: Dictionary = m.public_holdings(0)[1]
	h0[MARKET_CARD] = 1
	Match._take(h1, MARKET_CARD)
	check_eq(after0["known_cards"], h0, "thief gains the stolen card")
	check_eq(after1["known_cards"], h1, "victim loses it")
	check(after0["hidden"].has(MARKET_CARD), "into the thief's hand")
	check_eq(after1["hand_size"], 6, "victim keeps its 6 starters")
	return true


func test_holdings_add_up_in_random_games() -> bool:
	for n in [2, 4, 6]:
		for s in range(1, 9):
			var m = _game(n, s, 6)
			for viewer in range(-1, n):
				var hs: Array = m.public_holdings(viewer)
				for h in hs:
					var total := 0
					for id in h["hidden"]:
						total += int(h["hidden"][id])
					check_eq(total, int(h["hidden_count"]),
						"n%d s%d v%d p%d: candidates = the hand" % [n, s, viewer, h["player"]])
					var size_sum: int = h["hand_size"] + h["played"].size()
					var known := 0
					for id in h["known_cards"]:
						known += int(h["known_cards"][id])
					check_eq(known, size_sum, "holdings match card counts")
					check_eq(h["hidden_count"], h["hand_size"], "hidden = the hand")
					check_eq(h["hand_size"], m.players[h["player"]].hand.size(), "hand size is real")
	return true


# ---------------------------------------------------------------- clone_for()

func test_clone_for_redeals_opponent_hand_consistently() -> bool:
	var m = Match.create(2, "map1", 9)
	m.start_turn()
	for s in range(40):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		var q = c.players[1]
		check_eq(q.hand.size(), 6, "hand size kept")
		# Public info pins the hand down (here the 6 starters).
		check_eq(_ms(q.hand), _ms(m.db.starter_hand()), "only starter cards")
		check_eq(q.plan, ["", "", ""], "enemy plan not submitted")
		check_eq(c.players[0].hand, m.players[0].hand, "viewer's hand exact")
	return true


func test_clone_for_respects_holdings_in_random_games() -> bool:
	for n in [2, 3, 6]:
		for s in range(1, 9):
			var m = _game(n, s, 5)
			if m.is_over():
				continue
			var before: Dictionary = m.to_dict()
			var market_before: Dictionary = _all_market_cards(m)
			for viewer in range(n):
				var hold: Array = m.public_holdings(viewer)
				for k in range(4):
					var rng := RandomNumberGenerator.new()
					rng.seed = s * 1000 + viewer * 10 + k
					var c = m.clone_for(viewer, rng)
					check_eq(_all_market_cards(c), market_before, "n%d s%d: market cards conserved" % [n, s])
					var md: Array = c.market_deck.duplicate()
					var md0: Array = m.market_deck.duplicate()
					md.sort()
					md0.sort()
					check_eq(md, md0, "market deck contents kept")
					check_eq(c.market_row, m.market_row, "market row kept")
					for p in c.players:
						var o = m.players[p.index]
						var h: Dictionary = hold[p.index]
						check_eq(p.hand.size(), o.hand.size(), "hand size kept")
						check_eq(p.played, o.played, "mat kept")
						check_eq([p.hull, p.pos, p.facing, p.status, p.alive, p.coin],
							[o.hull, o.pos, o.facing, o.status, o.alive, o.coin], "public state kept")
						if p.index == viewer:
							check_eq(p.hand, o.hand, "own hand exact")
							check_eq(p.plan, o.plan, "own plan exact")
							continue
						# Rules v0.27: holdings are public, so the redealt hand
						# holds exactly the real cards (order aside).
						check_eq(_ms(p.hand), h["hidden"], "n%d s%d: hand = public holdings" % [n, s])
						check_eq(_ms(p.hand), _ms(o.hand), "n%d s%d: hand = the real cards" % [n, s])
						check_eq(p.plan, ["", "", ""], "enemy plans empty while planning")
			check_eq(m.to_dict(), before, "n%d s%d: original unchanged (rng included)" % [n, s])
	return true


## Rules v0.26: the viewer's own hand is copied exactly (order included).
func test_clone_for_keeps_own_hand_exactly() -> bool:
	var m = _game(2, 3, 2)
	for s in range(10):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		check_eq(c.players[0].hand, m.players[0].hand, "own hand exact")
	return true


# ---------------------------------------------------------------- simulate_turn()

func test_simulate_turn_matches_slow_path() -> bool:
	var compared := 0
	for n in [2, 3, 4, 6]:
		for s in range(1, 16):
			var m = _game(n, s, s % 7)
			if m.is_over():
				continue
			var rng := RandomNumberGenerator.new()
			rng.seed = s * 7 + n
			var plans := _all_plans(m, rng)
			var slow = m.clone()
			var fast = m.clone()
			_slow_turn(slow, plans, _decline)
			var r: Dictionary = fast.simulate_turn(plans)
			check_eq(r["error"], "", "simulate ok")
			check_eq(_state(fast), _state(slow), "n%d s%d: declined choices" % [n, s])
			check_eq(Match.to_json_safe(fast.history), Match.to_json_safe(slow.history), "same events")
			check(fast.actions.is_empty(), "nothing logged")
			for p in slow.players:
				check_eq([r["hull"][p.index], r["alive"][p.index], r["pos"][p.index], r["facing"][p.index],
					r["coin"][p.index]], [p.hull, p.alive, p.pos, p.facing, p.coin], "summary")
			check_eq(r["game_over"], slow.is_over(), "game over flag")
			for p in slow.players:
				var cu: int = 1 if not slow.is_over() and p.alive and p.hull <= Match.CATCH_UP_HULL else 0
				check_eq(r["catch_up"][p.index], cu, "catch_up p%d" % p.index)
			# With an answer callback: same answers on both paths.
			var slow2 = m.clone()
			var fast2 = m.clone()
			_slow_turn(slow2, plans, _answerer(s))
			fast2.simulate_turn(plans, _answerer(s))
			check_eq(_state(fast2), _state(slow2), "n%d s%d: answered choices" % [n, s])
			compared += 1
	check(compared >= 40, "compared %d turns" % compared)
	return true


func test_simulate_turn_summary_and_errors() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.start_turn()
	m.market_row.erase(BOARD)
	m.market_deck.erase(BOARD)
	m.players[0].hand = [BOARD, A, B, C, D]
	m.players[1].hand = [A, B, C, D, E]
	var c = m.clone()
	check(c.simulate_turn([[BOARD, "", ""]]).get("error", "") != "", "one plan per player")
	check(c.simulate_turn([["nope", "", ""], []]).get("error", "") != "", "card not in hand")
	check(c.simulate_turn([[BOARD, ""], []]).get("error", "") != "", "3 slots")
	check_eq(_state(c), _state(m), "a refused call changes nothing")
	var r: Dictionary = c.simulate_turn([[BOARD, "", ""], [A, "", ""]], null, true)
	check_eq(r["error"], "", "ok")
	check_eq(r["damage_dealt"][0], 1, "boarding hit counted")
	check_eq(r["damage_taken"][1], 1, "damage taken counted")
	check_eq(r["hull_before"], [12, 12], "hull before")
	check(r.has("events") and not r["events"].is_empty(), "events on request")
	check_eq(c.phase, Match.Phase.MARKET, "market next")
	check(c.simulate_turn([[], []]).get("error", "") != "", "only while planning")
	check(m.phase == Match.Phase.PLANNING and m.players[1].hull == 12, "original untouched")
	return true


## M3 review finding #10: simulate_turn() reports the catch-up coin
## (`catch_up`), from the same helper that pays it, so bots need not re-derive
## it. It follows the hull after the turn.
func test_simulate_turn_reports_catch_up() -> bool:
	var coins := {}
	for start_hull in [12, Match.CATCH_UP_HULL + 2, Match.CATCH_UP_HULL + 1, Match.CATCH_UP_HULL]:
		var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
		m.start_turn()
		m.market_row.erase(BOARD)
		m.market_deck.erase(BOARD)
		m.players[0].hand = [BOARD, A, B, C, D]
		m.players[1].hand = [A, B, C, D, E]
		m.players[1].hull = start_hull
		var plans := [[BOARD, "", ""], [A, "", ""]]
		var slow = m.clone()
		_slow_turn(slow, plans, _decline)
		var r: Dictionary = m.clone().simulate_turn(plans)
		check_eq(r["error"], "", "ok")
		check_eq(r["hull"][1], start_hull - 1, "boarded for 1")
		var expect: int = 1 if start_hull - 1 <= Match.CATCH_UP_HULL else 0
		check_eq(r["catch_up"], [0, expect], "catch_up from hull %d" % start_hull)
		check_eq(r["coin"], [slow.players[0].coin, slow.players[1].coin], "coin as the slow path")
		coins[start_hull] = r["coin"][1]
	# The only difference the hull makes to income is the catch-up coin.
	check_eq(coins[Match.CATCH_UP_HULL + 1] - coins[12], 1, "catch-up at 7 -> 6")
	check_eq(coins[Match.CATCH_UP_HULL + 2], coins[12], "no catch-up at 8 -> 7")
	check_eq(coins[Match.CATCH_UP_HULL], coins[Match.CATCH_UP_HULL + 1], "still catch-up below")
	return true


func test_clone_with_mines_and_choices_is_deep() -> bool:
	var m = Match.create(2, "blank", 3)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	m.mines[Vector2i(1, 1)] = {"armed": false, "damage": 3}
	m.players[0].hand = [REPLAN, A, B, C, D]
	m.market_row.erase(REPLAN)
	m.market_deck.erase(REPLAN)
	check_eq(m.submit_plan(0, [REPLAN, A, B]), "", "plan 0")
	check_eq(m.submit_plan(1, m.players[1].hand.slice(0, 3)), "", "plan 1")
	m.resolve_turn()
	check(m.is_choosing(), "Change Orders choice open")
	var before: Dictionary = m.to_dict()
	var c = m.clone()
	check_eq(c.answer_choice(0, {"slot": 1, "card": C}), "", "clone answers")
	c.mines[Vector2i(1, 1)]["armed"] = true
	check_eq(m.to_dict(), before, "original choice and mines untouched")
	check(not m.choice_for(0)["answered"], "original has not answered")
	return true


func test_clone_for_hides_rng() -> bool:
	var m = _game(2, 5, 2)
	var rng_state: int = m.rng.state
	for s in range(30):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(1, rng)
		check(c.rng.state != m.rng.state or c.rng.seed != m.rng.seed, "clone rng reseeded")
		check(c.actions.is_empty() and c.history.is_empty(), "no log, no private events")
		check_eq(c.players[0].hand.size(), m.players[0].hand.size(), "hand size")
	check_eq(m.rng.state, rng_state, "original rng not advanced")
	return true


## While choosing: revealed slots stay, later filled slots get cards of the
## enemy's hand, the enemy's answer is hidden (reset to unanswered) and the
## viewer's own choice is kept.
func test_clone_for_while_choosing_hides_answers() -> bool:
	var m = Match.create(2, "blank", 4)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	for id in [REPLAN, REPLAN_2]:
		m.market_row.erase(id)
		m.market_deck.erase(id)
	m.players[0].hand = [REPLAN, A, B, C, D]
	m.players[1].hand = [REPLAN_2, A, B, C, E]
	m.submit_plan(0, [REPLAN, A, B])
	m.submit_plan(1, [REPLAN_2, E, C])
	m.resolve_turn()
	check(m.is_choosing(), "choices open")
	check_eq(m.answer_choice(0, {"slot": 2, "card": C}), "", "p0 answers")
	check_eq(m.answer_choice(1, {"slot": 1, "card": A}), "", "p1 answers (hidden from 0)")
	for s in range(20):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		var q = c.players[1]
		check_eq(q.plan[0], REPLAN_2, "revealed slot stays")
		check(q.plan[1] != "" and q.plan[1] in q.hand, "filled later slot gets a hand card")
		check(q.plan[2] != "" and q.plan[2] in q.hand, "filled later slot gets a hand card")
		check(q.plan[1] != q.plan[2], "distinct hand cards")
		check_eq(_ms(q.hand), _ms(m.players[1].hand), "hand is exactly the real cards")
		var ch1: Dictionary = c.choice_for(1)
		check(not ch1["answered"] and ch1["answer"].is_empty(), "enemy answer hidden")
		check_eq(_ms(ch1["cards"]), _ms(c._free_hand_cards(q, 0)), "choice cards from the clone's plan")
		check_eq(c.choice_for(0), m.choice_for(0), "own choice kept")
		check_eq(c.players[0].plan, m.players[0].plan, "own plan kept")
	return true


## M3 review finding #6: what the viewer can't see must not leak through
## clone_for(). Two choosing-phase matches that differ only in the enemy's
## face-down later-slot cards (same filled slots, same hand contents), and a
## third that also differs in the enemy's (hidden) choice answer, give
## identical clones for the same caller seed: enemy plan, hand, choices, the
## whole state and the caller's rng state.
func test_clone_for_choosing_does_not_leak_hidden_slots() -> bool:
	var ms := []
	for variant in range(3):
		var m = Match.create(2, "blank", 4)
		m.place(0, Vector2i(-4, 2), 0)
		m.place(1, Vector2i(4, -2), 0)
		m.start_turn()
		for id in [REPLAN, REPLAN_2]:
			m.market_row.erase(id)
			m.market_deck.erase(id)
		m.players[0].hand = [REPLAN, A, B, C, D]
		m.players[1].hand = [REPLAN_2, A, B, C, E]
		check_eq(m.submit_plan(0, [REPLAN, A, B]), "", "plan 0")
		var later: Array = [E, C] if variant != 1 else [A, B]
		check_eq(m.submit_plan(1, [REPLAN_2, later[0], later[1]]), "", "plan 1")
		m.resolve_turn()
		check(m.is_choosing(), "choices open")
		check_eq(m.answer_choice(0, {"slot": 2, "card": C}), "", "p0 answers")
		if variant == 2:
			check_eq(m.answer_choice(1, {"slot": 1, "card": A}), "", "p1 answers (hidden)")
		ms.append(m)
	check(ms[0].players[1].plan != ms[1].players[1].plan, "the real plans differ")
	check_eq(_ms(ms[0].players[1].hand), _ms(ms[1].players[1].hand), "same hand contents")
	for s in range(20):
		var clones := []
		var states := []
		for m in ms:
			var rng := RandomNumberGenerator.new()
			rng.seed = s
			clones.append(m.clone_for(0, rng))
			states.append(rng.state)
		for k in [1, 2]:
			var what := "seed %d variant %d" % [s, k]
			check_eq(clones[k].players[1].plan, clones[0].players[1].plan, what + ": enemy plan")
			check_eq(clones[k].players[1].hand, clones[0].players[1].hand, what + ": enemy hand")
			check_eq(Match.to_json_safe(clones[k]._choices), Match.to_json_safe(clones[0]._choices),
				what + ": choices")
			check_eq(clones[k].choice_for(1), clones[0].choice_for(1), what + ": enemy choice")
			check_eq(states[k], states[0], what + ": caller rng state")
			check_eq(str(clones[k].rng.state), str(clones[0].rng.state), what + ": clone rng")
			check_eq(_state(clones[k]), _state(clones[0]), what + ": whole state")
	return true


## Same while planning: matches identical except player 1's submitted plan
## (or no plan at all) give identical clone_for(0, rng).
func test_clone_for_planning_does_not_leak_enemy_plan() -> bool:
	var compared := 0
	for n in [2, 3]:
		for s in range(1, 6):
			var base = _game(n, s, 3)
			if base.is_over() or not base.players[1].alive:
				continue
			var hand: Array = base.players[1].hand
			var plans := [[hand[0], hand[1], hand[2]], ["", hand[3], hand[1]], null]
			var ms := []
			for plan in plans:
				var m = base.clone()
				check_eq(m.submit_plan(0, ["", "", ""]), "", "same own plan")
				if plan != null:
					check_eq(m.submit_plan(1, plan), "", "enemy plan")
				ms.append(m)
			check(ms[0].players[1].plan != ms[1].players[1].plan, "real plans differ")
			for cs in range(5):
				var clones := []
				var states := []
				for m in ms:
					var rng := RandomNumberGenerator.new()
					rng.seed = cs
					clones.append(m.clone_for(0, rng))
					states.append(rng.state)
				for k in [1, 2]:
					var what := "n%d s%d seed %d variant %d" % [n, s, cs, k]
					check_eq(clones[k].players[1].plan, clones[0].players[1].plan, what + ": enemy plan")
					check_eq(clones[k].players[1].hand, clones[0].players[1].hand, what + ": enemy hand")
					check_eq(states[k], states[0], what + ": caller rng state")
					check_eq(_state(clones[k]), _state(clones[0]), what + ": whole state")
				compared += 1
	check(compared >= 20, "compared %d" % compared)
	return true


## Rules v0.27: no secret scraps, so the clone's enemy hand holds exactly the
## real cards; only its order (and unrevealed plans) is hidden.
func test_clone_for_enemy_hand_is_exact_but_reshuffled() -> bool:
	var m = _game(3, 4, 3)
	check(not m.is_over(), "game still running")
	var orders := {}
	for s in range(30):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		for j in [1, 2]:
			check_eq(_ms(c.players[j].hand), _ms(m.players[j].hand), "p%d: exact cards" % j)
		orders[str(c.players[1].hand)] = true
		check_eq(c.players[0].hand, m.players[0].hand, "own hand exact")
	check(orders.size() >= 2, "the enemy hand order is resampled (%d orders)" % orders.size())
	return true


## Rules v0.27: every holding is public. Through whole games (steals, buys,
## plays, clean-up, sinking), public_holdings(viewer) and player_view(viewer)
## give every player's exact cards: known_cards = hand + played and hidden =
## the hand, for every viewer, at every step.
func test_known_cards_exact_through_full_games() -> bool:
	var checks := 0
	var steals := 0
	# Seeds 2-4 (rules v0.28): with 12 hull, seeds 1-3 no longer include a
	# Boarding Party steal; 6 players seed 4 does.
	for n in [2, 4, 6]:
		for s in range(2, 5):
			var m = Match.create(n, MAPS[s % MAPS.size()], s)
			var rng := RandomNumberGenerator.new()
			rng.seed = s * 7919 + n
			var answer := _answerer(s)
			for _t in range(40):
				if m.is_over():
					break
				m.start_turn()
				checks += _check_known_exact(m, "n%d s%d t%d planning" % [n, s, m.turn])
				for p in m.alive_players():
					m.submit_plan(p.index, _random_plan(m, p.index, rng))
				m.resolve_turn()
				var guard := 0
				while m.is_choosing() and guard < 10:
					guard += 1
					checks += _check_known_exact(m, "n%d s%d t%d choosing" % [n, s, m.turn])
					_answer_all(m, answer)
					m.resolve_turn()
				checks += _check_known_exact(m, "n%d s%d t%d resolved" % [n, s, m.turn])
				if m.is_over():
					break
				_shop(m, rng)
				checks += _check_known_exact(m, "n%d s%d t%d shopped" % [n, s, m.turn])
				m.end_turn()
				checks += _check_known_exact(m, "n%d s%d t%d cleaned up" % [n, s, m.turn])
			for e in m.history:
				if e["type"] == "steal":
					steals += 1
	check(checks > 100, "many checkpoints (%d)" % checks)
	check(steals > 0, "the games included Boarding Party steals (%d)" % steals)
	return true


## Checks known_cards / hidden against the real cards for every viewer.
## Returns 1 (a checkpoint count).
func _check_known_exact(m, label: String) -> int:
	for viewer in range(-1, m.players.size()):
		var hs: Array = m.public_holdings(viewer)
		var view: Dictionary = m.player_view(viewer)
		for p in m.players:
			var h: Dictionary = hs[p.index]
			var real := _ms(p.hand + p.played)
			check_eq(h["known_cards"], real, "%s v%d p%d: known_cards = hand + played" % [label, viewer, p.index])
			check_eq(h["hidden"], _ms(p.hand), "%s v%d p%d: hidden = the hand" % [label, viewer, p.index])
			check_eq(view["players"][p.index]["known_cards"], real, "%s v%d p%d: player_view known_cards" % [label, viewer, p.index])
			check(not h.has("unknown_removed") and not view["players"][p.index].has("unknown_removed"),
				"no unknown_removed")
	return 1


## clone_for() must not leak the real market deck order (or enemy hand
## order): two matches that differ only in those orders give identical
## clones for the same viewer and the same rng seed.
func test_clone_for_hides_market_deck_and_hand_order() -> bool:
	for n in [2, 3]:
		var a = _game(n, 6, 2)
		check(not a.is_over(), "game still running")
		var b = a.clone()
		b.market_deck.reverse()
		check(a.market_deck != b.market_deck, "real deck orders differ")
		for j in range(1, n):
			b.players[j].hand.reverse()
		for viewer in range(n):
			var ra := RandomNumberGenerator.new()
			ra.seed = 77 + viewer
			var rb := RandomNumberGenerator.new()
			rb.seed = 77 + viewer
			var ca = a.clone_for(viewer, ra)
			var cb = b.clone_for(viewer, rb)
			check_eq(ca.market_deck, cb.market_deck, "n%d v%d: same clone deck order" % [n, viewer])
			for j in range(n):
				if j != viewer:
					check_eq(ca.players[j].hand, cb.players[j].hand, "n%d v%d: same hand order for p%d" % [n, viewer, j])
					check_eq(ca.players[j].plan, cb.players[j].plan, "n%d v%d: same plan for p%d" % [n, viewer, j])
			check_eq(str(ca.rng.state), str(cb.rng.state), "n%d v%d: same clone rng" % [n, viewer])
	return true
