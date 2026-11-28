extends RefCounted
## Resolves one tick: every revealed card moves and acts at the same time.
## Pure rules code: no Nodes, no rendering, no global RNG. Returns a list of
## event dictionaries that the UI plays back and tests assert against.
##
## Order (docs/RULES.md, "Resolving a tick"):
##   1 Reveal  2 Move (simultaneous: steps and collisions, terrain, then all
##   current pushes together)  3 Act (simultaneous, from post-move positions;
##   Boarding Party steals applied together)  4 Apply damage together
##   (attacks minus Evade/Smoke, Brace halves, repairs, then sink check)
##   5 Delayed effects (mines arm, evade/smoke tick down)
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
	var orders := {}   # player index -> {card_id, action, maneuver, extra, slowed}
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
		# Chain Shot: a slowed ship's maneuver becomes Straight 1, turns
		# included (Wheel Over, Feint and Slingshot too), but a Hold card still
		# never moves.
		var slowed: bool = p.status.get("slowed", false)
		if slowed and str(man) != HOLD_MANEUVER:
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
		orders[p.index] = {"card_id": card_id, "action": action, "maneuver": man, "extra": extra, "slowed": slowed}
		events.append({"type": "reveal", "tick": tick, "player": p.index, "card": card_id, "drift": card_id == ""})

	# ---------- 2. Move ----------
	var dmg := {}       # player index -> Array of {amount, cause, source, attack}
	var moves := {}     # player index -> {path: Array[Vector2i], facing: int, step_facing: Array}
	for p in live:
		dmg[p.index] = []
		var o: Dictionary = orders[p.index]
		var steps: String = db.steps_for(o["maneuver"])
		var facing: int = p.facing
		# A slowed Slingshot is just Straight 1: it does not ride the current.
		if o["action"]["type"] == "slingshot" and not o["slowed"] and board.current_dir(p.pos) >= 0:
			facing = board.current_dir(p.pos)
			steps = "F".repeat(int(o["action"]["distance"]))
		steps += "F".repeat(int(o["extra"]))
		moves[p.index] = _walk(board, p.pos, facing, steps)

	var ram_self_paid := {}  # Ramming Speed self-damage is paid once per tick
	_resolve_collisions(live, orders, moves, dmg, events, tick, ram_self_paid)

	# Islands and the board edge: a ship takes the damage only if it still
	# reached the hex before the obstacle. A collision earlier in its path
	# stopped it short (its path got shorter), so it never bumped the obstacle.
	for p in live:
		var mv: Dictionary = moves[p.index]
		if mv["blocked"] != "" and mv["path"].size() == int(mv["walked"]):
			dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": mv["blocked"]})

	# Reefs along the path actually travelled (start hex excluded).
	for p in live:
		var path: Array = moves[p.index]["path"]
		for i in range(1, path.size()):
			if board.is_reef(path[i]) and not p.status.get("ignore_reefs", false):
				dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": "reef"})
	# Mines: the ship that enters an armed mine first (earliest step) sets it
	# off. Two ships can't enter the same hex at the same step (collision).
	var entries: Array = []  # [step, player index, cell]
	for p in live:
		var path: Array = moves[p.index]["path"]
		for i in range(1, path.size()):
			if m.mines.has(path[i]):
				entries.append([i, p.index, path[i]])
	entries.sort_custom(func(x, y): return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]))
	for en in entries:
		var c: Vector2i = en[2]
		if m.mines.has(c) and m.mines[c]["armed"]:
			dmg[en[1]].append({"amount": int(m.mines[c]["damage"]), "cause": "mine"})
			m.mines.erase(c)
			events.append({"type": "mine_hit", "tick": tick, "player": en[1], "cell": c})

	_resolve_pushes(m, live, orders, moves, dmg, events, tick, ram_self_paid)

	for p in live:
		var mv: Dictionary = moves[p.index]
		var path: Array = mv["path"]
		p.pos = path[path.size() - 1]
		p.facing = mv["facing"]
		events.append({"type": "move", "tick": tick, "player": p.index, "path": path.duplicate(), "facing": p.facing})

	# ---------- 3. Act ----------
	var repairs := {}
	var braced := {}
	var new_mines: Array = []
	var steals: Array = []   # [thief index, victim index], applied together after Act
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
						# Crossing the T: the target's bow points at the shooter
						# (one step forward would bring it closer).
						if a.has("bow_bonus_damage") and Hex.bow_points_toward(q.pos, q.facing, p.pos):
							amount = int(a["bow_bonus_damage"])
						dmg[q.index].append({"amount": amount, "cause": "broadside", "source": p.index, "attack": true})
						events.append({"type": "hit", "tick": tick, "source": p.index, "target": q.index, "amount": amount, "side": side})
						# A hit slows even if Evade/Smoke/Brace reduce it to 0.
						if a.get("slow_target", false):
							q.status["slowed"] = true
			"board":
				# Every adjacent enemy is boarded: damage and a steal from each.
				for q in live:
					if q.index != p.index and Hex.is_adjacent(p.pos, q.pos):
						dmg[q.index].append({"amount": int(a["damage"]), "cause": "boarding", "source": p.index, "attack": true})
						events.append({"type": "hit", "tick": tick, "source": p.index, "target": q.index, "amount": int(a["damage"]), "side": "board"})
						if a.get("steal_discard", false):
							steals.append([p.index, q.index])
			"mine":
				# Dropped in the hex the ship left; none if it ended where it
				# started. A mine may be dropped under another ship.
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
	_apply_steals(m, steals, events, tick)

	# ---------- 4. Apply damage together ----------
	# Each attack minus Evade/Smoke, then Brace halves the total, then
	# repairs; the sink check comes after (a repair can save a ship).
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


