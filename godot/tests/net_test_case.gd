extends "res://tests/test_case.gd"
## Base for the netcode tests (tests/unit/test_net_*.gd): builds loopback
## games of NetSessions, drives "human" seats with scripted deciders, and
## plays the same game on a plain local Match through the same sealed
## (slot-by-slot) engine path for comparison.
##
## The scripted human deciders are pure functions of (match state, seat,
## seed, own real plan): the same decision on a net client and on the
## reference match.

const NetSession = preload("res://scripts/net/net_session.gd")
const LoopbackHub = preload("res://scripts/net/loopback_hub.gd")
const EnetTransport = preload("res://scripts/net/enet_transport.gd")
const NetBots = preload("res://scripts/net/net_bots.gd")
const Protocol = preload("res://scripts/net/protocol.gd")

const HOST := 1


# ---------------------------------------------------------------- scripted humans

func _rng(parts: Array) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = ("|".join(parts.map(func(x): return str(x)))).sha256_text().substr(0, 15).hex_to_int()
	return r


func _action_type(m, id: String) -> String:
	return str(m.db.get_card(id)["action"]["type"])


func human_place(m, i: int, seed: int) -> Array:
	var r := _rng(["place", seed, i])
	var cells: Array = m.placement_cells(i)
	return [cells[r.randi_range(0, cells.size() - 1)], r.randi_range(0, 5)]


## Random plan. Plays Change Orders in tick 1 or 2 and Boarding Party in an
## earlier free tick when it can (so games pause for choices and steal with
## disclosures).
func human_plan(m, i: int, seed: int) -> Array:
	var r := _rng(["plan", seed, m.turn, i])
	var hand: Array = m.players[i].hand.duplicate()
	hand.sort()
	var out := ["", "", ""]
	for id in hand:
		if _action_type(m, id) == "replan" and r.randi_range(0, 3) > 0:
			out[1 if r.randi_range(0, 2) == 0 else 0] = id
			hand.erase(id)
			break
	for id in hand:
		if _action_type(m, id) == "board" and r.randi_range(0, 3) > 0:
			out[0 if out[0] == "" else 1 if out[1] == "" else 2] = id
			hand.erase(id)
			break
	for t in range(3):
		if out[t] != "" or hand.is_empty() or r.randi_range(0, 5) == 0:
			continue
		var k := r.randi_range(0, hand.size() - 1)
		out[t] = hand[k]
		hand.remove_at(k)
	return out


## Seat i's real free hand cards for its open choice, given its real plan.
func free_cards(m, i: int, own_plan: Array) -> Array:
	var c: Dictionary = m.choice_for(i)
	var free: Array = m.players[i].hand.duplicate()
	for s in c.get("slots", []):
		if own_plan[s] != "":
			free.erase(own_plan[s])
	return free


## {} or {"slot": s, "card": id} (the form NetSession.answer() takes).
func human_answer(m, i: int, seed: int, own_plan: Array) -> Dictionary:
	var c: Dictionary = m.choice_for(i)
	return random_answer({"kind": "replan", "slots": c["slots"], "cards": free_cards(m, i, own_plan)},
		_rng(["answer", seed, m.turn, c["tick"], i]))


## Next market row for seat i to buy, or -1 to finish shopping.
func human_shop_step(m, i: int, seed: int) -> int:
	var bought := 0
	for k in range(m.actions.size() - 1, -1, -1):
		var a: Dictionary = m.actions[k]
		if str(a["type"]) in ["start_turn", "end_turn"]:
			break
		if str(a["type"]) == "buy" and int(a["player"]) == i:
			bought += 1
	var r := _rng(["shop", seed, m.turn, i, bought])
	if bought >= 2 or r.randi_range(0, 4) == 0:
		return -1
	var affordable := []
	var choosy := []
	for row in range(m.market_row.size()):
		var card: Dictionary = m.db.get_card(m.market_row[row])
		if int(card["cost"]) <= m.players[i].coin:
			affordable.append(row)
			if card["action"]["type"] in ["replan", "board"]:
				choosy.append(row)
	if affordable.is_empty():
		return -1
	if not choosy.is_empty() and r.randi_range(0, 3) > 0:
		affordable = choosy
	return affordable[r.randi_range(0, affordable.size() - 1)]


# ---------------------------------------------------------------- reference game

