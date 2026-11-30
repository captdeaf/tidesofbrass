extends "res://tests/test_case.gd"
## Online play: removed players (rules v0.29, Match.remove_player()). The
## lobby owner may remove a stalled player at any time; their Flagship sinks
## at once with the usual sunk-player clean-up and the normal win check.

const HOLD := "heave_to__hold"
const FA := "full_ahead__s2"
const CO := "change_orders__gp"
const CO2 := "change_orders__gs"
const M1 := "raking_pass_port__gp"


func _replays(m, label: String) -> void:
	var log = JSON.parse_string(JSON.stringify(m.actions))
	var r: Dictionary = Match.replay(log)
	check_eq(r["error"], "", label + ": replays")
	if r["match"] != null:
		check_eq(JSON.stringify(r["match"].to_dict()), JSON.stringify(m.to_dict()), label + ": identical replay")


func _removed_events(m) -> Array:
	return m.history.filter(func(e): return e["type"] == "player_removed")


func test_remove_during_planning_discards_the_plan() -> bool:
	var m = Match.create(3, "blank", 4)
	m.start_turn()
	check_eq(m.submit_plan(1, [FA, HOLD, ""]), "", "p1 plans")
	check_eq(m.remove_player_error(1), "", "can be removed")
	check_eq(m.remove_player(1), "", "removed")
	var p = m.players[1]
	check(not p.alive, "sunk")
	check_eq(p.hull, 0, "hull 0")
	check(p.hand.is_empty(), "hand leaves the game")
	check_eq(p.plan, ["", "", ""], "plan discarded")
	check_eq(_removed_events(m), [{"type": "player_removed", "turn": 1, "player": 1}], "public event")
	check_eq(m.actions[-1], {"type": "remove_player", "turn": 1, "player": 1}, "logged")
	check(not m.is_over(), "two ships still afloat")
	check_eq(m.submit_plan(1, [FA, "", ""]), "Player is sunk", "a removed player can't plan")
	var ev: Array = m.resolve_turn()
	check(not ev.any(func(e): return e.get("player", -1) == 1), "skipped in the turn")
	check_eq(m.shopping_order().has(1), false, "and in shopping")
	_replays(m, "planning")
	return true


func test_remove_already_sunk_or_game_over_is_refused() -> bool:
	var m = Match.create(3, "blank", 4)
	m.start_turn()
	check_eq(m.remove_player(7), "No such player", "bad index")
	check_eq(m.remove_player(0), "", "remove p0")
	check_eq(m.remove_player_error(0), "Player is already sunk", "error helper")
	check_eq(m.remove_player(0), "Player is already sunk", "already sunk")
	m.players[2].alive = false  # sunk in play (direct edit for the test)
	check_eq(m.remove_player(2), "Player is already sunk", "a ship that sank can't be removed")
	check_eq(m.action_error({"type": "remove_player", "turn": 1, "player": 0}), "Player is already sunk",
		"action_error agrees")
	return true


## Removing the second-last Flagship ends the game: the last one afloat wins.
func test_remove_second_last_player_ends_the_game() -> bool:
	var m = Match.create(3, "map1", 9)
	m.start_turn()
	check_eq(m.remove_player(0), "", "first removal")
	check(not m.is_over(), "two left")
	check_eq(m.remove_player(1), "", "second removal")
	check(m.is_over(), "game over")
	check_eq(m.winners(), [2], "the last Flagship afloat wins")
	check_eq(m.history[-1], {"type": "game_over", "winners": [2]}, "game_over event")
	check_eq(m.remove_player(2), "The game is over", "nothing more to remove")
	check_eq(m.player_view(-1)["winners"], [2], "public winners")
	_replays(m, "game over")
	return true


func test_remove_during_placement() -> bool:
	# Removed before placing: skipped; placement order continues.
	var m = Match.create(3, "map1", 2, null, true)
	check_eq(m.current_placer(), 0, "p0 first")
	check_eq(m.remove_player(1), "", "remove p1 before it places")
	check(m.placement_cells(1).is_empty(), "no cells for a removed player")
	var c0: Vector2i = m.placement_cells(0)[0]
	check_eq(m.place_ship(0, c0, 0), "", "p0 places")
	check_eq(m.current_placer(), 2, "p1 is skipped")
	check_eq(m.place_ship(2, m.placement_cells(2)[0], 0), "", "p2 places")
	check_eq(m.phase, Match.Phase.PLANNING, "placement done")
	check_eq(m.first_buyer, 2, "the last player who placed is First Buyer")
	_replays(m, "placement, before placing")
	# Removed after placing: its hex is free again; the others place.
	m = Match.create(3, "map1", 2, null, true)
	m.place_ship(0, m.placement_cells(0)[0], 0)
	check_eq(m.remove_player(0), "", "remove p0 after it placed")
	check_eq(m.current_placer(), 1, "p1 next")
	m.place_ship(1, m.placement_cells(1)[0], 1)
	m.place_ship(2, m.placement_cells(2)[0], 2)
	check_eq(m.phase, Match.Phase.PLANNING, "placement done")
	check_eq(m.first_buyer, 2, "first buyer")
	# Removing the last player still to place ends placement.
	m = Match.create(3, "map1", 2, null, true)
	m.place_ship(0, m.placement_cells(0)[0], 0)
	m.place_ship(1, m.placement_cells(1)[0], 0)
	check_eq(m.remove_player(2), "", "remove the last placer")
	check_eq(m.phase, Match.Phase.PLANNING, "placement done")
	check_eq(m.first_buyer, 1, "the last living player who placed is First Buyer")
	m.start_turn()
	check_eq(m.shopping_order(), [1, 0], "shopping skips the removed player")
	_replays(m, "placement, last placer")
	# Two players: removing one during placement ends the game.
	m = Match.create(2, "map1", 2, null, true)
	check_eq(m.remove_player(0), "", "remove p0")
	check(m.is_over(), "game over")
	check_eq(m.winners(), [1], "p1 wins")
	check_eq(m.current_placer(), -1, "no more placing")
	return true


