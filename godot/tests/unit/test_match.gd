extends "res://tests/test_case.gd"

const RandomBot = preload("res://scripts/ai/random_bot.gd")


func total_cards(m) -> int:
	var n: int = m.market_deck.size() + m.market_row.size() + m.market_discard.size()
	n += m.scrapped.size()  # removed from the game by Refit
	for p in m.players:
		n += p.deck.size() + p.hand.size() + p.discard.size() + p.played.size()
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
	check_eq(p0.played, ["raking_pass_port__gp"], "on the command mat until clean-up")
	check(m.market_discard.is_empty(), "not in the market discard during the market phase")
	check(not p0.hand.has("raking_pass_port__gp"), "left the hand")
	check_eq(p0.coin, 1, "attack earned 1 coin")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check_eq(m.market_discard, ["raking_pass_port__gp"], "market card went to the market discard at clean-up")
	check(not p0.discard.has("raking_pass_port__gp"), "not in the player's discard")
	check(p0.played.is_empty(), "mat cleared")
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
	check(p0.discard.is_empty(), "nothing discarded before clean-up")
	check_eq(p0.played, [card], "on the mat")
	check_eq(p0.hand.size(), 4, "played card left the hand")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check_eq(p0.discard.size(), 5, "played card and hand discarded at clean-up")
	check_eq(p0.discard[0], card, "played cards go first, then the hand")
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
			check_eq(expected, 10 * count + 53, "all cards accounted for at start")
			for _turn in range(40):
				if m.is_over():
					break
				m.start_turn()
				for p in m.alive_players():
					check_eq(m.submit_plan(p.index, RandomBot.plan(m, p.index, bot_rng)), "", "bot plan legal")
				m.resolve_turn()
				while m.is_choosing():
					for c in m.pending_choices():
						check_eq(m.answer_choice(c["player"], random_answer(c, bot_rng)), "", "random answer legal")
					m.resolve_turn()
				if m.is_over():
					break
				while m.current_shopper() != -1:
					RandomBot.shop(m, m.current_shopper(), bot_rng)
				m.end_turn()
				check_eq(total_cards(m), expected, "cards conserved (%d players, seed %d)" % [count, match_seed])
				for p in m.players:
					check(p.hull >= 0 and p.hull <= 8, "hull in range")
	return true


## 3-player blank-map match where player 1 (hull 1) sinks on tick 1 to
## player 0's Heavy Broadside while playing a market card itself.
## Player 2 sits far away so the game goes on.
func _sink_player_one_while_playing_market_card(turn_limit: bool = false):
	var m = Match.create(3, "blank", 7)
	m.use_turn_limit = turn_limit  # match config: set before the first action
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
	check(p1.played.has("heavy_broadside__hold_2"), "on the sunk ship's mat until clean-up")
	for i in m.shopping_order():
		m.finish_shopping(i)
	m.end_turn()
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


## Plays drift-only turns (no shopping) until the game ends or max_turns pass.
## Each turn the ships are put back where they started with the hull they
## started with, so drifting into the board edge never changes the result.
func _drift_turns(m, max_turns: int) -> void:
	var saved := {}
	for p in m.players:
		saved[p.index] = [p.pos, p.facing, p.hull]
	for _i in range(max_turns):
		if m.is_over():
			return
		for p in m.alive_players():
			m.place(p.index, saved[p.index][0], saved[p.index][1])
			p.hull = saved[p.index][2]
		m.start_turn()
		for p in m.alive_players():
			m.submit_plan(p.index, ["", "", ""])
		m.resolve_turn()
		if m.is_over():
			return
		for i in m.shopping_order():
			m.finish_shopping(i)
		for p in m.alive_players():
			p.hull = saved[p.index][2]
		m.end_turn()


func _limit_match(player_count: int):
	var m = Match.create(player_count, "blank", 9)
	m.place(0, Vector2i(-5, 0), 0)
	m.place(1, Vector2i(5, 0), 0)
	if player_count > 2:
		m.place(2, Vector2i(0, 5), 0)
	return m


func test_turn_limit_off_game_continues_past_15() -> bool:
	var m = _limit_match(2)
	check(not m.use_turn_limit, "limit is off by default")
	_drift_turns(m, 20)
	check(not m.is_over(), "game still going")
	check_eq(m.turn, 20, "played 20 turns")
	return true


