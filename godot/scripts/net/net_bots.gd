extends RefCounted
## Bot seats in an online game (M4). The lobby owner's NetSession runs them;
## their inputs then go through the same commit-reveal / public messages as a
## human's. Each decision is made on a copy of the match, like GameController:
## clone_for(i, rng) for plan and placement, clone_for(i, rng, false,
## own_plan) for a sealed Change Orders answer (only what seat i may know),
## a full clone() for shopping (the bought rows are replayed on the real
## match, so the clone needs the real market deck order).
##
## Deterministic: the clone's rng is seeded from (match seed, turn, seat, op,
## tick) through SHA-256, never from the clock, timing or Match.rng, and each
## bot object (Bots.make(kind, Bots.seat_seed(seed, seat))) is only called in
## game order. So the same inputs give the same bot moves on any machine.
## A bot answer the rules refuse is replaced by a deterministic fallback
## (drift / decline / first legal hex / no purchase) with a warning.
## Use via: const NetBots = preload("res://scripts/net/net_bots.gd")

const Bots = preload("res://scripts/ai/bots.gd")
const Protocol = preload("res://scripts/net/protocol.gd")


static func make(kind: String, match_seed: int, seat: int):
	return Bots.make(kind, Bots.seat_seed(match_seed, seat))


static func clone_rng(match_seed: int, turn: int, seat: int, op: String, tick: int = 0) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	var digest := ("tob-bot|%d|%d|%d|%s|%d" % [match_seed, turn, seat, op, tick]).sha256_text()
	rng.seed = digest.substr(0, 15).hex_to_int()
	return rng


## 3 card ids ("" = drift) for seat i, legal in m (PLANNING, before any seal).
static func plan(bot, m, i: int, match_seed: int) -> Array:
	var cf = m.clone_for(i, clone_rng(match_seed, m.turn, i, "plan"))
	var p = Protocol.normalize_plan(bot.plan(cf, i))
	if p == null or m.plan_error(i, p) != "":
		push_warning("NetBots: bot plan for seat %d refused; drifting" % i)
		return ["", "", ""]
	return p


## Seat i's Change Orders answer in a sealed turn (m CHOOSING): {} or
## {"slot": s, "card": id}, the card picked from i's real free cards.
## own_plan: i's real cards (3 Strings), which only i's owner knows; the bot
## decides on clone_for(i, rng, false, own_plan), a whole-plan copy. The
## caller sends {"slot": s} as the answer and the card as a new slot commitment.
static func answer(bot, m, i: int, match_seed: int, own_plan: Array) -> Dictionary:
	var tick := int(m.choice_for(i).get("tick", 0))
	var cf = m.clone_for(i, clone_rng(match_seed, m.turn, i, "answer", tick), false, own_plan)
	var c: Dictionary = cf.choice_for(i)
	var a = {} if c.is_empty() else bot.answer(cf, c)
	if typeof(a) != TYPE_DICTIONARY or (not a.is_empty() and cf.answer_error(i, a) != ""):
		push_warning("NetBots: bot answer for seat %d refused; declining" % i)
		return {}
	if a.is_empty():
		return {}
	return {"slot": int(a["slot"]), "card": str(a["card"])}


## [cell: Vector2i, facing: int] for seat i (PLACEMENT), [] if no legal hex.
static func place(bot, m, i: int, match_seed: int) -> Array:
	var pick = bot.place(m.clone_for(i, clone_rng(match_seed, 0, i, "place")), i)
	if pick is Array and pick.size() == 2 and m.place_error(i, pick[0], pick[1]) == "":
		var c = pick[0]
		return [Vector2i(c[0], c[1]) if c is Array else c, int(pick[1])]
	var cells: Array = m.placement_cells(i)
	if cells.is_empty():
		return []
	push_warning("NetBots: bot placement for seat %d refused; using the first legal hex" % i)
	return [cells[0], 0]


## The market rows seat i buys, in order (MARKET, i is the current shopper).
static func shop(bot, m, i: int) -> Array:
	var c = m.clone()
	var from: int = c.actions.size()
	bot.shop(c, i)
	var rows := []
	for a in c.actions.slice(from):
		if str(a.get("type", "")) == "buy" and int(a.get("player", -1)) == i:
			rows.append(int(a["row"]))
	return rows
