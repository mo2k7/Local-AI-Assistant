# Mission protocol (backend ↔ Mac app)

The wire contract for power features **Session 3**: task-aware layouts, the mission-control
overview, the daily spend cap, run reports, run comparison and best-of-N. Transport is the
existing JSON-RPC 2.0 over WebSocket. Runs themselves (`run.start`, `run.stop`, `run.steer`,
`run.state`, …) are [runs-protocol.md](runs-protocol.md); this document adds only what is
listed here.

Code: contracts `agent_host/contracts/types/{workspace_layout,mission}.py`, ports
`agent_host/contracts/ports/{spend,layout,variant_lander}.py`; engines
`agent_host/core/{workspace,mission,orchestration}/`; IPC handlers
`agent_host/core/use_cases/mission_handlers.py`; composition `agent_host/composition.py`
(`build_spend_ledger`, `build_mission_control`). Fixtures: `tests/fixtures/mission/`, kept
in sync with this file and the code by `tests/unit/test_mission_protocol_doc.py`. The Swift
models in `ui/AIAgentUI/Mission/` decode the same fixtures.

The LLM is an untrusted principal. Nothing here gives a run broader access: every method
is UI-only (no model tool, no schema, no system-prompt text; redesign-protocol §6), panels
are a fixed allowlist of native components that receive data only, and best-of-N variants
are write-free.

## 1. Overview

| Feature | Methods | Notifications |
|---|---|---|
| Task-aware layouts | `layout.get`, `layout.pin`, `layout.unpin`, `layout.undo`, `layout.set` | `run.layout` |
| Live overview | `mission.snapshot` | `mission.changed` (+ runs-protocol `run.state`) |
| Daily spend limit | `spend.status`, `spend.set_limit` | `mission.changed` |
| Agent budgets (lead + workers, §10) | `spend.helper_caps`, `spend.set_helper_caps` | — |
| Run report | `run.report` | — |
| Compare two runs | `run.compare` | — |
| Best-of-N | `bestof.start`, `bestof.get`, `bestof.list`, `bestof.choose`, `bestof.cancel`, `bestof.compare`, `bestof.report`, `bestof.diff`, `bestof.estimate` | `mission.bestof_discarded` (variants are ordinary runs) |

Replies are `result` messages whose `result.content` is a JSON **string** holding the object
shown. Errors are `error` messages with `error.data.reason` (§9). Times are Unix epoch
milliseconds. Money is US dollars rounded to 6 places; every cost is an estimate from the
backend's model price table (`agent_host/core/mission/pricing.py`, dated), never a bill.

`spend.*` is always available. The other methods are registered only when the backend runs
the run manager; the app enables a surface only when its methods are in
`auth.hello.features`.

## 2. Methods

### `spend.status`

No params. Result: `SpendStatus` (§4.4).

<!-- example: spend.status.result -->
```json
{
  "day": "2026-10-26",
  "spent_usd": 1.234567,
  "limit_usd": 5.0,
  "blocked": false,
  "estimated": false,
  "reset": false
}
```

### `spend.set_limit`

| Param | Type | Meaning |
|---|---|---|
| `limit_usd` | number or null | The daily limit, 0.01 to 10,000 US dollars; `null` turns the limit off. Required. |
| `owner_authenticated` | `true` | Required when the change loosens the cap (raising it, or turning it off). |

Lowering the limit, or setting one when there is none, applies at once. Raising it or turning
it off needs owner authentication (Touch ID in the app), else `owner_auth_required`. Every
change is audited first; a loosening whose audit write fails is refused with
`store_unavailable`, a tightening still applies and its result carries
`"audit": "store_unavailable"`. Result: the new `SpendStatus`.

<!-- example: spend.set_limit.params -->
```json
{"limit_usd": 10.0, "owner_authenticated": true}
```

### `spend.helper_caps`

No params. Result: `HelperCaps` (§4.7), the budgets for the agents a chat starts (§10).

<!-- example: spend.helper_caps.result -->
```json
{
  "per_helper_usd": 0.5,
  "per_request_usd": 2.0
}
```

### `spend.set_helper_caps`

| Param | Type | Meaning |
|---|---|---|
| `per_helper_usd` | number or null | Each agent's budget, 0 to 10,000 US dollars; `null` = no per-agent budget. Required. |
| `per_request_usd` | number or null | All the agents of one chat request together, same range; `null` = no total. Required. |

**0 turns helper agents off** (the strictest setting, so setting it never needs owner auth;
raising from it does). While either budget is 0, a chat's `delegate` is refused before anything
starts or is spent, with "Helper agents are turned off by the owner's budget. Do this work
yourself.", so the model does the work itself. The app says "Agents off: chats won't start helper
agents. Set an amount above $0 to allow them." A negative or non-numeric value is
`invalid_params` with a message naming the field; nothing is ever clamped.
| `owner_authenticated` | `true` | Required when either value loosens (raised, or turned off). |

