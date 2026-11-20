"""ADR-0006: the offline evaluation a new embedding generation must pass before promotion.
Fake embedders only: running it for real costs embedding calls and waits for the owner."""

from __future__ import annotations

import hashlib
import re

from agent_host.core.knowledge.embedding_eval import (
    EvalRecord, anchor_queries, evaluate_generation,
)

TOPICS = ["passport", "lufthansa", "metric", "dentist", "invoice", "mortgage", "piano",
          "marathon", "vegetarian", "kyoto", "spreadsheet", "allergy", "pension", "quartet",
          "glacier", "orchard", "telescope", "saffron", "cathedral", "harbour", "violin",
          "sapphire", "tundra", "lantern", "meadow", "falcon", "compass", "ember", "riddle",
          "willow"]


def _records() -> list[EvalRecord]:
    out = []
    for i, topic in enumerate(TOPICS):
        scope = "general" if i % 2 else "project:a"
        out.append(EvalRecord(f"m{i:02d}", scope,
                              f"The owner mentioned {topic} and {TOPICS[(i + 7) % 30]}x{i} "
                              f"while planning the week together."))
    return out


def _bag(texts, _task):
    """A deterministic bag-of-words embedder: good at finding a text by its rare words."""
    vectors = []
    for text in texts:
        vector = [0.0] * 64
        for word in re.findall(r"[a-z0-9]{4,}", text.lower()):
            vector[int(hashlib.sha256(word.encode()).hexdigest(), 16) % 64] += 1.0
        vectors.append(vector)
    return vectors


def _collapsed(texts, _task):
    return [[1.0] * 64 for _ in texts]


def test_a_candidate_as_good_as_today_passes():
    result = evaluate_generation(_records(), current="gemini-embedding-001",
                                 candidate="gemini-embedding-2", embed_current=_bag,
                                 embed_candidate=_bag, k=3)
    assert result.passed and result.anchors == 30 and result.leaks == 0
    assert result.candidate_recall == result.current_recall >= 0.9


def test_a_candidate_that_finds_fewer_known_answers_fails():
    result = evaluate_generation(_records(), current="gemini-embedding-001",
                                 candidate="gemini-embedding-2", embed_current=_bag,
                                 embed_candidate=_collapsed, k=3)
    assert not result.passed and result.candidate_recall < result.current_recall
    assert any("finds fewer known answers" in reason for reason in result.reasons)


def test_too_few_of_the_owners_records_cant_judge_a_promotion():
    result = evaluate_generation(_records()[:5], current="a", candidate="b",
                                 embed_current=_bag, embed_candidate=_bag)
    assert not result.passed and result.anchors == 5
    assert result.reasons == ("only 5 of the owner's records can be checked (at least 20 are "
                              "needed)",)


def test_a_broken_scope_filter_shows_up_as_leaks_not_in_a_prompt():
    records = _records()
    result = evaluate_generation(records, current="a", candidate="b", embed_current=_bag,
                                 embed_candidate=_bag, k=5,
                                 candidates_for=lambda _scope: records)   # offers every scope
    assert not result.passed and result.leaks > 0
    assert any("may not read" in reason for reason in result.reasons)


def test_anchors_are_each_records_rarest_words():
    records = _records()
    anchors = anchor_queries(records)
    assert "passport" in anchors["m00"] and "owner" not in anchors["m00"]
    assert anchor_queries([EvalRecord("x", "general", "ok yes")]) == {}
