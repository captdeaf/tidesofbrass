extends RefCounted
## RandomBot behind the bot object API of bots.gd (kind "random"), with its
## own seeded RandomNumberGenerator. Kept for tests and as a baseline.

const RandomBot = preload("res://scripts/ai/random_bot.gd")

var kind := "random"
var rng := RandomNumberGenerator.new()


func _init(seed: int = 0) -> void:
	rng.seed = seed


func plan(m, i: int) -> Array:
	return RandomBot.plan(m, i, rng)


func shop(m, i: int) -> void:
	# RandomBot.shop() without its finish_shopping().
	var p = m.players[i]
	for _attempt in range(6):
		var affordable := []
		for r in range(m.market_row.size()):
			if int(m.db.get_card(m.market_row[r])["cost"]) <= p.coin:
				affordable.append(r)
		if affordable.is_empty():
			break
		var pick: int = affordable[rng.randi_range(0, affordable.size() - 1)]
		if m.buy(i, pick) != "":
			break


func answer(m, choice: Dictionary) -> Dictionary:
	if choice.is_empty():
		return {}
	return RandomBot.answer(m, choice, rng)


func place(m, i: int) -> Array:
	var cells: Array = m.placement_cells(i)
	if cells.is_empty():
		return []
	return [cells[rng.randi_range(0, cells.size() - 1)], rng.randi_range(0, 5)]
