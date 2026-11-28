# Tides of Brass: Prototype Rules v0.21

A naval battle for 2 to 6 players, each commanding one Flagship. Everyone plans in secret, then every move and shot happens at the same time. Be the last Flagship afloat.

## Components
- Fleet deck cards: 10 starter cards per player and 45 market cards (same back, so bought cards shuffle in unnoticed)
- 1 Flagship token per player (Red, Orange, Yellow, Blue, Green, Purple)
- Hexagonal board with 6 colored home edges (blank or one of 3 preset maps) and terrain tokens
- Command mat per player (with your Flagship's hull track), a cube for hull, and the First Buyer token

## Setup
1. Place a preset map, or build one: put the port buoy in the center, then take turns placing islands, reefs, currents and trade buoys, one per player per type.
2. **Choose home edges** by player count, so players start spread out. 2 players: Red and Blue (opposite edges). 3 players: Red, Yellow and Green (every other edge). 4 players: Red, Orange, Blue and Green. 5 players: all but Purple. 6 players: all six.
3. Going clockwise from Red, each player places their Flagship in any hex of their home edge, facing any direction. Your home edge is the 9 hexes in your colour (the outer two rows on your side). Any of them except an island may be used; placing is not movement, so a reef, current or buoy there has no effect at setup. Give the First Buyer token to the last player who placed.
4. Put your hull cube on 12 on your command mat's hull track.
5. Shuffle your 10 starter cards as your deck. The starter deck has only maneuvers: buy attack cards from the market to fight. Shuffle the market deck and deal 5 face up as the market row.

## Turn
1. **Draw** 5 cards. Shuffle your discard pile into your deck when it runs out.
2. **Plan.** Place up to one card face down in each tick slot on your command mat (3 slots). Unplayed cards stay in hand and earn nothing.
3. **Lock in.** When all players are ready, resolve ticks 1, 2 and 3.
4. **Market.** Count your coin. Starting with the First Buyer and going clockwise, each player makes all their purchases from the row (see Economy).
5. **Clean up.** Cards you play stay face up on your command mat until now. Discard your played starter cards, then your hand. Played market cards go to the market discard pile instead (see Economy). Pass the First Buyer token clockwise.

## Resolving a tick
1. **Reveal** every player's card for this tick at once. An empty slot means the ship drifts: Straight 1, no action.
2. **Move** all ships at the same time, following each card's maneuver diagram. Then every ship on a current is pushed, all at once (see Movement).
3. **Act.** All actions happen at the same time, using positions after movement. Brace, Evade and Smoke protect in this same tick. A ship about to sink still fires.
4. **Apply damage** together: take Evade and Smoke off each attack, halve the total if braced (round down), subtract it from hull, then add any repair from this tick. Only then does a ship at 0 hull sink, so a repair in the same tick can keep it afloat.
5. **Delayed effects** start: mines placed this tick arm, Chain Shot slowdowns begin.

## Choices
Intercepted Signals, Change Orders and Refit ask you to decide something. All choices are made after the Act step of the tick the card is played (after damage, so a ship that sank this tick makes no choice). Everyone with a choice decides in secret without seeing anyone else's decision, then all decisions take effect together; nothing changes until the next tick is revealed. Every choice may be declined. Decisions are applied clockwise from Red; each one only changes its own player's cards, so the order never changes the result.
- **Intercepted Signals:** pick any living enemy and look at their face-down card for the next tick (an empty slot shows a drift). Only you see it, and you see it as planned before this round of choices, so that enemy may still change it with their own choice. Then you may swap your two later face-down cards (moving a card into an empty slot counts). Played in tick 2 you still look, but there is nothing to swap; in tick 3 it does nothing. If you decline the look, you don't swap either.
- **Change Orders:** you may put a card from your hand into one of your later slots. A card already in that slot goes back to your hand; you may also fill an empty later slot. You can't replace a card with a drift (empty a slot). Cards face down in later slots are not in your hand. In tick 3 it does nothing.
- **Refit:** you may remove one card in your hand (not one face down in a later slot) from the game for good. Scrap it face down: other players don't see which card you scrapped. A scrapped market card does not go to the market discard and never returns to the market.

## What players can see
Everything on the table is public except: the cards in hands, the face-down cards on command mats, the order of every deck and the cards under the top of each discard pile. Anyone can see which of another player's tick slots hold a card (face down or revealed) and which are empty, so a card moved into an empty slot by Change Orders or Intercepted Signals is seen to arrive, though not which card it is. Each discard pile shows only its top card and how many cards it holds; you may look through your own. When someone scraps a card with Refit, everyone sees that a card was scrapped, not which one. You may look through your own deck to see what is in it, but never change or learn its order.

## Movement
- Each card shows a start ghost and an end ship. Forward means toward the bow; port is left and starboard is right.
- **Currents:** a ship that ends any movement in a current hex (a Slingshot ride or a Head of Steam hex included) is pushed 1 hex the way the arrow points, keeping its facing. All pushes happen at the same time, starting from where the ships ended their moves. Being pushed into a hex works like moving into it: a reef deals 1 damage, an armed mine deals 3 and is removed, and an island or the board edge stops the push (the ship stays and takes 1 damage). If a ship would be pushed into a hex where another ship ended its move (even one that is being pushed away itself), or two ships would be pushed into the same hex or into each other's hexes, that is a collision: each of those ships takes 1 damage and the pushed ships stay where they are. Pushes that run into each other are one collision: if A is pushed into B's hex while B is pushed into C's hex and C into an empty hex, all three collide, take 1 each, and stay where they are. A push happens once per tick, so a ship pushed onto another current stays there.
- **Collisions:** ships move one hex at a time, together (turning takes no time). If two or more ships would enter the same hex at the same moment, or pass through each other, they collide, even partway through their maneuvers where none of them would end. Each ship in the collision takes 1 damage, once, however many ships are in it, and stops in the hex it was in before, skipping the rest of its maneuver (turns included), just like a ship stopped by an island. A ship still moving can then run into a stopped ship: that is a new collision.
- **Ramming Speed:** a Ramming ship that collides deals its ram damage (4) to every other ship in that collision instead of the normal 1. The Ramming ship takes 1 damage, only once per tick however many ships it hits. Two Ramming ships that collide each take 4 + 1 = 5. In a collision caused by a current push, the ram damage (4) only goes to a ship right in front of the Ramming ship's bow: the Ramming ship is pushed bow-first into it, or it is pushed out of that hex into the Ramming ship. Every other ship in that collision takes the normal 1 (also a ship pushed into the same empty hex as a Ramming ship pushed bow-first). A Ramming ship that deals no ram damage in a collision (for example, pushed sideways into a ship) takes the normal 1 for it, as a new collision, plus the ram damage of any Ramming ship that rams it; its once-per-tick 1 only covers collisions in which it deals ram damage.
- **Islands** can't be entered: stop before and take 1 damage. **Reefs** can be entered, but deal 1 damage each time. **Mines** deal 3 damage to the first ship that enters the hex, then are removed. A ship already on the hex (a mine can be dropped under a ship) is not hurt unless it enters the hex again.
- **Board edge:** a ship that would leave the board stops at the edge and takes 1 damage.
- Islands, the board edge, reefs and mines only count for hexes a ship actually reaches: a ship stopped by a collision earlier in its maneuver takes no damage from them.
- **Chain Shot:** a ship that is hit (even if Evade, Smoke or Brace bring the damage to 0) has every later maneuver this turn become Straight 1: 1 hex forward with no turns (drifts are Straight 1 anyway). So a slowed Wheel Over moves 1 forward without turning, a slowed Feint moves 1 forward instead of back, and a slowed Slingshot moves 1 forward and does not ride the current. A Hold card still doesn't move.
- **Head of Steam:** the next card you play this turn moves 1 extra hex forward after its maneuver, even if Chain Shot has made that maneuver Straight 1. Empty slots (drifts) are skipped: the bonus waits for your next card. If that card is another Head of Steam, it gets the extra hex, then gives a fresh +1 to the card after it. If that card is a Hold card, the bonus is lost and the ship does not move (slowed or not). An unused bonus is lost at the end of the turn. After a Feint (Reverse 1), the extra hex takes the ship back into its start hex, and a reef there deals damage again.

## Firing
- **Broadside arcs.** The port arc is 5 hexes: the port bow and port quarter hexes next to the ship, plus the 3 hexes just beyond them (the next hex along each of those lines and the hex between them, straight out to port). Starboard is the same on the right. Every attack card shows its arc in red, measured from where the ship ends its move. Hexes directly ahead and astern are never in an arc.
- Nothing blocks a shot: there is no line of sight. Islands and reefs only affect movement.
- **Damage:** every enemy Flagship in the arc takes the damage printed on the card. Every other player is an enemy.
- **Crossing the T:** a target's "bow points at you" if the hex just ahead of its bow is closer to you than the target is (one step forward would bring it nearer). Straight out along your arc's lines that is the one facing pointing right at you; in the middle hex of an arc (between the two lines) either of the two facings angled toward you counts.
- **Boarding Party** boards every enemy next to the ship after moving: each takes the damage, and you take the top card of each one's discard pile. All steals happen at once, from the discard piles as they were before any card moved (two ships boarding each other swap top cards). If two or more ships steal from the same discard pile in one tick, that card stays. Boarding several ships at once, put the stolen cards on your discard pile one at a time going clockwise from your seat, so the card from the ship furthest clockwise ends on top. Cards played this turn are on the command mat, not in the discard pile, so they can't be stolen.
- **Lay Mines** drops its mine in the hex the ship started the tick in, even under another ship; if the ship ends where it started, no mine is dropped.
- **Brace:** the ship takes half damage this tick, rounded down. With Evade or Smoke too, take their reduction off each hit first, then halve the total.
- **Evade and Smoke:** each attack (broadside or boarding) that hits the ship deals 1 less damage. Evasive Zigzag protects this tick; Smoke Screen protects this tick and the next, and Smoke played in tick 3 also protects tick 1 of the next turn. They stack: with both active, each hit deals 2 less. They only reduce attacks, never collisions (Ramming Speed included), reefs, islands, mines or the board edge.
- Track all damage on the hull track of your command mat.

## Doctrines
Market cards are color-coded by doctrine (Gunnery, Speed, Engineering, Deception) to show their style of play. Doctrines have no rules effect.

## Economy
In the market phase, your coin = the coin value of every card you played this turn (the cards revealed from your command mat), plus 1 per trade buoy you hold, plus 1 if your Flagship is below half hull. You hold a buoy if your Flagship is on or next to it and no other Flagship is. On your shopping turn, buy any number of cards from the row; bought cards go to your discard pile, and the row refills right away from the market deck. If the market deck runs out while refilling, shuffle the market discard pile to form a new market deck and keep refilling; if both are empty, the slot stays empty. The row only refills when a card is bought (and at setup), never during clean-up, so an empty slot stays empty until the next purchase even if the market discard has cards. **Played market cards go to the market discard:** a played market card earns its coin that turn and stays on your command mat; at clean-up it goes face up to the shared market discard pile instead of your own discard pile (so cards played this turn are not in the market discard while players shop). The market discard is public: anyone may look through it at any time. Attack cards earn 1 coin when played, even if they miss; cards that fire both sides earn 0. Coin you don't spend is lost.

**Port buoy:** a Flagship that ends the turn on or next to an uncontested port buoy repairs 2 hull.

## Victory
Be the last Flagship afloat. A sunk player is out, and the cards in their deck, hand and discard pile leave the game for good, including market cards they bought; those never return to the market. Cards on a sunk Flagship's command mat are cleaned up as usual: its played market cards have already resolved, so they go to the market discard (even one played in the tick it sank); its played starter cards leave the game. If the last Flagships all sink in the same tick, they share the win. Optional limit: after turn 15 (after that turn's port buoy repair, which counts), the Flagship with the most hull wins; tied Flagships share the win.
