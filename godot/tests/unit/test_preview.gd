extends "res://tests/test_case.gd"
## Match.preview_plan() (solo planning preview), Match.player_view() and
## Match.events_for(). The preview must match real resolution for a ship that
## nothing else interferes with, and must never change the match.

const HOLD := "heave_to__hold"
const S2 := "full_ahead__s2"
const GP := "bear_to_port__gp"
const SLING := "slingshot__cur"
const STEAM := "head_of_steam__gp"
const STEAM_S := "head_of_steam__gs"
const WHEEL := "wheel_over__sp"
const FEINT := "feint__rev"
const MINES := "lay_mines__gp"
const HEAVY := "heavy_broadside__hold"
const RAKE := "raking_pass_port__gp"
const BOARD := "boarding_party__gp"
const REPLAN := "change_orders__gp"
const REPLAN_2 := "change_orders__gs"
const FAR := Vector2i(6, -6)

# Cards the fuzz picks more often, so every movement rule gets exercised.
const FAVOURITES := [SLING, "slingshot__cur_2", STEAM, STEAM_S, WHEEL, "wheel_over__ss", FEINT,
	MINES, HOLD, "ramming_speed__s3", "hard_to_starboard__hs2", "hard_to_port__hp2", "evasive_zigzag__zz"]


## Resolve the whole turn, declining every choice. Returns all events.
func _resolve_all(m) -> Array:
	var events: Array = m.resolve_turn()
	var guard := 0
	while m.is_choosing() and guard < 10:
		for c in m.pending_choices():
			m.answer_choice(c["player"], {})
		events.append_array(m.resolve_turn())
		guard += 1
	return events


func _find(events: Array, type: String, tick: int, player: int, key: String = "player") -> Dictionary:
	for e in events:
		if e["type"] == type and e.get("tick", -1) == tick and e.get(key, -1) == player:
			return e
	return {}


func _count(events: Array, type: String, tick: int, player: int) -> int:
	var n := 0
	for e in events:
		if e["type"] == type and e.get("tick", -1) == tick and e.get("player", -1) == player:
			n += 1
	return n


## 2 players, blank map, player 0 at p0/f0, player 1 far away; turn started
## and both plans set directly (no hand checks).
func _solo(p0: Vector2i, f0: int, plan: Array, map: String = "blank"):
	var m = Match.create(2, map, 5)
	m.place(0, p0, f0)
	m.place(1, FAR, 0)
	m.start_turn()
	m.players[0].plan = plan.duplicate()
	m.players[1].plan = [HOLD, HOLD, HOLD]
	return m


# ---------------------------------------------------------------- fuzz

