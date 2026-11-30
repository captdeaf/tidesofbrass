extends "res://tests/test_case.gd"

const STARTERS := ["full_ahead__s2", "bear_to_port__gp", "bear_to_starboard__gs",
	"come_about_port__hp", "come_about_starboard__hs", "heave_to__hold"]
const M1 := "hard_to_port__hp2"
const M2 := "raking_pass_port__gp"
const M3 := "smoke_screen__gp"


func test_broadside_hits_ship_in_arc() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 9, "heavy broadside deals 3")
	return true


## Rules v0.28: Heavy Broadside deals 3 (was 4) to every ship in either arc.
## Shooter at the origin facing N: (-2,1) is in its port arc, (2,-1) in its
## starboard arc. Its cost is 4 (was 3).
func test_heavy_broadside_deals_3_each_side() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(-2, 1), 0)
	m.place(2, Vector2i(2, -1), 0)
	var ev := run_tick(m, ["heavy_broadside__hold", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "holds")
	check_eq(m.players[1].hull, 9, "port target takes 3")
	check_eq(m.players[2].hull, 9, "starboard target takes 3")
	var hits: Array = ev.filter(func(e): return e["type"] == "hit") 		.map(func(e): return [e["target"], e["amount"], e["side"]])
	hits.sort()
	check_eq(hits, [[1, 3, "port"], [2, 3, "starboard"]], "one hit of 3 per side")
	for id in ["heavy_broadside__hold", "heavy_broadside__hold_2"]:
		var c: Dictionary = m.db.get_card(id)
		check_eq(c["action"]["damage"], 3, "%s damage" % id)
		check_eq(c["cost"], 4, "%s cost" % id)
		check_eq(c["coin"], 0, "%s coin" % id)
	return true


func test_broadside_misses_ship_dead_ahead() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 0)
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 12, "bow is a blind spot")
	return true


func test_brace_halves_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	run_tick(m, ["heavy_broadside__hold", "feint__rev"])  # feint reverses to (2,0), still in arc
	check_eq(m.players[1].pos, Vector2i(2, 0), "feint moved back")
	check_eq(m.players[1].hull, 11, "3 halved to 1 (round down)")
	return true


func test_evade_reduces_each_attack_and_expires() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 10, "3 minus 1")
	check(not m.players[1].status.has("evade"), "evade used up")
	return true


func test_crossing_the_t_bow_bonus() -> bool:
	# Shooter ends at (0,-1) facing 5; (2,-3) is in its starboard arc.
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -3), 4)  # target bow points at shooter
	run_tick(m, ["crossing_the_t__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 8, "bow pointing at shooter takes 4")
	var m2 = duel(Vector2i.ZERO, 0, Vector2i(2, -3), 0)
	run_tick(m2, ["crossing_the_t__gp", "heave_to__hold"])
	check_eq(m2.players[1].hull, 10, "otherwise takes 2")
	return true


func test_chain_shot_slows_later_ticks() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	run_tick(m, ["chain_shot__hp", "heave_to__hold"], 0)
	check_eq(m.players[1].hull, 11, "1 damage")
	check(m.players[1].status.get("slowed", false), "target slowed")
	run_tick(m, ["", "full_ahead__s2"], 1)
	check_eq(m.players[1].pos, Vector2i(0, -2), "full ahead became straight 1")
	return true


func test_ramming_speed() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 0)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "rammer stops before the target")
	check_eq(m.players[1].hull, 8, "rammed ship takes 4")
	check_eq(m.players[0].hull, 11, "rammer takes 1")
	return true


