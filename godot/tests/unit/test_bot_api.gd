extends "res://tests/test_case.gd"
## Bots (M3 A1/A2): the bots.gd contract. Bots never change the match, only
## plan cards from their own hand, are deterministic for a seed, never use
## hidden information (face-down plans, market deck order; only clone_for /
## public info) and give valid answers.

const Bots = preload("res://scripts/ai/bots.gd")
const HeuristicBot = preload("res://scripts/ai/heuristic_bot.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")

## Hard at a small search: the Hard enemy model (enemy_tries, aim) and the
## refine stage, cheap enough for a unit test.
static func _hard_small() -> Dictionary:
	var p: Dictionary = HeuristicBot.params_for("hard")
	p.merge({"samples": 2, "width": 8, "enemy_tries": 3, "aim": 1.0, "refine": 3,
		"refine_samples": 2}, true)
	return p


func _make_kind(k: String, seed: int):
	return HeuristicBot.new(_hard_small(), seed) if k == "hard_small" else Bots.make(k, seed)


## A small, fast search for tests that play many turns.
const QUICK := {"kind": "quick", "samples": 2, "width": 8, "enemy_tries": 2,
	"choice_samples": 1, "max_sims": 16}


func _quick(seed: int):
	return HeuristicBot.new(QUICK, seed)


## Play `turns` whole turns with RandomBot so the match is mid-game, then
## start the next turn (PLANNING). Returns false if it ended.
func _advance(m, turns: int, seed: int) -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	for _t in range(turns):
		if m.is_over():
			return false
		m.start_turn()
		for p in m.alive_players():
			m.submit_plan(p.index, RandomBot.plan(m, p.index, rng))
		m.resolve_turn()
		while m.is_choosing():
			for c in m.pending_choices():
				if m.answer_choice(c["player"], RandomBot.answer(m, c, rng)) != "":
					m.answer_choice(c["player"], {})
			m.resolve_turn()
		if m.is_over():
			return false
		while m.current_shopper() != -1:
			RandomBot.shop(m, m.current_shopper(), rng)
		m.end_turn()
	if m.is_over():
		return false
	m.start_turn()
	return true


func _plan_is_from_hand(m, i: int, plan: Array) -> bool:
	if plan.size() != 3:
		return false
	var hand: Array = m.players[i].hand.duplicate()
	for id in plan:
		if typeof(id) != TYPE_STRING:
			return false
		if id == "":
			continue
		if not hand.has(id):
			return false
		hand.erase(id)
	return true


func test_factory_kinds_and_api() -> bool:
	check_eq(Bots.KINDS, ["random", "easy", "normal", "hard"], "kinds")
	for k in Bots.KINDS:
		var b = Bots.make(k, 1)
		check(b != null, "make %s" % k)
		for meth in ["plan", "shop", "answer", "place"]:
			check(b.has_method(meth), "%s has %s" % [k, meth])
	return true


func test_plan_does_not_mutate_and_uses_own_hand() -> bool:
	for k in Bots.KINDS:
		for players in [2, 4]:
			var m = Match.create(players, "map1", 11 + players)
			check(_advance(m, 3, 5), "advanced")
			for p in m.alive_players():
				var before: Dictionary = m.to_dict()
				var b = Bots.make(k, 99) if k != "hard" or p.index == 0 else _quick(99)
				var plan: Array = b.plan(m, p.index)
				check_eq(m.to_dict(), before, "%s plan() leaves the match unchanged" % k)
				check(_plan_is_from_hand(m, p.index, plan), "%s plan from own hand: %s" % [k, str(plan)])
				check_eq(m.submit_plan(p.index, plan), "", "%s plan accepted" % k)
	return true


func test_same_seed_same_plan() -> bool:
	for k in ["easy", "normal"]:
		var m = Match.create(3, "map2", 21)
		check(_advance(m, 2, 8), "advanced")
		var a: Array = Bots.make(k, 1234).plan(m, 1)
		var b: Array = Bots.make(k, 1234).plan(m, 1)
		check_eq(a, b, "%s: same seed, same plan" % k)
	return true


