"""Parallel tool calls: parsing every call, the safe set, and the orchestrator batch path."""

from __future__ import annotations

import asyncio
import json
import threading
import time
from typing import Any

import pytest

from agent_host.contracts.types.agent_environment import ClaimKind, ToolKind
from agent_host.contracts.types.errors import ValidationFailedError
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.core.parallel_tools import (
    UNANSWERED_ERROR,
    all_tool_calls,
    is_parallel_batch,
    parallel_invocation,
    unanswered_payloads,
)
from agent_host.core.tool_scheduler import ToolScheduler
from agent_host.tool_parser import ToolCallParser

WEB = {"name": "browse_web", "args": {"action": "fetch", "url": "https://example.com/a"}}


def test_parse_all_reads_every_call_in_order() -> None:
    parser = ToolCallParser()
    response = {"function_call": WEB, "function_calls": [
        WEB, {"name": "browse_web", "args": {"action": "search", "query": "x"}}]}
    calls = parser.parse_all(response)
    assert [c.arguments.get("action") for c in calls] == ["fetch", "search"]


def test_parse_all_falls_back_to_the_single_call() -> None:
    parser = ToolCallParser()
    assert [c.name for c in parser.parse_all({"function_call": WEB})] == ["browse_web"]
    assert parser.parse_all({"text": "hi"}) == []


def test_all_tool_calls_guards_against_mismatch() -> None:
    parser = ToolCallParser()
    first = parser.parse_response({"function_call": {"name": "files", "args": {}}})
    response = {"function_call": {"name": "files", "args": {}}, "function_calls": [WEB, WEB]}
    assert all_tool_calls(parser, response, first) == [first]
    assert all_tool_calls(object(), response, first) == [first]


def test_only_all_web_batches_run_in_parallel() -> None:
    parser = ToolCallParser()
    web = parser.parse_response({"function_call": WEB})
    shell = parser.parse_response({"function_call": {"name": "shell", "args": {}}})
    assert is_parallel_batch([web, web])
    assert not is_parallel_batch([web])
    assert not is_parallel_batch([web, shell])


def test_invocation_claims_the_host_and_dedupes_identical_calls() -> None:
    call = ToolCallParser().parse_response({"function_call": WEB})
    inv = parallel_invocation(call, 3)
    assert inv.call_id == "browse_web#3" and inv.kind is ToolKind.WEB
    assert [(c.kind, c.key) for c in inv.claims] == [(ClaimKind.HOST, "example.com")]
    assert inv.dedupe_key == parallel_invocation(call, 4).dedupe_key != ""


def test_unanswered_payloads() -> None:
    call = ToolCallParser().parse_response({"function_call": {"name": "shell", "args": {}}})
    assert unanswered_payloads([call]) == [
        ("shell", {"ok": False, "output": {"error": UNANSWERED_ERROR}})]


class _Bridge:
    def __init__(self) -> None:
        self.cards: list[str] = []

    async def send_request_message(self, *, payload: bytes, **_kw: Any) -> None:
        self.cards.append(payload.decode())

    def bind_request_sender(self, **kwargs: Any) -> Any:
        async def send(payload: bytes) -> None:
            await self.send_request_message(payload=payload, **kwargs)
        return send


class _Validator:
    def validate_tool_call(self, name: str, args: dict[str, Any]) -> None:
        if args.get("url") == "bad":
            raise ValidationFailedError("url is invalid")


def _orchestrator(execute: Any) -> tuple[PromptOrchestrator, _Bridge]:
    orch = object.__new__(PromptOrchestrator)
    bridge = _Bridge()

    async def run_blocking(*, func: Any, args: tuple[Any, ...], **_kw: Any) -> Any:
        return await asyncio.to_thread(func, *args)

    class _Executor:
        def execute(self, name: str, args: dict[str, Any]) -> dict[str, Any]:
            return execute(name, args)

    orch._ipc_bridge = bridge
    orch._validator = _Validator()
    orch._run_blocking = run_blocking
    orch._tool_executor = _Executor()
    orch._tool_timeout_seconds = 30.0
    orch._tool_scheduler = ToolScheduler()
    return orch, bridge