## Rules v0.26: Boarding Party deals 1 and takes a random MARKET card from
## the victim's hand into the boarder's hand; starters are never taken.
func test_boarding_party_damages_and_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.players[0].hand = []
	m.players[1].hand = STARTERS + [M1]
	var events := run_tick(m, ["boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 11, "1 damage")
	check_eq(m.players[0].hand, [M1], "the market card is stolen into the boarder's hand")
	check_eq(m.players[1].hand, STARTERS, "victim keeps every starter")
	var st: Array = events.filter(func(e): return e["type"] == "steal")
	check_eq(st, [{"type": "steal", "tick": 0, "player": 0, "from": 1, "card": M1}], "public steal event")
	check(not st[0].has("private_to"), "the stolen card is revealed to everyone")
	return true


## Nothing to steal: a hand of only starters loses nothing (the damage still lands).
func test_boarding_party_steals_nothing_from_starters_only() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.players[0].hand = []
	m.players[1].hand = STARTERS.duplicate()
	var events := run_tick(m, ["boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 11, "1 damage")
	check_eq(m.players[1].hand, STARTERS, "no starter taken")
	check(m.players[0].hand.is_empty(), "boarder got nothing")
	check(not events.any(func(e): return e["type"] == "steal"), "no steal event")
	return true


## The pick is random among the victim's market cards (Match.rng), never a
## starter, and the same seed always picks the same card.
func test_boarding_steal_is_random_market_card_and_deterministic() -> bool:
	var picks := {}
	for sd in range(1, 30):
		var got := []
		for _rep in range(2):
			var m = Match.create(2, "blank", sd)
			m.place(0, Vector2i.ZERO, 0)
			m.place(1, Vector2i(1, -1), 0)
			m.players[0].hand = []
			m.players[1].hand = STARTERS + [M1, M2, M3]
			run_tick(m, ["boarding_party__gp", "heave_to__hold"])
			check_eq(m.players[0].hand.size(), 1, "exactly one card stolen")
			var card: String = m.players[0].hand[0]
			check(card in [M1, M2, M3], "a market card (%s)" % card)
			check_eq(m.players[1].hand.size(), 8, "victim lost one card")
			for id in STARTERS:
				check(id in m.players[1].hand, "starter %s kept" % id)
			got.append(card)
		check_eq(got[0], got[1], "seed %d: same pick" % sd)
		picks[got[0]] = true
	check_eq(picks.size(), 3, "every market card can be picked (%s)" % str(picks.keys()))
	return true


## Cards face down in this or a later slot are on the command mat: they
## can't be stolen, even market cards.
func test_boarding_cannot_steal_planned_cards() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.players[0].hand = []
	m.players[1].hand = STARTERS + [M1, M2]
	m.players[0].plan = ["boarding_party__gp", "", ""]
	m.players[1].plan = ["heave_to__hold", M1, ""]   # M1 face down for tick 2
	TickResolver.resolve_tick(m, 0)
	check_eq(m.players[0].hand, [M2], "only the market card in hand can be taken")
	return true


## Two ships boarding each other: both steals use the hands as they were
## before either card moved.
func test_boarding_parties_steal_simultaneously() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, 0), 0)
	m.players[0].hand = [M1]
	m.players[1].hand = [M2]
	run_tick(m, ["boarding_party__gp", "boarding_party__gs"])  # end (0,-1) and (1,-1): adjacent
	check_eq(m.players[0].hand, [M2], "p0 took p1's card")
	check_eq(m.players[1].hand, [M1], "p1 took p0's card (not its own back)")
	check_eq(m.players[0].hull, 11, "p0 boarded")
	check_eq(m.players[1].hull, 11, "p1 boarded")
	return true


func test_mine_arms_on_the_next_tick() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, 3), 0)
	run_tick(m, ["lay_mines__gp", "full_ahead__s2"], 0)
	check(m.mines.has(Vector2i.ZERO), "mine placed in the hex left behind")
	check_eq(m.players[1].hull, 12, "no damage yet")
	run_tick(m, ["", ""], 1)
	check_eq(m.players[1].pos, Vector2i.ZERO, "drifted onto the mine")
	check_eq(m.players[1].hull, 9, "mine deals 3")
	check(not m.mines.has(Vector2i.ZERO), "mine is used up")
	return true


func test_both_ships_fire_even_if_sinking() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 3)  # facing south: shooter is in its arc too
	m.players[0].hull = 2
	m.players[1].hull = 2
	var events := run_tick(m, ["heavy_broadside__hold", "heavy_broadside__hold_2"])
	check(not m.players[0].alive and not m.players[1].alive, "both sank together")
	check_eq(events.filter(func(e): return e["type"] == "sink").size(), 2, "two sink events")
	return true


