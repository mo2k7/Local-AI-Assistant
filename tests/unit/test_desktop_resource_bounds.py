"""Deterministic resource ownership regressions; no network or production stores."""
import asyncio
import json
import threading

import pytest

from agent_host.core import reliability
from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.core.use_cases.manage_session import SessionUseCases


@pytest.mark.asyncio
async def test_cancelled_worker_keeps_capacity_until_function_returns():
    pool = reliability.BoundedBlockingWorkers(capacity=1)
    entered = threading.Event()
    release = threading.Event()
    second_entered = threading.Event()

    def block():
        entered.set()
        release.wait(2)

    first = asyncio.create_task(pool.run(block))
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        first.cancel()
        with pytest.raises(asyncio.CancelledError):
            await first
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(pool.run(second_entered.set), .025)
        assert not second_entered.is_set()
        release.set()
        await asyncio.wait_for(pool.run(second_entered.set), 1)
        assert second_entered.is_set()
    finally:
        release.set()
        await asyncio.gather(first, return_exceptions=True)


class Journal:
    def load(self):
        return ()

    def save(self, entries):
        pass


def test_sequence_cleanup_never_waits_for_an_ack_that_never_comes():
    # 2026-10-27: the app sends no acks, so waiting kept every finished request forever.
    outbox = reliability.OutboundMessageQueue(Journal())
    _, record = outbox.prepare_payload(request_id="r", client_address="c",
                                        payload_bytes=b'{"type":"result"}')
    outbox.release_request("r")
    assert "r" not in outbox._sequences
    assert outbox.pending_critical(older_than_seconds=0) == []
    assert outbox.ack(record.message_id) is False


def test_history_page_wire_budget_preserves_honest_older_cursor():
    rows = [{"turn_index": i, "content": "é\\\"" * 9000} for i in range(1, 6)]
    payload = {"messages": rows, "oldest_turn_index": 1, "newest_turn_index": 5,
               "has_older": False}
    wire = SessionUseCases._history_page_bytes("r", payload)
    assert len(wire) <= 256 * 1024
    bounded = json.loads(json.loads(wire)["result"]["content"])
    assert bounded["messages"]
    assert bounded["messages"][-1]["turn_index"] == 5
    assert bounded["oldest_turn_index"] == bounded["messages"][0]["turn_index"]
    assert bounded["has_older"] is True
    assert len(payload["messages"]) == 5


@pytest.mark.asyncio
async def test_outbox_fsync_runs_off_event_loop_and_precedes_send():
    loop_thread = threading.get_ident()
    save_threads = []

    class DurableJournal(Journal):
        def save(self, entries):
            save_threads.append(threading.get_ident())

    class Client:
        address = "c"

        async def send(self, payload):
            assert save_threads

    bridge = IPCBridge(server=None, active_tasks={}, cancelled_requests=set(),
                       outbox=reliability.OutboundMessageQueue(DurableJournal()))
    assert await bridge.send_request_message(client=Client(), request_id="r",
                                             payload=b'{"type":"result"}',
                                             require_in_flight=False)
    assert save_threads[0] != loop_thread


def test_browse_batch_timeout_returns_without_waiting_for_live_worker(monkeypatch):
    from agent_host.adapters.tools.browse_web import handler
    entered = threading.Event()
    release = threading.Event()
    real_wait = handler.concurrent.futures.wait

    def fetch(**kwargs):
        entered.set()
        release.wait(2)
        return {"ok": True, "url": kwargs["url"]}

    monkeypatch.setattr(handler, "_process_single_url", fetch)
    monkeypatch.setattr(handler, "_AIODNS_AVAILABLE", False)
    monkeypatch.setattr(handler.concurrent.futures, "wait",
                        lambda futures, timeout: real_wait(futures, timeout=.025))
    try:
        results = handler._process_urls_parallel(
            ["https://example.com/a", "https://example.com/b"], 1, True, 3, False,
            True, False, None, True, rate_limiter=None, robots_cache=None,
            circuit_breaker=None, response_cache=None, incident_monitor=None,
        )
        assert entered.is_set()
        assert all(row["error_class"] == "batch_deadline_exceeded" for row in results)
        assert not release.is_set()
    finally:
        release.set()


