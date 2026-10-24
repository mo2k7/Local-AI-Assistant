---
description: Run one wave of the redesign with parallel subagents
argument-hint: <wave number 0-3>
---

Read `ORCHESTRATION.md` and `tasks/_index.json`. For wave $ARGUMENTS:
1. List the tasks in that wave and confirm every dependency has a `handoff/status/<id>.md` (stubs allowed only where ORCHESTRATION.md says so).
2. Launch one subagent per task **in parallel** using the agent named in the task (`.claude/agents/<agent>.md`), passing the task file path.
3. When all return, read their status files and `handoff/requests/`. Resolve requests (apply small shared changes yourself or assign to the owner), then summarise: done, deviations, blockers.
4. Do not start the next wave.
