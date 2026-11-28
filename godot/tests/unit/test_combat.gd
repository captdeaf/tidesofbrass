extends "res://tests/test_case.gd"


func test_broadside_hits_ship_in_arc() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 4, "heavy broadside deals 4")
	return true


func test_broadside_misses_ship_dead_ahead() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 0)
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 8, "bow is a blind spot")
	return true


func test_brace_halves_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	run_tick(m, ["heavy_broadside__hold", "feint__rev"])  # feint reverses to (2,0), still in arc
	check_eq(m.players[1].pos, Vector2i(2, 0), "feint moved back")
	check_eq(m.players[1].hull, 6, "4 halved to 2")
	return true


func test_evade_reduces_each_attack_and_expires() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 5, "4 minus 1")
	check(not m.players[1].status.has("evade"), "evade used up")
	return true


func test_crossing_the_t_bow_bonus() -> bool:
	# Shooter ends at (0,-1) facing 5; (2,-3) is in its starboard arc.
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -3), 4)  # target bow points at shooter
	run_tick(m, ["crossing_the_t__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 4, "bow pointing at shooter takes 4")
	var m2 = duel(Vector2i.ZERO, 0, Vector2i(2, -3), 0)
	run_tick(m2, ["crossing_the_t__gp", "heave_to__hold"])
	check_eq(m2.players[1].hull, 6, "otherwise takes 2")
	return true


func test_chain_shot_slows_later_ticks() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	run_tick(m, ["chain_shot__hp", "heave_to__hold"], 0)
	check_eq(m.players[1].hull, 7, "1 damage")
	check(m.players[1].status.get("slowed", false), "target slowed")
	run_tick(m, ["", "full_ahead__s2"], 1)
	check_eq(m.players[1].pos, Vector2i(0, -2), "full ahead became straight 1")
	return true


func test_ramming_speed() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 0)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "rammer stops before the target")
	check_eq(m.players[1].hull, 4, "rammed ship takes 4")
	check_eq(m.players[0].hull, 7, "rammer takes 1")
	return true


func test_boarding_party_damages_and_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.players[1].discard = ["bear_to_port__gp"]
	run_tick(m, ["boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 7, "1 damage")
	check(m.players[0].discard.has("bear_to_port__gp"), "card stolen")
	check(m.players[1].discard.is_empty(), "victim lost it")
	return true


func test_mine_arms_on_the_next_tick() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, 3), 0)
	run_tick(m, ["lay_mines__gp", "full_ahead__s2"], 0)
	check(m.mines.has(Vector2i.ZERO), "mine placed in the hex left behind")
	check_eq(m.players[1].hull, 8, "no damage yet")
	run_tick(m, ["", ""], 1)
	check_eq(m.players[1].pos, Vector2i.ZERO, "drifted onto the mine")
	check_eq(m.players[1].hull, 5, "mine deals 3")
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


## Fix 4: Boarding Party steals are simultaneous: both top cards are read
## before either moves, so two ships boarding each other swap them.
func test_boarding_parties_steal_simultaneously() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, 0), 0)
	m.players[0].discard = ["full_ahead__s2"]
	m.players[1].discard = ["heave_to__hold"]
	run_tick(m, ["boarding_party__gp", "boarding_party__gs"])  # end (0,-1) and (1,-1): adjacent
	check_eq(m.players[0].discard, ["heave_to__hold"], "p0 took p1's top card")
	check_eq(m.players[1].discard, ["full_ahead__s2"], "p1 took p0's top card")
	check_eq(m.players[0].hull, 7, "p0 boarded")
	check_eq(m.players[1].hull, 7, "p1 boarded")
	return true


## Ruling A3: next to two enemies, Boarding Party damages and steals from both.
func test_boarding_party_hits_every_adjacent_enemy() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)        # Gentle Port -> (0,-1)
	m.place(1, Vector2i(-1, -1), 0)
	m.place(2, Vector2i(1, -2), 0)
	m.players[1].discard = ["heave_to__hold"]
	m.players[2].discard = ["full_ahead__s2"]
	var events := run_tick(m, ["boarding_party__gp", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 7, "p1 boarded")
	check_eq(m.players[2].hull, 7, "p2 boarded")
	check_eq(m.players[0].discard, ["heave_to__hold", "full_ahead__s2"], "one card from each, clockwise from the boarder")
	check_eq(events.filter(func(e): return e["type"] == "steal").size(), 2, "two steal events")
	return true


## Two Boarding Parties stealing from the same ship in one tick: the card stays.
func test_two_boarders_on_one_ship_steal_nothing() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, 2), 0)       # Gentle Port -> (0,1)
	m.place(2, Vector2i(0, -2), 3)      # Gentle Starboard -> (0,-1)
	m.players[0].discard = ["heave_to__hold"]
	run_tick(m, ["heave_to__hold", "boarding_party__gp", "boarding_party__gs"])
	check_eq(m.players[0].hull, 6, "boarded twice")
	check_eq(m.players[0].discard, ["heave_to__hold"], "contested card stays")
	check(m.players[1].discard.is_empty() and m.players[2].discard.is_empty(), "neither boarder gets it")
	return true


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
		check_eq(m.players[1].hull, 8 - int(c[2]), "target at %s facing %d takes %d" % [str(c[0]), c[1], c[2]])
	return true


