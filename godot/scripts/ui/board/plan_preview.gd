extends Node
## Plan preview (M2 task U3): while a human builds a plan (planning tray) or a
## Change Orders / Spy swap answer (choice box), draw on the board where their
## Flagship would go: one colour-coded ghost path per tick (numbered 1 / 2 / 3),
## a ghost ship at each tick's end hex and facing, red fire-arc hexes for ticks
## whose card fires, boarding reach, the hex where a mine would drop, stops
## against islands / the edge, current pushes, reef / mine / terrain damage
## and Head of Steam hexes.
##
## Everything comes from ONE call: controller.m.preview_plan(player, plan)
## (docs/ARCHITECTURE.md, "Plan preview"). No movement, arc or damage is
## worked out here. It is a solo preview: other ships are ignored.
##
## Seams: `plan_changed(player, plan)` / `plan_closed(player)` of every node
## under UI/Root that has them (PlanningPanel, ChoicePanel). The plan is
## private: it is drawn only while the controller waits for that player's
## "plan" or "choice" request, and cleared on plan_closed, on any
## request_closed, and as soon as the controller waits for anything else
## (a handoff cover never shows it).
## Lives under Panels in game.tscn; draws into board_view.overlay_root.

const Hex = preload("res://scripts/core/hex.gd")
const UiTheme = preload("res://scripts/ui/common/ui_theme.gd")

## Tick 1 / 2 / 3 colours (paths, ghosts, number badges, arc outlines).
const TICK_COLORS := [Color(1.0, 0.82, 0.25), Color(0.35, 0.88, 1.0), Color(1.0, 0.45, 0.85)]
const ARC_FILL := Color(0.95, 0.2, 0.15, 0.24)
const PUSH_COLOR := Color(0.65, 0.85, 1.0)
const HAZARD_COLOR := Color(1.0, 0.35, 0.3)
const STEAM_COLOR := Color(1.0, 0.6, 0.15)
const BOARD_COLOR := Color(1.0, 0.6, 0.15)

var controller
var board_view
## Player whose plan is shown (-1 = none).
var player := -1
## The plan shown and the preview entries drawn (for tests / screenshots).
var plan: Array = []
var entries: Array = []

var _root: Node2D        # under the tokens: arcs, paths, ghost ships
var _ghosts: Node2D
var _under: _Draw
var _marks: _Draw        # above the tokens: numbers, stop / damage labels
var _last_zoom := 0.0


func setup(ctrl, bv) -> void:
	controller = ctrl
	board_view = bv
	_root = Node2D.new()
	_root.name = "PlanPreview"
	board_view.overlay_root.add_child(_root)
	_under = _Draw.new()
	_under.name = "Paths"
	_under.pv = self
	_under.layer = "under"
	_root.add_child(_under)
	_ghosts = Node2D.new()
	_ghosts.name = "Ghosts"
	_root.add_child(_ghosts)
	_marks = _Draw.new()
	_marks.name = "Marks"
	_marks.pv = self
	_marks.layer = "marks"
	_marks.z_index = 15     # above the ship tokens, below playback fx
	_root.add_child(_marks)
	controller.request_closed.connect(func(_k, _i): clear())
	controller.waiting_changed.connect(_on_waiting_changed)
	controller.handoff_requested.connect(func(_i, _r): clear())
	var ui: Node = controller.get_parent().get_node_or_null("UI/Root")
	if ui != null:
		for n in ui.get_children():
			if n.has_signal("plan_changed"):
				n.plan_changed.connect(show_plan)
			if n.has_signal("plan_closed"):
				n.plan_closed.connect(func(_i): clear())


## Line widths, badges and text grow when the camera is zoomed out, so the
## preview stays readable on the fitted board.
func view_scale() -> float:
	if board_view == null or board_view.camera == null:
		return 1.0
	return clampf(0.42 / maxf(board_view.camera.zoom.x, 0.01), 1.0, 2.6)


func _process(_delta: float) -> void:
	if player < 0 or board_view == null or board_view.camera == null:
		return
	var z: float = board_view.camera.zoom.x
	if not is_equal_approx(z, _last_zoom):
		_last_zoom = z
		_under.queue_redraw()
		_marks.queue_redraw()


func is_showing() -> bool:
	return player >= 0 and not entries.is_empty()


## Preview `p` for player i (ignored unless the controller is waiting for
## that player's plan or choice).
func show_plan(i: int, p: Array) -> void:
	if controller == null or controller.waiting_player != i \
			or not (controller.waiting_kind in ["plan", "choice"]):
		clear()
		return
	var res: Array = controller.m.preview_plan(i, p)
	if res.is_empty():
		clear()
		return
	player = i
	plan = p.duplicate()
	entries = res
	_rebuild_ghosts()
	_under.queue_redraw()
	_marks.queue_redraw()


