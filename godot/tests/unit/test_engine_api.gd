extends "res://tests/test_case.gd"
## Engine/API helpers for the UI (no rules change): the public `scrapped`
## event, move-event `push_blocked`, Match.buy_error(), preview `steam_cells`
## and Match.plan_after_answer().
## Hex directions: 0 N (0,-1), 1 NE (1,-1), 2 SE (1,0), 3 S (0,1), 4 SW (-1,1), 5 NW (-1,0).

const SPY := "intercepted_signals__hp"
const REPLAN := "change_orders__gp"
const SCRAP := "refit__hp"
const HOLD := "heave_to__hold"
const S2 := "full_ahead__s2"
const STEAM := "head_of_steam__gp"
const STEAM_S := "head_of_steam__gs"
const A := "heave_to__hold"
const B := "full_ahead__s2"
const C := "bear_to_port__gp"
const D := "bear_to_starboard__gs"
const E := "come_about_starboard__hs"
const FAR := Vector2i(0, 6)


## 2 players on the blank map, hands set to [A..E] + extras, plans submitted.
func _choice_setup(plans: Array, extras: Array = []):
	var m = Match.create(2, "blank", 21)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	for i in range(2):
		var p = m.players[i]
		p.hand = [A, B, C, D, E]
		if i < extras.size():
			for id in extras[i]:
				m.market_deck.erase(id)
				m.market_row.erase(id)
				p.hand.append(id)
		check_eq(m.submit_plan(i, plans[i]), "", "plan %d accepted" % i)
	return m


func _of_type(events: Array, type: String) -> Array:
	return events.filter(func(e): return e["type"] == type)


func _move_of(events: Array, player: int) -> Dictionary:
	for e in events:
		if e["type"] == "move" and e["player"] == player:
			return e
	return {}


# ---------------------------------------------------------------- 1. scrapped

func test_refit_emits_public_scrapped_event() -> bool:
	var m = _choice_setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"card": D}), "", "scrap accepted")
	var ev: Array = m.resolve_turn()
	var types: Array = ev.map(func(e): return e["type"])
	var k: int = types.find("scrap")
	check(k >= 0 and k + 1 < types.size() and types[k + 1] == "scrapped", "scrapped right after scrap")
	check_eq(_of_type(ev, "scrapped"), [{"type": "scrapped", "tick": 0, "player": 0}], "public event, no card")
	for viewer in [1, -1]:
		var seen: Array = m.events_for(viewer, ev)
		check_eq(_of_type(seen, "scrapped"), [{"type": "scrapped", "tick": 0, "player": 0}],
			"viewer %d sees that a card was scrapped" % viewer)
		check(_of_type(seen, "scrap").is_empty(), "viewer %d does not see the private scrap" % viewer)
		for e in _of_type(seen, "scrapped"):
			check(not e.has("card"), "no card field")
	check_eq(_of_type(m.history, "scrapped").size(), 1, "in history too")
	return true


func test_refit_decline_has_no_scrapped_event() -> bool:
	var m = _choice_setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {}), "", "decline")
	var ev: Array = m.resolve_turn()
	check(_of_type(ev, "scrapped").is_empty(), "no scrapped event on decline")
	check(_of_type(m.history, "scrapped").is_empty(), "none in history")
	return true


# ---------------------------------------------------------------- 2. push_blocked

func test_move_push_blocked_island_and_edge() -> bool:
	# Ordinary push: "".
	var m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	var ev := run_tick(m, ["", HOLD])
	check_eq(_move_of(ev, 0)["push_blocked"], "", "completed push")
	check_eq(_move_of(ev, 1)["push_blocked"], "", "no current")
	# Island stops the push.
	m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	m.board.terrain[Vector2i(1, -1)] = {"kind": "island", "dir": 0}
	ev = run_tick(m, ["", HOLD])
	check_eq(_move_of(ev, 0)["push_blocked"], "island", "island stopped the push")
	check_eq(_move_of(ev, 0)["pushed"], false, "not pushed")
	check_eq(m.players[0].hull, 11, "took 1")
	# Board edge stops the push.
	m = duel(Vector2i(0, -6), 0, FAR, 0)
	m.board.terrain[Vector2i(0, -7)] = {"kind": "current", "dir": 0}
	ev = run_tick(m, ["", HOLD])
	check_eq(_move_of(ev, 0)["push_blocked"], "edge", "edge stopped the push")
	check_eq(m.players[0].hull, 11, "took 1")
	# A push stopped by another ship (push collision) is not push_blocked.
	m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}
	ev = run_tick(m, ["", HOLD])
	check_eq(_move_of(ev, 0)["push_blocked"], "", "push collision is not terrain")
	# A maneuver stopped by an island (not a push) is not push_blocked either.
	m = duel(Vector2i.ZERO, 0, FAR, 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "island", "dir": 0}
	ev = run_tick(m, ["", HOLD])
	check_eq(_move_of(ev, 0)["push_blocked"], "", "maneuver blocked, no push")
	return true


