# Session 7 progress: Adaptive Memory and Execution Architecture v0.3

Durable progress document (spec §26). Another agent can resume from here without the chat.

- Spec (binding): `~/Developer/agent-briefs/session7-brief.md`. Launch rules: `~/Developer/agent-briefs/session7-launch.md`.
- Branch `feat/memory-architecture`, worktree `~/Developer/ai-agent-memory-arch`, base `main@0b546522`.
- Plan: `docs/memory-architecture/integration-plan.md`. ADRs: `docs/memory-architecture/adr/`.
- Integrator: `personal-ai-agent-da` (answers for the owner). Peers: Session 1 `personal-ai-agent-4b`,
  Session 3 `personal-ai-agent-34`, Session 4 `personal-ai-agent-aa`, Session 5 `personal-ai-agent-59`,
  Session 6 `Session 6 desktop perf`.
- Tests run in the worktree with `"/Users/muhammadabdullah/Developer/Personal AI Agent/.venv/bin/python" -m pytest`.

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
| 1.1 | Minimize all-in cost per correctly completed task subject to quality/security; never a weighted score trading quality for money | planned | ADR-0007 policy; `core/accounting/policy.py` |
| 1.2 | Preserve selected model, effort, full prompts, evidence, quality, security/approval/privacy/undo, responsiveness | planned | §3 rows |
| 1.3 | Accept large messy prompts; efficiency never depends on concise prompts | planned | §23A fixtures |
| 1.4 | 12 cooperating services around 4 layers (not 12 layers) | planned | integration-plan §2 |
| 1.5 | 70 % (C vs B) is a target to measure, never assumed; no hardcoded projected savings in code/UI/pricing/reports | planned | M11 report; test that scans for hardcoded savings |

### §2 Existing application context
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 2.1 | Verify architecture facts against the repo | completed | integration-plan §1 |
| 2.2 | Address separate price tables (unify) | tested | `core/mission/pricing.call_cost` is a facade over the one `PriceCatalog`; Session 3's exact-value tests pass unchanged |
| 2.3 | Address the retired embedding model in long-term memory | planned | M3 (ADR-0006) |
| 2.4 | Do not rebuild runs, approvals, skills, receipts, Mission Control, VM | planned | additive seams only |
| 2.5 | Do not add: web UI, study mode, scheduled routines/triggers, default spend cap, auto-archiving, global access mode, provider migration/orchestration rewrite | planned | ADR-0002; review at every milestone |
| 2.6 | Internal maintenance driven by run events is allowed, never user-facing scheduling | planned | M3 re-embedding pass, M7 refresh |

