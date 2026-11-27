extends SceneTree
## Headless balance simulator. Plays many bot-vs-bot games and prints a JSON
## summary: game length, seat win rates, how often each card is bought.
##   godot --headless --path godot -s res://tests/sim.gd -- games=200 players=2 map=map1 seed=1
## Bots are RandomBot until the ai-opponent agent ships a real one; results are
## only as smart as the bots, so read them as "what is possible", not "what is good".

const Match = preload("res://scripts/core/match.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")


func _init() -> void:
	var opts := {"games": 100, "players": 2, "map": "map1", "seed": 1, "turns": 40}
	for a in OS.get_cmdline_user_args():
		var kv: PackedStringArray = a.split("=")
		if kv.size() == 2:
			opts[kv[0]] = kv[1] if kv[0] == "map" else int(kv[1])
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
	quit(0)