## B (p1) ends on a current pointing into an island while A (p0) is pushed
## into B's hex. Core deals B the island 1 + collision 1, so B's move says
## push_blocked "island"; A's push was stopped by a ship, so A's says "".
func test_move_push_blocked_island_ship_also_hit_by_push() -> bool:
	var m = duel(Vector2i.ZERO, 0, Vector2i(1, -1), 0)
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}  # A -> (1,-1)
	m.board.terrain[Vector2i(1, -1)] = {"kind": "current", "dir": 1}  # B -> (2,-2)
	m.board.terrain[Vector2i(2, -2)] = {"kind": "island", "dir": 0}
	var ev := run_tick(m, ["", HOLD])
	check_eq(m.players[1].hull, 10, "B: island 1 + collision 1")
	check_eq(m.players[0].hull, 11, "A: collision 1")
	check_eq(_move_of(ev, 1)["push_blocked"], "island", "B's push stopped by the island")
	check_eq(_move_of(ev, 1)["pushed"], false, "B not pushed")
	check_eq(_move_of(ev, 0)["push_blocked"], "", "A stopped by a ship, not terrain")
	check_eq(_move_of(ev, 0)["pushed"], false, "A not pushed")
	return true


# ---------------------------------------------------------------- 3. buy_error

func test_buy_error_matches_buy_without_side_effects() -> bool:
	var m = Match.create(3, "blank", 3)
	check_eq(m.buy_error(0, 0), "Not the market phase", "planning")
	m.start_turn()
	for i in range(3):
		m.submit_plan(i, ["", "", ""])
	m.resolve_turn()
	var shopper: int = m.current_shopper()
	var other: int = m.shopping_order()[1]
	m.players[shopper].coin = 0
	var cases := [[other, 0], [shopper, -1], [shopper, m.market_row.size()], [shopper, 0]]
	for c in cases:
		var before: Dictionary = m.to_dict()
		var err: String = m.buy_error(c[0], c[1])
		check(err != "", "case %s refused" % str(c))
		check(m.to_dict() == before, "buy_error changed nothing (%s)" % str(c))
		check_eq(m.buy(c[0], c[1]), err, "same text as buy() for %s" % str(c))
	check_eq(m.buy_error(other, 0), "Not your turn to shop", "wrong shopper")
	check_eq(m.buy_error(shopper, 99), "No card there", "bad row")
	check_eq(m.buy_error(shopper, 0), "Not enough coin", "too poor")
	m.players[shopper].coin = 99
	var before: Dictionary = m.to_dict()
	var n_actions: int = m.actions.size()
	check_eq(m.buy_error(shopper, 0), "", "would succeed")
	check(m.to_dict() == before, "a successful check changes nothing")
	check_eq(m.actions.size(), n_actions, "not logged")
	check_eq(m.buy(shopper, 0), "", "and buy() succeeds")
	check_eq(m.actions.size(), n_actions + 1, "the buy is logged")
	return true


# ---------------------------------------------------------------- 4. steam_cells

func test_preview_steam_cells() -> bool:
	var m = Match.create(2, "blank", 5)
	m.place(0, Vector2i(0, 3), 0)
	m.place(1, Vector2i(6, -6), 0)
	m.start_turn()
	var pv: Array = m.preview_plan(0, [STEAM, STEAM_S, S2])
	check_eq(pv[0]["steam_cells"], [], "no bonus yet")
	check_eq(pv[1]["steam_cells"], [pv[1]["path"][2]], "GS +1: the hex after the card's own move")
	check_eq(pv[2]["steam_cells"], [pv[2]["path"][3]], "S2 +1: the third hex")
	check(pv[2]["steam_cells"].is_typed() and pv[2]["steam_cells"].get_typed_builtin() == TYPE_VECTOR2I, "typed Array[Vector2i]")
	# Stored bonus on S2 from (0,3) north: (0,2), (0,1), then steam hex (0,0).
	m.players[0].status["head_of_steam"] = 1
	pv = m.preview_plan(0, [S2, "", ""])
	check_eq(pv[0]["steam_cells"], [Vector2i(0, 0)], "the extra hex")
	check_eq(pv[1]["steam_cells"], [], "bonus used up")
	# Island on the steam hex: the bonus is lost.
	m.board.terrain[Vector2i(0, 0)] = {"kind": "island", "dir": 0}
	pv = m.preview_plan(0, [S2, "", ""])
	check_eq(pv[0]["steam_cells"], [], "steam hex not entered")
	check_eq(pv[0]["steam_extra"], 1, "bonus was added to steps")
	# Island during the card's own move: lost as well.
	m.board.terrain.erase(Vector2i(0, 0))
	m.board.terrain[Vector2i(0, 1)] = {"kind": "island", "dir": 0}
	pv = m.preview_plan(0, [S2, "", ""])
	check_eq(pv[0]["steam_cells"], [], "stopped before the steam hex")
	# A current push after the steam hex is not a steam cell.
	m.board.terrain.erase(Vector2i(0, 1))
	m.board.terrain[Vector2i(0, 0)] = {"kind": "current", "dir": 2}
	pv = m.preview_plan(0, [S2, "", ""])
	check_eq(pv[0]["steam_cells"], [Vector2i(0, 0)], "steam hex only")
	check_eq(pv[0]["pushed_to"], Vector2i(1, 0), "then pushed")
	# Hold wastes the bonus: no cells.
	m.board.terrain.erase(Vector2i(0, 0))
	pv = m.preview_plan(0, [HOLD, "", ""])
	check_eq(pv[0]["steam_cells"], [], "Hold")
	check_eq(pv[0]["steam_lost"], 1, "wasted")
	return true


