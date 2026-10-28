"""A chat's usage includes its delegated agents (integrator, 2026-10-27; Session 3's lead +
workers). Each helper keeps its own thread's total; the lead chat's ``usage.chat`` reply and its
live ``usage.changed`` event add ``helpers`` and ``helper_count``, and ``chat`` keeps its
meaning, so an app that doesn't know the new fields shows what it showed before. A helper's
call reaches the lead's header live without touching the meter under the lead's reply."""

from __future__ import annotations

import asyncio

import pytest

from agent_host.adapters.storage.usage_store import JsonUsageStore
from agent_host.contracts.types.usage import (
    ModelCallUsage, bind_usage_attribution, reset_usage_attribution,
)
from agent_host.core.services.usage_ledger import UsageLedger

FLASH = "gemini-3-flash-preview"   # $0.50 in, $3.00 out per million
LEAD = "chat-lead"
H1, H2 = "run-" + "1" * 32, "run-" + "2" * 32
H1_SESSION, H2_SESSION = "thread-h1", "thread-h2"


class _Clock:
    def wall_ms(self) -> int:
        return 0

    def monotonic_ms(self) -> int:
        return 0


class _Helpers:
    """Stands in for the run manager: which chat each helper run works for."""

    def __init__(self) -> None:
        self.leads = {H1: LEAD, H2: LEAD}
        self.sessions = {H1: H1_SESSION, H2: H2_SESSION}
        self.asked = 0

    def lead_of(self, run_id: str) -> str | None:
        self.asked += 1
        return self.leads.get(run_id)

    def helpers_of(self, session_id: str) -> list[str]:
        return [self.sessions[r] for r, lead in self.leads.items() if lead == session_id]


def _ledger(tmp_path, helpers: _Helpers | None, events: list | None = None) -> UsageLedger:
    async def publish(event):
        if events is not None:
            events.append(event)

    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage.json"), _Clock(),
                         local_day=lambda _ms: "2026-10-27", publish=publish)
    if helpers is not None:
        ledger.set_helper_sources(lead_of=helpers.lead_of, helpers_of=helpers.helpers_of)
    return ledger


def _call(ledger: UsageLedger, session: str, request: str, prompt: int = 1_000_000,
          out: int = 0) -> None:
    token = bind_usage_attribution(session, request)
    try:
        ledger.record(ModelCallUsage.from_counters(FLASH, prompt, out, 0))
    finally:
        reset_usage_attribution(token)


def test_the_lead_chat_shows_its_helpers_spend_rolled_up(tmp_path):
    helpers = _Helpers()
    ledger = _ledger(tmp_path, helpers)
    _call(ledger, LEAD, "req-lead")                          # $0.50, the chat's own
    _call(ledger, H1_SESSION, H1, out=1_000_000)             # $3.50
    _call(ledger, H2_SESSION, f"{H2}.2")                     # $0.50, a rewound helper
    _call(ledger, H1_SESSION, H1)                            # $0.50
    reply = ledger.chat(LEAD)
    assert reply["total"]["cost_usd"] == pytest.approx(0.50)         # its own, unchanged
    assert reply["helpers"]["cost_usd"] == pytest.approx(4.50)
    assert reply["helpers"]["calls"] == 3 and reply["helper_count"] == 2
    assert helpers.asked == 2                                 # resolved once per helper thread
    assert ledger.chat(H1_SESSION)["total"]["cost_usd"] == pytest.approx(4.00)
    assert "helpers" not in ledger.chat(H1_SESSION)           # a helper has none of its own


def test_a_helpers_call_moves_the_leads_header_live_but_not_its_reply_meter(tmp_path):
    events: list[dict] = []
    ledger = _ledger(tmp_path, _Helpers(), events)
    _call(ledger, LEAD, "req-lead")
    asyncio.run(ledger.publish_changes())
    events.clear()
    _call(ledger, H1_SESSION, H1)
    asyncio.run(ledger.publish_changes())
    lead = next(e for e in events if e["session_id"] == LEAD)
    assert lead["request_id"] == ""                           # the app leaves the reply meter
    assert lead["chat"]["cost_usd"] == pytest.approx(0.50)
    assert lead["helpers"]["cost_usd"] == pytest.approx(0.50) and lead["helper_count"] == 1
    helper = next(e for e in events if e["session_id"] == H1_SESSION)
    assert "helpers" not in helper


def test_a_streaming_helper_shows_in_the_lead_before_it_finishes(tmp_path):
    ledger = _ledger(tmp_path, _Helpers())
    _call(ledger, H1_SESSION, H1)
    token = bind_usage_attribution(H2_SESSION, H2)
    try:
        ledger.progress(ModelCallUsage.from_counters(FLASH, 1_000_000, 0, 0))
    finally:
        reset_usage_attribution(token)
    reply = ledger.chat(LEAD)
    assert reply["helpers"]["cost_usd"] == pytest.approx(1.00) and reply["helper_count"] == 2


def test_after_a_restart_the_leads_helpers_are_found_again(tmp_path):
    first = _ledger(tmp_path, _Helpers())
    _call(first, H1_SESSION, H1)
    _call(first, H2_SESSION, H2)
    asyncio.run(first.flush())
    again = _ledger(tmp_path, _Helpers())
    again.load()                                              # helper totals come back stored
    reply = again.chat(LEAD)
    assert reply["helpers"]["cost_usd"] == pytest.approx(1.00) and reply["helper_count"] == 2


def test_a_chat_without_helpers_or_without_sources_is_exactly_as_before(tmp_path):
    plain = _ledger(tmp_path, None)
    _call(plain, LEAD, "req-lead")
    assert set(plain.chat(LEAD)) == {"session_id", "total"}
    wired = _ledger(tmp_path / "w", _Helpers())
    _call(wired, "chat-solo", "req-solo")
    assert set(wired.chat("chat-solo")) == {"session_id", "total"}


def test_a_failing_source_never_breaks_counting(tmp_path):
    def boom(_value):
        raise RuntimeError("runs unavailable")

    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage.json"), _Clock(),
                         local_day=lambda _ms: "2026-10-27")
    ledger.set_helper_sources(lead_of=boom, helpers_of=boom)
    _call(ledger, H1_SESSION, H1)
    assert ledger.chat(H1_SESSION)["total"]["calls"] == 1
    assert set(ledger.chat(LEAD)) == {"session_id", "total"}


def test_the_run_manager_names_each_helpers_lead(tmp_path):
    """The real lookups: a chat-led helper's lead is its chat, a run-led helper's is its lead
    run's thread, and an ordinary run has none."""
    from agent_host.core.runs.run_manager import RunManager

    manager = RunManager.__new__(RunManager)

    class _Run:
        def __init__(self, spec, session):
            self.spec, self.session_id = spec, session

    class _Spec:
        def __init__(self, lead_session=None, parent=None):
            self.lead_session, self.parent = lead_session, parent

    lead_run = "run-" + "a" * 32
    manager._runs = {H1: _Run(_Spec(lead_session=LEAD), H1_SESSION),
                     lead_run: _Run(_Spec(), "thread-lead-run"),
                     H2: _Run(_Spec(parent=lead_run), H2_SESSION)}
    assert manager.lead_session_of(H1) == LEAD
    assert manager.lead_session_of(H2) == "thread-lead-run"
    assert manager.lead_session_of(lead_run) is None
    assert manager.lead_session_of("run-" + "f" * 32) is None
    assert manager.helper_sessions_of(LEAD) == (H1_SESSION,)
    assert manager.helper_sessions_of("thread-lead-run") == (H2_SESSION,)
