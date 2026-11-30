extends "res://tests/test_case.gd"
## Sealed (slot-by-slot) turns, rules v0.29 (docs/ARCHITECTURE.md "Sealed
## turns"): seal_plan(), reveal_slot(), disclose_steal(), sealed Change Orders
## answers, the whole-plan equivalence fuzz, replay, clone_for() and
## state_hash() while slots are sealed, and the validation helpers.

const CardDB = preload("res://scripts/core/card_db.gd")

const HOLD := "heave_to__hold"
const FA := "full_ahead__s2"
const BP := "boarding_party__gp"
const CO := "change_orders__gp"
const M1 := "raking_pass_port__gp"
const M2 := "heavy_broadside__hold"

var _db_cache = null


## The real card database plus 16 cheap (cost 1) copies of Change Orders and
## Boarding Party in the market deck, so random games use them a lot.
func _rich_db():
	if _db_cache != null:
		return _db_cache
	var db = CardDB.load_default()
	for base in ["change_orders__gp", "change_orders__gs", "boarding_party__gp", "boarding_party__gs"]:
		for k in range(4):
			var c: Dictionary = db.cards[base].duplicate(true)
			var id := "%s_x%d" % [base, k]
			c["id"] = id
			c["cost"] = 1
			db.cards[id] = c
			db.market_ids.append(id)
	_db_cache = db
	return db


func _random_plan(m, i: int, rng: RandomNumberGenerator) -> Array:
	var hand: Array = m.players[i].hand.duplicate()
	hand.sort()
	var plan := ["", "", ""]
	for s in range(3):
		if hand.is_empty() or rng.randf() < 0.15:
			continue
		var pick := -1
		for k in range(hand.size()):
			var t: String = m.db.get_card(hand[k])["action"]["type"]
			if (t == "replan" or t == "board") and rng.randf() < 0.6:
				pick = k
				break
		if pick < 0:
			pick = rng.randi_range(0, hand.size() - 1)
		plan[s] = hand[pick]
		hand.remove_at(pick)
	return plan


func _pick_buy(m, i: int, rng: RandomNumberGenerator) -> int:
	if rng.randf() < 0.25:
		return -1
	var ok := []
	for r in range(m.market_row.size()):
		if m.buy_error(i, r) == "":
			ok.append(r)
	if ok.is_empty():
		return -1
	return ok[rng.randi_range(0, ok.size() - 1)]


## State as both paths must agree on it: to_dict() without the logs and the
## sealed bookkeeping; open choices and plans that can stay sealed (sunk
## players, a game that ended mid-turn) are left out.
func _norm(m) -> String:
	var d: Dictionary = m.to_dict()
	for k in ["history", "actions", "sealed", "choices"]:
		d.erase(k)
	for p in d["players"]:
		if not p["alive"] or m.is_over():
			p.erase("plan")
	return JSON.stringify(d)


func _cmp(a, b, label: String) -> void:
	check_eq(_norm(b), _norm(a), label + ": state")
	check_eq(JSON.stringify(Match.to_json_safe(b.events_for(-1, b.history))),
		JSON.stringify(Match.to_json_safe(a.events_for(-1, a.history))), label + ": public history")


