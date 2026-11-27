extends RefCounted
## Resolves one tick: every revealed card moves and acts at the same time.
## Pure rules code: no Nodes, no rendering, no global RNG. Returns a list of
## event dictionaries that the UI plays back and tests assert against.
##
## Order (docs/RULES.md, "Resolving a tick"):
##   1 Reveal  2 Move (simultaneous)  3 Act (simultaneous, from post-move positions)
##   4 Apply damage together  5 Delayed effects (mines arm, evade/smoke tick down)
## Use via: const TickResolver = preload("res://scripts/core/tick_resolver.gd")

const Hex = preload("res://scripts/core/hex.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")

const DRIFT_MANEUVER := "S1"
const HOLD_MANEUVER := "HOLD"
const COLLISION_DAMAGE := 1
const TERRAIN_DAMAGE := 1


## m is a Match (scripts/core/match.gd). tick is 0, 1 or 2.
static func resolve_tick(m, tick: int) -> Array:
	var events: Array = []
	var db = m.db
	var board = m.board
	var live: Array = m.alive_players()

	# Mines placed in an earlier tick are live from the start of this one.
	for cell in m.mines:
		m.mines[cell]["armed"] = true

	# ---------- 1. Reveal ----------
	var orders := {}   # player index -> {card, action, maneuver, extra}
	for p in live:
		var card_id: String = p.plan[tick]
		var card: Dictionary = {}
		var action: Dictionary = {"type": "none"}
		var man := DRIFT_MANEUVER
		if card_id != "":
			card = db.get_card(card_id)
			action = card["action"]
			man = card["maneuver"]
			p.coin_earned += int(card["coin"])
		# Chain Shot only shortens moves: a slowed ship's moving maneuver becomes
		# Straight 1, but a Hold card still never moves.
		if p.status.get("slowed", false) and str(man) != HOLD_MANEUVER:
			man = DRIFT_MANEUVER
		# Head of Steam: the next card played this turn (drifts are skipped)
		# uses up the bonus, even another Head of Steam (which then stores a
		# fresh bonus in its Act step). A Hold card wastes it: a holding ship
		# never moves.
		var extra := 0
		if card_id != "" and p.status.has("head_of_steam"):
			if str(card["maneuver"]) != HOLD_MANEUVER:
				extra = int(p.status["head_of_steam"])
			p.status.erase("head_of_steam")
		orders[p.index] = {"card_id": card_id, "action": action, "maneuver": man, "extra": extra}
		events.append({"type": "reveal", "tick": tick, "player": p.index, "card": card_id, "drift": card_id == ""})

	# ---------- 2. Move ----------
	var dmg := {}       # player index -> Array of {amount, cause, source, attack}
	var moves := {}     # player index -> {path: Array[Vector2i], facing: int}
	for p in live:
		dmg[p.index] = []
		var o: Dictionary = orders[p.index]
		var steps: String = db.steps_for(o["maneuver"])
		var facing: int = p.facing
		if o["action"]["type"] == "slingshot" and board.current_dir(p.pos) >= 0:
			facing = board.current_dir(p.pos)
			steps = "F".repeat(int(o["action"]["distance"]))
		steps += "F".repeat(int(o["extra"]))
		moves[p.index] = _walk(board, p.pos, facing, steps, dmg[p.index])

	_resolve_collisions(m, live, orders, moves, dmg, events)

	for p in live:
		var mv: Dictionary = moves[p.index]
		var path: Array = mv["path"]
		# Reefs and mines along the path actually travelled (start hex excluded).
		for i in range(1, path.size()):
			var c: Vector2i = path[i]
			if board.is_reef(c) and not p.status.get("ignore_reefs", false):
				dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": "reef"})
			if m.mines.has(c) and m.mines[c]["armed"]:
				dmg[p.index].append({"amount": int(m.mines[c]["damage"]), "cause": "mine"})
				m.mines.erase(c)
				events.append({"type": "mine_hit", "player": p.index, "cell": c})
		# Current pushes 1 hex at the end of movement, keeping facing.
		var end: Vector2i = path[path.size() - 1]
		var cd: int = board.current_dir(end)
		if cd >= 0:
			var pushed: Vector2i = end + Hex.dir(cd)
			if board.is_valid(pushed) and not board.is_island(pushed) and not _occupied(live, moves, pushed, p.index):
				path.append(pushed)
		p.pos = path[path.size() - 1]
		p.facing = mv["facing"]
		events.append({"type": "move", "tick": tick, "player": p.index, "path": path.duplicate(), "facing": p.facing})

	# ---------- 3. Act ----------
	var repairs := {}
	var braced := {}
	var new_mines: Array = []
	for p in live:
		var a: Dictionary = orders[p.index]["action"]
		var start: Vector2i = moves[p.index]["path"][0]
		match a["type"]:
			"fire":
				for side in a["sides"]:
					var cells: Array = Hex.arc_cells(p.pos, p.facing, side)
					for q in live:
						if q.index == p.index or not (q.pos in cells):
							continue
						var amount := int(a["damage"])
						if a.has("bow_bonus_damage") and Hex.is_on_bow_line(q.pos, q.facing, p.pos):
							amount = int(a["bow_bonus_damage"])
						dmg[q.index].append({"amount": amount, "cause": "broadside", "source": p.index, "attack": true})
						events.append({"type": "hit", "tick": tick, "source": p.index, "target": q.index, "amount": amount, "side": side})
						if a.get("slow_target", false):
							q.status["slowed"] = true
			"board":
				for q in live:
					if q.index != p.index and Hex.is_adjacent(p.pos, q.pos):
						dmg[q.index].append({"amount": int(a["damage"]), "cause": "boarding", "source": p.index, "attack": true})
						events.append({"type": "hit", "tick": tick, "source": p.index, "target": q.index, "amount": int(a["damage"]), "side": "board"})
						if a.get("steal_discard", false) and not q.discard.is_empty():
							var stolen = q.discard.pop_back()
							p.discard.append(stolen)
							events.append({"type": "steal", "player": p.index, "from": q.index, "card": stolen})
			"mine":
				if board.is_valid(start) and not board.is_island(start) and start != p.pos:
					new_mines.append({"cell": start, "damage": int(a["damage"])})
			"repair":
				repairs[p.index] = int(repairs.get(p.index, 0)) + int(a["amount"])
			"brace":
				braced[p.index] = true
			"evade":
				var ev: Array = p.status.get("evade", [])
				for i in range(int(a["ticks"])):
					if i < ev.size():
						ev[i] = int(ev[i]) + int(a["reduce"])
					else:
						ev.append(int(a["reduce"]))
				p.status["evade"] = ev
			"head_of_steam":
				p.status["head_of_steam"] = int(a["extra"])
			"spy", "replan", "scrap":
				# Player choices: nothing happens during Act. Match opens a
				# pending choice after the tick (see Match.pending_choices()).
				pass
			_:
				pass

	# ---------- 4. Apply damage together ----------
	for p in live:
		var reduce := 0
		var ev: Array = p.status.get("evade", [])
		if not ev.is_empty():
			reduce = int(ev[0])
		var total := 0
		for d in dmg[p.index]:
			var amount := int(d["amount"])
			if d.get("attack", false):
				amount = maxi(0, amount - reduce)
			total += amount
		if braced.get(p.index, false):
			total = int(floor(total / 2.0))
		p.hull -= total
		if repairs.has(p.index):
			p.hull = mini(PlayerState.MAX_HULL, p.hull + int(repairs[p.index]))
		if total > 0:
			events.append({"type": "damage", "tick": tick, "player": p.index, "amount": total, "hull": p.hull})
	for p in live:
		if p.hull <= 0 and p.alive:
			p.alive = false
			p.hull = 0
			events.append({"type": "sink", "tick": tick, "player": p.index})

	# ---------- 5. Delayed effects ----------
	for nm in new_mines:
		m.mines[nm["cell"]] = {"armed": false, "damage": nm["damage"]}
		events.append({"type": "mine_placed", "tick": tick, "cell": nm["cell"]})
	for p in live:
		var ev: Array = p.status.get("evade", [])
		if not ev.is_empty():
			ev.pop_front()
			if ev.is_empty():
				p.status.erase("evade")
	return events


