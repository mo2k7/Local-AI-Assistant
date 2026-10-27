# Adaptive Memory and Execution Architecture v0.3: integration plan

Session 7, branch `feat/memory-architecture` (worktree `~/Developer/ai-agent-memory-arch`).
Spec: `~/Developer/agent-briefs/session7-brief.md` (the owner's words; binding).
Progress and status of every requirement: `docs/superpowers/plans/2026-10-27-session7-progress.md`.
Decisions: `docs/memory-architecture/adr/`.

This plan maps the spec onto the code that exists on `main` at `0b546522` (2026-10-27).
Paths are real. Where another session owns a file, the change is additive and agreed with it.

## 1. What exists today (discovery, M0)

### 1.1 One prompt, traced end to end

| Stage | Code | What happens |
|---|---|---|
| User message | `ui/…/IPC/IPCClient.swift` → `prompt` RPC → `core/services/prompt_service.py` → `PromptOrchestrator.process_prompt` (`core/orchestrator.py:859`) | Binds a `UsageMeter` sink (`core/services/usage_meter.py`), opens the memory request lease (`MemoryManager.begin_request`), saves the raw request as progress event `request` (redacted, capped at 8,000 chars by `record_progress`). |
| Context assembly | `MemoryManager.prepare_prompt_context` (`memory/manager.py:211`) | One user string: `[MEMORY_POLICY]`, `[RECENT_SESSION_CONTEXT]` (20 turns, each cut to 2,400 chars), `[SESSION_ARCHIVE_CONTEXT]` (lexical top 6 + the first exchange), `[SESSION_SUMMARY]` (a mechanical transcript of the last 12 messages), `[CROSS_SESSION_MEMORY]` (hybrid top 8), `[SESSION_NOTES]`, then `[CURRENT_USER_REQUEST]` verbatim. `_with_progress` prepends `[CONVERSATION_PROGRESS]` with unfinished earlier requests **cut to 4,000 chars each** (violates spec 3.1 for long active instructions). No manifest, no reasons, no token estimate. |
| Provider call | `GeminiClient.send_prompt_with_tools` / `send_continuation` (`gemini_client.py:421`, `:528`) | google-genai **1.62.0**, `client.models.generate_content[_stream]` (GenerateContent API, not Interactions). Thinking: level (Gemini 3+) or budget (2.5) when Deep Think is on. Streaming: no SDK retry (`attempts=1`), complete `types.Content` kept (thought signatures preserved within a prompt). Non-streaming: 3 retries on 429/5xx. `check_model_call()` (Session 3's cap) runs first on all three paths. |
| Tool executor | `tools/executor.py` (schema-validated, one executor), `_run_parallel_batch` (`orchestrator.py:542`) | Each call validated against `schemas/<tool>.json`; results appended as `function_response` parts; model turns appended whole (`_model_content_for_tool_calls`). |
| Persistence | `MemoryManager.record_interaction` → `memory/store.py` (`memory.db`, per-session DEK, AES-GCM, HMAC rows) | User + assistant text, extracted semantic memories (`semantic_memories` + `semantic_index` with vectors). Native model turns (thought signatures, tool parts) are **not** persisted. |
| Usage | `GeminiClient._report_usage` → `contracts/types/usage.report_model_usage` → sink (`UsageMeter`) + observers (Session 3 `SpendLedger.record`; Session 6 `UsageLedger`, on `feat/desktop-perf`) | Counts only: prompt, candidates, thoughts (+ cached on Session 6's branch). No `response_id`, `model_version`, attempt id, operation kind, service tier or raw envelope. Embedding calls (`memory/embeddings.py`) report **no usage at all** and skip the spend guard. |
| Pricing | `core/mission/pricing.py` (float USD/M, one undated row set `PRICES_AS_OF=2026-10-26`), `core/runs/pricing.py` delegates to it | No rate history, source URLs, service tiers, cache-write or storage prices. Floats. A row (`gemini-3.5-flash` $1.50/$9.00) no longer matches Google's page (3.5 Flash is routed to 3.6 Flash; 3.5 Flash-Lite is $0.30/$2.50). New models (Gemini 4 Argon, 3.6/3.8 Flash) bill at the highest rates as "unknown". |
| Final receipt | `ResultMessage.create(..., usage=usage_meter.freeze().to_wire())` (`orchestrator.py:893`); task journal `core/services/task_journal.py` (`attach_usage` exists, unused) | Tokens only; no cost, no estimate/unknown status. |

### 1.2 Inventory: implemented, partial, absent

| Capability | State | Where |
|---|---|---|
| Memory (sessions, messages, semantic facts, notes) | Implemented | `memory/store.py`, `memory/manager.py`, `memory/extractor.py`, `memory/guardrails.py` |
| Encryption + Keychain | Implemented | `memory/crypto.py` (AES-GCM `CryptoBox`), `memory/keychain.py`, `memory/purpose_keys.py` |
| Audit (append-only, AES-GCM, HMAC chain) | Implemented | `adapters/audit/`, `memory/audit_codec.py`, `contracts/ports/audit.py` |
| Approvals | Implemented | `contracts/ports/approval.py`, `core/handlers/`, `composition.build_approval_wiring` |
| Run checkpoints / rewind / steering | Implemented, **in memory only** | `core/runs/control.py` (`RunControl._checkpoints`, history list), `core/runs/rewind.py`, `core/runs/run_manager.py` |
| Blackboard | Implemented (file per workspace) | `adapters/storage/blackboard_store.py`, `adapters/tools/blackboard/` |
| Price table | Partial (float, undated, no history) | `core/mission/pricing.py` |
| Usage ledger | Partial (counts per day/model/chat; Session 6, landing) | `core/services/usage_ledger.py` on `feat/desktop-perf` |
| Retry policy | Implemented | `GeminiClient.max_retries=3` (sync/aio), stream never retried; runs auto-retry once in background only (Session 2, C37) |
| Embedding/indexing | Partial and fragile | `memory/embeddings.py` (`gemini-embedding-001`, 768 dims), `semantic_index.embedding_model` default `text-embedding-004` (shut down 2026-01-14); vectors re-embedded one row at a time on the prompt path when the label differs; no generation, dimension or normalization tracking; retrieval needs embeddings (lexical score only as a minority weight) |
| Context manifest, token budgeting, cache-prefix identity | Absent | — |
| Durable task state (L2), execution graph, effect intents | Absent | — |
| Exact evidence archive (L4) | Absent (progress events are redacted, capped excerpts) | — |
| Compaction | Absent (no compaction; long runs grow until the context fails) | — |
| Typed plans, artifact dataflow, semantic reuse, procedures | Absent | — |
| Memory inspector | Partial: Settings › Privacy lists and forgets one chat's memories | `ui/AIAgentUI/Views/Settings/PrivacySettingsPane.swift` (`memory.list`/`memory.delete`) |
| Run inspector | Implemented (Session 4) | `ui/AIAgentUI/Workspace/Views/RunInspectorView.swift` |

### 1.3 Provider facts verified 2026-10-27 (official docs, read that day)

See `docs/memory-architecture/provider-capabilities.md` for the full table with page dates.
- Thought signatures (page updated 2026-10-13): required for function calling on Gemini 3/4, validated on the **current turn only**; parallel calls carry a signature on the first `functionCall` only; text-only signatures recommended, not enforced; SDK history handles them when the full model `Content` is appended. Dummy strings exist to skip validation: we **never** use them (spec 3.2).
- Implicit caching (2026-10-23): automatic on 2.5+; minimum 2,048 (2.5) / 4,096 (3.1 Pro, 3.6/3.8 Flash, 4 Argon) tokens; reported as `cached_content_token_count` in the SDK's `usage_metadata`. Gemini 4 Argon caches a whole previous request only when the new request adds ≥ 2,050 tokens. Explicit caching unsupported on Gemini 4 Argon and later.
- Pricing (2026-10-27): dated future rate changes (Gemini 4 Argon doubles on 2026-12-01; 3.6/3.8 Flash double on 2027-01-01). Flex = Batch prices (50 %). The installed SDK has **no** `service_tier` field in `GenerateContentConfig`, so Flex is unsupported by this adapter (explicit).
- Interactions API (2026-10-15): server-side state, stored 55 days by default (paid). No compaction. We stay on GenerateContent (ADR-0002).
- Embeddings (2026-10-26): `gemini-embedding-001` (shutdown 2028-05-14; default 3,072 dims, truncated outputs need manual normalization), `gemini-embedding-2` (no `task_type`; prompt-prefix tasks). `text-embedding-004` shut down 2026-01-14.

### 1.4 Baseline tests and environment

- Python 3.13.16, google-genai 1.62.0; run in the worktree with the main checkout's interpreter:
  `"$MAIN/.venv/bin/python" -m pytest …` (cwd first on `sys.path`, verified).
- Targeted baseline (2026-10-27): `test_mission_pricing`, `test_runs_pricing`, `test_embeddings`,
  `test_architecture_rules`: 60 passed. Full-suite baseline: see the progress document.
- Swift: `swift build --package-path ui`, `swift test --package-path ui`, perf gates alone.

## 2. Target shape (what gets built, and where)

Four memory layers, plus cooperating services. Names follow the spec; locations follow the rings.

| Spec contract | Location | Notes |
|---|---|---|
| Records (`RunIdentity`, `SourceReference`, `MemoryRecord`→`KnowledgeRecord`, `ExecutionNode`, `SemanticResult`, `Procedure`, `ContextManifest`, `CompactionDecision`) | `agent_host/contracts/types/memory_arch.py` | Ring 0, frozen dataclasses, stdlib only. `KnowledgeRecord` avoids clashing with `memory/types.MemoryRecord`. |
| Accounting types (`RateCard`, `BillingQuantities`, `UsageEntry`, `UsageStatus`) | `agent_host/contracts/types/accounting.py` | Decimal money. |
| `ProviderCapabilities` | `agent_host/contracts/types/provider.py` | |
| Ports (`EvidenceArchive`, `TaskCheckpointStore`, `KnowledgeStore`, `DependencyIndex`, `SemanticResultStore`, `ProcedureRegistry`, `UsageJournal`, `EmbeddingIndex`) | `agent_host/contracts/ports/memory_arch.py` | `MemoryStore` stays the existing `contracts/ports/memory_store.py`. |
| `PriceCatalog` | `agent_host/core/accounting/price_catalog.py` | `core/mission/pricing.call_cost` becomes its float facade. |
| `UsageLedger` | Session 6's `core/services/usage_ledger.py` (aggregates) **plus** `core/accounting/usage_journal.py` (per-call, idempotent) | One ledger, two views; reconciliation test. |
| Budget reservations | `core/accounting/reservations.py`, used by `core/mission/spend.py` (additive, agreed with Session 3) | Only when a cap exists. |
| `ProviderCapabilityRegistry` | `agent_host/adapters/llm/gemini_capabilities.py` | Plus the continuation codec. |
| `ContextAssembler` | `agent_host/core/context/assembler.py` | Called by `MemoryManager.prepare_prompt_context`. |
| `RetrievalService` | `agent_host/core/context/retrieval.py` | Scope → pinned → exact → lexical → vector → expand → freshness → coverage. |
| `CompactionService` | `agent_host/core/context/compaction.py` | Hooked before continuation calls. |
| `ExecutionPlanner`, ops | `agent_host/core/execution/plan.py`, `ops.py` | Typed DAG, conservative rewrites. |
| `ExecutionScheduler` | `agent_host/core/execution/scheduler.py` | Bounded, fair, prefix-grouped, single-flight. |
| `DependencyIndex` | `agent_host/core/execution/dependencies.py` | Revision fencing, transitive invalidation. |
| `SemanticResultStore` service | `agent_host/core/execution/semantic_results.py` | |
| `ProcedureRegistry` service | `agent_host/core/execution/procedures.py` | |
| Durable nodes / effect intents | `agent_host/core/execution/durable.py` | |
| L2/L3/L4 services | `agent_host/core/knowledge/` (`task_state.py`, `knowledge.py`, `evidence.py`, `embedding_index.py`) | |
| Storage (one SQLite) | `agent_host/adapters/storage/arch_store.py` → `<memory_root>/arch.db` | AES-GCM payloads under a new purpose key `memory-arch`; 0600; WAL in the same blocked folder. |
| Artifact tool | `agent_host/adapters/tools/artifact/` + `schemas/artifact.json` | Through the one executor; routing entry in `system_prompt.py`. |
| IPC (UI-only) | `agent_host/core/use_cases/manage_memory_arch.py` | `knowledge.*`, `arch.*`, `ledger.*` added to `UI_ONLY_METHODS`. |
| Composition | `agent_host/composition.py::build_memory_architecture` | `main.py` gets a few lines (1,500-line guard). |
| UI | `ui/AIAgentUI/Memory/` (inspector), additive sections in `RunInspectorView`, Privacy "What's sent to Gemini" | Theme only, SF Symbols, light/dark, Reduce Motion. |

## 3. Milestones

Each milestone lists reuse, interfaces/migrations, dependencies, expected behavior, acceptance
tests, rollback and open decisions. Status lives in the progress document.

### M0: discovery and baseline
- Reuse: everything above. Deliverables: this plan, ADR-0001…0011, progress checklist,
  provider capability document, fixtures folder `tests/fixtures/memory_arch/`.
- Exit: integration points and baseline documented (this file + progress doc).

### M1: provider capabilities and unified accounting
- Reuse: `core/mission/pricing.py` (facade), `contracts/types/usage.py` (`ModelCallUsage` gains optional fields after Session 6 lands), Session 6's `UsageLedger` and `usage.*` RPCs, Session 3's `SpendLedger`, `core/runs/pricing.py`.
- Interfaces: `PriceCatalog.rate_for(provider, model, at, tier)`, `price(quantities, rate) -> Decimal`; `normalize_gemini_usage(envelope) -> BillingQuantities`; `UsageJournal.ingest(entry)` idempotent on `call_id`; `ledger.calls` / `ledger.reconcile` (UI-only); `ProviderCapabilities` for each Gemini model family.
- Migration: new `usage_calls` table in `arch.db` (no change to `usage.json` or `spend.json`).
- Dependencies: Session 6 on `main` (it is landing next); Session 3's invariants (cap off by default, unknown = highest rates, guard fail-safe).
- Behavior: every model call (chat, run, computer-use step, layout hint, embeddings) produces one journal entry with status actual/estimate/unknown; costs are Decimal at the rate version in force when the call happened; run cards, Mission Control, the daily cap, the Usage page and receipts all price through the catalog and agree.
- Acceptance: fixture bills (cached / long-context / reasoning / unknown model / missing counts / rate change at a date boundary / duplicate event / partial stream) reconcile to exact Decimal values; journal total == spend ledger total == usage ledger total for the same fixture day.
- Rollback: the journal is additive; `call_cost` keeps its signature; removing the observer restores today's behavior.
- Open: none (agreed with Sessions 3 and 6).

### M2: exact archive, native state and durable checkpoints
- Reuse: `RunControl` checkpoints and history (Session 1), `MemoryStore` encryption (purpose keys), `resumable_history`.
- Interfaces: `EvidenceArchive.put(scope, kind, bytes) -> EvidenceRef` (content-addressed, encrypted), `get`, `forget`; `TaskCheckpointStore.commit(identity, expected_version, checkpoint)` (compare-and-swap) and `load_latest`; continuation codec `encode_contents`/`decode_contents` (SDK JSON, byte-exact signatures, provider+model stamp).
- Migration: tables `evidence`, `task_checkpoints`, `task_events`, `execution_nodes`, `effect_intents` in `arch.db`.
- Dependencies: Session 1 agreement for an optional `durable=` hook on `RunManager`/`RunControl` (additive).
- Behavior: every run checkpoint commits L2 state (intent revision, steering revision, last event seq, native history in L4, pending effects). After a crash or restart, runs come back as Stopped ("The app closed while this agent was working"), resumable with their exact native history; a tool call whose response was never recorded is INDETERMINATE and is not repeated blindly.
- Acceptance: round-trip of Contents with thought signatures (bytes equal); CAS conflict on a stale version; crash before/after commit fixtures; restart restores state; no duplicate committed effects; rewind keeps bills, audit and external effects.
- Rollback: flag `durable_runs` off → today's in-memory runs.

### M3: four-layer context assembly and retrieval
- Reuse: `MemoryManager` candidate gathering, `memory/retriever.py`, `memory/embeddings.py`, Session 4's `MemoryScope`.
- Interfaces: `ContextAssembler.assemble(candidates, policy) -> (text, ContextManifest)`; `RetrievalService.retrieve(query, scope, policy) -> RetrievalResult(coverage manifest)`; `EmbeddingIndex` generations.
- Migration: `embedding_generations` table; legacy `semantic_index` rows labelled with a retired model become generation `legacy-retired`, never ranked against new vectors; re-embedding is a resumable, costed background pass bounded per prompt.
- Behavior: the user's message and every unfinished earlier request reach the model verbatim (no 4,000-char cut); oversize mandatory context is surfaced, never truncated; lexical retrieval works while embeddings are down or migrating; the manifest is stored in L4 and shown in the run inspector.
- Acceptance: prompt-preservation matrix (A), retrieval matrix (C), cache-prefix identity stable across prompts.
- Rollback: flag `structured_context` off → today's composition (with the verbatim fix kept: it is a correctness fix).

### M4: artifact dataflow and deterministic execution
- Reuse: `files` tool (writes stay there), the executor, the receipt journal.
- Interfaces: `artifact` tool (`describe`, `read_range`, `filter`, `project`, `join`, `aggregate`, `diff`, `patch`, `render`, `pipeline`, `export`), artifacts in L4 with completeness contracts.
- Behavior: large tables move between tools by reference; exact totals and tables come from code; the model sees descriptions and requested ranges.
- Acceptance: equivalent artifacts, exact values, completeness flags, no model call for rendering.
- Rollback: unregister the tool.

### M5: adaptive compaction
- Reuse: L4 archive, provider capabilities, observed cache reads from the journal.
- Interfaces: `CompactionService.compact_context(...) -> CompactionDecision` exactly as spec §10.
- Behavior: completed tool payloads move to L4 with exact recoverable stubs when the economics or capacity say so; protected messages, steering and pending tool pairs are never touched; steering during compaction discards or rebases the candidate.
- Acceptance: adversarial fixtures (D).
- Rollback: flag `adaptive_compaction` off; any committed compaction can be rehydrated from L4.

### M6–M9, M10, M11
- M6 typed plans and dependency graph (`core/execution/plan.py`, `dependencies.py`): optimized ≡ unoptimized on deterministic plans; revision fences on every dispatch.
- M7 semantic intermediate reuse (`semantic_results.py`): exact contract validation, membership/negative/contextual/authorization/time dependencies; Best-of-N and "reconsider" bypass.
- M8 procedures (`procedures.py`): lifecycle, admission, preconditions/postconditions, semantic decision points as model turns, effect mediation through the executor, skill publishing through Session 2's import preview.
- M9 scheduler (`scheduler.py`): compatible-prefix grouping within deadlines, fairness, bounded queues, single-flight (never Best-of-N), reservations, cancellation charges.
- M10 UI and migration: memory inspector, run inspector sections, receipt usage, Privacy "What's sent to Gemini", migration of `semantic_memories` into L3 with honest provenance, flags UI.
- M11 release gate: offline replay evaluation matrix and benchmark runner; cost/quality report with A/B/C baselines; live benchmarks blocked until a budget is authorized.
