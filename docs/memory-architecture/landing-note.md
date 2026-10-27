# Session 7 landing note: Adaptive Memory and Execution Architecture (first landing)

Branch `feat/memory-architecture`. Spec: `~/Developer/agent-briefs/session7-brief.md` (v0.3).
Progress and full checklist: `docs/superpowers/plans/2026-10-27-session7-progress.md` (this note and
that file agree; where a row says *in progress*, it is not claimed here). Everything was verified
offline only: no app launch, no live or paid model call.

## 1. What lands, by spec section

| Spec | What | Flag (default) | Tests |
|---|---|---|---|
| §3.1a/c, §8.1–8.2, §8.6 | **ContextAssembler (L1).** The prompt is built from reasoned items (mandatory, active dependency, direct evidence, continuation, optional), the stable parts first, the owner's words whole (no more 4,000 or 6,000+1,800 character cuts), quoted text fenced so it can't pose as a section. A manifest per prompt (`context.manifest`, UI-only). | `structured_context` (on) | test_context_assembler (10), test_prompt_preservation (14), test_assembler_integration (2), test_memory_arch_wiring |
| §3.1g | **Oversize prompts are refused, never truncated.** The refusal gives the tokens needed against the model's real input limit (from the capability registry), says nothing was shortened, and lists ways forward: start a new chat, split it into parts, attach fewer or smaller files, or pick a model that reads more at once. | n/a (always) | `mandatory_context_too_large_for_the_model_is_refused_not_truncated`, `capacity_compaction_and_mandatory_context_too_large` |
| §6.3–6.5, §5.L4 | **ArchStore**: one SQLite file in the always-blocked memory root, AES-256-GCM per row (purpose key `memory-arch` from the Keychain master key), AAD bound to `table:row_id`, 0600/0700, `secure_delete`, CAS versions, content-addressed evidence per scope. | n/a | test_arch_store (18), test_record_codec (5) |
| §7, §3.2g, §7.4, §7.7 | **Gemini continuation codec + capability registry.** The native history round-trips byte for byte with thought signatures. A model or provider change starts a new continuation. No dummy signature is ever produced. | n/a | test_gemini_continuation (9) |
| §11, §5.L2, §16.3 | **Durable runs (L2).** A working run comes back after the app closes, STOPPED (never paused), with its exact history, checkpoints, attempts, chat, lead and background flag, so Resume and rewind work. Nothing about access comes back. Intent revision fences every dispatch. | `durable_runs` (on) | test_run_durability (9), test_durable_runs_e2e (2) |
| §11.2–11.5 | **Effect journal.** Intent is recorded before an effect and the receipt after. An effect in flight at a crash is INDETERMINATE and its first identical repeat is held once. A broken store never blocks a permitted effect. | `durable_runs` (on) | test_effect_journal (7) |
| §12 | **Artifact dataflow.** Large tables read by `files` stay exact artifacts. The `artifact` tool (schema-validated, behind the executor) filters, joins, aggregates, diffs, patches and renders in code, and saves the exact table to Notes. Every source is re-checked against the live folder grants on every load. | `artifact_capture` (on) | test_table_ops (15), test_artifact_tool (8), test_security_review_fixes |
| §13, §16 | **Typed plans.** 12 operations. Conservative rewrites (filter pushdown with the join-side guard, shared subexpressions, one semantic call per distinct value). Revision fence before every effect. | `incremental_recompute` (on) | test_plans (11, incl. a 300-input property test) |
| §14 | **Exact-contract semantic reuse** with dependency invalidation (transitive, `scope-any` when the dependency list is incomplete). | `semantic_reuse` (**off: disabled pending evidence**) | test_semantic_reuse (9) |
| §15 | **Procedures.** CANDIDATE → VALIDATING → ACTIVE → INVALIDATED → REPAIRING/RETIRED. Promotion needs 3 validated runs on distinct inputs and amortization. Judgment calls are always fresh. Publishing goes through Session 2's review. | `procedures` (on) | test_procedures (9) |
| §10 | **Adaptive compaction (structural).** Finished tool results become exact archive references with a shape. Model turns, instructions, steering, pending calls, undo tokens and the newest exchanges are untouched. Net-benefit economics include the lost cache. A race always discards. Crash-safe. No summaries (ADR-0005). | `adaptive_compaction` (on) | test_compaction (13), test_compaction_e2e (1) |
| Owner ruling | **Compaction in the app** (§2 below). | `adaptive_compaction` (on) | `compact_now_schedules_a_running_task_or_freshens_an_idle_chat`, Swift ContextCompactionTests (10) |
| §18.1–18.4 | **One PriceCatalog.** Decimal money, dated rate versions (Argon from 2026-12-01; 3.6/3.8 Flash from 2027-01-01), unknown models at the highest rates and labelled estimates. `core/mission/pricing.call_cost` is now its facade, so Session 3's exact values are unchanged. | n/a | test_price_catalog (17), test_usage_normalize (7); Session 3's pricing tests unchanged |
| §25 | **Flags.** 9 flags, `arch.flags`/`arch.flags_set` (UI-only), env force-off (`AI_AGENT_ARCH_DISABLE`), a per-process circuit breaker. An optimization with no code path is `available: false` and can't be turned on. | see §3 | `flags_rpc_lists_and_sets_and_env_forces_off`, `test_optimizations_not_built_yet_read_off_and_cannot_be_turned_on` |