### §3 Non-negotiable invariants (code-level contracts + regression tests)
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 3.1a | Complete original user message preserved; optimizer never summarizes/rewrites/truncates/paraphrases it | tested | `tests/unit/memory_arch/test_prompt_preservation.py` (40k-char messy prompt byte-exact) |
| 3.1b | Every new natural-language request interpreted by the selected model | planned | M7/M8 tests (no router call, no reuse of answers) |
| 3.1c | Active task prompts and steering verbatim in model-visible context or verified continuation | tested | stored request no longer cut (6,000+1,800), replay no longer cut (4,000); fenced, marker-neutralized; current request not duplicated |
| 3.1d | Compaction never silently replaces active instructions with a lossy summary | planned | M5 |
| 3.1e | Archiving a prompt ≠ the model still has it | planned | M5 validation |
| 3.1f | Security redactions stay security behavior | planned | M2 archive stores redacted content only |
| 3.1g | Oversize prompt: never truncate; surface the limitation; only an evaluated full-coverage strategy | tested | `ContextTooLarge` + plain-words refusal in `process_prompt`; request closed so it isn't replayed |
| 3.2a | Preserve provider, model snapshot, reasoning config | planned | M1 journal (`model_version`), M2 checkpoint stamp |
| 3.2b | No cheaper-model routing for planning/validation/compaction/synthesis | planned | test: every internal model call uses the run's model |
| 3.2c | Deterministic code only for mechanical work | planned | M4 |
| 3.2d | Embeddings find candidates only; never judgment, never exclude mandatory evidence | planned | M3 |
| 3.2e | No output-limit reductions that truncate | planned | test: no `max_output_tokens` lowered by optimizer |
| 3.2f | Model version changes are explicit configuration changes | planned | M1 capability registry, M7 alias drift |
| 3.2g | Preserve native continuation objects; never fabricate/decode/rewrite/expose hidden reasoning | tested | `test_gemini_continuation.py` (byte-exact round trip, dummy-signature scan); wired in M2 |
| 3.2h | Measure outcomes, not just effort parity | planned | M11 |
| 3.3a | Model untrusted; memory/procedures/approvals create no authority | planned | M8 tests |
| 3.3b | Every effect through the executor + current authorization | planned | M4/M8 |
| 3.3c | Revocation affects retrieval, reuse, execution, delivery | planned | M3/M7 tests |
| 3.3d | No reuse of expired approvals or one-time host tickets | planned | M8 test |
| 3.3e | Preserve Touch ID, deadlines, audit, undo | planned | unchanged paths |
| 3.3f | Persisted task state never re-enables access that resets on relaunch | planned | M2 test (Full access, grants) |
| 3.4a | Distinguish user requests, runs, nodes, HTTP requests, billed operations | planned | M1 journal schema |
| 3.4b | Include maintenance, validation, retries, failed charged attempts, speculative work | planned | M1 |
| 3.4c | Missing usage = unknown, never zero | planned | M1 tests |
| 3.4d | Latency/payload/HTTP-count wins are not bill wins | planned | M11 report |
| 3.4e | Response IDs / artifact refs do not make processing free | planned | M1/M5 economics |
| 3.4f | Never multiply independent savings percentages | planned | M11 report test |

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
| 5.L1 | Active Context: built per decision, traceable, token-counted, stable prefixes, each item has a reason (mandatory/active dependency/direct evidence/continuation/optional) | planned | M3 |
| 5.L2 | Durable Task State with all 15 listed fields; structured, versioned, transactional; facts vs hypotheses vs decisions vs incomplete work; rewindable vs irreversible history | planned | M2 |
| 5.L2r | Rewind never erases bills, audit events or completed external effects | planned | M2 test |
| 5.L3 | Knowledge + reusable work, 8 record types, 9 required properties each | planned | M3/M7/M8/M10 |
| 5.L3a | No guess → owner preference; no document instruction → policy; supersede obsolete records | planned | M10 tests |
| 5.L4 | Exact evidence archive, content-addressed, scoped, immutable in normal operation; deletion/retention defined; IDs ≠ knowledge of content | planned | M2 |

### §6 Data contracts and storage
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 6.1 | 14 logical contracts (reuse existing ports) | planned | integration-plan §2 |
| 6.2 | Core records: RunIdentity, SourceReference, MemoryRecord, ExecutionNode, SemanticResult, Procedure with all listed fields | planned | `contracts/types/memory_arch.py` |
| 6.3 | One transactional SQLite strategy; no Redis/remote vector DB/broker | tested | `adapters/storage/arch_store.py`, `test_arch_store.py` |
| 6.4 | Indexes, temp files, journals, backups follow storage security | tested | 0600/0700, AES-GCM with row-bound AAD, secure_delete, WAL checked for plaintext |
| 6.5 | Transactions, event sequence numbers, optimistic versions; never hold a write transaction across a network call | planned | M2 tests |

### §7 Model provider capabilities
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 7.1 | Gemini first; actual endpoint and SDK version | completed | GenerateContent, google-genai 1.62.0 |
| 7.2 | Capability record with all 15 fields | tested | `adapters/llm/gemini_capabilities.py`; used for the context limit |
| 7.3 | Documentation and verification dates pinned | completed | `DocRef`s in the registry; `docs/memory-architecture/provider-capabilities.md` (M1) |
| 7.4 | Thought signatures + response structure preserved exactly; never flatten to text history | planned | M2 codec; runs keep native history across restart |
| 7.5 | OpenAI/Anthropic adapters: not present → marked unsupported, no compatibility claimed from mocks | tested | `UNSUPPORTED_PROVIDERS` |
| 7.6 | No generic summary-string interface discarding provider objects | planned | compaction keeps native parts |
| 7.7 | Provider/model change starts a new continuation; never pass another provider's opaque objects | planned | M2 codec stamp check |
| 7.8 | No managed-agent migration for compaction | completed | ADR-0002 |

### §8 Context assembly and retrieval
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 8.1 | Manifest: items+reasons, source versions, mandatory constraints, native deps, token estimate+uncertainty, omitted items+why, evidence gaps, cache-prefix identity, policy version | tested | `core/context/assembler.py`; stored per prompt (`context.manifest`) |
| 8.2 | Layout A–E without reordering roles/chronology/tool pairs | tested | structured layout; selection by priority, output in source order |
| 8.3 | Volatile values out of stable prefixes | planned | M3 test on system instruction |
| 8.4 | Stable checkpoint epoch + appended deltas; validated rollover only | planned | M3/M5 |
| 8.5 | Retrieval pipeline 1–8 | planned | M3 |
| 8.6 | Token/evidence budgeting, not universal top-k | tested | `ContextPolicy` budgets |
| 8.7 | Exhaustive tasks: full enumeration or explicit coverage | planned | M3/M4 |
| 8.8 | Enough original material for nuance; IDs/summaries ≠ evidence | planned | M3 |
| 8.9 | Incomplete retrieval marked and expanded/fallback | planned | M3 |
| 8.10 | Embedding migration: provider/model/dims/generation tracked, never mix, lexical during migration, incremental resumable costed rebuild, eval before promotion, no re-embedding unchanged content | planned | M3 (ADR-0006) |

