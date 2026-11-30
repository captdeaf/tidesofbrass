extends SceneTree
## Headless balance simulator. Plays many bot-vs-bot games and prints a JSON
## summary: game length, seat win rates, how often each card is bought.
##   godot --headless --path godot -s res://tests/sim.gd -- games=10 players=2 map=map1 seed=1
## Options:
##   bots=hard,random   bot kind per seat (Bots.KINDS), cycled across seats.
##                      Without bots= the old RandomBot path runs unchanged
##                      (one shared rng), so old numbers stay comparable.
##                      Tuning variants: normal@spend_weight=0.3@samples=4.
##                      Unbiased buying for balance runs: normal@buy=random
##                      (random affordable cards, 25% stop after each buy).
##   seat_rotate=1      shift the kinds one seat per game (fair seat mix).
##   manual=0/1         (bots= only) 1, the default with bots=: each bot places
##                      its ship through place() (ties split by the bot rng);
##                      0 forces the fixed auto placement. The legacy path
##                      (no bots=) always auto-places.
##   turn_limit=1       optional turn-15 rule.
##   stats=1            (bots= only) per-card and game-level balance metrics
##                      gathered from match events: adds "stats" (raw, additive
##                      counts, so chunks can be merged) and "report" (derived
##                      rates with 95% CIs) to the summary. See _stats_*.
##   out=path           also write the summary JSON to this file.
##   merge=a.json,b.json  no games: add up the "stats" of several out= files
##                      (from stats=1 runs) and print {"stats", "report"}.
## Bot seeds come from Bots.seat_seed(match seed, seat), the same formula the
## UI uses (M3 review: was s * 7919 + seat * 104729 + 17, so bots= numbers
## from before that change are not seed-for-seed comparable).
## Timing: turn_plan_ms_* sums every bot's plan() in a turn (the sim runs them
## one after another); turn_slowest_bot_ms_* is the slowest single bot, which
## is the real wait in the UI (it runs the bots in parallel); worst_turn names
## the turn with the largest sum; turn_ms_by_alive splits it by ships afloat.
## With bots= the summary adds win rate per kind (95% Wilson interval),
## per-kind plan(), answer() and shop() timing (avg / max / calls), buys per
## kind, and hand sizes per kind (rules v0.26: every owned card is in hand): hand_avg (at the start of each turn,
## ships afloat), hand_max, hand_end_avg (survivors at game end).

