# Runs protocol (backend ↔ Mac app)

The wire contract for **agent runs**: many agent tasks working at once, each with its own
conversation, shell session, task journal entry and budget. The owner starts runs, watches
them on the Run board, steers one at a time, pins rules, rewinds to a checkpoint and stops
them. Transport is the existing JSON-RPC 2.0 over WebSocket (`agent_host/ipc`).

Code: contracts `agent_host/contracts/types/runs.py` (types, `to_wire`, parsers) and
`agent_host/contracts/ports/runs.py` (`RunManagerPort`); engine `agent_host/core/runs/`;
IPC handlers `agent_host/core/use_cases/manage_runs.py`. Fixtures: `tests/fixtures/runs/`.
Tests keep this file, the fixtures and the code in sync (`tests/unit/test_runs_protocol.py`).

The LLM is an untrusted principal. Runs change none of the security invariants in
`CLAUDE.md`: every tool call in a run goes through the same validation, approval cards,
sandbox and audit as a chat prompt. A run never gets broader access than a chat prompt.

## 1. Runs

A run is started with `run.start` and gets a backend-minted id: `run-` followed by 32
lowercase hex digits. Its state moves like this:

```
queued ──▶ working ◀──▶ needs_you          (approval card, or a question like "Budget reached")
   │          │  ▲
   │          ▼  │
   │        paused                          (reserved; not entered in Session 1)
   ▼          ▼
stopped    done | failed | stopped          (terminal)
```

- `queued`: admitted, waiting for a free run slot. The slot count comes from the
  backend's concurrency governor.
- Runs in the same workspace never share a shell session: each run has its own chat
  session (`run-…` session id), and the app keeps one shell session per chat session.
- Writes from different runs still serialize through the tool scheduler's path claims.
- **Prompt ids.** A run's work is a prompt, and each prompt a run starts has its own
  request id: the run id for the first, then `<run id>.<n>` (`.2`, `.3`, …) each time a
  rewind of an ended run or a `run.resume` starts it again. (The conversation store keys
  its progress by request id and refuses an id reused with new content.) The raw messages
  the app acts on for a run (approval cards, shell / computer / screen / device events)
  carry the prompt id, and `tool.confirm{request_id}` answers a card with it. Every `run.*`
  method and notification uses the run id.

## 2. Requests (app → backend)

Ordinary JSON-RPC requests. A reply is a `result` message whose `result.content` is a JSON
**string** holding the object shown (the same convention as `notes.list`). Errors are
`error` messages; see §6.

### 2.1 `run.start`

Params are a `RunSpec` (§4.1). Only `task` is required. Reply: `{"run": RunSnapshot}`.

### 2.2 `run.stop`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run. |

Stops the run through the existing Stop path (the current shell command gets Ctrl-C,
computer use stops, pending approval cards are denied). Idempotent: stopping an ended run
returns its snapshot. Reply: `{"run": RunSnapshot}`.

### 2.3 `run.list`

No params. Reply: `{"runs": [RunSnapshot, …]}` in start order, oldest first. Ended runs
stay listed until evicted (the newest 50 ended runs are kept).

### 2.4 `run.subscribe` / `run.unsubscribe`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `from_seq` | integer, optional | Replay events with `seq` greater than this (default 0 = all kept events). |

Reply: `{"run": RunSnapshot}`. Then the backend sends this connection every kept event of
the run after `from_seq`, in order, followed by live ones, as the notifications in §3.
A subscription ends after the run's `finished` event, on `run.unsubscribe{id}` (reply `{}`)
or when the connection closes. Each run keeps its newest 5,000 events; text and thought
deltas are what get evicted first in practice, so replay after a long run may start with a
gap (`seq` then jumps; the snapshot is always complete).

### 2.5 `run.steer`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run the note is aimed at. |
| `text` | string | The owner's note, 1–4,000 characters. |
| `how` | string | `next_step`, `queue` or `interrupt` (§5). |

Reply: `{"steer_id": "steer-…"}`. Delivery is reported by `run.steer.status` (§3.3).

### 2.6 `run.pin` / `run.unpin`

`run.pin{id, rule}` adds a standing rule (1–500 characters, at most 20 per run). Reply:
`{"rule_id": "rule-…"}`. `run.unpin{id, rule_id}` removes it. Reply: `{}`.

### 2.7 `run.rewind`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `checkpoint` | string | A `checkpoint` id from the snapshot or a `checkpoint` event. |

