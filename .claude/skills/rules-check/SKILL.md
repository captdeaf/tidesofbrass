---
name: rules-check
description: Audit the Tides of Brass rules engine against docs/RULES.md and list mismatches, untested rules and ambiguities. Use before milestones, after big changes, or when the user asks "does the code match the rules?".
argument-hint: "[optional section, e.g. Firing]"
---

Delegate to the `rules-reviewer` agent with this brief:

"Go through docs/RULES.md section by section ($ARGUMENTS, or all sections if blank). For each rule, find the implementing code in godot/scripts/core and the test in godot/tests/unit that covers it. Produce a table: rule | implemented where | tested by | status (ok / mismatch / untested / not implemented). Then list ambiguities in the rules text that the code had to guess about."

Show the user the table and the ambiguity list. Offer to have `rules-engine` fix mismatches and add the missing tests.
