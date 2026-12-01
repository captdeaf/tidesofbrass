extends RefCounted
## One client of a live online game (M4): deterministic lockstep over a
## Transport. Every client runs the same Match from the same session config
## and applies the same inputs in engine order. Turns are sealed (rules v0.29
## "Online play"): every plan slot is committed separately and revealed only
## at its own tick, Change Orders answers are commit-revealed and refill a
## slot with a new commitment, and Boarding Party victims disclose their
## losses. The lobby owner may remove (kick) a player. Transport-agnostic
## (LoopbackTransport in tests, EnetTransport online). Protocol:
## docs/ARCHITECTURE.md, "Online play (lockstep protocol)".
## Use via: const NetSession = preload("res://scripts/net/net_session.gd")
##
##   host:   var s = NetSession.new(transport); s.host(cfg); ... s.start_game()
##   others: var s = NetSession.new(transport); s.join()
##   every frame: s.poll()
##   inputs for the local seat(s): place(cell, facing), submit_plan(plan),
##   answer(answer), buy(row), finish_shopping(), and for the host kick(seat)
##   -> "" or an error
##
## `m` is the local Match. It never holds an unrevealed card (sealed slots
## are Match.SEALED, "?"), so it is safe to read; UI code must never change
## it. A local seat's own sealed cards are in own_plan(seat). Show players
## view() / m.player_view(seat). Bot seats are run by the host's session.

const Match = preload("res://scripts/core/match.gd")
const Protocol = preload("res://scripts/net/protocol.gd")
const NetBots = preload("res://scripts/net/net_bots.gd")

enum State { IDLE, JOINING, LOBBY, PLAYING, OVER, FAILED }

const HUMAN := "human"
const SEAT_KINDS := ["human", "easy", "normal", "hard", "random"]

## Host: the session changed (a seat was taken). Joiners: the host's lobby update.
signal lobby_changed(session: Dictionary)
signal join_refused(reason: String)
signal game_started
## Anything changed (phase, who has locked in, market...). Redraw from state.
signal state_changed
## A local human seat must act. kind: "place" | "plan" | "choice" | "shop".
signal input_requested(kind: String, seat: int)
## A turn segment resolved (sealed turns: usually one tick). `events` are
## filtered for view_seat(); `before` is player_view(view_seat()) from before
## them, for playback.
signal events_ready(events: Array, before: Dictionary)
signal turn_started(turn: int)
## paused: a player who still has a ship afloat lost the connection.
## missing: their peer ids. Nothing advances while paused.
signal paused_changed(paused: bool, missing: Array)
## The lobby owner removed `seat` (its Flagship sank), on every client.
signal player_kicked(seat: int)
signal desync_detected(turn: int, message: String)
## A seat broke the protocol (bad reveal, seal or disclosure, invalid or
## malformed input, equivocation). The game freezes (see frozen_changed);
## it does not end.
signal protocol_violation(message: String)
## frozen: nothing advances until the lobby owner removes one of `seats`
## (the suspects: usually one; two when it can't be told which of them
## cheated). reason: what happened. Emitted again (false, [], "") when the
## freeze lifts.
signal frozen_changed(frozen: bool, seats: Array, reason: String)
signal game_over(winners: Array)

var transport
var state: int = State.IDLE
var is_host := false
## Session config (JSON-safe; seed as a String, peers as Strings):
## {proto, log_version, cards_version, seed, map, player_count,
##  use_turn_limit, manual_placement, host, seats: [{kind, peer}]}
var session: Dictionary = {}
var m = null
var paused := false
## Why the game stopped for good ("" while fine). error_kind: "refused" |
## "desync" (state hashes or logs differ, nobody to blame) | "violation"
## (only the lobby owner's own kick messages, or an internal failure). A
## violation by a player freezes the game instead (frozen()).
var error := ""
var error_kind := ""
## Versions this client announces (tests may change them).
var local_versions: Dictionary = Protocol.local_versions()
## turn -> this client's Match.state_hash() after that turn's clean-up (or at
## game over). Read-only.
var hashes: Dictionary = {}
## Host: a connected peer that holds no seat is cut after this long (it has
## to say hello and take a seat first).
var stranger_timeout_ms := 10000

const MAX_EARLY_PER_PEER := 256
const MAX_EARLY := 1024

var _bots := {}          # seat -> bot object (seats this client runs)
var _pool := {}          # key -> {"from": peer, "msg": Dictionary} (opened inputs)
var _sealed := {}        # key -> {"from", "msg"}: secret inputs held unopened (see _may_open())
## This client's own secrets, never sent before their reveal:
##   "<turn>:plan|<seat>" -> {"plan": [3 card ids], "salts": [3 salts]}
##   "<turn>:choice:<tick>|<seat>" -> {"input": {} | {"slot": s}, "salt", "card", "slot_salt"}
var _secrets := {}
var _outbox: Array = []  # input messages this client authored (resent after a rejoin)
var _peer_hashes := {}   # turn -> {peer: {epoch: hash}}
var _hash_epochs := {}   # turn -> removals in the log when this client took hashes[turn]
var _frozen := {}        # {} or {kind: "violation" | "secret_lost", reason, seats}
var _reports := {}       # host: peer -> {seats, reason} from blame messages
var _strangers := {}     # host: connected peer without a seat -> cut deadline (msec)
var _reserved := {}      # host: seats reserved for a peer at host() (kept when it leaves the lobby)
var _early_count := {}   # peer -> inputs queued in _early
var _kick_next := {}     # a kick that arrived while the previous removal was still being applied
var _connected := {}     # peer -> true
var _missing := {}       # peer -> true: members with a ship afloat who are not connected
var _early: Array = []   # [from, msg] inputs received before the match exists
var _requested := {}     # seat -> last kind emitted by input_requested
var _advancing := false
var _again := false
var _over_emitted := false
## The removal in progress, as this client sees it: {} or {id, seat, from,
## go}. While `go` is {} the client is frozen (applies nothing); once the
## host's kick_go arrives it catches up to go.at and removes the seat.
var _kick := {}
var _kick_host := {}     # host only: {id, seat, from, acks: {peer: kick_ack msg}, sent}
var _kicks_done := {}    # kick id -> true
var _last_go := {}       # host only: the last kick_go sent (resent to rejoiners)


func _init(t) -> void:
	transport = t
	transport.message_received.connect(_on_message)
	transport.peer_connected.connect(_on_peer_connected)
	transport.peer_disconnected.connect(_on_peer_disconnected)
	for p in transport.peers():
		_connected[p] = true
	# A star transport (ENet) relays only what the host's session allows.
	if transport.has_method("set_relay_filter"):
		transport.set_relay_filter(_may_relay)


func local_id() -> int:
	return transport.local_id()


## Deliver network events and advance. Call every frame.
func poll() -> void:
	transport.poll()
	_cut_strangers()
	_advance()


# ---------------------------------------------------------------- lobby

## Become the lobby owner. cfg:
##   seats: Array of kinds ("human" or a bot kind), one per player (2..6)
##   seed: int (required; the owner picks it), map (default "map1"),
##   use_turn_limit (false), manual_placement (true),
##   host_seat: the owner's own human seat (default: the first human seat; -1 = none),
##   peers: optional {seat: peer id} to reserve human seats for given peers.
## Other human seats are taken by joiners in hello order. Returns "" or an error.
func host(cfg: Dictionary) -> String:
	if state != State.IDLE:
		return "Already in a session"
	var kinds: Array = cfg.get("seats", [])
	if kinds.size() < 2 or kinds.size() > 6:
		return "2 to 6 seats"
	if not cfg.has("seed"):
		return "The host must pick a seed"
	var map := str(cfg.get("map", "map1"))
	if not FileAccess.file_exists("res://data/maps/%s.json" % map):
		return "Unknown map %s" % map
	var seats := []
	var host_seat := int(cfg.get("host_seat", kinds.find(HUMAN)))
	var reserved: Dictionary = cfg.get("peers", {})
	for i in range(kinds.size()):
		var kind := str(kinds[i])
		if not (kind in SEAT_KINDS):
			return "Unknown seat kind %s" % kind
		var peer := ""
		if kind != HUMAN or i == host_seat:
			peer = Protocol.peer_str(local_id())
		elif reserved.has(i):
			peer = Protocol.peer_str(int(reserved[i]))
			_reserved[i] = true
		seats.append({"kind": kind, "peer": peer})
	session = local_versions.duplicate()
	session.merge({"seed": str(int(cfg["seed"])), "map": map, "player_count": kinds.size(),
		"use_turn_limit": bool(cfg.get("use_turn_limit", false)),
		"manual_placement": bool(cfg.get("manual_placement", true)),
		"host": Protocol.peer_str(local_id()), "seats": seats})
	is_host = true
	state = State.LOBBY
	lobby_changed.emit(session.duplicate(true))
	state_changed.emit()
	return ""


## Ask to join (or rejoin) the game on this transport. The lobby owner (or,
## mid-game, another player) answers with welcome or refuse.
func join() -> void:
	if state != State.IDLE:
		return
	state = State.JOINING
	transport.send_all(_hello())


## Host: start once every human seat has a connected player. "" or an error.
func start_game() -> String:
	if not is_host or state != State.LOBBY:
		return "Only the lobby owner can start, from the lobby"
	for s in session["seats"]:
		if s["kind"] == HUMAN:
			var p := Protocol.peer_of(s["peer"])
			if p < 0:
				return "A human seat is still empty"
			if p != local_id() and not _connected.has(p):
				return "A seated player is not connected"
	transport.send_all({"t": Protocol.START, "session": session})
	_begin_match([])
	return ""


# ---------------------------------------------------------------- local inputs

## Place a local seat's Flagship (placement phase, its turn).
func place(cell: Vector2i, facing: int, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "place")
	if err != "":
		return err
	err = m.place_error(seat, cell, facing)
	if err != "":
		return err
	_send({"t": Protocol.PLACE, "seat": seat, "cell": [cell.x, cell.y], "facing": facing})
	_advance()
	return ""


## Lock in a local seat's plan (3 card ids, "" = drift). Sends one hash per
## slot; which slots hold a card becomes public once everyone has locked in,
## and each card only at its own tick. A locked-in plan can't be changed.
func submit_plan(plan: Array, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "plan")
	if err != "":
		return err
	var p = Protocol.normalize_plan(plan)
	if p == null:
		return "Plan needs exactly 3 slots of card ids or \"\""
	err = m.plan_error(seat, p)
	if err != "":
		return err
	_commit_plan(seat, p)
	_advance()
	return ""


## Answer a local seat's Change Orders choice: {} = decline, or
## {"slot": s, "card": id} with s in choice_options(seat).slots and id in
## choice_options(seat).cards. Sent as a commit: the slot is revealed once
## everyone has answered, the card only at tick s.
func answer(ans: Dictionary, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "choice")
	if err != "":
		return err
	err = _answer_error(seat, ans)
	if err != "":
		return err
	_commit_choice(seat, {} if ans.is_empty() else {"slot": Protocol.whole(ans["slot"]), "card": ans["card"]})
	_advance()
	return ""


## Buy market_row[row] for the local seat that is the current shopper.
func buy(row: int, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "shop")
	if err != "":
		return err
	err = m.buy_error(seat, row)
	if err != "":
		return err
	_send({"t": Protocol.BUY, "turn": m.turn, "seat": seat, "n": _shop_count(seat), "row": row,
		"card": m.market_row[row]})
	_advance()
	return ""