def test_batch_runs_concurrently_and_answers_every_call_in_order() -> None:
    lock, active, peak = threading.Lock(), [0], [0]

    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        with lock:
            active[0] += 1
            peak[0] = max(peak[0], active[0])
        time.sleep(0.1)
        with lock:
            active[0] -= 1
        return {"tool": name, "ok": True, "output": {"url": args["url"]}}

    orch, bridge = _orchestrator(execute)
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {
        "name": "browse_web", "args": {"action": "fetch", "url": f"https://h{i}.example/"}}})
        for i in range(4)]
    started = time.monotonic()
    parts, content = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=True))
    assert time.monotonic() - started < 0.35  # 4 x 0.1 s ran together, not one after another
    assert peak[0] == 4
    assert [p.function_response.response["output"]["url"] for p in parts] == [
        f"https://h{i}.example/" for i in range(4)]
    assert sum('"executing"' in c for c in bridge.cards) == 4
    assert content


def test_batch_model_turn_matches_the_responses() -> None:
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
        "action": "fetch", "url": f"https://h{i}.example/"}}}) for i in range(3)]
    rebuilt = PromptOrchestrator._model_content_for_tool_calls({"model_content": None}, calls)
    assert [p.function_call.name for p in rebuilt.parts] == ["browse_web"] * 3
    original = rebuilt.model_copy()
    assert PromptOrchestrator._model_content_for_tool_calls(
        {"model_content": original}, calls) is original


@pytest.mark.parametrize("authority", ["active", "cancelled", "unregistered", "cancel_during"])
def test_parallel_cards_use_real_parent_request_authority(authority: str) -> None:
    from agent_host.core.services.ipc_bridge import IPCBridge

    async def scenario() -> None:
        cards: list[dict[str, Any]] = []
        cancelled = {"r1"} if authority == "cancelled" else set()
        active = {} if authority == "unregistered" else {"r1": asyncio.current_task()}

        class Client:
            address = "parallel-test"
            async def send(self, payload: bytes) -> None:
                cards.append(json.loads(payload))

        orch, _ = _orchestrator(lambda name, args: {
            "tool": name, "ok": True, "output": {"url": args["url"]}})
        bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=cancelled)
        orch._ipc_bridge = bridge
        arrived = 0
        ready = asyncio.Event()

        async def execute_after_admission(*, func: Any, args: tuple[Any, ...], **_kw: Any) -> Any:
            nonlocal arrived
            arrived += 1
            if arrived == 2:
                if authority == "cancel_during":
                    cancelled.add("r1")
                ready.set()
            await ready.wait()
            return func(*args)

        orch._run_blocking = execute_after_admission
        parser = ToolCallParser()
        calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
            "action": "fetch", "url": f"https://h{i}.example/"}}}) for i in range(2)]
        try:
            parts, _ = await orch._run_parallel_batch(
                calls, client=Client(), request_id="r1", method="prompt", show_tool_call_card=True)
            assert len(parts) == 2
            statuses = [card["tool"]["status"] for card in cards]
            assert statuses.count("executing") == (2 if authority in {"active", "cancel_during"} else 0)
            assert statuses.count("success") == (2 if authority == "active" else 0)
        finally:
            await bridge.release_request_state("r1")
            bridge._storage_workers.close()

    asyncio.run(scenario())


def test_batch_isolates_validation_failures_and_crashes() -> None:
    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        if args["url"] == "https://boom.example/":
            raise RuntimeError("network exploded")
        return {"tool": name, "ok": True, "output": {"ok": 1}}

    orch, _bridge = _orchestrator(execute)
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
        "action": "fetch", "url": url}}}) for url in ("bad", "https://boom.example/",
                                                       "https://fine.example/")]
    parts, _content = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=False))
    responses = [p.function_response.response for p in parts]
    assert responses[0]["ok"] is False and "validation failed" in responses[0]["output"]["error"]
    assert responses[1]["ok"] is False and "network exploded" in responses[1]["output"]["error"]
    assert responses[2]["ok"] is True
