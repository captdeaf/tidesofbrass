---
name: simulate
description: Run bot-vs-bot balance simulations for Tides of Brass and summarise win rates, game length and card buy rates. Use for balance questions.
argument-hint: "[games=10] [players=2] [map=map1] [seed=1]"
allowed-tools: Bash(godot *)
---

Run:

```bash
godot --headless --path godot -s res://tests/sim.gd -- $ARGUMENTS
```

Defaults are games=10 (designer rule: at most 10 games per run unless the user asks for more) players=2 map=map1 seed=1 turns=40. Summarise the JSON as a small table: games, average turns, unfinished games, win rate by seat colour, top and bottom 5 cards by buy count.

Remind the user which bot was used (RandomBot unless `scripts/ai` has a better one): random bots measure what is possible, not what is good. For deeper balance work, hand over to the `ai-opponent` agent.