const Match = preload("res://scripts/core/match.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const Bots = preload("res://scripts/ai/bots.gd")
const HeuristicBot = preload("res://scripts/ai/heuristic_bot.gd")


func _init() -> void:
	var opts := {"games": 10, "players": 2, "map": "map1", "seed": 1, "turns": 40,
		"bots": "", "seat_rotate": 0, "manual": -1, "turn_limit": 0,
		"stats": 0, "out": "", "merge": ""}
	for a in OS.get_cmdline_user_args():
		var kv: PackedStringArray = a.split("=", true, 1)
		if kv.size() == 2:
			opts[kv[0]] = kv[1] if kv[0] in ["map", "bots", "out", "merge"] else int(kv[1])
	if str(opts["merge"]) != "":
		_merge_files(opts)
	elif str(opts["bots"]) == "":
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
				# One completed choice per event.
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
	var answer_ms := {}       # kind -> [total_ms, calls, max_ms] for answer()
	var shop_ms := {}         # kind -> [total_ms, calls, max_ms] for shop()
	var turn_ms := []         # per turn: all bots' plan() time together
	var turn_max_ms := []     # per turn: the slowest single bot's plan() (the UI
	                          # runs bots in parallel, so this is the real wait)
	var worst_turn := {}      # the turn with the largest turn_ms: game, turn, alive, ms
	var by_alive := {}        # ships afloat -> [turns, sum ms, max ms, max slowest bot ms]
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
	var do_stats := int(opts["stats"]) != 0
	var st := _stats_new() if do_stats else {}
	for g in range(int(opts["games"])):
		var s := int(opts["seed"]) + g
		# manual -1 (not given) counts as 1: bots place their own ships.
		var m = Match.create(n_players, str(opts["map"]), s, null, int(opts["manual"]) != 0)
		m.use_turn_limit = int(opts["turn_limit"]) != 0
		var seat_kind := []
		var bots := []
		for seat in range(n_players):
			var off: int = g if int(opts["seat_rotate"]) != 0 else 0
			var k: String = kinds[(seat + off) % kinds.size()]
			seat_kind.append(k)
			bots.append(_make_bot(k, Bots.seat_seed(s, seat)))
			kind_seats[k] = int(kind_seats.get(k, 0)) + 1
		for k in _unique(seat_kind):
			kind_games[k] = int(kind_games.get(k, 0)) + 1
		var gs := _stats_game_new(n_players) if do_stats else {}
		while m.current_placer() >= 0:
			var i: int = m.current_placer()
			var cf: Array = bots[i].place(m, i)
			if cf.is_empty() or m.place_ship(i, cf[0], cf[1]) != "":
				m.place_ship(i, m.placement_cells(i)[0], 0)
		for _t in range(int(opts["turns"])):
			if m.is_over():
				break
			m.start_turn()
			var evade0 := {}
			if do_stats:
				for p in m.alive_players():
					evade0[p.index] = p.status.get("evade", []).duplicate()
				_stats_plan_time(st, gs, m)
			var this_turn := 0.0
			var this_max := 0.0
			for p in m.alive_players():
				var k: String = seat_kind[p.index]
				var ha: Array = hand_acc.get(k, [0, 0, 0, 0, 0])
				hand_acc[k] = [ha[0] + p.hand.size(), ha[1] + 1, maxi(ha[2], p.hand.size()), ha[3], ha[4]]
				var t0 := Time.get_ticks_usec()
				var pl: Array = bots[p.index].plan(m, p.index)
				var ms := (Time.get_ticks_usec() - t0) / 1000.0
				this_turn += ms
				this_max = max(this_max, ms)
				_time_add(plan_ms, k, ms)
				if m.submit_plan(p.index, pl) != "":
					plan_errors += 1
			if turn_ms.is_empty() or this_turn > float(worst_turn.get("ms", -1.0)):
				worst_turn = {"game": g, "seed": s, "turn": int(m.turn),
					"alive": m.alive_players().size(), "ms": snappedf(this_turn, 0.01),
					"slowest_bot_ms": snappedf(this_max, 0.01)}
			turn_ms.append(this_turn)
			turn_max_ms.append(this_max)
			var na: int = m.alive_players().size()
			var ba: Array = by_alive.get(na, [0, 0.0, 0.0, 0.0])
			by_alive[na] = [ba[0] + 1, ba[1] + this_turn, max(ba[2], this_turn), max(ba[3], this_max)]
			var tev: Array = m.resolve_turn()
			var guard := 0
			while m.is_choosing():
				guard += 1
				if guard > 20:
					stuck += 1
					break
				for c in m.pending_choices():
					var i: int = c["player"]
					var ch: Dictionary = m.choice_for(i)
					if ch.is_empty() or ch["answered"]:
						continue
					var ta := Time.get_ticks_usec()
					var ans: Dictionary = bots[i].answer(m, ch)
					_time_add(answer_ms, seat_kind[i], (Time.get_ticks_usec() - ta) / 1000.0)
					if m.answer_choice(i, ans) != "":
						answer_errors += 1
						m.answer_choice(i, {})
				tev.append_array(m.resolve_turn())
			if do_stats:
				_stats_turn(st, gs, m, tev, evade0)
			if m.is_choosing() or m.is_over():
				break
			while m.current_shopper() != -1:
				var cs: int = m.current_shopper()
				for id in m.market_row:
					var on: String = m.db.get_card(id)["name"]
					offers[on] = int(offers.get(on, 0)) + 1
					if do_stats:
						_stats_card(st, m, id)["offers"] += 1
				var tsh := Time.get_ticks_usec()
				bots[cs].shop(m, cs)
				_time_add(shop_ms, seat_kind[cs], (Time.get_ticks_usec() - tsh) / 1000.0)
				m.finish_shopping(cs)
			m.end_turn()
		lengths.append(m.turn)
		if do_stats:
			_stats_game_end(st, gs, m)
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
			"plan_calls": acc[1],
			"answer_ms": _time_out(answer_ms, k), "shop_ms": _time_out(shop_ms, k),
			"buys": kind_buys.get(k, {}),
			"hand_avg": snappedf(float(hand_acc.get(k, [0, 0])[0]) / max(1, hand_acc.get(k, [0, 0])[1]), 0.01),
			"hand_max": int(hand_acc.get(k, [0, 0, 0])[2]),
			"hand_end_avg": snappedf(float(hand_acc.get(k, [0, 0, 0, 0, 0])[3]) / max(1, hand_acc.get(k, [0, 0, 0, 0, 0])[4]), 0.01),
		}
	var tmax := 0.0
	var tsum := 0.0
	for t in turn_ms:
		tmax = max(tmax, t)
		tsum += t
	var smax := 0.0
	var ssum := 0.0
	for t in turn_max_ms:
		smax = max(smax, t)
		ssum += t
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
		"turn_slowest_bot_ms_avg": snappedf(ssum / max(1, turn_max_ms.size()), 0.01),
		"turn_slowest_bot_ms_max": snappedf(smax, 0.01),
		"worst_turn": worst_turn,
		"turn_ms_by_alive": _by_alive_out(by_alive),
		"manual_placement": int(opts["manual"]) != 0,
		"buys_by_card": buys,
	}
	if do_stats:
		summary["stats"] = st
		summary["report"] = _stats_report(st)
	_emit(summary, opts)


