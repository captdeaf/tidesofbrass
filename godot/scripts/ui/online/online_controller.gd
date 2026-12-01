extends "res://scripts/ui/game/controller_base.gd"
## The game controller for an online game (M4 U1). Same seam as the
## hot-seat GameController (controller_base.gd), so the same panels work,
## but a NetSession drives the Match: this client only answers its own
## human seat (view_seat()); every other seat is a remote player or a bot
## run by the lobby owner's session. No rules here, no pass-the-device
## screens (one human per machine).
##
## Flow. poll() (every frame) polls the session, then:
##   1. Presentation queue. The session never waits for the UI: it emits
##      events_ready about once per tick, turn_started and game_over as it
##      goes. They are queued here in order and shown one by one: a
##      playback segment (playback_requested / playback_done, with
##      `playback_view` = the view from before the segment), then the
##      log entries of that point of the history, then turn_started /
##      game_over. So the screen never runs ahead of what has been played
##      back, while the session (and the other players) move on.
##   2. Requests. Once the queue is empty, s.input_needed(seat) decides
##      which panel is open: "place" -> placement_requested, "plan" ->
##      plan_requested, "choice" -> choice_requested (options from
##      s.choice_options(): the real free cards, never m.choice_for().cards),
##      "shop" -> shopping_requested. Answers go to the session
##      (s.place / submit_plan / answer / buy / finish_shopping). While the
##      game is paused (or a kick is being agreed) an open panel stays open
##      (the overlay covers it) and the session refuses inputs. The same
##      while the game is frozen (designer ruling D3: a client broke the
##      protocol; the lobby owner removes the offender and play goes on).
##   3. Secrets. After every lock-in and answer (and whenever they change)
##      s.export_secrets() is saved to user:// (SecretStore), deleted at the
##      end of the game. OnlineLauncher.restore_secrets() imports them when a
##      restarted client rejoins. A client that joined over ENet also saves
##      its transport credentials (peer id + rejoin token, never shown) as a
##      rejoin record for the address it joined, so a restarted client is
##      offered "Rejoin game in progress" in the lobby.
##   4. Connection to the host (ENet clients). On connection_lost the
##      overlay shows "Connection to host lost" (connection_state()); the
##      controller retries reconnect() automatically `auto_reconnect_tries`
##      times, `reconnect_delay_ms` apart, and the player can press
##      Reconnect (reconnect()). A refused rejoin token means the lobby
##      owner's game was restarted: the game can't continue.
##
## Host bots: the lobby owner's session computes its bot seats inside
## s.poll() (synchronously: a Hard bot can freeze the host's window for up
## to ~0.8 s). Other clients see those seats as "thinking..." while they wait
## for them. Moving net bots to a worker thread needs a NetSession hook.
## Use via: const OnlineController = preload("res://scripts/ui/online/online_controller.gd")

const Match = preload("res://scripts/core/match.gd")
const NetSession = preload("res://scripts/net/net_session.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")

## Session input kind -> controller request kind.
const REQUEST_KINDS := {"place": "placement", "plan": "plan", "choice": "choice", "shop": "shopping"}

## Online state changed (pause, waiting list, kick, errors): the overlay redraws.
signal online_changed
## A short notice for the overlay (a player was removed, the game resumed...).
signal notice(text: String)

var s = null                     # the NetSession
## This client's seat (s.view_seat(); -1 = watching only).
var seat := -1
## The turn a desync was found on (-1 = none).
var desync_turn := -1
## Poll the session from _process() (tests turn it off and call poll()).
var auto_poll := true
## Save secrets to user:// (tests may turn it off).
var store_secrets := true
## The open request ("" = none), as a controller kind.
var open_request := ""
## Lobby owner: the seat of the removal this client asked for while it is
## being agreed (-1 = none). NetSession has no public getter for it.
var kick_target := -1
## Automatic reconnect attempts after the connection to the host is lost.
var auto_reconnect_tries := 2
## Delay before each automatic attempt (ms).
var reconnect_delay_ms := 2000
## Connection to the host (ENet clients): "" (fine) | "lost" (waiting to
## retry or for the player) | "reconnecting" | "failed" (last attempt failed).
var conn_state := ""
## Why the connection was lost or the last reconnect failed.
var conn_reason := ""
## Reconnect attempts made since the connection was lost.
var conn_attempts := 0

