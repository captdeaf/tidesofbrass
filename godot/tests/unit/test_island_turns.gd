extends "res://tests/test_case.gd"
## Rules v0.22: a ship stopped by an island or the board edge stays in the hex
## it was in, takes 1 damage, skips its remaining forward / back steps (a Head
## of Steam extra hex included) but still makes the card's remaining turns in
## order. Since v0.23 a ship stopped by a collision does the same (see
## test_stopped_turns.gd).

const FAR := Vector2i(5, 0)


func _island(m, c: Vector2i) -> void:
	m.board.terrain[c] = {"kind": "island", "dir": 0}


func _move(events: Array, player: int) -> Dictionary:
	for e in events:
		if e["type"] == "move" and e["player"] == player:
			return e
	return {}


func test_gentle_starboard_into_island_still_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(0, -1))
	var ev := run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])  # F (island), R
	check_eq(m.players[0].pos, Vector2i.ZERO, "stays in its hex")
	check_eq(m.players[0].facing, 1, "then turns starboard")
	check_eq(m.players[0].hull, 11, "1 island damage")
	check_eq(_move(ev, 0)["facing"], 1, "move event facing after the turn")
	check_eq(_move(ev, 0)["path"], [Vector2i.ZERO], "move event path: no hex entered")
	return true


func test_gentle_starboard_off_the_edge_still_turns() -> bool:
	var m = duel(Vector2i(0, -7), 0, FAR, 0)
	run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -7), "stays on the edge hex")
	check_eq(m.players[0].facing, 1, "then turns starboard")
	check_eq(m.players[0].hull, 11, "1 edge damage")
	return true


func test_zigzag_blocked_on_first_step_turns_both_ways() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(0, -1))
	run_tick(m, ["evasive_zigzag__zz", "heave_to__hold"])  # F (island) L F (skipped) R
	check_eq(m.players[0].pos, Vector2i.ZERO, "stays in its hex")
	check_eq(m.players[0].facing, 0, "turned port then starboard: original facing")
	check_eq(m.players[0].hull, 11, "1 damage, only once")
	return true


func test_zigzag_blocked_on_second_step() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(-1, -1))  # F to (0,-1), L to NW, F into the island, R
	run_tick(m, ["evasive_zigzag__zz", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "made its first hex")
	check_eq(m.players[0].facing, 0, "the final starboard turn is made")
	check_eq(m.players[0].hull, 11, "1 island damage")
	return true


func test_sweeping_blocked_on_second_step_moves_then_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(0, -2))
	run_tick(m, ["sweeping_turn__ws", "heave_to__hold"])  # F, F (island), R
	check_eq(m.players[0].pos, Vector2i(0, -1), "moved 1")
	check_eq(m.players[0].facing, 1, "then turned starboard")
	check_eq(m.players[0].hull, 11, "1 island damage")
	return true


func test_head_of_steam_bonus_lost_after_island_stop() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(0, -1))
	m.players[0].status["head_of_steam"] = 1
	# Gentle Starboard + 1: F (island), R, extra F skipped (no second try).
	var ev := run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "did not move on after turning")
	check_eq(m.players[0].facing, 1, "turned starboard")
	check_eq(m.players[0].hull, 11, "only the island damage")
	check(not m.players[0].status.has("head_of_steam"), "bonus used up")
	check_eq(_move(ev, 0)["path"], [Vector2i.ZERO], "no hex entered")
	return true


func test_head_of_steam_extra_hex_blocked_after_full_maneuver() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(1, -2))  # Gentle Starboard ends at (0,-1) facing NE; extra hex blocked
	m.players[0].status["head_of_steam"] = 1
	run_tick(m, ["bear_to_starboard__gs", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "maneuver done, extra hex blocked")
	check_eq(m.players[0].facing, 1, "facing NE")
	check_eq(m.players[0].hull, 11, "1 island damage")
	return true


func test_slingshot_blocked_still_faces_the_current() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}
	_island(m, Vector2i(2, 0))  # ride SE: (1,0), then the island
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, 0), "rode 1 hex")
	check_eq(m.players[0].facing, 2, "faces the current's way")
	check_eq(m.players[0].hull, 11, "1 island damage")
	var m2 = duel(Vector2i.ZERO, 0, FAR, 0)
	m2.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}
	_island(m2, Vector2i(1, 0))  # blocked at once; the current push is blocked too
	run_tick(m2, ["slingshot__cur", "heave_to__hold"])
	check_eq(m2.players[0].pos, Vector2i.ZERO, "stays")
	check_eq(m2.players[0].facing, 2, "still turned to the current's way")
	check_eq(m2.players[0].hull, 10, "island 1 + blocked push 1")
	return true


