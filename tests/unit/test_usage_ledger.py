"""The usage ledger: exact tokens and cost per day, model and chat (Session 6, usage meter)."""
from __future__ import annotations

import asyncio
import json
import threading

import pytest

from agent_host.adapters.storage.usage_store import JsonUsageStore
from agent_host.contracts.types.usage import (
    ModelCallUsage,
    bind_usage_attribution,
    reset_usage_attribution,
)
from agent_host.core.services import usage_ledger as ledger_module
from agent_host.core.services.usage_ledger import UsageLedger

FLASH = "gemini-3-flash-preview"   # $0.50 in, $3.00 out, $0.05 cached per million
PRO = "gemini-3.1-pro-preview"     # $2.00 in, $12.00 out, $0.20 cached per million


class _Clock:
    def __init__(self) -> None:
        self.day = "2026-10-27"

    def wall_ms(self) -> int:
        return 0

    def monotonic_ms(self) -> int:
        return 0


def _ledger(tmp_path, clock=None, publish=None) -> tuple[UsageLedger, _Clock]:
    clock = clock or _Clock()
    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage" / "usage.json"), clock,
                         local_day=lambda _ms: clock.day, publish=publish)
    return ledger, clock


def _call(ledger: UsageLedger, session: str | None, request: str, model: str, prompt: int,
          out: int, thinking: int = 0, cached: int | None = None) -> None:
    token = bind_usage_attribution(session, request) if session is not None else None
    try:
        ledger.record(ModelCallUsage.from_counters(model, prompt, out, thinking, cached=cached))
    finally:
        if token is not None:
            reset_usage_attribution(token)


def test_today_by_model_and_by_chat_have_exact_tokens_and_cost(tmp_path):
    ledger, _ = _ledger(tmp_path)
    _call(ledger, "chat-a", "r1", FLASH, 100_000, 10_000, cached=60_000)  # 0.02+0.003+0.03
    _call(ledger, "chat-a", "r1", FLASH, 120_000, 2_000, 1_000)           # 0.06+0.009
    _call(ledger, "chat-b", "r2", PRO, 50_000, 5_000, cached=40_000)      # 0.02+0.008+0.06
    summary = ledger.summary("today")
    assert summary["total"] == {"calls": 3, "tokens_in": 270_000, "tokens_out": 17_000,
                                "tokens_thinking": 1_000, "tokens_cached": 100_000,
                                "cost_usd": pytest.approx(0.053 + 0.069 + 0.088),
                                "estimated": False}
    models = {row["model"]: row for row in summary["by_model"]}
    assert models[FLASH]["cost_usd"] == pytest.approx(0.122)
    assert models[PRO]["cost_usd"] == pytest.approx(0.088)
    assert [row["model"] for row in summary["by_model"]] == [FLASH, PRO]  # most expensive first
    chats = {row["session_id"]: row for row in summary["by_chat"]}
    assert chats["chat-a"]["tokens_in"] == 220_000 and chats["chat-a"]["calls"] == 2
    assert chats["chat-b"]["tokens_cached"] == 40_000
    assert ledger.chat("chat-a")["total"]["cost_usd"] == pytest.approx(0.122)
    assert ledger.request("r1").tokens_out == 12_000


def test_month_spans_this_months_days_and_today_only_today(tmp_path):
    ledger, clock = _ledger(tmp_path)
    clock.day = "2026-09-30"
    _call(ledger, "chat-a", "r0", FLASH, 1_000_000, 0)   # last month: $0.50
    clock.day = "2026-10-01"
    _call(ledger, "chat-a", "r1", FLASH, 1_000_000, 0)   # $0.50
    clock.day = "2026-10-27"
    _call(ledger, "chat-b", "r2", FLASH, 0, 1_000_000)   # $3.00
    month = ledger.summary("month")
    assert month["total"]["cost_usd"] == pytest.approx(3.5)
    assert (month["from"], month["to"]) == ("2026-10-01", "2026-10-27")
    assert ledger.summary("today")["total"]["cost_usd"] == pytest.approx(3.0)
    assert ledger.chat("chat-a")["total"]["cost_usd"] == pytest.approx(1.0), "lifetime total"


def test_calls_outside_a_prompt_count_under_no_chat(tmp_path):
    ledger, _ = _ledger(tmp_path)
    _call(ledger, None, "", FLASH, 10_000, 1_000)
    summary = ledger.summary("today")
    assert summary["by_chat"] == [{"session_id": "", **summary["total"]}]
    assert summary["total"]["calls"] == 1