## End the local seat's shopping turn.
func finish_shopping(seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "shop")
	if err != "":
		return err
	_send({"t": Protocol.FINISH, "turn": m.turn, "seat": seat, "n": _shop_count(seat)})
	_advance()
	return ""


## Lobby owner only: remove `seat` from the game (its Flagship sinks; rules
## "Online play: removed players"). Allowed at any time, also while paused
## (kicking the missing player ends the pause). Every client first stops
## where it is and reports its position; the host then names the point
## where the removal applies and every client applies it there. Returns "" or
## an error; player_kicked(seat) is emitted when it is applied. Allowed while
## frozen (removing an offender lifts the freeze). While a removal is still
## waiting for reports (kick_waiting_for() not empty), kick(other seat)
## retargets it (e.g. to the member that does not answer) and cancel_kick()
## drops it.
func kick(seat: int) -> String:
	if not is_host:
		return "Only the lobby owner can remove a player"
	if state != State.PLAYING or m == null:
		return "The game is not running"
	if not _kick.is_empty():
		if _kick_host.is_empty() or _kick_host["sent"] or int(_kick_host["seat"]) == seat:
			return "A removal is already in progress"
	var err: String = m.remove_player_error(seat)
	if err != "":
		return err
	var id := Protocol.new_salt()
	var from: int = m.actions.size()
	_kick_host = {"id": id, "seat": seat, "from": from, "acks": {}, "sent": false}
	_kick = {"id": id, "seat": seat, "from": from, "go": {}}
	transport.send_all({"t": Protocol.KICK, "id": id, "seat": seat, "from": from})
	state_changed.emit()
	_kick_check()
	_advance()
	return ""


## Lobby owner: drop a removal that is still waiting for reports (a member
## that never answers would otherwise hold it forever). Everyone is released
## where it is. "" or an error.
func cancel_kick() -> String:
	if not is_host:
		return "Only the lobby owner can remove a player"
	if _kick_host.is_empty() or _kick_host["sent"]:
		return "No removal is waiting"
	var at: int = m.actions.size()
	var go := {"t": Protocol.KICK_GO, "id": _kick_host["id"], "seat": _kick_host["seat"], "at": at, "from": at,
		"log": [], "cancel": true}
	_kick_host["sent"] = true
	_last_go = go
	transport.send_all(go)
	_kick["go"] = go
	_advance()
	return ""


# ---------------------------------------------------------------- state for the UI

## "idle" | "joining" | "lobby" | "placement" | "planning" | "revealing" |
## "choosing" | "shopping" | "frozen" | "over" | "failed".
func phase() -> String:
	if state == State.PLAYING and not _frozen.is_empty():
		return "frozen"
	match state:
		State.IDLE:
			return "idle"
		State.JOINING:
			return "joining"
		State.LOBBY:
			return "lobby"
		State.FAILED:
			return "failed"
		State.OVER:
			return "over"
	match m.phase:
		Match.Phase.PLACEMENT:
			return "placement"
		Match.Phase.REVEALING:
			return "revealing"
		Match.Phase.CHOOSING:
			return "choosing"
		Match.Phase.MARKET:
			return "shopping"
		Match.Phase.GAME_OVER:
			return "over"
	return "planning"


## Seats this client plays (humans) or runs (bots, on the host).
func local_seats() -> Array:
	var out := []
	for i in range(session.get("seats", []).size()):
		if seat_owner(i) == local_id():
			out.append(i)
	return out


func local_human_seats() -> Array:
	var out := []
	for i in local_seats():
		if session["seats"][i]["kind"] == HUMAN:
			out.append(i)
	return out


## The seat whose view this client shows: its first human seat, else -1 (spectator).
func view_seat() -> int:
	var h := local_human_seats()
	return h[0] if not h.is_empty() else -1


func seat_owner(seat: int) -> int:
	var seats: Array = session.get("seats", [])
	if seat < 0 or seat >= seats.size():
		return -1
	return Protocol.peer_of(seats[seat]["peer"])


func seat_kind(seat: int) -> String:
	var seats: Array = session.get("seats", [])
	return str(seats[seat]["kind"]) if seat >= 0 and seat < seats.size() else ""


## The match as `seat` may see it (default: view_seat()). Its own sealed
## slots show as "?" there too: overlay own_plan(seat).
func view(seat: int = -2) -> Dictionary:
	if m == null:
		return {}
	return m.player_view(view_seat() if seat == -2 else seat)


## A local seat's real plan this turn (3 card ids, "" = drift), including
## Change Orders replacements once applied; [] before it has locked in (or
## if this client lost its secrets). Never sent before each card's tick.
func own_plan(seat: int = -1) -> Array:
	seat = _seat_arg(seat)
	if m == null or seat < 0:
		return []
	var sec = _secrets.get("%s|%d" % [Protocol.plan_step(m.turn), seat])
	if sec == null:
		return []
	var plan: Array = sec["plan"].duplicate()
	for a in _turn_actions():
		if str(a["type"]) == "choice" and int(a["player"]) == seat and a["answer"].has("slot"):
			var cs = _secrets.get("%s|%d" % [Protocol.choice_step(m.turn, int(a["tick"])), seat])
			if cs == null:
				return []
			plan[int(a["answer"]["slot"])] = cs["card"]
	return plan


## A local seat's open Change Orders choice in the terms answer() takes:
## {"tick", "card" (the Change Orders card), "slots" (later slots),
## "cards" (its real free hand cards: not face down in a later slot)}, or {}.
## Use these, not m.choice_for(seat)["cards"] (which can't know which hand
## cards are face down).
func choice_options(seat: int = -1) -> Dictionary:
	seat = _seat_arg(seat)
	if m == null or seat < 0:
		return {}
	var c: Dictionary = m.choice_for(seat)
	var own := own_plan(seat)
	if c.is_empty() or own.is_empty():
		return {}
	var free: Array = m.players[seat].hand.duplicate()
	for s in c["slots"]:
		if own[s] != "":
			free.erase(own[s])
	return {"tick": int(c["tick"]), "card": c["card"], "slots": c["slots"].duplicate(), "cards": free}


## What a local human seat must do now: "" | "place" | "plan" | "choice" | "shop".
## Reveals and steal disclosures are sent automatically.
func input_needed(seat: int = -1) -> String:
	seat = _seat_arg(seat)
	if state != State.PLAYING or paused or m == null or seat < 0 or not _frozen.is_empty():
		return ""
	if seat_owner(seat) != local_id() or seat_kind(seat) != HUMAN:
		return ""
	match m.phase:
		Match.Phase.PLACEMENT:
			if m.current_placer() == seat and not _pool.has(Protocol.place_key(seat)):
				return "place"
		Match.Phase.PLANNING:
			if not _needs_start_turn() and m.players[seat].alive \
					and not _has(Protocol.commit_key(Protocol.plan_step(m.turn), seat)):
				return "plan"
		Match.Phase.CHOOSING:
			var c: Dictionary = m.choice_for(seat)
			if not c.is_empty() and not c["answered"] and not _has(Protocol.commit_key(_choice_id(), seat)):
				return "choice"
		Match.Phase.MARKET:
			if m.current_shopper() == seat and not _pool.has(Protocol.shop_key(m.turn, seat, _shop_count(seat))):
				return "shop"
	return ""


## Seats that have locked in (committed) in the current plan / choice step.
func locked_in() -> Array:
	var out := []
	var id := _current_commit_step()
	for s in _step_seats(id):
		if _has(Protocol.commit_key(id, s)):
			out.append(s)
	return out


## Seats the game is waiting for now (to place, lock in, reveal, disclose or shop).
func waiting_for() -> Array:
	if state != State.PLAYING or m == null:
		return []
	var out := []
	match m.phase:
		Match.Phase.PLACEMENT:
			return [m.current_placer()] if m.current_placer() >= 0 else []
		Match.Phase.MARKET:
			return [m.current_shopper()] if m.current_shopper() >= 0 else []
		Match.Phase.REVEALING:
			var id := Protocol.tick_step(m.turn, m.next_tick())
			for s in m.reveal_needed():
				if not _has(Protocol.slot_key(id, s)):
					out.append(s)
			if m.reveal_needed().is_empty():
				for s in m.steals_needed():
					if not _has(Protocol.disclose_key(id, s, m.removals_this_turn())):
						out.append(s)
			return out
	var cid := _current_commit_step()
	var seats := _step_seats(cid)
	for s in seats:
		if not _has(Protocol.commit_key(cid, s)):
			out.append(s)
	if out.is_empty():
		for s in seats:
			var k := Protocol.seal_key(cid, s) if m.phase == Match.Phase.PLANNING else Protocol.reveal_key(cid, s)
			if not _has(k):
				out.append(s)
	return out


## Peers whose loss pauses the game.
func missing_peers() -> Array:
	var out: Array = _missing.keys()
	out.sort()
	return out


## Seats of the missing peers.
func missing_seats() -> Array:
	var out := []
	for i in range(session.get("seats", []).size()):
		if _missing.has(seat_owner(i)):
			out.append(i)
	return out


## Session members: every peer that owns a seat (the host owns the bots).
func members() -> Array:
	var out := []
	for i in range(session.get("seats", []).size()):
		var p := seat_owner(i)
		if p >= 0 and not (p in out):
			out.append(p)
	out.sort()
	return out


## Seats the lobby owner removed (from the log), sorted.
func kicked_seats() -> Array:
	var out := []
	if m != null:
		for a in m.actions:
			if str(a["type"]) == "remove_player":
				out.append(int(a["player"]))
	out.sort()
	return out


## True while a removal is being agreed (nothing advances meanwhile).
func kick_in_progress() -> bool:
	return not _kick.is_empty()


## Host: members whose report the pending removal still waits for (sorted);
## [] when none is pending or it has been decided. Retarget with kick(seat)
## or drop it with cancel_kick() if one of them never answers.
func kick_waiting_for() -> Array:
	var out := []
	if is_host and not _kick_host.is_empty() and not _kick_host["sent"]:
		for p in _kick_awaited():
			if not _kick_host["acks"].has(p):
				out.append(p)
	return out


## True while a protocol violation holds the game (D3): nothing is applied
## until the lobby owner removes one of offender_seats(). The others' state
## stays in step: an input that failed its check is never applied.
func frozen() -> bool:
	return not _frozen.is_empty()


## The suspect seats of the freeze, sorted ([] when not frozen). One seat
## when the culprit is certain; two when one of two players lied and it
## can't be told which (removing either lifts the freeze).
func offender_seats() -> Array:
	var out: Array = _frozen.get("seats", []).duplicate()
	out.sort()
	return out


## Peers owning the offender seats.
func offender_peers() -> Array:
	var out := []
	for s in offender_seats():
		var p := seat_owner(s)
		if p >= 0 and not (p in out):
			out.append(p)
	out.sort()
	return out


## What froze the game ("" when not frozen).
func freeze_reason() -> String:
	return str(_frozen.get("reason", ""))


## "violation" (another seat broke the protocol) | "secret_lost" (this
## client can't reveal its own sealed cards: the host must remove its seat)
## | "" when not frozen.
func freeze_kind() -> String:
	return str(_frozen.get("kind", ""))