func test_whole_game_is_deterministic() -> bool:
	var finals := []
	for _run in range(2):
		var m = Match.create(2, "map1", 77)
		var bots := [_quick(1), _quick(2)]
		for _t in range(30):
			if m.is_over():
				break
			m.start_turn()
			for p in m.alive_players():
				check_eq(m.submit_plan(p.index, bots[p.index].plan(m, p.index)), "", "plan ok")
			m.resolve_turn()
			while m.is_choosing():
				for c in m.pending_choices():
					var i: int = c["player"]
					var ch: Dictionary = m.choice_for(i)
					if not ch.is_empty() and not ch["answered"]:
						check_eq(m.answer_choice(i, bots[i].answer(m, ch)), "", "answer ok")
				m.resolve_turn()
			if m.is_over():
				break
			while m.current_shopper() != -1:
				var cs: int = m.current_shopper()
				bots[cs].shop(m, cs)
				m.finish_shopping(cs)
			m.end_turn()
		finals.append(m.to_dict())
	check_eq(finals[0], finals[1], "same seeds give the same game")
	return true


## Rules v0.27: every card a player owns is public (known_cards is exact), so
## the only hidden information is face-down plans and the market deck order.
## A bot's plan must not change when (a) the opponent's already-submitted
## face-down plan changes, (b) the market deck is reordered, or (c) the
## match rng (hidden: it decides future shuffles) is in another state.
func test_plan_ignores_opponents_hidden_cards() -> bool:
	var tested := 0
	for seed in range(30, 40):
		var m = Match.create(2, "map1", seed)
		if not _advance(m, 2, seed):
			continue
		var opp = m.players[1]
		if opp.hand.size() < 3 or m.market_deck.size() < 2:
			continue
		# m: the opponent planned its first three hand cards; m2: the same
		# cards in another order with a drift; m3: no plan, deck reversed.
		var m2 = m.clone()
		var m3 = m.clone()
		var h: Array = opp.hand
		check_eq(m.submit_plan(1, [h[0], h[1], h[2]]), "", "plan 1")
		check_eq(m2.submit_plan(1, ["", h[2], h[0]]), "", "plan 2")
		m3.market_deck.reverse()
		var m4 = m.clone()
		m4.rng.seed = m.rng.seed + 7
		m4.rng.state = m.rng.state ^ 0x5DEECE66D
		check(m.players[1].plan != m2.players[1].plan, "different hidden plans")
		check(m.market_deck != m3.market_deck, "different deck order")
		check(m.rng.state != m4.rng.state, "different match rng state")
		for c in [m2, m3, m4]:
			check_eq(m.public_holdings(0), c.public_holdings(0), "same public holdings")
		for k in ["easy", "normal", "hard_small"]:
			var p1: Array = _make_kind(k, seed).plan(m, 0)
			var p2: Array = _make_kind(k, seed).plan(m2, 0)
			var p3: Array = _make_kind(k, seed).plan(m3, 0)
			var p4: Array = _make_kind(k, seed).plan(m4, 0)
			check_eq(p1, p2, "%s plan independent of the opponent's face-down plan" % k)
			check_eq(p1, p3, "%s plan independent of the market deck order" % k)
			check_eq(p1, p4, "%s plan independent of the match rng state" % k)
		tested += 1
	check(tested >= 5, "enough positions tested (%d)" % tested)
	return true


