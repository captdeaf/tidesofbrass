extends "res://tests/test_case.gd"
## Rules v0.25 market: the market discard is reshuffled as soon as the market
## deck is empty, and empty row slots refill at once (after a purchase and at
## clean-up). Full slots are never swept.

const RandomBot = preload("res://scripts/ai/random_bot.gd")


## Take `count` market cards whose action opens no choice out of the market
## deck (so each id still exists once) and put one in each of the first
## `count` players' hands, planned in tick 1. Call right after start_turn().
func _play_market_cards(m, count: int) -> Array:
	var ids := []
	for k in range(m.market_deck.size() - 1, -1, -1):
		if ids.size() == count:
			break
		var id: String = m.market_deck[k]
		if str(m.db.get_card(id)["action"]["type"]) in Match.CHOICE_KINDS:
			continue
		ids.append(id)
	for id in ids:
		m.market_deck.erase(id)
	for i in range(m.players.size()):
		var plan := ["", "", ""]
		if i < ids.size():
			m.players[i].hand.append(ids[i])
			plan[0] = ids[i]
		check_eq(m.submit_plan(i, plan), "", "plan %d" % i)
	return ids


## Resolve the turn (no choices are planned) and give the First Buyer lots of coin.
func _to_market(m) -> int:
	m.resolve_turn()
	check(not m.is_choosing(), "no choices")
	check_eq(m.phase, Match.Phase.MARKET, "market phase")
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 999
	return shopper


func _finish_all(m) -> void:
	for i in m.shopping_order():
		m.finish_shopping(i)


func _events(m, type: String, from: int = 0) -> Array:
	var out := []
	for k in range(from, m.history.size()):
		if m.history[k]["type"] == type:
			out.append(m.history[k])
	return out


## 6 players; each plays a market card, then the First Buyer buys the whole
## market (deck and row) out. Returns the match in the market phase, row empty.
func _six_player_buyout(match_seed: int) -> Dictionary:
	var m = Match.create(6, "blank", match_seed)
	m.start_turn()
	var played := _play_market_cards(m, 6)
	var shopper := _to_market(m)
	for p in m.players:
		check(p.alive, "nobody sank")
	while not m.market_row.is_empty():
		check_eq(m.buy(shopper, 0), "", "buy")
	check(m.market_deck.is_empty(), "deck bought out")
	check(m.market_discard.is_empty(), "nothing in the market discard while shopping")
	return {"m": m, "played": played, "shopper": shopper}


func test_six_player_buyout_refills_at_clean_up_and_buying_resumes() -> bool:
	var r := _six_player_buyout(21)
	var m = r["m"]
	var played: Array = r["played"]
	check_eq(m.market_row.size(), 0, "row reached 0 cards")
	_finish_all(m)
	var h0: int = m.history.size()
	m.end_turn()
	var reshuffles := _events(m, "market_reshuffle", h0)
	check_eq(reshuffles.size(), 1, "one reshuffle at clean-up")
	if reshuffles.size() == 1:
		check_eq(reshuffles[0]["cards"], 6, "the 6 played market cards")
		check_eq(reshuffles[0]["turn"], 1, "turn")
	var refills := _events(m, "market_refill", h0)
	check_eq(refills.size(), 1, "one refill at clean-up")
	if refills.size() == 1:
		check_eq(refills[0]["slots"], [0, 1, 2, 3, 4], "every slot refilled, left to right")
		check_eq(refills[0]["cards"], m.market_row, "event lists the new cards")
		check_eq(refills[0]["turn"], 1, "turn")
	check_eq(m.market_row.size(), 5, "row full again")
	check_eq(m.market_deck.size(), 1, "one played card left in the deck")
	check(m.market_discard.is_empty(), "discard became the deck")
	var all: Array = m.market_row + m.market_deck
	all.sort()
	played.sort()
	check_eq(all, played, "the row and deck are exactly the played cards")
	# Next turn: buying works again.
	m.start_turn()
	for p in m.alive_players():
		m.submit_plan(p.index, ["", "", ""])
	m.resolve_turn()
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 999
	var id: String = m.market_row[0]
	check_eq(m.buy(shopper, 0), "", "buy resumes on turn 2")
	check(m.players[shopper].hand.has(id), "bought card in the hand")
	check_eq(m.market_row.size(), 5, "refilled from the last deck card")
	check(m.market_deck.is_empty(), "deck empty again")
	return true


