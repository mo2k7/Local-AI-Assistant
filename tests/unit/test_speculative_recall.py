"""Speculative recall (Session 6): while the owner types, the draft's query embedding is
computed so memory recall is ready at Send. The real MemoryManager, EmbeddingService and usage
ledger; only the embedding HTTP call is a stand-in with network latency."""
from __future__ import annotations

import asyncio
import base64
import threading
import time
from types import SimpleNamespace

import pytest

from agent_host.contracts.types.usage import add_usage_observer, remove_usage_observer
from agent_host.core.services.speculative_recall import TTL_S, SpeculativeRecall
from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode

LATENCY = 0.3


class _EmbedHTTP:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str]] = []
        self.gate = threading.Event()
        self.gate.set()
        self.lock = threading.Lock()

    def embed_content(self, *, model, contents, config):
        with self.lock:
            self.calls.extend((config["task_type"], text) for text in contents)
        self.gate.wait(5)
        time.sleep(LATENCY)
        def vector(text: str) -> list[float]:
            seed = sum(ord(c) for c in text) % 97 + 1
            return [((seed * (i + 3)) % 11) / 10.0 + 0.05 for i in range(768)]
        return SimpleNamespace(embeddings=[SimpleNamespace(values=vector(t)) for t in contents])

    def queries(self, text: str | None = None) -> int:
        with self.lock:
            return sum(1 for task, t in self.calls if task == "RETRIEVAL_QUERY" and (text is None or t == text))


@pytest.fixture
def setup(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"s" * 32).decode())
    http = _EmbedHTTP()
    manager = MemoryManager(tmp_path / "memory")
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=http)))
    recall = SpeculativeRecall(lambda: manager._embedding_service)
    manager.set_speculative_recall(recall)
    session = manager.create_session().session_id
    manager.store.append_message(session, role="user", content="Plan the Lisbon trip",
                                 meta={"request_id": "r1"})
    manager.store.append_message(session, role="assistant", content="Booked flights for May",
                                 meta={"request_id": "r1"})
    manager.prepare_prompt_context(session_id=session, prompt="warm up", memory_mode=MemoryMode.ON)
    return manager, recall, http, session


async def _settle(recall: SpeculativeRecall) -> None:
    for _ in range(400):
        with recall._lock:
            if recall._in_flight is None:
                return
        await asyncio.sleep(0.01)
    raise AssertionError("the draft never finished preparing")


def _send(manager: MemoryManager, session: str, text: str) -> float:
    started = time.perf_counter()
    manager.prepare_prompt_context(session_id=session, prompt=text, memory_mode=MemoryMode.ON)
    return time.perf_counter() - started


@pytest.mark.anyio
async def test_recall_is_ready_at_send_with_no_embedding_round_trip(setup):
    manager, recall, http, session = setup
    draft = "When do we fly to Lisbon?"
    cold = _send(manager, session, "And which hotel did we book?")  # not prepared
    assert await recall.prepare(draft, session) is True
    await _settle(recall)
    before = http.queries(draft)
    warm = await asyncio.to_thread(_send, manager, session, draft)
    print(f"SPECULATIVE recall at Send: unprepared {cold * 1000:.0f} ms, prepared {warm * 1000:.0f} ms "
          f"(embedding latency {LATENCY * 1000:.0f} ms)")
    assert http.queries(draft) == before == 1, "Send embedded the draft again"
    assert warm < LATENCY / 2
    assert cold >= LATENCY
    assert not recall.holds_draft, "the draft is not kept after Send"


@pytest.mark.anyio
async def test_a_changed_draft_recomputes_at_send(setup):
    manager, recall, http, session = setup
    await recall.prepare("When do we fly to Lisbon?", session)
    await _settle(recall)
    sent = "When do we fly to Lisbon, and from where?"
    await asyncio.to_thread(_send, manager, session, sent)
    assert http.queries(sent) == 1