func test_answers_are_valid_and_pure() -> bool:
	var asked := {}
	for seed in range(1, 60):
		var m = Match.create(3, "map1", seed)
		var rng := RandomNumberGenerator.new()
		rng.seed = seed
		# On even turns the bot buys every card it can (threshold 0); on odd
		# turns RandomBot shops, so Change Orders reaches the hands and its
		# replan choice gets asked (rules v0.27: the only choice).
		var qp := QUICK.duplicate()
		qp.merge({"buy_base": 0.0, "buy_per_card": 0.0})
		var bot = HeuristicBot.new(qp, seed)
		for t in range(25):
			if m.is_over():
				break
			m.start_turn()
			for p in m.alive_players():
				m.submit_plan(p.index, RandomBot.plan(m, p.index, rng))
			m.resolve_turn()
			while m.is_choosing():
				for c in m.pending_choices():
					var i: int = c["player"]
					var ch: Dictionary = m.choice_for(i)
					if ch.is_empty() or ch["answered"]:
						continue
					var before: Dictionary = m.to_dict()
					var a: Dictionary = bot.answer(m, ch)
					check_eq(m.to_dict(), before, "answer() leaves the match unchanged")
					var err: String = m.answer_choice(i, a)
					check_eq(err, "", "valid %s answer %s" % [ch["kind"], str(a)])
					if err != "":
						m.answer_choice(i, {})
					asked[ch["kind"]] = int(asked.get(ch["kind"], 0)) + 1
				m.resolve_turn()
			if m.is_over():
				break
			while m.current_shopper() != -1:
				var cs: int = m.current_shopper()
				if t % 2 == 1:
					RandomBot.shop(m, cs, rng)
					continue
				var before_coin: int = m.players[cs].coin
				bot.shop(m, cs)
				check(m.players[cs].coin >= 0 and m.players[cs].coin <= before_coin, "shop spends own coin")
				check_eq(m.current_shopper(), cs, "shop() does not finish shopping")
				m.finish_shopping(cs)
			m.end_turn()
		if int(asked.get("replan", 0)) >= 3:
			break
	check(int(asked.get("replan", 0)) > 0, "asked a replan choice")
	check_eq(asked.keys().filter(func(k): return k != "replan"), [], "no other choice kinds")
	return true


func test_place_is_legal() -> bool:
	for k in Bots.KINDS:
		for players in [2, 3, 6]:
			var m = Match.create(players, "map2", 5, null, true)
			var b = Bots.make(k, 3)
			while m.current_placer() >= 0:
				var i: int = m.current_placer()
				var before: Dictionary = m.to_dict()
				var cf: Array = b.place(m, i)
				check_eq(m.to_dict(), before, "place() leaves the match unchanged")
				check_eq(cf.size(), 2, "cell and facing")
				if cf.size() != 2:
					return true
				check(cf[0] in m.placement_cells(i), "legal cell")
				check_eq(m.place_ship(i, cf[0], cf[1]), "", "%s placement accepted" % k)
			check_eq(b.place(m, 0), [], "no cells outside placement")
	return true


## plan() runs on a worker thread exactly like on the main thread.
func test_plan_on_worker_thread() -> bool:
	var m = Match.create(2, "map1", 3)
	check(_advance(m, 2, 3), "advanced")
	var main_plan: Array = Bots.make("normal", 5).plan(m, 1)
	var holder := {}
	var bot = Bots.make("normal", 5)
	var id := WorkerThreadPool.add_task(func(): holder["plan"] = bot.plan(m, 1))
	WorkerThreadPool.wait_for_task_completion(id)
	check_eq(holder.get("plan", []), main_plan, "same plan on a worker thread")
	return true


