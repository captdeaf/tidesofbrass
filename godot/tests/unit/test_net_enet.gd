extends "res://tests/net_test_case.gd"
## EnetTransport (M4 N2): real UDP sockets on 127.0.0.1, headless. Full
## lockstep games through NetSession, pause and rejoin with the rejoin token,
## refused claims, malformed and oversized packets, and connect failures.


func _rec(t) -> Array:
	var got := []
	t.message_received.connect(func(from, msg): got.append([from, msg]))
	t.peer_connected.connect(func(p): got.append(["conn", p]))
	t.peer_disconnected.connect(func(p): got.append(["disc", p]))
	t.connection_failed.connect(func(r): got.append(["failed", r]))
	t.connection_lost.connect(func(r): got.append(["lost", r]))
	return got


func _has(got: Array, ev: Array) -> bool:
	for g in got:
		if g == ev:
			return true
	return false


func _first(got: Array, kind: String) -> Variant:
	for g in got:
		if g[0] is String and g[0] == kind:
			return g
	return null


## 3 clients (host and two joiners), 4 players with an Easy bot seat run by
## the host, turn limit: every client ends with the reference's per-turn
## hashes and final state.
func test_enet_three_clients_with_bot_seat() -> bool:
	var ctx := start_enet(["human", "human", "easy", "human"], [HOST, 2, HOST, 3], 23, "map1", true)
	if ctx["transports"].is_empty():
		return true
	check(pump_enet(ctx, 60000), "the game finished in time")
	check_matches_reference(ctx, "enet 3 clients")
	for p in ctx["transports"]:
		check_eq(ctx["transports"][p].dropped_packets, 0, "peer %d dropped nothing" % p)
	close_enet(ctx)
	return true


## Peer 2's process dies right after it locks in its turn-2 plan (its
## commit is on the wire): the host notices the dead connection (short
## peer timeout) and pauses. A restarted client (new transport and session)
## claims peer id 2 with its stored token, restores its stored secrets and
## finishes the game in the same state as the reference.
func test_enet_vanish_pause_and_rejoin_with_token() -> bool:
	var ctx := start_enet(["human", "human", "random"], [HOST, 2, HOST], 13, "map1", true, func(t):
		t.peer_timeout_min_ms = 400
		t.peer_timeout_max_ms = 1200)
	if ctx["transports"].is_empty():
		return true
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	pump_enet(ctx, 20000, func(): return ctx["sessions"][2].input_needed(1) == "plan" and ctx["sessions"][2].m.turn >= 2)
	var s2 = ctx["sessions"][2]
	check_eq(s2.input_needed(1), "plan", "peer 2 is planning turn 2")
	check_eq(s2.submit_plan(human_plan(s2.m, 1, ctx["seed"]), 1), "", "peer 2 locks in")
	# What a real client stores locally: its secrets and its credentials.
	var stored: Dictionary = JSON.parse_string(JSON.stringify(s2.export_secrets()))
	var creds: Dictionary = JSON.parse_string(JSON.stringify(ctx["transports"][2].credentials()))
	check_eq(int(creds.get("peer", 0)), 2, "credentials name peer 2")
	check_eq(str(creds.get("token", "")).length(), 32, "a 128-bit token")
	ctx["transports"][2].simulate_vanish()
	ctx["sessions"].erase(2)
	ctx["transports"].erase(2)
	var host = ctx["sessions"][HOST]
	var t0 := Time.get_ticks_msec()
	check(pump_enet(ctx, 5000, func(): return host.paused), "the host pauses when the dead peer times out")
	check_eq(host.missing_peers(), [2], "peer 2 missing")
	check(Time.get_ticks_msec() - t0 < 5000, "noticed within the timeout")
	var size: int = host.m.actions.size()
	pump_enet(ctx, 300, func(): return false)
	check_eq(host.m.actions.size(), size, "nothing advances while paused")
	# Restarted client.
	var t2 = EnetTransport.new()
	check_eq(t2.join("127.0.0.1", ctx["port"], creds), OK, "rejoin")
	var fresh = NetSession.new(t2)
	fresh.import_secrets(stored)
	fresh.join()
	ctx["transports"][2] = t2
	ctx["sessions"][2] = fresh
	ctx["fresh"] = [2]
	st["on"] = false
	check(pump_enet(ctx, 60000), "the game finished in time")
	check_eq(t2.local_id(), 2, "reclaimed peer id 2")
	check(not host.paused, "resumed")
	check_matches_reference(ctx, "enet vanish + rejoin")
	if OS.get_environment("NET_TEST_VERBOSE") != "":
		print("    largest packet: host %d bytes, turns %d" % [ctx["transports"][HOST].max_sent_bytes, host.m.turn])
	close_enet(ctx)
	return true


