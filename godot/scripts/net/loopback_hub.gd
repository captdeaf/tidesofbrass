extends RefCounted
## In-memory network connecting N LoopbackTransports in one process, for
## headless tests (and UI work without a network). Every message goes through
## JSON.stringify / JSON.parse_string, like a real wire, so numbers arrive as
## floats. Simulates delay, reordering, dropping, tampering and disconnects.
## Use via: const LoopbackHub = preload("res://scripts/net/loopback_hub.gd")
##
##   var hub = LoopbackHub.new()
##   var t1 = hub.connect_peer(1)
##   var t2 = hub.connect_peer(2)
##   every frame: hub.step(); then each NetSession.poll() (it polls its transport)
##
## `rng` only simulates the network (delays, reordering); it never touches
## game state.

const LoopbackTransport = preload("res://scripts/net/loopback_transport.gd")

var rng := RandomNumberGenerator.new()
## Each message waits a random number of steps in [min_delay, max_delay]
## (0 = delivered at the next step()).
var min_delay := 0
var max_delay := 0
## Deliver the messages due in a step in random order (else in send order).
var reorder := false
## On disconnect, drop messages still in flight to or from that peer.
var drop_in_flight_on_disconnect := true
## Optional Callable(from: int, to: int, msg: Dictionary) -> bool: true drops it.
var drop_filter := Callable()
## Optional Callable(from: int, to: int, msg: Dictionary) -> Dictionary: the
## message to deliver instead (a cheating client or a broken link).
var mutate := Callable()
## Every message sent, in send order: {n, time, from, to, msg, dropped}. `msg`
## is the parsed copy as sent (before mutate). send_all() records one entry
## per recipient.
var traffic: Array = []
var record_traffic := true
var now := 0

## Every peer cut with cut_peer(), in order.
var cut_log: Array = []

var _cuts := {}        # peer -> ready: disconnected once nothing is in flight to it
var _endpoints := {}   # peer id -> LoopbackTransport
var _queue: Array = [] # {at, n, from, to, text}
var _sent := 0


func _init(seed: int = 1) -> void:
	rng.seed = seed


## A connected transport for `id`. If `id` was disconnected, this is a NEW
## endpoint (a fresh client process); use reconnect_peer() to bring the old
## one back.
func connect_peer(id: int):
	if _endpoints.has(id) and _endpoints[id].online:
		push_error("LoopbackHub: peer %d is already connected" % id)
		return _endpoints[id]
	var t = LoopbackTransport.new(self, id)
	_endpoints[id] = t
	_go_online(t)
	return t


## The same endpoint object comes back online (a network blip).
func reconnect_peer(id: int):
	var t = _endpoints.get(id)
	if t == null or t.online:
		return t
	_go_online(t)
	return t


func disconnect_peer(id: int) -> void:
	var t = _endpoints.get(id)
	if t == null or not t.online:
		return
	t.online = false
	if drop_in_flight_on_disconnect:
		var keep := []
		for q in _queue:
			if q["to"] == id or q["from"] == id:
				_mark_dropped(q["n"])
			else:
				keep.append(q)
		_queue = keep
	for other in connected_peers(id):
		_endpoints[other].push(["disc", id])
		t.push(["disc", other])


## Disconnect `id` once nothing is in flight to it any more, one step after
## the last delivery (a host cutting a peer after its last answer). Done in
## step().
func cut_peer(id: int) -> void:
	if is_online(id) and not _cuts.has(id):
		_cuts[id] = false
		cut_log.append(id)


func endpoint(id: int):
	return _endpoints.get(id)


func is_online(id: int) -> bool:
	return _endpoints.has(id) and _endpoints[id].online


## Online peers other than `except`, sorted.
func connected_peers(except: int = -2147483648) -> Array:
	var out := []
	for id in _endpoints:
		if id != except and _endpoints[id].online:
			out.append(id)
	out.sort()
	return out


## Transport side: `src` (a LoopbackTransport) sends `msg` to `to` (-1 =
## every other online peer). A stale endpoint (replaced by connect_peer())
## sends nothing.
func route(src, to: int, msg: Dictionary) -> void:
	var text := JSON.stringify(msg)
	var from: int = src.id
	if _endpoints.get(from) != src:
		src = null
	var targets: Array = connected_peers(from) if to == -1 else [to]
	for target in targets:
		_sent += 1
		var dropped: bool = src == null or not src.online or not is_online(target)
		if record_traffic:
			traffic.append({"n": _sent, "time": now, "from": from, "to": target,
				"msg": JSON.parse_string(text), "dropped": dropped})
		if dropped:
			continue
		var delay := min_delay if max_delay <= min_delay else rng.randi_range(min_delay, max_delay)
		_queue.append({"at": now + delay, "n": _sent, "from": from, "to": target, "text": text})


## Advance time by one step and deliver every message that is due into the
## recipients' inboxes (they see it at their next poll()). Returns how many
## were delivered.
func step() -> int:
	now += 1
	var due := []
	var keep := []
	for q in _queue:
		if q["at"] < now:
			due.append(q)
		else:
			keep.append(q)
	_queue = keep
	if reorder:
		for k in range(due.size() - 1, 0, -1):
			var j := rng.randi_range(0, k)
			var tmp = due[k]
			due[k] = due[j]
			due[j] = tmp
	var delivered := 0
	for q in due:
		var t = _endpoints.get(q["to"])
		if t == null or not t.online:
			_mark_dropped(q["n"])
			continue
		var msg = JSON.parse_string(q["text"])
		if not (msg is Dictionary):
			continue
		if mutate.is_valid():
			msg = mutate.call(q["from"], q["to"], msg)
		if drop_filter.is_valid() and drop_filter.call(q["from"], q["to"], msg):
			_mark_dropped(q["n"])
			continue
		t.push(["msg", q["from"], msg])
		delivered += 1
	# A cut peer goes one step after the last message to it was delivered
	# (so it can still read it, e.g. a refusal).
	for id in _cuts.keys():
		var busy := false
		for q in _queue:
			if q["to"] == id:
				busy = true
		if busy:
			_cuts[id] = false
		elif _cuts[id]:
			_cuts.erase(id)
			disconnect_peer(id)
		else:
			_cuts[id] = true
	return delivered


## Nothing in flight and nothing waiting in an inbox.
func idle() -> bool:
	if not _queue.is_empty():
		return false
	for id in _endpoints:
		if _endpoints[id].pending() > 0:
			return false
	return true


func _go_online(t) -> void:
	t.online = true
	for other in connected_peers(t.id):
		_endpoints[other].push(["conn", t.id])
		t.push(["conn", other])


func _mark_dropped(n: int) -> void:
	if not record_traffic:
		return
	for k in range(traffic.size() - 1, -1, -1):
		if traffic[k]["n"] == n:
			traffic[k]["dropped"] = true
			return
