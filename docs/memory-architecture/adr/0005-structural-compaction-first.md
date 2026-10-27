# ADR-0005: Structural, recoverable compaction first; model-written summaries gated

Status: accepted (2026-10-27)

## Context
GenerateContent has no native compaction endpoint. Thought signatures are validated on the current
turn only; parallel calls carry a signature on the first call part; responses must follow all calls.

## Decision
- Default method: **structural compaction** of completed tool exchanges. A `function_response`
  payload whose exchange is complete and older than the protected tail moves to L4; the history keeps
  the same `function_call` part (untouched, with its signature) and a `function_response` with the same
  name whose payload is an exact archive reference plus a deterministic shape description (keys, counts,
  sizes). The model can rehydrate it through the `artifact` tool. No model call, so compaction cost is
  local only; the cache rebuild cost is the only charge and is priced in the decision.
- Never touched: user turns (prompts, steering, owner notes), model turns, pinned rules, the system
  instruction, the last exchange, any exchange with a pending call, any payload holding an approval or
  undo token reference that a later step may need (undo tokens stay verbatim).
- Model-written summary compaction (same model, same effort) is implemented as a second method but is
  **disabled pending evidence** (spec §10.3 "evaluated same-model method", §24): it needs live paired
  evaluation, which has no authorized budget.

## Consequences
Rehydration is always exact. The protected-message contract holds by construction.
