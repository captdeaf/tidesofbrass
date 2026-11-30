extends RefCounted
## HeuristicBot (M3 A1/A2): one-turn lookahead plus a position score.
## Same API as every bot (see bots.gd): plan(), shop(), answer(), place().
##
## Rules v0.26/v0.27: there is no deck, draw or discard; every card a player
## owns is in hand, so the whole hand is always available, and holdings are
## public and exact (public_holdings / known_cards). The only hidden
## information is face-down plans and the market deck order.
##
## Plan: list the candidate plans from the own hand (ordered picks of up to 3
## cards, drifts included, duplicates by card id pruned; with a big hand only
## the starters and the best `max_hand_market` market cards by a one-card
## preview take part, see _plan_hand); rank them with a cheap solo preview
## (m.preview_plan on a determinized clone) and keep the top `width`; then for
## `samples` determinizations c = m.clone_for(i, rng) (other hands are their
## exact public holdings in a shuffled order, face-down plans hidden, market
## deck reshuffled), sample one plan per enemy from its hand, and score every
## kept candidate with c.clone().simulate_turn() against those same enemy
## plans (common random numbers); with `refine` (Hard), the leaders get more
## samples before the pick. Equal scores are split by the bot's rng, never by
## list order (see _rank). Score = hull won/lost (sinks weighted
## heavily), coin earned, the value of market cards spent (one use each: they
## go to the market discard when played), market cards won or lost to
## Boarding Party steals, and a position term after the turn. Damage dealt
## weighs more than damage taken, and more as the game goes on (see
## _aggression).
##
## Shop: buy the best affordable cards whose value beats a threshold that
## rises slowly with the market cards already held (a held card never crowds
## out another, since every card is always in hand, but only 3 cards are
## played a turn, so a big hand has diminishing returns); if nothing is worth
## it, turn over a full row of unwanted cards with one cheap buy (_cycle_pick).
##
## Difficulty is only search width, sampling, enemy modelling and noise: no
## level reads hidden information. Everything random uses this bot's own rng.

const Hex = preload("res://scripts/core/hex.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")

const Match = preload("res://scripts/core/match.gd")
const PLANNING: int = Match.Phase.PLANNING
const CATCH_UP_HULL: int = Match.CATCH_UP_HULL
# Hull below this counts extra (half of full hull: 6 at rules v0.28's 12).
const LOW_HULL: float = PlayerState.MAX_HULL * 0.5
# A hull lead this big (or more) counts as a full lead in _aggression (was a
# fixed 4 of 8 hull; scaled with the hull, 6 of 12 at rules v0.28).
const FULL_LEAD: float = PlayerState.MAX_HULL * 0.5
const WIN := 1000.0
const TURN_LIMIT: int = Match.TURN_LIMIT

var kind := "normal"
var rng := RandomNumberGenerator.new()
var params: Dictionary = {}
var _info: Dictionary = {}   # card id -> cached card facts (from m.db, read only)


## Difficulty presets. samples: determinizations per plan; width: candidate
## plans kept after the solo prefilter; enemy_tries: random enemy plans tried
## per sample (best by a solo score; 1 = uniformly random enemy plans);
## noise: Gaussian noise (hull points) on each plan's final score;
## choice_samples: rollouts per option when answering Change Orders (scaled
## by 2 / ships afloat); choice_cards: distinct free cards rolled out there
## (the rest pruned by a one-card preview, see _replan_cards);
## shop_noise: noise on card values in the market; max_sims / min_samples:
## cap on simulated turns per plan() (scaled by 2 / ships afloat); aim: enemy
## shots in the enemy model are scored against where this bot may be (its own
## candidate paths) instead of where it is now. Evaluation weights (tuning
## knobs, see tests/sim.gd "bots=normal@key=value"): spend_weight /
## spend_other (cost per coin of playing an attack / other market card),
## self_weight, dmg_weight, threat, close, static_arcs, fire_pot, position,
## low_ramp (extra weight on own hull lost when low).
## Aggression (see _context): pressure (damage weight growth per turn),
## lead_push (no turn limit: extra damage weight / less caution when ahead on
## hull), lead_keep (turn limit on: extra caution when ahead as turn 15 nears),
## chase (turn limit on: extra damage weight when behind as turn 15 nears).
## multi_dmg: damage weight factor with more than 2 players.
## Shopping (see shop): buy_base, buy_per_card (threshold rises per market
## card already held), cycle (0 = never buy just to turn the row over),
## cycle_share (see _cycle_pick). steal_weight: hull points per coin of cost
## of a market card won (or lost) by a Boarding Party steal. max_hand_market:
## distinct market cards considered when planning (the rest pruned by a
## one-card preview), which bounds the candidate count as hands grow.
## refine / refine_samples: after the first pass, the top `refine` plans get
## `refine_samples` more samples (scaled by (2 / ships afloat) squared) and
## the pick is made among them; 0 = off. refine_max_alive: the refine stage
## only runs while at most this many ships are afloat (M3 review: at 5-6 ships
## it added about 14% to plan() for 3-4 extra samples per leader).
## buy: "" (value-based shop) or "random" (balance runs: uniform random
## affordable cards, stopping with chance buy_stop after each buy; see
## _shop_random).
## Levels differ only in search size, the enemy model (enemy_tries, aim) and
## Easy's noise; every level shares the evaluation and shopping weights.
static func params_for(k: String) -> Dictionary:
	var p := {
		"kind": k, "samples": 6, "width": 40, "enemy_tries": 3, "noise": 0.0,
		"choice_samples": 4, "choice_cards": 6, "shop_noise": 0.0, "max_sims": 360,
		"min_samples": 3, "spend_weight": 0.25, "spend_other": 0.0, "position": 1.0,
		"self_weight": 1.0, "dmg_weight": 1.2, "threat": 1.0, "close": 0.3,
		"static_arcs": 1.0, "fire_pot": 0.0, "aim": 0.0, "low_ramp": 1.5,
		"pressure": 1.0, "lead_push": 1.0, "lead_keep": 0.5, "chase": 1.0,
		"buy_base": 3.0, "buy_per_card": 0.3, "cycle": 1, "cycle_share": 0.3,
		"multi_dmg": 1.0, "steal_weight": 0.35, "max_hand_market": 7,
		"refine": 0, "refine_samples": 0, "refine_max_alive": 4, "buy": "", "buy_stop": 0.25,
	}
	match k:
		"easy":
			p.merge({"samples": 2, "width": 10, "enemy_tries": 1, "noise": 2.0,
				"choice_samples": 1, "choice_cards": 4, "shop_noise": 2.5, "max_sims": 40, "max_hand_market": 5}, true)
		"hard":
			# M3 v0.28: was samples 12, width 90, max_sims 900 (10 x 90 in 2p,
			# 3 x 90 in 6p), which spread few samples over many plans, so the
			# pick was mostly the luckiest noisy score and Hard showed no clear
			# edge over Normal. Now a first pass (6 x 80 in 2p; 3 x 53 in 6p)
			# and 30 more samples on the 10 leaders (13 in 3p, 7 in 4p): 780
			# sims in 2p. M3 review: no refine with 5-6 ships afloat (it gave
			# only 3-4 extra samples there), so 6p is 3 x 53 = 159 sims (was
			# 189), for margin on the 3 s turn budget.
			p.merge({"samples": 6, "width": 80, "enemy_tries": 10, "noise": 0.0, "aim": 1.0,
				"choice_samples": 8, "choice_cards": 8, "max_sims": 480, "max_hand_market": 8,
				"refine": 10, "refine_samples": 30}, true)
	return p


