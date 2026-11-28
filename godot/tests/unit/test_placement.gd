extends "res://tests/test_case.gd"
## Setup step 3: manual Flagship placement (Match.create(..., manual_placement = true)).


func _manual(player_count: int, map: String = "map1", match_seed: int = 4):
	return Match.create(player_count, map, match_seed, null, true)


## Places every remaining ship on the first legal hex of its edge, facing 0.
func _place_all(m) -> void:
	while m.current_placer() >= 0:
		var i: int = m.current_placer()
		check_eq(m.place_ship(i, m.placement_cells(i)[0], 0), "", "placement accepted")


func test_default_create_still_auto_places() -> bool:
	for count in range(2, 7):
		var m = Match.create(count, "map1", 3)
		check_eq(m.phase, Match.Phase.PLANNING, "auto setup is ready to plan")
		check_eq(m.current_placer(), -1, "nobody places")
		check_eq(m.first_buyer, count - 1, "first buyer = last seat")
		for p in m.players:
			check(p.pos in m.board.home_cells[p.color], "%s on its home edge" % p.color)
			check_eq(Hex.distance(p.pos), m.board.radius - 1, "one row in")
		check(m.history.is_empty(), "auto placement records nothing")
	# Exact positions for a known case (2p: Red west, Blue east, facing the centre).
	var m2 = Match.create(2, "map1", 3)
	check_eq(m2.players[0].pos, Vector2i(-6, 3), "Red auto hex")
	check_eq(m2.players[0].facing, 1, "Red faces centre (NE; ties go to the lower facing)")
	check_eq(m2.players[1].pos, Vector2i(6, -3), "Blue auto hex")
	check_eq(m2.players[1].facing, 4, "Blue faces centre")
	return true


func test_manual_setup_starts_in_placement() -> bool:
	var m = _manual(3)
	check_eq(m.phase, Match.Phase.PLACEMENT, "placement phase")
	check_eq(m.current_placer(), 0, "Red first")
	check_eq(m.placement_cells(0).size(), 9, "Red's whole home edge is legal")
	check_eq(m.placement_cells(2).size(), 9, "a waiting player can preview their edge")
	return true


func test_placement_order_is_clockwise_from_red() -> bool:
	var expected := {
		2: ["Red", "Blue"],
		3: ["Red", "Yellow", "Green"],
		6: ["Red", "Orange", "Yellow", "Blue", "Green", "Purple"],
	}
	for count in expected:
		var m = _manual(count)
		var colors := []
		while m.current_placer() >= 0:
			var i: int = m.current_placer()
			colors.append(m.players[i].color)
			check_eq(m.place_ship(i, m.placement_cells(i)[0], 0), "", "placed")
		check_eq(colors, expected[count], "%d players: placement order" % count)
	# Geometric check: going round the board on screen (y down), the edges of the
	# 6-player order sweep clockwise, i.e. increasing screen angle from Red.
	var m6 = _manual(6)
	var prev := -1.0
	var red_angle := 0.0
	for k in range(6):
		var i: int = m6.placement_order()[k]
		var sum := Vector2.ZERO
		for c in m6.board.home_cells[m6.players[i].color]:
			sum += Hex.to_pixel(c, 1.0)
		var a := sum.angle()
		if k == 0:
			red_angle = a
		var rel := fposmod(a - red_angle, TAU)
		check(rel > prev, "seat %d is clockwise of the previous one" % k)
		prev = rel
	return true


func test_out_of_turn_rejected() -> bool:
	var m = _manual(3)
	var blue_cell: Vector2i = m.placement_cells(1)[0]
	check_eq(m.place_ship(1, blue_cell, 0), "Not your turn to place", "Yellow can't go before Red")
	check_eq(m.place_ship(7, blue_cell, 0), "No such player", "bad index")
	check_eq(m.place_ship(0, m.placement_cells(0)[0], 0), "", "Red places")
	check_eq(m.place_ship(0, Vector2i(-6, 5), 0), "Not your turn to place", "Red can't place twice")
	check_eq(m.placement_cells(0).size(), 0, "no cells for a player who placed")
	check_eq(m.current_placer(), 1, "Yellow next")
	return true


