# Tides of Brass — Game Design Doc

v0.28 · Nov 2026 · Based on the shared design doc, with a Board section and a coin column added; played market cards cycle through a market discard (v0.19); player choices (v0.20; since v0.27 only Change Orders); simultaneous collisions and current pushes, end-of-turn clean-up (v0.21); ships stopped by an island or the board edge still make their turns (v0.22); turns always take effect, collisions included (v0.23); hull 8, no repair and no port buoy, twelve new Gunnery fire cards (v0.24); the market settles at once, so an empty row slot refills at clean-up (v0.25); no player deck or discard: a 6-card starter hand, every card you own is always in hand, Boarding Party steals a random market card from the hand (v0.26); Refit, Intercepted Signals and Full Steam cut, so every holding is public, and several boarders pick clockwise from the boarded ship (v0.27); hull 12, catch-up at 6 hull, Heavy Broadside 3 damage at cost 4 and Hard to Port / Starboard earn 1 coin, from the v0.27 balance report (v0.28). RULES.md is the authority on exact rules; this doc explains intent.

## Overview

Tides of Brass is a steampunk naval deckbuilder for 2 to 6 players, where every admiral secretly programs their Flagship with cards, then watches every move and shot resolve at the same time. You win by predicting where your enemies will be, not by reacting, and by being the last Flagship afloat.

**Pillars**

- **Prediction over reaction.** All orders are hidden and resolve simultaneously; there is no initiative and no first strike.
- **Cards are the orders.** Every movement and action comes from a card in your hand, so buying cards reshapes how your ship sails and fights.
- **Play to earn.** Every card you play earns its coin value for the market, so filling all three slots pays.
- **Small content, deep systems.** About 55 cards, 1 ship and 1 tileset; variety comes from maps, the market and the cards each player collects.

**Targets**

- Platform: PC, with live online play over direct connect (async later). Steam networking was cut (DECISIONS v0.29); a store page is still possible.
- Match length: 12–15 turns, about 15 minutes live.
- Price: premium, around $10–15, with cosmetic ship skins only. No gameplay purchases.

## Turn structure

Each player commands a single Flagship. Each turn has three ticks, and every tick resolves for all players at once.

There is no draw: every card you own is always in your hand (v0.26).

1. **Plan.** Place up to one card from your hand face down in each of 3 tick slots. An empty slot means your Flagship drifts that tick.
2. **Resolve** ticks 1, 2 and 3 in order (see below).
3. **Market.** Coin from the cards you played, plus buoy income, pays for new cards from the shared market. Players shop one after another clockwise, starting with whoever holds the First Buyer token, which passes clockwise each turn. Bought cards go straight into your hand, ready for next turn.
4. **Clean up.** Played starter cards return to your hand; played market cards go to the market discard, which becomes the new market deck if the deck is empty, and empty row slots refill. Unplayed cards stay in hand and earn nothing.

**Resolving a tick**

1. **Reveal** every player's card for this tick at once.
2. **Move** all ships at the same time. Collision damage is calculated but not yet applied.
3. **Act** all actions at the same time, from positions after movement. Defensive actions (Brace, Smoke Screen) protect in the same tick. A ship about to sink still fires.
4. **Apply damage** together. A ship at 0 hull sinks.
5. **Delayed effects** start next tick: mines become live, Chain Shot slows the target's later maneuvers.

**Victory.** Be the last Flagship afloat. Sunk players are out. If the last Flagships all sink in the same tick, they share the win.

## The Flagship

Each player commands one Flagship, and the last one afloat wins. Every other player is an enemy. Most guns fire sideways, so to hit an enemy you must sail parallel to them and expose yourself to their broadside.

| Stat | Value |
| --- | --- |
| Hull | 12 (v0.28; 8 in v0.24-v0.27), tracked on the hull track of your command mat. Nothing repairs it |
| Broadside | Card damage to every enemy in the arc: 5 hexes per side, the 2 beside the ship plus the 3 just beyond them; nothing blocks a shot |