func _init(p: Dictionary = {}, seed: int = 0) -> void:
	params = params_for("normal")
	params.merge(p, true)
	kind = str(params.get("kind", "normal"))
	rng.seed = seed
	_pot_pattern()   # build the shared table here, not on a worker thread


# ======================================================================= plan

func plan(m, i: int) -> Array:
	if i < 0 or i >= m.players.size() or not m.players[i].alive:
		return ["", "", ""]
	var base = m.clone_for(i, rng)
	var hand: Array = base.players[i].hand.duplicate()
	if m.phase != PLANNING:
		return _first_three(hand)
	_cache_cards(m)
	var ctx := _context(m, i)
	var cands := _candidates(_plan_hand(base, i, hand, ctx))
	# Stage 1: cheap solo prefilter.
	var solo := []
	var where := [{}, {}, {}]
	for k in range(cands.size()):
		solo.append(_solo_score(base, i, cands[k], ctx, true, where))
	if float(params["aim"]) > 0.0:
		for t in range(3):
			var tot := 0.0
			for cell in where[t]:
				tot += where[t][cell]
			for cell in where[t]:
				where[t][cell] = where[t][cell] / max(1.0, tot)
		ctx["aim_cells"] = where
	# Best first; equal scores in an rng order (see _rank), so the width cut
	# below never keeps a port plan and drops its starboard mirror by list order.
	var order := _rank(solo)
	var alive: int = m.alive_players().size()
	var samples: int = max(1, int(params["samples"]))
	var width: int = mini(int(params["width"]), cands.size())
	# Keep the total simulations under max_sims; a simulated turn costs about
	# in proportion to the ships afloat, so big tables get fewer. Cut the
	# samples first (down to min_samples), then the width.
	var max_sims: int = int(params["max_sims"])
	if alive > 2:
		max_sims = int(max_sims * 2.0 / alive)
	if width * samples > max_sims:
		var floor_s: int = mini(samples, int(params["min_samples"]))
		samples = clampi(max_sims / maxi(1, width), floor_s, samples)
		width = clampi(max_sims / samples, mini(4, width), width)
	var kept := []
	var kept_solo := []
	for k in range(width):
		kept.append(cands[order[k]])
		kept_solo.append(solo[order[k]])
	if kept.size() == 1:
		return kept[0]
	# Stage 2: simulate every kept plan against `samples` sampled enemy plans
	# (the same enemy plans for every candidate: common random numbers).
	var totals := []
	totals.resize(kept.size())
	totals.fill(0.0)
	var every: Array = range(kept.size())
	_simulate(m, base, i, ctx, kept, every, samples, totals, true)
	var scores := _plan_scores(kept, kept_solo, totals, samples, ctx)
	# Stage 3 (refine > 0): the top `refine` plans get `refine_samples` more
	# samples and the pick is made among them only. With one sample budget a
	# wider search mostly picks the luckiest noisy score (the max of more noisy
	# estimates); spending the extra samples on the leaders makes the final
	# comparison sharper instead.
	var refine: int = mini(int(params.get("refine", 0)), kept.size())
	var extra: int = int(params.get("refine_samples", 0))
	if alive > int(params.get("refine_max_alive", 6)):
		extra = 0
	elif alive > 2:
		# Every refine sample also re-samples each enemy's plan (enemy_tries
		# solo previews per enemy), so its cost grows with the table on top of
		# the simulations: scale by (2 / ships afloat) squared (6p: 1/9).
		extra = int(extra * pow(2.0 / alive, 2.0))
	if refine >= 2 and extra > 0:
		var top: Array = _rank(scores).slice(0, refine)
		_simulate(m, base, i, ctx, kept, top, extra, totals, false)
		var sub := []
		var sub_solo := []
		var sub_tot := []
		for k in top:
			sub.append(kept[k])
			sub_solo.append(kept_solo[k])
			sub_tot.append(totals[k])
		kept = sub
		scores = _plan_scores(sub, sub_solo, sub_tot, samples + extra, ctx)
	var noise: float = float(params["noise"])
	if noise > 0.0:
		for k in range(scores.size()):
			scores[k] += rng.randfn(0.0, noise)
	return kept[_pick_best(scores)]


