# ADR-0007: Independent flags; defaults follow evidence

Status: accepted (2026-10-27; owner ruling relayed by the integrator)

Flags (spec §25), stored in `<state>/memory-arch/flags.json`, changed only from the app (UI-only
`arch.flags.set`); env can force any flag off (`AI_AGENT_ARCH_DISABLE=<name,...>`) for recovery.

| Flag | Default | Why |
|---|---|---|
| `structured_context` | on | Request-preserving; deterministic; fixes the 4,000-char cut. |
| `provider_caching` | on | Stable prefixes + measurement; owner allows provider caching. |
| `adaptive_compaction` | on (structural method only) | Exact, recoverable, deterministic. Summary method off pending evidence. |
| `semantic_reuse` | on for exact-contract reuse in qualified task classes | Reuse of a validated result under an exact input/config/dependency contract returns the identical validated output; similarity never authorizes reuse. Classes without evidence stay off. |
| `procedures` | on (deterministic portions; semantic points always fresh) | Effects mediated by the executor. |
| `incremental_recompute` | on | Deterministic invalidation. |
| `prefix_scheduling` | on | Bounded by deadlines; never reorders dependent turns. |

A failure inside an optimization trips that flag's circuit breaker for the process, records the
reason, and falls back to the same model and effort.
