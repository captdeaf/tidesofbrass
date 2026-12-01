extends "res://scripts/net/transport.gd"
## Direct-connect online transport (M4 N2): Godot ENet over UDP. The lobby
## owner calls host(port) and listens; everyone else calls join(address,
## port). No relay server and no encryption: see docs/ARCHITECTURE.md,
## "Online play", "Transport (ENet)" for the security notes.
## Use via: const EnetTransport = preload("res://scripts/net/enet_transport.gd")
##
##   var t = EnetTransport.new()
##   host:   t.host(EnetTransport.DEFAULT_PORT, 5)       -> OK or an Error
##   others: t.join("192.168.1.20", port)                -> OK or an Error
##   rejoin: t.join(address, port, saved_credentials)    (see credentials())
##   every frame: t.poll()   (NetSession.poll() does it for you once a
##                            NetSession owns the transport)
##   leave:  t.close()
##
## Topology: a star. Every client has one ENet connection, to the host; the
## host relays client-to-client messages and stamps the sender itself, so a
## client can't speak for another peer id. To NetSession it looks like the
## full mesh LoopbackTransport gives (every member "connected" to every
## other), which is what the lockstep protocol expects.
##
## Peer ids: the host is 1; the host gives each new client the next id (2,
## 3, ...) and a random 128-bit token in the handshake. The client keeps
## both (credentials(), store them with NetSession.export_secrets()); a
## client that comes back (same process: reconnect(); restarted process: a
## new transport, join(address, port, credentials)) claims its old id with
## the token. A claim with a wrong token is refused. A correct claim for an
## id that still looks connected (a crashed client the host has not timed
## out yet) replaces the old connection.
##
## Wire: one ENet channel, reliable and ordered. Each packet is a UTF-8 JSON
## object (an envelope, field "x"); app messages ride inside it as "m".
## Packets over max_packet_bytes, invalid UTF-8 / JSON, non-objects, wrong
## field types and anything but a handshake from a peer that has not
## finished the handshake are dropped with a warning (counted in
## dropped_packets); a connection that sends more than MAX_BAD_PACKETS bad
## packets is cut. Envelopes:
##   client -> host  {"x":"hi", "v":WIRE_VERSION, "id":0|claimed id, "token":""|token}
##   host -> client  {"x":"ok", "id", "token", "peers":[ids]}  |  {"x":"no", "reason"}
##   host -> client  {"x":"on", "peer"} / {"x":"off", "peer"}   (other clients come and go)
##   client -> host  {"x":"m", "to":-1|peer, "m":{...}}          (-1 = everyone)
##   host -> client  {"x":"m", "from":peer, "m":{...}}
##
## Signals beyond the Transport ones, all emitted from poll():
##   status_changed(status, detail)  any Status change (detail: a reason or "")
##   connected(local_id)             client: handshake done (also after reconnect())
##   connection_failed(reason)       client: could not resolve / connect / was refused / timed out
##   connection_lost(reason)         client: the connection to the host dropped (NetSession
##                                   also gets peer_disconnected for every peer and pauses)
##   upnp_finished(op, ok, message, external_ip)   op "open" | "close"

## UI-facing status.
enum Status { IDLE, RESOLVING, CONNECTING, CONNECTED, HOSTING, LOST, FAILED, CLOSED }

signal status_changed(status: int, detail: String)
signal connected(local_id: int)
signal connection_failed(reason: String)
signal connection_lost(reason: String)
signal upnp_finished(op: String, ok: bool, message: String, external_ip: String)

## In the dynamic / private range (49152-65535). UDP.
const DEFAULT_PORT := 52766
const HOST_ID := 1
## Bump when the envelope changes (the lockstep protocol has its own version).
const WIRE_VERSION := 1
const CHANNEL := 0
const DEFAULT_MAX_PACKET_BYTES := 1048576
const MAX_BAD_PACKETS := 50
## Host: at most this many peer ids are ever handed out in one session.
const MAX_ISSUED_IDS := 64
## Client queue for sends made before the handshake finished (NetSession.join()).
const MAX_QUEUED := 256