## Add `n` samples of simulated outcomes for the plans kept[k], k in `idx`,
## to totals[k]. Each sample is one determinization (clone_for) with one
## sampled plan per enemy, shared by every plan scored in it. `first`: the
## first sample reuses `base`.
func _simulate(m, base, i: int, ctx: Dictionary, kept: Array, idx: Array, n: int,
		totals: Array, first: bool) -> void:
	for s in range(n):
		var c = base if (first and s == 0) else m.clone_for(i, rng)
		ctx["held"] = _held_values(c)
		var plans := []
		for p in c.players:
			if p.index == i or not p.alive:
				plans.append([])
			else:
				plans.append(_sample_enemy_plan(c, p.index, ctx))
		for k in idx:
			plans[i] = kept[k]
			var d = c.clone()
			var r: Dictionary = d.simulate_turn(plans)
			if r["error"] != "":
				totals[k] += -WIN
				continue
			totals[k] += _eval(d, i, r["hull_before"], ctx, int(r["catch_up"][i]))


## Final score per kept plan: mean simulated value, less the market cards
## spent, plus a small pull toward the solo favourite.
func _plan_scores(kept: Array, kept_solo: Array, totals: Array, n: int, ctx: Dictionary) -> Array:
	var out := []
	for k in range(kept.size()):
		out.append(totals[k] / maxi(1, n) - _spend_cost(kept[k], ctx) + 0.05 * float(kept_solo[k]))
	return out


## Scores closer than this are equal. Float sums taken in a different order
## (port arc cells before starboard ones, say) must not decide between
## mirror-image plans.
const TIE_EPS := 1e-6

## Indices of `scores`, best first. Equal scores (within TIE_EPS) come in an
## order drawn from this bot's rng, never in list order: candidates are built
## in hand order, where port cards come before their starboard mirrors, so a
## list-order tie-break made the bot favour port turns: about 63% port-first
## plans on mirror-symmetric positions, 50% now. (The v0.27 report's Come
## About Port 36% vs Starboard 19% on map1 is mostly the fixed auto-placed
## start, not this; see test_mirror_positions_no_port_bias.)
##
## One tie rule for _rank and _pick_best (M3 review): sort by the raw value
## (list index only to make the sort total), then shuffle every run of
## neighbours whose values are within TIE_EPS of the previous one, with this
## bot's rng (Fisher-Yates). Infinite values of the same sign are equal.
func _rank(scores: Array) -> Array:
	var idx: Array = range(scores.size())
	idx.sort_custom(func(a, b):
		var va: float = float(scores[a])
		var vb: float = float(scores[b])
		return va > vb or (va == vb and a < b))
	var start := 0
	while start < idx.size():
		var end := start + 1
		while end < idx.size() and _tied(float(scores[idx[end - 1]]), float(scores[idx[end]])):
			end += 1
		for k in range(end - 1, start, -1):   # shuffle idx[start..end-1]
			var r := rng.randi_range(start, k)
			var t = idx[k]
			idx[k] = idx[r]
			idx[r] = t
		start = end
	return idx


static func _tied(a: float, b: float) -> bool:
	return a == b or absf(a - b) <= TIE_EPS


## Index of the best score: the head of _rank (same tie rule).
func _pick_best(scores: Array) -> int:
	if scores.is_empty():
		return 0
	return _rank(scores)[0]


func _first_three(hand: Array) -> Array:
	var out := []
	for k in range(3):
		out.append(hand[k] if k < hand.size() else "")
	return out


## The cards plan() builds candidates from: every starter, plus the best
## max_hand_market distinct market cards by their best one-card solo preview
## (alone in any slot). Rules v0.26 hands only grow, and the candidate count
## grows with the cube of the hand.
func _plan_hand(base, i: int, hand: Array, ctx: Dictionary) -> Array:
	var keep := []
	var market := []
	var seen := {}
	for id in hand:
		if not _ci(id)["market"]:
			keep.append(id)
		elif not seen.has(id):
			seen[id] = true
			market.append(id)
	var cap: int = int(params["max_hand_market"])
	if market.size() <= cap:
		return hand
	var scored := []
	for k in range(market.size()):
		var best := -INF
		for slot in range(3):
			var p := ["", "", ""]
			p[slot] = market[k]
			best = maxf(best, _solo_score(base, i, p, ctx, true))
		scored.append(best)
	var order := _rank(scored)   # ties in rng order, not hand order
	for k in range(cap):
		var id: String = market[order[k]]
		for x in hand:
			if x == id:
				keep.append(x)
	return keep


## Every distinct ordered plan: each slot is a drift or a hand card, each hand
## card used at most once; plans equal by card id are listed once.
func _candidates(hand: Array) -> Array:
	var out := []
	var seen := {}
	var opts: Array = [""] + hand
	for a in range(opts.size()):
		for b in range(opts.size()):
			if b != 0 and b == a:
				continue
			for c in range(opts.size()):
				if c != 0 and (c == a or c == b):
					continue
				var p := [opts[a], opts[b], opts[c]]
				var key := "%s|%s|%s" % p
				if seen.has(key):
					continue
				seen[key] = true
				out.append(p)
	return out


# ============================================================ card knowledge

