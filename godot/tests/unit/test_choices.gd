extends "res://tests/test_case.gd"
## Player choices: Change Orders (replan), the only choice since rules v0.27
## (Intercepted Signals and Refit were cut). See docs/RULES.md "Choices" and
## Match.answer_choice().

const RandomBot = preload("res://scripts/ai/random_bot.gd")

const REPLAN := "change_orders__gp"
const REPLAN_2 := "change_orders__gs"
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


# ---------------------------------------------------------------- no choice

func test_no_choice_when_hand_is_empty() -> bool:
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.players[0].hand = [REPLAN, A, B]
	var ev: Array = m.resolve_turn()
	check(not _types(ev).has("needs_choice"), "no free hand card: no choice")
	check(not m.is_choosing(), "no pause")
	return true


func test_sunk_ship_gets_no_choice() -> bool:
	var m = Match.create(3, "blank", 7)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(2, -1), 0)
	m.place(2, Vector2i(-5, 5), 0)
	m.start_turn()
	m.players[0].hand.append(_take(m, "heavy_broadside__hold"))
	m.players[1].hand.append(_take(m, REPLAN))
	m.players[1].hull = 1
	m.submit_plan(0, ["heavy_broadside__hold", "", ""])
	m.submit_plan(1, [REPLAN, "", ""])
	m.submit_plan(2, ["", "", ""])
	var ev: Array = m.resolve_turn()
	check(not m.players[1].alive, "player 1 sank in tick 1")
	check(not _types(ev).has("needs_choice"), "a sunk ship makes no choice")
	check(not m.is_choosing(), "no pause")
	return true


## Change Orders in tick 3 opens no choice but is still played normally.
func test_replan_in_tick_3_still_played() -> bool:
	var m = _setup([[A, B, REPLAN], [C, D, E]], [[REPLAN]])
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	check(m.players[0].played.has(REPLAN), "card played (on the mat until clean-up)")
	m.finish_shopping(0)
	m.finish_shopping(1)
	m.end_turn()
	check(m.market_discard.has(REPLAN), "market discard at clean-up")
	return true


# ---------------------------------------------------------------- cut choices (v0.27)

## Rules v0.27 cut Intercepted Signals (spy) and Refit (scrap): Change Orders
## is the only choice. Spy / Scrap answers are refused, and a card whose
## action type is "spy" or "scrap" opens no choice and does nothing.
func test_spy_and_scrap_answers_refused() -> bool:
	check_eq(Match.CHOICE_KINDS, ["replan"], "only Change Orders opens a choice")
	var m = _setup([[REPLAN, A, B], [C, D, ""]], [[REPLAN]])
	m.resolve_turn()
	check(m.is_choosing(), "a Change Orders choice is open")
	check_eq(m.choice_for(0).get("kind"), "replan", "replan choice")
	check(not m.choice_for(0).has("seen") and not m.choice_for(0).has("stage"), "no Spy fields")
	var n_actions: int = m.actions.size()
	check(m.answer_choice(0, {"look": 1}) != "", "Spy look refused")
	check(m.answer_choice(0, {"look": 1, "swap": [1, 2]}) != "", "Spy look + swap refused")
	check(m.answer_choice(0, {"swap": [1, 2]}) != "", "Spy swap refused")
	check(m.answer_choice(0, {"card": C}) != "", "Refit scrap answer refused (no slot)")
	check(m.apply_action({"type": "choice", "turn": m.turn, "tick": 0, "player": 0, "kind": "spy",
		"answer": {"look": 1}}) != "", "logged spy choice refused")
	check(m.apply_action({"type": "choice", "turn": m.turn, "tick": 0, "player": 0, "kind": "scrap",
		"answer": {"card": C}}) != "", "logged scrap choice refused")
	check_eq(m.actions.size(), n_actions, "nothing logged")
	check_eq(m.pending_choices().size(), 1, "still pending")
	check_eq(m.plan_after_answer(0, {"look": 1, "swap": [1, 2]}), [REPLAN, A, B], "no Spy swap preview")
	check_eq(m.answer_choice(0, {}), "", "decline still works")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	var view: Dictionary = m.player_view(0)
	check(not view.has("scrapped_count"), "no scrapped_count in the player view")
	check(not view["me"].has("scrapped"), "no me.scrapped")
	check(not view["players"][1].has("unknown_removed"), "no unknown_removed")
	var d: Dictionary = m.to_dict()
	check(not d.has("scrapped") and not d.has("scrapped_by"), "no scrapped / scrapped_by in to_dict()")
	return true


