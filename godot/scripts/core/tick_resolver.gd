extends RefCounted
## Resolves one tick: every revealed card moves and acts at the same time.
## Pure rules code: no Nodes, no rendering, no global RNG. Returns a list of
## event dictionaries that the UI plays back and tests assert against.
##
## Order (docs/RULES.md, "Resolving a tick"):
##   1 Reveal  2 Move (simultaneous: steps and collisions, terrain, then all
##   current pushes together)  3 Act (simultaneous, from post-move positions;
##   Boarding Party steals from hands applied together)  4 Apply damage together
##   (attacks minus Evade/Smoke, Brace halves, then sink check)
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
		var o := make_order(db, card_id, p.status)
		if card_id != "":
			p.coin_earned += int(o["card"]["coin"])
		if o["uses_steam"]:
			p.status.erase("head_of_steam")
		orders[p.index] = o
		events.append({"type": "reveal", "tick": tick, "player": p.index, "card": card_id, "drift": card_id == ""})

	# ---------- 2. Move ----------
	var dmg := {}       # player index -> Array of {amount, cause, source, attack}
	var moves := {}     # player index -> {path: Array[Vector2i], facing: int, step_facing: Array}
	for p in live:
		dmg[p.index] = []
		moves[p.index] = walk_order(db, board, p.pos, p.facing, orders[p.index])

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
			if reef_hurts(board, path[i], p.status):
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
		events.append({"type": "move", "tick": tick, "player": p.index, "path": path.duplicate(), "facing": p.facing,
			"pushed": bool(mv.get("pushed", false)), "push_blocked": str(mv.get("push_blocked", ""))})

	# ---------- 3. Act ----------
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
						# steal_discard: the pre-v0.26 name of the flag.
						if a.get("steal_hand_market", false) or a.get("steal_discard", false):
							steals.append([p.index, q.index])
			"mine":
				# Dropped in the hex the ship left; none if it ended where it
				# started. A mine may be dropped under another ship.
				if drops_mine(board, start, p.pos):
					new_mines.append({"cell": start, "damage": int(a["damage"])})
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
			"replan":
				# Change Orders: nothing happens during Act. Match opens a
				# pending choice after the tick (see Match.pending_choices()).
				pass
			_:
				pass
	_apply_steals(m, steals, events, tick)

	# ---------- 4. Apply damage together ----------
	# Each attack minus Evade/Smoke, then Brace halves the total; the sink
	# check comes after every ship has taken its damage.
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
			total = brace_total(total)
		# The stored and reported hull is never below 0.
		p.hull = maxi(0, p.hull - total)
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


# ---------------------------------------------------------------- shared helpers
#
# Used by resolve_tick() and by preview_solo() (Match.preview_plan()), so the
# planning preview follows exactly the same movement rules as resolution.

## What a ship does this tick with card_id ("" = drift), given its status
## (read only; never changed here). Returns {card_id, card ({} for a drift),
## action, maneuver (after Chain Shot), extra (Head of Steam hexes added after
## the maneuver), slowed, uses_steam (true if this card uses up a stored Head
## of Steam bonus: any card, even a Hold card, which wastes it)}.
static func make_order(db, card_id: String, status: Dictionary) -> Dictionary:
	var card: Dictionary = {}
	var action: Dictionary = {"type": "none"}
	var man := DRIFT_MANEUVER
	if card_id != "":
		card = db.get_card(card_id)
		action = card["action"]
		man = card["maneuver"]
	# Chain Shot: a slowed ship's maneuver becomes Straight 1, turns included
	# (Wheel Over, Feint and Slingshot too), but a Hold card still never moves.
	var slowed: bool = status.get("slowed", false)
	if slowed and str(man) != HOLD_MANEUVER:
		man = DRIFT_MANEUVER
	# Head of Steam: the next card played this turn (drifts are skipped) uses
	# up the bonus, even another Head of Steam (which then stores a fresh bonus
	# in its Act step). A Hold card wastes it: a holding ship never moves.
	var extra := 0
	var uses_steam: bool = card_id != "" and status.has("head_of_steam")
	if uses_steam and str(card["maneuver"]) != HOLD_MANEUVER:
		extra = int(status["head_of_steam"])
	return {"card_id": card_id, "card": card, "action": action, "maneuver": man, "extra": extra,
		"slowed": slowed, "uses_steam": uses_steam}


