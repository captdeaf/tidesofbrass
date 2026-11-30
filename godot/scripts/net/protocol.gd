extends RefCounted
## Lockstep protocol helpers (M4 N1): message shapes, keys, versions and the
## commit-reveal hash. Pure functions, no state, no transport.
## Use via: const Protocol = preload("res://scripts/net/protocol.gd")
##
## Every message is a JSON-safe Dictionary with "t" (type). Numbers may come
## back as whole floats after a JSON round trip: always read them with
## whole() / is_whole(). Peer ids are sent as decimal Strings (Steam ids do
## not fit in a JSON number), the match seed too.
## See docs/ARCHITECTURE.md, "Online play (lockstep)".

const Match = preload("res://scripts/core/match.gd")
const CardDB = preload("res://scripts/core/card_db.gd")

## Bump when a message shape or the commit preimage changes.
const PROTOCOL_VERSION := 1

## Message types.
const HELLO := "hello"        # joiner -> all: versions (join, and resync after a reconnect)
const REFUSE := "refuse"      # -> joiner: {reason}
const WELCOME := "welcome"    # provider -> joiner: session (+ log, pool, hash once started)
const LOBBY := "lobby"        # host -> all: session (seat assignments changed)
const START := "start"        # host -> all: session; everyone creates the Match
const COMMIT := "commit"      # {step, turn, seat, hash}
const REVEAL := "reveal"      # {step, turn, seat, input, salt, cd}
const PLACE := "place"        # {seat, cell [q, r], facing}
const BUY := "buy"            # {turn, seat, n, row, card}
const FINISH := "finish"      # {turn, seat, n}
const HASH := "hash"          # {turn, peer, hash, actions}
const RESUMED := "resumed"    # rejoiner -> all after replay: {peer, actions, hash}

## Types that carry a game input or a hash (pooled by key, see key_of()).
const INPUT_TYPES := [COMMIT, REVEAL, PLACE, BUY, FINISH, HASH]

static var _cards_version := ""


## This build's versions, as sent in hello and stored in the session.
static func local_versions() -> Dictionary:
	if _cards_version == "":
		_cards_version = str(CardDB.load_default().version)
	return {"proto": PROTOCOL_VERSION, "log_version": Match.LOG_VERSION, "cards_version": _cards_version}


## "" if `theirs` (a hello or a session) has the same versions as `mine`,
## else a message naming the first difference.
static func version_error(theirs: Dictionary, mine: Dictionary) -> String:
	for k in ["proto", "log_version", "cards_version"]:
		var a := vstr(theirs.get(k))
		var b := vstr(mine.get(k))
		if a != b:
			return "Version mismatch: %s is %s on the joining client, %s in this game" % [k, a, b]
	return ""


static func vstr(v) -> String:
	if v == null:
		return "(missing)"
	if typeof(v) == TYPE_FLOAT and is_whole(v):
		return str(int(v))
	return str(v)


static func is_whole(v) -> bool:
	return typeof(v) == TYPE_INT or (typeof(v) == TYPE_FLOAT and is_finite(v) and v == floor(v))


## int for an int or whole float, else `bad`.
static func whole(v, bad: int = -1) -> int:
	return int(v) if is_whole(v) else bad


static func peer_str(id: int) -> String:
	return str(id)


## Peer id from a message field (String of digits or a number); -1 if bad.
static func peer_of(v) -> int:
	if typeof(v) == TYPE_STRING and v.is_valid_int():
		return v.to_int()
	return whole(v, -1)


# ---------------------------------------------------------------- steps and keys

static func plan_step(turn: int) -> String:
	return "%d:plan" % turn


static func choice_step(turn: int, tick: int) -> String:
	return "%d:choice:%d" % [turn, tick]