## Ruling A3: next to two enemies, Boarding Party damages and steals from both.
func test_boarding_party_hits_every_adjacent_enemy() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)        # Gentle Port -> (0,-1)
	m.place(1, Vector2i(-1, -1), 0)
	m.place(2, Vector2i(1, -2), 0)
	m.players[0].hand = []
	m.players[1].hand = [M1]
	m.players[2].hand = [M2]
	var events := run_tick(m, ["boarding_party__gp", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 11, "p1 boarded")
	check_eq(m.players[2].hull, 11, "p2 boarded")
	check_eq(m.players[0].hand, [M1, M2], "one card from each, victims in seat order")
	check_eq(events.filter(func(e): return e["type"] == "steal").size(), 2, "two steal events")
	return true


## Two boarders, one market card in the victim's hand (rules v0.27): the
## first boarder clockwise after the victim takes it (the v0.26 "it stays"
## exception is gone).
func test_two_boarders_one_card_first_clockwise_gets_it() -> bool:
	# Victim 0, boarders 1 and 2: seat 1 is first clockwise after seat 0.
	var m = _two_boarders(STARTERS + [M1])
	check_eq(m.players[0].hull, 10, "boarded twice")
	check_eq(m.players[0].hand, STARTERS, "the card is taken")
	check_eq(m.players[1].hand, [M1], "seat 1 (first after the victim) gets it")
	check(m.players[2].hand.is_empty(), "seat 2 gets nothing")
	# Victim 1, boarders 0 and 2: clockwise from seat 1 is 2, then 0.
	var r := _board_victim(3, 1, [0, 2], [M1])
	check_eq(r["m"].players[2].hand, [M1], "victim 1: seat 2 picks first")
	check(r["m"].players[0].hand.is_empty(), "victim 1: seat 0 gets nothing")
	# Victim 2, boarders 0 and 1: clockwise from seat 2 wraps to 0, then 1.
	r = _board_victim(3, 2, [1, 0], [M1])
	check_eq(r["m"].players[0].hand, [M1], "victim 2: seat 0 picks first")
	check(r["m"].players[1].hand.is_empty(), "victim 2: seat 1 gets nothing")
	check_eq(r["thieves"], [0], "one steal event")
	return true


## Two boarders, two market cards: each boarder gets a different one.
func test_two_boarders_two_cards_each_get_one() -> bool:
	var seen := {}
	for sd in range(1, 20):
		var m = _two_boarders(STARTERS + [M1, M2], sd)
		check_eq(m.players[0].hand, STARTERS, "both market cards taken, starters kept")
		check_eq(m.players[1].hand.size(), 1, "p1 got one")
		check_eq(m.players[2].hand.size(), 1, "p2 got one")
		check(m.players[1].hand[0] != m.players[2].hand[0], "different cards")
		seen[m.players[1].hand[0]] = true
	check_eq(seen.size(), 2, "either card can go to the first boarder")
	return true


## Two boarders on victim 1 (3 players): the steal events (pick order) go
## seat 2, then seat 0.
func test_two_boarders_pick_clockwise_from_victim() -> bool:
	for sd in range(1, 8):
		var r := _board_victim(3, 1, [0, 2], [M1, M2], sd)
		check_eq(r["thieves"], [2, 0], "seed %d: seat 2 picks before seat 0" % sd)
		check_eq(r["m"].players[0].hand.size(), 1, "seat 0 got one")
		check_eq(r["m"].players[2].hand.size(), 1, "seat 2 got one")
		check(r["m"].players[1].hand.is_empty(), "victim emptied")
	return true


## Two boarders, three market cards: one each, the third stays.
func test_two_boarders_three_cards() -> bool:
	var m = _two_boarders([M1, M2, M3], 4)
	check_eq(m.players[0].hand.size(), 1, "one card left with the victim")
	var got: Array = m.players[1].hand + m.players[2].hand + m.players[0].hand
	got.sort()
	var want := [M1, M2, M3]
	want.sort()
	check_eq(got, want, "no card lost or duplicated")
	check_eq(m.players[1].hand.size(), 1, "p1 got one")
	check_eq(m.players[2].hand.size(), 1, "p2 got one")
	return true


## Three boarders, three market cards: one each, in seat order clockwise
## from the victim (victim 2 of 4: seats 3, 0, 1).
func test_three_boarders_pick_clockwise_from_victim() -> bool:
	for sd in range(1, 8):
		var r := _board_victim(4, 2, [0, 1, 3], [M1, M2, M3], sd)
		check_eq(r["thieves"], [3, 0, 1], "seed %d: picks go 3, 0, 1" % sd)
		var got: Array = []
		for i in [0, 1, 3]:
			check_eq(r["m"].players[i].hand.size(), 1, "seat %d got one" % i)
			got.append_array(r["m"].players[i].hand)
		got.sort()
		var want := [M1, M2, M3]
		want.sort()
		check_eq(got, want, "every card taken once")
		check(r["m"].players[2].hand.is_empty(), "victim emptied")
	# Victim 0: plain seat order 1, 2, 3.
	var r0 := _board_victim(4, 0, [3, 1, 2], [M1, M2, M3])
	check_eq(r0["thieves"], [1, 2, 3], "victim 0: picks go 1, 2, 3")
	return true


## Three boarders, two market cards: the first two boarders clockwise from
## the victim get one each, the last gets nothing (victim 2 of 4: seats 3
## and 0 get cards, seat 1 nothing).
func test_three_boarders_two_cards_last_clockwise_gets_nothing() -> bool:
	for sd in range(1, 10):
		var r := _board_victim(4, 2, [0, 1, 3], [M1, M2], sd)
		var m = r["m"]
		check_eq(r["boarders"], [0, 1, 3], "setup: three boarders")
		check_eq(r["thieves"], [3, 0], "seats 3 then 0 take the cards")
		check_eq(m.players[3].hand.size(), 1, "seat 3 gets a card")
		check_eq(m.players[0].hand.size(), 1, "seat 0 gets a card")
		check(m.players[1].hand.is_empty(), "seat 1 (last clockwise) gets nothing")
		check(m.players[2].hand.is_empty(), "both cards taken")
	# Victim 0 (old and new orders agree): seats 1 and 2 get them, 3 nothing.
	var r0 := _board_victim(4, 0, [1, 2, 3], [M1, M2])
	check_eq(r0["thieves"], [1, 2], "victim 0: seats 1 and 2")
	check(r0["m"].players[3].hand.is_empty(), "victim 0: seat 3 gets nothing")
	return true


func test_boarding_order_helper() -> bool:
	check_eq(TickResolver.boarding_order(6, 4, [1, 5, 3]), [5, 1, 3], "clockwise from seat 4")
	check_eq(TickResolver.boarding_order(3, 0, [2, 1]), [1, 2], "victim 0: seat order")
	check_eq(TickResolver.boarding_order(2, 1, [0]), [0], "one boarder")
	return true


## A sinking boarder still steals (steals happen in the Act step, before
## damage); the card then leaves the game with its hand
## once Match cleans up the tick.
func test_sinking_boarder_still_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)  # both board: (0,-1) and (1,-2)
	m.players[0].hull = 1
	m.players[0].hand = []
	m.players[1].hand = [M1]
	var events := run_tick(m, ["boarding_party__gp", "boarding_party__gs"])
	check(not m.players[0].alive, "boarder sank")
	check(events.any(func(e): return e["type"] == "steal" and e["player"] == 0 and e["card"] == M1),
		"it still stole")
	check(m.players[1].hand.is_empty(), "the victim lost the card")
	return true