## Plays one random game twice with the same cards: A through the whole-plan
## path (submit_plan + resolve_turn), B sealed (seal_plan, reveal_slot per
## tick, disclose_steal, {"slot"} answers). Returns [A, B].
func _dual_game(n: int, map: String, sd: int, stats: Dictionary) -> Array:
	var db = _rich_db()
	var a = Match.create(n, map, sd, db)
	var b = Match.create(n, map, sd, db)
	var rng := RandomNumberGenerator.new()
	rng.seed = sd * 7919 + n
	var tag := "%dp %s seed %d" % [n, map, sd]
	for _turn in range(14):
		if a.is_over():
			break
		a.start_turn()
		b.start_turn()
		if rng.randf() < 0.04:
			var live: Array = a.alive_players()
			var k: int = live[rng.randi_range(0, live.size() - 1)].index
			check_eq(a.remove_player(k), "", tag + ": kick A")
			check_eq(b.remove_player(k), "", tag + ": kick B")
			stats["kicks"] += 1
			if a.is_over():
				_cmp(a, b, tag + " kicked to the end")
				break
		var label := "%s turn %d" % [tag, a.turn]
		var priv := {}
		for p in a.alive_players():
			var plan := _random_plan(a, p.index, rng)
			check_eq(a.submit_plan(p.index, plan), "", label + ": submit")
			var filled := [plan[0] != "", plan[1] != "", plan[2] != ""]
			check_eq(b.seal_plan(p.index, filled), "", label + ": seal")
			priv[p.index] = plan.duplicate()
		var ea: Array = a.resolve_turn()
		var pauses: Array = []
		while a.is_choosing():
			var pause := {}
			for c in a.pending_choices():
				var ans := random_answer(a.choice_for(c["player"]), rng)
				check_eq(a.answer_choice(c["player"], ans), "", label + ": answer A")
				pause[c["player"]] = ans
			pauses.append(pause)
			ea.append_array(a.resolve_turn())
		var eb: Array = b.resolve_turn()
		var k := 0
		var guard := 0
		while (b.phase == Match.Phase.REVEALING or b.phase == Match.Phase.CHOOSING) and guard < 30:
			guard += 1
			if b.phase == Match.Phase.REVEALING:
				var t: int = b.next_tick()
				for i in b.reveal_needed():
					check_eq(b.reveal_slot(i, priv[i][t]), "", label + ": reveal p%d tick %d" % [i, t])
				for v in b.steals_needed():
					stats["disclosures"] += 1
					var cards: Array = b.steal_disclosure(v, priv[v])
					check_eq(b.disclose_steal(v, cards), "", label + ": disclose")
			else:
				var pause: Dictionary = pauses[k] if k < pauses.size() else {}
				k += 1
				var keys: Array = b.pending_choices().map(func(c): return c["player"])
				check_eq(keys, pause.keys(), label + ": same choices open")
				for c in b.pending_choices():
					check(c.get("sealed", false), label + ": sealed choice")
				for i in keys:
					var ans: Dictionary = pause.get(i, {})
					if ans.has("slot"):
						check_eq(b.answer_choice(i, {"slot": ans["slot"]}), "", label + ": sealed answer")
						priv[i][int(ans["slot"])] = ans["card"]
						stats["sealed_answers"] += 1
					else:
						check_eq(b.answer_choice(i, {}), "", label + ": decline")
			eb.append_array(b.resolve_turn())
		check_eq(k, pauses.size(), label + ": same number of choice pauses")
		check_eq(JSON.stringify(Match.to_json_safe(b.events_for(-1, eb))),
			JSON.stringify(Match.to_json_safe(a.events_for(-1, ea))), label + ": public events")
		for e in eb:
			if e["type"] == "steal":
				stats["steals"] += 1
		_cmp(a, b, label + " resolved")
		if a.is_over():
			break
		var g := 0
		while a.current_shopper() >= 0 and g < 60:
			g += 1
			var i: int = a.current_shopper()
			var row := _pick_buy(a, i, rng)
			if row >= 0:
				check_eq(a.buy(i, row), "", label + ": buy A")
				check_eq(b.buy(i, row), "", label + ": buy B")
			else:
				a.finish_shopping(i)
				b.finish_shopping(i)
		a.end_turn()
		b.end_turn()
		check_eq(b.to_dict()["sealed"], a.to_dict()["sealed"], label + ": sealed state cleared")
		_cmp(a, b, label + " cleaned up")
	return [a, b]


