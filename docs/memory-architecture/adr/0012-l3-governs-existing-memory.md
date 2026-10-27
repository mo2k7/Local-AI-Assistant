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
