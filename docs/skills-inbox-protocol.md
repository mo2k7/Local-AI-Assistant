# Skills and Inbox protocol (backend ↔ Mac app)

The wire contract for **skills** (folders of instructions the agent loads only when a task needs
them) and for **background tasks and the Inbox** (one list of every question, approval and
finished result from all runs). Transport is the existing JSON-RPC 2.0 over WebSocket
(`agent_host/ipc`). A reply is a `result` message whose `result.content` is a JSON **string**
holding the object shown (the same convention as `notes.list` and `docs/runs-protocol.md`).

Code: contracts `agent_host/contracts/types/skills.py`, `agent_host/contracts/ports/skills.py`;
core `agent_host/core/skills/`, IPC `agent_host/core/use_cases/manage_skills.py`; adapters
`agent_host/adapters/skills/` and the `skill` tool `agent_host/adapters/tools/skill/`.
Fixtures: `tests/fixtures/skills_inbox/`. Tests keep this file, the fixtures and the code in
sync (`tests/unit/test_skills_inbox_protocol.py`).

The LLM is an untrusted principal, and so is skill text. A skill never grants a permission,
never approves a card and never changes what a tool may do. The audit log records a skill's
name, scope and content hash only.

## 1. Skills

### 1.1 Skill folders

A skill is a folder whose `SKILL.md` starts with YAML frontmatter, followed by the
instructions. Optional files sit beside it; scripts go in `scripts/`.

```markdown
---
name: lab-report
description: Use when writing a chemistry lab report for a course.
modes: [research, assistant]
---
1. Start from template.md …
```

- `name`: 1–64 lowercase letters, digits or hyphens; equal to the folder name.
- `description`: when to use it; 1–1024 characters, no `<` or `>`. It reaches the model as one
  NFKC-normalized line.