## Boarders [p1, p2] next to p0 (same layout as the v0.21 test), victim hand
## `victim_hand`.
func _two_boarders(victim_hand: Array, sd: int = 7):
	var m = Match.create(3, "blank", sd)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, 2), 0)       # Gentle Port -> (0,1)
	m.place(2, Vector2i(0, -2), 3)      # Gentle Starboard -> (0,-1)
	m.players[0].hand = victim_hand.duplicate()
	m.players[1].hand = []
	m.players[2].hand = []
	run_tick(m, ["heave_to__hold", "boarding_party__gp", "boarding_party__gs"])
	return m


## n players; `victim` holds still at (0,0) with hand `victim_hand`; each
## seat in `boarders` (up to 3) sails next to it with Boarding Party and starts
## with an empty hand; everyone else holds far away. Returns {m, boarders
## (sorted sources of board hits on the victim), thieves (steal event players
## from the victim, in event = pick order)}.
func _board_victim(n: int, victim: int, boarders: Array, victim_hand: Array, sd: int = 7) -> Dictionary:
	var spots := [[Vector2i(0, 2), 0, "boarding_party__gp"],    # Gentle Port -> (0,1)
		[Vector2i(0, -2), 3, "boarding_party__gs"],             # Gentle Starboard -> (0,-1)
		[Vector2i(2, 0), 5, "boarding_party__gp"]]              # Gentle Port -> (1,0)
	var far := [Vector2i(-5, 5), Vector2i(5, -5), Vector2i(-5, 0)]
	var m = Match.create(n, "blank", sd)
	var cards := []
	var f := 0
	for i in range(n):
		m.players[i].hand = []
		if i == victim:
			m.place(i, Vector2i.ZERO, 0)
			m.players[i].hand = victim_hand.duplicate()
			cards.append("heave_to__hold")
		elif i in boarders:
			var s: Array = spots[boarders.find(i)]
			m.place(i, s[0], s[1])
			cards.append(s[2])
		else:
			m.place(i, far[f], 0)
			f += 1
			cards.append("heave_to__hold")
	var events := run_tick(m, cards)
	var hit_by: Array = events.filter(func(e): return e["type"] == "hit" and e["side"] == "board" \
		and e["target"] == victim).map(func(e): return e["source"])
	hit_by.sort()
	var thieves: Array = events.filter(func(e): return e["type"] == "steal" and e["from"] == victim) \
		.map(func(e): return e["player"])
	return {"m": m, "boarders": hit_by, "thieves": thieves}


