extends "res://tests/net_test_case.gd"
## LoopbackHub / LoopbackTransport and the protocol helpers (M4 N1).


func _collect(t) -> Array:
	var got := []
	t.message_received.connect(func(from, msg): got.append([from, msg]))
	t.peer_connected.connect(func(p): got.append(["conn", p]))
	t.peer_disconnected.connect(func(p): got.append(["disc", p]))
	return got


func test_loopback_delivers_json_round_trip() -> bool:
	var hub = LoopbackHub.new()
	var a = hub.connect_peer(1)
	var b = hub.connect_peer(2)
	var got_b := _collect(b)
	var got_a := _collect(a)
	b.poll()
	a.poll()
	check_eq(got_b, [["conn", 1]], "b sees a already connected")
	check_eq(got_a, [["conn", 2]], "a sees b connect")
	got_a.clear()
	got_b.clear()
	a.send_all({"t": "x", "n": 3, "cell": [1, -2]})
	b.poll()
	check(got_b.is_empty(), "nothing before step()")
	hub.step()
	b.poll()
	a.poll()
	check_eq(got_b.size(), 1, "one message")
	check_eq(got_b[0][0], 1, "sender id")
	check_eq(typeof(got_b[0][1]["n"]), TYPE_FLOAT, "numbers arrive as JSON floats")
	check(got_a.is_empty(), "no echo to the sender")
	check_eq(a.peers(), [2], "peers()")
	check(hub.idle(), "idle")
	return true


func test_loopback_delay_reorder_disconnect() -> bool:
	var hub = LoopbackHub.new(5)
	hub.min_delay = 0
	hub.max_delay = 3
	hub.reorder = true
	var a = hub.connect_peer(1)
	var b = hub.connect_peer(2)
	var got := _collect(b)
	for k in range(30):
		a.send_to(2, {"k": k})
	var steps := 0
	while not hub.idle() and steps < 20:
		hub.step()
		b.poll()
		steps += 1
	var order := []
	for g in got:
		if g[0] is int and g[0] == 1:
			order.append(int(g[1]["k"]))
	check_eq(order.size(), 30, "all delivered")
	var sorted := order.duplicate()
	sorted.sort()
	check_eq(sorted, range(30), "each exactly once")
	check(order != sorted, "delivery order was shuffled")
	# Disconnect drops in-flight messages and tells both sides.
	got.clear()
	a.poll()
	var got_a := _collect(a)
	a.send_to(2, {"k": 99})
	hub.disconnect_peer(2)
	b.send_all({"k": "lost"})
	hub.step()
	a.poll()
	b.poll()
	check_eq(got, [["disc", 1]], "b only sees the disconnect")
	check_eq(got_a, [["disc", 2]], "a sees b leave")
	check(hub.traffic[hub.traffic.size() - 1]["dropped"], "send while offline is dropped")
	hub.reconnect_peer(2)
	a.poll()
	b.poll()
	check_eq(got_a.back(), ["conn", 2], "a sees b come back")
	check_eq(got.back(), ["conn", 1], "b sees a again")
	# A fresh endpoint replaces the old one; the old one can't send any more.
	hub.disconnect_peer(2)
	var b2 = hub.connect_peer(2)
	check(b2 != b, "fresh endpoint")
	b.send_all({"k": "ghost"})
	check_eq(hub.traffic.back()["dropped"], true, "stale endpoint sends nothing")
	return true


func test_commit_hash_binds_input_step_seat_salt() -> bool:
	var salt := Protocol.new_salt()
	check_eq(salt.length(), 32, "salt is 16 bytes hex")
	check(salt != Protocol.new_salt(), "salts differ")
	var plan := ["full_ahead__s2", "", "heave_to__hold"]
	var h := Protocol.commit_hash("3:plan", 1, plan, salt)
	check_eq(h.length(), 64, "sha-256 hex")
	check_eq(Protocol.commit_hash("3:plan", 1, plan.duplicate(), salt), h, "deterministic")
	check(Protocol.commit_hash("3:plan", 1, ["", "full_ahead__s2", "heave_to__hold"], salt) != h, "input")
	check(Protocol.commit_hash("4:plan", 1, plan, salt) != h, "step")
	check(Protocol.commit_hash("3:plan", 2, plan, salt) != h, "seat")
	check(Protocol.commit_hash("3:plan", 1, plan, Protocol.new_salt()) != h, "salt")
	# JSON round trip of an answer (slot becomes a float) hashes the same.
	var a = Protocol.normalize_input("choice", JSON.parse_string(JSON.stringify({"slot": 2, "card": "x"})))
	check_eq(Protocol.commit_hash("3:choice:0", 1, a, salt),
		Protocol.commit_hash("3:choice:0", 1, {"slot": 2, "card": "x"}, salt), "answer survives JSON")
	check_eq(Protocol.normalize_input("choice", {"slot": 1, "card": "x", "extra": 1}), null, "extra field refused")
	check_eq(Protocol.normalize_input("plan", ["a", ""]), null, "short plan refused")
	check_eq(Protocol.normalize_input("plan", ["a", "", 3]), null, "non-string slot refused")
	return true


func test_version_error() -> bool:
	var mine := Protocol.local_versions()
	check_eq(Protocol.version_error(JSON.parse_string(JSON.stringify(mine)), mine), "", "same versions (JSON)")
	var other := mine.duplicate()
	other["cards_version"] = "0.1"
	check(Protocol.version_error(other, mine).contains("cards_version"), "cards version named")
	other = mine.duplicate()
	other["log_version"] = Match.LOG_VERSION + 1
	check(Protocol.version_error(other, mine).contains("log_version"), "log version named")
	return true
