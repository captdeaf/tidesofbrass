extends "res://tests/test_case.gd"
## Rules v0.23: turns in a card always take effect. A ship stopped by anything
## (an island, the board edge or a collision) stays in the hex it was in,
## skips the rest of its moves but still makes the card's remaining turns, in
## order. Turning takes no time, so the new facing counts at once for the
## rest of the tick (firing arcs, Crossing the T, Ramming Speed in pushes).
## Island / edge cases are in test_island_turns.gd.


func _move(events: Array, player: int) -> Dictionary:
	for e in events:
		if e["type"] == "move" and e["player"] == player:
			return e
	return {}


func _collisions(events: Array) -> Array:
	return events.filter(func(e): return e["type"] == "collision")


## Two Gentle turns meet in one hex: both collide, stay, then both turn.
func test_gentle_turns_into_each_other_collide_then_turn() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 3)
	# p0 F to (0,-1) then R; p1 (facing S) F to (0,-1) then L.
	var ev := run_tick(m, ["bear_to_starboard__gs", "bear_to_port__gp"])
	check_eq(_collisions(ev).size(), 1, "one collision")
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 stays")
	check_eq(m.players[1].pos, Vector2i(0, -2), "p1 stays")
	check_eq(m.players[0].facing, 1, "p0 turned starboard (NE)")
	check_eq(m.players[1].facing, 2, "p1 turned port (S -> SE)")
	check_eq(_move(ev, 0)["facing"], 1, "p0 move event facing")
	check_eq(_move(ev, 1)["facing"], 2, "p1 move event facing")
	check_eq(m.players[0].hull, 11, "p0 collision 1")
	check_eq(m.players[1].hull, 11, "p1 collision 1")
	return true


## Zigzag (F L F R) stopped by a ship on its first move: stays, turns port
## then starboard, ends facing the way it started, and still evades.
func test_zigzag_collision_on_first_step() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	run_tick(m, ["evasive_zigzag__zz", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "stays")
	check_eq(m.players[0].facing, 0, "port then starboard: original facing")
	check_eq(m.players[0].hull, 11, "collision 1, once")
	return true


## Zigzag stopped on its second move: the final starboard turn is still made
## (before v0.23 it kept the NW facing it had when it was stopped).
func test_zigzag_collision_on_second_step_makes_last_turn() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(-1, -1), 0)
	# F to (0,-1), L to NW, F into p1 at (-1,-1) (stopped), R back to N.
	run_tick(m, ["evasive_zigzag__zz", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "made its first hex")
	check_eq(m.players[0].facing, 0, "final starboard turn made")
	check_eq(m.players[0].hull, 11, "collision 1")
	return true


## A collided ship fires from its new facing: Raking Pass Starboard (F, R)
## bumps a ship ahead, turns to NE, and its starboard arc now covers (0,2),
## which the old north-facing arc did not.
func test_collided_ship_fires_from_its_turned_facing() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, -1), 0)
	m.place(2, Vector2i(0, 2), 0)
	check(Vector2i(0, 2) in Hex.arc_cells(Vector2i.ZERO, 1, "starboard"), "target in the NE starboard arc")
	check(not (Vector2i(0, 2) in Hex.arc_cells(Vector2i.ZERO, 0, "starboard")), "not in the N starboard arc")
	var ev := run_tick(m, ["raking_pass_starboard__gs", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "shooter stopped")
	check_eq(m.players[0].facing, 1, "shooter turned NE")
	check_eq(m.players[2].hull, 10, "target hit for 2")
	var hits := ev.filter(func(e): return e["type"] == "hit" and e["source"] == 0)
	check_eq(hits.size(), 1, "one hit")
	if hits.size() == 1:
		check_eq(hits[0]["target"], 2, "hit the ship in the new arc")
	return true


## Crossing the T reads the target's facing after its turns: the target
## bumps a ship ahead, turns NE, and its bow now points at the shooter.
func test_crossing_the_t_uses_collided_ships_turned_facing() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)        # target: Gentle Starboard into p1
	m.place(1, Vector2i(0, -1), 0)      # holding blocker
	m.place(2, Vector2i(3, -2), 5)      # shooter: F to (2,-2), R to N; port arc holds (0,0)
	check(Hex.bow_points_toward(Vector2i.ZERO, 1, Vector2i(2, -2)), "NE bow points at the shooter")
	check(not Hex.bow_points_toward(Vector2i.ZERO, 0, Vector2i(2, -2)), "N bow does not")
	var ev := run_tick(m, ["bear_to_starboard__gs", "heave_to__hold", "crossing_the_t__gs"])
	check_eq(m.players[0].facing, 1, "target turned after the collision")
	var hits := ev.filter(func(e): return e["type"] == "hit" and e["target"] == 0)
	check_eq(hits.size(), 1, "target hit once")
	if hits.size() == 1:
		check_eq(hits[0]["amount"], 4, "bow bonus damage")
	check_eq(m.players[0].hull, 12 - 1 - 4, "collision 1 + Crossing the T 4")
	return true


