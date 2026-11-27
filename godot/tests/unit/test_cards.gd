extends "res://tests/test_case.gd"

const CardDB = preload("res://scripts/core/card_db.gd")
const KNOWN_ACTIONS := ["none", "fire", "board", "ram", "mine", "repair", "brace", "evade",
	"head_of_steam", "slingshot", "spy", "replan", "scrap"]


func test_deck_sizes() -> bool:
	var db = CardDB.load_default()
	check_eq(db.starter_deck().size(), 10, "starter deck size")
	check_eq(db.market_deck().size(), 45, "market deck size")
	return true


func test_starter_is_maneuvers_only() -> bool:
	var db = CardDB.load_default()
	for id in db.starter_ids:
		check_eq(db.get_card(id)["action"]["type"], "none", "starter %s has no action" % id)
	return true


func test_every_card_is_valid() -> bool:
	var db = CardDB.load_default()
	for id in db.cards:
		var c: Dictionary = db.cards[id]
		check(db.maneuvers.has(c["maneuver"]), "%s maneuver %s exists" % [id, c["maneuver"]])
		check(c["action"]["type"] in KNOWN_ACTIONS, "%s action type %s is known" % [id, c["action"]["type"]])
		check(c["coin"] >= 0 and c["coin"] <= 3, "%s coin in range" % id)
		if c["kind"] == "market":
			check(c.has("cost") and c["cost"] >= 1, "%s has a cost" % id)
			check(FileAccess.file_exists(c["image"]), "%s image exists" % id)
	return true


func test_attack_coin_rule() -> bool:
	# v0.18: attacks earn 1 coin; cards that fire both sides earn 0.
	var db = CardDB.load_default()
	for id in db.market_ids:
		var a: Dictionary = db.get_card(id)["action"]
		if a["type"] == "fire" and a["sides"].size() == 2:
			check_eq(db.get_card(id)["coin"], 0, "%s fires both sides so earns 0" % id)
		elif a["type"] in ["fire", "board", "ram", "mine"]:
			check_eq(db.get_card(id)["coin"], 1, "%s is an attack so earns 1" % id)
	return true
