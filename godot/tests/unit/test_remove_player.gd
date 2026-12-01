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


# ---------------------------------------------------------------- removal while REVEALING (D1, D2)
#
# Designer rulings 2026-11-30. D2: a removal lands between ticks; while
# REVEALING before tick k, the removed ship takes no part in tick k or later.
# D1: its card already revealed for tick k does not resolve but counts as
# played. Review finding 1: every steal disclosure of tick k is dropped, so the
# remaining victims disclose again against the remaining boarders.

const M2 := "heavy_broadside__hold"
const M1S := "raking_pass_starboard__gs"
const BPP := "boarding_party__gp"
const BPS := "boarding_party__gs"


## 3 players on the blank map, seed 11: p0 at (0,0) facing N, p1 at (0,2)
## facing N, p2 at (-2,0) facing SE. With p1 on a Gentle Port Boarding Party
## and p2 on a Gentle Starboard one, both board p0 in tick 0.
func _arrange(m, p2_hand: Array = [BPS, BPP, HOLD]) -> void:
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, 2), 0)
	m.place(2, Vector2i(-2, 0), 2)
	m.start_turn()
	m.players[0].hand = [HOLD, FA, M1, M2, M1S]
	m.players[1].hand = [BPP, HOLD]
	m.players[2].hand = p2_hand.duplicate()


func _kick_match(p2_hand: Array = [BPS, BPP, HOLD]):
	var m = Match.create(3, "blank", 11)
	_arrange(m, p2_hand)
	return m


## Replay via from_actions: the hands and positions were set directly (not
## logged), so rebuild from the config entry, arrange the same way (which
## logs the same start_turn) and apply the rest of the log.
func _replays_arranged(m, label: String, p2_hand: Array = [BPS, BPP, HOLD]) -> void:
	var log = JSON.parse_string(JSON.stringify(m.actions))
	check_eq(log[1]["type"], "start_turn", label + ": log starts the turn after the config")
	var r = Match.from_actions(log, null, 1)
	check(r != null, label + ": config replays")
	if r == null:
		return
	_arrange(r, p2_hand)
	for j in range(2, log.size()):
		var err: String = r.apply_action(log[j])
		if err != "":
			check(false, "%s: entry %d (%s): %s" % [label, j, log[j]["type"], err])
			return
	check_eq(JSON.stringify(r.to_dict()), JSON.stringify(m.to_dict()), label + ": identical replay")
	check_eq(r.state_hash(), m.state_hash(), label + ": same hash")


func _steals(ev: Array) -> Array:
	return ev.filter(func(e): return e["type"] == "steal")


## The whole-plan game in which `removed` was removed before tick 0.
func _whole_plan_ref(removed: int, plans: Dictionary, p2_hand: Array = [BPS, BPP, HOLD]) -> Array:
	var w = _kick_match(p2_hand)
	check_eq(w.remove_player(removed), "", "ref: remove")
	for i in plans:
		if i != removed:
			check_eq(w.submit_plan(i, plans[i]), "", "ref: plan %d" % i)
	return [w, w.resolve_turn()]


