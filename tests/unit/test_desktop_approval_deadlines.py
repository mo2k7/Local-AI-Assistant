import asyncio
import json

import pytest

from agent_host.adapters.ipc_approval import IPCApprovalPort
from agent_host.contracts.types.ipc_messages import ResultMessage, ToolCallNotification
from tests.unit.test_approval_contract import Client, answer, request


class Bridge:
    def __init__(self):
        self.cards = []
        self.events = []
        self.cancelled = False
        self.connected = True
        self.order = []

    def bind_request_sender(self, *, client, request_id, require_in_flight, delivery_valid):
        async def send(payload):
            if not delivery_valid():
                return False
            return await self.send_request_message(client=client, request_id=request_id,
                require_in_flight=require_in_flight, payload=payload)
        return send

    async def send_request_message(self, **kwargs):
        self.cards.append(json.loads(kwargs['payload']))
        self.order.append('card')
        return True

    async def send_task_event(self, **kwargs):
        self.events.append(kwargs)
        self.order.append('event')
        return True

    def client_is_connected(self, client):
        return self.connected

    def is_request_cancelled(self, request_id):
        return self.cancelled


class Audit:
    def __init__(self, bridge, fail=False):
        self.bridge, self.fail, self.records = bridge, fail, []

    def log_event(self, event, fields):
        self.bridge.order.append('audit')
        self.records.append((event, fields))
        if self.fail:
            raise OSError('sensitive audit error')


@pytest.mark.asyncio
async def test_deadline_resolution_audit_before_return_and_no_card_text_in_event():
    bridge = Bridge()
    audit = Audit(bridge)
    pending, responses = {}, {}
    port = IPCApprovalPort(bridge, pending, responses, timeout_s=.1, audit=audit)
    decision, _ = await asyncio.gather(
        port.requester(client=Client(), request_id='r')(request()),
        answer(pending, responses, 'once'),
    )
    assert decision == 'once'
    fields = bridge.cards[0]['tool']['arguments']
    assert fields['timeout_ms'] == 100 and fields['expires_at_ms'] > 0
    assert bridge.order == ['card', 'audit', 'event']
    assert bridge.events[0]['payload']['decision'] == 'once'
    assert bridge.events[0]['require_in_flight'] is False
    assert 'detail' not in str(audit.records) and 'detail' not in str(bridge.events)
    assert pending == responses == {}


@pytest.mark.asyncio
async def test_audit_failure_denies_once():
    bridge = Bridge()
    pending, responses = {}, {}
    port = IPCApprovalPort(bridge, pending, responses, audit=Audit(bridge, fail=True))
    decision, _ = await asyncio.gather(port.requester(client=Client(), request_id='r')(request()),
                                       answer(pending, responses, 'once'))
    assert decision == 'deny'
    assert bridge.events[0]['payload']['decision'] == 'deny'
    assert bridge.events[0]['payload']['via'] == 'host'


@pytest.mark.asyncio
async def test_stop_closes_card_and_propagates_cancellation():
    bridge = Bridge()
    pending = {}
    port = IPCApprovalPort(bridge, pending, {}, audit=Audit(bridge))
    task = asyncio.create_task(port.requester(client=Client(), request_id='r')(request()))
    while not pending:
        await asyncio.sleep(0)
    bridge.cancelled = True
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert pending == {}
    assert bridge.events[0]['payload']['decision'] == 'deny'
    assert bridge.events[0]['payload']['via'] == 'stop'


@pytest.mark.asyncio
async def test_timeout_reports_host_resolution_and_preserves_timeout_sentinel():
    bridge = Bridge()
    pending = {}
    port = IPCApprovalPort(bridge, pending, {}, timeout_s=.01, audit=Audit(bridge))
    assert await port.requester(client=Client(), request_id='r')(request()) == 'timeout'
    assert bridge.events[0]['payload']['decision'] == 'timedOut'
    assert pending == {}


@pytest.mark.parametrize('timeout', [0, -1, float('nan'), float('inf')])
def test_invalid_timeout_refused(timeout):
    with pytest.raises(ValueError):
        IPCApprovalPort(Bridge(), {}, {}, timeout_s=timeout)


def test_model_cannot_forge_host_card_fields_but_plan_id_survives():
    keys = {'approval_id', 'expires_at_ms', 'timeout_ms', 'task_id', 'action_id', 'digest',
            'preapproved', 'via', 'ref'}
    arguments = dict.fromkeys(keys, 'forged') | {'plan_id': 'real-plan'}
    assert ToolCallNotification.pending('r', 'files', arguments).tool['arguments'] == {'plan_id': 'real-plan'}
    result = ResultMessage.create('r', 'ok', [{'arguments': arguments}])
    assert result.result['tool_calls'][0]['arguments'] == {'plan_id': 'real-plan'}