## The same game on one local Match, sealed path (seal_plan, reveal_slot per
## tick, disclose_steal, {"slot"} answers), same deciders, same bots
## (NetBots). Returns {"m", "hashes": {turn: state_hash after clean-up / at
## game over}, "stats": {reveals, disclosures, disclosed_cards, sealed_answers}}.
## removal: {} or {"seat", "turn", "tick", "at"}: remove_player(seat) in that
## turn, at "seals" (planning, after every plan is chosen, before the seals),
## "reveals" (revealing tick `tick`, before its reveals) or "disclosures"
## (after its reveals, before its steal disclosures): where a lobby owner's
## kick lands online.
func reference_game(kinds: Array, seed: int, map: String, limit: bool, max_turns: int = 60,
		removal: Dictionary = {}) -> Dictionary:
	var m = Match.create(kinds.size(), map, seed, null, true)
	m.use_turn_limit = limit
	var bots := {}
	for i in range(kinds.size()):
		if kinds[i] != "human":
			bots[i] = NetBots.make(kinds[i], seed, i)
	var hashes := {}
	var stats := {"reveals": 0, "disclosures": 0, "disclosed_cards": 0, "sealed_answers": 0, "removal": removal.duplicate(),
		"removed": false, "steals": [], "disclosed": []}
	while m.current_placer() >= 0:
		var i: int = m.current_placer()
		var pick: Array = NetBots.place(bots[i], m, i, seed) if bots.has(i) else human_place(m, i, seed)
		check_eq(m.place_ship(i, pick[0], pick[1]), "", "reference place")
	for _t in range(max_turns):
		if m.is_over():
			break
		m.start_turn()
		var plans := {}
		for p in m.alive_players():
			var i: int = p.index
			plans[i] = NetBots.plan(bots[i], m, i, seed) if bots.has(i) else human_plan(m, i, seed)
		_reference_removal(m, stats, "seals", -1)
		for i in plans:
			if m.players[i].alive:
				check_eq(m.seal_plan(i, [plans[i][0] != "", plans[i][1] != "", plans[i][2] != ""]), "", "reference seal")
		_note_steals(m, m.resolve_turn(), stats)
		_reference_ticks(m, plans, bots, seed, stats)
		if m.is_over():
			break
		while m.current_shopper() != -1:
			var i: int = m.current_shopper()
			if bots.has(i):
				for row in NetBots.shop(bots[i], m, i):
					check_eq(m.buy(i, row), "", "reference bot buy")
			else:
				var row := human_shop_step(m, i, seed)
				while row >= 0:
					check_eq(m.buy(i, row), "", "reference buy")
					row = human_shop_step(m, i, seed)
			m.finish_shopping(i)
		m.end_turn()
		hashes[m.turn] = m.state_hash()
	if m.is_over() and not hashes.has(m.turn):
		hashes[m.turn] = m.state_hash()
	return {"m": m, "hashes": hashes, "stats": stats}


func _reference_ticks(m, plans: Dictionary, bots: Dictionary, seed: int, stats: Dictionary) -> void:
	var guard := 0
	while (m.phase == Match.Phase.REVEALING or m.is_choosing()) and guard < 50:
		guard += 1
		if m.phase == Match.Phase.REVEALING:
			var t: int = m.next_tick()
			_reference_removal(m, stats, "reveals", t)
			for i in m.reveal_needed():
				check_eq(m.reveal_slot(i, plans[i][t]), "", "reference reveal")
				stats["reveals"] += 1
			_reference_removal(m, stats, "disclosures", t)
			var disc := {}
			for v in m.steals_needed():
				disc[v] = m.steal_disclosure(v, plans[v])
			for v in disc:
				stats["disclosed"].append({"turn": m.turn, "tick": t, "victim": v, "cards": disc[v].duplicate()})
				check_eq(m.disclose_steal(v, disc[v]), "", "reference disclose")
				stats["disclosures"] += 1
				stats["disclosed_cards"] += disc[v].size()
		else:
			var answers := {}
			for c in m.pending_choices():
				var i: int = int(c["player"])
				answers[i] = NetBots.answer(bots[i], m, i, seed, plans[i]) if bots.has(i) \
					else human_answer(m, i, seed, plans[i])
			for i in answers:
				var a: Dictionary = answers[i]
				check_eq(m.answer_choice(i, {} if a.is_empty() else {"slot": a["slot"]}), "", "reference answer")
				if not a.is_empty():
					plans[i][a["slot"]] = a["card"]
					stats["sealed_answers"] += 1
		_note_steals(m, m.resolve_turn(), stats)


