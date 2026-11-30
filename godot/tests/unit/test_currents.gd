extends "res://tests/test_case.gd"
## Current pushes (rules v0.21): simultaneous, from positions after movement;
## the pushed-into hex applies terrain; pushes into ships are collisions.
## Hex directions: 0 N (0,-1), 1 NE (1,-1), 2 SE (1,0), 3 S (0,1), 4 SW (-1,1), 5 NW (-1,0).

const FAR := Vector2i(0, 6)


## p0 drifts from (0,0) north onto a SE current at (0,-1), which pushes it to (1,-1).
func _push_setup():
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	return m


func _collisions(events: Array) -> Array:
	return events.filter(func(e): return e["type"] == "collision")


func test_push_onto_armed_mine() -> bool:
	var m = _push_setup()
	m.mines[Vector2i(1, -1)] = {"armed": true, "damage": 3}
	var events := run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, -1), "pushed onto the mine")
	check_eq(m.players[0].hull, 9, "mine deals 3")
	check(not m.mines.has(Vector2i(1, -1)), "mine removed")
	check(events.any(func(e): return e["type"] == "mine_hit" and e["player"] == 0), "mine_hit event")
	return true


func test_push_onto_reef() -> bool:
	var m = _push_setup()
	m.board.terrain[Vector2i(1, -1)] = {"kind": "reef", "dir": 0}
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, -1), "pushed onto the reef")
	check_eq(m.players[0].hull, 11, "reef deals 1")
	return true


func test_push_into_island_stops_with_damage() -> bool:
	var m = _push_setup()
	m.board.terrain[Vector2i(1, -1)] = {"kind": "island", "dir": 0}
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "stays on the current")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	check_eq(m.players[0].hull, 11, "island deals 1")
	return true


func test_push_off_board_edge_stops_with_damage() -> bool:
	var m = duel(Vector2i(0, -6), 0, FAR, 0)
	m.board.terrain[Vector2i(0, -7)] = {"kind": "current", "dir": 0}
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -7), "stays on the edge hex")
	check_eq(m.players[0].hull, 11, "edge deals 1")
	return true


func test_pushed_onto_second_current_stays_there() -> bool:
	var m = _push_setup()
	m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 2}
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, -1), "one push per tick")
	check_eq(m.players[0].hull, 12, "no damage")
	return true


## Ruling A1: a push into a hex where a ship ended its move is a collision.
func test_push_into_ship_is_collision() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	var events := run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "pushed ship stays where it was")
	check_eq(m.players[1].pos, Vector2i(1, -1), "other ship unmoved")
	check_eq(m.players[0].hull, 11, "pushed ship 1 damage")
	check_eq(m.players[1].hull, 11, "other ship 1 damage")
	var cols := _collisions(events)
	check_eq(cols.size(), 1, "one collision event")
	if cols.size() == 1:
		check_eq(cols[0]["players"], [0, 1], "both ships")
		check(cols[0]["push"], "marked as a push collision")
		check_eq(cols[0]["cell"], Vector2i(1, -1), "hex the push went for")
	var mv: Array = events.filter(func(e): return e["type"] == "move" and e["player"] == 0)
	check_eq(mv[0]["path"], [Vector2i.ZERO, Vector2i(0, -1)], "move path has no push hex")
	return true


## Ruling A1: two ships pushed into the same empty hex collide and both stay.
func test_two_pushes_into_one_hex_collide() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # -> (1,-1)
	m.board.terrain[Vector2i(2, -2)] = {"kind": "current", "dir": 4}  # -> (1,-1)
	var events := run_tick(m, ["", ""])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stays")
	check_eq(m.players[1].pos, Vector2i(2, -2), "p1 stays")
	check_eq(m.players[0].hull, 11, "p0 1 damage")
	check_eq(m.players[1].hull, 11, "p1 1 damage")
	check_eq(_collisions(events).size(), 1, "one collision")
	return true


func test_two_pushes_swapping_collide() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, 0), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # -> (1,-1)
	m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 5}  # -> (0,-1)
	run_tick(m, ["", ""])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stays")
	check_eq(m.players[1].pos, Vector2i(1, -1), "p1 stays")
	check_eq(m.players[0].hull, 11, "p0 1 damage")
	check_eq(m.players[1].hull, 11, "p1 1 damage")
	return true