Every attack card shades its arc in red on the maneuver diagram, measured from where the ship ends its move. Hexes directly ahead and astern are never in an arc.

The escort ships (Frigate, Cutter, Monitor, Ram) are cut for now. They can return later as a fleet mode once the Flagship battle is solid.

## Cards

Every card is an order: you use both its maneuver and its action when you play it.

| Part | What it is |
| --- | --- |
| Maneuver (top) | The movement path: straight, gentle turn, hard turn, reverse, hold |
| Action (bottom) | What the ship does after moving: fire port/starboard, ram, mine, smoke |
| Coin value | Coin earned when played, 0–2 |
| Doctrine | Gunnery, Speed, Engineering or Deception |

**Drift.** If you leave a tick slot empty, your Flagship moves Straight 1 and takes no action. You never get stuck, but a drifting ship is a predictable target.

**Play to earn.** Only cards you play earn coin. Your hand holds every card you own and you play 3, so you choose which 3 to play, and attack cards earn 1 coin even when they miss, while cards that fire both sides earn 0.

## Starting hand

Every player starts with the same 6 cards in hand, one of each, worth 7 coin in total (v0.26; was a 10-card deck). Playing 3 cards a turn earns about 3 coin before buoy income.

| Card | Count | Maneuver | Coin |
| --- | --- | --- | --- |
| Full Ahead | 1 | Straight 2 | 1 |
| Bear to Port | 1 | Gentle port | 1 |
| Bear to Starboard | 1 | Gentle starboard | 1 |
| Come About Port | 1 | Hard port | 1 |
| Come About Starboard | 1 | Hard starboard | 1 |
| Heave To | 1 | Hold | 2 |

The starters are maneuvers only, with no actions. Every attack has to be bought from the market, so the opening turns are about positioning and building a hand before the first shot. Heave To earns the most coin, 2, because standing still is the weakest move.

## Market and economy