## Walk a maneuver step by step. Returns {path, facing}. Islands and the board
## edge stop movement and deal terrain damage.
static func _walk(board, start: Vector2i, facing: int, steps: String, dmg_list: Array) -> Dictionary:
	var cur := start
	var f := facing
	var path: Array = [start]
	for ch in steps:
		match ch:
			"L":
				f = posmod(f - 1, 6)
			"R":
				f = posmod(f + 1, 6)
			"F", "B":
				var delta: Vector2i = Hex.dir(f) if ch == "F" else -Hex.dir(f)
				var nxt: Vector2i = cur + delta
				if not board.is_valid(nxt):
					dmg_list.append({"amount": TERRAIN_DAMAGE, "cause": "edge"})
					break
				if board.is_island(nxt):
					dmg_list.append({"amount": TERRAIN_DAMAGE, "cause": "island"})
					break
				cur = nxt
				path.append(cur)
	return {"path": path, "facing": f}


## Ships move one step at a time, all together. If two ships would share a hex
## at the same step, or swap hexes between steps (passing through each other),
## both take collision damage and stop in the hex they held before that step.
## Repeats until no conflicts remain, since stopping can cause new ones.
static func _resolve_collisions(_m, live: Array, orders: Dictionary, moves: Dictionary, dmg: Dictionary, events: Array) -> void:
	var hit_pairs := {}
	for _guard in range(16):
		var conflict := false
		for i in range(live.size()):
			for j in range(i + 1, live.size()):
				var a = live[i]
				var b = live[j]
				var pa: Array = moves[a.index]["path"]
				var pb: Array = moves[b.index]["path"]
				var k := _first_conflict_step(pa, pb)
				if k < 0:
					continue
				conflict = true
				var key := "%d-%d" % [a.index, b.index]
				if not hit_pairs.has(key):
					hit_pairs[key] = true
					_collision_damage(a, b, orders, dmg)
					_collision_damage(b, a, orders, dmg)
					events.append({"type": "collision", "players": [a.index, b.index], "cell": _at(pa, k)})
				# Both stop where they were before step k.
				if pa.size() > k:
					pa.resize(k)
				if pb.size() > k:
					pb.resize(k)
		if not conflict:
			return


