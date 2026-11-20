# Session 7 progress: Adaptive Memory and Execution Architecture v0.3

Durable progress document (spec §26). Another agent can resume from here without the chat.

- Spec (binding): `~/Developer/agent-briefs/session7-brief.md`. Launch rules: `~/Developer/agent-briefs/session7-launch.md`.
- Branch `feat/memory-architecture`, worktree `~/Developer/ai-agent-memory-arch`, base `main@0b546522`.
- Plan: `docs/memory-architecture/integration-plan.md`. ADRs: `docs/memory-architecture/adr/`.
- Integrator: `personal-ai-agent-da` (answers for the owner). Peers: Session 1 `personal-ai-agent-4b`,
  Session 3 `personal-ai-agent-34`, Session 4 `personal-ai-agent-aa`, Session 5 `personal-ai-agent-59`,
  Session 6 `Session 6 desktop perf`.
- Tests run in the worktree with its own 3.13 `.venv` (`poetry run pytest`; rebuilt 2026-10-27 after it went missing).
  Swift: only through `~/Developer/agent-briefs/swift-slot.sh` (integrator memory rule); no full Swift suite pre-lock.

Status labels: **planned**, **in progress**, **completed** (code on branch), **tested** (code + passing
tests), **landed** (on `main`, verified), **disabled pending evidence** (fully implemented behind its flag,
off until the evidence the spec requires exists), **blocked** (genuinely blocked; reason given).

## Owner and peer rulings received

| Date | From | Ruling | Effect |
|---|---|---|---|
| 2026-10-27 | Integrator (owner) | Privacy is flexible: the paid key means no training; provider-side caching, retention and data at Google are allowed when they improve speed, cost or quality. Document what is sent in Settings › Privacy ("What's sent to Gemini"), with a toggle where reasonable. CLAUDE.md security invariants bind fully. | Provider caching policy ON; Privacy disclosure required (M10). |
| 2026-10-27 | Integrator (owner) | Ship complete, offline-verified features; keep "disabled pending" to what the spec's quality-evidence gates genuinely require (live paid evaluation). | Deterministic and request-preserving optimizations default ON. |
| 2026-10-27 | Session 3 | 7 spend invariants (cap off by default; guard before every call on 3 paths; unknown = highest rates; refusal reasons; local-midnight rollover; numbers-only wire; delegation reads `RunSnapshot.cost_usd` float). Reservations: release/settle on every exit path, clear at rollover, fail-safe. | Pinned by tests in M1/M9. |
| 2026-10-27 | Session 4 | Seam: Session 4 owns `ProjectId`, `MemoryScope` (`contracts/types/projects.py`, `.wire` = `general` / `project:<id>`, `.readable()`), `SessionRecord.project_id`, sidebar, `search_past_chats`, project instructions. Session 7 owns memory semantics and the memory inspector. | All L2–L4 rows carry `MemoryScope.wire`; reads filter by `readable()` before ranking. |
| 2026-10-27 | Session 6 | Extend its ledger: optional `ModelCallUsage` fields OK; per-call journal fed by an observer (memory-only under a lock, async flush); `call_cost` keeps its signature; keep `CACHED_PRICES_AS_OF` and unknown-model rule; Swift `UsageTotals` fields optional. Lands within the hour. | M1 starts on top of Session 6's merge. |

## Checklist: every section of the spec

### §1 Product objective
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 1.1 | Minimize all-in cost per correctly completed task subject to quality/security; never a weighted score trading quality for money | in progress | net-benefit gates, never a weighted score: compaction (`Economics`, test_compaction), procedures (amortization, test_procedures); `policy.py` summary in M11 |
| 1.2 | Preserve selected model, effort, full prompts, evidence, quality, security/approval/privacy/undo, responsiveness | in progress | §3 rows; compaction makes no model call; undo tokens kept verbatim |
| 1.3 | Accept large messy prompts; efficiency never depends on concise prompts | tested | test_prompt_preservation (40k-char messy prompt byte-exact, negations, several unfinished requests) |
| 1.4 | 12 cooperating services around 4 layers (not 12 layers) | completed | integration-plan §2 |
| 1.5 | 70 % (C vs B) is a target to measure, never assumed; no hardcoded projected savings in code/UI/pricing/reports | tested | M11 report labels projections as modeled with assumptions; no savings figure appears in code, UI or prices (test_m11_runner_report) |

