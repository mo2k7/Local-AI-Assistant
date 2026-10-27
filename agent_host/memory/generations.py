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


class _GovernanceUnavailable(Exception):
    pass


def _may_send(manager: Any, record: Any, cache: dict[tuple[str, str], Any]) -> bool:
    """Recall's own gates, before any content leaves the Mac: the source chat's memory is ON
    (its signed row decides), the owner hasn't forgotten or replaced it (the recall governor),
    and it doesn't look like a secret. Raises when governance can't be read (fail closed)."""
    from .types import MemoryMode

    content = getattr(record, "content", "") or ""
    if not content.strip() or "secret_like" in assess_text_for_policy_flags(content).flags:
        return False
    session_id = str(getattr(record, "session_id", "") or "")
    try:
        session = manager.store.get_session(session_id)
    except Exception:
        session = None
    if session is None or getattr(session, "memory_mode", None) != MemoryMode.ON:
        return False
    governor = getattr(manager, "_recall_governor", None)
    if governor is None:
        return True
    scope = manager.scope_of_session(session_id).wire
    key = (scope, session_id)
    if key not in cache:
        try:
            cache[key] = governor(scope, session_id)
        except Exception as exc:
            raise _GovernanceUnavailable from exc
    return record.memory_id not in cache[key]


def rebuild_stale_vectors(manager: Any, *, max_rows: int = 32) -> int:
    """Re-embed up to ``max_rows`` stale rows; returns how many were settled (0: none left, or
    governance can't be read, in which case nothing is sent and nothing changes). A row recall
    would never use (a secret-looking, forgotten or replaced memory, or one from a chat whose
    memory is off) is never sent: it becomes lexical-only (an empty vector under today's
    label), so it can't block the pass."""
    service = getattr(manager, "_embedding_service", None)
    model = str(getattr(service, "model_name", "") or "")
    if service is None or not model:
        return 0
    store = manager.store
    ids = store.stale_semantic_ids(model=model, limit=max_rows)
    if not ids:
        return 0
    records = {record.memory_id: record for record in store.load_records_by_ids(ids)}
    cache: dict[tuple[str, str], Any] = {}
    try:
        verdicts = {memory_id: records.get(memory_id) is not None
                    and _may_send(manager, records[memory_id], cache) for memory_id in ids}
    except _GovernanceUnavailable:
        logger.info("re-embedding waits: memory governance is unavailable")
        return 0
    sendable = []
    for memory_id in ids:
        if not verdicts[memory_id]:
            store.replace_semantic_vector(memory_id, vector=(), model=model)
            continue
        sendable.append(records[memory_id])
    if sendable:
        vectors = service.embed_batch([record.content for record in sendable],
                                      task_type=DOCUMENT_TASK)
        for record, vector in zip(sendable, vectors, strict=True):
            store.replace_semantic_vector(record.memory_id, vector=tuple(vector), model=model)
    return len(ids)
