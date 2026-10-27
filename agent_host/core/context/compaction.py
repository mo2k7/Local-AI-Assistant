"""Adaptive, transactional compaction (Session 7, spec §10; ADR-0005).

``CompactionService.compact_context`` decides, per model call, whether replacing completed tool
payloads with exact archive references pays for itself, or is needed to fit the model. It runs
the spec's transaction: safe boundary, snapshot (version V, sequence S), originals archived
first, a candidate built by the provider adapter, structural and protected-content validation,
a recheck of revisions after S, then a fenced commit. Anything that fails validation keeps the
original context. Nothing protected is ever touched: user turns (prompts, steering, owner
notes), model turns (and their signatures), pinned rules, pending calls, approval or undo
references, and the newest exchanges.

The only method enabled by default is structural (no model call); a model-written summary method
needs evaluated quality evidence and is not offered here (spec §10.3, §24).
"""

from __future__ import annotations

import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, Final, Protocol

from agent_host.contracts.types.memory_arch import (
    CompactionDecision, CompactionOutcome, CompactionTrigger, EvidenceRef, RunIdentity,
    ValidationCheck,
)
from agent_host.contracts.types.provider import ProviderCapabilities

MIN_PAYLOAD_TOKENS: Final = 1_500        # smaller payloads never pay for their stub
PROTECTED_TAIL_EXCHANGES: Final = 2      # the newest tool exchanges stay verbatim
STUB_TOKENS: Final = 80
_M: Final = Decimal(1_000_000)


@dataclass(frozen=True)
class PartView:
    turn: int
    index: int
    kind: str                 # text | thought | function_call | function_response | other
    role: str                 # user | model
    name: str = ""
    tokens: int = 0
    archived: bool = False    # already a stub
    holds_reference: bool = False   # undo token / approval id inside: keep verbatim


@dataclass(frozen=True)
class HistoryView:
    parts: tuple[PartView, ...]
    turns: int
    pending_calls: tuple[str, ...]

    @property
    def total_tokens(self) -> int:
        return sum(p.tokens for p in self.parts)


class NativeHistory(Protocol):
    """Provider adapter over the native conversation (Gemini: ``types.Content`` lists)."""

    def view(self, history: list[Any]) -> HistoryView: ...

    def payload_bytes(self, history: list[Any], turn: int, index: int) -> bytes: ...

    def with_stubs(self, history: list[Any], stubs: dict[tuple[int, int], EvidenceRef]
                   ) -> list[Any]: ...

    def validate(self, before: list[Any], after: list[Any],
                 changed: set[tuple[int, int]]) -> list[ValidationCheck]: ...

    def rehydrate(self, history: list[Any], payloads: dict[str, bytes]) -> list[Any]: ...


@dataclass(frozen=True)
class Economics:
    """The numbers the decision uses, all measured or explicitly assumed."""

    input_rate: Decimal            # USD per M input tokens (the call's model)
    cached_rate: Decimal           # USD per M cached tokens
    cache_hit_ratio: float         # observed share of prefix tokens served from cache
    remaining_calls: float         # forecast from observed run behavior
    rehydrate_probability: float = 0.1
    assumptions: tuple[str, ...] = ()


@dataclass(frozen=True)
class CompactionRequest:
    identity: RunIdentity
    snapshot_event_seq: int
    history: list[Any]
    capabilities: ProviderCapabilities
    economics: Economics
    input_limit_tokens: int | None
    reserve_tokens: int = 0
    trigger_hint: CompactionTrigger | None = None   # RECOVERY when explicitly asked
    current_revision: Callable[[], int] = lambda: 0
    current_length: Callable[[], int] | None = None


@dataclass
class CompactionResult:
    decision: CompactionDecision
    history: list[Any]               # the history to use from now on (original on failure)
    archived_payloads: dict[str, EvidenceRef] = field(default_factory=dict)


Archive = Callable[[bytes], EvidenceRef]