var _queue: Array = []           # {kind: "play"|"turn"|"over", ...} in session order
var _current: Dictionary = {}    # the playback item being shown
var _dirty := false
var _saved_secrets := ""
var _left := false
var _logged_start := false
var _shown_turn := 0
var _retry_at := 0               # Time.get_ticks_msec() of the next automatic reconnect (0 = none)
var _auto_left := 0


## cfg["net_session"]: a NetSession whose game has started (s.m exists).
func setup(cfg: Dictionary) -> void:
	s = cfg["net_session"]
	config = {"online": true, "map": str(s.session.get("map", "")),
		"player_count": int(s.session.get("player_count", 0)),
		"turn_limit": bool(s.session.get("use_turn_limit", false))}
	can_rematch = false
	seats = []
	for i in range(int(s.session.get("player_count", 0))):
		seats.append(s.seat_kind(i))
	seat = s.view_seat()
	m = s.m
	_shown_turn = int(m.turn)
	_history_seen = 0
	s.events_ready.connect(_on_events_ready)
	s.turn_started.connect(_on_turn_started)
	s.game_over.connect(_on_game_over)
	s.state_changed.connect(_on_session_changed)
	s.paused_changed.connect(_on_paused_changed)
	s.player_kicked.connect(_on_player_kicked)
	s.desync_detected.connect(_on_desync)
	s.protocol_violation.connect(func(_msg): _on_session_changed())
	s.frozen_changed.connect(_on_frozen_changed)
	var t = s.transport
	if t != null and t.has_signal("connection_lost"):
		t.connection_lost.connect(_on_connection_lost)
		t.connection_failed.connect(_on_connection_failed)
		t.connected.connect(_on_reconnected)
	_save_rejoin()
	set_process(false)


## Start presenting (call after the panels are connected).
func start() -> void:
	if running or s == null:
		return
	running = true
	# What happened before this scene existed (placement, a rejoin's replayed
	# turns) goes to the log at once; the turn heading follows.
	if not _logged_start:
		_logged_start = true
		_log_new_history()
		if m != null and m.turn > 0:
			_queue.push_front({"kind": "turn", "turn": m.turn, "hist": m.history.size()})
	set_process(auto_poll)
	_after_poll()


func _process(_delta: float) -> void:
	if auto_poll:
		poll()


## Poll the session and bring the screen up to date. Every frame.
func poll() -> void:
	if s == null or _left:
		return
	s.poll()
	_after_poll()


func _after_poll() -> void:
	if _retry_at > 0 and Time.get_ticks_msec() >= _retry_at:
		_retry_at = 0
		_try_reconnect()
	if s.m != null and s.m != m:
		_replace_match(s.m)
	_pump()
	_update_request()
	_save_secrets()
	_update_thinking()
	if _dirty:
		_dirty = false
		if _idle():
			_log_new_history()
		state_changed.emit()
		online_changed.emit()


# ---------------------------------------------------------------- state for panels

## Online there is one human per machine: never a pass-the-device cover.
func needs_handoff() -> bool:
	return false


func player_name(i: int) -> String:
	return super.player_name(i) + (" (you)" if i == seat and seat >= 0 else "")


## This client's own seat: its real cards from the session (the match shows
## its sealed slots as "?"). Any other seat: what the match shows.
func own_plan_view(i: int) -> Array:
	if i == seat and seat >= 0:
		var own: Array = s.own_plan(i)
		if own.size() == 3:
			return own
	return super.own_plan_view(i)


## The plan after a Change Orders answer, with the real cards: the core's
## plan_after_answer() on m.clone_for(i, rng, false, own_plan) (a whole-plan
## copy holding this player's real cards; the throwaway rng never touches
## m.rng). [] without the real plan.
func plan_after_answer(i: int, answer: Dictionary) -> Array:
	var own: Array = s.own_plan(i) if i == seat else []
	if own.size() != 3:
		return []
	if answer.is_empty():
		return own
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var cf = m.clone_for(i, rng, false, own)
	return cf.plan_after_answer(i, answer)


## The Change Orders choice in panel form: options from s.choice_options().
func choice_for_panel() -> Dictionary:
	var o: Dictionary = s.choice_options(seat)
	if o.is_empty():
		return {}
	return {"player": seat, "kind": "replan", "tick": int(o["tick"]), "card": o["card"],
		"slots": o["slots"].duplicate(), "cards": o["cards"].duplicate(), "answered": false}


