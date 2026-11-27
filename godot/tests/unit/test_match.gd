extends "res://tests/test_case.gd"

const RandomBot = preload("res://scripts/ai/random_bot.gd")


func total_cards(m) -> int:
	var n: int = m.market_deck.size() + m.market_row.size() + m.removed.size()
	for p in m.players:
		n += p.deck.size() + p.hand.size() + p.discard.size()
	return n


func test_setup_places_ships_on_home_edges() -> bool:
	for count in range(2, 7):
		var m = Match.create(count, "map1", 3)
		check_eq(m.players.size(), count, "player count")
		for p in m.players:
			check(p.pos in m.board.home_cells[p.color], "%s starts on its home edge" % p.color)
			check_eq(p.deck.size(), 10, "starter deck")
		check_eq(m.market_row.size(), 5, "market row")
	return true


func test_market_card_is_one_use_and_earns_coin() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var p0 = m.players[0]
	p0.hand.append("raking_pass_port__gp")
	check_eq(m.submit_plan(0, ["raking_pass_port__gp", "", ""]), "", "plan accepted")
	check_eq(m.submit_plan(1, ["", "", ""]), "", "drift plan accepted")
	m.resolve_turn()
	check(m.removed.has("raking_pass_port__gp"), "market card left the game")
	check(not p0.discard.has("raking_pass_port__gp"), "not in discard")
	check_eq(p0.coin, 1, "attack earned 1 coin")
	return true


func test_starter_card_goes_to_discard() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var p0 = m.players[0]
	var card: String = p0.hand[0]
	check_eq(m.submit_plan(0, [card, "", ""]), "", "plan accepted")
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check(p0.discard.has(card), "starter card discarded")
	check_eq(p0.hand.size(), 4, "played card left the hand")
	return true


func test_plan_rejects_cards_not_in_hand() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	check(m.submit_plan(0, ["heavy_broadside__hold", "", ""]) != "", "card not in hand is rejected")
	check(m.submit_plan(0, ["", ""]) != "", "wrong slot count is rejected")
	return true


func test_shopping_goes_clockwise_from_first_buyer() -> bool:
	var m = Match.create(3, "blank", 3)
	m.start_turn()
	for i in range(3):
		m.submit_plan(i, ["", "", ""])
	m.resolve_turn()
	check_eq(m.shopping_order(), [2, 0, 1], "last placer shops first")
	check(m.buy(0, 0) != "", "player 0 must wait")
	m.finish_shopping(2)
	check_eq(m.current_shopper(), 0, "then player 0")
	m.end_turn()
	check_eq(m.first_buyer, 0, "first buyer passes clockwise")
	return true


func test_random_games_keep_invariants() -> bool:
	for count in [2, 4, 6]:
		for match_seed in [1, 2, 3]:
			var m = Match.create(count, "map1", match_seed)
			var bot_rng := RandomNumberGenerator.new()
			bot_rng.seed = match_seed * 101
			var expected: int = total_cards(m)
			check_eq(expected, 10 * count + 45, "all cards accounted for at start")
			for _turn in range(40):
				if m.is_over():
					break
				m.start_turn()
				for p in m.alive_players():
					check_eq(m.submit_plan(p.index, RandomBot.plan(m, p.index, bot_rng)), "", "bot plan legal")
				m.resolve_turn()
				if m.is_over():
					break
				while m.current_shopper() != -1:
					RandomBot.shop(m, m.current_shopper(), bot_rng)
				m.end_turn()
				check_eq(total_cards(m), expected, "cards conserved (%d players, seed %d)" % [count, match_seed])
				for p in m.players:
					check(p.hull >= 0 and p.hull <= 12, "hull in range")
	return true