func _choice_match():
	var m = Match.create(3, "blank", 6)
	m.start_turn()
	m.players[0].hand.append(CO)
	m.players[1].hand.append(CO2)
	m.players[1].hand.append(M1)
	m.submit_plan(0, [CO, FA, ""])
	m.submit_plan(1, [CO2, FA, ""])
	m.submit_plan(2, [HOLD, "", ""])
	m.resolve_turn()
	return m


## Removed during a Change Orders pause: their pending choice is dropped and
## the turn continues once the others have answered.
func test_remove_during_a_choice() -> bool:
	var m = _choice_match()
	check(m.is_choosing(), "paused")
	check_eq(m.pending_choices().map(func(c): return c["player"]), [0, 1], "two choices")
	check_eq(m.answer_choice(1, {"slot": 2, "card": M1}), "", "p1 answers")
	check_eq(m.remove_player(0), "", "remove p0 while it is choosing")
	check(m.choice_for(0).is_empty(), "p0's choice is dropped")
	check(m.pending_choices().is_empty(), "nothing left to wait for")
	check_eq(m.players[0].played, [CO], "the revealed card stays on the mat")
	check_eq(m.players[0].plan, [CO, "", ""], "later slots emptied")
	var ev: Array = m.resolve_turn()
	check(ev.any(func(e): return e["type"] == "replan_slot" and e["player"] == 1), "p1's answer applies")
	check(not ev.any(func(e): return e.get("player", -1) == 0), "p0 takes no further part")
	check_eq(m.phase, Match.Phase.MARKET, "turn resolved")
	m.end_turn()
	check(CO in m.market_discard, "its played market card goes to the market discard")
	check(m.players[0].hand.is_empty() and m.players[0].played.is_empty(), "nothing left: starters leave")
	# (No replay check here: the hands were edited directly.)
	# The only unanswered choice belonged to the removed player.
	m = _choice_match()
	m.answer_choice(1, {})
	check_eq(m.pending_choices().size(), 1, "waiting for p0")
	m.remove_player(0)
	check(not m.resolve_turn().is_empty(), "the turn continues")
	return true


func test_remove_during_shopping() -> bool:
	var m = Match.create(3, "blank", 8)
	m.start_turn()
	m.resolve_turn()
	check_eq(m.shopping_order(), [2, 0, 1], "first buyer 2")
	check_eq(m.current_shopper(), 2, "p2 shops")
	check_eq(m.remove_player(2), "", "remove the current shopper")
	check_eq(m.current_shopper(), 0, "the next player shops")
	check_eq(m.shopping_order(), [0, 1], "order skips p2")
	check_eq(m.remove_player(1), "", "remove a waiting shopper ends the game (2 of 3 gone)")
	check(m.is_over(), "over")
	_replays(m, "shopping")
	m = Match.create(4, "blank", 8)
	m.start_turn()
	m.resolve_turn()
	check_eq(m.current_shopper(), 3, "p3 shops")
	m.remove_player(1)
	check_eq(m.shopping_order(), [3, 0, 2], "a waiting shopper is skipped")
	m.finish_shopping(3)
	check_eq(m.current_shopper(), 0, "p0 next")
	m.finish_shopping(0)
	check_eq(m.current_shopper(), 2, "then p2")
	m.finish_shopping(2)
	m.end_turn()
	check_eq(m.first_buyer, 0, "the token passes to the next living player")
	return true


## Sealed turn: removed between ticks. Revealed slots stay on the mat, the
## rest is emptied; nobody waits for its reveals.
func test_remove_mid_turn_between_ticks() -> bool:
	var m = Match.create(3, "blank", 10)
	m.start_turn()
	for i in range(3):
		m.seal_plan(i, [true, true, false])
	m.resolve_turn()
	for i in range(3):
		m.reveal_slot(i, FA)
	m.resolve_turn()
	check_eq(m.next_tick(), 1, "between ticks 0 and 1")
	check_eq(m.reveal_needed(), [0, 1, 2], "all must reveal slot 1")
	m.reveal_slot(0, HOLD)
	m.reveal_slot(2, HOLD)
	check_eq(m.reveal_needed(), [1], "waiting for p1")
	check_eq(m.remove_player(1), "", "remove the stalled player")
	check_eq(m.players[1].plan, [FA, "", ""], "unrevealed slots emptied")
	check_eq(m.players[1].played, [FA], "revealed card stays on the mat")
	check(m.reveal_needed().is_empty(), "nobody left to wait for")
	var ev: Array = m.resolve_turn()
	check(not ev.is_empty(), "tick 1 resolves")
	check_eq(m.phase, Match.Phase.MARKET, "turn done")
	m.end_turn()
	check(not (FA in m.players[1].hand), "its played starter left the game")
	_replays(m, "between ticks")
	return true
