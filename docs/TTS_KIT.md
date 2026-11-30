# Tabletop Simulator kit

The same art lives in `godot/assets/`, so you can keep playtesting on Tabletop Simulator alongside the Godot build. Paths below are relative to `godot/assets/`.


All images are PNG. Build everything once, then save it with **Games > Save & Load > Save** so you never repeat the setup.

**Playing online:** whenever TTS asks for an image, click the folder icon and choose **Cloud**. This uploads the file to your Steam Cloud so other players can see it. Local files only show up on your own computer.

## 1. Decks (Objects > Components > Custom > Deck)

Leave "Unique backs" unchecked.

| Deck | Face image | Back image | Width | Height | Number |
|---|---|---|---|---|---|
| Starter (make one per player) | cards/deck_starter_3x2_6cards.png | cards/back_fleet.png | 3 | 2 | 6 |
| Market | cards/deck_market_8x6_48cards.png | cards/back_fleet.png | 8 | 6 | 48 |

Each player's starter deck is one of each of the 6 starter cards. Players have no deck or discard pile of their own: take your 6 starter cards into your hand at setup, and every card you own stays in your hand (bought cards go straight into it). Starter and market cards share one back, so the cards in a hand don't give away what anyone bought.

## 2. Board (Objects > Components > Custom > Board)

- `boards/board_blank.png` for building your own map from terrain tokens
- `boards/board_map1.png`, `board_map2.png` and `board_map3.png` are preset maps with terrain already printed

Each board is a hexagon of 169 hexes for 2 to 6 players, labeled by column (A to O) and row, so you can name positions in chat or async games. Each of the six edges is a colored home zone; the rules say which edges to use for each player count.

## 3. Tokens (Objects > Components > Custom > Token)

TTS cuts each token's shape from the transparent PNG. Set Thickness to about 0.2 and check "Stackable" for terrain.

- **Flagships:** `tokens/ship_<color>_flagship.png` for Red, Orange, Yellow, Blue, Green and Purple. The brass notch marks the bow.
- **First Buyer:** `tokens/first_buyer.png`. Whoever holds it shops first; pass it clockwise each turn.
- **Terrain:** island, reef, current (rotate it to set direction), trade buoy, treasure buoy, mine. The centre hex of every map is an island (use an island token there on the blank board).

Scale one Flagship token until it fills a board hex, then copy that scale to the other tokens. Right-click a token and choose **Save Object** to keep it in your saved objects.

## 4. Mats (Objects > Components > Custom > Board, or Custom Tile)

- `mats/command_mat_<color>.png`, one per color, has 3 face-down tick slots, a reminder that all your cards live in your hand (no deck or discard pile), and your Flagship's hull track (0 to 12). At clean-up, take your played starter cards back into your hand and put played market cards on the shared market discard.

For the hull marker, use a small cube (Objects > Components > Blocks) on your command mat's hull track.
## 5. Reference

- `reference/rules_poster.png`: the full prototype rules, readable on the table
- `reference/firing_arcs.png`: broadside arcs (5 hexes per side). Attack cards also show their arc in red.
- `docs/RULES.md`: the same rules as text, which you can paste into the TTS Notebook

## Editing cards later

`tools/asset_gen/` holds the Python scripts that drew everything. Edit `cards.py` (names, costs, text), then run `python3 render_cards.py` and `python3 render_world.py` (needs Pillow and the DejaVu fonts). In TTS, use **Modding > Cloud Manager** to replace the old image with the new one.
