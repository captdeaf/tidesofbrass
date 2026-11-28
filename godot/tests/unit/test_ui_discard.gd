extends "res://tests/test_case.gd"
## Public discard piles in the UI (rules v0.24, godot-ui): any player's
## discard can be opened from the HUD strips, the market drawer and the end
## screen in every phase; the browser shows exactly
## player_view(viewer)["players"][j]["discard"] (top first) and never a card
## from anybody else's hand or deck. Real HUD / market / planning / handoff
## panels and the DiscardBrowser, outside the scene tree.

const GameController = preload("res://scripts/ui/game/game_controller.gd")
const RandomBot = preload("res://scripts/ai/random_bot.gd")
const PANELS := {
	"Hud": "res://scenes/game/hud.tscn",
	"PlanningPanel": "res://scenes/game/planning_panel.tscn",
	"ChoicePanel": "res://scenes/game/choice_panel.tscn",
	"MarketPanel": "res://scenes/game/market_panel.tscn",
	"DiscardBrowser": "res://scenes/game/discard_browser.tscn",
	"HandoffScreen": "res://scenes/game/handoff_screen.tscn",
}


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


var _game: Node
var _ctrl
var _panels := {}
var _opened := 0           # browser openings checked
var _phases := {}          # waiting kinds a check ran in
var _secret := {}          # player -> ids planted in hand / deck (hidden from others)


func _rig(seats: Array, seed_v: int) -> void:
	_panels = {}
	_opened = 0
	_phases = {}
	_secret = {}
	_game = Node.new()
	_ctrl = GameController.new()
	_ctrl.name = "GameController"
	_game.add_child(_ctrl)
	var board := StubBoard.new()
	board.name = "BoardView"
	_game.add_child(board)
	var root := Control.new()
	root.name = "Root"
	_game.add_child(root)
	for k in PANELS:
		var n: Node = load(PANELS[k]).instantiate()
		n.name = k
		root.add_child(n)
		n._ready()
		_panels[k] = n
	_ctrl.setup({"player_count": seats.size(), "map": "blank", "seed": seed_v, "seats": seats,
		"manual_placement": false})
	for k in PANELS:
		_panels[k].setup(_ctrl, board)
	_ctrl.playback_requested.connect(func(_ev):
		_check_all("playback")
		_ctrl.playback_done())


func _browser():
	return _panels["DiscardBrowser"]


## Open every player's pile from its HUD strip and check what is drawn.
func _check_all(phase: String) -> void:
	var hud = _panels["Hud"]
	for j in range(_ctrl.m.players.size()):
		hud._strips[j]._discard.pressed.emit()
		_check_shown(j, phase)
	_browser().close_browser()


func _check_shown(j: int, phase: String) -> void:
	var b = _browser()
	_phases[phase] = true
	_opened += 1
	check_eq(b.shown_player, j, "%s: browser opened for %d" % [phase, j])
	check(b.visible, "%s: browser visible" % phase)
	var view: Dictionary
	if phase == "playback":
		check(b.shown_from_playback, "playback: reads the pre-playback view")
		view = _ctrl.playback_view
	else:
		check(not b.shown_from_playback, "%s: reads the live view" % phase)
		var v: int = b.viewer()
		check_eq(b.shown_viewer, v, "%s: viewer used" % phase)
		if phase in ["plan", "shopping", "choice"]:
			check_eq(v, _ctrl.waiting_player, "%s: hot-seat viewer is the acting human" % phase)
		view = _ctrl.m.player_view(v)
	var expect: Array = view["players"][j]["discard"]
	check_eq(b.shown_cards, expect, "%s: pile %d matches player_view" % [phase, j])
	var drawn: Array = b.drawn_ids()
	var top_first: Array = expect.duplicate()
	top_first.reverse()
	check_eq(drawn, top_first, "%s: pile %d drawn top first" % [phase, j])
	if phase != "playback":
		check_eq(drawn.size(), _ctrl.m.players[j].discard.size(), "%s: whole pile shown" % phase)
	# Nothing from another player's hand or deck (planted ids live only there).
	var v2: int = b.shown_viewer
	for owner in _secret:
		if owner == v2:
			continue
		for id in _secret[owner]:
			if _in_hidden(owner, id):
				check(not drawn.has(id), "%s: %s's hidden card %s shown to %d" % [phase, owner, id, v2])
	# The top card is the one marked.
	if not drawn.is_empty():
		var first = b._grid.get_child(0)
		check(first.get_node("Card").get_node_or_null("TopFrame") != null, "%s: top card outlined" % phase)


## True while `id` is in the hand or deck of `owner` and in nobody's discard.
func _in_hidden(owner: int, id: String) -> bool:
	var p = _ctrl.m.players[owner]
	if not (p.hand.has(id) or p.deck.has(id)):
		return false
	for q in _ctrl.m.players:
		if q.discard.has(id):
			return false
	return true


