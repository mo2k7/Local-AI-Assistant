"""ContextAssembler: the decision-specific L1 manifest (Session 7, spec §5 L1, §8).

Mandatory items (instructions, the active request, unfinished earlier requests, continuation
requirements) are included verbatim or the assembly fails with ``ContextTooLarge``: nothing is
silently truncated. Direct evidence comes next; optional context is chosen by priority within
an explicit token budget (no universal top-k). The chosen items are rendered in their source
order, never reordered by priority. Every decision is recorded in a ``ContextManifest``.
"""

from __future__ import annotations

import threading
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Final

from agent_host.contracts.types.memory_arch import (
    GENERAL_SCOPE_WIRE, ContextItem, ContextManifest, ContextSection, InclusionReason,
    OmittedItem, canonical_digest,
)

POLICY_VERSION: Final = "ctx-1"
_MANDATORY: Final = frozenset({InclusionReason.MANDATORY_INSTRUCTION,
                               InclusionReason.ACTIVE_DEPENDENCY, InclusionReason.CONTINUATION})
_STABLE_SECTIONS: Final = frozenset({ContextSection.A_POLICY, ContextSection.B_TASK})


@dataclass(frozen=True)
class ContextCandidate:
    item_id: str
    section: ContextSection
    reason: InclusionReason
    label: str
    text: str
    source_id: str = ""
    source_version: str = ""
    verbatim: bool = True            # False: the text is a marked excerpt of a longer original
    priority: int = 0                # optional items: higher is kept first
    omit_reason: str = ""            # set by the caller when it already knows to leave it out
    duplicated_by: tuple[str, ...] = ()  # higher-priority items that contain this evidence


@dataclass(frozen=True)
class ContextPolicy:
    input_limit_tokens: int | None
    reserve_tool_tokens: int = 0     # room for tool results expected later in this turn
    reserve_output_tokens: int = 0   # only for providers whose output shares the input window
    safety_ratio: float = 0.1        # measured margin for estimate error
    optional_budget_tokens: int | None = None
    version: str = POLICY_VERSION

    def available_tokens(self) -> int | None:
        if self.input_limit_tokens is None:
            return None
        margin = int(self.input_limit_tokens * max(0.0, self.safety_ratio))
        return max(0, self.input_limit_tokens - self.reserve_tool_tokens
                   - self.reserve_output_tokens - margin)


class ContextTooLarge(Exception):
    """The mandatory context alone doesn't fit the selected model's supported input."""

    def __init__(self, needed_tokens: int, available_tokens: int,
                 mandatory_ids: tuple[str, ...]) -> None:
        super().__init__(f"mandatory context needs ~{needed_tokens} tokens; "
                         f"{available_tokens} fit")
        self.needed_tokens = needed_tokens
        self.available_tokens = available_tokens
        self.mandatory_ids = mandatory_ids


class TokenEstimator:
    """A local token estimate with an explicit uncertainty band, calibrated from the counts the
    provider later reports (exponentially weighted, clamped against outliers)."""

    def __init__(self, chars_per_token: float = 4.0, *, alpha: float = 0.2) -> None:
        self._chars_per_token = chars_per_token
        self._ratio = 1.0                 # actual / estimated
        self._error = 0.25                # relative uncertainty
        self._alpha = alpha
        self._samples = 0
        self._lock = threading.Lock()

    def estimate(self, text: str) -> int:
        with self._lock:
            ratio = self._ratio
        return int(round(len(text) / self._chars_per_token * ratio))

    def uncertainty(self, tokens: int) -> int:
        with self._lock:
            error = self._error
        return int(round(tokens * error))

    def observe(self, *, estimated: int, actual: int) -> None:
        if estimated <= 0 or actual <= 0:
            return
        sample = min(2.0, max(0.5, actual / estimated))
        with self._lock:
            base = sample / self._ratio if self._samples else sample
            self._ratio = (1 - self._alpha) * self._ratio + self._alpha * sample \
                if self._samples else sample
            relative = abs(base - 1.0) if self._samples else 0.25
            self._error = max(0.05, min(0.5, (1 - self._alpha) * self._error
                                        + self._alpha * relative))
            self._samples += 1