## Host: freezes other clients reported (blame messages; unverified claims,
## for the lobby owner's information): [{peer, seats, reason}], by peer.
## Cleared when a removal is applied.
func reports() -> Array:
	var out := []
	var ps: Array = _reports.keys()
	ps.sort()
	for p in ps:
		out.append({"peer": p, "seats": _reports[p]["seats"].duplicate(), "reason": _reports[p]["reason"]})
	return out


## This client's own unrevealed secrets (per-slot cards and salts, Change
## Orders answers and their new slot cards), so a client that restarts
## mid-turn can still reveal what it committed. Store them locally, never
## send them. JSON-safe.
func export_secrets() -> Dictionary:
	return _secrets.duplicate(true)


func import_secrets(s: Dictionary) -> void:
	for k in s:
		_secrets[k] = s[k].duplicate(true)


# ---------------------------------------------------------------- network events

func _on_peer_connected(peer: int) -> void:
	_connected[peer] = true
	# Host: a peer without a seat must say hello and take one in time.
	if is_host and state != State.IDLE and not _known_peer(peer):
		_strangers[peer] = Time.get_ticks_msec() + stranger_timeout_ms
	# A joiner whose link to the host dropped in the lobby asks again (its
	# seat may have been freed meanwhile).
	if not is_host and state == State.LOBBY and peer == _host_peer():
		state = State.JOINING
		transport.send_to(peer, _hello())
	# A player we were missing is back: ask for (or offer) a resync.
	if (state == State.PLAYING or state == State.OVER) and _missing.has(peer):
		transport.send_to(peer, _hello())
	state_changed.emit()


func _on_peer_disconnected(peer: int) -> void:
	_connected.erase(peer)
	_strangers.erase(peer)
	if is_host and state == State.LOBBY:
		_free_lobby_seats(peer)
	if state == State.PLAYING and peer in members() and _owns_living(peer):
		_missing[peer] = true
		_update_paused()
	_kick_check()
	state_changed.emit()


## Host, lobby: a joiner left before the start; its seats (unless reserved
## for it at host()) are free again for a new joiner.
func _free_lobby_seats(peer: int) -> void:
	if peer == local_id():
		return
	var freed := false
	for i in range(session.get("seats", []).size()):
		if seat_owner(i) == peer and seat_kind(i) == HUMAN and not _reserved.has(i):
			session["seats"][i]["peer"] = ""
			freed = true
	if freed:
		transport.send_all({"t": Protocol.LOBBY, "session": session})
		lobby_changed.emit(session.duplicate(true))


## A peer this client listens to: a seat owner, or the lobby owner.
func _known_peer(peer: int) -> bool:
	return peer in members() or (peer == _host_peer() and peer >= 0)


## Seats owned by `peer`.
func _peer_seats(peer: int) -> Array:
	var out := []
	for i in range(session.get("seats", []).size()):
		if seat_owner(i) == peer:
			out.append(i)
	return out


## Host transport hook (EnetTransport relay): only seat owners' messages are
## relayed to the others; a stranger reaches the host alone (to say hello).
func _may_relay(from: int, _to: int, _msg: Dictionary) -> bool:
	return _known_peer(from)


## Host: cut a transport peer (it holds no seat).
func _cut(peer: int) -> void:
	_strangers.erase(peer)
	if peer != local_id() and transport.has_method("drop_peer"):
		transport.drop_peer(peer)


## Host: cut connected peers that never took a seat in time.
func _cut_strangers() -> void:
	if not is_host or _strangers.is_empty():
		return
	var now := Time.get_ticks_msec()
	for p in _strangers.keys():
		if _known_peer(p):
			_strangers.erase(p)
		elif now > int(_strangers[p]):
			push_warning("NetSession: cutting peer %d: it took no seat" % p)
			_cut(p)


func _on_message(from: int, msg: Dictionary) -> void:
	if state == State.FAILED:
		return
	var t := str(msg.get("t", ""))
	# Only seat owners (and the lobby owner) are heard, except a hello (to
	# join) and anything while joining (the seats are not known yet; each
	# handler checks the sender itself).
	var heard := t == Protocol.HELLO or _known_peer(from) or state == State.JOINING
	if not heard:
		push_warning("NetSession: ignoring %s from peer %d, who holds no seat" % [t.left(20), from])
		if is_host:
			_cut(from)
		return
	match t:
		Protocol.HELLO:
			_on_hello(from, msg)
		Protocol.REFUSE:
			_on_refuse(from, msg)
		Protocol.WELCOME:
			msg["_via"] = from
			_on_welcome(from, msg)
		Protocol.LOBBY:
			if state == State.LOBBY and not is_host and from == Protocol.peer_of(session.get("host")) \
					and typeof(msg.get("session")) == TYPE_DICTIONARY:
				session = msg["session"]
				lobby_changed.emit(session.duplicate(true))
				state_changed.emit()
		Protocol.START:
			_on_start(from, msg)
		Protocol.RESUMED:
			_on_resumed(from, msg)
		Protocol.KICK:
			_on_kick(from, msg)
		Protocol.KICK_ACK:
			_on_kick_ack(from, msg)
		Protocol.KICK_GO:
			_on_kick_go(from, msg)
		Protocol.BLAME:
			_on_blame(from, msg)
		_:
			if t in Protocol.INPUT_TYPES:
				_on_input(from, msg)
			else:
				push_warning("NetSession: ignoring unknown message type %s from peer %d" % [t.left(20), from])
	_advance()


func _on_hello(from: int, msg: Dictionary) -> void:
	var verr := Protocol.version_error(msg, local_versions)
	if state == State.LOBBY and is_host:
		if verr != "":
			transport.send_to(from, {"t": Protocol.REFUSE, "reason": verr})
			if not _known_peer(from):
				_cut(from)
			return
		var seat := -1
		for i in range(session["seats"].size()):
			if seat_owner(i) == from:
				seat = i
		if seat < 0:
			for i in range(session["seats"].size()):
				if session["seats"][i]["kind"] == HUMAN and str(session["seats"][i]["peer"]) == "":
					seat = i
					session["seats"][i]["peer"] = Protocol.peer_str(from)
					break
		if seat < 0:
			transport.send_to(from, {"t": Protocol.REFUSE, "reason": "The game is full"})
			_cut(from)
			return
		_strangers.erase(from)
		transport.send_to(from, {"t": Protocol.WELCOME, "session": session, "started": false})
		transport.send_all({"t": Protocol.LOBBY, "session": session})
		lobby_changed.emit(session.duplicate(true))
		state_changed.emit()
		return
	if state != State.PLAYING and state != State.OVER:
		return
	if _provider_for(from) != local_id():
		return
	if verr != "":
		transport.send_to(from, {"t": Protocol.REFUSE, "reason": verr})
		if is_host and not _known_peer(from):
			_cut(from)
		return
	if not (from in members()):
		transport.send_to(from, {"t": Protocol.REFUSE, "reason": "This game has already started"})
		if is_host:
			_cut(from)
		return
	var pool := []
	for k in _pool:
		pool.append(_pool[k])
	for k in _sealed:
		pool.append(_sealed[k])
	transport.send_to(from, {"t": Protocol.WELCOME, "session": session, "started": true,
		"log": Match.to_json_safe(m.actions), "pool": pool,
		"actions": m.actions.size(), "hash": m.state_hash()})


func _on_refuse(from: int, msg: Dictionary) -> void:
	if state != State.JOINING:
		return
	_fail("refused", "Join refused by peer %d: %s" % [from, str(msg.get("reason", "?")).left(300)])
	join_refused.emit(error)


func _on_welcome(from: int, msg: Dictionary) -> void:
	var s = msg.get("session")
	if typeof(s) != TYPE_DICTIONARY or typeof(s.get("seats")) != TYPE_ARRAY:
		return
	var verr := Protocol.version_error(s, local_versions)
	if state == State.JOINING:
		# A lobby admission comes from the lobby owner it names; a resync
		# from a seat owner of the game it describes.
		var started := bool(msg.get("started", false))
		if not started and from != Protocol.peer_of(s.get("host")):
			return
		if verr != "":
			_fail("refused", "Can't join: " + verr)
			join_refused.emit(error)
			return
		session = s
		if started:
			if typeof(msg.get("log")) != TYPE_ARRAY or (not (from in members()) and from != _host_peer()):
				session = {}
				return
			_begin_match(msg.get("log", []), msg)
		else:
			state = State.LOBBY
			lobby_changed.emit(session.duplicate(true))
			state_changed.emit()
		return
	if state != State.PLAYING and state != State.OVER:
		return
	if not bool(msg.get("started", false)) or not (from in members()):
		return
	if not _same_session(s):
		_violation("Peer %d sent a resync for a different game" % from, _peer_seats(from))
		return
	_resync(msg)


func _on_start(from: int, msg: Dictionary) -> void:
	if state != State.LOBBY or is_host or from != Protocol.peer_of(session.get("host")):
		return
	var s = msg.get("session")
	if typeof(s) != TYPE_DICTIONARY:
		return
	var verr := Protocol.version_error(s, local_versions)
	if verr != "":
		_fail("refused", "Can't play: " + verr)
		return
	session = s
	_begin_match([])


func _on_resumed(from: int, msg: Dictionary) -> void:
	if (state != State.PLAYING and state != State.OVER) or not (from in members()):
		return
	if _missing.erase(from):
		_update_paused()
	if Protocol.whole(msg.get("actions")) == m.actions.size() and str(msg.get("hash")) != m.state_hash() \
			and not _kicked_peer(from):
		_violation("Peer %d rejoined with a game state that differs from this client's (turn %d)" % [from, m.turn],
			_peer_seats(from))
		return
	for out in _live_outbox():
		transport.send_to(from, out)
	# A removal it may have missed: ask it to report (still collecting), or
	# tell it where the removal applied.
	if is_host and not _kick_host.is_empty() and not _kick_host["sent"]:
		transport.send_to(from, {"t": Protocol.KICK, "id": _kick_host["id"], "seat": _kick_host["seat"],
			"from": _kick_host["from"]})
	elif is_host and not _last_go.is_empty():
		transport.send_to(from, _last_go)


## Host: another client froze and names the seats it blames (shown to the
## lobby owner by reports(); not verified).
func _on_blame(from: int, msg: Dictionary) -> void:
	if not is_host or not (from in members()) or typeof(msg.get("seats")) != TYPE_ARRAY:
		return
	var seats := []
	for s in msg["seats"]:
		var i := Protocol.whole(s)
		if i >= 0 and i < session["seats"].size() and not (i in seats) and seats.size() < 6:
			seats.append(i)
	_reports[from] = {"seats": seats, "reason": str(msg.get("reason", "")).left(300)}
	state_changed.emit()


# ---------------------------------------------------------------- kick (lobby owner removes a player)

func _host_peer() -> int:
	return Protocol.peer_of(session.get("host"))


## Member: the host asks everyone to stop and report its position.
func _on_kick(from: int, msg: Dictionary) -> void:
	if from != _host_peer():
		push_warning("NetSession: ignoring a kick from peer %d, who is not the lobby owner" % from)
		return
	if (state != State.PLAYING and state != State.OVER) or m == null or is_host:
		return
	var id := str(msg.get("id", ""))
	var seat := Protocol.whole(msg.get("seat"))
	var from_i := Protocol.whole(msg.get("from"))
	if id == "" or seat < 0 or from_i < 1 or _kicks_done.has(id):
		return
	if not _kick.is_empty() and _kick["id"] != id and not _kick["go"].is_empty():
		_kick_next = msg  # the previous removal is still being applied here
		return
	if _kick.is_empty() or _kick["id"] != id:
		_kick = {"id": id, "seat": seat, "from": from_i, "go": {}}
		state_changed.emit()
	var log := []
	if m.actions.size() > from_i:
		log = Match.to_json_safe(m.actions.slice(from_i))
	transport.send_to(from, {"t": Protocol.KICK_ACK, "id": id, "peer": Protocol.peer_str(local_id()),
		"actions": m.actions.size(), "log": log})