## A Ramming ship stopped by a collision still turns, and its new bow is used
## by a current push that tick. No printed Ramming card turns today, so the
## test adds a data-only Ramming card with a Gentle Starboard maneuver.
func test_ramming_ship_stopped_then_turned_rams_with_new_bow() -> bool:
	var m = Match.create(3, "blank", 7)
	var ram: Dictionary = m.db.get_card("ramming_speed__s3").duplicate(true)
	ram["id"] = "test_ram__gs"
	ram["maneuver"] = "GS"
	m.db.cards["test_ram__gs"] = ram
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, -1), 0)
	m.place(2, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 1}  # pushes NE into p2
	# p0 rams p1 (stopped), turns NE, then is pushed bow-first into p2.
	var ev := run_tick(m, ["test_ram__gs", "heave_to__hold", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "rammer stays (push blocked by p2)")
	check_eq(m.players[0].facing, 1, "rammer turned NE after the collision")
	check_eq(m.players[1].hull, 8, "p1 rammed for 4 during movement")
	check_eq(m.players[2].hull, 8, "p2 rammed for 4: dead ahead of the new bow")
	check_eq(m.players[0].hull, 11, "rammer self-damage 1, once per tick")
	check_eq(_collisions(ev).size(), 2, "movement collision + push collision")
	return true


## Three ships meet in one hex: all collide once, stay, then make their turns.
func test_three_ship_collision_with_turns() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i(0, 1), 0)    # Gentle Starboard: N into (0,0), then R
	m.place(1, Vector2i(-1, 0), 2)   # Gentle Port: SE into (0,0), then L
	m.place(2, Vector2i(1, -1), 4)   # drift SW into (0,0), no turns
	var ev := run_tick(m, ["bear_to_starboard__gs", "bear_to_port__gp", ""])
	var cols := _collisions(ev)
	check_eq(cols.size(), 1, "one collision")
	if cols.size() == 1:
		check_eq(cols[0]["players"], [0, 1, 2], "all three")
	check_eq(m.players[0].pos, Vector2i(0, 1), "p0 stays")
	check_eq(m.players[1].pos, Vector2i(-1, 0), "p1 stays")
	check_eq(m.players[2].pos, Vector2i(1, -1), "p2 stays")
	check_eq(m.players[0].facing, 1, "p0 turned starboard")
	check_eq(m.players[1].facing, 1, "p1 turned port (SE -> NE)")
	check_eq(m.players[2].facing, 4, "p2 keeps its facing")
	for p in m.players:
		check_eq(p.hull, 11, "p%d 1 damage" % p.index)
	return true


## Turns already made stand when another ship runs into the stopped ship at
## a later step (turning takes no time).
func test_collided_and_turned_ship_hit_again_keeps_facing() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)       # Gentle Starboard into p1, then R
	m.place(1, Vector2i(0, -1), 0)     # holds
	m.place(2, Vector2i(0, 2), 0)      # Full Ahead: (0,1), then into p0 at step 2
	var ev := run_tick(m, ["bear_to_starboard__gs", "heave_to__hold", "full_ahead__s2"])
	check_eq(_collisions(ev).size(), 2, "two collisions")
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 stays")
	check_eq(m.players[0].facing, 1, "p0 keeps its starboard turn")
	check_eq(m.players[0].hull, 10, "p0 two collisions")
	check_eq(m.players[2].pos, Vector2i(0, 1), "p2 stopped behind p0")
	return true


## Head of Steam: after a collision stop the extra hex is lost, but the
## card's turns are still made.
func test_head_of_steam_lost_after_collision_but_turns_made() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	m.players[0].status["head_of_steam"] = 1
	var ev := run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])  # F (ship), R, extra F lost
	check_eq(m.players[0].pos, Vector2i.ZERO, "did not move")
	check_eq(m.players[0].facing, 1, "turned starboard")
	check_eq(_move(ev, 0)["path"], [Vector2i.ZERO], "no hex entered")
	check_eq(m.players[0].hull, 11, "only the collision")
	check(not m.players[0].status.has("head_of_steam"), "bonus used up")
	return true


## A Slingshot ride stopped by a ship still ends facing the current's way.
func test_slingshot_stopped_by_ship_faces_the_current() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, 0), 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}
	# Ride SE: (1,0), then into p1 at (2,0): stops at (1,0).
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, 0), "rode 1 hex")
	check_eq(m.players[0].facing, 2, "faces the current's way")
	check_eq(m.players[0].hull, 11, "collision 1")
	return true


## Chain Shot: a slowed maneuver is Straight 1 with no turns, so a slowed
## Gentle Starboard stopped by a ship does not turn.
func test_slowed_ship_stopped_makes_no_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -1), 0)
	m.players[0].status["slowed"] = true
	run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "stopped")
	check_eq(m.players[0].facing, 0, "Straight 1 has no turns")
	return true
