extends "res://tests/test_case.gd"
## Search support (M3 R1): Match.clone(), public_holdings(), clone_for() and
## simulate_turn(). See docs/ARCHITECTURE.md "Search support".

const PlayerState = preload("res://scripts/core/player_state.gd")

const MAPS := ["map1", "map2", "map3", "blank"]
const BOARD := "boarding_party__gp"
const SPY := "intercepted_signals__hp"
const SCRAP := "refit__hp"
const MARKET_CARD := "full_steam__s3"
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
## player, a Spy asked up to twice, an error falls back to a decline.
func _answer_all(m, answer: Callable) -> void:
	for c in m.pending_choices():
		var i: int = c["player"]
		for _ask in range(2):
			var ch: Dictionary = m.choice_for(i)
			if ch["answered"]:
				break
			if m.answer_choice(i, answer.call(m, ch)) != "":
				m.answer_choice(i, {})
		if not m.choice_for(i)["answered"]:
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
					if card["action"]["type"] in ["spy", "replan", "scrap", "board"]:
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
	var all: Array = m.market_deck + m.market_row + m.market_discard + m.scrapped
	for p in m.players:
		all += p.deck + p.hand + p.discard + p.played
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
			p.deck.clear()
			p.discard.append("y")
			p.plan[0] = "z"
			p.played.append("w")
			p.status["evade"] = [9]
			p.status["slowed"] = true
			p.pos = Vector2i(9, 9)
			p.hull = 1
		c.market_row.clear()
		c.market_deck.append("q")
		c.market_discard.append("r")
		c.scrapped.append("s")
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


func test_clone_with_mines_and_choices_is_deep() -> bool:
	var m = Match.create(2, "blank", 3)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	m.mines[Vector2i(1, 1)] = {"armed": false, "damage": 3}
	m.players[0].hand = [SPY, A, B, C, D]
	m.market_row.erase(SPY)
	m.market_deck.erase(SPY)
	check_eq(m.submit_plan(0, [SPY, A, B]), "", "plan 0")
	check_eq(m.submit_plan(1, m.players[1].hand.slice(0, 3)), "", "plan 1")
	m.resolve_turn()
	check(m.is_choosing(), "spy choice open")
	var before: Dictionary = m.to_dict()
	var c = m.clone()
	check_eq(c.answer_choice(0, {"look": 1}), "", "clone answers")
	c.mines[Vector2i(1, 1)]["armed"] = true
	check_eq(m.to_dict(), before, "original choice and mines untouched")
	check(not m.choice_for(0)["seen"].size() > 0, "original has not looked")
	return true


# ---------------------------------------------------------------- holdings

func test_holdings_track_buys() -> bool:
	var m = Match.create(2, "blank", 5)
	m.start_turn()
	var start: Array = m.public_holdings(1)
	check_eq(start[0]["known_cards"], _ms(m.db.starter_deck()), "starts with the starter deck")
	check_eq(start[0]["unknown_removed"], 0, "nothing scrapped")
	check_eq(start[0]["hidden_count"], 10, "all 10 hidden")
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 99
	var id: String = m.market_row[0]
	check_eq(m.buy(shopper, 0), "", "buy")
	var h: Dictionary = m.public_holdings(1 - shopper)[shopper]
	var want := _ms(m.db.starter_deck())
	want[id] = 1
	check_eq(h["known_cards"], want, "bought card is known")
	check_eq(h["discard"], [id], "and public on the discard")
	check_eq(h["discard_top"], id, "top")
	check_eq(h["hidden"], _ms(m.db.starter_deck()), "hand and deck are the starters")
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
	check_eq(h["hidden_count"], 3 + p.deck.size(), "B, C, D in hand + deck")
	m.finish_shopping(m.current_shopper())
	m.finish_shopping(m.current_shopper())
	m.end_turn()
	h = m.public_holdings(1)[0]
	var want: Dictionary = base.duplicate()
	want.erase(MARKET_CARD)
	check_eq(h["known_cards"], want, "played market card left at clean-up")
	check(m.market_discard.has(MARKET_CARD), "to the market discard")
	# Discard: played starter A, then the hand B, C, D, all face up (v0.24).
	check_eq(p.discard, [A, B, C, D], "real discard")
	check_eq(h["discard"], [A, B, C, D], "the enemy sees the whole discard")
	check_eq(h["hidden"], _sub(base, [MARKET_CARD, A, B, C, D]), "discarded cards are not hidden")
	check_eq(h["hidden_count"], p.deck.size(), "only the deck is hidden")
	var me: Dictionary = m.public_holdings(0)[0]
	check_eq(me["discard"], [A, B, C, D], "own discard in order")
	return true