## "plan" or "choice" for a step id, "" if malformed.
static func step_kind(step: String) -> String:
	var parts := step.split(":")
	if parts.size() == 2 and parts[0].is_valid_int() and parts[1] == "plan":
		return "plan"
	if parts.size() == 3 and parts[0].is_valid_int() and parts[1] == "choice" and parts[2].is_valid_int():
		return "choice"
	return ""


static func step_turn(step: String) -> int:
	return step.split(":")[0].to_int()


static func commit_key(step: String, seat: int) -> String:
	return "c|%s|%d" % [step, seat]


static func reveal_key(step: String, seat: int) -> String:
	return "r|%s|%d" % [step, seat]


static func place_key(seat: int) -> String:
	return "p|%d" % seat


static func shop_key(turn: int, seat: int, n: int) -> String:
	return "s|%d|%d|%d" % [turn, seat, n]


static func hash_key(turn: int, peer: int) -> String:
	return "h|%d|%d" % [turn, peer]


## The turn a pooled message belongs to (placement: 0).
static func turn_of(msg: Dictionary) -> int:
	return whole(msg.get("turn", 0), 0)


## "" if `msg` (an INPUT_TYPES message) is well formed, else why not.
static func shape_error(msg: Dictionary) -> String:
	var t := str(msg.get("t", ""))
	var turn = msg.get("turn")
	match t:
		COMMIT, REVEAL:
			var step = msg.get("step")
			if typeof(step) != TYPE_STRING or step_kind(step) == "":
				return "bad step"
			if not is_whole(turn) or whole(turn) != step_turn(step):
				return "turn does not match step"
			if not _seat_ok(msg.get("seat")):
				return "bad seat"
			if t == COMMIT:
				return "" if _hex(msg.get("hash"), 64) else "bad commit hash"
			if not _hex(msg.get("salt"), 32):
				return "bad salt"
			if not _hex(msg.get("cd"), 64):
				return "bad commit digest"
			if not msg.has("input"):
				return "no input"
			return ""
		PLACE:
			if not _seat_ok(msg.get("seat")):
				return "bad seat"
			var c = msg.get("cell")
			if typeof(c) != TYPE_ARRAY or c.size() != 2 or not is_whole(c[0]) or not is_whole(c[1]):
				return "bad cell"
			return "" if is_whole(msg.get("facing")) else "bad facing"
		BUY, FINISH:
			if not is_whole(turn) or whole(turn) < 1:
				return "bad turn"
			if not _seat_ok(msg.get("seat")):
				return "bad seat"
			if not is_whole(msg.get("n")) or whole(msg.get("n")) < 0:
				return "bad sequence number"
			if t == BUY and (not is_whole(msg.get("row")) or typeof(msg.get("card")) != TYPE_STRING):
				return "bad buy"
			return ""
		HASH:
			if not is_whole(turn) or whole(turn) < 0:
				return "bad turn"
			if peer_of(msg.get("peer")) < 0:
				return "bad peer"
			return "" if _hex(msg.get("hash"), 64) else "bad state hash"
	return "unknown input type %s" % t


static func _seat_ok(v) -> bool:
	return is_whole(v) and whole(v) >= 0 and whole(v) < 6


static func _hex(v, n: int) -> bool:
	return typeof(v) == TYPE_STRING and v.length() == n and v.is_valid_hex_number(false)


## Pool key of a well-formed INPUT_TYPES message.
static func key_of(msg: Dictionary) -> String:
	match str(msg["t"]):
		COMMIT:
			return commit_key(msg["step"], whole(msg["seat"]))
		REVEAL:
			return reveal_key(msg["step"], whole(msg["seat"]))
		PLACE:
			return place_key(whole(msg["seat"]))
		BUY, FINISH:
			return shop_key(whole(msg["turn"]), whole(msg["seat"]), whole(msg["n"]))
		HASH:
			return hash_key(whole(msg["turn"]), peer_of(msg["peer"]))
	return ""


