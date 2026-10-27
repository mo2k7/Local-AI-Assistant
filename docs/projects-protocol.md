# Projects protocol (backend ↔ Mac app) — Session 4

A **project** is a workspace (same id) with its own chats, agent runs, owner-written
instructions and private memory. **Normal chats** (Recents) belong to no project and use the
owner's general memory. Ring 0 names: `agent_host/contracts/types/projects.py`.

## 1. Memory scope (the boundary)

| Caller | Reads | Writes |
|---|---|---|
| A chat or run in project P | `project:P` + `general` preferences / profile facts only | `project:P` |
| A normal chat | `general` | `general` |
| Anything | never another project | — |

**How the scope is decided:**
- A chat's scope is its session's `project_id`, which is signed with its row (the session HMAC
  covers it when set; rows with no project verify unchanged).
- A run's scope is its `RunSpec.workspace_id`.
- An agent delegated from a chat takes its lead chat's signed project.

**How the store enforces it:**
- Semantic recall filters candidates by scope in SQL before ranking.
- Each candidate is then re-checked against its source session's signed row.

**Moving a chat:** memory belongs to the chat that taught it, so moving a chat moves its memory.

## 2. Requests

**Sessions:**

| Method | Params | Reply |
|---|---|---|
| `session.create` | + `project_id`? (a project needs the owner's Mac app connection) | SessionPayload |
| `session.set_project` | `session_id`, `project_id` (a project id or `null`); owner-only | SessionPayload, plus `session` lifecycle `updated` |
| `session.list` / `session.list_since` | — | every SessionPayload carries `project_id` (null for a normal chat) |

**Projects:** owner-only, and a paired device gets `owner_auth_required`.

| Method | Params | Reply |
|---|---|---|
| `project.list` | `include_trashed`? | `{"projects": [Project]}` |
| `project.create` | `project_id`, `name` | `{"project": Project}` |
| `project.rename` | `project_id`, `name` | `{"project": Project}` |
| `project.set_instructions` | `project_id`, `text` (≤ 20,000 characters) | `{"project": Project}` (a new version; the newest 50 are kept) |
| `project.instructions_history` | `project_id` | `{"versions": [{text, version, saved_ms}]}`, newest first |
| `project.trash` / `project.restore` | `project_id` | `{"project": Project}` |

`Project` = `{project_id, name, created_ms, updated_ms, trashed_ms, instructions: {text, version, saved_ms} | null}`.

**Errors:** `invalid_params`, `not_found`, `owner_auth_required` or `store_unavailable`.

**Rules for `project_id`:**
- 1–64 characters of `A-Z a-z 0-9 . _ -` (a workspace id);
- never `general` or `default`.

**What a project stores:**
- Folders and access modes stay where they're enforced: granted folders, and `access.*`
  (Session 5) under the same id.
- A project never widens either.

**Folders in the app (on Session 5's `access.*`, docs/access-protocol.md):**
- A project holds up to 16 folders, each optionally Read Only (which only tightens).
- Add Folder grants the folder (blocked check, Touch ID or password, the permission path), then
  `access.add_folder`. The grant's approval covers that one add only: the same canonical folder
  (symlinks resolved, NFC) and project, once, within 30 s, used up by any owner-auth request.
  It never covers clearing Read Only, a mode loosening or anything else
  (`OneShotOwnerApproval`).
- A new project (`addWorkspace`) binds its folder with the grant's single approval, unless the
  backend already holds that id tighter (then it asks). A refused or cancelled binding adds no
  project.
- Removing an editable folder is instant. Removing a Read Only one asks the owner: the folder
  stays granted app-wide, so lifting the project's tightening would let General change it.
  Clearing Read Only asks; setting it never does.
- Launch never asks. A project the backend doesn't enforce yet stays unbound. Its chats send
  `workspace_id: general`, so they never get more access than General has; their instructions
  and memory still follow the chat's signed project. Its runs use General's access
  too, at most Edit (Session 5's `unbound_mode`), on all of General's folders. Its page says
  "Not enforced yet. Chats and agent runs here use General's access (runs at most Edit) on all
  of General's folders, not just this project's."
- The owner's first act binds it with one confirmation: Enforce…, a mode choice, or Add Folder
  (which binds the project's own folder first).
- Refusals are plain words that name the project holding a folder; the page states the Mac
  shell's read gap verbatim.

## 3. Events

Lifecycle broadcast `project` / `changed` `{project_id}`: ids only. The app reloads `project.list`.

## 4. Instructions in the prompt

A prompt's project is:
- its `workspace_id` when that names a project, which counts only from the owner's Mac app
  connection (runs, and project chats);
- else its chat's own signed project.

**The block:**
- The project's current instructions go into the system instruction as a fenced, labelled
  `PROJECT INSTRUCTIONS` block, owner-written.
- They apply to every chat and agent run in the project.
- They never grant permissions, and never override the safety rules, the permission protocol or
  an approval card.
- They are never stored as memory.

**When there's no block:**
- for a trashed project;
- for a project with no instructions;
- for a normal chat.

## 5. `search_past_chats` (model tool, T0)

`{query (1–500), limit? (1–8, default 5)}` → `{ok, scope, results: [{session_id, title, snippet, last_activity}]}`

**Scope:**
- The scope is the caller's (§1). The model can't choose it.
- An unresolvable caller gets `scope: "none"` and no results.

**What it searches:**
- Only memory-on chats in exactly that scope, excluding the current chat.
- Ranked by query overlap with each chat's title and messages.

**What it returns:**
- Snippets are sanitized and at most 300 characters.
- Secret-like or injection text is never shown, and such a title shows as "Untitled chat".

**Audit:** the query's length and digest only.

**Routing:** in `system_prompt.py`. The model says `Used: <chat title>`.