## Ruling A6: Crossing the T's 4 damage goes to a target whose step forward
## would bring it closer to the shooter. The shooter ends at (0,0) facing NW
## (Gentle Port from (0,1)); (0,-1), (0,-2) are on a hex line from it and
## (1,-2) is the middle hex of its starboard arc.
func test_crossing_the_t_bow_points_toward_shooter() -> bool:
	var cases := [
		[Vector2i(0, -1), 3, 4], [Vector2i(0, -1), 2, 2], [Vector2i(0, -1), 4, 2], [Vector2i(0, -1), 0, 2],
		[Vector2i(0, -2), 3, 4], [Vector2i(0, -2), 2, 2], [Vector2i(0, -2), 4, 2],
		[Vector2i(1, -2), 3, 4], [Vector2i(1, -2), 4, 4],
		[Vector2i(1, -2), 2, 2], [Vector2i(1, -2), 5, 2], [Vector2i(1, -2), 0, 2], [Vector2i(1, -2), 1, 2],
	]
	for c in cases:
		var m = duel(Vector2i(0, 1), 0, c[0], c[1])
		run_tick(m, ["crossing_the_t__gp", "heave_to__hold"])
		check_eq(m.players[0].pos, Vector2i.ZERO, "shooter position")
		check_eq(m.players[1].hull, 12 - int(c[2]), "target at %s facing %d takes %d" % [str(c[0]), c[1], c[2]])
	return true


## Ruling A8: a Chain Shot hit reduced to 0 damage still slows.
func test_chain_shot_reduced_to_zero_still_slows() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["chain_shot__hp", "heave_to__hold"])
	check_eq(m.players[1].hull, 12, "1 - 1 = 0 damage")
	check(m.players[1].status.get("slowed", false), "still slowed")
	return true


## Ruling A9: Brace + Evade: each hit is reduced first, then the total halved.
## 3 damage with Evade 1: (3 - 1) / 2 = 1 (halving first would give 0).
func test_brace_and_evade_reduce_then_halve() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["heavy_broadside__hold", "feint__rev"])
	check_eq(m.players[1].pos, Vector2i(2, 0), "still in the arc")
	check_eq(m.players[1].hull, 11, "(3 - 1) / 2 = 1")
	return true


## Shooter ends (0,0) facing NW. Starboard arc holds (1,-1); port arc holds (-1,1).
func _raking(card: String) -> Array:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i(0, 1), 0)
	m.place(1, Vector2i(1, -1), 0)
	m.place(2, Vector2i(-1, 1), 0)
	run_tick(m, [card, "heave_to__hold", "heave_to__hold"])
	return [m.players[1].hull, m.players[2].hull]


