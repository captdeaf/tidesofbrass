extends "res://tests/net_test_case.gd"
## Hostile peers and edge cases (M4 Q review): peers without a seat are
## ignored and cut, seal equivocation is caught before anything is applied,
## a joiner who leaves the lobby frees its seat, spam can't grow memory or
## the resync welcome, and a removal while revealing makes the steal victims
## disclose again.

const KINDS3 := ["human", "human", "human"]
const OWNERS3 := [HOST, 2, 3]
const SIX := ["human", "human", "human", "human", "human", "human"]
const SIX_OWNERS := [HOST, 2, 3, 4, 5, 6]


## What a peer without a seat might send: a state hash, a malformed commit, a
## well-formed commit for seat 0, resumed and a forged resync welcome.
func _stranger_spam(t, me: int, session: Dictionary, turn: int) -> void:
	var h := "x".sha256_text()
	t.send_all({"t": Protocol.HASH, "turn": maxi(turn - 1, 0), "peer": str(me), "hash": "0".repeat(64), "actions": 5, "epoch": 0})
	t.send_all({"t": Protocol.COMMIT, "step": "x", "turn": turn, "seat": 0})
	t.send_all({"t": Protocol.COMMIT, "step": Protocol.plan_step(maxi(turn, 1)), "turn": maxi(turn, 1), "seat": 0, "slots": [h, h, h]})
	t.send_all({"t": Protocol.RESUMED, "peer": str(me), "actions": 3, "hash": "0".repeat(64)})
	t.send_all({"t": Protocol.WELCOME, "session": session, "started": true, "log": [], "pool": [], "actions": 1, "hash": h})
	t.send_all({"t": Protocol.LOBBY, "session": {}})
	t.send_all({"t": Protocol.KICK, "id": "f".repeat(32), "seat": 0, "from": 1})


func _healthy(ctx: Dictionary, label: String) -> void:
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		check_eq(s.error, "", "%s: peer %d no error" % [label, p])
		check(not s.frozen(), "%s: peer %d not frozen" % [label, p])
		check(not s.kick_in_progress(), "%s: peer %d not removing anyone" % [label, p])


func test_non_member_is_ignored_and_cut_in_lobby_and_game() -> bool:
	var hub = LoopbackHub.new(3)
	var host = NetSession.new(hub.connect_peer(HOST))
	var j = NetSession.new(hub.connect_peer(2))
	var ctx := {"hub": hub, "sessions": {HOST: host, 2: j}, "kinds": ["human", "human", "easy"], "seed": 5,
		"map": "map1", "limit": true, "hold": Callable(), "errors": []}
	check_eq(host.host({"seats": ctx["kinds"], "seed": 5, "map": "map1", "use_turn_limit": true, "peers": {1: 2}}), "", "host")
	j.join()
	pump(ctx, 50, func(): return j.state == NetSession.State.LOBBY)
	# Lobby: a stranger connects and sends junk instead of a hello.
	var x = hub.connect_peer(99)
	pump(ctx, 3, func(): return false)
	_stranger_spam(x, 99, host.session, 0)
	pump(ctx, 10, func(): return false)
	check(99 in hub.cut_log, "the host cut the stranger in the lobby")
	check(not hub.is_online(99), "it is gone")
	check_eq(host.state, NetSession.State.LOBBY, "host still in the lobby")
	check_eq(j.state, NetSession.State.LOBBY, "joiner still in the lobby")
	check_eq(host.seat_owner(1), 2, "seats unchanged")
	_healthy(ctx, "lobby")
	check_eq(host.start_game(), "", "start")
	pump(ctx, 20000, func(): return host.m != null and host.m.turn >= 2 and host.phase() == "planning")
	# Mid-game: another stranger, same junk; it never says hello.
	var y = hub.connect_peer(98)
	pump(ctx, 3, func(): return false)
	_stranger_spam(y, 98, host.session, host.m.turn)
	pump(ctx, 10, func(): return false)
	check(98 in hub.cut_log, "the host cut the stranger mid-game")
	_healthy(ctx, "mid-game")
	# A stranger whose hello is refused (the game has started) is cut too.
	var z = NetSession.new(hub.connect_peer(97))
	ctx["sessions"][97] = z
	z.join()
	pump(ctx, 10, func(): return false)
	check_eq(z.error_kind, "refused", "a late joiner is refused: " + z.error)
	check(97 in hub.cut_log, "and cut")
	ctx["sessions"].erase(97)
	pump(ctx, 20000)
	check_matches_reference(ctx, "strangers")
	return true