## The core promise: resolving tick by tick from sealed slots gives exactly
## the whole-plan result (state, rng, public events) on many random games of
## 2 to 6 players with Change Orders, Boarding Party steals and kicks.
func test_sealed_turns_equal_whole_plan_turns() -> bool:
	var stats := {"disclosures": 0, "sealed_answers": 0, "steals": 0, "kicks": 0}
	var maps := ["map1", "map2", "blank", "map3"]
	var games := 0
	for n in [2, 3, 4, 5, 6]:
		for sd in range(1, 7):
			var ab := _dual_game(n, maps[(sd + n) % maps.size()], 100 * n + sd, stats)
			games += 1
			var b = ab[1]
			# Replay the sealed game from its JSON log.
			var log = JSON.parse_string(JSON.stringify(b.actions))
			var r: Dictionary = Match.replay(log, _rich_db())
			check_eq(r["error"], "", "%dp seed %d: sealed log replays" % [n, sd])
			if r["match"] != null:
				check_eq(JSON.stringify(r["match"].to_dict()), JSON.stringify(b.to_dict()),
					"%dp seed %d: replay identical" % [n, sd])
			if not failures.is_empty():
				return true
	check(stats["sealed_answers"] > 10, "fuzz used sealed Change Orders answers: %s" % str(stats))
	check(stats["disclosures"] > 5, "fuzz used steal disclosures: %s" % str(stats))
	check(stats["steals"] > 10, "fuzz had steals: %s" % str(stats))
	check(stats["kicks"] > 0, "fuzz had kicks: %s" % str(stats))
	return true


## Mid-turn resume: a sealed game's log cut at any entry rebuilds a live match
## that continues with the rest of the log to the same end.
func test_sealed_log_resumes_mid_turn() -> bool:
	var stats := {"disclosures": 0, "sealed_answers": 0, "steals": 0, "kicks": 0}
	var b = _dual_game(3, "map1", 41, stats)[1]
	var log = JSON.parse_string(JSON.stringify(b.actions))
	var types := {}
	for k in range(1, log.size(), 3):
		var m = Match.from_actions(log, _rich_db(), k)
		check(m != null, "resume at %d" % k)
		if m == null:
			return true
		types[str(log[k - 1]["type"])] = true
		for j in range(k, log.size()):
			var err: String = m.apply_action(log[j])
			if err != "":
				check(false, "entry %d after resume at %d: %s" % [j, k, err])
				return true
		check_eq(JSON.stringify(m.to_dict()["players"]), JSON.stringify(b.to_dict()["players"]),
			"resume at %d: same end" % k)
	check(types.has("reveal_slot") and types.has("seal"), "cut points inside sealed turns: %s" % str(types.keys()))
	return true


# ---------------------------------------------------------------- scripted cases

## 2 players on the blank map, turn 1: p0 at (0,0) facing N, p1 at (0,2)
## facing N (a Gentle Port Boarding Party ends next to p0).
func _pair(hand0: Array, hand1: Array):
	var m = Match.create(2, "blank", 11)
	m.place(0, Vector2i.ZERO, 0)
	m.place(1, Vector2i(0, 2), 0)
	m.start_turn()
	m.players[0].hand = hand0.duplicate()
	m.players[1].hand = hand1.duplicate()
	return m


