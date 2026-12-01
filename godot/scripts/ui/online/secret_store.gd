extends RefCounted
## Local storage of this client's own sealed secrets (NetSession
## export_secrets(): per-slot cards and salts, Change Orders answers), so a
## client that restarts mid-game can still reveal what it committed
## (docs/ARCHITECTURE.md, "Pause and rejoin"). Never sent anywhere.
##
## One JSON file per (session, seat): user://net_secrets/<session key>_seat<k>.json.
## The session key is a digest of the lobby owner's peer id, the seed, the
## map and the session nonce, so files of another game are never imported,
## not even of an earlier game with the same seed and map. The nonce is a
## random string the lobby owner puts in the session (stamp_session(), right
## after NetSession.host()); the session travels whole to every joiner (lobby,
## welcome and start messages), so they all get it.
##   stamp_session(s)   lobby owner, after host() (LobbyScreen)
##   save(s, secrets)   after every lock-in and answer (OnlineController)
##   load_into(s)       on game_started, before the first reveal (OnlineLauncher)
##   erase(s)           at the end of the game (also drops its rejoin record)
##
## Rejoin records (ENet): user://net_secrets/rejoin.json maps the address a
## client joined ("host:port", lower case) to {key, peer, token, time}: the
## transport credentials (EnetTransport.credentials()) and the session key of
## the stored secrets. A restarted client that types the same address is
## offered "Rejoin game in progress"; the lobby then joins with the saved
## credentials and imports the secrets of that key (load_key_into()) before
## NetSession.join(). The token is never shown in the UI.
##   save_rejoin(s, address, creds)   when the game starts (OnlineController)
##   rejoin_record(address)           {} or the record (younger than REJOIN_MAX_AGE)
##   forget_rejoin(address)           after the host refused the token
## Settings > Online: clear_all() removes every file (secrets and rejoin records).
## Use via: const SecretStore = preload("res://scripts/ui/online/secret_store.gd")

## Folder for the files (tests may point it elsewhere).
static var base_dir := "user://net_secrets"
## Rejoin records older than this (seconds) are ignored.
const REJOIN_MAX_AGE := 3 * 24 * 3600


## The session key ("tob-secrets|host|seed|map|nonce", hashed).
static func session_key(session: Dictionary) -> String:
	return ("tob-secrets|%s|%s|%s|%s" % [str(session.get("host", "")), str(session.get("seed", "")),
		str(session.get("map", "")), str(session.get(NONCE_KEY, ""))]).sha256_text().substr(0, 20)


## Session field holding the per-game random nonce.
const NONCE_KEY := "nonce"


## A fresh random nonce (32 hex chars; never touches game state).
static func new_nonce() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


## Lobby owner, right after NetSession.host(): put a fresh nonce in the
## session (unless it has one) before anyone joins. Returns the nonce.
static func stamp_session(s, nonce: String = "") -> String:
	if s == null or s.session.is_empty():
		return ""
	if str(s.session.get(NONCE_KEY, "")) == "":
		s.session[NONCE_KEY] = nonce if nonce != "" else new_nonce()
	return str(s.session[NONCE_KEY])


static func path_for(session: Dictionary, seat: int) -> String:
	return "%s/%s_seat%d.json" % [base_dir, session_key(session), seat]


## Write the secrets of each local seat of `s` (secret keys end in "|<seat>").
static func save(s, secrets: Dictionary) -> void:
	if s.session.is_empty():
		return
	DirAccess.make_dir_recursive_absolute(base_dir)
	for seat in s.local_seats():
		var part := {}
		for k in secrets:
			if str(k).ends_with("|%d" % seat):
				part[k] = secrets[k]
		var f := FileAccess.open(path_for(s.session, seat), FileAccess.WRITE)
		if f == null:
			push_warning("SecretStore: can't write %s" % path_for(s.session, seat))
			continue
		f.store_string(JSON.stringify(part))
		f.close()


## Import what was stored for this session's local seats. Returns the
## number of secrets imported.
static func load_into(s) -> int:
	if s.session.is_empty():
		return 0
	var n := 0
	for seat in s.local_seats():
		var p := path_for(s.session, seat)
		if not FileAccess.file_exists(p):
			continue
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary and not d.is_empty():
			s.import_secrets(d)
			n += d.size()
	return n