## Aggression (M3 tuning): damage weight grows with the turn; with no turn
## limit a hull lead makes the bot bolder; with the limit a lead makes it
## warier and a deficit makes it chase, more so as turn 15 nears.
func test_aggression_context() -> bool:
	var bot = HeuristicBot.new(HeuristicBot.params_for("normal"), 1)
	var m = Match.create(2, "map1", 4)
	m.turn = 2
	var early := {}
	bot._aggression(m, 0, early)
	m.turn = 12
	var late := {}
	bot._aggression(m, 0, late)
	check(float(late["dmg_w"]) > float(early["dmg_w"]), "turn pressure raises the damage weight")
	m.players[1].hull = 5
	var push := {}
	bot._aggression(m, 0, push)
	check(float(push["dmg_w"]) > float(late["dmg_w"]), "no limit, ahead: push")
	check(float(push["self_w"]) < float(late["self_w"]), "no limit, ahead: less cautious")
	m.use_turn_limit = true
	var keep := {}
	bot._aggression(m, 0, keep)
	check(float(keep["self_w"]) > float(bot.params["self_weight"]), "limit, ahead: keep the lead")
	var chase := {}
	bot._aggression(m, 1, chase)
	check(float(chase["dmg_w"]) > float(late["dmg_w"]), "limit, behind: chase")
	return true


## Shopping: nothing is bought on the last turn of a turn-limit game, and a
## higher threshold never buys more.
func test_shop_discipline() -> bool:
	var m = Match.create(2, "map1", 9)
	check(_advance(m, 3, 9), "advanced")
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	while m.is_choosing():
		for c in m.pending_choices():
			m.answer_choice(c["player"], {})
		m.resolve_turn()
	if m.is_over():
		return true
	var i: int = m.current_shopper()
	var counts := []
	for base in [0.0, 50.0]:
		var c = m.clone()
		c.players[i].coin = 6
		var p: Dictionary = HeuristicBot.params_for("normal")
		p["buy_base"] = base
		p["cycle"] = 0
		HeuristicBot.new(p, 1).shop(c, i)
		counts.append(c.players[i].coin)
	check(int(counts[0]) < 6, "a low threshold buys")
	check_eq(int(counts[1]), 6, "a threshold above every card buys nothing")
	var d = m.clone()
	d.players[i].coin = 6
	d.use_turn_limit = true
	d.turn = Match.TURN_LIMIT
	Bots.make("normal", 1).shop(d, i)
	check_eq(d.players[i].coin, 6, "no buying on the final turn of a turn-limit game")
	return true


## Boarding Party is worth more when the enemies hold market cards to steal
## (public holdings). Unknown choice kinds are declined.
func test_boarding_value_and_unknown_choice() -> bool:
	var bot = HeuristicBot.new(HeuristicBot.params_for("normal"), 1)
	var m = Match.create(2, "map1", 6)
	bot._cache_cards(m)
	var ch := {"player": 0, "kind": "no_such_kind", "cards": m.players[0].hand.duplicate()}
	check_eq(bot.answer(m, ch), {}, "unknown choice kind declined")
	var held: Dictionary = m.public_holdings(0)[0]["known_cards"].duplicate()
	var bp := "boarding_party__gp"
	var empty: float = bot._card_value(m, 0, bp, held)
	for id in ["heavy_broadside__hold", "heavy_gun_port__gp", "crossing_the_t__gs"]:
		m.market_deck.erase(id)
		m.market_row.erase(id)
		m.players[1].hand.append(id)
	var rich: float = bot._card_value(m, 0, bp, held)
	check(rich > empty, "Boarding Party worth more with cards to steal (%.2f > %.2f)" % [rich, empty])
	return true


