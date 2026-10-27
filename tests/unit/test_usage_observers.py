"""Session 3: process-wide usage observers see every model call."""

import asyncio

import pytest

from agent_host.contracts.types.usage import (
    ModelCallUsage, add_usage_observer, bind_usage_sink, remove_usage_observer,
    report_model_usage, reset_usage_sink,
)

CALL = ModelCallUsage("gemini-2.5-flash", 10, 5, 0)


class _Sink:
    def __init__(self) -> None:
        self.calls: list[ModelCallUsage] = []

    def record(self, call: ModelCallUsage) -> None:
        self.calls.append(call)


@pytest.fixture
def seen():
    calls: list[ModelCallUsage] = []
    observer = calls.append
    add_usage_observer(observer)
    yield calls
    remove_usage_observer(observer)


def test_observer_sees_calls_without_a_bound_sink(seen):
    report_model_usage(CALL)
    assert seen == [CALL]


def test_raising_observer_does_not_break_sink_or_others(seen):
    def broken(call: ModelCallUsage) -> None:
        raise RuntimeError("boom")

    sink = _Sink()
    add_usage_observer(broken)
    token = bind_usage_sink(sink)
    try:
        report_model_usage(CALL)
    finally:
        reset_usage_sink(token)
        remove_usage_observer(broken)
    assert sink.calls == [CALL] and seen == [CALL]


def test_remove_observer_stops_delivery():
    calls: list[ModelCallUsage] = []
    add_usage_observer(calls.append)
    remove_usage_observer(calls.append)
    report_model_usage(CALL)
    assert calls == []


def test_adding_the_same_observer_twice_delivers_once(seen):
    add_usage_observer(seen.append)
    report_model_usage(CALL)
    assert seen == [CALL]


@pytest.mark.asyncio
async def test_observer_called_from_worker_thread(seen):
    await asyncio.to_thread(report_model_usage, CALL)
    assert seen == [CALL]
