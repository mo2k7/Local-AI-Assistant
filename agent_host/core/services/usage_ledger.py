"""The usage ledger (Session 6, the usage meter): every model call's tokens and cost, by
local day, by model and by chat.

``record`` is a usage observer and ``progress`` a usage progress observer; both run on
whatever thread made the model call, so they only update memory under a lock (never file I/O,
never an await). ``start`` runs one pump on the event loop: it publishes what changed (at most
once per ``publish_seconds``, one event per changed chat) and writes the store off the loop
every ``flush_seconds``. Costs come from the one price table (``core/mission/pricing.py``),
the same one the daily cap and the run board use. Counts only: no prompt, answer or title.

A chat is a conversation session; an agent run's thread is one too. Calls outside any prompt
(a computer-use reasoner, background helpers) count toward days and models under chat "".
"""

from __future__ import annotations

import asyncio
import logging
import threading
from collections import OrderedDict
from collections.abc import Awaitable, Callable
from typing import Any, Final, Literal

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.usage_store import UsageStorePort
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.usage import ModelCallUsage, current_usage_attribution
from agent_host.contracts.types.usage_ledger import UsageDay, UsageLedgerState, UsageTotals
from agent_host.core.mission.pricing import CACHED_PRICES_AS_OF, PRICES_AS_OF, call_cost
from agent_host.core.mission.spend import local_day_of

logger = logging.getLogger(__name__)

KEEP_DAYS: Final = 62             # this month and last, whatever the day
MAX_CHATS_PER_DAY: Final = 500    # more fold into chat "" for that day
MAX_CHATS: Final = 5_000          # lifetime totals kept, least recently used dropped first
MAX_LIVE_REQUESTS: Final = 256    # per-prompt totals for the live meter
MAX_ID_CHARS: Final = 128
OTHER: Final = ""
Period = Literal["today", "month"]
Publish = Callable[[dict[str, Any]], Awaitable[None]]


def _totals(call: ModelCallUsage) -> UsageTotals:
    cost = call_cost(call)
    return UsageTotals(1, call.prompt_tokens or 0, call.candidates_tokens or 0,
                       call.thoughts_tokens or 0, call.cached_tokens or 0, cost.usd,
                       cost.estimated)


def _key(value: str) -> str:
    return value if 0 < len(value) <= MAX_ID_CHARS else OTHER