## Walk a maneuver step by step. Returns {path, facing, step_facing, blocked,
## walked}. blocked is "island", "edge" or "" (not stopped by terrain); walked
## is the path length when the walk ended. No damage is dealt here: the caller
## applies island/edge damage after collisions, and only if the ship still
## reaches the hex before the obstacle.
## step_facing[i] (i >= 1) is the facing the ship had when it moved into
## path[i]: a ship stopped before reaching path[i] ends with that facing (the
## rest of its maneuver, turns included, is skipped). Islands and the board
## edge stop movement the same way and deal terrain damage.
static func _walk(board, start: Vector2i, facing: int, steps: String) -> Dictionary:
	var cur := start
	var blocked := ""
	var f := facing
	var path: Array = [start]
	var step_facing: Array = [facing]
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
					blocked = "edge"
					break
				if board.is_island(nxt):
					blocked = "island"
					break
				cur = nxt
				path.append(cur)
				step_facing.append(f)
	return {"path": path, "facing": f, "step_facing": step_facing, "blocked": blocked, "walked": path.size()}


## Ships move one step at a time, all together. Each pass finds the earliest
## step at which any ships share a hex or swap hexes (pass through each
## other). Ships in conflict at that step form collision groups (connected
## sets of conflicting ships); each member takes collision damage once for its
## group and stops in the hex it held before that step, skipping the rest of
## its maneuver. Stopping can cause new conflicts, so this repeats.
static func _resolve_collisions(live: Array, orders: Dictionary, moves: Dictionary, dmg: Dictionary,
		events: Array, tick: int, ram_self_paid: Dictionary) -> void:
	for _guard in range(64):
		var k := -1
		for i in range(live.size()):
			for j in range(i + 1, live.size()):
				var kij := _first_conflict_step(moves[live[i].index]["path"], moves[live[j].index]["path"])
				if kij >= 0 and (k < 0 or kij < k):
					k = kij
		if k < 0:
			return
		var parent := {}
		for p in live:
			parent[p.index] = p.index
		for i in range(live.size()):
			for j in range(i + 1, live.size()):
				var a: int = live[i].index
				var b: int = live[j].index
				if _conflict_at(moves[a]["path"], moves[b]["path"], k):
					_union(parent, a, b)
		for group in _groups(parent):
			var cell: Vector2i = _at(moves[group[0]]["path"], k)
			_collision_damage(group, orders, dmg, ram_self_paid)
			events.append({"type": "collision", "tick": tick, "players": group, "cell": cell, "push": false})
			for idx in group:
				var mv: Dictionary = moves[idx]
				var path: Array = mv["path"]
				if path.size() > k:
					mv["facing"] = mv["step_facing"][k]
					path.resize(k)
					mv["step_facing"].resize(k)
	push_error("TickResolver: collision resolution did not settle")