## Review finding 1, exact repro: p0 disclosed two steals (p1's and p2's),
## then p1 (a boarder) is removed. The old disclosure is dropped, p0 discloses
## again for p2 alone, the steals equal the whole-plan game without p1, and
## p0's honest tick-1 reveal is accepted.
func test_remove_a_boarder_after_a_disclosure() -> bool:
	var m = _kick_match()
	check_eq(m.seal_plan(0, [true, true, false]), "", "p0 seals")
	check_eq(m.seal_plan(1, [true, false, false]), "", "p1 seals")
	check_eq(m.seal_plan(2, [true, false, false]), "", "p2 seals")
	m.resolve_turn()
	check_eq(m.reveal_slot(0, HOLD), "", "p0 reveals")
	check_eq(m.reveal_slot(1, BPP), "", "p1 reveals")
	check_eq(m.reveal_slot(2, BPS), "", "p2 reveals")
	check_eq(m.steals_needed(), [0], "p0 must disclose")
	var own := [HOLD, FA, ""]
	var d: Array = m.steal_disclosure(0, own)
	check_eq(d.size(), 2, "two boarders, two cards")
	check_eq(m.disclose_steal(0, d), "", "p0 discloses")
	check_eq(m.removals_this_turn(), 0, "no removal yet")
	check_eq(m.remove_player(1), "", "remove p1 (a boarder)")
	check_eq(m.removals_this_turn(), 1, "one removal this turn (the disclosure epoch)")
	check_eq(m.to_dict()["sealed"]["disclosed"], [], "every disclosure of the tick is dropped")
	check_eq(m.players[1].plan, [BPP, "", ""], "p1's revealed card stays on the mat")
	check_eq(m.players[1].played, [BPP], "and counts as played")
	check(m.resolve_turn().is_empty(), "tick 0 waits for the new disclosure")
	check_eq(m.steals_needed(), [0], "p0 must disclose again")
	check_eq(m.disclose_error(0, d), "Wrong number of cards taken", "the old two-card disclosure no longer fits")
	var d2: Array = m.steal_disclosure(0, own)
	check_eq(d2.size(), 1, "one boarder left")
	check_eq(m.disclose_steal(0, d2), "", "p0 discloses again")
	var ev: Array = m.resolve_turn()
	check_eq(m.next_tick(), 1, "tick 0 resolved")
	check(not ev.any(func(e): return e.get("player", -1) == 1), "p1's revealed Boarding Party does not resolve")
	var ref: Array = _whole_plan_ref(1, {0: own, 2: [BPS, "", ""]})
	var ref_t0: Array = _steals(ref[1]).filter(func(e): return e["tick"] == 0)
	check(not ref_t0.is_empty(), "the reference game has a steal")
	check_eq(_steals(ev), ref_t0, "tick-0 steals equal the whole-plan game without p1")
	check_eq(m.reveal_error(0, FA), "", "p0's honest tick-1 reveal is accepted")
	check_eq(m.reveal_slot(0, FA), "", "p0 reveals tick 1")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn resolved")
	for i in [0, 2]:
		check_eq(JSON.stringify(m.players[i].to_dict()), JSON.stringify(ref[0].players[i].to_dict()),
			"p%d ends the turn as in the whole-plan game" % i)
	m.end_turn()
	check(BPP in m.market_discard, "p1's revealed market card goes to the market discard (D1)")
	check(m.players[1].hand.is_empty() and m.players[1].played.is_empty(), "nothing of p1 is left")
	_replays_arranged(m, "boarder removed after a disclosure")
	return true


## D1 with a starter: a removed player's starter revealed for the pending
## tick does not resolve and leaves the game at clean-up.
func test_remove_after_reveal_starter_leaves() -> bool:
	var m = Match.create(3, "blank", 10)
	m.start_turn()
	for i in range(3):
		m.seal_plan(i, [true, true, false])
	m.resolve_turn()
	for i in range(3):
		m.reveal_slot(i, FA)
	m.resolve_turn()
	check_eq(m.reveal_slot(1, HOLD), "", "p1 reveals tick 1")
	var pos1: Vector2i = m.players[1].pos
	check_eq(m.remove_player(1), "", "remove p1 before tick 1")
	check_eq(m.players[1].plan, [FA, HOLD, ""], "the revealed card stays on the mat")
	check_eq(m.players[1].played, [FA, HOLD], "and counts as played")
	check(m.players[1].hand.is_empty(), "the hand leaves the game")
	check_eq(m.player_view(-1)["players"][1]["slots_filled"], [true, true, false], "public mat")
	m.reveal_slot(0, HOLD)
	m.reveal_slot(2, HOLD)
	var ev: Array = m.resolve_turn()
	check(not ev.any(func(e): return e.get("player", -1) == 1), "its card does not resolve")
	check_eq(m.players[1].pos, pos1, "the removed ship takes no part")
	check_eq(m.phase, Match.Phase.MARKET, "turn resolved")
	var disc_before: Array = m.market_discard.duplicate()
	m.end_turn()
	check(m.players[1].hand.is_empty() and m.players[1].played.is_empty(), "its starters leave the game")
	check_eq(m.market_discard.size(), disc_before.size(), "starters never reach the market discard")
	_replays(m, "revealed starter")
	return true


