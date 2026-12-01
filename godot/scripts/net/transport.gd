extends RefCounted
## Transport interface for NetSession (M4). A transport moves JSON-safe
## Dictionaries between peers; it knows nothing about the game.
## Implementations: LoopbackTransport (in-memory, tests), EnetTransport
## (direct-connect UDP, online play).
## Use via: const Transport = preload("res://scripts/net/transport.gd")
##
## Contract:
## - Peer ids are ints, unique per player for the whole session and stable
##   across a reconnect (EnetTransport: handed out by the host and reclaimed
##   with a token). NetSession writes them into messages as Strings.
## - Delivery between two connected peers is reliable (no silent loss while
##   connected). Order is NOT assumed: NetSession buffers and applies in
##   engine order. Losing the connection is reported as peer_disconnected.
## - Signals are emitted only from poll(), on the caller's thread.
## - A peer never receives its own send_all().

## A message from `from`. `msg` is a Dictionary parsed from JSON (numbers
## may be floats).
signal message_received(from: int, msg: Dictionary)
signal peer_connected(peer: int)
signal peer_disconnected(peer: int)


## This client's peer id.
func local_id() -> int:
	return 0


## Peers connected now (not including this one).
func peers() -> Array:
	return []


## Send to every connected peer.
func send_all(_msg: Dictionary) -> void:
	pass


## Send to one peer (dropped if it is not connected).
func send_to(_peer: int, _msg: Dictionary) -> void:
	pass


## Deliver what has arrived: emits the signals above.
func poll() -> void:
	pass


## Host of a star transport only: cut `peer`'s connection (NetSession does
## this to peers that hold no seat). Messages already queued to it go out
## first where the transport can. Elsewhere a no-op.
func drop_peer(_peer: int) -> void:
	pass


## Host of a star transport only: Callable(from: int, to: int, msg:
## Dictionary) -> bool deciding whether a client's message is relayed to the
## other clients (it still reaches the host). NetSession sets it so that only
## seat owners are relayed. Elsewhere a no-op.
func set_relay_filter(_f: Callable) -> void:
	pass
