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

const OnlineController = preload("res://scripts/ui/online/online_controller.gd")
const OnlineOverlay = preload("res://scripts/ui/online/online_overlay.gd")
const OnlineLauncher = preload("res://scripts/ui/online/online_launcher.gd")
const SecretStore = preload("res://scripts/ui/online/secret_store.gd")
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


func _clean_secrets() -> void:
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


## A restarted client without its stored secrets gets the "lost" screen; the
## host sees it awaited with a Remove button, removes it and plays on.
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
	ui_pump(ctx, 200, func(): return fresh.error_kind == "secret_lost")
	var c2: Client = ctx["clients"][2]
	c2.overlay.refresh()
	check_eq(fresh.error_kind, "secret_lost", "the restarted client can't reveal")
	check(c2.overlay.shows(c2.overlay._error), "error screen shown")
	check_eq(c2.overlay._error_title.text, "Your sealed cards are lost", "lost-secrets title")
	var host: Client = ctx["clients"][HOST]
	ui_pump(ctx, 50, func(): return ctx["sessions"][HOST].waiting_for() == [1])
	host.overlay.refresh()
	check(host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1") == null, "no Remove before the player stalls")
	host.overlay.stall_seconds = 0.0
	host.overlay.refresh()
	check_eq(host.ctrl.waiting_for(), [1], "the host waits for Blue")
	var kb = host.overlay._rows.get_node("Seat1").get_node_or_null("Kick1")
	check(kb != null, "Remove button on the stalled player's row")
	if kb != null:
		kb.pressed.emit()
	ctx["sessions"].erase(2)
	ctx["clients"][2].free_all()
	ctx["clients"].erase(2)
	ctx["hub"].disconnect_peer(2)
	ui_pump(ctx, 40000)
	check(ctx["sessions"][HOST].m.is_over(), "the host's game finished")
	check_eq(ctx["sessions"][HOST].kicked_seats(), [1], "Blue was removed")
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


func test_ui_online_violation_screen_names_the_seat() -> bool:
	var ctx := _start(["human", "human", "human"], [HOST, 2, 3], 5)
	ctx["hub"].mutate = func(from, _to, msg):
		if from == 2 and str(msg.get("t")) == Protocol.SLOT and int(msg["turn"]) == 2:
			msg["card"] = "heave_to__hold" if msg["card"] != "heave_to__hold" else "full_ahead__s2"
		return msg
	ui_pump(ctx, 30000)
	var c: Client = ctx["clients"][HOST]
	c.overlay.refresh()
	check_eq(c.ctrl.error_kind(), "violation", "host stopped on a violation")
	check_eq(c.overlay._error_title.text, "Protocol violation", "title")
	check(c.overlay._error_text.text.contains("seat 1"), "names the seat: " + c.overlay._error_text.text)
	_free(ctx)
	return true


# ---------------------------------------------------------------- lobby

func test_ui_online_lobby_host_join_and_version_refusal() -> bool:
	OnlineLauncher.hub = null
	var host = LobbyScreen.new()
	host._ready()
	host.players_opt.select(1)   # 3 players
	host._rebuild_seats()
	host.seat_kinds = ["human", "human", "easy", "normal", "normal", "normal"]
	host.host_local()
	check_eq(host.page, "lobby", "host in its lobby")
	check(host.s != null and host.s.is_host, "host session")
	check(host.start_button.disabled, "can't start with an open seat")
	var joiner = LobbyScreen.new()
	joiner._ready()
	joiner.join_local()
	check_eq(joiner.page, "joining", "joining")
	var bad = LobbyScreen.new()
	bad._ready()
	bad.peer_edit.text = "7"
	bad.versions_override = {"proto": 999}   # an old client
	bad.join_local()
	for _k in range(10):
		OnlineLauncher.hub.step()
		for l in [host, joiner, bad]:
			l.poll()
	check_eq(joiner.page, "lobby", "joiner admitted")
	check(host.s.seat_owner(1) == joiner.s.local_id(), "Blue is the joiner's seat")
	host.refresh()
	check(not host.start_button.disabled, "everyone is in: Start enabled")
	var rows: Node = host._lobby_seats
	check(rows.get_child(1).get_child(2).text.contains("peer %d" % joiner.s.local_id()), "seat row names the joiner")
	check(rows.get_child(2).get_child(2).text.contains("Easy bot"), "bot seat row")
	check_eq(bad.page, "start", "the old client is back on the start page")
	check(bad.message.contains("proto"), "the refusal names the version: " + bad.message)
	host.start_game()
	for _k in range(5):
		OnlineLauncher.hub.step()
		for l in [host, joiner]:
			l.poll()
	check(host._started and joiner._started, "both lobbies saw the game start")
	check(host.s.m != null and joiner.s.m != null, "both have the match")
	for l in [host, joiner, bad]:
		l.close_connection()
		l.free()
	OnlineLauncher.hub = null
	return true