## The host cuts peer 2's connection mid-game (a network blip): peer 2 gets
## connection_lost and pauses, the host pauses; peer 2's same transport
## reconnect()s with its credentials, and the game resumes to the
## reference's final state with every per-turn hash.
func test_enet_connection_lost_and_reconnect() -> bool:
	var ctx := start_enet(["human", "human", "easy"], [HOST, 2, HOST], 11, "map2", true)
	if ctx["transports"].is_empty():
		return true
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == HOST and kind == "shop" and c["sessions"][HOST].m.turn >= 2
	pump_enet(ctx, 20000, func(): return ctx["sessions"][HOST].input_needed(0) == "shop" and ctx["sessions"][HOST].m.turn >= 2)
	check_eq(ctx["sessions"][HOST].input_needed(0), "shop", "host shopping on turn 2")
	var t2 = ctx["transports"][2]
	var got := _rec(t2)
	var pauses := []
	ctx["sessions"][2].paused_changed.connect(func(p, missing): pauses.append([p, missing]))
	ctx["transports"][HOST].debug_drop_peer(2)
	check(pump_enet(ctx, 3000, func(): return t2.status == EnetTransport.Status.LOST and ctx["sessions"][HOST].paused),
		"peer 2 lost its connection; the host paused")
	check(_first(got, "lost") != null, "connection_lost emitted")
	check(_has(got, ["disc", HOST]), "peer 2 sees the host leave")
	check(ctx["sessions"][2].paused, "peer 2 paused (the host is missing)")
	check_eq(t2.peers(), [], "no peers while lost")
	check_eq(t2.reconnect(), OK, "reconnect()")
	st["on"] = false
	check(pump_enet(ctx, 60000), "the game finished in time")
	check(_has(got, ["conn", HOST]), "peer 2 sees the host again")
	check_eq(pauses.slice(0, 2), [[true, [HOST]], [false, []]], "peer 2 paused then resumed")
	check_matches_reference(ctx, "enet blip")
	close_enet(ctx)
	return true


## A claim for a taken peer id with the wrong token (or an id never handed
## out) is refused; the rightful client stays connected. The right token
## replaces a ghost connection.
func test_enet_wrong_token_is_refused() -> bool:
	var hp := enet_host(4)
	if hp[0] == null:
		return true
	var host = hp[0]
	var host_got := _rec(host)
	var a = EnetTransport.new()
	check_eq(a.join("127.0.0.1", hp[1]), OK, "a joins")
	check(poll_until([host, a], func(): return a.status == EnetTransport.Status.CONNECTED), "a admitted")
	check_eq(a.local_id(), 2, "a is peer 2")
	var creds: Dictionary = a.credentials()
	for claim in [{"peer": 2, "token": "0".repeat(32)}, {"peer": 2, "token": ""}, {"peer": 7, "token": creds["token"]}]:
		var b = EnetTransport.new()
		var got := _rec(b)
		check_eq(b.join("127.0.0.1", hp[1], claim), OK, "b starts")
		check(poll_until([host, a, b], func(): return b.status == EnetTransport.Status.FAILED), "claim %s refused" % str(claim))
		var f = _first(got, "failed")
		check(f != null and str(f[1]).contains("Refused"), "refusal reason: %s" % str(f))
		check(_first(got, "conn") == null, "the refused client saw no peers")
		b.close()
	check_eq(a.status, EnetTransport.Status.CONNECTED, "a still connected")
	check_eq(host.peers(), [2], "host still has only peer 2")
	check(not _has(host_got, ["disc", 2]), "a was never dropped")
	# A message after the refusals still flows.
	var a_got := _rec(a)
	host.send_to(2, {"t": "ping"})
	check(poll_until([host, a], func(): return _has(a_got, [HOST, {"t": "ping"}])), "a still hears the host")
	# The right token from a new connection replaces the (now ghost) old one.
	var c = EnetTransport.new()
	check_eq(c.join("127.0.0.1", hp[1], creds), OK, "c claims 2")
	check(poll_until([host, a, c], func(): return c.status == EnetTransport.Status.CONNECTED), "right token admitted")
	check_eq(c.local_id(), 2, "c is peer 2")
	check(poll_until([host, a, c], func(): return a.status == EnetTransport.Status.LOST), "the old connection is cut")
	check_eq(host.peers(), [2], "still one peer 2")
	c.close()
	a.close()
	host.close()
	return true