func _cache_cards(m) -> void:
	if not _info.is_empty():
		return
	for id in m.db.cards:
		var c: Dictionary = m.db.get_card(id)
		var a: Dictionary = c.get("action", {})
		var t := str(a.get("type", "none"))
		_info[id] = {
			"market": m.db.is_market_card(id),
			"cost": int(c.get("cost", 0)), "coin": int(c.get("coin", 0)),
			"type": t, "attack": t in ["fire", "board", "ram"],
			"damage": int(a.get("damage", 0)), "sides": a.get("sides", []),
			"maneuver": str(c.get("maneuver", "")),
		}


func _ci(id: String) -> Dictionary:
	return _info.get(id, {"market": false, "cost": 0, "coin": 0, "type": "none",
		"attack": false, "damage": 0, "sides": [], "maneuver": ""})


## Public facts for one plan() call: how armed every player is (own hand
## exact, others from public holdings; rules v0.26: every owned card is in
## hand, so an attack card held is an attack card available this turn), trade
## buoys. att[j] = 1 - 0.6^(attack cards j may hold): 0 unarmed, 0.4 with
## one, about 0.8 with three.
func _context(m, i: int) -> Dictionary:
	var hold: Array = m.public_holdings(i)
	var att := []
	for h in hold:
		var a := 0
		for id in h["hidden"]:
			if _ci(id)["attack"]:
				a += int(h["hidden"][id])
		att.append(1.0 - pow(0.6, float(a)))
	var ctx := {"me": i, "att": att, "n": m.players.size(),
		"trade": m.board.buoys("trade"), "board": m.board,
		# Optional turn limit: after this turn the most hull wins.
		"last": bool(m.use_turn_limit) and int(m.turn) >= TURN_LIMIT}
	_aggression(m, i, ctx)
	return ctx


## Turn pressure and the hull race (public hulls only). Sets ctx "dmg_w"
## (weight per enemy hull point dealt) and "self_w" (per own hull point lost).
##  - pressure: damage weight grows with the turn number (from turn 4).
##  - No turn limit, ahead on hull: push to finish (lead_push).
##  - Turn limit on: ahead keeps the lead (lead_keep), behind chases (chase),
##    both growing as turn 15 nears.
func _aggression(m, i: int, ctx: Dictionary) -> void:
	var turn: int = int(m.turn)
	var my_hull: int = int(m.players[i].hull)
	var best_enemy := 0
	for p in m.players:
		if p.index != i and p.alive:
			best_enemy = maxi(best_enemy, int(p.hull))
	var lead: int = my_hull - best_enemy
	var dmg_w: float = float(params["dmg_weight"])
	var self_w: float = float(params["self_weight"])
	dmg_w *= 1.0 + float(params["pressure"]) * clampf((turn - 3) / 10.0, 0.0, 2.0)
	if bool(m.use_turn_limit):
		var near := clampf((turn - 5) / 9.0, 0.0, 1.0)
		if lead > 0:
			self_w *= 1.0 + float(params["lead_keep"]) * near
		elif lead < 0:
			dmg_w *= 1.0 + float(params["chase"]) * near
			self_w *= 1.0 - 0.3 * minf(1.0, float(params["chase"])) * near
	elif lead > 0:
		var l := minf(FULL_LEAD, float(lead)) / FULL_LEAD
		dmg_w *= 1.0 + float(params["lead_push"]) * l
		self_w *= 1.0 - 0.3 * minf(1.0, float(params["lead_push"])) * l
	ctx["dmg_w"] = dmg_w
	ctx["self_w"] = self_w
	# Relative boldness: scales the position terms (my arcs vs their threat)
	# and the reluctance to spend market cards.
	ctx["bold"] = dmg_w / maxf(0.01, float(params["dmg_weight"]))
	ctx["wary"] = self_w / maxf(0.01, float(params["self_weight"]))


# ================================================================ evaluation

## Value lost by playing market cards (one use each: they leave the hand for
## the market discard when played, while a held card stays available every
## turn): spend_weight per coin of cost.
func _spend_cost(p: Array, ctx: Dictionary) -> float:
	var s := 0.0
	if ctx.get("last", false):
		return 0.0
	for id in p:
		if id != "":
			var ci := _ci(id)
			if ci["market"]:
				s += float(ci["cost"]) * float(params["spend_weight"] if ci["attack"] else params["spend_other"])
	return s / float(ctx.get("bold", 1.0))


## Score of the state after a simulated turn, from player i's point of view.
## catch_up: the catch-up coin in me.coin (simulate_turn()'s "catch_up"[i]);
## -1 when there is no simulate_turn() result (Change Orders rollouts, which
## finish a turn already under way): then it is read from the hull.
func _eval(d, i: int, hull_before: Array, ctx: Dictionary, catch_up: int = -1) -> float:
	var me = d.players[i]
	if d.is_over():
		var ws: Array = d.winners()
		if i in ws:
			return WIN if ws.size() == 1 else WIN * 0.3
		return -WIN
	if not me.alive:
		return -WIN
	var hulls := []
	for p in d.players:
		hulls.append(p.hull if p.alive else 0)
	if ctx.get("last", false):
		var best_enemy := 0
		for p in d.players:
			if p.index != i and p.alive:
				best_enemy = maxi(best_enemy, hulls[p.index])
		var margin: int = hulls[i] - best_enemy
		return float(margin) + (WIN * 0.5 if margin > 0 else (WIN * 0.1 if margin == 0 else -WIN * 0.5))
	var s := 0.0
	var lost: int = int(hull_before[i]) - int(hulls[i])
	var my_hull: int = hulls[i]
	# Hull matters more when low (same ramp as at 12 hull: +1.5 at 0 hull).
	s -= float(lost) * (float(ctx.get("self_w", params["self_weight"]))
		+ max(0.0, LOW_HULL - my_hull) * float(params["low_ramp"]) / LOW_HULL)
	var dmg_w: float = float(ctx.get("dmg_w", params["dmg_weight"])) * (1.0 if ctx["n"] <= 2 else float(params["multi_dmg"]))
	for p in d.players:
		if p.index == i:
			continue
		if not p.alive:
			if int(hull_before[p.index]) > 0:
				s += 30.0
			continue
		var dl: int = int(hull_before[p.index]) - int(hulls[p.index])
		s += float(dl) * dmg_w * (1.0 + max(0.0, LOW_HULL - int(hulls[p.index])) * 0.9 / LOW_HULL)
	# Coin: what was earned (cards + trade buoys), not the catch-up bonus.
	if catch_up < 0:
		catch_up = 1 if me.hull <= CATCH_UP_HULL else 0
	var coin: int = me.coin - catch_up
	s += 0.35 * coin
	# Boarding Party steals: market cards that changed hands this turn (my
	# gain counts fully, an enemy's gain is shared among the enemies).
	var held: Array = ctx.get("held", [])
	if not held.is_empty():
		var now := _held_values(d)
		var sw: float = float(params["steal_weight"])
		for p in d.players:
			if p.index >= held.size() or not p.alive:
				continue
			var dv: float = float(now[p.index]) - float(held[p.index])
			if dv == 0.0:
				continue
			s += sw * dv if p.index == i else -sw * dv / maxf(1.0, float(ctx["n"]) - 1.0)
	s += float(params["position"]) * _position(d, i, ctx)
	return s