var status: int = Status.IDLE
## Why it failed / was lost ("" otherwise).
var error_reason := ""
## Incoming packets over this size are dropped (and sends over it refused).
var max_packet_bytes := DEFAULT_MAX_PACKET_BYTES
## Client: give up if not connected and admitted within this time.
var connect_timeout_ms := 8000
## Host: cut a connection that has not finished the handshake within this time.
var handshake_timeout_ms := 10000
## ENet peer timeouts (ENetPacketPeer.set_timeout): a peer that stops
## answering is dropped after roughly min..max ms. Set before host()/join().
var peer_timeout_min_ms := 5000
var peer_timeout_max_ms := 15000
## Bad packets dropped so far (tests and diagnostics).
var dropped_packets := 0
## Largest packet sent so far, in bytes (diagnostics: compare with max_packet_bytes).
var max_sent_bytes := 0
## UPnP discovery timeout (ms) used by upnp_open().
var upnp_discover_ms := 2000
## Host: Callable(from, to, msg) -> bool; false = do not relay this client's
## message to the other clients (it still reaches the host). NetSession sets
## it (set_relay_filter) so that only seat owners are relayed.
var relay_filter := Callable()

var _conn: ENetConnection = null
var _is_host := false
var _id := 0
var _token := ""
var _events: Array = []        # [signal name, args...] emitted at the next poll()

# client
var _server: ENetPacketPeer = null
var _address := ""
var _port := 0
var _claim := {}               # {"peer": id, "token": t} to claim on join
var _known := {}               # peer id -> true: other peers, host included
var _queue: Array = []         # packets (String) sent before admission
var _deadline := 0
var _resolve_id := -1

# host
var _by_enet := {}             # ENetPacketPeer -> peer id (admitted only)
var _peers := {}               # peer id -> ENetPacketPeer (admitted, connected)
var _pending := {}             # ENetPacketPeer -> handshake deadline (msec)
var _bad := {}                 # ENetPacketPeer -> bad packet count
var _tokens := {}              # peer id -> token (every id ever handed out)
var _next_id := 2
var _max_clients := 0

# upnp
var _upnp_thread: Thread = null
var _upnp_mutex := Mutex.new()
var _upnp_result: Array = []   # [op, ok, message, external_ip] from the worker
var _upnp_port := 0
var _upnp_close_after := false
var _upnp: UPNP = null


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if _conn != null:
			_conn.destroy()
			_conn = null
		if _upnp_thread != null:
			_upnp_thread.wait_to_finish()
			_upnp_thread = null


# ---------------------------------------------------------------- Transport interface

func local_id() -> int:
	return _id


func peers() -> Array:
	var out: Array = _peers.keys() if _is_host else (_known.keys() if status == Status.CONNECTED else [])
	out.sort()
	return out


func send_all(msg: Dictionary) -> void:
	_send_app(-1, msg)


func send_to(peer: int, msg: Dictionary) -> void:
	if peer == _id:
		return
	_send_app(peer, msg)


## Host: cut a client (NetSession: it holds no seat). Packets already queued
## to it are sent first; the others see it leave at once. It may connect
## again (and is admitted as a new peer if there is room).
func drop_peer(peer: int) -> void:
	if not _is_host or not _peers.has(peer):
		return
	var p: ENetPacketPeer = _peers[peer]
	_peers.erase(peer)
	_by_enet.erase(p)
	_bad.erase(p)
	p.peer_disconnect_later()
	_conn.flush()
	_host_peer_gone(peer)


func set_relay_filter(f: Callable) -> void:
	relay_filter = f