func test_preview_matches_resolution_for_a_lone_ship_on_every_map() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 2024
	var seen := {}
	var compared := 0
	var all_ids: Array = []
	for mp in ["blank", "map1", "map2", "map3"]:
		for k in range(160):
			var m = Match.create(2, mp, 1000 + k)
			if all_ids.is_empty():
				all_ids = m.db.cards.keys()
				all_ids.sort()
			m.start_turn()
			var cells: Array = []
			var currents: Array = []
			for c in m.board.all_cells():
				if not m.board.is_island(c):
					cells.append(c)
					if m.board.current_dir(c) >= 0:
						currents.append(c)
			var p0: Vector2i = cells[rng.randi_range(0, cells.size() - 1)]
			if not currents.is_empty() and rng.randf() < 0.35:
				p0 = currents[rng.randi_range(0, currents.size() - 1)]
			# Usually far away; sometimes within firing range (interference is skipped).
			var gap := 7 if rng.randf() < 0.6 else 2
			var far: Array = []
			for c in cells:
				if Hex.distance(c, p0) >= gap:
					far.append(c)
			var p1: Vector2i = far[rng.randi_range(0, far.size() - 1)] if not far.is_empty() else cells[0]
			if mp == "blank":
				# Random terrain around the ship (pushes into islands and the edge
				# never happen on the preset maps).
				for _i in range(10):
					var c := p0 + Vector2i(rng.randi_range(-3, 3), rng.randi_range(-3, 3))
					if not m.board.is_valid(c) or c == p0 or c == p1:
						continue
					var kind: String = ["island", "reef", "current", "current"][rng.randi_range(0, 3)]
					m.board.terrain[c] = {"kind": kind, "dir": rng.randi_range(0, 5)}
			m.place(0, p0, rng.randi_range(0, 5))
			m.place(1, p1, rng.randi_range(0, 5))
			var p = m.players[0]
			if rng.randf() < 0.2:
				p.status["slowed"] = true
			if rng.randf() < 0.2:
				p.status["head_of_steam"] = 1
			for _i in range(rng.randi_range(0, 3)):
				var c: Vector2i = cells[rng.randi_range(0, cells.size() - 1)]
				if Hex.distance(c, p0) <= 4:
					m.mines[c] = {"armed": rng.randf() < 0.5, "damage": 3}
			var plan := []
			for _t in range(3):
				var r := rng.randf()
				if r < 0.2:
					plan.append("")
				elif r < 0.6:
					plan.append(FAVOURITES[rng.randi_range(0, FAVOURITES.size() - 1)])
				else:
					plan.append(all_ids[rng.randi_range(0, all_ids.size() - 1)])
			p.plan = plan.duplicate()
			m.players[1].plan = [HOLD, HOLD, HOLD]

			var before: Dictionary = m.to_dict()
			var pv: Array = m.preview_plan(0, plan)
			check(m.to_dict() == before, "preview changed the match (%s #%d)" % [mp, k])
			check_eq(pv.size(), 3, "3 ticks previewed")
			var events := _resolve_all(m)

			var interfered := false
			for e in events:
				if e["type"] == "collision" or (e["type"] == "mine_hit" and e["player"] == 1):
					interfered = true
			if interfered:
				continue
			var label := "%s #%d plan %s from %s f%d" % [mp, k, str(plan), str(p0), before["players"][0]["facing"]]
			for t in range(pv.size()):
				var mv := _find(events, "move", t, 0)
				if mv.is_empty():
					break  # the game ended before this tick
				compared += 1
				var e: Dictionary = pv[t]
				check_eq(e["path"], mv["path"], label + " tick %d path" % t)
				check_eq(e["facing_after"], mv["facing"], label + " tick %d facing" % t)
				check_eq(e["push_blocked"], mv["push_blocked"], label + " tick %d push_blocked" % t)
				var sc: Array = e["steam_cells"]
				check(sc.size() <= int(e["steam_extra"]), label + " tick %d steam_cells <= steam_extra" % t)
				if not sc.is_empty():
					var walked: int = e["path"].size() - (1 if e["pushed_to"] != null else 0)
					check_eq(sc, e["path"].slice(walked - sc.size(), walked), label + " tick %d steam_cells end the walk" % t)
					seen["steam_cells"] = true
				var dmg := _find(events, "damage", t, 0)
				check_eq(e["damage"], int(dmg.get("amount", 0)), label + " tick %d damage" % t)
				var mines := 0
				for h in e["hazards"]:
					if h["cause"] == "mine":
						mines += 1
				check_eq(mines, _count(events, "mine_hit", t, 0), label + " tick %d mine hits" % t)
				var hit := _find(events, "hit", t, 0, "source")
				var p1_mv := _find(events, "move", t, 1)
				var p1_at: Vector2i = p1_mv["path"][p1_mv["path"].size() - 1]
				var in_arc := false
				for side in e["fire_sides"]:
					if p1_at in e["arcs"][side]:
						in_arc = true
				if e["action"] == "fire":
					check_eq(not hit.is_empty(), in_arc, label + " tick %d hit iff target in previewed arc" % t)
				var placed := {}
				for ev in events:
					if ev["type"] == "mine_placed" and ev["tick"] == t:
						placed = ev
				check_eq(placed.get("cell", null), e["mine_cell"], label + " tick %d mine dropped" % t)
				# Coverage.
				if e["slingshot"]: seen["slingshot"] = true
				if e["steam_extra"] > 0: seen["steam"] = true
				if e["steam_extra"] > 0 and e["slowed"]: seen["steam_slowed"] = true
				if e["steam_lost"] > 0: seen["steam_wasted_on_hold"] = true
				if e["card"] in [STEAM, STEAM_S] and e["steam_extra"] > 0: seen["steam_chain"] = true
				if e["hold"]: seen["hold"] = true
				if e["slowed"] and e["card"] != "": seen["slowed"] = true
				if e["pushed_to"] != null: seen["push"] = true
				if e["push_blocked"] != "": seen["push_blocked"] = true
				if e["blocked"] == "island": seen["island"] = true
				if e["blocked"] == "edge": seen["edge"] = true
				if e["card"].begins_with("wheel_over") and not e["slowed"]: seen["wheel_over"] = true
				if e["card"].begins_with("feint") and not e["slowed"]: seen["feint"] = true
				if e["mine_cell"] != null: seen["lay_mine"] = true
				for h in e["hazards"]:
					seen["hazard_" + h["cause"]] = true
				if e["action"] == "fire" and in_arc: seen["fire_hit"] = true
	check(compared > 1200, "compared enough ticks (%d)" % compared)
	for key in ["slingshot", "steam", "steam_cells", "steam_slowed", "steam_wasted_on_hold", "steam_chain", "hold",
			"slowed", "push", "push_blocked", "island", "edge", "wheel_over", "feint", "lay_mine",
			"hazard_reef", "hazard_mine", "hazard_island", "hazard_edge", "fire_hit"]:
		check(seen.has(key), "fuzz covered " + key)
	return true


