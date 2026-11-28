"""Card data for Tides of Brass prototype v0.1."""

# Maneuver codes -> (label, steps). Steps: F forward, B back, L port 60, R starboard 60.
MANEUVERS = {
    "S1": ("Straight 1", "F"),
    "S2": ("Straight 2", "FF"),
    "S3": ("Straight 3", "FFF"),
    "GP": ("Gentle Port", "FL"),
    "GS": ("Gentle Starboard", "FR"),
    "HP": ("Hard Port", "LF"),
    "HS": ("Hard Starboard", "RF"),
    "HP2": ("Hard Port 2", "LFF"),
    "HS2": ("Hard Starboard 2", "RFF"),
    "ZZ": ("Zigzag", "FLFR"),
    "REV": ("Reverse 1", "B"),
    "HOLD": ("Hold", ""),
    "CUR": ("Straight 2 / Current", "FF"),
    "SP": ("Spin Port", "LL"),
    "SS": ("Spin Starboard", "RR"),
    "WP": ("Sweeping Port", "FFL"),
    "WS": ("Sweeping Starboard", "FFR"),
    }

ALLY_UNUSED = {
    "Gunnery": "+1 damage to this card's attacks.",
    "Speed": "This ship regains 1 steam.",
    "Engineering": "+1 coin in this turn's market.",
    "Deception": "Look at 1 enemy face-down card for next tick.",
}


def C(name, doctrine, man, action, text, steam, coin, cost=None, count=1, kind="market", tag=None):
    return dict(name=name, doctrine=doctrine, man=man, action=action, text=text,
                steam=steam, coin=coin, cost=cost, count=count, kind=kind, tag=tag)


STARTER = [
    C("Full Ahead", "Starter", "S2", "", "", 0, 1, kind="starter"),
    C("Bear to Port", "Starter", "GP", "", "", 0, 1, kind="starter"),
    C("Bear to Starboard", "Starter", "GS", "", "", 0, 1, kind="starter"),
    C("Come About Port", "Starter", "HP", "", "", 0, 1, kind="starter"),
    C("Come About Starboard", "Starter", "HS", "", "", 0, 1, kind="starter"),
    C("Heave To", "Starter", "HOLD", "", "Stay in place, facing the same way.", 0, 2, kind="starter"),
]

OFFICER_PRE = "On reveal this ship holds and this card attaches to it for the rest of the game: "