static func has_any(s) -> bool:
	for seat in s.local_seats():
		if FileAccess.file_exists(path_for(s.session, seat)):
			return true
	return false


static func erase(s) -> void:
	if s == null or s.session.is_empty():
		return
	for seat in s.local_seats():
		var p := path_for(s.session, seat)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	var key := session_key(s.session)
	var recs := _read_rejoin()
	for a in recs.keys():
		if str(recs[a].get("key", "")) == key:
			recs.erase(a)
	_write_rejoin(recs)


## Import every stored secret file of session key `key` (a restarted client,
## before NetSession.join(): its session is not known yet). Returns the number
## of secrets imported.
static func load_key_into(s, key: String) -> int:
	var d := DirAccess.open(base_dir)
	if d == null or key == "":
		return 0
	var n := 0
	for f in d.get_files():
		if f.begins_with(key + "_seat") and f.ends_with(".json"):
			var data = JSON.parse_string(FileAccess.get_file_as_string(base_dir + "/" + f))
			if data is Dictionary and not data.is_empty():
				s.import_secrets(data)
				n += data.size()
	return n


# ---------------------------------------------------------------- rejoin records

## "host:port" in lower case ("[v6]:port" for IPv6), or "" for a bad address.
static func address_key(host: String, port: int) -> String:
	host = host.strip_edges().to_lower()
	if host.begins_with("[") and host.ends_with("]"):
		host = host.substr(1, host.length() - 2)
	if host == "" or port <= 0:
		return ""
	return ("[%s]:%d" if host.contains(":") else "%s:%d") % [host, port]


## Remember how to rejoin the game of session `s` at `address` (address_key()).
static func save_rejoin(s, address: String, creds: Dictionary) -> void:
	if s == null or s.session.is_empty() or address == "" or not creds.has("token"):
		return
	var recs := _read_rejoin()
	recs[address] = {"key": session_key(s.session), "peer": int(creds["peer"]), "token": str(creds["token"]),
		"time": int(Time.get_unix_time_from_system())}
	_write_rejoin(recs)


## The saved rejoin record for `address`: {key, peer, token, time}, or {}.
static func rejoin_record(address: String) -> Dictionary:
	var r = _read_rejoin().get(address, {})
	if not (r is Dictionary) or r.is_empty() or str(r.get("token", "")) == "":
		return {}
	if int(Time.get_unix_time_from_system()) - int(r.get("time", 0)) > REJOIN_MAX_AGE:
		return {}
	return {"key": str(r.get("key", "")), "peer": int(r.get("peer", 0)), "token": str(r["token"]),
		"time": int(r.get("time", 0))}


static func forget_rejoin(address: String) -> void:
	var recs := _read_rejoin()
	if recs.erase(address):
		_write_rejoin(recs)


static func _rejoin_path() -> String:
	return base_dir + "/rejoin.json"


static func _read_rejoin() -> Dictionary:
	if not FileAccess.file_exists(_rejoin_path()):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(_rejoin_path()))
	return d if d is Dictionary else {}


static func _write_rejoin(recs: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(base_dir)
	var f := FileAccess.open(_rejoin_path(), FileAccess.WRITE)
	if f == null:
		push_warning("SecretStore: can't write %s" % _rejoin_path())
		return
	f.store_string(JSON.stringify(recs))
	f.close()


# ---------------------------------------------------------------- clear all

## Number of files stored (secrets and the rejoin records).
static func file_count() -> int:
	var d := DirAccess.open(base_dir)
	return d.get_files().size() if d != null else 0


## Settings > Online > "Clear saved online data": remove every stored secret
## file and the rejoin records (the whole base_dir). Returns the number of
## files removed. Never during an online game (its secrets are needed to
## reveal what this client committed).
static func clear_all() -> int:
	var d := DirAccess.open(base_dir)
	if d == null:
		return 0
	var n := 0
	for f in d.get_files():
		if d.remove(f) == OK:
			n += 1
	DirAccess.remove_absolute(base_dir)
	return n