## Fix 3: pushes are simultaneous, so swapping which player is which gives the
## same result. Two ships on a line of SE currents: the rear one is pushed
## into the hex the front one ended in, which is a collision even though the
## front one would be pushed on (pushes start from positions after movement).
func test_pushes_do_not_depend_on_player_order() -> bool:
	var a := Vector2i(0, 0)
	var b := Vector2i(1, 0)
	var results := []
	for swapped in [false, true]:
		var m = duel(b if swapped else a, 0, a if swapped else b, 0)
		m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
		m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 2}
		run_tick(m, ["", ""])
		var from_a = m.players[1 if swapped else 0]
		var from_b = m.players[0 if swapped else 1]
		results.append([from_a.pos, from_a.hull, from_b.pos, from_b.hull])
	check_eq(results[0], results[1], "same result in both player orders")
	check_eq(results[0], [Vector2i(0, -1), 11, Vector2i(1, -1), 11], "collision: both stay, 1 damage each")
	return true


## Pushes don't wait for each other: a ship pushed away from a hex doesn't
## free it for another push, and pushes into hexes nobody ended in succeed.
func test_independent_pushes_all_happen() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(3, 0), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	m.board.terrain[Vector2i(3, -1)] = {"kind": "current", "dir": 4}
	run_tick(m, ["", ""])
	check_eq(m.players[0].pos, Vector2i(1, -1), "p0 pushed SE")
	check_eq(m.players[1].pos, Vector2i(2, 0), "p1 pushed SW")
	check_eq(m.players[0].hull, 12, "no damage")
	check_eq(m.players[1].hull, 12, "no damage")
	return true


## Three ships in a row on SE currents: A is pushed into B's hex, B into C's,
## C into an empty hex. Every push into a ship is a collision and they are all
## one collision, so all three stay and take 1 each (C too: it is in it).
func test_three_ship_push_chain_all_stay() -> bool:
	var m = Match.create(3, "blank", 7)
	var cells := [Vector2i(-1, 0), Vector2i(0, 0), Vector2i(1, 0)]
	for i in range(3):
		m.place(i, cells[i], 0)
		m.board.terrain[cells[i]] = {"kind": "current", "dir": 2}
	var events := run_tick(m, ["heave_to__hold", "heave_to__hold", "heave_to__hold"])
	for i in range(3):
		check_eq(m.players[i].pos, cells[i], "p%d stays" % i)
		check_eq(m.players[i].hull, 11, "p%d 1 damage" % i)
	var cols := _collisions(events)
	check_eq(cols.size(), 1, "one collision")
	if cols.size() == 1:
		check_eq(cols[0]["players"], [0, 1, 2], "all three ships")
	return true


## A push into a hex another ship sailed out of this tick succeeds.
func test_push_into_hex_vacated_during_movement() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # -> (1,-1)
	var events := run_tick(m, ["", ""])  # p1 drifts away to (1,-2)
	check_eq(m.players[1].pos, Vector2i(1, -2), "p1 moved away")
	check_eq(m.players[0].pos, Vector2i(1, -1), "p0 pushed into the vacated hex")
	check_eq(m.players[0].hull, 12, "no damage")
	check_eq(m.players[1].hull, 12, "no damage")
	check_eq(_collisions(events).size(), 0, "no collision")
	return true


## A mine laid this tick is not armed yet: a ship pushed onto it takes no
## damage and the mine stays (now under that ship).
func test_push_onto_mine_laid_this_tick() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # -> (1,-1)
	var events := run_tick(m, ["", "lay_mines__gp"])  # p1 leaves (1,-1), mine drops there
	check_eq(m.players[0].pos, Vector2i(1, -1), "p0 pushed onto the new mine")
	check_eq(m.players[0].hull, 12, "unarmed mine: no damage")
	check(m.mines.has(Vector2i(1, -1)), "mine stays")
	if m.mines.has(Vector2i(1, -1)):
		check(not m.mines[Vector2i(1, -1)]["armed"], "not armed until next tick")
	check(not events.any(func(e): return e["type"] == "mine_hit"), "no mine_hit")
	return true