# ---------------------------------------------------------------- targeted

func test_preview_entry_shape_and_arcs() -> bool:
	var m = _solo(Vector2i.ZERO, 0, ["", "", ""])
	var pv: Array = m.preview_plan(0, [RAKE, "", HEAVY])
	check_eq(pv.size(), 3, "one entry per tick")
	var e: Dictionary = pv[0]
	check_eq(e["tick"], 0, "tick")
	check_eq(e["card"], RAKE, "card")
	check_eq(e["path"], [Vector2i(0, 0), Vector2i(0, -1)], "path includes the start hex")
	check_eq(e["start"], Vector2i.ZERO, "start")
	check_eq(e["end_pos"], Vector2i(0, -1), "end")
	check_eq(e["facing_after"], 5, "Gentle Port ends facing NW")
	check_eq(e["fire_sides"], ["port"], "fires port only")
	check_eq(e["arcs"]["port"], Hex.arc_cells(Vector2i(0, -1), 5, "port"), "port arc from the end position")
	check_eq(e["arcs"]["starboard"], [], "no starboard arc")
	check_eq(pv[1]["drift"], true, "empty slot = drift")
	check_eq(pv[1]["maneuver"], "S1", "drift is Straight 1")
	check_eq(pv[1]["arcs"], {"port": [], "starboard": []}, "a drift doesn't fire")
	check_eq(pv[2]["hold"], true, "Heavy Broadside holds")
	check_eq(pv[2]["path"].size(), 1, "a hold stays put")
	check_eq(pv[2]["fire_sides"], ["port", "starboard"], "fires both sides")
	return true


func test_preview_head_of_steam_chain_and_hold_wastes_it() -> bool:
	var m = _solo(Vector2i(0, 3), 0, ["", "", ""])
	var pv: Array = m.preview_plan(0, [STEAM, STEAM_S, S2])
	check_eq(pv[0]["steam_extra"], 0, "first Head of Steam has no bonus yet")
	check_eq(pv[0]["steam_next"], 1, "stores +1")
	check_eq(pv[1]["steam_extra"], 1, "second one uses it")
	check_eq(pv[1]["steam_next"], 1, "and stores a fresh one")
	check_eq(pv[2]["steam_extra"], 1, "S2 gets +1")
	check_eq(pv[2]["steps"], "FFF", "S2 + 1 = 3 forward")
	pv = m.preview_plan(0, [STEAM, "", HOLD])
	check_eq(pv[1]["steam_extra"], 0, "a drift skips the bonus")
	check_eq(pv[1]["steam_next"], 1, "bonus kept over the drift")
	check_eq(pv[2]["steam_extra"], 0, "Hold gets no bonus")
	check_eq(pv[2]["steam_lost"], 1, "Hold wastes it")
	check_eq(pv[2]["path"].size(), 1, "Hold doesn't move")
	return true


