extends "res://scripts/net/transport.gd"
## One client's end of a LoopbackHub (in-memory network for headless tests
## and for UI work without a network). Create it with hub.connect_peer(id).

var id: int = 0
var online := false
var _hub_ref: WeakRef = null
var _inbox: Array = []   # ["msg", from, Dictionary] | ["conn", peer] | ["disc", peer]


func _init(hub = null, peer_id: int = 0) -> void:
	_hub_ref = weakref(hub) if hub != null else null
	id = peer_id


func local_id() -> int:
	return id


func peers() -> Array:
	var hub = _hub()
	return hub.connected_peers(id) if hub != null and online else []


func send_all(msg: Dictionary) -> void:
	var hub = _hub()
	if hub != null:
		hub.route(self, -1, msg)


func send_to(peer: int, msg: Dictionary) -> void:
	var hub = _hub()
	if hub != null:
		hub.route(self, peer, msg)


func poll() -> void:
	while not _inbox.is_empty():
		var box := _inbox
		_inbox = []
		for ev in box:
			match ev[0]:
				"msg":
					message_received.emit(ev[1], ev[2])
				"conn":
					peer_connected.emit(ev[1])
				"disc":
					peer_disconnected.emit(ev[1])


## The hub is a full mesh, so cutting a peer disconnects it from everyone
## (as when a star's host cuts it), after what is in flight to it arrives.
func drop_peer(peer: int) -> void:
	var hub = _hub()
	if hub != null:
		hub.cut_peer(peer)


## Hub side: queue an event for the next poll().
func push(ev: Array) -> void:
	_inbox.append(ev)


func pending() -> int:
	return _inbox.size()


func _hub():
	return _hub_ref.get_ref() if _hub_ref != null else null