## Total cost of the market cards every player owns (hand + command mat), so
## during a turn only Boarding Party steals change it.
func _held_values(c) -> Array:
	var out := []
	for p in c.players:
		var v := 0
		for arr in [p.hand, p.played]:
			for id in arr:
				v += int(_ci(id)["cost"])
		out.append(v)
	return out


## Position after the turn: enemies in my arcs vs me in theirs, distance,
## board edge / island ahead, trade buoys.
func _position(d, i: int, ctx: Dictionary) -> float:
	var me = d.players[i]
	var P: Vector2i = me.pos
	var F: int = me.facing
	var board = ctx["board"]
	var my_att: float = ctx["att"][i]
	var s := 0.0
	var my_arcs: Array = Hex.arc_cells(P, F, "port") + Hex.arc_cells(P, F, "starboard")
	var static_w: float = float(params["static_arcs"])
	var pot_w: float = float(params["fire_pot"])
	var nearest := 99
	for e in d.players:
		if e.index == i or not e.alive:
			continue
		var dist := Hex.distance(P, e.pos)
		nearest = mini(nearest, dist)
		var their_att: float = float(ctx["att"][e.index])
		if static_w > 0.0:
			if e.pos in my_arcs:
				s += static_w * 1.2 * (0.3 + my_att) * float(ctx.get("bold", 1.0))
			if dist <= 2:
				var their: Array = Hex.arc_cells(e.pos, e.facing, "port") + Hex.arc_cells(e.pos, e.facing, "starboard")
				if P in their:
					s -= static_w * float(params["threat"]) * (0.3 + their_att) * float(ctx.get("wary", 1.0))
		if pot_w > 0.0 and dist <= 5:
			# Next turn's first tick: can I bring a broadside on them / they on me?
			s += pot_w * _potential(P, F, e.pos) * _presence(my_att)
			s -= pot_w * float(params["threat"]) * _potential(e.pos, e.facing, P) * _presence(their_att)
	if nearest < 99:
		# Close in when armed, keep some room otherwise.
		var want := 2.5 if my_att > 0.1 else 4.0
		s -= float(params["close"]) * abs(float(nearest) - want)
	# Edge and islands ahead.
	var ahead := P + Hex.dir(F)
	var ahead2 := P + Hex.dir(F) * 2
	if not board.is_valid(ahead) or board.is_island(ahead):
		s -= 0.8
	elif not board.is_valid(ahead2) or board.is_island(ahead2):
		s -= 0.35
	if Hex.distance(P) >= 6:
		s -= 0.3
	if not ctx["trade"].is_empty():
		var dt := 99
		for b in ctx["trade"]:
			dt = mini(dt, Hex.distance(P, b))
		s -= 0.04 * max(0, dt - 1)
	return s


## Chance of an attack being available: att (see _context) already is that,
## since rules v0.26 every owned card is always in hand.
static func _presence(frac: float) -> float:
	return clampf(frac, 0.0, 1.0)


## Share of simple one-card maneuvers (S1, S2, GP, GS, HP, HS, Hold, ignoring
## terrain) after which a ship at P facing F has target in a broadside arc.
func _potential(P: Vector2i, F: int, target: Vector2i) -> float:
	var local := Hex.rotate_cw(target - P, 6 - F)
	return float(_pot_pattern().get(local, 0.0))


static var _pattern: Dictionary = {}

static func _pot_pattern() -> Dictionary:
	if not _pattern.is_empty():
		return _pattern
	var pat := {}
	var codes := {"S1": "F", "S2": "FF", "GP": "FL", "GS": "FR", "HP": "LF", "HS": "RF", "HOLD": ""}
	for code in codes:
		var pos := Vector2i.ZERO
		var f := 0
		for ch in str(codes[code]):
			match ch:
				"F": pos += Hex.dir(f)
				"B": pos -= Hex.dir(f)
				"L": f = posmod(f - 1, 6)
				"R": f = posmod(f + 1, 6)
		var cells := {}
		for side in ["port", "starboard"]:
			for c in Hex.arc_cells(pos, f, side):
				cells[c] = true
		for c in cells:
			pat[c] = float(pat.get(c, 0.0)) + 1.0 / codes.size()
	_pattern = pat
	return _pattern