# ---------------------------------------------------------------- 5. plan_after_answer

func test_plan_after_answer_replan() -> bool:
	var m = _choice_setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	check_eq(m.plan_after_answer(0, {"slot": 1, "card": E}), [REPLAN, A, B], "no choice open yet: current plan")
	m.resolve_turn()
	var before: Dictionary = m.to_dict()
	var n_actions: int = m.actions.size()
	check_eq(m.plan_after_answer(0, {"slot": 1, "card": E}), [REPLAN, E, B], "Change Orders into slot 2")
	check_eq(m.plan_after_answer(0, {"slot": 2.0, "card": C}), [REPLAN, A, C], "float slot (JSON)")
	check_eq(m.plan_after_answer(0, {}), [REPLAN, A, B], "decline")
	check_eq(m.plan_after_answer(0, {"slot": 0, "card": E}), [REPLAN, A, B], "invalid slot")
	check_eq(m.plan_after_answer(0, {"slot": 1, "card": A}), [REPLAN, A, B], "card already planned")
	check_eq(m.plan_after_answer(1, {"slot": 1, "card": E}), [C, D, ""], "no choice for p1")
	check_eq(m.plan_after_answer(5, {}), [], "bad player index")
	check(m.to_dict() == before, "nothing changed")
	check_eq(m.actions.size(), n_actions, "nothing logged")
	check(not m.choice_for(0)["answered"], "choice still open")
	var predicted: Array = m.plan_after_answer(0, {"slot": 1, "card": E})
	check_eq(m.answer_choice(0, {"slot": 1, "card": E}), "", "answer")
	check_eq(m.plan_after_answer(0, {"slot": 2, "card": C}), [REPLAN, A, B], "answered: current plan")
	m.resolve_turn()
	check_eq(m.players[0].plan, predicted, "applied plan equals the prediction")
	return true


func test_plan_after_answer_spy_swap() -> bool:
	var m = _choice_setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	var before: Dictionary = m.to_dict()
	check_eq(m.plan_after_answer(0, {"look": 1, "swap": [2, 1]}), [SPY, B, A], "look and swap")
	check_eq(m.plan_after_answer(0, {"look": 1}), [SPY, A, B], "look only")
	check_eq(m.plan_after_answer(0, {"look": 1, "swap": []}), [SPY, A, B], "look, no swap")
	check_eq(m.plan_after_answer(0, {"swap": [1, 2]}), [SPY, A, B], "swap before look is invalid")
	check_eq(m.plan_after_answer(0, {"look": 0, "swap": [1, 2]}), [SPY, A, B], "bad target")
	check(m.to_dict() == before, "nothing changed (no look recorded)")
	check_eq(m.choice_for(0)["stage"], "look", "still at the look stage")
	check_eq(m.answer_choice(0, {"look": 1}), "", "look")
	check_eq(m.plan_after_answer(0, {"swap": [1, 2]}), [SPY, B, A], "swap after the look")
	check_eq(m.plan_after_answer(0, {"look": 1, "swap": [1, 2]}), [SPY, A, B], "can't look again")
	check_eq(m.answer_choice(0, {"swap": [1, 2]}), "", "swap")
	m.resolve_turn()
	check_eq(m.players[0].plan, [SPY, B, A], "applied plan equals the prediction")
	return true


func test_plan_after_answer_scrap_keeps_plan() -> bool:
	var m = _choice_setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check_eq(m.plan_after_answer(0, {"card": D}), [SCRAP, A, ""], "Refit doesn't touch the plan")
	check(m.players[0].hand.has(D), "nothing scrapped")
	return true