func clear() -> void:
	player = -1
	plan = []
	entries = []
	if _ghosts == null:
		return
	for c in _ghosts.get_children():
		_ghosts.remove_child(c)
		c.queue_free()
	_under.queue_redraw()
	_marks.queue_redraw()


func _on_waiting_changed(kind: String, i: int) -> void:
	if player >= 0 and (i != player or not (kind in ["plan", "choice"])):
		clear()


func _rebuild_ghosts() -> void:
	for c in _ghosts.get_children():
		_ghosts.remove_child(c)
		c.queue_free()
	var ship: Sprite2D = board_view.ship_sprite(player)
	if ship == null:
		return
	for e in entries:
		var t := int(e["tick"])
		var g := Sprite2D.new()
		g.name = "Ghost%d" % (t + 1)
		g.texture = ship.texture
		g.scale = Vector2.ONE * (board_view.HEX_SIZE / board_view.TOKEN_HEX_SIZE) * 0.92
		g.position = board_view.cell_to_world(e["end_pos"])
		g.rotation = Hex.facing_to_radians(int(e["facing_after"]))
		g.modulate = Color(TICK_COLORS[t].lerp(Color.WHITE, 0.45), 0.5)
		_ghosts.add_child(g)


## Short text per tick for a legend or tests: "1: Full Ahead, fires port, -1 reef".
func describe(e: Dictionary) -> String:
	var parts := []
	var id := str(e.get("card", ""))
	parts.append("Drift" if id == "" else str(controller.m.db.get_card(id).get("name", id)))
	if str(e.get("blocked", "")) != "":
		parts.append("stopped by %s" % e["blocked"])
	if e.get("pushed_to") != null:
		parts.append("pushed by a current")
	if not e.get("fire_sides", []).is_empty():
		parts.append("fires %s" % "/".join(PackedStringArray(e["fire_sides"])))
	if int(e.get("damage", 0)) > 0:
		parts.append("takes %d" % int(e["damage"]))
	return "%d: %s" % [int(e["tick"]) + 1, ", ".join(PackedStringArray(parts))]


# ---------------------------------------------------------------- drawing

