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


func test_slot_and_answer_hashes_bind_everything() -> bool:
	var salt := Protocol.new_salt()
	check_eq(salt.length(), 32, "salt is 16 bytes hex")
	check(salt != Protocol.new_salt(), "salts differ")
	var h := Protocol.slot_hash("3:plan", 1, 2, "full_ahead__s2", salt)
	check_eq(h.length(), 64, "sha-256 hex")
	check_eq(Protocol.slot_hash("3:plan", 1, 2, "full_ahead__s2", salt), h, "deterministic")
	check(Protocol.slot_hash("3:plan", 1, 2, "heave_to__hold", salt) != h, "card")
	check(Protocol.slot_hash("3:plan", 1, 2, "", salt) != h, "drift")
	check(Protocol.slot_hash("3:plan", 1, 1, "full_ahead__s2", salt) != h, "slot")
	check(Protocol.slot_hash("3:choice:0", 1, 2, "full_ahead__s2", salt) != h, "step")
	check(Protocol.slot_hash("4:plan", 1, 2, "full_ahead__s2", salt) != h, "turn")
	check(Protocol.slot_hash("3:plan", 2, 2, "full_ahead__s2", salt) != h, "seat")
	check(Protocol.slot_hash("3:plan", 1, 2, "full_ahead__s2", Protocol.new_salt()) != h, "salt")
	# Answers: {} or {"slot": s} only; a JSON round trip (slot becomes a float) hashes the same.
	var a = Protocol.normalize_answer(JSON.parse_string(JSON.stringify({"slot": 2})))
	check_eq(Protocol.commit_hash("3:choice:0", 1, a, salt), Protocol.commit_hash("3:choice:0", 1, {"slot": 2}, salt),
		"answer survives JSON")
	check(Protocol.commit_hash("3:choice:0", 1, {}, salt) != Protocol.commit_hash("3:choice:0", 1, {"slot": 2}, salt),
		"decline differs")
	check_eq(Protocol.normalize_answer({"slot": 1, "card": "x"}), null, "a card in a sealed answer is refused")
	check_eq(Protocol.normalize_answer({"slot": 3}), null, "slot out of range refused")
	check_eq(Protocol.normalize_answer({}), {}, "decline")
	check_eq(Protocol.normalize_plan(["a", ""]), null, "short plan refused")
	check_eq(Protocol.normalize_plan(["a", "", 3]), null, "non-string slot refused")
	# Shapes: a commit carries only hashes; a seal gives salts for drift slots only.
	var hh := "a".sha256_text()
	check_eq(Protocol.shape_error({"t": "commit", "step": "2:plan", "turn": 2, "seat": 0, "slots": [hh, hh, hh]}), "", "plan commit")
	check_eq(Protocol.shape_error({"t": "commit", "step": "2:choice:1", "turn": 2, "seat": 0, "hash": hh, "slot": hh}), "", "answer commit")
	check(Protocol.shape_error({"t": "commit", "step": "2:tick:1", "turn": 2, "seat": 0, "hash": hh, "slot": hh}) != "", "no tick commits")
	check_eq(Protocol.shape_error({"t": "seal", "step": "2:plan", "turn": 2, "seat": 0, "filled": [true, false, true],
		"salts": ["", salt, ""], "seen": {"0": hh}}), "", "seal")
	check(Protocol.shape_error({"t": "seal", "step": "2:plan", "turn": 2, "seat": 0, "filled": [true, false, true],
		"salts": [salt, salt, ""], "seen": {}}) != "", "a filled slot's salt is never sent")
	check_eq(Protocol.shape_error({"t": "slot", "step": "2:tick:2", "turn": 2, "seat": 0, "card": "x", "salt": salt}), "", "slot")
	check(Protocol.shape_error({"t": "slot", "step": "2:tick:3", "turn": 2, "seat": 0, "card": "x", "salt": salt}) != "", "tick 0..2")
	check_eq(Protocol.step_stage("2:plan"), 0, "plan first")
	check(Protocol.step_stage("2:tick:0") < Protocol.step_stage("2:choice:0") and Protocol.step_stage("2:choice:0") < Protocol.step_stage("2:tick:1"),
		"tick 0, choice after it, tick 1")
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
