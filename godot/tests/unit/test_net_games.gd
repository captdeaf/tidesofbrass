extends "res://tests/net_test_case.gd"
## Full lockstep games over the loopback transport (M4 N1): every client
## reaches the same state hash every turn and the same final state as a local
## Match fed the same inputs; message delay and reordering change nothing;
## nothing secret is sent before every commit of its step is in.


## 2 clients, 3 players (two humans and an Easy bot run by the host), played
## until one Flagship is left (no turn limit).
func test_two_clients_with_bot_seat() -> bool:
	var ctx := start_net(["human", "human", "easy"], [HOST, 2, HOST], 11, "map1", false)
	pump(ctx, 20000)
	check_matches_reference(ctx, "2 clients")
	check(not ctx["sessions"][HOST].m.use_turn_limit, "played to the last ship")
	check_privacy(ctx["hub"], "2 clients")
	return true


## 3 clients, 5 players (3 humans, a Random and an Easy bot), turn limit,
## with delayed and reordered messages.
func test_three_clients_mixed_seats_with_delay() -> bool:
	var ctx := start_net(["human", "random", "human", "human", "easy"], [HOST, HOST, 2, 3, HOST], 23, "map2", true,
		7, func(hub):
			hub.min_delay = 0
			hub.max_delay = 3
			hub.reorder = true)
	pump(ctx, 20000)
	check_matches_reference(ctx, "3 clients")
	check_privacy(ctx["hub"], "3 clients")
	return true


## 6 clients, 6 human seats, turn limit.
func test_six_clients() -> bool:
	var ctx := start_net(["human", "human", "human", "human", "human", "human"], [HOST, 2, 3, 4, 5, 6], 37, "map3", true)
	pump(ctx, 20000)
	var ref := check_matches_reference(ctx, "6 clients")
	check_privacy(ctx["hub"], "6 clients")
	# The log every client holds is a full replay of the game.
	var replayed = Match.from_actions(JSON.parse_string(JSON.stringify(ctx["sessions"][4].m.actions)))
	check(replayed != null and replayed.state_hash() == ref["m"].state_hash(), "log replays to the same state")
	return true


## The same game with heavy delay + reordering (two different network rngs)
## and on a clean network gives identical results.
func test_reordering_and_delay_change_nothing() -> bool:
	var kinds := ["human", "human", "random", "human"]
	var owners := [HOST, 2, HOST, 3]
	var clean := start_net(kinds, owners, 51, "map1", true)
	pump(clean, 20000)
	var results := [clean]
	for hub_seed in [3, 99]:
		var ctx := start_net(kinds, owners, 51, "map1", true, hub_seed, func(hub):
			hub.min_delay = 0
			hub.max_delay = 6
			hub.reorder = true)
		pump(ctx, 40000)
		results.append(ctx)
	var want: Dictionary = Protocol.norm(clean["sessions"][HOST].m.to_dict())
	for ctx in results:
		check_eq(ctx["errors"], [], "inputs accepted")
		for p in ctx["sessions"]:
			var s = ctx["sessions"][p]
			check_eq(s.state, NetSession.State.OVER, "peer %d finished" % p)
			check_eq(s.hashes, clean["sessions"][HOST].hashes, "peer %d hashes equal the clean run" % p)
			check(Protocol.same_entry(s.m.to_dict(), want), "peer %d final state equals the clean run" % p)
	check_matches_reference(clean, "clean run")
	return true


## The UI-facing state while planning: who has locked in, who we wait for.
func test_lock_in_state_for_ui() -> bool:
	var ctx := start_net(["human", "human", "human"], [HOST, 2, 3], 5, "map1", true)
	var hold := {"on": true}
	ctx["hold"] = func(c, p, _seat, kind): return hold["on"] and kind == "plan" and p == 3
	var requests := []
	ctx["sessions"][3].input_requested.connect(func(kind, seat): requests.append([kind, seat]))
	pump(ctx, 500, func(): return ctx["sessions"][HOST].locked_in().size() == 2 and ctx["hub"].idle())
	var host = ctx["sessions"][HOST]
	check_eq(host.phase(), "planning", "planning")
	check_eq(host.locked_in(), [0, 1], "seats 0 and 1 locked in")
	check_eq(host.waiting_for(), [2], "waiting for seat 2")
	check_eq(ctx["sessions"][3].input_needed(), "plan", "seat 2 is asked to plan")
	check(["plan", 2] in requests, "input_requested(plan, 2)")
	check_eq(host.submit_plan(["", "", ""]), "Already locked in", "can't change a locked-in plan")
	check_eq(host.m.players[1].plan, ["", "", ""], "no other plan applied before reveal")
	for p in ctx["sessions"]:
		for a in ctx["sessions"][p].m.actions:
			check(not (str(a["type"]) == "plan" and int(a["turn"]) == host.m.turn),
				"peer %d: no unrevealed plan in the log" % p)
	var v: Dictionary = host.view()
	check_eq(int(v["viewer"]), 0, "view is seat 0's")
	check(not v.has("seed") and not v["config"].has("seed"), "no seed in the view")
	hold["on"] = false
	pump(ctx, 20000)
	check_matches_reference(ctx, "ui state game")
	return true