func test_preview_slowed_and_slingshot() -> bool:
	var m = _solo(Vector2i.ZERO, 0, ["", "", ""])
	m.board.terrain[Vector2i.ZERO] = {"kind": "current", "dir": 2}  # SE
	var pv: Array = m.preview_plan(0, [SLING, "", ""])
	check(pv[0]["slingshot"], "rides the current")
	check_eq(pv[0]["end_pos"], Vector2i(4, 0), "4 hexes SE")
	check_eq(pv[0]["facing_after"], 2, "turned to the current")
	m.players[0].status["slowed"] = true
	pv = m.preview_plan(0, [SLING, WHEEL, FEINT])
	check(not pv[0]["slingshot"], "slowed: no ride")
	check_eq(pv[0]["path"], [Vector2i(0, 0), Vector2i(0, -1)], "slowed Slingshot is Straight 1 north")
	check_eq(pv[1]["facing_after"], 0, "slowed Wheel Over doesn't turn")
	check_eq(pv[2]["end_pos"], Vector2i(0, -3), "slowed Feint moves forward")
	return true


func test_preview_current_push_reef_and_island() -> bool:
	var m = _solo(Vector2i.ZERO, 0, ["", "", ""])
	m.board.terrain[Vector2i(0, -1)] = {"kind": "current", "dir": 2}   # pushes SE
	m.board.terrain[Vector2i(1, -1)] = {"kind": "reef", "dir": 0}
	m.board.terrain[Vector2i(1, -2)] = {"kind": "island", "dir": 0}
	var pv: Array = m.preview_plan(0, ["", "", ""])
	check_eq(pv[0]["pushed_to"], Vector2i(1, -1), "pushed SE into the reef")
	check_eq(pv[0]["path"], [Vector2i(0, 0), Vector2i(0, -1), Vector2i(1, -1)], "push is the last hex")
	check_eq(pv[0]["damage"], 1, "reef damage")
	check_eq(pv[1]["blocked"], "island", "next drift hits the island")
	check_eq(pv[1]["damage"], 1, "island damage")
	check_eq(pv[1]["end_pos"], Vector2i(1, -1), "stays before the island")
	m.players[0].plan = ["", "", ""]
	var events := _resolve_all(m)
	check_eq(_find(events, "move", 1, 0)["path"], pv[1]["path"], "matches resolution")
	return true


func test_preview_own_mine_arms_next_tick() -> bool:
	# Lay Mines at the origin (GP: to (0,-1), facing NW), Wheel Over to face S,
	# then drift back into the mine.
	var plan := [MINES, WHEEL, ""]
	var m = _solo(Vector2i.ZERO, 0, plan)
	var pv: Array = m.preview_plan(0, plan)
	check_eq(pv[0]["mine_cell"], Vector2i.ZERO, "mine dropped in the start hex")
	check_eq(pv[1]["facing_after"], 3, "facing south")
	check_eq(pv[2]["end_pos"], Vector2i.ZERO, "back on the mine")
	check_eq(pv[2]["damage"], 3, "own mine hurts once armed")
	var events := _resolve_all(m)
	check_eq(_find(events, "damage", 2, 0).get("amount", 0), 3, "resolution agrees")
	return true


