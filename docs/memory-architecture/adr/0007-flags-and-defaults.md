# ADR-0007: Independent flags; defaults follow evidence

Status: accepted (2026-10-27; owner ruling relayed by the integrator)

Flags (spec §25), stored in `<state>/memory-arch/flags.json`, changed only from the app (UI-only
`arch.flags.set`); env can force any flag off (`AI_AGENT_ARCH_DISABLE=<name,...>`) for recovery.

| Flag | Default | Why |
|---|---|---|
| `structured_context` | on | Request-preserving; deterministic; fixes the 4,000-char cut. |
| `provider_caching` | on | Stable prefixes + measurement; owner allows provider caching. |
| `adaptive_compaction` | on (structural method only) | Exact, recoverable, deterministic. Summary method off pending evidence. |
| `semantic_reuse` | **off (disabled pending evidence)** | A semantic optimization: spec §24/§25 require quality evidence from offline replay or an authorized shadow run before it is enabled. Live evaluation has no authorized budget, so it ships fully implemented behind the flag (exact-contract reuse only; similarity never authorizes reuse) and the owner can turn it on in the inspector. |
| `procedures` | on (deterministic portions; semantic points always fresh) | The model chooses to run one; exact steps are reused, every judgment is made fresh, a mismatch falls back. Promotion needs 3 validated runs on distinct inputs. |
| `incremental_recompute` | on | Plan rewrites and content-addressed reuse of deterministic steps; optimized ≡ unoptimized on 300 random plans. |
| `prefix_scheduling` | on | Bounded by deadlines; never reorders dependent turns. |
| `artifact_capture` | on | Large tables read by `files` are kept exactly; the model gets their contract and first rows. Never for a temporary chat; re-checks the folder grant on every read. |
| `durable_runs` | on | Run checkpoints persisted (encrypted); runs come back after a restart. |

A failure inside an optimization trips that flag's circuit breaker for the process, records the
reason, and falls back to the same model and effort.
