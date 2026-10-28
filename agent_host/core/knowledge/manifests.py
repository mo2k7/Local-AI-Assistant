"""The L1 manifest log: what each prompt's context held and why, kept in L4 (Session 7).

Each prompt's ``ContextManifest`` (ids, reasons, sizes, digests: never the context text) is
stored as ``CONTEXT_MANIFEST`` evidence in the prompt's scope, with a bounded index by request
id. The run inspector reads it (``context.manifest``). Writes happen off the event loop.
"""

from __future__ import annotations

import asyncio
import json
import logging
import threading
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import DocStorePort, EvidenceArchivePort
from agent_host.contracts.types.memory_arch import ContextManifest, EvidenceKind
from agent_host.contracts.types.record_codec import RecordCodecError, decode, encode

logger = logging.getLogger(__name__)
INDEX_DOC: Final = "context-manifest-index"
MAX_KEPT: Final = 100      # the inspector and receipts read recent prompts (Session 2's soak)


class ManifestLog:
    def __init__(self, archive: EvidenceArchivePort, docs: DocStorePort,
                 *, max_kept: int = MAX_KEPT) -> None:
        self._archive, self._docs, self._max = archive, docs, max_kept
        self._lock = threading.Lock()
        self._tasks: set[asyncio.Future[Any]] = set()

    def record(self, request_id: str, session_id: str, manifest: ContextManifest) -> None:
        """Called on the event loop; the write runs in a worker thread."""
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            self.write(request_id, session_id, manifest)
            return
        future = loop.run_in_executor(None, self.write, request_id, session_id, manifest)
        self._tasks.add(future)
        future.add_done_callback(self._tasks.discard)

    def write(self, request_id: str, session_id: str, manifest: ContextManifest) -> None:
        try:
            data = json.dumps(encode(manifest), sort_keys=True).encode("utf-8")
            ref = self._archive.put(scope=manifest.scope, kind=EvidenceKind.CONTEXT_MANIFEST,
                                    data=data, media_type="application/json")
            with self._lock:
                index = (self._docs.get_doc(INDEX_DOC) or {}).get("entries", [])
                index = [row for row in index if row[0] != request_id]
                index.append([request_id, ref.evidence_id, session_id, manifest.scope])
                dropped, index = index[:-self._max], index[-self._max:]
                self._docs.put_doc(INDEX_DOC, {"entries": index})
                # Manifests are content-addressed: one a kept entry still names stays.
                kept = {row[1] for row in index}
                dropped = [row for row in dropped if row[1] not in kept]
            discard = getattr(self._archive, "discard_derived", None)
            for _, evidence_id, _, _ in dropped:
                if callable(discard):             # a derived record: deleted, no tombstone
                    discard(evidence_id, EvidenceKind.CONTEXT_MANIFEST)
                else:
                    self._archive.forget(evidence_id)
        except Exception as exc:  # the manifest is telemetry: never break a prompt
            logger.warning("context manifest not stored: %s", type(exc).__name__)

    def get(self, request_id: str, *, scopes: tuple[str, ...]) -> ContextManifest | None:
        index = (self._docs.get_doc(INDEX_DOC) or {}).get("entries", [])
        row = next((r for r in reversed(index) if r[0] == request_id), None)
        if row is None:
            return None
        data = self._archive.get(row[1], scopes=scopes)
        if data is None:
            return None
        try:
            return decode(ContextManifest, json.loads(data))
        except (RecordCodecError, ValueError):
            return None

    def get_any_scope(self, request_id: str) -> ContextManifest | None:
        """The owner's own inspector: read the manifest in the scope it was written in."""
        index = (self._docs.get_doc(INDEX_DOC) or {}).get("entries", [])
        row = next((r for r in reversed(index) if r[0] == request_id), None)
        return None if row is None else self.get(request_id, scopes=(row[3],))

    async def drain(self) -> None:
        if self._tasks:
            await asyncio.gather(*list(self._tasks), return_exceptions=True)


def manifest_wire(manifest: ContextManifest) -> dict[str, Any]:
    """The owner-facing view: counts, reasons and coverage (no context text exists here)."""
    reasons: dict[str, int] = {}
    for item in manifest.items:
        reasons[item.reason.value] = reasons.get(item.reason.value, 0) + 1
    return {
        "policy_version": manifest.policy_version,
        "token_estimate": manifest.token_estimate,
        "token_uncertainty": manifest.token_uncertainty,
        "coverage": manifest.coverage,
        "items": len(manifest.items),
        "verbatim_items": sum(1 for item in manifest.items if item.verbatim),
        "by_reason": reasons,
        "omitted": [{"label": o.label, "why": o.why} for o in manifest.omitted][:50],
        "evidence_gaps": list(manifest.evidence_gaps)[:20],
        "cache_prefix_id": manifest.cache_prefix_id,
        "scope": manifest.scope,
    }