## p1's push is stopped by an island (it stays, 1 damage) while p0 is pushed
## into p1's hex: p1 ended its move there, so that is a collision (1 each) and
## p0 stays too. p1 takes 2 in total.
func test_island_blocked_ship_hit_by_another_push() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # -> (1,-1)
	m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 1}  # -> (2,-2)
	m.board.terrain[Vector2i(2, -2)] = {"kind": "island", "dir": 0}
	var events := run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 stays")
	check_eq(m.players[1].pos, Vector2i(1, -1), "p1 stays")
	check_eq(m.players[0].hull, 11, "p0 collision 1")
	check_eq(m.players[1].hull, 10, "p1 island 1 + collision 1")
	var cols := _collisions(events)
	check_eq(cols.size(), 1, "one collision")
	if cols.size() == 1:
		check_eq(cols[0]["players"], [0, 1], "both ships")
		check(cols[0]["push"], "push collision")
	return true



## Designer ruling (v0.21): Ramming Speed in a push collision deals its ram
## damage (4) only to a ship directly ahead of the rammer's bow; other ships in
## the push collision take the normal 1. Rammer self-damage is 1 per tick.
## The rammer here sails (0,3) -> (0,0) facing north (bow hex (0,-1)).

## A ship pushed out of the rammer's bow hex into the rammer takes 4.
func test_push_into_rammer_bow_takes_ram_damage() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i(0, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 3}  # -> (0,0)
	var events := run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer where it ended")
	check_eq(m.players[1].pos, Vector2i(0, -1), "pushed ship stays")
	check_eq(m.players[0].hull, 11, "rammer self-damage 1")
	check_eq(m.players[1].hull, 8, "ram damage 4")
	check(_collisions(events).size() == 1 and _collisions(events)[0]["push"], "one push collision")
	return true


## A ship pushed into the rammer from the side takes the normal 1.
func test_push_into_rammer_side_takes_one() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 4}  # -> (0,0)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].hull, 11, "rammer self-damage 1")
	check_eq(m.players[1].hull, 11, "side push: 1")
	return true


## A ship pushed into the rammer's stern takes the normal 1. The rammer
## (-1,0) facing SE is stopped by an island after 1 hex at (0,0); p1 drifts
## from (-1,-1) south into the hex behind it and is pushed SE into its stern.
func test_push_into_rammer_stern_takes_one() -> bool:
	var m = duel(Vector2i(-1, 0), 2, Vector2i(-1, -1), 3)
	m.board.terrain[Vector2i(1, 0)] = {"kind": "island", "dir": 0}
	m.board.terrain[Vector2i(-1, 0)] = {"kind": "current", "dir": 2}  # -> (0,0)
	run_tick(m, ["ramming_speed__s3", ""])
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer stopped by the island")
	check_eq(m.players[1].pos, Vector2i(-1, 0), "pushed ship stays")
	check_eq(m.players[0].hull, 10, "rammer island 1 + self-damage 1")
	check_eq(m.players[1].hull, 11, "stern push: 1")
	return true


## The rammer pushed bow-first into a ship deals 4.
func test_rammer_pushed_bow_first_deals_ram_damage() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i(0, -1), 0)
	m.board.terrain[Vector2i(0, 0)] = {"kind": "current", "dir": 0}  # -> (0,-1)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer stays")
	check_eq(m.players[0].hull, 11, "rammer self-damage 1")
	check_eq(m.players[1].hull, 8, "ram damage 4")
	return true


## The rammer pushed sideways into a ship deals only 1.
func test_rammer_pushed_sideways_deals_one() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i(1, 0), 0)
	m.board.terrain[Vector2i(0, 0)] = {"kind": "current", "dir": 2}  # -> (1,0)
	run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer stays")
	check_eq(m.players[0].hull, 11, "rammer self-damage 1")
	check_eq(m.players[1].hull, 11, "sideways push: 1")
	return true


