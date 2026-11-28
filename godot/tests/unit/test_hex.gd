extends "res://tests/test_case.gd"


func as_set(arr: Array) -> Array:
	var s := arr.map(func(c): return str(c))
	s.sort()
	return s


func test_distance() -> bool:
	check_eq(Hex.distance(Vector2i(0, 0), Vector2i(2, -1)), 2, "distance to (2,-1)")
	check_eq(Hex.distance(Vector2i(3, -3)), 3, "distance to (3,-3)")
	check_eq(Hex.distance(Vector2i(-2, -1)), 3, "distance to (-2,-1)")
	return true


func test_directions_clockwise_from_north() -> bool:
	check_eq(Hex.dir(0), Vector2i(0, -1), "facing 0 is north")
	check_eq(Hex.dir(1), Vector2i(1, -1), "facing 1 is north-east")
	check_eq(Hex.dir(-1), Vector2i(-1, 0), "facing -1 wraps to north-west (port of north)")
	check_eq(Hex.rotate_cw(Vector2i(0, -1)), Vector2i(1, -1), "rotate_cw turns N into NE")
	return true


func test_port_arc_facing_north_is_five_hexes() -> bool:
	var arc := Hex.arc_cells(Vector2i.ZERO, 0, "port")
	check_eq(arc.size(), 5, "arc size")
	var expected := [Vector2i(-1, 0), Vector2i(-2, 0), Vector2i(-1, 1), Vector2i(-2, 2), Vector2i(-2, 1)]
	check_eq(as_set(arc), as_set(expected), "port arc cells")
	return true


func test_arcs_never_include_bow_or_stern() -> bool:
	for f in range(6):
		for side in ["port", "starboard"]:
			var arc := Hex.arc_cells(Vector2i.ZERO, f, side)
			for n in range(1, 4):
				check(not (Hex.dir(f) * n in arc), "bow line in %s arc at facing %d" % [side, f])
				check(not (-Hex.dir(f) * n in arc), "stern line in %s arc at facing %d" % [side, f])
	return true


func test_arc_rotates_with_facing() -> bool:
	var base := Hex.arc_cells(Vector2i.ZERO, 0, "starboard")
	for f in range(1, 6):
		var rotated := base.map(func(c): return Hex.rotate_cw(c, f))
		check_eq(as_set(Hex.arc_cells(Vector2i.ZERO, f, "starboard")), as_set(rotated), "starboard arc at facing %d" % f)
	return true


func test_pixel_round_trip() -> bool:
	for c in [Vector2i(0, 0), Vector2i(3, -2), Vector2i(-4, 1), Vector2i(7, -7)]:
		check_eq(Hex.from_pixel(Hex.to_pixel(c, 64.0), 64.0), c, "round trip %s" % str(c))
	return true


func test_bow_points_toward() -> bool:
	check(Hex.bow_points_toward(Vector2i.ZERO, 0, Vector2i(0, -3)), "straight ahead")
	check(Hex.bow_points_toward(Vector2i.ZERO, 0, Vector2i(0, -1)), "adjacent ahead")
	check(not Hex.bow_points_toward(Vector2i.ZERO, 0, Vector2i(0, 2)), "astern is not")
	check(not Hex.bow_points_toward(Vector2i.ZERO, 0, Vector2i(2, 0)), "abeam (same distance after a step) is not")
	# (1,-2) is between two hex lines from the origin: facings 0 (N) and 1 (NE) both close in.
	for f in range(6):
		var want: bool = f == 3 or f == 4  # from (1,-2), S and SW step toward the origin
		check_eq(Hex.bow_points_toward(Vector2i(1, -2), f, Vector2i.ZERO), want, "middle hex facing %d" % f)
	return true