func test_preview_bad_input() -> bool:
	var m = _solo(Vector2i.ZERO, 0, ["", "", ""])
	check_eq(m.preview_plan(0, ["", ""]), [], "2 slots")
	check_eq(m.preview_plan(0, ["", "", 3]), [], "not a String")
	check_eq(m.preview_plan(0, ["", "", "no_such_card"]), [], "unknown card")
	check_eq(m.preview_plan(5, ["", "", ""]), [], "no such player")
	m.players[1].alive = false
	check_eq(m.preview_plan(1, ["", "", ""]), [], "sunk player")
	check_eq(m.preview_plan(0, [HEAVY, HEAVY, HEAVY]).size(), 3, "hand not checked")
	return true


func test_preview_mid_turn_during_a_choice() -> bool:
	var plan := [REPLAN, GP, ""]
	var m = _solo(Vector2i(0, 3), 0, plan)
	m.players[0].hand = [REPLAN, GP, S2]
	var events: Array = m.resolve_turn()
	check(m.is_choosing(), "Change Orders opened a choice")
	var pos: Vector2i = m.players[0].pos
	var before: Dictionary = m.to_dict()
	var pv: Array = m.preview_plan(0, ["", S2, ""])
	check(m.to_dict() == before, "no change while choosing")
	check_eq(pv.size(), 2, "only the remaining ticks")
	check_eq(pv[0]["tick"], 1, "starts with tick 2 (index 1)")
	check_eq(pv[0]["start"], pos, "from the current position")
	check_eq(m.answer_choice(0, {"slot": 1, "card": S2}), "", "replan")
	events.append_array(m.resolve_turn())
	check_eq(_find(events, "move", 1, 0)["path"], pv[0]["path"], "preview of the new card matches")
	check_eq(_find(events, "move", 2, 0)["path"], pv[1]["path"], "and the tick after")
	return true


# ---------------------------------------------------------------- player view

## Every key anywhere in v (Dictionaries inside Arrays included).
func _keys(v, out: Dictionary = {}) -> Dictionary:
	if v is Dictionary:
		for k in v:
			out[k] = true
			_keys(v[k], out)
	elif v is Array:
		for x in v:
			_keys(x, out)
	return out


## A 3-player match paused for choices after tick 1 of turn 2: in turn 1
## player 0 used Change Orders (private replan, public replan_slot) and
## player 1 declined; in turn 2 player 0 has answered (answer private, not yet
## applied) and player 1 is still choosing.
func _secret_match():
	var m = Match.create(3, "blank", 9)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.place(2, Vector2i(0, 5), 0)
	m.start_turn()
	m.players[0].hand = [REPLAN, GP, S2, HOLD]
	m.players[1].hand = [REPLAN_2, GP, S2, HOLD]
	m.players[2].hand = [GP, S2, HOLD]
	check_eq(m.submit_plan(0, [REPLAN, GP, ""]), "", "plan 0")
	check_eq(m.submit_plan(1, [REPLAN_2, "", GP]), "", "plan 1")
	check_eq(m.submit_plan(2, [HOLD, "", ""]), "", "plan 2")
	m.resolve_turn()
	check(m.is_choosing(), "choosing")
	check_eq(m.answer_choice(0, {"slot": 2, "card": S2}), "", "player 0 re-plans")
	check_eq(m.answer_choice(1, {}), "", "player 1 declines")
	m.resolve_turn()
	m.end_turn()
	m.start_turn()
	m.players[0].hand = [REPLAN, GP, S2]
	m.players[1].hand = [REPLAN_2, GP, S2]
	m.players[2].hand = [GP, S2, HOLD]
	m.submit_plan(0, [REPLAN, GP, ""])
	m.submit_plan(1, [REPLAN_2, "", ""])
	m.submit_plan(2, [GP, "", ""])
	m.resolve_turn()
	check(m.is_choosing(), "second pause")
	check_eq(m.answer_choice(0, {"slot": 2, "card": S2}), "", "player 0 answers, player 1 pending")
	return m