func test_turn_limit_ends_after_turn_15_most_hull_wins() -> bool:
	var m = _limit_match(2)
	m.use_turn_limit = true
	m.players[0].hull = 5
	_drift_turns(m, 14)
	check(not m.is_over(), "not over after turn 14")
	_drift_turns(m, 1)
	check(m.is_over(), "over after turn 15")
	check_eq(m.turn, 15, "ended on turn 15")
	check_eq(m.winners(), [1], "most hull wins")
	var last: Dictionary = m.history[m.history.size() - 1]
	check_eq(last["type"], "game_over", "game_over recorded in history")
	check_eq(last.get("winners"), [1], "event lists the winner")
	check_eq(last.get("turn_limit"), true, "event marks the turn limit")
	_drift_turns(m, 5)
	check_eq(m.turn, 15, "no turns after the game ends")
	return true


func test_turn_limit_tie_shares_win() -> bool:
	var m = _limit_match(3)
	m.use_turn_limit = true
	m.players[0].hull = 8
	m.players[1].hull = 8
	m.players[2].hull = 5
	_drift_turns(m, 15)
	check(m.is_over(), "over after turn 15")
	check_eq(m.winners(), [0, 1], "tied highest hull share the win")
	return true


func test_turn_limit_sunk_players_never_win() -> bool:
	var m = _limit_match(3)
	m.use_turn_limit = true
	# Player 2 sank earlier with the most hull it ever had; it is out.
	m.players[2].hull = 8
	m.players[2].alive = false
	m.players[0].hull = 4
	m.players[1].hull = 6
	_drift_turns(m, 15)
	check(m.is_over(), "over after turn 15")
	check_eq(m.winners(), [1], "only living Flagships can win")
	return true


func test_sinking_before_limit_is_unaffected() -> bool:
	var m = _sink_player_one_while_playing_market_card(true)
	# Make it a duel: player 2 is already out, so player 1 sinking ends the game.
	m.players[2].alive = false
	check(m.use_turn_limit, "turn limit on")
	m.resolve_turn()
	check(m.is_over(), "game ended by sinking on turn 1")
	check_eq(m.turn, 1, "turn 1")
	check_eq(m.winners(), [0], "last Flagship afloat wins")
	var count := 0
	for e in m.history:
		if e["type"] == "game_over":
			count += 1
			check(not e.has("turn_limit"), "not a turn-limit ending")
	check_eq(count, 1, "exactly one game_over")
	return true


## Rules v0.24: there is no port buoy and no clean-up repair, so the turn-15
## hulls are compared exactly as the turn left them, even for a Flagship
## beside the centre island.
func test_turn_limit_compares_hull_with_no_clean_up_repair() -> bool:
	var m = _limit_match(2)
	m.use_turn_limit = true
	m.board.terrain[Vector2i.ZERO] = {"kind": "island", "dir": 0}
	_drift_turns(m, 14)
	check(not m.is_over(), "not over after turn 14")
	m.start_turn()
	for p in m.alive_players():
		m.submit_plan(p.index, ["", "", ""])
	m.resolve_turn()
	for i in m.shopping_order():
		m.finish_shopping(i)
	m.place(0, Vector2i(0, 1), 0)    # beside the centre, uncontested
	m.place(1, Vector2i(5, 0), 0)
	m.players[0].hull = 5
	m.players[1].hull = 6
	m.end_turn()
	check(m.is_over(), "over after turn 15")
	check_eq(m.players[0].hull, 5, "no clean-up repair")
	check_eq(m.winners(), [1], "most hull wins")
	return true


# ---------------------------------------------------------------- v0.21 clean-up

