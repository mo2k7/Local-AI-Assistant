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

STRICT = os.environ.get("AI_AGENT_PERF_GATE") == "1"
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