## Ruling A8: a Chain Shot hit reduced to 0 damage still slows.
func test_chain_shot_reduced_to_zero_still_slows() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["chain_shot__hp", "heave_to__hold"])
	check_eq(m.players[1].hull, 8, "1 - 1 = 0 damage")
	check(m.players[1].status.get("slowed", false), "still slowed")
	return true


## Ruling A9: Brace + Evade: each hit is reduced first, then the total halved.
## 4 damage with Evade 2: (4 - 2) / 2 = 1 (halving first would give 0).
func test_brace_and_evade_reduce_then_halve() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.players[1].status["evade"] = [2]
	run_tick(m, ["heavy_broadside__hold", "feint__rev"])
	check_eq(m.players[1].pos, Vector2i(2, 0), "still in the arc")
	check_eq(m.players[1].hull, 7, "(4 - 2) / 2 = 1")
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
	check_eq(_raking("raking_pass_starboard__gp"), [6, 8], "starboard only")
	check_eq(_raking("raking_pass_port__gp"), [8, 6], "port only")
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
	check_eq(m.players[1].hull, 8, "a ship already on the mine is not hurt")
	check(m.mines.has(Vector2i.ZERO), "mine still there")
	return true


## Designer ruling (v0.21): one boarder stealing from several ships puts the
## cards on its discard in clockwise seat order starting from the boarder, so
## the top card is from the victim furthest clockwise. Boarder p1: clockwise
## is p2, then p0 (wrapping), so p0's card ends on top.
func test_boarding_steals_land_clockwise_from_boarder() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(1, Vector2i.ZERO, 2)         # Gentle Port facing SE -> (1,0)
	m.place(0, Vector2i(1, -1), 0)       # adjacent to (1,0)
	m.place(2, Vector2i(1, 1), 0)        # adjacent to (1,0)
	m.players[0].discard = ["full_ahead__s2"]
	m.players[1].discard = ["bear_to_port__gp"]
	m.players[2].discard = ["heave_to__hold"]
	var events := run_tick(m, ["heave_to__hold", "boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].pos, Vector2i(1, 0), "boarder in position")
	check_eq(m.players[1].discard, ["bear_to_port__gp", "heave_to__hold", "full_ahead__s2"],
		"p2's card first, then p0's on top")
	var steals: Array = events.filter(func(e): return e["type"] == "steal")
	check_eq(steals.map(func(e): return e["from"]), [2, 0], "steal events in the same order")
	return true


## Same layout, boarder p0: clockwise is p1 then p2, so p2's card is on top.
func test_boarding_steals_clockwise_from_first_seat() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 2)         # -> (1,0)
	m.place(1, Vector2i(1, 1), 0)
	m.place(2, Vector2i(1, -1), 0)
	m.players[1].discard = ["full_ahead__s2"]
	m.players[2].discard = ["heave_to__hold"]
	run_tick(m, ["boarding_party__gp", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].discard, ["full_ahead__s2", "heave_to__hold"], "p1's card, then p2's on top")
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
	check_eq(d[0]["amount"], 4, "the full amount is reported")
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
	check_eq(m.players[1].hull, 5, "port target takes 3")
	check_eq(m.players[2].hull, 8, "starboard ship untouched")
	var hits: Array = ev.filter(func(e): return e["type"] == "hit")
	check_eq(hits, [{"type": "hit", "tick": 0, "source": 0, "target": 1, "amount": 3, "side": "port"}], "one port hit")
	var m2 = Match.create(3, "blank", 7)
	m2.place(0, Vector2i.ZERO, 0)
	m2.place(1, Vector2i(-2, 1), 0)
	m2.place(2, Vector2i(2, -1), 0)
	run_tick(m2, ["stand_and_fire_starboard__hold", "heave_to__hold", "heave_to__hold"])
	check_eq([m2.players[1].hull, m2.players[2].hull], [8, 5], "starboard version hits the other side")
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
	check_eq(m.players[1].hull, 7, "port side hit for 1")
	check_eq(m.players[2].hull, 7, "starboard side hit for 1")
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
		check_eq(m.players[1].hull, 8 - dmg if "port" in sides else 8, "%s: port target" % id)
		check_eq(m.players[2].hull, 8 - dmg if "starboard" in sides else 8, "%s: starboard target" % id)
	return true