func test_seal_and_reveal_basics() -> bool:
	var m = _pair([HOLD, FA, M1], [HOLD, FA])
	check_eq(m.seal_plan(0, [true, true, false]), "", "seal p0")
	check_eq(m.seal_plan(1, [true, false, false]), "", "seal p1")
	check_eq(m.players[0].plan, [Match.SEALED, Match.SEALED, ""], "sealed slots")
	check_eq(m.player_view(1)["players"][0]["slots_filled"], [true, true, false], "filled slots are public")
	check_eq(m.seal_error(0, [true, true, true, true]), "Seal needs exactly 3 slots", "3 slots")
	check_eq(m.seal_error(0, [1, 0, 0]), "Sealed slots must be true or false", "bools only")
	check_eq(m.seal_error(1, [true, true, true]), "Only 2 cards in hand", "not more cards than the hand")
	check_eq(m.reveal_error(0, HOLD), "Not waiting for reveals", "no reveal while planning")
	var ev: Array = m.resolve_turn()
	check(ev.is_empty(), "nothing resolves before the reveals")
	check_eq(m.phase, Match.Phase.REVEALING, "waiting for reveals")
	check_eq(m.next_tick(), 0, "tick 0 next")
	check_eq(m.reveal_needed(), [0, 1], "both must reveal")
	check_eq(m.player_view(-1)["awaiting_reveal"], [0, 1], "public in the view")
	var size_before: int = m.actions.size()
	check(m.resolve_turn().is_empty(), "still waiting")
	check_eq(m.actions.size(), size_before, "a waiting resolve_turn() is not logged")
	check_eq(m.reveal_slot(0, M2), "Card %s is not in hand (already played this turn, or not owned)" % M2,
		"a card not owned is refused")
	check_eq(m.reveal_slot(0, ""), "Reveal a card id", "a filled slot can't reveal a drift")
	check_eq(m.reveal_slot(0, FA), "", "p0 reveals")
	check_eq(m.reveal_slot(0, HOLD), "Slot 0 is not sealed (a drift, a known card or already revealed)",
		"one reveal per slot")
	check_eq(m.reveal_slot(1, HOLD), "", "p1 reveals")
	ev = m.resolve_turn()
	check_eq(ev.filter(func(e): return e["type"] == "reveal").map(func(e): return e["card"]), [FA, HOLD],
		"tick 0 resolved with the revealed cards")
	check_eq(m.phase, Match.Phase.REVEALING, "waits for tick 1")
	check_eq(m.next_tick(), 1, "tick 1 next")
	check_eq(m.reveal_needed(), [0], "only p0's slot 1 is sealed (p1 drifts)")
	# The card played in tick 0 has left the hand: revealing it again is refused.
	check_eq(m.reveal_error(0, FA), "Card %s is not in hand (already played this turn, or not owned)" % FA,
		"a card already played this turn is refused")
	check_eq(m.reveal_slot(0, M1), "", "p0 reveals slot 1")
	ev = m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "ticks 1 and 2 resolved (tick 2 needs no reveal)")
	check_eq(m.players[0].played, [FA, M1], "played in tick order")
	return true


## A card used in an earlier slot can't be revealed again in a later slot: the
## reveal is refused (netcode treats it as a violation).
func test_reveal_of_an_already_used_card_is_refused() -> bool:
	var m = _pair([HOLD, FA, M1], [HOLD, FA])
	m.seal_plan(0, [true, true, true])
	m.seal_plan(1, [false, false, false])
	m.resolve_turn()
	check_eq(m.reveal_slot(0, M1), "", "M1 in slot 0")
	m.resolve_turn()
	check_eq(m.reveal_slot(0, M1), "Card %s is not in hand (already played this turn, or not owned)" % M1,
		"M1 again in slot 1 is refused")
	var entry := {"type": "reveal_slot", "turn": m.turn, "tick": 1, "player": 0, "card": M1}
	check(m.action_error(entry) != "", "action_error refuses it too")
	check(m.apply_action(entry) != "", "and apply_action")
	check_eq(m.reveal_slot(0, HOLD), "", "a fresh card is fine")
	m.resolve_turn()
	check_eq(m.reveal_slot(0, HOLD), "Card %s is not in hand (already played this turn, or not owned)" % HOLD,
		"and can't be used a third time")
	check_eq(m.reveal_slot(0, FA), "", "last slot")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn done")
	return true


## A card stolen this turn can't be revealed from a slot sealed before the
## steal; it can from a slot filled later by Change Orders.
func test_reveal_of_a_card_gained_after_sealing_is_refused() -> bool:
	# p1 boards p0 in tick 0 and steals M1 (p0's only market card in hand).
	var m = _pair([HOLD, FA, M1], [BP, CO, HOLD, FA])
	m.seal_plan(0, [true, false, false])
	m.seal_plan(1, [true, true, true])
	m.resolve_turn()
	m.reveal_slot(0, HOLD)
	m.reveal_slot(1, BP)
	check_eq(m.steals_needed(), [], "p0's mat is known (no sealed later slot): no disclosure")
	m.resolve_turn()
	check(M1 in m.players[1].hand, "p1 stole M1")
	check_eq(m.reveal_error(1, M1), "Card %s was gained after slot 1 was sealed" % M1,
		"a stolen card can't be in a slot sealed before the steal")
	check_eq(m.reveal_slot(1, CO), "", "Change Orders in tick 1")
	m.resolve_turn()
	check(m.is_choosing(), "Change Orders opens a choice")
	var c: Dictionary = m.choice_for(1)
	check(c.get("sealed", false), "a sealed choice")
	check_eq(m.answer_error(1, {"slot": 2, "card": M1}),
		"Sealed turn: answer {\"slot\": s} only; the card is revealed at its tick", "no card in the answer")
	check_eq(m.answer_choice(1, {"slot": 2}), "", "sealed answer: slot only")
	var ev: Array = m.resolve_turn()
	check(ev.any(func(e): return e["type"] == "replan_slot" and e["slot"] == 2), "public replan_slot")
	check(not ev.any(func(e): return e["type"] == "replan"), "no replan event (the card is not known yet)")
	check_eq(m.next_tick(), 2, "waiting for tick 2")
	check_eq(m.reveal_slot(1, M1), "", "a card stolen before the Change Orders choice may fill the slot")
	m.resolve_turn()
	check_eq(m.players[1].played, [BP, CO, M1], "played")
	return true


