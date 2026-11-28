extends RefCounted
## Hex math for Tides of Brass.
##
## Conventions (shared with tools/asset_gen and data/board.json):
## - Flat-top hexes, axial coordinates stored as Vector2i(q, r). s = -q - r.
## - Facing is an int 0..5. 0 = north (0, -1), then clockwise:
##   1 = NE (1, -1), 2 = SE (1, 0), 3 = S (0, 1), 4 = SW (-1, 1), 5 = NW (-1, 0).
## - Port = turning counterclockwise (facing - 1). Starboard = clockwise (facing + 1).
## Use via: const Hex = preload("res://scripts/core/hex.gd")

const DIRS = [
	Vector2i(0, -1), Vector2i(1, -1), Vector2i(1, 0),
	Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0),
]
const SQRT3 := 1.7320508075688772


static func dir(facing: int) -> Vector2i:
	return DIRS[posmod(facing, 6)]


static func distance(a: Vector2i, b: Vector2i = Vector2i.ZERO) -> int:
	var d := a - b
	return maxi(absi(d.x), maxi(absi(d.y), absi(d.x + d.y)))


static func neighbors(c: Vector2i) -> Array:
	var out := []
	for d in DIRS:
		out.append(c + d)
	return out


static func is_adjacent(a: Vector2i, b: Vector2i) -> bool:
	return distance(a, b) == 1


## Rotate a cell 60 degrees clockwise around the origin, k times.
static func rotate_cw(c: Vector2i, k: int = 1) -> Vector2i:
	var q := c.x
	var r := c.y
	for _i in range(posmod(k, 6)):
		var s := -q - r
		var nq := -r
		var nr := -s
		q = nq
		r = nr
	return Vector2i(q, r)


## Pixel centre of a cell for a flat-top hex of the given circumradius.
static func to_pixel(c: Vector2i, size: float) -> Vector2:
	return Vector2(1.5 * size * c.x, SQRT3 * size * (c.y + c.x / 2.0))


## Nearest cell to a pixel position (inverse of to_pixel).
static func from_pixel(p: Vector2, size: float) -> Vector2i:
	var qf := (2.0 / 3.0 * p.x) / size
	var rf := (-1.0 / 3.0 * p.x + SQRT3 / 3.0 * p.y) / size
	return cube_round(qf, rf)


static func cube_round(qf: float, rf: float) -> Vector2i:
	var sf := -qf - rf
	var q := roundi(qf)
	var r := roundi(rf)
	var s := roundi(sf)
	var dq := absf(q - qf)
	var dr := absf(r - rf)
	var ds := absf(s - sf)
	if dq > dr and dq > ds:
		q = -r - s
	elif dr > ds:
		r = -q - s
	return Vector2i(q, r)


## Rotation in radians for a sprite drawn pointing north (up) at facing 0.
static func facing_to_radians(facing: int) -> float:
	return deg_to_rad(60.0 * posmod(facing, 6))


## The 5 hexes a broadside threatens on one side ("port" or "starboard"):
## the two hexes beside the ship, the next hex along each of those lines,
## and the hex between those two (straight out to the side, 2 away).
static func arc_cells(pos: Vector2i, facing: int, side: String) -> Array:
	var a: int
	var b: int
	if side == "port":
		a = facing - 1
		b = facing - 2
	else:
		a = facing + 1
		b = facing + 2
	var da := dir(a)
	var db := dir(b)
	return [pos + da, pos + da * 2, pos + db, pos + db * 2, pos + da + db]


## True if the hex directly ahead of the ship's bow (at pos, facing) is
## closer to target than the ship is: one step forward brings it nearer.
## Used by Crossing the T: "a ship whose bow points at you" (rules v0.21).
## On a straight hex line from target this is the one facing that points
## straight at it; from a hex between two lines (e.g. the middle hex of a
## broadside arc) both facings angled toward target count.
static func bow_points_toward(pos: Vector2i, facing: int, target: Vector2i) -> bool:
	return distance(pos + dir(facing), target) < distance(pos, target)