MARKET = [
    # Gunnery (24)
    C('Crossing the T', 'Gunnery', 'GP', 'Fire both sides: 2 dmg', "4 damage instead to a ship whose bow points at you.", 0, 0, 4, 1),
    C('Crossing the T', 'Gunnery', 'GS', 'Fire both sides: 2 dmg', "4 damage instead to a ship whose bow points at you.", 0, 0, 4, 1),
    C('Raking Pass Port', 'Gunnery', 'GP', 'Fire port: 2 dmg', '', 0, 1, 2, 1),
    C('Raking Pass Port', 'Gunnery', 'GS', 'Fire port: 2 dmg', '', 0, 1, 2, 1),
    C('Raking Pass Starboard', 'Gunnery', 'GP', 'Fire starboard: 2 dmg', '', 0, 1, 2, 1),
    C('Raking Pass Starboard', 'Gunnery', 'GS', 'Fire starboard: 2 dmg', '', 0, 1, 2, 1),
    C('Chain Shot', 'Gunnery', 'HP', 'Fire both sides: 1 dmg', "Each ship hit has its later maneuvers this turn become Straight 1, with no turns. Hold cards still hold.", 0, 0, 2, 1),
    C('Chain Shot', 'Gunnery', 'HS', 'Fire both sides: 1 dmg', "Each ship hit has its later maneuvers this turn become Straight 1, with no turns. Hold cards still hold.", 0, 0, 2, 1),
    C('Heavy Broadside', 'Gunnery', 'HOLD', 'Fire both sides: 4 dmg', 'A heavy salvo. The ship holds still to fire it.', 0, 0, 3, 1),
    C('Heavy Broadside', 'Gunnery', 'HOLD', 'Fire both sides: 4 dmg', 'A heavy salvo. The ship holds still to fire it.', 0, 0, 3, 1),
    C('Boarding Party', 'Gunnery', 'GP', 'Board: 1 dmg', "If adjacent to an enemy after moving: deal it 1 damage and take a random market card from its hand into yours.", 0, 1, 2, 1),
    C('Boarding Party', 'Gunnery', 'GS', 'Board: 1 dmg', "If adjacent to an enemy after moving: deal it 1 damage and take a random market card from its hand into yours.", 0, 1, 2, 1),
    C('Opening Salvo Port', 'Gunnery', 'HP', 'Fire port: 2 dmg', '', 0, 1, 2, 1),
    C('Opening Salvo Port', 'Gunnery', 'HS', 'Fire port: 2 dmg', '', 0, 1, 2, 1),
    C('Opening Salvo Starboard', 'Gunnery', 'HP', 'Fire starboard: 2 dmg', '', 0, 1, 2, 1),
    C('Opening Salvo Starboard', 'Gunnery', 'HS', 'Fire starboard: 2 dmg', '', 0, 1, 2, 1),
    C('Running Fire', 'Gunnery', 'S2', 'Fire both sides: 1 dmg', '', 0, 0, 2, 1),
    C('Running Fire', 'Gunnery', 'S2', 'Fire both sides: 1 dmg', '', 0, 0, 2, 1),
    C('Stand and Fire Port', 'Gunnery', 'HOLD', 'Fire port: 3 dmg', '', 0, 1, 2, 1),
    C('Stand and Fire Starboard', 'Gunnery', 'HOLD', 'Fire starboard: 3 dmg', '', 0, 1, 2, 1),
    C('Heavy Gun Port', 'Gunnery', 'GP', 'Fire port: 3 dmg', '', 0, 1, 3, 1),
    C('Heavy Gun Starboard', 'Gunnery', 'GS', 'Fire starboard: 3 dmg', '', 0, 1, 3, 1),
    C('Grapeshot', 'Gunnery', 'SP', 'Fire both sides: 1 dmg', '', 0, 0, 2, 1),
    C('Grapeshot', 'Gunnery', 'SS', 'Fire both sides: 1 dmg', '', 0, 0, 2, 1),
    # Speed (17)
    C("Full Steam", "Speed", "S3", "", "", 0, 0, 1, 1),
    C('Ramming Speed', 'Speed', 'S3', 'Ram: 4 dmg', 'If this ship collides this tick, each ship it hits takes 4 damage and this ship takes 1.', 0, 1, 3, 1),
    C('Ramming Speed', 'Speed', 'S3', 'Ram: 4 dmg', 'If this ship collides this tick, each ship it hits takes 4 damage and this ship takes 1.', 0, 1, 3, 1),
    C('Hard to Port', 'Speed', 'HP2', '', '', 0, 0, 1, 1),
    C('Hard to Port', 'Speed', 'HP2', '', '', 0, 0, 1, 1),
    C('Hard to Starboard', 'Speed', 'HS2', '', '', 0, 0, 1, 1),
    C('Hard to Starboard', 'Speed', 'HS2', '', '', 0, 0, 1, 1),
    C('Slingshot', 'Speed', 'CUR', 'Ride the current', "If this ship starts the tick in a current hex, it moves 4 hexes along the current instead and ends facing the current's way.", 0, 1, 2, 1),
    C('Slingshot', 'Speed', 'CUR', 'Ride the current', "If this ship starts the tick in a current hex, it moves 4 hexes along the current instead and ends facing the current's way.", 0, 1, 2, 1),
    C('Head of Steam', 'Speed', 'GP', 'Build speed', 'Your next card this turn moves 1 extra hex forward at the end of its maneuver.', 0, 1, 2, 1),
    C('Head of Steam', 'Speed', 'GS', 'Build speed', 'Your next card this turn moves 1 extra hex forward at the end of its maneuver.', 0, 1, 2, 1),
    C('Evasive Zigzag', 'Speed', 'ZZ', 'Evade', 'Attacks that hit this ship this tick deal 1 less damage each.', 0, 0, 2, 1),
    C('Evasive Zigzag', 'Speed', 'ZZ', 'Evade', 'Attacks that hit this ship this tick deal 1 less damage each.', 0, 0, 2, 1),
    C('Wheel Over', 'Speed', 'SP', '', 'Turn 120 degrees without moving.', 0, 1, 1, 1),
    C('Wheel Over', 'Speed', 'SS', '', 'Turn 120 degrees without moving.', 0, 1, 1, 1),
    C('Sweeping Turn', 'Speed', 'WP', '', '', 0, 1, 1, 1),
    C('Sweeping Turn', 'Speed', 'WS', '', '', 0, 1, 1, 1),
    # Engineering (4)
    C('Lay Mines', 'Engineering', 'GP', 'Drop a mine: 3 dmg', 'Place a mine in the hex this ship left. It arms next tick and deals 3 damage to the ship that enters it.', 0, 1, 2, 1),
    C('Lay Mines', 'Engineering', 'GS', 'Drop a mine: 3 dmg', 'Place a mine in the hex this ship left. It arms next tick and deals 3 damage to the ship that enters it.', 0, 1, 2, 1),
    C('Refit', 'Engineering', 'HP', 'Scrap', 'Remove one card in your hand from the game.', 0, 1, 2, 1),
    C('Refit', 'Engineering', 'HS', 'Scrap', 'Remove one card in your hand from the game.', 0, 1, 2, 1),
    # Deception (8)
    C('Smoke Screen', 'Deception', 'GP', 'Smoke', 'Attacks on this ship deal 1 less damage this tick and next tick.', 0, 1, 2, 1),
    C('Smoke Screen', 'Deception', 'GS', 'Smoke', 'Attacks on this ship deal 1 less damage this tick and next tick.', 0, 1, 2, 1),
    C('Intercepted Signals', 'Deception', 'HP', 'Spy', "Look at one enemy's card for the next tick. Then you may swap two of your own face-down cards for later ticks.", 0, 1, 2, 1),
    C('Intercepted Signals', 'Deception', 'HS', 'Spy', "Look at one enemy's card for the next tick. Then you may swap two of your own face-down cards for later ticks.", 0, 1, 2, 1),
    C('Change Orders', 'Deception', 'GP', 'Re-plan', 'After this reveal, you may replace one of your later face-down cards with a card from your hand.', 0, 1, 3, 1),
    C('Change Orders', 'Deception', 'GS', 'Re-plan', 'After this reveal, you may replace one of your later face-down cards with a card from your hand.', 0, 1, 3, 1),
    C('Feint', 'Deception', 'REV', 'Brace', 'This ship takes half damage this tick (round down).', 0, 1, 1, 1),
    C('Feint', 'Deception', 'REV', 'Brace', 'This ship takes half damage this tick (round down).', 0, 1, 1, 1),
]