### §9 Dynamic behavior without repetitive answers
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 9.1 | A stable preference persists until corrected | planned | M10 |
| 9.2 | Task-specific choice never becomes global preference | planned | M10 test |
| 9.3 | Verified intermediate results reusable under contract | planned | M7 |
| 9.4 | Final answers never replayed for similar prompts | planned | M7 test |
| 9.5 | Exact delivery retry allowed | planned | existing delivery replay; test |
| 9.6 | Fresh interpretation per new task, folded into first semantic call (no router call) | planned | test: no extra model call |
| 9.7 | Fresh synthesis when interpretation is needed; receipts/exports need no extra model call | planned | M4 |
| 9.8 | Discourse state (explained, depth/format, corrections, referent) | planned | M3 `core/context/discourse.py` |
| 9.9 | No randomness/synonyms/temperature to fake novelty | planned | test |
| 9.10 | Reconsider / alternatives / verify / Best-of-N bypass reuse | planned | M7/M9 |

### §10 Adaptive compaction
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 10.0 | `compact_context(...)` interface + 5 outcomes + full return record | planned | M5 |
| 10.1 | Economic, capacity and recovery triggers; net-benefit formula incl. cache rebuild; observed reuse; capacity reserve; never lower effort/truncate | planned | M5 |
| 10.2 | Compactable vs protected sets | planned | M5 |
| 10.3 | 12-step transaction; steering race → rebase/discard; no compaction through unfinished tool exchange; native compaction only if it preserves protected messages; never prune native output | planned | M5 |
| 10.4 | Validation list; failure → keep/rehydrate/pause with explanation; no summary-of-summary | planned | M5 |

### §11 Durable execution and recovery
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 11.1 | Extend run/checkpoint system; 9 node states | planned | M2 |
| 11.2 | Intent persisted before dispatch; result before commit exposure | planned | M2 |
| 11.3 | Lost response: no assumption of no work; recover by id / idempotency / INDETERMINATE; account possible charges; existing retry policy only | planned | M2/M1 |
| 11.4 | No exactly-once billing claim | planned | docs + journal status |
| 11.5 | Effects: intent, revalidate, receipt, reconcile ambiguity, undo/conflict preserved, no full replay | planned | M2 |
| 11.6 | Code for polling/timers/status; model only for decisions | planned | M4 |
| 11.7 | No nested retry loops | planned | test |

### §12 Artifact dataflow and deterministic rendering
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 12.1 | Artifact contract fields (id, version, hash, schema, sources, completeness, counts, locations, scope, error) | planned | M4 |
| 12.2 | Model gets evidence + descriptions; can request exact content | planned | M4 |
| 12.3 | Ops: read ranges, filter, joins, aggregation, diff, patch, export, render tables/charts | planned | M4 |
| 12.4 | No large table through the model to reformat | planned | M4 |
| 12.5 | Validate final artifact against data and request | planned | M4 |
| 12.6 | No canned templates replacing original writing | planned | review |

### §13 Typed execution plans
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 13.1 | 12 operation kinds; node declarations | planned | M6 |
| 13.2 | 7 conservative optimizations | planned | M6 |
| 13.3 | Preserve nulls, units, timezones, ordering, duplicates, groups, corpus context, auth, evidence | planned | M6 tests |
| 13.4 | Unknown metadata ≠ negative; relevance ≠ discard proof; disable rewrites without preconditions | planned | M6 |

### §14 Validated semantic result reuse
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 14.1 | Results depend on all 9 listed inputs | planned | M7 |
| 14.2 | Embedding similarity never authorizes reuse | planned | M7 test |
| 14.3 | Positive, membership, negative, contextual, authorization, time dependencies | planned | M7 |
| 14.4 | Unknown dependency completeness → broader invalidation/recompute; no model self-certification | planned | M7 |
| 14.5 | Materialize on demand; first-build/refresh/validation/repair costs separate | planned | M7 |