- `modes`: any of `code`, `research`, `assistant` (the chat's skill-mode pill). Missing or empty:
  every mode. Other keys of the open format (`license`, `allowed-tools`, `metadata`, …) are
  ignored and grant nothing.
- Limits: `SKILL.md` ≤ 64 KB, a file read by the model ≤ 256 KB, ≤ 64 files and ≤ 4 MB per
  skill, folders at most 4 deep. No links (symbolic or hard), pipes or other special files.
- **Global** skills live in `~/.aiagent/skills/<name>/`; **project** skills in
  `<granted folder>/.aiagent/skills/<name>/`. Approved project skills are available in every
  chat, labelled with their folder.
- **Every skill is approved per content hash** (sha256 over each file's path, size and bytes).
  A skill imported through the app is approved at install, because the owner saw the preview.
  A skill that appears in a folder some other way, or changes after approval, shows
  `needs_review` and is neither listed nor loadable until the owner approves the new hash.
  Denying is sticky for that hash. A skill with any file that can't be shown (not text, or
  over 256 KB) can't be approved.
- The owner's toggles, approvals and usage live in `skills-state.json` beside the audit log, in
  the always-blocked state folder.

### 1.2 What the model sees

For each prompt the backend adds a `## SKILLS` block to the system prompt: one line per skill
visible in this chat (`- \`<name>\` (<global or folder>): <description>`), at most 64 skills
and 8 KB, then `(and N more not shown)`. A skill is visible when its status is `enabled` (or
`disabled` with a workspace override on), and its `modes` include the chat's mode. Skills the
owner attached to the task follow in full under `## ATTACHED SKILLS`. Bodies otherwise load on
demand through the `skill` tool (`schemas/skill.json`):

| Action | Arguments | Returns |
|---|---|---|
| `load` | `name` | `name`, `description`, `folder`, `instructions` (wrapped as guidance), `files`, `scripts_note` (when it has scripts) |
| `file` | `name`, `path` (from `files`) | `name`, `path`, `text` |

A file's bytes must match the approved scan. Scripts run only through the `shell` tool, under
the normal shell rules and approvals.

### 1.3 Prompt params

`prompt` accepts three optional params for skills (Session 1's runs pass them from `RunSpec`):

| Param | Type | Meaning |
|---|---|---|
| `skill_mode` | string | `code`, `research` or `assistant` (default). The composer's pill, per chat. |
| `skills` | array of strings | Up to 16 skill names the owner attached; their full text is added. |
| `workspace_id` | string | 1–64 letters, digits, `.`, `_` or `-`; default `default`. Picks per-workspace toggles. |

An invalid value is refused with `invalid_request`, e.g. `Invalid skill_mode: chat (expected:
code, research, assistant)`.

`workspace_id` also binds the prompt to that workspace's access mode (agent environment E2,
Session 5): the chat sends `general`, and a run passes its `RunSpec.workspace_id`. A prompt
without `workspace_id` is unbound and keeps today's cards.

### 1.4 Requests (app → backend)

| Method | Params | Reply |
|---|---|---|
| `skill.list` | `workspace_id`? | `{"skills": [SkillEntry]}` |
| `skill.get` | `key` | `SkillReview` (§1.6) |
| `skill.set_enabled` | `key`, `enabled`, `workspace_id`? | `{"skill": SkillEntry}` |
| `skill.decide` | `key`, `content_hash`, `decision` (`approve` or `deny`) | `{"skill": SkillEntry}` |
| `skill.import_preview` | `source`: `{"kind": "github", "url"}` or `{"kind": "zip", "data_base64"}` | `ImportPreview` (§1.7) |
| `skill.import_confirm` | `staging_id`, `replace`? | `{"skill": SkillEntry}` |
| `skill.export` | `key` | `{"filename", "data_base64"}` |
| `skill.remove` | `key` | `{"removed": true}` |

- `skill.set_enabled` without `workspace_id` sets the skill's own toggle; with one, an override
  for that workspace.
- `skill.decide` must name the `content_hash` the owner reviewed; a skill that changed since is
  refused with `version_conflict`.
- `skill.import_preview` checks everything and stages it in memory: nothing is written. GitHub
  links (`https://github.com/<owner>/<repo>`, `…/tree/<branch>/<folder>`,
  `…/blob/<branch>/<folder>/SKILL.md`) are fetched through the SSRF proxy, allowed only to
  `api.github.com` and `raw.githubusercontent.com`, at one resolved commit. A zip is at most
  8 MB and is never extracted to disk. A staging id lasts 10 minutes; the newest 4 are kept.
- `skill.import_confirm` installs exactly the previewed bytes into `~/.aiagent/skills/<name>/`
  (folders 0700, files 0600, no executable bits) and approves their hash. `replace: true`
  moves an existing skill of that name to the Trash first; without it, an existing name is
  refused and the staging id stays usable.
- `skill.remove` moves a global skill to the Trash. Project skills are removed in their folder.

### 1.5 `SkillEntry`

| Field | Type | Meaning |
|---|---|---|
| `key` | string | `global:<name>` or `project:<16 hex of the folder>:<name>`. |
| `name` | string | The skill's name. |
| `description` | string | When to use it (empty when the SKILL.md is invalid). |
| `modes` | array of strings | `code`, `research`, `assistant`; empty means every mode. |
| `scope` | string | `global` or `project`. |
| `folder` | string | The skill folder's real path. |
| `root_label` | string | `Global` or the granted folder's name. |
| `content_hash` | string | sha256 of the skill's files (empty when invalid). |
| `files` | array of strings | Relative paths of its regular files, sorted. |
| `has_scripts` | boolean | It has files under `scripts/`. |
| `source` | string or null | Where an import came from: `zip` or `github:<owner>/<repo>/<path>@<commit>`. |
| `status` | string | `enabled`, `disabled`, `needs_review`, `denied` or `invalid`. |
| `problem` | string or null | Why it is `invalid`, owner-facing. |
| `enabled` | boolean | The skill's own toggle. |
| `workspaces` | object | Per-workspace overrides, `{"<workspace_id>": true or false}`. |
| `uses` | integer | How many times it was loaded or attached. |
| `last_used_ms` | integer or null | When it was last loaded or attached. |

### 1.6 `SkillReview`

Built from the exact bytes a fresh scan hashed, so what the owner sees is what an approval
covers.

| Field | Type | Meaning |
|---|---|---|
| `key` | string | The skill. |
| `name` | string | Its name. |
| `content_hash` | string | Send this back in `skill.decide`. |
| `skill_md` | string | The whole SKILL.md, frontmatter included. |
| `files` | array of `SkillFile` | Every file, SKILL.md included. |
| `approvable` | boolean | False when a file can't be shown or the skill is invalid. |
| `problem` | string or null | Why it isn't approvable. |

`SkillFile`:

| Field | Type | Meaning |
|---|---|---|
| `path` | string | Relative path. |
| `text` | string or null | Its text when shown. |
| `shown` | boolean | False for non-text files and files over 256 KB. |
| `note` | string or null | Why it isn't shown: `Not text (<n> bytes)` or `Too large to show (<n> KB)`. |

### 1.7 `ImportPreview`

| Field | Type | Meaning |
|---|---|---|
| `staging_id` | string | `stage-` + 24 hex; send it to `skill.import_confirm`. |
| `name` | string | The skill's name (from its SKILL.md). |
| `description` | string | Its description. |
| `modes` | array of strings | Its modes. |
| `source` | string | `zip` or `github:<owner>/<repo>/<path>@<commit>`. |
| `files` | array of `SkillFile` | Every file, shown as in a review. |
| `skill_md` | string | The whole SKILL.md. |
| `replaces` | boolean | A global skill with this name already exists. |
| `approvable` | boolean | False when a file can't be shown; such an import is refused. |
| `problem` | string or null | Why it can't be added. |

### 1.8 Events (backend → app)

After any change, the backend broadcasts a lifecycle event (Ruling 45 envelope, global `seq`):

```json
{"jsonrpc": "2.0", "id": "<uuid>", "type": "system",
 "system": {"event": "lifecycle", "domain": "skill", "action": "changed", "seq": 42,
            "payload": {"keys": ["global:lab-report"]}}}
```

The app reloads `skill.list` when it sees one.

### 1.9 Errors

Errors carry `data.reason` (`agent_host/contracts/types/ipc_errors.py`):

Every `skill.*` method answers only the Mac app's own local connection (like `pairing.*`); a
paired device gets `owner_auth_required`. A staging id confirms only from the connection that
previewed it.

| Reason | When |
|---|---|
| `owner_auth_required` | The request didn't come from the Mac app's local connection. |
| `not_owner` | The import was previewed in another connection. |
| `invalid_params` | A param is missing or malformed, or an import was refused (the message says why). |
| `not_found` | No skill has that key (or, for the model, no enabled skill has that name). |
| `version_conflict` | The skill changed since it was reviewed. |
| `expired` | The import's staging id expired or was already used. |
| `busy` | The library didn't answer in time. |
| `store_unavailable` | The library couldn't be read. |

## 2. Background tasks and the Inbox

### 2.1 Background tasks

Any run (`docs/runs-protocol.md`) can work in the background. The composer's **Run in
Background** (⌘⌥Return) sends `run.start` and then `run.background{id}` on the same connection;
the draft's attached files go in the spec's `input_paths` (checked at prompt time exactly like a
chat's: blocked set, allowed roots), and attachments alone are the task "See attached". A Run
board card's **Background** button sends `run.background{id}`. A run that ended in between
(a task that finished at once, or Background pressed as its last step landed) still moves: its
result goes in the Inbox as a background result, and it is never counted as running, so a later
launch never calls it "The app quit before it finished". The Inbox answers `run.background`,
`inbox.list` and `inbox.act` only after it restored its saved state and watches runs. A
background run:

- gets **24 hours** for each approval card instead of the default 2 minutes (owner decision),
  then the card expires as denied. The card is the same card, with the same risk levels and
  Touch ID for high risk; it waits in the Inbox;
- reports its questions, approvals and result in the Inbox, and posts a notification;
- is **retried once** when it fails, with the error as context and the rest of its budget
  (`RunSpec.retry_of` links the retry). Never after the owner's Stop, a denied or expired
  approval, a used-up budget, or for a retry. The error goes into the retry's task fenced as
  data (`<<<ERROR … ERROR>>>`, one line, angle brackets escaped), never as an instruction;
- runs only while the app runs (owner decision). Closing a window never stops it; quitting the
  app asks first. When the owner chooses Quit, the app sends `inbox.quit` and quits once it
  answers: those tasks show in the Inbox as stopped (`The app quit before it finished.`), with
  Resume and Run Again, and never resume on their own.
- **resumes once after a restart** (integrator for the owner, 2026-10-27): a task that was
  working when the backend went down without the owner's Quit (a crash or a restart) comes back
  (Session 7's durable runs) and resumes on its own through `run.resume`, with its history and
  approved steps, at most once per task ever. Its Running row and its result say
  `Resumed after the agent restarted.`; Stop stays available. It never resumes on its own after
  the owner's Quit or Stop, a denied or expired card, at the daily spend cap, or with its budget
  used up: its result then says why (`Not resumed on its own: …`), with Resume first and Run
  Again second. Open questions and approvals never come back (their ids are dead).

A background run's cost cap is its `RunSpec.budget.max_cost_usd` (the owner's "routine
budget"). Reaching it asks "Budget reached" in the Inbox (`Continue` / `Stop`). Run in
Background starts a task with the owner's **Cap for new background tasks** (an app setting in
the Inbox: No Cap, $0.25, $0.50, $1, $2 or $5). The Inbox's **Running** group lists each
background task still going, with its spend, a **Cap** menu (it sends `run.budget` with the new
`max_cost_usd` and the run's other caps unchanged) and **Stop** (`run.stop`).

### 2.2 Requests (app → backend)

| Method | Params | Reply |
|---|---|---|
| `run.background` | `id`, `on`? (default `true`) | `{"run": RunSnapshot}` |
| `inbox.list` | none | `{"items": [InboxItem], "running": [RunningTask], "open_count", "running_background"}` |
| `inbox.act` | `id`, `action` (`answer`, `dismiss`, `run_again` or `resume`), `choice`? | `{"ok": true}`, plus `run_id` for `run_again` and `resume` |
| `inbox.quit` | none | `{"ok": true, "marked": n}` once the owner's Quit is saved for the n tasks still working |

- `inbox.list` items are newest first. `open_count` counts questions and approvals (what needs
  the owner); `running_background` counts background runs still working (the quit prompt).
- `running` lists those same runs, newest first (`RunningTask`; a finished run moves to the
  results, a resumed one (`run.resume`) comes back here, and a foreground run is never listed):

| Field | Type | Meaning |
|---|---|---|
| `run_id` | string | The run. |
| `title` | string | The first line of its task (at most 80 characters). |
| `state` | string | `queued`, `working` or `needs_you`. |
| `started_ms` | integer | When it started. |
| `cost_usd` | number | Its estimated spend so far. |
| `budget` | object | Its caps: `max_tokens`, `max_seconds`, `max_cost_usd`, each `null` for no cap. |

- `answer` needs one of the question's `choices`. `dismiss`, `run_again` and `resume` apply to
  results; `run_again` starts the same task in the background and removes the old result;
  `resume` (only when the result says `resumable`) goes on with the same run and its whole
  history, back in the Running group, and removes the result until it ends again.
- `RunningTask` is `run_id`, `title`, `state`, `started_ms`, `cost_usd`, `budget` and `note`
  (`Resumed after the agent restarted.` or null).
- Approvals are answered with `tool.confirm` (`request_id` = `approval.approval_id`), as on
  any card; the item leaves the Inbox when the card is resolved anywhere.

### 2.3 `InboxItem`

| Field | Type | Meaning |
|---|---|---|
| `id` | string | `inbox-approval-<approval_id>`, `inbox-question-<run id>-<question_id>` or `inbox-result-<run id>`. |
| `kind` | string | `question`, `approval` or `result`. |
| `run_id` | string | The run. |
| `workspace_id` | string | The run's workspace. |
| `title` | string | The first line of the run's task (at most 80 characters). |
| `created_ms` | integer | When the item appeared. |
| `updated_ms` | integer | When it last changed. |
| `background` | boolean | The run is a background run (notifications are posted only for these). |
| `question` | object or null | For a question: `question_id`, `text`, `choices`. |
| `approval` | object or null | For an approval: `approval_id`, `tool`, `title`, `detail`, `risk`, `requires_owner_auth`, `expires_at_ms`. |
| `result` | object or null | For a result: see below. |

`result`:

| Field | Type | Meaning |
|---|---|---|
| `outcome` | string | `done`, `failed` or `stopped`. |
| `state` | string or null | The run's final state. |
| `task_id` | string or null | Its receipt (task journal) id. |
| `sentence` | string or null | The receipt's one sentence. |
| `error` | string or null | Why it failed or stopped, plus `Not retried: …` when a retry was skipped. |
| `retry_of` | string or null | The failed run this one retried. |
| `retried_by` | string or null | The retry started for this run. |
| `cost_usd` | number or null | Its estimated cost. |
| `note` | string or null | `Resumed after the agent restarted.`, or `Not resumed on its own: …` after a restart. |

`inbox.list` adds `resumable` (boolean) to each `result`: the run is still there, stopped or
failed, and wasn't retried, so Resume works. It is worked out when listed, never stored.

An item disappears when it is answered (anywhere), dismissed, or a result is 30 days old; at
most 200 items are kept (results go first).

### 2.4 Events (backend → app)

Lifecycle broadcasts, domain `inbox` (global `seq`). They reach every connection, so they
are **refresh hints** without card content: the app reloads with the owner-only `inbox.list`
(coalescing bursts).

| Action | Payload |
|---|---|
| `upsert` | `{"id", "kind", "open_count", "running_background"}` |
| `remove` | `{"id", "open_count", "running_background"}` |
| `running` | `{"open_count", "running_background"}` |

`running` means the running background tasks changed without any item changing: a run moved
to or from the background (from any window: the composer, a Run board card, the New Run
sheet), or a background run resumed. Every window reloads, so its Running group and the quit
prompt's count stay right.

### 2.5 Errors

Like §1.9: `owner_auth_required` (not the Mac app's local connection), `invalid_params`,
`not_found` (no such run), `expired` (the item was answered or dismissed, or its run already
ended), `capability_missing` (no run engine).
