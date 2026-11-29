extends "res://tests/test_case.gd"
## Hot-seat UI flow (godot-ui): GameController driven with the real panels
## (planning, choice, handoff, HUD, market, plan preview) and a stub board
## view, outside the scene tree (the test runner has none). Checks the
## request order, that private data is dropped on close, and that nothing
## private reaches the shared screen. Hands are forced through the Match in
## turn_started, so these games are not replayable (that's fine here).

const GameController = preload("res://scripts/ui/game/game_controller.gd")
const PlanPreview = preload("res://scripts/ui/board/plan_preview.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const PlayerState = preload("res://scripts/core/player_state.gd")
const PANELS := {
	"Hud": "res://scenes/game/hud.tscn",
	"PlanningPanel": "res://scenes/game/planning_panel.tscn",
	"ChoicePanel": "res://scenes/game/choice_panel.tscn",
	"MarketPanel": "res://scenes/game/market_panel.tscn",
	"HandoffScreen": "res://scenes/game/handoff_screen.tscn",
}

const REPLAN := "change_orders__gp"
const REPLAN_2 := "change_orders__gs"
const BROADSIDE := "heavy_broadside__hold"
const A := "heave_to__hold"
const B := "full_ahead__s2"
const C := "bear_to_port__gp"
const D := "bear_to_starboard__gs"
const E := "come_about_starboard__hs"
const F := "come_about_port__hp"


## Minimal board view: the signals and calls the panels use, no rendering.
class StubBoard extends Node2D:
	signal cell_clicked(cell: Vector2i, button: int)
	signal cell_hovered(cell: Vector2i, valid: bool)
	const HEX_SIZE := 112.0
	const TOKEN_HEX_SIZE := 256.0
	const MINE_TEXTURE := "res://assets/tokens/terrain_mine.png"
	var camera = null
	var overlay_root := Node2D.new()
	var ships := {}
	var hover_state: Callable = Callable()
	var highlight: Array = []

	func _init() -> void:
		add_child(overlay_root)

	func ship_sprite(_i: int):
		return null

	func set_highlight(cells: Array, _c: Color = Color.WHITE) -> void:
		highlight = cells.duplicate()

	func clear_highlight() -> void:
		highlight = []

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


## One harness per game: nodes, controller, recorders.
class Rig:
	var game: Node
	var ctrl
	var board
	var preview
	var panels := {}
	var log: Array = []          # request trail, e.g. "handoff:0", "choice:0:look"
	var public_events: Array = []  # everything sent to events_logged / playback_requested
	var playback_checks: Array = []  # [playback_view hull per player, hud hull per player, match hull]
	var hands := {}              # turn -> {player: hand}

	func choice_panel():
		return panels["ChoicePanel"]

	func planning():
		return panels["PlanningPanel"]

	func free_all() -> void:
		if is_instance_valid(game):
			game.free()


func _rig(cfg: Dictionary, hands: Dictionary = {}, before_start: Callable = Callable()) -> Rig:
	var r := Rig.new()
	r.hands = hands
	r.game = Node.new()
	r.game.name = "Game"
	r.ctrl = GameController.new()
	r.ctrl.name = "GameController"
	r.game.add_child(r.ctrl)
	r.board = StubBoard.new()
	r.board.name = "BoardView"
	r.game.add_child(r.board)
	var holder := Node.new()
	holder.name = "Panels"
	r.game.add_child(holder)
	r.preview = PlanPreview.new()
	r.preview.name = "PlanPreview"
	holder.add_child(r.preview)
	var ui := Node.new()
	ui.name = "UI"
	r.game.add_child(ui)
	var root := Control.new()
	root.name = "Root"
	ui.add_child(root)
	for k in PANELS:
		var n: Node = load(PANELS[k]).instantiate()
		n.name = k
		root.add_child(n)
		n._ready()   # not in a tree here, so call it by hand
		r.panels[k] = n
	r.ctrl.setup(cfg)
	if before_start.is_valid():
		before_start.call(r.ctrl.m)
	r.preview.setup(r.ctrl, r.board)
	for k in PANELS:
		r.panels[k].setup(r.ctrl, r.board)
	var ctrl = r.ctrl
	ctrl.handoff_requested.connect(func(i, _why): r.log.append("handoff:%d" % i))
	ctrl.placement_requested.connect(func(i): r.log.append("placement:%d" % i))
	ctrl.plan_requested.connect(func(i): r.log.append("plan:%d" % i))
	ctrl.choice_requested.connect(func(i, c):
		r.log.append("choice:%d:%s" % [i, str(c.get("kind", ""))]))
	ctrl.shopping_requested.connect(func(i): r.log.append("shopping:%d" % i))
	ctrl.request_closed.connect(func(k, i): r.log.append("closed:%s:%d" % [k, i]))
	ctrl.game_over.connect(func(_w): r.log.append("game_over"))
	ctrl.game_aborted.connect(func(msg): r.log.append("aborted:" + msg))
	ctrl.events_logged.connect(func(ev): r.public_events.append_array(ev))
	ctrl.turn_started.connect(func(t):
		if r.hands.has(t):
			for i in r.hands[t]:
				var hand: Array = r.hands[t][i]
				for id in hand:
					ctrl.m.market_deck.erase(id)
					ctrl.m.market_row.erase(id)
				ctrl.m.players[i].hand = hand.duplicate())
	# Playback stub: record, check the HUD shows the pre-playback view, answer.
	ctrl.playback_requested.connect(func(ev):
		r.public_events.append_array(ev)
		r.log.append("playback")
		var pv: Dictionary = ctrl.playback_view
		var hud_view: Dictionary = r.panels["Hud"].shown_view()
		var a := []
		var b := []
		var c := []
		for p in pv.get("players", []):
			a.append(int(p["hull"]))
		for p in hud_view.get("players", []):
			b.append(int(p["hull"]))
		for p in ctrl.m.players:
			c.append(p.hull)
		r.playback_checks.append([a, b, c])
		ctrl.playback_done())
	return r


func _base_cfg(seats: Array, seed_v: int = 5) -> Dictionary:
	return {"player_count": seats.size(), "map": "blank", "seed": seed_v, "seats": seats,
		"manual_placement": false}


## Lock in `plan` through the planning panel (as a click would).
func _plan_via_panel(r: Rig, i: int, plan: Array) -> void:
	var pp = r.planning()
	check_eq(pp.player, i, "planning panel open for %d" % i)
	_check_hand_shown(r, i)
	for t in range(3):
		if plan[t] != "":
			check(pp.place_card(plan[t], t), "place %s in slot %d" % [plan[t], t])
	pp._submit()


func _last(r: Rig) -> String:
	return r.log[r.log.size() - 1] if not r.log.is_empty() else ""


func _since(r: Rig, mark: int) -> Array:
	return r.log.slice(mark)


# ---------------------------------------------------------------- Change Orders

## Two humans both play Change Orders in tick 1: each choice sits behind its
## own handoff, the panel shows only the chooser's hand (in hand order) and
## drops everything on close, before the next player's handoff.
func test_ui_change_orders_two_humans_handoff_between_choices() -> bool:
	var hands := {1: {0: [A, B, C, D, E, REPLAN], 1: [A, B, C, D, E, REPLAN_2]}}
	var r := _rig(_base_cfg(["human", "human"]), hands)
	var ctrl = r.ctrl
	ctrl.start()
	check_eq(r.log, ["handoff:0"], "turn opens with the handoff to Red")
	ctrl.handoff_done(0)
	check_eq(_last(r), "plan:0", "plan request after the handoff")
	check(r.planning().hand.size() == 6, "hand shown while planning")
	check(r.preview.player == 0, "preview follows the open plan")
	_plan_via_panel(r, 0, [REPLAN, A, B])
	check(r.planning().hand.is_empty(), "planning panel hand empty after close")
	check_eq(r.planning().player, -1, "planning panel closed")
	check(not r.preview.is_showing(), "preview cleared on request_closed(plan)")
	check_eq(_last(r), "handoff:1", "handoff to Blue next")
	check(not r.preview.is_showing(), "no preview under the handoff cover")
	ctrl.handoff_done(1)
	_plan_via_panel(r, 1, [REPLAN_2, A, B])
	# Tick 1 plays, then pauses for both choices.
	check_eq(r.log.slice(r.log.find("closed:plan:1") + 1), ["playback", "closed:playback:-1", "handoff:0"],
		"playback then the handoff for Red's choice")
	var cp = r.choice_panel()
	check_eq(cp.player, -1, "no choice shown under the cover")
	ctrl.handoff_done(0)
	check_eq(_last(r), "choice:0:replan", "Red's Change Orders")
	check_eq(cp.player, 0, "choice panel open for Red")
	check_eq(_choice_hand_ids(cp), _expected_order(ctrl.m, ctrl.m.choice_for(0)["cards"]), "Red's choice hand in hand order")
	check(r.preview.player == 0, "preview shows Red's plan after the answer")
	cp.select_card(C)
	cp.select_slot(2)
	check_eq(cp._plan_after(), ctrl.m.plan_after_answer(0, {"slot": 2, "card": C}), "preview from the core")
	cp._on_confirm()
	check_eq(r.log.slice(r.log.size() - 2), ["closed:choice:0", "handoff:1"], "answered, then Blue's handoff")
	check_eq(cp.player, -1, "ChoicePanel.player reset")
	check_eq(cp.choice, {}, "ChoicePanel.choice dropped")
	check_eq(cp.my_plan, [], "ChoicePanel.my_plan dropped")
	check_eq(cp._big.card_id, "", "big card cleared")
	check_eq(cp._status.text, "", "status cleared")
	check_eq(cp._body.get_child_count(), 0, "card nodes freed")
	check(not r.preview.is_showing(), "no preview under Blue's cover")
	ctrl.handoff_done(1)
	check_eq(_last(r), "choice:1:replan", "Blue's Change Orders")
	cp._on_decline()
	check_eq(cp.player, -1, "declined and closed")
	check(r.log.has("shopping:0") or r.log.has("shopping:1"), "market reached")
	r.free_all()
	return true


## A bot that plays a fixed plan in turn 1 (then drifts) and declines choices.
class FixedBot extends RefCounted:
	var first: Array
	func _init(p: Array) -> void:
		first = p
	func plan(m, _i: int) -> Array:
		return first if m.turn == 1 else ["", "", ""]
	func answer(_m, _c: Dictionary) -> Dictionary:
		return {}
	func shop(_m, _i: int) -> void:
		pass
	func place(_m, _i: int) -> Array:
		return []


func test_ui_bot_change_orders_makes_no_request() -> bool:
	var hands := {1: {0: [A, B, C, D, E, REPLAN]}}
	var r := _rig(_base_cfg(["bot", "human"]), hands)
	var ctrl = r.ctrl
	ctrl.bots[0] = FixedBot.new([REPLAN, A, B])
	ctrl.start()
	check_eq(_last(r), "plan:1", "the human plans while the bot thinks")
	_plan_via_panel(r, 1, ["", "", ""])
	var saw_choice := false
	for s in r.log:
		if str(s).begins_with("choice:"):
			saw_choice = true
	check(not saw_choice, "no choice request for a bot")
	var needs := false
	for e in r.public_events:
		if e["type"] == "needs_choice" and int(e["player"]) == 0:
			needs = true
	check(needs, "the bot's choice still shows publicly")
	r.free_all()
	return true


# ---------------------------------------------------------------- privacy

## Change Orders answers are private (`choice` / `replan` events carry
## private_to): only the public replan_slot reaches the shared screen, and the
## log never names the card moved.
func test_ui_no_private_event_reaches_shared_screen() -> bool:
	var hands := {1: {0: [A, B, C, D, E, REPLAN], 1: [A, B, C, D, E, REPLAN_2]}}
	var r := _rig(_base_cfg(["human", "human"]), hands)
	var ctrl = r.ctrl
	var cp = r.choice_panel()
	ctrl.start()
	ctrl.handoff_done(0)
	_plan_via_panel(r, 0, [REPLAN, B, ""])
	ctrl.handoff_done(1)
	_plan_via_panel(r, 1, [A, REPLAN_2, ""])
	# Tick 1: Red's Change Orders.
	check_eq(_last(r), "handoff:0", "Red chooses first")
	ctrl.handoff_done(0)
	check_eq(_last(r), "choice:0:replan", "Red's replan")
	cp.select_card(D)
	cp.select_slot(2)
	check_eq(cp._plan_after(), ctrl.m.plan_after_answer(0, {"slot": 2, "card": D}), "replan preview from the core")
	check_eq(cp._plan_after()[2], D, "D goes in tick 3")
	cp._on_confirm()
	# Tick 2: Blue's Change Orders.
	check_eq(_last(r), "handoff:1", "Blue's Change Orders")
	ctrl.handoff_done(1)
	check_eq(_last(r), "choice:1:replan", "Blue's replan")
	cp.select_card(C)
	cp.select_slot(2)
	cp._on_confirm()
	var types := {}
	for e in r.public_events:
		check(not e.has("private_to"), "public event without private_to: %s" % str(e))
		types[e["type"]] = true
	check(types.has("replan_slot"), "public replan_slot event shown")
	check(not types.has("replan") and not types.has("choice"), "private replan / choice events never shown")
	for e in r.public_events:
		if e["type"] == "replan_slot":
			check(not e.has("card"), "replan_slot never names the card")
	var log_text: String = r.panels["Hud"].log_text()
	check(log_text.contains("Red changed orders: slot 3"), "HUD log: Red changed orders")
	check(log_text.contains("Blue changed orders: slot 3"), "HUD log: Blue changed orders")
	# The moved card is revealed when its tick plays, never on the replan line.
	for l in log_text.split("\n"):
		if l.contains("changed orders"):
			check(not l.contains("Bear to Starboard") and not l.contains("Bear to Port"),
				"replan line never names the moved card: " + l)
	r.free_all()
	return true


# ---------------------------------------------------------------- game over

## Red holds and fires a Heavy Broadside in tick 2 at Blue (hull 1), who
## drifts into Red's port arc: Blue sinks, the game ends, nothing else asked.
func test_ui_sink_in_tick2_ends_game() -> bool:
	var red := Vector2i(0, 0)
	var arc: Array = Hex.arc_cells(red, 0, "port")
	var target: Vector2i = arc[0]
	for c in arc:
		if c + Vector2i(0, 1) != red and Hex.distance(c, red) == 2:
			target = c
			break
	var blue_start: Vector2i = target + Vector2i(0, 1)
	var setup_ships := func(m):
		m.place(0, red, 0)
		m.place(1, blue_start, 0)
		m.players[1].hull = 1
	var hands := {1: {0: [A, B, C, D, E, BROADSIDE], 1: [A, B, C, D, E]}}
	var r := _rig(_base_cfg(["human", "human"]), hands, setup_ships)
	var ctrl = r.ctrl
	ctrl.start()
	ctrl.handoff_done(0)
	_plan_via_panel(r, 0, [A, BROADSIDE, C])
	ctrl.handoff_done(1)
	_plan_via_panel(r, 1, [A, "", ""])
	check(ctrl.m.is_over(), "game over")
	check(ctrl.finished, "controller finished")
	check_eq(_last(r), "game_over", "game_over emitted last")
	for s in r.log:
		check(not str(s).begins_with("choice:") and not str(s).begins_with("shopping:"),
			"no choice or market after the game ended: %s" % s)
	var sank := false
	for e in r.public_events:
		if e["type"] == "sink" and int(e["player"]) == 1:
			sank = true
			check_eq(int(e["tick"]), 1, "sank in tick 2")
	check(sank, "Blue sank")
	# HUD shows the pre-playback hull while the playback starts.
	check(not r.playback_checks.is_empty(), "playback ran")
	for pc in r.playback_checks:
		check_eq(pc[1], pc[0], "HUD hull == playback_view hull before playback_shown")
	check(r.playback_checks[0][0][1] == 1 and r.playback_checks[0][2][1] == 0,
		"the match was already resolved (no spoiler through the HUD)")
	r.free_all()
	return true


# ---------------------------------------------------------------- placement

func test_ui_placement_without_legal_hex_stops_cleanly() -> bool:
	var cfg := _base_cfg(["bot", "bot"])
	cfg["manual_placement"] = true
	var r := _rig(cfg, {}, func(m):
		# No home edge hexes for Red (test-only board edit): nowhere to place.
		m.board.home_cells[m.players[0].color] = [])
	var ctrl = r.ctrl
	check(ctrl.m.placement_cells(0).is_empty(), "setup: no legal hex")
	check(ctrl.bot_placement(0).is_empty(), "no illegal default placement")
	ctrl.start()
	check(ctrl.finished, "loop stopped")
	check(str(_last(r)).begins_with("aborted:"), "game_aborted emitted")
	check(ctrl.aborted != "", "reason kept for the HUD")
	check(not r.log.has("game_over"), "not reported as a normal game over")
	r.free_all()
	return true


func test_ui_bot_placement_never_returns_illegal_default() -> bool:
	var r := _rig(_base_cfg(["human", "bot"]))
	var pick: Array = r.ctrl.bot_placement(0)
	check(pick.is_empty() or pick.size() == 2, "[] or [cell, facing]")
	r.free_all()
	return true


# ---------------------------------------------------------------- hand (v0.26)

## The open planning panel shows exactly player i's free hand (rules v0.26:
## every card the player owns), one card node each, all fitted in the window.
func _check_hand_shown(r: Rig, i: int) -> void:
	var pp = r.planning()
	var want: Array = r.ctrl.m.players[i].hand.duplicate()
	for id in pp.slots:
		if id != "":
			want.erase(id)
	var got := []
	for c in pp._hand_row.get_children():
		got.append(c.card_id)
	check_eq(got, _expected_order(r.ctrl.m, want), "planning panel shows player %d's whole hand, in hand order" % i)


## Hand order (designer rule, v0.27), worked out here independently of
## HandOrder: starters first in CardDB.starter_hand() order, then market
## cards by name, then id.
func _expected_order(m, ids: Array) -> Array:
	var starters: Array = m.db.starter_hand()
	var out := []
	for s in starters:
		for id in ids:
			if id == s:
				out.append(id)
	var market := []
	for id in ids:
		if not (id in starters):
			market.append(id)
	market.sort_custom(func(a, b):
		var na := str(m.db.get_card(a)["name"])
		var nb := str(m.db.get_card(b)["name"])
		return na < nb if na != nb else str(a) < str(b))
	return out + market


## Card ids of the choice panel's hand grid, in display order.
func _choice_hand_ids(cp) -> Array:
	var grid = cp._body.find_child("HandGrid", true, false)
	var out := []
	if grid != null:
		for c in grid.get_children():
			out.append(c.card_id)
	return out


## A 15-card hand (6 starters + 9 market cards) is laid out in full at
## 1920x1080 and 1600x900: every card drawn, the grid fits the space left of
## the slots and about a third of the window height, cards stay readable,
## nothing scrolls. Placing cards removes them from the grid; closing the
## plan frees every card node. A 59-card hand still opens (it scrolls).
func test_ui_hand_panel_shows_every_owned_card() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	var m = ctrl.m
	var pp = r.planning()
	var market: Array = m.db.market_ids.duplicate()
	var big: Array = m.players[0].hand.duplicate() + market.slice(0, 9)
	check_eq(big.size(), 15, "6 starters + 9 bought")
	ctrl.turn_started.connect(func(t):
		if t == 1:
			m.players[0].hand = big.duplicate())   # unlogged test edit
	ctrl.start()
	ctrl.handoff_done(0)
	check_eq(pp.player, 0, "planning open")
	for res in [Vector2(1920, 1080), Vector2(1600, 900)]:
		pp.viewport_override = res
		pp._rebuild()
		var tag := "%dx%d" % [int(res.x), int(res.y)]
		check_eq(pp._hand_row.get_child_count(), 15, tag + ": every card shown")
		_check_hand_shown(r, 0)
		var rows := ceili(15.0 / pp.hand_columns)
		var grid_h: float = rows * pp.hand_card.y + (rows - 1) * pp.HAND_SEP
		var grid_w: float = pp.hand_columns * pp.hand_card.x + (pp.hand_columns - 1) * pp.HAND_SEP
		check(grid_h <= res.y * pp.HAND_MAX_H_FRAC, tag + ": hand height %d fits" % int(grid_h))
		var others: float = pp._slot_box.get_combined_minimum_size().x + pp._act.get_combined_minimum_size().x
		check(grid_w + others + 200.0 <= res.x, tag + ": hand width %d fits beside the slots" % int(grid_w))
		check(pp.hand_card.x >= pp.HAND_MIN_W, tag + ": cards at least %d px wide" % int(pp.HAND_MIN_W))
		check(pp._hand_scroll.vertical_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED, tag + ": no scroll for 15")
		for c in pp._hand_row.get_children():
			check_eq(c.card_size, pp.hand_card, tag + ": card size")
	var size_before: Vector2 = pp.hand_card
	check(pp.place_card(big[0], 0) and pp.place_card(big[10], 1), "place two cards")
	check_eq(pp._hand_row.get_child_count(), 13, "placed cards leave the hand grid")
	check_eq(pp.hand_card, size_before, "layout stable while placing")
	_check_hand_shown(r, 0)
	# Huge hand: scrolls instead of shrinking below the minimum.
	pp._on_closed("plan", 0)
	check_eq(pp._hand_row.get_child_count(), 0, "card nodes freed on close")
	m.players[0].hand = m.players[0].hand.slice(0, 6) + market   # unlogged test edit
	pp._on_requested(0)
	pp.viewport_override = Vector2(1600, 900)
	pp._rebuild()
	check_eq(pp._hand_row.get_child_count(), m.players[0].hand.size(), "59-card hand fully shown")
	check(pp._hand_scroll.vertical_scroll_mode == ScrollContainer.SCROLL_MODE_AUTO, "59 cards scroll")
	check(pp._hand_scroll.custom_minimum_size.y <= 900.0 * pp.HAND_MAX_H_FRAC, "scroll area stays small")
	r.free_all()
	return true


## Player strips show the public hand size and known cards (rules v0.26),
## never a card that is only in another player's hidden hand.
func test_ui_strips_show_hand_size_not_hand_ids() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	var m = ctrl.m
	ctrl.start()
	var hud = r.panels["Hud"]
	hud._refresh()
	for i in range(m.players.size()):
		var st = hud._strips[i]
		var n: int = m.players[i].hand.size()
		check(st._counts.text.contains("Hand %d" % n), "strip %d shows Hand %d: '%s'" % [i, n, st._counts.text])
		check(not st._counts.text.contains("Deck") and not st._counts.text.contains("Discard"), "no deck / discard counts")
		check(st.get_node_or_null("DiscardButton") == null, "no discard button")
		check(st._known.tooltip_text.contains("known cards"), "known cards tooltip labelled")
		# Every card named comes from the public known_cards.
		var known: Dictionary = hud.last_view["players"][i]["known_cards"]
		for id in m.db.market_ids + m.db.starter_hand():
			var nm := str(m.db.get_card(id)["name"])
			if st._known.tooltip_text.contains(nm):
				var ok := false
				for k in known:
					ok = ok or str(m.db.get_card(k)["name"]) == nm
				check(ok, "strip %d names only known cards (%s)" % [i, nm])
	var starter_name := str(m.db.get_card(m.players[1].hand[0])["name"])
	check(hud._strips[1]._known.tooltip_text.contains(starter_name), "starter listed as known")
	check_eq(hud._strips[1]._known.text, "Known 6", "6 known starters")
	# The strip reads only hand_size / known_cards: a (never sent) hand field
	# with a secret card is ignored.
	var secret: String = m.db.market_ids[0]
	var secret_name := str(m.db.get_card(secret)["name"])
	var fake: Dictionary = hud.last_view["players"][1].duplicate(true)
	fake["hand"] = [secret]
	hud._strips[1].update_from(fake, {})
	var all_text: String = hud._strips[1]._counts.text + hud._strips[1]._known.tooltip_text + hud._strips[1]._known.text
	check(not all_text.contains(secret_name), "strip never names a hand card")
	# v0.27: no scrapping, so no "+N unknown" line.
	check(not hud._strips[1]._known.tooltip_text.contains("unknown"), "no unknown line")
	# The HUD's view is the spectator view: no hand, no me.
	check(not hud.last_view.has("me"), "HUD draws the public view")
	for pv in hud.last_view["players"]:
		check(not pv.has("hand") and not pv.has("deck_size") and not pv.has("discard"), "no private pile fields")
	r.free_all()
	return true


## A Boarding Party steal is public (v0.26): the log names the card.
func test_ui_steal_shows_in_log() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	var m = ctrl.m
	ctrl.start()
	var hud = r.panels["Hud"]
	var card: String = m.db.market_ids[0]
	var nm := str(m.db.get_card(card)["name"])
	hud._on_events([
		{"type": "hit", "tick": 0, "source": 0, "target": 1, "amount": 2, "side": "board"},
		{"type": "steal", "tick": 0, "player": 0, "from": 1, "card": card},
	])
	var want := "%s boards %s and takes %s" % [m.players[0].color, m.players[1].color, nm]
	check(hud.log_text().contains(want), "log has '%s'; got:\n%s" % [want, hud.log_text()])
	check(not hud.log_text().to_lower().contains("draw"), "no draw lines")
	# Playback groups the steal into its tick.
	var pb = load("res://scenes/game/playback.tscn").instantiate()
	pb._ready()
	pb.setup(ctrl, r.board)
	var groups: Array = pb._group_by_tick([{"type": "steal", "tick": 0, "player": 0, "from": 1, "card": card}])
	var n := 0
	for g in groups:
		n += g["events"].size()
	check_eq(n, 1, "steal grouped for playback")
	pb.free()
	r.free_all()
	return true


# ---------------------------------------------------------------- full games

## Answer whatever the controller waits for, as a human would through the
## panels, until the game ends. Returns the number of steps.
func _play_out(r: Rig, rng: RandomNumberGenerator, max_steps: int = 4000) -> int:
	var ctrl = r.ctrl
	var steps := 0
	while not ctrl.finished and steps < max_steps:
		steps += 1
		var k: String = ctrl.waiting_kind
		var i: int = ctrl.waiting_player
		match k:
			"handoff":
				ctrl.handoff_done(i)
			"placement":
				var pick: Array = ctrl.bot_placement(i)
				check_eq(ctrl.submit_placement(i, pick[0], pick[1]), "", "placement")
			"plan":
				_plan_via_panel(r, i, RandomBot.plan(ctrl.m, i, rng))
			"choice":
				var c: Dictionary = ctrl.m.choice_for(i)
				var cp = r.choice_panel()
				check_eq(cp.player, i, "choice panel open for %d" % i)
				check_eq(_choice_hand_ids(cp), _expected_order(ctrl.m, c.get("cards", [])), "Change Orders hand in hand order")
				var err: String = ctrl.submit_choice(i, RandomBot.answer(ctrl.m, c, rng))
				if err != "":
					ctrl.submit_choice(i, {})
			"shopping":
				for _n in range(3):
					var ok := []
					for row in range(ctrl.m.market_row.size()):
						if ctrl.m.buy_error(i, row) == "":
							ok.append(row)
					if ok.is_empty() or rng.randi_range(0, 2) == 0:
						break
					check_eq(ctrl.buy(i, ok[rng.randi_range(0, ok.size() - 1)]), "", "buy")
				ctrl.finish_shopping(i)
			_:
				check(false, "stuck waiting for '%s'" % k)
				return steps
	return steps


func _full_game(seats: Array, seed_v: int, map: String, limit: bool) -> void:
	var cfg := _base_cfg(seats, seed_v)
	cfg["map"] = map
	cfg["turn_limit"] = limit
	cfg["manual_placement"] = true
	var r := _rig(cfg)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	r.ctrl.start()
	_play_out(r, rng)
	var m = r.ctrl.m
	var label := "%d players %s" % [seats.size(), str(seats)]
	check(r.ctrl.finished and m.is_over(), label + ": reached game over")
	check_eq(_last(r), "game_over", label + ": game_over signal")
	for e in r.public_events:
		check(not e.has("private_to"), label + ": private event leaked")
	check(m.replayable, label + ": played through the API only")
	var replay = Match.from_actions(JSON.parse_string(JSON.stringify(Match.to_json_safe(m.actions))))
	check(replay != null and replay.to_dict() == m.to_dict(), label + ": replay matches")
	r.free_all()


func test_ui_full_hotseat_games() -> bool:
	_full_game(["human", "human"], 11, "map1", false)
	_full_game(["human", "random", "human"], 12, "map2", true)
	_full_game(["human", "human", "human"], 13, "map3", true)
	_full_game(["random", "human", "easy", "human", "random", "human"], 14, "map1", true)
	_full_game(["human", "human", "human", "human", "human", "human"], 15, "map2", true)
	return true


# ---------------------------------------------------------------- hover label

## While a playback is pending, the board's hover label must describe the
## public view from before the events, not the resolved match.
func test_ui_hover_state_never_reads_the_resolved_match() -> bool:
	var r := _rig(_base_cfg(["human", "bot"]))
	var ctrl = r.ctrl
	var pb = load("res://scenes/game/playback.tscn").instantiate()
	pb._ready()
	pb.setup(ctrl, r.board)
	check(r.board.hover_state.is_valid(), "playback installs the hover source")
	check_eq(pb.hover_state(), {}, "no playback: the board reads the match")
	var p0 = ctrl.m.players[0]
	ctrl.playback_view = {"players": [{"index": 0, "pos": [p0.pos.x + 1, p0.pos.y], "alive": true},
		{"index": 1, "pos": [0, 0], "alive": false}], "mines": [{"cell": [2, 2], "armed": true}]}
	var hs: Dictionary = r.board.hover_state.call()
	check_eq(hs["ships"][0]["pos"], p0.pos + Vector2i(1, 0), "ship from playback_view")
	check_eq(hs["ships"][1]["alive"], false, "sunk state from playback_view")
	check_eq(hs["mines"], {Vector2i(2, 2): true}, "mines from playback_view")
	ctrl.playback_view = {}
	check_eq(pb.hover_state(), {}, "back to the match after playback")
	pb.free()
	r.free_all()
	return true


# ---------------------------------------------------------------- v0.24: hull 8, no repairs

## Hull pips in the player strips and on the end screen come from
## PlayerState.MAX_HULL (8 in v0.24), never a hard-coded 12.
func test_ui_hull_pips_follow_max_hull() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	ctrl.start()
	var hud = r.panels["Hud"]
	hud._refresh()
	var m = ctrl.m
	check_eq(hud._strips.size(), m.players.size(), "one strip per player")
	for i in range(m.players.size()):
		var pips = hud._strips[i]._hull
		check_eq(pips.count, PlayerState.MAX_HULL, "strip %d: MAX_HULL pips" % i)
		check_eq(pips.filled, m.players[i].hull, "strip %d: filled = hull" % i)
		check_eq(m.players[i].hull, PlayerState.MAX_HULL, "starts at full hull")
	m.players[1].hull = 3   # unlogged test edit: a damaged ship on the end screen
	var v: Dictionary = m.player_view(-1)
	var end = hud.end_screen()
	end.show_results(v, ["Red", "Blue"], {}, false, [Color.RED, Color.BLUE])
	var rows := 0
	for c in end._grid.get_children():
		if c.get_script() == hud._strips[0]._hull.get_script():
			check_eq(c.count, PlayerState.MAX_HULL, "end screen: MAX_HULL pips")
			rows += 1
	check_eq(rows, 2, "one pip row per player on the end screen")
	r.free_all()
	return true


## Repairs and the port buoy are gone (v0.24). A stray `repair` event, or any
## unknown event type, is ignored by the log, the HUD and the playback grouping.
func test_ui_unknown_and_repair_events_are_ignored() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	ctrl.start()
	var hud = r.panels["Hud"]
	var odd := [
		{"type": "repair", "player": 0, "amount": 2, "hull": 8, "cause": "port_buoy"},
		{"type": "repair", "player": 1, "amount": 1, "hull": 7, "tick": 0},
		{"type": "brand_new_thing", "player": 0, "tick": 1},
		{"type": "no_player_field"},
	]
	var before: String = hud.log_text()
	hud._on_events(odd)
	check_eq(hud.log_text(), before, "no log lines for repair / unknown events")
	check(not hud.log_text().to_lower().contains("buoy"), "no port buoy text")
	for e in odd:
		check_eq(hud._log.describe(e), "", "describe() skips %s" % e["type"])
	# The HUD's playback tick-down ignores them too.
	ctrl.playback_view = ctrl.m.player_view(-1)
	for e in odd:
		hud._on_playback_shown(e)
	for p in hud.shown_view()["players"]:
		check_eq(int(p["hull"]), PlayerState.MAX_HULL, "hull untouched by a repair event")
	ctrl.playback_view = {}
	# Playback: grouping never chokes on unknown types.
	var pb = load("res://scenes/game/playback.tscn").instantiate()
	pb._ready()
	pb.setup(ctrl, r.board)
	var groups: Array = pb._group_by_tick(odd)
	var n := 0
	for g in groups:
		n += g["events"].size()
	check_eq(n, odd.size(), "every event grouped, none dropped or crashed")
	pb.free()
	r.free_all()
	return true


## A full 48-card market discard (v0.27) fits the market browser (scrolling grid,
## every card drawn).
func test_ui_big_market_discard_and_new_cards() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	var m = ctrl.m
	var market_ids: Array = m.db.market_ids.duplicate()
	check_eq(m.db.market_deck().size(), 48, "48 market cards in the data")
	ctrl.start()
	m.market_discard = market_ids.duplicate()   # unlogged test edit
	var mp = r.panels["MarketPanel"]
	mp._open_discard()
	check_eq(mp._grid.get_child_count(), market_ids.size(), "every discard card in the browser")
	check(mp._scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED, "browser scrolls vertically only")
	for c in mp._grid.get_children():
		check(c.texture != null, "card art loaded: %s" % c.card_id)
	mp._close_discard()
	r.free_all()
	return true


## Every market card in one hand (v0.26: all owned cards are in the hand):
## the planning panel shows them all with their art.
func test_ui_every_market_card_in_hand() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var ctrl = r.ctrl
	var m = ctrl.m
	var market_ids: Array = m.db.market_ids.duplicate()
	ctrl.start()
	ctrl.handoff_done(0)
	var pp = r.planning()
	pp._on_closed("plan", 0)
	m.players[0].hand = market_ids.duplicate()   # unlogged test edit
	pp._on_requested(0)
	check_eq(pp._hand_row.get_child_count(), market_ids.size(), "every card in the hand grid")
	for c in pp._hand_row.get_children():
		check(load("res://scripts/ui/common/card_view.gd").texture_for(c.card_id) != null, "card art: %s" % c.card_id)
	r.free_all()
	return true


# ---------------------------------------------------------------- market refill (v0.25)

## Rules v0.25: an empty row slot refills at clean-up. Player 0 plays a
## market card in turn 1; the First Buyer buys the market deck out and one
## more card, so a slot stays empty through the market. At clean-up the
## played card is reshuffled into the market deck and refills that slot. The
## HUD log and the market drawer's "This turn" list name the refill, and the
## drawer shows the match's new row on turn 2.
func test_ui_market_refill_at_clean_up_shows_in_log_and_drawer() -> bool:
	var hands := {}
	var picked := [""]
	var pick := func(m) -> void:
		for k in range(m.market_deck.size() - 1, -1, -1):
			var id: String = m.market_deck[k]
			if not str(m.db.get_card(id)["action"]["type"]) in Match.CHOICE_KINDS:
				picked[0] = id
				break
		hands[1] = {0: [picked[0], A, B, C, D, E]}
	var r := _rig(_base_cfg(["human", "human"]), hands, pick)
	var ctrl = r.ctrl
	var m = ctrl.m
	var mkt: String = picked[0]
	check(mkt != "", "found a market card without a choice")
	var mp = r.panels["MarketPanel"]
	var hud = r.panels["Hud"]
	ctrl.start()
	var empty_seen := false
	var steps := 0
	while m.turn < 2 and not ctrl.finished and steps < 200:
		steps += 1
		var k: String = ctrl.waiting_kind
		var i: int = ctrl.waiting_player
		match k:
			"handoff":
				ctrl.handoff_done(i)
			"plan":
				_plan_via_panel(r, i, [mkt, "", ""] if i == 0 else ["", "", ""])
			"shopping":
				if i == m.shopping_order()[0]:
					m.players[i].coin = 999   # unlogged test edit
					while not m.market_deck.is_empty():
						check_eq(ctrl.buy(i, 0), "", "buy the deck out")
					check_eq(ctrl.buy(i, 0), "", "one more: the slot can't refill now")
					check_eq(m.market_row.size(), 4, "a slot stays empty in the market")
					check(m.market_deck.is_empty() and m.market_discard.is_empty(),
						"deck and discard empty while shopping")
					mp.browsing = true
					mp._refresh()
					var slot4: Node = mp._row.get_child(4)
					var txt := ""
					for n in slot4.find_children("*", "Label", true, false):
						txt += n.text + " "
					check(txt.contains("Refills at clean-up"), "empty slot explains the clean-up refill: " + txt)
					check(not txt.contains("next purchase"), "no stale purchase text")
					empty_seen = true
				ctrl.finish_shopping(i)
			_:
				check(false, "stuck waiting for '%s'" % k)
				break
	check(empty_seen, "the market had an empty slot")
	check_eq(m.turn, 2, "reached turn 2")
	# The match refilled the slot with the played card.
	var refills := []
	var reshuffles := []
	for e in m.history:
		if e["type"] == "market_refill":
			refills.append(e)
		elif e["type"] == "market_reshuffle":
			reshuffles.append(e)
	check_eq(refills.size(), 1, "one clean-up refill")
	check_eq(reshuffles.size(), 1, "one clean-up reshuffle")
	check_eq(m.market_row.size(), 5, "row full again")
	check_eq(m.market_row[4], mkt, "refilled with the played market card")
	# Both reached the shared log (public events).
	var logged := []
	for e in r.public_events:
		logged.append(str(e["type"]))
	check(logged.has("market_refill"), "market_refill sent to events_logged")
	check(logged.has("market_reshuffle"), "market_reshuffle sent to events_logged")
	var name := str(m.db.get_card(mkt)["name"])
	var log_text: String = hud.log_text()
	check(log_text.contains("Market refills: " + name), "HUD log names the refill: " + name)
	check(log_text.contains("Market discard reshuffled into the deck (1 cards)"), "HUD log has the reshuffle")
	check_eq(hud._log.describe({"type": "market_refill", "turn": 1, "slots": [4], "cards": [mkt]}),
		"Market refills: [i]%s[/i]" % name, "describe() line")
	# The drawer (view only) on turn 2 shows the match's row, every slot filled.
	mp.browsing = true
	mp._refresh()
	check_eq(mp._slot_cards.size(), 5, "five slots")
	for s in range(5):
		var cv = mp._slot_cards[s]
		check(cv != null, "slot %d filled" % s)
		if cv != null:
			check_eq(cv.card_id, m.market_row[s], "slot %d shows the match's card" % s)
	check(mp._recent_label.text.contains("Clean-up: Market refills: " + name),
		"drawer lists the clean-up refill this turn: " + mp._recent_label.text)
	r.free_all()
	return true


# ---------------------------------------------------------------- hand order (v0.27)

const STARTER_NAMES := ["Full Ahead", "Bear to Port", "Bear to Starboard",
	"Come About Port", "Come About Starboard", "Heave To"]
const BOARD := "boarding_party__gp"
const WHEEL := "wheel_over__ss"
const CROSS := "crossing_the_t__gs"
const CHAIN := "chain_shot__hp"
const HTP := "hard_to_port__hp2"
const HTP_2 := "hard_to_port__hp2_2"


func _grid_ids(pp) -> Array:
	var out := []
	for c in pp._hand_row.get_children():
		out.append(c.card_id)
	return out


func _names(m, ids: Array) -> Array:
	var out := []
	for id in ids:
		out.append(str(m.db.get_card(id)["name"]))
	return out


## Planning hand order: starters first in starter order (named here, so a
## data change that breaks the designer's order fails), then market cards by
## name, then id. Holds through slot drags (a card taken back from a slot
## returns to its sorted place), a real Boarding Party steal and a buy. The
## match's hands are never reordered.
func test_ui_hand_order_planning_after_drags_steals_and_buys() -> bool:
	var scrambled := [WHEEL, "come_about_starboard__hs", HTP_2, BOARD, "heave_to__hold", "come_about_port__hp",
		"full_ahead__s2", CHAIN, "bear_to_starboard__gs", HTP, "bear_to_port__gp"]
	var blue := ["heave_to__hold", CROSS, "full_ahead__s2", "bear_to_port__gp", "bear_to_starboard__gs",
		"come_about_port__hp", "come_about_starboard__hs"]
	var hands := {1: {0: scrambled.duplicate(), 1: blue.duplicate()}}
	# Red boards Blue in tick 1 (as in test_combat's Boarding Party test).
	var ships := func(m):
		m.place(0, Vector2i.ZERO, 0)
		m.place(1, Vector2i(1, -1), 0)
	var r := _rig(_base_cfg(["human", "human"]), hands, ships)
	var ctrl = r.ctrl
	var m = ctrl.m
	var pp = r.planning()
	ctrl.start()
	ctrl.handoff_done(0)
	check_eq(pp.player, 0, "Red plans")
	var want: Array = ["full_ahead__s2", "bear_to_port__gp", "bear_to_starboard__gs", "come_about_port__hp",
		"come_about_starboard__hs", "heave_to__hold", BOARD, CHAIN, HTP, HTP_2, WHEEL]
	check_eq(_grid_ids(pp), want, "starters in starter order, then market by name then id")
	check_eq(_names(m, _grid_ids(pp).slice(0, 6)), STARTER_NAMES, "the designer's starter order")
	check_eq(_names(m, m.db.starter_hand()), STARTER_NAMES, "starter_hand() is the starter order")
	check_eq(m.players[0].hand, scrambled, "the match's hand is not reordered")
	# Drags: hand -> slot, slot -> slot, slot -> hand (both drop targets).
	var ts: Array = pp._tick_slots
	pp._on_slot_dropped(ts[0], {"tob_card": true, "zone": "hand", "index": 7, "card": HTP})
	pp._on_slot_dropped(ts[1], {"tob_card": true, "zone": "hand", "index": 1, "card": "bear_to_port__gp"})
	check_eq(pp.slots, [HTP, "bear_to_port__gp", ""], "two cards placed")
	var w2 := want.duplicate()
	w2.erase(HTP)
	w2.erase("bear_to_port__gp")
	check_eq(_grid_ids(pp), w2, "placing keeps the rest in order")
	pp._on_slot_dropped(ts[2], {"tob_card": true, "zone": "slot", "index": 0, "card": HTP})
	check_eq(pp.slots, ["", "bear_to_port__gp", HTP], "slot to slot")
	check_eq(_grid_ids(pp), w2, "a slot swap doesn't touch the hand order")
	pp._hand_drop(Vector2.ZERO, {"tob_card": true, "zone": "slot", "index": 1, "card": "bear_to_port__gp"})
	var w3 := want.duplicate()
	w3.erase(HTP)
	check_eq(_grid_ids(pp), w3, "Bear to Port goes back to its sorted place (2nd)")
	pp._on_hand_card_dropped(pp._hand_row.get_child(0), {"tob_card": true, "zone": "slot", "index": 2, "card": HTP})
	check_eq(_grid_ids(pp), want, "Hard to Port goes back between Chain Shot and its twin")
	pp.place_card(WHEEL, 0)
	pp.unplace(0)
	check_eq(_grid_ids(pp), want, "click place / take back keeps the order")
	check_eq(m.players[0].hand, scrambled, "still not reordered")
	_plan_via_panel(r, 0, [BOARD, "", ""])
	ctrl.handoff_done(1)
	_plan_via_panel(r, 1, ["heave_to__hold", "", ""])
	# Tick 1: the steal. Then the market: each shopper buys one card.
	var stole := false
	for e in r.public_events:
		if e["type"] == "steal" and int(e["player"]) == 0:
			stole = e["card"] == CROSS
	check(stole, "Red stole Crossing the T")
	check(m.players[0].hand.has(CROSS), "stolen card in Red's hand")
	var bought := []
	var guard := 0
	while not (ctrl.waiting_kind == "plan" and m.turn == 2) and not ctrl.finished and guard < 50:
		guard += 1
		var i: int = ctrl.waiting_player
		match ctrl.waiting_kind:
			"handoff":
				ctrl.handoff_done(i)
			"choice":
				ctrl.submit_choice(i, {})
			"shopping":
				m.players[i].coin = 10   # unlogged test edit
				for row in range(m.market_row.size()):
					if m.buy_error(i, row) == "":
						var id: String = m.market_row[row]
						check_eq(ctrl.buy(i, row), "", "buy")
						if i == 0:
							bought.append(id)
						break
				ctrl.finish_shopping(i)
			_:
				break
	check_eq(ctrl.waiting_kind, "plan", "turn 2 planning")
	if ctrl.waiting_player != 0:
		_plan_via_panel(r, ctrl.waiting_player, ["", "", ""])
		ctrl.handoff_done(0)
	check_eq(pp.player, 0, "Red plans turn 2")
	check_eq(bought.size(), 1, "Red bought a card")
	var hand_now: Array = m.players[0].hand.duplicate()
	check(hand_now.has(CROSS) and hand_now.has(bought[0]), "stolen and bought cards in the hand")
	check_eq(_grid_ids(pp), _expected_order(m, hand_now), "after a steal and a buy: still in hand order")
	check_eq(_names(m, _grid_ids(pp).slice(0, 6)), STARTER_NAMES, "starters still first, in order")
	check_eq(m.players[0].hand, hand_now, "the match's hand is not reordered by the panel")
	r.free_all()
	return true


## The Change Orders hand uses the same order; choice.cards and the match
## are left as they are.
func test_ui_hand_order_change_orders_hand() -> bool:
	var scrambled := [WHEEL, "come_about_starboard__hs", REPLAN, HTP_2, "heave_to__hold", "come_about_port__hp",
		"full_ahead__s2", CHAIN, "bear_to_starboard__gs", HTP, "bear_to_port__gp"]
	var hands := {1: {0: scrambled.duplicate()}}
	var r := _rig(_base_cfg(["human", "bot"]), hands)
	var ctrl = r.ctrl
	var m = ctrl.m
	ctrl.start()
	_plan_via_panel(r, 0, [REPLAN, CHAIN, ""])
	check_eq(_last(r), "choice:0:replan", "Change Orders open")
	var cp = r.choice_panel()
	var raw: Array = m.choice_for(0)["cards"].duplicate()
	var want: Array = ["full_ahead__s2", "bear_to_port__gp", "bear_to_starboard__gs", "come_about_port__hp",
		"come_about_starboard__hs", "heave_to__hold", HTP, HTP_2, WHEEL]
	check_eq(_choice_hand_ids(cp), want, "Change Orders hand: starters in order, then market by name then id")
	check_eq(_names(m, _choice_hand_ids(cp).slice(0, 6)), STARTER_NAMES, "the designer's starter order")
	cp.select_card(HTP_2)
	cp.select_slot(2)
	check_eq(_choice_hand_ids(cp), want, "selecting doesn't reorder")
	check_eq(m.choice_for(0)["cards"], raw, "choice.cards not reordered")
	check_eq(cp.choice["cards"], raw, "the panel's copy of choice.cards not reordered")
	check(m.players[0].hand.has(WHEEL) and m.players[0].hand[0] == WHEEL, "the match's hand not reordered")
	cp._on_confirm()
	check_eq(m.players[0].plan[2], HTP_2, "answer applied")
	r.free_all()
	return true


## "Known N" tooltip (also the end screen's): starters first in starter
## order, then market cards by name.
func test_ui_hand_order_known_cards_tooltip() -> bool:
	var r := _rig(_base_cfg(["human", "human"]))
	var m = r.ctrl.m
	var PlayerStrip = load("res://scripts/ui/hud/player_strip.gd")
	var known := {WHEEL: 1, "heave_to__hold": 1, HTP: 1, HTP_2: 1, "full_ahead__s2": 1, CHAIN: 2,
		"come_about_port__hp": 1, "bear_to_port__gp": 1, "come_about_starboard__hs": 1, "bear_to_starboard__gs": 1}
	var p := {"color": "Blue", "alive": true, "hand_size": 11, "known_cards": known}
	var text: String = PlayerStrip.known_cards_text(p, m.db)
	var lines: Array = text.split("\n")
	var body := []
	for l in lines:
		if l.begins_with("  "):
			body.append(l.strip_edges())
	check_eq(body, STARTER_NAMES + ["Chain Shot  x2", "Hard to Port  x2", "Wheel Over"], "tooltip order:\n" + text)
	check(text.find("Starters:") < text.find("Market cards:"), "starters section first")
	check(not text.contains("unknown"), "no unknown line (v0.27)")
	r.free_all()
	return true