## Seats still awaited now (to place, lock in, reveal, disclose, answer, shop).
func waiting_for() -> Array:
	return s.waiting_for() if s != null else []


## Seats locked in for the current plan / Change Orders step.
func locked_in() -> Array:
	return s.locked_in() if s != null else []


func is_host() -> bool:
	return s != null and s.is_host


func shown_turn() -> int:
	return _shown_turn


## Whether the presentation queue is empty (nothing left to play back).
func presentation_idle() -> bool:
	return _idle()


## One line for the HUD while nothing local is asked: what the game waits for.
func status_text() -> String:
	if s == null:
		return ""
	if conn_state != "":
		return "Connection to host lost"
	if s.state == NetSession.State.FAILED:
		return "Game stopped: %s" % _error_title()
	if s.kick_in_progress():
		return "Removing a player..."
	if s.frozen():
		return "Game frozen: waiting for the lobby owner"
	if s.paused:
		return "Paused: waiting for %s to reconnect" % _names(s.missing_seats())
	var w := waiting_for()
	match s.phase():
		"placement":
			return "Placement: %s places" % _names(w) if not w.is_empty() else "Placement"
		"planning":
			return "Planning: waiting for %s" % _names(w) if not w.is_empty() else "Planning"
		"revealing":
			return "Revealing tick %d" % (m.next_tick() + 1)
		"choosing":
			return "Change Orders: waiting for %s" % _names(w) if not w.is_empty() else "Change Orders"
		"shopping":
			return "Market: %s shops" % _names(w) if not w.is_empty() else "Market"
		"over":
			return ""
	return ""


## The fatal error that stopped the game: "desync" | "violation" | "refused"
## | "" (a freeze is not an error: see frozen_kind()).
func error_kind() -> String:
	return s.error_kind if s != null and s.state == NetSession.State.FAILED else ""


func _error_title() -> String:
	match s.error_kind:
		"desync":
			return "desync on turn %d" % (desync_turn if desync_turn >= 0 else m.turn)
		"violation":
			return "protocol violation"
		"refused":
			return "refused"
	return s.error_kind


## "" | "violation" | "secret_lost": why the game is frozen (D3).
func frozen_kind() -> String:
	return s.freeze_kind() if s != null and s.state == NetSession.State.PLAYING and s.frozen() else ""


## The seat removal of a pending kick is about (the host's own; -1 = not known here).
func kick_seat() -> int:
	return kick_target if s != null and s.kick_in_progress() else -1


## Seats played by `peer` (for naming peers: kick_waiting_for(), reports()).
func seats_of_peer(peer: int) -> Array:
	var out := []
	if s == null:
		return out
	for i in range(seats.size()):
		if s.seat_owner(i) == peer:
			out.append(i)
	return out


## A peer by its seats' names ("Blue", "Blue, Green"), or "player <id>".
func peer_name(peer: int) -> String:
	var own := seats_of_peer(peer)
	var humans := own.filter(func(i): return is_human(i))
	if not humans.is_empty():
		own = humans
	return _names(own) if not own.is_empty() else "player %d" % peer


func _names(list: Array) -> String:
	var out := PackedStringArray()
	for i in list:
		out.append(player_name(int(i)))
	return ", ".join(out)


# ---------------------------------------------------------------- answers

func handoff_done(_i: int) -> void:
	pass


func submit_placement(i: int, cell: Vector2i, facing: int) -> String:
	if open_request != "placement" or i != seat:
		return "Not waiting for that placement"
	return _accepted(s.place(cell, facing, i))


func submit_plan(i: int, plan: Array) -> String:
	if open_request != "plan" or i != seat:
		return "Not waiting for that plan"
	return _accepted(s.submit_plan(plan, i))


func submit_choice(i: int, answer: Dictionary) -> String:
	if open_request != "choice" or i != seat:
		return "Not waiting for that choice"
	return _accepted(s.answer(answer, i))


func buy(i: int, row: int) -> String:
	if open_request != "shopping" or i != seat:
		return "Not your turn to shop"
	var err: String = s.buy(row, i)
	if err == "":
		_after_poll()
		if _idle():
			_log_new_history()
		state_changed.emit()
	return err


func finish_shopping(i: int) -> String:
	if open_request != "shopping" or i != seat:
		return "Not your turn to shop"
	return _accepted(s.finish_shopping(i))


