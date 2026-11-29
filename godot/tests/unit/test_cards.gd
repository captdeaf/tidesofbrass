extends "res://tests/test_case.gd"

const CardDB = preload("res://scripts/core/card_db.gd")
const KNOWN_ACTIONS := ["none", "fire", "board", "ram", "mine", "brace", "evade",
	"head_of_steam", "slingshot", "replan"]  # rules v0.27: no spy / scrap


func test_deck_sizes() -> bool:
	var db = CardDB.load_default()
	check_eq(db.starter_hand().size(), 6, "starter hand size (rules v0.26)")
	check_eq(db.market_deck().size(), 48, "market deck size (rules v0.27)")
	return true


## Rules v0.27 cut Refit, Intercepted Signals and Full Steam.
func test_cut_cards_are_gone() -> bool:
	var db = CardDB.load_default()
	for id in ["refit__hp", "refit__hs", "intercepted_signals__hp", "intercepted_signals__hs", "full_steam__s3"]:
		check(not db.has_card(id), "%s is cut" % id)
	for id in db.cards:
		var t: String = db.get_card(id)["action"]["type"]
		check(not (t in ["spy", "scrap"]), "%s has no spy / scrap action" % id)
	return true


## Rules v0.26: the starter hand has no duplicates and is these 6 cards.
func test_starter_hand_is_six_distinct_cards() -> bool:
	var db = CardDB.load_default()
	var hand: Array = db.starter_hand()
	var names := []
	var coin := 0
	for id in hand:
		check_eq(hand.count(id), 1, "%s appears once" % id)
		names.append(db.get_card(id)["name"])
		coin += int(db.get_card(id)["coin"])
	names.sort()
	check_eq(names, ["Bear to Port", "Bear to Starboard", "Come About Port", "Come About Starboard",
		"Full Ahead", "Heave To"], "the 6 starters")
	check_eq(coin, 7, "starter coin total")
	return true


## Boarding Party reads the v0.26 steal flag.
func test_boarding_party_steals_from_hand() -> bool:
	var db = CardDB.load_default()
	var n := 0
	for id in db.market_ids:
		var a: Dictionary = db.get_card(id)["action"]
		if a["type"] == "board":
			n += 1
			check(a.get("steal_hand_market", false), "%s has steal_hand_market" % id)
	check(n > 0, "there is a Boarding Party")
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
