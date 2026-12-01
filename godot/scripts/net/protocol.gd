extends RefCounted
## Lockstep protocol helpers (M4): message shapes, step ids, keys, versions
## and the commitments of sealed turns (one per plan slot, one per Change
## Orders answer). Pure functions, no state, no transport.
## Use via: const Protocol = preload("res://scripts/net/protocol.gd")
##
## Every message is a JSON-safe Dictionary with "t" (type). Numbers may come
## back as whole floats after a JSON round trip: always read them with
## whole() / is_whole(). Peer ids are sent as decimal Strings (any 64-bit id
## survives JSON that way), the match seed too.
## See docs/ARCHITECTURE.md, "Online play (lockstep)".

const Match = preload("res://scripts/core/match.gd")
const CardDB = preload("res://scripts/core/card_db.gd")

## Bump when a message shape or a commit preimage changes.
## 2: sealed slot-by-slot turns (rules v0.29), kick.
## 3: removal epochs on disclose and hash, the `sealed` check, `blame`.
const PROTOCOL_VERSION := 3

## Message types.
const HELLO := "hello"        # joiner -> all: versions (join, and resync after a reconnect)
const REFUSE := "refuse"      # -> joiner: {reason}
const WELCOME := "welcome"    # provider -> joiner: session (+ log, pool, hash once started)
const LOBBY := "lobby"        # host -> all: session (seat assignments changed)
const START := "start"        # host -> all: session; everyone creates the Match
const COMMIT := "commit"      # plan: {step, turn, seat, slots [h, h, h]}; choice: {step, turn, seat, hash, slot}
const SEAL := "seal"          # {step, turn, seat, filled [b, b, b], salts [drift salt or ""], seen}
const REVEAL := "reveal"      # Change Orders answer: {step, turn, seat, input, salt, seen}
const SLOT := "slot"          # one slot's card at its tick: {step, turn, seat, card, salt}
const DISCLOSE := "disclose"  # Boarding Party victim: {step, turn, seat, epoch, cards}
const PLACE := "place"        # {seat, cell [q, r], facing}
const BUY := "buy"            # {turn, seat, n, row, card}
const FINISH := "finish"      # {turn, seat, n}
const HASH := "hash"          # {turn, peer, hash, actions, epoch}
const SEALED := "sealed"      # every client, once every seal of a turn is in: {turn, peer, seals {"<seat>": digest}}
const RESUMED := "resumed"    # rejoiner -> all after replay: {peer, actions, hash}
const KICK := "kick"          # host -> all: {id, seat, from}: freeze and report your position
const KICK_ACK := "kick_ack"  # member -> host: {id, peer, actions, log (entries from `from` on)}
const KICK_GO := "kick_go"    # host -> all: {id, seat, at, from, log, cancel}: catch up to `at`, remove the seat
const BLAME := "blame"        # member -> host: {seats, reason}: this client froze on a violation by these seats

## Types that carry a game input or a hash (pooled by key, see key_of()).
const INPUT_TYPES := [COMMIT, SEAL, REVEAL, SLOT, DISCLOSE, PLACE, BUY, FINISH, HASH, SEALED]
## Bounds that keep a hostile member from growing anyone's memory.
const MAX_SHOP_N := 64       # buys + finish of one seat in one market
const MAX_CARD_ID := 96      # characters of a card id
const MAX_EPOCH_AHEAD := 2   # removal epochs a message may be ahead of the receiver
## Inputs that open a secret: held unopened until their step may be opened.
const SECRET_TYPES := [SEAL, REVEAL, SLOT]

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

## Steps of a turn, in order: "T:plan" (commit every slot, then seal), then
## per tick k "T:tick:k" (reveal slot k, then disclose steals) and, after
## tick t, "T:choice:t" (Change Orders answers, commit-reveal).
static func plan_step(turn: int) -> String:
	return "%d:plan" % turn


static func tick_step(turn: int, tick: int) -> String:
	return "%d:tick:%d" % [turn, tick]


static func choice_step(turn: int, tick: int) -> String:
	return "%d:choice:%d" % [turn, tick]