The same rules as `spend.set_limit`: lowering applies at once, raising or turning a budget off
needs owner authentication (`owner_auth_required`), every change is audited first
(`mission.helper_caps`), a loosening whose audit write fails is refused with
`store_unavailable`, and a tightening still applies with `"audit": "store_unavailable"`.
Result: the new `HelperCaps`. Changes apply to agents started afterwards.

### `mission.snapshot`

| Param | Type | Meaning |
|---|---|---|
| `ended_limit` | integer | Ended runs per page, 1 to 200 (default 50). |
| `ended_cursor` | string | The previous page's `ended_cursor`; omit for the first page. |

Result: `MissionSnapshot` (§4.3). Every live run is in `live`, ordered `needs_you`, then
`working`, `paused`, `queued` (oldest first within each). Ended runs are newest first and
are never dropped: `ended_total` counts all of them and `ended_cursor` pages through them
(`null` on the last page).

<!-- example: mission.snapshot.result -->
```json
{
  "version": 12,
  "at_ms": 1793059329000,
  "live": [
    {
      "run_id": "run-0123456789abcdef0123456789abcdef",
      "task": "Compare M4 laptop prices",
      "state": "needs_you",
      "step": "Reading apple.com",
      "step_index": 4,
      "started_ms": 1793059209000,
      "ended_ms": null,
      "tokens": 18250,
      "cost_usd": 0.0213,
      "files_touched": 0,
      "approvals_waiting": 1,
      "workspace_id": "general",
      "background": false,
      "intent": "research",
      "group_id": null,
      "variant": null,
      "parent": null,
      "lead_session": "chat-session-7"
    }
  ],
  "ended": [
    {
      "run_id": "run-fedcba9876543210fedcba9876543210",
      "task": "Fix the flaky test",
      "state": "done",
      "step": "",
      "step_index": 9,
      "started_ms": 1793059209000,
      "ended_ms": 1793059324000,
      "tokens": 12000,
      "cost_usd": 0.0138,
      "files_touched": 2,
      "approvals_waiting": 0,
      "workspace_id": "general",
      "background": false,
      "intent": "code",
      "group_id": "bestof-00112233445566778899aabbccddeeff",
      "variant": "B · Thorough",
      "parent": null,
      "lead_session": null
    }
  ],
  "ended_total": 1,
  "ended_cursor": null,
  "totals": {
    "live": 1,
    "working": 0,
    "needs_you": 1,
    "queued": 0,
    "paused": 0,
    "ended": 1,
    "tokens": 30250,
    "cost_usd": 0.0351,
    "approvals_waiting": 1,
    "files_touched": 2
  },
  "spend": {
    "day": "2026-10-26",
    "spent_usd": 1.234567,
    "limit_usd": 5.0,
    "blocked": false,
    "estimated": false,
    "reset": false
  }
}
```

### `mission.helpers_continue`

`{ids: [run id, …]}` (1–24 agents of one lead) → `{stopped: n}`. The owner's **Continue without
the rest** on a lead's waiting `collect` (§10): its agents still going are stopped (reason "Stopped
by you: the lead went on without it") and marked `cut_short: "owner"`, then the `collect` returns
at once with the finished agents' answers. `not_found` when those agents' lead isn't waiting in a
`collect`; `invalid_params` for anything but run ids. Each stop is audited as
`mission.helper_stop {by: "owner", lead, run_id, reason: "continue_without"}`.

### `mission.helpers_stop`

`{ids: [run id, …], with_chat?: bool}` → `{stopped: n}`. The owner stops helpers from the chat: one
agent card's Stop, the collect step's **Stop All Helpers**, or the lead chat's Stop when the owner
picks **Stop All** in "Also stop its N helpers?" (`with_chat: true`). Only runs a lead started are
stopped (any other id is skipped; `not_found` when none is one); one already ended is skipped. The
run's reason is "Stopped by you" (or "Stopped by you with its chat"), and each stop is audited as
`mission.helper_stop {by: "owner", lead, run_id, reason: "owner_stop" | "chat_stopped"}`. Steer
and Pause on a helper are Session 1's `run.steer` / `run.pause` (runs-protocol).

### `mission.agent_messages`

`{ids: [run id, …]}` (agents of one lead) → `{messages: [{id, from, to, text, written_by: "agent",
at_ms}, …]}`: every message of that team, oldest first (at most the last 500), so the owner sees
them all. `from`/`to` are `"lead"`, a run id or `"team"`. The text is agent-written: the app shows
it as plain, escaped, capped text. `not_found` unless the ids are one lead's agents. The app fetches
it when `mission.agent_message` (§3) says a team has a new one.