Undoes the file changes the run made after the checkpoint, newest first by when each
landed, cuts the conversation back to that point and resumes the run from there. Reply:
`{"run": RunSnapshot, "undone": <int>}`. Rewinding an ended run starts it again (`queued`,
same id): subscribe again to follow it.

- **Direct changes** (`files` create_folder / rename / copy) go back through their
  `undo_token`.
- **Approved plans** go back op by op through the files engine's owner-side undo: Phase 2's
  `FileUndoPort`, a strict subset of docs/backend-plan/03 §6.3.2 (`adapters/tools/files/
  plan_undo.py`). Each op is captured right after it ran (how to reverse it, plus a
  fingerprint: kind, dev, ino, size, mtime and a SHA-256 under a per-call hash budget) and
  re-checked at undo time in a fixed order: still undoable and within 24 h; the item where
  the op left it, inside the folders the agent may change and not blocked; exactly as the
  op left it; its old place inside those folders, its folder there, nothing in its place.
  A move goes back through the engine's one move primitive (staged, fd-relative, never
  replacing anything, the item's identity checked right before the rename), a trashed item
  comes back out of the Trash the same way, and a copy goes to the Trash. Nothing is ever
  hard-deleted, and a protected place (Ruling 81a) is never undone without its own card.
  The model never sees any of this: undoing an approved plan is an owner action.
- **VM landings** (an edit run's changes landed from its workspace clone, agent environment
  Phase B) go back through Session 5's `LandingUndo`: `tokens_for(prompt ids, since_ms)` finds
  the run's landing records (every attempt's prompt id, at or after the checkpoint) and
  `reverse(token)` judges every step of a record first, all or nothing, then acts
  fd-relative from its granted folder (the landed item to the Trash, the kept original back).
  A landing is refused, and kept, when its folder is no longer granted, is Read Only now,
  blocked or protected, or the item changed since (`shell/landing_rewind.py` maps the
  reason). Landings and the files engine's changes are one newest-first sequence, so a file
  a landing made and a plan then moved comes back in the right order.