func test_old_spy_and_scrap_action_types_open_no_choice() -> bool:
	for kind in ["spy", "scrap"]:
		var m = _setup([["", "", ""], [C, D, ""]])
		var id := "test_old_%s" % kind
		m.db.cards[id] = {"id": id, "name": id, "doctrine": "Deception", "kind": "market", "maneuver": "HP",
			"action": {"type": kind}, "action_text": "", "rules_text": "", "cost": 2, "coin": 1, "count": 1}
		m.players[0].hand.append(id)
		check_eq(m.submit_plan(0, [id, A, ""]), "", "plan with a %s card" % kind)
		var ev: Array = m.resolve_turn()
		check(not _types(ev).has("needs_choice"), "%s: no choice" % kind)
		check(not m.is_choosing(), "%s: no pause" % kind)
		for t in ["spy_look", "swap", "scrap", "scrapped"]:
			check(not _types(ev).has(t), "%s: no %s event" % [kind, t])
		check_eq(m.players[0].hand, [B, C, D, E], "%s: hand unchanged (A played)" % kind)
	return true


# ---------------------------------------------------------------- together

func test_guards_while_choosing() -> bool:
	var m = _setup([[REPLAN, A, ""], [C, D, ""]], [[REPLAN]])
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
	# Both players re-plan their next card in the same pause.
	var m = _setup([[REPLAN, A, B], [REPLAN_2, C, ""]], [[REPLAN], [REPLAN_2]])
	m.resolve_turn()
	var pending: Array = m.pending_choices()
	check_eq(pending.size(), 2, "two choices")
	check_eq([pending[0]["player"], pending[1]["player"]], [0, 1], "ordered by player")
	# Player 1 answers first; nothing changes until everyone has answered.
	check_eq(m.answer_choice(1, {"slot": 1, "card": E}), "", "p1 replan")
	check_eq(m.resolve_turn(), [], "waits for player 0")
	check_eq(m.players[1].plan, [REPLAN_2, C, ""], "p1's plan unchanged while waiting")
	check_eq(m.answer_choice(0, {"slot": 1, "card": C}), "", "p0 replan")
	var ev: Array = m.resolve_turn()
	check_eq(_reveal(ev, 1, 1), E, "player 1's re-plan took effect")
	check_eq(_reveal(ev, 1, 0), C, "player 0's re-plan took effect")
	var who := []
	for e in ev:
		if e["type"] == "choice":
			who.append(e["player"])
	check_eq(who, [0, 1], "answers applied in player order")
	return true


