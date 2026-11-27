extends RefCounted
## Baseline bot: plays 3 random cards and buys random affordable cards.
## It exists so simulations and tests can run whole games. The ai-opponent
## agent replaces it with a real bot (see docs/ROADMAP.md, milestone M3).
## Use via: const RandomBot = preload("res://scripts/ai/random_bot.gd")


static func plan(m, player_index: int, rng: RandomNumberGenerator) -> Array:
	var p = m.players[player_index]
	var hand: Array = p.hand.duplicate()
	var out := []
	for _t in range(3):
		if hand.is_empty():
			out.append("")
			continue
		var i := rng.randi_range(0, hand.size() - 1)
		out.append(hand[i])
		hand.remove_at(i)
	return out


static func shop(m, player_index: int, rng: RandomNumberGenerator) -> void:
	var p = m.players[player_index]
	for _attempt in range(6):
		var affordable := []
		for i in range(m.market_row.size()):
			if int(m.db.get_card(m.market_row[i])["cost"]) <= p.coin:
				affordable.append(i)
		if affordable.is_empty():
			break
		var pick: int = affordable[rng.randi_range(0, affordable.size() - 1)]
		if m.buy(player_index, pick) != "":
			break
	m.finish_shopping(player_index)


## A random legal answer to a pending choice `c` (an entry of
## m.pending_choices()). Declines about one time in four. Uses only `rng`.
## Reads only the choice itself (its own hand cards and slots), never hidden
## enemy state. Callers should check answer_choice()'s return value and fall
## back to {} on error.
static func answer(_m, c: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	if rng.randi_range(0, 3) == 0:
		return {}
	match str(c.get("kind", "")):
		"spy":
			var swaps: Array = c.get("swap_slots", [])
			var swap := []
			if not swaps.is_empty() and rng.randi_range(0, 1) == 0:
				swap = swaps[rng.randi_range(0, swaps.size() - 1)]
			if str(c.get("stage", "look")) == "look":
				var targets: Array = c.get("targets", [])
				if targets.is_empty():
					return {}
				var out := {"look": targets[rng.randi_range(0, targets.size() - 1)]}
				if not swap.is_empty():
					out["swap"] = swap
				return out
			# Already looked: a swap or decline completes the choice.
			return {"swap": swap} if not swap.is_empty() else {}
		"replan":
			var slots: Array = c.get("slots", [])
			var cards: Array = c.get("cards", [])
			if slots.is_empty() or cards.is_empty():
				return {}
			return {"slot": slots[rng.randi_range(0, slots.size() - 1)],
				"card": cards[rng.randi_range(0, cards.size() - 1)]}
		"scrap":
			var cards: Array = c.get("cards", [])
			if cards.is_empty():
				return {}
			return {"card": cards[rng.randi_range(0, cards.size() - 1)]}
	return {}
