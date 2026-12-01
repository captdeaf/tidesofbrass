extends "res://tests/net_test_case.gd"
## Sealed (slot-by-slot) turns online, rules v0.29 "Online play": no card
## crosses the wire before its tick, Change Orders refills a slot with a new
## commitment, Boarding Party victims disclose their losses (and a lying
## disclosure is caught at the victim's later reveal).

const SIX := ["human", "human", "human", "human", "human", "human"]
const SIX_OWNERS := [HOST, 2, 3, 4, 5, 6]


## Distinct messages of type t on the wire (send_all is one entry per recipient).
func _sent(hub, t: String) -> Array:
	var out := []
	var done := {}
	for e in hub.traffic:
		var msg: Dictionary = e["msg"]
		if str(msg.get("t")) != t:
			continue
		var k := "%d|%s" % [int(e["from"]), JSON.stringify(msg)]
		if not done.has(k):
			done[k] = true
			out.append(msg)
	return out


func _someone_choosing(ctx: Dictionary) -> bool:
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		if s.state == NetSession.State.OVER or s.state == NetSession.State.FAILED:
			return true
		if s.state != NetSession.State.PLAYING:
			continue
		for seat in s.local_human_seats():
			if s.input_needed(seat) == "choice":
				return true
	return false


## Point-in-time check, at every Change Orders pause after tick t (every
## client waits there): no card of a later tick has been sent by anyone, and
## no message about a seat this turn holds that seat's later cards (read from
## each client's own_plan()). Pauses after tick 1 cover ticks 2 and 3, pauses
## after tick 2 cover tick 3. Then the whole traffic is checked (check_privacy).
func test_no_card_on_the_wire_before_its_tick() -> bool:
	var checked := {0: 0, 1: 0}
	for seed in [5, 11, 23, 37]:
		if checked[0] > 0 and checked[1] > 0:
			break
		var ctx := start_net(["human", "human", "human", "human"], [HOST, 2, 3, 4], seed, "map1", true)
		var st := {"on": true}
		ctx["hold"] = func(_c, _p, _seat, kind): return st["on"] and kind == "choice"
		for _round in range(60):
			pump(ctx, 20000, func(): return _someone_choosing(ctx))
			pump(ctx, 50, func(): return ctx["hub"].idle())
			var host = ctx["sessions"][HOST]
			if host.state != NetSession.State.PLAYING:
				break
			var turn: int = host.m.turn
			var t: int = host.m.next_tick() - 1
			check_eq(host.phase(), "choosing", "seed %d: everyone waits at the pause" % seed)
			for k in range(t + 1, 3):
				for msg in _sent(ctx["hub"], Protocol.SLOT):
					check(str(msg["step"]) != Protocol.tick_step(turn, k), "seed %d turn %d: a tick-%d card was sent during the pause after tick %d" % [seed, turn, k + 1, t + 1])
			for p in ctx["sessions"]:
				var s = ctx["sessions"][p]
				for seat in s.local_seats():
					if not s.m.players[seat].alive:
						continue
					var own: Array = s.own_plan(seat)
					check_eq(own.size(), 3, "seed %d: peer %d knows its own plan" % [seed, p])
					for k in range(t + 1, 3):
						if own.size() < 3 or own[k] == "":
							continue
						var quoted := "\"%s\"" % own[k]
						for e in ctx["hub"].traffic:
							var msg: Dictionary = e["msg"]
							if int(msg.get("turn", -1)) == turn and int(msg.get("seat", -1)) == seat:
								check(not JSON.stringify(msg).contains(quoted),
									"seed %d turn %d: seat %d's tick-%d card %s is on the wire during the pause after tick %d (%s)" % [seed, turn, seat, k + 1, own[k], t + 1, str(msg.get("t"))])
						checked[t] += 1
			for p in ctx["sessions"]:
				var s = ctx["sessions"][p]
				for seat in s.local_human_seats():
					if s.input_needed(seat) == "choice":
						check_eq(s.answer(human_answer(s.m, seat, ctx["seed"], s.own_plan(seat)), seat), "", "answer")
		st["on"] = false
		pump(ctx, 20000)
		check_matches_reference(ctx, "seed %d" % seed)
		var by_tick := check_privacy(ctx["hub"], "seed %d" % seed)
		check(by_tick[1] > 0 and by_tick[2] > 0, "seed %d: cards were revealed at ticks 2 and 3: %s" % [seed, by_tick])
	check(checked[0] > 0, "checked tick 2 and 3 cards at a pause after tick 1: %s" % checked)
	check(checked[1] > 0, "checked tick 3 cards at a pause after tick 2: %s" % checked)
	return true


