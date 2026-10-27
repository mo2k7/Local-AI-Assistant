"""Embedding generations (Session 7, ADR-0006).

A vector is only ever compared with vectors of the same generation (the index row's
``embedding_model`` label names it). A row another generation made is lexical-only on the
prompt path and re-embedded here instead: a bounded pass (``max_rows`` per call) the
composition root runs in the background, through the embedding service's held and reported
request path, so the daily limit and the meter see it. Resumable by construction: a row
stays stale until its new vector is written, and a refreshed row is never selected again.
"""

from __future__ import annotations

import logging
from typing import Any

from .guardrails import assess_text_for_policy_flags

logger = logging.getLogger(__name__)
DOCUMENT_TASK = "RETRIEVAL_DOCUMENT"


def rebuild_stale_vectors(manager: Any, *, max_rows: int = 32) -> int:
    """Re-embed up to ``max_rows`` stale rows; returns how many were settled (0: none left).
    A secret-looking memory is never sent again: its row becomes lexical-only (an empty
    vector under today's label), so it can't block the pass."""
    service = getattr(manager, "_embedding_service", None)
    model = str(getattr(service, "model_name", "") or "")
    if service is None or not model:
        return 0
    store = manager.store
    ids = store.stale_semantic_ids(model=model, limit=max_rows)
    if not ids:
        return 0
    records = {record.memory_id: record for record in store.load_records_by_ids(ids)}
    sendable = []
    for memory_id in ids:
        record = records.get(memory_id)
        content = getattr(record, "content", "") or ""
        if record is None or not content.strip() or \
                "secret_like" in assess_text_for_policy_flags(content).flags:
            store.replace_semantic_vector(memory_id, vector=(), model=model)
            continue
        sendable.append(record)
    if sendable:
        vectors = service.embed_batch([record.content for record in sendable],
                                      task_type=DOCUMENT_TASK)
        for record, vector in zip(sendable, vectors, strict=True):
            store.replace_semantic_vector(record.memory_id, vector=tuple(vector), model=model)
    return len(ids)
