extends "res://tests/test_case.gd"

const RandomBot = preload("res://scripts/ai/random_bot.gd")


## Every card still in the game (rules v0.26: a player's cards are their
## hand and their command mat; a sunk player's hand has left the game; v0.27:
## nothing else ever removes a card).
func total_cards(m) -> int:
	var n: int = m.market_deck.size() + m.market_row.size() + m.market_discard.size()
	for p in m.players:
		n += p.hand.size() + p.played.size()
	return n


## Pass every shopper and clean up.
func _finish_turn(m) -> void:
	while m.current_shopper() != -1:
		m.finish_shopping(m.current_shopper())
	m.end_turn()


func test_setup_places_ships_on_home_edges() -> bool:
	for count in range(2, 7):
		var m = Match.create(count, "map1", 3)
		check_eq(m.players.size(), count, "player count")
		for p in m.players:
			check(p.pos in m.board.home_cells[p.color], "%s starts on its home edge" % p.color)
			check_eq(p.hand, m.db.starter_hand(), "starts with the 6 starters in hand (rules v0.26)")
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
	check(not p0.hand.has("raking_pass_port__gp"), "not back in the player's hand")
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


## Rules v0.26: the starting hand is the 6 starters, and nothing is drawn.
func test_starting_hand_is_six_starters() -> bool:
	var m = Match.create(2, "blank", 3)
	for p in m.players:
		check_eq(p.hand.size(), 6, "6 cards")
		var ids: Array = p.hand.duplicate()
		ids.sort()
		var want: Array = m.db.starter_ids.duplicate()
		want.sort()
		check_eq(ids, want, "one of each starter")
	m.start_turn()
	check_eq(m.players[0].hand.size(), 6, "start_turn draws nothing")
	return true


func test_played_starter_returns_to_hand() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var p0 = m.players[0]
	var card: String = p0.hand[0]
	check_eq(m.submit_plan(0, [card, "", ""]), "", "plan accepted")
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(p0.played, [card], "on the mat")
	check_eq(p0.hand.size(), 5, "played card left the hand")
	_finish_turn(m)
	check_eq(p0.hand.size(), 6, "back in hand at clean-up")
	check_eq(p0.hand.back(), card, "returned after the unplayed cards")
	check(p0.played.is_empty(), "mat cleared")
	m.start_turn()
	check_eq(m.submit_plan(0, [card, "", ""]), "", "playable again next turn")
	return true


func test_unplayed_cards_stay_in_hand() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	var p0 = m.players[0]
	var before: Array = p0.hand.duplicate()
	var plan := [before[0], before[1], before[2]]
	m.submit_plan(0, plan)
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(p0.hand, before.slice(3), "the 3 unplayed cards stay in hand during the turn")
	_finish_turn(m)
	check_eq(p0.hand, before.slice(3) + plan, "unplayed stay, played starters come back in tick order")
	return true


func test_bought_card_goes_to_hand() -> bool:
	var m = Match.create(2, "blank", 3)
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	var shopper: int = m.current_shopper()
	var p = m.players[shopper]
	p.coin = 99
	var id: String = m.market_row[0]
	check_eq(m.buy(shopper, 0), "", "buy")
	check(p.hand.has(id), "straight into the hand")
	check_eq(p.hand.size(), 7, "7 cards")
	_finish_turn(m)
	check(p.hand.has(id), "still in hand after clean-up")
	m.start_turn()
	check_eq(m.submit_plan(shopper, [id, "", ""]), "", "plannable from the next turn")
	return true


## No hand limit: buying every turn, the hand only grows.
func test_hand_grows_with_no_limit() -> bool:
	var m = Match.create(2, "blank", 3)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	var shopper := 0
	for t in range(6):
		m.start_turn()
		m.submit_plan(0, ["", "", ""])
		m.submit_plan(1, ["", "", ""])
		m.resolve_turn()
		for i in m.shopping_order():
			if i == shopper and not m.market_row.is_empty():
				m.players[i].coin = 99
				check_eq(m.buy(i, 0), "", "buy %d" % t)
				check_eq(m.buy(i, 0), "", "buy again %d" % t)
			m.finish_shopping(i)
		m.end_turn()
		for p in m.players:  # keep both ships afloat and in place
			p.hull = 12
		m.place(0, Vector2i(-4, 2), 0)
		m.place(1, Vector2i(4, -2), 0)
		check_eq(m.players[shopper].hand.size(), 6 + 2 * (t + 1), "turn %d: hand size" % (t + 1))
	check_eq(m.players[0].hand.size(), 18, "18 cards, nothing discarded")
	check_eq(m.player_view(1)["players"][0]["hand_size"], 18, "hand size is public")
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
			check_eq(expected, 6 * count + 48, "all cards accounted for at start")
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
				# Cards only leave the game with a sunk player's hand.
				if m.alive_players().size() == count:
					check_eq(total_cards(m), expected, "cards conserved (%d players, seed %d)" % [count, match_seed])
				else:
					check(total_cards(m) <= expected, "no card created")
				var seen := {}
				for p in m.players:
					for id in p.hand + p.played:
						seen[id] = int(seen.get(id, 0)) + 1
						check(p.alive or p.played.has(id), "a sunk player holds no hand")
				for id in m.market_deck + m.market_row + m.market_discard:
					seen[id] = int(seen.get(id, 0)) + 1
				for id in seen:
					if m.db.is_market_card(id):
						check(int(seen[id]) <= int(m.db.get_card(id)["count"]), "%s never duplicated" % id)
				for p in m.players:
					check(p.hull >= 0 and p.hull <= 12, "hull in range")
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
	check(m.market_discard.has("heavy_broadside__hold"), "shooter's market card too")
	return true