func test_player_view_hides_other_players_secrets() -> bool:
	var m = _secret_match()
	for viewer in [0, 1, 2, -1]:
		var v: Dictionary = m.player_view(viewer)
		var keys := _keys(v)
		for bad in ["seed", "rng_state", "rng_seed", "actions", "deck", "answer", "cards", "seen",
				"targets", "swap_slots", "scrapped", "scrapped_count", "unknown_removed"]:
			if bad in ["answer", "cards"] and viewer >= 0:
				continue  # may appear in the viewer's own choice / own history
			check(not keys.has(bad), "view %d has no %s" % [viewer, bad])
		check(not v["config"].has("seed"), "no seed in config")
		for ps in v["players"]:
			for bad in ["hand", "plan", "deck", "choice", "discard", "deck_size", "discard_size", "discard_top"]:
				check(not ps.has(bad), "view %d: player %d entry has no %s" % [viewer, ps["index"], bad])
			check_eq(ps["hand_size"], m.players[ps["index"]].hand.size(), "hand size")
		for e in v["history"]:
			if e.has("private_to"):
				check_eq(int(e["private_to"]), viewer, "view %d: only own private events" % viewer)
		for c in v["choices"]:
			check_eq(c.keys().size(), 5, "public choice fields only")
		if viewer >= 0:
			check_eq(v["me"]["hand"], m.players[viewer].hand, "own hand")
			check_eq(v["me"]["plan"], m.players[viewer].plan, "own plan")
			check_eq(v["me"]["choice"], Match.to_json_safe(m.choice_for(viewer)), "own choice")
			check(not v["me"].has("deck_cards") and not v["me"].has("discard"), "no deck or discard (rules v0.26)")
			# Own choice detail only in "me".
			for k in ["cards", "answer"]:
				var found := false
				for c in v["choices"]:
					if c.has(k):
						found = true
				check(not found, "no %s in the public choice list" % k)
		else:
			check(not v.has("me"), "spectator has no me")
	# Turn 1's re-plan: the card is visible to its owner only, the slot to all.
	var count := func(v, type: String):
		var n := 0
		for e in v["history"]:
			if e["type"] == type and int(e["player"]) == 0:
				n += 1
		return n
	check_eq(count.call(m.player_view(0), "replan"), 1, "owner sees the re-planned card")
	check_eq(count.call(m.player_view(1), "replan"), 0, "others don't")
	check_eq(count.call(m.player_view(1), "replan_slot"), 1, "the re-planned slot is public")
	# Player 0's answer this pause is in its own choice only.
	check_eq(m.player_view(0)["me"]["choice"]["answer"], {"slot": 2, "card": S2}, "own answer")
	check(m.player_view(2)["me"]["choice"].is_empty(), "player 2 has no choice")
	return true


func test_player_view_public_info_and_json_round_trip() -> bool:
	var m = _secret_match()
	var before: Dictionary = m.to_dict()
	var v: Dictionary = m.player_view(1)
	check(m.to_dict() == before, "player_view changes nothing")
	var back = JSON.parse_string(JSON.stringify(v))
	check(back is Dictionary, "parses")
	check_eq(JSON.stringify(back), JSON.stringify(JSON.parse_string(JSON.stringify(back))), "stable")
	check_eq(back["players"].size(), 3, "all players")
	check_eq(v["players"][0]["pos"], [m.players[0].pos.x, m.players[0].pos.y], "positions as [q, r]")
	check_eq(v["players"][0]["played"], m.players[0].played, "played cards are public")
	check_eq(v["market_row"], m.market_row, "market row")
	check_eq(v["market_discard"], m.market_discard, "market discard is public")
	check_eq(v["market_deck_size"], m.market_deck.size(), "market deck count only")
	check_eq(v["phase_name"], "CHOOSING", "phase")
	check_eq(v["next_tick"], 1, "next tick")
	check_eq(v["choices"].size(), 2, "both open choices listed")
	m.mines[Vector2i(1, 1)] = {"armed": false, "damage": 3}
	check_eq(m.player_view(1)["mines"], [{"cell": [1, 1], "armed": false, "damage": 3}], "mines are public")
	return true