def test_an_unknown_model_is_priced_high_and_marked_estimated(tmp_path):
    ledger, _ = _ledger(tmp_path)
    _call(ledger, "chat-a", "r1", "gemini-9-ultra", 1_000_000, 0)
    total = ledger.summary("today")["total"]
    assert total["cost_usd"] == pytest.approx(4.0) and total["estimated"] is True


def test_the_ledger_survives_a_restart_and_stores_counts_only(tmp_path):
    ledger, clock = _ledger(tmp_path)
    secret_prompt = "my bank PIN is 4321"
    _call(ledger, "chat-a", "req-1", FLASH, 100_000, 10_000, cached=60_000)
    asyncio.run(ledger.flush())
    raw = (tmp_path / "usage" / "usage.json").read_text()
    assert secret_prompt not in raw and "req-1" not in raw, "no prompt text, no request ids"
    body = json.loads(raw)
    assert set(body) == {"version", "days", "chats"}
    restarted, _ = _ledger(tmp_path, clock)
    restarted.load()
    assert restarted.summary("today") == ledger.summary("today")
    assert restarted.chat("chat-a") == ledger.chat("chat-a")


def test_an_unreadable_store_is_set_aside_and_the_ledger_starts_empty(tmp_path):
    path = tmp_path / "usage" / "usage.json"
    path.parent.mkdir(parents=True)
    path.write_text("{not json")
    ledger, _ = _ledger(tmp_path)
    ledger.load()
    assert ledger.summary("today")["total"]["calls"] == 0
    assert path.with_name("usage.json.corrupt").exists()


def test_concurrent_model_calls_from_many_threads_are_counted_exactly(tmp_path):
    ledger, _ = _ledger(tmp_path)

    def worker(index: int) -> None:
        for _ in range(500):
            _call(ledger, f"chat-{index % 4}", f"r-{index}", FLASH, 1_000, 100)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    total = ledger.summary("today")["total"]
    assert (total["calls"], total["tokens_in"], total["tokens_out"]) == (4_000, 4_000_000, 400_000)
    assert total["cost_usd"] == pytest.approx(2.0 + 1.2)


def test_live_progress_shows_on_the_meter_but_never_in_a_total(tmp_path):
    events: list[dict] = []

    async def publish(event: dict) -> None:
        events.append(event)

    ledger, _ = _ledger(tmp_path, publish=publish)
    token = bind_usage_attribution("chat-a", "r1")
    try:
        ledger.progress(ModelCallUsage.from_counters(FLASH, 10_000, 300, 0))
        asyncio.run(ledger.publish_changes())
        assert events[-1]["request"]["tokens_out"] == 300
        assert events[-1]["chat"]["tokens_in"] == 10_000
        assert ledger.summary("today")["total"]["calls"] == 0, "progress is display only"
        ledger.progress(ModelCallUsage.from_counters(FLASH, 10_000, 900, 0))
        ledger.record(ModelCallUsage.from_counters(FLASH, 10_000, 1_200, 0))
    finally:
        reset_usage_attribution(token)
    asyncio.run(ledger.publish_changes())
    assert events[-1]["request"] == {"calls": 1, "tokens_in": 10_000, "tokens_out": 1_200,
                                     "tokens_thinking": 0, "tokens_cached": 0,
                                     "cost_usd": pytest.approx(0.0086), "estimated": False}
    assert events[-1]["today"]["tokens_out"] == 1_200, "the final count replaces the partial"
    asyncio.run(ledger.publish_changes())
    assert len(events) == 2, "nothing new, nothing published"


def test_one_event_per_changed_chat_per_tick(tmp_path):
    events: list[dict] = []

    async def publish(event: dict) -> None:
        events.append(event)

    ledger, _ = _ledger(tmp_path, publish=publish)
    for _ in range(50):
        _call(ledger, "chat-a", "r1", FLASH, 100, 10)
        _call(ledger, "chat-b", "r2", FLASH, 100, 10)
    asyncio.run(ledger.publish_changes())
    assert sorted(e["session_id"] for e in events) == ["chat-a", "chat-b"]
    assert {e["session_id"]: e["request"]["calls"] for e in events} == {"chat-a": 50, "chat-b": 50}


def test_a_day_with_too_many_chats_folds_the_rest_into_no_chat(tmp_path, monkeypatch):
    monkeypatch.setattr(ledger_module, "MAX_CHATS_PER_DAY", 2)
    ledger, _ = _ledger(tmp_path)
    for index in range(4):
        _call(ledger, f"chat-{index}", f"r{index}", FLASH, 1_000, 0)
    chats = {row["session_id"]: row["calls"] for row in ledger.summary("today")["by_chat"]}
    assert chats == {"chat-0": 1, "chat-1": 1, "": 2}
    assert ledger.chat("chat-3")["total"]["calls"] == 1, "lifetime totals keep every chat"
