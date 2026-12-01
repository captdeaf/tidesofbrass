extends "res://tests/net_test_case.gd"
## The lobby owner removes (kicks) a stalled player (rules v0.29 "Online
## play: removed players"; NetSession.kick() -> Match.remove_player()): at
## any point of a turn, every client applies the removal at the same log
## position; kicking the missing player ends a pause; a kicked player can
## come back and watch; nobody but the lobby owner can kick.

const KINDS3 := ["human", "human", "human"]
const OWNERS3 := [HOST, 2, 3]


## Records player_kicked per peer: {peer: [seats]}.
func _watch_kicks(ctx: Dictionary) -> Dictionary:
	var got := {}
	for p in ctx["sessions"]:
		got[p] = []
		ctx["sessions"][p].player_kicked.connect(func(seat): got[p].append(seat))
	return got


## Index of the remove_player entry for `seat` in s's log, -1 if none.
func _removal_at(s, seat: int) -> int:
	for k in range(s.m.actions.size()):
		var a: Dictionary = s.m.actions[k]
		if str(a["type"]) == "remove_player" and int(a["player"]) == seat:
			return k
	return -1


## Kick `seat` now, play to the end, and check every client agrees.
func _kick_and_finish(ctx: Dictionary, seat: int, label: String) -> int:
	var got := _watch_kicks(ctx)
	var host = ctx["sessions"][HOST]
	check_eq(host.kick(seat), "", label + ": kick accepted")
	# One at a time (or, when nobody had to report, already applied).
	check(host.kick(seat) in ["A removal is already in progress", "Player is already sunk"], label + ": no second kick")
	pump(ctx, 20000)
	var at := _removal_at(host, seat)
	check(at > 0, label + ": the host removed the seat")
	for p in ctx["sessions"]:
		check_eq(got[p], [seat], "%s: peer %d saw player_kicked(%d) once" % [label, p, seat])
		check_eq(_removal_at(ctx["sessions"][p], seat), at, "%s: peer %d removed it at the same log position" % [label, p])
		check(not ctx["sessions"][p].kick_in_progress(), "%s: peer %d is not frozen" % [label, p])
	check(not host.m.players[seat].alive, label + ": the Flagship sank")
	check_clients_agree(ctx, label)
	return at


func test_kick_during_planning() -> bool:
	var ctx := start_net(["human", "human", "human", "easy"], [HOST, 2, 3, HOST], 61, "map2", true)
	ctx["hold"] = func(c, p, _seat, kind): return p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 stalls on turn 2's plan")
	var host = ctx["sessions"][HOST]
	pump(ctx, 200, func(): return host.locked_in() == [0, 2, 3] and ctx["hub"].idle())
	check_eq(host.waiting_for(), [1], "everyone waits for seat 1")
	var at := _kick_and_finish(ctx, 1, "planning")
	var a: Dictionary = host.m.actions[at]
	check_eq(int(a["turn"]), 2, "removed in turn 2")
	check_eq(str(host.m.actions[at - 1]["type"]), "start_turn", "before any seal of the turn")
	var s2 = ctx["sessions"][2]
	check_eq(s2.input_needed(1), "", "the kicked seat is asked for nothing")
	return true


func test_kick_during_revealing() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	# Peer 2 stalls: its cards never arrive (it still receives everything,
	# so it runs ahead of the others and has to rewind to the removal point).
	ctx["hub"].drop_filter = func(from, _to, msg): return from == 2 and str(msg.get("t")) == Protocol.SLOT and int(msg["turn"]) >= 2
	var host = ctx["sessions"][HOST]
	pump(ctx, 20000, func(): return host.phase() == "revealing" and host.m.turn >= 2 and host.waiting_for() == [1] and ctx["hub"].idle())
	check_eq(host.phase(), "revealing", "the host waits for seat 1's card")
	var behind: int = host.m.actions.size()
	check(ctx["sessions"][2].m.actions.size() > behind, "peer 2 is ahead")
	var at := _kick_and_finish(ctx, 1, "revealing")
	check_eq(at, behind, "removed where the others were waiting")
	var resolved := false
	for k in range(at - 1, 0, -1):
		var t := str(host.m.actions[k]["type"])
		if t == "start_turn":
			break
		resolved = resolved or t == "resolve_turn"
	check(resolved, "mid-turn: the turn had started resolving")
	return true