## Current pushes (rules v0.21): every ship that ends its move in a current
## hex is pushed 1 hex the way the arrow points, keeping its facing, all at
## the same time from the positions after movement. An island or the board
## edge stops the push (1 damage). A push into a hex where a ship ended its
## move, two pushes into the same hex, or two pushes swapping, is a collision:
## each ship involved takes collision damage and the pushed ships stay where
## they were. A completed push applies a reef or an armed mine in the new hex.
## Ramming Speed in a push collision deals its ram damage only to a ship
## directly ahead of the rammer's bow (see _push_rams); others in it take 1.
static func _resolve_pushes(m, live: Array, orders: Dictionary, moves: Dictionary, dmg: Dictionary,
		events: Array, tick: int, ram_self_paid: Dictionary) -> void:
	var board = m.board
	var ends := {}
	for p in live:
		var path: Array = moves[p.index]["path"]
		ends[p.index] = path[path.size() - 1]
	var targets := {}   # player index -> hex it is pushed into
	for p in live:
		var cd: int = board.current_dir(ends[p.index])
		if cd < 0:
			continue
		var t: Vector2i = ends[p.index] + Hex.dir(cd)
		if not board.is_valid(t):
			dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": "edge"})
		elif board.is_island(t):
			dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": "island"})
		else:
			targets[p.index] = t
	var parent := {}
	for p in live:
		parent[p.index] = p.index
	for a in targets:
		for q in live:
			if q.index != a and ends[q.index] == targets[a]:
				_union(parent, a, q.index)
		for b in targets:
			if b > a and targets[b] == targets[a]:
				_union(parent, a, b)
	var blocked := {}
	for group in _groups(parent):
		var cell: Vector2i = ends[group[0]]
		for idx in group:
			if targets.has(idx):
				cell = targets[idx]
				break
		var rams := _push_rams(group, orders, moves, ends, targets)
		_collision_damage(group, orders, dmg, ram_self_paid, rams)
		events.append({"type": "collision", "tick": tick, "players": group, "cell": cell, "push": true})
		for idx in group:
			blocked[idx] = true
	for p in live:
		if not targets.has(p.index) or blocked.has(p.index):
			continue
		var t: Vector2i = targets[p.index]
		moves[p.index]["path"].append(t)
		if board.is_reef(t) and not p.status.get("ignore_reefs", false):
			dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": "reef"})
		if m.mines.has(t) and m.mines[t]["armed"]:
			dmg[p.index].append({"amount": int(m.mines[t]["damage"]), "cause": "mine"})
			m.mines.erase(t)
			events.append({"type": "mine_hit", "tick": tick, "player": p.index, "cell": t})


## Which Ramming ships in a push collision group ram which other ships
## (designer ruling, v0.21): a Ramming ship R rams ship V only if V is in the
## hex directly ahead of R's bow and they meet there: R is pushed bow-first
## into V's hex, or V is pushed out of that hex into R's hex. Returns a set of
## Vector2i(R, V).
static func _push_rams(group: Array, orders: Dictionary, moves: Dictionary, ends: Dictionary,
		targets: Dictionary) -> Dictionary:
	var rams := {}
	for r in group:
		if orders[r]["action"]["type"] != "ram":
			continue
		var bow: Vector2i = ends[r] + Hex.dir(int(moves[r]["facing"]))
		for v in group:
			if v == r or ends[v] != bow:
				continue
			var r_into_v: bool = targets.has(r) and targets[r] == bow
			var v_into_r: bool = targets.has(v) and targets[v] == ends[r]
			if r_into_v or v_into_r:
				rams[Vector2i(r, v)] = true
	return rams


## Boarding Party steals happen together: every discard pile's top card is
## read before any card moves. If two or more ships steal from the same pile
## in the same tick, that card stays where it is.
static func _apply_steals(m, steals: Array, events: Array, tick: int) -> void:
	var thieves := {}   # victim index -> Array of thief indices
	for s in steals:
		if not thieves.has(s[1]):
			thieves[s[1]] = []
		thieves[s[1]].append(s[0])
	var taken: Array = []  # [thief, victim, card]
	for s in steals:
		var victim = m.players[s[1]]
		if thieves[s[1]].size() == 1 and not victim.discard.is_empty():
			taken.append([s[0], s[1], victim.discard[victim.discard.size() - 1]])
	# One boarder stealing from several ships (designer ruling, v0.21): the
	# cards land on its discard in clockwise seat order starting from the
	# boarder, so the top card comes from the victim furthest clockwise. Seat
	# order is player index order (clockwise from Red).
	var n: int = m.players.size()
	taken.sort_custom(func(x, y):
		if x[0] != y[0]:
			return x[0] < y[0]
		return posmod(x[1] - x[0], n) < posmod(y[1] - y[0], n))
	for t in taken:
		m.players[t[1]].discard.pop_back()
	for t in taken:
		m.players[t[0]].discard.append(t[2])
		events.append({"type": "steal", "tick": tick, "player": t[0], "from": t[1], "card": t[2]})