## Plant two market cards per player: one in the hand, one in the deck.
func _plant() -> void:
	var m = _ctrl.m
	for i in range(m.players.size()):
		var a: String = m.market_deck.pop_back()
		var b2: String = m.market_deck.pop_back()
		m.players[i].hand.append(a)
		m.players[i].deck.append(b2)
		_secret[i] = [a, b2]
		m.players[i].discard = [m.players[i].deck.pop_front(), m.players[i].deck.pop_front()]


func _drive(rng: RandomNumberGenerator, max_steps: int = 3000) -> void:
	var steps := 0
	var planted := false
	while not _ctrl.finished and steps < max_steps:
		steps += 1
		var k: String = _ctrl.waiting_kind
		var i: int = _ctrl.waiting_player
		if k == "handoff":
			_ctrl.handoff_done(i)
			continue
		if not planted and k == "plan":
			_plant()
			planted = true
			# Reopen the planning panel's hand on the new state: not needed for
			# the browser, which reads player_view each time.
		if k in ["plan", "choice", "shopping", "placement"]:
			_check_all(k)
		match k:
			"placement":
				var pick: Array = _ctrl.bot_placement(i)
				_ctrl.submit_placement(i, pick[0], pick[1])
			"plan":
				var plan: Array = RandomBot.plan(_ctrl.m, i, rng)
				_ctrl.submit_plan(i, plan)
			"choice":
				var c: Dictionary = _ctrl.m.choice_for(i)
				if c.get("answered", false):
					_panels["ChoicePanel"].hold_seconds = 0.0
					_panels["ChoicePanel"].acknowledge_result()
				else:
					var err: String = _ctrl.submit_choice(i, RandomBot.answer(_ctrl.m, c, rng))
					if err != "":
						_ctrl.submit_choice(i, {"swap": []} if c.get("stage", "") == "swap" else {})
			"shopping":
				# The market drawer's pile opens the shopper's discard.
				_panels["MarketPanel"]._on_pile_input(_click())
				_check_shown(i, "shopping")
				_browser().close_browser()
				for row in range(_ctrl.m.market_row.size()):
					if _ctrl.m.buy_error(i, row) == "":
						_ctrl.buy(i, row)
						break
				_ctrl.finish_shopping(i)
			_:
				check(false, "stuck waiting for '%s'" % k)
				return


func _click() -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = true
	return e


func test_ui_discard_any_pile_in_every_phase_and_end_screen() -> bool:
	_rig(["human", "human", "easy"], 11)
	_ctrl.threaded_bots = false
	_ctrl.start()
	_drive(RandomNumberGenerator.new())
	check(_ctrl.finished, "game finished")
	for ph in ["plan", "shopping", "playback"]:
		check(_phases.has(ph), "checked during %s" % ph)
	check(_opened > 20, "browser opened many times (%d)" % _opened)
	check(not _browser().visible, "closed")
	# End screen: one Discard button per player opens that pile.
	var end = _panels["Hud"].end_screen()
	for j in range(_ctrl.m.players.size()):
		var btn: Button = end._grid.get_node_or_null("Discard%d" % j)
		check(btn != null, "end screen discard button %d" % j)
		if btn != null:
			btn.pressed.emit()
			_check_shown(j, "game_over")
	# Tabs switch between players.
	_browser().open_for(0)
	_browser()._tabs.get_child(1).pressed.emit()
	check_eq(_browser().shown_player, 1, "tab switches pile")
	_game.free()
	return true


func test_ui_discard_closes_on_handoff_and_hides_hands_and_decks() -> bool:
	_rig(["human", "human"], 4)
	_ctrl.start()
	var b = _browser()
	# Placement is automatic here; the first stop is the handoff to player 0.
	check_eq(_ctrl.waiting_kind, "handoff", "starts at the handoff cover")
	_ctrl.handoff_done(0)
	_plant()
	var m = _ctrl.m
	m.players[1].discard = [_secret[1][0]] + m.players[1].discard  # one id also in hand: public copy
	_check_all("plan")
	# Opponent's pile from player 0's seat: exactly their discard.
	b.open_for(1)
	check_eq(b.shown_viewer, 0, "viewer is the planning human")
	check_eq(b.shown_cards, m.players[1].discard, "opponent's whole discard")
	for id in m.players[1].deck:
		if not m.players[1].discard.has(id):
			check(not b.drawn_ids().has(id), "opponent deck card %s not shown" % id)
	# The browser's source holds no hand or deck lists for anybody else.
	var pv: Dictionary = m.player_view(0)
	for k in ["hand", "deck", "deck_cards", "plan"]:
		check(not pv["players"][1].has(k), "player_view has no opponent %s" % k)
	# Own deck viewer still shows contents sorted, never the opponent's.
	var pp = _panels["PlanningPanel"]
	pp.toggle_pile("deck")
	for id in pp.pile_cards:
		check(m.players[0].deck.has(id), "deck viewer shows only own deck")
	pp.close_pile()
	# Handoff closes the browser.
	b.open_for(1)
	pp._submit()
	check_eq(_ctrl.waiting_kind, "handoff", "handoff to player 1")
	check(not b.visible and b.shown_player == -1, "browser closed under the handoff cover")
	check(b.drawn_ids().is_empty(), "card nodes dropped")
	_game.free()
	return true
