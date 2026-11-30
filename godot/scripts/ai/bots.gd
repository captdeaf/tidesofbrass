extends RefCounted
## Bot factory: the one entry point UI, sim and tests use to get a bot.
##   const Bots = preload("res://scripts/ai/bots.gd")
##   var bot = Bots.make("normal", seed)
##   m.submit_plan(i, bot.plan(m, i))
##   m.answer_choice(i, bot.answer(m, m.choice_for(i)))
##   bot.shop(m, i); m.finish_shopping(i)
##   var cf: Array = bot.place(m, i); if not cf.is_empty(): m.place_ship(i, cf[0], cf[1])
##
## Bot object API (every kind):
##   plan(m, i) -> Array             3 card ids from i's hand or "" (drift). Never
##                                   mutates m; reads m only through public info and
##                                   m.clone_for(i, own_rng). Safe on a worker thread
##                                   while the main thread leaves m alone.
##   shop(m, i) -> void              m.buy(i, row) zero or more times; never calls
##                                   finish_shopping().
##   answer(m, choice) -> Dictionary answer for choice = m.choice_for(i) (a
##                                   pending_choices() entry also works). Rules
##                                   v0.27: the only kind is "replan".
##   place(m, i) -> Array            [cell: Vector2i, facing: int] from
##                                   m.placement_cells(i), or [] if none.
## Each bot owns a RandomNumberGenerator seeded from `seed` (never m.rng).

const RandomBotAdapter = preload("res://scripts/ai/random_bot_adapter.gd")
const HeuristicBot = preload("res://scripts/ai/heuristic_bot.gd")

const KINDS := ["random", "easy", "normal", "hard"]
const DEFAULT_KIND := "normal"


static func make(kind: String, seed: int):
	match kind:
		"easy", "normal", "hard":
			return HeuristicBot.new(HeuristicBot.params_for(kind), seed)
		_:
			return RandomBotAdapter.new(seed)


## Seed for the bot in `seat` of a match created with `match_seed`. UI and
## sim both use this, so a sim game and the same game in the UI give every
## bot the same rng stream.
static func seat_seed(match_seed: int, seat: int) -> int:
	return match_seed * 31 + seat
