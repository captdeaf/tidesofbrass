extends RefCounted
## The tutorial's opponent (Blue): a bot object with the normal bot API
## (plan / shop / answer / place, see scripts/ai/bots.gd), so the controller
## runs it exactly like any bot seat (on a clone, results applied through
## submit_plan / buy / place_ship). For the first turns it plays the
## scripted plans and buys of tutorial_script.gd; after that, or as soon as
## the public position stops matching the script, it is an Easy bot.
##
## It never looks at hidden information: the script decision reads only the
## turn and both ships' public positions (m.player_view(-1)); the Easy bot
## reads only public info itself (it works on m.clone_for()).
## Deterministic: same public state -> same decision; no randomness of its own
## beyond the inner bot's seeded rng.
## Use via: const TutorialOpponent = preload("res://scripts/ui/tutorial/tutorial_opponent.gd")

const Bots = preload("res://scripts/ai/bots.gd")
const TutorialScript = preload("res://scripts/ui/tutorial/tutorial_script.gd")

var inner                       # the Easy bot
## Still following the script (false for good once it is dropped).
var scripted := true
## Turn whose plan came from the script (tests read it).
var scripted_turns: Array = []
## Optional per-turn plan overrides (tests: same public state, other plans).
var plan_overrides: Dictionary = {}


func _init(seed_v: int) -> void:
	inner = Bots.make(TutorialScript.OPPONENT_KIND, seed_v)


## Stop following the script (Skip tutorial). Easy bot from now on.
func drop_script() -> void:
	scripted = false


func _on_script(m) -> bool:
	if not scripted:
		return false
	if int(m.turn) > TutorialScript.LAST_SCRIPTED_TURN or not TutorialScript.positions_match(m.player_view(-1), int(m.turn)):
		scripted = false
	return scripted


func plan(m, i: int) -> Array:
	if _on_script(m):
		var p: Array = plan_overrides.get(int(m.turn), TutorialScript.TURNS[int(m.turn)]["blue_plan"])
		if m.plan_error(i, p) == "":
			scripted_turns.append(int(m.turn))
			return p.duplicate()
		scripted = false
	return inner.plan(m, i)


func shop(m, i: int) -> void:
	# Shopping comes after the turn resolved, so the positions no longer
	# match the turn's start; the plan decision of this turn stands.
	if scripted and int(m.turn) in scripted_turns:
		for id in TutorialScript.TURNS[int(m.turn)].get("blue_buys", []):
			var row: int = m.market_row.find(id)
			if row >= 0 and m.buy_error(i, row) == "":
				m.buy(i, row)
		return
	inner.shop(m, i)


func answer(m, c: Dictionary) -> Dictionary:
	return inner.answer(m, c)


func place(m, i: int) -> Array:
	if scripted and TutorialScript.BLUE_PLACE in m.placement_cells(i):
		return [TutorialScript.BLUE_PLACE, TutorialScript.BLUE_FACING]
	return inner.place(m, i)