## Designer ruling: a rammer's self-damage only covers collisions in which it
## deals ram damage. p0 rams p1 at (0,0) (self-damage 1) and stops at (0,1),
## a SE current: pushed sideways into p2 at (1,1), where it deals no ram
## damage, so that is a new collision and it takes the normal 1 too.
func test_rammer_sideways_push_after_ram_takes_normal_one() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i(0, 3), 0)
	m.place(1, Vector2i.ZERO, 0)
	m.place(2, Vector2i(1, 1), 0)
	m.board.terrain[Vector2i(0, 1)] = {"kind": "current", "dir": 2}  # -> (1,1)
	var events := run_tick(m, ["ramming_speed__s3", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, 1), "rammer stopped and not pushed")
	check_eq(m.players[0].hull, 10, "self-damage 1 + sideways push collision 1")
	check_eq(m.players[1].hull, 8, "rammed while moving: 4")
	check_eq(m.players[2].hull, 11, "sideways push: 1")
	check_eq(_collisions(events).size(), 2, "a move collision and a push collision")
	return true


## Self-damage is paid once per tick across collisions where the rammer deals
## ram damage: rammed while moving, then pushed bow-first into another ship.
## p0 (0,3) facing N rams p1 holding at (0,0) and stops at (0,1), a N current:
## pushed bow-first into p1 again (4 more). p0 pays 1 in total.
func test_ram_self_damage_once_across_move_and_push() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i.ZERO, 0)
	m.board.terrain[Vector2i(0, 1)] = {"kind": "current", "dir": 0}  # -> (0,0)
	m.players[1].hull = 8  # rules v0.28: max hull 12; start the target at 8 so 4 + 4 sinks it
	var events := run_tick(m, ["ramming_speed__s3", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, 1), "rammer stopped, push blocked")
	check_eq(m.players[0].hull, 11, "self-damage 1 in total")
	check_eq(m.players[1].hull, 0, "rammed twice: 4 + 4 sinks it")
	check(not m.players[1].alive, "the rammed ship sank")
	check_eq(_collisions(events).size(), 2, "a move collision and a push collision")
	return true


## A rammer that deals no ram damage in a push collision but is rammed in it
## takes the normal 1 plus the ram damage. p0 sails (0,3) -> (0,0) facing N;
## p1 (also Ramming) sails (-3,-1) -> (0,-1) facing SE and is pushed south,
## sideways, out of p0's bow hex into p0: p0 rams p1, p1 does not ram p0.
func test_rammer_rammed_in_push_without_ramming_takes_one_plus_ram() -> bool:
	var m = duel(Vector2i(0, 3), 0, Vector2i(-3, -1), 2)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 3}  # -> (0,0)
	run_tick(m, ["ramming_speed__s3", "ramming_speed__s3"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 where it ended")
	check_eq(m.players[1].pos, Vector2i(0, -1), "p1 pushed ship stays")
	check_eq(m.players[0].hull, 11, "p0 rams: self-damage 1")
	check_eq(m.players[1].hull, 7, "p1 normal 1 + rammed 4")
	return true


func _move_of(events: Array, player: int) -> Dictionary:
	for e in events:
		if e["type"] == "move" and e["player"] == player:
			return e
	return {}


## Engine (v0.22): move events say whether the last hex is a current push.
func test_move_event_pushed_flag() -> bool:
	var m = _push_setup()
	var ev := run_tick(m, ["", "heave_to__hold"])
	check_eq(_move_of(ev, 0)["pushed"], true, "pushed move")
	check_eq(_move_of(ev, 0)["path"], [Vector2i.ZERO, Vector2i(0, -1), Vector2i(1, -1)], "push is the last hex")
	check_eq(_move_of(ev, 1)["pushed"], false, "an ordinary move")
	# A push blocked by an island adds no hex and is not a push.
	var m2 = _push_setup()
	m2.board.terrain[Vector2i(1, -1)] = {"kind": "island", "dir": 0}
	var ev2 := run_tick(m2, ["", "heave_to__hold"])
	check_eq(_move_of(ev2, 0)["pushed"], false, "blocked push")
	# A push blocked by a ship (push collision) is not a push either.
	var m3 = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m3.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	var ev3 := run_tick(m3, ["", "heave_to__hold"])
	check_eq(_move_of(ev3, 0)["pushed"], false, "push collision")
	check_eq(m3.players[0].pos, Vector2i(0, -1), "stayed on the current")
	# Open water: no current anywhere on the path.
	var m4 = duel(Vector2i.ZERO, 0, FAR, 0)
	var ev4 := run_tick(m4, ["full_ahead__s2", "heave_to__hold"])
	check_eq(_move_of(ev4, 0)["pushed"], false, "two forward steps are not a push")
	return true
