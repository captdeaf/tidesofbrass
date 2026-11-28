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


func _collisions(events: Array) -> Array:
	return events.filter(func(e): return e["type"] == "collision")


## Rules v0.21: three ships entering one hex at the same step all collide.
func test_three_ships_into_one_hex() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i(0, 1), 0)    # drifts N into (0,0)
	m.place(1, Vector2i(-1, 0), 2)   # drifts SE into (0,0)
	m.place(2, Vector2i(1, -1), 4)   # drifts SW into (0,0)
	var events := run_tick(m, ["", "", ""])
	check_eq(m.players[0].pos, Vector2i(0, 1), "p0 back at start")
	check_eq(m.players[1].pos, Vector2i(-1, 0), "p1 back at start")
	check_eq(m.players[2].pos, Vector2i(1, -1), "p2 back at start")
	for p in m.players:
		check_eq(p.hull, 11, "p%d takes 1 damage once" % p.index)
	var cols := _collisions(events)
	check_eq(cols.size(), 1, "one collision event")
	if cols.size() == 1:
		check_eq(cols[0]["players"], [0, 1, 2], "all three in the collision")
		check_eq(cols[0]["cell"], Vector2i.ZERO, "collision hex")
	return true


func test_four_ships_into_one_hex() -> bool:
	var m = Match.create(4, "blank", 7)
	m.place(0, Vector2i(0, 1), 0)
	m.place(1, Vector2i(-1, 0), 2)
	m.place(2, Vector2i(1, -1), 4)
	m.place(3, Vector2i(0, -1), 3)
	var starts := [Vector2i(0, 1), Vector2i(-1, 0), Vector2i(1, -1), Vector2i(0, -1)]
	var events := run_tick(m, ["", "", "", ""])
	for p in m.players:
		check_eq(p.pos, starts[p.index], "p%d back at start" % p.index)
		check_eq(p.hull, 11, "p%d takes 1 damage" % p.index)
	check_eq(_collisions(events).size(), 1, "one collision event")
	return true


## Two separate collisions at the same step stay separate.
func test_two_separate_collisions_same_step() -> bool:
	var m = Match.create(4, "blank", 7)
	m.place(0, Vector2i(0, 0), 0)
	m.place(1, Vector2i(0, -2), 3)
	m.place(2, Vector2i(3, 0), 0)
	m.place(3, Vector2i(3, -2), 3)
	var events := run_tick(m, ["", "", "", ""])
	var cols := _collisions(events)
	check_eq(cols.size(), 2, "two collision events")
	if cols.size() == 2:
		check_eq(cols[0]["players"], [0, 1], "first pair")
		check_eq(cols[1]["players"], [2, 3], "second pair")
	for p in m.players:
		check_eq(p.hull, 11, "p%d 1 damage" % p.index)
	return true


## Ruling A2 (kept): ships that meet mid-path collide even if neither would end there.
func test_ships_meeting_mid_path_collide() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 5)
	run_tick(m, ["full_steam__s3", "full_ahead__s2"])  # both reach (0,-1) at step 1
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 stopped at start")
	check_eq(m.players[1].pos, Vector2i(1, -1), "p1 stopped at start")
	check_eq(m.players[0].hull, 11, "p0 1 damage")
	check_eq(m.players[1].hull, 11, "p1 1 damage")
	return true


## Rules v0.23: a ship stopped by a collision skips the rest of its moves but
## still makes the card's remaining turns, exactly like an island stop.
func test_collision_still_makes_remaining_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	var ev := run_tick(m, ["bear_to_port__gp", "heave_to__hold"])  # F (blocked) then L
	check_eq(m.players[0].pos, Vector2i.ZERO, "stopped at start")
	check_eq(m.players[0].facing, 5, "the port turn after the blocked step is made")
	for e in ev:
		if e["type"] == "move" and e["player"] == 0:
			check_eq(e["facing"], 5, "move event facing")
			check_eq(e["path"], [Vector2i.ZERO], "move event path: no hex entered")
	var m2 = duel(Vector2i.ZERO, 0, Vector2i(5, 0), 0)
	m2.board.terrain[Vector2i(0, -1)] = {"kind": "island", "dir": 0}
	run_tick(m2, ["bear_to_port__gp", "heave_to__hold"])
	check_eq(m2.players[0].facing, 5, "an island stop makes the same port turn")
	return true


func test_collision_keeps_turns_made_before_the_blocked_step() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(-1, 0), 0)
	run_tick(m, ["come_about_port__hp", "heave_to__hold"])  # L then F into the ship
	check_eq(m.players[0].pos, Vector2i.ZERO, "stopped at start")
	check_eq(m.players[0].facing, 5, "turn before the blocked step stands")
	return true


## Ruling A5: two Ramming ships colliding each take the other's 4 plus their own 1.
func test_ram_vs_ram() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -3), 3)
	run_tick(m, ["ramming_speed__s3", "ramming_speed__s3_2"])  # swap at step 2
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stopped after step 1")
	check_eq(m.players[1].pos, Vector2i(0, -2), "p1 stopped after step 1")
	check_eq(m.players[0].hull, 7, "4 from the other ram + 1 self")
	check_eq(m.players[1].hull, 7, "4 from the other ram + 1 self")
	return true