## Balance-run buying (params buy = "random", sim bots=normal@buy=random):
## only affordable row cards, deterministic for a seed, nothing with no coin,
## and with buy_stop = 0 it spends until nothing in the row is affordable.
func test_random_buy_affordable_and_deterministic() -> bool:
	var m = Match.create(2, "map1", 9)
	check(_advance(m, 3, 9), "advanced")
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	while m.is_choosing():
		for c in m.pending_choices():
			m.answer_choice(c["player"], {})
		m.resolve_turn()
	if m.is_over():
		return true
	var i: int = m.current_shopper()
	var runs := []
	for k in range(3):
		var c = m.clone()
		c.players[i].coin = 7
		var p: Dictionary = HeuristicBot.params_for("normal")
		p["buy"] = "random"
		var seed: int = 5 if k < 2 else 6
		var bot = HeuristicBot.new(p, seed)
		var bought := []
		var h0: int = c.history.size()
		bot.shop(c, i)
		var coin := 7
		for e in c.history.slice(h0):
			if e["type"] != "buy":
				continue
			var cost: int = int(c.db.get_card(e["card"])["cost"])
			check(cost <= coin, "bought %s (cost %d) with %d coin" % [e["card"], cost, coin])
			coin -= cost
			bought.append(e["card"])
		check_eq(c.players[i].coin, coin, "coin left matches the buys")
		check(c.players[i].coin >= 0, "never below 0 coin")
		check(bought.size() >= 1, "buys at least one card with 7 coin")
		runs.append(bought)
	check_eq(runs[1], runs[0], "same seed, same buys")
	# No coin: nothing bought.
	var z = m.clone()
	z.players[i].coin = 0
	var pz: Dictionary = HeuristicBot.params_for("normal")
	pz["buy"] = "random"
	var hz: int = z.history.size()
	HeuristicBot.new(pz, 1).shop(z, i)
	check_eq(z.history.size(), hz, "no buys with 0 coin")
	# buy_stop = 0: keeps buying until nothing in the row is affordable.
	var s = m.clone()
	s.players[i].coin = 9
	var ps: Dictionary = HeuristicBot.params_for("normal")
	ps["buy"] = "random"
	ps["buy_stop"] = 0.0
	HeuristicBot.new(ps, 3).shop(s, i)
	for id in s.market_row:
		check(int(s.db.get_card(id)["cost"]) > s.players[i].coin, "spent down: %s still affordable" % id)
	return true


## Mirror image of a card id: port <-> starboard in the name and the maneuver
## code (bear_to_port__gp <-> bear_to_starboard__gs, hard_to_port__hp2_2 <->
## hard_to_starboard__hs2_2). Symmetric cards map to themselves.
static func _mirror_id(id: String) -> String:
	if id == "":
		return ""
	var parts := id.split("__")
	var name: String = parts[0]
	if name.contains("starboard"):
		name = name.replace("starboard", "port")
	elif name.contains("port"):
		name = name.replace("port", "starboard")
	var code: String = parts[1]
	var dup := ""
	if code.ends_with("_2"):
		code = code.trim_suffix("_2")
		dup = "_2"
	var swap := {"gp": "gs", "gs": "gp", "hp": "hs", "hs": "hp", "hp2": "hs2", "hs2": "hp2",
		"sp": "ss", "ss": "sp", "wp": "ws", "ws": "wp"}
	return name + "__" + str(swap.get(code, code)) + dup


## M3 fix (balance report v0.27: Come About Port 36% vs Starboard 19%): on a
## mirror-symmetric position (blank map, both ships on the north-south axis,
## starter hands) a plan and its mirror image are equally good, so over many
## bot seeds the bot must pick the "port-first" one and its mirror about
## equally often. Before the fix, ties were broken by candidate list order
## (hand order: port cards before starboard), and a small search picked the
## port-first plan almost every time.
func test_mirror_positions_no_port_bias() -> bool:
	var setups := [
		[Vector2i(0, 4), 0, Vector2i(0, -4), 3],    # far, bow to bow
		[Vector2i(0, 1), 0, Vector2i(0, -1), 3],    # close, bow to bow
		[Vector2i(0, 3), 0, Vector2i(0, -1), 0],    # chasing on the axis
	]
	var port := 0
	var starboard := 0
	for u in range(setups.size()):
		var su: Array = setups[u]
		for seed in range(1, 31):
			var m = Match.create(2, "blank", 1)
			m.place(0, su[0], su[1])
			m.place(1, su[2], su[3])
			m.start_turn()
			var plan: Array = _quick(seed * 31 + u * 1009).plan(m, 0)
			var mirror := []
			for id in plan:
				mirror.append(_mirror_id(id))
			var a := "|".join(plan)
			var b := "|".join(mirror)
			if a < b:
				port += 1     # sorts first: the port card comes first
			elif a > b:
				starboard += 1
	var n := port + starboard
	check(n >= 60, "enough asymmetric plans (%d)" % n)
	# Binomial(90, 0.5) lands outside 35%-65% with p < 0.01; the old
	# list-order tie-break gave about 70% port-first here.
	check(port >= n * 0.35 and port <= n * 0.65,
		"port-first %d vs starboard-first %d on mirror positions" % [port, starboard])
	return true