## stats["steals"]: {turn, tick, boarder, victim, card} per steal event.
func _note_steals(m, events: Array, stats: Dictionary) -> void:
	for e in events:
		if str(e.get("type")) == "steal":
			stats["steals"].append({"turn": m.turn, "tick": int(e["tick"]), "boarder": int(e["player"]),
				"victim": int(e["from"]), "card": str(e["card"])})


func _reference_removal(m, stats: Dictionary, at: String, tick: int) -> void:
	var r: Dictionary = stats["removal"]
	if r.is_empty() or stats["removed"] or str(r["at"]) != at or int(r["turn"]) != m.turn:
		return
	if at != "seals" and int(r["tick"]) != tick:
		return
	stats["removed"] = true
	check_eq(m.remove_player(int(r["seat"])), "", "reference removal")


## Seeds (from `seeds`) whose reference game satisfies pred(stats), at most
## `count`. Reference games are cheap (no network), so tests pick seeds that
## exercise what they need instead of hard-coding them.
func find_seeds(kinds: Array, map: String, pred: Callable, seeds: Array, count: int = 1) -> Array:
	var out := []
	for sd in seeds:
		if pred.call(reference_game(kinds, sd, map, true)["stats"]):
			out.append(sd)
			if out.size() >= count:
				break
	return out


# ---------------------------------------------------------------- loopback games

## A started loopback game. kinds: seat kinds; owners: peer id per seat (for
## human seats; bot seats belong to the host, peer HOST). Peers are HOST plus
## every owner. Returns a context Dictionary:
##   hub, sessions {peer: NetSession}, kinds, seed, map, limit,
##   hold: Callable(ctx, peer, seat, kind) -> bool (true = don't answer yet; take
##         ctx as the argument, never capture it: that would be a leak cycle),
##   errors: input errors from the scripted humans
func start_net(kinds: Array, owners: Array, seed: int, map: String, limit: bool,
		hub_seed: int = 1, setup_net: Callable = Callable()) -> Dictionary:
	var hub = LoopbackHub.new(hub_seed)
	var peers := [HOST]
	for i in range(kinds.size()):
		if kinds[i] == "human" and not (int(owners[i]) in peers):
			peers.append(int(owners[i]))
	var sessions := {}
	for p in peers:
		sessions[p] = NetSession.new(hub.connect_peer(p))
	if setup_net.is_valid():
		setup_net.call(hub)
	var host_seat := -1
	var reserved := {}
	for i in range(kinds.size()):
		if kinds[i] == "human":
			if int(owners[i]) == HOST and host_seat < 0:
				host_seat = i
			elif int(owners[i]) != HOST:
				reserved[i] = int(owners[i])
	var ctx := {"hub": hub, "sessions": sessions, "kinds": kinds, "seed": seed, "map": map, "limit": limit,
		"hold": Callable(), "errors": []}
	check_eq(sessions[HOST].host({"seats": kinds, "seed": seed, "map": map, "use_turn_limit": limit,
		"host_seat": host_seat, "peers": reserved}), "", "host()")
	for p in peers:
		if p != HOST:
			sessions[p].join()
	pump(ctx, 200, func(): return _all_in_lobby(ctx))
	check_eq(sessions[HOST].start_game(), "", "start_game()")
	return ctx


func _all_in_lobby(ctx: Dictionary) -> bool:
	for p in ctx["sessions"]:
		if ctx["sessions"][p].state != NetSession.State.LOBBY:
			return false
	return true


## Step the network, poll every session and answer scripted human inputs,
## until stop() is true or every session is over / failed / frozen and the
## network is idle. Returns the number of steps taken.
func pump(ctx: Dictionary, max_steps: int, stop: Callable = Callable()) -> int:
	var hub = ctx["hub"]
	for k in range(max_steps):
		if stop.is_valid() and stop.call():
			return k
		hub.step()
		for p in ctx["sessions"].keys():
			var s = ctx["sessions"][p]
			if hub.endpoint(p) == s.transport and hub.is_online(p):
				s.poll()
		for p in ctx["sessions"].keys():
			if hub.is_online(p):
				drive(ctx, p)
		if not stop.is_valid() and _settled(ctx):
			return k
	return max_steps