## Cheap solo score of player j's plan from c.preview_plan (others ignored and
## assumed to stay put): hazards, shots at ships' current hexes, coin, end
## position. `own`: also count the cost of spent market cards.
func _solo_score(c, j: int, p: Array, ctx: Dictionary, own: bool, collect = null) -> float:
	var pv: Array = c.preview_plan(j, p)
	if pv.is_empty():
		return -100.0
	var s := 0.0
	var others := []
	# With "aim", an enemy's shots are scored against where the bot may be
	# each tick (its own candidate plans), not where it is now.
	var aim: Array = ctx.get("aim_cells", []) if not own else []
	var me: int = int(ctx["me"])
	for q in c.players:
		if q.index != j and q.alive and (aim.is_empty() or q.index != me):
			others.append(q.pos)
	for e in pv:
		if collect != null:
			var tk: int = int(e["tick"])
			var cell: Vector2i = e["end_pos"]
			collect[tk][cell] = float(collect[tk].get(cell, 0.0)) + 1.0
		if not aim.is_empty() and e["card"] != "" and not e["fire_sides"].is_empty():
			var cov := 0.0
			var cells: Dictionary = aim[int(e["tick"])]
			for x in e["arcs"]["port"] + e["arcs"]["starboard"]:
				cov += float(cells.get(x, 0.0))
			s += float(params["aim"]) * 0.6 * float(_ci(e["card"])["damage"]) * minf(1.0, cov)
		s -= 1.5 * float(e["damage"])
		var card: String = e["card"]
		if card != "":
			var ci := _ci(card)
			s += 0.3 * float(ci["coin"])
			if not e["fire_sides"].is_empty():
				var arcs: Dictionary = e["arcs"]
				for q in others:
					if q in arcs["port"] or q in arcs["starboard"]:
						s += 0.6 * float(ci["damage"])
			if not e["board_cells"].is_empty():
				for q in others:
					if q in e["board_cells"]:
						s += 0.6 * float(ci["damage"])
	var last: Dictionary = pv[pv.size() - 1]
	var P: Vector2i = last["end_pos"]
	var F: int = last["facing_after"]
	var board = ctx["board"]
	var ahead := P + Hex.dir(F)
	if not board.is_valid(ahead) or board.is_island(ahead):
		s -= 0.8
	var near := 99
	for q in others:
		near = mini(near, Hex.distance(P, q))
	if near < 99:
		s -= 0.1 * abs(float(near) - 3.0)
	if own:
		s -= _spend_cost(p, ctx)
	return s


## One plausible plan for enemy j on determinized clone c: the best of
## enemy_tries random plans from its hand by the solo score. Rules v0.27: in
## the clone that hand is exactly its public holdings (only the order and the
## face-down plan are unknown), so no card is guessed.
func _sample_enemy_plan(c, j: int, ctx: Dictionary) -> Array:
	var hand: Array = c.players[j].hand
	var tries: int = maxi(1, int(params["enemy_tries"]))
	var best: Array = []
	var best_s := -INF
	for _t in range(tries):
		var h: Array = hand.duplicate()
		var p := []
		for _k in range(3):
			if h.is_empty() or rng.randi_range(0, 9) == 0:
				p.append("")
				continue
			var r := rng.randi_range(0, h.size() - 1)
			p.append(h[r])
			h.remove_at(r)
		if tries == 1:
			return p
		var s := _solo_score(c, j, p, ctx, false)
		if s > best_s:
			best_s = s
			best = p
	return best


# ================================================================== shopping

## Base value of a market card in "hull points" (before hand needs).
## Keys are card names without the side ("raking_pass_port" -> "raking_pass").
## Rules v0.26: a market card is used once (played -> market discard) and is
## always in hand until then, so the value is that of one well-timed use.
const CARD_VALUE := {
	# Rules v0.28: Heavy Broadside 3 damage each side, cost 4 (was 4, cost 3,
	# valued 8.0). At 3 it lands about where Crossing the T and Heavy Gun do
	# per play (v0.27 report: 1.92 per play at 4 damage, x3/4 = 1.44), with no
	# coin and a Hold maneuver.
	"heavy_broadside": 6.5, "crossing_the_t": 7.5, "raking_pass": 5.5, "chain_shot": 3.5,
	"boarding_party": 3.0, "ramming_speed": 4.5,
	# Rules v0.28: Hard to Port / Starboard earn 1 coin (were 0). The table is
	# the maneuver's worth; _card_value adds 0.4 per coin, so they now count
	# 1.9 (was 1.5), level with Sweeping Turn (same cost, also 1 coin).
	"hard_to_port": 1.5, "hard_to_starboard": 1.5, "slingshot": 2.0, "head_of_steam": 2.0, "evasive_zigzag": 3.0,
	"wheel_over": 2.0, "sweeping_turn": 1.5,
	"lay_mines": 3.0, "smoke_screen": 3.5, "change_orders": 2.0, "feint": 2.5,
	# v0.24 Gunnery cards.
	"opening_salvo": 5.0,    # hard turn, one side 2, cost 2, coin 1
	"running_fire": 3.5,     # S2, both sides 1, cost 2
	"stand_and_fire": 5.5,   # Hold, one side 3, cost 2, coin 1
	"heavy_gun": 6.0,        # gentle turn, one side 3, cost 3, coin 1
	"grapeshot": 3.0,        # spin 120, both sides 1, cost 2
}


## CARD_VALUE key for a card id: the name, without a trailing _port /
## _starboard when that is how the table lists it (Hard to Port keeps its).
static func _value_key(id: String) -> String:
	var name := id.split("__")[0]
	if CARD_VALUE.has(name):
		return name
	for side in ["_port", "_starboard"]:
		if name.ends_with(side):
			return name.trim_suffix(side)
	return name


