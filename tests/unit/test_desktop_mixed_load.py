"""Deterministic loopback overload/recovery evidence, not a long-duration soak.

Run with ``pytest -s tests/unit/test_desktop_mixed_load.py --no-cov``. All disk
state is temporary; model/tool work is a gated local stand-in, no provider call.
"""
from __future__ import annotations

import asyncio
import json
import statistics
import threading
import time
from unittest.mock import AsyncMock

import pytest
from websockets.asyncio.client import connect
from websockets.protocol import State

from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.core.services.runtime_services import MODEL_LANE_CAPACITY, RuntimeServices
from agent_host.ipc.protocol import ResultMessage
from agent_host.ipc.server import ClientConnection, IPCServer


def percentile(samples: list[float], fraction: float) -> float:
    return sorted(samples)[min(len(samples) - 1, int(len(samples) * fraction))]


@pytest.mark.asyncio
@pytest.mark.parametrize("cycle", range(3))
async def test_mixed_overload_controls_and_recovery(tmp_path, cycle):
    runtime = RuntimeServices(ipc_bridge=None, memory_manager=None, db_timeout_seconds=2,
        active_prompt_tasks={}, cancelled_prompt_requests=set(), client_prompt_index={},
        device_registry={}, pending_tool_confirmations={}, pending_screen_captures={})
    server = IPCServer(port=0)
    bridge = IPCBridge(server=server, active_tasks={}, cancelled_requests=set())
    release = threading.Event()
    started: dict[str, int] = {'model': 0, 'tool': 0, 'db': 0}
    history_entered = asyncio.Event()
    history_count = 0
    history_done = 0
    lag = []
    stop_ticker = asyncio.Event()
    latencies = []

    def blocking(lane):
        started[lane] += 1
        release.wait(5)

    async def run(lane, func, args=()):
        return await runtime.run_blocking_with_timeout(label=f'{lane}.load',
            timeout_seconds=4, func=func, args=args, request_id='load', method='test')

    async def history(request, client):
        nonlocal history_count, history_done
        history_count += 1
        if history_count == server.MAX_ORDINARY_HANDLERS:
            history_entered.set()
        def read():
            return (tmp_path / 'history.json').read_text()
        text = await run('db', read)
        await client.send(ResultMessage.create(request.id, text).to_bytes())
        history_done += 1

    async def control(request, client):
        await client.send(ResultMessage.create(request.id, 'control received').to_bytes())

    async def tick():
        interval = .005
        while not stop_ticker.is_set():
            before = time.perf_counter()
            await asyncio.sleep(interval)
            lag.append(max(0, time.perf_counter() - before - interval) * 1000)

    class SlowSocket:
        state = State.OPEN
        def __init__(self):
            self.close = AsyncMock()
        async def send(self, data):
            await asyncio.Event().wait()

    slow = ClientConnection(SlowSocket(), 'synthetic-slow-peer', 0, authenticated=True)
    slow.MAX_OUTBOUND_MESSAGES = 8
    (tmp_path / 'history.json').write_text(json.dumps({'content': 'history' * 8000}))
    server.register_handler('session.history', history)
    methods = ('cancel', 'tool.confirm', 'computer.stop', 'shell.done', 'ipc.ack')
    for method in methods:
        server.register_handler(method, control)
    loads = [asyncio.create_task(run(lane, blocking, (lane,)))
             for lane, count in (('model', MODEL_LANE_CAPACITY + 6), ('tool', 8), ('db', 3))
             for _ in range(count)]
    ticker = asyncio.create_task(tick())
    await server.start()
    try:
        for _ in range(100):
            if started == {'model': MODEL_LANE_CAPACITY, 'tool': 3, 'db': 3}:
                break
            await asyncio.sleep(.001)
        assert started == {'model': MODEL_LANE_CAPACITY, 'tool': 3, 'db': 3}
        async with connect(server.endpoint_url) as socket:
            # Registered local peer uses the same connection for blocked history
            # and Stop/approval/reverse replies, exercising real dispatch/writers.
            server._clients[slow.address] = slow
            for index in range(server.MAX_ORDINARY_HANDLERS):
                await socket.send(json.dumps({'jsonrpc': '2.0', 'id': f'history-{index}',
                    'method': 'session.history', 'params': {}}))
            await asyncio.wait_for(history_entered.wait(), 1)
            for index in range(25):
                ident = f'control-{index}'
                before = time.perf_counter()
                await socket.send(json.dumps({'jsonrpc': '2.0', 'id': ident,
                    'method': methods[index % len(methods)], 'params': {}}))
                response = json.loads(await asyncio.wait_for(socket.recv(), .25))
                assert response['id'] == ident
                latencies.append((time.perf_counter() - before) * 1000)
                # A blocked peer exceeds its own queue budget; the real peer
                # receives every ordered lifecycle event throughout overload.
                await bridge.broadcast_lifecycle('folders', 'changed', {'index': index})
                event = json.loads(await asyncio.wait_for(socket.recv(), .25))
                assert event['system']['seq'] == index + 1
            assert slow.revoked
            assert history_done == 0
            release.set()
            for _ in range(server.MAX_ORDINARY_HANDLERS):
                response = json.loads(await asyncio.wait_for(socket.recv(), 1))
                assert response['id'].startswith('history-')
            assert history_done == server.MAX_ORDINARY_HANDLERS
            assert await run('db', lambda: 'recovered') == 'recovered'
            assert await run('model', lambda: 'recovered') == 'recovered'
            assert await run('tool', lambda: 'recovered') == 'recovered'
        metrics = {'cycle': cycle, 'control_samples': len(latencies),
                   'control_p50_ms': round(statistics.median(latencies), 3),
                   'control_p95_ms': round(percentile(latencies, .95), 3),
                   'control_p99_ms': round(percentile(latencies, .99), 3),
                   'loop_lag_samples': len(lag),
                   'loop_lag_p99_ms': round(percentile(lag, .99), 3)}
        metrics['control_target_met'] = (metrics['control_p95_ms'] < 100
                                         and metrics['control_p99_ms'] < 250)
        metrics['loop_target_met'] = metrics['loop_lag_p99_ms'] < 50
        print('DESKTOP_MIXED_LOAD_METRICS=' + json.dumps(metrics, sort_keys=True))
        assert metrics['control_p99_ms'] < 250
        # Record loop lag honestly, including startup/cold imports. This is a
        # performance observation, not a machine-independent scheduling guarantee.
    finally:
        release.set()
        stop_ticker.set()
        await asyncio.gather(*loads, return_exceptions=True)
        await ticker
        await slow.close()
        await server.stop()
        runtime.close_workers()