## "plan", "tick" or "choice" for a step id, "" if malformed.
static func step_kind(step: String) -> String:
	var parts := step.split(":")
	if parts.size() == 2 and parts[0].is_valid_int() and parts[1] == "plan":
		return "plan"
	if parts.size() == 3 and parts[0].is_valid_int() and parts[1] in ["tick", "choice"] \
			and parts[2].is_valid_int() and parts[2].to_int() >= 0 and parts[2].to_int() <= 2:
		return parts[1]
	return ""


static func step_turn(step: String) -> int:
	return step.split(":")[0].to_int()


static func step_tick(step: String) -> int:
	var parts := step.split(":")
	return parts[2].to_int() if parts.size() == 3 else -1


## Order of a step inside its turn: plan 0, tick k 1 + 2k, choice after tick t 2 + 2t.
static func step_stage(step: String) -> int:
	match step_kind(step):
		"plan":
			return 0
		"tick":
			return 1 + 2 * step_tick(step)
		"choice":
			return 2 + 2 * step_tick(step)
	return -1


static func commit_key(step: String, seat: int) -> String:
	return "c|%s|%d" % [step, seat]


static func seal_key(step: String, seat: int) -> String:
	return "e|%s|%d" % [step, seat]


static func reveal_key(step: String, seat: int) -> String:
	return "r|%s|%d" % [step, seat]


static func slot_key(step: String, seat: int) -> String:
	return "v|%s|%d" % [step, seat]


## epoch: Match.removals_this_turn() when the disclosure was made. A removal
## while REVEALING drops every disclosure of the pending tick and the victims
## disclose again under the next epoch (a new key, not an equivocation).
static func disclose_key(step: String, seat: int, epoch: int) -> String:
	return "d|%s|%d|%d" % [step, seat, epoch]


static func place_key(seat: int) -> String:
	return "p|%d" % seat


static func shop_key(turn: int, seat: int, n: int) -> String:
	return "s|%d|%d|%d" % [turn, seat, n]


## epoch: the number of removals in the log when the hash was taken (a client
## that rewound to a removal point hashes that turn again, under a new epoch).
static func hash_key(turn: int, peer: int, epoch: int) -> String:
	return "h|%d|%d|%d" % [turn, peer, epoch]


static func sealed_key(turn: int, peer: int) -> String:
	return "S|%d|%d" % [turn, peer]


## Digest of one seal (filled flags and drift salts) as listed in `sealed`.
static func seal_digest(seal_msg: Dictionary) -> String:
	return ("tob-seal|%s|%s" % [JSON.stringify(seal_msg.get("filled")), JSON.stringify(seal_msg.get("salts"))]).sha256_text()


## The turn a pooled message belongs to (placement: 0).
static func turn_of(msg: Dictionary) -> int:
	return whole(msg.get("turn", 0), 0)


## The step kinds each stepped message type may belong to.
const _STEP_KINDS := {COMMIT: ["plan", "choice"], SEAL: ["plan"], REVEAL: ["choice"],
	SLOT: ["tick"], DISCLOSE: ["tick"]}