## Value of adding card id to `held` ({id: count}, the bot's own holdings).
## Every held card is always available (rules v0.26), so there are no draw
## odds: attack cards lose value with the number of attacks already held (only
## 3 cards are played a turn, and each is used once). Boarding Party is worth
## more the more market cards the enemies hold (public holdings), since its
## steal takes a random one of them.
func _card_value(m, i: int, id: String, held: Dictionary) -> float:
	var v: float = float(CARD_VALUE.get(_value_key(id), 1.5))
	var ci := _ci(id)
	if ci["attack"]:
		var att := 0
		for k in held:
			if _ci(k)["attack"]:
				att += int(held[k])
		v *= 1.4 if att == 0 else (1.15 if att <= 2 else (1.0 if att <= 4 else 0.75))
	if ci["type"] == "board":
		v += _steal_bonus(m, i)
	v += 0.4 * float(ci["coin"])
	return v


## Boarding Party: expected extra value of its steal, from the market cards
## the living enemies hold (public holdings, exact).
func _steal_bonus(m, i: int) -> float:
	var hold: Array = m.public_holdings(i)
	var n := 0
	var cost := 0
	for h in hold:
		if int(h["player"]) == i or not h["alive"]:
			continue
		for id in h["hidden"]:
			if _ci(id)["market"]:
				n += int(h["hidden"][id])
				cost += int(h["hidden"][id]) * int(_ci(id)["cost"])
	if n == 0:
		return -1.0   # nothing to steal: 1 damage at boarding range only
	# Average card cost times the steal weight both ways (I gain, they lose),
	# less when there are only one or two cards to take.
	var avg: float = float(cost) / n
	return minf(3.0, 2.0 * float(params["steal_weight"]) * avg) * minf(1.0, n / 2.0)


func shop(m, i: int) -> void:
	if m.current_shopper() != i:
		return
	_cache_cards(m)
	if str(params.get("buy", "")) == "random":
		_shop_random(m, i)
		return
	var me = m.players[i]
	if bool(m.use_turn_limit) and int(m.turn) >= TURN_LIMIT:
		return   # the game ends after this turn: a bought card is never played
	var held: Dictionary = m.public_holdings(i)[i]["known_cards"].duplicate()
	var cycles := 0
	for _guard in range(8):
		var threshold := _buy_threshold(m, held)
		var coin: int = me.coin
		var row: Array = m.market_row
		var vals := []
		for r in range(row.size()):
			var v := _card_value(m, i, row[r], held) - threshold
			if float(params["shop_noise"]) > 0.0:
				v += rng.randfn(0.0, float(params["shop_noise"]))
			vals.append(v)
		# Best affordable subset of the current row; buy its best card.
		var best_sum := 0.0
		var best_pick := -1
		for mask in range(1, 1 << row.size()):
			var cost := 0
			var sum := 0.0
			var top := -1
			for r in range(row.size()):
				if mask & (1 << r):
					cost += int(_ci(row[r])["cost"])
					sum += vals[r]
					if top < 0 or vals[r] > vals[top]:
						top = r
			if cost <= coin and sum > best_sum:
				best_sum = sum
				best_pick = top
		if best_pick < 0 and cycles < int(params["cycle"]) * 2:
			best_pick = _cycle_pick(m, i, row, coin, held, threshold)
			cycles += 1
		if best_pick < 0 or m.buy_error(i, best_pick) != "":
			return
		var id: String = row[best_pick]
		if m.buy(i, best_pick) != "":
			return
		held[id] = int(held.get(id, 0)) + 1


## Unbiased buying for balance runs (params "buy" = "random", sim option
## bots=normal@buy=random): buy a uniformly random affordable row card, then
## stop with chance buy_stop (default 0.25) after each buy; keep going while
## anything is affordable. Uses only this bot's rng, so it stays deterministic.
## The turn-limit rule above (never buy in the last turn) does not apply: this
## mode is a measuring tool, not a player.
func _shop_random(m, i: int) -> void:
	var stop: float = float(params.get("buy_stop", 0.25))
	for _guard in range(32):
		var coin: int = m.players[i].coin
		var affordable := []
		for r in range(m.market_row.size()):
			if int(_ci(m.market_row[r])["cost"]) <= coin and m.buy_error(i, r) == "":
				affordable.append(r)
		if affordable.is_empty():
			return
		if m.buy(i, affordable[rng.randi_range(0, affordable.size() - 1)]) != "":
			return
		if rng.randf() < stop:
			return


## Value a card must beat to be bought: buy_base, plus buy_per_card for every
## market card already held (rules v0.26: a held card never crowds the hand,
## but only 3 cards are played a turn, so each extra card is used later or
## not at all), plus 2 on the turn before a turn limit ends the game.
func _buy_threshold(m, held: Dictionary) -> float:
	var market := 0
	for id in held:
		if _ci(id)["market"]:
			market += int(held[id])
	var t: float = float(params["buy_base"]) + float(params["buy_per_card"]) * market
	if bool(m.use_turn_limit) and int(m.turn) == TURN_LIMIT - 1:
		t += 2.0
	return t


## Row index of the cheapest affordable card to buy just to turn the row over,
## or -1. Rules v0.25: a bought-out slot refills at clean-up anyway, but a
## full row of cards nobody wants is never swept, so with disciplined buying
## the row can clog for good. Unspent coin is lost, and a weak card held costs
## nothing (rules v0.26: no deck to dilute), so turning one card over is
## worth it when at least cycle_share of the market deck (public multiset,
## order unknown) would be worth buying.
func _cycle_pick(m, i: int, row: Array, coin: int, held: Dictionary, threshold: float) -> int:
	var pool: Array = m.market_deck
	if pool.is_empty() or row.size() < Match.MARKET_ROW_SIZE:
		return -1
	var good := 0
	for id in pool:
		if _card_value(m, i, id, held) > threshold:
			good += 1
	if float(good) / pool.size() < float(params["cycle_share"]):
		return -1
	var pick := -1
	for r in range(row.size()):
		var c: int = int(_ci(row[r])["cost"])
		if c > coin:
			continue
		if pick < 0 or c < int(_ci(row[pick])["cost"]) or (c == int(_ci(row[pick])["cost"])
				and _card_value(m, i, row[r], held) > _card_value(m, i, row[pick], held)):
			pick = r
	return pick