## The refine stage (Hard) returns a legal plan, leaves the match unchanged
## and is deterministic for a seed.
func test_refine_stage() -> bool:
	var m = Match.create(2, "map1", 12)
	check(_advance(m, 3, 12), "advanced")
	var qp := QUICK.duplicate()
	qp.merge({"refine": 3, "refine_samples": 2})
	var before: Dictionary = m.to_dict()
	var a: Array = HeuristicBot.new(qp, 4).plan(m, 0)
	check_eq(m.to_dict(), before, "plan() with refine leaves the match unchanged")
	check(_plan_is_from_hand(m, 0, a), "refined plan from own hand: %s" % str(a))
	check_eq(HeuristicBot.new(qp, 4).plan(m, 0), a, "same seed, same refined plan")
	var hp: Dictionary = HeuristicBot.params_for("hard")
	check(int(hp["refine"]) >= 2 and int(hp["refine_samples"]) > 0, "Hard refines its leaders")
	check_eq(int(HeuristicBot.params_for("normal")["refine"]), 0, "Normal does not")
	return true


## Equal scores are ordered by the bot's rng, never by list order, and the
## same seed gives the same order (determinism).
func test_ties_broken_by_rng() -> bool:
	var scores := [1.0, 2.0, 2.0, 2.0, 2.0, 0.5]
	var firsts := {}
	for seed in range(1, 41):
		var a: Array = HeuristicBot.new(QUICK, seed)._rank(scores)
		check_eq(a, HeuristicBot.new(QUICK, seed)._rank(scores), "same seed, same order")
		check(a[0] in [1, 2, 3, 4] and a[4] == 0 and a[5] == 5, "best first: %s" % str(a))
		firsts[a[0]] = int(firsts.get(a[0], 0)) + 1
		var k: int = HeuristicBot.new(QUICK, seed)._pick_best([3.0, 5.0, 5.0 + 1e-9])
		check(k in [1, 2], "pick_best takes a top score")
	check_eq(firsts.size(), 4, "every tied index comes first for some seed: %s" % str(firsts))
	# Float sums in a different order (port cells before starboard) are a tie.
	var x := 0.1 + 0.2 + 0.3
	var y := 0.3 + 0.2 + 0.1
	var picks := {}
	for seed in range(1, 21):
		picks[HeuristicBot.new(QUICK, seed)._pick_best([x, y])] = true
	check_eq(picks.size(), 2, "near-equal sums are split by rng")
	return true


## Give player i a market card from the market (row or deck), so it is owned
## exactly once.
static func _give(m, i: int, id: String) -> void:
	if id in m.market_row:
		m.market_row.erase(id)
	m.market_deck.erase(id)
	m.players[i].hand.append(id)