## Deliver what has arrived (emits every signal) and run timeouts. Call every
## frame; NetSession.poll() calls it. Never blocks.
func poll() -> void:
	_poll_upnp()
	_poll_resolve()
	if _conn != null:
		var guard := 0
		while _conn != null and guard < 10000:
			guard += 1
			var ev: Array = _conn.service(0)
			var kind: int = ev[0]
			if kind == ENetConnection.EVENT_NONE:
				break
			if kind == ENetConnection.EVENT_ERROR:
				_queue_lost_or_failed("Network error")
				break
			var peer: ENetPacketPeer = ev[1]
			match kind:
				ENetConnection.EVENT_CONNECT:
					_on_enet_connect(peer)
				ENetConnection.EVENT_DISCONNECT:
					_on_enet_disconnect(peer)
				ENetConnection.EVENT_RECEIVE:
					var bytes := peer.get_packet()
					_on_packet(peer, bytes)
			_flush_events()
		_check_timeouts()
		if _conn != null:
			_conn.flush()
	_flush_events()


# ---------------------------------------------------------------- start / stop

## Listen on `port` (all interfaces, IPv4 and IPv6) for up to `max_clients`
## other players. Returns OK, or an Error (ERR_ALREADY_IN_USE if this
## transport is busy, ERR_CANT_CREATE if the port can't be bound).
func host(port: int, max_clients: int) -> Error:
	if _conn != null:
		return ERR_ALREADY_IN_USE
	if port < 1 or port > 65535 or max_clients < 1:
		return ERR_INVALID_PARAMETER
	var c := ENetConnection.new()
	# Two spare ENet slots so a rejoining client can still connect (and
	# replace its own dead connection) when the game is full.
	var err := c.create_host_bound("*", port, max_clients + 2, 1)
	if err != OK:
		_set_status(Status.FAILED, "Could not listen on UDP port %d (in use?)" % port)
		return ERR_CANT_CREATE
	_conn = c
	_is_host = true
	_id = HOST_ID
	_port = port
	_max_clients = max_clients
	_set_status(Status.HOSTING, "")
	return OK


## Connect to a host. `address`: IPv4 ("192.168.1.20"), IPv6 ("::1" or
## "[::1]") or a hostname (resolved without blocking). `credentials`:
## {"peer", "token"} from credentials() to reclaim a seat, or {} for a new
## player. Returns OK (progress comes as signals) or an Error.
func join(address: String, port: int, credentials: Dictionary = {}) -> Error:
	if _conn != null or _resolve_id >= 0:
		return ERR_ALREADY_IN_USE
	address = address.strip_edges()
	if address.begins_with("[") and address.ends_with("]"):
		address = address.substr(1, address.length() - 2)
	if address == "" or port < 1 or port > 65535:
		return ERR_INVALID_PARAMETER
	_is_host = false
	_address = address
	_port = port
	_claim = {}
	if credentials.has("peer") and credentials.has("token"):
		_claim = {"peer": _whole(credentials["peer"]), "token": str(credentials["token"])}
	_id = 0
	_token = ""
	if _claim.get("peer", 0) > 0:
		_id = _claim["peer"]
		_token = _claim["token"]
	_deadline = Time.get_ticks_msec() + connect_timeout_ms
	if address.is_valid_ip_address():
		return _connect_ip(address)
	_resolve_id = IP.resolve_hostname_queue_item(address, IP.TYPE_ANY)
	if _resolve_id < 0:
		_fail("Could not look up %s" % address)
		return ERR_CANT_RESOLVE
	_set_status(Status.RESOLVING, address)
	return OK


## Client: connect again to the same host with this transport's credentials
## (after connection_lost). NetSession keeps running on the same transport.
func reconnect() -> Error:
	if _is_host or _address == "":
		return ERR_UNCONFIGURED
	if status == Status.CONNECTING or status == Status.RESOLVING or status == Status.CONNECTED:
		return ERR_ALREADY_IN_USE
	_drop_connection()
	return join(_address, _port, credentials())


