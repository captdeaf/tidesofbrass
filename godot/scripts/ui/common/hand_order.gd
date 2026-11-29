extends RefCounted
## Display order for any list of hand cards (designer rule, rules v0.27):
## the starter cards always come first, in starter order (cards.json order,
## i.e. CardDB.starter_hand(): Full Ahead, Bear to Port, Bear to Starboard,
## Come About Port, Come About Starboard, Heave To), then the market cards
## sorted by card name, then by id (so port / starboard copies of one card
## sit together and true duplicates are adjacent). Ids the db does not know
## go last, sorted by id.
##
## UI ordering only: returns a new array and never touches match state.
## Use via: const HandOrder = preload("res://scripts/ui/common/hand_order.gd")
##
##   hand = HandOrder.sorted(m.players[i].hand, m.db)


## A sorted copy of `ids` (duplicates kept).
static func sorted(ids: Array, db) -> Array:
	var out: Array = ids.duplicate()
	var rank := _starter_rank(db)
	out.sort_custom(func(a, b): return less(str(a), str(b), db, rank))
	return out


## Strict "a shows before b" for two card ids. `rank` = _starter_rank(db)
## (pass it when sorting many lists; computed if empty).
static func less(a: String, b: String, db, rank: Dictionary = {}) -> bool:
	if rank.is_empty():
		rank = _starter_rank(db)
	var ka := _key(a, db, rank)
	var kb := _key(b, db, rank)
	for k in range(ka.size()):
		if ka[k] != kb[k]:
			return ka[k] < kb[k]
	return false


## Starter id -> its position in CardDB.starter_hand() (first copy).
static func _starter_rank(db) -> Dictionary:
	var rank := {}
	if db == null:
		return rank
	var hand: Array = db.starter_hand()
	for k in range(hand.size()):
		if not rank.has(hand[k]):
			rank[hand[k]] = k
	return rank


## [group, starter position, name, id]: group 0 = starter, 1 = market, 2 = unknown.
static func _key(id: String, db, rank: Dictionary) -> Array:
	if rank.has(id):
		return [0, int(rank[id]), "", id]
	if db != null and db.has_card(id):
		return [1, 0, str(db.get_card(id).get("name", id)), id]
	return [2, 0, "", id]