## Fix 5: played cards stay on the mat until clean-up, so Boarding Party in
## tick 2 can't steal the starter its victim played in tick 1.
func test_boarding_cannot_steal_card_played_this_turn() -> bool:
	var m = Match.create(2, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(-1, -1), 0)
	m.start_turn()
	m.players[0].hand = ["heave_to__hold", "boarding_party__gp", "full_ahead__s2"]
	m.players[1].hand = ["heave_to__hold", "heave_to__hold"]
	m.players[1].discard = []
	check_eq(m.submit_plan(0, ["heave_to__hold", "boarding_party__gp", ""]), "", "p0 plan")
	check_eq(m.submit_plan(1, ["heave_to__hold", "heave_to__hold", ""]), "", "p1 plan")
	var events: Array = m.resolve_turn()
	check(events.any(func(e): return e["type"] == "hit" and e["side"] == "board"), "boarded in tick 2")
	check(not events.any(func(e): return e["type"] == "steal"), "nothing stolen")
	check(m.players[0].discard.is_empty(), "p0 got nothing")
	check_eq(m.players[1].played, ["heave_to__hold", "heave_to__hold"], "p1's cards on its mat")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check_eq(m.players[1].discard, ["heave_to__hold", "heave_to__hold"], "discarded at clean-up")
	check(m.players[1].played.is_empty(), "mat cleared")
	check(m.market_discard.has("boarding_party__gp"), "market card to the market discard at clean-up")
	return true


## A sunk player's played starter leaves the game with the rest of its cards.
func test_sunk_players_played_starter_leaves_game() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(2, -1), 0)
	m.place(2, Vector2i(-5, 5), 0)
	m.start_turn()
	m.players[0].hand.append("heavy_broadside__hold")
	m.players[1].hull = 1
	var starter: String = m.players[1].hand[0]
	check_eq(m.submit_plan(0, ["heavy_broadside__hold", "", ""]), "", "p0 plan")
	check_eq(m.submit_plan(1, [starter, "", ""]), "", "p1 plan")
	m.submit_plan(2, ["", "", ""])
	m.resolve_turn()
	check(not m.players[1].alive, "p1 sank")
	for i in m.shopping_order():
		m.finish_shopping(i)
	m.end_turn()
	check(m.players[1].played.is_empty(), "mat cleared")
	check(m.players[1].discard.has(starter), "starter in the sunk player's (out of game) discard")
	check(not m.market_discard.has(starter), "not in the market")
	return true


