extends "res://tests/test_case.gd"
## Head of Steam, Slingshot, Smoke Screen and Evasive Zigzag.
## Hex directions: 0 N (0,-1), 1 NE (1,-1), 2 SE (1,0), 3 S (0,1), 4 SW (-1,1), 5 NW (-1,0).

const FAR := Vector2i(0, 6)


# ---------------------------------------------------------------- Head of Steam

func test_head_of_steam_adds_one_hex_to_next_card() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 0)
	# Gentle Port: F then L.
	check_eq(m.players[0].pos, Vector2i(0, -1), "head of steam itself moves normally")
	check_eq(m.players[0].facing, 5, "gentle port turned to NW")
	check_eq(m.players[0].status.get("head_of_steam", 0), 1, "bonus stored for next card")
	run_tick(m, ["full_ahead__s2", "heave_to__hold"], 1)
	check_eq(m.players[0].pos, Vector2i(-3, -1), "full ahead moved 3 hexes NW")
	check_eq(m.players[0].facing, 5, "facing unchanged")
	check(not m.players[0].status.has("head_of_steam"), "bonus used up")
	run_tick(m, ["full_ahead__s2", "heave_to__hold"], 2)
	check_eq(m.players[0].pos, Vector2i(-5, -1), "only the next card gets the bonus")
	return true


func test_head_of_steam_extra_hex_comes_after_the_maneuver() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 0)  # ends (0,-1) facing 5
	# Come About (Hard Port: L then F) turns to facing 4, moves, then +1 forward.
	run_tick(m, ["come_about_port__hp", "heave_to__hold"], 1)
	check_eq(m.players[0].facing, 4, "turned to SW")
	check_eq(m.players[0].pos, Vector2i(-2, 1), "extra hex is along the final facing")
	return true


func test_head_of_steam_in_tick_three_does_not_carry_to_next_turn() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 2)
	check_eq(m.players[0].status.get("head_of_steam", 0), 1, "bonus stored at end of tick 3")
	m.start_turn()
	check(not m.players[0].status.has("head_of_steam"), "bonus cleared at the start of the next turn")
	var start: Vector2i = m.players[0].pos   # (0,-1) facing 5
	run_tick(m, ["full_ahead__s2", "heave_to__hold"], 0)
	check_eq(m.players[0].pos, start + Hex.dir(5) * 2, "full ahead moves only 2 next turn")
	return true


## A drift is not a card, so it neither uses up nor gets the bonus; the bonus
## waits for the next card played later this turn.
func test_head_of_steam_skips_a_drift_and_applies_to_next_card() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 0)  # ends (0,-1) facing 5
	run_tick(m, ["", "heave_to__hold"], 1)
	check_eq(m.players[0].pos, Vector2i(-1, -1), "drift is still Straight 1")
	check_eq(m.players[0].status.get("head_of_steam", 0), 1, "bonus kept through the drift")
	run_tick(m, ["full_ahead__s2", "heave_to__hold"], 2)
	check_eq(m.players[0].pos, Vector2i(-4, -1), "tick 3 card gets the bonus")
	return true


## Chain Shot slows the maneuver to Straight 1, but the bonus hex is added
## after the maneuver, so the ship still moves 2.
## Shooter ends (-1,0) facing NW; target's Gentle Port ends (1,-2) in its
## starboard arc.
func test_head_of_steam_still_adds_a_hex_when_slowed_by_chain_shot() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	run_tick(m, ["chain_shot__hp", "head_of_steam__gp"], 0)
	check_eq(m.players[1].pos, Vector2i(1, -2), "target in the arc")
	check_eq(m.players[1].hull, 11, "chain shot hit")
	check(m.players[1].status.get("slowed", false), "target slowed")
	run_tick(m, ["heave_to__hold", "full_ahead__s2"], 1)
	check_eq(m.players[1].pos, Vector2i(-1, -2), "Straight 1 plus the bonus hex = 2 hexes NW")
	check(not m.players[1].status.has("head_of_steam"), "bonus used up")
	return true


## A Hold card uses up the bonus without moving: a holding ship never moves.
func test_head_of_steam_is_wasted_on_a_hold_card() -> bool:
	for hold_card in ["heave_to__hold", "stand_and_fire_port__hold", "heavy_broadside__hold"]:
		var m = duel(Vector2i.ZERO, 0, FAR, 0)
		run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 0)  # ends (0,-1) facing 5
		run_tick(m, [hold_card, "heave_to__hold"], 1)
		check_eq(m.players[0].pos, Vector2i(0, -1), "%s: holding ship does not move" % hold_card)
		check_eq(m.players[0].facing, 5, "%s: facing unchanged" % hold_card)
		check(not m.players[0].status.has("head_of_steam"), "%s: bonus wasted" % hold_card)
		run_tick(m, ["full_ahead__s2", "heave_to__hold"], 2)
		check_eq(m.players[0].pos, Vector2i(-2, -1), "%s: later card gets no bonus" % hold_card)
	return true