func _steal_setup(seed_hand: Array):
	# p0 (victim) holds two market cards; p1 boards it in tick 0.
	var m = _pair(seed_hand, [BP, HOLD, FA])
	m.seal_plan(0, [true, true, false])
	m.seal_plan(1, [true, false, false])
	m.resolve_turn()
	m.reveal_slot(0, HOLD)
	m.reveal_slot(1, BP)
	return m


## A boarded victim with a sealed later slot must disclose the stolen card;
## the honest disclosure equals the whole-plan steal, and a lie is refused
## when the later reveal shows it.
func test_steal_disclosure_honest_and_lie() -> bool:
	var hand := [HOLD, FA, M1, M2]
	# Whole-plan reference: p0 plans [HOLD, FA, ""] (FA is a starter, so both
	# market cards can be taken).
	var w = _pair(hand, [BP, HOLD, FA])
	w.submit_plan(0, [HOLD, FA, ""])
	w.submit_plan(1, [BP, "", ""])
	var wev: Array = w.resolve_turn()
	var stolen: Array = wev.filter(func(e): return e["type"] == "steal").map(func(e): return e["card"])
	check_eq(stolen.size(), 1, "one card stolen in the whole-plan game")
	var m = _steal_setup(hand)
	check_eq(m.steals_needed(), [0], "p0 must disclose")
	check_eq(m.player_view(1)["awaiting_disclosure"], [0], "public in the view")
	check(m.resolve_turn().is_empty(), "the tick waits for the disclosure")
	var honest: Array = m.steal_disclosure(0, [HOLD, FA, ""])
	check_eq(honest, stolen, "the honest disclosure is the whole-plan steal")
	check_eq(m.disclose_error(0, [HOLD]), "Card %s can't be taken from this hand" % HOLD, "no starters")
	check_eq(m.disclose_error(0, [M1, M2]), "Wrong number of cards taken", "one boarder takes one card")
	# 2 candidates, 1 sealed later slot: at least one of them is free.
	check_eq(m.disclose_error(0, []), "Wrong number of cards taken", "one boarder must get a card")
	check_eq(m.disclose_error(1, []), "No steal disclosure is needed from this player", "only the victim")
	# Honest game.
	var h = _steal_setup(hand)
	check_eq(h.disclose_steal(0, honest), "", "disclose")
	check_eq(h.disclose_error(0, honest), "Steal already disclosed", "once")
	var hev: Array = h.resolve_turn()
	check_eq(hev.filter(func(e): return e["type"] == "steal").map(func(e): return e["card"]), stolen, "same steal")
	check_eq(h.reveal_slot(0, FA), "", "the honest victim's later reveal is accepted")
	h.resolve_turn()
	check_eq(JSON.stringify(h.players.map(func(p): return p.to_dict())),
		JSON.stringify(w.players.map(func(p): return p.to_dict())), "same players as the whole-plan game")
	# Lying game: disclose the other market card.
	var lie: Array = [M2] if stolen == [M1] else [M1]
	var l = _steal_setup(hand)
	check_eq(l.disclose_steal(0, lie), "", "a lie can't be caught yet")
	l.resolve_turn()
	check(l.reveal_error(0, FA).contains("contradicts the steal disclosure of tick 0"),
		"the later reveal exposes the lie: " + l.reveal_error(0, FA))
	return true