## Ruling A5: a ram in a 3-ship collision deals its ram damage to each other
## ship in the collision; the rammer takes 1.
func test_ram_into_three_ship_collision() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)       # Ramming Speed: (0,-1) at step 1
	m.place(1, Vector2i(1, -2), 4)     # drifts SW into (0,-1)
	m.place(2, Vector2i(-1, -1), 2)    # drifts SE into (0,-1)
	run_tick(m, ["ramming_speed__s3", "", ""])
	check_eq(m.players[0].hull, 11, "rammer takes 1")
	check_eq(m.players[1].hull, 8, "p1 takes the ram's 4 (not 4 + 1)")
	check_eq(m.players[2].hull, 8, "p2 takes the ram's 4")
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer stopped")
	return true


## Ruling A5: Ramming Speed self-damage is 1 per tick in total, even across
## two separate collisions; each ship it hits takes 4.
func test_ram_self_damage_once_per_tick() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)       # Ramming Speed N: (0,-1), (0,-2), (0,-3)
	m.place(1, Vector2i(0, -2), 0)     # holds in the ram's path
	m.place(2, Vector2i(3, -1), 5)     # Full Steam NW: (2,-1), (1,-1), (0,-1)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold", "full_steam__s3"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "rammer stopped before p1")
	check_eq(m.players[2].pos, Vector2i(1, -1), "p2 stopped before the stopped rammer")
	check_eq(m.players[1].hull, 8, "p1 rammed: 4")
	check_eq(m.players[2].hull, 8, "p2 ran into the rammer: 4")
	check_eq(m.players[0].hull, 11, "rammer takes 1 in total")
	return true


## Fix (v0.21): an armed mine is set off by the ship that enters it first,
## not by the lower player index.
func test_mine_hit_by_first_ship_to_enter() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -2), 5)
	m.mines[Vector2i(0, -2)] = {"armed": true, "damage": 3}
	run_tick(m, ["full_ahead__s2", "full_ahead__s2"])  # p1 enters (0,-2) at step 1, p0 at step 2
	check_eq(m.players[1].hull, 9, "p1 entered first and hit the mine")
	check_eq(m.players[0].hull, 12, "p0 sails over the spent mine")
	check(not m.mines.has(Vector2i(0, -2)), "mine gone")
	return true


## Fix (v0.21 review): a ship stopped by a collision never reaches an island
## further along its path, so it takes no island damage for it.
func test_collision_before_island_no_island_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 5)
	m.board.terrain[Vector2i(0, -2)] = {"kind": "island", "dir": 0}
	var events := run_tick(m, ["full_ahead__s2", ""])  # both enter (0,-1) at step 1
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 back on its start hex")
	check_eq(m.players[1].pos, Vector2i(1, -1), "p1 back on its start hex")
	check_eq(m.players[0].hull, 11, "p0 only the collision")
	check_eq(m.players[1].hull, 11, "p1 only the collision")
	check_eq(_collisions(events).size(), 1, "one collision")
	return true


## Same for the board edge.
func test_collision_before_board_edge_no_edge_damage() -> bool:
	var m = duel(Vector2i(0, -6), 0, Vector2i(1, -7), 5)
	run_tick(m, ["full_steam__s3", ""])  # both enter (0,-7) at step 1
	check_eq(m.players[0].pos, Vector2i(0, -6), "p0 back on its start hex")
	check_eq(m.players[1].pos, Vector2i(1, -7), "p1 back on its start hex")
	check_eq(m.players[0].hull, 11, "p0 only the collision")
	check_eq(m.players[1].hull, 11, "p1 only the collision")
	return true


## A ship that did reach the island (and stopped there) still takes the island
## damage when another ship later runs into it.
func test_stopped_by_island_then_rammed_takes_both() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, 2), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "island", "dir": 0}
	run_tick(m, ["full_ahead__s2", "full_ahead__s2"])  # p1 reaches (0,0) at step 2
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 stopped by the island")
	check_eq(m.players[1].pos, Vector2i(0, 1), "p1 stopped behind p0")
	check_eq(m.players[0].hull, 10, "p0 island 1 + collision 1")
	check_eq(m.players[1].hull, 11, "p1 collision 1")
	return true


## Reefs and mines are only applied for hexes actually entered: a collision
## before them leaves the mine in place and deals no reef damage.
func test_collision_before_mine_and_reef_no_terrain_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 5)
	m.mines[Vector2i(0, -2)] = {"armed": true, "damage": 3}
	m.board.terrain[Vector2i(0, -3)] = {"kind": "reef", "dir": 0}
	var events := run_tick(m, ["full_steam__s3", ""])
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 back on its start hex")
	check_eq(m.players[0].hull, 11, "p0 only the collision")
	check(m.mines.has(Vector2i(0, -2)), "mine still there")
	check(not events.any(func(e): return e["type"] == "mine_hit"), "no mine_hit")
	return true