func _settled(ctx: Dictionary) -> bool:
	if not ctx["hub"].idle():
		return false
	for p in ctx["sessions"]:
		var st: int = ctx["sessions"][p].state
		if st != NetSession.State.OVER and st != NetSession.State.FAILED and not ctx["sessions"][p].frozen():
			return false
	return true


## Answer whatever peer p's local human seats are asked for.
func drive(ctx: Dictionary, p: int) -> void:
	var s = ctx["sessions"][p]
	var seed: int = ctx["seed"]
	for seat in s.local_human_seats():
		var guard := 0
		while guard < 10:
			guard += 1
			var kind: String = s.input_needed(seat)
			if kind == "" or (ctx["hold"].is_valid() and ctx["hold"].call(ctx, p, seat, kind)):
				break
			var err := ""
			match kind:
				"place":
					var pick := human_place(s.m, seat, seed)
					err = s.place(pick[0], pick[1], seat)
				"plan":
					err = s.submit_plan(human_plan(s.m, seat, seed), seat)
				"choice":
					err = s.answer(human_answer(s.m, seat, seed, s.own_plan(seat)), seat)
				"shop":
					var row := human_shop_step(s.m, seat, seed)
					err = s.buy(row, seat) if row >= 0 else s.finish_shopping(seat)
			if err != "":
				ctx["errors"].append("peer %d seat %d %s: %s" % [p, seat, kind, err])
				break


## Every session finished cleanly with the reference's per-turn hashes and
## final state. removal: see reference_game(). skip: peers not compared.
func check_matches_reference(ctx: Dictionary, label: String, removal: Dictionary = {}, skip: Array = []) -> Dictionary:
	var ref := reference_game(ctx["kinds"], ctx["seed"], ctx["map"], ctx["limit"], 60, removal)
	if not removal.is_empty():
		check(ref["stats"]["removed"], label + ": the reference applied the removal")
	if OS.get_environment("NET_TEST_VERBOSE") != "" and ctx.get("hub") != null:
		var rm = ref["m"]
		var counts := {}
		for a in rm.actions:
			counts[a["type"]] = counts.get(a["type"], 0) + 1
		print("    %s: turns %d, winners %s, hulls %s, actions %s, traffic %d" % [label, rm.turn, rm.winners(),
			rm.players.map(func(p): return p.hull), counts, ctx["hub"].traffic.size()])
	check(ref["m"].is_over(), label + ": reference game finished")
	check(ref["stats"]["reveals"] > 0, label + ": the game was played slot by slot")
	check_eq(ctx["errors"], [], label + ": scripted inputs accepted")
	var ref_dict = Protocol.norm(ref["m"].to_dict())
	for p in ctx["sessions"]:
		if p in skip:
			continue
		var s = ctx["sessions"][p]
		check_eq(s.error, "", "%s: peer %d error" % [label, p])
		check_eq(s.state, NetSession.State.OVER, "%s: peer %d over" % [label, p])
		check(not s.frozen(), "%s: peer %d not frozen" % [label, p])
		if s.m == null:
			continue
		if p in ctx.get("fresh", []):
			# A restarted client only has hashes from its rejoin on.
			check(not s.hashes.is_empty(), "%s: peer %d has hashes" % [label, p])
			for t in s.hashes:
				check_eq(s.hashes[t], ref["hashes"].get(t), "%s: rejoined peer %d hash of turn %d" % [label, p, t])
		else:
			check_eq(s.hashes, ref["hashes"], "%s: peer %d per-turn state hashes" % [label, p])
		check(Protocol.same_entry(s.m.to_dict(), ref_dict), "%s: peer %d final state equals the local reference" % [label, p])
		check_eq(s.m.winners(), ref["m"].winners(), "%s: peer %d winners" % [label, p])
	return ref