func test_off_edge_rejected() -> bool:
	var m = _manual(2)
	check_eq(m.place_ship(0, Vector2i.ZERO, 0), "Not a hex of your home edge", "centre")
	check_eq(m.place_ship(0, Vector2i(6, -3), 0), "Not a hex of your home edge", "Blue's edge")
	check_eq(m.place_ship(0, Vector2i(-7, 0), 0), "Not a hex of your home edge", "neutral corner")
	check_eq(m.place_ship(0, Vector2i(-9, 3), 0), "Not a hex of your home edge", "off the board")
	check_eq(m.place_ship(0, [1.5, 0], 0), "Bad position", "fractional coordinate")
	check_eq(m.place_ship(0, "(-6, 3)", 0), "Bad position", "not a cell")
	check_eq(m.current_placer(), 0, "still Red's turn")
	check(m.history.is_empty(), "rejected placements are not recorded")
	return true


func test_island_rejected() -> bool:
	var m = _manual(2, "blank")
	var cell := Vector2i(-6, 3)
	m.board.terrain[cell] = {"kind": "island", "dir": 0}
	check(not (cell in m.placement_cells(0)), "island not offered")
	check_eq(m.placement_cells(0).size(), 8, "the rest of the edge is")
	check_eq(m.place_ship(0, cell, 0), "Can't place on an island", "island refused")
	# Other terrain on the home edge is allowed (most permissive reading).
	var reef := Vector2i(-6, 2)
	m.board.terrain[reef] = {"kind": "reef", "dir": 0}
	check(reef in m.placement_cells(0), "reef offered")
	check_eq(m.place_ship(0, reef, 0), "", "reef accepted")
	return true


func test_occupied_rejected() -> bool:
	# Home edges never overlap, so this only happens if a ship was moved by the
	# unchecked place() helper; the guard still has to hold.
	var m = _manual(2)
	check_eq(m.place_ship(0, Vector2i(-6, 3), 0), "", "Red places")
	m.place(0, Vector2i(6, -3), 0)  # scripted: Red's ship now sits on Blue's edge
	check(not (Vector2i(6, -3) in m.placement_cells(1)), "occupied hex not offered")
	check_eq(m.place_ship(1, Vector2i(6, -3), 0), "Hex is occupied", "occupied refused")
	check_eq(m.current_placer(), 1, "still Blue's turn")
	return true


func test_bad_facing_rejected_any_facing_accepted() -> bool:
	var m = _manual(6)
	check_eq(m.place_ship(0, Vector2i(-6, 3), 6), "Facing must be 0 to 5", "6")
	check_eq(m.place_ship(0, Vector2i(-6, 3), -1), "Facing must be 0 to 5", "-1")
	check_eq(m.place_ship(0, Vector2i(-6, 3), 2.5), "Facing must be 0 to 5", "fraction")
	check_eq(m.place_ship(0, Vector2i(-6, 3), "N"), "Facing must be 0 to 5", "string")
	for f in range(6):
		var i: int = m.current_placer()
		check_eq(m.place_ship(i, m.placement_cells(i)[0], f), "", "facing %d accepted" % f)
		check_eq(m.players[i].facing, f, "facing %d kept" % f)
	return true


func test_json_values_accepted() -> bool:
	var m = _manual(2)
	check_eq(m.place_ship(0.0, [-6.0, 3.0], 5.0), "", "floats from JSON")
	check_eq(m.players[0].pos, Vector2i(-6, 3), "pos")
	check_eq(m.players[0].facing, 5, "facing")
	check_eq(m.place_ship(1, [7, -4], 1), "", "int array")
	check_eq(m.players[1].pos, Vector2i(7, -4), "pos")
	return true


