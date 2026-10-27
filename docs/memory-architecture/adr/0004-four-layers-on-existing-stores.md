# ADR-0004: The four layers map onto existing stores; scopes are Session 4's MemoryScope

Status: accepted (2026-10-27)

| Layer | Built on | New |
|---|---|---|
| L1 Active Context | `MemoryManager` candidates (recent turns, archive turns, summary, semantic hits, notes, progress) | `core/context/assembler.py` builds a manifest per decision; renders the same section tags |
| L2 Durable Task State | Session 1's `RunControl` checkpoints and history | `task_checkpoints`, `task_events`, `execution_nodes`, `effect_intents` (CAS-versioned) |
| L3 Knowledge and Reusable Work | `semantic_memories` (migrated with honest provenance) | `knowledge_records`, `dependencies`, `semantic_results`, `procedures` |
| L4 Exact Evidence Archive | progress events (redacted excerpts) | `evidence` (content-addressed, encrypted, scoped) |

Scope strings are `MemoryScope.wire` from `contracts/types/projects.py` (Session 4): `general` or
`project:<id>`. Every read filters by `MemoryScope.readable()` before ranking. A project's chats see
their project and the owner's global preferences only.
