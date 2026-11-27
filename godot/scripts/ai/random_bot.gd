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
