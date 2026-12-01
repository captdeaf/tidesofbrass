extends RefCounted
## The tutorial's fixed game (M5 T1): map, seed, seats, and the scripted
## opening that makes each lesson happen on cue when the player follows the
## step cards. Data only; read by tutorial_opponent.gd (Blue's scripted
## turns) and tutorial_director.gd (is the game still "on script"?).
## Use via: const TutorialScript = preload("res://scripts/ui/tutorial/tutorial_script.gd")
##
## Why map1, seed 1 (checked by simulation, see scripts/ui/README.md
## "Tutorial"):
##   - The starting market row is Heavy Broadside, Opening Salvo Starboard,
##     Opening Salvo Port, Change Orders, Hard to Starboard: two cheap attack
##     cards (one per side) and Change Orders, affordable within two turns.
##   - Both home edges have a trade buoy two moves in, so turn 1 also teaches
##     buoy coin (5 coin: 1 + 1 + 2 + buoy).
##   - Map1's central currents push Red in turn 2 (on the recommended plan),
##     Blue runs into the centre island in turn 3, and the two ships collide
##     in turn 3 tick 3.
##
## The scripted opening (Red = the player, following the steps; Blue scripted):
##   Setup  Red (-6,3) facing SE; Blue (6,-3) facing NW.
##   Turn 1 Red  Full Ahead, Come About Port, Heave To -> (-3,2) NE, 5 coin.
##          Blue Full Ahead, Come About Port, Heave To -> (3,-2) SW; Blue is
##          First Buyer: buys Heavy Broadside. Red buys both Opening Salvos.
##   Turn 2 Red  Full Ahead, Bear to Starboard, Opening Salvo Starboard
##          (a current pushes it in tick 3) -> hits Blue for 2.
##          Blue Bear to Starboard, Come About Port, Heavy Broadside -> hits
##          Red for 3. Red (First Buyer) buys Change Orders; Blue buys Hard to
##          Starboard.
##   Turn 3 Red  Change Orders, Come About Starboard, Come About Port; after
##          tick 1 Change Orders puts Opening Salvo Port into tick 3.
##          Blue Bear to Starboard (stopped by the island, 1 damage), Bear to
##          Port, Come About Starboard: collision in tick 3, Red's salvo hits.
##          Blue ends on 6 hull (catch-up coin).
##   Turn 4+ Blue is an Easy bot.
## If the public position stops matching the script (the player sails
## elsewhere), Blue drops the script for good and plays as an Easy bot, and
## the step cards switch to general advice.

const MAP := "map1"
const SEED := 1
const HUMAN := 0
const OPPONENT := 1
const OPPONENT_KIND := "easy"

const FULL_AHEAD := "full_ahead__s2"
const BEAR_PORT := "bear_to_port__gp"
const BEAR_STBD := "bear_to_starboard__gs"
const COME_PORT := "come_about_port__hp"
const COME_STBD := "come_about_starboard__hs"
const HEAVE_TO := "heave_to__hold"
const SALVO_STBD := "opening_salvo_starboard__hp"
const SALVO_PORT := "opening_salvo_port__hs"
const CHANGE_ORDERS := "change_orders__gs"
const HEAVY_BROADSIDE := "heavy_broadside__hold_2"
const HARD_STBD := "hard_to_starboard__hs2_2"

## Recommended placement for the player.
const RED_PLACE := Vector2i(-6, 3)
const RED_FACING := 2
const BLUE_PLACE := Vector2i(6, -3)
const BLUE_FACING := 5

## Per turn: where both ships stand (public) when the turn starts on script,
## the player's recommended plan, Blue's scripted plan and buys, and the
## player's recommended buys (in order).
const TURNS := {
	1: {
		"red": [RED_PLACE, RED_FACING], "blue": [BLUE_PLACE, BLUE_FACING],
		"red_plan": [FULL_AHEAD, COME_PORT, HEAVE_TO],
		"blue_plan": [FULL_AHEAD, COME_PORT, HEAVE_TO],
		"blue_buys": [HEAVY_BROADSIDE],
		"red_buys": [SALVO_STBD, SALVO_PORT],
	},
	2: {
		"red": [Vector2i(-3, 2), 1], "blue": [Vector2i(3, -2), 4],
		"red_needs": [SALVO_STBD],
		"red_plan": [FULL_AHEAD, BEAR_STBD, SALVO_STBD],
		"blue_plan": [BEAR_STBD, COME_PORT, HEAVY_BROADSIDE],
		"blue_buys": [HARD_STBD],
		"red_buys": [CHANGE_ORDERS],
	},
	3: {
		"red": [Vector2i(0, -2), 1], "blue": [Vector2i(1, -1), 4],
		"red_needs": [CHANGE_ORDERS, SALVO_PORT],
		"red_plan": [CHANGE_ORDERS, COME_STBD, COME_PORT],
		"red_answer": {"slot": 2, "card": SALVO_PORT},
		"blue_plan": [BEAR_STBD, BEAR_PORT, COME_STBD],
		"blue_buys": [],
		"red_buys": [],
	},
}
const LAST_SCRIPTED_TURN := 3


## The game config for GameController.setup().
static func config() -> Dictionary:
	return {
		"player_count": 2, "map": MAP, "seed": SEED,
		"seats": ["human", OPPONENT_KIND],
		"manual_placement": true, "turn_limit": false,
		"tutorial": true,
	}


## True when both ships stand where the script expects at the start of
## `turn` (public positions only, `view` = any player_view()). Turn 0 /
## unknown turns: false.
static func positions_match(view: Dictionary, turn: int) -> bool:
	if not TURNS.has(turn):
		return false
	var t: Dictionary = TURNS[turn]
	for spec in [[HUMAN, t["red"]], [OPPONENT, t["blue"]]]:
		var p: Dictionary = view.get("players", [])[spec[0]] if view.get("players", []).size() > spec[0] else {}
		if p.is_empty() or not bool(p.get("alive", false)):
			return false
		var pos = p.get("pos")
		var cell := Vector2i(int(pos[0]), int(pos[1])) if pos is Array and pos.size() == 2 else Vector2i(999, 999)
		if cell != spec[1][0] or int(p.get("facing", -1)) != int(spec[1][1]):
			return false
	return true