### `layout.get`

`{"run_id"}` → `RunLayout` (§4.1). Opens the run's layout if its first event hasn't arrived.

### `layout.pin`

`{"run_id"}` → `RunLayout` with `pinned: true`. A pinned layout never changes by itself.
The workspace remembers it.

### `layout.unpin`

`{"run_id"}` → `RunLayout` with `pinned: false`. The layout follows the run's tools again.

### `layout.undo`

`{"run_id"}` → the previous `RunLayout`, pinned, `reason: "undone"`. `not_found` when there
is nothing to undo (`can_undo: false`).

### `layout.set`

`{"run_id", "intent"}` → `RunLayout` for that intent, pinned, `reason: "owner"`. The
workspace remembers it.

### `run.compare`

`{"a": run_id, "b": run_id}` → `RunComparison` (§4.6).

<!-- example: run.compare.result -->
```json
{
  "a": {
    "run_id": "run-0123456789abcdef0123456789abcdef",
    "task": "Fix the flaky test",
    "state": "done",
    "model": "gemini-3-flash",
    "tokens": 9000,
    "cost_usd": 0.012,
    "duration_ms": 30000,
    "files_touched": 1,
    "approvals": 0,
    "steps": 1,
    "answer": "Retry the request.\nAdd a 2 s timeout."
  },
  "b": {
    "run_id": "run-fedcba9876543210fedcba9876543210",
    "task": "Fix the flaky test",
    "state": "done",
    "model": "gemini-3-flash",
    "tokens": 14000,
    "cost_usd": 0.019,
    "duration_ms": 50000,
    "files_touched": 2,
    "approvals": 1,
    "steps": 2,
    "answer": "Retry the request.\nMock the clock."
  },
  "answer_diff": [
    {
      "op": "same",
      "text": "Retry the request."
    },
    {
      "op": "removed",
      "text": "Add a 2 s timeout."
    },
    {
      "op": "added",
      "text": "Mock the clock."
    }
  ],
  "answer_diff_truncated": false,
  "files_only_a": [],
  "files_only_b": [
    "src/clock.ts"
  ],
  "files_both": [
    "src/api.ts"
  ],
  "files_known": true
}
```

### `run.report`

`{"run_id", "format": "markdown"}` → `{"title", "filename", "markdown"}`. The app saves the
Markdown as is, or renders the same text to PDF (`RunReportPDF`). Untrusted run text (task,
steps, paths) is escaped; the answer keeps its Markdown with raw HTML neutralised. A run that
started agents (lead + workers, §10: runs whose `spec.parent` is this run) gets an **Agents**
section before the result: a table of each agent's task, state ("Stopped, cut short by its
budget" for one stopped at its budget) and cost, oldest first, then each agent's answer as quoted,
escaped text (at most 2,000 characters; a longer one says so).

