---
name: change-card
description: Change a Tides of Brass card (stats, text, maneuver, cost, coin) end to end - data, art, Godot JSON, docs and tests. Use whenever the user asks to add, remove or edit a card.
argument-hint: "<what to change, e.g. 'Heavy Broadside costs 4'>"
disable-model-invocation: true
---

Change requested: $ARGUMENTS

Use the `content-pipeline` agent for steps 1-4 and the `rules-engine` agent for step 5.

1. Edit the card in `tools/asset_gen/cards.py` (the only source of truth). Keep port/starboard pairs consistent.
2. Re-render art: `cd tools/asset_gen && python3 render_cards.py && python3 render_world.py && cd ../..`
3. Export data and slice card images: `python3 tools/export_data.py`
4. Update `docs/RULES.md` and the market/starter tables in `docs/GDD.md` if player-facing; add a dated line to `docs/DECISIONS.md`.
5. If the card has a new kind of action, implement its `action.type` in `godot/scripts/core/tick_resolver.gd` with a unit test.
6. Run `/run-tests` and report.
