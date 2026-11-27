# Design decisions log

Newest first. Agents: do not reintroduce anything marked **cut** without asking the user.

| Version | Decision |
|---|---|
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