## A local input was accepted: close the panel, store the secrets, go on.
func _accepted(err: String) -> String:
	if err != "":
		return err
	_close_request()
	_save_secrets(true)
	_after_poll()
	state_changed.emit()
	return ""


func playback_done() -> void:
	if _current.is_empty():
		return
	var it := _current
	_current = {}
	playback_view = {}
	_set_waiting("", -1)
	request_closed.emit("playback", -1)
	_log_new_history(int(it["hist"]))
	state_changed.emit()
	_pump()
	_update_request()


## Lobby owner: drop the removal that still waits for reports. "" or an error.
func cancel_kick() -> String:
	var err: String = s.cancel_kick()
	if err == "":
		notice.emit("Removal cancelled.")
	_after_poll()
	online_changed.emit()
	return err


## Lobby owner: remove `i` from the game (its Flagship sinks). "" or an error.
## While a removal still waits for reports, removing another seat retargets it.
func kick(i: int) -> String:
	var err: String = s.kick(i)
	if err == "":
		kick_target = i
	_after_poll()
	online_changed.emit()
	return err


## Leave the game: close the connection and go back to the menu (or close
## this client's window). The others pause until this player is back or
## removed; the stored secrets stay so a restarted client can rejoin.
func leave() -> void:
	if _left:
		return
	close_connection()
	if is_inside_tree():
		OnlineLauncher.leave_to_menu(get_parent())


## Stop polling and disconnect (the client window is closing, or leave()).
func close_connection() -> void:
	_left = true
	_retry_at = 0
	set_process(false)
	OnlineLauncher.close_session(s)


# ---------------------------------------------------------------- connection to the host

## "" while connected (or not an ENet client), else "lost" | "reconnecting" | "failed".
func connection_state() -> String:
	return conn_state


## Whether the host can't take this client back: its rejoin token was
## refused, so the lobby owner's game was restarted (or ended).
func host_gone() -> bool:
	return conn_state == "failed" and conn_reason.contains("token")


## Try to reconnect to the host now (the Reconnect button). "" or an error.
func reconnect() -> String:
	if conn_state == "" or conn_state == "reconnecting" or _left:
		return ""
	_retry_at = 0
	return _try_reconnect()


## Seconds until the next automatic attempt (0 = none planned).
func next_retry_seconds() -> int:
	return maxi(0, ceili((_retry_at - Time.get_ticks_msec()) / 1000.0)) if _retry_at > 0 else 0


func _try_reconnect() -> String:
	var err: int = s.transport.reconnect()
	conn_attempts += 1
	if err != OK:
		conn_state = "failed"
		conn_reason = "Could not reconnect (%s)" % error_string(err)
		online_changed.emit()
		return conn_reason
	conn_state = "reconnecting"
	online_changed.emit()
	return ""


func _on_connection_lost(reason: String) -> void:
	if _left or finished or s.state == NetSession.State.OVER:
		return
	conn_state = "lost"
	conn_reason = reason
	conn_attempts = 0
	_auto_left = auto_reconnect_tries
	_plan_retry()
	_dirty = true
	online_changed.emit()


func _on_connection_failed(reason: String) -> void:
	if conn_state != "reconnecting":
		return
	conn_state = "failed"
	conn_reason = reason
	if not host_gone():
		_plan_retry()
	_dirty = true
	online_changed.emit()


func _on_reconnected(_id: int) -> void:
	if conn_state == "":
		return
	conn_state = ""
	conn_reason = ""
	_retry_at = 0
	_dirty = true
	notice.emit("Reconnected to the host.")
	online_changed.emit()


func _plan_retry() -> void:
	if _auto_left > 0:
		_auto_left -= 1
		_retry_at = Time.get_ticks_msec() + reconnect_delay_ms
	else:
		_retry_at = 0


# ---------------------------------------------------------------- session signals

func _on_events_ready(events: Array, before: Dictionary) -> void:
	_queue.append({"kind": "play", "events": events, "before": before, "hist": s.m.history.size()})
	_dirty = true


func _on_turn_started(turn: int) -> void:
	_queue.append({"kind": "turn", "turn": turn, "hist": s.m.history.size()})
	_dirty = true


func _on_game_over(winners: Array) -> void:
	_queue.append({"kind": "over", "winners": winners, "hist": s.m.history.size()})
	_dirty = true