func test_deck_runs_out_mid_purchase_slot_waits_for_clean_up() -> bool:
	var m = Match.create(2, "blank", 4)
	m.start_turn()
	var played := _play_market_cards(m, 1)
	var shopper := _to_market(m)
	# Buy until the deck is empty, then once more: that slot can't refill.
	while not m.market_deck.is_empty():
		check_eq(m.buy(shopper, 0), "", "buy")
	check_eq(m.market_row.size(), 5, "row still full")
	check_eq(m.buy(shopper, 0), "", "buy with an empty deck and discard")
	check_eq(m.market_row.size(), 4, "slot stays empty during the market")
	check(_events(m, "market_reshuffle").is_empty(), "nothing to reshuffle")
	var row_before: Array = m.market_row.duplicate()
	_finish_all(m)
	var h0: int = m.history.size()
	m.end_turn()
	check_eq(m.market_row.size(), 5, "slot refilled at clean-up")
	check_eq(m.market_row.slice(0, 4), row_before, "the other slots kept their cards")
	check_eq(m.market_row[4], played[0], "from the reshuffled played card")
	check(m.market_deck.is_empty() and m.market_discard.is_empty(), "both empty again")
	var refills := _events(m, "market_refill", h0)
	check_eq(refills.size(), 1, "refill event")
	if refills.size() == 1:
		check_eq(refills[0]["slots"], [4], "only the empty slot")
		check_eq(refills[0]["cards"], [played[0]], "card")
	check_eq(_events(m, "market_reshuffle", h0).size(), 1, "reshuffle event")
	return true


func test_deck_and_discard_empty_slots_stay_empty() -> bool:
	var m = Match.create(2, "blank", 6)
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	var shopper := _to_market(m)
	while not m.market_row.is_empty():
		check_eq(m.buy(shopper, 0), "", "buy")
	check_eq(m.buy_error(shopper, 0), "No card there", "nothing left to buy")
	_finish_all(m)
	var h0: int = m.history.size()
	m.end_turn()
	check(m.market_row.is_empty(), "row stays empty")
	check(_events(m, "market_refill", h0).is_empty(), "no refill event")
	check(_events(m, "market_reshuffle", h0).is_empty(), "no reshuffle event")
	# Another turn runs without trouble.
	m.start_turn()
	m.submit_plan(0, ["", "", ""])
	m.submit_plan(1, ["", "", ""])
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "market phase")
	_finish_all(m)
	m.end_turn()
	check(m.market_row.is_empty(), "still empty")
	check_eq(m.phase, Match.Phase.PLANNING, "game goes on")
	return true


func test_full_unwanted_row_is_not_swept() -> bool:
	var m = Match.create(2, "blank", 8)
	m.start_turn()
	_play_market_cards(m, 2)
	_to_market(m)
	# Deck not empty: clean-up leaves the full row and the discard alone.
	var row_before: Array = m.market_row.duplicate()
	var deck_before: Array = m.market_deck.duplicate()
	_finish_all(m)
	var h0: int = m.history.size()
	m.end_turn()
	check_eq(m.market_row, row_before, "full row kept")
	check_eq(m.market_deck, deck_before, "deck untouched")
	check_eq(m.market_discard.size(), 2, "played cards in the market discard")
	check(_events(m, "market_refill", h0).is_empty(), "no refill")
	check(_events(m, "market_reshuffle", h0).is_empty(), "no reshuffle")
	return true


