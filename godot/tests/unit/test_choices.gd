extends "res://tests/test_case.gd"
## Player choices: Intercepted Signals (spy), Change Orders (replan) and
## Refit (scrap). See docs/RULES.md "Choices" and Match.answer_choice().

const RandomBot = preload("res://scripts/ai/random_bot.gd")

const SPY := "intercepted_signals__hp"
const SPY_2 := "intercepted_signals__hs"
const REPLAN := "change_orders__gp"
const SCRAP := "refit__hp"
# Known starter hand (unique ids) so tests control every card.
const A := "heave_to__hold"
const B := "full_ahead__s2"
const C := "bear_to_port__gp"
const D := "bear_to_starboard__gs"
const E := "come_about_starboard__hs"


## Takes a market card out of the market (deck or row) so it exists once.
func _take(m, id: String) -> String:
	m.market_deck.erase(id)
	m.market_row.erase(id)
	return id


## n-player match on the blank map, ships far apart; every hand is set to
## [A, B, C, D, E] plus the given extra market cards, then plans are submitted.
func _setup(plans: Array, extras: Array = [], player_count: int = 2):
	var m = Match.create(player_count, "blank", 21)
	var spots := [Vector2i(-4, 2), Vector2i(4, -2), Vector2i(0, 5)]
	for i in range(player_count):
		m.place(i, spots[i], 0)
	m.start_turn()
	for i in range(player_count):
		var p = m.players[i]
		p.hand = [A, B, C, D, E]
		if i < extras.size():
			for id in extras[i]:
				p.hand.append(_take(m, id))
		check_eq(m.submit_plan(i, plans[i]), "", "plan %d accepted" % i)
	return m


func _types(events: Array) -> Array:
	var out := []
	for e in events:
		out.append(e["type"])
	return out


func _first(events: Array, type: String) -> Dictionary:
	for e in events:
		if e["type"] == type:
			return e
	return {}


func _reveal(events: Array, tick: int, player: int) -> String:
	for e in events:
		if e["type"] == "reveal" and e["tick"] == tick and e["player"] == player:
			return e["card"]
	return "?"


# ---------------------------------------------------------------- Spy

func test_spy_look_then_swap() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	var ev: Array = m.resolve_turn()
	check(m.is_choosing(), "paused after tick 1")
	check_eq(_types(ev).count("reveal"), 2, "only tick 1 resolved")
	var nc := _first(ev, "needs_choice")
	check_eq([nc.get("tick"), nc.get("player"), nc.get("kind"), nc.get("card")], [0, 0, "spy", SPY], "needs_choice event")
	var pending: Array = m.pending_choices()
	check_eq(pending.size(), 1, "one pending choice")
	check_eq(pending[0]["targets"], [1], "can look at the enemy")
	check_eq(pending[0]["swap_slots"], [[1, 2]], "may swap slots 2 and 3")
	check_eq(m.answer_choice(0, {"look": 1}), "", "look accepted")
	var c: Dictionary = m.choice_for(0)
	check_eq(c["seen"], {"target": 1, "card": D, "drift": false}, "sees enemy's next card")
	check_eq(c["stage"], "swap", "now may swap")
	check_eq(m.pending_choices().size(), 1, "still pending until the swap answer")
	check_eq(m.resolve_turn(), [], "cannot continue while a choice is open")
	check_eq(m.answer_choice(0, {"swap": [2, 1]}), "", "swap accepted (any order)")
	check(m.pending_choices().is_empty(), "all answered")
	check_eq(m.players[0].plan, [SPY, A, B], "nothing changes before the next tick")
	ev = m.resolve_turn()
	check(not m.is_choosing(), "turn finished")
	check_eq(m.phase, Match.Phase.MARKET, "market phase")
	check_eq(_types(ev).slice(0, 3), ["choice", "spy_look", "swap"], "choice events first")
	var rec := _first(ev, "choice")
	check_eq(rec["answer"], {"look": 1, "swap": [1, 2]}, "recorded combined answer")
	check_eq(rec["turn"], 1, "turn recorded")
	var look := _first(ev, "spy_look")
	check_eq([look["player"], look["target"], look["card"]], [0, 1, D], "spy_look event")
	check_eq(_first(ev, "swap")["slots"], [1, 2], "swap event")
	check_eq(rec.get("private_to"), 0, "choice record is private to the chooser")
	check_eq(look.get("private_to"), 0, "spy_look is private to the spy")
	check_eq(m.players[0].plan, [SPY, B, A], "plan swapped")
	check_eq(_reveal(ev, 1, 0), B, "tick 2 reveals the swapped-in card")
	check_eq(_reveal(ev, 2, 0), A, "tick 3 reveals the other")
	check(m.history.has(rec), "choice recorded in history")
	return true


