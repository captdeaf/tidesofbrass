extends "res://tests/net_test_case.gd"
## Online UI (M4 U1, godot-ui): loopback games in one process, each client
## with its own game UI (OnlineController + the real panels + the online
## overlay, on a stub board view, outside the scene tree). Human seats are
## played THROUGH THE PANELS (placement panel, planning tray, Change Orders
## box, market drawer) with the scripted deciders of net_test_case.gd, so a
## UI-driven game must equal the local reference game of the same deciders.
## Also: the online lobby screen (host, join, version refusal), own sealed
## cards in the overlay, the waiting list, no other player's sealed card in
## any UI node before its tick, pause / rejoin with secrets restored from
## user://, the lobby owner's kick, and the error screens.
## Over real ENet on 127.0.0.1 (random high ports), through the lobby
## screens: a full game (2 clients + a bot seat, equal hashes, version
## refusal, join addresses), port in use and a join to a closed port, and a
## lost connection -> Reconnect -> resume, then a restarted client using
## "Rejoin game in progress" with its saved credentials and secrets.

const OnlineController = preload("res://scripts/ui/online/online_controller.gd")
const OnlineOverlay = preload("res://scripts/ui/online/online_overlay.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
const Settings = preload("res://scripts/ui/common/settings.gd")
const PlanPreview = preload("res://scripts/ui/board/plan_preview.gd")
const CardView = preload("res://scripts/ui/common/card_view.gd")
const LobbyScreen = preload("res://scripts/ui/online/lobby_screen.gd")

const PANELS := {
	"Hud": "res://scenes/game/hud.tscn",
	"PlacementPanel": "res://scenes/game/placement_panel.tscn",
	"PlanningPanel": "res://scenes/game/planning_panel.tscn",
	"ChoicePanel": "res://scenes/game/choice_panel.tscn",
	"MarketPanel": "res://scenes/game/market_panel.tscn",
	"HandoffScreen": "res://scenes/game/handoff_screen.tscn",
}
const SECRET_DIR := "user://test_ui_online_secrets"
const SETTINGS := "user://test_ui_online_settings.cfg"


## Minimal board view: the signals and calls the panels use, no rendering.
class StubBoard extends Node2D:
	signal cell_clicked(cell: Vector2i, button: int)
	signal cell_hovered(cell: Vector2i, valid: bool)
	const HEX_SIZE := 112.0
	const TOKEN_HEX_SIZE := 256.0
	var camera = null
	var overlay_root := Node2D.new()
	var ships := {}
	var hover_state: Callable = Callable()
	var m = null

	func _init() -> void:
		add_child(overlay_root)

	func ship_sprite(_i: int):
		return null

	func set_highlight(_cells: Array, _c: Color = Color.WHITE) -> void:
		pass

	func clear_highlight() -> void:
		pass

	func set_ghost(_i, _c, _f) -> void:
		pass

	func clear_ghost() -> void:
		pass

	func sync() -> void:
		pass

	func set_mines_visible(_on: bool) -> void:
		pass

	func cell_to_world(c: Vector2i) -> Vector2:
		return Hex.to_pixel(c, HEX_SIZE)

	func world_to_cell(_p: Vector2) -> Vector2i:
		return Vector2i.ZERO


## One client's game UI.
class Client:
	var peer: int
	var game: Node
	var ctrl
	var board
	var preview
	var overlay
	var panels := {}
	var log: Array = []
	var playbacks := 0
	## Answer playback only every `slow` pumps (0 = at once): the session
	## must go on meanwhile and the requests must wait.
	var slow := 0
	var slow_count := 0
	var game_over := false
	var stats := {"choices": 0, "orders_checked": 0, "plans": 0, "buys": 0, "places": 0}

	func panel(k: String):
		return panels[k]

	func free_all() -> void:
		if is_instance_valid(game):
			game.free()


func _init() -> void:
	SecretStore.base_dir = SECRET_DIR
	Settings.path = SETTINGS


func _clean_secrets() -> void:
	if FileAccess.file_exists(SETTINGS):
		DirAccess.remove_absolute(SETTINGS)
	var d := DirAccess.open(SECRET_DIR)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(SECRET_DIR)


func _client(s) -> Client:
	var c := Client.new()
	c.peer = s.local_id()
	c.game = Node.new()
	c.game.name = "Game"
	c.ctrl = OnlineController.new()
	c.ctrl.name = "GameController"
	c.ctrl.auto_poll = false
	c.game.add_child(c.ctrl)
	c.board = StubBoard.new()
	c.board.name = "BoardView"
	c.game.add_child(c.board)
	var holder := Node.new()
	holder.name = "Panels"
	c.game.add_child(holder)
	c.preview = PlanPreview.new()
	c.preview.name = "PlanPreview"
	holder.add_child(c.preview)
	var ui := Node.new()
	ui.name = "UI"
	c.game.add_child(ui)
	var root := Control.new()
	root.name = "Root"
	ui.add_child(root)
	for k in PANELS:
		var n: Node = load(PANELS[k]).instantiate()
		n.name = k
		root.add_child(n)
		n._ready()
		c.panels[k] = n
	c.overlay = OnlineOverlay.new()
	c.overlay.name = "OnlineOverlay"
	root.add_child(c.overlay)
	c.overlay._ready()
	c.ctrl.setup({"net_session": s})
	c.board.m = c.ctrl.m
	c.preview.setup(c.ctrl, c.board)
	for k in PANELS:
		c.panels[k].setup(c.ctrl, c.board)
	c.overlay.setup(c.ctrl, c.board)
	var ctrl = c.ctrl
	ctrl.placement_requested.connect(func(i): c.log.append("placement:%d" % i))
	ctrl.plan_requested.connect(func(i): c.log.append("plan:%d" % i))
	ctrl.choice_requested.connect(func(i, _ch): c.log.append("choice:%d" % i))
	ctrl.shopping_requested.connect(func(i): c.log.append("shopping:%d" % i))
	ctrl.handoff_requested.connect(func(i, _r): c.log.append("handoff:%d" % i))
	ctrl.game_over.connect(func(_w): c.game_over = true)
	ctrl.match_replaced.connect(func(nm): c.board.m = nm)
	ctrl.playback_requested.connect(func(_ev):
		c.playbacks += 1
		if c.slow == 0:
			ctrl.playback_done())
	ctrl.start()
	return c


## Start a loopback game (net_test_case.start_net) and build a UI client for
## every peer once its match exists.
func _start(kinds: Array, owners: Array, seed: int, map: String = "map1") -> Dictionary:
	_clean_secrets()
	var ctx := start_net(kinds, owners, seed, map, true)
	ctx["clients"] = {}
	ctx["ui_hold"] = Callable()
	ctx["leak_checks"] = 0
	ctx["leak_candidates"] = 0
	for _k in range(50):
		var ready := true
		for p in ctx["sessions"]:
			if ctx["sessions"][p].m == null:
				ready = false
		if ready:
			break
		ctx["hub"].step()
		for p in ctx["sessions"]:
			ctx["sessions"][p].poll()
	for p in ctx["sessions"]:
		check(ctx["sessions"][p].m != null, "peer %d has its match" % p)
		ctx["clients"][p] = _client(ctx["sessions"][p])
	return ctx


func _free(ctx: Dictionary) -> void:
	for p in ctx["clients"]:
		ctx["clients"][p].free_all()
	ctx["clients"].clear()
	_clean_secrets()


## Step the network, poll every client's UI and play the human seats through
## the panels, until stop() or every session is over / failed and idle.
func ui_pump(ctx: Dictionary, max_steps: int, stop: Callable = Callable()) -> int:
	var hub = ctx["hub"]
	for k in range(max_steps):
		if stop.is_valid() and stop.call():
			return k
		hub.step()
		for p in ctx["sessions"].keys():
			if not hub.is_online(p) or hub.endpoint(p) != ctx["sessions"][p].transport:
				continue
			var c: Client = ctx["clients"].get(p)
			if c != null and c.ctrl.s == ctx["sessions"][p]:
				c.ctrl.poll()
				_tick_playback(c)
			else:
				ctx["sessions"][p].poll()
		for p in ctx["clients"].keys():
			if hub.is_online(p) and ctx["clients"][p].ctrl.s == ctx["sessions"][p]:
				_check_privacy_ui(ctx, p)
				_drive_ui(ctx, p)
		if not stop.is_valid() and _ui_settled(ctx):
			return k
	return max_steps


## Every session over or failed, the network idle and every UI done playing back.
func _ui_settled(ctx: Dictionary) -> bool:
	if not _settled(ctx):
		return false
	for p in ctx["clients"]:
		var c: Client = ctx["clients"][p]
		if c.ctrl.s == ctx["sessions"].get(p) and not c.ctrl.presentation_idle():
			return false
	return true


func _tick_playback(c: Client) -> void:
	if c.slow > 0 and not c.ctrl.playback_view.is_empty():
		c.slow_count += 1
		if c.slow_count >= c.slow:
			c.slow_count = 0
			c.ctrl.playback_done()


## Answer the open panel of peer p's client the way the scripted decider
## would (net_test_case), through the panel's own calls.
func _drive_ui(ctx: Dictionary, p: int) -> void:
	var c: Client = ctx["clients"][p]
	var s = c.ctrl.s
	var seat: int = c.ctrl.seat
	var seed: int = ctx["seed"]
	if seat < 0 or s.state != NetSession.State.PLAYING:
		return
	var guard := 0
	while guard < 8:
		guard += 1
		var kind: String = c.ctrl.open_request
		if kind == "" or s.paused:
			return
		if ctx["ui_hold"].is_valid() and ctx["ui_hold"].call(ctx, p, kind):
			return
		var err := ""
		match kind:
			"placement":
				var pp = c.panel("PlacementPanel")
				check_eq(pp.player, seat, "placement panel open for my seat")
				var pick := human_place(s.m, seat, seed)
				check(pp.choose_cell(pick[0]), "choose a legal hex")
				pp.facing = pick[1]
				pp._on_confirm()
				err = pp._status.text if pp.player >= 0 else ""
				c.stats["places"] += 1
			"plan":
				var pl = c.panel("PlanningPanel")
				check_eq(pl.player, seat, "planning panel open for my seat")
				check_eq(c.log.count("handoff:%d" % seat), 0, "no handoff cover online")
				var plan := human_plan(s.m, seat, seed)
				for t in range(3):
					if plan[t] != "":
						check(pl.place_card(plan[t], t), "place %s in slot %d" % [plan[t], t])
				check_eq(c.preview.player, seat, "preview shows my plan")
				pl._submit()
				err = pl._status.text if pl.player >= 0 else ""
				c.stats["plans"] += 1
				if err == "":
					check_eq(s.own_plan(seat), plan, "the session holds my real plan")
			"choice":
				err = _answer_via_panel(c, seed)
			"shopping":
				var mp = c.panel("MarketPanel")
				check_eq(mp.shopper, seat, "market drawer open for my seat")
				var row := human_shop_step(s.m, seat, seed)
				if row >= 0:
					err = c.ctrl.buy(seat, row)   # what the drawer's Buy button calls
					c.stats["buys"] += 1
				else:
					mp._on_done()
					err = mp._feedback_text if mp.shopper >= 0 else ""
		if err != "":
			ctx["errors"].append("peer %d %s: %s" % [p, kind, err])
			return


## Change Orders through the choice box: the options are the session's real
## free cards, the preview uses the real cards.
func _answer_via_panel(c: Client, seed: int) -> String:
	var s = c.ctrl.s
	var seat: int = c.ctrl.seat
	var cp = c.panel("ChoicePanel")
	check_eq(cp.player, seat, "choice box open for my seat")
	var opts: Dictionary = s.choice_options(seat)
	var own: Array = s.own_plan(seat)
	check_eq(cp.choice.get("cards", []), opts["cards"], "choice cards are choice_options().cards")
	check_eq(cp.my_plan, own, "choice box shows my real plan")
	check(not (Match.SEALED in cp.my_plan), "no sealed '?' in my own plan")
	var ans := human_answer(s.m, seat, seed, own)
	c.stats["choices"] += 1
	if ans.is_empty():
		cp._on_decline()
	else:
		cp.select_card(ans["card"])
		cp.select_slot(int(ans["slot"]))
		var want := own.duplicate()
		want[int(ans["slot"])] = ans["card"]
		var after: Array = cp._plan_after()
		var t0: int = int(opts["tick"]) + 1
		check_eq(after.slice(t0), want.slice(t0), "the preview plan holds the real new card")
		check(not (Match.SEALED in after.slice(t0)), "no '?' in the previewed plan")
		check_eq(c.preview.player, seat, "the preview follows the answer")
		cp._on_confirm()
	return cp._status.text if cp.player >= 0 else ""


## Ticks of the current turn already resolved in m (their cards are public).
func _revealed_ticks(m) -> int:
	match m.phase:
		Match.Phase.REVEALING, Match.Phase.CHOOSING:
			return m.next_tick()
		Match.Phase.MARKET, Match.Phase.GAME_OVER:
			return 3
	return 0


## Privacy of the online UI for client p, at every new state:
## - the data path: this client's view of any other seat's unrevealed slot
##   is "?" or "" (never a card id);
## - the private panels (planning tray, Change Orders box, "Your orders")
##   only ever hold this player's own cards;
## - the waiting list says only who is locked in, never a card;
## - the log names a card of the current turn only for a tick that has
##   been resolved.
## (Every card a player can play is public as a holding, so a plain search
## for card ids would prove nothing: the secret is which slot holds it.)
func _check_privacy_ui(ctx: Dictionary, p: int) -> void:
	var c: Client = ctx["clients"][p]
	var s = c.ctrl.s
	var m = s.m
	if m == null or m.phase == Match.Phase.PLACEMENT:
		return
	var stamp := "%d|%d|%s" % [m.actions.size(), c.ctrl.playback_view.size(), c.ctrl.open_request]
	if c.get_meta("leak_stamp", "") == stamp:
		return
	c.set_meta("leak_stamp", stamp)
	ctx["leak_checks"] += 1
	var seat: int = c.ctrl.seat
	var done := _revealed_ticks(m)
	for j in range(m.players.size()):
		if j == seat:
			continue
		var pv: Array = c.ctrl.own_plan_view(j)
		for k in range(done, 3):
			# A slot revealed for the tick about to resolve is public already.
			var just_revealed: bool = m.phase == Match.Phase.REVEALING and k == m.next_tick()
			check(pv[k] == "" or pv[k] == Match.SEALED or just_revealed,
				"peer %d sees seat %d's sealed slot %d as %s" % [p, j, k, pv[k]])
			if pv[k] == Match.SEALED:
				ctx["leak_candidates"] += 1
	var mine := {"": true}
	if seat >= 0:
		for id in m.players[seat].hand + m.players[seat].played + s.own_plan(seat):
			mine[id] = true
	for node in [c.panel("PlanningPanel"), c.panel("ChoicePanel"), c.overlay]:
		for n in node.find_children("*", "", true, false):
			if "card_id" in n and n.get("card_id") is String:
				check(mine.has(n.card_id), "peer %d: %s shows %s, not one of my cards" % [p, node.name, n.card_id])
	c.overlay.refresh()
	for row in c.overlay._rows.get_children():
		var st: String = row.get_node("Status").text
		check(st in ["", "locked in", "ready", "disconnected", "thinking...", "placing...", "planning...",
			"sealing...", "revealing...", "choosing...", "shopping...", "waiting..."], "peer %d: row status %s" % [p, st])
	var log_text: String = c.panel("Hud").log_text()
	var at := log_text.rfind("Turn %d" % m.turn)
	if at >= 0 and m.phase != Match.Phase.MARKET and m.phase != Match.Phase.GAME_OVER:
		for line in log_text.substr(at).split("
"):
			if line.begins_with("Tick "):
				var k := line.substr(5, 1).to_int()
				check(k <= done, "peer %d: log line for an unresolved tick: %s" % [p, line])
				ctx["log_lines_checked"] = ctx.get("log_lines_checked", 0) + 1


## Own sealed cards: once locked in, the overlay shows exactly own_plan().
func _check_own_orders(c: Client) -> bool:
	var s = c.ctrl.s
	if c.ctrl.seat < 0 or not (s.phase() in ["planning", "revealing", "choosing"]) or c.ctrl.open_request == "plan":
		return false
	var own: Array = s.own_plan(c.ctrl.seat)
	if own.size() != 3:
		return false
	c.overlay.refresh()
	check(c.overlay.shows(c.overlay._orders), "peer %d: 'Your orders' shown" % c.peer)
	var ids := []
	for cv in c.overlay._order_cards:
		ids.append(cv.card_id)
	check_eq(ids, own, "peer %d: overlay shows my real sealed cards" % c.peer)
	c.stats["orders_checked"] += 1
	return true


func _row_status(c: Client, i: int) -> String:
	c.overlay.refresh()
	var row = c.overlay._rows.get_node_or_null("Seat%d" % i)
	return row.get_node("Status").text if row != null else "(none)"


# ---------------------------------------------------------------- full game

## 3 clients (+ a bot run by the host) play a whole game through their UIs;
## one plays back slowly. Equal to the local reference game, same hashes on
## every client, no sealed card of another player in any UI node.
func test_ui_online_full_game_three_clients() -> bool:
	var kinds := ["human", "human", "human", "easy"]
	var seeds := find_seeds(kinds, "map1", func(st): return st["sealed_answers"] > 0 and st["disclosures"] > 0,
		[5, 11, 23, 37, 51, 61, 77, 91, 103, 117], 1)
	check(not seeds.is_empty(), "a seed with Change Orders and steals")
	var seed: int = seeds[0] if not seeds.is_empty() else 5
	var ctx := _start(kinds, [HOST, 2, 3, HOST], seed)
	ctx["clients"][3].slow = 3
	var orders := {"n": 0}
	var saw_queue := {"n": 0}
	ui_pump(ctx, 40000, func():
		for p in ctx["clients"]:
			var c: Client = ctx["clients"][p]
			if _check_own_orders(c):
				orders["n"] += 1
			if not c.ctrl.presentation_idle() and c.ctrl.open_request == "":
				saw_queue["n"] += 1
		return _ui_settled(ctx))
	check_matches_reference(ctx, "UI game (seed %d)" % seed)
	var choices := 0
	for p in ctx["clients"]:
		var c: Client = ctx["clients"][p]
		check(c.game_over, "peer %d: the UI reached the end" % p)
		check(c.panel("Hud").end_screen().visible, "peer %d: end screen shown" % p)
		check(not c.panel("Hud").end_screen().rematch_button.visible, "peer %d: no rematch online" % p)
		check(c.stats["plans"] > 0, "peer %d planned through the tray" % p)
		check(c.stats["places"] == 1, "peer %d placed through the panel" % p)
		check(c.playbacks > 0, "peer %d played back turns" % p)
		check_eq(c.log.filter(func(x): return x.begins_with("handoff")), [], "peer %d: no handoff" % p)
		check(not SecretStore.has_any(c.ctrl.s), "peer %d: stored secrets deleted at the end" % p)
		check(c.panel("Hud").log_text().contains("Game over"), "peer %d: log shows the end" % p)
		choices += c.stats["choices"]
	check(choices > 0, "Change Orders answered through the choice box")
	check(orders["n"] > 0, "own sealed cards checked in the overlay")
	check(saw_queue["n"] > 0, "the slow client queued playback while the game went on")
	check(ctx["leak_checks"] > 0 and ctx["leak_candidates"] > 0 and ctx.get("log_lines_checked", 0) > 0,
		"privacy scan ran on sealed slots (%d checks, %d sealed slots, %d log lines)" % [ctx["leak_checks"],
			ctx["leak_candidates"], ctx.get("log_lines_checked", 0)])
	_free(ctx)
	return true


# ---------------------------------------------------------------- waiting list

## Who has locked in and who we wait for, on every client; the planning tray
## closes on lock-in and the overlay shows my sealed cards.
func test_ui_online_waiting_list_and_own_orders() -> bool:
	var ctx := _start(["human", "human", "random"], [HOST, 2, HOST], 13)
	var hold := {"on": true}
	ctx["ui_hold"] = func(c, p, kind): return hold["on"] and p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 2
	ui_pump(ctx, 20000, func():
		var hs = ctx["sessions"][HOST]
		return hs.m.turn >= 2 and hs.phase() == "planning" and hs.locked_in().has(1) and ctx["hub"].idle())
	var host: Client = ctx["clients"][HOST]
	var c2: Client = ctx["clients"][2]
	check_eq(host.ctrl.open_request, "plan", "host's tray still open")
	check_eq(c2.ctrl.open_request, "", "peer 2's tray closed after lock-in")
	check_eq(host.ctrl.waiting_for(), [0], "everyone waits for Red")
	check_eq(c2.ctrl.waiting_for(), [0], "peer 2 waits for Red too")
	check_eq(_row_status(c2, 0), "planning...", "peer 2 sees Red planning")
	check_eq(_row_status(c2, 1), "locked in", "peer 2 sees itself locked in")
	check_eq(_row_status(host, 1), "locked in", "host sees Blue locked in")
	check_eq(_row_status(host, 2), "locked in", "the bot locked in at once")
	check(c2.ctrl.status_text().contains("waiting for Red"), "HUD line: " + c2.ctrl.status_text())
	check(_check_own_orders(c2), "peer 2 shows its sealed cards")
	check(not host.overlay.shows(host.overlay._orders), "no orders box while the tray is open")
	check(host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1") == null, "no Remove for a player who locked in")
	check(host.overlay._rows.get_node("Seat0").get_node_or_null("Kick0") == null, "no Remove for yourself")
	hold["on"] = false
	# Revealing: a brief "revealing tick k" state on the status line.
	var seen := {"revealing": false}
	ui_pump(ctx, 2000, func():
		if ctx["sessions"][2].phase() == "revealing":
			var c: Client = ctx["clients"][2]
			c.overlay.refresh()
			if c.overlay._phase_label.text.contains("revealing tick"):
				seen["revealing"] = true
		return ctx["sessions"][HOST].m.turn >= 3)
	check(seen["revealing"], "the overlay showed 'revealing tick k'")
	ctx["ui_hold"] = Callable()
	ui_pump(ctx, 40000)
	check_matches_reference(ctx, "waiting list game")
	_free(ctx)
	return true


# ---------------------------------------------------------------- pause and rejoin

## Peer 2 locks in, its client dies; the host's game pauses (overlay, tray
## kept open, inputs refused); a restarted client rejoins with the secrets
## its first run stored in user:// and the game finishes.
func test_ui_online_disconnect_pause_rejoin_with_stored_secrets() -> bool:
	var ctx := _start(["human", "human", "easy"], [HOST, 2, HOST], 21)
	var hold := {"on": true}
	ctx["ui_hold"] = func(c, p, kind): return hold["on"] and p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 2
	ui_pump(ctx, 20000, func():
		var hs = ctx["sessions"][HOST]
		return hs.m.turn >= 2 and hs.locked_in().has(1) and ctx["hub"].idle())
	var s2 = ctx["sessions"][2]
	check(SecretStore.has_any(s2), "peer 2's secrets are in user://")
	check(not s2.own_plan(1).is_empty(), "peer 2 locked in")
	# Peer 2's process dies.
	ctx["clients"][2].free_all()
	ctx["clients"].erase(2)
	ctx["hub"].disconnect_peer(2)
	ui_pump(ctx, 3, func(): return false)
	var host: Client = ctx["clients"][HOST]
	host.overlay.refresh()
	check(host.ctrl.s.paused, "host paused")
	check(host.overlay.shows(host.overlay._pause), "paused screen shown")
	var c1: String = host.ctrl.m.players[1].color
	check(host.overlay._pause_text.text.contains(c1), "names %s: %s" % [c1, host.overlay._pause_text.text])
	check(host.overlay._pause_buttons.get_node_or_null("Kick1") != null, "host gets a Remove button")
	check_eq(host.ctrl.open_request, "plan", "the host's tray stays open under the overlay")
	var pl = host.panel("PlanningPanel")
	pl._submit()
	check(pl._status.text.contains("paused"), "lock-in refused while paused: " + pl._status.text)
	check(host.ctrl.status_text().contains("Paused"), "HUD line: " + host.ctrl.status_text())
	# The restarted client: a fresh session (the launcher restores user://
	# secrets on game_started), rejoins, gets a new UI.
	var fresh = OnlineLauncher.make_session(ctx["hub"].connect_peer(2))
	ctx["sessions"][2] = fresh
	ctx["fresh"] = [2]
	fresh.join()
	for _k in range(20):
		if fresh.m != null:
			break
		ctx["hub"].step()
		fresh.poll()
		host.ctrl.poll()
	check(fresh.m != null, "the restarted client rebuilt the game from the log")
	check(not fresh.own_plan(1).is_empty(), "its sealed plan came back from user://")
	ctx["clients"][2] = _client(fresh)
	hold["on"] = false
	ui_pump(ctx, 40000)
	host.overlay.refresh()
	check(not host.overlay.shows(host.overlay._pause), "pause screen gone")
	check_matches_reference(ctx, "rejoin with stored secrets")
	_free(ctx)
	return true


## Peer 3 drops; the host presses Remove on the paused screen; peer 2 sees
## the freeze resolve and the removal in its log; the game finishes.
func test_ui_online_host_kicks_disconnected_player() -> bool:
	var ctx := _start(["human", "human", "human"], [HOST, 2, 3], 33)
	ctx["ui_hold"] = func(c, p, kind): return p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 2
	ui_pump(ctx, 20000, func():
		var hs = ctx["sessions"][HOST]
		return hs.m.turn >= 2 and hs.locked_in() == [1, 2] and ctx["hub"].idle())
	check_eq(ctx["sessions"][HOST].m.turn, 2, "turn 2, Red still planning")
	ctx["clients"][3].free_all()
	ctx["clients"].erase(3)
	ctx["hub"].disconnect_peer(3)
	ui_pump(ctx, 3, func(): return false)
	var host: Client = ctx["clients"][HOST]
	var c2: Client = ctx["clients"][2]
	host.overlay.refresh()
	c2.overlay.refresh()
	check(c2.overlay.shows(c2.overlay._pause), "peer 2 paused")
	check(c2.overlay._pause_buttons.get_child_count() == 0, "no Remove button for a non-host")
	var b = host.overlay._pause_buttons.get_node_or_null("Kick2")
	check(b != null, "Remove Green on the host's paused screen")
	if b != null:
		b.pressed.emit()
	host.overlay.refresh()
	check(host.ctrl.s.kick_in_progress(), "the removal is being agreed")
	check_eq(host.overlay._pause_title.text, "Removing a player...", "the host sees the freeze")
	var notices := []
	c2.ctrl.notice.connect(func(t): notices.append(t))
	ui_pump(ctx, 200, func(): return not ctx["sessions"][2].kick_in_progress() and ctx["sessions"][2].kicked_seats() == [2])
	check_eq(c2.ctrl.s.kicked_seats(), [2], "Green removed on peer 2")
	check(notices.any(func(t): return t.contains("removed Green")), "peer 2 got a notice: %s" % str(notices))
	ui_pump(ctx, 50, func(): return false)
	check(c2.panel("Hud").log_text().contains("removed by the lobby owner"), "the removal is in peer 2's log")
	c2.overlay.refresh()
	check(not c2.overlay.shows(c2.overlay._pause), "peer 2 resumed")
	ctx["sessions"].erase(3)
	ctx["ui_hold"] = Callable()
	ui_pump(ctx, 40000)
	check_clients_agree(ctx, "kick through the UI")
	check(ctx["sessions"][HOST].m.is_over(), "the game finished")
	_free(ctx)
	return true


# ---------------------------------------------------------------- errors

func test_ui_online_desync_screen() -> bool:
	var ctx := _start(["human", "human", "random"], [HOST, 2, HOST], 5)
	ui_pump(ctx, 2000, func(): return ctx["sessions"][2].m.turn == 1 and ctx["sessions"][2].phase() == "planning")
	var s2 = ctx["sessions"][2]
	s2.m.market_discard.append(s2.m.market_row[0])   # tamper with one client
	ui_pump(ctx, 4000)
	for p in ctx["clients"]:
		var c: Client = ctx["clients"][p]
		c.overlay.refresh()
		check_eq(c.ctrl.error_kind(), "desync", "peer %d stopped on a desync" % p)
		check(c.overlay.shows(c.overlay._error), "peer %d: error screen" % p)
		check_eq(c.overlay._error_title.text, "Desync on turn 1", "peer %d: names the turn" % p)
		check_eq(c.ctrl.open_request, "", "peer %d: no panel left open" % p)
	_free(ctx)
	return true


## A restarted client without its stored secrets freezes (D3, secret_lost):
## its frozen screen tells the player plainly that the lobby owner has to
## remove them. The host is not frozen; it sees the stalled player, and the
## frozen client's report with a Remove button; it removes Blue, the client
## thaws and watches, and the game finishes.
func test_ui_online_secret_lost_screen_and_kick() -> bool:
	var ctx := _start(["human", "human", "easy"], [HOST, 2, HOST], 45)
	var hold := {"on": true}
	ctx["ui_hold"] = func(c, p, kind): return hold["on"] and p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 2
	ui_pump(ctx, 20000, func():
		var hs = ctx["sessions"][HOST]
		return hs.m.turn >= 2 and hs.locked_in().has(1) and ctx["hub"].idle())
	ctx["clients"][2].free_all()
	ctx["clients"].erase(2)
	ctx["hub"].disconnect_peer(2)
	_clean_secrets()   # the restarted PC has nothing stored
	var fresh = OnlineLauncher.make_session(ctx["hub"].connect_peer(2))
	ctx["sessions"][2] = fresh
	fresh.join()
	for _k in range(20):
		if fresh.m != null:
			break
		ctx["hub"].step()
		fresh.poll()
		ctx["clients"][HOST].ctrl.poll()
	check(fresh.m != null, "the restarted client got the game")
	if fresh.m == null:
		_free(ctx)
		return true
	ctx["clients"][2] = _client(fresh)
	hold["on"] = false
	ui_pump(ctx, 400, func(): return fresh.frozen() and ctx["sessions"][HOST].reports().size() > 0 and ctx["hub"].idle())
	var c2: Client = ctx["clients"][2]
	var blue: String = fresh.m.players[1].color
	c2.overlay.refresh()
	check_eq(fresh.freeze_kind(), "secret_lost", "the restarted client can't reveal: frozen")
	check_eq(fresh.error_kind, "", "not a fatal error")
	check_eq(c2.ctrl.error_kind(), "", "no error screen kind")
	check(not c2.overlay.shows(c2.overlay._error), "no error screen")
	check(c2.overlay.shows(c2.overlay._frozen), "frozen screen shown")
	check_eq(c2.overlay._frozen_title.text, "Game frozen: your sealed cards were lost", "plain title for the owner")
	check(c2.overlay._frozen_text.text.contains("has to remove you"), "says what happens: " + c2.overlay._frozen_text.text)
	check(c2.overlay._frozen_text.text.contains("Waiting for the lobby owner"), "non-host waits")
	check_eq(c2.overlay._frozen_buttons.get_child_count(), 0, "no Remove button for a non-host")
	check(c2.ctrl.status_text().contains("frozen"), "HUD line: " + c2.ctrl.status_text())
	var host: Client = ctx["clients"][HOST]
	check(not ctx["sessions"][HOST].frozen(), "the host is not frozen: it waits for Blue")
	check_eq(host.ctrl.waiting_for(), [1], "the host waits for Blue")
	host.overlay.refresh()
	check(not host.overlay.shows(host.overlay._frozen), "no frozen screen on the host")
	check(host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1") == null, "no row Remove before the player stalls")
	check(host.overlay.shows(host.overlay._reports_box), "the host sees the frozen client's report")
	var rt: String = host.overlay._reports_box.get_node("ReportText").text
	check(rt.contains(blue) and rt.contains("froze"), "the report names %s: %s" % [blue, rt])
	host.overlay.stall_seconds = 0.0
	host.overlay.refresh()
	check(host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1") != null, "Remove on the stalled player's row")
	var kb = host.overlay._reports_box.get_node_or_null("ReportKick1")
	check(kb != null, "Remove %s next to the report" % blue)
	if kb != null:
		kb.pressed.emit()
	ui_pump(ctx, 400, func(): return not fresh.frozen() and not fresh.kick_in_progress() and ctx["hub"].idle())
	check_eq(ctx["sessions"][HOST].kicked_seats(), [1], "Blue was removed")
	c2.overlay.refresh()
	check(not fresh.frozen(), "the restarted client thawed")
	check(not c2.overlay.shows(c2.overlay._frozen), "its frozen screen is gone")
	host.overlay.refresh()
	check(not host.overlay.shows(host.overlay._reports_box), "reports cleared by the removal")
	ui_pump(ctx, 40000)
	check(ctx["sessions"][HOST].m.is_over(), "the host's game finished")
	check(fresh.state == NetSession.State.OVER, "the removed player watched to the end")
	check(c2.game_over, "its UI reached the end")
	_free(ctx)
	return true


## Peer 2 reveals a card it did not commit (a cheating client). D3: the host
## and peer 3 freeze naming Yellow (no error screen); the host's frozen
## screen has "Remove Yellow", peer 3's says it waits for the lobby owner.
## The host removes Yellow from the frozen screen, the freeze lifts on every
## client with a notice, and the game finishes equal to a reference game in
## which Yellow was removed at that tick.
func test_ui_online_violation_screen_names_the_seat() -> bool:
	var ctx := _start(["human", "human", "human"], [HOST, 2, 3], 5)
	ctx["hub"].mutate = func(from, _to, msg):
		if from == 2 and str(msg.get("t")) == Protocol.SLOT and int(msg["turn"]) == 2:
			msg["card"] = "heave_to__hold" if msg["card"] != "heave_to__hold" else "full_ahead__s2"
		return msg
	var hs = ctx["sessions"][HOST]
	ui_pump(ctx, 30000, func(): return hs.frozen() and ctx["sessions"][3].frozen() and ctx["hub"].idle())
	var host: Client = ctx["clients"][HOST]
	var c3: Client = ctx["clients"][3]
	var yellow: String = hs.m.players[1].color
	for c in [host, c3]:
		c.overlay.refresh()
		check_eq(c.ctrl.error_kind(), "", "peer %d: not a fatal error" % c.peer)
		check(not c.overlay.shows(c.overlay._error), "peer %d: no error screen" % c.peer)
		check(c.overlay.shows(c.overlay._frozen), "peer %d: frozen screen" % c.peer)
		check_eq(c.overlay._frozen_title.text, "Game frozen: %s sent an invalid move" % yellow, "peer %d: title" % c.peer)
		check(c.overlay.shows(c.overlay._frozen_reason) and c.overlay._frozen_reason.text.contains("seat 1"),
			"peer %d: the reason in small text: %s" % [c.peer, c.overlay._frozen_reason.text])
		check_eq(c.overlay.phase_text(), "Game frozen", "peer %d: status line" % c.peer)
	check(c3.overlay._frozen_text.text.contains("Waiting for the lobby owner"), "peer 3 waits: " + c3.overlay._frozen_text.text)
	check_eq(c3.overlay._frozen_buttons.get_child_count(), 0, "no Remove for a non-host")
	check(host.overlay._frozen_text.text.contains("As the lobby owner"), "the host is told to act")
	var b = host.overlay._frozen_buttons.get_node_or_null("Kick1")
	check(b != null and b.text == "Remove %s" % yellow, "Remove %s on the host's frozen screen" % yellow)
	check(host.overlay._frozen_buttons.get_node_or_null("Kick2") == null, "no Remove for an innocent seat")
	check_eq(host.ctrl.s.input_needed(0), "", "nothing asked while frozen")
	if b != null:
		var turn: int = hs.m.turn
		var tick: int = hs.m.next_tick()
		var notices := []
		c3.ctrl.notice.connect(func(t): notices.append(t))
		ctx["hub"].mutate = Callable()
		b.pressed.emit()
		ui_pump(ctx, 400, func(): return not hs.frozen() and not ctx["sessions"][3].frozen() and not hs.kick_in_progress() \
			and ctx["hub"].idle())
		for c in [host, c3]:
			c.overlay.refresh()
			check(not c.overlay.shows(c.overlay._frozen), "peer %d: the frozen screen went away" % c.peer)
		check(notices.any(func(t): return t.contains("play resumes")), "peer 3 got a notice: %s" % str(notices))
		ui_pump(ctx, 40000)
		check_matches_reference(ctx, "UI: cheater removed from the frozen screen",
			{"seat": 1, "turn": turn, "tick": tick, "at": "reveals"})
	_free(ctx)
	return true


## A removal that waits for a silent member: the host sees who it waits for,
## "Remove <player> instead" and "Cancel removal"; cancelling releases
## everyone and the game goes on unchanged (equal to the reference).
func test_ui_online_cancel_removal() -> bool:
	var ctx := _start(["human", "human", "human"], [HOST, 2, 3], 33)
	var hold := {"on": true}
	ctx["ui_hold"] = func(c, p, kind): return hold["on"] and p == 2 and kind == "plan" and c["sessions"][2].m.turn >= 2
	var hs = ctx["sessions"][HOST]
	ui_pump(ctx, 20000, func(): return hs.m.turn >= 2 and hs.locked_in() == [0, 2] and ctx["hub"].idle())
	check_eq(hs.waiting_for(), [1], "everyone waits for Yellow")
	ctx["hub"].drop_filter = func(from, _to, msg): return from == 3 and str(msg.get("t")) == Protocol.KICK_ACK
	var host: Client = ctx["clients"][HOST]
	host.overlay.stall_seconds = 0.0
	host.overlay.refresh()
	var kb = host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1")
	check(kb != null, "Remove on Yellow's row")
	if kb == null:
		_free(ctx)
		return true
	kb.pressed.emit()
	ui_pump(ctx, 30, func(): return false)
	host.overlay.refresh()
	var yellow: String = hs.m.players[1].color
	var green: String = hs.m.players[2].color
	check(hs.kick_in_progress(), "the removal waits")
	check_eq(hs.kick_waiting_for(), [3], "for peer 3")
	check(host.overlay.shows(host.overlay._pause), "the removal screen")
	check_eq(host.overlay._pause_title.text, "Removing a player...", "title")
	var kt: String = host.overlay._pause_kick.text
	check(host.overlay.shows(host.overlay._pause_kick) and kt.contains("Removing %s" % yellow) and kt.contains("Waiting for %s" % green),
		"names the target and the silent member: " + kt)
	check(host.overlay.shows(host.overlay._pause_cancel), "Cancel removal shown")
	var instead = host.overlay._pause_buttons.get_node_or_null("Kick2")
	check(instead != null and instead.text == "Remove %s instead" % green, "retarget button for the silent member")
	var c2: Client = ctx["clients"][2]
	c2.overlay.refresh()
	check(c2.overlay.shows(c2.overlay._pause), "peer 2 sees the removal being agreed")
	check(not c2.overlay.shows(c2.overlay._pause_cancel), "no Cancel for a non-host")
	host.overlay._pause_cancel.pressed.emit()
	ctx["hub"].drop_filter = Callable()
	ui_pump(ctx, 60, func(): return not ctx["sessions"].values().any(func(s): return s.kick_in_progress()) and ctx["hub"].idle())
	for p in ctx["sessions"]:
		check(not ctx["sessions"][p].kick_in_progress(), "peer %d released" % p)
	host.overlay.refresh()
	check(not host.overlay.shows(host.overlay._pause), "the removal screen is gone")
	check_eq(hs.kicked_seats(), [], "nobody was removed")
	hold["on"] = false
	ui_pump(ctx, 40000)
	check_matches_reference(ctx, "cancelled removal")
	_free(ctx)
	return true


# ---------------------------------------------------------------- lobby

## Lobby screens on the loopback hub: a joiner that disconnects before the
## start frees its seat (host and the other joiner see it open again, Start
## is disabled, the host is told); when it comes back it shows "Reconnecting"
## until it has a seat again. The host's session nonce reaches the joiners.
func test_ui_online_lobby_seat_freed_after_disconnect() -> bool:
	_clean_secrets()
	var hub = LoopbackHub.new(1)
	var ss := {}
	for p in [HOST, 2, 3]:
		ss[p] = NetSession.new(hub.connect_peer(p))
	check_eq(ss[HOST].host({"seats": ["human", "human", "human"], "seed": 9, "map": "map1"}), "", "host()")
	var nonce := SecretStore.stamp_session(ss[HOST])
	check(nonce.length() == 32, "a session nonce")
	var lobbies := {}
	for p in ss:
		var l = LobbyScreen.new()
		l._ready()
		l._use_session(ss[p])
		l.page = "lobby"
		lobbies[p] = l
	var step := func(n: int):
		for _k in range(n):
			hub.step()
			for p in ss:
				if hub.is_online(p):
					lobbies[p].poll()
	ss[2].join()
	step.call(5)
	ss[3].join()
	step.call(10)
	for p in ss:
		check_eq(ss[p].state, NetSession.State.LOBBY, "peer %d in the lobby" % p)
		check_eq(str(ss[p].session.get("nonce", "")), nonce, "peer %d has the host's nonce" % p)
	check_eq(ss[HOST].seat_owner(1), 2, "peer 2 took seat 1")
	var host = lobbies[HOST]
	host.refresh()
	check(not host.start_button.disabled, "everyone in: Start enabled")
	hub.disconnect_peer(2)
	step.call(5)
	host.refresh()
	lobbies[3].refresh()
	check_eq(ss[HOST].seat_owner(1), -1, "seat 1 freed")
	check_eq(ss[3].seat_owner(1), -1, "peer 3 sees it freed")
	var color: String = host.board.seats_for(3)[1]
	for p in [HOST, 3]:
		var row = lobbies[p]._lobby_seats.get_node("LobbySeat1")
		check(row.get_child(2).text.begins_with("Open"), "peer %d shows the seat open: %s" % [p, row.get_child(2).text])
	check(host.start_button.disabled, "Start disabled again")
	check(host.message.contains("peer 2") and host.message.contains(color), "the host is told: " + host.message)
	hub.reconnect_peer(2)
	lobbies[2].poll()
	lobbies[2].refresh()
	check_eq(ss[2].phase(), "joining", "the returning joiner asks again")
	check(lobbies[2]._lobby_status.text.contains("Reconnecting"), "it says so: " + lobbies[2]._lobby_status.text)
	step.call(10)
	lobbies[2].refresh()
	host.refresh()
	check_eq(ss[2].state, NetSession.State.LOBBY, "back in the lobby")
	check(ss[HOST].seat_owner(1) == 2, "it took the free seat again")
	check(not host.start_button.disabled, "Start enabled again")
	for p in lobbies:
		lobbies[p].s = null
		lobbies[p].free()
	return true


## Stored secrets are keyed by host, seed, map AND the session nonce: a file
## left by an earlier game with the same seed and map is not imported into a
## new game; the same game (same nonce) still finds it.
func test_ui_online_stale_secrets_of_same_seed_and_map_not_imported() -> bool:
	_clean_secrets()
	var cfg := {"seats": ["human", "human"], "seed": 77, "map": "map1"}
	var make := func(nonce: String):
		var hub = LoopbackHub.new(1)
		var s = NetSession.new(hub.connect_peer(HOST))
		check_eq(s.host(cfg), "", "host()")
		SecretStore.stamp_session(s, nonce)
		return s
	var old = make.call("")
	var secret := {"1:plan|0": {"plan": ["full_ahead__s2", "", ""], "salts": ["a", "b", "c"]}}
	SecretStore.save(old, secret)
	check(SecretStore.has_any(old), "the earlier game stored its secrets")
	var new_game = make.call("")
	check(str(new_game.session["nonce"]) != str(old.session["nonce"]), "a new game gets a new nonce")
	check(SecretStore.session_key(new_game.session) != SecretStore.session_key(old.session), "so a new key")
	check(not SecretStore.has_any(new_game), "the new game finds no file")
	check_eq(SecretStore.load_into(new_game), 0, "nothing imported into the new game")
	check(new_game.export_secrets().is_empty(), "its secrets are untouched")
	var same = make.call(str(old.session["nonce"]))
	check_eq(SecretStore.load_into(same), 1, "the same game (a restart) imports its file")
	check_eq(same.export_secrets(), secret, "with the stored content")
	_clean_secrets()
	return true


# ---------------------------------------------------------------- ENet (real sockets on 127.0.0.1)

## Lobby screens over real ENet: the host's lobby hosts `kinds` on a random
## free port, `joiners` lobbies join "127.0.0.1:<port>" one by one (peer ids
## 2, 3, ...), the host starts, and every client gets a game UI. Returns a
## ctx for ui_pump_enet() / check_matches_reference(), plus "lobbies" and
## "port"; {} if no port could be bound.
func _lobby_enet(kinds: Array, seed: int, joiners: int, before_start: Callable = Callable()) -> Dictionary:
	_clean_secrets()
	var host = LobbyScreen.new()
	host._ready()
	host.players_opt.select(kinds.size() - 2)
	host.seat_kinds = kinds + ["normal", "normal", "normal", "normal"]
	host._rebuild_seats()
	host.turn_limit_box.button_pressed = true
	host.seed_edit.text = str(seed)
	var r := RandomNumberGenerator.new()
	r.randomize()   # test plumbing only
	var port := 0
	for _k in range(20):
		port = r.randi_range(49152, 64999)
		host.port_edit.text = str(port)
		host.host_game()
		if host.page == "lobby":
			break
	check_eq(host.page, "lobby", "the host lobby is hosting")
	if host.page != "lobby":
		host.free()
		return {}
	var lobbies := [host]
	for k in range(joiners):
		var j = LobbyScreen.new()
		j._ready()
		j.address_edit.text = "127.0.0.1:%d" % port
		j.join_game()
		lobbies.append(j)
		check(_poll_lobbies(lobbies, func(): return j.page == "lobby"), "joiner %d in the lobby" % (k + 2))
		check_eq(j.s.local_id(), k + 2, "joiner peer id")
	if before_start.is_valid():
		before_start.call(lobbies, port)
	host.refresh()
	check(not host.start_button.disabled, "everyone is in: Start enabled")
	host.start_game()
	check(_poll_lobbies(lobbies, func(): return lobbies.all(func(l): return l._started)), "every lobby saw the start")
	var ctx := {"hub": null, "sessions": {}, "clients": {}, "kinds": kinds, "seed": seed, "map": "map1",
		"limit": true, "errors": [], "ui_hold": Callable(), "lobbies": lobbies, "port": port,
		"leak_checks": 0, "leak_candidates": 0}
	for l in lobbies:
		ctx["sessions"][l.s.local_id()] = l.s
	check(_poll_lobbies(lobbies, func(): return lobbies.all(func(l): return l.s.m != null)), "every client has its match")
	for p in ctx["sessions"]:
		ctx["clients"][p] = _client(ctx["sessions"][p])
	return ctx


func _poll_lobbies(lobbies: Array, done: Callable, max_ms: int = 4000) -> bool:
	var until := Time.get_ticks_msec() + max_ms
	while Time.get_ticks_msec() < until:
		for l in lobbies:
			if l.s != null:
				if l._started:
					l.s.poll()
				else:
					l.poll()
		if done.call():
			return true
		OS.delay_usec(200)
	return done.call()


func _free_enet(ctx: Dictionary) -> void:
	for p in ctx.get("sessions", {}):
		var s = ctx["sessions"][p]
		if s != null and s.transport != null:
			s.transport.close()
	_free(ctx)
	for l in ctx.get("lobbies", []):
		if is_instance_valid(l):
			l.s = null
			l.free()


## Poll every client (its UI) and play the human seats through the panels
## until stop() or every session is over / failed and every UI idle. True if
## it stopped for that reason before max_ms.
func ui_pump_enet(ctx: Dictionary, max_ms: int, stop: Callable = Callable()) -> bool:
	var until := Time.get_ticks_msec() + max_ms
	var tail := -1
	while Time.get_ticks_msec() < until:
		if stop.is_valid() and stop.call():
			return true
		for p in ctx["sessions"].keys():
			var c: Client = ctx["clients"].get(p)
			if c != null and c.ctrl.s == ctx["sessions"][p]:
				c.ctrl.poll()
				_tick_playback(c)
			else:
				ctx["sessions"][p].poll()
		for p in ctx["clients"].keys():
			if ctx["clients"][p].ctrl.s == ctx["sessions"].get(p):
				_drive_ui(ctx, p)
		if not stop.is_valid():
			var done := true
			for p in ctx["sessions"]:
				var st: int = ctx["sessions"][p].state
				var c: Client = ctx["clients"].get(p)
				if (st != NetSession.State.OVER and st != NetSession.State.FAILED) \
						or (c != null and not c.ctrl.presentation_idle()):
					done = false
			if tail < 0 and done:
				tail = 30
			elif tail > 0:
				tail -= 1
			elif tail == 0:
				return true
		OS.delay_usec(100)
	return false


## The whole flow over real ENet on 127.0.0.1: host lobby (port field, join
## addresses), a joiner by address, an old client refused for its version
## (joining page shows it), 2 clients plus a bot seat play the game through
## their UIs, equal to the local reference (same per-turn hashes). The
## joiner saved a rejoin record (address, credentials) during the game; it
## is gone at the end.
func test_ui_online_enet_full_game_two_clients_and_bot() -> bool:
	var kinds := ["human", "human", "easy"]
	var seen := {"addrs": [], "lan": [], "refused": "", "box": [false, false]}
	var ctx := _lobby_enet(kinds, 19, 1, func(lobbies, port):
		var host = lobbies[0]
		host.refresh()
		lobbies[1].refresh()
		seen["addrs"] = host.shown_addresses()
		seen["lan"] = OnlineLauncher.lan_addresses()
		seen["box"] = [host._conn_box.visible, lobbies[1]._conn_box.visible]
		# UPnP results (the router round trip itself is not run in tests).
		host._on_upnp_finished("open", false, "No UPnP router found (error 3)", "")
		host.refresh()
		seen["upnp_fail"] = host._upnp_label.text if host._upnp_label.visible else ""
		host._on_upnp_finished("open", true, "UDP port forwarded", "203.0.113.7")
		host.refresh()
		seen["upnp_ok"] = host._upnp_label.text
		seen["addrs_ext"] = host.shown_addresses()
		var bad = LobbyScreen.new()
		bad._ready()
		bad.versions_override = {"proto": 999}   # an old client
		bad.address_edit.text = "127.0.0.1:%d" % port
		bad.join_game(false)
		seen["connecting"] = bad.join_state
		_poll_lobbies(lobbies + [bad], func(): return bad.join_state == "refused")
		bad.refresh()
		seen["refused"] = "%s|%s|%s" % [bad.page, bad._joining_title.text, bad._joining_label.text]
		seen["retry"] = bad.retry_button.visible
		bad.leave_session()
		seen["after"] = bad.page
		bad.free())
	if ctx.is_empty():
		return true
	var port: int = ctx["port"]
	check_eq(seen["box"], [true, false], "only the host sees where players join")
	for a in seen["lan"]:
		check(("%s:%d" % [a, port]) in seen["addrs"], "LAN address %s shown with the port" % a)
	for a in seen["addrs"]:
		check(OnlineLauncher.is_private_ipv4(a.split(":")[0]), "only private IPv4 addresses: %s" % a)
	check(seen["upnp_fail"].contains("forward UDP port %d" % port), "UPnP failure explains: " + seen["upnp_fail"])
	check(seen["upnp_ok"].contains("203.0.113.7:%d" % port), "UPnP success names the address: " + seen["upnp_ok"])
	check(("203.0.113.7:%d" % port) in seen["addrs_ext"], "external address row with Copy")
	check_eq(seen.get("connecting"), "connecting", "the old client was connecting")
	check(seen["refused"].begins_with("joining|The host refused"), "refused state: " + seen["refused"])
	check(seen["refused"].contains("proto"), "the refusal names the version: " + seen["refused"])
	check(seen.get("retry", false), "Try again on a refusal")
	check_eq(seen.get("after"), "start", "Cancel goes back to the start page")
	check_eq(OnlineLauncher.load_setting("last_address", ""), "127.0.0.1:%d" % port, "last address remembered")
	var addr := SecretStore.address_key("127.0.0.1", port)
	var nonce := str(ctx["sessions"][HOST].session.get("nonce", ""))
	check(nonce.length() == 32, "the host lobby stamped a session nonce")
	check_eq(str(ctx["sessions"][2].session.get("nonce", "")), nonce, "the joiner got the host's nonce")
	ui_pump_enet(ctx, 20000, func(): return ctx["sessions"][HOST].m.turn >= 2)
	var rec := SecretStore.rejoin_record(addr)
	check_eq(int(rec.get("peer", 0)), 2, "the joiner saved its rejoin credentials")
	check_eq(str(rec.get("token", "")), str(ctx["sessions"][2].transport.credentials().get("token")), "with its token")
	check(ui_pump_enet(ctx, 90000), "the game finished in time")
	check_matches_reference(ctx, "UI game over ENet")
	for p in ctx["clients"]:
		var c: Client = ctx["clients"][p]
		check(c.game_over, "peer %d: the UI reached the end" % p)
		check(c.stats["plans"] > 0, "peer %d planned through the tray" % p)
	check(SecretStore.rejoin_record(addr).is_empty(), "rejoin record erased at the end")
	_free_enet(ctx)
	return true


## Hosting on a port in use is reported; joining a port where nobody
## listens ends on "Could not connect" with the reason, Try again and Cancel.
func test_ui_online_enet_port_in_use_and_join_failure() -> bool:
	var hp := enet_host(1)
	if hp[0] == null:
		return true
	var port: int = hp[1]
	var host = LobbyScreen.new()
	host._ready()
	host.port_edit.text = str(port)
	host.host_game()
	if host.page == "lobby":
		# Some systems let two sockets share a UDP port; nothing to report then.
		print("    (this system allowed a second socket on UDP port %d)" % port)
		host.close_connection()
	else:
		check_eq(host.page, "start", "still on the start page")
		check(host.message.contains("already in use") and host.message.contains(str(port)),
			"port in use reported: " + host.message)
	host.port_edit.text = "abc"
	host.host_game()
	check(host.message.contains("1 to 65535"), "a bad port: " + host.message)
	host.free()
	hp[0].close()   # bound and released: nothing listens there now
	var j = LobbyScreen.new()
	j.connect_timeout_ms = 800
	j._ready()
	j.address_edit.text = "127.0.0.1:%d" % port
	j.join_game(false)
	check_eq(j.page, "joining", "joining page")
	check(j._joining_title.text.begins_with("Connecting to 127.0.0.1:%d" % port), "connecting: " + j._joining_title.text)
	check(not j.retry_button.visible, "no Try again while connecting")
	check(_poll_lobbies([j], func(): return j.join_state == "failed", 3000), "the join failed in time")
	check_eq(j._joining_title.text, "Could not connect", "failed title")
	check(j._joining_label.text.contains("No answer"), "the reason: " + j._joining_label.text)
	check(j.retry_button.visible, "Try again")
	check(j.s == null, "the connection was closed")
	j.retry_button.pressed.emit()
	check_eq(j.join_state, "connecting", "trying again")
	j.leave_session()
	check_eq(j.page, "start", "Cancel goes back")
	j.address_edit.text = ""
	j.join_game(false)
	check_eq(j.join_state, "failed", "an empty address fails at once")
	j.free()
	return true


## Over ENet: the joiner's connection drops (the host cuts it). Its overlay
## shows "Connection to host lost" with Reconnect; pressing it resumes the
## game. Later its process "dies"; a restarted client's lobby offers "Rejoin
## game in progress" for the address (saved credentials), rejoins with its
## stored sealed cards and the game finishes equal to the reference.
func test_ui_online_enet_connection_lost_reconnect_and_rejoin() -> bool:
	var ctx := _lobby_enet(["human", "human", "easy"], 7, 1)
	if ctx.is_empty():
		return true
	var c2: Client = ctx["clients"][2]
	c2.ctrl.auto_reconnect_tries = 0
	var hold := {"on": true}
	ctx["ui_hold"] = func(c, p, kind): return hold["on"] and p == HOST and kind == "plan" and c["sessions"][HOST].m.turn >= 2
	check(ui_pump_enet(ctx, 30000, func():
		var hs = ctx["sessions"][HOST]
		return hs.m.turn >= 2 and hs.phase() == "planning" and hs.locked_in().has(1)), "peer 2 locked in turn 2")
	# The connection drops.
	var host_t = ctx["sessions"][HOST].transport
	host_t.debug_drop_peer(2)
	check(ui_pump_enet(ctx, 4000, func(): return c2.ctrl.connection_state() == "lost"), "peer 2 lost the host")
	c2.overlay.refresh()
	check(c2.overlay.shows(c2.overlay._pause), "paused screen")
	check_eq(c2.overlay._pause_title.text, "Connection to host lost", "lost title")
	check(c2.overlay.shows(c2.overlay.reconnect_button) and not c2.overlay.reconnect_button.disabled, "Reconnect button")
	check(c2.ctrl.status_text().contains("Connection to host lost"), "HUD line: " + c2.ctrl.status_text())
	check(ui_pump_enet(ctx, 3000, func(): return ctx["sessions"][HOST].paused), "the host paused")
	var notices := []
	c2.ctrl.notice.connect(func(t): notices.append(t))
	c2.overlay.reconnect_button.pressed.emit()
	check(ui_pump_enet(ctx, 5000, func():
		return c2.ctrl.connection_state() == "" and not ctx["sessions"][HOST].paused and not ctx["sessions"][2].paused),
		"reconnected, the game goes on")
	c2.overlay.refresh()
	check(not c2.overlay.shows(c2.overlay._pause), "pause screen gone")
	check(notices.has("Reconnected to the host."), "notice: %s" % str(notices))
	check_eq(ctx["sessions"][2].transport.local_id(), 2, "same peer id")
	# A second drop: the automatic retry brings it back.
	c2.ctrl.auto_reconnect_tries = 2
	c2.ctrl.reconnect_delay_ms = 100
	host_t.debug_drop_peer(2)
	check(ui_pump_enet(ctx, 4000, func(): return c2.ctrl.connection_state() != ""), "lost again")
	check(ui_pump_enet(ctx, 6000, func():
		return c2.ctrl.connection_state() == "" and not ctx["sessions"][HOST].paused and not ctx["sessions"][2].paused),
		"the automatic retry reconnected")
	check(c2.ctrl.conn_attempts >= 1, "an automatic attempt was made")
	# Peer 2's process dies (no goodbye).
	var old_s = ctx["sessions"][2]
	check(not old_s.own_plan(1).is_empty(), "peer 2's plan is sealed")
	c2.free_all()
	ctx["clients"].erase(2)
	old_s.transport.simulate_vanish()
	ctx["sessions"].erase(2)
	ctx["lobbies"][1].s = null
	# The restarted client: a fresh lobby offers the rejoin for that address.
	var fresh_lobby = LobbyScreen.new()
	fresh_lobby._ready()
	ctx["lobbies"].append(fresh_lobby)
	fresh_lobby.address_edit.text = "127.0.0.1:%d" % ctx["port"]
	fresh_lobby._update_rejoin()
	check(fresh_lobby.rejoin_box.visible, "Rejoin game in progress offered")
	var token := str(SecretStore.rejoin_record(SecretStore.address_key("127.0.0.1", ctx["port"])).get("token", ""))
	check(token.length() == 32, "a saved token")
	fresh_lobby.address_edit.text = "127.0.0.1:%d" % (ctx["port"] + 1)
	fresh_lobby._update_rejoin()
	check(not fresh_lobby.rejoin_box.visible, "not for another address")
	fresh_lobby.address_edit.text = "127.0.0.1:%d" % ctx["port"]
	fresh_lobby.rejoin_button.pressed.emit()
	check(fresh_lobby.rejoining and fresh_lobby.page == "joining", "rejoining")
	var host_c: Client = ctx["clients"][HOST]
	var until := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < until and not (fresh_lobby._started and fresh_lobby.s.m != null):
		fresh_lobby.poll()
		host_c.ctrl.poll()
		OS.delay_usec(200)
	check(fresh_lobby._started, "the restarted client is back in the game")
	if not fresh_lobby._started:
		_free_enet(ctx)
		return true
	var shown := ""
	for n in fresh_lobby.find_children("*", "Label", true, false):
		shown += n.text + "\n"
	check(not shown.contains(token), "the token is never shown")
	var fresh = fresh_lobby.s
	check_eq(fresh.local_id(), 2, "reclaimed peer id 2")
	check(not fresh.own_plan(1).is_empty(), "its sealed plan came back from user://")
	ctx["sessions"][2] = fresh
	ctx["fresh"] = [2]
	ctx["clients"][2] = _client(fresh)
	hold["on"] = false
	check(ui_pump_enet(ctx, 90000), "the game finished in time")
	check_matches_reference(ctx, "ENet lost + reconnect + rejoin")
	_free_enet(ctx)
	return true