func test_kick_during_choosing() -> bool:
	var found := false
	for seed in [5, 11, 23, 37, 51, 61, 77, 91]:
		var ctx := start_net(KINDS3, OWNERS3, seed, "map1", true)
		ctx["hold"] = func(_c, p, _seat, kind): return p == 2 and kind == "choice"
		if not run_to_held(ctx, 2, 1, "choice", 1):
			continue
		found = true
		pump(ctx, 200, func(): return ctx["hub"].idle())
		check_eq(ctx["sessions"][HOST].phase(), "choosing", "the host waits in the Change Orders pause")
		_kick_and_finish(ctx, 1, "choosing (seed %d)" % seed)
		break
	check(found, "some seed gives peer 2 a Change Orders choice")
	return true


func test_kick_during_shopping() -> bool:
	var ctx := start_net(["human", "human", "random"], [HOST, 2, HOST], 13, "map1", true)
	ctx["hold"] = func(c, p, _seat, kind): return p == 2 and kind == "shop" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "shop", 2), "peer 2 stalls while shopping")
	pump(ctx, 200, func(): return ctx["hub"].idle())
	check_eq(ctx["sessions"][HOST].phase(), "shopping", "the host waits for seat 1's purchases")
	_kick_and_finish(ctx, 1, "shopping")
	return true


## Removing the last opponent ends the game.
func test_kick_last_opponent_ends_the_game() -> bool:
	var ctx := start_net(["human", "human"], [HOST, 2], 7, "map1", true)
	ctx["hold"] = func(c, p, _seat, kind): return p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 stalls")
	check_eq(ctx["sessions"][HOST].kick(1), "", "kick")
	pump(ctx, 2000)
	for p in ctx["sessions"]:
		var s = ctx["sessions"][p]
		check_eq(s.state, NetSession.State.OVER, "peer %d: game over" % p)
		check_eq(s.m.winners(), [0], "peer %d: the host's seat wins" % p)
	check_clients_agree(ctx, "last opponent")
	return true


## Kicking the missing player ends the pause (unless someone else is missing
## too); the kicked player can come back and watch.
func test_kick_of_disconnected_player_resumes_and_it_can_watch() -> bool:
	var ctx := start_net(["human", "human", "human", "human"], [HOST, 2, 3, 4], 61, "map2", true)
	ctx["hold"] = func(c, p, _seat, kind): return p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 stalls")
	var host = ctx["sessions"][HOST]
	var got := _watch_kicks(ctx)
	ctx["hub"].disconnect_peer(2)
	ctx["hub"].disconnect_peer(3)
	pump(ctx, 5, func(): return false)
	check(host.paused, "paused")
	check_eq(host.missing_peers(), [2, 3], "two players missing")
	check_eq(host.kick(1), "", "the host may kick while paused")
	pump(ctx, 20, func(): return false)
	check_eq(host.kicked_seats(), [1], "seat 1 removed")
	check(host.paused, "still paused: peer 3 is missing too")
	check_eq(host.missing_peers(), [3], "only peer 3 missing")
	check_eq(ctx["sessions"][4].missing_peers(), [3], "peer 4 agrees")
	check_eq(got[HOST], [1], "host saw the kick")
	ctx["hub"].reconnect_peer(3)
	pump(ctx, 20000, func(): return host.m.turn >= 4 or host.state != NetSession.State.PLAYING)
	check(not host.paused, "resumed")
	check_eq(got[3], [1], "peer 3 learned of the kick when it rejoined")
	# The kicked player's client restarts and rejoins: it watches.
	var fresh = NetSession.new(ctx["hub"].connect_peer(2))
	ctx["sessions"][2] = fresh
	ctx["fresh"] = [2]
	fresh.join()
	pump(ctx, 200, func(): return fresh.state == NetSession.State.PLAYING)
	check_eq(fresh.state, NetSession.State.PLAYING, "the kicked player is back in")
	check_eq(fresh.view_seat(), 1, "it views from its old seat")
	check_eq(fresh.kicked_seats(), [1], "and knows it was removed")
	check(not host.paused, "its return does not pause anyone")
	pump(ctx, 20000)
	check_eq(fresh.input_needed(1), "", "it is asked for nothing")
	check(fresh.submit_plan(["", "", ""], 1) != "", "and can't play")
	check_clients_agree(ctx, "kick while disconnected", [])
	return true


