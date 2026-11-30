extends RefCounted
## One client of a live online game (M4 N1): deterministic lockstep over a
## Transport. Every client runs the same Match from the same session config
## and applies the same inputs in engine order; secret inputs (plans, Change
## Orders answers) use commit-reveal. Transport-agnostic (LoopbackTransport
## in tests, SteamTransport in N2). Protocol: docs/ARCHITECTURE.md, "Online
## play (lockstep)".
## Use via: const NetSession = preload("res://scripts/net/net_session.gd")
##
##   host:   var s = NetSession.new(transport); s.host(cfg); ... s.start_game()
##   others: var s = NetSession.new(transport); s.join()
##   every frame: s.poll()
##   inputs for the local seat(s): place(cell, facing), submit_plan(plan),
##   answer(answer), buy(row), finish_shopping() -> "" or an error
##
## `m` is the local Match: read it for previews (m.preview_plan) but show
## players only view() / m.player_view(seat): once a step is revealed, `m`
## holds every player's plan (that is what lockstep means), and UI code must
## never change it. Bot seats are run by the host's session.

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
## A turn segment resolved. `events` are filtered for view_seat(); `before`
## is player_view(view_seat()) from before them, for playback.
signal events_ready(events: Array, before: Dictionary)
signal turn_started(turn: int)
## paused: a player who still has a ship afloat lost the connection.
## missing: their peer ids. Nothing advances while paused.
signal paused_changed(paused: bool, missing: Array)
signal desync_detected(turn: int, message: String)
signal protocol_violation(message: String)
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
## Why the game stopped ("" while fine). error_kind: "refused" | "desync" |
## "violation" | "secret_lost".
var error := ""
var error_kind := ""
## Versions this client announces (tests may change them).
var local_versions: Dictionary = Protocol.local_versions()
## turn -> this client's Match.state_hash() after that turn's clean-up (or at
## game over). Read-only.
var hashes: Dictionary = {}

var _bots := {}          # seat -> bot object (seats this client runs)
var _pool := {}          # key -> {"from": peer, "msg": Dictionary} (opened inputs)
var _sealed := {}        # key -> {"from", "msg"}: reveals held unopened (see _on_input)
var _secrets := {}       # "<step>|<seat>" -> {"input", "salt"} (this client's own)
var _outbox: Array = []  # input messages this client authored (resent after a rejoin)
var _peer_hashes := {}   # turn -> {peer: hash}
var _connected := {}     # peer -> true
var _missing := {}       # peer -> true: members with a ship afloat who are not connected
var _early: Array = []   # [from, msg] inputs received before the match exists
var _requested := {}     # seat -> last kind emitted by input_requested
var _advancing := false
var _again := false
var _over_emitted := false


func _init(t) -> void:
	transport = t
	transport.message_received.connect(_on_message)
	transport.peer_connected.connect(_on_peer_connected)
	transport.peer_disconnected.connect(_on_peer_disconnected)
	for p in transport.peers():
		_connected[p] = true


func local_id() -> int:
	return transport.local_id()


## Deliver network events and advance. Call every frame.
func poll() -> void:
	transport.poll()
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


## Lock in a local seat's plan (3 card ids, "" = drift). Sends only the
## commit; the plan itself is revealed once every player has locked in. A
## locked-in plan can't be changed.
func submit_plan(plan: Array, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "plan")
	if err != "":
		return err
	var p = Protocol.normalize_input("plan", plan)
	if p == null:
		return "Plan needs exactly 3 slots of card ids or \"\""
	err = m.plan_error(seat, p)
	if err != "":
		return err
	_commit(_current_step(), seat, p)
	_advance()
	return ""


## Answer a local seat's Change Orders choice ({} = decline, or
## {"slot": s, "card": id}). Sent as a commit like a plan.
func answer(ans: Dictionary, seat: int = -1) -> String:
	seat = _seat_arg(seat)
	var err := _input_error(seat, "choice")
	if err != "":
		return err
	var a = Protocol.normalize_input("choice", ans)
	if a == null:
		return "Answer must be {} or {\"slot\": s, \"card\": id}"
	err = m.answer_error(seat, a)
	if err != "":
		return err
	_commit(_current_step(), seat, a)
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


# ---------------------------------------------------------------- state for the UI