func test_spy_look_and_swap_in_one_answer() -> bool:
	var m = _setup([[SPY, A, ""], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"look": 1, "swap": [1, 2]}), "", "combined answer accepted")
	check(m.pending_choices().is_empty(), "done in one answer")
	m.resolve_turn()
	check_eq(m.players[0].plan, [SPY, "", A], "card moved to the empty slot")
	return true


func test_spy_in_tick_2_looks_but_cannot_swap() -> bool:
	var m = _setup([[A, SPY, B], [C, D, ""]], [[SPY]])
	var first: Array = m.resolve_turn()
	check(m.is_choosing(), "paused after tick 2")
	check_eq(_types(first).count("reveal"), 4, "ticks 1 and 2 resolved")
	var c: Dictionary = m.pending_choices()[0]
	check_eq(c["tick"], 1, "tick 2 (index 1)")
	check_eq(c["swap_slots"], [], "only one later card: nothing to swap")
	check(m.answer_choice(0, {"look": 1, "swap": [1, 2]}) != "", "swap rejected")
	check_eq(m.answer_choice(0, {"look": 1}), "", "look accepted")
	check(m.pending_choices().is_empty(), "looking completes the choice")
	check_eq(m.choice_for(0)["seen"], {"target": 1, "card": "", "drift": true}, "empty slot shows drift")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "spy_look")["drift"], true, "spy_look reports drift")
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	return true


func test_spy_in_tick_3_does_nothing() -> bool:
	var m = _setup([[A, B, SPY], [C, D, E]], [[SPY]])
	var ev: Array = m.resolve_turn()
	check(not m.is_choosing(), "no pause")
	check(not _types(ev).has("needs_choice"), "no choice opened")
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	check(m.players[0].played.has(SPY), "card still played (on the mat until clean-up)")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check(m.market_discard.has(SPY), "market discard at clean-up")
	return true


func test_spy_decline() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {}), "", "decline accepted")
	check(m.choice_for(0)["seen"].is_empty(), "declined: saw nothing")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "choice")["answer"], {}, "decline recorded as {}")
	check(not _types(ev).has("spy_look") and not _types(ev).has("swap"), "no effect events")
	check_eq(m.players[0].plan, [SPY, A, B], "plan unchanged")
	return true


func test_spy_look_then_decline_swap() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	m.answer_choice(0, {"look": 1})
	check_eq(m.answer_choice(0, {}), "", "decline the swap")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "choice")["answer"], {"look": 1, "swap": []}, "look and declined swap recorded")
	check(not _types(ev).has("swap"), "no swap")
	check_eq(m.players[0].plan, [SPY, A, B], "plan unchanged")
	return true


func test_spy_invalid_answers_rejected() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""], ["", "", ""]], [[SPY]], 3)
	m.players[2].alive = false  # sunk earlier
	m.resolve_turn()
	check_eq(m.pending_choices()[0]["targets"], [1], "only living enemies are targets")
	check(m.answer_choice(0, {"look": 0}) != "", "cannot look at yourself")
	check(m.answer_choice(0, {"look": 2}) != "", "cannot look at a sunk ship")
	check(m.answer_choice(0, {"look": 7}) != "", "no such player")
	check(m.answer_choice(0, {"look": "1"}) != "", "target must be a number")
	check(m.answer_choice(0, {"swap": [1, 2]}) != "", "must look before swapping")
	check(m.answer_choice(0, {"look": 1, "swap": [0, 1]}) != "", "cannot swap the current tick")
	check(m.answer_choice(0, {"look": 1, "swap": [1, 1]}) != "", "needs two different slots")
	check(m.answer_choice(0, {"look": 1, "swap": [1]}) != "", "needs two slots")
	check(m.answer_choice(0, {"peek": 1}) != "", "unknown field")
	check(m.choice_for(0)["seen"].is_empty(), "rejected answers changed nothing")
	check(m.answer_choice(1, {}) != "", "player 1 has no choice")
	check_eq(m.answer_choice(0, {"look": 1.0}), "", "JSON-style float index accepted")
	check(m.answer_choice(0, {"look": 1}) != "", "cannot look twice")
	check_eq(m.answer_choice(0, {}), "", "decline swap")
	check(m.answer_choice(0, {"swap": [1, 2]}) != "", "answered choices are locked")
	m.resolve_turn()
	check(m.answer_choice(0, {}) != "", "no choices outside a pause")
	return true


