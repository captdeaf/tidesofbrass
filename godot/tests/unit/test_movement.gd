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
