# Tasks and receipts checkpoint — 2026-10-26

Branch: `codex/desktop-tasks-receipts`; isolated checkout: `/Users/muhammadabdullah/Developer/ai-agent-desktop-tasks-receipts`.

This is an **unadvertised P2 foundation**, not completed WP2.1/WP2.2. No IPC handlers, capabilities, UI stubs, app launch, production stores, Keychain, provider network, push, or main merge were touched.

Implemented:

- Spec value types and ports; ContextVar identity propagates into worker threads and resets cleanly.
- Pure sanitized titles/counts/outcomes. Owner denials alone do not fail a task; disconnect is distinct from Stop.
- Private `SealedReceiptStore` over existing `SealedDocument`, per-task AAD and sealed index, strict typed field/enum decoder, nonnegative nested numeric validation, private modes, descriptor-relative enumeration/deletion, unknown future schema preservation. Binding H14 command cap is 8,000 and M12 receipt cap is 10,000; cross-volume refusal type reserved by M13.
- Thread-safe host recorder and lifecycle journal, one send lock/sequence per task across event families, task-event field filtering (plaintext outbox privacy), bounded entry admission, accurate dropped-op counts, late worker amendments, disk-failure retention, running-command interruption recovery and operation-tail reconciliation from the stored offset (64 MiB reader bound, task filtering, undo exclusion, plan-op deduplication, missing operations marked interrupted without fingerprinting). Startup loads in background with a `loading` state; empty tasks do not persist (M12).
- Basic sealed flush batching, queries and retention maintenance. `start()` is nonblocking; `wait_ready()` exists for read-side/test synchronization.

Tests were added before adapter/journal implementations. Initial collection failed for missing modules; added regression tests also reproduced three failures (future-schema overwrite/delete, negative nested numeric values, arbitrary task-event text) before correction.

Verification, from this checkout using `/Users/muhammadabdullah/Developer/Personal AI Agent/.venv/bin/python` because this worktree has no `.venv`:

- `-m pytest tests/unit/test_task_context.py tests/unit/test_receipt_store.py tests/unit/test_task_journal.py tests/unit/test_receipt_rules.py tests/unit/test_architecture_rules.py --no-cov -q` → **57 passed in 7.99s**.
- `-m ruff check` on every added source/test file → **All checks passed**.
- `-m mypy agent_host` → **Success: no issues found in 229 source files** (existing untyped-body note in `ipc/streaming.py:197`).
- Full pytest baseline/suite, Swift, live restart/kill behavior, Finder/Trash/TCC and device behavior were not run.

Required next package before any advertisement:

1. Wire source operation task tagging/offset API through the current runtime owner; it is not edited here. Operation-tail recovery now consumes the injected reader off-loop and audits ids/counts only. Expand direct/overwrite/cap recovery cases before advertising.
2. Integrate host recording at files/shell/notes sources; add host-only result stripping before model/history/IPC boundaries. Legacy permission/CU task approvals require root-coordinated outer wiring.
3. Complete persistence hardening: retry backoff/audit-once/save-failure problem, full batching time-bound tests, global cap eviction/unsupported-index policy, crash/index reconciliation/cap boundary tests, full saved/unsaved lifetime budgets, purge audit-failure policy, command history/delete epoch ports and queries.
4. Coordinate orchestrator begin/bind/announce/next_step/usage/error/finish, stop/disconnect reasons and composition with root and the orchestrator owner. Current public constructor matches spec §6.2.2 (`ipc_bridge`, `clock`, `audit_logger`, `store`, `retention`, optional `oplog_position`, `oplog_reader`, `undo_reporting=False`).
5. WP2.3 RPC/wire docs/Swift only after WP2.1/2.2 dependencies pass. Undo remains a separate package (WP2.4/2.5), with no new undo capability now.

Do not advertise `system.task_events`, `task.list`, `task.receipt` or `files.undo` from this checkpoint. Original audit history is untouched.

Second increment corrects the P1/P2 usage typing mismatch using a failing real `Usage.to_wire()` roundtrip: P1 includes `model` and `models: list[str]`. Receipt usage accepts the actual mapping shape with strict known-field validation. Batch recorder dirty counts now advance by the operation count. Recovery regression failed first with no reader call, then passed after offset reconciliation was added.