## Content signature: two messages with the same key must have the same
## signature (a resend), or the sender is equivocating.
static func sig(msg: Dictionary) -> String:
	match str(msg["t"]):
		COMMIT, HASH:
			return str(msg["hash"])
		REVEAL:
			var kind := step_kind(msg["step"])
			var inp = normalize_input(kind, msg["input"])
			var c := canonical(kind, inp) if inp != null else "bad:" + JSON.stringify(msg["input"])
			return "%s|%s|%s" % [c, msg["salt"], msg["cd"]]
		PLACE:
			return "%d,%d,%d" % [whole(msg["cell"][0]), whole(msg["cell"][1]), whole(msg["facing"])]
		BUY:
			return "buy %d %s" % [whole(msg["row"]), msg["card"]]
		FINISH:
			return "finish"
	return JSON.stringify(msg)


# ---------------------------------------------------------------- commit-reveal

## Normalised secret input, or null if it has the wrong shape.
## plan:   Array of exactly 3 Strings ("" = drift).
## choice: {} (decline) or exactly {"slot": whole number 0..2, "card": non-empty String}.
## Shape only: Match.plan_error() / answer_error() check the rules.
static func normalize_input(kind: String, v):
	if kind == "plan":
		if typeof(v) != TYPE_ARRAY or v.size() != 3:
			return null
		var out := []
		for x in v:
			if typeof(x) != TYPE_STRING:
				return null
			out.append(x)
		return out
	if kind == "choice":
		if typeof(v) != TYPE_DICTIONARY:
			return null
		if v.is_empty():
			return {}
		if v.size() != 2 or not v.has("slot") or not v.has("card"):
			return null
		if not is_whole(v["slot"]) or whole(v["slot"]) < 0 or whole(v["slot"]) > 2:
			return null
		if typeof(v["card"]) != TYPE_STRING or v["card"] == "":
			return null
		return {"slot": whole(v["slot"]), "card": v["card"]}
	return null


## Unambiguous text form of a normalised input (strings are length-prefixed).
static func canonical(kind: String, input) -> String:
	if kind == "plan":
		var parts := PackedStringArray()
		for id in input:
			parts.append("%d:%s" % [id.length(), id])
		return "P" + ";".join(parts)
	if input.is_empty():
		return "A"
	return "A%d;%d:%s" % [input["slot"], input["card"].length(), input["card"]]


## SHA-256 hex of the commit preimage. Binding step and seat stops a commit
## (or reveal) being replayed in another step or for another seat.
static func commit_hash(step: String, seat: int, input, salt: String) -> String:
	var kind := step_kind(step)
	return ("tob-commit-%d|%s|%d|%s|%s" % [PROTOCOL_VERSION, step, seat, canonical(kind, input), salt]).sha256_text()


## 16 random bytes as 32 hex chars. Never touches game state or Match.rng.
static func new_salt() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


## Digest of every commit of a step ({seat: hash}): sent with each reveal so
## clients notice if a peer showed different commits to different players.
static func commits_digest(commits: Dictionary) -> String:
	var seats: Array = commits.keys()
	seats.sort()
	var parts := PackedStringArray()
	for s in seats:
		parts.append("%d=%s" % [s, commits[s]])
	return ("tob-commits|" + ",".join(parts)).sha256_text()


# ---------------------------------------------------------------- logs

## Deep copy with whole floats turned into ints (JSON round trips), for
## comparing log entries.
static func norm(v):
	match typeof(v):
		TYPE_FLOAT:
			return int(v) if is_whole(v) and absf(v) < Match.MAX_JSON_INT else v
		TYPE_ARRAY:
			var a := []
			for x in v:
				a.append(norm(x))
			return a
		TYPE_DICTIONARY:
			var d := {}
			for k in v:
				d[str(k)] = norm(v[k])
			return d
	return v


static func same_entry(a, b) -> bool:
	return JSON.stringify(norm(a), "", true) == JSON.stringify(norm(b), "", true)