# ---------------------------------------------------------------- Change Orders

func test_replan_replaces_later_card() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	var c: Dictionary = m.pending_choices()[0]
	check_eq(c["kind"], "replan", "replan choice")
	check_eq(c["slots"], [1, 2], "later slots")
	check_eq(c["cards"], [C, D, E], "hand cards not already planned")
	check_eq(m.answer_choice(0, {"slot": 1, "card": E}), "", "replan accepted")
	check_eq(m.players[0].plan, [REPLAN, A, B], "nothing changes before the next tick")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "replan"), {"type": "replan", "tick": 0, "player": 0, "slot": 1, "card": E, "private_to": 0}, "replan event")
	check_eq(_reveal(ev, 1, 0), E, "new card revealed in tick 2")
	var p0 = m.players[0]
	check(p0.hand.has(A), "replaced card went back to hand")
	check(p0.played.has(E) and not p0.played.has(A), "new card played instead")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check(p0.hand.has(A), "returned card stays in hand at clean-up (rules v0.26)")
	check(p0.hand.has(E), "played starter back in hand at clean-up")
	check(p0.played.is_empty(), "command mat cleared")
	return true


## Rules v0.22: using Change Orders is public (which slot), the card is not.
func test_replan_slot_event_is_public_without_card() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"slot": 2, "card": E}), "", "replan accepted")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "replan_slot"), {"type": "replan_slot", "tick": 0, "player": 0, "slot": 2},
		"public replan_slot event")
	var theirs: Array = m.events_for(1, ev)
	check_eq(_first(theirs, "replan_slot"), {"type": "replan_slot", "tick": 0, "player": 0, "slot": 2},
		"the other player sees it")
	check(not _types(theirs).has("replan"), "private replan event filtered out")
	for e in theirs:
		if e["type"] in ["replan_slot", "choice", "replan"]:
			check(not e.has("card"), "no card id in %s" % e["type"])
	check(_first(m.events_for(-1, ev), "replan_slot").size() > 0, "spectators see it too")
	return true


## Declining Change Orders emits no public event.
func test_replan_decline_has_no_public_event() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	m.answer_choice(0, {})
	var ev: Array = m.resolve_turn()
	check(not _types(ev).has("replan_slot"), "no replan_slot when declined")
	return true


func test_replan_fills_empty_slot() -> bool:
	var m = _setup([[REPLAN, A, ""], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"slot": 2.0, "card": C}), "", "fill empty slot (float slot ok)")
	var ev: Array = m.resolve_turn()
	check_eq(_reveal(ev, 2, 0), C, "filled slot is played")
	check_eq(_first(ev, "choice")["answer"], {"slot": 2, "card": C}, "answer normalised to int")
	return true


func test_replan_in_tick_3_does_nothing() -> bool:
	var m = _setup([[A, B, REPLAN], [C, D, ""]], [[REPLAN]])
	var ev: Array = m.resolve_turn()
	check(not m.is_choosing(), "no pause")
	check(not _types(ev).has("needs_choice"), "no choice opened")
	return true


