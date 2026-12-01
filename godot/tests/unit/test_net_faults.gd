extends "res://tests/net_test_case.gd"
## Lockstep faults (M4): commit-reveal cheating in sealed turns (D3: the game
## freezes naming the offender, the host removes it, the rest play on), invalid
## and forged inputs, version mismatch at join, desync detection, and
## disconnects that pause the game until the player rejoins by log replay
## (mid-planning, mid-reveal, mid-choice, mid-shopping).

const KINDS3 := ["human", "human", "human"]
const OWNERS3 := [HOST, 2, 3]


## Engine inputs of `type` logged for `turn` (e.g. seal, reveal_slot).
func _logged(s, type: String, turn: int) -> int:
	var n := 0
	for a in s.m.actions:
		if str(a["type"]) == type and int(a.get("turn", -1)) == turn:
			n += 1
	return n


## Disconnect peer `p` now, check that every other client pauses and that
## nothing advances (inputs are refused), for a few network steps.
func _check_paused(ctx: Dictionary, p: int, label: String) -> void:
	ctx["hub"].disconnect_peer(p)
	var others := []
	for q in ctx["sessions"]:
		if q != p:
			others.append(q)
	pump(ctx, 3, func(): return false)
	var sizes := {}
	for q in others:
		var s = ctx["sessions"][q]
		check(s.paused, "%s: peer %d paused" % [label, q])
		check_eq(s.missing_peers(), [p], "%s: peer %d sees peer %d missing" % [label, q, p])
		check(not s.missing_seats().is_empty(), "%s: missing seats listed" % label)
		sizes[q] = s.m.actions.size()
		for seat in s.local_human_seats():
			check(s.submit_plan(["", "", ""], seat).contains("paused"), "%s: inputs refused while paused" % label)
			check(s.finish_shopping(seat).contains("paused"), "%s: shopping refused while paused" % label)
	pump(ctx, 30, func(): return false)
	for q in others:
		check_eq(ctx["sessions"][q].m.actions.size(), sizes[q], "%s: peer %d did not advance while paused" % [label, q])
		check_eq(ctx["sessions"][q].error, "", "%s: peer %d no error while paused" % [label, q])


# ---------------------------------------------------------------- commit-reveal (D3: freeze, kick, play on)