## "idle" | "joining" | "lobby" | "placement" | "planning" | "choosing" |
## "shopping" | "over" | "failed".
func phase() -> String:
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


## The match as `seat` may see it (default: view_seat()).
func view(seat: int = -2) -> Dictionary:
	if m == null:
		return {}
	return m.player_view(view_seat() if seat == -2 else seat)


## What a local human seat must do now: "" | "place" | "plan" | "choice" | "shop".
func input_needed(seat: int = -1) -> String:
	seat = _seat_arg(seat)
	if state != State.PLAYING or paused or m == null or seat < 0:
		return ""
	if seat_owner(seat) != local_id() or seat_kind(seat) != HUMAN:
		return ""
	match m.phase:
		Match.Phase.PLACEMENT:
			if m.current_placer() == seat and not _pool.has(Protocol.place_key(seat)):
				return "place"
		Match.Phase.PLANNING, Match.Phase.CHOOSING:
			if _needs_start_turn():
				return ""
			var step := _current_step()
			if seat in step["seats"] and not _pool.has(Protocol.commit_key(step["id"], seat)):
				return "plan" if step["kind"] == "plan" else "choice"
		Match.Phase.MARKET:
			if m.current_shopper() == seat and not _pool.has(Protocol.shop_key(m.turn, seat, _shop_count(seat))):
				return "shop"
	return ""


## Seats that have locked in (committed) in the current plan / choice step.
func locked_in() -> Array:
	var out := []
	var step := _current_step()
	for s in step.get("seats", []):
		if _pool.has(Protocol.commit_key(step["id"], s)):
			out.append(s)
	return out


## Seats the game is waiting for now (to place, lock in, reveal or shop).
func waiting_for() -> Array:
	if state != State.PLAYING or m == null:
		return []
	match m.phase:
		Match.Phase.PLACEMENT:
			return [m.current_placer()]
		Match.Phase.MARKET:
			return [m.current_shopper()] if m.current_shopper() >= 0 else []
	var step := _current_step()
	var out := []
	for s in step.get("seats", []):
		if not _pool.has(Protocol.commit_key(step["id"], s)):
			out.append(s)
	if out.is_empty():
		for s in step.get("seats", []):
			if not _pool.has(Protocol.reveal_key(step["id"], s)):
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


## This client's own unrevealed secrets, so a client that restarts mid-step
## can still reveal what it committed (store them locally, never send them).
func export_secrets() -> Dictionary:
	return _secrets.duplicate(true)


func import_secrets(s: Dictionary) -> void:
	for k in s:
		_secrets[k] = s[k].duplicate(true)


# ---------------------------------------------------------------- network events

func _on_peer_connected(peer: int) -> void:
	_connected[peer] = true
	# A player we were missing is back: ask for (or offer) a resync.
	if (state == State.PLAYING or state == State.OVER) and _missing.has(peer):
		transport.send_to(peer, _hello())
	state_changed.emit()


func _on_peer_disconnected(peer: int) -> void:
	_connected.erase(peer)
	if state == State.PLAYING and peer in members() and _owns_living(peer):
		_missing[peer] = true
		_update_paused()
	state_changed.emit()


func _on_message(from: int, msg: Dictionary) -> void:
	if state == State.FAILED:
		return
	var t := str(msg.get("t", ""))
	match t:
		Protocol.HELLO:
			_on_hello(from, msg)
		Protocol.REFUSE:
			_on_refuse(from, msg)
		Protocol.WELCOME:
			_on_welcome(from, msg)
		Protocol.LOBBY:
			if state == State.LOBBY and not is_host and from == Protocol.peer_of(session.get("host")):
				session = msg.get("session", session)
				lobby_changed.emit(session.duplicate(true))
				state_changed.emit()
		Protocol.START:
			_on_start(from, msg)
		Protocol.RESUMED:
			_on_resumed(from, msg)
		_:
			if t in Protocol.INPUT_TYPES:
				_on_input(from, msg, false)
			else:
				push_warning("NetSession: ignoring unknown message type %s from peer %d" % [t, from])
	_advance()


func _on_hello(from: int, msg: Dictionary) -> void:
	var verr := Protocol.version_error(msg, local_versions)
	if state == State.LOBBY and is_host:
		if verr != "":
			transport.send_to(from, {"t": Protocol.REFUSE, "reason": verr})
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
			return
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
		return
	if not (from in members()):
		transport.send_to(from, {"t": Protocol.REFUSE, "reason": "This game has already started"})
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
	_fail("refused", "Join refused by peer %d: %s" % [from, str(msg.get("reason", "?"))])
	join_refused.emit(error)