## Garbage, non-envelopes, wrong field types, deep nesting, oversized
## packets and messages before the handshake are dropped with a warning, both
## at the host and at a client; normal traffic is unaffected.
func test_enet_malformed_and_oversized_packets_dropped() -> bool:
	var hp := enet_host(4, func(t): t.max_packet_bytes = 4096)
	if hp[0] == null:
		return true
	var host = hp[0]
	var host_got := _rec(host)
	var a = EnetTransport.new()
	a.max_packet_bytes = 4096
	var a_got := _rec(a)
	a.join("127.0.0.1", hp[1])
	check(poll_until([host, a], func(): return a.status == EnetTransport.Status.CONNECTED), "a admitted")
	var bad := [
		PackedByteArray([0xff, 0xfe, 0x00, 0x81]),
		"not json at all".to_utf8_buffer(),
		"[1, 2, 3]".to_utf8_buffer(),
		"{\"x\": 5}".to_utf8_buffer(),
		"{\"x\": \"m\", \"to\": \"everyone\", \"m\": {}}".to_utf8_buffer(),
		"{\"x\": \"m\", \"to\": -1, \"m\": [1]}".to_utf8_buffer(),
		"{\"x\": \"m\", \"from\": 99, \"m\": {\"t\": \"forged\"}}".to_utf8_buffer(),
		"{\"x\": \"bogus\"}".to_utf8_buffer(),
		("[".repeat(1500) + "]".repeat(1500)).to_utf8_buffer(),
		("{\"x\": \"m\", \"to\": -1, \"m\": {\"pad\": \"%s\"}}" % "z".repeat(5000)).to_utf8_buffer(),
	]
	for b in bad:
		a.debug_send_raw(EnetTransport.HOST_ID, b)
		host.debug_send_raw(2, b)
	# A raw ENet client that never says hello: its messages are dropped.
	var raw := ENetConnection.new()
	raw.create_host(1, 1)
	var rp := raw.connect_to_host("127.0.0.1", hp[1], 1)
	var raw_up := {"v": false}
	poll_until([host, a], func():
		var ev: Array = raw.service(0)
		if ev[0] == ENetConnection.EVENT_CONNECT:
			raw_up["v"] = true
		return raw_up["v"])
	check(raw_up["v"], "raw client connected at the ENet level")
	rp.send(0, "{\"x\": \"m\", \"to\": -1, \"m\": {\"t\": \"sneaky\"}}".to_utf8_buffer(), ENetPacketPeer.FLAG_RELIABLE)
	rp.send(0, PackedByteArray([1, 2, 3]), ENetPacketPeer.FLAG_RELIABLE)
	raw.flush()
	var n_bad: int = bad.size()
	check(poll_until([host, a], func(): return host.dropped_packets >= n_bad + 2 and a.dropped_packets >= n_bad),
		"every bad packet counted (host %d, a %d)" % [host.dropped_packets, a.dropped_packets])
	for g in host_got:
		check(not (g[0] is int), "the host received no app message from junk: %s" % str(g))
	for g in a_got:
		check(not (g[0] is int), "a received no app message from junk: %s" % str(g))
	check_eq(a.status, EnetTransport.Status.CONNECTED, "a still connected")
	# Sends over the limit are refused at the sender, not delivered.
	a.send_all({"pad": "y".repeat(5000)})
	# Normal traffic still works both ways.
	a.send_all({"t": "hi", "n": 1})
	host.send_all({"t": "yo"})
	check(poll_until([host, a], func(): return _has(host_got, [2, {"t": "hi", "n": 1.0}]) and _has(a_got, [HOST, {"t": "yo"}])),
		"normal messages still flow")
	for g in host_got:
		if g[0] is int:
			check(not g[1].has("pad"), "the oversized message never arrived")
	raw.destroy()
	a.close()
	host.close()
	return true


