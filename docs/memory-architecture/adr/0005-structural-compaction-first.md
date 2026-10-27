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
- Model-written summary compaction (same model, same effort) is **not implemented** (corrected
  2026-10-27; an earlier draft of this ADR said it was). Spec §10.3 allows only an *evaluated*
  same-model method, and evaluating it needs live paired runs, which have no authorized budget
  (ADR-0011). Status: **blocked** on that budget. Structural compaction plus Compact Now covers the
  owner's ask without it.
- Races (spec §10.3 step "steering race → rebase or discard"): this implementation always
  **discards** the candidate when steering, a new tool result, or a revision bump lands while it is
  built, and keeps the original history. It never rebases, because rebasing would need a merge of
  two histories, and discarding is always safe: the next step can compact again. Pinned by
  `test_steering_during_compaction_discards_the_candidate` and
  `test_a_tool_result_arriving_during_compaction_discards_the_candidate`.
- Owner ruling (2026-10-27): automatic compaction, and the owner can force it. Compact Now
  (`context.compact`, `/compact`, the palette) uses the `RECOVERY` trigger, which skips the economics
  gate but never the protections (`test_compact_now_overrides_the_economics_but_never_the_protections`).
  The app shows a timeline marker each time (protocol.md §3).

## Consequences
Rehydration is always exact. The protected-message contract holds by construction.