func test_empty_deck_reshuffles_at_clean_up_even_with_a_full_row() -> bool:
	var m = Match.create(2, "blank", 9)
	m.start_turn()
	var played := _play_market_cards(m, 2)
	var shopper := _to_market(m)
	while not m.market_deck.is_empty():
		check_eq(m.buy(shopper, 0), "", "buy")
	var row_before: Array = m.market_row.duplicate()
	_finish_all(m)
	var h0: int = m.history.size()
	m.end_turn()
	check_eq(m.market_row, row_before, "full row is not swept")
	var deck: Array = m.market_deck.duplicate()
	deck.sort()
	played.sort()
	check_eq(deck, played, "played cards reshuffled into the deck at once")
	check(m.market_discard.is_empty(), "discard empty")
	check_eq(_events(m, "market_reshuffle", h0).size(), 1, "reshuffle logged")
	check(_events(m, "market_refill", h0).is_empty(), "nothing to refill")
	return true


func test_clean_up_refill_is_deterministic() -> bool:
	var runs := []
	for s in [33, 33, 34]:
		var r := _six_player_buyout(s)
		var m = r["m"]
		_finish_all(m)
		m.end_turn()
		runs.append({"row": m.market_row.duplicate(), "deck": m.market_deck.duplicate(),
			"state": m.to_dict()})
	check_eq(runs[0]["row"], runs[1]["row"], "same seed, same row")
	check_eq(runs[0]["deck"], runs[1]["deck"], "same seed, same deck")
	check_eq(runs[0]["state"], runs[1]["state"], "same seed, same state")
	check(runs[0]["row"] + runs[0]["deck"] != runs[2]["row"] + runs[2]["deck"], "another seed differs")
	return true


func test_clone_matches_original_through_clean_up_refill() -> bool:
	var r := _six_player_buyout(40)
	var m = r["m"]
	_finish_all(m)
	var c = m.clone(true)
	m.end_turn()
	c.end_turn()
	check_eq(c.market_row, m.market_row, "row")
	check_eq(c.market_deck, m.market_deck, "deck")
	check_eq(c.history, m.history, "history")
	check_eq(c.rng.state, m.rng.state, "rng")
	return true


func test_player_view_shows_clean_up_refill() -> bool:
	var r := _six_player_buyout(41)
	var m = r["m"]
	_finish_all(m)
	m.end_turn()
	var v: Dictionary = m.player_view(2)
	check_eq(v["market_row"], m.market_row, "row is public")
	check_eq(v["market_deck_size"], 1, "deck count")
	check_eq(v["market_discard"], [], "discard")
	return true


## A 6-player game played only through the checked API, buying as much as
## possible, until clean-up has refilled the row at least once. Returns the
## match, or null if no seed got there.
func _greedy_game_with_clean_up_refill():
	for s in range(1, 30):
		var m = Match.create(6, "map1", s)
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		for _t in range(60):
			if m.is_over():
				break
			m.start_turn()
			# Rules v0.26 (cards stay in hand): play only starters until the
			# market is drained and a slot is empty, then play market cards
			# so they reach the market discard and refill the row at clean-up.
			var drained: bool = m.market_deck.is_empty() and m.market_discard.is_empty() 				and m.market_row.size() < Match.MARKET_ROW_SIZE
			for p in m.alive_players():
				var pool := []
				for id in p.hand:
					if drained == m.db.is_market_card(id):
						pool.append(id)
				var plan := ["", "", ""]
				for k in range(3):
					if pool.is_empty():
						break
					plan[k] = pool.pop_at(rng.randi_range(0, pool.size() - 1))
				m.submit_plan(p.index, plan)
			m.resolve_turn()
			while m.is_choosing():
				for c in m.pending_choices():
					m.answer_choice(c["player"], {})
				m.resolve_turn()
			if m.is_over():
				break
			while m.current_shopper() != -1:
				var i: int = m.current_shopper()
				var bought := true
				while bought:
					bought = false
					for r in range(m.market_row.size()):
						if m.buy(i, r) == "":
							bought = true
							break
				m.finish_shopping(i)
			m.end_turn()
			if not _events(m, "market_refill").is_empty():
				return m
	return null