## One drawing layer: "under" (below the tokens) or "marks" (above them).
class _Draw extends Node2D:
	var pv
	var layer := "under"

	func _draw() -> void:
		if pv == null or pv.entries.is_empty():
			return
		if layer == "under":
			_draw_under()
		else:
			_draw_marks()

	func _w(c) -> Vector2:
		return Hex.to_pixel(c, 112.0)

	func _hex(c, fill: Color, outline: Color, width: float, inset: float = 6.0) -> void:
		var centre := _w(c)
		var pts := PackedVector2Array()
		for k in range(6):
			var a := deg_to_rad(60.0 * k)
			pts.append(centre + Vector2(cos(a), sin(a)) * (112.0 - inset))
		if fill.a > 0.0:
			draw_colored_polygon(pts, fill)
		if outline.a > 0.0:
			pts.append(pts[0])
			draw_polyline(pts, outline, width)

	func _natural(e: Dictionary) -> Array:
		var path: Array = e["path"]
		return path.slice(0, path.size() - 1) if e.get("pushed_to") != null else path

	func _draw_under() -> void:
		var board = pv.controller.m.board
		# Fire arcs and boarding reach first (under the paths).
		for e in pv.entries:
			var col: Color = TICK_COLORS[int(e["tick"])]
			for side in e.get("fire_sides", []):
				for c in e["arcs"].get(side, []):
					if board.is_valid(c):
						_hex(c, ARC_FILL, Color(col, 0.85), 4.0, 10.0)
			for c in e.get("board_cells", []):
				_hex(c, Color(BOARD_COLOR, 0.15), Color(BOARD_COLOR, 0.9), 4.0, 12.0)
		# Paths: one per tick, slightly offset so overlapping ticks stay visible.
		var k: float = pv.view_scale()
		for e in pv.entries:
			var t := int(e["tick"])
			var col: Color = TICK_COLORS[t]
			var off := Vector2(0, (t - 1) * 9.0 * k)
			var nat: Array = _natural(e)
			var pts := PackedVector2Array()
			for c in nat:
				pts.append(_w(c) + off)
			if pts.size() >= 2:
				draw_polyline(pts, Color(0, 0, 0, 0.55), 20.0 * k, true)
				draw_polyline(pts, Color(col, 0.95), 11.0 * k, true)
				_arrow(pts[pts.size() - 2], pts[pts.size() - 1], col, k)
			else:
				# No movement (Hold, or stopped at once): a ring on the hex.
				draw_arc(_w(nat[0]) + off, 34.0, 0, TAU, 32, Color(0, 0, 0, 0.55), 14.0 * k)
				draw_arc(_w(nat[0]) + off, 34.0, 0, TAU, 32, Color(col, 0.95), 8.0 * k)
			# Current push: dashed light-blue hop.
			if e.get("pushed_to") != null:
				var a := _w(nat[nat.size() - 1]) + off
				var b := _w(e["pushed_to"]) + off
				draw_dashed_line(a, b, Color(0, 0, 0, 0.5), 14.0 * k, 22.0)
				draw_dashed_line(a, b, PUSH_COLOR, 8.0 * k, 22.0)
				_arrow(a, b, PUSH_COLOR, k)
			# Head of Steam hexes: the last `steam_extra` hexes entered
			# (the bonus Fs are the end of the step string; not walked if stopped).
			var extra := int(e.get("steam_extra", 0))
			if extra > 0 and str(e.get("blocked", "")) == "":
				for k2 in range(maxi(1, nat.size() - extra), nat.size()):
					draw_circle(_w(nat[k2]) + off, 18.0 * k, Color(0, 0, 0, 0.6))
					draw_circle(_w(nat[k2]) + off, 13.0 * k, STEAM_COLOR)
			# Mine to be laid.
			if e.get("mine_cell") != null:
				var mc := _w(e["mine_cell"])
				draw_circle(mc, 30.0, Color(0.1, 0.1, 0.1, 0.8))
				draw_arc(mc, 30.0, 0, TAU, 28, Color(STEAM_COLOR, 0.95), 5.0)

	func _arrow(a: Vector2, b: Vector2, col: Color, k: float) -> void:
		var d := (b - a).normalized()
		if d == Vector2.ZERO:
			return
		var n := Vector2(-d.y, d.x)
		var tip := b + d * 6.0 * k
		var pts := PackedVector2Array([tip, tip - d * 34.0 * k + n * 20.0 * k, tip - d * 34.0 * k - n * 20.0 * k])
		draw_colored_polygon(pts, Color(0, 0, 0, 0.6))
		var inner := PackedVector2Array([tip - d * 4.0 * k, tip - d * 30.0 * k + n * 14.0 * k, tip - d * 30.0 * k - n * 14.0 * k])
		draw_colored_polygon(inner, col)

	func _draw_marks() -> void:
		var font: Font = ThemeDB.fallback_font
		var k: float = pv.view_scale()
		var labels := {}   # cell -> number of labels already there (stacking)
		for e in pv.entries:
			var t := int(e["tick"])
			var col: Color = TICK_COLORS[t]
			var end := _w(e["end_pos"])
			# Stops against an island / the edge: red outline on the stop hex.
			if str(e.get("blocked", "")) != "":
				var nat: Array = _natural(e)
				_hex(nat[nat.size() - 1], Color(0, 0, 0, 0), Color(HAZARD_COLOR, 0.95), 7.0 * k, 4.0)
			if str(e.get("push_blocked", "")) != "":
				var nat2: Array = _natural(e)
				_hex(nat2[nat2.size() - 1], Color(0, 0, 0, 0), Color(PUSH_COLOR, 0.95), 7.0 * k, 4.0)
			for h in e.get("hazards", []):
				var what := str(h["cause"])
				if what in ["island", "edge"]:
					what = "%s stop" % what
				_text(font, _w(h["cell"]), "-%d %s" % [int(h["amount"]), what], HAZARD_COLOR, labels, h["cell"], k)
			if int(e.get("steam_extra", 0)) > 0:
				_text(font, end, "+%d steam" % int(e["steam_extra"]), STEAM_COLOR, labels, e["end_pos"], k)
			if int(e.get("steam_lost", 0)) > 0:
				_text(font, end, "steam lost", STEAM_COLOR, labels, e["end_pos"], k)
			if e.get("mine_cell") != null:
				_text(font, _w(e["mine_cell"]), "mine", STEAM_COLOR, labels, e["mine_cell"], k)
			# Tick number badge on the ghost (each tick its own corner).
			var ang := deg_to_rad(-150.0 + 60.0 * t)
			var bp := end + Vector2(cos(ang), sin(ang)) * (60.0 + 10.0 * k)
			draw_circle(bp, 27.0 * k, Color(0, 0, 0, 0.8))
			draw_circle(bp, 23.0 * k, col)
			var fs := int(38 * k)
			draw_string(font, bp + Vector2(-30.0 * k, 13.0 * k), str(t + 1), HORIZONTAL_ALIGNMENT_CENTER, 60.0 * k, fs, Color(0.05, 0.05, 0.08))

	func _text(font: Font, at: Vector2, s: String, col: Color, labels: Dictionary, cell, k: float) -> void:
		var n: int = labels.get(cell, 0)
		labels[cell] = n + 1
		var fs := int(28 * k)
		var w := 300.0 * k
		var p := at + Vector2(-w / 2.0, 58.0 + (fs + 4) * n)
		draw_string_outline(font, p, s, HORIZONTAL_ALIGNMENT_CENTER, w, fs, int(8 * k), Color(0, 0, 0, 0.9))
		draw_string(font, p, s, HORIZONTAL_ALIGNMENT_CENTER, w, fs, col)
