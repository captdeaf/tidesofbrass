---
name: run-tests
description: Run the Tides of Brass headless Godot test suite and summarise failures. Use after any code change, or when the user asks whether tests pass.
argument-hint: "[optional filename filter, e.g. combat]"
allowed-tools: Bash(godot *)
---

Run the unit tests headless:

```bash
godot --headless --path godot -s res://tests/run_tests.gd -- $ARGUMENTS
```

If textures or scripts fail to load on a fresh clone, run `godot --headless --path godot --import` once and retry.

Report the final "N tests, M failed" line. For each failure, show the test name, the failure messages, and the most likely cause in `godot/scripts/core/`. Do not fix anything unless the user asked you to; if they did, delegate rules fixes to the `rules-engine` agent.