## The maneuver an order makes from (pos, facing), walked against terrain only
## (islands and the board edge; no ships, no damage): the _walk() result plus
## "steps" (the step string actually walked) and "slingshot" (true if it rode
## the current). A Slingshot on a current turns to the current's direction and
## goes `distance` hexes; a slowed Slingshot is just Straight 1.
static func walk_order(db, board, pos: Vector2i, facing: int, order: Dictionary) -> Dictionary:
	var steps: String = db.steps_for(order["maneuver"])
	var f := facing
	var sling := false
	if order["action"]["type"] == "slingshot" and not order["slowed"] and board.current_dir(pos) >= 0:
		f = board.current_dir(pos)
		steps = "F".repeat(int(order["action"]["distance"]))
		sling = true
	steps += "F".repeat(int(order["extra"]))
	var mv := _walk(board, pos, f, steps)
	mv["steps"] = steps
	mv["slingshot"] = sling
	return mv


## The current push for a ship that ended its move at cell: {} if cell is not
## a current, else {"dir", "to" (the hex it is pushed into), "blocked"
## ("edge" | "island" | "": an island or the edge stops the push, 1 damage)}.
## Other ships are not considered here (see _resolve_pushes for collisions).
static func push_target(board, cell: Vector2i) -> Dictionary:
	var cd: int = board.current_dir(cell)
	if cd < 0:
		return {}
	var t: Vector2i = cell + Hex.dir(cd)
	var blocked := ""
	if not board.is_valid(t):
		blocked = "edge"
	elif board.is_island(t):
		blocked = "island"
	return {"dir": cd, "to": t, "blocked": blocked}


## True if entering cell costs this ship reef damage.
static func reef_hurts(board, cell: Vector2i, status: Dictionary) -> bool:
	return board.is_reef(cell) and not status.get("ignore_reefs", false)


## Lay Mines: true if a ship that started the tick at start and ended at end
## drops a mine in start (none if it ended where it started).
static func drops_mine(board, start: Vector2i, end: Vector2i) -> bool:
	return board.is_valid(start) and not board.is_island(start) and start != end


## Brace: half the tick's total damage, rounded down.
static func brace_total(total: int) -> int:
	return int(floor(total / 2.0))


# ---------------------------------------------------------------- solo preview

## Planning preview for one ship alone (Match.preview_plan() wraps this).
## Simulates ticks from_tick..2 of plan for player p from its current
## position, facing and status, with the same helpers resolve_tick() uses.
## Solo: other ships are ignored (no collisions, no attacks on it, no Chain
## Shot from enemies, no one else setting off a mine). Terrain, currents and
## mines are public, so they count: every mine already on the board is armed
## (all mines arm at the start of a tick), a mine hit is removed, and a mine
## this ship lays arms from the next tick. Pure: reads m and p, never changes
## them, never uses m.rng. One entry per simulated tick (see ARCHITECTURE.md).
static func preview_solo(m, p, plan: Array, from_tick: int) -> Array:
	var db = m.db
	var board = m.board
	var out: Array = []
	var pos: Vector2i = p.pos
	var facing: int = p.facing
	var status: Dictionary = p.status.duplicate(true)
	var mines := {}   # cell -> damage, all armed
	for c in m.mines:
		mines[c] = int(m.mines[c]["damage"])
	var new_mines := {}
	for tick in range(from_tick, PlayerState.TICKS):
		for c in new_mines:
			mines[c] = new_mines[c]
		new_mines.clear()
		var card_id: String = plan[tick]
		var o := make_order(db, card_id, status)
		var steam_lost := 0
		if o["uses_steam"]:
			if int(o["extra"]) == 0:
				steam_lost = int(status["head_of_steam"])
			status.erase("head_of_steam")
		var mv := walk_order(db, board, pos, facing, o)
		var path: Array = mv["path"]
		var hazards: Array = []
		if mv["blocked"] != "":
			hazards.append({"cause": mv["blocked"], "cell": path[path.size() - 1], "amount": TERRAIN_DAMAGE})
		for i in range(1, path.size()):
			if reef_hurts(board, path[i], status):
				hazards.append({"cause": "reef", "cell": path[i], "amount": TERRAIN_DAMAGE})
			if mines.has(path[i]):
				hazards.append({"cause": "mine", "cell": path[i], "amount": mines[path[i]]})
				mines.erase(path[i])
		var end: Vector2i = path[path.size() - 1]
		var steam_cells := steam_cells_of(mv, int(o["extra"]))
		var pushed_to = null
		var push_blocked := ""
		var pt := push_target(board, end)
		if not pt.is_empty():
			if pt["blocked"] != "":
				push_blocked = pt["blocked"]
				hazards.append({"cause": pt["blocked"], "cell": end, "amount": TERRAIN_DAMAGE})
			else:
				var t: Vector2i = pt["to"]
				pushed_to = t
				path.append(t)
				if reef_hurts(board, t, status):
					hazards.append({"cause": "reef", "cell": t, "amount": TERRAIN_DAMAGE})
				if mines.has(t):
					hazards.append({"cause": "mine", "cell": t, "amount": mines[t]})
					mines.erase(t)
		var start := pos
		pos = path[path.size() - 1]
		facing = int(mv["facing"])
		var a: Dictionary = o["action"]
		var arcs := {"port": [], "starboard": []}
		var fire_sides: Array = []
		var board_cells: Array = []
		var mine_cell = null
		var total := 0
		for h in hazards:
			total += int(h["amount"])
		match a["type"]:
			"fire":
				for side in a["sides"]:
					fire_sides.append(side)
					arcs[side] = Hex.arc_cells(pos, facing, side)
			"board":
				for c in Hex.neighbors(pos):
					if board.is_valid(c):
						board_cells.append(c)
			"mine":
				if drops_mine(board, start, pos):
					mine_cell = start
					new_mines[start] = int(a["damage"])
			"brace":
				total = brace_total(total)
			"head_of_steam":
				status["head_of_steam"] = int(a["extra"])
		out.append({
			"tick": tick, "card": card_id, "drift": card_id == "", "action": str(a["type"]),
			"maneuver": str(o["maneuver"]), "steps": str(mv["steps"]),
			"start": start, "path": path, "end_pos": pos, "facing_after": facing,
			"blocked": str(mv["blocked"]), "pushed_to": pushed_to, "push_blocked": push_blocked,
			"hazards": hazards, "damage": total,
			"slowed": bool(o["slowed"]), "hold": str(o["maneuver"]) == HOLD_MANEUVER,
			"slingshot": bool(mv["slingshot"]),
			"steam_extra": int(o["extra"]), "steam_lost": steam_lost, "steam_cells": steam_cells,
			"steam_next": int(status.get("head_of_steam", 0)),
			"fire_sides": fire_sides, "arcs": arcs, "board_cells": board_cells, "mine_cell": mine_cell,
		})
	return out