## answer() uses no hidden information: both players play Change Orders in
## tick 1 on the blank map; two matches differ only in player 1's answer
## (already given, face down) and in which cards player 1 has face down in
## ticks 2 and 3. Player 0's bot (same seed) must give the same answer.
func test_answer_ignores_opponents_hidden_cards() -> bool:
	var tested := 0
	for seed in range(1, 9):
		var m = Match.create(2, "blank", seed)
		m.place(0, Vector2i(0, 3), 0)
		m.place(1, Vector2i(1, -2), 3)
		_give(m, 0, "change_orders__gp")
		_give(m, 1, "change_orders__gs")
		for id in ["heavy_gun_port__gp", "running_fire__s2"]:
			if id in m.market_deck or id in m.market_row:
				_give(m, 0, id)
		m.start_turn()
		var m2 = m.clone()
		var h1 := []
		for id in m.players[1].hand:
			if id != "change_orders__gs":
				h1.append(id)
		var h0 := []
		for id in m.players[0].hand:
			if id != "change_orders__gp":
				h0.append(id)
		check(h1.size() >= 4 and h0.size() >= 2, "hands big enough")
		for c in [m, m2]:
			check_eq(c.submit_plan(0, ["change_orders__gp", h0[0], h0[1]]), "", "plan p0")
		check_eq(m.submit_plan(1, ["change_orders__gs", h1[0], h1[1]]), "", "plan p1 a")
		check_eq(m2.submit_plan(1, ["change_orders__gs", h1[2], h1[3]]), "", "plan p1 b")
		m.resolve_turn()
		m2.resolve_turn()
		if not (m.is_choosing() and m2.is_choosing()):
			continue
		var c1: Dictionary = m.choice_for(1)
		var c1b: Dictionary = m2.choice_for(1)
		check(not c1.is_empty() and not c1b.is_empty(), "player 1 has a choice")
		check_eq(m.answer_choice(1, {}), "", "p1 declines in m")
		check_eq(m2.answer_choice(1, {"slot": int(c1b["slots"][0]), "card": c1b["cards"][0]}), "",
			"p1 replans in m2")
		var ch: Dictionary = m.choice_for(0)
		var ch2: Dictionary = m2.choice_for(0)
		check_eq(ch, ch2, "same choice for player 0")
		for k in ["easy", "normal", "hard_small"]:
			var a: Dictionary = _make_kind(k, seed).answer(m, ch)
			var b: Dictionary = _make_kind(k, seed).answer(m2, ch2)
			check_eq(a, b, "%s answer independent of player 1's hidden cards and answer" % k)
		tested += 1
	check(tested >= 4, "enough positions tested (%d)" % tested)
	return true


## shop() uses no hidden information: with the market deck reordered (same
## row) the bot buys the same cards from the same rows. A bought slot refills
## from the deck at once, so the cards that can be drawn during this shop (8
## at either end, whichever is the top) stay put and the rest is reversed.
func test_shop_ignores_market_deck_order() -> bool:
	var bought_any := false
	for seed in range(20, 26):
		var m = Match.create(2, "map1", seed)
		if not _advance(m, 3, seed):
			continue
		m.submit_plan(0, ["", "", ""])
		m.submit_plan(1, ["", "", ""])
		m.resolve_turn()
		while m.is_choosing():
			for c in m.pending_choices():
				m.answer_choice(c["player"], {})
			m.resolve_turn()
		if m.is_over() or m.market_deck.size() < 20:
			continue
		var i: int = m.current_shopper()
		for spec in ["normal", "hard", "cheap"]:
			var runs := []
			for rev in [false, true]:
				var c = m.clone()
				c.players[i].coin = 8
				if rev:
					var d: Array = c.market_deck
					var mid: Array = d.slice(8, d.size() - 8)
					mid.reverse()
					c.market_deck = d.slice(0, 8) + mid + d.slice(d.size() - 8)
					check(c.market_deck != m.market_deck, "deck reordered")
				var p: Dictionary = HeuristicBot.params_for("hard" if spec == "hard" else "normal")
				if spec == "cheap":
					p["buy_base"] = 0.0
				var row0: Array = c.market_row.duplicate()
				var h0: int = c.history.size()
				HeuristicBot.new(p, seed).shop(c, i)
				var got := []
				for e in c.history.slice(h0):
					if e["type"] == "buy":
						got.append([row0.find(e["card"]), e["card"]])
				runs.append(got)
			check_eq(runs[1], runs[0], "%s: same buys with the market deck reordered" % spec)
			if not runs[0].is_empty():
				bought_any = true
	check(bought_any, "some test position bought a card")
	return true