## Host: a member's position (and its log entries past the kick's `from`).
func _on_kick_ack(from: int, msg: Dictionary) -> void:
	if not is_host or _kick_host.is_empty() or _kick_host["sent"]:
		return
	if str(msg.get("id", "")) != _kick_host["id"] or Protocol.peer_of(msg.get("peer")) != from:
		return
	if typeof(msg.get("log")) != TYPE_ARRAY or Protocol.whole(msg.get("actions")) < 0:
		return
	_kick_host["acks"][from] = msg
	_kick_check()


## Peers the host waits for before it names the removal point: connected
## members, except the target's owner when that is all it plays.
func _kick_awaited() -> Array:
	var out := []
	var target := seat_owner(int(_kick_host["seat"]))
	for p in members():
		if p == local_id() or not _connected.has(p):
			continue
		if p == target and not _owns_living_except(p, int(_kick_host["seat"])):
			continue
		out.append(p)
	return out


## Host: once every awaited member has reported, catch up as far as the
## reported logs go, but only with entries the host can verify from its own
## pool (the inputs it holds, their commitments and seat ownership), then
## tell everyone where the removal applies. An entry it can't verify (a
## forged one, or one whose input has not reached the host yet) stops the
## catch-up there; clients past that point rewind. kick_go only ever carries
## the host's own log.
func _kick_check() -> void:
	if not is_host or _kick_host.is_empty() or _kick_host["sent"] or state != State.PLAYING:
		return
	var awaited := _kick_awaited()
	for p in awaited:
		if not _kick_host["acks"].has(p):
			return
	var from_i: int = _kick_host["from"]
	var furthest: int = m.actions.size()
	var min_pos: int = m.actions.size()
	for p in awaited:
		var a: Dictionary = _kick_host["acks"][p]
		min_pos = mini(min_pos, Protocol.whole(a["actions"]))
		furthest = maxi(furthest, from_i + a["log"].size())
	while m.actions.size() < furthest and m.remove_player_error(int(_kick_host["seat"])) == "":
		var i: int = m.actions.size() - from_i
		var applied := false
		var why := ""
		for p in awaited:
			var log: Array = _kick_host["acks"][p]["log"]
			if i < 0 or i >= log.size():
				continue
			why = _verify_entry(log[i])
			if why != "":
				push_warning("NetSession: not taking peer %d's log entry %d for the removal: %s" % [p, from_i + i, why])
				continue
			var err := _apply_entry(log[i])
			if err != "":
				push_warning("NetSession: peer %d's log entry %d failed: %s" % [p, from_i + i, err])
				continue
			applied = true
			break
		if not applied:
			break
	var at: int = m.actions.size()
	var seat: int = _kick_host["seat"]
	var cancel: bool = m.remove_player_error(seat) != ""
	min_pos = clampi(min_pos, _previous_turn_start(), at)
	var go := {"t": Protocol.KICK_GO, "id": _kick_host["id"], "seat": seat, "at": at, "from": min_pos,
		"log": Match.to_json_safe(m.actions.slice(min_pos, at)), "cancel": cancel}
	_kick_host["sent"] = true
	_last_go = go
	transport.send_all(go)
	_kick["go"] = go


## Log index of the previous turn's start_turn (1 if none): how far back a
## kick_go's catch-up log reaches. Honest clients are never further behind
## (the next turn's seals wait for the previous turn's hashes).
func _previous_turn_start() -> int:
	var seen := 0
	for k in range(m.actions.size() - 1, 0, -1):
		if str(m.actions[k]["type"]) == "start_turn":
			seen += 1
			if seen == 2:
				return k
	return 1


## Host: "" if log entry `e` (from a member's kick_ack) is exactly the next
## engine input this client's own driver would apply from its own pool, else
## why not. Never trusts the entry's content beyond comparing it.
func _verify_entry(e) -> String:
	if typeof(e) != TYPE_DICTIONARY:
		return "not a log entry"
	var err: String = m.action_error(e)
	if err != "":
		return err
	_open_held()
	var type := str(e.get("type", ""))
	var p := Protocol.whole(e.get("player"))
	match type:
		"start_turn":
			return "" if _needs_start_turn() else "no turn to start"
		"end_turn":
			return "" if m.phase == Match.Phase.MARKET and m.current_shopper() < 0 else "shopping is not over"
		"resolve_turn":
			if m.phase == Match.Phase.PLANNING:
				if _needs_start_turn():
					return "the turn has not started"
				for s in _step_seats(Protocol.plan_step(m.turn)):
					if not _logged_this_turn("seal", s):
						return "a seal is missing"
			return ""
		"place":
			if p != m.current_placer():
				return "not this seat's turn to place"
			var q = _pool.get(Protocol.place_key(p))
			if q == null:
				return "no placement from that seat here"
			if not Protocol.same_entry(q["msg"]["cell"], e.get("pos")) or not Protocol.same_entry(q["msg"]["facing"], e.get("facing")):
				return "differs from the seat's placement"
		"seal":
			var id := Protocol.plan_step(m.turn)
			var seats := _step_seats(id)
			var next := -1
			for s in seats:
				if not _pool.has(Protocol.commit_key(id, s)) or not _pool.has(Protocol.seal_key(id, s)):
					return "a commit or seal is missing here"
				var why := _seal_check(id, s)
				if why != "":
					return why
				if next < 0 and not _logged_this_turn("seal", s):
					next = s
			if p != next:
				return "out of order"
			if not Protocol.same_entry(_pool[Protocol.seal_key(id, p)]["msg"]["filled"], e.get("filled")):
				return "differs from the seat's seal"
		"reveal_slot":
			var need: Array = m.reveal_needed()
			if need.is_empty() or p != need[0]:
				return "out of order"
			var id := Protocol.tick_step(m.turn, m.next_tick())
			for s in need:
				if not _pool.has(Protocol.slot_key(id, s)):
					return "a card of this tick is missing here"
				var why := _slot_check(id, s, m.next_tick())
				if why != "":
					return why
			if str(_pool[Protocol.slot_key(id, p)]["msg"]["card"]) != str(e.get("card")):
				return "differs from the seat's card"
		"disclose":
			var steals: Array = m.steals_needed()
			if steals.is_empty() or p != steals[0]:
				return "out of order"
			var id := Protocol.tick_step(m.turn, m.next_tick())
			var ep: int = m.removals_this_turn()
			for v in steals:
				var q = _pool.get(Protocol.disclose_key(id, v, ep))
				if q == null:
					return "a disclosure is missing here"
				var why: String = m.disclose_error(v, q["msg"]["cards"])
				if why != "":
					return why
			if not Protocol.same_entry(_pool[Protocol.disclose_key(id, p, ep)]["msg"]["cards"], e.get("cards")):
				return "differs from the seat's disclosure"
		"choice":
			var id := _choice_id()
			var next := -1
			var input := {}
			for s in _step_seats(id):
				if m.choice_for(s)["answered"]:
					continue
				var r := _checked_answer(id, s)
				if r["error"] != "":
					return r["error"]
				if next < 0:
					next = s
					input = r["input"]
			if p != next:
				return "out of order"
			if not Protocol.same_entry(Protocol.normalize_answer(e.get("answer")), input):
				return "differs from the seat's answer"
		"buy", "finish_shopping":
			var i: int = m.current_shopper()
			if p != i:
				return "not this seat's turn to shop"
			var q = _pool.get(Protocol.shop_key(m.turn, i, _shop_count(i)))
			if q == null:
				return "no such purchase here"
			var msg: Dictionary = q["msg"]
			if type == "buy":
				if str(msg["t"]) != Protocol.BUY or Protocol.whole(msg["row"]) != Protocol.whole(e.get("row")) \
						or str(msg["card"]) != str(e.get("card")):
					return "differs from the seat's purchase"
			elif str(msg["t"]) != Protocol.FINISH:
				return "differs from the seat's purchase"
		_:
			return "the lobby owner does not take %s entries from other clients" % type.left(20)
	return ""


## Member: where the removal applies.
func _on_kick_go(from: int, msg: Dictionary) -> void:
	if from != _host_peer():
		push_warning("NetSession: ignoring a kick from peer %d, who is not the lobby owner" % from)
		return
	if (state != State.PLAYING and state != State.OVER) or m == null:
		return
	var id := str(msg.get("id", ""))
	if id == "" or _kicks_done.has(id) or typeof(msg.get("log")) != TYPE_ARRAY:
		return
	var seat := Protocol.whole(msg.get("seat"))
	var at := Protocol.whole(msg.get("at"))
	var from_i := Protocol.whole(msg.get("from"))
	if seat < 0 or at < 1 or from_i < 1 or from_i > at or msg["log"].size() != at - from_i:
		_fail("violation", "Malformed kick_go from the lobby owner")
		protocol_violation.emit(error)
		return
	for i in range(from_i, mini(at, m.actions.size())):
		if not Protocol.same_entry(msg["log"][i - from_i], m.actions[i]):
			_desync(m.turn, "Desync found while removing a player: the lobby owner's log differs at entry %d" % i)
			return
	if state == State.OVER:
		_kicks_done[id] = true  # nothing left to remove
		return
	_kick = {"id": id, "seat": seat, "from": from_i, "go": msg}


## Apply a pending kick_go: catch up to `at` (one log entry per call), then
## remove the seat. True if anything changed. Runs even while paused or
## frozen (a removal of the missing player or of an offender is what ends
## the pause or the freeze). A cancel releases this client where it is.
func _kick_step() -> bool:
	if _kick.is_empty() or _kick["go"].is_empty():
		return false
	var go: Dictionary = _kick["go"]
	var at := Protocol.whole(go["at"])
	var from_i := Protocol.whole(go["from"])
	var seat := Protocol.whole(go["seat"])
	if bool(go.get("cancel", false)):
		_end_kick(seat, false)
		return true
	var size: int = m.actions.size()
	if size > at:
		var e: Dictionary = m.actions[at]
		if str(e["type"]) == "remove_player" and int(e["player"]) == seat:
			_end_kick(seat, false)  # already applied (it came with a resync log)
			return true
		# This client went past the removal point (it was not asked to stop):
		# rebuild the match up to it.
		var r := Match.replay(m.actions, null, at)
		if r["error"] != "":
			_desync(m.turn, "Can't rewind to the removal point: %s" % r["error"])
			return false
		m = r["match"]
		_after_replace(at)
		return true
	if size < at:
		if size < from_i:
			return false  # too far behind: wait for a resync
		var err := _apply_entry(go["log"][size - from_i])
		if err != "":
			_desync(m.turn, "Can't catch up to the removal point (entry %d): %s" % [size, err])
			return false
		return true
	var err: String = m.remove_player(seat)
	if err != "":
		_end_kick(seat, false)  # it sank on its own meanwhile
		return true
	_end_kick(seat, true)
	return true