func test_to_dict_includes_played_cards() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var card: String = m.players[0].hand[0]
	m.submit_plan(0, [card, "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(m.to_dict()["players"][0]["played"], [card], "played list in the snapshot")
	return true


# ---------------------------------------------------------------- economy

## Three ships drift 3 hexes north. p0 ends alone on trade buoy (0,0); p1 ends
## on trade buoy (5,-2) and p2 ends next to it, so that buoy is contested.
func test_trade_buoy_income_held_vs_contested_and_low_hull() -> bool:
	var m = Match.create(3, "blank", 7)
	m.board.terrain[Vector2i.ZERO] = {"kind": "trade", "dir": 0}
	m.board.terrain[Vector2i(5, -2)] = {"kind": "trade", "dir": 0}
	m.place(0, Vector2i(0, 3), 0)
	m.place(1, Vector2i(5, 1), 0)
	m.place(2, Vector2i(6, 0), 0)
	m.start_turn()
	m.players[0].hull = 5
	m.players[1].hull = 4
	for i in range(3):
		m.submit_plan(i, ["", "", ""])
	m.resolve_turn()
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 on its buoy")
	check_eq(m.players[0].coin, 1, "held buoy +1; hull 5 gets no catch-up")
	check_eq(m.players[1].coin, 1, "contested buoy 0; hull 4 gets catch-up +1")
	check_eq(m.players[2].coin, 0, "contested buoy earns nothing")
	return true


## Rules v0.24: catch-up coin is +1 while the Flagship has 4 hull or less
## (a fixed number, not half of the 8 max hull). Drifting earns nothing else.
func test_catch_up_coin_at_four_hull_or_less() -> bool:
	for c in [[8, 0], [5, 0], [4, 1], [1, 1]]:
		var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
		m.start_turn()
		m.players[0].hull = c[0]
		m.submit_plan(0, ["", "", ""])
		m.submit_plan(1, ["", "", ""])
		m.resolve_turn()
		check_eq(m.players[0].coin, c[1], "hull %d earns %d" % c)
		check_eq(m.players[1].coin, 0, "full hull earns no catch-up")
	return true


func test_unspent_coin_is_lost() -> bool:
	var m = Match.create(2, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(5, 0), 0)
	m.start_turn()
	m.players[0].hand = ["heave_to__hold"]
	m.submit_plan(0, ["heave_to__hold", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(m.players[0].coin, 2, "Heave To earns 2")
	m.finish_shopping(m.shopping_order()[0])
	m.finish_shopping(m.shopping_order()[1])
	m.end_turn()
	check_eq(m.players[0].coin, 0, "coin gone at clean-up")
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(m.players[0].coin, 0, "nothing carried over to the next market")
	return true


# ---------------------------------------------------------------- victory, drawing

## The last two Flagships sink in the same tick through resolve_turn(): shared win.
func test_last_ships_sinking_together_share_the_win() -> bool:
	var m = Match.create(2, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(2, -1), 3)
	m.start_turn()
	m.players[0].hand.append("heavy_broadside__hold")
	m.players[1].hand.append("heavy_broadside__hold_2")
	m.players[0].hull = 3
	m.players[1].hull = 3
	m.submit_plan(0, ["heavy_broadside__hold", "", ""])
	m.submit_plan(1, ["heavy_broadside__hold_2", "", ""])
	var events: Array = m.resolve_turn()
	check(m.is_over(), "game over")
	check_eq(m.winners(), [0, 1], "shared win, sorted")
	var go: Array = events.filter(func(e): return e["type"] == "game_over")
	check_eq(go.size(), 1, "one game_over event")
	if go.size() == 1:
		check_eq(go[0]["winners"], [0, 1], "event winners sorted")
	return true


func test_draw_reshuffles_discard_when_deck_runs_out() -> bool:
	var PlayerState = load("res://scripts/core/player_state.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var p = PlayerState.new()
	p.deck = ["a", "b"]
	p.discard = ["c", "d", "e", "f", "g"]
	p.draw(5, rng)
	check_eq(p.hand.size(), 5, "drew 5")
	check_eq(p.hand[0], "b", "top of the deck first")
	check_eq(p.hand[1], "a", "then the rest of the deck")
	check_eq(p.deck.size(), 2, "2 left of the reshuffled discard")
	check(p.discard.is_empty(), "discard became the deck")
	var all: Array = p.hand + p.deck
	all.sort()
	check_eq(all, ["a", "b", "c", "d", "e", "f", "g"], "no card lost")
	return true



# ---------------------------------------------------------------- v0.24

func test_flagships_start_with_8_hull() -> bool:
	var PlayerState = load("res://scripts/core/player_state.gd")
	check_eq(PlayerState.MAX_HULL, 8, "max hull")
	for count in [2, 3, 4, 5, 6]:
		var m = Match.create(count, "map1", 4)
		for p in m.players:
			check_eq(p.hull, 8, "%d players: p%d starts with 8 hull" % [count, p.index])
	return true


## Rules v0.24: no port buoy. The centre of every preset map is an island, and
## a damaged Flagship holding beside it all turn, uncontested, gets no repair
## and no hull change at clean-up.
func test_no_clean_up_repair_beside_the_map_centre() -> bool:
	for map_name in ["map1", "map2", "map3"]:
		var m = Match.create(2, map_name, 3)
		check_eq(m.board.kind_at(Vector2i.ZERO), "island", "%s: centre is an island" % map_name)
		check(m.board.buoys("port").is_empty(), "%s: no port buoy" % map_name)
		var far := Vector2i(-1, -1)
		for c in m.board.all_cells():
			if Hex.distance(c) == 5 and m.board.kind_at(c) == "":
				far = c
				break
		check_eq(m.board.kind_at(Vector2i(0, 1)), "", "%s: (0,1) is open sea" % map_name)
		m.place(0, Vector2i(0, 1), 0)    # beside the centre
		m.place(1, far, 0)
		m.start_turn()
		var hold := ["heave_to__hold", "heave_to__hold", "heave_to__hold"]
		m.players[0].hand = hold.duplicate()
		m.players[1].hand = hold.duplicate()
		m.players[0].hull = 5
		var before: int = m.history.size()
		check_eq(m.submit_plan(0, hold), "", "%s: p0 plan" % map_name)
		check_eq(m.submit_plan(1, hold), "", "%s: p1 plan" % map_name)
		m.resolve_turn()
		for i in m.shopping_order():
			m.finish_shopping(i)
		m.end_turn()
		check_eq(m.players[0].pos, Vector2i(0, 1), "%s: held beside the centre" % map_name)
		check_eq(m.players[0].hull, 5, "%s: no repair" % map_name)
		check_eq(m.players[1].hull, 8, "%s: no change" % map_name)
		check(not m.history.slice(before).any(func(e): return e["type"] == "repair"),
			"%s: no repair event" % map_name)
	return true