def assemble(candidates: Sequence[ContextCandidate], policy: ContextPolicy,
             estimator: TokenEstimator, *, render: Callable[[list[ContextCandidate]], str],
             gaps: Sequence[str] = (), scope: str = GENERAL_SCOPE_WIRE,
             now_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000,
             ) -> tuple[str, ContextManifest]:
    tokens = {c.item_id: estimator.estimate(c.text) for c in candidates}
    available = policy.available_tokens()
    mandatory = [c for c in candidates if c.reason in _MANDATORY and not c.omit_reason]
    mandatory_tokens = sum(tokens[c.item_id] for c in mandatory)
    if available is not None and mandatory_tokens > available:
        raise ContextTooLarge(mandatory_tokens, available, tuple(c.item_id for c in mandatory))

    chosen: set[str] = {c.item_id for c in mandatory}
    omitted: list[OmittedItem] = []
    evidence_gaps: list[str] = list(gaps)
    used = mandatory_tokens
    optional_used = 0
    pre_omitted = [c for c in candidates if c.omit_reason]
    for c in pre_omitted:
        omitted.append(OmittedItem(c.item_id, c.label, c.omit_reason, tokens[c.item_id]))
    evidence = [c for c in candidates if c.reason == InclusionReason.DIRECT_EVIDENCE
                and not c.omit_reason]
    optional = sorted((c for c in candidates if c.reason == InclusionReason.OPTIONAL
                       and not c.omit_reason),
                      key=lambda c: (-c.priority, candidates.index(c)))
    for group in (evidence, optional):
        for c in group:
            cost = tokens[c.item_id]
            if c.duplicated_by and chosen.issuperset(c.duplicated_by):
                omitted.append(OmittedItem(c.item_id, c.label, "duplicate_of_recent_turns", cost))
                continue
            fits = available is None or used + cost <= available
            within_optional = (c.reason != InclusionReason.OPTIONAL
                               or policy.optional_budget_tokens is None
                               or optional_used + cost <= policy.optional_budget_tokens)
            if fits and within_optional:
                chosen.add(c.item_id)
                used += cost
                if c.reason == InclusionReason.OPTIONAL:
                    optional_used += cost
            else:
                omitted.append(OmittedItem(c.item_id, c.label, "over_budget", cost))
                if c.reason == InclusionReason.DIRECT_EVIDENCE:
                    evidence_gaps.append(f"{c.item_id}: over_budget")

    selected = [c for c in candidates if c.item_id in chosen]   # source order kept
    text = render(selected)
    stable = [c for c in selected if c.section in _STABLE_SECTIONS]
    prefix_id = canonical_digest([[c.item_id, c.source_version, c.text] for c in stable])
    total = estimator.estimate(text)
    manifest = ContextManifest(
        policy_version=policy.version,
        items=tuple(ContextItem(item_id=c.item_id, section=c.section, reason=c.reason,
                                label=c.label, chars=len(c.text), tokens_estimate=tokens[c.item_id],
                                verbatim=c.verbatim, source_id=c.source_id,
                                source_version=c.source_version) for c in selected),
        omitted=tuple(omitted), mandatory_ids=tuple(c.item_id for c in mandatory),
        token_estimate=total, token_uncertainty=estimator.uncertainty(total),
        cache_prefix_id=prefix_id,
        coverage="partial" if evidence_gaps else "complete",
        evidence_gaps=tuple(evidence_gaps),
        native_dependencies=("limit_unknown",) if available is None else (),
        created_ms=now_ms(), scope=scope)
    return text, manifest


def context_too_large_message(exc: ContextTooLarge, model: str | None) -> str:
    """What the owner reads when the request can't fit (plain words, no internals)."""
    name = model or "the selected model"
    return (f"This is more than {name} can read at once: it needs about "
            f"{exc.needed_tokens:,} tokens, and {name} takes about {exc.available_tokens:,}. "
            "I didn't shorten or skip any of it.\n\n"
            "Ways forward:\n"
            "- Start a new chat and send it there, so earlier messages don't take up room.\n"
            "- Split it into parts and send them one at a time.\n"
            "- Attach fewer or smaller files.\n"
            "- Pick a model that reads more at once.")


def with_system_items(manifest: ContextManifest, *, system_instruction: str,
                      tools: Sequence[object], project_instructions: str = "",
                      estimator: TokenEstimator | None = None) -> ContextManifest:
    """The manifest with the request's system instruction (and the project's owner-written
    instructions, which ride in it) as mandatory section-A items. The cache-prefix identity
    then covers what really leads the request: system instruction, tool definitions, then the
    stable sections of the user turn."""
    from dataclasses import replace

    est = estimator or TokenEstimator()
    system_digest = canonical_digest(system_instruction)
    items = [ContextItem("system_instruction", ContextSection.A_POLICY,
                         InclusionReason.MANDATORY_INSTRUCTION, "system_instruction",
                         len(system_instruction), est.estimate(system_instruction), True,
                         source_version=system_digest)]
    if project_instructions:
        items.append(ContextItem("project_instructions", ContextSection.A_POLICY,
                                 InclusionReason.MANDATORY_INSTRUCTION, "project_instructions",
                                 len(project_instructions), est.estimate(project_instructions),
                                 True, source_version=canonical_digest(project_instructions)))
    # Tool definitions (names, descriptions, schemas) are part of the cacheable prefix too.
    tools_digest = canonical_digest([t if isinstance(t, dict) else repr(t) for t in tools])
    extra = sum(item.tokens_estimate for item in items)
    return replace(manifest, items=(*items, *manifest.items),
                   mandatory_ids=(*(item.item_id for item in items), *manifest.mandatory_ids),
                   token_estimate=manifest.token_estimate + extra,
                   token_uncertainty=est.uncertainty(manifest.token_estimate + extra),
                   cache_prefix_id=canonical_digest([system_digest, tools_digest,
                                                     manifest.cache_prefix_id]))
