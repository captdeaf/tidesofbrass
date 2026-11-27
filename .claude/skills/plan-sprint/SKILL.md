---
name: plan-sprint
description: Turn a Tides of Brass roadmap milestone or feature request into parallel tasks for the agent team, with file ownership and acceptance checks. Use when starting a milestone or a multi-part feature.
argument-hint: "<milestone like M2, or a feature description>"
disable-model-invocation: true
---

Plan work for: $ARGUMENTS

1. Read `docs/ROADMAP.md`, `docs/ARCHITECTURE.md` and `docs/AGENT_WORKFLOW.md`.
2. Break the work into tasks small enough for one agent session each. For every task give: owner agent, files it may touch, the core API it relies on (or needs added), and an acceptance check (a test, a sim result, or something the user can click).
3. Order tasks so API changes in `scripts/core` land first (owned by `rules-engine`); UI, AI and net tasks that depend on them come after.
4. Mark which tasks can run in parallel without touching the same files.
5. Show the plan as a table and ask the user to confirm before starting. When confirmed, run independent tasks with their agents, then have `rules-reviewer` review, then run `/run-tests`.