## The removed player was the only boarder: after the removal no disclosure
## is needed (whether or not the victim had already disclosed) and tick 0
## resolves without a steal; the victim's later reveals are unconstrained.
func test_remove_the_only_boarder() -> bool:
	for disclose_first in [false, true]:
		var label := "only boarder, disclosed first: %s" % str(disclose_first)
		var hand2 := [HOLD, FA]
		var m = _kick_match(hand2)
		m.seal_plan(0, [true, true, false])
		m.seal_plan(1, [true, false, false])
		m.seal_plan(2, [true, false, false])
		m.resolve_turn()
		m.reveal_slot(0, HOLD)
		m.reveal_slot(1, BPP)
		m.reveal_slot(2, HOLD)
		check_eq(m.steals_needed(), [0], label + ": p0 must disclose")
		if disclose_first:
			check_eq(m.disclose_steal(0, m.steal_disclosure(0, [HOLD, FA, ""])), "", label + ": disclosed")
		check_eq(m.remove_player(1), "", label + ": remove p1")
		check_eq(m.steals_needed(), [], label + ": no disclosure needed any more")
		check_eq(m.disclose_error(0, []), "No steal disclosure is needed from this player", label + ": none accepted")
		var ev: Array = m.resolve_turn()
		check_eq(_steals(ev), [], label + ": no steal")
		check_eq(m.next_tick(), 1, label + ": tick 0 resolved")
		check_eq(m.reveal_slot(0, FA), "", label + ": p0 reveals tick 1 freely")
		m.resolve_turn()
		check_eq(m.phase, Match.Phase.MARKET, label + ": turn resolved")
		_replays_arranged(m, label, hand2)
	return true


## The removed player was a victim that had disclosed: its disclosure (and
## every other one of the tick) is dropped; no steal is taken from it, and
## the tick equals the whole-plan game in which it was removed before.
func test_remove_a_victim_that_disclosed() -> bool:
	var m = _kick_match()
	m.seal_plan(0, [true, true, false])
	m.seal_plan(1, [true, false, false])
	m.seal_plan(2, [true, false, false])
	m.resolve_turn()
	m.reveal_slot(0, HOLD)
	m.reveal_slot(1, BPP)
	m.reveal_slot(2, BPS)
	check_eq(m.disclose_steal(0, m.steal_disclosure(0, [HOLD, FA, ""])), "", "p0 discloses")
	check_eq(m.remove_player(0), "", "remove the victim")
	check_eq(m.to_dict()["sealed"]["disclosed"], [], "its disclosure is dropped")
	check_eq(m.players[0].plan, [HOLD, "", ""], "its revealed card stays on the mat")
	check_eq(m.players[0].played, [HOLD], "and counts as played")
	var ev: Array = m.resolve_turn()
	check(not _steals(ev).any(func(e): return e["from"] == 0), "nothing is taken from a removed ship")
	check(not ev.any(func(e): return e.get("player", -1) == 0), "the removed ship takes no part")
	var ref: Array = _whole_plan_ref(0, {1: [BPP, "", ""], 2: [BPS, "", ""]})
	check_eq(JSON.stringify(Match.to_json_safe(m.events_for(-1, ev))),
		JSON.stringify(Match.to_json_safe(ref[0].events_for(-1, ref[1]))), "tick events equal the whole-plan game")
	for i in [1, 2]:
		check_eq(JSON.stringify(m.players[i].to_dict()), JSON.stringify(ref[0].players[i].to_dict()),
			"p%d as in the whole-plan game" % i)
	check_eq(m.phase, Match.Phase.MARKET, "turn resolved")
	m.end_turn()
	check(m.players[0].hand.is_empty() and m.players[0].played.is_empty(), "its starter left the game")
	_replays_arranged(m, "victim removed after disclosing")
	return true