@pytest.mark.parametrize('raw,expected', [(None, 120), ('', 120), ('nan', 120), ('-1', 30), ('900', 600), ('45', 45)])
def test_approval_window_env_resolution(raw, expected):
    from agent_host.core.reliability import resolve_approval_timeout_s
    warnings = []
    assert resolve_approval_timeout_s(raw, warn=warnings.append) == expected


@pytest.mark.asyncio
async def test_outbox_failure_resolves_undelivered_and_cleans_pending():
    class Broken(Bridge):
        async def send_request_message(self, **kwargs):
            raise OSError('private path must not be logged')
    bridge = Broken()
    pending = {}
    audit = Audit(bridge)
    p = IPCApprovalPort(bridge, pending, {}, audit=audit)
    assert await p.requester(client=Client(), request_id='r')(request()) == 'undelivered'
    assert pending == {} and len(audit.records) == len(bridge.events) == 1


@pytest.mark.asyncio
async def test_port_wait_is_exempt_from_prompt_clock():
    from agent_host.core.reliability import exempt_from_prompt_timeout, run_with_prompt_timeout
    bridge = Bridge()
    port = IPCApprovalPort(bridge, {}, {}, timeout_s=.08, timeout_exempt=exempt_from_prompt_timeout)
    assert await run_with_prompt_timeout(port.requester(client=Client(), request_id='r')(request()), .02) == 'timeout'


@pytest.mark.asyncio
async def test_prompt_total_approval_wait_never_exceeds_fifteen_minutes():
    class Clock:
        now = 0
        def monotonic_ms(self): return self.now
        def wall_ms(self): return 1000 + self.now
    clock = Clock()
    pending, responses = {}, {}
    class Delayed(Bridge):
        async def send_request_message(self, **kwargs):
            await super().send_request_message(**kwargs)
            clock.now += 600_000
            return True
    bridge = Delayed()
    port = IPCApprovalPort(bridge, pending, responses, timeout_s=600, clock=clock)
    ask = port.requester(client=Client(), request_id='r')
    assert await ask(request()) == 'timeout'
    assert await ask(request()) == 'timeout'
    assert [c['tool']['arguments']['timeout_ms'] for c in bridge.cards] == [600_000, 300_000]
    assert await ask(request()) == 'timeout'
    assert len(bridge.cards) == 2


@pytest.mark.asyncio
async def test_async_audit_is_awaited_before_resolution_and_owner_answer_returns():
    bridge = Bridge()
    entered, release = asyncio.Event(), asyncio.Event()
    async def audit_record(event, data):
        entered.set()
        await release.wait()
        bridge.order.append('audit')
    pending, responses = {}, {}
    p = IPCApprovalPort(bridge, pending, responses, audit_record=audit_record)
    task = asyncio.create_task(p.requester(client=Client(), request_id='r')(request()))
    await answer(pending, responses, 'once')
    await entered.wait()
    assert not task.done() and not bridge.events
    release.set()
    assert await task == 'once'
    assert bridge.order == ['card', 'audit', 'event']


def test_documented_resolution_matches_real_envelope():
    from agent_host.contracts.types.ipc_messages import SystemMessage
    from tests.unit.test_redesign_protocol_doc import doc_examples
    payload = {'approval_id': 'approval-123', 'decision': 'timedOut', 'via': 'host',
               'at_ms': 1793000120000}
    assert doc_examples()['approval.resolved'] == json.loads(SystemMessage.task_event(
        'req-42', domain='approval', action='resolved', payload=payload, task_seq=2).to_json())


@pytest.mark.asyncio
async def test_budget_shared_across_requesters_in_one_prompt():
    from agent_host.contracts.types.approval import approval_wait_budget
    class Clock:
        now = 0
        def monotonic_ms(self): return self.now
        def wall_ms(self): return self.now + 1000
    clock = Clock()
    class Slow(Bridge):
        async def send_request_message(self, **kwargs):
            await super().send_request_message(**kwargs)
            clock.now += 600_000
            return True
    bridge = Slow()
    p = IPCApprovalPort(bridge, {}, {}, timeout_s=600, clock=clock)
    with approval_wait_budget():
        for _ in range(3):
            assert await p.requester(client=Client(), request_id='r')(request()) == 'timeout'
    assert len(bridge.cards) == 2
    assert bridge.cards[1]['tool']['arguments']['timeout_ms'] == 300_000