## Only the lobby owner may kick: the API refuses others, and forged kick
## messages from another peer are ignored.
func test_kick_from_a_non_host_is_refused() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "turn 2")
	var s2 = ctx["sessions"][2]
	check_eq(s2.kick(0), "Only the lobby owner can remove a player", "a player can't kick")
	var at: int = s2.m.actions.size()
	s2.transport.send_all({"t": Protocol.KICK, "id": "f".repeat(32), "seat": 0, "from": at})
	s2.transport.send_all({"t": Protocol.KICK_GO, "id": "f".repeat(32), "seat": 0, "at": at, "from": at, "log": [],
		"cancel": false})
	pump(ctx, 20, func(): return false)
	for p in ctx["sessions"]:
		check(not ctx["sessions"][p].kick_in_progress(), "peer %d ignored the forged kick" % p)
		check_eq(ctx["sessions"][p].kicked_seats(), [], "peer %d removed nobody" % p)
	st["on"] = false
	pump(ctx, 20000)
	check_matches_reference(ctx, "forged kick")
	return true


## A member's kick_ack carries extra log entries (a removal of the host's
## seat, a seal the host never saw, junk). The host applies only entries it
## can verify from its own pool: none of them is applied or forwarded.
func test_forged_kick_ack_entries_are_refused() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	ctx["hold"] = func(c, p, _seat, kind): return p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 stalls on turn 2's plan")
	pump(ctx, 200, func(): return ctx["hub"].idle())
	var host = ctx["sessions"][HOST]
	var turn: int = host.m.turn
	var size: int = host.m.actions.size()
	ctx["hub"].mutate = func(from, _to, msg):
		if from == 3 and str(msg.get("t")) == Protocol.KICK_ACK:
			msg["log"].append({"type": "seal", "turn": turn, "player": 2, "filled": [false, false, false]})
			msg["log"].append({"type": "remove_player", "turn": turn, "player": 0})
			msg["log"].append(5)
			msg["log"].append({"type": "reveal_slot", "turn": turn, "tick": 0, "player": 2, "card": "heave_to__hold"})
			msg["actions"] = size + 4
		return msg
	var got := _watch_kicks(ctx)
	check_eq(host.kick(1), "", "kick")
	pump(ctx, 20000)
	check_eq(_removal_at(host, 1), size, "removed where the host was: nothing forged was applied")
	check_eq(_removal_at(host, 0), -1, "the host's seat was never removed")
	for e in ctx["hub"].traffic:
		if str(e["msg"].get("t")) == Protocol.KICK_GO:
			for a in e["msg"]["log"]:
				check(not (str(a.get("type")) in ["seal", "remove_player", "reveal_slot"]), "kick_go forwards nothing forged: %s" % str(a))
	for p in ctx["sessions"]:
		check_eq(got[p], [1], "peer %d saw only seat 1 removed" % p)
	check_clients_agree(ctx, "forged kick_ack")
	return true