Market cards are single-shot power plays: after a market card is revealed and resolved, it earns its coin and goes to a shared market discard pile, not back to your hand. Whenever the market deck is empty, the market discard is shuffled at once to form a new market deck, and any empty row slot is filled at once (after a purchase, or at clean-up when that turn's played cards reach the market discard), so the market never runs dry and a bought-out row comes back next turn. A full row of cards nobody wants is never swept: buying is the only way to turn it over. Your starter maneuvers are the permanent core (they return to your hand after every turn); the market is ammunition you spend, and spent ammunition returns to the market for anyone to buy.

**Income**

- Coin value of the cards you played.
- Trade buoys: +1 coin each if your Flagship is on or next to it and no other Flagship is.
- Catch-up: +1 coin while your Flagship has 6 hull or less (v0.28; was 4 at 8 hull).

**Pricing.** Because each card fires once, costs are low: 1 for simple maneuvers, 2 for most attacks and tricks, 3–4 for the strongest (Crossing the T and, since v0.28, Heavy Broadside cost 4). A typical 3-coin turn buys one or two cards. Attack cards earn 1 coin when played, hit or miss. Cards that fire both sides (Crossing the T, Chain Shot, Heavy Broadside, Running Fire, Grapeshot) earn 0, since they are already the strongest shots. Cost-1 maneuvers all earn 1 coin (v0.28: Hard to Port / Starboard went from 0 to 1, after the v0.27 balance report found them almost never played), so playing one is never worse for income than a plain starter turn.

**Turns first.** 42 of the 48 market cards turn, hold or reverse; only Ramming Speed, Slingshot and Running Fire move straight. Most cards come as a port/starboard pair with the same effect.

**Doctrines.** Market cards are color-coded as Gunnery, Speed, Engineering or Deception to signal their style of play. Doctrines have no rules effect.

**Market cards (v0.28)**

| Card | Doctrine | Count | Maneuver | Action | Cost | Coin |
| --- | --- | --- | --- | --- | --- | --- |
| Crossing the T | Gunnery | 2 | Gentle port / starboard | Fire both sides: 2 dmg, or 4 if the target's bow points at you | 4 | 0 |
| Raking Pass Port | Gunnery | 2 | Gentle port / starboard | Fire port: 2 dmg | 2 | 1 |
| Raking Pass Starboard | Gunnery | 2 | Gentle port / starboard | Fire starboard: 2 dmg | 2 | 1 |
| Chain Shot | Gunnery | 2 | Hard port / starboard | Fire both sides: 1 dmg; target's later maneuvers this turn become Straight 1 | 2 | 0 |
| Heavy Broadside | Gunnery | 2 | Hold | Fire both sides: 3 dmg | 4 | 0 |
| Boarding Party | Gunnery | 2 | Gentle port / starboard | If adjacent: 1 dmg and take a random market card from the enemy's hand (v0.26) | 2 | 1 |
| Opening Salvo Port | Gunnery | 2 | Hard port / starboard | Fire port: 2 dmg | 2 | 1 |
| Opening Salvo Starboard | Gunnery | 2 | Hard port / starboard | Fire starboard: 2 dmg | 2 | 1 |
| Running Fire | Gunnery | 2 | Straight 2 | Fire both sides: 1 dmg | 2 | 0 |
| Stand and Fire Port | Gunnery | 1 | Hold | Fire port: 3 dmg | 2 | 1 |
| Stand and Fire Starboard | Gunnery | 1 | Hold | Fire starboard: 3 dmg | 2 | 1 |
| Heavy Gun Port | Gunnery | 1 | Gentle port | Fire port: 3 dmg | 3 | 1 |
| Heavy Gun Starboard | Gunnery | 1 | Gentle starboard | Fire starboard: 3 dmg | 3 | 1 |
| Grapeshot | Gunnery | 2 | Spin 120° port / starboard in place | Fire both sides: 1 dmg | 2 | 0 |
| Ramming Speed | Speed | 2 | Straight 3 | Ram: 4 dmg if you collide; you take 1 | 3 | 1 |
| Hard to Port | Speed | 2 | Turn port, then Straight 2 | — | 1 | 1 |
| Hard to Starboard | Speed | 2 | Turn starboard, then Straight 2 | — | 1 | 1 |
| Slingshot | Speed | 2 | Straight 2 | Starting in a current: ride it 4 hexes instead | 2 | 1 |
| Head of Steam | Speed | 2 | Gentle port / starboard | Your next card this turn moves 1 extra hex forward | 2 | 1 |
| Evasive Zigzag | Speed | 2 | Zigzag | Attacks on you deal 1 less this tick | 2 | 0 |
| Wheel Over | Speed | 2 | Spin 120° port / starboard in place | — | 1 | 1 |
| Sweeping Turn | Speed | 2 | Straight 2, then turn port / starboard | — | 1 | 1 |
| Lay Mines | Engineering | 2 | Gentle port / starboard | Mine in the hex you left; arms next tick; 3 dmg | 2 | 1 |
| Smoke Screen | Deception | 2 | Gentle port / starboard | Attacks on you deal 1 less this tick and next | 2 | 1 |
| Change Orders | Deception | 2 | Gentle port / starboard | Replace one of your later face-down cards with one from hand | 3 | 1 |
| Feint | Deception | 2 | Reverse 1 | Brace: take half damage | 1 | 1 |

There is no line of sight: islands and reefs affect movement only, and nothing blocks a broadside. Hands are hidden, but every buy, steal and played card is public, so players can always work out exactly what each opponent holds (v0.27: with Refit cut, nothing leaves a hand in secret). The secrets are which cards are face down in which slots, and the market deck order.

## Board

A hexagon of 169 hexes (radius 7). Each of the six edges is a colored home zone (Red, Orange, Yellow, Blue, Green, Purple); the corners between them are neutral. Home edges by player count: 2 = Red, Blue; 3 = Red, Yellow, Green; 4 = Red, Orange, Blue, Green; 5 = all but Purple; 6 = all. Three preset maps are 6-fold symmetric so every seat is fair.

## Replayability

Variety comes from systems layered on one tileset, not from handmade content.

- **Maps.** 3 preset maps plus a build-your-own setup: islands (every preset map has one in the centre hex), reefs, currents and trade buoys on a hexagonal board (no port buoy since v0.24) with six colored home edges, laid out the same from every edge so any seat is fair.
- **Captains (DLC).** 8 passive-perk captains are designed and held back for a later DLC. The base game has none. (Their text is kept in `tools/asset_gen/cards.py` as `CAPTAINS_DLC`.)
- **Market order.** A different market row every game changes which builds are available.
- **Objectives.** Later: rotate between sink the Flagship, hold the treasure buoy and escort a supply barge.

Wind is cut for now. It can return later as an optional module if maps need more variety.

## Modes

Simultaneous turns let the game run both live and async, which protects against empty matchmaking queues.

| Mode | How it works | Why it matters |
| --- | --- | --- |
| Live ranked | No timer: each turn resolves as soon as every player has locked in | Core competitive play |
| Async | Submit turns any time; games run over hours or days | Keeps matches going with a small player base |
| vs AI | Bot simulates likely enemy plans and picks a response | Solo play and tutorial at launch |
| Voyage (post-launch) | Short PvE run builds your hand of cards, then an async duel against another player's saved fleet | Solo hook that also feeds PvP |

## Scope, risks and tuning

**Content scope:** 6 starting cards, 48 market cards, 1 ship, 1 tileset, 6 terrain token types (the port buoy token was cut in v0.24). Card art shares one template: maneuver diagram plus action text.

| Risk | Mitigation |
| --- | --- |
| Feels random | No dice in combat; red fire arcs on every attack card and ghost previews of your own path while planning |
| Ships never meet | The 169-hex board is sized for 6; with 2–3 players, ships may take several turns to meet. Test a smaller hexagon for small games |
| Too shallow with one ship | Watch whether 3 cards a turn gives enough decisions; escorts can return as a fleet mode |
| Confusing playback | Card pop-up over each ship as its tick resolves; slow-motion near misses |
| Runaway leader | Income from buoys, not damage; catch-up coin for a Flagship at 6 hull or less (v0.28). There is no repair (cut in v0.24), so a wounded Flagship cannot heal; catch-up coin is the only help it gets |
| Market runs dry | Addressed in v0.19: played market cards recycle through the market discard (random-bot 6-player sims had sold out the market every game). v0.25: the row also refills at clean-up, so a row bought down to 0 cards no longer stays empty for good |

**Tuning levers to test**

- Hand vs. slots: a hand of all your cards, play 3 (v0.26). Watch whether a growing hand makes late turns too flexible, or whether 6 starters are too few early.
- Coin balance: watch whether 0-coin double broadsides still get bought, and whether 1-coin attacks crowd out movement cards.
- Hull: 12 (v0.28; it was 12 before v0.24, then 8 with all repair removed). The v0.27 balance report (`docs/balance/v0.27.md`) measured a 9.2-turn mean game at 8 hull against a 12-15 turn target, with 60% of winners at 3 hull or less; v0.28 raised hull to 12 and catch-up to 6. Re-measure game length and shared wins; hull is the main lever on game length.
- Not adopted for now (v0.28; report suggestions): Crossing the T cost 4 -> 3, Running Fire cost 2 -> 1, Heave To coin 2 -> 1. Declined: a Lay Mines cost or damage change.

## Open questions

- [ ] Is "hand of all cards; play 3" the right squeeze, or does a big late-game hand remove too much tension?
- [ ] Do players buy too rarely or too often at the current coin values?
- [ ] Does the board need a smaller variant for 2–3 players?