@pytest.mark.asyncio
async def test_allow_future_completed_after_deadline_never_approves():
    class Clock:
        now = 0
        def monotonic_ms(self): return self.now
        def wall_ms(self): return 1000 + self.now
    clock = Clock()
    pending, responses = {}, {}
    class Late(Bridge):
        async def send_request_message(self, **kwargs):
            await super().send_request_message(**kwargs)
            approval_id, (_, future) = next(iter(pending.items()))
            clock.now = 101
            responses[approval_id] = ('once', False)
            future.set_result(True)
            return True
    bridge = Late()
    p = IPCApprovalPort(bridge, pending, responses, timeout_s=.1, clock=clock)
    assert await p.requester(client=Client(), request_id='r')(request()) == 'timeout'
    assert bridge.events[0]['payload']['decision'] == 'timedOut'


@pytest.mark.asyncio
async def test_stalled_delivery_retires_card_without_awaiting_resistant_sender():
    blocked = asyncio.Event()
    exited = asyncio.Event()
    pending = {}
    class Resistant(Bridge):
        async def send_request_message(self, **kwargs):
            try:
                await blocked.wait()
            except asyncio.CancelledError:
                await blocked.wait()  # represents committed storage lifetime
            exited.set()
            return True
    bridge = Resistant()
    p = IPCApprovalPort(bridge, pending, {}, timeout_s=.02)
    task = asyncio.create_task(p.requester(client=Client(), request_id='r')(request()))
    done, _ = await asyncio.wait({task}, timeout=.15)
    try:
        assert task in done, 'Card deadline must not await resistant storage delivery'
        assert await task == 'timeout'
        assert pending == {}
    finally:
        blocked.set()
        await asyncio.gather(task, return_exceptions=True)
        await asyncio.sleep(0)


@pytest.mark.asyncio
async def test_resolution_emission_also_has_independent_deadline():
    blocked = asyncio.Event()
    pending = {}
    class Resistant(Bridge):
        async def send_request_message(self, **kwargs):
            try:
                await blocked.wait()
            except asyncio.CancelledError:
                await blocked.wait()
            return False
        async def send_task_event(self, **kwargs):
            try:
                await blocked.wait()
            except asyncio.CancelledError:
                await blocked.wait()
    bridge = Resistant()
    p = IPCApprovalPort(bridge, pending, {}, timeout_s=.02)
    task = asyncio.create_task(p.requester(client=Client(), request_id='r')(request()))
    done, _ = await asyncio.wait({task}, timeout=.15)
    try:
        assert task in done, 'Resolution must not wait indefinitely behind delivery durability'
        assert await task == 'timeout' and pending == {}
    finally:
        blocked.set()
        await asyncio.gather(task, return_exceptions=True)
        await asyncio.sleep(0)


@pytest.mark.asyncio
async def test_real_bridge_blocked_delivery_save_cannot_extend_card_or_send_late():
    import threading
    from agent_host.core.reliability import OutboundMessageQueue
    from agent_host.core.services.ipc_bridge import IPCBridge
    entered, release = threading.Event(), threading.Event()
    sent = []
    class Lifecycle:  # the request lifecycle store: a disk write before each delivery
        def state(self, request_id): return None
        def transition(self, request_id, state, *args, **kwargs):
            entered.set()
            # Held until the test releases it (a loaded machine needs more than 2 s).
            assert release.wait(30), 'Test must release its blocked durability worker'
    class RealClient:
        address = 'deadline-client'
        async def send(self, payload): sent.append(json.loads(payload))
    pending, active = {}, {}
    outbox = OutboundMessageQueue()
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set(), outbox=outbox,
                       lifecycle=Lifecycle())
    port = IPCApprovalPort(bridge, pending, {}, timeout_s=.02)
    async def run():
        active['r'] = asyncio.current_task()
        return await port.requester(client=RealClient(), request_id='r')(request())
    task = asyncio.create_task(run())
    try:
        # Deadlines, not paces: what matters is the order (the card retires while the
        # durability worker is still blocked), which a slow machine can't reverse.
        deadline = asyncio.get_running_loop().time() + 10
        while not entered.is_set() and asyncio.get_running_loop().time() < deadline:
            await asyncio.sleep(.001)
        assert entered.is_set()
        done, _ = await asyncio.wait({task}, timeout=10)
        assert task in done, 'Card and resolution must retire before durability resumes'
        assert await task == 'timeout'
        assert not release.is_set() and pending == {} and sent == []
        assert len(port._deliveries) <= 2
        release.set()
        await asyncio.wait_for(asyncio.gather(*tuple(port._deliveries), return_exceptions=True), 10)
        await bridge.release_request_state('r')
        await asyncio.sleep(0)
        assert sent == [] and not outbox._sequences
        assert not port._deliveries
    finally:
        release.set()
        await asyncio.gather(task, *tuple(port._deliveries), return_exceptions=True)
