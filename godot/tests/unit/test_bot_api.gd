extends "res://tests/test_case.gd"
## Bots (M3 A1/A2): the bots.gd contract. Bots never change the match, only
## plan cards from their own hand, are deterministic for a seed, never use
## hidden information (only clone_for / public info) and give valid answers.

const Bots = preload("res://scripts/ai/bots.gd")
const HeuristicBot = preload("res://scripts/ai/heuristic_bot.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")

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
					for _ask in range(2):
						var ch: Dictionary = m.choice_for(i)
						if ch.is_empty() or ch["answered"]:
							break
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


## Rules v0.26: every card a player owns is in hand and holdings are public,
## so the only hidden card identity is a Refit scrap (plus face-down plans).
## Two positions that differ only in which card the opponent secretly
## scrapped (the same public holdings) must give the same plan.
func test_plan_ignores_opponents_hidden_cards() -> bool:
	var tested := 0
	for seed in range(30, 40):
		var m = Match.create(2, "map1", seed)
		if not _advance(m, 2, seed):
			continue
		var opp = m.players[1]
		# Make sure the opponent holds a market card, so a scrapped starter
		# and a scrapped market card can be told apart (same change in both).
		var mk := -1
		for a in range(opp.hand.size()):
			if m.db.is_market_card(opp.hand[a]):
				mk = a
		if mk < 0 and not m.market_deck.is_empty():
			opp.hand.append(m.market_deck.pop_back())
			mk = opp.hand.size() - 1
		var sk := -1
		for a in range(opp.hand.size()):
			if not m.db.is_market_card(opp.hand[a]):
				sk = a
		if mk < 0 or sk < 0:
			continue
		# m: the opponent secretly scrapped a starter; m2: a market card.
		var m2 = m.clone()
		var scrap1: String = opp.hand[sk]
		opp.hand.remove_at(sk)
		m.scrapped.append(scrap1)
		m.scrapped_by.append(1)
		var o2 = m2.players[1]
		var scrap2: String = o2.hand[mk]
		o2.hand.remove_at(mk)
		m2.scrapped.append(scrap2)
		m2.scrapped_by.append(1)
		check(scrap1 != scrap2, "different scrapped cards")
		check(m.players[1].hand != m2.players[1].hand, "different real hands")
		check_eq(m.public_holdings(0), m2.public_holdings(0), "same public holdings")
		# m2 is a clone (no history): compare the views without the log
		# (and the config entry read from it).
		var v1: Dictionary = m.player_view(0)
		var v2: Dictionary = m2.player_view(0)
		for key in ["history", "config"]:
			v1.erase(key)
			v2.erase(key)
		check_eq(v1, v2, "same player view")
		for k in ["easy", "normal"]:
			var p1: Array = Bots.make(k, seed).plan(m, 0)
			var p2: Array = Bots.make(k, seed).plan(m2, 0)
			check_eq(p1, p2, "%s plan independent of the opponent's secret scrap" % k)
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
		# turns RandomBot shops (the bot hardly ever wants Refit since rules
		# v0.26), so Spy / Change Orders / Refit cards reach the hands and
		# their choices get asked.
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
					for _ask in range(2):
						var ch: Dictionary = m.choice_for(i)
						if ch.is_empty() or ch["answered"]:
							break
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
		if asked.size() == 3 and int(asked.get("spy", 0)) >= 3:
			break
	for k in ["spy", "replan", "scrap"]:
		check(int(asked.get(k, 0)) > 0, "asked a %s choice" % k)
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


## Rules v0.26: Refit is always declined (a scrapped starter is gone for
## good, no deck to thin), and Boarding Party is worth more when the enemies
## hold market cards to steal (public holdings).
func test_refit_declined_and_boarding_value() -> bool:
	var bot = HeuristicBot.new(HeuristicBot.params_for("normal"), 1)
	var m = Match.create(2, "map1", 6)
	bot._cache_cards(m)
	var ch := {"player": 0, "kind": "scrap", "cards": m.players[0].hand.duplicate()}
	check_eq(bot.answer(m, ch), {}, "Refit scrap declined")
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