func test_preview_matches_island_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	_island(m, Vector2i(0, -1))
	_island(m, Vector2i(3, -4))  # tick 3 Sweeping: (2,-3), then this island, then R
	var plan := ["bear_to_starboard__gs", "evasive_zigzag__zz", "sweeping_turn__ws"]
	m.players[0].status["head_of_steam"] = 1
	var pv: Array = m.preview_plan(0, plan)
	check_eq(pv.size(), 3, "three ticks")
	check_eq(pv[0]["blocked"], "island", "tick 1 blocked")
	check_eq(pv[0]["facing_after"], 1, "tick 1 still turns")
	check_eq(pv[0]["end_pos"], Vector2i.ZERO, "tick 1 stays")
	check_eq(pv[2]["blocked"], "island", "tick 3 blocked")
	check_eq(pv[2]["facing_after"], 2, "tick 3 still turns")
	for t in range(3):
		var ev := run_tick(m, [plan[t], "heave_to__hold"], t)
		var mv := _move(ev, 0)
		check_eq(pv[t]["path"], mv["path"], "tick %d path" % t)
		check_eq(pv[t]["facing_after"], mv["facing"], "tick %d facing" % t)
		check_eq(pv[t]["end_pos"], m.players[0].pos, "tick %d end" % t)
	check_eq(12 - m.players[0].hull, pv[0]["damage"] + pv[1]["damage"] + pv[2]["damage"], "same damage")
	return true


## v0.23: a ship stopped by another ship also makes its remaining turns
## (here it bumps into a holding ship, then turns starboard).
func test_ship_collision_also_makes_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 0)
	run_tick(m, ["sweeping_turn__ws", "heave_to__hold"])  # F, F into p1, R
	check_eq(m.players[0].pos, Vector2i(0, -1), "stopped before p1")
	check_eq(m.players[0].facing, 1, "starboard turn made")
	check_eq(m.players[0].hull, 11, "collision 1")
	return true


## v0.23 (replaces the v0.22 "collision wins" pick): a ship stopped by an
## island at step k while another ship enters its hex at that same step still
## makes its remaining turns. It takes the island damage (it reached its hex)
## and the collision damage.
func test_island_stop_and_collision_same_step_still_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, 1), 0)
	_island(m, Vector2i(0, -2))
	# p0 Sweeping Starboard: (0,-1) at step 1, island at step 2, then R.
	# p1 Full Ahead: (0,0) at step 1, (0,-1) at step 2 -> into p0.
	run_tick(m, ["sweeping_turn__ws", "full_ahead__s2"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "p0 made its first hex")
	check_eq(m.players[0].facing, 1, "p0's starboard turn is made")
	check_eq(m.players[0].hull, 10, "p0 island 1 + collision 1")
	check_eq(m.players[1].pos, Vector2i.ZERO, "p1 stopped behind p0")
	check_eq(m.players[1].hull, 11, "p1 collision 1")
	return true


## A ship already stopped by an island (and turned) that is hit at a later
## step keeps its turns: turning takes no time.
func test_island_stop_then_later_collision_keeps_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, 2), 0)
	_island(m, Vector2i(0, -1))
	# p0 Gentle Starboard: island at step 1, R. p1 reaches (0,0) at step 2.
	run_tick(m, ["bear_to_starboard__gs", "full_ahead__s2"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "p0 stayed")
	check_eq(m.players[0].facing, 1, "p0 keeps its starboard turn")
	check_eq(m.players[0].hull, 10, "p0 island 1 + collision 1")
	check_eq(m.players[1].pos, Vector2i(0, 1), "p1 stopped behind p0")
	return true
