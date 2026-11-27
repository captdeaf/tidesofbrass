# Working with the agent team

The repo ships six Claude Code subagents (`.claude/agents/`) and five skills (`.claude/skills/`, used as slash commands). Each agent owns a slice of the repo so several can work without stepping on each other.

| Agent | Owns (may edit) | Typical asks |
|---|---|---|
| `rules-engine` | `godot/scripts/core/`, `godot/tests/unit/` | "Implement Change Orders", "Fix the failing collision test" |
| `godot-ui` | `godot/scripts/ui/`, `godot/scenes/` | "Build the planning screen" |
| `ai-opponent` | `godot/scripts/ai/`, `godot/tests/sim.gd`, `docs/balance/` | "Make a bot that beats RandomBot" |
| `netcode` | `godot/scripts/net/` | "Async play with replays" |
| `content-pipeline` | `tools/`, `godot/data/`, `godot/assets/` | "Make Heavy Broadside cost 4" |
| `rules-reviewer` | nothing (read-only) | "Review the last change" |

Skills: `/run-tests`, `/simulate`, `/change-card`, `/rules-check`, `/plan-sprint`.

## Mode 1: one session, the main agent delegates (start here)

Run `claude` in the repo root and ask for outcomes. Claude reads CLAUDE.md and hands work to the right subagent. You can also name one: "Use the godot-ui agent to build the market screen."

Good first prompts:

1. "Do milestone M0 from docs/ROADMAP.md. Start by running the tests."
2. "/plan-sprint M1", then approve the plan.
3. "Use rules-reviewer to review everything rules-engine changed today."

Subagents each start with a fresh context, so the main session should pass them the task, the files involved and the acceptance check. `/plan-sprint` produces exactly that.

## Mode 2: parallel sessions with git worktrees (for bigger milestones)

When two agents' tasks don't touch the same files (check the ownership table), run them in parallel, each in its own worktree and branch:

```bash
git worktree add ../tob-ui   -b m2-planning-ui
git worktree add ../tob-ai   -b m3-heuristic-bot
cd ../tob-ui && claude    # "You are working as the godot-ui agent on M2: planning UI. ..."
cd ../tob-ai && claude    # "You are working as the ai-opponent agent on M3: heuristic bot. ..."
```

Merge back one branch at a time. Before each merge, run `/rules-check` (or ask `rules-reviewer`) and `/run-tests` on the branch.

Subagents can also be given `isolation: worktree` in their frontmatter so each delegated run happens in a temporary worktree. It's off by default here, because you then need to merge their results back yourself.

## Coordination rules

1. **Core API first.** If a UI, AI or net task needs something new from `Match`/`TickResolver`, `rules-engine` adds it (with a test) and documents it in `docs/ARCHITECTURE.md` before the dependent work starts.
2. **One owner per file.** If you need a change in someone else's area, describe it in your final message and let the owner make it.
3. **Rules changes need the designer (you).** Agents may point out ambiguities and propose fixes; they don't change gameplay on their own. Approved changes are logged in `docs/DECISIONS.md`.
4. **Cards change only through `/change-card`**, which keeps the art, the TTS kit, the JSON and the docs in step.
5. **Every merge**: tests pass, reviewer approves, docs updated.

## Cost and speed tips

- Use `rules-reviewer` for reviews instead of the main session re-reading everything.
- Ask for small, testable steps; a failing test is a much better handoff between agents than a long description.
- `model:` in each agent's frontmatter is `inherit`. Set it to a cheaper model (for example `sonnet` or `haiku`) for the reviewer or the content pipeline if you want to save usage.
