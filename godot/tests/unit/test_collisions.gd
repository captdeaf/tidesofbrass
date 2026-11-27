extends "res://tests/test_case.gd"


func test_same_hex_both_stop_short() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -4), 3)
	run_tick(m, ["full_ahead__s2", "full_ahead__s2"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stopped short")
	check_eq(m.players[1].pos, Vector2i(0, -3), "p1 stopped short")
	check_eq(m.players[0].hull, 11, "p0 1 damage")
	check_eq(m.players[1].hull, 11, "p1 1 damage")
	return true


func test_passing_through_each_other_collides() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -3), 3)
	var events := run_tick(m, ["full_ahead__s2", "full_ahead__s2"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stopped")
	check_eq(m.players[1].pos, Vector2i(0, -2), "p1 stopped")
	check_eq(events.filter(func(e): return e["type"] == "collision").size(), 1, "one collision event")
	check_eq(m.players[0].hull, 11, "p0 1 damage")
	return true


func test_sailing_into_a_stationary_ship() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	run_tick(m, ["full_ahead__s2", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "mover stays put")
	check_eq(m.players[1].pos, Vector2i(0, -1), "stationary ship unmoved")
	check_eq(m.players[0].hull, 11, "mover 1 damage")
	check_eq(m.players[1].hull, 11, "stationary ship 1 damage")
	return true


func test_following_ship_does_not_collide() -> bool:
	# p1 sails away ahead of p0 at the same speed: no shared hex at any step.
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	run_tick(m, ["full_ahead__s2", "full_ahead__s2"])
	check_eq(m.players[0].pos, Vector2i(0, -2), "p0 moved 2")
	check_eq(m.players[1].pos, Vector2i(0, -3), "p1 moved 2")
	check_eq(m.players[0].hull, 12, "no damage")
	return true