## Leave: tell the other side (best effort) and release the socket. A host
## that closes ends the game for everyone. Safe to call twice.
func close() -> void:
	if _conn != null:
		if _is_host:
			for p in _conn.get_peers():
				p.peer_disconnect()
		elif _server != null:
			_server.peer_disconnect()
		_conn.flush()
	if not _is_host:
		var gone: Array = _known.keys()
		gone.sort()
		_known = {}
		_queue = []
		for p in gone:
			_events.append(["peer_disconnected", p])
	_drop_connection()
	if _resolve_id >= 0:
		IP.erase_resolve_item(_resolve_id)
		_resolve_id = -1
	_set_status(Status.CLOSED, "")


## {"peer": id, "token": token}: what a client stores (with its
## NetSession.export_secrets()) to reclaim its seat after a restart. {}
## before the first admission. Never show the token to other players.
func credentials() -> Dictionary:
	if _is_host or _id <= 0 or _token == "":
		return {}
	return {"peer": _id, "token": _token}


func is_host() -> bool:
	return _is_host


## The port this transport listens on / connects to.
func port() -> int:
	return _port


## Split "host:port", "[v6]:port", "v6" or "host" into [host, port]
## (default_port when absent). For the join dialog.
static func split_address(text: String, default_port: int = DEFAULT_PORT) -> Array:
	text = text.strip_edges()
	if text.begins_with("["):
		var close_at := text.find("]")
		if close_at > 0:
			var h := text.substr(1, close_at - 1)
			var rest := text.substr(close_at + 1)
			if rest.begins_with(":") and rest.substr(1).is_valid_int():
				return [h, rest.substr(1).to_int()]
			return [h, default_port]
	if text.count(":") == 1:
		var parts := text.split(":")
		if parts[1].is_valid_int():
			return [parts[0], parts[1].to_int()]
	return [text, default_port]


# ---------------------------------------------------------------- UPnP (optional, best effort)

## Ask the router (UPnP IGD) to forward UDP `port` to this PC. Runs on a
## thread; the answer comes as upnp_finished("open", ok, message,
## external_ip) from poll(). Failure is normal (many routers disable UPnP):
## the host then forwards the port by hand. ERR_BUSY if a UPnP call is running.
func upnp_open(port: int = DEFAULT_PORT) -> Error:
	if _upnp_thread != null:
		return ERR_BUSY
	_upnp_port = port
	return _start_upnp("open")


## Remove the mapping upnp_open() made (also on a thread; upnp_finished("close", ...)).
## If an open is still running, the close follows it.
func upnp_close() -> Error:
	if _upnp_thread != null:
		_upnp_close_after = true
		return OK
	if _upnp == null:
		return ERR_UNCONFIGURED
	return _start_upnp("close")


func _start_upnp(op: String) -> Error:
	_upnp_thread = Thread.new()
	var err := _upnp_thread.start(_upnp_work.bind(op, _upnp_port, upnp_discover_ms, _upnp))
	if err != OK:
		_upnp_thread = null
	return err


## Worker thread: touches nothing but its arguments and _upnp_result.
func _upnp_work(op: String, port: int, discover_ms: int, existing: UPNP) -> void:
	var res := [op, false, "", ""]
	var u: UPNP = existing
	if op == "open":
		u = UPNP.new()
		var d := u.discover(discover_ms, 2, "InternetGatewayDevice")
		if d != UPNP.UPNP_RESULT_SUCCESS:
			res[2] = "No UPnP router found (error %d)" % d
		elif u.get_gateway() == null or not u.get_gateway().is_valid_gateway():
			res[2] = "No valid UPnP gateway"
		else:
			var m := u.add_port_mapping(port, port, "Tides of Brass", "UDP", 0)
			if m != UPNP.UPNP_RESULT_SUCCESS:
				res[2] = "The router refused the port mapping (error %d)" % m
			else:
				res[1] = true
				res[3] = u.query_external_address()
				res[2] = "UDP port %d forwarded" % port
	elif u != null:
		var m := u.delete_port_mapping(port, "UDP")
		res[1] = m == UPNP.UPNP_RESULT_SUCCESS
		res[2] = "Port mapping removed" if res[1] else "Could not remove the mapping (error %d)" % m
	_upnp_mutex.lock()
	_upnp_result = res
	if op == "open" and res[1]:
		_upnp_result.append(u)
	_upnp_mutex.unlock()