DAMAGE_PRE = "Must be played when drawn. "
DAMAGE = [
    C("Jammed Rudder", "Damage", "HS", "Forced turn", DAMAGE_PRE + "No action.", 0, 0, count=2, kind="damage"),
    C("Fire Below Decks", "Damage", "HOLD", "Burning", DAMAGE_PRE + "This ship takes 1 damage unless you discard a card from hand.", 0, 0, count=2, kind="damage"),
    C("Shattered Mast", "Damage", "S1", "Crippled", DAMAGE_PRE + "This ship's Speed cards this turn become Straight 1.", 0, 0, count=2, kind="damage"),
    C("Flooded Hold", "Damage", "S1", "Taking water", DAMAGE_PRE + "This ship loses 2 steam.", 0, 0, count=2, kind="damage"),
]

# Reserved for DLC: not in the base game, not rendered.
CAPTAINS_DLC = [
    ("Gunlayer Vance", "Your first broadside each turn ignores Brace."),
    ("Pilot Mara", "Your Flagship ignores currents and reefs."),
    ("Quartermaster Okafor", "+1 coin in every market phase."),
    ("Commodore Hale", "Your Flagship has +3 hull (11)."),
    ("Tidecaller Wren", "Once per game, before planning, turn one current strip to point any direction."),
    ("Scrapper Doyle", "Once per market phase, scrap a card from your discard pile."),
    ("Admiral Sato", "Once per turn, after both players lock in, swap two of your face-down cards on the same ship."),
    ("Ramrod Kessler", "Collisions deal +1 damage to the enemy and 1 less to you."),
]

SHIPS = [
    ("Flagship", 8, "FL", "Your only ship. Sink the enemy Flagship to win."),
]


def expand(cards):
    out = []
    for c in cards:
        out += [c] * c["count"]
    return out


# TTS sheet for the market deck: 9 columns, as many rows as needed (max 10 columns for TTS).
MARKET_COLS = 9
MARKET_COUNT = len(expand(MARKET))
MARKET_ROWS = -(-MARKET_COUNT // MARKET_COLS)
MARKET_SHEET = f"deck_market_{MARKET_COLS}x{MARKET_ROWS}_{MARKET_COUNT}cards.png"

# TTS sheet for the starter deck: one of each starter card (6 cards, 3x2; TTS decks need 2+ rows).
STARTER_COLS = 3
STARTER_COUNT = len(expand(STARTER))
STARTER_ROWS = max(2, -(-STARTER_COUNT // STARTER_COLS))
STARTER_SHEET = f"deck_starter_{STARTER_COLS}x{STARTER_ROWS}_{STARTER_COUNT}cards.png"
