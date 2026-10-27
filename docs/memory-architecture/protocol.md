# Memory architecture protocol (backend ↔ Mac app)

Session 7. JSON-RPC 2.0 over the existing WebSocket. Every method here is UI-only
([redesign-protocol.md](../redesign-protocol.md) §6): no schema, no model tool, no device route.
Replies are `result` messages whose `result.content` is a JSON string. Errors carry
`data.reason` (`invalid_params`, `not_found`, `store_unavailable`).

## 1. `context.manifest`

What one prompt's context held for the model, and why (spec §8). Counts, labels and digests
only: the context text itself is never stored in the manifest.

| Param | Type | Meaning |
|---|---|---|
| `request_id` | string | The prompt's request id (1–160 characters). |

Reply:

```json
{"request_id": "…", "manifest": {
  "policy_version": "ctx-1", "token_estimate": 18234, "token_uncertainty": 4558,
  "coverage": "complete", "items": 31, "verbatim_items": 4,
  "by_reason": {"mandatory_instruction": 2, "active_dependency": 1, "optional": 28},
  "omitted": [{"label": "session_summary", "why": "duplicate_of_recent_turns"}],
  "evidence_gaps": [], "cache_prefix_id": "sha256:…", "scope": "general"}}
```

- `coverage` is `partial` when direct evidence didn't fit or a source was unavailable
  (`evidence_gaps` says which), never because optional context was left out.
- The newest 500 manifests are kept, in the always-blocked memory root (`arch.db`, encrypted).

## 2. `arch.flags` and `arch.flags_set`

The independent optimization switches (spec §25). Reply to both: `{"flags": [{"name", "label",
"why", "enabled", "default", "set", "available", "forced_off", "stopped_reason"}]}`.
`available: false` means the optimization isn't built yet: it is off, `why` says so, and
`arch.flags_set` refuses to turn it on (`invalid_params`).

`arch.flags_set {name, enabled}` stores the choice (encrypted, in `arch.db`). Turning an
optimization on or off never changes a permission, so it needs no owner authentication.
`forced_off` means the launch environment turned it off (`AI_AGENT_ARCH_DISABLE`);
`stopped_reason` means it failed in this session and fell back to plain work with the same model
and effort. Names: `structured_context`, `provider_caching`, `adaptive_compaction`,
`semantic_reuse`, `procedures`, `incremental_recompute`, `prefix_scheduling`,
`artifact_capture`, `durable_runs`.

## 3. `context.compact` (Compact Now) and the `context.compacted` event

Owner's ruling: compaction is automatic, and the owner can force it. Nothing is deleted either way.

| Param | Type | Meaning |
|---|---|---|
| `request_id` / `run_id` | string | A running task: at its next step it stores its finished tool results (`RECOVERY` trigger, so the economics gate is skipped) and keeps going. A `run_id` is resolved to the run's current prompt request id, so the press belongs to that prompt only (a later `run.resume` never inherits it). |
| `session_id` | string | An idle chat: from its next message the window starts fresh (`window-floor:<session>` in `arch.db`). Earlier messages stay in the chat and are still recalled when they matter. |

Reply: `{"scheduled": true, "where": "running" | "chat", "note": "<plain words for a toast>"}`.
Refusals (all from the stable D-24 set): `store_unavailable` (no archive store), `not_found`
("That chat has nothing to compact yet."), `not_in_flight` ("That task isn't running right now."),
`capability_missing` ("Compaction is turned off right now.": the `adaptive_compaction` flag is off
or forced off), `invalid_params` (neither target given).

When the owner asked and nothing was stored, the backend sends `action: "compact_skipped"` with a
reason code only: `{"reason": "nothing_finished" | "kept_original" | "temporary_chat" |
"turned_off", "forced": true}`. A race or a pending tool call re-arms the request for the next step
instead (no event). An automatic compaction that keeps everything stays quiet.

When a prompt or run compacts (automatically or because the owner asked), the backend sends a
request-scoped lifecycle event, `domain: "context"`, `action: "compacted"`, with counts and ids only:

```json
{"archived": 3, "ids": ["ev-…", "ev-…", "ev-…"], "tokens_before": 41250, "tokens_after": 12880,
 "forced": false, "readable": true}
```

`ids` holds at most 20. The model reads any of them back with `artifact action=read_archived`
(scope-checked, from the encrypted evidence store). A run also gets a plain status line on its
board card: "Stored N finished result(s) to keep this task light; the agent can read them back."