func test_replan_in_tick_2_only_slot_3() -> bool:
	var m = _setup([[A, REPLAN, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check(m.is_choosing(), "choice after tick 2")
	check_eq(m.pending_choices()[0]["slots"], [2], "only slot 3")
	check(m.answer_choice(0, {"slot": 1, "card": C}) != "", "cannot replan the current slot")
	return true


func test_replan_decline() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {}), "", "decline")
	var ev: Array = m.resolve_turn()
	check(not _types(ev).has("replan"), "no replan event")
	check_eq(m.players[0].plan, [REPLAN, A, B], "plan unchanged")
	return true


func test_replan_invalid_answers_rejected() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check(m.answer_choice(0, {"slot": 0, "card": C}) != "", "not the current slot")
	check(m.answer_choice(0, {"slot": 3, "card": C}) != "", "no slot 4")
	check(m.answer_choice(0, {"slot": 1, "card": B}) != "", "card already planned later")
	check(m.answer_choice(0, {"slot": 1, "card": REPLAN}) != "", "card just played")
	check(m.answer_choice(0, {"slot": 1, "card": "heavy_broadside__hold"}) != "", "card not in hand")
	check(m.answer_choice(0, {"slot": 1, "card": ""}) != "", "cannot replace with a drift")
	check(m.answer_choice(0, {"slot": 1}) != "", "needs a card")
	check(m.answer_choice(0, {"card": C}) != "", "needs a slot")
	check(m.answer_choice(0, {"slot": 1, "card": C, "x": 1}) != "", "unknown field")
	check_eq(m.pending_choices().size(), 1, "still pending")
	return true


# ---------------------------------------------------------------- Refit

func test_scrap_starter_card_leaves_game() -> bool:
	var m = _setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	var c: Dictionary = m.pending_choices()[0]
	check_eq(c["cards"], [B, C, D, E], "cards in hand, not planned")
	check_eq(m.answer_choice(0, {"card": D}), "", "scrap accepted")
	check(m.players[0].hand.has(D), "nothing changes before the next tick")
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "scrap"), {"type": "scrap", "tick": 0, "player": 0, "card": D, "private_to": 0}, "scrap event")
	check_eq(m.scrapped, [D], "in the scrapped pile")
	var p0 = m.players[0]
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check(not p0.hand.has(D), "not in hand")
	check_eq(p0.hand.size(), 4, "B, C, E and A (played, returned): no D")
	check(m.market_discard.has(SCRAP), "the Refit card itself was played normally")
	# Rules v0.26: a scrapped starter is gone for good; it never comes back.
	for _t in range(3):
		m.start_turn()
		check(not p0.hand.has(D), "turn %d: D still gone" % m.turn)
		m.submit_plan(0, [A, B, ""])
		m.submit_plan(1, ["", "", ""])
		m.resolve_turn()
		for i in m.shopping_order():
			m.finish_shopping(i)
		m.end_turn()
		check(not p0.hand.has(D), "after clean-up: D still gone")
		check(p0.hand.has(A) and p0.hand.has(B), "played starters came back")
	check_eq(m.public_holdings(1)[0]["unknown_removed"], 1, "the other player knows one card was scrapped")
	check_eq(m.public_holdings(0)[0]["scrapped"], [D], "the owner knows which")
	return true


func test_scrap_market_card_never_returns_to_market() -> bool:
	var m = _setup([[SCRAP, "", ""], [C, D, ""]], [[SCRAP, "raking_pass_port__gp"]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"card": "raking_pass_port__gp"}), "", "scrap a market card")
	m.resolve_turn()
	check_eq(m.scrapped, ["raking_pass_port__gp"], "scrapped")
	check(not m.market_discard.has("raking_pass_port__gp"), "not in the market discard")
	# Force a market reshuffle: the scrapped card must not come back.
	m.market_discard.append_array(m.market_deck)
	m.market_deck = []
	var shopper: int = m.current_shopper()
	m.players[shopper].coin = 99
	check_eq(m.buy(shopper, 0), "", "buy")
	check(not m.market_deck.has("raking_pass_port__gp") and not m.market_row.has("raking_pass_port__gp"), "never returns")
	return true


func test_scrap_cannot_take_planned_card() -> bool:
	var m = _setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check(m.answer_choice(0, {"card": A}) != "", "card face down in a later slot is not in hand")
	check(m.answer_choice(0, {"card": SCRAP}) != "", "the played Refit is not in hand")
	check(m.answer_choice(0, {"card": "nope"}) != "", "unknown card")
	check(m.answer_choice(0, {"card": 3}) != "", "card must be an id")
	return true


func test_scrap_decline() -> bool:
	var m = _setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {}), "", "decline")
	var ev: Array = m.resolve_turn()
	check(not _types(ev).has("scrap"), "no scrap event")
	check(m.scrapped.is_empty(), "nothing scrapped")
	check_eq(m.players[0].hand, [B, C, D, E], "hand unchanged (A was played)")
	return true


