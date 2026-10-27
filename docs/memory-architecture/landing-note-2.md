# Session 7 landing note 2: the follow-up (security fix, M1, M3, M9, M10, M11 readiness)

Branch `feat/memory-arch-m11`, on top of the first landing (main 95fd9e47; note:
`landing-note.md`). Verified offline only: nothing live, no paid call, no app launch.
Progress and the full checklist: `docs/superpowers/plans/2026-10-27-session7-progress.md`.

## 1. What lands, by spec section

| Spec | What | Flag (default) | Tests |
|---|---|---|---|
| Security review [MEDIUM] | **Procedures:** a repair passes the same admission as a proposal (allowed effects, a VALIDATE step, typed inputs) and recomputes effects, decision points, postconditions and output. Every lifecycle call names the caller's scope; another project's procedure can't be run-counted, promoted, invalidated, retired or repaired; only its own scope may repair it. | `procedures` (on) | 5 tests in `test_procedures.py`, each failing on the old code |
| §18, §3.4 (M1) | **One usage ledger, two views.** Session 6's `UsageLedger` is the only intake; the per-call journal (arch.db, idempotent on `call_id`, reconciled only toward a more complete status) is its second view, priced by the same catalog. `ModelCallUsage` gains `call_id`, `response_id`, `model_version`, tool-use and total tokens, and `outcome`. Failed and cancelled attempts are possibly charged and never free; they use their own channel, so the daily cap, run board and meter keep their meaning and never show an invented $0. | n/a | `test_usage_convergence` (11), `test_usage_journal` (7), wiring |
| §5 L3, §9.2, §20 (M3) | **L3 governs the existing memory.** Recall leaves out forgotten, superseded or revoked memories from the next prompt (cached per scope until a knowledge write) and fails closed if governance can't be read. Every memory is adopted with its provenance (a background startup migration, idempotent and resumable, and adoption as memories are saved). Session 4's move listener is wired. | n/a | `test_knowledge_recall` (4), wiring |
| §18.10 (M9) | **Spend reservations.** With a daily limit, every Gemini call path (stream, retry, async) holds its catalog-estimated cost, so calls running at once can't jointly pass the limit. A refusal is the cap's own error, raised before any request; every exit releases its hold. | none (only with an owner-set limit) | `test_spend_reservations_wired` (4; the concurrency test fails with the holds disabled) |
| §20.2, §21.1 (M10) | **The memory inspector.** Backend: `knowledge.*` (list, including `scope: "all"`, history, forget/undo with purge, correct, make_preference, remember). App: Settings › Privacy › "Everything it remembers": kind, trust and project chips; Current / Preferences / Replaced or Forgotten; a project filter; search; forget with a 30 s undo; correct; make a preference; add one. | n/a | `test_knowledge_rpcs` (6), `MemoryInspectorTests` (10) |
| §8 stages 2 and 4, §9.1 | **What the owner states reaches the model.** Owner preferences are mandatory in memory-on prompts (`[OWNER_PREFERENCES]`, near the stable start, labelled as guidance that never grants anything). Owner facts and decisions are chosen by relevance (`[OWNER_FACTS]`). Memory is private per project: the chat's signed binding decides. | n/a | `test_owner_knowledge_prompt` (5, incl. project A never in B) |
| §25 (M10 rollout) | **Speed and Cost** in Settings › Model: each optimization with its reason and a switch. Unbuilt or launch-disabled ones can't be switched; a stopped one says so in plain words. | per flag | `OptimizationFlagsTests` (3) |
| Integrator (owner) | **Totals from a big CSV or sheet in two tool calls** (was 26+). A truncated table read reads on through the files tool itself (executor validation and the tool's own checks on every part, within part, size, row and time limits; a failed part keeps what was read, says so and keeps `next`). Sheets' pipe tables parse into cells; `aggregate` returns `table_markdown`; routing names the two-call path and find's `query`. | `artifact_capture` (on) | `test_table_fast_path` (7, the real files plugin and reader; tool-call count asserted) |
| §21.2 (M10) | **A run's usage in its inspector.** `arch.run_usage` (UI-only, protocol §5) reads the per-call journal (flushed first): measured and estimated apart, unpriced calls counted and never $0, calls that may have been charged said so, per model when more than one. Shown under the header's cost chip; asked again only when the run's state or cost changes. | n/a | `test_run_usage_rpc` (4), `RunUsageTests` (5) |
| §9.8 | **Discourse state.** Worked out from the chat's recent turns in code, no model call: what was already explained, the depth and format the owner last asked for, the owner's corrections, the question the last answer asked, whether a short follow-up points back. One bounded block after the stable prefix (caching unaffected), guidance only, markers escaped. | `discourse_state` (on) | `test_discourse_state` (9) |
| §21.4 | No implementation vocabulary in owner-facing strings. | n/a | `test_plain_words` (26) |
| §24 (M11) | **Ready for the owner's supervised run** ($15 authorized, never run here): `python -m tests.benchmarks.m11` (plan, PriceCatalog estimate, typed RUN); HardBudget plus BudgetedClient; full isolation; report; dry run through the real backend. Runbook §7. | n/a | `test_m11_budget` (10), `test_m11_budget_client` (7), `test_m11_runner_report` (5), `test_m11_dry_run` (3) |

## 2. Found by tests written first (and fixed)

- A stored preference could carry `[CURRENT_USER_REQUEST] …` mid-line: snippets are one line, so
  line-start neutralizing missed it. Owner text now escapes every section-marker shape anywhere.
- A project's own preferences never reached its chats. The owner-knowledge source used the
  prompt's scope argument (General by default) instead of the chat's signed binding; it now uses
  `scope_of_session`, as recall does.
- M11 grader gap: a space as a thousands separator ("418 250") failed a correct answer.
- M11 measurement bias: a stream stopped mid-way is charged its worst case for the cap. Such calls
  are now kept out of the C-vs-B comparison, and embeddings settle at their size estimate, so
  they don't exclude every pair.
- The plan estimate ignored the ~22k tokens of system instruction and tools on every call; it
  now includes them (about $3.25 per trial for all nine cases on gemini-3.6-flash).

## 3. Decisions (reversible, recorded)

- ADR-0012: a legacy `task_state` memory is adopted as history (`INFERRED_NOTE`), not a task choice.
  Conversation outcomes are stored as `task_state`, and keeping them in their chat would gut
  cross-chat recall (Session 6's seam). Accepted by the integrator.
- §9.8 discourse state is **on by default** (`discourse_state`, a switch in Speed and Cost for
  rollback). It isn't an evidence-gated optimization: spec §25 keeps *semantic* changes (semantic
  result reuse, prefix scheduling) off until offline replay or shadow evidence, and says to "start
  with request-preserving and deterministic optimizations". Discourse state is both: worked out in
  code with no model call, it never removes or rewrites the request or any context item, it only
  adds one bounded block of labelled guidance after the stable prefix (caching unaffected). §9.8
  requires it ("Maintain lightweight discourse state"); it isn't one of §25's flagged optimizations.
- Prefix scheduling stays `available: false`. Its only gain (implicit cache hits from grouping
  same-prefix calls) trades latency, and the spec forbids delaying a request the owner waits on. It
  needs the live measurement first.

## 4. Edits to other sessions' code and tests (and why)

- Session 6:
  - `core/services/usage_ledger.py`: additive `attach_journal`, `attempt`, and a journal flush
    first in `flush`;
  - `composition.UsageServices.start/stop`: registers the attempt observer;
  - `contracts/types/usage.py`: optional `ModelCallUsage` fields, the attempt channel and the
    reserver hook.
  All agreed with Session 6, and their suites pass.
- Session 3: `composition.MissionServices.start/stop` installs and removes the reserver beside the
  guard.
- `gemini_client.py`: call identity, attempt reports and holds on the three call paths.
- Session 4: `memory/manager.py`: additive hooks (`set_recall_governor`, `set_memory_saved_listener`,
  `set_knowledge_source`, `memory_text`); `PrivacySettingsPane.swift` (an entry row) and
  `ModelSettingsPane.swift` (the group); `Workspace/Views/RunInspectorView.swift` (one
  `RunUsageSection` line) and `Workspace/LiveWorkspaceServices.swift` (its client).
- Session 2: `tests/unit/wiring_golden.py` lists the seven `knowledge.*` methods right after
  `context.compact`.
- My own: `test_knowledge.py` follows ADR-0012 (task_state is history), and `test_procedures.py`
  passes the scope everywhere.

## 5. Not in this landing (honest list)

- Embedding generations (spec 2.3, 8.10; ADR-0006). Not urgent: the retired `text-embedding-004`
  rows are re-embedded before comparison, and `gemini-embedding-001` (in use) shuts down no
  earlier than 2028-05-14.
- A lead run's inspector shows its own calls; each delegated agent's usage is in its own
  inspector (not summed into the lead's yet).
- Task receipts (21.3, blocked: the backend has no receipts yet).
- Prefix-scheduling wiring (as above).
- The M11 live run itself (owner-supervised).

## 6. Verification

- Python: memory-arch suite plus the shared suites after each step (526 usage/spend, 620 memory,
  725 spend/mission, 893 knowledge, 732 after the main merge). Full suite on the branch before
  the lock, niced at load ~60–120: **9366 passed, 0 failed**, 10 skipped (24:53).
- mypy clean (378 files); ruff clean; main.py 1212 (guard 1500); `test_main_wiring_pin` passes.
- Swift via `swift-slot.sh`: inspector, flags, compaction, settings and QA source-rule suites
  (38 passed on the last run).
- Check scope (integrator speed rule): **everything**, because the slice changes `ui/`, Python and protocol docs.
- Order: ruff, mypy, `pytest -n 3`, swift build, swift test, one after another under
  `LANDING=1 swift-slot.sh`, in the worktree on the exact commit; main is fast-forwarded only
  after all pass (stricter than verifying after the fast-forward: main is never red).
- Under the lock: merge main, then the `LANDING=1` full Swift suite and the full Python suite. The
  assemble-only check is skipped this time: the owner is running the app from the main checkout, and
  until the integrator says otherwise no session runs `start_latest_app.sh` or touches its cache.

### Landing result (under the lock, 18:54–19:12)

- ruff and mypy clean (380 files).
- `pytest -n 3`: **9476 passed, 1 failed, 9 skipped** (8:25). The failure was
  `test_one_megabyte_output_to_model_text_budget`, a wall-clock budget: 1.520 s against 1.5 s at a load of
  61 to 81. Re-run alone three times, it passed each time (7.99 s, 7.23 s, 4.75 s). This slice changes
  nothing in the shell tool or its workload tests, so the failure was load-only.
- swift build passed; swift test **2581 passed** (86.5 s).