## "" if `msg` (an INPUT_TYPES message) is well formed, else why not.
static func shape_error(msg: Dictionary) -> String:
	var t := str(msg.get("t", ""))
	var turn = msg.get("turn")
	if _STEP_KINDS.has(t):
		var step = msg.get("step")
		if typeof(step) != TYPE_STRING or not (step_kind(step) in _STEP_KINDS[t]):
			return "bad step"
		if not is_whole(turn) or whole(turn) != step_turn(step) or whole(turn) < 1:
			return "turn does not match step"
		if not _seat_ok(msg.get("seat")):
			return "bad seat"
	match t:
		COMMIT:
			if step_kind(msg["step"]) == "plan":
				var sl = msg.get("slots")
				if typeof(sl) != TYPE_ARRAY or sl.size() != 3:
					return "bad slot commits"
				for h in sl:
					if not _hex(h, 64):
						return "bad slot commits"
				return ""
			if not _hex(msg.get("hash"), 64):
				return "bad commit hash"
			return "" if _hex(msg.get("slot"), 64) else "bad slot commit"
		SEAL:
			var f = msg.get("filled")
			var sa = msg.get("salts")
			if typeof(f) != TYPE_ARRAY or f.size() != 3 or typeof(sa) != TYPE_ARRAY or sa.size() != 3:
				return "bad seal"
			for k in range(3):
				if typeof(f[k]) != TYPE_BOOL:
					return "bad seal"
				if f[k] and str(sa[k]) != "":
					return "a filled slot has a salt"
				if not f[k] and not _hex(sa[k], 32):
					return "bad drift salt"
			return _seen_error(msg.get("seen"))
		REVEAL:
			if not _hex(msg.get("salt"), 32):
				return "bad salt"
			if normalize_answer(msg.get("input")) == null:
				return "bad input"
			return _seen_error(msg.get("seen"))
		SLOT:
			if not _card_ok(msg.get("card")) or msg["card"] == "":
				return "bad card"
			return "" if _hex(msg.get("salt"), 32) else "bad salt"
		DISCLOSE:
			if not is_whole(msg.get("epoch")) or whole(msg.get("epoch")) < 0:
				return "bad epoch"
			var c = msg.get("cards")
			if typeof(c) != TYPE_ARRAY or c.size() > 8:
				return "bad cards"
			for id in c:
				if not _card_ok(id):
					return "bad cards"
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
			if not is_whole(msg.get("n")) or whole(msg.get("n")) < 0 or whole(msg.get("n")) >= MAX_SHOP_N:
				return "bad sequence number"
			if t == BUY and (not is_whole(msg.get("row")) or not _card_ok(msg.get("card"))):
				return "bad buy"
			return ""
		HASH:
			if not is_whole(turn) or whole(turn) < 0:
				return "bad turn"
			if peer_of(msg.get("peer")) < 0:
				return "bad peer"
			if not is_whole(msg.get("actions")) or whole(msg.get("actions")) < 0:
				return "bad log size"
			if not is_whole(msg.get("epoch")) or whole(msg.get("epoch")) < 0:
				return "bad epoch"
			return "" if _hex(msg.get("hash"), 64) else "bad state hash"
		SEALED:
			if not is_whole(turn) or whole(turn) < 1:
				return "bad turn"
			if peer_of(msg.get("peer")) < 0:
				return "bad peer"
			return _seen_error(msg.get("seals"))
	return "unknown input type %s" % t


## Fields each input type keeps when pooled: anything else is dropped, so
## unknown fields are never stored or relayed.
const _FIELDS := {
	COMMIT: ["t", "step", "turn", "seat", "slots", "hash", "slot"],
	SEAL: ["t", "step", "turn", "seat", "filled", "salts", "seen"],
	REVEAL: ["t", "step", "turn", "seat", "input", "salt", "seen"],
	SLOT: ["t", "step", "turn", "seat", "card", "salt"],
	DISCLOSE: ["t", "step", "turn", "seat", "epoch", "cards"],
	PLACE: ["t", "seat", "cell", "facing"],
	BUY: ["t", "turn", "seat", "n", "row", "card"],
	FINISH: ["t", "turn", "seat", "n"],
	HASH: ["t", "turn", "peer", "hash", "actions", "epoch"],
	SEALED: ["t", "turn", "peer", "seals"],
}


## A well-formed input (shape_error() == "") reduced to its known fields. A
## plan commit has no answer fields and vice versa.
static func strip(msg: Dictionary) -> Dictionary:
	var out := {}
	for k in _FIELDS.get(str(msg.get("t")), []):
		if msg.has(k):
			out[k] = msg[k]
	if str(msg.get("t")) == COMMIT:
		if step_kind(str(msg["step"])) == "plan":
			out.erase("hash")
			out.erase("slot")
		else:
			out.erase("slots")
	return out


static func _card_ok(v) -> bool:
	return typeof(v) == TYPE_STRING and v.length() <= MAX_CARD_ID


static func _seen_error(v) -> String:
	if typeof(v) != TYPE_DICTIONARY or v.size() > 6:
		return "bad commit list"
	for k in v:
		if not str(k).is_valid_int() or not _seat_ok(str(k).to_int()) or not _hex(v[k], 64):
			return "bad commit list"
	return ""