func _on_welcome(from: int, msg: Dictionary) -> void:
	var s = msg.get("session")
	if typeof(s) != TYPE_DICTIONARY or typeof(s.get("seats")) != TYPE_ARRAY:
		return
	var verr := Protocol.version_error(s, local_versions)
	if state == State.JOINING:
		if verr != "":
			_fail("refused", "Can't join: " + verr)
			join_refused.emit(error)
			return
		session = s
		if bool(msg.get("started", false)):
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
		_violation("Peer %d sent a resync for a different game" % from)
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
	if Protocol.whole(msg.get("actions")) == m.actions.size() and str(msg.get("hash")) != m.state_hash():
		_desync(m.turn, "Desync after peer %d rejoined (turn %d): its replayed state differs from this client's" % [from, m.turn])
		return
	for out in _live_outbox():
		transport.send_to(from, out)


# ---------------------------------------------------------------- inputs from the network

## Pool a game input (commit, reveal, place, buy, finish) or a state hash.
## relay: it came inside a welcome (the original sender is recorded there).
func _on_input(from: int, msg: Dictionary, relay: bool) -> void:
	if m == null:
		_early.append([from, msg])
		return
	var serr := Protocol.shape_error(msg)
	if serr != "":
		_violation("Malformed %s from peer %d: %s" % [str(msg.get("t")), from, serr])
		return
	var t := str(msg["t"])
	# Authenticity: only a seat's owner may speak for it (the host for bots).
	if t == Protocol.HASH:
		if Protocol.peer_of(msg["peer"]) != from:
			_violation("Peer %d sent a state hash in another peer's name" % from)
			return
	else:
		var seat := Protocol.whole(msg["seat"])
		if seat >= m.players.size():
			_violation("Peer %d sent an input for seat %d, which does not exist" % [from, seat])
			return
		if seat_owner(seat) != from:
			_violation("Peer %d sent an input for seat %d (%s), which it does not own" % [from, seat, _seat_name(seat)])
			return
	if _is_stale(msg):
		return
	var key := Protocol.key_of(msg)
	var entry := {"from": from, "msg": msg}
	var old = _pool.get(key, _sealed.get(key))
	if old != null:
		if Protocol.sig(old["msg"]) != Protocol.sig(msg):
			_violation("%s sent two different %s messages for the same step (%s)" % [_who(msg, from), t, key])
		return
	if t == Protocol.HASH:
		_pool[key] = entry
		_check_hash(Protocol.whole(msg["turn"]), from, str(msg["hash"]))
		return
	if t == Protocol.REVEAL and not _commits_complete(str(msg["step"])):
		# A reveal can arrive before this client has every commit of its step
		# (delays, reordering). It is held unopened: not parsed, checked,
		# applied or shown until all commits are in (see _secret_step()).
		_sealed[key] = entry
		return
	_pool[key] = entry
	state_changed.emit()


## True for an input of a step this client has already completed.
func _is_stale(msg: Dictionary) -> bool:
	var t := str(msg["t"])
	if t == Protocol.HASH:
		return false
	if t == Protocol.PLACE:
		return m.phase != Match.Phase.PLACEMENT or Protocol.whole(msg["seat"]) < m.current_placer()
	var turn := Protocol.whole(msg["turn"])
	if turn < m.turn:
		return true
	if turn > m.turn:
		return false
	if t == Protocol.BUY or t == Protocol.FINISH:
		return Protocol.whole(msg["n"]) < _shop_count(Protocol.whole(msg["seat"]))
	var step := str(msg["step"])
	if step == Protocol.plan_step(m.turn):
		return m.phase != Match.Phase.PLANNING or _needs_start_turn()
	if Protocol.step_kind(step) == "choice":
		var tick := step.split(":")[2].to_int()
		if m.phase == Match.Phase.CHOOSING:
			return tick < _current_tick()
		return m.phase != Match.Phase.PLANNING  # the turn has gone past every pause
	return false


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
	for e in early:
		_on_input(e[0], e[1], false)
	if not welcome.is_empty():
		_after_resync(welcome)
	_advance()