@pytest.mark.asyncio
async def test_render_global_capacity_refuses_before_browser_start(monkeypatch):
    from agent_host.adapters.tools.browse_web import render
    slots = threading.BoundedSemaphore(1)
    slots.acquire()
    monkeypatch.setattr(render, "_RENDER_SLOTS", slots)
    try:
        with pytest.raises(render.RenderError, match="capacity"):
            await render.render_page("https://example.com")
    finally:
        slots.release()


@pytest.mark.asyncio
async def test_revoked_bound_sender_cannot_send_after_slow_journal_await():
    entered = threading.Event()
    release = threading.Event()
    cancelled = set()
    sent = []

    class SlowJournal(Journal):
        def save(self, entries):
            entered.set()
            release.wait(2)

    class Client:
        address = "c"

        async def send(self, payload):
            sent.append(payload)

    owner = asyncio.current_task()
    bridge = IPCBridge(server=None, active_tasks={"r": owner}, cancelled_requests=cancelled,
                       outbox=reliability.OutboundMessageQueue(SlowJournal()))
    sender = bridge.bind_request_sender(client=Client(), request_id="r", require_in_flight=True)
    delivery = asyncio.create_task(sender(b'{"type":"result"}'))
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        # The loop remains responsive while fsync is blocked; Stop revokes here.
        cancelled.add("r")
        release.set()
        assert not await delivery
        assert not sent
    finally:
        release.set()
        await asyncio.gather(delivery, return_exceptions=True)


def test_oversized_history_row_is_explicit_error_without_cursor_skip():
    payload = {"messages": [{"turn_index": 1, "content": "x" * 300000}],
               "oldest_turn_index": 1, "newest_turn_index": 1, "has_older": False}
    wire = SessionUseCases._history_page_bytes("r", payload)
    assert len(wire) < 256 * 1024
    assert json.loads(wire)["type"] == "error"
    assert len(payload["messages"][0]["content"]) == 300000


def test_browse_executor_does_not_reuse_cancelled_running_slot():
    from agent_host.adapters.tools.browse_web.resource_limits import BoundedExecutor
    pool = BoundedExecutor(1, name="test-browse-capacity")
    entered = threading.Event()
    release = threading.Event()

    def block():
        entered.set()
        release.wait(2)

    future = pool.submit(block)
    try:
        assert entered.wait(1)
        assert not future.cancel()
        with pytest.raises(RuntimeError, match="capacity"):
            pool.submit(lambda: None)
    finally:
        release.set()
        future.result(timeout=1)


@pytest.mark.asyncio
async def test_concurrent_request_sends_keep_sequence_order_and_release_after_drain():
    entered = threading.Event()
    release = threading.Event()
    sent = []

    class SlowFirstJournal(Journal):
        def save(self, entries):
            if not entered.is_set():
                entered.set()
                release.wait(2)

    class Client:
        address = "c"

        async def send(self, payload):
            sent.append(json.loads(payload))

    outbox = reliability.OutboundMessageQueue(SlowFirstJournal())
    bridge = IPCBridge(server=None, active_tasks={}, cancelled_requests=set(), outbox=outbox)
    client = Client()

    async def send(text):
        return await bridge.send_request_message(
            client=client, request_id="r",
            payload=json.dumps({"type": "result", "content": text}).encode(),
            require_in_flight=False,
        )

    first = asyncio.create_task(send("first"))
    second = None
    cleanup = None
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        second = asyncio.create_task(send("second"))
        await asyncio.sleep(0)
        cleanup = asyncio.create_task(bridge.release_request_state("r"))
        await asyncio.sleep(0)
        assert not cleanup.done()
        release.set()
        assert all(await asyncio.gather(first, second))
        await cleanup
        assert [row["content"] for row in sent] == ["first", "second"]
        assert [row["meta"]["sequence"] for row in sent] == [1, 2]
        assert not bridge._delivery_users
        assert not bridge._delivery_idle
        # Release waited for both sends, then retired the request without any ack.
        assert not outbox._sequences
        assert outbox.pending_critical(older_than_seconds=0) == []
    finally:
        release.set()
        await asyncio.gather(*(task for task in (first, second, cleanup) if task is not None),
                             return_exceptions=True)

