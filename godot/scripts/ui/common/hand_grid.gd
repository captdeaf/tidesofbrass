extends RefCounted
## Layout maths for a grid of hand cards (rules v0.26: the hand holds every
## card a player owns, 6 starters plus purchases). Pure sizing, no nodes.
## Use via: const HandGrid = preload("res://scripts/ui/common/hand_grid.gd")
##
##   var g := HandGrid.fit(15, 1100.0, 320.0, Vector2(130, 186))
##   grid.columns = g["columns"]; card size = g["card"]; g["scroll"] = needs a
##   vertical scroll bar (the cards hit min_w and still don't fit max_h).


## The biggest card size (base down to min_w, aspect kept) at which `n` cards
## fit in `avail_w` x `max_h` with `sep` px between them. Returns
## {card: Vector2, columns, rows, width, height (whole grid), view_h (height
## to show: min(height, max_h) but at least one card), scroll: bool}.
static func fit(n: int, avail_w: float, max_h: float, base: Vector2,
		min_w: float = 84.0, sep: float = 8.0) -> Dictionary:
	n = maxi(n, 1)
	avail_w = maxf(avail_w, min_w)
	var w := base.x
	var cols := 1
	var rows := 1
	while true:
		var h := w * base.y / base.x
		cols = maxi(1, int((avail_w + sep) / (w + sep)))
		rows = ceili(float(n) / cols)
		if rows * h + (rows - 1) * sep <= max_h + 0.5 or w <= min_w:
			break
		w = maxf(min_w, w - 2.0)
	cols = mini(cols, n)
	var card := Vector2(roundf(w), roundf(w * base.y / base.x))
	var height := rows * card.y + (rows - 1) * sep
	var view_h := minf(height, maxf(max_h, card.y))
	return {
		"card": card, "columns": cols, "rows": rows,
		"width": cols * card.x + (cols - 1) * sep, "height": height,
		"view_h": view_h, "scroll": height > view_h + 0.5,
	}