## The same with delay and reordering (cards may then reach a client before
## it reaches their tick: they are held unopened).
func test_privacy_with_delay_and_reordering() -> bool:
	var ctx := start_net(["human", "human", "random", "human", "human"], [HOST, 2, HOST, 3, 4], 3, "map2", true,
		11, func(hub):
			hub.min_delay = 0
			hub.max_delay = 5
			hub.reorder = true)
	pump(ctx, 40000)
	check_matches_reference(ctx, "delay")
	var by_tick := check_privacy(ctx["hub"], "delay")
	check(by_tick[1] > 0 and by_tick[2] > 0, "cards revealed at ticks 2 and 3: %s" % by_tick)
	return true


## Change Orders: the answer reveals only the slot; the new card is revealed
## at that slot's tick against the commitment sent with the answer (not the
## plan's), and the replaced card is never revealed.
func test_change_orders_new_commitment_end_to_end() -> bool:
	var seeds := find_seeds(SIX, "map3", func(st): return st["sealed_answers"] >= 2, range(1, 40))
	check(not seeds.is_empty(), "a seed with Change Orders answers")
	var ctx := start_net(SIX, SIX_OWNERS, seeds[0] if not seeds.is_empty() else 1, "map3", true)
	pump(ctx, 20000)
	var ref := check_matches_reference(ctx, "change orders")
	check(ref["stats"]["sealed_answers"] > 0, "the game used Change Orders")
	var hub = ctx["hub"]
	var commits := {}
	for msg in _sent(hub, Protocol.COMMIT):
		commits[Protocol.key_of(msg)] = msg
	var slots := {}
	for msg in _sent(hub, Protocol.SLOT):
		slots[Protocol.key_of(msg)] = msg
	var used := 0
	for rev in _sent(hub, Protocol.REVEAL):
		var a = Protocol.normalize_answer(rev["input"])
		check(a != null, "answer reveal is {} or {slot}")
		if a == null or a.is_empty():
			continue
		var seat := int(rev["seat"])
		var turn := int(rev["turn"])
		var s: int = a["slot"]
		var choice_commit: Dictionary = commits[Protocol.commit_key(str(rev["step"]), seat)]
		var plan_commit: Dictionary = commits[Protocol.commit_key(Protocol.plan_step(turn), seat)]
		var shown = slots.get(Protocol.slot_key(Protocol.tick_step(turn, s), seat))
		if shown == null:
			continue  # the ship sank (or the game ended) before tick s
		used += 1
		var h := Protocol.slot_hash(str(rev["step"]), seat, s, str(shown["card"]), str(shown["salt"]))
		check_eq(h, choice_commit["slot"], "turn %d seat %d: the tick-%d card opens the Change Orders commitment" % [turn, seat, s + 1])
		check(Protocol.slot_hash(Protocol.plan_step(turn), seat, s, str(shown["card"]), str(shown["salt"])) != plan_commit["slots"][s],
			"turn %d seat %d: and not the plan's" % [turn, seat])
		var found := false
		for e in ref["m"].actions:
			if str(e["type"]) == "reveal_slot" and int(e["turn"]) == turn and int(e["tick"]) == s and int(e["player"]) == seat:
				found = e["card"] == shown["card"]
		check(found, "turn %d seat %d: the reference played the same card" % [turn, seat])
	check(used > 0, "some new commitment was revealed at its tick")
	check_privacy(hub, "change orders")
	return true