func test_raking_pass_fires_one_side_only() -> bool:
	check_eq(_raking("raking_pass_starboard__gp"), [10, 12], "starboard only")
	check_eq(_raking("raking_pass_port__gp"), [12, 10], "port only")
	return true


## Ruling A7: no mine when the ship ends on its start hex.
func test_lay_mines_blocked_ship_drops_nothing() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "island", "dir": 0}
	var events := run_tick(m, ["lay_mines__gp", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "blocked by the island")
	check(m.mines.is_empty(), "no mine")
	check(not events.any(func(e): return e["type"] == "mine_placed"), "no mine_placed event")
	return true


## Ruling A7: a mine may be dropped under another ship; it only hurts a ship
## that enters the hex, so the ship sitting on it is safe while it stays.
func test_lay_mines_under_another_ship() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, 0), 5)
	run_tick(m, ["lay_mines__gp", ""], 0)  # p0 leaves (0,0); p1 drifts NW into it
	check_eq(m.players[1].pos, Vector2i.ZERO, "p1 moved into the hex p0 left")
	check(m.mines.has(Vector2i.ZERO), "mine dropped under p1")
	run_tick(m, ["heave_to__hold", "heave_to__hold"], 1)
	check_eq(m.players[1].hull, 12, "a ship already on the mine is not hurt")
	check(m.mines.has(Vector2i.ZERO), "mine still there")
	return true


