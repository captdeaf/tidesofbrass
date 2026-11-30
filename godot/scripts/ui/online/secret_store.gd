extends RefCounted
## Local storage of this client's own sealed secrets (NetSession
## export_secrets(): per-slot cards and salts, Change Orders answers), so a
## client that restarts mid-game can still reveal what it committed
## (docs/ARCHITECTURE.md, "Pause and rejoin"). Never sent anywhere.
##
## One JSON file per (session, seat): user://net_secrets/<session key>_seat<k>.json.
## The session key is a digest of the lobby owner's peer id, the seed and the
## map, so files of another game are never imported.
##   save(s, secrets)   after every lock-in and answer (OnlineController)
##   load_into(s)       on game_started, before the first reveal (OnlineLauncher)
##   erase(s)           at the end of the game
## Use via: const SecretStore = preload("res://scripts/ui/online/secret_store.gd")

## Folder for the files (tests may point it elsewhere).
static var base_dir := "user://net_secrets"


static func session_key(session: Dictionary) -> String:
	return ("tob-secrets|%s|%s|%s" % [str(session.get("host", "")), str(session.get("seed", "")),
		str(session.get("map", ""))]).sha256_text().substr(0, 20)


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