## A disclosure that hides a card which is really in a later slot: the victim
## claims its only free market card is on the mat... the card it gave away
## then can't be revealed.
func test_steal_disclosure_of_a_card_on_the_mat_is_caught() -> bool:
	var m = _steal_setup([HOLD, FA, M1, M2])
	# Truth: slot 1 holds M1, so only M2 can be taken. Lie: give away M1.
	check_eq(m.steal_disclosure(0, [HOLD, M1, ""]), [M2], "honest answer")
	check_eq(m.disclose_steal(0, [M1]), "", "accepted for now")
	m.resolve_turn()
	check_eq(m.reveal_error(0, M1), "Card %s is not in hand (already played this turn, or not owned)" % M1,
		"the card it gave away is gone")
	return true


## While slots are sealed every client holds the same engine state: matches
## that differ only in the cards behind sealed slots are identical, hash
## equal, and clone_for() gives identical clones (nothing to leak).
func test_sealed_slots_do_not_leak_and_hash_equal() -> bool:
	var plans := [[HOLD, M1, M2], [HOLD, M2, M1]]
	var ms := []
	for plan in plans:
		var m = _pair([HOLD, FA, M1, M2, CO], [CO, HOLD, FA])
		m.seal_plan(0, [true, true, true])
		m.seal_plan(1, [true, true, false])
		m.resolve_turn()
		m.reveal_slot(0, plan[0])
		m.reveal_slot(1, CO)
		m.resolve_turn()
		ms.append(m)
	check(ms[0].is_choosing(), "paused for p1's Change Orders")
	check_eq(ms[0].state_hash(), ms[1].state_hash(), "hash equal while slots 1-2 are sealed")
	check_eq(JSON.stringify(ms[0].to_dict()), JSON.stringify(ms[1].to_dict()), "identical state")
	for viewer in [-1, 0, 1]:
		var r0 := RandomNumberGenerator.new()
		r0.seed = 77
		var r1 := RandomNumberGenerator.new()
		r1.seed = 77
		var c0 = ms[0].clone_for(viewer, r0)
		var c1 = ms[1].clone_for(viewer, r1)
		check_eq(JSON.stringify(c0.to_dict()), JSON.stringify(c1.to_dict()), "viewer %d: identical clones" % viewer)
		for p in c0.players:
			check(not (Match.SEALED in p.plan), "viewer %d: no sealed slot left in the clone" % viewer)
		check(not c0.to_dict()["sealed"]["stepwise"], "the clone is a whole-plan match")
	# The viewer's own cards come from own_plan.
	var r := RandomNumberGenerator.new()
	r.seed = 5
	var own = ms[0].clone_for(0, r, false, plans[0])
	check_eq(own.players[0].plan, [HOLD, M1, M2], "own sealed slots from own_plan")
	# Answer, then continue both: still equal until the reveals differ.
	for m in ms:
		check_eq(m.answer_choice(1, {"slot": 2}), "", "sealed answer")
		m.resolve_turn()
	check_eq(ms[0].state_hash(), ms[1].state_hash(), "hash equal after the sealed answer")
	check_eq(ms[0].player_view(0)["me"]["plan"], [HOLD, Match.SEALED, Match.SEALED],
		"own view shows sealed slots (the client knows its cards)")
	return true