func test_scrap_in_tick_3_works() -> bool:
	var m = _setup([[A, B, SCRAP], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check(m.is_choosing(), "paused after tick 3")
	check(m.current_shopper() == -1, "no shopping while choosing")
	check_eq(m.answer_choice(0, {"card": E}), "", "scrap")
	var ev: Array = m.resolve_turn()
	check_eq(_types(ev), ["choice", "scrap", "scrapped"], "only the choice events remain")
	check_eq(m.phase, Match.Phase.MARKET, "market phase")
	check_eq(m.players[0].coin, 4, "coin counted after the pause (1+2+1)")
	check_eq(m.scrapped, [E], "scrapped")
	return true


func test_no_choice_when_hand_is_empty() -> bool:
	var m = _setup([[SCRAP, A, B], [C, D, ""]], [[SCRAP]])
	m.players[0].hand = [SCRAP, A, B]
	var ev: Array = m.resolve_turn()
	check(not _types(ev).has("needs_choice"), "nothing to scrap: no choice")
	check(not m.is_choosing(), "no pause")
	return true


func test_sunk_ship_gets_no_choice() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(2, -1), 0)
	m.place(2, Vector2i(-5, 5), 0)
	m.start_turn()
	m.players[0].hand.append(_take(m, "heavy_broadside__hold"))
	m.players[1].hand.append(_take(m, SCRAP))
	m.players[1].hull = 1
	m.submit_plan(0, ["heavy_broadside__hold", "", ""])
	m.submit_plan(1, [SCRAP, "", ""])
	m.submit_plan(2, ["", "", ""])
	var ev: Array = m.resolve_turn()
	check(not m.players[1].alive, "player 1 sank in tick 1")
	check(not _types(ev).has("needs_choice"), "a sunk ship makes no choice")
	check(not m.is_choosing(), "no pause")
	return true


# ---------------------------------------------------------------- together

func test_guards_while_choosing() -> bool:
	var m = _setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	var turn: int = m.turn
	check(m.submit_plan(1, ["", "", ""]) != "", "no re-planning mid-turn")
	check_eq(m.current_shopper(), -1, "no shopper mid-turn")
	check(m.buy(0, 0) != "", "no buying mid-turn")
	m.start_turn()  # refused (logs an error)
	m.end_turn()    # refused (logs an error)
	check_eq(m.turn, turn, "turn did not advance")
	check(m.is_choosing(), "still choosing")
	check_eq(m.players[0].hand.size(), 5, "no extra cards drawn")
	return true


func test_two_players_choose_in_same_tick() -> bool:
	# Player 0 spies on player 1 while player 1 re-plans its next card.
	var m = _setup([[SPY, A, B], [REPLAN, C, ""]], [[SPY], [REPLAN]])
	m.resolve_turn()
	var pending: Array = m.pending_choices()
	check_eq(pending.size(), 2, "two choices")
	check_eq([pending[0]["player"], pending[1]["player"]], [0, 1], "ordered by player")
	# Player 1 answers first; player 0 must still see the old card.
	check_eq(m.answer_choice(1, {"slot": 1, "card": E}), "", "p1 replan")
	check_eq(m.resolve_turn(), [], "waits for player 0")
	check_eq(m.answer_choice(0, {"look": 1}), "", "p0 look")
	check_eq(m.choice_for(0)["seen"]["card"], C, "sees the card as planned before anyone's answer")
	check_eq(m.answer_choice(0, {"swap": [1, 2]}), "", "p0 swap")
	var ev: Array = m.resolve_turn()
	check_eq(_reveal(ev, 1, 1), E, "player 1's re-plan took effect")
	check_eq(_reveal(ev, 1, 0), B, "player 0's swap took effect")
	var who := []
	for e in ev:
		if e["type"] == "choice":
			who.append(e["player"])
	check_eq(who, [0, 1], "answers applied in player order")
	return true


## Plays a full match with RandomBot plans and random answers. If `answers`
## is given (history "choice" records), they are fed back instead, one record
## per pending_choices() entry. With spy_look_decline, the first living player
## gets a Spy (taken from the market deck or discard, when one is there) and
## plays it in tick 1 every turn, and every Spy looks at its first target and
## then declines the swap (the two-call path). Pass the same flag when replaying.
func _play(match_seed: int, answers: Array = [], spy_look_decline: bool = false) -> Dictionary:
	var m = Match.create(3, "map1", match_seed)
	var bot_rng := RandomNumberGenerator.new()
	bot_rng.seed = match_seed * 31
	var ans_rng := RandomNumberGenerator.new()
	ans_rng.seed = match_seed * 57
	var queue := answers.duplicate()
	for _turn in range(30):
		if m.is_over():
			break
		m.start_turn()
		for p in m.alive_players():
			m.submit_plan(p.index, RandomBot.plan(m, p.index, bot_rng))
		if spy_look_decline:
			var p0 = m.alive_players()[0]
			for id in [SPY, SPY_2]:
				if m.market_deck.has(id) or m.market_discard.has(id):
					m.market_deck.erase(id)
					m.market_discard.erase(id)
					p0.hand.append(id)
					var plan: Array = p0.plan.duplicate()
					plan[0] = id
					check_eq(m.submit_plan(p0.index, plan), "", "forced Spy plan")
					break
		m.resolve_turn()
		while m.is_choosing():
			if answers.is_empty():
				for c in m.pending_choices():
					var ans := random_answer(c, ans_rng)
					if spy_look_decline and c["kind"] == "spy":
						ans = {"look": c["targets"][0]} if c["stage"] == "look" else {}
					check_eq(m.answer_choice(c["player"], ans), "", "random answer legal")
			else:
				for c in m.pending_choices():
					if queue.is_empty():
						check(false, "ran out of recorded answers")
						break
					var rec: Dictionary = queue.pop_front()
					check_eq(rec["player"], c["player"], "replay answers in order")
					check_eq(m.answer_choice(c["player"], rec["answer"]), "", "recorded answer replays")
				if not m.pending_choices().is_empty():
					check(false, "one record per choice must complete it")
					return {}
			m.resolve_turn()
		if m.is_over():
			break
		while m.current_shopper() != -1:
			RandomBot.shop(m, m.current_shopper(), bot_rng)
		m.end_turn()
	var state := {"history": m.history, "scrapped": m.scrapped, "row": m.market_row,
		"deck": m.market_deck, "mdiscard": m.market_discard, "turn": m.turn, "players": []}
	for p in m.players:
		state["players"].append(p.to_dict())
	return state


func _choice_records(state: Dictionary) -> Array:
	var out := []
	for e in state["history"]:
		if e["type"] == "choice":
			out.append(e)
	return out


func test_same_seed_same_answers_same_game() -> bool:
	var kinds := {}
	var total := 0
	# The first six seeds always run; more are tried only until the games have
	# exercised enough choices (how many each seed reaches depends on the rules,
	# e.g. shorter games at 8 hull since v0.24).
	var seeds: Array = [2, 5, 6, 8, 10, 12]
	for extra in range(13, 40):
		seeds.append(extra)
	for match_seed in seeds:
		if match_seed > 12 and total >= 10 and kinds.size() == 3:
			break
		var a := _play(match_seed)
		var b := _play(match_seed)
		var recs := _choice_records(a)
		total += recs.size()
		for r in recs:
			kinds[r["kind"]] = true
		check_eq(JSON.stringify(a), JSON.stringify(b), "identical games (seed %d)" % match_seed)
		# Replay: feed the recorded answers back (through JSON, as a save file would).
		var parsed: Array = JSON.parse_string(JSON.stringify(recs))
		var c := _play(match_seed, parsed)
		check_eq(JSON.stringify(c), JSON.stringify(a), "replaying recorded answers gives the same game (seed %d)" % match_seed)
	check(total >= 10, "the games exercised choices (%d)" % total)
	var k := kinds.keys()
	k.sort()
	check_eq(k, ["replan", "scrap", "spy"], "every kind of choice was exercised")
	return true


## Deliberately drives the look-then-decline Spy path through whole games and
## replays them from the history records alone (via JSON, as a save file).
func test_replay_spy_look_then_decline_full_games() -> bool:
	var declined := 0
	for match_seed in [2, 5, 6, 8, 10, 12]:
		var a := _play(match_seed, [], true)
		var recs := _choice_records(a)
		for r in recs:
			if r["kind"] == "spy" and r["answer"].has("look") and r["answer"].get("swap") == []:
				declined += 1
		var parsed: Array = JSON.parse_string(JSON.stringify(recs))
		var c := _play(match_seed, parsed, true)
		check_eq(JSON.stringify(c), JSON.stringify(a), "replay identical (seed %d)" % match_seed)
	check(declined >= 3, "games exercised look-then-decline (%d)" % declined)
	return true


# ---------------------------------------------------------------- review fixes

func test_spy_look_then_decline_replays_from_history() -> bool:
	var plans := [[SPY, A, B], [C, D, ""]]
	var m = _setup(plans, [[SPY]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"look": 1}), "", "look")
	check_eq(m.answer_choice(0, {}), "", "decline the swap")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	var recs := []
	for e in m.history:
		if e["type"] == "choice":
			recs.append(e)
	check_eq(recs.size(), 1, "one choice record")
	check_eq(recs[0]["answer"], {"look": 1, "swap": []}, "declined swap recorded explicitly")
	var parsed: Array = JSON.parse_string(JSON.stringify(recs))
	var r = _setup(plans, [[SPY]])
	r.resolve_turn()
	var calls := 0
	while r.is_choosing() and calls < 10:
		for c in r.pending_choices():
			var rec: Dictionary = parsed.pop_front()
			check_eq(r.answer_choice(c["player"], rec["answer"]), "", "record replays")
			calls += 1
		check(r.pending_choices().is_empty(), "one call per record completes the choice")
		if not r.pending_choices().is_empty():
			return true
		r.resolve_turn()
	check_eq(calls, 1, "exactly one answer_choice() call")
	check(parsed.is_empty(), "all records used")
	check_eq(JSON.stringify(r.history), JSON.stringify(m.history), "identical history")
	for i in range(2):
		check_eq(JSON.stringify(r.players[i].to_dict()), JSON.stringify(m.players[i].to_dict()), "identical player %d" % i)
	return true