## {"6": {"turns", "avg_ms", "max_ms", "slowest_bot_max_ms"}, ...}: all bots'
## plan() time per turn, by ships afloat at the start of the turn.
static func _by_alive_out(by_alive: Dictionary) -> Dictionary:
	var out := {}
	var keys := by_alive.keys()
	keys.sort()
	for na in keys:
		var a: Array = by_alive[na]
		out[str(na)] = {"turns": a[0], "avg_ms": snappedf(a[1] / max(1, a[0]), 0.01),
			"max_ms": snappedf(a[2], 0.01), "slowest_bot_max_ms": snappedf(a[3], 0.01)}
	return out


static func _time_add(acc: Dictionary, k: String, ms: float) -> void:
	var a: Array = acc.get(k, [0.0, 0, 0.0])
	acc[k] = [a[0] + ms, a[1] + 1, max(a[2], ms)]


static func _time_out(acc: Dictionary, k: String) -> Dictionary:
	var a: Array = acc.get(k, [0.0, 0, 0.0])
	return {"avg": snappedf(a[0] / max(1, a[1]), 0.01), "max": snappedf(a[2], 0.01), "calls": a[1]}


## "normal" or a tuning variant "normal@spend_weight=0.3@samples=4"
## (HeuristicBot params overridden; numbers parsed as floats or ints, other
## values kept as strings: "normal@buy=random").
static func _make_bot(spec: String, seed: int):
	var parts := spec.split("@")
	if parts.size() == 1 or parts[0] == "random":
		return Bots.make(parts[0], seed)
	var p: Dictionary = HeuristicBot.params_for(parts[0])
	for kv in parts.slice(1):
		var x := kv.split("=")
		if x.size() == 2:
			if x[1].is_valid_int() or x[1].is_valid_float():
				p[x[0]] = float(x[1]) if "." in x[1] else int(x[1])
			else:
				p[x[0]] = x[1]   # a word, e.g. buy=random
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


# ===================================================================== stats
# stats=1: balance metrics from match events only (no rules code is touched).
# Everything in `st` is an additive count or a list, so runs with different
# seeds can be merged (merge=) and the rates derived afterwards.
#
# Damage attribution: a `damage` event gives a ship's tick total after Evade,
# Smoke and Brace. The sim rebuilds the parts of that total from the tick's
# events: `hit` (attacks, minus the target's Evade/Smoke for that tick, which
# the sim tracks from revealed cards and the status at turn start),
# `collision` (1 each; movement collisions with a Ramming Speed ship: 4 per
# rammer to the others, 1 to the rammer once per tick), `mine_hit` (3), reef
# hexes on the `move` path (1 each). What is left is island / board edge
# damage (no event of its own). If the ship braced, the total is halved, so
# each part is scaled by (damage / parts before halving); when braced the
# island / edge share is ambiguous by 1 (counted in "braced_ticks").
# Push collisions are counted as plain 1-damage collisions (the bow rule for
# rams in pushes is not rebuilt; counted in "push_collisions_with_ram").

