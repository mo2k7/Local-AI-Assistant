# ADR-0012: L3 governs the existing long-term memory instead of copying it

Status: accepted (2026-10-27)

## Context
`memory.db` already holds long-term memories (`semantic_memories` + `semantic_index`), with
Session 4's project scope filter. Copying them into `arch.db` would create two long-term
memories that drift (spec §2: no parallel systems).

## Decision
- Each existing memory gets a sidecar L3 record `mem:<memory_id>` with no payload of its own:
  kind, scope, provenance (session, message, the old trust flags verbatim), trust, state,
  supersession and dependencies. Migration maps kinds honestly: a `preference` or
  `profile_fact` the old store marked `user_stated` keeps `OWNER_STATED` (the owner's own words);
  anything `assistant_*` is `ASSISTANT_INFERRED`; `task_state` becomes `TASK_CHOICE`, readable only
  from the chat that made it (spec §9.B; the old store let task prompts cross into other chats).
- New knowledge the owner states or approves in the inspector, and the new kinds (project
  decisions, source claims, failure patterns, semantic results, procedures), live in `arch.db`
  with their own encrypted payloads.
- Retrieval of `memory.db` leaves out memories whose sidecar is superseded, forgotten or revoked,
  and other chats' task choices.
- Forget: state changes at once and derived results are invalidated; the payload (and, for a
  sidecar, the `memory.db` row through `MemoryManager.delete_memory`) is purged after a 30 s undo
  window. The audit log is never rewritten.
- A chat moved between projects takes the records it taught (Session 4's move listener).

## Implementation (M3, 2026-10-27)
- `composition.govern_recall(memory, knowledge)` installs three hooks on `MemoryManager`:
  - a recall governor: semantic recall leaves out every memory whose sidecar is forgotten,
    superseded or revoked. It's cached per scope until any knowledge write, so a forget takes
    effect from the next prompt. If governance can't be read, recall is skipped for that prompt
    (fail closed);
  - a saved-memory listener: each new memory is adopted with its provenance as it is stored;
  - Session 4's move listener: `knowledge.on_session_moved`.
- `composition.adopt_legacy_memories` is the migration: one sidecar per existing memory, with
  exactly its recorded provenance and trust. It's idempotent and resumable, and it runs in the
  background at startup (cancelled at shutdown, continued next start).
- **Decision (reversible):** a legacy `task_state` memory is adopted as history
  (`INFERRED_NOTE`), not `TASK_CHOICE`. The store keeps both past task requests and every
  conversation outcome ("User request … Assistant reported (not independently verified) …") as
  `task_state`, and those outcomes are what cross-chat recall is for (Session 6's seam). Keeping
  them inside their own chat would remove that recall. Spec §9.2 forbids a task choice becoming a
  global *preference*, and these never are: they're labelled as reported history and never
  become a preference or a task choice. `TASK_CHOICE` is for task-specific choices recorded
  through L3 itself, which do stay in their chat.
- Open for M10: forgetting a preference forgets that memory. The exchange it came from is a
  separate memory, and the inspector should offer to forget it too (spec §20.3 propagation).