func test_sunk_players_market_cards_never_return_to_market() -> bool:
	var m = _sink_player_one_while_playing_market_card()
	var p1 = m.players[1]
	# Give player 1 two market cards it "bought" earlier, taken out of the
	# market deck so each id exists exactly once in the game.
	var in_hand: String = m.market_deck.pop_back()
	var in_hand_2: String = m.market_deck.pop_back()
	p1.hand.append(in_hand)
	p1.hand.append(in_hand_2)
	m.resolve_turn()
	check(not p1.alive, "player 1 sank")
	check(p1.hand.is_empty(), "rules v0.26: the sunk player's hand left the game at once")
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
	m.finish_shopping(0)
	m.finish_shopping(2)
	m.end_turn()
	for id in [in_hand, in_hand_2]:
		check(not m.market_deck.has(id), "%s not in market deck" % id)
		check(not m.market_row.has(id), "%s not in market row" % id)
		check(not m.market_discard.has(id), "%s not in market discard" % id)
	check(p1.hand.is_empty(), "nothing comes back to the sunk player")
	m.start_turn()
	check(p1.hand.is_empty(), "sunk player gets nothing")
	var h: Dictionary = m.public_holdings(0)[1]
	check(h["known_cards"].is_empty() and h["hand_size"] == 0, "public holdings: nothing")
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

## Played cards stay on the mat until clean-up, so Boarding Party in tick 2
## can't steal the market card its victim played in tick 1 (and never a
## starter).
func test_boarding_cannot_steal_card_played_this_turn() -> bool:
	var m = Match.create(2, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(-1, -1), 0)
	m.start_turn()
	for id in ["boarding_party__gp", "stand_and_fire_starboard__hold"]:
		m.market_row.erase(id)
		m.market_deck.erase(id)
	m.players[0].hand = ["heave_to__hold", "boarding_party__gp", "full_ahead__s2"]
	m.players[1].hand = ["stand_and_fire_starboard__hold", "heave_to__hold"]
	check_eq(m.submit_plan(0, ["heave_to__hold", "boarding_party__gp", ""]), "", "p0 plan")
	check_eq(m.submit_plan(1, ["stand_and_fire_starboard__hold", "heave_to__hold", ""]), "", "p1 plan")
	var events: Array = m.resolve_turn()
	check(events.any(func(e): return e["type"] == "hit" and e["side"] == "board"), "boarded in tick 2")
	check(not events.any(func(e): return e["type"] == "steal"), "nothing stolen")
	check_eq(m.players[0].hand, ["full_ahead__s2"], "p0 got nothing")
	check_eq(m.players[1].played, ["stand_and_fire_starboard__hold", "heave_to__hold"], "p1's cards on its mat")
	_finish_turn(m)
	check_eq(m.players[1].hand, ["heave_to__hold"], "starter back in hand at clean-up")
	check(m.players[1].played.is_empty(), "mat cleared")
	check(m.market_discard.has("boarding_party__gp"), "market cards to the market discard at clean-up")
	check(m.market_discard.has("stand_and_fire_starboard__hold"), "the victim's too")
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
	var starter := "heave_to__hold"  # holds still in p0's arc
	check_eq(m.submit_plan(0, ["heavy_broadside__hold", "", ""]), "", "p0 plan")
	check_eq(m.submit_plan(1, [starter, "", ""]), "", "p1 plan")
	m.submit_plan(2, ["", "", ""])
	m.resolve_turn()
	check(not m.players[1].alive, "p1 sank")
	for i in m.shopping_order():
		m.finish_shopping(i)
	m.end_turn()
	check(m.players[1].played.is_empty(), "mat cleared")
	check(not m.players[1].hand.has(starter), "the played starter left the game")
	check(m.players[1].hand.is_empty(), "so did the rest of the hand")
	check(not m.market_discard.has(starter), "not in the market")
	return true