static func _union(parent: Dictionary, a: int, b: int) -> void:
	var ra := _find(parent, a)
	var rb := _find(parent, b)
	if ra != rb:
		parent[maxi(ra, rb)] = mini(ra, rb)


static func _find(parent: Dictionary, a: int) -> int:
	while parent[a] != a:
		a = parent[a]
	return a


## Connected sets of 2+ ships, each sorted by player index, ordered by their
## lowest index.
static func _groups(parent: Dictionary) -> Array:
	var by_root := {}
	var keys: Array = parent.keys()
	keys.sort()
	for i in keys:
		var r := _find(parent, i)
		if not by_root.has(r):
			by_root[r] = []
		by_root[r].append(i)
	var roots: Array = by_root.keys()
	roots.sort()
	var out := []
	for r in roots:
		if by_root[r].size() >= 2:
			out.append(by_root[r])
	return out


## Position of a ship at step k (it waits at its last hex once its path ends).
static func _at(path: Array, k: int) -> Vector2i:
	return path[mini(k, path.size() - 1)]


## True if the two ships share a hex at step k or swap hexes between k-1 and k.
static func _conflict_at(pa: Array, pb: Array, k: int) -> bool:
	var a_now := _at(pa, k)
	var b_now := _at(pb, k)
	if a_now == b_now:
		return true
	var a_before := _at(pa, k - 1)
	var b_before := _at(pb, k - 1)
	return a_now == b_before and b_now == a_before and a_now != a_before


## First step index k >= 1 where the two paths share a hex or swap hexes; -1 if none.
static func _first_conflict_step(pa: Array, pb: Array) -> int:
	var steps := maxi(pa.size(), pb.size())
	for k in range(1, steps):
		if _conflict_at(pa, pb, k):
			return k
	return -1


## Collision damage for one collision group (ships that collided together).
## A ship that is not Ramming takes 1, or instead the ram damage of each
## other Ramming ship that rams it in this collision (4 each). A Ramming ship
## that deals ram damage in this collision takes its own self-damage (1), only
## once per tick across all such collisions, instead of the normal 1. A
## Ramming ship that deals no ram damage in this collision (a push collision
## not at its bow) takes the normal 1, like a new collision. Either way it
## also takes the ram damage of each other Ramming ship that rams it.
## Collision damage is not an attack: Evade and Smoke don't reduce it (Brace
## halves it).
## rams: null = every Ramming ship rams every other ship in the group
## (movement collisions); otherwise a set of Vector2i(rammer, victim) pairs
## (push collisions, see _push_rams).
static func _collision_damage(group: Array, orders: Dictionary, dmg: Dictionary, ram_self_paid: Dictionary,
		rams = null) -> void:
	for v in group:
		var ram_in := 0
		var rammers := 0
		for o in group:
			var oa: Dictionary = orders[o]["action"]
			if o != v and oa["type"] == "ram" and (rams == null or rams.has(Vector2i(o, v))):
				ram_in += int(oa["damage"])
				rammers += 1
		var own: Dictionary = orders[v]["action"]
		if own["type"] == "ram":
			var deals_ram := false
			for o in group:
				if o != v and (rams == null or rams.has(Vector2i(v, o))):
					deals_ram = true
			if deals_ram:
				if not ram_self_paid.has(v):
					ram_self_paid[v] = true
					dmg[v].append({"amount": int(own.get("self_damage", 1)), "cause": "ram_self"})
			else:
				dmg[v].append({"amount": COLLISION_DAMAGE, "cause": "collision"})
			if rammers > 0:
				dmg[v].append({"amount": ram_in, "cause": "ram"})
		elif rammers > 0:
			dmg[v].append({"amount": ram_in, "cause": "ram"})
		else:
			dmg[v].append({"amount": COLLISION_DAMAGE, "cause": "collision"})