## Rules v0.20: a second Head of Steam is "the next card": it gets the stored
## bonus (+1 hex after its own maneuver), then stores a fresh bonus.
func test_head_of_steam_chains_into_another_head_of_steam() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 0)  # ends (0,-1) facing 5
	run_tick(m, ["head_of_steam__gp", "heave_to__hold"], 1)
	# Gentle Port from (0,-1) facing NW: F to (-1,-1), turn to SW, +1 SW.
	check_eq(m.players[0].facing, 4, "turned to SW")
	check_eq(m.players[0].pos, Vector2i(-2, 0), "second Head of Steam used the bonus")
	check_eq(m.players[0].status.get("head_of_steam", 0), 1, "fresh bonus stored")
	run_tick(m, ["full_ahead__s2", "heave_to__hold"], 2)
	check_eq(m.players[0].pos, Vector2i(-5, 3), "tick 3 card gets the fresh bonus (3 hexes SW)")
	check(not m.players[0].status.has("head_of_steam"), "bonus used up")
	return true


## Rules v0.20: Chain Shot only shortens moves; a Hold card never moves.
func test_slowed_hold_card_does_not_move() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.players[0].status["slowed"] = true
	run_tick(m, ["heave_to__hold", "heave_to__hold"], 0)
	check_eq(m.players[0].pos, Vector2i.ZERO, "slowed Hold stays put")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	run_tick(m, ["", "heave_to__hold"], 1)
	check_eq(m.players[0].pos, Vector2i(0, -1), "a slowed drift still moves Straight 1")
	return true


func test_slowed_head_of_steam_hold_stays_put() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.players[0].status["slowed"] = true
	m.players[0].status["head_of_steam"] = 1
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 0)
	check_eq(m.players[0].pos, Vector2i.ZERO, "slowed + Head of Steam + Hold: ship stays at (0,0)")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	check(not m.players[0].status.has("head_of_steam"), "bonus wasted")
	return true


# ---------------------------------------------------------------- Slingshot

func test_slingshot_in_current_rides_four_hexes() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}  # SE
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(4, 0), "moved 4 hexes SE along the current")
	check_eq(m.players[0].facing, 2, "ends facing the current's way")
	return true


## Currents push at the end of every move, Slingshot rides included.
func test_slingshot_ending_on_a_current_is_pushed_one_more_hex() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}     # SE
	m.board.terrain[Vector2i(4, 0)] = {"kind": "current", "dir": 3}    # S
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(4, 1), "rode 4 SE, then pushed 1 S")
	check_eq(m.players[0].facing, 2, "push keeps the slingshot's facing")
	return true


func test_slingshot_outside_current_is_straight_two() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(3, 0)] = {"kind": "current", "dir": 2}  # elsewhere, not under the ship
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -2), "plain Straight 2")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	return true


# ---------------------------------------------------------------- Smoke Screen

## Shooter at origin facing N with Heavy Broadside (3). Target starts (2,0)
## facing N; Smoke Screen (Gentle Port) takes it to (2,-1), inside the arc.
## The target starts at 7 hull so the unreduced third hit sinks it.
func test_smoke_screen_reduces_this_tick_and_next_only() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, 0), 0)
	m.players[1].hull = 7
	run_tick(m, ["heavy_broadside__hold", "smoke_screen__gp"], 0)
	check_eq(m.players[1].pos, Vector2i(2, -1), "target in the arc")
	check_eq(m.players[1].hull, 5, "tick 1: 3 minus 1")
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 1)
	check_eq(m.players[1].hull, 3, "tick 2: still 3 minus 1")
	check(not m.players[1].status.has("evade"), "smoke used up")
	var ev := run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 2)
	var dmg: Array = ev.filter(func(e): return e["type"] == "damage" and e["player"] == 1)
	check_eq(dmg.size(), 1, "one damage event")
	if dmg.size() == 1:
		check_eq(dmg[0]["amount"], 3, "tick 3: full 3")
	check(not m.players[1].alive, "3 - 3 sinks it")
	return true


## Smoke played in tick 3 also protects tick 1 of the next turn (the card says
## "next tick", not "this turn" like Head of Steam).
func test_smoke_screen_in_tick_three_protects_first_tick_of_next_turn() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(2, 0), 0)
	run_tick(m, ["heavy_broadside__hold", "smoke_screen__gp"], 2)
	check_eq(m.players[1].hull, 10, "tick 3: 3 minus 1")
	m.start_turn()
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 0)
	check_eq(m.players[1].hull, 8, "next turn tick 1: 3 minus 1")
	var ev := run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 1)
	var dmg: Array = ev.filter(func(e): return e["type"] == "damage" and e["player"] == 1)
	check_eq(dmg.size(), 1, "one damage event")
	if dmg.size() == 1:
		check_eq(dmg[0]["amount"], 3, "next turn tick 2: full 3")
	return true


func test_smoke_screen_does_not_reduce_terrain_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "reef", "dir": 0}
	run_tick(m, ["smoke_screen__gp", "heave_to__hold"])
	check_eq(m.players[0].hull, 11, "reef still deals 1")
	return true