const _SRC_KEYS := ["attack", "collision", "ram", "ram_self", "mine", "reef", "island_edge"]
const _FLOAT_KEYS := ["dmg", "dmg_sq", "exposure", "exposure_sq"]
const _STATIC_KEYS := ["cost", "coin", "copies"]   # card facts: never added up


static func _stats_new() -> Dictionary:
	var src := {}
	for k in _SRC_KEYS:
		src[k] = 0.0
	return {
		"games": 0, "turns": [], "capped": 0, "shared_wins": 0,
		"wins_by_seat": {}, "games_by_seat": {}, "winner_hull": [],
		"hand_by_turn": {},       # turn -> [sum of hand sizes, ships]
		"damage_by_source": src,  # summed over games
		"damage_events_total": 0, # sum of damage event amounts (check)
		"unexplained_negative": 0, # unbraced ticks where known parts > damage
		"braced_ticks": 0, "push_collisions_with_ram": 0,
		"buys": 0, "players": 0, "cards": {},
	}


static func _stats_game_new(n: int) -> Dictionary:
	var inv := []
	var last := []
	for _i in range(n):
		inv.append({})
		last.append({})
	return {"involved": inv, "last_hand": last, "mine_owner": {}}


## Per card name counters (port / starboard versions and copies together).
static func _stats_card(st: Dictionary, m, id: String) -> Dictionary:
	var c: Dictionary = m.db.get_card(id)
	var n: String = c["name"]
	if not st["cards"].has(n):
		var copies := 0
		for x in (m.db.market_deck() if m.db.is_market_card(id) else m.db.starter_hand()):
			if m.db.get_card(x)["name"] == n:
				copies += 1
		st["cards"][n] = {
			"doctrine": str(c.get("doctrine", "")), "market": m.db.is_market_card(id),
			"type": str(c["action"].get("type", "none")),
			"cost": int(c.get("cost", 0)), "coin": int(c.get("coin", 0)), "copies": copies,
			"offers": 0, "bought": 0, "turns_held": 0, "plays": 0,
			"hit_plays": 0, "targets": 0, "dmg": 0.0, "dmg_sq": 0.0,
			"exposure": 0.0, "exposure_sq": 0.0, "coin_earned": 0,
			"steals": 0, "mines_laid": 0, "mine_hits": 0, "own_mine_hits": 0,
			"rams": 0, "replans": 0, "tick3_plays": 0,
			"inv_games": 0, "inv_wins": 0, "not_games": 0, "not_wins": 0,
		}
	return st["cards"][n]


## Register every card name up front so the held / not-held split covers
## cards that never appear in a game.
static func _stats_all_cards(st: Dictionary, m) -> void:
	for id in m.db.starter_ids + m.db.market_ids:
		_stats_card(st, m, id)


## Start of planning: hand sizes, turns each card name is held.
static func _stats_plan_time(st: Dictionary, gs: Dictionary, m) -> void:
	for p in m.alive_players():
		var key := str(m.turn)
		var hb: Array = st["hand_by_turn"].get(key, [0, 0])
		st["hand_by_turn"][key] = [hb[0] + p.hand.size(), hb[1] + 1]
		var names := {}
		for id in p.hand:
			var n: String = m.db.get_card(id)["name"]
			if not names.has(n):
				names[n] = true
				_stats_card(st, m, id)["turns_held"] += 1
		gs["last_hand"][p.index] = names


static func _card_type(m, id: String) -> String:
	if id == "":
		return "none"
	return str(m.db.get_card(id)["action"].get("type", "none"))


