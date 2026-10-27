"""RetrievalService over L3 knowledge (Session 7, spec §8 retrieval pipeline).

1. Scope and current authorization (Session 4's read set; a revoked scope reads nothing).
2. Mandatory pinned requirements (owner preferences marked "always").
3. Exact identifiers and explicit references (quoted phrases, paths, ids) — exact matches.
4. Lexical candidates (token overlap with document-length normalization).
5. Vector candidates when a working index is available (candidates only, never judgment).
6. Dependency expansion (records an included record cites as positive dependencies).
7. Freshness and contradictions (expired records out; same subject, different text: reported,
   and the narrower scope wins).
8. A coverage manifest: what was searched, what fit, and whether an exhaustive request was
   really covered (vector search never establishes completeness).
Budgets are explicit (tokens), not a universal top-k.
"""

from __future__ import annotations

import math
import re
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Final

from agent_host.contracts.types.memory_arch import (
    InclusionReason, KnowledgeRecord, RecordKind,
)

_TOKEN: Final = re.compile(r"[\w\-./@]{2,}", re.UNICODE)
_QUOTED: Final = re.compile(r"[\"“”']([^\"“”']{3,120})[\"“”']")
_IDENTIFIER: Final = re.compile(r"(?:[~/][\w\-./ ]+|[\w\-]+\.[A-Za-z0-9]{1,6}\b|#\d+|"
                                r"\b[A-Z]{2,}-\d+\b|\b[0-9a-f]{8,}\b)")
_STOP: Final = frozenset("the a an and or of to in on for is are was be it this that with my "
                         "me i you we please can could would should do does did what when where "
                         "which who how".split())

KnowledgeSource = Callable[..., "list[tuple[KnowledgeRecord, str]]"]
VectorSearch = Callable[[str, Sequence[str], int], "list[tuple[str, float]]"]


def _fold(token: str) -> str:
    """Light, symmetric plural folding (``budgets`` ~ ``budget``, ``policies`` ~ ``policy``)."""
    if len(token) > 4 and token.endswith("ies"):
        return token[:-3] + "y"
    if len(token) > 3 and token.endswith("s") and not token.endswith(("ss", "us", "is")):
        return token[:-1]
    return token


def _tokens(text: str) -> list[str]:
    return [_fold(t) for t in (m.group(0).lower().strip("./-") for m in _TOKEN.finditer(text))
            if t and t not in _STOP]


@dataclass(frozen=True)
class RetrievedItem:
    record_id: str
    text: str
    kind: RecordKind
    scope: str
    reason: InclusionReason
    score: float
    exact: bool = False
    via: str = "lexical"            # pinned | exact | lexical | vector | dependency
    source_version: str = ""


@dataclass(frozen=True)
class RetrievalResult:
    items: tuple[RetrievedItem, ...]
    coverage: str                      # "complete" | "partial"
    gaps: tuple[str, ...] = ()
    contradictions: tuple[tuple[str, str], ...] = ()
    stage_counts: Mapping[str, int] = field(default_factory=dict)
    searched: int = 0