func _poll_upnp() -> void:
	if _upnp_thread == null:
		return
	_upnp_mutex.lock()
	var res := _upnp_result
	_upnp_mutex.unlock()
	if res.is_empty():
		return
	_upnp_thread.wait_to_finish()
	_upnp_thread = null
	_upnp_result = []
	if res[0] == "open":
		_upnp = res[4] if res.size() > 4 else null
	else:
		_upnp = null
	_events.append(["upnp_finished", res[0], res[1], res[2], res[3]])
	if _upnp_close_after:
		_upnp_close_after = false
		if _upnp != null:
			_start_upnp("close")


# ---------------------------------------------------------------- tests only

## Tests: drop the connection without telling the other side (a pulled
## cable or a crashed process). The host notices after its peer timeout.
func simulate_vanish() -> void:
	_drop_connection()
	_set_status(Status.CLOSED, "vanished")


## Tests: the host cuts a client's connection (the client sees
## connection_lost, as if its network dropped).
func debug_drop_peer(peer: int) -> void:
	var p: ENetPacketPeer = _peers.get(peer)
	if p != null and _is_host:
		p.peer_disconnect()
		_conn.flush()


## Tests: send raw bytes (host: to a peer id; client: to the host).
func debug_send_raw(peer: int, bytes: PackedByteArray) -> void:
	var p: ENetPacketPeer = _peers.get(peer) if _is_host else _server
	if p != null:
		p.send(CHANNEL, bytes, ENetPacketPeer.FLAG_RELIABLE)
		_conn.flush()


# ---------------------------------------------------------------- internals

func _connect_ip(ip: String) -> Error:
	var c := ENetConnection.new()
	var err := c.create_host(1, 1)
	if err != OK:
		_fail("Could not open a UDP socket")
		return ERR_CANT_CREATE
	var p := c.connect_to_host(ip, _port, 1)
	if p == null:
		c.destroy()
		_fail("Could not connect to %s" % _where())
		return ERR_CANT_CONNECT
	_apply_timeout(p)
	_conn = c
	_server = p
	_known = {}
	_set_status(Status.CONNECTING, _where())
	return OK


func _poll_resolve() -> void:
	if _resolve_id < 0:
		return
	var st := IP.get_resolve_item_status(_resolve_id)
	if st == IP.RESOLVER_STATUS_WAITING:
		if Time.get_ticks_msec() > _deadline:
			IP.erase_resolve_item(_resolve_id)
			_resolve_id = -1
			_fail("Timed out looking up %s" % _address)
		return
	var ip := ""
	if st == IP.RESOLVER_STATUS_DONE:
		ip = IP.get_resolve_item_address(_resolve_id)
	IP.erase_resolve_item(_resolve_id)
	_resolve_id = -1
	if ip == "" or not ip.is_valid_ip_address():
		_fail("Could not look up %s" % _address)
		return
	_connect_ip(ip)


func _where() -> String:
	return ("[%s]:%d" if _address.contains(":") else "%s:%d") % [_address, _port]


func _apply_timeout(p: ENetPacketPeer) -> void:
	p.set_timeout(32, peer_timeout_min_ms, maxi(peer_timeout_min_ms, peer_timeout_max_ms))


func _check_timeouts() -> void:
	var now := Time.get_ticks_msec()
	if _is_host:
		for p in _pending.keys():
			if now > _pending[p]:
				_pending.erase(p)
				_bad.erase(p)
				p.peer_disconnect_now()
	elif status == Status.CONNECTING and now > _deadline:
		_fail("No answer from %s (wrong address, host not running, or a firewall)" % _where())