func test_smoke_screen_does_not_reduce_mine_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.mines[Vector2i(0, -1)] = {"armed": true, "damage": 3}
	run_tick(m, ["smoke_screen__gp", "heave_to__hold"])
	check_eq(m.players[0].hull, 9, "mine still deals 3")
	return true


## Both ships enter (0,-1) at the same step; the evading ship still takes 1.
func test_evade_does_not_reduce_collision_damage() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(0, -2), 3)
	run_tick(m, ["smoke_screen__gp", "full_ahead__s2"])
	check_eq(m.players[0].hull, 11, "smoked ship takes collision damage")
	check_eq(m.players[1].hull, 11, "other ship takes collision damage")
	return true


# ---------------------------------------------------------------- Evasive Zigzag

func test_evasive_zigzag_path_end_and_facing() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	var events := run_tick(m, ["evasive_zigzag__zz", "heave_to__hold"])
	# FLFR: (0,0) -> (0,-1), turn to NW, -> (-1,-1), turn back to N.
	check_eq(m.players[0].pos, Vector2i(-1, -1), "end hex")
	check_eq(m.players[0].facing, 0, "end facing")
	var mv: Array = events.filter(func(e): return e["type"] == "move" and e["player"] == 0)
	check_eq(mv.size(), 1, "one move event")
	if mv.size() == 1:
		check_eq(mv[0]["path"], [Vector2i.ZERO, Vector2i(0, -1), Vector2i(-1, -1)], "path")
	return true


## Target zigzags from (0,0) to (-1,-1). Shooter A at (-3,0) facing N has it in
## its starboard arc; shooter B at (1,-2) facing N has it in its port arc.
## The target starts at 10 hull so the two full hits of the next tick sink it.
func test_evasive_zigzag_reduces_each_hit_this_tick_only() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(-3, 0), 0)
	m.place(2, Vector2i(1, -2), 0)
	m.players[0].hull = 10
	run_tick(m, ["evasive_zigzag__zz", "heavy_broadside__hold", "heavy_broadside__hold_2"], 0)
	check_eq(m.players[0].pos, Vector2i(-1, -1), "target in both arcs")
	check_eq(m.players[0].hull, 6, "two hits of 3, each minus 1")
	check(not m.players[0].status.has("evade"), "evade gone after the tick")
	run_tick(m, ["heave_to__hold", "heavy_broadside__hold", "heavy_broadside__hold_2"], 1)
	check_eq(m.players[0].hull, 0, "next tick: two full hits of 3")
	check(not m.players[0].alive, "6 - 6 sinks it")
	return true


## Smoke (from last tick) and Evasive Zigzag (this tick) stack: -2 per hit.
## Target: (4,-1) N, Smoke GP -> (4,-2) NW, Zigzag -> (2,-1) NW, in the arc of
## the shooter at the origin facing N.
func test_smoke_and_zigzag_stack() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(4, -1), 0)
	run_tick(m, ["heave_to__hold", "smoke_screen__gp"], 0)
	check_eq(m.players[1].pos, Vector2i(4, -2), "after smoke")
	run_tick(m, ["heavy_broadside__hold", "evasive_zigzag__zz"], 1)
	check_eq(m.players[1].pos, Vector2i(2, -1), "after zigzag, in the arc")
	check_eq(m.players[1].hull, 11, "3 minus 1 (smoke) minus 1 (zigzag)")
	run_tick(m, ["heavy_broadside__hold", "heave_to__hold"], 2)
	check_eq(m.players[1].hull, 8, "both expired: full 3")
	return true


# ---------------------------------------------------------------- Chain Shot (v0.21)
## Chain Shot makes every later maneuver Straight 1, turns included.

func test_slowed_wheel_over_moves_straight_one_without_turning() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.players[0].status["slowed"] = true
	run_tick(m, ["wheel_over__sp", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "Straight 1")
	check_eq(m.players[0].facing, 0, "no turn")
	return true


func test_slowed_feint_moves_straight_one_forward() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.players[0].status["slowed"] = true
	run_tick(m, ["feint__rev", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "forward, not back")
	check_eq(m.players[0].facing, 0, "facing unchanged")
	return true


func test_slowed_slingshot_does_not_ride_the_current() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}  # SE
	m.players[0].status["slowed"] = true
	run_tick(m, ["slingshot__cur", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -1), "Straight 1 north, no ride")
	check_eq(m.players[0].facing, 0, "keeps its own facing")
	return true


func test_slowed_turning_card_with_head_of_steam() -> bool:
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.players[0].status["slowed"] = true
	m.players[0].status["head_of_steam"] = 1
	run_tick(m, ["hard_to_port__hp2", "heave_to__hold"])
	check_eq(m.players[0].pos, Vector2i(0, -2), "Straight 1 plus the bonus hex, no turn")
	check_eq(m.players[0].facing, 0, "no turn")
	return true