## The clone of a sealed match continues like a whole-plan match.
func test_clone_for_sealed_match_can_be_resolved() -> bool:
	var m = _pair([HOLD, FA, M1, M2, CO], [CO, HOLD, FA])
	m.seal_plan(0, [true, true, true])
	m.seal_plan(1, [true, true, false])
	m.resolve_turn()
	m.reveal_slot(0, HOLD)
	m.reveal_slot(1, CO)
	m.resolve_turn()
	var r := RandomNumberGenerator.new()
	r.seed = 9
	var c = m.clone_for(1, r, false, [CO, FA, ""])
	check(c.is_choosing(), "clone paused too")
	var ch: Dictionary = c.choice_for(1)
	check(not ch.has("sealed"), "whole-plan choice in the clone")
	check(not (FA in ch["cards"]), "own sealed card is known to be in a later slot")
	check_eq(c.answer_choice(1, {"slot": 2, "card": HOLD}), "", "card answer in the clone")
	c.resolve_turn()
	check_eq(c.phase, Match.Phase.MARKET, "the clone resolves the rest without reveals")
	return true


## The validation helpers agree with the mutating calls and change nothing.
func test_sealed_validation_helpers_agree() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var cards := [HOLD, FA, M1, M2, CO, BP, "", Match.SEALED, 7, null]
	for trial in range(60):
		var m = _steal_setup([HOLD, FA, M1, M2])
		if trial % 3 == 1:
			m.disclose_steal(0, m.steal_disclosure(0, [HOLD, FA, ""]))
		elif trial % 3 == 2:
			m.disclose_steal(0, m.steal_disclosure(0, [HOLD, FA, ""]))
			m.resolve_turn()
		var i := rng.randi_range(-1, 2)
		var before: String = JSON.stringify(m.to_dict())
		var card = cards[rng.randi_range(0, cards.size() - 1)]
		var e1: String = m.reveal_error(i, card)
		check_eq(JSON.stringify(m.to_dict()), before, "reveal_error changes nothing")
		var dis := []
		for _k in range(rng.randi_range(0, 2)):
			dis.append(cards[rng.randi_range(0, cards.size() - 1)])
		var e2: String = m.disclose_error(i, dis)
		var filled := [rng.randf() < 0.5, rng.randf() < 0.5, rng.randf() < 0.5]
		var e3: String = m.seal_error(i, filled)
		check_eq(JSON.stringify(m.to_dict()), before, "helpers change nothing")
		if i >= 0:
			check_eq(m.action_error({"type": "reveal_slot", "turn": m.turn, "player": i, "card": card}), e1,
				"action_error = reveal_error")
		var r1: String = m.reveal_slot(i, card)
		check_eq(r1, e1, "reveal_slot = reveal_error (%s)" % str(card))
		if r1 != "":
			check_eq(JSON.stringify(m.to_dict()), before, "a refused reveal changes nothing")
			check_eq(m.disclose_steal(i, dis), e2, "disclose_steal = disclose_error")
		check_eq(m.seal_plan(i, filled), e3, "seal_plan = seal_error")
	return true


## Sealed log entries are public, JSON-safe and checked on replay.
func test_sealed_log_entries() -> bool:
	var m = Match.create(2, "blank", 5)
	m.start_turn()
	m.seal_plan(0, [true, false, false])
	m.seal_plan(1, [false, false, false])
	m.resolve_turn()
	m.reveal_slot(0, FA)
	m.resolve_turn()
	var types: Array = m.actions.map(func(a): return a["type"])
	check_eq(types, ["config", "start_turn", "seal", "seal", "resolve_turn", "reveal_slot", "resolve_turn"],
		"entries")
	check_eq(m.actions[2], {"type": "seal", "turn": 1, "player": 0, "filled": [true, false, false]}, "seal entry")
	check_eq(m.actions[5], {"type": "reveal_slot", "turn": 1, "tick": 0, "player": 0, "card": FA}, "reveal entry")
	check(not m.actions[2].has("private_to") and not m.actions[5].has("private_to"), "public entries")
	var log = JSON.parse_string(JSON.stringify(m.actions))
	var r: Dictionary = Match.replay(log)
	check_eq(r["error"], "", "replays")
	check_eq(JSON.stringify(r["match"].to_dict()), JSON.stringify(m.to_dict()), "identical")
	var bad = log.duplicate(true)
	bad[5]["tick"] = 1
	check(Match.replay(bad)["error"].contains("tick"), "wrong tick refused")
	bad = log.duplicate(true)
	bad[5]["card"] = M1
	check(Match.replay(bad)["error"] != "", "card not in hand refused")
	return true