### §15 Reusable procedures
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 15.1 | Lifecycle CANDIDATE→VALIDATING→ACTIVE→INVALIDATED→REPAIRING/RETIRED | planned | M8 |
| 15.2 | 7 admission criteria; no promotion after one example | planned | M8 |
| 15.3 | Runner never bypasses executor; hidden effects caught; unmediated → inactive | planned | M8 |
| 15.4 | Publishing as skill only through Session 2's content-hash approval | planned | M8 |
| 15.5 | Per-request steps 1–8; no forcing unrelated requests | planned | M8 |

### §16 Incremental recomputation and steering
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 16.1 | Dependency graph across revisions; steps 1–6 | planned | M6 |
| 16.2 | Global definition/membership changes invalidate broadly | planned | M6/M7 |
| 16.3 | Every dispatch carries a revision fence; late results never overwrite | planned | M6 |
| 16.4 | Recheck revision + authorization before effects | planned | M6/M8 |
| 16.5 | Three steering modes intact | planned | Session 1 tests stay green |
| 16.6 | Rewind = branch; effects don't un-happen | planned | M2 |

### §17 Caching and concurrency
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 17.1 | Four reuse mechanisms kept distinct | planned | ADR-0007 |
| 17.2 | Provider caching: stable prefixes, measured reads/writes, storage/TTL, model-specific, no warming rare prefixes, no early-block telemetry, no cross-scope sharing | planned | M3/M9 |
| 17.3 | Cache scheduling: group by prefix, deadlines, fairness, never reorder dependent turns, no blanket delay | planned | M9 |
| 17.4 | Concurrency: bounded queues, limits, no duplicate dispatch after crash, single-flight only for identical reusable work, never Best-of-N, cancel obsolete, record unpreventable charges | planned | M9 |
| 17.5 | Batch/Flex optional, reported separately, no stacking | planned | M1 (Flex unsupported by SDK 1.62.0: explicit) |

### §18 Unified price catalog and usage ledger
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 18.1 | One authoritative service replacing duplicated calculations | planned | M1 |
| 18.2 | PriceCatalog fields (provider…verification date) | planned | M1 |
| 18.3 | Decimal/integer money | tested | `PriceCatalog` |
| 18.4 | Historical rate versions | tested | Argon 2026-12-01, 3.6/3.8 Flash 2027-01-01 |
| 18.5 | UsageLedger fields (ids, model identity, raw envelope, disjoint quantities, reasoning subset, tools, compaction/validation, local estimates, tier, rate version, status) | planned | M1 |
| 18.6 | No double-counted reasoning; fields not assumed exclusive | planned | M1 tests |
| 18.7 | Idempotent ingestion + reconciliation | planned | M1 |
| 18.8 | All surfaces consume it: run cards, Mission Control, daily limits, receipts, reports | planned | M1/M10 |
| 18.9 | No monetary cap by default | planned | Session 3 tests kept |
| 18.10 | With a cap: atomic reservations across runs, reconcile, pause at safe boundaries, explain overshoot, never downgrade model/effort | planned | M9 |
| 18.11 | Estimates displayed as estimates | planned | M1/M10 |

### §19 Cost optimization policy
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 19.1 | 6-step enablement policy | planned | `core/accounting/policy.py` |
| 19.2 | Never spend more optimizing a one-off than it saves | planned | M5/M8 economics tests |
| 19.3 | Procedure economics formula | planned | M8 |
| 19.4 | Compaction economics include lost cache reuse | planned | M5 |
| 19.5 | Baselines A, B, C; 70 % is C vs B; comparable conditions | planned | M11 |
| 19.6 | Realistic cost floor | planned | M11 |
| 19.7 | No 70 % promise for novel reasoning-dominated tasks | planned | M11 report |

### §20 Security, privacy and memory control
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 20.1 | 10 required protections | planned | each milestone |
| 20.2 | Controls: inspect provenance, correct, supersede, forget, invalidate derived, undo | planned | M10 |
| 20.3 | Deletion propagates to derived memory, indexes, reusable results | planned | M10 tests |
| 20.4 | Audit log never rewritten; removable payloads separated; retention limits documented | planned | ADR-0001 |
| 20.5 | Provider retention/cache deletion limits disclosed; "local encryption ≠ on-Mac inference" | planned | Privacy "What's sent to Gemini" |
| 20.6 | No provider-side persistence without checking privacy config and explaining | planned | owner ruling + disclosure |