func test_spy_explicit_no_swap_forms() -> bool:
	# Look and decline in one answer, with [] and with null.
	for no_swap in [[], null]:
		var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
		m.resolve_turn()
		check_eq(m.answer_choice(0, {"look": 1, "swap": no_swap}), "", "look + no swap (%s)" % str(no_swap))
		check(m.pending_choices().is_empty(), "completed in one call")
		var ev: Array = m.resolve_turn()
		check_eq(_first(ev, "choice")["answer"], {"look": 1, "swap": []}, "normalised record")
		check(not _types(ev).has("swap"), "no swap event")
		check_eq(m.players[0].plan, [SPY, A, B], "plan unchanged")
	# Second-stage {"swap": []} declines too.
	var m2 = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m2.resolve_turn()
	m2.answer_choice(0, {"look": 1})
	check_eq(m2.answer_choice(0, {"swap": []}), "", "swap [] after the look")
	check(m2.pending_choices().is_empty(), "completed")
	# Tick 2 Spy (no swap possible): the record has no "swap" field.
	var m3 = _setup([[A, SPY, B], [C, D, ""]], [[SPY]])
	m3.resolve_turn()
	check_eq(m3.answer_choice(0, {"look": 1, "swap": []}), "", "no swap accepted when none is possible")
	var ev3: Array = m3.resolve_turn()
	check_eq(_first(ev3, "choice")["answer"], {"look": 1}, "no swap field when no swap was possible")
	return true