func _end_kick(seat: int, applied: bool) -> void:
	_kicks_done[_kick["id"]] = true
	_kick = {}
	if is_host:
		_kick_host = {}
	_recompute_missing()
	if applied:
		_reports.clear()
		player_kicked.emit(seat)
		_unfreeze_if_cleared()
	state_changed.emit()
	if not _kick_next.is_empty():
		var nxt := _kick_next
		_kick_next = {}
		_on_kick(_host_peer(), nxt)


## m was replaced by a replay that shares its first `shared` log entries
## with the old match (a rewind to a removal point, or a resync log). Hashes
## of turns that did not end inside the shared part are void: drop them and
## this client's hash messages for them (a new hash for such a turn carries a
## new removal epoch, so it never conflicts with the old one).
func _after_replace(shared: int) -> void:
	var keep := {}
	for k in range(mini(shared, m.actions.size())):
		var a: Dictionary = m.actions[k]
		if str(a["type"]) == "end_turn":
			keep[int(a["turn"])] = true
	for t in hashes.keys():
		if not keep.has(t):
			hashes.erase(t)
			_hash_epochs.erase(t)
	var ob := []
	for msg in _outbox:
		if str(msg["t"]) == Protocol.HASH and not keep.has(Protocol.turn_of(msg)):
			continue
		ob.append(msg)
	_outbox = ob
	if not m.is_over():
		_over_emitted = false


# ---------------------------------------------------------------- inputs from the network

## Pool a game input, a state hash or a `sealed` check. via: the provider
## whose welcome relayed it (-1: it came from `from` directly); a bad relayed
## input is blamed on both.
func _on_input(from: int, msg: Dictionary, via: int = -1) -> void:
	if m == null:
		_queue_early(from, msg)
		return
	if not _known_peer(from):
		push_warning("NetSession: ignoring %s from peer %d, who holds no seat" % [str(msg.get("t")).left(20), from])
		return
	var suspects := _peer_seats(from)
	if via >= 0 and via != from:
		for s in _peer_seats(via):
			if not (s in suspects):
				suspects.append(s)
	var serr := Protocol.shape_error(msg)
	if serr != "":
		_violation("Malformed %s from peer %d: %s" % [str(msg.get("t")).left(20), from, serr], suspects)
		return
	msg = Protocol.strip(msg)
	var t := str(msg["t"])
	# Authenticity: only a seat's owner may speak for it (the host for bots).
	if t == Protocol.HASH or t == Protocol.SEALED:
		if Protocol.peer_of(msg["peer"]) != from:
			_violation("Peer %d sent a %s message in another peer's name" % [from, t], suspects)
			return
		if _kicked_peer(from):
			return  # a removed player's client may have run past the removal: not compared
	else:
		var seat := Protocol.whole(msg["seat"])
		if seat >= m.players.size():
			_violation("Peer %d sent an input for seat %d, which does not exist" % [from, seat], suspects)
			return
		if seat_owner(seat) != from:
			_violation("Peer %d sent an input for seat %d (%s), which it does not own" % [from, seat, _seat_name(seat)], suspects)
			return
	if _is_stale(msg) or _too_far(msg):
		return
	var key := Protocol.key_of(msg)
	var entry := {"from": from, "msg": msg}
	var old = _pool.get(key, _sealed.get(key))
	if old != null:
		if not Protocol.same_entry(old["msg"], msg):
			_violation("%s sent two different %s messages for the same step (%s)" % [_who(msg, from), t, key], suspects)
		return
	if t == Protocol.HASH:
		_pool[key] = entry
		_check_hash(Protocol.whole(msg["turn"]), from, str(msg["hash"]), Protocol.whole(msg["epoch"]))
		return
	if t in Protocol.SECRET_TYPES and not _may_open(msg):
		# A seal, answer or card can arrive before this client may open it
		# (delays, reordering): it is held unopened (not checked, applied or
		# shown) until its step is reached and every commit is in.
		_sealed[key] = entry
		return
	_pool[key] = entry
	state_changed.emit()


## Before the match exists: inputs that overtook the start (or a resync)
## wait here. Only from seat owners once the seats are known, at most
## MAX_EARLY_PER_PEER per peer and MAX_EARLY in all.
func _queue_early(from: int, msg: Dictionary) -> void:
	if state != State.JOINING and state != State.LOBBY:
		return
	if state == State.LOBBY and not _known_peer(from):
		return
	var n: int = _early_count.get(from, 0)
	if n >= MAX_EARLY_PER_PEER or _early.size() >= MAX_EARLY:
		push_warning("NetSession: dropping an early input from peer %d (queue full)" % from)
		return
	_early_count[from] = n + 1
	_early.append([from, msg])


## True for an input too far ahead to be honest (it would only grow memory):
## more than one turn ahead, or a removal epoch beyond the number of seats.
func _too_far(msg: Dictionary) -> bool:
	var t := str(msg["t"])
	if t == Protocol.PLACE:
		return false
	var far: bool = Protocol.turn_of(msg) > m.turn + 1
	if t == Protocol.HASH or t == Protocol.DISCLOSE:
		far = far or Protocol.whole(msg["epoch"]) > m.players.size()
	if far:
		push_warning("NetSession: dropping a %s for turn %d (this client is on turn %d)" % [t, Protocol.turn_of(msg), m.turn])
	return far


## Where this client is inside the current turn: placement -1, planning 0,
## revealing tick k 1 + 2k, choosing after tick t 2 + 2t, after the ticks 99.
func _stage() -> int:
	match m.phase:
		Match.Phase.PLACEMENT:
			return -1
		Match.Phase.PLANNING:
			return 99 if _needs_start_turn() else 0
		Match.Phase.REVEALING:
			return 1 + 2 * m.next_tick()
		Match.Phase.CHOOSING:
			return 2 * m.next_tick()
	return 99


## May a secret input (seal, answer reveal, slot card) be opened now? Only
## once its step is reached (or past) and, for seals and answers, every
## commit of the step is in.
func _may_open(msg: Dictionary) -> bool:
	var turn := Protocol.turn_of(msg)
	if turn != m.turn or _stage() == -1:
		return turn < m.turn
	var step := str(msg["step"])
	var st := Protocol.step_stage(step)
	var cur := _stage()
	if st != cur:
		return st < cur
	return Protocol.step_kind(step) == "tick" or _commits_complete(step)


## True for an input of a step this client has already completed.
func _is_stale(msg: Dictionary) -> bool:
	var t := str(msg["t"])
	if t == Protocol.HASH:
		return Protocol.whole(msg["turn"]) < m.turn - 2  # only the last turns are ever compared
	if t == Protocol.SEALED:
		return Protocol.whole(msg["turn"]) < m.turn
	if t == Protocol.DISCLOSE and Protocol.whole(msg["turn"]) == m.turn \
			and Protocol.whole(msg["epoch"]) < m.removals_this_turn():
		return true  # made before a removal reset this tick's disclosures
	if t == Protocol.PLACE:
		return m.phase != Match.Phase.PLACEMENT or Protocol.whole(msg["seat"]) < m.current_placer()
	var turn := Protocol.whole(msg["turn"])
	if turn != m.turn or m.phase == Match.Phase.PLACEMENT:
		return turn < m.turn
	if _needs_start_turn():
		return true
	if t == Protocol.BUY or t == Protocol.FINISH:
		return m.phase == Match.Phase.MARKET and Protocol.whole(msg["n"]) < _shop_count(Protocol.whole(msg["seat"]))
	if t == Protocol.COMMIT:
		return false  # slot commitments are needed until the turn ends
	return Protocol.step_stage(str(msg["step"])) < _stage()


# ---------------------------------------------------------------- the lockstep driver

func _begin_match(log: Array, welcome: Dictionary = {}) -> void:
	var n := int(session["player_count"])
	if log.is_empty():
		m = Match.create(n, str(session["map"]), _seed(), null, bool(session["manual_placement"]))
		m.use_turn_limit = bool(session["use_turn_limit"])
	else:
		var r := Match.replay(log)
		if r["error"] != "":
			_fail("desync", "Can't rebuild the game from the log: %s" % r["error"])
			return
		m = r["match"]
	var cfg: Dictionary = m.actions[0]
	if Protocol.vstr(cfg["seed"]) != str(session["seed"]) or str(cfg["map"]) != str(session["map"]) \
			or int(cfg["player_count"]) != n or bool(cfg["use_turn_limit"]) != bool(session["use_turn_limit"]):
		_fail("desync", "The game log does not belong to this session")
		return
	for i in local_seats():
		if seat_kind(i) != HUMAN and not _bots.has(i):
			_bots[i] = NetBots.make(seat_kind(i), _seed(), i)
	state = State.PLAYING
	_recompute_missing()
	if not welcome.is_empty():
		_merge_welcome(welcome)
	game_started.emit()
	var early := _early
	_early = []
	_early_count = {}
	for e in early:
		_on_input(e[0], e[1])
	if not welcome.is_empty():
		_after_resync(welcome)
	_advance()


## Mid-game welcome to a client that already has a match (it reconnected).
func _resync(msg: Dictionary) -> void:
	if typeof(msg.get("log")) != TYPE_ARRAY:
		return
	var theirs: Array = msg["log"]
	var ours: Array = m.actions
	var k := mini(theirs.size(), ours.size())
	var take_theirs := theirs.size() > ours.size()
	var shared := k
	for i in range(k):
		if not Protocol.same_entry(theirs[i], ours[i]):
			# A removal applied while this client was away (it had gone past
			# the removal point) is the lobby owner's call: take that log.
			if typeof(theirs[i]) == TYPE_DICTIONARY and str(theirs[i].get("type")) == "remove_player":
				take_theirs = true
				shared = i
				break
			_desync(m.turn, "Desync: the resync log differs from this client's at entry %d" % i)
			return
	if take_theirs:
		var kicked_before := kicked_seats()
		var r := Match.replay(theirs)
		if r["error"] != "":
			_desync(m.turn, "Can't replay the resync log: %s" % r["error"])
			return
		m = r["match"]
		_after_replace(shared)
		if m.is_over():
			state = State.PLAYING  # _advance() reports the end
		for seat in kicked_seats():
			if not (seat in kicked_before):
				player_kicked.emit(seat)  # removed while this client was away
	_recompute_missing()
	_merge_welcome(msg)
	_after_resync(msg)
	_advance()


func _merge_welcome(msg: Dictionary) -> void:
	var via := Protocol.whole(msg.get("_via"), -1)
	var pool = msg.get("pool", [])
	if typeof(pool) != TYPE_ARRAY:
		return
	for e in pool:
		if typeof(e) == TYPE_DICTIONARY and typeof(e.get("msg")) == TYPE_DICTIONARY:
			_on_input(Protocol.peer_of(e.get("from")), e["msg"], via)


func _after_resync(msg: Dictionary) -> void:
	if state == State.FAILED:
		return
	if Protocol.whole(msg.get("actions")) == m.actions.size() and str(msg.get("hash")) != m.state_hash():
		_desync(m.turn, "Desync on rejoin (turn %d): the replayed state differs from the provider's" % m.turn)
		return
	_backfill_hashes()
	transport.send_all({"t": Protocol.RESUMED, "peer": Protocol.peer_str(local_id()),
		"actions": m.actions.size(), "hash": m.state_hash()})
	for out in _live_outbox():
		transport.send_all(out)
	# The host came back during a removal: ask again (acks sent to it while
	# it was away were lost).
	if is_host and not _kick_host.is_empty() and not _kick_host["sent"]:
		_kick_host["acks"] = {}
		transport.send_all({"t": Protocol.KICK, "id": _kick_host["id"], "seat": _kick_host["seat"],
			"from": _kick_host["from"]})
	state_changed.emit()


