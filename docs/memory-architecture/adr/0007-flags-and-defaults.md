# ADR-0007: Independent flags; defaults follow evidence

Status: accepted (2026-10-27; owner ruling relayed by the integrator)

Flags (spec §25), stored encrypted as the `arch-flags` doc in `<memory_root>/arch.db`, changed only
from the app (UI-only `arch.flags_set`); env can force any flag off
(`AI_AGENT_ARCH_DISABLE=<name,...>`) for recovery. A flag whose optimization has no code path yet is
`available: false`: it reads off, its `why` says it isn't built, and `arch.flags_set` refuses to turn
it on (amended 2026-10-27: no switch may claim work that isn't happening).

| Flag | Default | Why |
|---|---|---|
| `structured_context` | on | Request-preserving; deterministic; fixes the 4,000-char cut. |
| `provider_caching` | **off, not built** (`available: false`) | For explicit cached contents, which aren't built. Gemini's implicit caching needs no switch: it applies on its own to the stable prefixes `structured_context` produces, and the app measures it (`cached_content_token_count` feeds compaction economics). The owner allows provider caching; Settings › Privacy discloses it (M10). |
| `adaptive_compaction` | on (structural method only) | Exact, recoverable, deterministic; automatic, plus Compact Now from the app. A model-written summary method is not implemented (ADR-0005). |
| `semantic_reuse` | **off (disabled pending evidence)** | A semantic optimization: spec §24/§25 require quality evidence from offline replay or an authorized shadow run before it is enabled. Live evaluation has no authorized budget, so it ships fully implemented behind the flag (exact-contract reuse only; similarity never authorizes reuse) and the owner can turn it on in the inspector. |
| `procedures` | on (deterministic portions; semantic points always fresh) | The model chooses to run one; exact steps are reused, every judgment is made fresh, a mismatch falls back. Promotion needs 3 validated runs on distinct inputs. |
| `incremental_recompute` | on | Plan rewrites and content-addressed reuse of deterministic steps; optimized ≡ unoptimized on 300 random plans. |
| `prefix_scheduling` | **off, not built** (`available: false`) | The scheduler (`core/execution/scheduler.py`: deadlines first, fairness, prefix affinity only breaks ties, a run's own calls keep their order) is tested but not wired into model dispatch (M9). It becomes available, default on, when it is. |
| `artifact_capture` | on | Large tables read by `files` are kept exactly; the model gets their contract and first rows. Never for a temporary chat; re-checks the folder grant on every read. |
| `durable_runs` | on | Run checkpoints persisted (encrypted); runs come back after a restart. |

A failure inside an optimization trips that flag's circuit breaker for the process, records the
reason, and falls back to the same model and effort.