# =================================================================== choices

func answer(m, choice: Dictionary) -> Dictionary:
	if choice.is_empty() or not choice.has("player"):
		return {}
	var i: int = int(choice["player"])
	_cache_cards(m)
	match str(choice.get("kind", "")):
		"replan":
			return _answer_replan(m, i, choice)
	return {}   # rules v0.27: Change Orders (replan) is the only choice


## Options: decline, or any (later slot, free card). With many free cards only
## the best choice_cards distinct cards by a one-card preview take part (see
## _replan_cards), like _plan_hand does for plan().
func _answer_replan(m, i: int, ch: Dictionary) -> Dictionary:
	var opts := [{}]
	var seen := {}
	var cards: Array = _replan_cards(m, i, ch)
	for s in ch.get("slots", []):
		for id in cards:
			var key := "%d|%s" % [int(s), id]
			if seen.has(key):
				continue
			seen[key] = true
			opts.append({"slot": int(s), "card": id})
	if opts.size() == 1:
		return {}
	return opts[_best_option(m, i, opts)]


## The free cards worth rolling out for a Change Orders answer: all of them
## when there are at most choice_cards distinct ones, else the best
## choice_cards by a solo preview of the own plan with that card in its best
## later slot (ties in rng order). Bounds answer() as hands grow: each option
## costs choice_samples turn rollouts.
func _replan_cards(m, i: int, ch: Dictionary) -> Array:
	var distinct := []
	for id in ch.get("cards", []):
		if not id in distinct:
			distinct.append(id)
	var cap: int = int(params.get("choice_cards", 6))
	if cap <= 0 or distinct.size() <= cap:
		return distinct
	var ctx := _context(m, i)
	var own: Array = m.players[i].plan.duplicate()   # own plan: not hidden from me
	var scored := []
	for id in distinct:
		var best := -INF
		for s in ch.get("slots", []):
			var p: Array = own.duplicate()
			p[int(s)] = id
			best = maxf(best, _solo_score(m, i, p, ctx, true))
		scored.append(best)
	var order := _rank(scored)
	var out := []
	for k in range(cap):
		out.append(distinct[order[k]])
	return out


## Roll every option out on determinized clones (same clone per option within
## a sample), the rest of the turn with all later choices declined; returns
## the index of the best option. Option 0 is the decline / no-change answer.
func _best_option(m, i: int, opts: Array) -> int:
	var ctx := _context(m, i)
	var hull_before := []
	for p in m.players:
		hull_before.append(p.hull)
	# A rollout costs about in proportion to the ships afloat (like max_sims
	# in plan()): scale by 2 / ships afloat.
	var samples: int = maxi(1, int(params["choice_samples"]))
	var alive: int = m.alive_players().size()
	if alive > 2:
		samples = maxi(1, int(samples * 2.0 / alive))
	var totals := []
	totals.resize(opts.size())
	totals.fill(0.0)
	for _s in range(samples):
		var base = m.clone_for(i, rng)
		ctx["held"] = _held_values(base)
		for k in range(opts.size()):
			var d = base.clone()
			if d.answer_choice(i, opts[k]) != "":
				totals[k] += -WIN
				continue
			_finish_turn(d)
			totals[k] += _eval(d, i, hull_before, ctx)
	for k in range(opts.size()):
		var sc: float = totals[k] / samples
		if float(params["noise"]) > 0.0:
			sc += rng.randfn(0.0, float(params["noise"]))
		totals[k] = sc
	# Declining wins unless an option beats it; equal options (a port and a
	# starboard card, say) are split by rng, not by list order.
	var k := _pick_best(totals)
	return k if totals[k] > totals[0] + 0.0001 else 0


## Resolve the rest of the turn on a scratch clone, declining every open choice.
func _finish_turn(d) -> void:
	for _guard in range(8):
		if d.is_over() or not d.is_choosing():
			return
		for c in d.pending_choices():
			d.answer_choice(int(c["player"]), {})
		d.resolve_turn()


# ================================================================= placement

func place(m, i: int) -> Array:
	var cells: Array = m.placement_cells(i)
	if cells.is_empty():
		return []
	var board = m.board
	var opts := []
	var scores := []
	for cell in cells:
		for f in range(6):
			var s := 0.0
			var a1: Vector2i = cell + Hex.dir(f)
			var a2: Vector2i = cell + Hex.dir(f) * 2
			var a3: Vector2i = cell + Hex.dir(f) * 3
			for a in [a1, a2, a3]:
				if not board.is_valid(a):
					s -= 6.0
				elif board.is_island(a):
					s -= 3.0
				elif board.is_reef(a):
					s -= 1.0
			s -= 0.8 * float(Hex.distance(a3))       # head for the centre
			s -= 0.3 * float(Hex.distance(cell))     # start a bit inward
			if float(params["noise"]) > 0.0:
				s += rng.randfn(0.0, float(params["noise"]) * 0.5)
			opts.append([cell, f])
			scores.append(s)
	# A cell on the line to the centre can face two ways equally well (one
	# turned to port, one to starboard): split such ties by rng.
	return opts[_pick_best(scores)]