## After a log replay: this client's hash for the last finished turn (needed
## by everyone's next hash gate), computed on a replay up to its clean-up.
func _backfill_hashes() -> void:
	for k in range(m.actions.size() - 1, 0, -1):
		var a: Dictionary = m.actions[k]
		if str(a["type"]) != "end_turn":
			continue
		var t := int(a["turn"])
		if not hashes.has(t):
			var r := Match.replay(m.actions, null, k + 1)
			if r["match"] != null:
				_record_hash(t, r["match"].state_hash(), k + 1, _removals(k + 1))
		return


func _advance() -> void:
	if _advancing:
		_again = true
		return
	_advancing = true
	var guard := 0
	while guard < 10000:
		guard += 1
		_again = false
		if state != State.PLAYING:
			break
		if _kick_step():
			continue
		if paused or not _kick.is_empty() or not _frozen.is_empty():
			break
		if not _step_once() and not _again:
			break
	_advancing = false
	_emit_requests()


## One move of the state machine: at most one engine input. True if anything changed.
func _step_once() -> bool:
	_open_held()
	match m.phase:
		Match.Phase.PLACEMENT:
			return _placement_step()
		Match.Phase.PLANNING:
			if _needs_start_turn():
				m.start_turn()
				_prune()
				turn_started.emit(m.turn)
				state_changed.emit()
				return true
			return _plan_step()
		Match.Phase.REVEALING:
			return _tick_step()
		Match.Phase.CHOOSING:
			return _choice_step()
		Match.Phase.MARKET:
			return _market_step()
		Match.Phase.GAME_OVER:
			if not hashes.has(m.turn):
				_record_hash(m.turn, m.state_hash())
			state = State.OVER
			if not _over_emitted:
				_over_emitted = true
				state_changed.emit()
				game_over.emit(m.winners())
			return false
	return false


func _placement_step() -> bool:
	var i: int = m.current_placer()
	var key := Protocol.place_key(i)
	if _pool.has(key):
		var msg: Dictionary = _pool[key]["msg"]
		var err: String = m.place_error(i, msg["cell"], msg["facing"])
		if err != "":
			_violation("Invalid placement for %s: %s" % [_seat_name(i), err], [i])
			return false
		m.place_ship(i, msg["cell"], msg["facing"])
		state_changed.emit()
		return true
	if _bots.has(i):
		var pick := NetBots.place(_bots[i], m, i, _seed())
		if pick.is_empty():
			_violation("%s has no legal hex to place on" % _seat_name(i))
			return false
		_send({"t": Protocol.PLACE, "seat": i, "cell": [pick[0].x, pick[0].y], "facing": pick[1]})
		return true
	return false


## Planning: every living seat commits its 3 slots; once all are in (and the
## previous turn's hash check passed) each seals (filled flags + the salts of
## its drift slots); then seal_plan() for each seat in order, and resolve_turn().
func _plan_step() -> bool:
	var id := Protocol.plan_step(m.turn)
	var seats := _step_seats(id)
	for s in seats:
		if _bots.has(s) and not _has(Protocol.commit_key(id, s)):
			_commit_plan(s, NetBots.plan(_bots[s], m, s, _seed()))
			return true
	for s in seats:
		if not _pool.has(Protocol.commit_key(id, s)):
			return false
	if not _hash_ok(m.turn - 1):
		return false
	for s in seats:
		if seat_owner(s) == local_id() and not _has(Protocol.seal_key(id, s)):
			var sec = _secrets.get("%s|%d" % [id, s])
			if sec == null:
				_lost(s, "plan")
				return false
			var filled := []
			var salts := []
			for k in range(3):
				filled.append(sec["plan"][k] != "")
				salts.append("" if sec["plan"][k] != "" else sec["salts"][k])
			_send({"t": Protocol.SEAL, "step": id, "turn": m.turn, "seat": s, "filled": filled, "salts": salts,
				"seen": _seen(id)})
			return true
	for s in seats:
		if not _pool.has(Protocol.seal_key(id, s)):
			return false
	for s in seats:
		var err := _seal_check(id, s)
		if err != "":
			_violation(err, _seal_suspects(id, s, err))
			return false
	match _sealed_gate(id, seats):
		"sent":
			return true
		"wait", "bad":
			return false
	for s in seats:
		if not _logged_this_turn("seal", s):
			m.seal_plan(s, _pool[Protocol.seal_key(id, s)]["msg"]["filled"])
			state_changed.emit()
			return true
	return _resolve()


## Every client lists the seals it holds (digests) in a `sealed` message
## and applies them only once every connected member's list agrees with its
## own: a seat that sealed differently towards different players is caught
## here, before anything is applied. "ok" | "sent" | "wait" | "bad".
func _sealed_gate(id: String, seats: Array) -> String:
	var mine := {}
	for s in seats:
		mine[str(s)] = Protocol.seal_digest(_pool[Protocol.seal_key(id, s)]["msg"])
	if not _pool.has(Protocol.sealed_key(m.turn, local_id())):
		_send({"t": Protocol.SEALED, "turn": m.turn, "peer": Protocol.peer_str(local_id()), "seals": mine})
		return "sent"
	for p in members():
		if p == local_id() or not _connected.has(p) or _kicked_peer(p):
			continue
		var q = _pool.get(Protocol.sealed_key(m.turn, p))
		if q == null:
			return "wait"
		for s in seats:
			if str(q["msg"]["seals"].get(str(s), "")) != mine[str(s)]:
				var who := [s]
				for x in _peer_seats(p):
					if not (x in who):
						who.append(x)
				_violation("The seal of %s for turn %d differs between clients: peer %d holds another one (%s sealed differently towards different players, or peer %d lied)" \
					% [_seat_name(s), m.turn, p, _seat_name(s), p], who)
				return "bad"
	return "ok"


## Who to blame for a failed seal check: a `seen` mismatch can be the
## sealer lying or another seat equivocating its commit.
func _seal_suspects(id: String, s: int, err: String) -> Array:
	var out := [s]
	if err.contains("saw different commits"):
		var seen: Dictionary = _pool[Protocol.seal_key(id, s)]["msg"]["seen"]
		for x in _step_seats(id):
			if str(seen.get(str(x), "")) != Protocol.seen_entry(_pool[Protocol.commit_key(id, x)]["msg"]) and not (x in out):
				out.append(x)
	return out


func _seal_check(id: String, s: int) -> String:
	var msg: Dictionary = _pool[Protocol.seal_key(id, s)]["msg"]
	var slots: Array = _pool[Protocol.commit_key(id, s)]["msg"]["slots"]
	for k in range(3):
		if not msg["filled"][k] and Protocol.slot_hash(id, s, k, "", str(msg["salts"][k])) != slots[k]:
			return "%s sealed slot %d as empty, which does not match its commit (turn %d)" % [_seat_name(s), k, m.turn]
	if not _seen_ok(id, msg["seen"]):
		return "%s saw different commits for turn %d (a peer sent different commits to different players)" % [_seat_name(s), m.turn]
	var err: String = m.seal_error(s, msg["filled"])
	if err != "":
		return "%s sealed an invalid plan (turn %d): %s" % [_seat_name(s), m.turn, err]
	return ""


## Revealing tick k: every seat in reveal_needed() sends its slot-k card and
## salt (checked against that slot's commitment); then every victim in
## steals_needed() discloses its losses; then resolve_turn().
func _tick_step() -> bool:
	var k: int = m.next_tick()
	var id := Protocol.tick_step(m.turn, k)
	var need: Array = m.reveal_needed()
	if not need.is_empty():
		for s in need:
			if seat_owner(s) == local_id() and not _has(Protocol.slot_key(id, s)):
				var sec := _slot_secret(s, k)
				if sec.is_empty():
					_lost(s, "slot %d" % k)
					return false
				_send({"t": Protocol.SLOT, "step": id, "turn": m.turn, "seat": s, "card": sec["card"], "salt": sec["salt"]})
				return true
		for s in need:
			if not _pool.has(Protocol.slot_key(id, s)):
				return false
		for s in need:
			var err := _slot_check(id, s, k)
			if err != "":
				_violation(err, [s])
				return false
		m.reveal_slot(need[0], _pool[Protocol.slot_key(id, need[0])]["msg"]["card"])
		state_changed.emit()
		return true
	var steals: Array = m.steals_needed()
	if not steals.is_empty():
		# Disclosures are keyed by the removal epoch: a removal while revealing
		# drops them all and the victims disclose again.
		var ep: int = m.removals_this_turn()
		for v in steals:
			if seat_owner(v) == local_id() and not _has(Protocol.disclose_key(id, v, ep)):
				var own := own_plan(v)
				if own.is_empty():
					_lost(v, "steal disclosure")
					return false
				_send({"t": Protocol.DISCLOSE, "step": id, "turn": m.turn, "seat": v, "epoch": ep,
					"cards": m.steal_disclosure(v, own)})
				return true
		for v in steals:
			if not _pool.has(Protocol.disclose_key(id, v, ep)):
				return false
		for v in steals:
			var err: String = m.disclose_error(v, _pool[Protocol.disclose_key(id, v, ep)]["msg"]["cards"])
			if err != "":
				_violation("%s sent an invalid steal disclosure (turn %d, tick %d): %s" % [_seat_name(v), m.turn, k + 1, err], [v])
				return false
		m.disclose_steal(steals[0], _pool[Protocol.disclose_key(id, steals[0], ep)]["msg"]["cards"])
		state_changed.emit()
		return true
	return _resolve()


func _slot_check(id: String, s: int, k: int) -> String:
	var msg: Dictionary = _pool[Protocol.slot_key(id, s)]["msg"]
	var src := _slot_source(s, k)
	if src.is_empty():
		return "%s revealed a card for tick %d with no commitment for it (turn %d)" % [_seat_name(s), k + 1, m.turn]
	if Protocol.slot_hash(src["step"], s, k, str(msg["card"]), str(msg["salt"])) != src["hash"]:
		return "%s revealed a card for tick %d that does not match its commit (turn %d)" % [_seat_name(s), k + 1, m.turn]
	var err: String = m.reveal_error(s, msg["card"])
	if err != "":
		return "%s revealed an invalid card for tick %d (turn %d): %s" % [_seat_name(s), k + 1, m.turn, err]
	return ""