func _on_enet_connect(peer: ENetPacketPeer) -> void:
	if _is_host:
		_apply_timeout(peer)
		_pending[peer] = Time.get_ticks_msec() + handshake_timeout_ms
		return
	if peer != _server:
		return
	var hi := {"x": "hi", "v": WIRE_VERSION, "id": 0, "token": ""}
	if _claim.get("peer", 0) > 0:
		hi["id"] = _claim["peer"]
		hi["token"] = _claim["token"]
	_raw_send(peer, JSON.stringify(hi))


func _on_enet_disconnect(peer: ENetPacketPeer) -> void:
	if _is_host:
		_pending.erase(peer)
		_bad.erase(peer)
		if _by_enet.has(peer):
			var id: int = _by_enet[peer]
			_by_enet.erase(peer)
			if _peers.get(id) == peer:
				_peers.erase(id)
				_host_peer_gone(id)
		return
	if peer != _server:
		return
	if status == Status.CONNECTED:
		_queue_lost_or_failed("The connection to the host was lost")
	elif status == Status.CONNECTING:
		_fail("The host at %s closed the connection" % _where())


## Client: lost (if it was in) or failed (if it never got in).
func _queue_lost_or_failed(reason: String) -> void:
	if _is_host:
		push_warning("EnetTransport: " + reason)
		return
	if status == Status.CONNECTED:
		var gone: Array = _known.keys()
		gone.sort()
		_known = {}
		_drop_connection()
		error_reason = reason
		for p in gone:
			_events.append(["peer_disconnected", p])
		_set_status(Status.LOST, reason)
		_events.append(["connection_lost", reason])
	else:
		_fail(reason)


func _fail(reason: String) -> void:
	_drop_connection()
	_known = {}
	_queue = []
	error_reason = reason
	_set_status(Status.FAILED, reason)
	_events.append(["connection_failed", reason])


func _drop_connection() -> void:
	if _conn != null:
		_conn.destroy()
	_conn = null
	_server = null
	_by_enet = {}
	_pending = {}
	_bad = {}
	if _is_host:
		var gone: Array = _peers.keys()
		_peers = {}
		for p in gone:
			_events.append(["peer_disconnected", p])


func _set_status(s: int, detail: String) -> void:
	status = s
	if s == Status.FAILED or s == Status.LOST:
		error_reason = detail
	_events.append(["status_changed", s, detail])


func _flush_events() -> void:
	while not _events.is_empty():
		var ev: Array = _events.pop_front()
		if ev[0] == "_send_queue":
			_send_queue()
			continue
		match ev.size():
			1: emit_signal(ev[0])
			2: emit_signal(ev[0], ev[1])
			3: emit_signal(ev[0], ev[1], ev[2])
			4: emit_signal(ev[0], ev[1], ev[2], ev[3])
			5: emit_signal(ev[0], ev[1], ev[2], ev[3], ev[4])


func _send_app(to: int, msg: Dictionary) -> void:
	if _is_host:
		if _conn == null:
			return
		var text := JSON.stringify({"x": "m", "from": _id, "m": msg})
		if not _size_ok(text):
			return
		if to == -1:
			for id in _peers:
				_raw_send(_peers[id], text)
		elif _peers.has(to):
			_raw_send(_peers[to], text)
		_conn.flush()
		return
	var env := JSON.stringify({"x": "m", "to": to, "m": msg})
	if not _size_ok(env):
		return
	if status == Status.CONNECTED:
		if to == -1 or _known.has(to):
			_raw_send(_server, env)
			_conn.flush()
	elif (status == Status.CONNECTING or status == Status.RESOLVING) and _queue.size() < MAX_QUEUED:
		_queue.append(env)


func _size_ok(text: String) -> bool:
	if text.to_utf8_buffer().size() > max_packet_bytes:
		push_error("EnetTransport: message of %d bytes is over the %d byte limit; not sent" %
			[text.to_utf8_buffer().size(), max_packet_bytes])
		return false
	return true


func _raw_send(p: ENetPacketPeer, text: String) -> void:
	if p != null:
		var b := text.to_utf8_buffer()
		max_sent_bytes = maxi(max_sent_bytes, b.size())
		p.send(CHANNEL, b, ENetPacketPeer.FLAG_RELIABLE)


