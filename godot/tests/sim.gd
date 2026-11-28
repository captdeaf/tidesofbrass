extends SceneTree
## Headless balance simulator. Plays many bot-vs-bot games and prints a JSON
## summary: game length, seat win rates, how often each card is bought.
##   godot --headless --path godot -s res://tests/sim.gd -- games=200 players=2 map=map1 seed=1
## Options:
##   bots=hard,random   bot kind per seat (Bots.KINDS), cycled across seats.
##                      Without bots= the old RandomBot path runs unchanged
##                      (one shared rng), so old numbers stay comparable.
##                      Tuning variants: normal@spend_weight=0.3@samples=4.
##   seat_rotate=1      shift the kinds one seat per game (fair seat mix).
##   manual=1           manual placement through each bot's place().
##   turn_limit=1       optional turn-15 rule.
## With bots= the summary adds win rate per kind (95% Wilson interval),
## per-kind plan() timing and buys per kind, and hand sizes per kind (rules
## v0.26: every owned card is in hand): hand_avg (at the start of each turn,
## ships afloat), hand_max, hand_end_avg (survivors at game end).

const Match = preload("res://scripts/core/match.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const Bots = preload("res://scripts/ai/bots.gd")
const HeuristicBot = preload("res://scripts/ai/heuristic_bot.gd")


func _init() -> void:
	var opts := {"games": 100, "players": 2, "map": "map1", "seed": 1, "turns": 40,
		"bots": "", "seat_rotate": 0, "manual": 0, "turn_limit": 0}
	for a in OS.get_cmdline_user_args():
		var kv: PackedStringArray = a.split("=", true, 1)
		if kv.size() == 2:
			opts[kv[0]] = kv[1] if kv[0] in ["map", "bots"] else int(kv[1])
	if str(opts["bots"]) == "":
		_run_legacy(opts)
	else:
		_run_bots(opts)
	quit(0)


## The original RandomBot simulation, byte for byte the same output.
func _run_legacy(opts: Dictionary) -> void:
	var wins := {}
	var buys := {}
	var lengths := []
	var unfinished := 0
	var draws := 0
	var choices := {}
	var answer_errors := 0
	var stuck := 0
	for g in range(int(opts["games"])):
		var s := int(opts["seed"]) + g
		var m = Match.create(int(opts["players"]), str(opts["map"]), s)
		var rng := RandomNumberGenerator.new()
		rng.seed = s * 7919
		for _t in range(int(opts["turns"])):
			if m.is_over():
				break
			m.start_turn()
			for p in m.alive_players():
				m.submit_plan(p.index, RandomBot.plan(m, p.index, rng))
			var events: Array = m.resolve_turn()
			var guard := 0
			while m.is_choosing():
				guard += 1
				if guard > 20:
					stuck += 1
					break
				for c in m.pending_choices():
					if m.answer_choice(c["player"], RandomBot.answer(m, c, rng)) != "":
						answer_errors += 1
						m.answer_choice(c["player"], {})
				events.append_array(m.resolve_turn())
			if m.is_choosing():
				break
			if m.is_over():
				break
			while m.current_shopper() != -1:
				RandomBot.shop(m, m.current_shopper(), rng)
			m.end_turn()
		lengths.append(m.turn)
		if m.is_over():
			# Only finished games award wins; a shared win is a draw.
			var ws: Array = m.winners()
			if ws.size() > 1:
				draws += 1
			for w in ws:
				var color: String = m.players[w].color
				wins[color] = int(wins.get(color, 0)) + 1
		else:
			unfinished += 1
		for e in m.history:
			if e["type"] == "choice":
				# One completed choice per event (a two-stage Spy counts once).
				var k: String = str(e["kind"])
				choices[k] = int(choices.get(k, 0)) + 1
			elif e["type"] == "buy":
				var name: String = m.db.get_card(e["card"])["name"]
				buys[name] = int(buys.get(name, 0)) + 1
	var total := 0
	for n in lengths:
		total += n
	var summary := {
		"games": opts["games"], "players": opts["players"], "map": opts["map"],
		"avg_turns": float(total) / max(1, lengths.size()),
		"unfinished_at_turn_limit": unfinished, "draws": draws,
		"choice_answers_by_kind": choices, "choice_answer_errors": answer_errors,
		"stuck_in_choice": stuck,
		"wins_by_seat": wins, "buys_by_card": buys,
	}
	print(JSON.stringify(summary, "  "))


## Wilson score interval (95%) for k successes out of n, as [low, high].
static func wilson(k: int, n: int) -> Array:
	if n == 0:
		return [0.0, 0.0]
	var z := 1.96
	var p := float(k) / n
	var den := 1.0 + z * z / n
	var centre := (p + z * z / (2.0 * n)) / den
	var half := z * sqrt(p * (1.0 - p) / n + z * z / (4.0 * n * n)) / den
	return [snappedf(max(0.0, centre - half), 0.001), snappedf(min(1.0, centre + half), 0.001)]


func _run_bots(opts: Dictionary) -> void:
	var kinds: Array = []
	for k in str(opts["bots"]).split(","):
		var kk := k.strip_edges()
		if not kk.get_slice("@", 0) in Bots.KINDS:
			push_error("Unknown bot kind %s (use %s)" % [kk, ", ".join(Bots.KINDS)])
			return
		kinds.append(kk)
	var n_players := int(opts["players"])
	var wins := {}            # colour -> solo or shared wins
	var kind_games := {}      # kind -> games it took part in
	var kind_seats := {}      # kind -> seats it played
	var kind_wins := {}       # kind -> games won outright by a seat of that kind
	var kind_shared := {}     # kind -> games shared (draw) by a seat of that kind
	var kind_buys := {}       # kind -> cards bought
	var plan_ms := {}         # kind -> [total_ms, calls, max_ms]
	var turn_ms := []         # per turn: all bots' plan() time together
	var hand_acc := {}        # kind -> [sum of hand sizes at turn start, samples, max, sum at end, survivors at end]
	var buys := {}
	var buy_won := {}         # card name -> buys whose buyer won the game outright
	var offers := {}          # card name -> times it was in the row when a player began shopping
	var lengths := []
	var unfinished := 0
	var draws := 0
	var choices := {}
	var answer_errors := 0
	var plan_errors := 0
	var stuck := 0
	var flow := {"hit": 0, "damage": 0, "collisions": 0, "mine_hits": 0, "attacks_played": 0}
	for g in range(int(opts["games"])):
		var s := int(opts["seed"]) + g
		var m = Match.create(n_players, str(opts["map"]), s, null, int(opts["manual"]) != 0)
		m.use_turn_limit = int(opts["turn_limit"]) != 0
		var seat_kind := []
		var bots := []
		for seat in range(n_players):
			var off: int = g if int(opts["seat_rotate"]) != 0 else 0
			var k: String = kinds[(seat + off) % kinds.size()]
			seat_kind.append(k)
			bots.append(_make_bot(k, s * 7919 + seat * 104729 + 17))
			kind_seats[k] = int(kind_seats.get(k, 0)) + 1
		for k in _unique(seat_kind):
			kind_games[k] = int(kind_games.get(k, 0)) + 1
		while m.current_placer() >= 0:
			var i: int = m.current_placer()
			var cf: Array = bots[i].place(m, i)
			if cf.is_empty() or m.place_ship(i, cf[0], cf[1]) != "":
				m.place_ship(i, m.placement_cells(i)[0], 0)
		for _t in range(int(opts["turns"])):
			if m.is_over():
				break
			m.start_turn()
			var this_turn := 0.0
			for p in m.alive_players():
				var k: String = seat_kind[p.index]
				var ha: Array = hand_acc.get(k, [0, 0, 0, 0, 0])
				hand_acc[k] = [ha[0] + p.hand.size(), ha[1] + 1, maxi(ha[2], p.hand.size()), ha[3], ha[4]]
				var t0 := Time.get_ticks_usec()
				var pl: Array = bots[p.index].plan(m, p.index)
				var ms := (Time.get_ticks_usec() - t0) / 1000.0
				this_turn += ms
				var acc: Array = plan_ms.get(k, [0.0, 0, 0.0])
				plan_ms[k] = [acc[0] + ms, acc[1] + 1, max(acc[2], ms)]
				if m.submit_plan(p.index, pl) != "":
					plan_errors += 1
			turn_ms.append(this_turn)
			m.resolve_turn()
			var guard := 0
			while m.is_choosing():
				guard += 1
				if guard > 20:
					stuck += 1
					break
				for c in m.pending_choices():
					var i: int = c["player"]
					for _ask in range(2):
						var ch: Dictionary = m.choice_for(i)
						if ch.is_empty() or ch["answered"]:
							break
						if m.answer_choice(i, bots[i].answer(m, ch)) != "":
							answer_errors += 1
							m.answer_choice(i, {})
					if not m.choice_for(i).is_empty() and not m.choice_for(i)["answered"]:
						m.answer_choice(i, {})
				m.resolve_turn()
			if m.is_choosing() or m.is_over():
				break
			while m.current_shopper() != -1:
				var cs: int = m.current_shopper()
				for id in m.market_row:
					var on: String = m.db.get_card(id)["name"]
					offers[on] = int(offers.get(on, 0)) + 1
				bots[cs].shop(m, cs)
				m.finish_shopping(cs)
			m.end_turn()
		lengths.append(m.turn)
		for p in m.alive_players():
			var hk: String = seat_kind[p.index]
			var he: Array = hand_acc.get(hk, [0, 0, 0, 0, 0])
			hand_acc[hk] = [he[0], he[1], maxi(he[2], p.hand.size()), he[3] + p.hand.size(), he[4] + 1]
		var solo := -1
		if m.is_over() and m.winners().size() == 1:
			solo = int(m.winners()[0])
		if m.is_over():
			var ws: Array = m.winners()
			if ws.size() > 1:
				draws += 1
			var won_kinds := []
			for w in ws:
				var color: String = m.players[w].color
				wins[color] = int(wins.get(color, 0)) + 1
				if not seat_kind[w] in won_kinds:
					won_kinds.append(seat_kind[w])
			for k in won_kinds:
				if ws.size() == 1:
					kind_wins[k] = int(kind_wins.get(k, 0)) + 1
				else:
					kind_shared[k] = int(kind_shared.get(k, 0)) + 1
		else:
			unfinished += 1
		for e in m.history:
			match str(e["type"]):
				"hit":
					flow["hit"] += int(e["amount"])
				"damage":
					flow["damage"] += int(e["amount"])
				"collision":
					flow["collisions"] += 1
				"mine_hit":
					flow["mine_hits"] += 1
				"reveal":
					if str(e["card"]) != "" and m.db.get_card(e["card"])["action"]["type"] in ["fire", "board", "ram"]:
						flow["attacks_played"] += 1
			if e["type"] == "choice":
				var ck: String = str(e["kind"])
				choices[ck] = int(choices.get(ck, 0)) + 1
			elif e["type"] == "buy":
				var name: String = m.db.get_card(e["card"])["name"]
				buys[name] = int(buys.get(name, 0)) + 1
				if int(e["player"]) == solo:
					buy_won[name] = int(buy_won.get(name, 0)) + 1
				var bk: String = seat_kind[int(e["player"])]
				if not kind_buys.has(bk):
					kind_buys[bk] = {}
				kind_buys[bk][name] = int(kind_buys[bk].get(name, 0)) + 1
	var total := 0
	var hist := {}   # game length in turns -> games
	var reached_15 := 0   # games still going when turn 15 started
	for n in lengths:
		total += n
		hist[str(n)] = int(hist.get(str(n), 0)) + 1
		if n >= 15:
			reached_15 += 1
	# Buy rate per copy: buys of a card name / (copies in the market x games).
	var copies := {}
	var probe = Match.create(n_players, str(opts["map"]), 1)
	for id in probe.db.market_deck():
		var nm: String = probe.db.get_card(id)["name"]
		copies[nm] = int(copies.get(nm, 0)) + 1
	var per_copy := []
	var n_buys := 0
	for nm in copies:
		n_buys += int(buys.get(nm, 0))
		per_copy.append([nm, snappedf(float(buys.get(nm, 0)) / (copies[nm] * max(1, lengths.size())), 0.001)])
	per_copy.sort_custom(func(a, b): return a[1] > b[1] or (a[1] == b[1] and a[0] < b[0]))
	var per_copy_d := {}
	var take_d := {}   # card name -> buys / offers (a card in the row when a player starts shopping)
	var won_d := {}   # card name -> [share of its buys made by the outright winner, buys]
	for e in per_copy:
		per_copy_d[e[0]] = e[1]
		take_d[e[0]] = snappedf(float(buys.get(e[0], 0)) / max(1, int(offers.get(e[0], 0))), 0.001)
		var nb: int = int(buys.get(e[0], 0))
		won_d[e[0]] = [snappedf(float(buy_won.get(e[0], 0)) / max(1, nb), 0.001), nb]
	var per_kind := {}
	for k in kind_games:
		var gk: int = kind_games[k]
		var wk: int = int(kind_wins.get(k, 0))
		var acc: Array = plan_ms.get(k, [0.0, 0, 0.0])
		per_kind[k] = {
			"games": gk, "seats": kind_seats[k], "wins": wk, "shared_wins": int(kind_shared.get(k, 0)),
			"win_rate": snappedf(float(wk) / max(1, gk), 0.001), "win_rate_ci95": wilson(wk, gk),
			"plan_ms_avg": snappedf(acc[0] / max(1, acc[1]), 0.01), "plan_ms_max": snappedf(acc[2], 0.01),
			"plan_calls": acc[1], "buys": kind_buys.get(k, {}),
			"hand_avg": snappedf(float(hand_acc.get(k, [0, 0])[0]) / max(1, hand_acc.get(k, [0, 0])[1]), 0.01),
			"hand_max": int(hand_acc.get(k, [0, 0, 0])[2]),
			"hand_end_avg": snappedf(float(hand_acc.get(k, [0, 0, 0, 0, 0])[3]) / max(1, hand_acc.get(k, [0, 0, 0, 0, 0])[4]), 0.01),
		}
	var tmax := 0.0
	var tsum := 0.0
	for t in turn_ms:
		tmax = max(tmax, t)
		tsum += t
	var summary := {
		"games": opts["games"], "players": opts["players"], "map": opts["map"],
		"bots": kinds, "seat_rotate": opts["seat_rotate"],
		"avg_turns": float(total) / max(1, lengths.size()), "turns_hist": hist,
		"unfinished_at_turn_limit": unfinished, "draws": draws,
		"reached_turn_15": reached_15,
		"buys_per_player_game": snappedf(float(n_buys) / max(1, lengths.size() * n_players), 0.01),
		"buy_rate_per_copy": per_copy_d,
		"buyer_win_rate": won_d,
		"take_rate": take_d,
		"choice_answers_by_kind": choices, "choice_answer_errors": answer_errors,
		"plan_errors": plan_errors, "stuck_in_choice": stuck,
		"wins_by_seat": wins, "by_kind": per_kind,
		"per_game": _per_game(flow, lengths.size()),
		"turn_plan_ms_avg": snappedf(tsum / max(1, turn_ms.size()), 0.01),
		"turn_plan_ms_max": snappedf(tmax, 0.01),
		"buys_by_card": buys,
	}
	print(JSON.stringify(summary, "  "))


## "normal" or a tuning variant "normal@spend_weight=0.3@samples=4"
## (HeuristicBot params overridden; numbers parsed as floats or ints).
static func _make_bot(spec: String, seed: int):
	var parts := spec.split("@")
	if parts.size() == 1 or parts[0] == "random":
		return Bots.make(parts[0], seed)
	var p: Dictionary = HeuristicBot.params_for(parts[0])
	for kv in parts.slice(1):
		var x := kv.split("=")
		if x.size() == 2:
			p[x[0]] = float(x[1]) if "." in x[1] else int(x[1])
	p["kind"] = spec
	return HeuristicBot.new(p, seed)


static func _per_game(flow: Dictionary, games: int) -> Dictionary:
	var out := {}
	for k in flow:
		out[k] = snappedf(float(flow[k]) / max(1, games), 0.01)
	return out


static func _unique(a: Array) -> Array:
	var out := []
	for x in a:
		if not x in out:
			out.append(x)
	return out
