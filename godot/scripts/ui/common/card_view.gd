extends TextureRect
## Shared card picture: a TextureRect showing one card's art by id.
## Use via: const CardView = preload("res://scripts/ui/common/card_view.gd")
##
##   var v = CardView.make("full_ahead__s2", 140)   # 140 px wide, aspect kept
##   v.card_id = "heave_to__hold"                     # swap the picture later
##   CardView.texture_for(id)                         # just the Texture2D (cached)
##   CardView.back_texture()                          # face-down card back
##
## Art lives in res://assets/cards/<starter|market>/<card_id>.png (409x585).
## The id alone is enough: no CardDB needed (it checks both folders).

const CARD_W := 409.0
const CARD_H := 585.0
const BACK_PATH := "res://assets/cards/back_fleet.png"

static var _cache: Dictionary = {}

## The card id shown ("" shows the card back).
var card_id: String = "":
	set(v):
		card_id = v
		texture = texture_for(v) if v != "" else back_texture()
		tooltip_text = v


## A CardView `width` pixels wide (height follows the card aspect).
static func make(id: String, width: float = 140.0):
	var v = load("res://scripts/ui/common/card_view.gd").new()
	v.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	v.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	v.custom_minimum_size = Vector2(width, width * CARD_H / CARD_W)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.card_id = id
	return v


## Resource path of a card's art, or "" if there is none.
static func path_for(id: String) -> String:
	for folder in ["market", "starter"]:
		var p := "res://assets/cards/%s/%s.png" % [folder, id]
		if ResourceLoader.exists(p):
			return p
	return ""


## Cached texture of a card's art (null for an unknown id).
static func texture_for(id: String) -> Texture2D:
	if _cache.has(id):
		return _cache[id]
	var p := path_for(id)
	var tex: Texture2D = load(p) if p != "" else null
	if tex == null:
		push_warning("CardView: no art for card '%s'" % id)
	_cache[id] = tex
	return tex


static func back_texture() -> Texture2D:
	if not _cache.has("__back__"):
		_cache["__back__"] = load(BACK_PATH)
	return _cache["__back__"]
