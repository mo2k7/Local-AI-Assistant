"""Time to first token through the real backend: our own overhead, with the model faked.

Session 6, goal 5. The real IPC server, composition, handlers, orchestrator, memory store
and audit run as in the app; only the provider is a stand-in that answers at once. Two stages
are timed for a run of prompts in one chat:

- Send → model request: the prompt frame leaves the client until the provider is called.
- Backend first token → client: the provider's first delta until its frame is read.

The strict budgets (p95 under 100 ms and 50 ms) need the machine to themselves, so they are
enforced with ``AI_AGENT_PERF_GATE=1`` (run alone); in the full suite the same measurement
only guards against a blocking call sneaking onto the path (p95 under 1.5 s).
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import threading
import time
from pathlib import Path

import pytest

from tests.unit.test_ipc_regression_flows import (
    _create_session_via_socket,
    _running_server,
    _send_request,
)

STRICT = os.environ.get("PERF_GATE") == "1"
PROMPTS = 25


def _percentile(samples: list[float], fraction: float) -> float:
    ordered = sorted(samples)
    return ordered[min(len(ordered) - 1, int(len(ordered) * fraction))]


@pytest.mark.anyio
async def test_send_to_model_request_and_first_token_overhead(monkeypatch, tmp_path: Path) -> None:
    model_called: dict[str, float] = {}
    first_delta: dict[str, float] = {}
    lock = threading.Lock()

    class _InstantModel:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            found = re.findall(r"ttft-\d{3}", str(kwargs.get("prompt", "")))
            if "prompt" not in kwargs or not found:
                return {"text": "Done."}  # a continuation: only the first call is timed
            marker = found[-1]  # the newest prompt (memory may quote earlier ones)
            with lock:
                model_called[marker] = time.perf_counter()
            callback = kwargs.get("stream_callback")
            with lock:
                first_delta[marker] = time.perf_counter()
            if callable(callback):
                callback("answer", f"Answer {marker}.")
            return {"text": f"Answer {marker}."}

    send_to_model: list[float] = []
    token_to_client: list[float] = []
    async with _running_server(monkeypatch, tmp_path, _InstantModel) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        for index in range(PROMPTS):
            marker = f"ttft-{index:03d}"
            request_id = f"req-{marker}"
            sent = time.perf_counter()
            await _send_request(writer, {
                "jsonrpc": "2.0", "id": request_id, "method": "prompt",
                "params": {"prompt": f"Say hello {marker}", "model": "gemini-3-flash-preview",
                           "session_id": session_id},
            })
            first_frame: float | None = None
            async with asyncio.timeout(10):
                while True:
                    line = await reader.readline()
                    assert line, "backend closed the connection"
                    message = json.loads(line.decode("utf-8"))
                    if message.get("id") != request_id:
                        continue
                    if message.get("type") == "stream" and first_frame is None:
                        first_frame = time.perf_counter()
                    if message.get("type") in ("result", "error"):
                        assert message.get("type") == "result", message
                        break
            assert first_frame is not None, "the first token never reached the client"
            send_to_model.append((model_called[marker] - sent) * 1000)
            token_to_client.append((first_frame - first_delta[marker]) * 1000)
            await asyncio.sleep(0.25)  # the owner reads the answer and types the next one

    # The first prompt warms caches (catalogs, schema validators); budgets are for a warm app.
    warm_send, warm_token = send_to_model[1:], token_to_client[1:]
    report = (f"TTFT send→model p50={_percentile(warm_send, .5):.1f}ms "
              f"p95={_percentile(warm_send, .95):.1f}ms | first token→client "
              f"p50={_percentile(warm_token, .5):.1f}ms p95={_percentile(warm_token, .95):.1f}ms "
              f"(n={len(warm_send)}, cold first prompt {send_to_model[0]:.1f}ms)")
    print(report)
    send_budget, token_budget = (100.0, 50.0) if STRICT else (1500.0, 1500.0)
    assert _percentile(warm_send, .95) < send_budget, report
    assert _percentile(warm_token, .95) < token_budget, report


@pytest.mark.anyio
async def test_the_static_request_prefix_is_identical_across_prompts(monkeypatch, tmp_path: Path) -> None:
    """Provider-side prefix caching (Gemini's implicit cache) reuses a prefix only when it is
    byte-identical: the system instruction and tool declarations must not change between a
    chat's prompts (dynamic context belongs after them, in the conversation)."""
    seen: list[tuple[str, str]] = []

    class _RecordingModel:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            if "prompt" in kwargs:
                tools = json.dumps(kwargs.get("tools"), sort_keys=True, default=str)
                seen.append((str(kwargs.get("system_instruction")), tools))
            return {"text": "Noted."}

    async with _running_server(monkeypatch, tmp_path, _RecordingModel) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        for index, text in enumerate(("Plan my week", "Now add the gym on Tuesday",
                                      "And email Sam the plan")):
            request_id = f"req-prefix-{index}"
            await _send_request(writer, {"jsonrpc": "2.0", "id": request_id, "method": "prompt",
                                         "params": {"prompt": text, "session_id": session_id,
                                                    "model": "gemini-3-flash-preview"}})
            async with asyncio.timeout(10):
                while True:
                    message = json.loads((await reader.readline()).decode("utf-8"))
                    if message.get("id") == request_id and message.get("type") in ("result", "error"):
                        break
            await asyncio.sleep(0.25)
    assert len(seen) == 3
    instructions, tools = {s for s, _ in seen}, {t for _, t in seen}
    assert len(tools) == 1, "tool declarations changed between prompts"
    assert len(instructions) == 1, "the system instruction changed between prompts"


@pytest.mark.anyio
@pytest.mark.skipif(os.environ.get("PERF_PROFILE") != "1", reason="diagnostic")
async def test_profile_each_step_before_the_model_call(monkeypatch, tmp_path: Path) -> None:
    """Diagnostic (not a gate): what each step between a prompt and the model call costs."""
    import functools

    from agent_host.core.reliability import RequestLifecycleTracker
    from agent_host.memory.manager import MemoryManager

    stages: dict[str, list[float]] = {}

    def timed(label: str, fn):
        @functools.wraps(fn)
        def wrapper(*args, **kwargs):
            started = time.perf_counter()
            try:
                return fn(*args, **kwargs)
            finally:
                stages.setdefault(label, []).append((time.perf_counter() - started) * 1000)
        return wrapper

    for name in ("record_progress", "prepare_prompt_context", "get_session", "begin_request",
                 "record_interaction"):
        monkeypatch.setattr(MemoryManager, name, timed(name, getattr(MemoryManager, name)))
    for name in ("start", "transition", "finish"):
        monkeypatch.setattr(RequestLifecycleTracker, name,
                            timed("lifecycle." + name, getattr(RequestLifecycleTracker, name)))
    called: list[float] = []

    class _Model:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            if "prompt" in kwargs:
                called.append(time.perf_counter())
            return {"text": "ok"}

    totals: list[float] = []
    async with _running_server(monkeypatch, tmp_path, _Model) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        for index in range(20):
            request_id = f"req-stage-{index}"
            started = time.perf_counter()
            await _send_request(writer, {"jsonrpc": "2.0", "id": request_id, "method": "prompt",
                                         "params": {"prompt": f"hello {index}", "session_id": session_id,
                                                    "model": "gemini-3-flash-preview"}})
            while True:
                message = json.loads((await reader.readline()).decode("utf-8"))
                if message.get("id") == request_id and message.get("type") in ("result", "error"):
                    break
            totals.append((called[-1] - started) * 1000)
            await asyncio.sleep(0.25)
    print(f"STAGE send->model p50={_percentile(totals, .5):.2f}ms p95={_percentile(totals, .95):.2f}ms")
    for label, values in sorted(stages.items()):
        print(f"STAGE {label:24s} n={len(values):3d} p50={_percentile(values, .5):.2f}ms "
              f"max={max(values):.2f}ms")