## Every client finished (or stopped) with the same log, the same per-turn
## hashes and the same final state, and the log replays to that state. For
## games the reference can't model (kicks).
func check_clients_agree(ctx: Dictionary, label: String, skip: Array = []) -> void:
	var host = ctx["sessions"][HOST]
	var want: Dictionary = Protocol.norm(host.m.to_dict())
	var r := Match.replay(JSON.parse_string(JSON.stringify(host.m.actions)))
	check_eq(r["error"], "", label + ": the host's log replays")
	if r["match"] != null:
		check_eq(r["match"].state_hash(), host.m.state_hash(), label + ": replay has the host's state")
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		check_eq(s.error, "", "%s: peer %d error" % [label, p])
		check_eq(s.state, NetSession.State.OVER, "%s: peer %d over" % [label, p])
		if s.m == null or p in skip:
			continue
		check(Protocol.same_entry(s.m.actions, host.m.actions), "%s: peer %d has the host's log" % [label, p])
		check(Protocol.same_entry(s.m.to_dict(), want), "%s: peer %d final state equals the host's" % [label, p])
		if not (p in ctx.get("fresh", [])):
			check_eq(s.hashes, host.hashes, "%s: peer %d per-turn hashes equal the host's" % [label, p])


## Every peer in `peers` is frozen (D3) with `seat` among the offenders and a
## reason containing `text`, and has no fatal error.
func check_frozen(ctx: Dictionary, peers: Array, seat: int, text: String, label: String) -> void:
	for p in peers:
		var s = ctx["sessions"][p]
		check_eq(s.error, "", "%s: peer %d has no fatal error" % [label, p])
		check(s.frozen(), "%s: peer %d is frozen" % [label, p])
		check_eq(s.phase(), "frozen", "%s: peer %d phase() is frozen" % [label, p])
		check(seat in s.offender_seats(), "%s: peer %d blames seat %d: %s" % [label, p, seat, s.offender_seats()])
		check(s.freeze_reason().contains(text), "%s: peer %d reason: %s" % [label, p, s.freeze_reason()])
		check_eq(s.freeze_kind(), "violation", "%s: peer %d freeze kind" % [label, p])


