extends RefCounted
## The tutorial's step cards (M5 T1). DATA ONLY: edit the text here freely.
## The format (fields, conditions, targets) is documented in
## scripts/ui/README.md, "Tutorial". tutorial_director.gd evaluates it.
## Use via: const TutorialSteps = preload("res://scripts/ui/tutorial/tutorial_steps.gd")
##
## Quick reference:
##   id      unique name                  title / text  what the card says
##   track   "main" (default) or "tip"    turn          the turn it belongs to
##   when    conditions to show it        done          "next" or conditions to finish it
##   if      checked once, when `when` first holds: false -> the step is skipped
##   target  UI element to point at
##   variant "off": only shown when the player left the scripted opening
## Conditions are arrays: ["name", args...]; a list of them means "all of".
## Text placeholders: {coin}, {hull}, {opp_hull}.

const STEPS := [
	# ------------------------------------------------------------ placement
	{"id": "welcome", "turn": 0, "title": "Welcome aboard",
		"text": "You command the Red Flagship. Blue is a bot. Every ship moves and fires at the same time. Sink Blue: the last Flagship afloat wins.",
		"when": [["waiting", "placement"]], "done": "next"},
	{"id": "place_hex", "turn": 0, "title": "Your home edge",
		"text": "You start on your home edge: the glowing hexes on the left. Click the marked hex.",
		"target": "board.cell:-6,3",
		"when": [["waiting", "placement"]], "done": [["cell_chosen"]]},
	{"id": "place_facing", "turn": 0, "title": "Facing",
		"text": "Your bow can point 6 ways. Turn with Q / E or the compass until you face south-east (SE), then Confirm.",
		"target": "placement.compass",
		"when": [["waiting", "placement"]], "done": [["placed"]]},

	# ------------------------------------------------------------ turn 1 planning
	{"id": "hand", "turn": 1, "title": "Your hand",
		"text": "These 6 starter cards are your orders. You never draw: every card you own is always in your hand. Starters only move your ship.",
		"target": "planning.hand",
		"when": [["waiting", "plan"], ["turn", 1]], "done": "next"},
	{"id": "slots", "turn": 1, "title": "Three ticks",
		"text": "Each turn you place up to 3 cards face down, one per tick. An empty slot is a drift: your ship moves Straight 1.",
		"target": "planning.slots",
		"when": [["waiting", "plan"], ["turn", 1]], "done": "next"},
	{"id": "drag_full_ahead", "turn": 1, "title": "Your first order",
		"text": "Drag Full Ahead into tick 1.",
		"target": "planning.card:full_ahead__s2",
		"when": [["waiting", "plan"], ["turn", 1]], "if": [["on_script"]], "done": [["slot", 0, "full_ahead__s2"]]},
	{"id": "ghost", "turn": 1, "title": "The ghost path",
		"text": "The gold line and the ghost ship show where your orders take you. Only your ship is shown: Blue moves at the same time, in secret.",
		"target": "planning.slot:0",
		"when": [["waiting", "plan"], ["turn", 1]], "if": [["step_shown", "drag_full_ahead"]], "done": "next"},
	{"id": "fill_turn1", "turn": 1, "title": "Fill the other ticks",
		"text": "Drag Come About Port into tick 2 and Heave To into tick 3. Heave To holds still and earns 2 coin.",
		"target": "planning.slot:1",
		"when": [["waiting", "plan"], ["turn", 1]], "if": [["step_shown", "drag_full_ahead"]],
		"done": [["slot", 1, "come_about_port__hp"], ["slot", 2, "heave_to__hold"]]},
	{"id": "plan_free_1", "turn": 1, "variant": "off", "title": "Plan your turn",
		"text": "Drag up to 3 cards into the tick slots. Head toward the middle: Blue comes from the right.",
		"target": "planning.slots",
		"when": [["waiting", "plan"], ["turn", 1]], "if": [["not", ["step_shown", "drag_full_ahead"]]], "done": "next"},
	{"id": "lock_1", "turn": 1, "title": "Lock in",
		"text": "Press Lock in. Blue has planned in secret too; nobody sees anyone's cards until they are revealed.",
		"target": "planning.lock",
		"when": [["waiting", "plan"], ["turn", 1]], "done": [["locked"]]},

	# ------------------------------------------------------------ turn 1 playback
	{"id": "playback", "turn": 1, "title": "Everyone at once",
		"text": "Each tick, both cards are revealed together. All ships move at the same time, then all of them fire. Space or Continue plays the next tick.",
		"target": "playback.bar",
		"when": [["waiting", "playback"], ["turn", 1]], "done": "next"},

	# ------------------------------------------------------------ turn 1 market
	{"id": "coin", "turn": 1, "title": "Coin",
		"text": "Every card you played earns the coin printed on it (Heave To 2, the other starters 1). A trade buoy next to you, with no other ship next to it, adds 1. You have {coin} coin.",
		"target": "market.shopper",
		"when": [["waiting", "shopping"], ["turn", 1]], "done": "next"},
	{"id": "first_buyer", "turn": 1, "title": "First Buyer",
		"text": "Blue holds the First Buyer token, so Blue shopped first. Shopping goes clockwise from the token, and the token passes every turn.",
		"target": "market.order",
		"when": [["waiting", "shopping"], ["turn", 1]], "done": "next"},
	{"id": "buy_salvos", "turn": 1, "title": "Buy guns",
		"text": "Starters can't fire. Buy Opening Salvo Starboard and Opening Salvo Port (2 coin each). Bought cards go straight into your hand.",
		"target": "market.card:opening_salvo_starboard__hp|market.card:opening_salvo_port__hs|market.done",
		"when": [["waiting", "shopping"], ["turn", 1]], "if": [["coin_min", 4], ["in_row", "opening_salvo_starboard__hp"], ["in_row", "opening_salvo_port__hs"]],
		"done": [["bought", "opening_salvo_starboard__hp"], ["bought", "opening_salvo_port__hs"]]},
	{"id": "buy_free_1", "turn": 1, "variant": "off", "title": "Buy guns",
		"text": "Starters can't fire. Buy an attack card you can afford (a card with a red arc). Bought cards go straight into your hand.",
		"target": "market.row",
		"when": [["waiting", "shopping"], ["turn", 1]], "if": [["not", ["step_shown", "buy_salvos"]], ["coin_min", 1]], "done": [["bought_any"]]},
	{"id": "done_shopping_1", "turn": 1, "title": "Done shopping",
		"text": "You can play new cards from next turn. Coin you don't spend is lost. Press Done shopping.",
		"target": "market.done",
		"when": [["waiting", "shopping"], ["turn", 1]], "done": [["shopped"]]},

	# ------------------------------------------------------------ turn 2 planning: broadsides
	{"id": "arc", "turn": 2, "title": "Broadsides",
		"text": "Drag Opening Salvo Starboard into tick 3. It turns, moves 1, then fires to starboard (your right). The red hexes are its arc, from where the ship ends.",
		"target": "planning.card:opening_salvo_starboard__hp|planning.slot:2",
		"when": [["waiting", "plan"], ["turn", 2]], "if": [["on_script"]], "done": [["slot", 2, "opening_salvo_starboard__hp"]]},
	{"id": "arc_rule", "turn": 2, "title": "Arcs",
		"text": "Broadsides fire to the sides only. The hexes straight ahead and astern are never in an arc. Any enemy in the red hexes takes the damage.",
		"target": "",
		"when": [["waiting", "plan"], ["turn", 2]], "if": [["step_shown", "arc"]], "done": "next"},
	{"id": "fill_turn2", "turn": 2, "title": "Close in",
		"text": "Put Full Ahead in tick 1 and Bear to Starboard in tick 2. The dashed blue hop is a current: a ship that ends a move on one is pushed 1 hex.",
		"target": "planning.slot:0",
		"when": [["waiting", "plan"], ["turn", 2]], "if": [["step_shown", "arc"]],
		"done": [["slot", 0, "full_ahead__s2"], ["slot", 1, "bear_to_starboard__gs"], ["slot", 2, "opening_salvo_starboard__hp"]]},
	{"id": "arc_free", "turn": 2, "variant": "off", "title": "Broadsides",
		"text": "Put an attack card in a tick where Blue may sit in its red arc. Arcs point to the sides, never straight ahead or astern, and are measured from where you end.",
		"target": "planning.hand",
		"when": [["waiting", "plan"], ["turn", 2]], "if": [["not", ["step_shown", "arc"]]], "done": "next"},
	{"id": "lock_2", "turn": 2, "title": "Lock in",
		"text": "Lock in when you are ready. Blue can't see your cards either.",
		"target": "planning.lock",
		"when": [["waiting", "plan"], ["turn", 2]], "done": [["locked"]]},

	# ------------------------------------------------------------ turn 2 playback and market
	{"id": "watch_fire", "turn": 2, "title": "Move, then fire",
		"text": "In each tick all ships move first, then every ship fires from where it ended. Shots land at the same time.",
		"target": "playback.bar",
		"when": [["waiting", "playback"], ["turn", 2]], "done": "next"},
	{"id": "hull", "turn": 2, "title": "Hull",
		"text": "Every Flagship starts with 12 hull. Damage comes off it (the pips at the top left). At 0 hull it sinks. You have {hull}, Blue has {opp_hull}.",
		"target": "hud.players",
		"when": [["waiting", "shopping"], ["turn", 2]], "done": "next"},
	{"id": "buy_change_orders", "turn": 2, "title": "Change Orders",
		"text": "You hold the First Buyer token now. Buy Change Orders: it lets you change a later order in the middle of a turn.",
		"target": "market.card:change_orders__gs|market.done",
		"when": [["waiting", "shopping"], ["turn", 2]], "if": [["coin_min", 3], ["in_row", "change_orders__gs"]],
		"done": [["bought", "change_orders__gs"]]},
	{"id": "done_shopping_2", "turn": 2, "title": "Market discard",
		"text": "Market cards you play don't come back: at the end of the turn they go to the market discard (button at the top of the market). Played starters return to your hand. Press Done shopping.",
		"target": "market.discard",
		"when": [["waiting", "shopping"], ["turn", 2]], "done": [["shopped"]]},

	# ------------------------------------------------------------ turn 3: Change Orders
	{"id": "plan_change_orders", "turn": 3, "title": "Plan with Change Orders",
		"text": "Put Change Orders in tick 1, Come About Starboard in tick 2 and Come About Port in tick 3, then Lock in.",
		"target": "planning.card:change_orders__gs|planning.slots",
		"when": [["waiting", "plan"], ["turn", 3]], "if": [["on_script"]], "done": [["locked"]]},
	{"id": "plan_free_3", "turn": 3, "variant": "off", "title": "Your plan",
		"text": "Plan your turn and Lock in. If you have Change Orders, play it early: after its tick you may change a later order.",
		"target": "planning.lock",
		"when": [["waiting", "plan"], ["turn", 3]], "if": [["not", ["step_shown", "plan_change_orders"]]], "done": [["locked"]]},
	{"id": "choice", "turn": 3, "title": "Change Orders",
		"text": "The turn pauses after tick 1. You may put a card from your hand into a later slot. Drag Opening Salvo Port onto tick 3 (or click it, then the slot) and press the button at the bottom right. The card it replaces goes back to your hand.",
		"target": "choice.card:opening_salvo_port__hs|choice.confirm",
		"when": [["waiting", "choice"], ["turn", 3]], "if": [["step_shown", "plan_change_orders"], ["has_choice_card", "opening_salvo_port__hs"]], "done": [["choice_done"]]},

	# ------------------------------------------------------------ on your own
	{"id": "on_your_own", "title": "On your own",
		"text": "From now on Blue plays as an Easy bot. Keep Blue in your arcs and stay out of its. Buy more guns when you can. Last Flagship afloat wins.",
		"target": "",
		"when": [["waiting", "plan"], ["turn_min", 4]], "done": "next"},

	# ------------------------------------------------------------ the end
	{"id": "end", "title": "Game over",
		"text": "",
		"target": "",
		"when": [["game_over"]], "done": [["never"]]},

	# ------------------------------------------------------------ tips (whenever they come up)
	{"id": "tip_current", "track": "tip", "title": "Currents",
		"text": "A ship that ends any move on a current hex is pushed 1 hex the way the arrow points, keeping its facing. Once per tick.",
		"when": [["any", ["preview", "push"], ["seen", "pushed"]]], "done": "next"},
	{"id": "tip_terrain", "track": "tip", "title": "Islands, reefs, edge",
		"text": "Islands and the board edge stop a ship: it stays put and takes 1 damage. Reefs can be entered, but deal 1 damage each time.",
		"when": [["any", ["preview", "hazard"], ["seen", "terrain"]]], "done": "next"},
	{"id": "tip_collision", "track": "tip", "title": "Collision",
		"text": "Ships that would enter the same hex, or pass through each other, collide: each takes 1 damage and stops where it was.",
		"when": [["seen", "collision"]], "done": "next"},
	{"id": "tip_catch_up", "track": "tip", "title": "Catch-up coin",
		"text": "A Flagship with 6 hull or less earns 1 extra coin every market.",
		"when": [["hull_le", 6]], "done": "next"},
	{"id": "tip_change_orders", "track": "tip", "title": "Change Orders",
		"text": "The turn pauses after this tick. You may put a card from your hand into a later slot, or decline. Others see which slot changed, not the card.",
		"unless": [["step_shown", "choice"]],
		"when": [["waiting", "choice"]], "done": "next"},
	{"id": "tip_boarding", "track": "tip", "title": "Boarding",
		"text": "Boarding Party hits every enemy next to it and takes a random market card from each one's hand. Starters are never taken.",
		"when": [["seen", "steal"]], "done": "next"},
	{"id": "tip_mine", "track": "tip", "title": "Mines",
		"text": "A mine arms at the end of its tick and deals 3 damage to the first ship that enters its hex.",
		"when": [["seen", "mine"]], "done": "next"},
]