## Designer ruling D3: a violation freezes the game on every client that
## sees it, naming the offender; nothing that failed its check is applied;
## the lobby owner removes the offender and the others play on, ending equal
## to a reference game in which that seat was removed at that point.
func test_sealed_reveal_that_differs_from_commit_freezes_then_kick_plays_on() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	# Peer 2 reveals a different card for its turn-2 slots than it committed.
	ctx["hub"].mutate = func(from, _to, msg):
		if from == 2 and str(msg.get("t")) == Protocol.SLOT and int(msg["turn"]) == 2:
			msg["card"] = "heave_to__hold" if msg["card"] != "heave_to__hold" else "full_ahead__s2"
		return msg
	var host = ctx["sessions"][HOST]
	var seen := []
	host.frozen_changed.connect(func(on, seats, _why): seen.append([on, seats]))
	pump(ctx, 20000, func(): return host.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	check_frozen(ctx, [HOST, 3], 1, "does not match its commit", "bad reveal")
	check_eq(host.offender_seats(), [1], "exactly the cheater is named")
	check_eq(host.offender_peers(), [2], "and its peer")
	check_eq(host.error_kind, "", "no fatal error")
	check_eq(host.input_needed(0), "", "nothing is asked while frozen")
	var turn: int = host.m.turn
	var tick: int = host.m.next_tick()
	for p in [HOST, 3]:
		var s = ctx["sessions"][p]
		var applied := 0
		for a in s.m.actions:
			if str(a["type"]) == "reveal_slot" and int(a["turn"]) == turn and int(a["tick"]) == tick:
				applied += 1
		check_eq(applied, 0, "peer %d applied no card of that tick" % p)
	check_eq(host.kick(1), "", "the lobby owner removes the offender")
	pump(ctx, 20000)
	check_eq(seen, [[true, [1]], [false, []]], "frozen_changed on, then off")
	check_matches_reference(ctx, "bad reveal, kicked", {"seat": 1, "turn": turn, "tick": tick, "at": "reveals"})
	return true


## A drift slot whose salt does not open its commitment (the player sealed a
## card slot as empty after seeing the others' commits).
func test_seal_that_differs_from_commit_freezes_then_kick_plays_on() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	ctx["hub"].mutate = func(from, _to, msg):
		if from == 2 and str(msg.get("t")) == Protocol.SEAL and int(msg["turn"]) == 2:
			for k in range(3):
				if msg["filled"][k]:
					msg["filled"][k] = false
					msg["salts"][k] = "0".repeat(32)
					break
		return msg
	var host = ctx["sessions"][HOST]
	pump(ctx, 20000, func(): return host.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	check_frozen(ctx, [HOST, 3], 1, "sealed slot", "bad seal")
	for p in [HOST, 3]:
		check_eq(_logged(ctx["sessions"][p], "seal", 2), 0, "peer %d applied no turn-2 seal" % p)
	check_eq(host.kick(1), "", "kick the offender")
	pump(ctx, 20000)
	check_matches_reference(ctx, "bad seal, kicked", {"seat": 1, "turn": 2, "at": "seals"})
	return true


func test_invalid_plan_freezes_then_kick_plays_on() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "plan"
	check(run_to_held(ctx, 2, 1, "plan", 1), "peer 2 asked to plan")
	# A modified client commits to a card it does not hold (skipping the
	# local check that submit_plan() makes).
	var cheat = ctx["sessions"][2]
	check(cheat.submit_plan(["no_such_card", "", ""], 1) != "", "the honest API refuses it")
	cheat._commit_plan(1, ["no_such_card", "", ""])
	var host = ctx["sessions"][HOST]
	pump(ctx, 2000, func(): return host.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	check_frozen(ctx, [HOST, 3], 1, "invalid card for tick 1", "invalid plan")
	for p in [HOST, 3]:
		check_eq(_logged(ctx["sessions"][p], "reveal_slot", 1), 0, "peer %d applied no card" % p)
	check_eq(host.kick(1), "", "kick the offender")
	pump(ctx, 20000)
	check_clients_agree(ctx, "invalid plan, kicked")
	return true


## Peer 2 shows peer 3 a different commit than everyone else. Nobody can
## tell whether peer 2 equivocated or peer 3 lies about what it saw, so a
## client may name both seats; removing either lifts the freeze.
func test_equivocating_commits_are_detected() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	ctx["hub"].mutate = func(from, to, msg):
		if from == 2 and to == 3 and str(msg.get("t")) == Protocol.COMMIT and str(msg["step"]) == "1:plan":
			msg["slots"][2] = "other".sha256_text()
		return msg
	var host = ctx["sessions"][HOST]
	pump(ctx, 2000, func(): return host.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	for p in [HOST, 3]:
		var s = ctx["sessions"][p]
		check(s.frozen(), "peer %d froze" % p)
		check(1 in s.offender_seats(), "peer %d suspects seat 1: %s (%s)" % [p, s.offender_seats(), s.freeze_reason()])
		check(s.freeze_reason().contains("different commits") or s.freeze_reason().contains("does not match its commit"),
			"peer %d: %s" % [p, s.freeze_reason()])
	check(host.freeze_reason().contains("different commits"), "host: " + host.freeze_reason())
	for p in ctx["sessions"]:
		check_eq(_logged(ctx["sessions"][p], "seal", 1), 0, "peer %d applied no seal" % p)
	check_eq(host.kick(1), "", "kick the equivocator")
	pump(ctx, 20000)
	check_clients_agree(ctx, "equivocation, kicked")
	return true


func test_input_for_a_seat_you_do_not_own_freezes_naming_the_sender() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	pump(ctx, 2000, func(): return ctx["sessions"][HOST].m.turn == 1)
	var h := "x".sha256_text()
	ctx["sessions"][3].transport.send_all({"t": Protocol.COMMIT, "step": "1:plan", "turn": 1, "seat": 0,
		"slots": [h, h, h]})
	pump(ctx, 50, func(): return ctx["sessions"][HOST].frozen() and ctx["sessions"][2].frozen())
	check_frozen(ctx, [HOST, 2], 2, "does not own", "forged seat")
	check_eq(ctx["sessions"][HOST].offender_peers(), [3], "the sender is named")
	check_eq(ctx["sessions"][HOST].kick(2), "", "kick it")
	pump(ctx, 20000)
	check_clients_agree(ctx, "forged seat, kicked")
	return true


# ---------------------------------------------------------------- versions

func test_version_mismatch_is_refused_at_join() -> bool:
	var hub = LoopbackHub.new()
	var host = NetSession.new(hub.connect_peer(1))
	var bad_cards = NetSession.new(hub.connect_peer(2))
	var bad_log = NetSession.new(hub.connect_peer(3))
	bad_cards.local_versions["cards_version"] = "0.1"
	bad_log.local_versions["log_version"] = Match.LOG_VERSION - 1
	var refused := []
	bad_cards.join_refused.connect(func(r): refused.append(r))
	check_eq(host.host({"seats": ["human", "human"], "seed": 9}), "", "host")
	bad_cards.join()
	bad_log.join()
	for _k in range(10):
		hub.step()
		for s in [host, bad_cards, bad_log]:
			s.poll()
	for s in [bad_cards, bad_log]:
		check_eq(s.state, NetSession.State.FAILED, "mismatched client stopped")
		check_eq(s.error_kind, "refused", "refused")
	check(bad_cards.error.contains("cards_version"), "names the cards version: " + bad_cards.error)
	check(bad_log.error.contains("log_version"), "names the log version: " + bad_log.error)
	check_eq(refused.size(), 1, "join_refused emitted")
	check_eq(str(host.session["seats"][1]["peer"]), "", "the seat stays free")
	check_eq(host.start_game(), "A human seat is still empty", "can't start without the seat")
	var good = NetSession.new(hub.connect_peer(4))
	good.join()
	for _k in range(10):
		hub.step()
		for s in [host, good]:
			s.poll()
	check_eq(good.state, NetSession.State.LOBBY, "a matching client joins")
	check_eq(host.seat_owner(1), 4, "and takes the seat")
	check_eq(host.start_game(), "", "start")
	return true


func test_version_mismatch_is_refused_on_rejoin() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	pump(ctx, 2000, func(): return ctx["sessions"][HOST].m.turn == 2)
	ctx["hub"].disconnect_peer(3)
	pump(ctx, 3, func(): return false)
	var fresh = NetSession.new(ctx["hub"].connect_peer(3))
	fresh.local_versions["cards_version"] = "9.9"
	ctx["sessions"][3] = fresh
	fresh.join()
	pump(ctx, 20, func(): return false)
	check_eq(fresh.error_kind, "refused", "refused: " + fresh.error)
	check(ctx["sessions"][HOST].paused, "the game stays paused")
	return true


# ---------------------------------------------------------------- desync

func test_desync_is_detected_at_the_next_hash_check() -> bool:
	var ctx := start_net(["human", "human", "random"], [HOST, 2, HOST], 5, "map1", true)
	pump(ctx, 2000, func(): return ctx["sessions"][2].m != null and ctx["sessions"][2].m.turn == 1)
	# Tamper with one client's state (nothing that changes the turn's flow).
	var s2 = ctx["sessions"][2]
	s2.m.market_discard.append(s2.m.market_row[0])
	var seen := []
	ctx["sessions"][HOST].desync_detected.connect(func(t, msg): seen.append([t, msg]))
	pump(ctx, 2000)
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		check_eq(s.error_kind, "desync", "peer %d stopped on a desync" % p)
		check(s.error.contains("turn 1"), "peer %d names turn 1: %s" % [p, s.error])
		check_eq(_logged(s, "seal", 2), 0, "peer %d: turn 2 was never sealed" % p)
	check_eq(seen.size(), 1, "desync_detected emitted once")
	check_eq(seen[0][0] if not seen.is_empty() else -1, 1, "for turn 1")
	return true


# ---------------------------------------------------------------- disconnect and rejoin

## Mid-planning: the same client object comes back (network blip).
func test_disconnect_mid_planning_pauses_and_rejoin_resumes() -> bool:
	var ctx := start_net(["human", "human", "easy", "human"], [HOST, 2, HOST, 3], 61, "map2", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	var pauses := []
	ctx["sessions"][HOST].paused_changed.connect(func(on, missing): pauses.append([on, missing]))
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 is planning turn 2")
	_check_paused(ctx, 2, "mid-planning")
	ctx["hub"].reconnect_peer(2)
	st["on"] = false
	pump(ctx, 20000)
	check_eq(pauses.slice(0, 2), [[true, [2]], [false, []]], "host paused then resumed")
	check_matches_reference(ctx, "mid-planning")
	return true


## Mid-choice: the client restarts (a fresh NetSession), restores the secrets
## it stored (export_secrets / import_secrets: its sealed cards and salts) and
## rebuilds the game from the log it gets on rejoin.
func test_disconnect_mid_choice_fresh_client_rejoins() -> bool:
	var found := false
	for seed in [5, 11, 23, 37, 51, 61, 77, 91]:
		var ctx := start_net(KINDS3, OWNERS3, seed, "map1", true)
		var st := {"on": true}
		ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "choice"
		if not run_to_held(ctx, 2, 1, "choice", 1):
			continue
		found = true
		check_eq(ctx["sessions"][HOST].phase(), "choosing", "host is choosing too")
		_check_paused(ctx, 2, "mid-choice")
		var stored: Dictionary = JSON.parse_string(JSON.stringify(ctx["sessions"][2].export_secrets()))
		var fresh = NetSession.new(ctx["hub"].connect_peer(2))
		fresh.import_secrets(stored)
		ctx["sessions"][2] = fresh
		ctx["fresh"] = [2]
		fresh.join()
		st["on"] = false
		pump(ctx, 20000)
		check_matches_reference(ctx, "mid-choice (seed %d)" % seed)
		break
	check(found, "some seed gives peer 2 a Change Orders choice")
	return true


## Mid-shopping: peer 2's buy is lost in flight as it disconnects; the same
## client comes back and its resend completes the purchase on every client.
func test_disconnect_mid_shopping_resends_lost_input() -> bool:
	var ctx := start_net(["human", "human", "random"], [HOST, 2, HOST], 13, "map1", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "shop" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "shop", 2), "peer 2 is shopping on turn 2")
	var s2 = ctx["sessions"][2]
	var row := human_shop_step(s2.m, 1, ctx["seed"])
	check_eq(s2.buy(row, 1) if row >= 0 else s2.finish_shopping(1), "", "peer 2 acts")
	var host_size: int = ctx["sessions"][HOST].m.actions.size()
	check_eq(s2.m.actions.size(), host_size + 1, "applied locally")
	_check_paused(ctx, 2, "mid-shopping")
	check_eq(ctx["sessions"][HOST].m.actions.size(), host_size, "the lost input never reached the host")
	ctx["hub"].reconnect_peer(2)
	st["on"] = false
	pump(ctx, 20000)
	check_matches_reference(ctx, "mid-shopping")
	return true


## The lobby owner (who runs the bot seats) drops mid-planning.
func test_host_disconnect_pauses_and_resumes() -> bool:
	var ctx := start_net(["human", "random", "human"], [HOST, HOST, 2], 17, "map3", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 3
	check(run_to_held(ctx, HOST, 0, "plan", 3), "host planning turn 3")
	_check_paused(ctx, HOST, "host drop")
	ctx["hub"].reconnect_peer(HOST)
	st["on"] = false
	pump(ctx, 20000)
	check_matches_reference(ctx, "host drop")
	return true


## Mid-reveal: peer 2's card for a tick is lost in flight as it drops, while
## the others wait in REVEALING for it. reuse: the same client comes back
## (its resent card completes the tick); restore: a restarted client with the
## secrets it stored; lose: a restarted client without them.
func _rejoin_mid_revealing(mode: String) -> Dictionary:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"block": true}
	ctx["hub"].drop_filter = func(from, _to, msg): return st["block"] and from == 2 and str(msg.get("t")) == Protocol.SLOT and int(msg["turn"]) >= 2
	var host = ctx["sessions"][HOST]
	pump(ctx, 20000, func(): return host.phase() == "revealing" and host.m.turn >= 2 and host.waiting_for() == [1] and ctx["hub"].idle())
	check_eq(host.phase(), "revealing", mode + ": the host waits for seat 1's card")
	var stored: Dictionary = JSON.parse_string(JSON.stringify(ctx["sessions"][2].export_secrets()))
	_check_paused(ctx, 2, "mid-revealing " + mode)
	check_eq(host.phase(), "revealing", mode + ": still revealing")
	st["block"] = false
	if mode == "reuse":
		ctx["hub"].reconnect_peer(2)
	else:
		var fresh = NetSession.new(ctx["hub"].connect_peer(2))
		if mode == "restore":
			fresh.import_secrets(stored)
		ctx["sessions"][2] = fresh
		ctx["fresh"] = [2]
		fresh.join()
	pump(ctx, 20000)
	return ctx


func test_rejoin_mid_revealing_same_client() -> bool:
	var ctx := _rejoin_mid_revealing("reuse")
	check_matches_reference(ctx, "mid-revealing, same client")
	return true


func test_rejoin_mid_revealing_restarted_client_with_stored_secrets() -> bool:
	var ctx := _rejoin_mid_revealing("restore")
	check_matches_reference(ctx, "mid-revealing, restarted client")
	return true


## Without its secrets the restarted client freezes ("secret_lost", its own
## seat named) and tells the host; the others wait for that seat; the host
## removes it, and the restarted client thaws and watches to the end.
func test_rejoin_mid_revealing_without_secrets_is_reported() -> bool:
	var ctx := _rejoin_mid_revealing("lose")
	var fresh = ctx["sessions"][2]
	check(fresh.frozen(), "the restarted client froze")
	check_eq(fresh.freeze_kind(), "secret_lost", "it can't reveal: " + fresh.freeze_reason())
	check_eq(fresh.offender_seats(), [1], "its own seat is named")
	check(fresh.freeze_reason().contains("seat 1"), "names the seat: " + fresh.freeze_reason())
	check_eq(fresh.error, "", "no fatal error")
	var host = ctx["sessions"][HOST]
	check_eq(host.error, "", "the others just wait (the host may kick)")
	check(not host.frozen(), "the host is not frozen")
	check_eq(host.waiting_for(), [1], "waiting for seat 1")
	var rep: Array = host.reports()
	check_eq(rep.size(), 1, "the host got the frozen client's report")
	if rep.size() == 1:
		check_eq(rep[0]["peer"], 2, "from peer 2")
		check_eq(rep[0]["seats"], [1], "naming seat 1")
	check_eq(host.kick(1), "", "the host removes it")
	pump(ctx, 20000)
	check(not fresh.frozen(), "the restarted client thawed")
	check_eq(host.reports(), [], "reports cleared by the removal")
	check_clients_agree(ctx, "lost secrets, kicked")
	return true