## Change Orders after tick t: commit-reveal of {} / {"slot": s} for every
## seat with an open choice (each commit also carries the new slot
## commitment), then answer_choice() for each in order and resolve_turn().
func _choice_step() -> bool:
	var id := _choice_id()
	var seats := _step_seats(id)
	for s in seats:
		if _bots.has(s) and not _has(Protocol.commit_key(id, s)):
			var own := own_plan(s)
			if own.is_empty():
				_lost(s, "plan")
				return false
			_commit_choice(s, NetBots.answer(_bots[s], m, s, _seed(), own))
			return true
	for s in seats:
		if not _pool.has(Protocol.commit_key(id, s)):
			return false
	for s in seats:
		if seat_owner(s) == local_id() and not _has(Protocol.reveal_key(id, s)):
			var sec = _secrets.get("%s|%d" % [id, s])
			if sec == null:
				_lost(s, "Change Orders answer")
				return false
			_send({"t": Protocol.REVEAL, "step": id, "turn": m.turn, "seat": s, "input": sec["input"],
				"salt": sec["salt"], "seen": _seen(id)})
			return true
	for s in seats:
		if not _pool.has(Protocol.reveal_key(id, s)):
			return false
	var inputs := {}
	for s in seats:
		if m.choice_for(s)["answered"]:
			continue
		var r := _checked_answer(id, s)
		if r["error"] != "":
			_violation(r["error"], r["suspects"])
			return false
		inputs[s] = r["input"]
	for s in seats:
		if inputs.has(s):
			m.answer_choice(s, inputs[s])
			state_changed.emit()
			return true
	return _resolve()


## Seat s's pooled Change Orders reveal of step `id`, checked against its
## commit, its `seen` list and the rules: {"error", "suspects", "input"}.
func _checked_answer(id: String, s: int) -> Dictionary:
	var rev: Dictionary = _pool[Protocol.reveal_key(id, s)]["msg"]
	var input = Protocol.normalize_answer(rev["input"])
	if input == null:
		return {"error": "%s revealed a malformed Change Orders answer (turn %d)" % [_seat_name(s), m.turn], "suspects": [s], "input": {}}
	var want: String = _pool[Protocol.commit_key(id, s)]["msg"]["hash"]
	if Protocol.commit_hash(id, s, input, str(rev["salt"])) != want:
		return {"error": "%s revealed a Change Orders answer that does not match its commit (turn %d)" % [_seat_name(s), m.turn],
			"suspects": [s], "input": {}}
	if not _seen_ok(id, rev["seen"]):
		var who := [s]
		for x in _step_seats(id):
			if str(rev["seen"].get(str(x), "")) != Protocol.seen_entry(_pool[Protocol.commit_key(id, x)]["msg"]) and not (x in who):
				who.append(x)
		return {"error": "%s saw different commits for turn %d (a peer sent different commits to different players)" % [_seat_name(s), m.turn],
			"suspects": who, "input": {}}
	var err: String = m.answer_error(s, input)
	if err != "":
		return {"error": "%s revealed an invalid Change Orders answer (turn %d): %s" % [_seat_name(s), m.turn, err], "suspects": [s], "input": {}}
	return {"error": "", "suspects": [], "input": input}


## resolve_turn() once its inputs are all applied; emits the events.
func _resolve() -> bool:
	var vs := view_seat()
	var before: Dictionary = m.player_view(vs)
	var n: int = m.actions.size()
	var events: Array = m.resolve_turn()
	if m.actions.size() == n:
		_violation("The engine did not resolve turn %d although every input was in" % m.turn)
		return false
	events_ready.emit(Match.to_json_safe(m.events_for(vs, events)), before)
	state_changed.emit()
	return true


func _market_step() -> bool:
	var i: int = m.current_shopper()
	if i < 0:
		m.end_turn()
		_record_hash(m.turn, m.state_hash())
		state_changed.emit()
		return true
	var n := _shop_count(i)
	var key := Protocol.shop_key(m.turn, i, n)
	if _pool.has(key):
		var msg: Dictionary = _pool[key]["msg"]
		var err := ""
		if str(msg["t"]) == Protocol.BUY:
			err = m.apply_action({"type": "buy", "turn": m.turn, "player": i, "row": msg["row"], "card": msg["card"]})
		else:
			err = m.finish_shopping(i)
		if err != "":
			_violation("Invalid %s from %s (turn %d): %s" % [str(msg["t"]), _seat_name(i), m.turn, err], [i])
			return false
		state_changed.emit()
		return true
	if _bots.has(i):
		var rows := NetBots.shop(_bots[i], m, i)
		var turn: int = m.turn
		var c = m.clone()
		for k in range(rows.size()):
			var card: String = c.market_row[rows[k]]
			c.buy(i, rows[k])
			_send({"t": Protocol.BUY, "turn": turn, "seat": i, "n": n + k, "row": rows[k], "card": card})
		_send({"t": Protocol.FINISH, "turn": turn, "seat": i, "n": n + rows.size()})
		return true
	return false


## Apply one public log entry from another client's log (removal catch-up),
## with the side effects the driver would have: events, new turn, hash.
func _apply_entry(entry) -> String:
	if typeof(entry) != TYPE_DICTIONARY:
		return "not an entry"
	var vs := view_seat()
	var before: Dictionary = m.player_view(vs)
	var hs: int = m.history.size()
	var err: String = m.apply_action(entry)
	if err != "":
		return err
	match str(entry.get("type")):
		"resolve_turn":
			events_ready.emit(Match.to_json_safe(m.events_for(vs, m.history.slice(hs))), before)
		"start_turn":
			_prune()
			turn_started.emit(m.turn)
		"end_turn":
			_record_hash(m.turn, m.state_hash())
	state_changed.emit()
	return ""


# ---------------------------------------------------------------- helpers

func _has(key: String) -> bool:
	return _pool.has(key) or _sealed.has(key)


## Move held secret inputs whose step has been reached into the pool.
func _open_held() -> void:
	for key in _sealed.keys():
		if _may_open(_sealed[key]["msg"]):
			_pool[key] = _sealed[key]
			_sealed.erase(key)


## The commit step in progress ("T:plan" while planning, "T:choice:t" while
## choosing), else "".
func _current_commit_step() -> String:
	if m == null:
		return ""
	if m.phase == Match.Phase.PLANNING and not _needs_start_turn():
		return Protocol.plan_step(m.turn)
	if m.phase == Match.Phase.CHOOSING:
		return _choice_id()
	return ""


func _choice_id() -> String:
	return Protocol.choice_step(m.turn, m.next_tick() - 1)


## Seats that take part in a plan step (living players) or a choice step
## (players with a choice in this pause, answered or not).
func _step_seats(id: String) -> Array:
	var out := []
	if id == "" or m == null:
		return out
	if Protocol.step_kind(id) == "plan":
		for p in m.alive_players():
			out.append(p.index)
	elif Protocol.step_kind(id) == "choice":
		for i in range(m.players.size()):
			if not m.choice_for(i).is_empty():
				out.append(i)
	return out


func _commits_complete(step_id: String) -> bool:
	if step_id != _current_commit_step():
		return false
	for s in _step_seats(step_id):
		if not _pool.has(Protocol.commit_key(step_id, s)):
			return false
	return true


## {"<seat>": digest} of every commit of a step this client holds.
func _seen(id: String) -> Dictionary:
	var out := {}
	for s in range(m.players.size()):
		var c = _pool.get(Protocol.commit_key(id, s))
		if c != null:
			out[str(s)] = Protocol.seen_entry(c["msg"])
	return out


## A sender's `seen` list agrees with this client's commits: every seat of
## the step is listed with the same digest; extra seats are compared only
## when this client holds their commit, and never for a sunk or removed seat
## (its commit no longer matters: removing a seat that equivocated its
## commit lifts the mismatch).
func _seen_ok(id: String, seen: Dictionary) -> bool:
	for s in _step_seats(id):
		if str(seen.get(str(s), "")) != Protocol.seen_entry(_pool[Protocol.commit_key(id, s)]["msg"]):
			return false
	for k in seen:
		var i := int(k)
		if i < 0 or i >= m.players.size() or not m.players[i].alive:
			continue
		var c = _pool.get(Protocol.commit_key(id, i))
		if c != null and str(seen[k]) != Protocol.seen_entry(c["msg"]):
			return false
	return true


## Log entries since this turn's start_turn.
func _turn_actions() -> Array:
	var out := []
	for k in range(m.actions.size() - 1, 0, -1):
		var a: Dictionary = m.actions[k]
		var t := str(a["type"])
		if t == "start_turn" or t == "end_turn":
			break
		out.push_front(a)
	return out


func _logged_this_turn(type: String, player: int) -> bool:
	for a in _turn_actions():
		if str(a["type"]) == type and int(a["player"]) == player:
			return true
	return false


## The commitment slot k of `seat` must be revealed against this turn: the
## last Change Orders answer that refilled it, else the plan commit.
## {"step", "hash"}, or {} if this client does not hold it.
func _slot_source(seat: int, k: int) -> Dictionary:
	var step := Protocol.plan_step(m.turn)
	for a in _turn_actions():
		if str(a["type"]) == "choice" and int(a["player"]) == seat and Protocol.whole(a["answer"].get("slot")) == k:
			step = Protocol.choice_step(m.turn, int(a["tick"]))
	var c = _pool.get(Protocol.commit_key(step, seat))
	if c == null:
		return {}
	var h = c["msg"]["slots"][k] if Protocol.step_kind(step) == "plan" else c["msg"]["slot"]
	return {"step": step, "hash": str(h)}


## A local seat's card and salt for slot k this turn, or {} if lost.
func _slot_secret(seat: int, k: int) -> Dictionary:
	var step := Protocol.plan_step(m.turn)
	for a in _turn_actions():
		if str(a["type"]) == "choice" and int(a["player"]) == seat and Protocol.whole(a["answer"].get("slot")) == k:
			step = Protocol.choice_step(m.turn, int(a["tick"]))
	var sec = _secrets.get("%s|%d" % [step, seat])
	if sec == null:
		return {}
	if Protocol.step_kind(step) == "plan":
		return {"card": sec["plan"][k], "salt": sec["salts"][k]}
	return {"card": sec["card"], "salt": sec["slot_salt"]}


## True when the match waits in PLANNING for start_turn() (after placement or
## clean-up; a removal in between does not count).
func _needs_start_turn() -> bool:
	if m.phase != Match.Phase.PLANNING:
		return false
	for k in range(m.actions.size() - 1, -1, -1):
		var t := str(m.actions[k]["type"])
		if t != "remove_player":
			return t in ["config", "place", "end_turn"]
	return true


func _commit_plan(seat: int, plan: Array) -> void:
	var id := Protocol.plan_step(m.turn)
	var salts := []
	var slots := []
	for k in range(3):
		salts.append(Protocol.new_salt())
		slots.append(Protocol.slot_hash(id, seat, k, plan[k], salts[k]))
	_secrets["%s|%d" % [id, seat]] = {"plan": plan.duplicate(), "salts": salts}
	_send({"t": Protocol.COMMIT, "step": id, "turn": m.turn, "seat": seat, "slots": slots})


## full: {} or {"slot": s, "card": id}. The answer commit names only the
## slot; the card is a new slot commitment (a decline commits to nothing
## that is ever opened, so the two look alike).
func _commit_choice(seat: int, full: Dictionary) -> void:
	var id := _choice_id()
	var input := {} if full.is_empty() else {"slot": int(full["slot"])}
	var card := "" if full.is_empty() else str(full["card"])
	var salt := Protocol.new_salt()
	var slot_salt := Protocol.new_salt()
	_secrets["%s|%d" % [id, seat]] = {"input": input, "salt": salt, "card": card, "slot_salt": slot_salt}
	_send({"t": Protocol.COMMIT, "step": id, "turn": m.turn, "seat": seat,
		"hash": Protocol.commit_hash(id, seat, input, salt),
		"slot": Protocol.slot_hash(id, seat, int(input.get("slot", 0)), card, slot_salt)})