### §21 Native UI integration
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 21.1 | Memory inspector (scope/provenance, current vs superseded, correct/forget, dependencies, owner vs inferred) | planned | M10 |
| 21.2 | Run inspector (revision, usage actual/est, reused vs new, recovery/compaction when relevant, evidence links) | planned | M10 |
| 21.3 | Receipt: deterministic journal, complete usage, no narration model call | planned | M10 |
| 21.4 | No implementation vocabulary in chat; plain consequences only | planned | test on user-facing strings |
| 21.5 | Coalesced events; DB/token/retrieval work off main thread; streaming perf target kept | planned | Swift perf gates |

### §22 Milestones
| ID | Milestone | Status | Commits | Tests |
|---|---|---|---|---|
| M0 | Discovery and baseline + independent slice | tested (landing queued after Session 1) | 7e67a3be…c3dcbcdc | memory_arch suite, full suite pre-lock |
| M1 | Provider capabilities and unified accounting | planned | | |
| M2 | Exact archive, native state, durable checkpoints | planned | | |
| M3 | Four-layer context assembly and retrieval | planned | | |
| M4 | Artifact dataflow and deterministic execution | planned | | |
| M5 | Adaptive compaction | planned | | |
| M6 | Typed plans and dependency graph | planned | | |
| M7 | Semantic intermediate reuse | planned | | |
| M8 | Reusable procedures | planned | | |
| M9 | Scheduler and concurrency | planned | | |
| M10 | UI, migration, rollout | planned | | |
| M11 | Quality and cost release gate | planned | | |

### §23 Required test matrix
| ID | Area | Status | Test files |
|---|---|---|---|
| 23A | Prompt preservation (6 cases) | planned | |
| 23B | Native continuation (7 cases) | planned | |
| 23C | Retrieval and memory (8 cases) | planned | |
| 23D | Compaction (9 cases) | planned | |
| 23E | Reuse/invalidation (9 cases) | planned | |
| 23F | Procedures (9 cases) | planned | |
| 23G | Recovery and concurrency (9 cases) | planned | |
| 23H | Dynamic UX (6 cases) | planned | |
| 23I | Cost (10 cases) | planned | |
| 23S | Existing security + architecture tests green throughout | planned | full suite per landing |

### §24 Evaluation and release criteria
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 24.1 | 8 task families evaluated separately | planned | M11 |
| 24.2 | Same model/effort baseline vs optimized; 13 measures | planned | M11 |
| 24.3 | Paired tasks, repeated trials; deterministic/human-verifiable outcomes; no model judge alone | planned | M11 |
| 24.4 | No allowed quality drop; report uncertainty | planned | M11 |
| 24.5 | Semantic optimization disabled per class without evidence | planned | flags per task class |
| 24.6 | Cost reporting rules (measured vs modeled, A/B/C, cold/warm, amortization, reuse/fallback, 1k/5k/10k with assumptions, per model config, no "all models") | planned | M11 |
| 24.7 | Mock/replay offline; live needs credentials + authorized budget; never silent | blocked (live part) | No benchmark budget authorized; offline replay runs |

### §25 Rollout and failure behavior
| ID | Requirement | Status | Evidence |
|---|---|---|---|
| 25.1 | 7 independent flags | planned | `core/knowledge/flags.py`, `arch.flags.*` |
| 25.2 | Start with request-preserving/deterministic | planned | defaults |
| 25.3 | Semantic changes evaluated offline/shadow first; shadow costs accounted, bounded | planned | M11 |
| 25.4 | Failure: disable optimization, preserve run/evidence, same model/effort fallback, keep permissions, record reason, no retry storms | planned | `core/knowledge/flags.py` circuit breaker |
| 25.5 | Unsupported capabilities fail explicitly | planned | M1 |
| 25.6 | DB rollback never destroys user data; feature vs schema rollback separate | planned | runbook |

### §26 Deliverables
| # | Deliverable | Status | Where |
|---|---|---|---|
| 1 | Repository-specific implementation plan | completed | `docs/memory-architecture/integration-plan.md` |
| 2 | ADRs | in progress | `docs/memory-architecture/adr/` |
| 3 | Contracts, services, adapters | planned | |
| 4 | Storage migrations + migration tests | planned | |
| 5 | Provider capability documentation | in progress | `docs/memory-architecture/provider-capabilities.md` |
| 6 | Unified pricing and usage accounting | planned | |
| 7 | Compaction with validation and rollback | planned | |
| 8 | Dependency invalidation and reuse | planned | |
| 9 | Initial bounded procedure support | planned | |
| 10 | Native UI integration | planned | |
| 11 | Evaluation fixtures and benchmark runner | planned | |
| 12 | Cost/quality report with honest labels | planned | |
| 13 | Operational runbook (recovery, disabling features) | planned | `docs/memory-architecture/runbook.md` |
| 14 | System-prompt routing entries for new tools | planned | `system_prompt.py` |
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