## One resolved turn's events (all ticks, choices included).
static func _stats_turn(st: Dictionary, gs: Dictionary, m, events: Array, evade0: Dictionary) -> void:
	var ticks := [[], [], []]
	for e in events:
		if e.has("tick"):
			ticks[int(e["tick"])].append(e)
	var ev := {}
	for k in evade0:
		ev[k] = evade0[k].duplicate()
	for t in range(3):
		var card := {}     # player -> revealed id ("" drift)
		var start := {}    # player -> start hex
		var path := {}
		var hits := []
		var dmg_ev := {}
		var steals := {}
		var placed := []
		var parts := {}    # player -> {source: amount, "by": {attacker: amount}}
		var landed := {}   # rammer -> true
		for e in ticks[t]:
			match str(e["type"]):
				"reveal":
					card[int(e["player"])] = str(e["card"])
				"move":
					start[int(e["player"])] = e["path"][0]
					path[int(e["player"])] = e["path"]
				"hit":
					hits.append(e)
				"damage":
					dmg_ev[int(e["player"])] = int(e["amount"])
				"steal":
					steals[int(e["player"])] = int(steals.get(int(e["player"]), 0)) + 1
				"mine_placed":
					placed.append(e["cell"])
				"replan":
					_stats_card(st, m, _id_of_type(m, "replan"))["replans"] += 1
		for p in card:
			var pp := {"by": {}}
			for k in _SRC_KEYS:
				pp[k] = 0.0
			parts[p] = pp
		# Evade / Smoke this tick (status at turn start plus cards revealed).
		var reduce := {}
		for p in card:
			var arr: Array = ev.get(p, [])
			if _card_type(m, card[p]) == "evade":
				var a: Dictionary = m.db.get_card(card[p])["action"]
				for k in range(int(a["ticks"])):
					if k < arr.size():
						arr[k] = int(arr[k]) + int(a["reduce"])
					else:
						arr.append(int(a["reduce"]))
			ev[p] = arr
			reduce[p] = int(arr[0]) if not arr.is_empty() else 0
		for h in hits:
			var tg: int = int(h["target"])
			var src: int = int(h["source"])
			var amt := maxi(0, int(h["amount"]) - int(reduce.get(tg, 0)))
			parts[tg]["attack"] += amt
			parts[tg]["by"][src] = float(parts[tg]["by"].get(src, 0.0)) + amt
		var self_paid := {}
		for e in ticks[t]:
			if str(e["type"]) == "collision":
				var grp: Array = e["players"]
				var rammers := []
				for v in grp:
					if _card_type(m, card.get(int(v), "")) == "ram":
						rammers.append(int(v))
				if bool(e["push"]):
					if not rammers.is_empty():
						st["push_collisions_with_ram"] += 1
					for v in grp:
						parts[int(v)]["collision"] += 1
					continue
				for v in grp:
					var vi := int(v)
					var ram_in := 0
					for r in rammers:
						if r != vi:
							var rd: int = int(m.db.get_card(card[r])["action"]["damage"])
							ram_in += rd
							parts[vi]["by"][r] = float(parts[vi]["by"].get(r, 0.0)) + rd
					if vi in rammers:
						landed[vi] = true
						if not self_paid.has(vi):
							self_paid[vi] = true
							parts[vi]["ram_self"] += int(m.db.get_card(card[vi])["action"].get("self_damage", 1))
					elif ram_in == 0:
						parts[vi]["collision"] += 1
					parts[vi]["ram"] += ram_in
			elif str(e["type"]) == "mine_hit":
				parts[int(e["player"])]["mine"] += 3
				var owner: int = int(gs["mine_owner"].get(e["cell"], -1))
				gs["mine_owner"].erase(e["cell"])
				if owner >= 0:
					var lm: Dictionary = _stats_card(st, m, _id_of_type(m, "mine"))
					lm["mine_hits"] += 1
					if owner == int(e["player"]):
						lm["own_mine_hits"] += 1
		for p in path:
			var pa: Array = path[p]
			for k in range(1, pa.size()):
				if m.board.is_reef(pa[k]):
					parts[p]["reef"] += 1
		# Scale the parts to the damage actually taken.
		var dealt := {}   # attacker -> damage after Evade/Smoke/Brace
		for p in parts:
			var d: int = int(dmg_ev.get(p, 0))
			st["damage_events_total"] += d
			var known := 0.0
			for k in _SRC_KEYS:
				known += float(parts[p][k])
			var braced: bool = _card_type(m, card[p]) == "brace"
			var x := 0.0
			if braced:
				if d > 0 or known > 0:
					st["braced_ticks"] += 1
				x = maxf(0.0, 2.0 * d - known)
			else:
				x = d - known
				if x < 0.0:
					st["unexplained_negative"] += 1
					x = 0.0
			parts[p]["island_edge"] = x
			var tot := known + x
			var f: float = float(d) / tot if tot > 0.0 else 0.0
			for k in _SRC_KEYS:
				st["damage_by_source"][k] += float(parts[p][k]) * f
			for a in parts[p]["by"]:
				dealt[a] = float(dealt.get(a, 0.0)) + float(parts[p]["by"][a]) * f
		# Per card played this tick.
		for p in card:
			var id: String = card[p]
			if id == "":
				continue
			var cs: Dictionary = _stats_card(st, m, id)
			var n: String = m.db.get_card(id)["name"]
			gs["involved"][p][n] = true
			cs["plays"] += 1
			cs["coin_earned"] += int(m.db.get_card(id)["coin"])
			if t == 2:
				cs["tick3_plays"] += 1
			var expo := float(dmg_ev.get(p, 0))
			cs["exposure"] += expo
			cs["exposure_sq"] += expo * expo
			var ty := _card_type(m, id)
			if ty in ["fire", "board", "ram"]:
				if ty == "ram":
					if landed.has(p):
						cs["rams"] += 1
						cs["hit_plays"] += 1
				else:
					var tg := {}
					for h in hits:
						if int(h["source"]) == p:
							tg[int(h["target"])] = true
					if not tg.is_empty():
						cs["hit_plays"] += 1
					cs["targets"] += tg.size()
				var dd := float(dealt.get(p, 0.0))
				cs["dmg"] += dd
				cs["dmg_sq"] += dd * dd
			if ty == "board":
				cs["steals"] += int(steals.get(p, 0))
			if ty == "mine" and start.has(p) and start[p] in placed:
				cs["mines_laid"] += 1
				gs["mine_owner"][start[p]] = p
		for p in ev:
			if not ev[p].is_empty():
				ev[p].pop_front()


