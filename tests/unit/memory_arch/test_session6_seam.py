"""Session 6 seam (integrator's landing checklist): a memory recalled with the draft prepared while
the owner typed reaches Session 7's structured prompt once, in its own section, the owner's words
stay whole, and Send makes no second embedding call. The real MemoryManager, composer,
EmbeddingService and SpeculativeRecall; only the embedding HTTP call is a stand-in."""

from __future__ import annotations

import asyncio
import base64
import threading
from types import SimpleNamespace

import pytest

from agent_host.core.services.speculative_recall import SpeculativeRecall
from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode

PREFERENCE = "I prefer metric units for every trip plan"
DRAFT = "Plan the Lisbon trip in metric units — and NOT the coastal route!"


class _EmbedHTTP:
    """Every text gets the same vector, so ranking can't hide the memory; calls are counted."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, str]] = []
        self.lock = threading.Lock()

    def embed_content(self, *, model, contents, config):
        with self.lock:
            self.calls.extend((config["task_type"], text) for text in contents)
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.5] * 768) for _ in contents])

    def queries(self, text: str) -> int:
        with self.lock:
            return sum(1 for task, t in self.calls if task == "RETRIEVAL_QUERY" and t == text)


async def _settle(recall: SpeculativeRecall) -> None:
    for _ in range(400):
        with recall._lock:
            if recall._in_flight is None:
                return
        await asyncio.sleep(0.01)
    raise AssertionError("the draft never finished preparing")


def _block(text: str, name: str) -> str:
    return text.split(f"[{name}]", 1)[1].split(f"[/{name}]", 1)[0]


@pytest.mark.anyio
async def test_prepared_recall_reaches_the_structured_prompt_once_with_no_second_embedding(
        tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"z" * 32).decode())
    http = _EmbedHTTP()
    manager = MemoryManager(tmp_path / "memory")
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=http)))
    recall = SpeculativeRecall(lambda: manager._embedding_service)
    manager.set_speculative_recall(recall)
    assert manager._composer is not None and manager._composer.structured   # Session 7 layout

    earlier = manager.create_session(title="Trips").session_id
    manager.record_interaction(session_id=earlier, memory_mode=MemoryMode.ON,
                               user_prompt=PREFERENCE + ".", assistant_response="Noted.",
                               model_name="m")
    chat = manager.create_session(title="Lisbon").session_id
    assert await recall.prepare(DRAFT, chat) is True
    await _settle(recall)
    assert http.queries(DRAFT) == 1                           # embedded once, while typing

    prepared = await asyncio.to_thread(manager.prepare_prompt_context, session_id=chat,
                                       prompt=DRAFT, memory_mode=MemoryMode.ON)
    assert http.queries(DRAFT) == 1, "Send embedded the draft again"
    text = prepared.augmented_prompt
    assert text.count("[CROSS_SESSION_MEMORY]") == 1
    recalled = _block(text, "CROSS_SESSION_MEMORY")
    assert "prefer metric units" in recalled
    # Recalled text lives only in its own section: never in the request or anywhere else.
    # (The legacy extractor stores the preference and a conversation memory quoting it; both
    # are recalled there. Collapsing subsumed records is M3 retrieval work.)
    outside = text.replace(f"[CROSS_SESSION_MEMORY]{recalled}[/CROSS_SESSION_MEMORY]", "")
    assert "prefer metric units" not in outside
    assert _block(text, "CURRENT_USER_REQUEST").strip("\n") == DRAFT   # byte for byte
    assert text.index("[CROSS_SESSION_MEMORY]") < text.index("[CURRENT_USER_REQUEST]")
    assert not recall.holds_draft                             # not kept after Send