## Over ENet: a stranger connects mid-game and sends junk; the host does not
## relay it, cuts it, and the game plays on. A silent stranger is cut after
## stranger_timeout_ms.
func test_enet_stranger_is_cut_and_never_relayed() -> bool:
	var ctx := start_enet(["human", "human", "easy"], [HOST, 2, HOST], 5, "map1", true)
	if ctx["transports"].is_empty():
		return true
	var host = ctx["sessions"][HOST]
	host.stranger_timeout_ms = 300
	var heard := []
	ctx["transports"][2].message_received.connect(func(from, msg):
		if from != HOST:
			heard.append([from, msg]))
	pump_enet(ctx, 20000, func(): return host.m != null and host.m.turn >= 2)
	var x = EnetTransport.new()
	check_eq(x.join("127.0.0.1", ctx["port"]), OK, "stranger connects")
	pump_enet(ctx, 3000, func():
		x.poll()
		return x.status == EnetTransport.Status.CONNECTED)
	check_eq(x.status, EnetTransport.Status.CONNECTED, "admitted at the transport level")
	_stranger_spam(x, x.local_id(), host.session, host.m.turn)
	x.send_to(2, {"t": Protocol.HASH, "turn": 1, "peer": str(x.local_id()), "hash": "0".repeat(64), "actions": 5, "epoch": 0})
	pump_enet(ctx, 3000, func():
		x.poll()
		return x.status != EnetTransport.Status.CONNECTED)
	check(x.status == EnetTransport.Status.LOST or x.status == EnetTransport.Status.FAILED, "the host cut it (status %d)" % x.status)
	var silent = EnetTransport.new()
	silent.join("127.0.0.1", ctx["port"])
	var t0 := Time.get_ticks_msec()
	pump_enet(ctx, 5000, func():
		silent.poll()
		return silent.status == EnetTransport.Status.LOST)
	check_eq(silent.status, EnetTransport.Status.LOST, "a silent stranger is cut")
	check(Time.get_ticks_msec() - t0 >= 250, "after the timeout")
	pump_enet(ctx, 60000)
	check_eq(heard, [], "peer 2 never got a message from a stranger")
	check_matches_reference(ctx, "enet strangers")
	x.close()
	silent.close()
	close_enet(ctx)
	return true