## Rules v0.26: a sunk player's whole hand leaves the game the moment it
## sinks; its unplayed market cards never return to the market.
func test_sunk_players_hand_leaves_the_game() -> bool:
	var m = _sink_player_one_while_playing_market_card()
	var p1 = m.players[1]
	var extra: String = m.market_deck.pop_back()
	p1.hand.append(extra)
	var size_before: int = total_cards(m)
	var held: int = p1.hand.size() - 1  # minus the card it plays in tick 1
	m.resolve_turn()
	check(not p1.alive, "sank")
	check(p1.hand.is_empty(), "hand gone")
	check_eq(m.player_view(0)["players"][1]["hand_size"], 0, "public hand size 0")
	check_eq(total_cards(m), size_before - held, "exactly the unplayed hand left the game")
	_finish_turn(m)
	check(not m.market_discard.has(extra), "unplayed market card never reaches the market")
	check(m.market_discard.has("heavy_broadside__hold_2"), "the played one does")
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
	m.players[0].hull = 7
	m.players[1].hull = 6
	for i in range(3):
		m.submit_plan(i, ["", "", ""])
	m.resolve_turn()
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 on its buoy")
	check_eq(m.players[0].coin, 1, "held buoy +1; hull 7 gets no catch-up")
	check_eq(m.players[1].coin, 1, "contested buoy 0; hull 6 gets catch-up +1")
	check_eq(m.players[2].coin, 0, "contested buoy earns nothing")
	return true


## Rules v0.28: catch-up coin is +1 while the Flagship has 6 hull or less
## (was 4 in v0.24-v0.27). Exactly 6 earns it, 7 does not. Drifting earns
## nothing else.
func test_catch_up_coin_at_six_hull_or_less() -> bool:
	check_eq(Match.CATCH_UP_HULL, 6, "threshold")
	for c in [[12, 0], [8, 0], [7, 0], [6, 1], [4, 1], [1, 1]]:
		var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
		m.start_turn()
		m.players[0].hull = c[0]
		m.submit_plan(0, ["", "", ""])
		m.submit_plan(1, ["", "", ""])
		m.resolve_turn()
		check_eq(m.players[0].coin, c[1], "hull %d earns %d" % c)
		check_eq(m.players[1].coin, 0, "full hull earns no catch-up")
	return true


## Rules v0.28: Hard to Port and Hard to Starboard earn 1 coin when played
## (were 0). Each ship is at full hull on open sea, so no catch-up or buoy coin.
func test_hard_to_port_and_starboard_earn_one_coin() -> bool:
	for id in ["hard_to_port__hp2", "hard_to_port__hp2_2", "hard_to_starboard__hs2", "hard_to_starboard__hs2_2"]:
		var m = Match.create(2, "blank", 7)
		m.place(0, Vector2i.ZERO, 0)
		m.place(1, Vector2i(5, 0), 0)
		m.start_turn()
		check_eq(m.db.get_card(id)["coin"], 1, "%s prints 1 coin" % id)
		m.market_row.erase(id)
		m.market_deck.erase(id)
		m.players[0].hand.append(id)
		check_eq(m.submit_plan(0, [id, "", ""]), "", "%s plan" % id)
		check_eq(m.submit_plan(1, ["", "", ""]), "", "p1 drifts")
		m.resolve_turn()
		check_eq(m.players[0].hull, 12, "%s: no damage, so no catch-up" % id)
		check_eq(m.players[0].coin, 1, "%s earns 1 coin" % id)
		check_eq(m.players[1].coin, 0, "drifting earns nothing")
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


## Rules v0.26 replays: a whole bot game replays exactly from its action
## log (JSON round trip), and the same seed and inputs give the same game.
func test_replay_is_deterministic_v026() -> bool:
	for sd in [3, 8]:
		var games := []
		for _rep in range(2):
			var m = Match.create(3, "map1", sd)
			var bot_rng := RandomNumberGenerator.new()
			bot_rng.seed = sd * 7
			for _turn in range(12):
				if m.is_over():
					break
				m.start_turn()
				for p in m.alive_players():
					m.submit_plan(p.index, RandomBot.plan(m, p.index, bot_rng))
				m.resolve_turn()
				while m.is_choosing():
					for c in m.pending_choices():
						m.answer_choice(c["player"], random_answer(c, bot_rng))
					m.resolve_turn()
				if m.is_over():
					break
				while m.current_shopper() != -1:
					RandomBot.shop(m, m.current_shopper(), bot_rng)
				m.end_turn()
			games.append(m)
		check_eq(games[0].to_dict(), games[1].to_dict(), "seed %d: same inputs, same game" % sd)
		var log = JSON.parse_string(JSON.stringify(games[0].actions))
		check_eq(int(log[0]["log_version"]), Match.LOG_VERSION, "current log version")
		var r = Match.from_actions(log)
		check(r != null, "replays")
		if r != null:
			check_eq(JSON.stringify(r.to_dict()), JSON.stringify(games[0].to_dict()), "seed %d: replay matches" % sd)
	return true


# ---------------------------------------------------------------- v0.24

## Rules v0.28: max hull 12 (was 8 in v0.24-v0.27).
func test_flagships_start_with_12_hull() -> bool:
	var PlayerState = load("res://scripts/core/player_state.gd")
	check_eq(PlayerState.MAX_HULL, 12, "max hull")
	for count in [2, 3, 4, 5, 6]:
		var m = Match.create(count, "map1", 4)
		for p in m.players:
			check_eq(p.hull, 12, "%d players: p%d starts with 12 hull" % [count, p.index])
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
		check_eq(m.players[1].hull, 12, "%s: no change" % map_name)
		check(not m.history.slice(before).any(func(e): return e["type"] == "repair"),
			"%s: no repair event" % map_name)
	return true