func test_spy_swap_floats_accepted() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"look": 1.0, "swap": [1.0, 2.0]}), "", "JSON floats accepted")
	var ev: Array = m.resolve_turn()
	var a: Dictionary = _first(ev, "choice")["answer"]
	check_eq(a, {"look": 1, "swap": [1, 2]}, "normalised")
	check_eq([typeof(a["swap"][0]), typeof(a["swap"][1])], [TYPE_INT, TYPE_INT], "stored as ints")
	check_eq(m.players[0].plan, [SPY, B, A], "swapped")
	return true


func test_pending_choices_hide_private_fields() -> bool:
	var m = _setup([[SPY, A, B], [C, D, ""]], [[SPY]])
	m.resolve_turn()
	m.answer_choice(0, {"look": 1})
	var pc: Dictionary = m.pending_choices()[0]
	check(not pc.has("seen"), "no seen in pending_choices")
	check(not pc.has("answer"), "no answer in pending_choices")
	check_eq(pc["stage"], "swap", "stage still public")
	check_eq(m.choice_for(0)["seen"]["card"], D, "choice_for keeps seen")
	return true


## Puts an armed mine in front of player 1 (at (4,-2) facing north) and drops
## its hull to 1, so playing B (full ahead) sinks it in that tick.
func _mine_for_p1(m) -> void:
	m.players[1].hull = 1
	m.mines[Vector2i(4, -3)] = {"armed": true, "damage": 3}