## One boarder next to several victims takes one card from each; the cards
## arrive in its hand in victim seat order (p1 boards p0 and p2: p0's first).
func test_boarding_steals_from_several_victims_in_seat_order() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(1, Vector2i.ZERO, 2)         # Gentle Port facing SE -> (1,0)
	m.place(0, Vector2i(1, -1), 0)       # adjacent to (1,0)
	m.place(2, Vector2i(1, 1), 0)        # adjacent to (1,0)
	m.players[0].hand = [M1]
	m.players[1].hand = []
	m.players[2].hand = [M2]
	var events := run_tick(m, ["heave_to__hold", "boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].pos, Vector2i(1, 0), "boarder in position")
	check_eq(m.players[1].hand, [M1, M2], "p0's card, then p2's")
	var steals: Array = events.filter(func(e): return e["type"] == "steal")
	check_eq(steals.map(func(e): return e["from"]), [0, 2], "steal events in the same order")
	return true


# ---------------------------------------------------------------- events (v0.22 engine)

func _of(events: Array, type: String, player: int) -> Array:
	return events.filter(func(e): return e["type"] == type and e.get("player", -1) == player)


## The damage event's hull is never below 0, even when the damage overshoots.
func test_damage_event_hull_never_below_zero() -> bool:
	var m = duel(Vector2i(2, -1), 0, Vector2i.ZERO, 0)
	m.players[0].hull = 1
	var ev := run_tick(m, ["heave_to__hold", "heavy_broadside__hold"])
	var d: Array = _of(ev, "damage", 0)
	check_eq(d.size(), 1, "one damage event")
	check_eq(d[0]["amount"], 3, "the full amount is reported")
	check_eq(d[0]["hull"], 0, "hull clamped at 0")
	check_eq(m.players[0].hull, 0, "stored hull 0")
	check(not m.players[0].alive, "sank")
	check_eq(m.player_view(1)["players"][0]["hull"], 0, "player view shows 0")
	return true


# ---------------------------------------------------------------- v0.24 Gunnery cards

## v0.24: no card repairs any more, so a tick never emits a repair event and a
## damaged ship that holds stays damaged.
func test_no_card_repairs_hull() -> bool:
	var db = load("res://scripts/core/card_db.gd").load_default()
	for id in db.cards:
		check(db.get_card(id)["action"]["type"] != "repair", "%s is not a repair card" % id)
	var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
	m.players[0].hull = 5
	var ev := run_tick(m, ["stand_and_fire_port__hold", "heave_to__hold"])
	check_eq(m.players[0].hull, 5, "hull unchanged")
	check(not ev.any(func(e): return e["type"] == "repair"), "no repair event")
	return true


## Stand and Fire Port holds and fires 3 at the port side only. Shooter at the
## origin facing N: (-2,1) is in its port arc, (2,-1) in its starboard arc.
func test_stand_and_fire_holds_and_fires_one_side() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(-2, 1), 0)
	m.place(2, Vector2i(2, -1), 0)
	var ev := run_tick(m, ["stand_and_fire_port__hold", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "held position")
	check_eq(m.players[0].facing, 0, "held facing")
	check_eq(m.players[1].hull, 9, "port target takes 3")
	check_eq(m.players[2].hull, 12, "starboard ship untouched")
	var hits: Array = ev.filter(func(e): return e["type"] == "hit")
	check_eq(hits, [{"type": "hit", "tick": 0, "source": 0, "target": 1, "amount": 3, "side": "port"}], "one port hit")
	var m2 = Match.create(3, "blank", 7)
	m2.place(0, Vector2i.ZERO, 0)
	m2.place(1, Vector2i(-2, 1), 0)
	m2.place(2, Vector2i(2, -1), 0)
	run_tick(m2, ["stand_and_fire_starboard__hold", "heave_to__hold", "heave_to__hold"])
	check_eq([m2.players[1].hull, m2.players[2].hull], [12, 9], "starboard version hits the other side")
	return true


## Grapeshot (Spin Port) turns 120 degrees to face SW, then fires 1 from both
## sides of its new facing. (0,2) was dead astern and (0,-2) dead ahead before
## the spin (no arc); after it they sit in the port and starboard arcs.
func test_grapeshot_spins_then_fires_both_sides() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, 2), 0)
	m.place(2, Vector2i(0, -2), 0)
	var ev := run_tick(m, ["grapeshot__sp", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "spins in place")
	check_eq(m.players[0].facing, 4, "now facing SW")
	check_eq(m.players[1].hull, 11, "port side hit for 1")
	check_eq(m.players[2].hull, 11, "starboard side hit for 1")
	var sides: Array = ev.filter(func(e): return e["type"] == "hit").map(func(e): return e["side"])
	sides.sort()
	check_eq(sides, ["port", "starboard"], "one hit per side")
	return true


## Every v0.24 Gunnery card: sail its maneuver alone to find the end pose, then
## put a ship two hexes out on each beam of that pose and check that exactly
## the listed sides take the card's damage.
func test_v024_gunnery_cards_fire_from_their_end_pose() -> bool:
	var expect := {
		"opening_salvo_port__hp": [["port"], 2], "opening_salvo_port__hs": [["port"], 2],
		"opening_salvo_starboard__hp": [["starboard"], 2], "opening_salvo_starboard__hs": [["starboard"], 2],
		"running_fire__s2": [["port", "starboard"], 1], "running_fire__s2_2": [["port", "starboard"], 1],
		"stand_and_fire_port__hold": [["port"], 3], "stand_and_fire_starboard__hold": [["starboard"], 3],
		"heavy_gun_port__gp": [["port"], 3], "heavy_gun_starboard__gs": [["starboard"], 3],
		"grapeshot__sp": [["port", "starboard"], 1], "grapeshot__ss": [["port", "starboard"], 1],
	}
	for id in expect:
		var probe = duel(Vector2i.ZERO, 0, Vector2i(6, 0), 0)
		run_tick(probe, [id, "heave_to__hold"])
		var end_pos: Vector2i = probe.players[0].pos
		var end_facing: int = probe.players[0].facing
		var port_cell: Vector2i = end_pos + Hex.dir(end_facing - 1) * 2
		var star_cell: Vector2i = end_pos + Hex.dir(end_facing + 1) * 2
		var m = Match.create(3, "blank", 7)
		m.place(0, Vector2i.ZERO, 0)
		m.place(1, port_cell, 0)
		m.place(2, star_cell, 0)
		run_tick(m, [id, "heave_to__hold", "heave_to__hold"])
		check_eq([m.players[0].pos, m.players[0].facing], [end_pos, end_facing], "%s: same end pose" % id)
		var sides: Array = expect[id][0]
		var dmg: int = expect[id][1]
		check_eq(m.players[1].hull, 12 - dmg if "port" in sides else 12, "%s: port target" % id)
		check_eq(m.players[2].hull, 12 - dmg if "starboard" in sides else 12, "%s: starboard target" % id)
	return true
