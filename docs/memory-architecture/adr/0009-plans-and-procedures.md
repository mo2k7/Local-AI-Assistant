# ADR-0009: Typed plans; procedures pause for the model at semantic decision points

Status: accepted (2026-10-27)

- A plan is a typed DAG of the spec's 12 operation kinds. Deterministic kinds run in code; semantic
  kinds are decision points.
- A semantic decision point is answered by the run's own model in its next turn (the chat or run that
  called the tool), never by a nested or cheaper model call. The procedure runner returns
  `needs_decision` with the exact evidence; the model answers with `artifact.resume`.
- Procedures are versioned plans with typed inputs/outputs, preconditions, postconditions, effect
  declarations (only `EFFECT` nodes, executed through the one executor with current authorization),
  dependency contracts and a fallback (plain model work). Lifecycle per spec §15. Promotion needs ≥ 3
  validated executions on distinct inputs and a positive amortization estimate.
- Publishing a procedure as a skill writes a draft that goes through Session 2's import preview and
  per-content-hash approval; nothing is auto-approved.