func test_clean_up_refill_replays_from_the_action_log() -> bool:
	var m = _greedy_game_with_clean_up_refill()
	check(m != null, "some game refilled the row at clean-up")
	if m == null:
		return true
	check(m.replayable, "API only")
	var log = JSON.parse_string(JSON.stringify(m.actions))
	var r: Dictionary = Match.replay(log)
	check_eq(r["error"], "", "replays")
	if r["match"] != null:
		check_eq(JSON.stringify(r["match"].to_dict()), JSON.stringify(m.to_dict()), "identical state")
	return true


func test_v024_logs_are_refused() -> bool:
	var m = Match.create(2, "blank", 3)
	var log: Array = m.actions.duplicate(true)
	log[0]["log_version"] = 1
	var r: Dictionary = Match.replay(log)
	check(r["match"] == null, "log_version 1 (rules v0.24 market) is not replayed")
	check(str(r["error"]).contains("log_version"), "error names the log version")
	return true


## Rules v0.26 (no decks or discards) bumped the log to version 3: a v0.25
## log (log_version 2) is refused, since it would replay differently.
func test_v025_logs_are_refused() -> bool:
	var m = Match.create(2, "blank", 3)
	var log: Array = m.actions.duplicate(true)
	log[0]["log_version"] = 2
	var r: Dictionary = Match.replay(log)
	check(r["match"] == null, "log_version 2 (rules v0.25) is not replayed")
	check(str(r["error"]).contains("log_version"), "error names the log version")
	return true


## Rules v0.27 (Spy and Refit cut, boarders pick clockwise from the victim)
## bumped the log to version 4: a v0.26 log (log_version 3) is refused, since
## its spy / scrap choices and multi-boarder steals would replay differently.
func test_v026_logs_are_refused() -> bool:
	var m = Match.create(2, "blank", 3)
	var log: Array = m.actions.duplicate(true)
	log[0]["log_version"] = 3
	var r: Dictionary = Match.replay(log)
	check(r["match"] == null, "log_version 3 (rules v0.26) is not replayed")
	check(str(r["error"]).contains("log_version"), "error names the log version")
	return true


## Rules v0.28 (hull 12, catch-up at 6 hull, Heavy Broadside 3 damage, Hard to
## Port / Starboard earn 1 coin) bumped the log to version 5: a v0.27 log
## (log_version 4) is refused, since the same inputs would replay into a
## different game.
func test_v027_logs_are_refused() -> bool:
	var m = Match.create(2, "blank", 3)
	var log: Array = m.actions.duplicate(true)
	log[0]["log_version"] = 4
	var r: Dictionary = Match.replay(log)
	check(r["match"] == null, "log_version 4 (rules v0.27) is not replayed")
	check(str(r["error"]).contains("log_version"), "error names the log version")
	return true


## Rules v0.29 (sealed slot-by-slot turns, remove_player, one rng draw per
## Boarding Party boarder) bumped the log to version 6: a v0.28 log
## (log_version 5) is refused, since its steals would replay differently.
func test_v028_logs_are_refused() -> bool:
	var m = Match.create(2, "blank", 3)
	check_eq(Match.LOG_VERSION, 6, "LOG_VERSION is 6")
	check_eq(int(m.actions[0]["log_version"]), 6, "new logs are version 6")
	var log: Array = m.actions.duplicate(true)
	log[0]["log_version"] = 5
	var r: Dictionary = Match.replay(log)
	check(r["match"] == null, "log_version 5 (rules v0.28) is not replayed")
	check(str(r["error"]).contains("log_version"), "error names the log version")
	check(Match.from_actions(JSON.parse_string(JSON.stringify(m.actions))) != null, "a version 6 log replays")
	return true