## The Head of Steam hexes actually entered in a walk_order() result mv
## (before any current push): the hexes entered by its last `extra` forward
## steps. Empty if extra is 0 or terrain stopped the ship before them.
static func steam_cells_of(mv: Dictionary, extra: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if extra <= 0:
		return out
	var moving := 0
	for ch in str(mv["steps"]):
		if ch == "F" or ch == "B":
			moving += 1
	var base := moving - extra   # hexes the card's own maneuver tries to enter
	var path: Array = mv["path"]
	for k in range(1 + base, int(mv["walked"])):
		out.append(path[k])
	return out


## Walk a maneuver step by step. Returns {path, facing, step_facing, blocked,
## walked, blocked_facing}. blocked is "island", "edge" or "" (not stopped by
## terrain); walked is the path length when the walk ended. No damage is dealt
## here: the caller applies island/edge damage after collisions, and only if
## the ship still reaches the hex before the obstacle.
## step_facing[i] (i >= 1) is the facing the ship had when it moved into
## path[i]. facing is the facing after every turn of the maneuver: turns
## always take effect (rules v0.23), so it stays the final facing even if a
## collision later cuts the path short.
## Islands and the board edge: the ship stays in the hex it was in (1 damage,
## dealt by the caller), skips every remaining forward / back step (a Head of
## Steam extra hex included) but still makes the remaining turns, in order.
## blocked_facing is its facing when it was stopped (before those turns).
static func _walk(board, start: Vector2i, facing: int, steps: String) -> Dictionary:
	var cur := start
	var blocked := ""
	var blocked_facing := facing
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
				if blocked != "":
					continue  # stopped by terrain: no more moving, only turns
				var delta: Vector2i = Hex.dir(f) if ch == "F" else -Hex.dir(f)
				var nxt: Vector2i = cur + delta
				if not board.is_valid(nxt):
					blocked = "edge"
				elif board.is_island(nxt):
					blocked = "island"
				if blocked != "":
					blocked_facing = f
					continue
				cur = nxt
				path.append(cur)
				step_facing.append(f)
	return {"path": path, "facing": f, "step_facing": step_facing, "blocked": blocked,
		"walked": path.size(), "blocked_facing": blocked_facing}


## Ships move one step at a time, all together. Each pass finds the earliest
## step at which any ships share a hex or swap hexes (pass through each
## other). Ships in conflict at that step form collision groups (connected
## sets of conflicting ships); each member takes collision damage once for its
## group and stops in the hex it held before that step, skipping the rest of
## its moves but still making the card's remaining turns (rules v0.23: turns
## always take effect, so its final facing is the one _walk() computed).
## Turns take no time and never cause or avoid a collision (only positions
## matter here). Stopping can cause new conflicts, so this repeats.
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
				# Stopped before entering path[k]: the rest of its moves are
				# skipped (a Head of Steam extra hex included), but its
				# turns all still happen (rules v0.23), so mv["facing"],
				# the facing after every turn of the card, is kept as is.
				if path.size() > k:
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
		var pt := push_target(board, ends[p.index])
		if pt.is_empty():
			continue
		if pt["blocked"] != "":
			# Stopped by an island / the edge (1 damage). This stands even if
			# another ship is pushed into this hex (that adds a collision).
			dmg[p.index].append({"amount": TERRAIN_DAMAGE, "cause": pt["blocked"]})
			moves[p.index]["push_blocked"] = pt["blocked"]
		else:
			targets[p.index] = pt["to"]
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
		moves[p.index]["pushed"] = true
		if reef_hurts(board, t, p.status):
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


## Boarding Party steals (rules v0.27) happen together, from the hands as
## they were before any card moved: a card stolen this tick can't be stolen
## again in the same tick. Only market cards in the victim's hand can be taken:
## never a starter, never a card on the command mat (played, or face down in
## this or a later slot). Victims are handled in seat order; each victim's
## boarders pick one after another in seat order clockwise starting from the
## victim (the first boarder clockwise after the victim picks first), each
## taking a different card chosen with Match.rng (v0.29: one draw per boarder,
## see pick_steals()) from the victim's candidates sorted by id (a fixed
## order, so replays match), until the victim has none
## left: later boarders get nothing (one card and two boarders: the first
## boarder gets it). Each steal is a public `steal` event (the card is
## revealed). A boarder that sinks this tick still steals (the card then
## leaves the game with its hand).
static func _apply_steals(m, steals: Array, events: Array, tick: int) -> void:
	var thieves := {}   # victim index -> Array of thief indices
	for s in steals:
		if not thieves.has(s[1]):
			thieves[s[1]] = []
		if not (s[0] in thieves[s[1]]):
			thieves[s[1]].append(s[0])
	var victims: Array = thieves.keys()
	victims.sort()
	var taken: Array = []  # [thief, victim, card], in pick order
	for v in victims:
		var by: Array = boarding_order(m.players.size(), v, thieves[v])
		# Rules v0.29 engine: exactly one rng draw per boarder, made before
		# looking at the hand, so the rng use never depends on the victim's
		# (possibly sealed) mat. Match._steal_cards() turns the draws into
		# cards (pick_steals() on the candidates, or a sealed victim's
		# disclosure).
		var draws: Array = []
		for _t in by:
			draws.append(m.rng.randi())
		var cards: Array = m._steal_cards(v, tick, draws)
		for j in range(mini(cards.size(), by.size())):
			taken.append([by[j], v, cards[j]])
	for x in taken:
		m.players[x[1]].hand.erase(x[2])
	for x in taken:
		m.players[x[0]].hand.append(x[2])
		events.append({"type": "steal", "tick": tick, "player": x[0], "from": x[1], "card": x[2]})


## The cards the boarders take from the candidates `cand` (sorted by id), one
## per draw in boarding order: draw u takes the card at index u mod (cards
## left), until none is left (later boarders get nothing). Pure.
static func pick_steals(cand: Array, draws: Array) -> Array:
	var left: Array = cand.duplicate()
	var out: Array = []
	for u in draws:
		if left.is_empty():
			break
		var r: int = int(u) % left.size()
		out.append(left[r])
		left.remove_at(r)
	return out


## The order in which boarders pick from victim v (rules v0.27): seat order
## clockwise starting from the victim, i.e. by (boarder - v) mod n.
## Player i sits at seat i, and seats run clockwise (see Match.placement_order()).
static func boarding_order(n: int, v: int, boarders: Array) -> Array:
	var out: Array = boarders.duplicate()
	out.sort_custom(func(a, b): return posmod(a - v, n) < posmod(b - v, n))
	return out


## Market cards Boarding Party could take from player p in this tick: its hand
## minus the cards in plan slots tick..2 (on the command mat), starters left
## out, sorted by id.
static func stealable_cards(m, p, tick: int) -> Array:
	var on_mat := []
	for s in range(tick, PlayerState.TICKS):
		if p.plan[s] != "":
			on_mat.append(p.plan[s])
	var out := []
	for id in p.hand:
		if id in on_mat:
			on_mat.erase(id)
		elif m.db.is_market_card(id):
			out.append(id)
	out.sort()
	return out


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