static func _id_of_type(m, ty: String) -> String:
	for id in m.db.market_ids:
		if _card_type(m, id) == ty:
			return id
	return ""


static func _stats_game_end(st: Dictionary, gs: Dictionary, m) -> void:
	st["games"] += 1
	st["players"] += m.players.size()
	st["turns"].append(int(m.turn))
	var ws: Array = m.winners() if m.is_over() else []
	if not m.is_over():
		st["capped"] += 1
	elif ws.size() > 1:
		st["shared_wins"] += 1
	var solo := int(ws[0]) if ws.size() == 1 else -1
	for p in m.players:
		var col: String = p.color
		st["games_by_seat"][col] = int(st["games_by_seat"].get(col, 0)) + 1
		if p.index == solo:
			st["wins_by_seat"][col] = int(st["wins_by_seat"].get(col, 0)) + 1
			st["winner_hull"].append(int(p.hull))
	for e in m.history:
		if str(e["type"]) == "buy":
			st["buys"] += 1
			_stats_card(st, m, e["card"])["bought"] += 1
	# Involvement: played at least once, or held at game end (survivors: the
	# final hand; sunk ships: the hand at the start of their last turn).
	_stats_all_cards(st, m)
	for p in m.players:
		var inv: Dictionary = gs["involved"][p.index]
		var held: Dictionary = gs["last_hand"][p.index]
		if p.alive:
			held = {}
			for id in p.hand:
				held[m.db.get_card(id)["name"]] = true
		for n in held:
			inv[n] = true
		var won := 1 if p.index == solo else 0
		for n in st["cards"]:
			var cs: Dictionary = st["cards"][n]
			if inv.has(n):
				cs["inv_games"] += 1
				cs["inv_wins"] += won
			else:
				cs["not_games"] += 1
				cs["not_wins"] += won