func test_turn_flow_refused_until_all_placed() -> bool:
	var m = _manual(3)
	check_eq(m.place_ship(0, m.placement_cells(0)[0], 0), "", "Red places")
	m.start_turn()
	check_eq(m.turn, 0, "start_turn refused")
	check_eq(m.phase, Match.Phase.PLACEMENT, "still placing")
	check_eq(m.players[0].hand, m.db.starter_hand(), "hand is just the 6 starters (rules v0.26)")
	check_eq(m.submit_plan(0, ["", "", ""]), "Flagships are still being placed", "plan refused")
	check_eq(m.resolve_turn(), [], "resolve refused")
	check_eq(m.current_shopper(), -1, "no shopper")
	check_eq(m.buy(0, 0), "Not the market phase", "buy refused")
	check_eq(m.finish_shopping(0), "Not the market phase", "finish refused")
	m.end_turn()
	check_eq(m.phase, Match.Phase.PLACEMENT, "end_turn refused")
	_place_all(m)
	check_eq(m.phase, Match.Phase.PLANNING, "ready to plan")
	check_eq(m.current_placer(), -1, "placement over")
	check_eq(m.place_ship(0, Vector2i(-6, 3), 0), "Not the placement phase", "no more placing")
	m.start_turn()
	check_eq(m.turn, 1, "turn 1 starts")
	check_eq(m.players[0].hand.size(), 6, "no draw: still the 6 starters")
	return true


func test_first_buyer_is_last_placer() -> bool:
	for count in [2, 3, 4, 5, 6]:
		var m = _manual(count)
		m.first_buyer = -1  # make sure place_ship sets it
		_place_all(m)
		var last: int = m.history.back()["player"]
		check_eq(m.first_buyer, last, "%d players: first buyer = last placer" % count)
		check_eq(m.first_buyer, Match.create(count, "map1", 4).first_buyer, "same as auto setup")
	return true


func test_history_records_placements() -> bool:
	var m = _manual(2)
	check_eq(m.place_ship(0, [-6.0, 2.0], 1.0), "", "Red")
	check_eq(m.place_ship(1, Vector2i(7, -3), 4), "", "Blue")
	check_eq(m.history, [
		{"type": "place", "player": 0, "pos": [-6, 2], "facing": 1},
		{"type": "place", "player": 1, "pos": [7, -3], "facing": 4},
	], "placement history")
	check_eq(typeof(m.history[0]["pos"][0]), TYPE_INT, "ints, JSON-safe")
	# Replaying the records (round-tripped through JSON) gives the same setup.
	var r = _manual(2)
	for e in JSON.parse_string(JSON.stringify(m.history)):
		check_eq(r.place_ship(e["player"], e["pos"], e["facing"]), "", "replayed placement")
	for i in range(2):
		check_eq(r.players[i].pos, m.players[i].pos, "replayed pos")
		check_eq(r.players[i].facing, m.players[i].facing, "replayed facing")
	return true


## Plays a few full turns with fixed choices: plan the first 3 hand cards,
## decline every choice, each shopper buys row slot 0 if they can afford it.
func _play(m, turns: int) -> void:
	for _t in range(turns):
		if m.is_over():
			return
		m.start_turn()
		for p in m.alive_players():
			var plan := ["", "", ""]
			for s in range(mini(3, p.hand.size())):
				plan[s] = p.hand[s]
			m.submit_plan(p.index, plan)
		m.resolve_turn()
		while m.is_choosing():
			for c in m.pending_choices():
				m.answer_choice(c["player"], {})
			m.resolve_turn()
		if m.is_over():
			return
		while m.current_shopper() >= 0:
			var i: int = m.current_shopper()
			if not m.market_row.is_empty():
				m.buy(i, 0)
			m.finish_shopping(i)
		m.end_turn()


func test_manual_game_matches_auto_game() -> bool:
	for count in [2, 4]:
		var auto = Match.create(count, "map1", 11)
		var man = Match.create(count, "map1", 11, null, true)
		check_eq(man.rng.state, auto.rng.state, "setup consumed the rng the same way")
		while man.current_placer() >= 0:
			var i: int = man.current_placer()
			check_eq(man.place_ship(i, auto.players[i].pos, auto.players[i].facing), "", "copy auto spot")
		check_eq(man.first_buyer, auto.first_buyer, "first buyer")
		check_eq(man.market_row, auto.market_row, "market row")
		_play(auto, 6)
		_play(man, 6)
		var man_history := []
		for e in man.history:
			if e["type"] != "place":
				man_history.append(e)
		check(not auto.history.is_empty(), "something happened")
		check_eq(man_history, auto.history, "%d players: same events" % count)
		for i in range(count):
			check_eq(man.players[i].to_dict(), auto.players[i].to_dict(), "player %d state" % i)
		check_eq(man.market_deck, auto.market_deck, "market deck")
		check_eq(man.rng.state, auto.rng.state, "rng state")
		check_eq(man.turn, auto.turn, "turn")
	return true
