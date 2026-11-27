# Design decisions log

Newest first. Agents: do not reintroduce anything marked **cut** without asking the user.

| Version | Decision |
|---|---|
| 0.20 | Engine (no rules change): every successful input is logged in `Match.actions` (config first, then place / start_turn / plan / resolve_turn / choice / buy / finish_shopping / end_turn) and `Match.from_actions(log)` replays it; the action log is the save format for replays, saved games and async play (no `from_dict()`). Turn flow is logged explicitly; Spy answers are logged per call so a save between look and swap can't re-look. `use_turn_limit` is match config, fixed once play starts. Turn-flow calls are now refused after game over, and `resolve_turn()` is refused in the market phase. |
| 0.20 | Engine: Setup step 3 (placement clockwise from Red on your home edge, any facing; last placer is First Buyer) is implemented as an opt-in manual placement phase (`Match.create(..., manual_placement = true)`); auto placement stays the default for bots, tests and sims. No rules change. "Home edge" = the 9 coloured hexes of `board.home_cells` (two rows, corners excluded); any non-island hex there is legal, and a reef, current or buoy has no effect at placement (designer-confirmed). |
| 0.20 | Movement and protection rulings (designer-approved): Head of Steam's +1 hex skips drifts, comes after the maneuver (a Chain-Shot-slowed ship still moves 2), is wasted on a Hold card and is lost at turn end; a second Head of Steam uses the stored bonus, then stores a fresh one; Chain Shot only shortens moves, so a Hold card never moves even when slowed (slowed + Head of Steam + Hold: bonus wasted, ship stays put); currents push at the end of every move, Slingshot rides included, once per tick; Smoke and Evade stack (-2 per hit), reduce attacks only (not collisions or Ramming Speed, reefs, islands, mines or the edge), and Smoke in tick 3 also covers tick 1 of the next turn; the turn-15 limit is checked after that turn's port buoy repair. |
| 0.20 | Choice rulings (designer-approved): Spy, Re-plan and Scrap are decided after the Act step of their tick, in secret and all at once, taking effect before the next reveal, applied clockwise from Red; a ship that sank that tick makes no choice. Spy picks any living enemy, sees the plan as it was before anyone's answer, shows an empty slot as drift, can swap only in tick 1 (moving a card into an empty slot counts) and does nothing in tick 3; declining the look forfeits the swap. Change Orders returns the replaced card to hand, may fill an empty later slot, can't replace a card with a drift, does nothing in tick 3; cards face down in later slots are not "in hand". Refit is optional, the scrapped card is secret (shown only to its owner) and a scrapped card (starter or market) leaves the game for good. Every choice may be declined. |
| 0.19 | Played market cards go to a shared market discard pile, which is shuffled to form a new market deck when the market deck runs out (reverses the 0.11 one-use rule; the market sold out in every 6-player sim). |
| 0.18 | Coin: attack cards earn 1 coin when played (hit or miss); cards that fire both sides earn 0. Other market cards keep their earlier values. Reverted the brief "every market card earns at least 2" rule from 0.15. |
| 0.17 | Hull track moved onto each command mat; separate Flagship mat removed. |
| 0.16 | Hexagonal board of 169 hexes for 2–6 players, six coloured home edges, 6-fold symmetric preset maps. Last Flagship afloat wins. Shopping goes clockwise from a rotating First Buyer token. |
| 0.15 | (Superseded by 0.18) every market card earned at least 2 coin. |
| 0.12–0.14 | **Rolled back.** Supply piles (Dominion-style), single-direction market cards and one-card-at-a-time alternating buying were tried and reverted to the 0.11 market. |
| 0.11 | Market cards are one use (leave the game after being played; superseded by 0.19); market reworked so 40 of 45 cards turn, hold or reverse; costs lowered to 1–4; Prize Crew cut. |
| 0.10 | Starter deck is maneuvers only (no attacks): 2 Full Ahead, 2 Bear to Port, 2 Bear to Starboard, Come About Port, Come About Starboard, 2 Heave To. |
| 0.9 | Economy: only cards you play earn coin; unplayed cards earn nothing. Starter deck gains gentle port and starboard turns. |
| 0.8 | **Cut: steam** (no steam costs or track). Every attack card prints its damage. |
| 0.7 | Broadside arc is 5 hexes per side (2 beside the ship, 3 beyond). |
| 0.6 | Broadside range 2; attack cards show their arc in red. |
| 0.5 | **Cut: Damage cards.** Damage is only tracked on the hull track. |
| 0.4 | **Cut: Captains** (held for DLC; text kept as `CAPTAINS_DLC` in cards.py). |
| 0.3 | **Cut: Ally/doctrine bonuses, Officers, fog terrain, line of sight.** Doctrines are colour labels only. |
| 0.2 | **Cut: escort ships** (one Flagship per player) and **wind**. |
| 0.1 | Simultaneous programmed movement with cards as orders; no initiative. |