class UsageLedger:
    def __init__(self, store: UsageStorePort, clock: Clock, *,
                 local_day: Callable[[int], str] = local_day_of, flush_seconds: float = 2.0,
                 publish_seconds: float = 0.25, publish: Publish | None = None) -> None:
        self._store, self._clock, self._local_day = store, clock, local_day
        self._flush_seconds, self._publish_seconds = flush_seconds, publish_seconds
        self._publish = publish
        self._lock = threading.Lock()
        self._days: OrderedDict[str, tuple[dict[str, UsageTotals], dict[str, UsageTotals]]] = (
            OrderedDict())
        self._chats: OrderedDict[str, UsageTotals] = OrderedDict()
        self._speculative: dict[str, UsageTotals] = {}            # day → prepared-while-typing
        self._requests: OrderedDict[str, UsageTotals] = OrderedDict()
        self._inflight: dict[str, tuple[str, UsageTotals]] = {}   # request → (chat, partial)
        self._changed: dict[str, str] = {}                         # chat → newest request
        self._dirty = False
        self._task: asyncio.Task[None] | None = None
        # Session 7 (M1, ADR-0003): the per-call journal is this ledger's second view, fed by
        # the same reports and priced by the same catalog; None keeps the aggregates alone.
        self._journal: Any = None

    def attach_journal(self, journal: Any) -> None:
        self._journal = journal

    # -- lifecycle -----------------------------------------------------------------------

    def load(self) -> None:
        try:
            state = self._store.load()
        except AdapterError:
            logger.warning("usage store unreadable; the usage history restarts empty")
            self._store.quarantine()
            return
        if state is None:
            return
        with self._lock:
            for day in sorted(state.days, key=lambda item: item.day)[-KEEP_DAYS:]:
                self._days[day.day] = (dict(day.by_model), dict(day.by_chat))
                if day.speculative.calls:
                    self._speculative[day.day] = day.speculative
            self._chats = OrderedDict(state.chats)

    async def start(self) -> None:
        await asyncio.to_thread(self.load)
        self._task = asyncio.create_task(self._pump(), name="usage-ledger")

    async def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            await asyncio.gather(self._task, return_exceptions=True)
            self._task = None
        await self.publish_changes()
        await self.flush()

    async def _pump(self) -> None:
        since_flush = 0.0
        while True:
            await asyncio.sleep(self._publish_seconds)
            await self.publish_changes()
            since_flush += self._publish_seconds
            if since_flush >= self._flush_seconds:
                since_flush = 0.0
                await self.flush()

    # -- observers (any thread; memory only) -------------------------------------------------

    def record(self, call: ModelCallUsage) -> None:
        """A finished model call. Never blocks on I/O, never raises."""
        attribution = current_usage_attribution()
        chat = _key(attribution.session_id) if attribution else OTHER
        request = attribution.request_id if attribution else ""
        totals = _totals(call)
        with self._lock:
            by_model, by_chat = self._today_locked()
            by_model[call.model] = by_model.get(call.model, UsageTotals()).plus(totals)
            if chat not in by_chat and len(by_chat) >= MAX_CHATS_PER_DAY:
                chat_today = OTHER
            else:
                chat_today = chat
            by_chat[chat_today] = by_chat.get(chat_today, UsageTotals()).plus(totals)
            self._chats[chat] = self._chats.pop(chat, UsageTotals()).plus(totals)
            if call.speculative:
                today = self._local_day(self._clock.wall_ms())
                self._speculative[today] = self._speculative.get(today, UsageTotals()).plus(totals)
            while len(self._chats) > MAX_CHATS:
                self._chats.popitem(last=False)
            if request:
                self._requests[request] = self._requests.pop(request, UsageTotals()).plus(totals)
                while len(self._requests) > MAX_LIVE_REQUESTS:
                    self._requests.popitem(last=False)
                self._inflight.pop(request, None)
                self._changed[chat] = request
            self._dirty = True
        journal = self._journal
        if journal is not None:
            journal.observe(call)            # memory only, never raises

    def attempt(self, call: ModelCallUsage) -> None:
        """Session 7 (M1): a call that ended without usage (failed or cancelled). The journal
        records it as possibly charged; the totals never show an invented $0 for it."""
        journal = self._journal
        if journal is not None:
            journal.observe_attempt(call)

    def progress(self, call: ModelCallUsage) -> None:
        """A streaming call's counts so far: shown live, never added to a total."""
        attribution = current_usage_attribution()
        if attribution is None or not attribution.request_id:
            return
        chat = _key(attribution.session_id)
        with self._lock:
            self._inflight[attribution.request_id] = (chat, _totals(call))
            self._changed[chat] = attribution.request_id

    # -- reading -------------------------------------------------------------------------

    def _today_locked(self) -> tuple[dict[str, UsageTotals], dict[str, UsageTotals]]:
        today = self._local_day(self._clock.wall_ms())
        bucket = self._days.get(today)
        if bucket is None:
            bucket = self._days[today] = ({}, {})
            while len(self._days) > KEEP_DAYS:
                dropped, _ = self._days.popitem(last=False)
                self._speculative.pop(dropped, None)
        return bucket

    def summary(self, period: Period) -> dict[str, Any]:
        if period not in ("today", "month"):
            raise ValueError("period must be today or month")
        today = self._local_day(self._clock.wall_ms())
        prefix = today if period == "today" else today[:7]
        by_model: dict[str, UsageTotals] = {}
        by_chat: dict[str, UsageTotals] = {}
        days: list[str] = []
        speculative = UsageTotals()
        with self._lock:
            for day, (models, chats) in self._days.items():
                if not day.startswith(prefix):
                    continue
                days.append(day)
                speculative = speculative.plus(self._speculative.get(day, UsageTotals()))
                for name, totals in models.items():
                    by_model[name] = by_model.get(name, UsageTotals()).plus(totals)
                for name, totals in chats.items():
                    by_chat[name] = by_chat.get(name, UsageTotals()).plus(totals)
        total = UsageTotals()
        for totals in by_model.values():
            total = total.plus(totals)

        def ranked(rows: dict[str, UsageTotals], key: str) -> list[dict[str, Any]]:
            ordered = sorted(rows.items(), key=lambda item: (-item[1].cost_usd, item[0]))
            return [{key: name, **totals.to_wire()} for name, totals in ordered[:200]]

        first = today[:8] + "01" if period == "month" else today
        return {"period": period, "from": min(days, default=first), "to": today,
                "total": total.to_wire(), "speculative": speculative.to_wire(),
                "by_model": ranked(by_model, "model"),
                "by_chat": ranked(by_chat, "session_id"), "prices_as_of": PRICES_AS_OF,
                "cached_prices_as_of": CACHED_PRICES_AS_OF}

    def chat(self, session_id: str) -> dict[str, Any]:
        with self._lock:
            total = self._chats.get(_key(session_id), UsageTotals()) if session_id else UsageTotals()
            inflight = [partial for chat, partial in self._inflight.values() if chat == session_id]
        for partial in inflight:
            total = total.plus(partial)
        return {"session_id": session_id, "total": total.to_wire()}

    def request(self, request_id: str) -> UsageTotals | None:
        with self._lock:
            committed = self._requests.get(request_id)
            partial = self._inflight.get(request_id)
        if committed is None and partial is None:
            return None
        return (committed or UsageTotals()).plus(partial[1] if partial else UsageTotals())

    # -- publishing and persistence ----------------------------------------------------------

    def _events_locked(self) -> list[dict[str, Any]]:
        if not self._changed:
            return []
        today = self._local_day(self._clock.wall_ms())
        models, _ = self._days.get(today, ({}, {}))
        today_total = UsageTotals()
        for totals in models.values():
            today_total = today_total.plus(totals)
        inflight_total = UsageTotals()
        for _, partial in self._inflight.values():
            inflight_total = inflight_total.plus(partial)
        events = []
        for chat, request in self._changed.items():
            partials = [p for c, p in self._inflight.values() if c == chat]
            chat_total = self._chats.get(chat, UsageTotals())
            for partial in partials:
                chat_total = chat_total.plus(partial)
            req = self._requests.get(request, UsageTotals())
            if request in self._inflight:
                req = req.plus(self._inflight[request][1])
            events.append({"session_id": chat, "request_id": request, "request": req.to_wire(),
                           "chat": chat_total.to_wire(),
                           "today": today_total.plus(inflight_total).to_wire()})
        self._changed.clear()
        return events

    async def publish_changes(self) -> None:
        with self._lock:
            events = self._events_locked()
        if self._publish is None:
            return
        for event in events:
            try:
                await self._publish(event)
            except Exception as exc:  # a lost hint costs a stale meter, never a model call
                logger.warning("usage publish failed: %s", type(exc).__name__)

    def state(self) -> UsageLedgerState:
        with self._lock:
            return UsageLedgerState(
                days=tuple(UsageDay(day, dict(models), dict(chats),
                                    self._speculative.get(day, UsageTotals()))
                           for day, (models, chats) in self._days.items()),
                chats=dict(self._chats))

    async def flush(self) -> None:
        journal = self._journal
        if journal is not None:              # attempts don't dirty the totals: always flush
            try:
                await journal.flush()
            except Exception:
                logger.warning("usage journal flush failed; retrying on the next flush")
        with self._lock:
            if not self._dirty:
                return
            self._dirty = False
        state = self.state()
        try:
            await asyncio.to_thread(self._store.save, state)
        except AdapterError:
            with self._lock:
                self._dirty = True
            logger.warning("usage store write failed; retrying on the next flush")