### §2 Existing application context
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 2.1 | Verify architecture facts against the repo | completed | integration-plan §1 |
| 2.2 | Address separate price tables (unify) | tested | `core/mission/pricing.call_cost` is a facade over the one `PriceCatalog`; Session 3's exact-value tests pass unchanged |
| 2.3 | Address the retired embedding model in long-term memory | completed | stale-generation rows lexical-only on the prompt path and re-embedded by the bounded background pass through recall's gates; `gemini-embedding-001` earliest shutdown 2028-05-14 (ADR-0006) |
| 2.4 | Do not rebuild runs, approvals, skills, receipts, Mission Control, VM | tested | additive seams only: RunManager/RunControl durable hooks (Session 1 reviewed), executor `set_hooks`; their suites stay green |
| 2.5 | Do not add: web UI, study mode, scheduled routines/triggers, default spend cap, auto-archiving, global access mode, provider migration/orchestration rewrite | in progress | none added (reviewed each milestone). Compaction stores a running task's finished tool results only; chats are never archived |
| 2.6 | Internal maintenance driven by run events is allowed, never user-facing scheduling | in progress | re-embedding pass built (ADR-0006, bounded, through recall's gates); M7 reuse refresh stays off with its flag |

### §3 Non-negotiable invariants (code-level contracts + regression tests)
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 3.1a | Complete original user message preserved; optimizer never summarizes/rewrites/truncates/paraphrases it | tested | `tests/unit/memory_arch/test_prompt_preservation.py` (40k-char messy prompt byte-exact) |
| 3.1b | Every new natural-language request interpreted by the selected model | tested | The selected model sees the original request even on a one-call turn. The recording-provider budget test counts generations. Semantic reuse is limited to intermediate results and gated per family. |
| 3.1c | Active task prompts and steering verbatim in model-visible context or verified continuation | tested | stored request no longer cut (6,000+1,800), replay no longer cut (4,000); fenced, marker-neutralized; current request not duplicated |
| 3.1d | Compaction never silently replaces active instructions with a lossy summary | tested | structural only (tool-result stubs, never summaries); model turns, instructions and steering untouched: `old_finished_results_are_archived_exactly_and_everything_protected_stays` |
| 3.1e | Archiving a prompt ≠ the model still has it | tested | stub names the id and `artifact action=read_archived`; `finished_results_are_archived_and_read_back_exactly` (e2e), `rehydrate_restores_the_originals_exactly`; the app shows the marker |
| 3.1f | Security redactions stay security behavior | completed | the archive stores only what was already in model-visible history (post-redaction); no dedicated test yet |
| 3.1g | Oversize prompt: never truncate; surface the limitation; only an evaluated full-coverage strategy | tested | `ContextTooLarge` + plain-words refusal in `process_prompt`; request closed so it isn't replayed |
| 3.2a | Preserve provider, model snapshot, reasoning config | tested | Continuation stamps reject a different provider or model. The adapter records the provider-reported model version with usage (test_gemini_continuation, test_usage_convergence), and reuse invalidates on an effort or version change (test_semantic_reuse). |
| 3.2b | No cheaper-model routing for planning/validation/compaction/synthesis | in progress | compaction makes no model call; plan semantic steps use the run's `ModelConfig`; test pending in M1 |
| 3.2c | Deterministic code only for mechanical work | tested | test_table_ops, test_plans (exact Decimal, joins, nulls) |
| 3.2d | Embeddings find candidates only; never judgment, never exclude mandatory evidence | tested | outage and slow-query fallback to lexical ranking wired in `_retrieve_semantic_hits` (`test_embedding_generations`); retrieval service (M3) on main |
| 3.2e | No output-limit reductions that truncate | completed | nothing lowers an output limit: reservations hold room or refuse, BudgetedClient refuses rather than shrink a request (test_spend_reservations_wired, test_m11_budget_client) |
| 3.2f | Model version changes are explicit configuration changes | in progress | The registry records capabilities, the journal records the observed version, and alias drift invalidates reuse. The owner’s selection may refer to a provider-managed alias. |
| 3.2g | Preserve native continuation objects; never fabricate/decode/rewrite/expose hidden reasoning | tested | test_gemini_continuation; wired: durable runs restore the exact native history (test_run_durability) |
| 3.2h | Measure outcomes, not just effort parity | in progress | M11 graders compare outcomes in test_m11_runner_report. Live comparative outcomes await the owner-supervised run. |
| 3.3a | Model untrusted; memory/procedures/approvals create no authority | in progress | `document_instructions_are_data_never_policy`, `malicious_instructions_in_stored_text_stay_data`, `procedures_stay_in_their_project_and_publishing_needs_review` |
| 3.3b | Every effect through the executor + current authorization | tested | `run_effects_are_journaled_through_the_executor`, test_effect_journal; artifact tool registered behind the executor (schema-validated) |
| 3.3c | Revocation affects retrieval, reuse, execution, delivery | tested | artifacts re-check every source (test_security_review_fixes), reuse `a_deleted_or_revoked_source_invalidates_what_it_supported`, knowledge `revoking_a_scope_hides_its_records_and_invalidates_reuse`; retrieval wiring M3 |
| 3.3d | No reuse of expired approvals or one-time host tickets | completed | restored runs come back STOPPED with no approvals or grants; cards are asked again (ADR-0010, test_run_durability) |
| 3.3e | Preserve Touch ID, deadlines, audit, undo | tested | approval/Touch ID/audit paths untouched; `results_holding_undo_tokens_stay_verbatim_for_rewind` |
| 3.3f | Persisted task state never re-enables access that resets on relaunch | completed | `RunDurableState` holds no grants or approvals; restored runs come back STOPPED and ask again |
| 3.4a | Distinguish user requests, runs, nodes, HTTP requests, billed operations | tested | journal entries carry call_id (per HTTP attempt), request, run, session and BilledOperation (test_usage_journal) |
| 3.4b | Include maintenance, validation, retries, failed charged attempts, speculative work | tested | every try is a call_id; failed/cancelled attempts recorded possibly charged (test_usage_convergence); maintenance ops billed (`test_maintenance_operations_are_billed_like_any_other`) |
| 3.4c | Missing usage = unknown, never zero | tested | attempts are UNKNOWN and kept out of the meter's dollars (`test_a_failed_attempt_is_possibly_charged_and_never_shown_as_free`) |
| 3.4d | Latency/payload/HTTP-count wins are not bill wins | tested | The M11 report uses cost and quality per case and separates measured spend from modeled projections (test_m11_runner_report). |
| 3.4e | Response IDs / artifact refs do not make processing free | completed | The ledger prices calls using reported tokens and retains possibly charged attempts. See ADR-0003 and test_usage_convergence. |
| 3.4f | Never multiply independent savings percentages | tested | the report shows paired ratios per family, never a product of savings (test_m11_runner_report) |

### §4 Repository discovery and first deliverable
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 4.1 | Read repo instructions | completed | CLAUDE.md, parallel-sessions plan |
| 4.2 | Inspect model adapter + actual endpoint | completed | integration-plan §1.1 (GenerateContent, google-genai 1.62.0) |
| 4.3 | Trace one run end to end | completed | integration-plan §1.1 |
| 4.4 | Locate memory, checkpoints, blackboard, encryption/Keychain, audit, approvals, price tables, retries, embeddings, SwiftUI run/usage models | completed | integration-plan §1.2 |
| 4.5 | Identify extendable contracts | completed | integration-plan §2 |
| 4.6 | Implemented / partial / absent recorded separately | completed | integration-plan §1.2 |
| 4.7 | Baseline tests + environment | in progress | targeted 60 passed; full baseline below |
| 4.8 | Repository-specific plan: per milestone reuse, interfaces/migrations, deps, behavior, acceptance, rollback, open decisions | completed | integration-plan §3 |
| 4.9 | Reversible choices; never silently loosen security | in progress | ADRs |

### §5 Four memory layers
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 5.L1 | Active Context: built per decision, traceable, token-counted, stable prefixes, each item has a reason (mandatory/active dependency/direct evidence/continuation/optional) | tested | ContextAssembler wired in `process_prompt`; manifest per prompt (`context.manifest`); test_context_assembler, test_assembler_integration |
| 5.L2 | Durable Task State with all 15 listed fields; structured, versioned, transactional; facts vs hypotheses vs decisions vs incomplete work; rewindable vs irreversible history | in progress | `TaskCheckpoint` (28 fields incl. `StatementKind` fact/hypothesis/decision/assumption/question/constraint), CAS-versioned; runs persist history, checkpoints, attempts, intent revision, pending calls (test_run_durability); statements filled in M3 |
| 5.L2r | Rewind never erases bills, audit events or completed external effects | in progress | effect journal is append-only and `committed_ones_are_never_redone`; bills: M1 |
| 5.L3 | Knowledge + reusable work, 8 record types, 9 required properties each | tested | KnowledgeService wired: every existing memory has a sidecar (migration + adoption as saved); recall honours its state (test_knowledge_recall) |
| 5.L3a | No guess → owner preference; no document instruction → policy; supersede obsolete records | tested | adoption maps trust from recorded flags only; past requests are history, never a preference (`test_a_past_request_is_history_never_a_preference`); supersede/forget honoured by recall |
| 5.L4 | Exact evidence archive, content-addressed, scoped, immutable in normal operation; deletion/retention defined; IDs ≠ knowledge of content | tested | test_arch_store (content-addressed per scope, forget/re-put, AAD binding); compaction archives into it |

### §6 Data contracts and storage
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 6.1 | 14 logical contracts (reuse existing ports) | completed | `contracts/ports/memory_arch.py`, `contracts/ports/run_durability.py` |
| 6.2 | Core records: RunIdentity, SourceReference, MemoryRecord, ExecutionNode, SemanticResult, Procedure with all listed fields | tested | `contracts/types/memory_arch.py`; test_record_codec |
| 6.3 | One transactional SQLite strategy; no Redis/remote vector DB/broker | tested | `adapters/storage/arch_store.py`, `test_arch_store.py` |
| 6.4 | Indexes, temp files, journals, backups follow storage security | tested | 0600/0700, AES-GCM with row-bound AAD, secure_delete, WAL checked for plaintext |
| 6.5 | Transactions, event sequence numbers, optimistic versions; never hold a write transaction across a network call | tested | `checkpoint_commits_are_compare_and_swap`, `a_concurrent_writer_is_fenced_and_the_retry_uses_the_new_version`; persistence runs off the loop (durable pump) |

### §7 Model provider capabilities
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 7.1 | Gemini first; actual endpoint and SDK version | completed | GenerateContent, google-genai 1.62.0 |
| 7.2 | Capability record with all 15 fields | tested | `adapters/llm/gemini_capabilities.py`; used for the context limit |
| 7.3 | Documentation and verification dates pinned | completed | `DocRef`s in the registry; `agent_host/adapters/llm/gemini_capabilities.py` |
| 7.4 | Thought signatures + response structure preserved exactly; never flatten to text history | tested | durable runs keep the native history across restart (`a_restart_restores_the_exact_native_history_and_attempts`) |
| 7.5 | OpenAI/Anthropic adapters: not present → marked unsupported, no compatibility claimed from mocks | tested | `UNSUPPORTED_PROVIDERS` |
| 7.6 | No generic summary-string interface discarding provider objects | tested | compaction rewrites only function_response payloads; native model parts untouched (test_compaction) |
| 7.7 | Provider/model change starts a new continuation; never pass another provider's opaque objects | tested | `model_or_provider_change_starts_a_new_continuation`, `a_different_model_never_reuses_the_stored_continuation` |
| 7.8 | No managed-agent migration for compaction | completed | ADR-0002 |

### §8 Context assembly and retrieval
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 8.1 | Manifest: items+reasons, source versions, mandatory constraints, native deps, token estimate+uncertainty, omitted items+why, evidence gaps, cache-prefix identity, policy version | tested | `core/context/assembler.py`; stored per prompt (`context.manifest`) |
| 8.2 | Layout A–E without reordering roles/chronology/tool pairs | tested | structured layout; selection by priority, output in source order |
| 8.3 | Volatile values out of stable prefixes | tested | `cache_prefix_identity_covers_only_the_stable_sections`, `consecutive_prompts_share_a_growing_prefix`; owner preferences sit in the stable start |
| 8.4 | Stable checkpoint epoch + appended deltas; validated rollover only | in progress | `epoch_window` + owner window floor (Compact Now on an idle chat); `consecutive_prompts_share_a_growing_prefix` |
| 8.5 | Retrieval pipeline 1–8 | tested | RetrievalService chooses owner facts per prompt (`test_an_owner_fact_is_evidence_chosen_by_relevance`); legacy recall governed by L3 |
| 8.6 | Token/evidence budgeting, not universal top-k | tested | `ContextPolicy` budgets |
| 8.7 | Exhaustive tasks: full enumeration or explicit coverage | in progress | `an_exhaustive_request_enumerates_and_says_when_it_doesnt_fit` (retrieval); artifacts report completeness |
| 8.8 | Enough original material for nuance; IDs/summaries ≠ evidence | in progress | retrieval returns record text + supporting records; M3 wiring |
| 8.9 | Incomplete retrieval marked and expanded/fallback | in progress | The manifest records gaps and the retrieval service has a lexical fallback. Budget and excerpt regressions in test_prompt_budget cover preservation of otherwise-lost recalled evidence. |
| 8.10 | Embedding migration: provider/model/dims/generation tracked, never mix, lexical during migration, incremental resumable costed rebuild, eval before promotion, no re-embedding unchanged content | completed (running the promotion eval waits for the owner: paid) | row labels = generation; `memory/generations.py`; `retriever.rank_lexical`; held and reported embedding calls; `core/knowledge/embedding_eval.py` gate; tests `test_embedding_generations` (7), `test_embedding_accounting` (5), `test_embedding_eval` (5) |

### §9 Dynamic behavior without repetitive answers
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 9.1 | A stable preference persists until corrected | tested | owner preferences are mandatory in every memory-on prompt until forgotten or corrected (test_owner_knowledge_prompt) |
| 9.2 | Task-specific choice never becomes global preference | tested | `test_a_past_request_is_history_never_a_preference`; only the owner makes a preference (test_knowledge_rpcs) |
| 9.3 | Verified intermediate results reusable under contract | disabled pending evidence | exact-contract reuse tested (test_semantic_reuse); flag `semantic_reuse` off until M11 evidence (ADR-0007) |
| 9.4 | Final answers never replayed for similar prompts | completed | SemanticResultService supports validated intermediate results only. Chat always invokes its selected model. |
| 9.5 | Exact delivery retry allowed | in progress | The current transport prioritizes persisted chat history and retires live delivery frames. The superseded acknowledgement journal is removed (test_outbox_no_journal). |
| 9.6 | Fresh interpretation per new task, folded into first semantic call (no router call) | tested | test_prompt_budget counts one generation for an ordinary direct answer. Explicit freshness intent may cause a later audit. |
| 9.7 | Fresh synthesis when interpretation is needed; receipts/exports need no extra model call | planned | M4 |
| 9.8 | Discourse state (explained, depth/format, corrections, referent) | completed | `core/context/discourse.py`, composer block after the stable prefix, flag `discourse_state`; `test_discourse_state` (9) |
| 9.9 | No randomness/synonyms/temperature to fake novelty | planned | test |
| 9.10 | Reconsider / alternatives / verify / Best-of-N bypass reuse | tested | `independent_reconsideration_bypasses_reuse` |

### §10 Adaptive compaction
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 10.0 | `compact_context(...)` interface + 5 outcomes + full return record | tested | `core/context/compaction.py` (KEEP/COMPACTED/REHYDRATE/DEFER/CANNOT_VALIDATE), test_compaction (13) |
| 10.1 | Economic, capacity and recovery triggers; net-benefit formula incl. cache rebuild; observed reuse; capacity reserve; never lower effort/truncate | tested | `a_warm_prefix_is_kept_when_rewriting_it_costs_more`, `the_forecast_comes_from_observed_runs_not_a_constant`, `capacity_compaction_and_mandatory_context_too_large`, `compact_now_overrides_the_economics_but_never_the_protections` |
| 10.2 | Compactable vs protected sets | tested | `old_finished_results_are_archived_exactly_and_everything_protected_stays`, undo tokens verbatim |
| 10.3 | 12-step transaction; steering race → rebase/discard; no compaction through unfinished tool exchange; native compaction only if it preserves protected messages; never prune native output | tested | discard on steering/new tool result, `never_through_an_unfinished_tool_exchange`, `crash_before_commit_leaves_the_original_and_after_commit_is_recoverable`. Race policy is discard (never rebase): ADR-0005. Model-written summaries: not implemented, blocked on live evaluation (ADR-0005/0011) |
| 10.4 | Validation list; failure → keep/rehydrate/pause with explanation; no summary-of-summary | tested | `a_broken_candidate_fails_validation_and_keeps_the_original`; no summaries at all |
| 10.5 | Owner ruling: automatic compaction, and the owner can force it, both reachable in the app | tested | auto: orchestrator hook + `context.compacted` → timeline marker; force: `context.compact` → `/compact` + pinned palette **Compact Now**; `compact_now_schedules_a_running_task_or_freshens_an_idle_chat`, `test_compaction_e2e` run status note, Swift `ContextCompactionTests` |

### §11 Durable execution and recovery
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 11.1 | Extend run/checkpoint system; 9 node states | tested | RunManager/RunControl durable seam (test_run_durability, test_durable_runs_e2e); `NodeState` 9 states in contracts |
| 11.2 | Intent persisted before dispatch; result before commit exposure | tested | `intent_is_recorded_before_and_the_receipt_after` |
| 11.3 | Lost response: no assumption of no work; recover by id / idempotency / INDETERMINATE; account possible charges; existing retry policy only | tested | `an_effect_in_flight_at_the_crash_is_held_until_checked`, `an_interrupted_effect_is_held_once_then_allowed`; possible charges: M1 |
| 11.4 | No exactly-once billing claim | completed | runbook §4: no exactly-once billing claim; lost responses may still be billed and are recorded as possibly charged |
| 11.5 | Effects: intent, revalidate, receipt, reconcile ambiguity, undo/conflict preserved, no full replay | tested | test_effect_journal (7); restored runs resume, never replay |
| 11.6 | Code for polling/timers/status; model only for decisions | tested | plans run mechanical ops in code (test_plans) |
| 11.7 | No nested retry loops | planned | test |

### §12 Artifact dataflow and deterministic rendering
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 12.1 | Artifact contract fields (id, version, hash, schema, sources, completeness, counts, locations, scope, error) | tested | `core/execution/artifacts.py`; test_artifact_tool |
| 12.2 | Model gets evidence + descriptions; can request exact content | tested | `a_large_table_read_comes_back_as_an_exact_artifact` |
| 12.3 | Ops: read ranges, filter, joins, aggregation, diff, patch, export, render tables/charts | tested | test_table_ops (15) |
| 12.4 | No large table through the model to reformat | tested | `exact_totals_by_group_without_the_model_reading_rows`, `saving_to_notes_hands_the_exact_table_to_manage_notes` |
| 12.5 | Validate final artifact against data and request | tested | `validate_checks_the_artifact_against_the_request` |
| 12.6 | No canned templates replacing original writing | completed | rendering is data only (tables/CSV/charts); prose stays the model's |

### §13 Typed execution plans
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 13.1 | 12 operation kinds; node declarations | tested | `PlanOp` (12); test_plans |
| 13.2 | 7 conservative optimizations | tested | filter pushdown, join-side guard, shared subexpressions, unchanged-input reuse, per-value semantic calls (test_plans) |
| 13.3 | Preserve nulls, units, timezones, ordering, duplicates, groups, corpus context, auth, evidence | tested | `semantic_steps_ask_once_per_distinct_value_and_restore_multiplicity`, null rules (test_table_ops), 300-input property test |
| 13.4 | Unknown metadata ≠ negative; relevance ≠ discard proof; disable rewrites without preconditions | tested | `unknown_column_origins_disable_the_rewrite`, `a_right_side_filter_never_moves_below_a_left_join` |

### §14 Validated semantic result reuse
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 14.1 | Results depend on all 9 listed inputs | disabled pending evidence | `any_change_in_the_contract_forces_recomputation` (flag off) |
| 14.2 | Embedding similarity never authorizes reuse | tested | exact contract hash only (`valid_reuse_returns_the_exact_validated_result`) |
| 14.3 | Positive, membership, negative, contextual, authorization, time dependencies | tested | `DependencyKind` (8); `a_new_group_member_invalidates_a_group_result_and_an_absence_claim` |
| 14.4 | Unknown dependency completeness → broader invalidation/recompute; no model self-certification | tested | `partial_dependency_information_means_any_change_in_scope_invalidates`, `unvalidated_results_are_never_reused` |
| 14.5 | Materialize on demand; first-build/refresh/validation/repair costs separate | in progress | on-demand only; cost split with M1 ledger |

### §15 Reusable procedures
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 15.1 | Lifecycle CANDIDATE→VALIDATING→ACTIVE→INVALIDATED→REPAIRING/RETIRED | tested | `ProcedureState`; test_procedures (9) |
| 15.2 | 7 admission criteria; no promotion after one example | tested | `one_success_never_promotes_and_distinct_inputs_are_required`, `unsafe_or_untyped_procedures_are_refused` |
| 15.3 | Runner never bypasses executor; hidden effects caught; unmediated → inactive | tested | `procedures_through_the_tool`, `run_effects_are_journaled_through_the_executor` |
| 15.4 | Publishing as skill only through Session 2's content-hash approval | tested | `procedures_stay_in_their_project_and_publishing_needs_review` |
| 15.5 | Per-request steps 1–8; no forcing unrelated requests | tested | `unexpected_schema_falls_back_instead_of_forcing_the_procedure` |

### §16 Incremental recomputation and steering
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 16.1 | Dependency graph across revisions; steps 1–6 | tested | `DependencyIndex` (`cascades_are_transitive_and_visit_each_owner_once`) |
| 16.2 | Global definition/membership changes invalidate broadly | tested | `scope-any:<scope>` for incomplete dependency lists |
| 16.3 | Every dispatch carries a revision fence; late results never overwrite | tested | `a_result_finishing_after_steering_is_kept_but_not_committed`; RunControl `intent_revision` |
| 16.4 | Recheck revision + authorization before effects | tested | `an_effect_rechecks_the_fence_right_before_it_runs` |
| 16.5 | Three steering modes intact | tested | Session 1 suites green; `a_run_task_and_its_steering_note_reach_the_model_verbatim` |
| 16.6 | Rewind = branch; effects don't un-happen | in progress | rewind keeps the effect journal; restore keeps checkpoints for rewind |

### §17 Caching and concurrency
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 17.1 | Four reuse mechanisms kept distinct | completed | ADR-0007 defines separate rollout flags. The provider prefix, validated semantic results, materialized artifacts and reusable procedures have distinct implementations. |
| 17.2 | Provider caching: stable prefixes, measured reads/writes, storage/TTL, model-specific, no warming rare prefixes, no early-block telemetry, no cross-scope sharing | in progress | implicit caching: the system instruction now starts with the byte-stable base and per-request blocks follow it, tools fixed per request (`test_prompt_budget`: a tool chain repeats >= 85% of its prefix); explicit cache resources stay off (provider_caching flag) |
| 17.3 | Cache scheduling: group by prefix, deadlines, fairness, never reorder dependent turns, no blanket delay | disabled pending evidence | prefix scheduling (`core/execution/scheduler.py`, tested) is available: false until a live measurement shows a gain without delaying a request the owner waits on |
| 17.4 | Concurrency: bounded queues, limits, no duplicate dispatch after crash, single-flight only for identical reusable work, never Best-of-N, cancel obsolete, record unpreventable charges | tested | bounded queues and limits in the scheduler (test_scheduler); runs: no duplicate dispatch after a crash (durable runs, the effect journal reconcile-first rule) |
| 17.5 | Batch/Flex optional, reported separately, no stacking | tested | Flex priced separately and never stacked (`flex_tier_is_priced_separately_and_never_stacks`); SDK 1.62.0 has no service_tier: stated in the catalog |

### §18 Unified price catalog and usage ledger
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 18.1 | One authoritative service replacing duplicated calculations | tested | one PriceCatalog behind `call_cost`; one UsageLedger (Session 6's) with the journal as its second view (ADR-0003) |
| 18.2 | PriceCatalog fields (provider…verification date) | tested | RateCard fields with source and verification date (`every_row_is_sourced_and_dated`) |
| 18.3 | Decimal/integer money | tested | `PriceCatalog` |
| 18.4 | Historical rate versions | tested | Argon 2026-12-01, 3.6/3.8 Flash 2027-01-01 |
| 18.5 | UsageLedger fields (ids, model identity, raw envelope, disjoint quantities, reasoning subset, tools, compaction/validation, local estimates, tier, rate version, status) | tested | `UsageEntry` filled from the extended ModelCallUsage (call_id, response_id, model_version, tool-use, total) (test_usage_convergence) |
| 18.6 | No double-counted reasoning; fields not assumed exclusive | tested | test_usage_normalize; a total mismatch makes the entry an estimate |
| 18.7 | Idempotent ingestion + reconciliation | tested | `test_a_repeat_of_the_same_call_is_stored_once`, `test_a_late_report_reconciles_an_unknown_attempt` |
| 18.8 | All surfaces consume it: run cards, Mission Control, daily limits, receipts, reports | in progress | run cards, Mission Control, the daily cap and the meter price through the one catalog and the one event stream; receipts in M10; M11 report uses the catalog |
| 18.9 | No monetary cap by default | tested | no limit, nothing reserved or refused (`test_without_a_limit_nothing_is_reserved`); Session 3 tests unchanged |
| 18.10 | With a cap: atomic reservations across runs, reconcile, pause at safe boundaries, explain overshoot, never downgrade model/effort | tested | each Gemini call path holds its expected cost (catalog) under Session 3's limit; a concurrent call that would pass it is refused with the cap's own error before any request; every exit releases; no limit, no holds (test_spend_reservations_wired, test_reservations) |
| 18.11 | Estimates displayed as estimates | tested | unknown or suspect counts and speculative calls are estimates (call_cost, test_usage_convergence); the meter shows estimated |

### §19 Cost optimization policy
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 19.1 | 6-step enablement policy | completed | the 6-step policy is applied per optimization as net-benefit gates, never a weighted score: compaction (Economics), procedures (amortization), semantic reuse (off pending evidence), prefix scheduling (off pending evidence) |
| 19.2 | Never spend more optimizing a one-off than it saves | tested | `small_results_never_pay_for_a_stub`, `a_compilation_that_never_amortizes_is_not_promoted` |
| 19.3 | Procedure economics formula | tested | `promotion_needs_amortization_and_a_failed_postcondition_invalidates` |
| 19.4 | Compaction economics include lost cache reuse | tested | `a_warm_prefix_is_kept_when_rewriting_it_costs_more` |
| 19.5 | Baselines A, B, C; 70 % is C vs B; comparable conditions | tested | M11 arms A naive / B ordinary caching / C complete on one model and effort; C vs B only where quality held (test_m11_runner_report) |
| 19.6 | Realistic cost floor | completed | report limitations and runbook state the floor: necessary inference and writing remain |
| 19.7 | No 70 % promise for novel reasoning-dominated tasks | tested | report lists limitations; no projected savings promised (test_m11_runner_report) |

### §20 Security, privacy and memory control
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 20.1 | 10 required protections | in progress | scope filters before ranking, encryption, revocation re-checks, temporary chats never persist (test_security_review_fixes) |
| 20.2 | Controls: inspect provenance, correct, supersede, forget, invalidate derived, undo | tested | knowledge.* (test_knowledge_rpcs) + the inspector (MemoryInspectorTests) |
| 20.3 | Deletion propagates to derived memory, indexes, reusable results | in progress | forget invalidates dependants (test_knowledge); offering to forget the source exchange too is M10 (ADR-0012) |
| 20.4 | Audit log never rewritten; removable payloads separated; retention limits documented | planned | ADR-0001 |
| 20.5 | Provider retention/cache deletion limits disclosed; "local encryption ≠ on-Mac inference" | tested | Settings › Privacy "Sent to Gemini": implicit caching (no off switch), paid-key retention for misuse/legal only and no product use (Gemini API terms 2026-04-28, caching page 2026-10-23), compaction keeps results on this Mac; `privacySaysWhatGoogleCachesAndKeepsAndWhatStaysOnThisMac` |
| 20.6 | No provider-side persistence without checking privacy config and explaining | completed | owner ruling (provider caching allowed) + the disclosure above; explicit cached contents not built (`provider_caching` `available: false`) |

### §21 Native UI integration
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 21.1 | Memory inspector (scope/provenance, current vs superseded, correct/forget, dependencies, owner vs inferred) | tested | Settings › Privacy › "Everything it remembers": `MemoryInspectorView` (Current / Preferences / Replaced or Forgotten, search, forget with undo, correct, make a preference, add one); MemoryInspectorTests (7); light, dark, Reduce Motion previews |
| 21.2 | Run inspector (revision, usage actual/est, reused vs new, recovery/compaction when relevant, evidence links) | completed (usage); reused-vs-new waits on semantic reuse (off pending evidence) | `arch.run_usage` + `RunUsageSection`: measured/estimated, unpriced, possibly charged, per model; compaction and recovery lines on the run card |
| 21.3 | Receipt: deterministic journal, complete usage, no narration model call | blocked | Session 1 is building backend receipts; `request_usage_wire` / `UsageJournal.request_usage` give each prompt's honest split for its Usage tab |
| 21.4 | No implementation vocabulary in chat; plain consequences only | tested | test_plain_words (26 owner-facing backend strings); MemoryInspectorCopy / ContextCompactionCopy pinned by Swift tests |
| 21.5 | Coalesced events; DB/token/retrieval work off main thread; streaming perf target kept | planned | Swift perf gates |

### §22 Milestones
| ID | Milestone | Status | Commits | Tests |
|---|---|---|---|---|
| M0 | Discovery and baseline + independent slice | tested (lands with this branch) | 7e67a3be…c3dcbcdc | memory_arch suite |
| M1 | Provider capabilities and unified accounting | tested (follow-up landing) | feat/memory-arch-m11 | test_usage_convergence (11), test_usage_journal (7), test_price_catalog, test_usage_normalize; Session 6/3 suites green |
| M2 | Exact archive, native state, durable checkpoints | tested | e2b2f781, fa32a2d5 | test_arch_store, test_run_durability, test_durable_runs_e2e, test_effect_journal |
| M3 | Four-layer context assembly and retrieval | in progress | feat/memory-arch-m11: L3 governs recall (governor, adoption, move rule, migration); L3-native records into prompts with the inspector (M10) | test_knowledge_recall (4), test_knowledge, wiring |
| M4 | Artifact dataflow and deterministic execution | tested | e2b2f781, 256860ea, fa32a2d5 | test_table_ops, test_artifact_tool, test_security_review_fixes |
| M5 | Adaptive compaction | tested (auto + Compact Now in the app) | e2b2f781 + this commit | test_compaction, test_compaction_e2e, test_memory_arch_wiring; Swift ContextCompactionTests |
| M6 | Typed plans and dependency graph | tested | e2b2f781, bf88a576 | test_plans (incl. 300-input property test), test_semantic_reuse cascades |
| M7 | Semantic intermediate reuse | disabled pending evidence (implemented, tested, flag off) | e2b2f781 | test_semantic_reuse |
| M8 | Reusable procedures | tested | e2b2f781 | test_procedures, test_artifact_tool |
| M9 | Scheduler and concurrency | in progress | feat/memory-arch-m11: spend reservations wired; prefix scheduling not wired (available: false) | test_spend_reservations_wired (4), test_reservations (10), test_scheduler (7) |
| M10 | UI, migration, rollout | tested (follow-up landing) | feat/memory-arch-m11: inspector (backend + app, per project), migration, Privacy disclosure, Speed and Cost switches | test_knowledge_rpcs, test_owner_knowledge_prompt, MemoryInspectorTests (10), OptimizationFlagsTests (3), test_plain_words |
| M11 | Quality and cost release gate | ready, awaiting the owner's supervised run ($15 authorized) | feat/memory-arch-m11 | test_m11_budget, test_m11_budget_client, test_m11_runner_report, test_m11_dry_run; full dry run 27/27 runs |

### §23 Required test matrix
| ID | Area | Status | Test files |
|---|---|---|---|
| 23A | Prompt preservation (6 cases) | tested | test_prompt_preservation (14) |
| 23B | Native continuation (7 cases) | tested | test_gemini_continuation (9), test_run_durability (9) |
| 23C | Retrieval and memory (8 cases) | tested | test_retrieval (11), test_knowledge (12), test_knowledge_recall, test_owner_knowledge_prompt; prompt wiring landed (M3, main 9df54f36) |
| 23D | Compaction (9 cases) | tested | test_compaction (13), test_compaction_e2e, Swift ContextCompactionTests (10) |
| 23E | Reuse/invalidation (9 cases) | tested | test_semantic_reuse (9) |
| 23F | Procedures (9 cases) | tested | test_procedures (9) |
| 23G | Recovery and concurrency (9 cases) | in progress | test_run_durability, test_durable_runs_e2e, test_effect_journal, test_scheduler; wiring M9 |
| 23H | Dynamic UX (6 cases) | in progress | offline cases tested (follow-ups skip setup and repetition is honored: `test_discourse_state`; corrected preferences take effect: `test_knowledge_rpcs`, `test_owner_knowledge_prompt`); writing and novel-reasoning quality need the owner-supervised M11 run |
| 23I | Cost (10 cases) | tested | test_price_catalog (17), test_reservations (10), test_usage_convergence (11), test_usage_journal (7); one ledger landed (M1) |
| 23S | Existing security + architecture tests green throughout | tested | full Python and Swift suites at each landing (95fd9e47, 9df54f36, dd28ae0d); load-only timing failures re-run alone and recorded in the landing notes |

### §24 Evaluation and release criteria
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 24.1 | 8 task families evaluated separately | ready (offline) | `core/evaluation/cases.py`: 9 cases over the 8 families; coding is read-only (edits need cards) |
| 24.2 | Same model/effort baseline vs optimized; 13 measures | ready (offline) | arms A/B/C on one model; report: completion, coverage, artifact checks, cost per completed task, failed-task spend, latency p50/p95, tokens, cold vs warm, CPU and store size |
| 24.3 | Paired tasks, repeated trials; deterministic/human-verifiable outcomes; no model judge alone | ready (offline) | deterministic graders only; one backend per (trial, arm), arms rotated per trial; paired C/B ratios |
| 24.4 | No allowed quality drop; report uncertainty | ready (offline) | C vs B compared only where every B and C trial passed; ratio median and range |
| 24.5 | Semantic optimization disabled per class without evidence | ready (offline) | report lists qualified classes; semantic_reuse stays off until the owner approves per class |
| 24.6 | Cost reporting rules (measured vs modeled, A/B/C, cold/warm, amortization, reuse/fallback, 1k/5k/10k with assumptions, per model config, no "all models") | ready (offline) | `core/evaluation/report.py`; dry-run reports are marked DRY RUN with simulated costs |
| 24.7 | Mock/replay offline; live needs credentials + authorized budget; never silent | ready, awaiting the owner's supervised run ($15 authorized) | dry run on recorded mock responses through the real backend; live only at a terminal, with the owner's key and a typed RUN; HardBudget + BudgetedClient enforce the cap (runbook §7) |

### §25 Rollout and failure behavior
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 25.1 | 7 independent flags | tested | `core/knowledge/flags.py`: 9 flags, `arch.flags`/`arch.flags_set`, env force-off, breaker; unbuilt ones are `available: false` (`test_optimizations_not_built_yet_read_off_and_cannot_be_turned_on`) |
| 25.2 | Start with request-preserving/deterministic | tested | defaults (ADR-0007): on = structured_context, adaptive_compaction, procedures, incremental_recompute, artifact_capture, durable_runs; off = semantic_reuse (disabled pending evidence); off and not built = provider_caching (explicit), prefix_scheduling (M9) |
| 25.3 | Semantic changes evaluated offline/shadow first; shadow costs accounted, bounded | completed | semantic_reuse off; the M11 run (owner-supervised) is the evaluation before any class is enabled |
| 25.4 | Failure: disable optimization, preserve run/evidence, same model/effort fallback, keep permissions, record reason, no retry storms | tested | circuit breaker `trip()` → `stopped_reason`; `a_broken_store_never_blocks_a_permitted_effect` |
| 25.5 | Unsupported capabilities fail explicitly | tested | `UNSUPPORTED_PROVIDERS`; flags `available: false`; `capability_missing` refusal for Compact Now while compaction is off |
| 25.6 | DB rollback never destroys user data; feature vs schema rollback separate | tested | runbook §6; a newer schema is refused, never rewritten (`reopening_keeps_data_and_schema_version`) |

### §26 Deliverables
| # | Deliverable | Status | Where |
|---|---|---|---|
| 1 | Repository-specific implementation plan | completed | `docs/memory-architecture/integration-plan.md` |
| 2 | ADRs | completed | 12 ADRs in `docs/memory-architecture/adr/` (0001–0012), each updated with what shipped |
| 3 | Contracts, services, adapters | in progress | `contracts/types/memory_arch.py`, `core/{accounting,context,knowledge,execution}`, `adapters/storage/arch_store.py`, `adapters/llm/gemini_*`, `adapters/tools/artifact/` |
| 4 | Storage migrations + migration tests | completed | arch.db schema v2 (task_checkpoints.continuation_id, dated evidence) migrates v1 files in place, never down; `test_durable_store_lifecycle`, `test_store_retention` migration tests |
| 5 | Provider capability documentation | tested | Dated references and SDK capabilities in `agent_host/adapters/llm/gemini_capabilities.py` (test_gemini_continuation) |
| 6 | Unified pricing and usage accounting | completed | one PriceCatalog behind `pricing.call_cost`, one UsageLedger with the journal as its second view (M1), reservations (M9), embeddings held and reported; on main 9df54f36 plus this slice |
| 7 | Compaction with validation and rollback | tested | `core/context/compaction.py`, `adapters/llm/gemini_compaction.py`; UI `ui/AIAgentUI/Memory/ContextCompaction.swift` |
| 8 | Dependency invalidation and reuse | disabled pending evidence | `core/execution/{dependencies,semantic_results}.py` (reuse flag off) |
| 9 | Initial bounded procedure support | tested | `core/execution/procedures.py` |
| 10 | Native UI integration | completed | Settings › Privacy memory inspector, Settings › Model Speed and Cost, Compact Now + compaction markers, run-inspector usage, chat header with helpers; Swift tests per item |
| 11 | Evaluation fixtures and benchmark runner | completed | `core/evaluation/`, `tests/benchmarks/m11/` (`python -m tests.benchmarks.m11`) |
| 12 | Cost/quality report with honest labels | ready, awaiting the owner's supervised run | the report generator is tested; the measured report comes from the owner's run |
| 13 | Operational runbook (recovery, disabling features) | completed | `docs/memory-architecture/runbook.md` |
| 14 | System-prompt routing entries for new tools | tested | `artifact` entry in `system_prompt.py` |
| 15 | Final status: completed / tested / disabled pending evidence / blocked | planned | this file, final section |

### §27 Official documentation verified
| Source | Verified | Page date | Used for |
|---|---|---|---|
| ai.google.dev …/thought-signatures | 2026-10-27 | 2026-10-13 | ADR-0002, codec, compaction safety |
| ai.google.dev …/caching | 2026-10-27 | 2026-10-23 | cache thresholds, Argon 2,050-token rule |
| ai.google.dev …/pricing | 2026-10-27 | 2026-10-27 | PriceCatalog rate versions |
| ai.google.dev …/interactions-overview | 2026-10-27 | 2026-10-15 | ADR-0002 (stay on GenerateContent) |
| ai.google.dev …/optimization | 2026-10-27 | 2026-10-13 | Flex/Batch/Priority tiers |
| ai.google.dev …/embeddings, …/deprecations | 2026-10-27 | 2026-10-26, 2026-10-22 | ADR-0006 |
| OpenAI / Anthropic pages | n/a | n/a | No OpenAI or Anthropic adapter exists; registry marks them unsupported. Not copied across providers. |

## Log

- 2026-10-27: M0 discovery done; seams agreed with Sessions 3, 4, 6; integrator relayed owner rulings.
- 2026-10-27: Integrator ruling: land the independent M0 slice early (assembler + fix wired; contracts,
  codecs, store as wired or labeled foundations; PriceCatalog only as THE price source; the journal
  held for M1 to merge with Session 6's ledger). Done: `call_cost` is the catalog's facade; the journal
  is held (`/Users/muhammadabdullah/Developer/session7-held/`, and commit 31e448f6).
- 2026-10-27: Bugs found and fixed with regression tests: stored request cut to 6,000+1,800 chars;
  replayed anchor cut to 4,000; current request duplicated as an unfinished anchor; redundant summary
  sent twice; empty notes sent; quoted text could pose as section markers (fence + escape every
  bracket-led line by full Unicode line boundaries, skipping whitespace and Cf characters).
- Foundations on the branch, consumed next: continuation codec (M2 durable runs), knowledge service
  (L3, wired with the inspector), usage tables in arch.db (M1 journal).
- Session 4 seam: `MemoryManager.scope_may_read` public, `set_session_move_listener(fn)` (d3a1f03a on
  feat/runs-redesign); `KnowledgeService.on_session_moved` implements the move rule (ADR-0012).
- Session 1 seam (agreed): hook RunManager's emit path on CHECKPOINT, `on_finish` after FINISHED,
  `RunControl.restore(history, checkpoints)`, persist/restore `_Run.attempts` and `session_id`,
  intent revision bumped by steer/rewind/pin/unpin/resume/pause/continue. Waits for Session 1's
  current edit (ac329a67) to land.
- 2026-10-27: Owner's compaction ask built into this landing: the backend (`context.compact`, the RECOVERY
  trigger, `context.compacted` event, run status note, idle-chat window floor) and the app (timeline
  marker, `/compact`, pinned palette row; backend refusal words shown). Protocol: `protocol.md` §3.
- 2026-10-27: Found and fixed: `core/execution/dependencies.py` was untracked while committed
  `test_semantic_reuse.py` imported it (bf88a576). ADR-0005 wrongly claimed a summary compaction method
  was implemented; corrected (not implemented, blocked on live evaluation). The worktree `.venv` was
  replaced by an empty 3.14 env (Homebrew `python3` is now 3.14); rebuilt on 3.13 and pinned.
- 2026-10-27: Lock queue: Session 2 → Session 5 → Session 4 folders → Session 6 → Session 7 → Session 1.
  On release ping `personal-ai-agent-4b` first, then the integrator. Swift only through swift-slot.sh.
- 2026-10-27: Compact Now made honest end to end: a press is tied to the prompt it was made for (a run
  resolves to its current prompt id; an ended run is refused `not_in_flight`); with compaction off it
  is refused `capability_missing`; when nothing could be stored the chat gets `context.compact_skipped`
  (reason code; the app's own words) and a run its status line; a race re-arms it. Tests failed first.
  Runbook written (`docs/memory-architecture/runbook.md`).
- 2026-10-27: Queue now: Session 5 → Session 6 → Session 3 (landing 1) → Session 7 → Session 1.
  Merge main after Session 6. On release ping `personal-ai-agent-4b` first, then the integrator.
- 2026-10-27: Merged main with Session 6 (7701025c): pricing stays the catalog facade with Session 6's
  cached-rate and estimate semantics (embedding-001 at the highest listed embedding rate, agreed);
  context notes route per prompt (parallel chats). 713 passed incl. Session 6's recall-at-Send gate.
  Seam test added. Found for M3: the legacy extractor stores a preference and a conversation memory
  quoting it, and both are recalled; retrieval should collapse subsumed records.
- 2026-10-27: Owner authorized the M11 live benchmark at up to $15, run only under his supervision.
  Prepared offline on feat/memory-arch-m11: cases, A/B/C runner, report, HardBudget (fail-closed,
  reserves worst case incl. in-flight) and BudgetedClient (every billed google-genai method;
  anything unreviewed refused), backend isolation (throwaway HOME, scrubbed AI_AGENT_*, in-memory
  key, temp Trash), the single command and a dry run through the real backend. Runbook §7.
- 2026-10-27: M1 on feat/memory-arch-m11: ONE UsageLedger (Session 6's) with the per-call journal as its
  second view, the extended ModelCallUsage, and the attempt channel for possibly charged failed or
  cancelled calls. 526 passed across memory-arch and Session 6/3/1 usage, spend and streaming suites.
- 2026-10-27: M3 (part) on feat/memory-arch-m11: L3 governs the existing memory: recall leaves out
  forgotten/superseded/revoked memories from the next prompt (fail closed), every memory adopted
  with its provenance (startup migration + as saved), Session 4's move rule wired. Decision: legacy
  task_state = history, not TASK_CHOICE (conversation outcomes are task_state; ADR-0012). 620 passed.
- 2026-10-27: M9 (part) on feat/memory-arch-m11: spend reservations wired into every Gemini call path
  (stream, retry, async), installed with Session 3's guard. 725 passed across spend, mission, usage,
  streaming and memory-arch suites.
- 2026-10-27: M10 backend on feat/memory-arch-m11: knowledge.* RPCs (list with provenance and legacy
  text read through, history, forget/undo with purge, correct, make_preference, remember); owner
  preferences mandatory in the prompt, owner facts by relevance; marker shapes escaped mid-line
  (found by the injection test). 893 passed across memory-arch, memory, projects and protocol suites.
- 2026-10-27: M10 UI on feat/memory-arch-m11: the memory inspector sheet from Settings › Privacy (Swift, Theme
  and shared controls only; 46 Swift tests passed incl. the QA source rules); plain-words scan of every
  owner-facing backend string (26).
- 2026-10-27: Projects check (integrator): every memory in the inspector shows its project ("General · all
  chats" or the project's name), a project filter, changes name the record's own scope (another project's
  answers not_found), a new preference goes into the project being shown. Found by the cross-project test:
  owner knowledge used the prompt's scope argument (default general) instead of the chat's signed binding,
  so a project's own preferences didn't reach its chats; fixed (scope_of_session, as recall does).
- 2026-10-27: M10 rollout control: Settings › Model › Speed and Cost lists each optimization with its plain
  reason and a switch (arch.flags_set); not-built or launch-disabled ones can't be switched, a stopped one
  says so without the internal reason. OptimizationFlagsTests (3); 38 Swift tests passed.
- 2026-10-27 (integrator, owner's top item): **table-tool step count fixed** (c6941074). Cause, from backend.log
  (run-8f7af16f…, 17:41–17:48): a find without `query` (schema error), ~15 find iterations, then a truncated
  read captured partially with a note telling the model to page and append, and sheets' pipe tables parsed
  badly. Now a truncated table read reads on through the files tool (its checks on every part, bounded,
  fail closed), pipe tables parse, `aggregate` returns `table_markdown`, routing names the two-call path and
  find's `query`. Regression `test_table_fast_path` (7): the real files plugin and reader, 3,000-row CSV and
  13-page sheet, exact totals, the tool-call count asserted as 2 (fails with the continuation off). Verified:
  544 memory-arch/prompt/executor + 982 files/golden/regression passed; ruff, mypy clean. Lands with the
  follow-up.
- 2026-10-27: §21.2 run usage in the inspector (`arch.run_usage`, `RunUsageSection`) and §9.8 discourse state
  (flag on), folded into the follow-up landing. Verified: 459 memory-arch/golden/wiring passed; Swift 18
  (RunUsage 5, inspector 10, flags 3); ruff and mypy clean.

- 2026-10-27 (evening): helpers usage roll-up (owner-visible), ADR-0006 embedding generations + promotion gate, embeddings held and reported under the cap (closing a CLAUDE.md gap; security review caught forgotten-memory re-embedding, fixed), `request_usage_wire` for Session 1's receipts. Branch `feat/memory-arch-helpers`; queued 6th for the lock.
- 2026-10-27 (night): landed dd28ae0d (helpers roll-up, embedding generations + gate, embeddings under the cap, new-chat usage fix, durable-runs lifecycle + conversation leak, retention, manifests capped, Google 429s). Then feat/prompt-size: per-call input halved (trivial 18.9K -> 9.5K, tool chains 90-98% repeated prefix, long chat 27K -> 14.1K); landing note 4. Open: the owner decision on the second "audit the draft" call.
## PAUSED by the owner, 2026-10-27 23:45: exactly what's left

State: `feat/prompt-size` (worktree `~/Developer/ai-agent-prompt-size`) is committed, with main merged
at 23:25. It is verified on targeted runs (unit, regression and golden: 9441 passed; ruff and mypy
clean) but NOT landed. The lock was not taken. The landing script is `/tmp/s7/land4.sh` (Python-only
scope: ruff, mypy, pytest -n 3; no Swift).

1. Land feat/prompt-size. Queue (integrator, 23:44): Session 2, Session 6, Session 3, then Session 7,
   then Session 1's R1a. Merge main first, then take the lock, run `/tmp/s7/land4.sh`, fast-forward,
   release, ping the next session, then the integrator.
2. Option (a), chosen by the owner: the second "audit the draft" model call
   (`core/services/response_delivery.needs_live_web_audit`) runs only on explicit time-sensitive intent
   (latest/current/today/news/prices/weather/stocks/search/look up/URLs, best/recommend); ambiguous
   prompts get ONE call. RED tests are needed for three things: an ambiguous prompt makes exactly 1 model
   call (decide and document whether "Suggest …" counts as recommend), each freshness trigger still
   audits, and context-local prompts still skip. Update `tests/unit/test_response_delivery.py`, which
   pins the old "ambiguous keeps audit" behaviour. Land it with prompt-size if green before the slot,
   else right after.
3. Then whatever isn't owner-gated: the rest of the honest-labels audit of this doc (about 25 rows
   still "in progress" or "planned" that may understate what's built), and trimming the tool
   declarations' own descriptions (other sessions' schemas: coordinate first).
Owner-gated: M11's live run; promoting gemini-embedding-2 (a paid evaluation); prefix scheduling
(needs live evidence).

## 2026-11-19 offline follow-up

Implemented the owner-selected draft-audit rule and shortened repeated tool descriptions.
The latest source audit corrected the checklist entries for model snapshots, usage reporting,
retrieval, one-call interpretation and transport. M11's live comparison, embedding promotion
and enabling prefix scheduling still require their recorded external evidence.