## Privacy of the sealed protocol, checked on the wire (hub.traffic, in send
## order):
## - commits carry only hashes; seals only filled flags and drift salts;
##   answer reveals only {} / {"slot": s};
## - a seal or answer reveal is sent only after every commit of its step;
## - a card is sent (slot message) only once its tick is being revealed:
##   after every seal of the turn, every Change Orders answer of an earlier
##   tick and every card of the previous tick; and it appeared in no earlier
##   message about that seat that turn;
## - relayed pool entries and logs (welcome, kick) hold nothing that was not
##   already on the wire; logs hold no whole plans and no answer cards.
## Returns {tick: number of slot messages}.
func check_privacy(hub, label: String) -> Dictionary:
	var all := {}     # key -> {seat: true}: every sender of each step/kind, over the whole traffic
	for e in hub.traffic:
		var msg: Dictionary = e["msg"]
		var t := str(msg.get("t"))
		if t in [Protocol.COMMIT, Protocol.SEAL, Protocol.REVEAL, Protocol.SLOT]:
			var k := "%s|%s" % [t, msg["step"]]
			if not all.has(k):
				all[k] = {}
			all[k][int(msg["seat"])] = true
	var seen := {}    # same, for what has been sent so far
	var direct := {}  # pool key -> true: secret inputs sent directly so far
	var by_tick := {0: 0, 1: 0, 2: 0}
	var about := {}   # "turn|seat" -> concatenated JSON of earlier messages about that seat
	var done := {}    # "from|json" -> true (send_all makes one entry per recipient)
	for e in hub.traffic:
		var msg: Dictionary = e["msg"]
		var t := str(msg.get("t"))
		var dk := "%d|%s" % [int(e["from"]), JSON.stringify(msg)]
		if done.has(dk) and not (t in [Protocol.WELCOME, Protocol.KICK_ACK, Protocol.KICK_GO]):
			continue  # the same message to another recipient, or a resend
		done[dk] = true
		match t:
			Protocol.COMMIT:
				var keys: Array = msg.keys()
				keys.sort()
				if Protocol.step_kind(str(msg["step"])) == "plan":
					check_eq(keys, ["seat", "slots", "step", "t", "turn"], label + ": plan commit fields")
				else:
					check_eq(keys, ["hash", "seat", "slot", "step", "t", "turn"], label + ": answer commit fields")
			Protocol.SEAL:
				var st := str(msg["step"])
				check(_all_sent(seen, all, "%s|%s" % [Protocol.COMMIT, st]),
					"%s: seal of %s sent before all its commits" % [label, st])
			Protocol.REVEAL:
				var st := str(msg["step"])
				check(_all_sent(seen, all, "%s|%s" % [Protocol.COMMIT, st]),
					"%s: answer of %s sent before all its commits" % [label, st])
				check(Protocol.normalize_answer(msg["input"]) != null, "%s: answer reveal holds only a slot" % label)
			Protocol.SLOT:
				var st := str(msg["step"])
				var turn := int(msg["turn"])
				var k := Protocol.step_tick(st)
				by_tick[k] += 1
				check(_all_sent(seen, all, "%s|%s" % [Protocol.SEAL, Protocol.plan_step(turn)]),
					"%s: card of %s sent before every seal of the turn" % [label, st])
				for c in range(k):
					check(_all_sent(seen, all, "%s|%s" % [Protocol.REVEAL, Protocol.choice_step(turn, c)]),
						"%s: card of %s sent before the answers after tick %d" % [label, st, c + 1])
				if k > 0:
					check(_all_sent(seen, all, "%s|%s" % [Protocol.SLOT, Protocol.tick_step(turn, k - 1)]),
						"%s: card of %s sent before every card of tick %d" % [label, st, k])
				var card := "\"%s\"" % str(msg["card"])
				check(not about.get("%d|%d" % [turn, int(msg["seat"])], "").contains(card),
					"%s: card %s of %s seat %d appeared on the wire before its tick" % [label, card, st, int(msg["seat"])])
			Protocol.WELCOME, Protocol.KICK_ACK, Protocol.KICK_GO:
				for pe in msg.get("pool", []):
					var pm: Dictionary = pe["msg"]
					if str(pm.get("t")) in Protocol.SECRET_TYPES:
						check(direct.has(Protocol.key_of(pm)), "%s: %s relays a %s not yet sent by its owner" % [label, t, str(pm.get("t"))])
				for a in msg.get("log", []):
					var at := str(a.get("type"))
					check(at != "plan", "%s: a %s log holds a whole plan" % [label, t])
					if at == "choice":
						check(not a["answer"].has("card"), "%s: a %s log holds an answer card" % [label, t])
					if at == "reveal_slot":
						check(direct.has(Protocol.slot_key(Protocol.tick_step(int(a["turn"]), int(a["tick"])), int(a["player"]))),
							"%s: a %s log holds a card before its slot message" % [label, t])
			_:
				if not (t in [Protocol.BUY, Protocol.DISCLOSE]):
					check(not _carries_input(msg), "%s: a %s message carries a card or a plan" % [label, t])
		if t in [Protocol.COMMIT, Protocol.SEAL, Protocol.REVEAL, Protocol.SLOT]:
			var k2 := "%s|%s" % [t, msg["step"]]
			if not seen.has(k2):
				seen[k2] = {}
			seen[k2][int(msg["seat"])] = true
		if t in Protocol.SECRET_TYPES:
			direct[Protocol.key_of(msg)] = true
		if msg.has("seat") and msg.has("turn"):
			var ak := "%d|%d" % [int(msg["turn"]), int(msg["seat"])]
			about[ak] = about.get(ak, "") + JSON.stringify(msg)
	check(by_tick[0] > 0, label + ": the traffic held slot reveals")
	return by_tick


## Every sender of `key` over the whole traffic has already sent it.
func _all_sent(seen: Dictionary, all: Dictionary, key: String) -> bool:
	for s in all.get(key, {}):
		if not seen.get(key, {}).has(s):
			return false
	return true


func _carries_input(v) -> bool:
	if v is Dictionary:
		for k in v:
			if str(k) in ["input", "plan", "card", "cards"] or _carries_input(v[k]):
				return true
	elif v is Array:
		for x in v:
			if _carries_input(x):
				return true
	return false


## Pump until peer p's seat is asked for `kind` (held) on turn >= min_turn.
func run_to_held(ctx: Dictionary, p: int, seat: int, kind: String, min_turn: int) -> bool:
	pump(ctx, 20000, func():
		var s = ctx["sessions"][p]
		if s.state == NetSession.State.OVER or s.state == NetSession.State.FAILED:
			return true
		return s.state == NetSession.State.PLAYING and s.m.turn >= min_turn and s.input_needed(seat) == kind)
	return ctx["sessions"][p].state == NetSession.State.PLAYING and ctx["sessions"][p].input_needed(seat) == kind


# ---------------------------------------------------------------- ENet games (real sockets on 127.0.0.1)