func test_events_for_filters_private_events() -> bool:
	var events := [
		{"type": "reveal", "tick": 0, "player": 0, "card": "", "drift": true},
		{"type": "replan", "tick": 0, "player": 0, "slot": 1, "card": GP, "private_to": 0},
		{"type": "choice", "turn": 1, "tick": 0, "player": 1, "kind": "replan", "answer": {}, "private_to": 1.0},
		{"type": "market_refill", "turn": 1, "slots": [1, 2], "cards": [GP, S2]},
	]
	var m = Match.create(2, "blank", 1)
	var types := func(arr):
		var out := []
		for e in arr:
			out.append(e["type"])
		return out
	check_eq(types.call(m.events_for(0, events)), ["reveal", "replan", "market_refill"], "player 0")
	check_eq(types.call(m.events_for(1, events)), ["reveal", "choice", "market_refill"], "player 1 (float private_to)")
	check_eq(types.call(m.events_for(-1, events)), ["reveal", "market_refill"], "spectator")
	var copy: Array = m.events_for(0, events)
	copy[2]["slots"].append(9)
	check_eq(events[3]["slots"], [1, 2], "returns copies")
	# On a real turn: other players' choice events never get through.
	var sm = _secret_match()
	for e in sm.events_for(1, sm.history):
		check(not e.has("private_to") or int(e["private_to"]) == 1, "history filtered")
	return true


# ---------------------------------------------------------------- slots_filled

## Player view as JSON text without the market (which may list any card id)
## and without the public holdings (rules v0.26: what each player owns can be
## worked out from public info, so it may list any card they hold).
func _view_text(m, viewer: int) -> String:
	var v: Dictionary = m.player_view(viewer)
	v.erase("market_row")
	v.erase("market_discard")
	for ps in v["players"]:
		ps.erase("known_cards")
	return JSON.stringify(v)


func _filled(m, viewer: int, who: int) -> Array:
	return m.player_view(viewer)["players"][who]["slots_filled"]


func test_player_view_slots_filled_is_public_and_follows_the_plan() -> bool:
	var m = Match.create(3, "blank", 9)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.place(2, Vector2i(0, 5), 0)
	m.start_turn()
	m.players[0].hand = [GP, S2, HOLD]
	m.players[1].hand = [REPLAN, GP, RAKE, HOLD]
	m.players[2].hand = [REPLAN_2, S2, HOLD]
	for viewer in [0, 1, 2, -1]:
		for who in range(3):
			check_eq(_filled(m, viewer, who), [false, false, false], "all empty before any plan")
	# Plan submission: occupancy is public at once, card ids are not.
	check_eq(m.submit_plan(1, [REPLAN, GP, ""]), "", "plan 1")
	for viewer in [0, 2, -1]:
		check_eq(_filled(m, viewer, 1), [true, true, false], "view %d: player 1's filled slots" % viewer)
		check_eq(_filled(m, viewer, 2), [false, false, false], "view %d: player 2 not submitted yet" % viewer)
		check(not _view_text(m, viewer).contains(REPLAN), "view %d: face-down Change Orders hidden" % viewer)
	check_eq(_filled(m, 1, 1), [true, true, false], "own entry too")
	check_eq(m.submit_plan(0, [GP, "", S2]), "", "plan 0")
	check_eq(m.submit_plan(2, ["", REPLAN_2, ""]), "", "plan 2")
	check_eq(_filled(m, 1, 2), [false, true, false], "player 2's single card")
	check_eq(_filled(m, 1, 0), [true, false, true], "player 0's two cards")
	# Tick 1 reveals; pause for Change Orders (player 1).
	m.resolve_turn()
	check(m.is_choosing(), "paused after tick 1")
	check_eq(_filled(m, 2, 1), [true, true, false], "revealed slot still counts as filled")
	check_eq(m.player_view(2)["players"][1]["played"], [REPLAN], "and the revealed card is in played")
	check_eq(m.answer_choice(1, {"slot": 2, "card": RAKE}), "", "player 1 fills empty slot 3")
	check_eq(_filled(m, 2, 1), [true, true, false], "answers are held: no change yet")
	# Applying the answer, tick 2 resolves and player 2's Change Orders pauses again.
	m.resolve_turn()
	check(m.is_choosing(), "paused after tick 2")
	for viewer in [0, 2, -1]:
		check_eq(_filled(m, viewer, 1), [true, true, true], "view %d: Change Orders filled slot 3" % viewer)
		check(not _view_text(m, viewer).contains(RAKE), "view %d: the replanned card stays hidden" % viewer)
	# The public replan_slot event agrees with the change in occupancy.
	var slots := 0
	for e in m.player_view(2)["history"]:
		if e["type"] == "replan_slot" and int(e["player"]) == 1:
			slots += 1
			check_eq(int(e["slot"]), 2, "public replan slot")
		if e["type"] == "replan":
			check(false, "player 1's replan event is private")
	check_eq(slots, 1, "replan_slot is public")
	check_eq(m.player_view(1)["me"]["plan"], [REPLAN, GP, RAKE], "own plan matches")
	check_eq(m.answer_choice(2, {"slot": 2, "card": HOLD}), "", "player 2 fills slot 3")
	check_eq(_filled(m, 0, 2), [false, true, false], "held until the next reveal")
	m.resolve_turn()
	check_eq(m.phase, Match.Phase.MARKET, "turn resolved")
	check_eq(_filled(m, 0, 1), [true, true, true], "all revealed, still filled until clean-up")
	check_eq(_filled(m, 0, 2), [false, true, true], "player 2's filled slot 3")
	m.end_turn()
	for who in range(3):
		check_eq(_filled(m, -1, who), [false, false, false], "clean-up empties every mat")
	m.start_turn()
	for who in range(3):
		check_eq(_filled(m, 0, who), [false, false, false], "new turn: nothing planned yet")
	return true