@dataclass
class RetrievalService:
    knowledge: KnowledgeSource
    authorized: Callable[[str], bool] = lambda _scope: True
    vector_search: VectorSearch | None = None
    chars_per_token: float = 4.0

    def retrieve(self, *, query: str, scope: str, session_id: str = "", run_id: str = "",
                 budget_tokens: int = 4_000, exhaustive: bool = False,
                 explicit_ids: Sequence[str] = ()) -> RetrievalResult:
        gaps: list[str] = []
        records = [(r, t) for r, t in self.knowledge(scope=scope, session_id=session_id,
                                                     run_id=run_id)
                   if self.authorized(r.scope)]                                   # stage 1
        by_id = {r.record_id: (r, t) for r, t in records}
        counts = {"authorized": len(records)}
        chosen: dict[str, RetrievedItem] = {}

        def take(record: KnowledgeRecord, text: str, reason: InclusionReason, score: float,
                 via: str, exact: bool = False) -> None:
            known = chosen.get(record.record_id)
            if known is None or score > known.score:
                chosen[record.record_id] = RetrievedItem(
                    record.record_id, text, record.kind, record.scope, reason, score, exact, via,
                    source_version=str(record.version))

        for record, text in records:                                              # stage 2
            if record.kind == RecordKind.OWNER_PREFERENCE and \
                    record.subject_key.startswith("always:"):
                take(record, text, InclusionReason.MANDATORY_INSTRUCTION, 10.0, "pinned")
        for record_id in explicit_ids:                                            # stage 3a
            if record_id in by_id:
                record, text = by_id[record_id]
                take(record, text, InclusionReason.DIRECT_EVIDENCE, 9.0, "exact", True)
        needles = [m.group(1).lower() for m in _QUOTED.finditer(query)] + \
            [m.group(0).lower().strip() for m in _IDENTIFIER.finditer(query)]
        for record, text in records:                                              # stage 3b
            lowered = text.lower()
            if any(n and n in lowered for n in needles):
                take(record, text, InclusionReason.DIRECT_EVIDENCE, 8.0, "exact", True)
        counts["exact"] = sum(1 for i in chosen.values() if i.via == "exact")

        query_tokens = set(_tokens(query))                                        # stage 4
        if query_tokens:
            df: dict[str, int] = {}
            docs = [(record, text, _tokens(text)) for record, text in records]
            for _, _, tokens in docs:
                for token in set(tokens):
                    df[token] = df.get(token, 0) + 1
            n = max(1, len(docs))
            for record, text, tokens in docs:
                overlap = query_tokens & set(tokens)
                if not overlap:
                    continue
                idf = sum(math.log(1 + n / df[t]) for t in overlap)
                score = idf / math.sqrt(1 + len(tokens) / 50)
                if record.kind == RecordKind.OWNER_PREFERENCE:
                    score += 2.0     # a relevant owner preference outranks a loose match
                take(record, text, InclusionReason.OPTIONAL, min(7.0, score), "lexical")
        counts["lexical"] = sum(1 for i in chosen.values() if i.via == "lexical")

        if self.vector_search is not None:                                        # stage 5
            try:
                hits = self.vector_search(query, [r.record_id for r, _ in records], 32)
            except Exception as exc:
                hits = []
                gaps.append(f"vector index unavailable ({type(exc).__name__}): lexical only")
            for record_id, similarity in hits:
                if record_id in by_id and similarity > 0.0:
                    record, text = by_id[record_id]
                    take(record, text, InclusionReason.OPTIONAL, 5.0 * similarity, "vector")
        else:
            gaps.append("no vector index: lexical retrieval only")
        counts["vector"] = sum(1 for i in chosen.values() if i.via == "vector")

        for item in list(chosen.values()):                                        # stage 6
            record, _ = by_id[item.record_id]
            for dep in record.dependency_manifest.dependencies:
                if dep.key.startswith("record:"):
                    target = dep.key.split(":", 1)[1]
                    if target in by_id and target not in chosen:
                        dep_record, dep_text = by_id[target]
                        take(dep_record, dep_text, InclusionReason.DIRECT_EVIDENCE,
                             item.score * 0.9, "dependency")
        counts["dependency"] = sum(1 for i in chosen.values() if i.via == "dependency")

        contradictions = self._contradictions(by_id, chosen)                     # stage 7
        for loser, _winner in contradictions:
            chosen.pop(loser, None)

        if exhaustive:
            # Completeness is established by enumeration, never by similarity search.
            for record, text in records:
                if record.record_id not in chosen and not any(
                        record.record_id == loser for loser, _ in contradictions):
                    take(record, text, InclusionReason.DIRECT_EVIDENCE, 0.1, "enumeration")
        ranked = sorted(chosen.values(), key=lambda i: (-_rank(i.reason), -i.score, i.record_id))
        budget = budget_tokens
        kept: list[RetrievedItem] = []
        left: list[RetrievedItem] = []
        for item in ranked:                                                       # stage 8
            cost = int(len(item.text) / self.chars_per_token) + 1
            if item.reason == InclusionReason.MANDATORY_INSTRUCTION or cost <= budget:
                kept.append(item)
                budget -= cost
            else:
                left.append(item)
        evidence_left = [i for i in left if i.reason == InclusionReason.DIRECT_EVIDENCE]
        if exhaustive and left:
            gaps.append(f"exhaustive request: {len(records)} records in scope, {len(kept)} fit; "
                        "the rest must be read in parts")
        elif evidence_left:
            gaps.append(f"{len(evidence_left)} matching records did not fit the budget")
        coverage = "partial" if evidence_left or (exhaustive and left) else "complete"
        counts["included"] = len(kept)
        return RetrievalResult(items=tuple(kept), coverage=coverage, gaps=tuple(gaps),
                               contradictions=tuple(contradictions), stage_counts=counts,
                               searched=len(records))

    @staticmethod
    def _contradictions(by_id: Mapping[str, tuple[KnowledgeRecord, str]],
                        chosen: Mapping[str, RetrievedItem]) -> list[tuple[str, str]]:
        """Same subject, different text, both active: the narrower scope (a project over
        general) wins; within one scope the newer record wins. Returns (loser, winner)."""
        by_subject: dict[str, list[KnowledgeRecord]] = {}
        for record_id in chosen:
            record, _ = by_id[record_id]
            if record.subject_key:
                by_subject.setdefault(record.subject_key, []).append(record)
        out: list[tuple[str, str]] = []
        for records in by_subject.values():
            if len(records) < 2:
                continue
            texts = {by_id[r.record_id][1] for r in records}
            if len(texts) < 2:
                continue
            winner = max(records, key=lambda r: (r.scope != "general", r.updated_ms))
            out += [(r.record_id, winner.record_id) for r in records
                    if r.record_id != winner.record_id]
        return out


def _rank(reason: InclusionReason) -> int:
    return {InclusionReason.MANDATORY_INSTRUCTION: 3, InclusionReason.DIRECT_EVIDENCE: 2}.get(
        reason, 1)