## join() to a port nobody listens on fails within the connect timeout.
func test_enet_join_closed_port_fails_in_time() -> bool:
	var hp := enet_host(1)
	if hp[0] == null:
		return true
	var port: int = hp[1]
	hp[0].close()   # bound and released: nothing listens there now
	var t = EnetTransport.new()
	t.connect_timeout_ms = 1000
	var got := _rec(t)
	var states := []
	t.status_changed.connect(func(s, _d): states.append(s))
	var t0 := Time.get_ticks_msec()
	check_eq(t.join("127.0.0.1", port), OK, "join starts")
	check(poll_until([t], func(): return t.status == EnetTransport.Status.FAILED, 3000), "join failed")
	check(Time.get_ticks_msec() - t0 < 2500, "within the timeout")
	check(states.has(EnetTransport.Status.CONNECTING), "went through connecting")
	var f = _first(got, "failed")
	check(f != null and str(f[1]).contains("No answer"), "failure reason: %s" % str(f))
	check(t.error_reason != "", "error_reason set")
	# Bad arguments and a bad host name.
	var u = EnetTransport.new()
	check_eq(u.join("", 5), ERR_INVALID_PARAMETER, "empty address")
	check_eq(u.join("127.0.0.1", 70000), ERR_INVALID_PARAMETER, "port out of range")
	u.connect_timeout_ms = 2000
	var ugot := _rec(u)
	if u.join("no-such-host.invalid", port) == OK:
		check(poll_until([u], func(): return u.status == EnetTransport.Status.FAILED, 3000), "unknown host fails")
		check(_first(ugot, "failed") != null, "unknown host reported")
	u.close()
	return true


## Hostnames resolve without blocking; IPv6 literals work, bracketed too;
## split_address() reads "host:port" forms.
func test_enet_hostname_ipv6_and_address_parsing() -> bool:
	var hp := enet_host(4)
	if hp[0] == null:
		return true
	var host = hp[0]
	for addr in ["localhost", "::1", "[::1]"]:
		var t = EnetTransport.new()
		check_eq(t.join(addr, hp[1]), OK, "join %s" % addr)
		check(poll_until([host, t], func(): return t.status == EnetTransport.Status.CONNECTED), "%s admitted" % addr)
		t.close()
	host.close()
	check_eq(EnetTransport.split_address("10.0.0.5:6000"), ["10.0.0.5", 6000], "v4:port")
	check_eq(EnetTransport.split_address("10.0.0.5"), ["10.0.0.5", EnetTransport.DEFAULT_PORT], "v4")
	check_eq(EnetTransport.split_address("[::1]:6000"), ["::1", 6000], "[v6]:port")
	check_eq(EnetTransport.split_address("fe80::1"), ["fe80::1", EnetTransport.DEFAULT_PORT], "bare v6")
	check_eq(EnetTransport.split_address(" game.example.org:7000 "), ["game.example.org", 7000], "name:port")
	check(EnetTransport.DEFAULT_PORT >= 49152 and EnetTransport.DEFAULT_PORT <= 65535, "default port is dynamic range")
	return true


## UPnP is optional and best effort. upnp_close() without an open mapping is
## refused. The real router round trip only runs with NET_TEST_UPNP=1 (it
## touches the local network): upnp_open() returns at once and the result
## arrives later as a signal, success or not.
func test_enet_upnp_is_non_blocking() -> bool:
	var t = EnetTransport.new()
	check_eq(t.upnp_close(), ERR_UNCONFIGURED, "nothing to close")
	if OS.get_environment("NET_TEST_UPNP") == "":
		return true
	t.upnp_discover_ms = 1500
	var got := []
	t.upnp_finished.connect(func(op, ok, msg, ip): got.append([op, ok, msg, ip]))
	var t0 := Time.get_ticks_msec()
	check_eq(t.upnp_open(EnetTransport.DEFAULT_PORT), OK, "upnp_open starts")
	check(Time.get_ticks_msec() - t0 < 200, "upnp_open does not block")
	check_eq(t.upnp_open(EnetTransport.DEFAULT_PORT), ERR_BUSY, "one at a time")
	check(poll_until([t], func(): return not got.is_empty(), 10000), "a result arrives")
	print("    upnp: %s" % str(got))
	if not got.is_empty() and got[0][1]:
		t.upnp_close()
		poll_until([t], func(): return got.size() >= 2, 10000)
	return true