class CompactionService:
    def __init__(self, native: NativeHistory, archive: Archive, *,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        self._native, self._archive, self._clock = native, archive, clock_ms

    def compact_context(self, request: CompactionRequest) -> CompactionResult:
        history = request.history
        view = self._native.view(history)
        econ = request.economics
        projected = view.total_tokens + request.reserve_tokens
        capacity_needed = (request.input_limit_tokens is not None
                           and projected > request.input_limit_tokens)
        trigger = request.trigger_hint or (CompactionTrigger.CAPACITY if capacity_needed
                                           else CompactionTrigger.ECONOMIC)
        assumptions = (*econ.assumptions,
                       f"cache hit ratio {econ.cache_hit_ratio:.2f} (observed)",
                       f"{econ.remaining_calls:.1f} more model calls expected (observed)")

        def decide(outcome: CompactionOutcome, reason: str, before: Decimal, after: Decimal,
                   **kw: Any) -> CompactionResult:
            decision = CompactionDecision(
                outcome=outcome, reason=reason, trigger=trigger,
                cost_before_usd=str(before.quantize(Decimal("0.000001"))),
                cost_after_usd=str(after.quantize(Decimal("0.000001"))),
                assumptions=assumptions,
                uncertainty="cost estimates use local token counts (about ±25 %)",
                generation=request.identity.state_version, **kw)
            return CompactionResult(decision, history)     # the original context, unchanged

        if view.pending_calls:      # 1. never compact through an unfinished tool exchange
            return decide(CompactionOutcome.DEFER, "a tool call is still waiting for its "
                          "result", Decimal(0), Decimal(0))
        candidates = self._candidates(view)
        cand_tokens = sum(p.tokens for p in candidates)
        stub_tokens = STUB_TOKENS * len(candidates)
        saved = max(0, cand_tokens - stub_tokens)
        eff_rate = (Decimal(str(econ.cache_hit_ratio)) * econ.cached_rate
                    + Decimal(str(1 - econ.cache_hit_ratio)) * econ.input_rate)
        future_keep = Decimal(cand_tokens) * eff_rate * Decimal(str(econ.remaining_calls)) / _M
        future_after = Decimal(stub_tokens) * eff_rate * Decimal(str(econ.remaining_calls)) / _M
        first_turn = min((p.turn for p in candidates), default=view.turns)
        tail_tokens = sum(p.tokens for p in view.parts if p.turn >= first_turn) - saved
        rebuild = (Decimal(max(0, tail_tokens)) * (econ.input_rate - econ.cached_rate)
                   * Decimal(str(econ.cache_hit_ratio)) / _M)
        rehydrate = (Decimal(str(econ.rehydrate_probability)) * Decimal(cand_tokens)
                     * econ.input_rate / _M)
        benefit = future_keep - future_after - rebuild - rehydrate

        if not candidates:
            if capacity_needed:
                return decide(CompactionOutcome.CANNOT_VALIDATE,
                              "the protected context alone is too large for the model; pausing "
                              "is safer than dropping anything", future_keep, future_keep)
            return decide(CompactionOutcome.KEEP, "nothing finished is large enough to be worth "
                          "archiving", future_keep, future_keep)
        # RECOVERY: the owner asked (Compact Now). Economics don't veto it; the protected
        # content, validation and the fence below still do.
        if trigger == CompactionTrigger.ECONOMIC and benefit <= 0:
            return decide(CompactionOutcome.KEEP, "keeping the warm prefix is cheaper than "
                          "rewriting it", future_keep,
                          future_after + rebuild + rehydrate)

        # 2-3. snapshot and persist the recoverable originals first.
        revision = request.current_revision()
        length = len(history)
        stubs: dict[tuple[int, int], EvidenceRef] = {}
        for part in candidates:
            data = self._native.payload_bytes(history, part.turn, part.index)
            stubs[(part.turn, part.index)] = self._archive(data)
        # 4. the candidate history
        candidate = self._native.with_stubs(history, stubs)
        # 5-6. structural and protected-content validation
        checks = self._native.validate(history, candidate, set(stubs))
        after_view = self._native.view(candidate)
        if capacity_needed and request.input_limit_tokens is not None and \
                after_view.total_tokens + request.reserve_tokens > request.input_limit_tokens:
            checks.append(ValidationCheck("fits_model", False,
                                          "still too large after archiving finished results"))
        # 7. recheck revisions and events after the snapshot
        moved = request.current_revision() != revision or (
            request.current_length is not None and request.current_length() != length)
        checks.append(ValidationCheck("no_change_since_snapshot", not moved,
                                      "steering or a new event arrived" if moved else ""))
        archived = tuple(stubs.values())
        if not all(check.passed for check in checks):
            failed = next(check for check in checks if not check.passed)
            outcome = (CompactionOutcome.DEFER if failed.name == "no_change_since_snapshot"
                       else CompactionOutcome.CANNOT_VALIDATE)
            return decide(outcome, f"kept the original context: {failed.name}"
                          + (f" ({failed.detail})" if failed.detail else ""),
                          future_keep, future_keep, validation=tuple(checks), archived=archived,
                          tokens_before=view.total_tokens, tokens_after=view.total_tokens)
        # 8-11. commit (the caller swaps the list in place under its own fence)
        decision = CompactionDecision(
            outcome=CompactionOutcome.COMPACTED,
            reason=(f"archived {len(candidates)} finished tool result(s); "
                    + ("needed to fit the model" if trigger == CompactionTrigger.CAPACITY
                       else "cheaper over the rest of this task")),
            trigger=trigger, cost_before_usd=str(future_keep.quantize(Decimal("0.000001"))),
            cost_after_usd=str((future_after + rebuild + rehydrate).quantize(
                Decimal("0.000001"))),
            assumptions=assumptions,
            uncertainty="cost estimates use local token counts (about ±25 %)",
            validation=tuple(checks), committed=True,
            generation=request.identity.state_version + 1, archived=archived,
            retained_native_parts=sum(1 for p in after_view.parts if p.role == "model"),
            tokens_before=view.total_tokens, tokens_after=after_view.total_tokens)
        return CompactionResult(decision, candidate,
                                {ref.evidence_id: ref for ref in archived})

    @staticmethod
    def _candidates(view: HistoryView) -> list[PartView]:
        """Completed tool results outside the protected tail, big enough to pay for a stub."""
        response_turns = sorted({p.turn for p in view.parts if p.kind == "function_response"})
        protected = set(response_turns[-PROTECTED_TAIL_EXCHANGES:])
        return [p for p in view.parts
                if p.kind == "function_response" and p.role == "user" and not p.archived
                and not p.holds_reference and p.turn not in protected
                and p.tokens >= MIN_PAYLOAD_TOKENS]


def remaining_calls_forecast(*, steps_so_far: int, finished_run_steps: Sequence[int],
                             max_steps: int) -> tuple[float, str]:
    """Expected further model calls in this run, from observed behavior: the median length of
    finished runs (when there are enough), bounded by the run's own limit. Never a constant."""
    left = max(0, max_steps - steps_so_far)
    history = sorted(n for n in finished_run_steps if n > 0)
    if len(history) >= 5:
        median = history[len(history) // 2]
        return float(min(left, max(1, median - steps_so_far))), \
            f"median of {len(history)} finished runs"
    # Few observations: the run itself so far is the only evidence (it has used N steps, so a
    # comparable remainder is the neutral guess), bounded by its limit.
    return float(min(left, max(1, steps_so_far))), "this run's own pace (few finished runs)"