func _on_session_changed() -> void:
	_dirty = true


func _on_paused_changed(on: bool, _missing: Array) -> void:
	_dirty = true
	if not on:
		notice.emit("The game goes on.")


func _on_player_kicked(i: int) -> void:
	_dirty = true
	kick_target = -1
	notice.emit("The lobby owner removed %s: its Flagship sinks." % player_name(i))


func _on_frozen_changed(on: bool, _seats: Array, _reason: String) -> void:
	_dirty = true
	if not on and s.state == NetSession.State.PLAYING:
		notice.emit("The offender is out: play resumes.")


func _on_desync(turn: int, _msg: String) -> void:
	desync_turn = turn
	_dirty = true


# ---------------------------------------------------------------- presentation queue

func _idle() -> bool:
	return _queue.is_empty() and _current.is_empty()


func _pump() -> void:
	while not _queue.is_empty() and _current.is_empty():
		var it: Dictionary = _queue.pop_front()
		match str(it["kind"]):
			"play":
				_shown_turn = int(it["before"].get("turn", _shown_turn))
				var pub := EventFilter.public(m, it["events"])
				if not pub.is_empty() and playback_requested.get_connections().size() > 0:
					_close_request()
					_current = it
					playback_view = it["before"]
					_set_waiting("playback", -1)
					playback_requested.emit(pub)   # may answer at once (playback_done)
				else:
					_log_new_history(int(it["hist"]))
			"turn":
				_log_new_history(int(it["hist"]))
				_shown_turn = int(it["turn"])
				turn_started.emit(int(it["turn"]))
			"over":
				_log_new_history(int(it["hist"]))
				_finish_game(it["winners"])
	if _idle():
		_shown_turn = int(m.turn)
		_log_new_history()


func _finish_game(winners: Array) -> void:
	if finished:
		return
	_close_request()
	finished = true
	running = false
	SecretStore.erase(s)
	state_changed.emit()
	online_changed.emit()
	game_over.emit(winners)


# ---------------------------------------------------------------- requests

func _update_request() -> void:
	if s == null or finished:
		_close_request()
		return
	if not _idle():
		return
	if s.state == NetSession.State.PLAYING and (s.paused or s.kick_in_progress() or s.frozen()):
		return   # keep an open panel; the overlay covers it and inputs wait
	var need: String = REQUEST_KINDS.get(s.input_needed(seat), "") if seat >= 0 else ""
	if need == open_request:
		return
	_close_request()
	if need != "":
		_open_request(need)


func _open_request(kind: String) -> void:
	if kind == "choice" and choice_for_panel().is_empty():
		return   # no real cards (lost secrets): the frozen screen explains
	open_request = kind
	_set_waiting(kind, seat)
	match kind:
		"placement":
			placement_requested.emit(seat)
		"plan":
			plan_requested.emit(seat)
		"choice":
			choice_requested.emit(seat, choice_for_panel())
		"shopping":
			shopping_requested.emit(seat)


func _close_request() -> void:
	if open_request == "":
		return
	var k := open_request
	open_request = ""
	_set_waiting("", -1)
	request_closed.emit(k, seat)


# ---------------------------------------------------------------- helpers

## Remember how to rejoin this game (ENet client): the address joined and
## the transport credentials. Erased with the secrets at the end of the game.
func _save_rejoin() -> void:
	if not store_secrets or s == null or s.is_host or not s.has_meta("join_address"):
		return
	var t = s.transport
	if t == null or not t.has_method("credentials"):
		return
	SecretStore.save_rejoin(s, str(s.get_meta("join_address")), t.credentials())


func _save_secrets(force: bool = false) -> void:
	if not store_secrets or s == null or s.m == null or finished:
		return
	var sec: Dictionary = s.export_secrets()
	var j := JSON.stringify(sec)
	if j == _saved_secrets and not force:
		return
	_saved_secrets = j
	SecretStore.save(s, sec)


## Bot seats the game is waiting for show as thinking.
func _update_thinking() -> void:
	var w := waiting_for() if s.state == NetSession.State.PLAYING and not s.paused and not s.frozen() else []
	for i in range(seats.size()):
		_set_thinking(i, seats[i] != SEAT_HUMAN and i in w)


func _replace_match(nm) -> void:
	m = nm
	_history_seen = mini(_history_seen, m.history.size())
	match_replaced.emit(nm)
	_dirty = true