## Peer 2 shows peer 3 a different seal (a drift slot claimed as filled).
## The `sealed` check catches it before any seal is applied (no silent
## stall); removing the seat lets the rest play on.
func test_seal_equivocation_is_detected() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"turn": -1}
	ctx["hub"].mutate = func(from, to, msg):
		if from == 2 and to == 3 and str(msg.get("t")) == Protocol.SEAL and (st["turn"] < 0 or st["turn"] == int(msg["turn"])):
			var k: int = msg["filled"].find(false)
			if k >= 0:
				msg["filled"][k] = true
				msg["salts"][k] = ""
				st["turn"] = int(msg["turn"])
		return msg
	var host = ctx["sessions"][HOST]
	pump(ctx, 20000, func(): return host.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	check(st["turn"] > 0, "a seal was equivocated (turn %d)" % st["turn"])
	check_frozen(ctx, [HOST, 3], 1, "differs between clients", "seal equivocation")
	for p in ctx["sessions"]:
		var n := 0
		for a in ctx["sessions"][p].m.actions:
			if str(a["type"]) == "seal" and int(a["turn"]) == st["turn"]:
				n += 1
		check_eq(n, 0, "peer %d applied no seal of that turn" % p)
	check_eq(host.kick(1), "", "kick seat 1")
	pump(ctx, 20000)
	check_matches_reference(ctx, "seal equivocation", {"seat": 1, "turn": st["turn"], "at": "seals"})
	return true


## A joiner who leaves the lobby before the start frees its seat; a fresh
## joiner takes it and the game starts. The one who left is refused later.
func test_lobby_seat_is_freed_when_a_joiner_leaves() -> bool:
	var hub = LoopbackHub.new()
	var host = NetSession.new(hub.connect_peer(HOST))
	var a = NetSession.new(hub.connect_peer(2))
	var all := [host, a]
	var step := func(n):
		for _k in range(n):
			hub.step()
			for s in all:
				s.poll()
	check_eq(host.host({"seats": ["human", "human"], "seed": 9}), "", "host")
	a.join()
	step.call(5)
	check_eq(host.seat_owner(1), 2, "peer 2 took seat 1")
	hub.disconnect_peer(2)
	step.call(3)
	check_eq(str(host.session["seats"][1]["peer"]), "", "its seat is free again")
	check_eq(host.start_game(), "A human seat is still empty", "can't start without it")
	var b = NetSession.new(hub.connect_peer(3))
	all.append(b)
	b.join()
	step.call(5)
	check_eq(host.seat_owner(1), 3, "a fresh joiner takes the seat")
	check_eq(b.state, NetSession.State.LOBBY, "it is in the lobby")
	check_eq(host.start_game(), "", "start")
	step.call(5)
	check_eq(b.state, NetSession.State.PLAYING, "the game runs")
	hub.reconnect_peer(2)
	step.call(5)
	check_eq(a.error_kind, "refused", "the one who left is refused: " + a.error)
	check_eq(host.error, "", "host fine")
	return true


## A reserved seat is kept for its peer when it drops out of the lobby, and
## the same client gets it back when it reconnects.
func test_lobby_reserved_seat_survives_a_drop() -> bool:
	var hub = LoopbackHub.new()
	var host = NetSession.new(hub.connect_peer(HOST))
	var a = NetSession.new(hub.connect_peer(2))
	var all := [host, a]
	var step := func(n):
		for _k in range(n):
			hub.step()
			for s in all:
				s.poll()
	check_eq(host.host({"seats": ["human", "human"], "seed": 9, "peers": {1: 2}}), "", "host")
	a.join()
	step.call(5)
	hub.disconnect_peer(2)
	step.call(3)
	check_eq(host.seat_owner(1), 2, "the reservation stays")
	hub.reconnect_peer(2)
	step.call(6)
	check_eq(a.state, NetSession.State.LOBBY, "back in the lobby")
	check_eq(host.start_game(), "", "start")
	step.call(5)
	check_eq(a.state, NetSession.State.PLAYING, "playing")
	return true


## A member spams far-future turns, oversize fields and high sequence
## numbers: the pool stays bounded, unknown fields are never stored or
## relayed, a resync welcome stays small, and the game is unaffected.
func test_spam_keeps_pool_bounded_and_welcome_small() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 3 and kind == "plan" and c["sessions"][3].m.turn >= 2
	check(run_to_held(ctx, 3, 2, "plan", 2), "peer 3 is planning turn 2")
	pump(ctx, 50, func(): return ctx["hub"].idle())
	var host = ctx["sessions"][HOST]
	var s3 = ctx["sessions"][3]
	var t3 = s3.transport
	var turn: int = host.m.turn
	var before: int = host._pool.size() + host._sealed.size()
	var h := "y".sha256_text()
	var pad := "z".repeat(100000)
	for k in range(3, 300):
		t3.send_all({"t": Protocol.HASH, "turn": turn + k, "peer": "3", "hash": h, "actions": 1, "epoch": 0, "pad": pad})
	for k in range(2, 100):
		t3.send_all({"t": Protocol.COMMIT, "step": Protocol.plan_step(turn + k), "turn": turn + k, "seat": 2, "slots": [h, h, h]})
	for k in range(7, 200):
		t3.send_all({"t": Protocol.HASH, "turn": turn - 1, "peer": "3", "hash": h, "actions": 1, "epoch": k})
	for n in range(40, Protocol.MAX_SHOP_N):
		t3.send_all({"t": Protocol.FINISH, "turn": turn + 1, "seat": 2, "n": n, "pad": pad})
	# Its own hash for the last turn again, padded: the same message once stripped.
	for msg in s3._outbox:
		if str(msg["t"]) == Protocol.HASH and int(msg["turn"]) == turn - 1:
			var dup: Dictionary = msg.duplicate()
			dup["pad"] = pad
			t3.send_all(dup)
	pump(ctx, 20, func(): return false)
	_healthy(ctx, "spam")
	var grown: int = host._pool.size() + host._sealed.size() - before
	check(grown <= Protocol.MAX_SHOP_N - 40, "the pool grew by %d only" % grown)
	for k in host._pool:
		check(not host._pool[k]["msg"].has("pad"), "no unknown field pooled (%s)" % k)
	# A resync: the welcome the provider sends stays small.
	ctx["hub"].disconnect_peer(3)
	pump(ctx, 3, func(): return false)
	ctx["hub"].reconnect_peer(3)
	pump(ctx, 20, func(): return false)
	var biggest := 0
	for e in ctx["hub"].traffic:
		if str(e["msg"].get("t")) == Protocol.WELCOME and int(e["to"]) == 3:
			biggest = maxi(biggest, JSON.stringify(e["msg"]).length())
	check(biggest > 0, "a welcome was sent")
	check(biggest < 100000, "the welcome is %d bytes" % biggest)
	check(biggest < EnetTransport.DEFAULT_MAX_PACKET_BYTES, "under the ENet packet limit")
	st["on"] = false
	pump(ctx, 20000)
	check_matches_reference(ctx, "spam")
	return true


## Rulings D1/D2 end to end: a victim's steal disclosure has reached every
## client but the host when the host removes another seat (one of its
## boarders when a seed allows it, else a bystander). Clients
## that had applied it rewind to the removal point; the removal drops the
## pending tick's disclosures; the victim discloses again under the next
## removal epoch (a new key, not an equivocation); the game ends equal to a
## reference where that seat was removed before that tick's disclosures.
func test_kick_during_revealing_after_a_disclosure_victims_disclose_again() -> bool:
	# A steal disclosure by a joiner's seat whose boarder (also a joiner's)
	# can be removed so that the victim still has to disclose afterwards.
	var pick := {}
	var removal := {}
	for seed in range(1, 120):
		var ref := reference_game(SIX, seed, "map3", true)
		for d in ref["stats"]["disclosed"]:
			if int(d["victim"]) == 0 or d["cards"].is_empty() or int(d["turn"]) < 1:
				continue
			# Its boarders first, then any other joiner's seat: a removal while
			# revealing resets every disclosure of the tick either way.
			var order := []
			for e in ref["stats"]["steals"]:
				if int(e["turn"]) == int(d["turn"]) and int(e["tick"]) == int(d["tick"]) 						and int(e["victim"]) == int(d["victim"]) and int(e["boarder"]) != 0 and not (int(e["boarder"]) in order):
					order.append(int(e["boarder"]))
			for x in range(1, SIX.size()):
				if x != int(d["victim"]) and not (x in order):
					order.append(x)
			for x in order:
				var r := {"seat": x, "turn": int(d["turn"]), "tick": int(d["tick"]), "at": "disclosures"}
				for d2 in reference_game(SIX, seed, "map3", true, 60, r)["stats"]["disclosed"]:
					if int(d2["turn"]) == r["turn"] and int(d2["tick"]) == r["tick"] and int(d2["victim"]) == int(d["victim"]):
						pick = {"seed": seed, "turn": r["turn"], "tick": r["tick"], "victim": int(d["victim"]), "removed": x,
							"boarder": x in ref["stats"]["steals"].filter(func(e): return int(e["victim"]) == int(d["victim"]) 								and int(e["turn"]) == r["turn"] and int(e["tick"]) == r["tick"]).map(func(e): return int(e["boarder"]))}
						removal = r
				if not pick.is_empty():
					break
			if not pick.is_empty():
				break
		if not pick.is_empty():
			break
	check(not pick.is_empty(), "a game where a victim must disclose again after a boarder is removed")
	if pick.is_empty():
		return true
	if OS.get_environment("NET_TEST_VERBOSE") != "":
		print("    kick after a disclosure: %s" % pick)
	var ctx := start_net(SIX, SIX_OWNERS, pick["seed"], "map3", true)
	var vpeer: int = SIX_OWNERS[pick["victim"]]
	ctx["hub"].drop_filter = func(from, to, msg):
		return from == vpeer and to == HOST and str(msg.get("t")) == Protocol.DISCLOSE \
			and int(msg["turn"]) == pick["turn"] and int(msg["epoch"]) == 0
	var host = ctx["sessions"][HOST]
	pump(ctx, 40000, func():
		return host.state != NetSession.State.PLAYING or (host.phase() == "revealing" and host.m.turn == pick["turn"] \
			and host.m.next_tick() == pick["tick"] and host.m.reveal_needed().is_empty() \
			and pick["victim"] in host.waiting_for() and ctx["hub"].idle()))
	check_eq(host.phase(), "revealing", "the host waits for the victim's disclosure")
	var ahead := 0
	for p in ctx["sessions"]:
		if ctx["sessions"][p].m.actions.size() > host.m.actions.size():
			ahead += 1
	check(ahead > 0, "others applied the disclosure and went on")
	check_eq(host.kick(pick["removed"]), "", "the host removes a seat")
	pump(ctx, 40000)
	var epochs := []
	for e in ctx["hub"].traffic:
		var msg: Dictionary = e["msg"]
		if str(msg.get("t")) == Protocol.DISCLOSE and int(msg["turn"]) == pick["turn"] and int(msg["seat"]) == pick["victim"] \
				and int(e["from"]) == vpeer and not (int(msg["epoch"]) in epochs):
			epochs.append(int(msg["epoch"]))
	check_eq(epochs, [0, 1], "the victim disclosed again after the removal")
	check_matches_reference(ctx, "kick after a disclosure (seed %d)" % pick["seed"], removal)
	check_clients_agree(ctx, "kick after a disclosure")
	return true