func _answer_error(seat: int, ans: Dictionary) -> String:
	if ans.is_empty():
		return m.answer_error(seat, {})
	if ans.size() != 2 or not ans.has("slot") or not ans.has("card") or not Protocol.is_whole(ans["slot"]) \
			or typeof(ans["card"]) != TYPE_STRING:
		return "Answer must be {} or {\"slot\": s, \"card\": id}"
	var opts := choice_options(seat)
	if opts.is_empty():
		return "No choice to answer"
	if not (Protocol.whole(ans["slot"]) in opts["slots"]):
		return "Can only re-plan a later slot"
	if not (ans["card"] in opts["cards"]):
		return "Card is not in hand (or is already planned)"
	return m.answer_error(seat, {"slot": Protocol.whole(ans["slot"])})


## Broadcast an input this client authored and pool it locally.
func _send(msg: Dictionary) -> void:
	transport.send_all(msg)
	_outbox.append(msg)
	if str(msg["t"]) != Protocol.HASH:
		_pool[Protocol.key_of(msg)] = {"from": local_id(), "msg": msg}
	state_changed.emit()


## Buys + finish already applied for `seat` this turn (its next sequence number).
func _shop_count(seat: int) -> int:
	var n := 0
	for k in range(m.actions.size() - 1, -1, -1):
		var a: Dictionary = m.actions[k]
		var t := str(a["type"])
		if t == "start_turn" or t == "end_turn" or t == "config":
			break
		if (t == "buy" or t == "finish_shopping") and int(a["player"]) == seat:
			n += 1
	return n


## actions: the log size the hash was taken at (default: now); epoch: the
## removals in the log at that point (default: now). A resent or backfilled
## hash must carry the original values, or it differs from the first copy.
func _record_hash(turn: int, h: String, actions: int = -1, epoch: int = -1) -> void:
	if epoch < 0:
		epoch = _removals()
	hashes[turn] = h
	_hash_epochs[turn] = epoch
	_send({"t": Protocol.HASH, "turn": turn, "peer": Protocol.peer_str(local_id()), "hash": h,
		"actions": m.actions.size() if actions < 0 else actions, "epoch": epoch})
	var got: Dictionary = _peer_hashes.get(turn, {})
	for p in got:
		if got[p].has(epoch):
			_check_hash(turn, p, got[p][epoch], epoch)


## Hashes are compared only between clients at the same removal epoch (a
## client that rewound to a removal point hashes that turn again).
func _check_hash(turn: int, peer: int, h: String, epoch: int) -> void:
	if not _peer_hashes.has(turn):
		_peer_hashes[turn] = {}
	if not _peer_hashes[turn].has(peer):
		_peer_hashes[turn][peer] = {}
	_peer_hashes[turn][peer][epoch] = h
	if _kicked_peer(peer):
		return  # a removed player's client may have been past the removal point
	if hashes.has(turn) and int(_hash_epochs.get(turn, -1)) == epoch and hashes[turn] != h and state != State.FAILED:
		_desync(turn, "Desync detected after turn %d: peer %d's game state differs from this client's" % [turn, peer])


## Every connected member (removed players aside) has reported its hash for
## `turn`, at this client's epoch for it.
func _hash_ok(turn: int) -> bool:
	if turn <= 0:
		return true
	if not hashes.has(turn):
		return false
	var got: Dictionary = _peer_hashes.get(turn, {})
	var ep: int = _hash_epochs.get(turn, -1)
	for p in members():
		if p != local_id() and _connected.has(p) and not got.get(p, {}).has(ep) and not _kicked_peer(p):
			return false
	return true


## remove_player entries in the first `upto` log entries (default: all).
func _removals(upto: int = -1) -> int:
	var n := 0
	var end: int = m.actions.size() if upto < 0 else mini(upto, m.actions.size())
	for k in range(end):
		if str(m.actions[k]["type"]) == "remove_player":
			n += 1
	return n


## A peer whose seats are all sunk and at least one of them was removed.
func _kicked_peer(peer: int) -> bool:
	if m == null or _owns_living(peer):
		return false
	var kicked := kicked_seats()
	for i in range(session.get("seats", []).size()):
		if seat_owner(i) == peer and i in kicked:
			return true
	return false


func _hello() -> Dictionary:
	var h := local_versions.duplicate()
	h["t"] = Protocol.HELLO
	return h


## Who answers a (re)joining peer: the host if it is here, else the
## lowest-numbered connected member.
func _provider_for(joiner: int) -> int:
	var host := _host_peer()
	if host != joiner and (host == local_id() or _connected.has(host)):
		return host
	var best := -1
	for p in members():
		if p == joiner or not (p == local_id() or _connected.has(p)):
			continue
		if best < 0 or p < best:
			best = p
	return best


func _owns_living(peer: int) -> bool:
	return _owns_living_except(peer, -1)


func _owns_living_except(peer: int, seat: int) -> bool:
	for i in range(session.get("seats", []).size()):
		if i != seat and seat_owner(i) == peer and (m == null or m.players[i].alive):
			return true
	return false


func _recompute_missing() -> void:
	_missing.clear()
	if m != null and not m.is_over():
		for p in members():
			if p != local_id() and not _connected.has(p) and _owns_living(p):
				_missing[p] = true
	_update_paused()


func _update_paused() -> void:
	var now := not _missing.is_empty()
	if now != paused:
		paused = now
		paused_changed.emit(paused, missing_peers())
		state_changed.emit()
	elif paused:
		paused_changed.emit(paused, missing_peers())


## Input messages that may still be needed by someone (current and later steps).
func _live_outbox() -> Array:
	var out := []
	for msg in _outbox:
		var t := str(msg["t"])
		if t == Protocol.PLACE:
			if m.phase == Match.Phase.PLACEMENT:
				out.append(msg)
		elif Protocol.turn_of(msg) >= m.turn - 1:
			out.append(msg)
	return out


## Drop pool entries, secrets and outbox messages of turns before the last one.
func _prune() -> void:
	var keep_from: int = m.turn - 1
	for d in [_pool, _sealed]:
		for k in d.keys():
			var msg: Dictionary = d[k]["msg"]
			if str(msg["t"]) == Protocol.PLACE or Protocol.turn_of(msg) < keep_from:
				d.erase(k)
	for k in _secrets.keys():
		if k.split(":")[0].to_int() < m.turn:
			_secrets.erase(k)
	var ob := []
	for msg in _outbox:
		if str(msg["t"]) != Protocol.PLACE and Protocol.turn_of(msg) >= keep_from:
			ob.append(msg)
	_outbox = ob
	for t in _peer_hashes.keys():
		if t < m.turn - 2:
			_peer_hashes.erase(t)


func _same_session(s: Dictionary) -> bool:
	for k in ["seed", "map", "player_count", "use_turn_limit", "manual_placement", "host"]:
		if Protocol.vstr(s.get(k)) != Protocol.vstr(session.get(k)):
			return false
	if s["seats"].size() != session["seats"].size():
		return false
	for i in range(s["seats"].size()):
		if str(s["seats"][i].get("kind")) != str(session["seats"][i]["kind"]) \
				or Protocol.peer_of(s["seats"][i].get("peer")) != seat_owner(i):
			return false
	return true


func _seed() -> int:
	return str(session["seed"]).to_int()


func _seat_arg(seat: int) -> int:
	return view_seat() if seat < 0 else seat


func _input_error(seat: int, kind: String) -> String:
	if state != State.PLAYING or m == null:
		return "The game is not running"
	if not _frozen.is_empty():
		return "The game is frozen: " + freeze_reason()
	if paused:
		return "The game is paused: waiting for a player to reconnect"
	if seat < 0 or seat_owner(seat) != local_id() or seat_kind(seat) != HUMAN:
		return "Not a seat you play"
	var need := input_needed(seat)
	if need != kind:
		match kind:
			"place":
				return "Not your turn to place"
			"plan":
				if not m.players[seat].alive:
					return "Your Flagship is sunk"
				return "Already locked in" if m.phase == Match.Phase.PLANNING else "Not the planning phase"
			"choice":
				return "No choice to answer"
			"shop":
				return "Not your turn to shop"
	return ""


func _seat_name(seat: int) -> String:
	if m != null and seat >= 0 and seat < m.players.size():
		return "seat %d (%s)" % [seat, m.players[seat].color]
	return "seat %d" % seat


func _who(msg: Dictionary, from: int) -> String:
	return _seat_name(Protocol.whole(msg["seat"])) if msg.has("seat") else "peer %d" % from


func _emit_requests() -> void:
	if session.is_empty():
		return
	for s in local_human_seats():
		var k := input_needed(s)
		if _requested.get(s, "") != k:
			_requested[s] = k
			if k != "":
				input_requested.emit(k, s)


## This client can't reveal its own seat's sealed input: it freezes (the
## others wait for that seat) until the lobby owner removes the seat; then
## it watches.
func _lost(seat: int, what: String) -> void:
	_freeze("secret_lost", "Can't reveal %s's %s: it was committed by an earlier run of this client and its secret is lost (store export_secrets() and import_secrets() on restart)" % [_seat_name(seat), what], [seat])


## A protocol violation (D3). `seats`: the suspects (the seat that sent the
## bad input, or two seats when either may have lied). The game freezes on
## this client until the lobby owner removes one of them; nothing that
## failed a check is applied, so the others stay in step. With no seats
## (an internal failure) the game stops for good. A violation that only
## names seats already out is ignored (their inputs no longer matter).
func _violation(message: String, seats: Array = []) -> void:
	if state == State.FAILED:
		return
	if seats.is_empty():
		push_warning("NetSession protocol violation: " + message)
		_fail("violation", message)
		protocol_violation.emit(message)
		return
	var live := []
	for s in seats:
		if m != null and s >= 0 and s < m.players.size() and m.players[s].alive and not (s in live):
			live.append(s)
	if live.is_empty():
		push_warning("NetSession: ignoring a violation by a seat that is out: " + message)
		return
	_freeze("violation", message, live)
	protocol_violation.emit(message)


func _freeze(kind: String, reason: String, seats: Array) -> void:
	var changed := false
	if _frozen.is_empty():
		_frozen = {"kind": kind, "reason": reason, "seats": []}
		changed = true
	for s in seats:
		if not (s in _frozen["seats"]):
			_frozen["seats"].append(s)
			changed = true
	if not changed:
		return
	push_warning("NetSession: game frozen (%s): %s" % [kind, reason])
	if not is_host and _host_peer() >= 0:
		transport.send_to(_host_peer(), {"t": Protocol.BLAME, "seats": offender_seats(), "reason": reason.left(300)})
	frozen_changed.emit(true, offender_seats(), freeze_reason())
	state_changed.emit()


## After a removal: the freeze lifts once one of the suspects is out. The
## driver then checks again (and freezes again if something is still wrong).
func _unfreeze_if_cleared() -> void:
	if _frozen.is_empty():
		return
	for s in _frozen["seats"]:
		if not m.players[s].alive:
			_frozen = {}
			frozen_changed.emit(false, [], "")
			state_changed.emit()
			return


func _desync(turn: int, message: String) -> void:
	if state == State.FAILED:
		return
	push_warning("NetSession: " + message)
	_fail("desync", message)
	desync_detected.emit(turn, message)


func _fail(kind: String, message: String) -> void:
	if state == State.FAILED:
		return
	state = State.FAILED
	error_kind = kind
	error = message
	state_changed.emit()