## Parse a packet: a Dictionary or null (dropped, with a warning).
func _parse(peer: ENetPacketPeer, bytes: PackedByteArray) -> Variant:
	var why := ""
	var v = null
	if bytes.size() > max_packet_bytes:
		why = "%d bytes, over the %d byte limit" % [bytes.size(), max_packet_bytes]
	elif bytes.is_empty():
		why = "empty"
	else:
		var j := JSON.new()
		if j.parse(bytes.get_string_from_utf8()) != OK:
			why = "not JSON"
		else:
			v = j.data
			if not (v is Dictionary) or typeof(v.get("x")) != TYPE_STRING:
				why = "not an envelope"
	if why == "":
		return v
	_bad_packet(peer, why)
	return null


func _bad_packet(peer: ENetPacketPeer, why: String) -> void:
	dropped_packets += 1
	var n: int = _bad.get(peer, 0) + 1
	_bad[peer] = n
	if n <= 5:
		push_warning("EnetTransport: dropped a bad packet from %s:%d (%s)" %
			[peer.get_remote_address(), peer.get_remote_port(), why])
	if n > MAX_BAD_PACKETS and _is_host:
		push_warning("EnetTransport: cutting %s:%d after %d bad packets" %
			[peer.get_remote_address(), peer.get_remote_port(), n])
		peer.peer_disconnect_now()
		_on_enet_disconnect(peer)


func _on_packet(peer: ENetPacketPeer, bytes: PackedByteArray) -> void:
	if _is_host:
		_host_packet(peer, bytes)
	elif peer == _server:
		_client_packet(bytes)


# ---------------------------------------------------------------- host side

func _host_packet(peer: ENetPacketPeer, bytes: PackedByteArray) -> void:
	var env = _parse(peer, bytes)
	if env == null:
		return
	var x: String = env["x"]
	if _pending.has(peer):
		if x != "hi":
			_bad_packet(peer, "%s before the handshake" % x)
			return
		_handshake(peer, env)
		return
	if not _by_enet.has(peer):
		return  # cut or replaced: ignore
	if x != "m" or not (env.get("m") is Dictionary) or not _is_whole(env.get("to")):
		_bad_packet(peer, "bad message envelope")
		return
	var from: int = _by_enet[peer]
	var to := _whole(env["to"])
	var msg: Dictionary = env["m"]
	var relay := to == -1 or (to != HOST_ID and _peers.has(to))
	if relay and relay_filter.is_valid() and not relay_filter.call(from, to, msg):
		relay = false
	if relay:
		var text := JSON.stringify({"x": "m", "from": from, "m": msg})
		for id in _peers:
			if id != from and (to == -1 or id == to):
				_raw_send(_peers[id], text)
	if to == -1 or to == HOST_ID:
		_events.append(["message_received", from, msg])


func _handshake(peer: ENetPacketPeer, env: Dictionary) -> void:
	var reason := ""
	var id := 0
	if _whole(env.get("v")) != WIRE_VERSION:
		reason = "Different game version (network %s, host has %d)" % [str(env.get("v")), WIRE_VERSION]
	elif not _is_whole(env.get("id")) or typeof(env.get("token")) != TYPE_STRING:
		reason = "Bad handshake"
	else:
		id = _whole(env["id"])
		if id > 0:
			if not _tokens.has(id) or not _token_eq(str(_tokens[id]), str(env["token"])):
				reason = "This seat belongs to someone else (wrong rejoin token)"
		elif id == 0:
			if _peers.size() >= _max_clients:
				reason = "The game is full"
			elif _tokens.size() >= MAX_ISSUED_IDS:
				reason = "Too many players have joined this session"
		else:
			reason = "Bad handshake"
	_pending.erase(peer)
	if reason != "":
		_raw_send(peer, JSON.stringify({"x": "no", "reason": reason}))
		peer.peer_disconnect_later()
		return
	if id == 0:
		id = _next_id
		_next_id += 1
		_tokens[id] = Crypto.new().generate_random_bytes(16).hex_encode()
	# A correct claim for an id that is still connected: the old connection is
	# a ghost (crashed client not yet timed out). Replace it.
	if _peers.has(id):
		var old: ENetPacketPeer = _peers[id]
		_peers.erase(id)
		_by_enet.erase(old)
		old.peer_disconnect_now()
		_host_peer_gone(id)
	var others: Array = _peers.keys()
	others.sort()
	_peers[id] = peer
	_by_enet[peer] = id
	_raw_send(peer, JSON.stringify({"x": "ok", "id": id, "token": _tokens[id], "peers": [HOST_ID] + others}))
	var on := JSON.stringify({"x": "on", "peer": id})
	for o in others:
		_raw_send(_peers[o], on)
	_events.append(["peer_connected", id])