**After a restart.** Reports and comparisons don't need the run in memory. A run's ids and
numbers go to the run index (`mission/runs.json`: run and session ids, state, times, tokens,
cost, files changed, approval counts, model, workspace, lead and task ids, `cut_short`,
`interrupted`; at most 2,000 runs, newest kept; **no text**) when it is first seen and again
when it ends, so a run still working when the backend stops is never lost:
- **at shutdown** every run still going is indexed `stopped`, `interrupted: true`;
- **at start**, an entry a previous life left working (the backend stopped abruptly) becomes the
  restored run's state if Session 7 brought it back, else `stopped`, `interrupted: true`; and
  every ended run the run manager holds that the index lacks is added (a run working when the app
  closed comes back stopped without ending again, and isn't restored on the launch after).
An interrupted run's report reads "Stopped when the agent restarted". For a run the run manager no longer holds, `run.report`
and `run.compare` rebuild it from the index, and its task, answer and steps (the tools it ran, in
order) from its own prompts in the encrypted conversation store (the session's last 200
messages and 200 progress events, its own request ids only; the answer at most 64,000
characters). The same read fills in a run whose facts were pushed out of the 64-run facts
window. A run in neither is `not_found`; one whose conversation isn't kept reports its numbers.

<!-- example: run.report.result -->
```json
{
  "title": "Fix the flaky test",
  "filename": "Run report - Fix the flaky test.md",
  "markdown": "# Fix the flaky test\n\n| | |\n|---|---|\n| State | Done |\n| Started | 2026-10-27 00:01 |\n| Duration | 30 s |\n| Model | gemini-3-flash |\n| Tokens | 9,000 |\n| Cost | ≈ $0.0120 |\n| Files changed | 1 |\n| Approvals | 0 (0 denied) |\n\n## Steps\n\n1. npm test\n\n## Files changed\n\n- src/api.ts\n\n## Result\n\nRetry the request.\nAdd a 2 s timeout.\n\n---\n\n_Exported from AI Agent on 2026-10-27 00:02._\n"
}
```

### `bestof.start`

| Param | Type | Meaning |
|---|---|---|
| `task` | string | The task, as for `run.start`. Required. |
| `n` | integer | 2 to 4 variants. Required. |
| `workspace_id` | string | As for `run.start` (default `"general"`). |
| `mode` | string | The mode the **winner** acts in: `direct` (default) or `teacher`. `plan` is refused: variants always plan. |
| `model` | string | The model for every variant without its own. |
| `models` | list | One model id or `null` per variant. |
| `approaches` | list | One of `direct`, `thorough`, `cautious`, `inventive` per variant (default in that order). |
| `deep_think`, `budget` | | As for `run.start`; each variant gets the full budget. |
| `edits` | bool | `true`: each variant makes real changes, only in its own copy of the workspace's folders (it runs in `mode`, held: §6). Default `false`: variants plan and propose. Refused with `read_only` in a Read Only workspace, `capability_missing` without the agent's environment. |

Starts `n` runs at once (§6). Refused with `spend_limit_reached` when today's cap is reached.
Result: `BestOfGroup` (§4.5).

<!-- example: bestof.start.params -->
```json
{"task": "Fix the flaky test", "n": 2, "approaches": ["direct", "thorough"]}
```

<!-- example: bestof.group -->
```json
{
  "group_id": "bestof-00112233445566778899aabbccddeeff",
  "task": "Fix the flaky test",
  "workspace_id": "general",
  "mode": "direct",
  "state": "comparing",
  "variants": [
    {
      "run_id": "run-0123456789abcdef0123456789abcdef",
      "letter": "A",
      "approach": "direct",
      "model": "gemini-3-flash",
      "label": "A · Direct"
    },
    {
      "run_id": "run-fedcba9876543210fedcba9876543210",
      "letter": "B",
      "approach": "thorough",
      "model": "gemini-3-flash",
      "label": "B · Thorough"
    }
  ],
  "chosen_run_id": null,
  "follow_up_run_id": null,
  "created_ms": 1793059269000,
  "edits": true,
  "landing": null,
  "clones_left": 0
}
```

### `bestof.get`

`{"group_id"}` → `BestOfGroup`.

### `bestof.list`

No params → `{"groups": [BestOfGroup]}` (oldest first, at most 50).

### `bestof.choose`

`{"group_id", "run_id"}` → `BestOfGroup` with `state: "chosen"`. The winner must be `done` or
`needs_you` (`busy` while it still works; `superseded` if it failed or was stopped, or another
variant was already chosen). Every other live variant is stopped first, then the winner lands
once (§6). Choosing the same winner again returns the same group.

For a group with `edits`, choosing **lands the winner's changes in the real folder**, so it
also needs `digest` (from `bestof.diff`: exactly what the owner reviewed; else
`invalid_params`) and `owner_authenticated: true` (Touch ID; else `owner_auth_required`).
Every variant is stopped, the winner too, so no copy can change; the winner's changes land
through the shell's lander (its rules, undo tokens, conflicts and `shell.landed` event sent to
the owner, under the winner's run id) only if the diff still has that digest (else
`version_conflict`, nothing lands, the group stays open). Then every copy is discarded (the
winner's too, its changes now in the real folder): `mission.bestof_discarded`
`{group_id, workspace_ids}` (ids only) tells the app to remove them, and the result's
`clones_left` counts any of the others' still there after 10 s. The result's
`landing` is `{landed, refused, conflicts, undo_tokens, summary}`. `bestof.cancel` on an edit
group discards every copy. The landing's receipt is this group record (its undo tokens) and
the `shell.landed` undo controls; it isn't written to the variant's task journal (no recorder
outlives its run). The lander verifies every reviewed path's end state as it lands: a file's
bytes are hashed while copied and must match the reviewed sha256, a delete or folder must have
been reviewed as one, an unlisted path is refused, and the clone it opens must be the reviewed
one; any difference puts back the whole landing ("nothing was applied", `version_conflict`).

### `bestof.cancel`

`{"group_id"}` → `BestOfGroup` with `state: "cancelled"`; every live variant is stopped.

### `bestof.compare`

`{"group_id"}` → `{"group_id", "comparisons": [RunComparison]}`: variant A against each other
variant.

### `bestof.diff`

`{"group_id", "run_id"}` → `{"changes": [{root, relative, kind, diff, note}], "digest",
"truncated"}`: what one variant of a group started with `edits: true` changed in its own
copy. `kind` is `added`, `changed`, `deleted` or `link` (links never land); `diff` is a unified
diff when both sides are UTF-8 text of at most 256 KB, else `note` says why there is none.
At most 500 changes are listed (`truncated`); `digest` covers every change and every changed
file's whole content. A group without edits is `invalid_params`.

### `bestof.estimate`

`{"n", "model"?}` → `{"low_usd", "typical_usd", "high_usd", "basis"}`, shown before a group
starts. `basis: "recent"`: n × the 25th percentile, median and highest cost of the owner's
last 20 done runs on that model, or on any model when none is named (at least 3, from the run
index); `"typical"`: a typical run
(60,000 tokens in, 4,000 out, priced by `pricing.call_cost`), half to three times. An
estimate only; the daily cap and each run's budget still apply.

### `bestof.report`

`{"group_id"}` → `{"title", "filename", "markdown"}`: the whole group as one report (the app's
Export Group Report). A summary (variants, which one was chosen, total cost), a table of every
variant's state, tokens, cost and duration, then each variant's answer under its label, the
chosen one marked "(chosen)". A variant whose run is no longer kept says so. The filename is
`Best-of-N report - <task>.md`; escaping is as in `run.report`.

## 3. Notifications

### 3.1 `run.layout`

Sent to every authenticated client whenever a run's layout changes. Lifecycle envelope,
domain `run`, action `layout`, envelope `id` = the run id (like runs-protocol §3). The payload
is a `RunLayout`; `layout_seq` is this run's own layout counter (starts at 1), separate from
the run's `seq`. Apply a layout only if its `layout_seq` is higher than the last one applied.

<!-- example: notification.run.layout -->
```json
{
  "jsonrpc": "2.0",
  "id": "run-0123456789abcdef0123456789abcdef",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "run",
    "action": "layout",
    "payload": {
      "run_id": "run-0123456789abcdef0123456789abcdef",
      "intent": "code",
      "panels": [
        {
          "id": "run-0123456789abcdef0123456789abcdef.timeline",
          "kind": "timeline",
          "role": "primary"
        },
        {
          "id": "run-0123456789abcdef0123456789abcdef.terminal",
          "kind": "terminal",
          "role": "side"
        },
        {
          "id": "run-0123456789abcdef0123456789abcdef.diff",
          "kind": "diff",
          "role": "side"
        }
      ],
      "reason": "classified",
      "pinned": false,
      "layout_seq": 2,
      "can_undo": true
    }
  }
}
```

### 3.2 `mission.changed`

Broadcast (domain `mission`, global `seq`) at most once every 500 ms after any run event or
spend change. Numbers only: the snapshot `version`, the totals and today's spend. Fetch
`mission.snapshot` for text; per-run live numbers keep arriving as runs-protocol `run.state`.

<!-- example: notification.mission.changed -->
```json
{
  "jsonrpc": "2.0",
  "id": "6f1c2b9e-0d4a-4a8e-9b51-3c2d7e8f9a10",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "mission",
    "action": "changed",
    "payload": {
      "version": 12,
      "totals": {
        "live": 1,
        "working": 0,
        "needs_you": 1,
        "queued": 0,
        "paused": 0,
        "ended": 1,
        "tokens": 30250,
        "cost_usd": 0.0351,
        "approvals_waiting": 1,
        "files_touched": 2
      },
      "spend": {
        "spent_usd": 1.234567,
        "limit_usd": 5.0,
        "blocked": false
      }
    },
    "seq": 41
  }
}
```

### 3.3 `mission.agent_message`

A lifecycle event (domain `mission`) when an agent of a team sends a message: `{lead: "chat" |
"run", message_id, from, to}` — `from`/`to` are `"lead"`, a run id or `"team"`. Ids and enums only:
the app reads the text with `mission.agent_messages` (§2), for a team whose agents it shows.

## 4. Objects

### 4.1 `RunLayout` and `PanelSpec`

| Field | Type | Meaning |
|---|---|---|
| `run_id` | string | The run. |
| `intent` | string | `code`, `research`, `document`, `data`, `computer` or `chat`. |
| `panels` | list | `PanelSpec`s in display order; exactly one is `primary`. |
| `reason` | string | `classified`, `hint`, `remembered`, `pinned`, `owner`, `undone` or `default`. |
| `pinned` | bool | The layout won't change by itself. |
| `layout_seq` | integer | 1, 2, 3… per run. |
| `can_undo` | bool | `layout.undo` has somewhere to go back to. |

`PanelSpec` is `{"id", "kind", "role"}`. `id` is `"<run_id>.<kind>"`: the same for that run
and kind in every layout, so the app keys matched-geometry transitions on it. `kind` is one
of `timeline`, `terminal`, `diff`, `sources`, `document`, `notes`, `table`, `chart`,
`checklist`, `screen`; `role` is `primary` or `side`.

### 4.2 `MissionRow`

`run_id`, `task`, `state` (runs-protocol states), `step`, `step_index`, `started_ms`,
`ended_ms`, `tokens`, `cost_usd`, `files_touched`, `approvals_waiting`, `workspace_id`,
`background`, `intent` (or null), `group_id` and `variant` (`"B · Thorough"`) for best-of-N
variants (else null), and for agents (lead + workers, §10) `parent`, the run that started it, or
`lead_session`, the chat session that did (else null). The app groups agents under their lead.

### 4.3 `MissionSnapshot` and `MissionTotals`

`version`, `at_ms`, `live`, `ended`, `ended_total`, `ended_cursor`, `totals`, `spend`.
`totals` is `live`, `working`, `needs_you`, `queued`, `paused`, `ended`, `tokens`,
`cost_usd`, `approvals_waiting`, `files_touched`, over every run the backend knows.

### 4.4 `SpendStatus`

| Field | Type | Meaning |
|---|---|---|
| `day` | string | The local calendar day (`YYYY-MM-DD`). The total restarts each day. |
| `spent_usd` | number | Today's model spend. |
| `limit_usd` | number or null | The daily limit; `null` = no limit (the default). |
| `blocked` | bool | `spent_usd >= limit_usd`. |
| `estimated` | bool | A call had unknown counts or an unknown model (priced at the highest rates). |
| `reset` | bool | The stored total was unreadable and restarted at 0 today. |

### 4.5 `BestOfGroup` and `BestOfVariant`

`group_id` (`bestof-` + 32 hex), `task`, `workspace_id`, `mode` (the winner's), `state`
(`running` while a variant still works, `comparing` once each variant ended or waits on you,
`chosen`, `cancelled`), `variants`, `chosen_run_id`, `follow_up_run_id` (the run the winner
continues in, when it finished; §6), `created_ms`. A variant is `run_id`, `letter`,
`approach`, `model`, `label`.

### 4.6 `RunComparison`

`a` and `b` (`run_id`, `task`, `state`, `model`, `tokens`, `cost_usd`, `duration_ms`,
`files_touched`, `approvals`, `steps`, `answer`), `answer_diff` (lines with `op` `same`,
`removed` (only in a) or `added` (only in b)), `answer_diff_truncated` (each answer is cut to
2,000 lines and the diff to 600), and the changed files (`files_only_a`, `files_only_b`,
`files_both`) when `files_known` (both runs' paths came from their task journal).

### 4.7 `HelperCaps`

| Field | Type | Meaning |
|---|---|---|
| `per_helper_usd` | number or null | The most each agent a chat starts may spend (default 0.50). |
| `per_request_usd` | number or null | The most all the agents of one chat request may spend together (default 2.00). |

Stored in `mission/helper_caps.json` (always blocked for the `files` tool); an unreadable
file is moved aside and the defaults apply.

## 5. Spend and the cap

- Every model call anywhere in the backend (chat prompts, runs, computer use, the layout hint)
  reports its token counts; the ledger prices each call (thinking tokens at the output rate,
  long-context rates above 200,000 prompt tokens) and adds it to today's total. The ledger
  lives in the backend's state folder (`mission/spend.json`, private, always blocked for the
  `files` tool).
- **At the cap**: new prompts, runs and best-of-N starts are refused with
  `spend_limit_reached` (`data.spent_usd`, `data.limit_usd`; redesign-protocol §2). A working
  run asks the run manager's spend gate before every model call; when it says no, the run
  moves to `needs_you` with reason "Daily limit reached" and a Continue / Stop question.
  Continue re-checks, so it resumes only after the owner raises the limit. As a backstop, the
  model client refuses any call over the cap before it starts.
- No limit is set until the owner sets one.

## 6. Best-of-N

1. `bestof.start` starts `n` ordinary runs. Each runs in **Plan mode**, so it is write-free:
   only read-only commands run, and file changes are proposed as a plan, never applied. Each
   task carries a labelled approach note, e.g. `[Best-of-3 variant B · Thorough] Be thorough:
   …`.
2. The owner compares the variants (`bestof.compare`, `run.compare`, the variants' own
   timelines) and picks one with `bestof.choose`.
3. Every other live variant is stopped (their pending cards are denied), then the winner
   **lands** once:
   - waiting on you (its plan card): approving that card applies the plan as usual;
   - finished: a follow-up run (`follow_up_run_id`) in the group's `mode` carries out the
     winner's approach. Every change it makes asks first, as usual.
4. With the agent VM's clone-and-land, variants will work in their own clones and the lander
   will land the winner's clone. Only the lander changes.

## 7. Layouts

The fixed table (`LAYOUT_PANELS`). The first panel is the primary one, except where marked.

| Intent | Panels |
|---|---|
| `chat` | `timeline (primary)` |
| `code` | `timeline (primary)`, `terminal`, `diff` |
| `research` | `timeline (primary)`, `sources`, `notes` |
| `document` | `document (primary)`, `timeline` |
| `data` | `table (primary)`, `chart`, `timeline` |
| `computer` | `screen (primary)`, `checklist`, `timeline` |

A run's first layout is the workspace's remembered one, else the task rules', else `chat`
(a cheap model hint may then replace that first layout once, if nothing else changed it).
Each tool call votes for an intent; a new intent takes over only after **two consecutive**
votes agree, so one stray call never flips the panels. Pinned layouts never move. When a run
ends, its final layout is remembered for its workspace (at most 500 workspaces).

## 8. Privacy

- Notifications carry ids, enums and numbers only: `run.layout` holds ids and enums,
  `mission.changed` numbers only. Task text, steps, answers and paths travel only in RPC
  results.
- The run index (`mission/runs.json`) holds ids, enums and numbers only; a run's text stays in
  the encrypted conversation store.
- Audit records hold ids, enums, amounts and `sha256:` digests, never task or answer text:
  `mission.spend_limit {from, to, loosening, owner_authenticated, …}`,
  `mission.bestof_land {group_id, run_id, landed, refused, conflicts, clones_left}`,
  `mission.helper_caps {from, to, loosening, owner_authenticated, …}`,
  `mission.bestof_start {group_id, n, task_digest}`, `mission.bestof_choose {group_id, run_id}`.
- The layout hint sends at most the first 2,000 characters of the task to the cheapest model;
  its reply can only name one of the six intents.

## 9. Errors and rate limits

| Reason | When |
|---|---|
| `invalid_params` | A param is missing, has the wrong type or breaks a limit above. |
| `not_found` | No such run or group, or nothing to undo. |
| `owner_auth_required` / `owner_auth_invalid` | Loosening the cap or an agent budget without valid owner authentication. |
| `store_unavailable` | The spend or agent-budget store, or the audit log, couldn't be written (see `spend.set_limit`). |
| `busy` | `bestof.choose` on a variant that is still working. |
| `superseded` | `bestof.choose` on a failed or stopped variant, after another winner, or after cancel. |
| `spend_limit_reached` | Today's cap is reached. |
| `cap` | `bestof.start` would pass the run manager's live-run limit (50). |

Every method shares the ordinary 30-per-10-s RPC bucket.

## 10. Lead + workers (model tools)

The chat agent, or any run, can split a task across child agents, then answer with their
merged results. These are **model tools**, not UI methods: `schemas/delegate.json` (T1) and
`schemas/collect.json` (T0), with a routing entry in `agent_host/system_prompt.py`. Code:
`agent_host/core/orchestration/delegation.py`, dispatched by the orchestrator's
`_run_delegation_tool`.

| Tool | Arguments | Returns to the model |
|---|---|---|
| `delegate` | `task` (1–20,000 chars), `budget` (optional caps) | `{ok, run_id, task, state: "queued", cap_usd, note}` at once, or `{ok: false, error}` |
| `collect` | `ids` (1–24 run ids from `delegate`), `timeout_s` (1–1,800, default 600) | `{ok, results: [{run_id, task, state, answer, answer_truncated, reason, error, cut_short?}], pending, note?}` |

- **Children are ordinary runs** on the Run Board. A chat lead's children carry
  `spec.lead_session` (that chat's session id); a run lead's children carry `spec.parent`
  (runs-protocol §4.1). Children get the lead's mode, model, thinking and workspace, and no more
  access: a chat lead's agents run bound to the workspace its prompt names (`workspace_id`, e.g. a
  project), so that workspace's access mode applies to them; a chat prompt bound to no workspace
  can't start agents (an agent is always bound, so it could otherwise borrow a looser mode). Their approval cards go to the lead's app connection, so they show in the chat as
  well as on the board.
- **Guards:**
  - Depth 1: a delegated run can't delegate.
  - At most 6 children of one lead work at once, and 24 in all.
  - Neither tool exists in Plan mode (so Best-of-N variants can't delegate).
  - The daily spend cap refuses `delegate`.
  - A child's caps never exceed what a run lead has left. A requested `budget` can only tighten them, and a used-up lead can't delegate.
  - **Agent budgets** (a chat lead's agents; `spend.helper_caps`, on by default): each agent's cost cap is the
    smallest of its requested `budget.max_cost_usd`, `per_helper_usd` ($0.50) and what is left of
    `per_request_usd` ($2.00) for that chat request, counted by what earlier agents of the request were
    granted. When nothing is left, `delegate` is refused ("…already have its whole $2.00 budget…").
    `cap_usd` is the cap given (`null` when both budgets are off; the daily cap still applies).
  - **At its budget** (any agent): the run manager asks "Budget reached" (runs-protocol); the
    delegation service answers Stop at once, so the agent ends `stopped` with reason "Stopped at
    the budget". `collect` returns its partial answer with `cut_short: "budget"` and a `note`
    telling the lead to say the answer is partial. If the owner answered that question first, the
    answer stands and the agent isn't marked. The daily-limit question is always the owner's.
  - `collect` reads only the caller's own children.
  - `delegate` needs no permission card: starting an agent changes nothing, and each agent asks before its own changes. Every start is audited as `mission.delegate {lead, lead_run_id, run_id, task_digest}`.
- **`collect`** waits (exempt from the prompt timeout; the owner's Stop or ⌘. ends it) until
  every child ends or `timeout_s` passes. A child still `working` or `needs_you` (an approval card
  is waiting) is reported as such. Answers are capped at 8,000 characters each and 32,000 in all.
  A child's answer is agent-written text: the lead treats it like any tool output.
- **`agent_status`** `{ids?}` reads the caller's own children without waiting: each one's `state`,
  `step`, `steps` taken, `tokens`, `cost_usd`, `cap_usd`, `approvals_waiting` and `elapsed_s`.
- **`stop_agent`** `{id, reason}` stops one of the caller's own children (any other id is refused, the
  same scoping as `collect`). The run's reason is the fixed "Stopped by its lead agent"; the lead's
  own reason (1–300 characters, model text) never reaches the app or the run: the step reads
  "Stopped an agent", and the stop is audited as `mission.helper_stop {by: "lead", lead, run_id,
  reason_digest, reason_chars}`. A child already ended isn't stopped again.
- `agent_status` and `stop_agent` need no permission card (they reach only the caller's own agents); their names never collide with an IPC method such as `cancel`.
- **The owner** stops helpers from the chat with `mission.helpers_stop` (audited; reason "Stopped by
  you"), steers or pauses them with `run.steer` / `run.pause`, and can end a waiting `collect` early
  with `mission.helpers_continue`. `collect`'s `cut_short` is `"budget"` or `"owner"`; its card adds
  "N stopped when you went on without them".
- **Messages within a team** (a lead and the agents it started; nothing else is reachable):
  - `send_message {to, text}`: `to` is `"lead"`, a teammate's run id or `"team"` (everyone else);
    `text` 1–2,000 characters. A send to anyone outside the team, or to itself, is refused.
  - Delivery: at the recipient's next step boundary it gets one fixed host line, "[Agent mail] N new
    messages from other agents on this task. Call read_messages…" (never the text, never the
    owner's "[Owner steering]" prefix), once per new arrival. The text comes only as
    `read_messages {}` / `wait_for_message {timeout_s ≤ 120}` output: `{messages: [{from, to,
    text, written_by: "agent", at_ms}], note}`, fenced as agent-written. A message can't approve a
    card, grant access or change a budget: the mail service touches none of them.
  - Limits, each refused with a plain reason the model reads: 8 messages per sender per minute, 40
    per sender per task, 20 between any two agents, 100 unread per recipient.
  - Every send is audited as `mission.agent_message {team: chat|run, from: lead|agent, to:
    lead|agent|team, chars, text_digest}` and announced to the app as the lifecycle event
    `mission.agent_message {lead, message_id, from, to}` (ids and enums only); the owner reads the
    text with `mission.agent_messages`. Messages are kept in memory only.
  - The team's lasting notes page is the workspace `blackboard` (Session 1).
  - The steps read "Messaged the team" / "Messaged its lead" / "Messaged an agent" and "Read N
    messages from other agents" (a read step never shows the text).
- **In the chat:**
  - Each call is a tool step (`tool_call` messages, name `delegate`/`collect`).
  - **Every** `tool_call` message (any tool) carries `tool.call_id`, an id the backend gives each invocation (16 hex characters) and repeats on each of its updates (executing, success, failed). The app matches a call's updates on it first, so a completion whose arguments gain keys, or two identical calls in parallel, stay one step each. An owner-approval card (`approval_id`) is not a call and carries none. Without `call_id` (an older backend) the app falls back to name and arguments, ignoring the host's own keys below.
  - `delegate`'s success card reads "Started agent: <task>", and its arguments also carry the child's `run_id`, which the app uses for the child's live state and to link to the Run Board, and `cap_usd`, the agent's budget, which the step shows.
  - `collect`'s card reads "Collected N agents" (plus "1 cut short by its budget" / "N cut short by their budgets", and how many are still working or waiting); its arguments also carry `cut_short`, the ids of the agents stopped at their budget. While it waits the step shows where its agents are ("1 working, 2 done"); it doesn't repeat their cards (each delegate step shows its own, and a stopped agent's card says why).