The Mac app (`ui/AIAgentUI/Memory/ContextCompaction.swift`):
- `SystemEventRouter` hands `context` events to `ContextEvents` synchronously. The live chat run
  gets a timeline event node ("Stored 3 finished results to keep this task light. The agent can
  read them back."; "Compacted as you asked: …" when forced). Nothing archived means no marker.
  `compact_skipped` shows the app's own words for the reason code (an unknown code shows nothing),
  e.g. "Nothing to compact yet: this task has no finished results to store." A run's card gets
  the same words as a status line.
- Compact Now is `/compact` in the composer and a pinned **Compact Now** row in the palette. Both
  appear only when the backend lists `context.compact`. A running prompt is compacted by its
  request id, an idle chat by its session id. The toast shows the backend's note or refusal.

## 4. `knowledge.*`: the memory inspector (M10, spec §20.2, §21.1)

UI-only, answered only for the Mac app's own connection (`owner_auth_required` otherwise).
`scope` is `general` (default) or `project:<id>`; a project reads itself plus general. Memory is
private per project (Session 4): every record says whose it is (`project`), a change must name
the record's own scope (another project's scope answers `not_found`), and a project's records reach
only that project's prompts. The chat's signed project binding decides, never a caller's argument.

A record on the wire:

```json
{"id": "mem:…" | "k-…", "kind": "owner_preference" | "project_fact" | "project_decision" |
 "inferred_note" | "source_claim" | "task_choice" | …, "scope": "general",
 "trust": "owner_stated" | "owner_approved" | "assistant_inferred" | "migrated_unverified" | …,
 "owner_stated": true, "state": "active" | "superseded" | "forgotten" | "revoked",
 "text": "…(at most 4,000 characters)", "text_available": true,
 "source": {"origin": "owner" | "migration" | …, "session_id": "…", "session_title": "…",
            "message_id": "…"},
 "created_ms": 0, "updated_ms": 0, "superseded_by": "", "undo_until_ms": 0,
 "project": {"id": "" | "<project id>", "name": "" | "<project name>"}}
```

`mem:<id>` records govern the existing long-term memories (their text is read from that store, never
copied); `k-…` records were stated or approved here.

| Method | Params | Reply |
|---|---|---|
| `knowledge.list` | `scope?` (or `"all"`: general and every project, each record once), `include_inactive?` | `{scope, records, projects: [{id, name}]}`. First purges what was forgotten more than 30 s ago (for a `mem:` record, the memory itself is deleted). |
| `knowledge.history` | `id`, `scope?` | `{versions}`, newest first |
| `knowledge.forget` | `id`, `scope?` | `{record, undo_until_ms}`. Leaves recall and the prompt at once. |
| `knowledge.undo_forget` | `id`, `scope?` | `{record}`; `expired` once the 30 s window has passed |
| `knowledge.correct` | `id`, `text`, `scope?` | `{record, superseded}`: a new owner-stated version |
| `knowledge.make_preference` | `id`, `scope?` | `{record, superseded}`: the owner approves an inferred note as a preference |
| `knowledge.remember` | `text`, `kind: preference \| fact`, `scope?` | `{record}`, owner-stated |

Refusals: `invalid_params`, `not_found`, `expired`.

What reaches the model, in memory-on chats only:
- every active owner preference in the readable scope (at most 30) appears under
  `[OWNER_PREFERENCES]` near the stable start of the prompt, mandatory, labelled as guidance that
  never grants access or approves anything;
- owner-stated facts and decisions appear under `[OWNER_FACTS]` when relevant to the request
  (retrieval, 1,000-token budget).

Section-marker shapes inside that text are escaped anywhere in the line.

## 5. `arch.run_usage`: a run's usage in its inspector (spec §21.2)

UI-only, answered only for the Mac app's own connection (`owner_auth_required` otherwise).
Offered only when the per-call usage journal is running.

Request: `{"run_id": "run-<32 hex>"}` (a run id, not a prompt id; every start of the run's
prompt, `<run id>.<n>`, counts toward it). Anything else is `invalid_params`.

The backend writes the journal's pending entries first, so the reply includes the last
second's calls. Reply (counts, model names and amounts only; amounts are exact decimal
strings in US dollars, never floats):

```json
{"run_id": "run-…", "calls": 14,
 "measured_usd": "0.0412", "estimated_usd": "0.0031",
 "possibly_charged_calls": 1, "unpriced_calls": 1,
 "models": [{"model": "gemini-3.6-flash", "calls": 12, "usd": "0.0398"}]}
```

- `measured_usd`: calls the provider reported usage for, priced by the one catalog.
- `estimated_usd`: calls priced from an estimate (for example input counted from the request).
- `unpriced_calls`: calls whose cost isn't known; they are not in either amount, never $0.
- `possibly_charged_calls`: calls that ended without a usage report (failed, cancelled, lost)
  and may still have been billed.
- `models`: at most 8, the most expensive first.

A run with no calls yet answers zeros. The app shows the section only once a reply arrives, so
an older backend without the method simply has no Usage section (the cost chip still shows).