## A hosting EnetTransport on a random free port in the dynamic range
## (retries if the port is taken). Configure it with setup(t) before
## binding. Returns [transport, port] or [null, 0].
func enet_host(max_clients: int, setup: Callable = Callable()) -> Array:
	var r := RandomNumberGenerator.new()
	r.randomize()   # test plumbing only, never game state
	for _k in range(20):
		var port := r.randi_range(49152, 64999)
		var t = EnetTransport.new()
		if setup.is_valid():
			setup.call(t)
		if t.host(port, max_clients) == OK:
			return [t, port]
	check(false, "could not bind any UDP port for the ENet host")
	return [null, 0]


## Poll every transport in `ts` until done() is true or `max_ms` passes.
## Returns true if done() became true.
func poll_until(ts: Array, done: Callable, max_ms: int = 3000) -> bool:
	var until := Time.get_ticks_msec() + max_ms
	while Time.get_ticks_msec() < until:
		for t in ts:
			t.poll()
		if done.call():
			return true
		OS.delay_usec(200)
	return done.call()


## A started ENet game: like start_net(), but every client has its own
## EnetTransport connected to the host's over 127.0.0.1. Joiners are
## admitted one at a time in owner order, so the host's transport gives
## them ids 2, 3, ... (owners must use HOST and 2, 3, ... in that order).
## ctx: sessions, transports {peer: EnetTransport}, port, kinds, seed, map,
## limit, hold, errors, hub (null).
func start_enet(kinds: Array, owners: Array, seed: int, map: String, limit: bool,
		host_setup: Callable = Callable()) -> Dictionary:
	var hp := enet_host(6, host_setup)
	var ctx := {"hub": null, "sessions": {}, "transports": {}, "port": hp[1], "kinds": kinds, "seed": seed,
		"map": map, "limit": limit, "hold": Callable(), "errors": []}
	if hp[0] == null:
		return ctx
	ctx["transports"][HOST] = hp[0]
	ctx["sessions"][HOST] = NetSession.new(hp[0])
	var joiners := []
	var host_seat := -1
	var reserved := {}
	for i in range(kinds.size()):
		if kinds[i] != "human":
			continue
		var o := int(owners[i])
		if o == HOST:
			if host_seat < 0:
				host_seat = i
		else:
			reserved[i] = o
			if not (o in joiners):
				joiners.append(o)
	check_eq(ctx["sessions"][HOST].host({"seats": kinds, "seed": seed, "map": map, "use_turn_limit": limit,
		"host_seat": host_seat, "peers": reserved}), "", "host()")
	for p in joiners:
		var t = EnetTransport.new()
		check_eq(t.join("127.0.0.1", hp[1]), OK, "join() peer %d" % p)
		var s = NetSession.new(t)
		s.join()
		ctx["transports"][p] = t
		ctx["sessions"][p] = s
		check(poll_until(ctx["transports"].values(), func(): return t.status == EnetTransport.Status.CONNECTED),
			"peer %d admitted" % p)
		check_eq(t.local_id(), p, "peer id handed out in join order")
	pump_enet(ctx, 5000, func(): return _all_in_lobby(ctx))
	check_eq(ctx["sessions"][HOST].start_game(), "", "start_game()")
	return ctx


## Poll every session (which polls its transport) and answer scripted human
## inputs, until stop() is true, or (no stop) every session is over / failed
## (then a few more rounds to let the last hashes arrive), or max_ms passes.
## Returns true if it stopped for that reason.
func pump_enet(ctx: Dictionary, max_ms: int, stop: Callable = Callable()) -> bool:
	var until := Time.get_ticks_msec() + max_ms
	var tail := -1
	while Time.get_ticks_msec() < until:
		if stop.is_valid() and stop.call():
			return true
		for p in ctx["sessions"].keys():
			ctx["sessions"][p].poll()
		for p in ctx["sessions"].keys():
			drive(ctx, p)
		if not stop.is_valid():
			if tail < 0 and _all_done(ctx):
				tail = 30
			elif tail > 0:
				tail -= 1
			elif tail == 0:
				return true
		OS.delay_usec(100)
	return false


func _all_done(ctx: Dictionary) -> bool:
	for p in ctx["sessions"]:
		var st: int = ctx["sessions"][p].state
		if st != NetSession.State.OVER and st != NetSession.State.FAILED:
			return false
	return true


func close_enet(ctx: Dictionary) -> void:
	for p in ctx["transports"]:
		ctx["transports"][p].close()