static func _seat_ok(v) -> bool:
	return is_whole(v) and whole(v) >= 0 and whole(v) < 6


static func _hex(v, n: int) -> bool:
	return typeof(v) == TYPE_STRING and v.length() == n and v.is_valid_hex_number(false)


## Pool key of a well-formed INPUT_TYPES message.
static func key_of(msg: Dictionary) -> String:
	match str(msg["t"]):
		COMMIT:
			return commit_key(msg["step"], whole(msg["seat"]))
		SEAL:
			return seal_key(msg["step"], whole(msg["seat"]))
		REVEAL:
			return reveal_key(msg["step"], whole(msg["seat"]))
		SLOT:
			return slot_key(msg["step"], whole(msg["seat"]))
		DISCLOSE:
			return disclose_key(msg["step"], whole(msg["seat"]), whole(msg["epoch"]))
		PLACE:
			return place_key(whole(msg["seat"]))
		BUY, FINISH:
			return shop_key(whole(msg["turn"]), whole(msg["seat"]), whole(msg["n"]))
		HASH:
			return hash_key(whole(msg["turn"]), peer_of(msg["peer"]), whole(msg["epoch"]))
		SEALED:
			return sealed_key(whole(msg["turn"]), peer_of(msg["peer"]))
	return ""


# ---------------------------------------------------------------- commit-reveal

## Normalised Change Orders answer, or null if it has the wrong shape:
## {} (decline) or exactly {"slot": whole number 0..2}. In sealed turns the
## answer names only the slot; the new card is a separate slot commitment
## (the commit's `slot` field), revealed at that tick. Shape only:
## Match.answer_error() checks the rules.
static func normalize_answer(v):
	if typeof(v) != TYPE_DICTIONARY:
		return null
	if v.is_empty():
		return {}
	if v.size() != 1 or not v.has("slot"):
		return null
	if not is_whole(v["slot"]) or whole(v["slot"]) < 0 or whole(v["slot"]) > 2:
		return null
	return {"slot": whole(v["slot"])}


## Normalised plan (3 Strings, "" = drift) or null.
static func normalize_plan(v):
	if typeof(v) != TYPE_ARRAY or v.size() != 3:
		return null
	var out := []
	for x in v:
		if typeof(x) != TYPE_STRING:
			return null
		out.append(x)
	return out


## Unambiguous text form of a normalised answer.
static func canonical_answer(answer: Dictionary) -> String:
	return "A" if answer.is_empty() else "A%d" % answer["slot"]


## SHA-256 hex of a Change Orders answer commitment. Binding step and seat
## stops a commit (or reveal) being replayed in another step or for another seat.
static func commit_hash(step: String, seat: int, answer: Dictionary, salt: String) -> String:
	return ("tob-answer-%d|%s|%d|%s|%s" % [PROTOCOL_VERSION, step, seat, canonical_answer(answer), salt]).sha256_text()


## SHA-256 hex of one slot commitment: the card ("" = drift) that `seat` puts
## in `slot`, committed in `step` (the plan step, or the Change Orders step
## that refilled the slot). The card id is length-prefixed.
static func slot_hash(step: String, seat: int, slot: int, card: String, salt: String) -> String:
	return ("tob-slot-%d|%s|%d|%d|%d:%s|%s" % [PROTOCOL_VERSION, step, seat, slot, card.length(), card, salt]).sha256_text()


## 16 random bytes as 32 hex chars. Never touches game state or Match.rng.
static func new_salt() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


## Digest of one commit message (its slot hashes, or answer + slot hash), as
## listed in the `seen` field of seals and answer reveals: {"<seat>": digest}.
## Receivers compare it with the commits they hold, so a peer that showed
## different commits to different players is caught.
static func seen_entry(commit_msg: Dictionary) -> String:
	var sig := ""
	if commit_msg.has("slots"):
		sig = ",".join(PackedStringArray(commit_msg["slots"]))
	else:
		sig = "%s/%s" % [commit_msg.get("hash", ""), commit_msg.get("slot", "")]
	return ("tob-seen|" + sig).sha256_text()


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