@pytest.mark.asyncio
async def test_later_lifecycle_broadcast_reaches_healthy_peer_while_first_peer_stalls():
    from unittest.mock import AsyncMock
    from websockets.protocol import State
    from agent_host.ipc.server import ClientConnection, IPCServer

    class Socket:
        state = State.OPEN
        def __init__(self, blocked):
            self.release = asyncio.Event()
            self.rows = []
            if not blocked:
                self.release.set()
            self.close = AsyncMock()
        async def send(self, data):
            await self.release.wait()
            self.rows.append(json.loads(data))

    slow, healthy = Socket(True), Socket(False)
    server = IPCServer(port=0)
    clients = [ClientConnection(slow, 'slow', 0, authenticated=True),
               ClientConnection(healthy, 'healthy', 0, authenticated=True)]
    server._clients = {c.address: c for c in clients}
    bridge = IPCBridge(server=server, active_tasks={}, cancelled_requests=set())
    first = asyncio.create_task(bridge.broadcast_lifecycle('folders', 'changed', {}))
    second = None
    try:
        for _ in range(50):
            if healthy.rows:
                break
            await asyncio.sleep(.001)
        second = asyncio.create_task(bridge.broadcast_lifecycle('folders', 'changed', {}))
        for _ in range(50):
            if len(healthy.rows) == 2:
                break
            await asyncio.sleep(.001)
        assert [row['system']['seq'] for row in healthy.rows] == [1, 2]
        assert not slow.rows
        slow.release.set()
        await asyncio.gather(first, second)
        for _ in range(50):
            if len(slow.rows) == 2:
                break
            await asyncio.sleep(.001)
        assert [row['system']['seq'] for row in slow.rows] == [1, 2]
    finally:
        slow.release.set()
        await asyncio.gather(*(t for t in (first, second) if t), return_exceptions=True)
        await asyncio.gather(*(c.close() for c in clients))

@pytest.mark.asyncio
async def test_isolated_workers_bound_waiters_and_retain_cancelled_running_slot():
    from agent_host.core.services.blocking_workers import BlockingWorkers, WorkerCapacityError
    pool = BlockingWorkers(capacity=1, max_waiters=1, name='test-isolation')
    entered, release = threading.Event(), threading.Event()
    def block():
        entered.set()
        release.wait(2)
    first = asyncio.create_task(pool.run(block))
    second = None
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        first.cancel()
        with pytest.raises(asyncio.CancelledError):
            await first
        second = asyncio.create_task(pool.run(lambda: 'recovered'))
        await asyncio.sleep(0)
        with pytest.raises(WorkerCapacityError, match='capacity'):
            await pool.run(lambda: None)
        assert not second.done()
        release.set()
        assert await second == 'recovered'
    finally:
        release.set()
        await asyncio.gather(*(t for t in (first, second) if t), return_exceptions=True)
        pool.close()

@pytest.mark.asyncio
async def test_runtime_model_saturation_cannot_starve_database_lane():
    from agent_host.core.services.runtime_services import RuntimeServices
    runtime = RuntimeServices(ipc_bridge=None, memory_manager=None, db_timeout_seconds=1,
        active_prompt_tasks={}, cancelled_prompt_requests=set(), client_prompt_index={},
        device_registry={}, pending_tool_confirmations={}, pending_screen_captures={})
    release = threading.Event()
    entered = []
    def block():
        entered.append(threading.get_ident())
        release.wait(2)
    async def run(label, func):
        return await runtime.run_blocking_with_timeout(label=label, timeout_seconds=1,
            func=func, request_id='r', method='test')
    tasks = [asyncio.create_task(run('model.generate_content', block)) for _ in range(8)]
    try:
        for _ in range(100):
            if entered:
                break
            await asyncio.sleep(.001)
        assert await asyncio.wait_for(run('db.get_session', lambda: 'db ready'), .1) == 'db ready'
    finally:
        release.set()
        await asyncio.gather(*tasks, return_exceptions=True)
        runtime.close_workers()