func _host_peer_gone(id: int) -> void:
	var off := JSON.stringify({"x": "off", "peer": id})
	for o in _peers:
		_raw_send(_peers[o], off)
	_events.append(["peer_disconnected", id])


## Constant-time compare (tokens).
static func _token_eq(a: String, b: String) -> bool:
	if a.length() != b.length() or a == "":
		return false
	var diff := 0
	for k in range(a.length()):
		diff |= a.unicode_at(k) ^ b.unicode_at(k)
	return diff == 0


# ---------------------------------------------------------------- client side

func _client_packet(bytes: PackedByteArray) -> void:
	var env = _parse(_server, bytes)
	if env == null:
		return
	match env["x"]:
		"ok":
			if status != Status.CONNECTING:
				return
			if not _is_whole(env.get("id")) or _whole(env["id"]) < 2 or typeof(env.get("token")) != TYPE_STRING \
					or not (env.get("peers") is Array):
				_bad_packet(_server, "bad admission")
				return
			_id = _whole(env["id"])
			_token = env["token"]
			_known = {}
			for p in env["peers"]:
				if _is_whole(p) and _whole(p) != _id:
					_known[_whole(p)] = true
			error_reason = ""
			_set_status(Status.CONNECTED, "")
			_events.append(["connected", _id])
			var ids: Array = _known.keys()
			ids.sort()
			for p in ids:
				_events.append(["peer_connected", p])
			# Sends made before admission (NetSession.join()'s hello) go out
			# after the peer_connected signals, as on a loopback network.
			_events.append(["_send_queue"])
		"no":
			_fail("Refused by the host: %s" % str(env.get("reason", "?")))
		"on", "off":
			if status != Status.CONNECTED or not _is_whole(env.get("peer")):
				_bad_packet(_server, "bad peer notice")
				return
			var p := _whole(env["peer"])
			if p == _id or p == HOST_ID:
				return
			if env["x"] == "on":
				_known[p] = true
				_events.append(["peer_connected", p])
			elif _known.erase(p):
				_events.append(["peer_disconnected", p])
		"m":
			if status != Status.CONNECTED or not _is_whole(env.get("from")) or not (env.get("m") is Dictionary):
				_bad_packet(_server, "bad message envelope")
				return
			var from := _whole(env["from"])
			if from != HOST_ID and not _known.has(from):
				_bad_packet(_server, "message from unknown peer %d" % from)
				return
			_events.append(["message_received", from, env["m"]])
		_:
			_bad_packet(_server, "unknown envelope %s" % str(env["x"]))


func _send_queue() -> void:
	var q := _queue
	_queue = []
	if status != Status.CONNECTED:
		return
	for env in q:
		_raw_send(_server, env)
	_conn.flush()


static func _is_whole(v) -> bool:
	if typeof(v) == TYPE_INT:
		return true
	return typeof(v) == TYPE_FLOAT and is_finite(v) and v == floor(v) and absf(v) < 9.0e15


static func _whole(v) -> int:
	return int(v) if _is_whole(v) else -2147483648