## A member that never answers `kick` holds the removal. The host sees whom
## it waits for, can cancel (everyone is released) or retarget the removal
## at the silent member's seat.
func test_silent_member_kick_can_be_cancelled_or_retargeted() -> bool:
	var ctx := start_net(KINDS3, OWNERS3, 5, "map1", true)
	var st := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return st["on"] and p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	check(run_to_held(ctx, 2, 1, "plan", 2), "peer 2 stalls on turn 2's plan")
	pump(ctx, 200, func(): return ctx["hub"].idle())
	ctx["hub"].drop_filter = func(from, _to, msg): return from == 3 and str(msg.get("t")) == Protocol.KICK_ACK
	var host = ctx["sessions"][HOST]
	check_eq(host.kick(1), "", "kick seat 1")
	pump(ctx, 30, func(): return false)
	check(host.kick_in_progress(), "still waiting")
	check_eq(host.kick_waiting_for(), [3], "for peer 3")
	check_eq(host.kick(1), "A removal is already in progress", "no second kick of the same seat")
	check_eq(ctx["sessions"][2].cancel_kick(), "Only the lobby owner can remove a player", "only the host cancels")
	check_eq(host.cancel_kick(), "", "cancel")
	check_eq(host.cancel_kick(), "No removal is waiting", "nothing left to cancel")
	pump(ctx, 30, func(): return false)
	for p in ctx["sessions"]:
		check(not ctx["sessions"][p].kick_in_progress(), "peer %d released" % p)
		check_eq(ctx["sessions"][p].kicked_seats(), [], "peer %d removed nobody" % p)
	check_eq(host.kick(1), "", "kick seat 1 again")
	pump(ctx, 30, func(): return false)
	check_eq(host.kick_waiting_for(), [3], "peer 3 is silent again")
	check_eq(host.kick(2), "", "retarget at the silent member's seat")
	pump(ctx, 50, func(): return false)
	for p in ctx["sessions"]:
		check_eq(ctx["sessions"][p].kicked_seats(), [2], "peer %d removed seat 2" % p)
		check(not ctx["sessions"][p].kick_in_progress(), "peer %d done" % p)
	st["on"] = false
	pump(ctx, 20000)
	check_clients_agree(ctx, "silent member")
	return true


## A client finished a turn (end_turn, hash sent) that the host had not:
## the host never got seat 1's finish. The host removes seat 1 before that
## point; the client rewinds across its end_turn (or, if it was away,
## takes the host's log on rejoin) and hashes the turn again under a new
## removal epoch: no false desync, and everyone agrees.
func _rewind_across_end_turn(mode: String) -> void:
	var found := false
	for seed in [5, 7, 13, 17, 23]:
		var ctx := start_net(KINDS3, OWNERS3, seed, "map1", true)
		var host = ctx["sessions"][HOST]
		var st := {"turn": -1}
		ctx["hub"].drop_filter = func(from, to, msg):
			if from != 2 or to != HOST or str(msg.get("t")) != Protocol.FINISH:
				return false
			if st["turn"] < 0 and int(msg["turn"]) >= 2 and host.m.phase == Match.Phase.MARKET \
					and int(msg["turn"]) == host.m.turn and host.m.shopping_order().back() == 1:
				st["turn"] = int(msg["turn"])
			return int(msg["turn"]) == st["turn"]
		var s3 = ctx["sessions"][3]
		pump(ctx, 20000, func(): return st["turn"] > 0 and s3.hashes.has(st["turn"]) and ctx["hub"].idle() \
			or host.state != NetSession.State.PLAYING)
		if st["turn"] < 0 or not s3.hashes.has(st["turn"]):
			continue
		found = true
		var turn: int = st["turn"]
		check_eq(host.m.current_shopper(), 1, mode + ": the host waits for seat 1's finish")
		check(not host.hashes.has(turn), mode + ": the host has not ended the turn")
		var old: String = s3.hashes[turn]
		if mode == "resync":
			ctx["hub"].disconnect_peer(3)
			pump(ctx, 3, func(): return false)
		check_eq(host.kick(1), "", mode + ": kick seat 1")
		if mode == "resync":
			pump(ctx, 10, func(): return false)
			check_eq(host.kicked_seats(), [1], mode + ": removed while peer 3 is away")
			ctx["hub"].reconnect_peer(3)
		pump(ctx, 20000)
		check(s3.hashes.has(turn) and s3.hashes[turn] != old, mode + ": peer 3 hashed turn %d again" % turn)
		check_eq(s3.hashes.get(turn), host.hashes.get(turn), mode + ": and agrees with the host")
		check_clients_agree(ctx, "rewind across end_turn (%s, seed %d)" % [mode, seed])
		break
	check(found, mode + ": some seed has seat 1 shopping last while peer 3 runs ahead")


func test_rewind_across_end_turn_after_kick_is_no_desync() -> bool:
	_rewind_across_end_turn("rewind")
	return true


func test_resync_across_end_turn_after_kick_is_no_desync() -> bool:
	_rewind_across_end_turn("resync")
	return true
