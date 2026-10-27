# ADR-0001: One encrypted SQLite store for L2–L4, the usage journal and indexes

Status: accepted (2026-10-27, Session 7)

## Context
Spec §6 asks for one transactional persistence strategy, preferring existing SQLite and encrypted
storage, with indexes, journals, temp files and backups following the storage security model. The
memory store (`memory/store.py`) already uses SQLite with per-session envelope keys, AES-GCM and
HMAC'd rows, under `config.memory_root` (always blocked to `files` and the shell's carded reads).

## Decision
- One database, `<memory_root>/arch.db` (WAL and SHM beside it, same always-blocked folder, files 0600,
  folder 0700). No Redis, remote vector DB, broker or workflow platform.
- Every payload that can hold owner content (evidence bytes, checkpoint bodies, knowledge payloads,
  semantic results, procedure graphs) is AES-GCM encrypted with a new purpose key `memory-arch`
  (`memory/purpose_keys.py`; derivation unchanged for existing purposes). Plaintext columns hold only
  ids, hashes, enums, counts, timestamps and scope strings.
- Content-addressed evidence is keyed by `sha256(scope || 0x00 || bytes)` so identical bytes in two
  scopes never share a row (no cross-scope dedup leak). The plaintext hash of content is never stored
  without its scope.
- Lexical search over encrypted payloads works on decrypted candidates in memory after the scope
  filter; we do not build a plaintext FTS index (it would leak content at rest). Vectors are not
  secrets of the same class but can leak; they sit in the same 0600 database.
- Writes are short transactions (`BEGIN IMMEDIATE`), never held across a model or network call.
  Optimistic versions (`state_version`) and monotonically increasing event sequences fence updates.
- Forgetting deletes payload rows and their derived rows; the audit log is never rewritten. Audit
  entries for memory changes hold ids and digests only, so a forgotten payload leaves no content in the
  audit chain.

## Consequences
- One backup/retention story; one schema version table (`arch_schema`) with forward-only migrations
  that never drop user data. Feature rollback (flags) is separate from schema rollback.
- A store that fails to open never blocks a prompt: the architecture degrades to today's behavior and
  says so in diagnostics.