## Position of a ship at step k (it waits at its last hex once its path ends).
static func _at(path: Array, k: int) -> Vector2i:
	return path[mini(k, path.size() - 1)]


## First step index k >= 1 where the two paths share a hex or swap hexes; -1 if none.
static func _first_conflict_step(pa: Array, pb: Array) -> int:
	var steps := maxi(pa.size(), pb.size())
	for k in range(1, steps):
		var a_now := _at(pa, k)
		var b_now := _at(pb, k)
		if a_now == b_now:
			return k
		var a_before := _at(pa, k - 1)
		var b_before := _at(pb, k - 1)
		if a_now == b_before and b_now == a_before and a_now != a_before:
			return k
	return -1


## Damage that `victim` takes from colliding with `other`.
static func _collision_damage(victim, other, orders: Dictionary, dmg: Dictionary) -> void:
	var other_action: Dictionary = orders[other.index]["action"]
	var own_action: Dictionary = orders[victim.index]["action"]
	var amount := COLLISION_DAMAGE
	if other_action["type"] == "ram":
		amount = int(other_action["damage"])
	if own_action["type"] == "ram":
		amount = maxi(amount, int(own_action.get("self_damage", 1)))
	dmg[victim.index].append({"amount": amount, "cause": "collision", "source": other.index})


static func _occupied(live: Array, moves: Dictionary, cell: Vector2i, except_index: int) -> bool:
	for q in live:
		if q.index == except_index:
			continue
		var path: Array = moves[q.index]["path"]
		if path[path.size() - 1] == cell:
			return true
	return false