## Plays a full match with RandomBot plans and random answers. If `answers`
## is given (history "choice" records), they are fed back instead, one record
## per pending_choices() entry.
func _play(match_seed: int, answers: Array = []) -> Dictionary:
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
		m.resolve_turn()
		while m.is_choosing():
			if answers.is_empty():
				for c in m.pending_choices():
					var ans := random_answer(c, ans_rng)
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
	var state := {"history": m.history, "row": m.market_row,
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
	# e.g. shorter games at 8 hull since v0.24, only Change Orders since v0.27).
	var seeds: Array = [2, 5, 6, 8, 10, 12]
	for extra in range(13, 60):
		seeds.append(extra)
	for match_seed in seeds:
		if match_seed > 12 and total >= 10:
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
	check_eq(kinds.keys(), ["replan"], "Change Orders is the only kind of choice")
	return true


# ---------------------------------------------------------------- review fixes

## A Change Orders answer recorded in history replays the choice exactly in
## one answer_choice() call (through JSON, as a save file would).
func test_replan_replays_from_history() -> bool:
	var plans := [[REPLAN, A, B], [C, D, ""]]
	var m = _setup(plans, [[REPLAN]])
	m.resolve_turn()
	check_eq(m.answer_choice(0, {"slot": 2.0, "card": E}), "", "replan (float slot)")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn finished")
	var recs := []
	for e in m.history:
		if e["type"] == "choice":
			recs.append(e)
	check_eq(recs.size(), 1, "one choice record")
	check_eq(recs[0]["answer"], {"slot": 2, "card": E}, "normalised record")
	var parsed: Array = JSON.parse_string(JSON.stringify(recs))
	var r = _setup(plans, [[REPLAN]])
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


func test_pending_choices_hide_private_fields() -> bool:
	var m = _setup([[REPLAN, A, B], [REPLAN_2, C, ""]], [[REPLAN], [REPLAN_2]])
	m.resolve_turn()
	check_eq(m.answer_choice(1, {"slot": 2, "card": D}), "", "p1 answers")
	var pend: Array = m.pending_choices()
	check_eq(pend.size(), 1, "only the unanswered choice is pending")
	var pc: Dictionary = pend[0]
	check_eq(pc["player"], 0, "player 0's choice")
	check(not pc.has("answer"), "no answer in pending_choices")
	check_eq(m.choice_for(1)["answer"], {"slot": 2, "card": D}, "choice_for keeps the answer")
	var others: Array = m.player_view(0)["choices"]
	for c in others:
		check(not c.has("answer") and not c.has("cards"), "player_view choices hold no private fields")
	return true


## Puts an armed mine in front of player 1 (at (4,-2) facing north) and drops
## its hull to 1, so playing B (full ahead) sinks it in that tick.
func _mine_for_p1(m) -> void:
	m.players[1].hull = 1
	m.mines[Vector2i(4, -3)] = {"armed": true, "damage": 3}


func test_choice_card_in_game_ending_tick() -> bool:
	var m = _setup([[REPLAN, A, ""], [B, "", ""]], [[REPLAN]])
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
	var m = _setup([[REPLAN, REPLAN_2, A], [C, D, E]], [[REPLAN, REPLAN_2]])
	var ev: Array = m.resolve_turn()
	check_eq(_first(ev, "needs_choice").get("tick"), 0, "first pause after tick 1")
	check_eq(_types(ev).count("reveal"), 2, "tick 1 only")
	check_eq(m.pending_choices()[0]["cards"], [B, C, D, E], "free hand cards (tick 1)")
	check_eq(m.answer_choice(0, {"slot": 2, "card": B}), "", "slot 3: A -> B")
	ev = m.resolve_turn()
	check(m.is_choosing(), "paused again after tick 2")
	check_eq(_types(ev).slice(0, 3), ["choice", "replan", "replan_slot"], "first answer applied first")
	check_eq(_types(ev).count("reveal"), 2, "tick 2 only")
	check_eq(_reveal(ev, 1, 0), REPLAN_2, "second Change Orders played in tick 2")
	var nc := _first(ev, "needs_choice")
	check_eq([nc.get("tick"), nc.get("kind")], [1, "replan"], "second pause")
	var pend: Array = m.pending_choices()
	check_eq(pend.size(), 1, "one new choice")
	check_eq(pend[0]["slots"], [2], "only slot 3")
	check_eq(pend[0]["cards"], [A, C, D, E], "free hand cards (A is back, B planned)")
	check_eq(m.answer_choice(0, {"slot": 2, "card": C}), "", "slot 3: B -> C")
	ev = m.resolve_turn()
	check(not m.is_choosing(), "turn finished")
	check_eq(m.phase, Match.Phase.MARKET, "market")
	check_eq(_types(ev).slice(0, 3), ["choice", "replan", "replan_slot"], "applied before tick 3")
	check_eq(_reveal(ev, 2, 0), C, "tick 3 played the last re-planned card")
	var recs := 0
	for e in m.history:
		if e["type"] == "choice":
			recs += 1
	check_eq(recs, 2, "two choice records")
	return true


func test_finish_shopping_guarded() -> bool:
	var m = _setup([[REPLAN, A, ""], [C, D, ""]], [[REPLAN]])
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