## Mean and 95% half-width (normal approximation) from sum, sum of squares, n.
static func _mean_ci(sum: float, sq: float, n: int) -> Array:
	if n == 0:
		return [0.0, 0.0]
	var mean := sum / n
	var var_s := 0.0
	if n > 1:
		var_s = maxf(0.0, (sq - n * mean * mean) / (n - 1))
	return [snappedf(mean, 0.001), snappedf(1.96 * sqrt(var_s / n), 0.001)]


static func _rate(k: int, n: int) -> Dictionary:
	return {"k": k, "n": n, "rate": snappedf(float(k) / n, 0.001) if n > 0 else 0.0, "ci95": wilson(k, n)}


static func _stats_report(st: Dictionary) -> Dictionary:
	var turns: Array = st["turns"].duplicate()
	turns.sort()
	var ng: int = turns.size()
	var sum := 0.0
	var sq := 0.0
	var hist := {}
	for t in turns:
		sum += float(t)
		sq += float(t) * float(t)
		hist[str(int(t))] = int(hist.get(str(int(t)), 0)) + 1
	var med := 0.0
	if ng > 0:
		med = float(turns[ng / 2]) if ng % 2 == 1 else (float(turns[ng / 2 - 1]) + float(turns[ng / 2])) / 2.0
	var mc := _mean_ci(sum, sq, ng)
	var sd := 0.0
	if ng > 1:
		sd = sqrt(maxf(0.0, (sq - ng * (sum / ng) * (sum / ng)) / (ng - 1)))
	var seats := {}
	for col in st["games_by_seat"]:
		seats[col] = _rate(int(st["wins_by_seat"].get(col, 0)), int(st["games_by_seat"][col]))
	var hand := {}
	var keys: Array = st["hand_by_turn"].keys()
	keys.sort_custom(func(a, b): return int(a) < int(b))
	for k in keys:
		var hb: Array = st["hand_by_turn"][k]
		hand[str(int(k))] = [snappedf(float(hb[0]) / max(1, int(hb[1])), 0.01), int(hb[1])]
	var src := {}
	var src_total := 0.0
	for k in _SRC_KEYS:
		src[k] = snappedf(float(st["damage_by_source"][k]) / max(1, ng), 0.01)
		src_total += float(st["damage_by_source"][k])
	var wh: Array = st["winner_hull"]
	var whs := 0.0
	var whist := {}
	for h in wh:
		whs += float(h)
		whist[str(int(h))] = int(whist.get(str(int(h)), 0)) + 1
	var cards := {}
	for n in st["cards"]:
		var c: Dictionary = st["cards"][n]
		var plays := int(c["plays"])
		var r := {
			"doctrine": c["doctrine"], "market": c["market"], "type": c["type"],
			"cost": int(c["cost"]), "coin": int(c["coin"]), "copies": int(c["copies"]),
			"bought": int(c["bought"]),
			"bought_per_game": snappedf(float(c["bought"]) / max(1, ng), 0.01),
			"plays": plays, "turns_held": int(c["turns_held"]),
			"play_rate": _rate(mini(plays, int(c["turns_held"])), int(c["turns_held"])),
			"coin_per_play": snappedf(float(c["coin_earned"]) / max(1, plays), 0.01),
			"exposure": _mean_ci(float(c["exposure"]), float(c["exposure_sq"]), plays),
			"held_win": _rate(int(c["inv_wins"]), int(c["inv_games"])),
			"not_held_win": _rate(int(c["not_wins"]), int(c["not_games"])),
		}
		if c["type"] in ["fire", "board", "ram"]:
			r["hit_rate"] = _rate(int(c["hit_plays"]), plays)
			r["dmg_per_play"] = _mean_ci(float(c["dmg"]), float(c["dmg_sq"]), plays)
			if c["type"] != "ram":
				r["targets_per_play"] = snappedf(float(c["targets"]) / max(1, plays), 0.01)
		match str(c["type"]):
			"board":
				r["steals_per_play"] = snappedf(float(c["steals"]) / max(1, plays), 0.01)
			"mine":
				r["mines_laid"] = int(c["mines_laid"])
				r["mine_hits_per_laid"] = _rate(int(c["mine_hits"]), int(c["mines_laid"]))
				r["own_mine_hits"] = int(c["own_mine_hits"])
			"ram":
				r["rams_per_play"] = _rate(int(c["rams"]), plays)
			"replan":
				r["replans_per_play"] = _rate(int(c["replans"]), plays)
				r["tick3_plays"] = int(c["tick3_plays"])
		cards[n] = r
	return {
		"games": ng, "turns_mean_ci95": mc, "turns_median": med, "turns_sd": snappedf(sd, 0.01),
		"turns_min": turns[0] if ng > 0 else 0, "turns_max": turns[ng - 1] if ng > 0 else 0,
		"turns_hist": hist, "capped_at_turn_limit": int(st["capped"]),
		"shared_wins": int(st["shared_wins"]), "seat_win_rate": seats,
		"hand_size_by_turn": hand, "damage_per_game_by_source": src,
		"damage_per_game_total": snappedf(src_total / max(1, ng), 0.01),
		"damage_events_per_game": snappedf(float(st["damage_events_total"]) / max(1, ng), 0.01),
		"attribution_checks": {"unexplained_negative": int(st["unexplained_negative"]),
			"braced_ticks": int(st["braced_ticks"]),
			"push_collisions_with_ram": int(st["push_collisions_with_ram"])},
		"winner_hull_avg": snappedf(whs / max(1, wh.size()), 0.01), "winner_hull_hist": whist,
		"buys_per_player_game": snappedf(float(st["buys"]) / max(1, int(st["players"])), 0.01),
		"cards": cards,
	}