func test_choice_card_in_game_ending_tick() -> bool:
	var m = _setup([[SCRAP, A, ""], [B, "", ""]], [[SCRAP]])
	_mine_for_p1(m)
	var ev: Array = m.resolve_turn()
	check(not m.players[1].alive, "player 1 sank in tick 1")
	check(not _types(ev).has("needs_choice"), "no choice once the game is over")
	check_eq(m.phase, Match.Phase.GAME_OVER, "game over")
	check(not m.is_choosing(), "not choosing")
	check(m.pending_choices().is_empty(), "no pending choices")
	check_eq(m.choice_for(0), {}, "no choice for the winner")
	check_eq(m.winners(), [0], "player 0 wins")
	return true


func test_two_pauses_in_one_turn() -> bool:
	var m = _setup([[SPY, SCRAP, A], [C, D, E]], [[SPY, SCRAP]])
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "needs_choice").get("kind"), "spy", "first pause: spy")
	check_eq(_types(ev).count("reveal"), 2, "tick 1 only")
	check_eq(m.answer_choice(0, {"look": 1}), "", "look")
	check_eq(m.choice_for(0)["seen"]["card"], D, "sees tick 2 card")
	check_eq(m.answer_choice(0, {}), "", "decline swap")
	ev = m.resolve_turn()
	check(m.is_choosing(), "paused again after tick 2")
	check_eq(_types(ev).slice(0, 2), ["choice", "spy_look"], "spy applied first")
	check_eq(_types(ev).count("reveal"), 2, "tick 2 only")
	check_eq(_reveal(ev, 1, 0), SCRAP, "Refit played in tick 2")
	var nc := _first(ev, "needs_choice")
	check_eq([nc.get("tick"), nc.get("kind")], [1, "scrap"], "second pause: scrap")
	var pend: Array = m.pending_choices()
	check_eq(pend.size(), 1, "one new choice")
	check_eq(pend[0]["cards"], [B, C, D, E], "free hand cards")
	check_eq(m.choice_for(0).get("kind"), "scrap", "old spy choice replaced")
	check_eq(m.answer_choice(0, {"card": C}), "", "scrap")
	ev = m.resolve_turn()
	check(not m.is_choosing(), "turn finished")
	check_eq(m.phase, Match.Phase.MARKET, "market")
	check_eq(_types(ev).slice(0, 3), ["choice", "scrap", "scrapped"], "scrap applied before tick 3")
	check_eq(_reveal(ev, 2, 0), A, "tick 3 played")
	check_eq(m.scrapped, [C], "scrapped")
	var recs := 0
	for e in m.history:
		if e["type"] == "choice":
			recs += 1
	check_eq(recs, 2, "two choice records")
	return true


func test_spy_target_sunk_this_tick_excluded() -> bool:
	var m = _setup([[SPY, A, B], [B, "", ""], [C, D, ""]], [[SPY]], 3)
	_mine_for_p1(m)
	m.resolve_turn()
	check(not m.players[1].alive, "player 1 sank in tick 1")
	check(m.is_choosing(), "spy choice opened")
	check_eq(m.pending_choices()[0]["targets"], [2], "only the surviving enemy")
	check(m.answer_choice(0, {"look": 1}) != "", "cannot look at the sunk ship")
	check_eq(m.answer_choice(0, {"look": 2}), "", "look at player 2")
	check_eq(m.choice_for(0)["seen"]["card"], D, "sees player 2's next card")
	return true


func test_finish_shopping_guarded() -> bool:
	var m = _setup([[SCRAP, A, ""], [C, D, ""]], [[SCRAP]])
	m.resolve_turn()
	check(m.is_choosing(), "choosing")
	check(m.finish_shopping(0) != "", "refused while choosing")
	check(m.finish_shopping(1) != "", "refused while choosing")
	m.answer_choice(0, {})
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "market")
	var order: Array = m.shopping_order()
	check_eq(m.current_shopper(), order[0], "nobody skipped shopping")
	check_eq(m.finish_shopping(order[0]), "", "allowed in the market")
	check_eq(m.current_shopper(), order[1], "next shopper")
	m.finish_shopping(order[1])
	m.end_turn()
	check(m.finish_shopping(0) != "", "refused while planning")
	return true
