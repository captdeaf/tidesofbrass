extends "res://tests/test_case.gd"

const RandomBot = preload("res://scripts/ai/random_bot.gd")


func total_cards(m) -> int:
	var n: int = m.market_deck.size() + m.market_row.size() + m.market_discard.size()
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


func test_played_market_card_goes_to_market_discard_and_earns_coin() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var p0 = m.players[0]
	p0.hand.append("raking_pass_port__gp")
	check_eq(m.submit_plan(0, ["raking_pass_port__gp", "", ""]), "", "plan accepted")
	check_eq(m.submit_plan(1, ["", "", ""]), "", "drift plan accepted")
	m.resolve_turn()
	check_eq(m.market_discard, ["raking_pass_port__gp"], "market card went to the market discard")
	check(not p0.discard.has("raking_pass_port__gp"), "not in the player's discard")
	check(not p0.hand.has("raking_pass_port__gp"), "left the hand")
	check_eq(p0.coin, 1, "attack earned 1 coin")
	return true


## Empties the market deck into the market discard, then buys row slot 0.
func _buy_with_empty_market_deck(match_seed: int):
	var m = Match.create(2, "blank", match_seed)
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	m.market_discard = m.market_deck
	m.market_deck = []
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 99
	check_eq(m.buy(shopper, 0), "", "buy succeeds")
	return m


func test_empty_market_deck_reshuffles_market_discard() -> bool:
	var m = Match.create(2, "blank", 5)
	var discard_size: int = m.market_deck.size()  # 40 after dealing the row
	m = _buy_with_empty_market_deck(5)
	check_eq(m.market_row.size(), 5, "row refilled")
	check_eq(m.market_deck.size(), discard_size - 1, "discard became the deck, one card dealt")
	check(m.market_discard.is_empty(), "market discard emptied")
	var found := false
	for e in m.history:
		if e["type"] == "market_reshuffle":
			found = true
			check_eq(e["cards"], discard_size, "event reports reshuffled card count")
	check(found, "market_reshuffle event in history")
	return true


func test_empty_market_deck_and_discard_leaves_slot_empty() -> bool:
	var m = Match.create(2, "blank", 5)
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	m.market_deck = []
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 99
	check_eq(m.buy(shopper, 0), "", "buy succeeds")
	check_eq(m.market_row.size(), 4, "slot stays empty")
	return true


func test_market_reshuffle_is_deterministic() -> bool:
	var a = _buy_with_empty_market_deck(11)
	var b = _buy_with_empty_market_deck(11)
	check_eq(a.market_deck, b.market_deck, "same seed, same reshuffled deck")
	check_eq(a.market_row, b.market_row, "same seed, same row")
	var c = _buy_with_empty_market_deck(12)
	check(a.market_deck != c.market_deck, "different seed, different order")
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


## 3-player blank-map match where player 1 (hull 1) sinks on tick 1 to
## player 0's Heavy Broadside while playing a market card itself.
## Player 2 sits far away so the game goes on.
func _sink_player_one_while_playing_market_card():
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(2, -1), 0)
	m.place(2, Vector2i(-5, 5), 0)
	m.start_turn()
	m.players[0].hand.append("heavy_broadside__hold")
	m.players[1].hand.append("heavy_broadside__hold_2")
	m.players[1].hull = 1
	check_eq(m.submit_plan(0, ["heavy_broadside__hold", "", ""]), "", "p0 plan")
	check_eq(m.submit_plan(1, ["heavy_broadside__hold_2", "", ""]), "", "p1 plan")
	check_eq(m.submit_plan(2, ["", "", ""]), "", "p2 plan")
	return m


func test_market_card_played_in_sinking_tick_goes_to_market_discard() -> bool:
	var m = _sink_player_one_while_playing_market_card()
	m.resolve_turn()
	var p1 = m.players[1]
	check(not p1.alive, "player 1 sank")
	check(not m.is_over(), "game continues with 2 ships")
	check(m.market_discard.has("heavy_broadside__hold_2"), "sinking ship's played market card resolved and went to the market discard")
	check(not p1.hand.has("heavy_broadside__hold_2"), "not left in the sunk player's hand")
	check(not p1.discard.has("heavy_broadside__hold_2"), "not in the sunk player's discard")
	check(m.market_discard.has("heavy_broadside__hold"), "shooter's market card too")
	return true


func test_sunk_players_market_cards_never_return_to_market() -> bool:
	var m = _sink_player_one_while_playing_market_card()
	var p1 = m.players[1]
	# Give player 1 three market cards it "bought" earlier, taken out of the
	# market deck so each id exists exactly once in the game.
	var in_deck: String = m.market_deck.pop_back()
	var in_hand: String = m.market_deck.pop_back()
	var in_discard: String = m.market_deck.pop_back()
	p1.deck.append(in_deck)
	p1.hand.append(in_hand)
	p1.discard.append(in_discard)
	m.resolve_turn()
	check(not p1.alive, "player 1 sank")
	# Force a reshuffle: move the whole market deck to the market discard, then buy.
	m.market_discard.append_array(m.market_deck)
	m.market_deck = []
	var shopper: int = m.current_shopper()
	check(shopper != 1, "sunk player does not shop")
	m.players[shopper].coin = 99
	check_eq(m.buy(shopper, 0), "", "buy succeeds")
	var reshuffled := false
	for e in m.history:
		if e["type"] == "market_reshuffle":
			reshuffled = true
	check(reshuffled, "market discard was reshuffled")
	for id in [in_deck, in_hand, in_discard]:
		check(not m.market_deck.has(id), "%s not in market deck" % id)
		check(not m.market_row.has(id), "%s not in market row" % id)
		check(not m.market_discard.has(id), "%s not in market discard" % id)
	check(p1.deck.has(in_deck), "stays in the sunk player's deck (out of the game)")
	check(p1.hand.has(in_hand), "unplayed card stays in the sunk player's hand")
	check(p1.discard.has(in_discard), "stays in the sunk player's discard")
	# Later turns don't touch the sunk player's cards either.
	m.finish_shopping(0)
	m.finish_shopping(2)
	m.end_turn()
	m.start_turn()
	check(p1.hand.has(in_hand) and p1.deck.has(in_deck), "sunk player draws nothing")
	return true