- What can't be undone is left as it is, missing from `undone` and named in an `error`
  event ("Can't undo notes.txt: it changed since."). Shell commands are reported the same
  way (a VM edit run's landed files go back; the command's other effects don't). The plan ledger is in memory for now: after a backend restart, a plan from before it
  reports "the agent restarted since this change", never nothing.

### 2.8 `run.budget`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `budget` | object | A `RunBudget` (§4.2) that replaces the run's caps. |

A run waiting on "Budget reached" resumes when the new caps are above what it used.
Reply: `{"run": RunSnapshot}`.

### 2.9 `run.answer`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `question_id` | string | From the `question` event. |
| `choice` | string | One of the event's `choices`. |

Answers the run's own question. Today the only question is "Budget reached" with choices
`Continue` (each cap that was reached is raised by its original amount) and `Stop`.
Approval cards are **not** answered here: they keep using `tool.confirm`. Reply: `{}`.

### 2.10 `run.resume`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | A `stopped` or `failed` run. |

The run goes on from where it ended with its **whole** conversation: nothing is undone
(`run.rewind` is for going back). A model turn left without its answer when it stopped is
asked again, and the model is told `[Owner steering] Go on from where you stopped.` before
its next call. The run is `queued` again under the same id (subscribe again to follow it);
its prompt gets the next prompt id (§1). A run that is still going or finished `done` is
refused with `invalid_params`. Reply: `{"run": RunSnapshot}`.

### 2.11 `prompt.steer` (the owner's chat)

The owner's ordinary chat prompt is steered the same way as a run, at its step boundaries.

| Param | Type | Meaning |
|---|---|---|
| `request_id` | string | The running chat prompt's request id. |
| `text` | string | 1–4,000 characters. |
| `how` | string | `next_step` (default), `queue` or `interrupt` (§5). |

Only the connection that sent the prompt may steer it (`not_owner` otherwise); a prompt
that has finished is `not_in_flight`. A note is the owner's own words, framed as
`[Owner steering] …`: it never answers an approval card, and every later tool call meets
every gate as before. Audited as `prompt.steer` with the request id, `how` and a SHA-256
of the text. Reply: `{"steer_id": "steer-…"}`. Statuses arrive as `steer.status` (§3.4).

### 2.12 `run.pause` and `run.continue`

| Param | Type | Meaning |
|---|---|---|
| `id` | string | A run that hasn't ended. |

`run.pause` is "pause after this step": the run finishes the step it is on, then waits at
its next step boundary, right before the next model call. Until then its state stays
`working` with reason `Pauses after this step`; once it waits, its state is `paused` with
reason `Paused after step N` (`Paused before the first step` if it hadn't started). Asking
again changes nothing. `run.continue` lets a paused run go on (state `working`, or
`needs_you` if a card waits); sent before the boundary, it cancels the pause. `run.stop`
stops a paused run like any other. Time spent paused doesn't count against `max_seconds`.
Each emits a `status` event (`Pauses after this step`, `Paused after step N`, `Continued`)
and is audited as `run.pause` / `run.continue` with the run id. `run.continue` on a run
that isn't paused or asked to pause is `invalid_params`; either on an ended run is
`not_in_flight`. Reply: `{"run": RunSnapshot}`.

### 2.13 `prompt.pause` and `prompt.continue` (the owner's chat)

| Param | Type | Meaning |
|---|---|---|
| `request_id` | string | The running chat prompt's request id. |

The same pause for the owner's ordinary chat prompt, at the same step boundary. Only the
connection that sent the prompt may pause or continue it (`not_owner`); a finished prompt is
`not_in_flight`; `prompt.continue` on a prompt that isn't paused or asked to pause is
`invalid_params`. Stop (`cancel`) ends a paused prompt. Paused time doesn't count against the
prompt timeout. Audited as `prompt.pause` / `prompt.continue` with the request id. Reply:
`{"state": "requested" | "paused" | "running"}`; the states also arrive as `steer.pause`
(§3.5).

## 3. Notifications (backend → app)

Every backend→app message uses the system lifecycle-event envelope (Ruling 45), domain
`run`. The envelope `id` is the run id.

```json
{
  "jsonrpc": "2.0",
  "id": "run-0123456789abcdef0123456789abcdef",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "run",
    "action": "state" | "event" | "steer_status",
    "payload": { ... }
  }
}
```

| Notification | `action` | `payload` |
|---|---|---|
| `run.state` | `state` | `{"seq", "run": RunSnapshot}` |
| `run.event` | `event` | a `RunEvent` (§4.5) |
| `run.steer.status` | `steer_status` | `{"id", "seq", "steer_id", "status", "step"}` |

Lifecycle actions can't contain a dot, so `run.steer.status` travels as `steer_status`.
All three share the run's one `seq` counter: an app that applies them in `seq` order sees
the same history the backend has. Events of kind `state` and `steer_status` (§4.6) are sent
only as `run.state` and `run.steer.status`.

### 3.1 `run.state`

Sent when the snapshot changes in a way the board shows: state, step, usage (at most every
500 ms while working), approvals waiting, pinned rules, checkpoints, background.

### 3.2 `run.event`

Every other timeline item (§4.6).

### 3.3 `run.steer.status`

| Field | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `seq` | integer | The run's event sequence number. |
| `steer_id` | string | From the `run.steer` reply. |
| `status` | string | `sent`, `queued`, `interrupted`, `applied` or `dropped`. |
| `step` | integer or null | For `applied`: the step index the note landed before. Else null. |

### 3.4 `steer.status` (chat prompts)

A system lifecycle message whose envelope `id` is the chat prompt's request id: domain
`steer`, action `status`, payload `{"steer_id", "status", "step"}` with the statuses of §5
(`step` is null until `applied`). It may arrive before the `prompt.steer` reply. A note
still waiting when the prompt ends is reported `dropped`.

### 3.5 `steer.pause` (chat prompts)

A system lifecycle message whose envelope `id` is the chat prompt's request id: domain
`steer`, action `pause`, payload `{"state", "step"}`. `state` is `requested` (it pauses at
the next step boundary; `step` null), `paused` (it waits; `step` is the step it finished) or
`running` (it goes on; `step` as when it paused, null if it never did).

## 4. Objects

### 4.1 `RunSpec`

| Field | Type | Meaning |
|---|---|---|
| `task` | string | What the owner asked, 1–20,000 characters. |
| `workspace_id` | string | 1–64 of `A-Z a-z 0-9 . _ -`, starting with a letter or digit. Default `general` (the built-in General workspace). |
| `mode` | string | `direct` (default), `plan` or `teacher`. |
| `skills` | array of strings | Skill names to enable (Session 2), at most 16, lowercase `a-z 0-9 -`. |
| `skill_mode` | string | `assistant` (default), `code` or `research`: which skills apply (Session 2). |
| `budget` | object | A `RunBudget`. Default: no caps. |
| `parent` | string or null | The lead run that delegated this one (Session 3). |
| `model` | string or null | Model id; null = the backend default. |
| `deep_think` | boolean | Deep Think for every model call of the run. Default false. |
| `retry_of` | string or null | The failed run this one retries (Session 2). |
| `continues` | string or null | A finished run whose conversation this run carries on: it reuses that run's chat session (memory and shell session). |
| `continues_session` | string or null | An existing chat session to carry on the same way. Not with `continues`. |
| `input_paths` | array of strings | Files attached to the task, at most 100, each a non-empty path of at most 4,096 characters. Omitted from a snapshot when empty. The run passes them as the prompt's `input_paths`, so the prompt's own checks decide each one when the run's prompt starts (always-blocked paths, allowed roots, must exist); a refused path fails the run with that message as `error`. |

Unknown fields are refused.

In a snapshot, a run that a chat agent delegated (Session 3, `delegate`; [mission-protocol.md](mission-protocol.md)) also carries `lead_session`: the id of that chat session. The host sets it; `run.start` refuses it. A run delegated by another run carries `parent` instead.

### 4.2 `RunBudget`

| Field | Type | Meaning |
|---|---|---|
| `max_tokens` | integer or null | Input + output + thinking tokens over the whole run. |
| `max_seconds` | integer or null | Wall time since the run started working. |
| `max_cost_usd` | number or null | Estimated cost from the model price table. |

Checked before every model call. When a cap is reached the run moves to `needs_you`, emits a
`budget` event and a `question` ("Budget reached", choices `Continue` / `Stop`).

### 4.3 `RunSnapshot`

| Field | Type | Meaning |
|---|---|---|
| `id` | string | The run id. |
| `spec` | object | The `RunSpec`. |
| `state` | string | §1. |
| `step` | string | The live step, owner-facing ("Running `npm test`"). |
| `step_index` | integer | Model calls made so far. |
| `started_ms` | integer | Unix ms when it was admitted. |
| `ended_ms` | integer or null | Unix ms when it ended. |
| `tokens` | integer | Tokens used so far. |
| `cost_usd` | number | Estimated cost so far. |
| `files_touched` | integer | Distinct files the run changed (task journal). |
| `approvals_waiting` | integer | Approval cards of this run waiting on the owner. |
| `last_seq` | integer | The newest event `seq`. |
| `reason` | string | Why it needs you, failed or stopped; empty otherwise. |
| `error` | string or null | The terminal error text (sanitized) of a failed run. |
| `background` | boolean | Keeps running when its client disconnects (Session 2). |
| `task_id` | string or null | The task journal / receipt id. |
| `pinned_rules` | array | `PinnedRule` objects, oldest first. |
| `checkpoints` | array | The newest 20 `CheckpointRef` objects, oldest first. |

### 4.4 `PinnedRule` and `CheckpointRef`

| Field | Type | Meaning |
|---|---|---|
| `rule_id` | string | `rule-…`. |
| `text` | string | The rule as the owner wrote it. |

| Field | Type | Meaning |
|---|---|---|
| `checkpoint` | string | `ckpt-…`. |
| `step` | integer | The step index it was taken after. |
| `label` | string | What had just finished ("After `files`"). |
| `created_ms` | integer | Unix ms. |

### 4.5 `RunEvent`

| Field | Type | Meaning |
|---|---|---|
| `id` | string | The run. |
| `seq` | integer | 1, 2, 3… per run, no gaps at emit time. |
| `kind` | string | §4.6. |
| `payload` | object | Exactly the keys listed for the kind. |
| `at_ms` | integer | Unix ms. |

### 4.6 Event kinds

`key?` is optional; every other key is always present.

| Kind | Payload keys | Meaning |
|---|---|---|
| `status` | `text` | A progress line ("Thinking…", "Calling browse_web"). |
| `thought` | `delta` | Thought-summary text, when the owner turned them on. |
| `text` | `delta` | Answer text as it streams. |
| `tool` | `name`, `status`, `summary` | `status` is `executing`, `success` or `failed`; `summary` is the backend's summary, never raw output. |
| `approval` | `approval_id`, `tool`, `title`, `detail`, `risk`, `requires_owner_auth`, `expires_at_ms` | An approval card of this run is waiting. Answer it with `tool.confirm`. `expires_at_ms` may be null. |
| `approval_resolved` | `approval_id`, `decision` | `decision` is `approved`, `denied` or `expired`. |
| `question` | `question_id`, `text`, `choices` | The run asks the owner; answer with `run.answer`. |
| `steer` | `steer_id`, `text`, `how` | The owner's note, shown as a "You" node. |
| `steer_status` | `steer_id`, `status`, `step` | Sent as `run.steer.status` (§3.3). |
| `pin` | `rule_id`, `text`, `pinned` | A rule was pinned (`true`) or unpinned (`false`). |
| `checkpoint` | `checkpoint`, `step`, `label` | A rewind point was taken. |
| `budget` | `limit`, `used`, `cap` | A cap was reached: `limit` is `tokens`, `time` or `cost`. |
| `state` | `state`, `reason` | Sent as `run.state` (§3.1). |
| `finished` | `outcome`, `task_id`, `sentence?`, `error?` | The last event of a run. `outcome` is `done`, `failed` or `stopped`. |
| `error` | `message` | A non-fatal problem the owner should see. |

## 5. Steering

Every steer is aimed at exactly one run (the app's composer names its target). Steers are
delivered at **step boundaries**: a step is one model call plus the tools it asked for.
A note is never spliced into a model call that is streaming.

| `how` | Statuses | Behaviour |
|---|---|---|
| `next_step` | `sent` → `applied` | Injected as a user turn `[Owner steering] …` right before the next model call (after the current tool finishes). |
| `interrupt` | `sent` → `interrupted` → `applied` | Cancels the current step now, through the same Stop path the Stop button uses for that tool (shell Ctrl-C, computer-use stop, approval denied), then injects the note before the next model call. With no step running it behaves like `next_step`. |
| `queue` | `sent` → `queued` → `applied` | Held until the run's current turn ends (the model gives a final answer); then the run continues with the note as the next turn instead of finishing. |

Any status can end in `dropped` instead: the run ended first. The app offers a follow-up
run with the note.

**Pinned rules** go into a "Standing rules from the owner" block of the system instruction of
every model call after they are pinned, until unpinned.

**Checkpoints** are taken after every completed step: the task journal position plus the
conversation length. `run.rewind` undoes the journal's file changes after the checkpoint,
truncates the conversation to the checkpoint's length and resumes.

**Audit:** every steer, pin and rewind is audited with the run id, `how` and a SHA-256 of
the text. The text itself is never stored in the audit log.

## 6. Errors

Errors are JSON-RPC `error` messages with a stable `error.data.reason`
(`agent_host/contracts/types/ipc_errors.py`, D-24; the app branches on it only):

| Reason | When |
|---|---|
| `invalid_params` | A param is missing, has the wrong type or breaks a limit above; `continues` names a run that is still going; `continues_session` names no conversation; `run.resume` on a run that isn't `stopped` or `failed`; `run.continue` / `prompt.continue` on one that isn't paused. |
| `not_found` | No such run (or it was evicted), checkpoint or open question / choice. `error.data.what` is `run`, `checkpoint` or `question`. |
| `not_in_flight` | `run.steer`, `run.pin`, `run.unpin`, `run.budget`, `run.answer`, `run.pause` or `run.continue` on a run that has ended; `prompt.steer`, `prompt.pause` or `prompt.continue` on a prompt that has finished. |
| `not_owner` | `prompt.steer`, `prompt.pause` or `prompt.continue` on another connection's prompt. |
| `cap` | More than 50 live runs (`queued` + `working` + `needs_you` + `paused`). |

## 7. Reserved names

`run.layout` (a notification: domain `run`, action `layout`, with its own `layout_seq`),
`run.compare` and `run.report` belong to Session 3 (mission control); `run.background` to
Session 2. This protocol never uses them.

## 8. Rate limits

Per connection (Rulings 76h/76i): `run.subscribe` shares the 2,000-per-10 s run-reply
bucket; `run.stop`, `run.steer`, `run.answer`, `run.pause`, `run.continue`, `prompt.steer`,
`prompt.pause` and `prompt.continue` use the owner-control bucket; every other `run.*` method (`run.resume` among them) keeps 30 per 10 s.