## Mid-game welcome to a client that already has a match (it reconnected).
func _resync(msg: Dictionary) -> void:
	var theirs: Array = msg.get("log", [])
	var ours: Array = m.actions
	var k := mini(theirs.size(), ours.size())
	for i in range(k):
		if not Protocol.same_entry(theirs[i], ours[i]):
			_desync(m.turn, "Desync: the resync log differs from this client's at entry %d" % i)
			return
	if theirs.size() > ours.size():
		var r := Match.replay(theirs)
		if r["error"] != "":
			_desync(m.turn, "Can't replay the resync log: %s" % r["error"])
			return
		m = r["match"]
		if m.is_over():
			state = State.PLAYING  # _advance() reports the end
	_recompute_missing()
	_merge_welcome(msg)
	_after_resync(msg)
	_advance()


func _merge_welcome(msg: Dictionary) -> void:
	for e in msg.get("pool", []):
		if typeof(e) == TYPE_DICTIONARY and typeof(e.get("msg")) == TYPE_DICTIONARY:
			_on_input(Protocol.peer_of(e.get("from")), e["msg"], true)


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
				_record_hash(t, r["match"].state_hash())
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
		if state != State.PLAYING or paused:
			break
		if not _step_once() and not _again:
			break
	_advancing = false
	_emit_requests()


## One move of the state machine; true if anything changed.
func _step_once() -> bool:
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
			return _secret_step(_current_step())
		Match.Phase.CHOOSING:
			return _secret_step(_current_step())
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
			_violation("Invalid placement for %s: %s" % [_seat_name(i), err])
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


## Commit-reveal for a plan or choice step.
func _secret_step(step: Dictionary) -> bool:
	var id: String = step["id"]
	var seats: Array = step["seats"]
	# 1. Bots this client runs commit at once.
	for s in seats:
		if _bots.has(s) and not _pool.has(Protocol.commit_key(id, s)):
			var input = NetBots.plan(_bots[s], m, s, _seed()) if step["kind"] == "plan" \
				else NetBots.answer(_bots[s], m, s, _seed())
			_commit(step, s, input)
			return true
	# 2. Wait for every commit.
	for s in seats:
		if not _pool.has(Protocol.commit_key(id, s)):
			return false
	# 3. Plans wait for the previous turn's hash check.
	if step["kind"] == "plan" and not _hash_ok(m.turn - 1):
		return false
	# 4. Every commit is in: open held reveals, then reveal our own.
	for key in _sealed.keys():
		if key.begins_with("r|%s|" % id):
			_pool[key] = _sealed[key]
			_sealed.erase(key)
	for s in seats:
		if seat_owner(s) == local_id() and not _pool.has(Protocol.reveal_key(id, s)):
			var sec = _secrets.get("%s|%d" % [id, s])
			if sec == null:
				_fail("secret_lost", "Can't reveal %s's %s: it was committed by an earlier run of this client and its secret is lost" % [_seat_name(s), step["kind"]])
				return false
			_send({"t": Protocol.REVEAL, "step": id, "turn": m.turn, "seat": s, "input": sec["input"],
				"salt": sec["salt"], "cd": _commits_digest(step)})
			return true
	for s in seats:
		if not _pool.has(Protocol.reveal_key(id, s)):
			return false
	# 5. Verify every reveal, then apply all of them in seat order.
	var digest := _commits_digest(step)
	var inputs := {}
	for s in seats:
		var rev: Dictionary = _pool[Protocol.reveal_key(id, s)]["msg"]
		var input = Protocol.normalize_input(step["kind"], rev["input"])
		if input == null:
			_violation("%s revealed a malformed %s" % [_seat_name(s), step["kind"]])
			return false
		var want: String = _pool[Protocol.commit_key(id, s)]["msg"]["hash"]
		if Protocol.commit_hash(id, s, input, str(rev["salt"])) != want:
			_violation("%s revealed a %s that does not match its commit (turn %d)" % [_seat_name(s), step["kind"], m.turn])
			return false
		if str(rev["cd"]) != digest:
			_violation("%s saw different commits for turn %d (a peer sent different commits to different players)" % [_seat_name(s), m.turn])
			return false
		var err: String = m.plan_error(s, input) if step["kind"] == "plan" else m.answer_error(s, input)
		if err != "":
			_violation("%s revealed an invalid %s (turn %d): %s" % [_seat_name(s), step["kind"], m.turn, err])
			return false
		inputs[s] = input
	var vs := view_seat()
	var before: Dictionary = m.player_view(vs)
	for s in seats:
		var err: String = m.submit_plan(s, inputs[s]) if step["kind"] == "plan" else m.answer_choice(s, inputs[s])
		if err != "":
			_violation("Could not apply %s's %s: %s" % [_seat_name(s), step["kind"], err])
			return false
	var events: Array = m.resolve_turn()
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
			_violation("Invalid %s from %s (turn %d): %s" % [str(msg["t"]), _seat_name(i), m.turn, err])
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