@pytest.mark.anyio
async def test_one_embedding_in_flight_and_the_newest_draft_wins(setup):
    _manager, recall, http, session = setup
    baseline = http.queries()
    http.gate.clear()
    await recall.prepare("When do we fly", session)
    await recall.prepare("When do we fly to", session)
    await recall.prepare("When do we fly to Lisbon?", session)
    await asyncio.sleep(0.05)
    assert http.queries() == baseline + 1, "only one embedding in flight"
    http.gate.set()
    await _settle(recall)
    assert [t for task, t in http.calls if task == "RETRIEVAL_QUERY"][-2:] == [
        "When do we fly", "When do we fly to Lisbon?"], "the stale middle draft was never sent"
    assert recall.take("When do we fly to Lisbon?") is not None
    assert recall.take("When do we fly") is None, "only the newest draft is kept"


@pytest.mark.anyio
async def test_send_waits_for_the_same_draft_still_computing_instead_of_asking_twice(
        setup, monkeypatch):
    """Deterministic (it failed on a wall-clock bound under load, Session 2's landing): the
    draft's embedding is held in flight by a gate until Send has started; however late Send's
    thread runs, exactly one query embedding is ever sent for the draft."""
    from agent_host.memory import manager as manager_module

    manager, recall, http, session = setup
    monkeypatch.setattr(manager_module, "QUERY_EMBEDDING_BUDGET_S", 30.0)   # never a factor
    draft = "When do we fly to Lisbon?"
    http.gate.clear()
    await recall.prepare(draft, session)
    for _ in range(500):                                  # wait on the condition, not a clock
        if http.queries(draft) == 1:
            break
        await asyncio.sleep(0.01)
    assert http.queries(draft) == 1, "the draft's embedding is in flight"
    send = asyncio.create_task(asyncio.to_thread(_send, manager, session, draft))
    await asyncio.sleep(0.05)                             # Send starts while the draft computes
    http.gate.set()
    await send
    assert http.queries(draft) == 1, "Send asked for the draft's embedding a second time"


@pytest.mark.anyio
async def test_a_prepared_draft_is_used_once_and_expires(setup):
    _manager, _recall, http, session = setup
    now = [0.0]
    recall = SpeculativeRecall(lambda: _manager._embedding_service, clock=lambda: now[0])
    await recall.prepare("Book a table for two", session)
    await _settle(recall)
    assert recall.take("Book a table for two") is not None
    assert recall.take("Book a table for two") is None, "used once"
    await recall.prepare("Book a table for three", session)
    await _settle(recall)
    now[0] += TTL_S + 1
    assert recall.take("Book a table for three") is None, "expired"
    assert not recall.holds_draft


@pytest.mark.anyio
async def test_short_drafts_send_nothing(setup):
    _manager, recall, http, session = setup
    before = http.queries()
    assert await recall.prepare("   hi   ", session) is False
    await asyncio.sleep(0.05)
    assert http.queries() == before


@pytest.mark.anyio
async def test_a_speculative_embedding_is_counted_in_the_ledger_as_speculative(setup, tmp_path):
    from agent_host.adapters.storage.usage_store import JsonUsageStore
    from agent_host.core.services.usage_ledger import UsageLedger

    _manager, recall, _http, session = setup
    clock = SimpleNamespace(wall_ms=lambda: 0, monotonic_ms=lambda: 0)
    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage.json"), clock, local_day=lambda _ms: "2026-10-27")
    add_usage_observer(ledger.record)
    try:
        draft = ("Summarise the Lisbon plan for Sam: flights, the hotel near Alfama, the day trip "
                 "to Sintra and the dinner reservations. ") * 4  # 400 characters → 100 tokens
        await recall.prepare(draft, session)
        await _settle(recall)
    finally:
        remove_usage_observer(ledger.record)
    summary = ledger.summary("today")
    assert summary["speculative"]["calls"] == 1
    tokens = len(draft.strip()) // 4  # the draft as sent: trimmed
    assert summary["speculative"]["tokens_in"] == tokens
    assert summary["speculative"]["cost_usd"] == pytest.approx(round(tokens * 0.20e-6, 6))
    assert summary["speculative"]["estimated"] is True
    assert summary["by_model"][0]["model"] == "gemini-embedding-001"
    assert summary["by_chat"][0]["session_id"] == session