func test_player_view_slots_filled_matches_every_plan() -> bool:
	var m = _secret_match()
	# Second turn, paused after tick 1: later slots are face down.
	for viewer in [0, 1, 2, -1]:
		var v: Dictionary = m.player_view(viewer)
		for ps in v["players"]:
			var who: int = ps["index"]
			var want := []
			for s in range(3):
				want.append(m.players[who].plan[s] != "")
			check_eq(ps["slots_filled"], want, "view %d: player %d occupancy" % [viewer, who])
			for x in ps["slots_filled"]:
				check(typeof(x) == TYPE_BOOL, "booleans only")
	return true


## Rules v0.26: hands are hidden. Each player entry has exactly these keys;
## other players' hands never appear, but their size and public holdings do
## (v0.27: known_cards is exact, there is no unknown_removed).
func test_player_view_hides_hands_shows_hand_size() -> bool:
	var m = Match.create(2, "blank", 4)
	m.place(0, Vector2i(-4, 2), 0)
	m.place(1, Vector2i(4, -2), 0)
	m.start_turn()
	var extra: String = m.market_deck.pop_back()
	m.players[1].hand.append(extra)
	for viewer in [0, -1, 1]:
		var v: Dictionary = m.player_view(viewer)
		var keys: Array = v["players"][1].keys()
		keys.sort()
		check_eq(keys, ["alive", "coin", "coin_earned", "color", "facing", "hand_size", "hull", "index",
			"known_cards", "played", "pos", "slots_filled", "status"],
			"viewer %d: player entry keys" % viewer)
		check_eq(v["players"][1]["hand_size"], 7, "viewer %d: hand size" % viewer)
		check_eq(int(v["players"][1]["known_cards"].get(extra, 0)), 1, "public holdings")
		check(not v.has("scrapped_count"), "no scrapped_count (rules v0.27)")
		var text := JSON.stringify(v)
		if viewer != 1:
			check(not v.has("me") or v["me"]["hand"] == m.players[0].hand, "only own hand")
		else:
			check_eq(v["me"]["hand"], m.players[1].hand, "own hand")
			var mk: Array = v["me"].keys()
			mk.sort()
			check_eq(mk, ["choice", "hand", "index", "plan"], "me: index, hand, plan, choice")
		check(text.find("\"discard\"") < 0 and text.find("deck_cards") < 0, "no discard or deck")
	return true
