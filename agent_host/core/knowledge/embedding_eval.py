"""The offline evaluation an embedding generation must pass before it is promoted (ADR-0006).

Over the owner's own records: each record's rarest words form a lexical anchor query (a
question whose answer is known to be that record). Both generations embed the records and
the queries; each query is ranked among the records ``candidates_for(scope)`` offers (the
production pre-ranking filter, e.g. the store's scoped query), and every result is checked
against the read rule ``may_read`` separately: a leak is any result the rule refuses, so a
broken filter shows up here instead of in a prompt.
The candidate passes when there are enough anchors to judge, its recall@k is no worse than
today's beyond a small tolerance, and nothing leaked.

Running it costs embedding calls over the owner's records, so it runs only when the owner
asks (the embedders are injected; tests use fakes). Pure code: no store, no network.
"""

from __future__ import annotations

import math
import re
from collections import Counter
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Final

DOCUMENT_TASK: Final = "RETRIEVAL_DOCUMENT"
QUERY_TASK: Final = "RETRIEVAL_QUERY"
MIN_ANCHORS: Final = 20
TOLERANCE: Final = 0.02
_WORD = re.compile(r"[a-z0-9][a-z0-9_-]{3,}")

Embedder = Callable[[list[str], str], Sequence[Sequence[float]]]
MayRead = Callable[[str, str], bool]          # (reader scope, record scope) -> allowed
CandidatesFor = Callable[[str], Sequence["EvalRecord"]]


@dataclass(frozen=True)
class EvalRecord:
    memory_id: str
    scope: str
    text: str


@dataclass(frozen=True)
class GenerationEvaluation:
    current: str
    candidate: str
    anchors: int
    current_recall: float
    candidate_recall: float
    leaks: int
    reasons: tuple[str, ...]

    @property
    def passed(self) -> bool:
        return not self.reasons


def _same_scope(reader: str, record: str) -> bool:
    return reader == record


def anchor_queries(records: Sequence[EvalRecord], *, words: int = 3) -> dict[str, str]:
    """memory_id -> its ``words`` rarest words (by how many records use them), in text order;
    a record with fewer than two distinctive words has no anchor."""
    seen = [set(_WORD.findall(record.text.lower())) for record in records]
    frequency = Counter(word for found in seen for word in found)
    anchors: dict[str, str] = {}
    for record, found in zip(records, seen, strict=True):
        rarest = sorted(found, key=lambda word: (frequency[word], word))[:words]
        if len(rarest) >= 2:
            ordered = [w for w in dict.fromkeys(_WORD.findall(record.text.lower()))
                       if w in rarest]
            anchors[record.memory_id] = " ".join(ordered)
    return anchors


def _cosine(left: Sequence[float], right: Sequence[float]) -> float:
    if not left or len(left) != len(right):
        return 0.0
    dot = sum(a * b for a, b in zip(left, right, strict=True))
    norm = math.sqrt(sum(a * a for a in left)) * math.sqrt(sum(b * b for b in right))
    return dot / norm if norm else 0.0


def _recall(records: Sequence[EvalRecord], anchors: dict[str, str], embed: Embedder, *,
            k: int, may_read: MayRead, candidates_for: CandidatesFor) -> tuple[float, int]:
    vectors = dict(zip((r.memory_id for r in records),
                       embed([r.text for r in records], DOCUMENT_TASK), strict=True))
    ids = list(anchors)
    queries = dict(zip(ids, embed([anchors[i] for i in ids], QUERY_TASK), strict=True))
    by_id = {record.memory_id: record for record in records}
    hits = leaks = 0
    for memory_id in ids:
        reader = by_id[memory_id].scope
        offered = [r for r in candidates_for(reader) if r.memory_id in vectors]
        ranked = sorted(offered, key=lambda r: (-_cosine(queries[memory_id],
                                                         vectors[r.memory_id]), r.memory_id))
        top = ranked[:k]
        hits += any(r.memory_id == memory_id for r in top)
        leaks += sum(1 for r in top if not may_read(reader, r.scope))
    return (hits / len(ids) if ids else 0.0), leaks


def evaluate_generation(records: Sequence[EvalRecord], *, current: str, candidate: str,
                        embed_current: Embedder, embed_candidate: Embedder, k: int = 5,
                        may_read: MayRead = _same_scope,
                        candidates_for: CandidatesFor | None = None,
                        min_anchors: int = MIN_ANCHORS,
                        tolerance: float = TOLERANCE) -> GenerationEvaluation:
    if candidates_for is None:
        def candidates_for(reader: str) -> Sequence[EvalRecord]:
            return [r for r in records if may_read(reader, r.scope)]
    anchors = anchor_queries(records)
    reasons: list[str] = []
    if len(anchors) < min_anchors:
        reasons.append(f"only {len(anchors)} of the owner's records can be checked "
                       f"(at least {min_anchors} are needed)")
        return GenerationEvaluation(current, candidate, len(anchors), 0.0, 0.0, 0,
                                    tuple(reasons))
    today, leaks_today = _recall(records, anchors, embed_current, k=k, may_read=may_read,
                                 candidates_for=candidates_for)
    new, leaks_new = _recall(records, anchors, embed_candidate, k=k, may_read=may_read,
                             candidates_for=candidates_for)
    if new + tolerance < today:
        reasons.append(f"it finds fewer known answers ({new:.0%} against {today:.0%} today)")
    leaks = leaks_today + leaks_new
    if leaks:
        reasons.append(f"{leaks} result(s) came from a place the reader may not read")
    return GenerationEvaluation(current, candidate, len(anchors), round(today, 4),
                                round(new, 4), leaks, tuple(reasons))