## A Boarding Party steal from a victim with a sealed later slot: the victim
## discloses which cards were taken (computed from its real plan), every
## client applies the disclosure, and the game equals the local reference.
func test_boarding_party_disclosure_end_to_end() -> bool:
	var seeds := find_seeds(SIX, "map3", func(st): return st["disclosed_cards"] > 0, range(1, 80))
	check(not seeds.is_empty(), "a seed with steal disclosures")
	var ctx := start_net(SIX, SIX_OWNERS, seeds[0] if not seeds.is_empty() else 1, "map3", true)
	pump(ctx, 20000)
	var ref := check_matches_reference(ctx, "disclosure")
	check(ref["stats"]["disclosed_cards"] > 0, "the game needed steal disclosures that named cards")
	var sent := _sent(ctx["hub"], Protocol.DISCLOSE)
	check_eq(sent.size(), ref["stats"]["disclosures"], "one disclose message per disclosure")
	for msg in sent:
		var seat := int(msg["seat"])
		check_eq(ctx["hub"].traffic.filter(func(e): return str(e["msg"].get("t")) == Protocol.DISCLOSE and int(e["msg"]["seat"]) == seat)[0]["from"],
			ctx["sessions"][HOST].seat_owner(seat), "sent by the victim's own client")
		var logged := false
		for e in ref["m"].actions:
			if str(e["type"]) == "disclose" and int(e["turn"]) == int(msg["turn"]) and int(e["player"]) == seat:
				logged = Protocol.same_entry(e["cards"], msg["cards"])
		check(logged, "turn %d seat %d: disclosure equals the reference's" % [int(msg["turn"]), seat])
	var steals := 0
	for e in ref["m"].history:
		if str(e["type"]) == "steal":
			steals += 1
	check(steals > 0, "cards were stolen")
	check_privacy(ctx["hub"], "disclosure")
	return true


## A cheating victim discloses a different (rules-valid) set of lost cards.
## Nobody can check it at once; the victim's later reveal of the slot that was
## sealed at the steal exposes it, and every other client freezes with a
## violation naming the victim.
func test_lying_disclosure_is_caught_at_the_later_reveal() -> bool:
	var caught := 0
	for seed in find_seeds(SIX, "map3", func(st): return st["disclosures"] > 0, range(1, 80), 8):
		var ctx := start_net(SIX, SIX_OWNERS, seed, "map3", true)
		var st := {"lied": false, "seat": -1, "peer": -1}
		for p in ctx["sessions"]:
			ctx["sessions"][p].state_changed.connect(_lie.bind(weakref(ctx["sessions"][p]), st))
		pump(ctx, 20000)
		if not st["lied"]:
			continue
		var victim: int = st["seat"]
		var stopped := 0
		for p in ctx["sessions"]:
			if p == st["peer"]:
				continue
			var s = ctx["sessions"][p]
			if s.frozen():
				stopped += 1
				check(victim in s.offender_seats() and s.freeze_reason().contains("seat %d" % victim), "seed %d peer %d blames the victim: %s" % [seed, p, s.freeze_reason()])
				check(s.freeze_reason().contains("contradicts the steal disclosure") or s.freeze_reason().contains("is not in hand"),
					"seed %d peer %d: caught at a reveal: %s" % [seed, p, s.freeze_reason()])
		if stopped == 0:
			# The victim's sealed slot was replaced by Change Orders (or it sank)
			# before its reveal: the lie can't be checked (accepted limit).
			for p in ctx["sessions"]:
				check(ctx["sessions"][p].error == "" and not ctx["sessions"][p].frozen(), "seed %d: an unverifiable lie stops nobody" % seed)
			continue
		check_eq(stopped, ctx["sessions"].size() - 1, "seed %d: every other client caught it" % seed)
		caught += 1
		if caught >= 2:
			break
	check(caught > 0, "a lying disclosure was caught")
	return true


## state_changed hook on every client: the first time a client is about to
## disclose a steal for its own seat, it sends a lie instead.
func _lie(ref: WeakRef, st: Dictionary) -> void:
	var s = ref.get_ref()
	if s == null or st["lied"] or s.state != NetSession.State.PLAYING or s.m.phase != Match.Phase.REVEALING:
		return
	var id := Protocol.tick_step(s.m.turn, s.m.next_tick())
	for v in s.m.steals_needed():
		if s.seat_owner(v) != s.local_id() or s._has(Protocol.disclose_key(id, v, s.m.removals_this_turn())):
			continue
		var honest: Array = s.m.steal_disclosure(v, s.own_plan(v))
		var cand: Array = TickResolver.stealable_cards(s.m, s.m.players[v], s.m.next_tick())
		var others := cand.filter(func(c): return not (c in honest))
		if others.is_empty():
			continue
		var lie := honest.duplicate()
		if lie.is_empty():
			lie = [others[0]]
		else:
			lie[0] = others[0]
		if s.m.disclose_error(v, lie) != "":
			continue
		st["lied"] = true
		st["seat"] = v
		st["peer"] = s.local_id()
		s._send({"t": Protocol.DISCLOSE, "step": id, "turn": s.m.turn, "seat": v, "epoch": s.m.removals_this_turn(), "cards": lie})
		return
