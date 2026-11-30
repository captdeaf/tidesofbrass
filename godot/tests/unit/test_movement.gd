extends "res://tests/test_case.gd"
## Ships start far apart unless a test needs them close.

const FAR := Vector2i(5, 0)


func test_full_ahead_moves_two() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["full_ahead__s2", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -2), "position")
	check_eq(m.players[0].facing, 0, "facing")
	return true


func test_gentle_port_moves_then_turns() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["bear_to_port__gp", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "position")
	check_eq(m.players[0].facing, 5, "facing")
	return true


func test_hard_port_turns_then_moves() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["come_about_port__hp", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(-1, 0), "position")
	check_eq(m.players[0].facing, 5, "facing")
	return true


func test_empty_slot_drifts_straight_one() -> bool:
	var m = duel(Vector2i.ZERO, 2, FAR, 0)
	var events := run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, 0), "drift moved 1 hex south-east")
	check(events.any(func(e): return e["type"] == "reveal" and e["player"] == 0 and e["drift"]), "drift revealed")
	return true


func test_reverse_keeps_facing() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["feint__rev", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, 1), "moved back")
	check_eq(m.players[0].facing, 0, "still facing north")
	return true


func test_island_stops_ship_and_damages() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "island", "dir": 0}
	run_tick(m, ["full_ahead__s2", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "stopped before the island")
	check_eq(m.players[0].hull, 11, "1 damage")
	return true


func test_board_edge_stops_ship_and_damages() -> bool:
	var m = duel(Vector2i(0, -7), 0, FAR, 0)
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -7), "stayed on the board")
	check_eq(m.players[0].hull, 11, "1 damage")
	return true


func test_reef_damages_on_entry() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "reef", "dir": 0}
	run_tick(m, ["full_ahead__s2", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -2), "sailed over the reef")
	check_eq(m.players[0].hull, 11, "1 damage")
	return true


func test_current_pushes_one_hex_keeping_facing() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	run_tick(m, ["", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(1, -1), "pushed south-east")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	return true


## Every market/starter maneuver from (0,0) facing N, checked against the
## step strings in tools/asset_gen/cards.py (MANEUVERS).
func test_maneuver_end_hex_and_facing() -> bool:
	var cases := [
		["bear_to_starboard__gs", Vector2i(0, -1), 1],      # GS: F R
		["come_about_starboard__hs", Vector2i(1, -1), 1],   # HS: R F
		["ramming_speed__s3", Vector2i(0, -3), 0],          # S3: F F F (alone: no ram)
		["hard_to_port__hp2", Vector2i(-2, 0), 5],          # HP2: L F F
		["hard_to_starboard__hs2", Vector2i(2, -2), 1],     # HS2: R F F
		["wheel_over__sp", Vector2i.ZERO, 4],               # SP: L L
		["wheel_over__ss", Vector2i.ZERO, 2],               # SS: R R
		["sweeping_turn__wp", Vector2i(0, -2), 5],          # WP: F F L
		["sweeping_turn__ws", Vector2i(0, -2), 1],          # WS: F F R
	]
	for c in cases:
		var m = duel(Vector2i.ZERO, 0, FAR, 0)
		run_tick(m, [c[0], "heave_to__hold"])
		check_eq(m.players[0].pos, c[1], "%s end hex" % c[0])
		check_eq(m.players[0].facing, c[2], "%s facing" % c[0])
	return true


## Ruling A10: Head of Steam after Feint (Reverse 1) moves back, then 1
## forward into the start hex, and a reef there deals damage again.
## Feint braces, so two reefs (2 damage) are used: halved to 1.
func test_head_of_steam_after_feint_reenters_start_reef() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "reef", "dir": 0}
	m.board.terrain[Vector2i(0, 1)] = {"kind": "reef", "dir": 0}
	m.players[0].status["head_of_steam"] = 1
	var events := run_tick(m, ["feint__rev", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i.ZERO, "back on the start hex")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	var mv: Array = events.filter(func(e): return e["type"] == "move" and e["player"] == 0)
	check_eq(mv[0]["path"], [Vector2i.ZERO, Vector2i(0, 1), Vector2i.ZERO], "path")
	check_eq(m.players[0].hull, 11, "two reef hits (2), braced to 1")
	return true
