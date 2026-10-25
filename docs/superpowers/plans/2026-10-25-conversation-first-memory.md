# Conversation First Memory Implementation Plan

> Execute natively, task by task. The owner approved the local Conversation first proposal. The owner subsequently authorized parallel implementation and live app testing.

**Goal:** Automatically preserve conversation progress through interrupted requests, retain current conversations, and recall relevant information across conversations only when enabled.

**Architecture:** Extend the existing encrypted memory store and MemoryPort. Preserve the current transcript and existing semantic-memory CRUD; do not introduce a competing long-term memory store. Store request/action checkpoints independently of successful final replies and derive bounded, source-linked context from them.

**Tech Stack:** Python 3.13, SQLite, existing authenticated encryption, SwiftUI/AppKit.

**Spec:** `design-proposals/2026-10-25-memory/index.html`, Conversation first with optional memory inspection.

## Global Constraints

- Work in the assigned audit worktree; preserve paused window tests and unrelated backend-plan edits. Parallel work was explicitly authorized during implementation.
- The owner subsequently authorized visible app launch/testing and normal model/credential access. Use isolated test history and never expose secrets. No GitHub push. Do not alter unrelated home data.
- Keep architecture rings, input validation, memory encryption, and untrusted-context rules.
- Existing memory records survive settings changes. Temporary mode neither recalls nor persists memory.
- Preserve the planned backend markdown-memory migration rather than implementing its work packages here.

## Review Focus

- Interrupted requests retain accepted input and completed action results, including failures.
- Retried event delivery does not duplicate records or pair the wrong user and assistant.
- Retention and cross-chat scope remain correct after restart and mode changes.
- Forgotten or sensitive records do not reappear through derived recall.
- Long histories stay bounded without losing the original request or misreporting completion.

### Task 1: Durable progress

Files: `agent_host/memory/store.py`, `manager.py`, `agent_host/contracts/ports/memory_store.py`, `agent_host/core/orchestrator.py`, `tests/unit/test_conversation_first_memory.py`, existing IPC regression fixtures.

- [x] Add and run failing interruption, action-result, duplicate delivery, and restart tests.
- [x] Add encrypted idempotent progress persistence behind MemoryPort; save before model work and after tool results.
- [x] Preserve existing final transcript behavior; expose memory persistence errors rather than claiming saved.
- [ ] Run focused memory/orchestrator checks and commit.

### Task 2: Retention and recall

Files: domain memory modes, memory manager/store, prompt/session handlers and tests.

- [x] Test current-chat-only persistent recall, temporary isolation, cross-chat scope, old-task recall and deletion.
- [x] Implement clear modes and bounded source-linked recall using existing stores.
- [x] Preserve existing data and semantic-memory edit/delete behavior; test mode transitions and migration compatibility.
- [ ] Run memory, RPC and architecture checks and commit.

### Task 3: Conversation-first controls

Files: `ui/AIAgentUI/State/AppState.swift`, `Views/Settings/PrivacySettingsPane.swift`, relevant session controls and Swift tests.

- [ ] Test mapping between retention controls and wire modes.
- [ ] Replace ambiguous settings with Keep this conversation and Remember across conversations; show scope and persistence truthfully.
- [ ] Retain existing memory inspection/correction/deletion and disclose model context use.
- [ ] Run Swift tests/build and commit.

### Task 4: Integration verification

- [ ] Run relevant Python suites, Ruff, mypy, Swift build/tests and packaging/build gate.
- [ ] Self-review complete diff, record actual evidence and remaining live-runtime limits.
- [ ] Update checkboxes and write handoff. Record the actual authorized live walkthrough and its limits.

## Implementation evidence and scope updates

Tasks 1 and 2 share the same manager/store invariants and land together as one backend commit. Interrupted input/actions, restart, retry identity, tampering, privacy tightening during embeddings, edit/delete races, long requests, 2,004-message histories and durable legacy recovery have focused regression coverage. The final focused backend gate passed 207 tests; the later original-task anchor gate passed 64 tests. Ruff and mypy pass. A broad Python rerun is in progress.

Live testing uses an isolated memory root under `.superpowers/live-memory/data` and the owner's selected Gemini model. Same-chat recall after restart passed. Cross-chat recall initially failed, exposing the retired embedding model; after repair it recovered Cedar Lantern, Thursday, the exact checklist filename and no file creation from the original saved chat. UI temporary-cache hardening is still being verified.
