extends "res://tests/test_case.gd"


func test_broadside_hits_ship_in_arc() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 8, "heavy broadside deals 4")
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
	check_eq(m.players[1].hull, 10, "4 halved to 2")
	return true


func test_evade_reduces_each_attack_and_expires() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.players[1].status["evade"] = [1]
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"])
	check_eq(m.players[1].hull, 9, "4 minus 1")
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


func test_boarding_party_damages_and_steals() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.players[1].discard = ["bear_to_port__gp"]
	run_tick(m, ["boarding_party__gp", "heave_to__hold"])
	check_eq(m.players[1].hull, 11, "1 damage")
	check(m.players[0].discard.has("bear_to_port__gp"), "card stolen")
	check(m.players[1].discard.is_empty(), "victim lost it")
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


func test_repair_caps_at_max_hull() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
	m.players[0].hull = 11
	run_tick(m, ["damage_control__hold", "heave_to__hold"])
	check_eq(m.players[0].hull, 12, "capped at 12")
	return true


func test_both_ships_fire_even_if_sinking() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 3)  # facing south: shooter is in its arc too
	m.players[0].hull = 2
	m.players[1].hull = 2
	var events := run_tick(m, ["heavy_broadside__hold", "heavy_broadside__hold_2"])
	check(not m.players[0].alive and not m.players[1].alive, "both sank together")
	check_eq(events.filter(func(e): return e["type"] == "sink").size(), 2, "two sink events")
	return true