func test_holdings_track_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.start_turn()
	m.market_row.erase(BOARD)
	m.market_deck.erase(BOARD)
	m.players[0].hand = [BOARD, A, B, C, D]
	m.players[1].discard_add(C)
	m.players[1].discard_add(E)
	m.players[1].discard_add(B)               # B on top
	var h0: Dictionary = m.public_holdings(1)[0]["known_cards"].duplicate()
	var h1: Dictionary = m.public_holdings(0)[1]["known_cards"].duplicate()
	check_eq(m.public_holdings(0)[1]["discard"], [C, E, B], "the whole discard is public")
	m.submit_plan(0, [BOARD, "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var after0: Dictionary = m.public_holdings(1)[0]
	var after1: Dictionary = m.public_holdings(0)[1]
	h0[B] = int(h0.get(B, 0)) + 1
	Match._take(h1, B)
	check_eq(after0["known_cards"], h0, "thief gains the stolen card")
	check_eq(after1["known_cards"], h1, "victim loses it")
	check_eq(after0["discard_top"], B, "on the thief's discard")
	check_eq(after1["discard"], [C, E], "victim's discard after the steal")
	return true


func test_holdings_track_scraps() -> bool:
	var m = Match.create(2, "blank", 5)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	m.market_row.erase(SCRAP)
	m.market_deck.erase(SCRAP)
	m.players[0].hand = [SCRAP, A, B, C, D]
	var base: Dictionary = m.public_holdings(1)[0]["known_cards"].duplicate()
	m.submit_plan(0, [SCRAP, "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"card": C}), "", "scrap C")
	m.resolve_turn()
	var seen_by_1: Dictionary = m.public_holdings(1)[0]
	check_eq(seen_by_1["known_cards"], base, "the enemy can't tell which card went")
	check_eq(seen_by_1["unknown_removed"], 1, "but knows one did")
	check(seen_by_1["hidden"].has(C), "C is still a candidate for the enemy")
	check_eq(seen_by_1["hidden_count"], 3 + m.players[0].deck.size(), "A, B, D in hand + deck")
	var own: Dictionary = m.public_holdings(0)[0]
	var want: Dictionary = base.duplicate()
	Match._take(want, C)
	check_eq(own["known_cards"], want, "the scrapper knows exactly")
	check_eq(own["unknown_removed"], 0, "nothing unknown to itself")
	check_eq(own["scrapped"], [C], "own scraps listed")
	check_eq(m.scrapped_by, [0], "scrap owner recorded")
	check_eq(m.public_holdings(-1)[0]["unknown_removed"], 1, "spectator: unknown too")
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
					check_eq(total, int(h["hidden_count"]) + int(h["unknown_removed"]),
						"n%d s%d v%d p%d: candidates = hidden + unknown scraps" % [n, s, viewer, h["player"]])
					var size_sum: int = h["hand_size"] + h["deck_size"] + h["discard_size"] + h["played"].size()
					var known := 0
					for id in h["known_cards"]:
						known += int(h["known_cards"][id])
					check_eq(known - int(h["unknown_removed"]), size_sum, "holdings match card counts")
					check_eq(h["discard"], m.players[h["player"]].discard, "the whole discard is public")
					check_eq(h["hidden_count"], h["hand_size"] + h["deck_size"], "hidden = hand + deck")
	return true


# ---------------------------------------------------------------- clone_for()

func test_clone_for_redeals_opponent_hand_consistently() -> bool:
	var m = Match.create(2, "map1", 9)
	m.start_turn()
	var real: Array = m.players[1].hand.duplicate()
	real.sort()
	var differs := 0
	for s in range(40):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		var q = c.players[1]
		check_eq(q.hand.size(), 5, "hand size kept")
		check_eq(q.deck.size(), 5, "deck size kept")
		check_eq(_ms(q.hand + q.deck), _ms(m.db.starter_deck()), "only starter cards")
		check_eq(q.plan, ["", "", ""], "enemy plan not submitted")
		var h: Array = q.hand.duplicate()
		h.sort()
		if h != real:
			differs += 1
		check_eq(c.players[0].hand, m.players[0].hand, "viewer's hand exact")
	check(differs >= 20, "sampled hands usually differ from the real one (%d / 40)" % differs)
	return true


func test_clone_for_respects_holdings_in_random_games() -> bool:
	var in_hand := 0
	var not_in_hand := 0
	var scrap_cases := 0
	var nonempty_discards := 0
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
						check_eq([p.hand.size(), p.deck.size(), p.discard.size()],
							[o.hand.size(), o.deck.size(), o.discard.size()], "sizes kept")
						check_eq(p.played, o.played, "mat kept")
						check_eq([p.hull, p.pos, p.facing, p.status, p.alive, p.coin],
							[o.hull, o.pos, o.facing, o.status, o.alive, o.coin], "public state kept")
						if p.index == viewer:
							check_eq(p.hand, o.hand, "own hand exact")
							check_eq(p.discard, o.discard, "own discard exact")
							check_eq(p.plan, o.plan, "own plan exact")
							check_eq(_ms(p.deck), _ms(o.deck), "own deck contents exact")
							continue
						check_eq(p.discard, o.discard, "n%d s%d: discard kept exactly (public)" % [n, s])
						if not o.discard.is_empty():
							nonempty_discards += 1
						# The redealt hidden cards (hand + deck) come from the candidates.
						var hidden_now: Array = p.hand + p.deck
						var cand: Dictionary = h["hidden"].duplicate()
						for id in hidden_now:
							check(Match._take(cand, id), "n%d s%d: %s is a candidate" % [n, s, id])
						var left := 0
						for id in cand:
							left += int(cand[id])
						check_eq(left, int(h["unknown_removed"]), "exactly the unknown scraps are left out")
						if int(h["unknown_removed"]) > 0:
							scrap_cases += 1
						check_eq(p.plan, ["", "", ""], "enemy plans empty while planning")
						# A market card hidden somewhere: sometimes sampled into the hand.
						for id in h["hidden"]:
							if m.db.is_market_card(id) and h["hidden_count"] > p.hand.size():
								if id in p.hand:
									in_hand += 1
								else:
									not_in_hand += 1
								break
			check_eq(m.to_dict(), before, "n%d s%d: original unchanged (rng included)" % [n, s])
	check(scrap_cases > 0, "covers secret scraps (%d)" % scrap_cases)
	check(nonempty_discards > 0, "covers non-empty enemy discards (%d)" % nonempty_discards)
	check(in_hand > 0 and not_in_hand > 0, "hidden market cards land in and out of the hand (%d / %d)" % [
		in_hand, not_in_hand])
	return true


func test_clone_for_hides_rng_and_secret_scraps() -> bool:
	var m = Match.create(2, "blank", 5)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	m.market_row.erase(SCRAP)
	m.market_deck.erase(SCRAP)
	m.players[0].hand = [SCRAP, A, B, C, D]
	m.submit_plan(0, [SCRAP, "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	m.answer_choice(0, {"card": C})
	m.resolve_turn()
	var rng_state: int = m.rng.state
	var scraps := {}
	for s in range(30):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(1, rng)
		check(c.rng.state != m.rng.state or c.rng.seed != m.rng.seed, "clone rng reseeded")
		check(c.actions.is_empty() and c.history.is_empty(), "no log, no private events")
		check_eq(c.scrapped.size(), 1, "one scrap")
		scraps[c.scrapped[0]] = true
		var q = c.players[0]
		check_eq(q.hand.size(), m.players[0].hand.size(), "hand size")
		var own = m.clone_for(0, rng)
		check_eq(own.scrapped, [C], "the scrapper's own clone keeps the real scrap")
	check_eq(m.rng.state, rng_state, "original rng not advanced")
	check(scraps.size() >= 2, "the sampled scrap varies (%s)" % str(scraps.keys()))
	return true


func test_clone_for_while_choosing_keeps_spy_look() -> bool:
	var m = Match.create(2, "blank", 4)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	m.market_row.erase(SPY)
	m.market_deck.erase(SPY)
	m.market_row.erase(SCRAP)
	m.market_deck.erase(SCRAP)
	m.players[0].hand = [SPY, A, B, C, D]
	m.players[1].hand = [SCRAP, A, B, C, E]
	m.submit_plan(0, [SPY, A, B])
	m.submit_plan(1, [SCRAP, E, C])
	m.resolve_turn()
	check(m.is_choosing(), "choices open")
	check_eq(m.answer_choice(0, {"look": 1}), "", "look")
	check_eq(m.answer_choice(1, {"card": A}), "", "enemy scraps (hidden from 0)")
	for s in range(20):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		check_eq(c.players[1].plan[0], SCRAP, "revealed slot stays")
		check_eq(c.players[1].plan[1], E, "the card the spy saw stays in its slot")
		check(c.players[1].plan[2] != "" and c.players[1].plan[2] in c.players[1].hand,
			"filled later slot gets a hand card")
		check(E in c.players[1].hand, "seen card is in the hand")
		var ch1: Dictionary = c.choice_for(1)
		check(not ch1["answered"] and ch1["answer"].is_empty(), "enemy answer hidden")
		check_eq(_ms(ch1["cards"]), _ms(c._free_hand_cards(c.players[1], 0)), "choice cards from redealt hand")
		check_eq(c.choice_for(0), m.choice_for(0), "own choice kept")
		var c1 = m.clone_for(1, rng)
		var ch0: Dictionary = c1.choice_for(0)
		check(ch0["seen"].is_empty() and ch0["stage"] == "look" and not ch0["answered"], "spy look hidden")
		check(c1.players[0].plan[1] in c1.players[0].hand and c1.players[0].plan[2] in c1.players[0].hand,
			"enemy later slots hold cards of the redealt hand")
		check(c1.players[0].plan[1] != c1.players[0].plan[2] or c1.players[0].hand.count(c1.players[0].plan[1]) > 1,
			"distinct hand cards")
		check_eq(c1.choice_for(1), m.choice_for(1), "own answered choice kept")
	return true


func test_clone_for_reshuffles_own_deck_order_only() -> bool:
	var m = _game(2, 3, 2)
	var orders := {}
	for s in range(20):
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var c = m.clone_for(0, rng)
		check_eq(_ms(c.players[0].deck), _ms(m.players[0].deck), "own deck contents")
		orders[str(c.players[0].deck)] = true
	if m.players[0].deck.size() >= 3:
		check(orders.size() >= 2, "own deck order is resampled")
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
	check_eq(r["hull_before"], [8, 8], "hull before")
	check(r.has("events") and not r["events"].is_empty(), "events on request")
	check_eq(c.phase, Match.Phase.MARKET, "market next")
	check(c.simulate_turn([[], []]).get("error", "") != "", "only while planning")
	check(m.phase == Match.Phase.PLANNING and m.players[1].hull == 8, "original untouched")
	return true


## Rules v0.24: discards are public, so clone_for() never redeals them: every
## player's discard is copied exactly (order included), for every viewer.
func test_clone_for_keeps_discards_exactly() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
	m.start_turn()
	m.players[1].discard = [C, E, B, A]
	m.players[0].discard = [D, B]
	# Keep the card counts consistent: these cards leave the decks.
	for id in [C, E, B, A]:
		m.players[1].deck.erase(id)
	for id in [D, B]:
		m.players[0].deck.erase(id)
	for viewer in [0, 1, -1]:
		for s in range(10):
			var rng := RandomNumberGenerator.new()
			rng.seed = s
			var c = m.clone_for(viewer, rng)
			check_eq(c.players[1].discard, [C, E, B, A], "v%d s%d: p1 discard exact" % [viewer, s])
			check_eq(c.players[0].discard, [D, B], "v%d s%d: p0 discard exact" % [viewer, s])
			var h: Dictionary = m.public_holdings(viewer)[1]
			check_eq(h["discard"], [C, E, B, A], "holdings list the whole discard")
			check_eq(h["hidden_count"], m.players[1].hand.size() + m.players[1].deck.size(),
				"only hand and deck are hidden")
	return true