@pytest.mark.asyncio
async def test_cancel_during_outbox_prepare_retires_only_after_durable_work_finishes():
    entered, release = threading.Event(), threading.Event()
    class SlowJournal(Journal):
        def save(self, entries):
            if entries:
                entered.set()
                release.wait(2)
    class Client:
        address = 'c'
        async def send(self, payload):
            pytest.fail('Cancelled preparation must not reach transport')
    outbox = reliability.OutboundMessageQueue(SlowJournal())
    bridge = IPCBridge(server=None, active_tasks={}, cancelled_requests=set(), outbox=outbox)
    delivery = asyncio.create_task(bridge.send_request_message(client=Client(), request_id='r',
        payload=b'{"type":"result"}', require_in_flight=False))
    retirement = None
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        delivery.cancel()
        await asyncio.sleep(0)
        retirement = asyncio.create_task(bridge.release_request_state('r'))
        await asyncio.sleep(.01)
        assert not retirement.done()
        delivery.cancel()  # A second Stop still cannot abandon durability.
        await asyncio.sleep(0)
        release.set()
        with pytest.raises(asyncio.CancelledError):
            await delivery
        await retirement
        assert not outbox._pending
        assert not outbox._sequences
    finally:
        release.set()
        await asyncio.gather(*(t for t in (delivery, retirement) if t), return_exceptions=True)

@pytest.mark.asyncio
async def test_lifecycle_registration_is_offloop_and_indexes_are_immediate(tmp_path):
    from types import SimpleNamespace
    from agent_host.core.services.runtime_services import RuntimeServices
    loop_thread = threading.get_ident()
    writes = []
    class Store(reliability.ActiveRequestStore):
        def _flush(self):
            writes.append(threading.get_ident())
            assert threading.get_ident() != loop_thread
            super()._flush()
    active = {}
    runtime = RuntimeServices(ipc_bridge=None, memory_manager=None, db_timeout_seconds=1,
        active_prompt_tasks=active, cancelled_prompt_requests=set(), client_prompt_index={},
        device_registry={}, pending_tool_confirmations={}, pending_screen_captures={},
        lifecycle=reliability.RequestLifecycleTracker(Store(tmp_path / 'active.json')))
    release = asyncio.Event()
    task = asyncio.create_task(release.wait())
    try:
        runtime.track_prompt_task('r', SimpleNamespace(address='c'), task)
        assert active['r'] is task
        await runtime.wait_prompt_registration('r')
        assert writes
        release.set()
        await task
        await asyncio.sleep(0)
        await runtime.wait_lifecycle_cleanup()
        assert not active
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)
        runtime.close_workers()

@pytest.mark.asyncio
async def test_bound_delivery_authority_can_expire_while_outbox_fsync_is_blocked():
    entered, release = threading.Event(), threading.Event()
    valid = True
    sent = []
    class SlowJournal(Journal):
        def save(self, entries):
            if entries:
                entered.set()
                release.wait(2)
    class Client:
        address = 'c'
        async def send(self, payload):
            sent.append(payload)
    outbox = reliability.OutboundMessageQueue(SlowJournal())
    bridge = IPCBridge(server=None, active_tasks={}, cancelled_requests=set(), outbox=outbox)
    sender = bridge.bind_request_sender(client=Client(), request_id='r',
        require_in_flight=False, delivery_valid=lambda: valid)
    task = asyncio.create_task(sender(b'{"type":"tool_call"}'))
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        valid = False
        release.set()
        assert await task is False
        assert not sent and not outbox._pending
        await bridge.release_request_state('r')
        assert not outbox._sequences
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)