Also on the branch, **tested but not wired** (no app path calls them yet; not claimed as shipped):
KnowledgeService (L3, 12 tests), Retriever (11), SpendReservations (10), ExecutionScheduler (7).

## 2. The owner's compaction ask, reachable in the app

"auto agent compaction (and force compaction by the user if needed)":
- **Automatic.** Before each continuation of a long prompt or run, the orchestrator asks the
  compactor. When it archives, the backend sends `context.compacted` (counts and ids only), and the
  chat timeline shows an event node: *"Stored 3 finished results to keep this task light. The agent
  can read them back."* A run's board card gets the same status line. The model reads any of them back
  with `artifact action=read_archived`.
- **Forced.** *Compact Now* is `/compact` in the composer and a pinned palette row (both shown only
  when the backend lists `context.compact`). A running task compacts at its next step (economics
  skipped, protections never), and the marker then reads *"Compacted as you asked: …"*. An idle chat
  starts a fresh context window from its next message, and earlier messages stay in the chat. The
  toast shows the backend's note, or its refusal ("That chat has nothing to compact yet.", "That
  task isn't running right now.", "Compaction is turned off right now."). When the owner asked and
  nothing could be stored, the timeline says why (for example "Nothing to compact yet: this task has
  no finished results to store." or "Nothing compacted: this is a temporary chat, so nothing is
  stored."). A press belongs to that prompt only, so a resumed run never compacts by surprise.
- A temporary chat (memory off or ephemeral) never writes an archive.
- Wire contract: `docs/memory-architecture/protocol.md` §3.

Settings › Privacy › "Sent to Gemini" now also says (owner ruling; checked against the Gemini
caching page of 2026-10-23 and the Gemini API terms of 2026-04-28):
- repeated opening text may be cached by Google and billed at a lower rate (no off switch in the app);
- with a paid key Google keeps prompts and answers for a limited time only for misuse and legal duties,
  and doesn't use them to improve its products;
- finished results in long tasks stay on this Mac, encrypted, and are sent again only if read back.

## 3. Flags and their defaults

| Flag | Default | Note |
|---|---|---|
| `structured_context` | on | |
| `adaptive_compaction` | on | structural only |
| `procedures` | on | |
| `incremental_recompute` | on | |
| `artifact_capture` | on | never for a temporary chat |
| `durable_runs` | on | |
| `semantic_reuse` | **off** | disabled pending evidence (spec §24/§25; live evaluation has no budget, ADR-0011) |
| `provider_caching` | off, `available: false` | explicit caching isn't built. Gemini's implicit caching applies on its own and is measured. |
| `prefix_scheduling` | off, `available: false` | the scheduler is not wired (M9) |

## 4. Security-review findings (each test failed before its fix)

| Finding | Fix | Test | Commit |
|---|---|---|---|
| A join could build an unbounded row set | refused before building, at the row cap | `test_a_join_that_would_explode_is_refused_before_it_builds_rows` | 256860ea |
| `1e100000` parsed as a number (Decimal blow-up in render/sum) | exponents beyond ±100 stay text | `test_huge_exponents_are_text_not_numbers` | 256860ea |
| A captured or derived table stayed readable after its folder grant was removed | every load re-checks every source through the live files plugin; derived, joined and plan outputs inherit sources | `test_a_captured_table_is_unreadable_once_its_folder_grant_is_gone`, `test_a_join_carries_both_sides_sources_so_either_revocation_blocks_it`, `test_plan_outputs_inherit_their_sources_and_lock_when_access_goes` | 256860ea |
| A temporary chat wrote captured tables or archives to disk | capture and archiving check the prompt's memory mode | `test_a_temporary_chat_never_writes_a_captured_table_to_disk`, `test_a_temporary_chat_never_archives_for_compaction` | 256860ea |
| Follow-up: only absolute-looking sources were checked | every source is checked | `test_every_source_is_checked_not_only_absolute_looking_ones` | fa32a2d5 |
| Follow-up: the raw path was stored | the resolved path is stored; an unresolvable one isn't captured | `test_capture_stores_the_resolved_path_and_refuses_what_it_cant_resolve` | fa32a2d5 |
| Follow-up: a request's mode could override a temporary chat's | the strictest of the request mode and the stored chat mode decides | `test_the_strictest_of_the_request_and_the_chat_mode_decides` (4 cases) | fa32a2d5 |

Found while preparing this landing (each fixed with a regression check):
- a committed test imported an untracked module (bf88a576);
- 11 mypy errors in this branch's code (dbf8a647);
- two flags claimed optimizations that weren't running (the flags test, which failed first);
- ADR-0005 claimed a summary method that was never built (corrected).

## 5. Seams with other sessions

| Session | Seam | Evidence |
|---|---|---|
| 1 | Durable runs extend RunControl/RunManager additively (checkpoint hook, `on_finish`, `restore`, intent revision). Reviewed by Session 1; their review points are fixed (`lead_session` restored, `background` carried, imports at module level, `RESUME_TEXT` kept). Steering reaches the model verbatim. | `a_run_task_and_its_steering_note_reach_the_model_verbatim`, `a_restored_chat_delegated_background_run_keeps_its_lead_and_inbox`; Session 1 suites green |
| 3 | `call_cost` is a facade over the PriceCatalog (same signature, same values, unknown models at the highest rates). | Session 3's pricing and spend tests unchanged and green |
| 4 | Project instructions appear exactly once and are recorded as mandatory; scopes use `MemoryScope.wire`. | `project_instructions_appear_exactly_once_and_are_recorded` |
| 6 | Speculative recall and the recall-at-Send gate. `call_cost` keeps Session 6's cached-rate and estimate semantics through the catalog. Context notes route per prompt like Session 6's pause notes (parallel chats). | `test_prepared_recall_reaches_the_structured_prompt_once_with_no_second_embedding`; Session 6's suites green after the merge (recall-at-Send gate, re-measured 2026-10-27 14:22 at 1-minute load average 167–179: 321 ms unprepared vs 23 ms prepared at 300 ms embedding latency; Session 6 measured 16 ms on a quieter machine and re-runs its gates on main after this lands); Swift `aMarkerGoesIntoItsOwnChatNeverTheOneOnScreen` |

## 6. Edits to other sessions' tests (and why)

- `tests/unit/test_memory_manager.py`: the recent window is now fixed per 20-message epoch (stable
  prefixes for caching), so 20 filler turns, not 10, push the target out. Tightened: asserts exactly
  which turns are in the window (9–19) and that all 42 messages are still stored.
- `tests/unit/test_lead_and_workers.py`: `request_of` reads the request from the fenced
  `[CURRENT_USER_REQUEST]` block (the request is no longer repeated as an unfinished one).
- `tests/unit/test_purpose_keys.py`: 14 purposes (adds `memory-arch`).
- `tests/regression/test_ui_only_methods_unreachable.py`: `context.*` and `arch.*` are UI-only.
- `tests/unit/test_mission_restart.py` (Session 3's landing 1): its scripted model found the task by
  the old `event=request:` anchor; it now reads `[CURRENT_USER_REQUEST]` first, the same change as
  `test_lead_and_workers.py`, and still understands the old anchor.
- `tests/unit/test_speculative_recall.py` (Session 6, agreed with them): the embedding cost is
  0.20e-6 per token, not 0.15e-6. `gemini-embedding-001` isn't on Google's pricing page of
  2026-10-27, so the catalog prices it at the highest listed embedding rate, marked estimated.

## 7. Shared files touched

`composition.py` (all wiring through `build_memory_architecture`); `main.py` (2 lines, 1488 lines
total, under the 1,500 guard); `core/orchestrator.py`; `core/runs/{control,run_manager}.py`;
`memory/{context_compose,manager,purpose_keys}.py`; `tools/executor.py` (`set_hooks`);
`system_prompt.py` (`artifact` routing); `adapters/tools/manage_notes/handler.py` (`from_artifact`);
`core/mission/pricing.py` (facade); app: `IPCClient.swift` (router), `TimelineModel.swift`,
`ComposerModel.swift`, `ComposerView.swift`, `MainInputAreaView.swift`, `PaletteLiveCatalog.swift`,
`PaletteLiveHost.swift`. Session 6's ledger is not touched (M1 merges with it after it lands).

## 8. Not in this landing (honest list)

M1 usage-ledger merge with Session 6 (and reservations wiring); M3 knowledge and retrieval in prompts,
legacy migration and embedding generations; M9 scheduler wiring; M10 memory inspector, run-inspector
sections, receipt usage and Settings › Privacy "What's sent to Gemini"; M11 evaluation fixtures,
benchmark runner (live part blocked, ADR-0011) and the cost/quality report. Model-written summary
compaction is not implemented (blocked on live evaluation).

## 9. Verification

Before the lock (branch at 46c5f2b7, main merged through Session 6 at 62b03168):
- Python full suite (niced, load ~140–180): 9115 passed, 4 failed. Of those, the redesign-protocol
  list-order test was a merge slip, now fixed (249 doc and UI-only tests pass); the 3 shell-workload
  tests pass alone (7.6 s at load 114), so they were load.
- Touched suites after the merge: 713 passed (memory-arch plus Session 6, 3 and 1 suites); after the
  last fixes, memory-arch plus the architecture rules: 353 passed. `mypy agent_host` clean
  (364 files), `ruff` clean, `main.py` 1495 lines (guard 1500).
- Swift via `swift-slot.sh`: the merged suites passed (107; Session 6's timing gates skip outside
  `AI_AGENT_PERF_GATE=1`). Session 6's chat performance gate run alone at high load: 5 of 6 passed;
  `switchingChatsTakesUnder100Milliseconds` worst 136 ms vs 100 ms (per-switch CPU 0.4–6 ms). This
  branch adds one empty loop on that path. A/B at equal load (1-minute load 22–29, back to back,
  only this branch's UI files swapped): baseline (main 62b03168 UI) passed 6/6, worst switch 93.1 ms,
  streaming CPU p95 1.77–2.02 ms; this branch passed 6/6, worst 84.0 ms, CPU p95 1.22–1.47 ms. No
  regression; the earlier misses were load.
- Under the lock: merge main again, the landing check (`LANDING=1` full Swift, full Python), then
  fast-forward.