## Add b into a: numbers add, lists concatenate (hand_by_turn pairs add),
## dictionaries merge recursively, anything else (and card facts in
## _STATIC_KEYS) keeps a's value.
static func _merge_into(a: Dictionary, b: Dictionary, pairs: bool = false) -> void:
	for k in b:
		if not a.has(k):
			a[k] = b[k].duplicate(true) if (b[k] is Dictionary or b[k] is Array) else b[k]
		elif a[k] is Dictionary and b[k] is Dictionary:
			_merge_into(a[k], b[k], k == "hand_by_turn")
		elif a[k] is Array and b[k] is Array:
			if pairs:
				a[k] = [a[k][0] + b[k][0], a[k][1] + b[k][1]]
			else:
				a[k].append_array(b[k])
		elif (a[k] is int or a[k] is float) and (b[k] is int or b[k] is float) and not k in _STATIC_KEYS:
			a[k] = a[k] + b[k]


func _merge_files(opts: Dictionary) -> void:
	var st := {}
	var files := []
	for path in str(opts["merge"]).split(","):
		var text := FileAccess.get_file_as_string(path.strip_edges())
		var data = JSON.parse_string(text)
		if not (data is Dictionary) or not data.has("stats"):
			push_error("merge: no stats in %s" % path)
			return
		files.append(path.strip_edges().get_file())
		_merge_into(st, data["stats"])
	# JSON numbers come back as floats: make the counts ints again.
	for k in ["games", "players", "capped", "shared_wins", "buys", "unexplained_negative",
			"braced_ticks", "push_collisions_with_ram", "damage_events_total"]:
		st[k] = int(st.get(k, 0))
	for k in ["wins_by_seat", "games_by_seat"]:
		for c in st[k]:
			st[k][c] = int(st[k][c])
	for n in st["cards"]:
		var c: Dictionary = st["cards"][n]
		for k in c:
			if c[k] is float and not k in _FLOAT_KEYS:
				c[k] = int(c[k])
	_emit({"merged": files, "stats": st, "report": _stats_report(st)}, opts)


func _emit(summary: Dictionary, opts: Dictionary) -> void:
	var text := JSON.stringify(summary, "  ")
	print(text)
	if str(opts.get("out", "")) != "":
		var f := FileAccess.open(str(opts["out"]), FileAccess.WRITE)
		if f == null:
			push_error("Could not write %s" % opts["out"])
		else:
			f.store_string(text)
			f.close()