# ---------------------------------------------------------------- helpers

## {id, kind ("plan" | "choice"), seats} for the current secret step, or {}.
func _current_step() -> Dictionary:
	if m == null:
		return {}
	if m.phase == Match.Phase.PLANNING and not _needs_start_turn():
		var seats := []
		for p in m.alive_players():
			seats.append(p.index)
		return {"id": Protocol.plan_step(m.turn), "kind": "plan", "seats": seats}
	if m.phase == Match.Phase.CHOOSING:
		var seats := []
		for c in m.pending_choices():
			seats.append(int(c["player"]))
		return {"id": Protocol.choice_step(m.turn, _current_tick()), "kind": "choice", "seats": seats}
	return {}


func _current_tick() -> int:
	var pc: Array = m.pending_choices()
	return int(pc[0]["tick"]) if not pc.is_empty() else -1


## True when the match waits in PLANNING for start_turn() (after placement or clean-up).
func _needs_start_turn() -> bool:
	if m.phase != Match.Phase.PLANNING:
		return false
	return str(m.actions.back()["type"]) in ["config", "place", "end_turn"]


func _commits_complete(step_id: String) -> bool:
	var step := _current_step()
	if step.is_empty() or step["id"] != step_id:
		return false
	for s in step["seats"]:
		if not _pool.has(Protocol.commit_key(step_id, s)):
			return false
	return true


func _commits_digest(step: Dictionary) -> String:
	var commits := {}
	for s in step["seats"]:
		commits[s] = str(_pool[Protocol.commit_key(step["id"], s)]["msg"]["hash"])
	return Protocol.commits_digest(commits)


func _commit(step: Dictionary, seat: int, input) -> void:
	var salt := Protocol.new_salt()
	_secrets["%s|%d" % [step["id"], seat]] = {"input": input, "salt": salt}
	_send({"t": Protocol.COMMIT, "step": step["id"], "turn": m.turn, "seat": seat,
		"hash": Protocol.commit_hash(step["id"], seat, input, salt)})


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


func _record_hash(turn: int, h: String) -> void:
	hashes[turn] = h
	_send({"t": Protocol.HASH, "turn": turn, "peer": Protocol.peer_str(local_id()), "hash": h,
		"actions": m.actions.size()})
	for p in _peer_hashes.get(turn, {}):
		_check_hash(turn, p, _peer_hashes[turn][p])


func _check_hash(turn: int, peer: int, h: String) -> void:
	if not _peer_hashes.has(turn):
		_peer_hashes[turn] = {}
	_peer_hashes[turn][peer] = h
	if hashes.has(turn) and hashes[turn] != h and state != State.FAILED:
		_desync(turn, "Desync detected after turn %d: peer %d's game state differs from this client's" % [turn, peer])


## Every connected member has reported the same hash for `turn`.
func _hash_ok(turn: int) -> bool:
	if turn <= 0:
		return true
	if not hashes.has(turn):
		return false
	var got: Dictionary = _peer_hashes.get(turn, {})
	for p in members():
		if p != local_id() and _connected.has(p) and not got.has(p):
			return false
	return true


func _hello() -> Dictionary:
	var h := local_versions.duplicate()
	h["t"] = Protocol.HELLO
	return h


## Who answers a (re)joining peer: the host if it is here, else the
## lowest-numbered connected member.
func _provider_for(joiner: int) -> int:
	var host := Protocol.peer_of(session.get("host"))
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
	for i in range(session.get("seats", []).size()):
		if seat_owner(i) == peer and (m == null or m.players[i].alive):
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


func _violation(message: String) -> void:
	if state == State.FAILED:
		return
	push_warning("NetSession protocol violation: " + message)
	_fail("violation", message)
	protocol_violation.emit(message)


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
