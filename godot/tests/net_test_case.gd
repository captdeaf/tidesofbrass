extends "res://tests/test_case.gd"
## Base for the netcode tests (tests/unit/test_net_*.gd): builds loopback
## games of NetSessions, drives "human" seats with scripted deciders, and
## plays the same game on a plain local Match for comparison.
##
## The scripted human deciders are pure functions of (match state, seat,
## seed): the same decision on a net client and on the reference match.

const NetSession = preload("res://scripts/net/net_session.gd")
const LoopbackHub = preload("res://scripts/net/loopback_hub.gd")
const NetBots = preload("res://scripts/net/net_bots.gd")
const Protocol = preload("res://scripts/net/protocol.gd")

const HOST := 1


# ---------------------------------------------------------------- scripted humans

func _rng(parts: Array) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = ("|".join(parts.map(func(x): return str(x)))).sha256_text().substr(0, 15).hex_to_int()
	return r


func human_place(m, i: int, seed: int) -> Array:
	var r := _rng(["place", seed, i])
	var cells: Array = m.placement_cells(i)
	return [cells[r.randi_range(0, cells.size() - 1)], r.randi_range(0, 5)]


## Random plan; plays Change Orders in tick 1 when it can (so games pause for choices).
func human_plan(m, i: int, seed: int) -> Array:
	var r := _rng(["plan", seed, m.turn, i])
	var hand: Array = m.players[i].hand.duplicate()
	var out := ["", "", ""]
	for id in hand:
		if m.db.get_card(id)["action"]["type"] in Match.CHOICE_KINDS and r.randi_range(0, 3) > 0:
			out[0] = id
			hand.erase(id)
			break
	for t in range(3):
		if out[t] != "" or hand.is_empty() or r.randi_range(0, 5) == 0:
			continue
		var k := r.randi_range(0, hand.size() - 1)
		out[t] = hand[k]
		hand.remove_at(k)
	return out


func human_answer(m, i: int, seed: int) -> Dictionary:
	var c: Dictionary = m.choice_for(i)
	return random_answer(c, _rng(["answer", seed, m.turn, c["tick"], i]))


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
			if card["action"]["type"] in Match.CHOICE_KINDS:
				choosy.append(row)
	if affordable.is_empty():
		return -1
	if not choosy.is_empty() and r.randi_range(0, 2) > 0:
		affordable = choosy
	return affordable[r.randi_range(0, affordable.size() - 1)]


# ---------------------------------------------------------------- reference game

## The same game on one local Match: same deciders, same bots (NetBots).
## Returns {"m", "hashes": {turn: state_hash after clean-up / at game over}}.
func reference_game(kinds: Array, seed: int, map: String, limit: bool, max_turns: int = 60) -> Dictionary:
	var m = Match.create(kinds.size(), map, seed, null, true)
	m.use_turn_limit = limit
	var bots := {}
	for i in range(kinds.size()):
		if kinds[i] != "human":
			bots[i] = NetBots.make(kinds[i], seed, i)
	var hashes := {}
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
		for i in plans:
			check_eq(m.submit_plan(i, plans[i]), "", "reference plan")
		m.resolve_turn()
		while m.is_choosing():
			var answers := {}
			for c in m.pending_choices():
				var i: int = int(c["player"])
				answers[i] = NetBots.answer(bots[i], m, i, seed) if bots.has(i) else human_answer(m, i, seed)
			for i in answers:
				check_eq(m.answer_choice(i, answers[i]), "", "reference answer")
			m.resolve_turn()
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
	return {"m": m, "hashes": hashes}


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
## until stop() is true or every session is over / failed and the network is
## idle. Returns the number of steps taken.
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
		if st != NetSession.State.OVER and st != NetSession.State.FAILED:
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
					err = s.answer(human_answer(s.m, seat, seed), seat)
				"shop":
					var row := human_shop_step(s.m, seat, seed)
					err = s.buy(row, seat) if row >= 0 else s.finish_shopping(seat)
			if err != "":
				ctx["errors"].append("peer %d seat %d %s: %s" % [p, seat, kind, err])
				break


## Every session finished cleanly with the reference's per-turn hashes and
## final state.
func check_matches_reference(ctx: Dictionary, label: String) -> Dictionary:
	var ref := reference_game(ctx["kinds"], ctx["seed"], ctx["map"], ctx["limit"])
	if OS.get_environment("NET_TEST_VERBOSE") != "":
		var rm = ref["m"]
		var counts := {}
		for a in rm.actions:
			counts[a["type"]] = counts.get(a["type"], 0) + 1
		print("    %s: turns %d, winners %s, hulls %s, actions %s, traffic %d" % [label, rm.turn, rm.winners(),
			rm.players.map(func(p): return p.hull), counts, ctx["hub"].traffic.size()])
	check(ref["m"].is_over(), label + ": reference game finished")
	check_eq(ctx["errors"], [], label + ": scripted inputs accepted")
	var ref_dict = Protocol.norm(ref["m"].to_dict())
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		check_eq(s.error, "", "%s: peer %d error" % [label, p])
		check_eq(s.state, NetSession.State.OVER, "%s: peer %d over" % [label, p])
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


## Every reveal (and every revealed input in a welcome or its log) was sent
## only after every commit of its step had been sent, and no other message
## carries a plan or an answer.
func check_privacy(hub, label: String) -> void:
	var total := {}   # step -> {seat: true}
	for e in hub.traffic:
		if str(e["msg"].get("t")) == Protocol.COMMIT:
			var st := str(e["msg"]["step"])
			if not total.has(st):
				total[st] = {}
			total[st][int(e["msg"]["seat"])] = true
	var seen := {}
	var reveals := 0
	for e in hub.traffic:
		var msg: Dictionary = e["msg"]
		var t := str(msg.get("t"))
		match t:
			Protocol.COMMIT:
				var st := str(msg["step"])
				check_eq(msg.keys().size(), 5, label + ": commit has only t, step, turn, seat, hash")
				if not seen.has(st):
					seen[st] = {}
				seen[st][int(msg["seat"])] = true
			Protocol.REVEAL:
				reveals += 1
				var st := str(msg["step"])
				check(seen.has(st) and seen[st].size() == total[st].size(),
					"%s: reveal of %s sent before all its commits" % [label, st])
			Protocol.WELCOME:
				for pe in msg.get("pool", []):
					if str(pe["msg"].get("t")) == Protocol.REVEAL:
						var st := str(pe["msg"]["step"])
						check(seen.has(st) and seen[st].size() == total[st].size(),
							"%s: welcome relays a reveal of %s before all its commits" % [label, st])
				for a in msg.get("log", []):
					var at := str(a.get("type"))
					if at == "plan" or at == "choice":
						var st := Protocol.plan_step(int(a["turn"])) if at == "plan" else Protocol.choice_step(int(a["turn"]), int(a["tick"]))
						check(seen.has(st) and seen[st].size() == total[st].size(),
							"%s: welcome log holds a %s of %s before all its commits" % [label, at, st])
			_:
				check(not _carries_input(msg), "%s: a %s message carries a plan or answer" % [label, t])
	check(reveals > 0, label + ": the traffic held reveals")


func _carries_input(v) -> bool:
	if v is Dictionary:
		for k in v:
			if str(k) in ["input", "plan", "answer"] or _carries_input(v[k]):
				return true
	elif v is Array:
		for x in v:
			if _carries_input(x):
				return true
	return false
