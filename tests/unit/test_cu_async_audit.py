"""Audit durability is awaited; controls and freshness win across that await."""
from __future__ import annotations

import asyncio
from dataclasses import replace

import pytest

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.live_session import _SessionBudget, _Stopped, _Superseded
from tests.unit.cu_live_fakes import Harness, el, screen


@pytest.mark.asyncio
@pytest.mark.parametrize('change', ['stop', 'pause', 'expiry', 'app', 'target', 'guard', 'screen'])
async def test_audit_wait_keeps_loop_live_and_revalidates_before_act(change):
    before = screen(el(1, 'AXButton', 'Bold'))
    h = Harness([], [before])
    entered, release = asyncio.Event(), asyncio.Event()
    async def slow_audit(record):
        entered.set()
        await release.wait()
    h.session._audit = slow_audit
    action = validate_action('click', {'element_id': 1, 'intent': 'click Bold'}, before)
    delivery = asyncio.create_task(h.session._send(action, before, None))
    try:
        await asyncio.wait_for(entered.wait(), .2)
        assert not h.actuator.payloads
        if change == 'stop':
            h.session.controls.stop()
        elif change == 'pause':
            h.session.controls.pause()
        elif change == 'expiry':
            h.session._policy.max_agent_seconds = 0
        elif change == 'app':
            h.screen.states = [replace(before, bundle_id='com.apple.finder')]
        elif change == 'target':
            h.screen.states = [screen(el(1, 'AXButton', 'Italic'))]
        elif change == 'guard':
            h.screen.states = [screen(el(1, 'AXButton', 'Delete'))]
        else:
            h.screen.states = [screen(el(1, 'AXButton', 'Bold'),
                                      el(2, 'AXStaticText', 'Changed screen'))]
        release.set()
        with pytest.raises((_Stopped, _Superseded, _SessionBudget)):
            await delivery
        assert not h.actuator.payloads
        assert h.session._in_flight is False
    finally:
        release.set()
        await asyncio.gather(delivery, return_exceptions=True)


@pytest.mark.asyncio
async def test_async_audit_failure_fails_closed():
    before = screen(el(1, 'AXButton', 'Bold'))
    h = Harness([], [before])
    async def failing(record):
        await asyncio.sleep(0)
        raise OSError('temporary audit unavailable')
    h.session._audit = failing
    action = validate_action('click', {'element_id': 1, 'intent': 'click Bold'}, before)
    with pytest.raises(OSError):
        await h.session._send(action, before, None)
    assert not h.actuator.payloads

@pytest.mark.asyncio
@pytest.mark.parametrize('change', ['stop', 'pause', 'expiry', 'app', 'target'])
async def test_undo_revalidates_after_audit_wait(change):
    from tests.unit.cu_live_fakes import notes
    before, after = notes('old'), notes('new')
    h = Harness([], [after])
    action = validate_action('type_text',
        {'element_id': 7, 'text': 'new', 'intent': 'replace'}, before)
    h.session._undo_stack.append(h.session._undo_entry(
        action, before.element(7), None, before, after.element(7)))
    entered, release = asyncio.Event(), asyncio.Event()
    async def slow_audit(record):
        entered.set()
        await release.wait()
    h.session._audit = slow_audit
    task = asyncio.create_task(h.session._undo())
    try:
        await asyncio.wait_for(entered.wait(), .2)
        assert not h.actuator.payloads
        if change == 'stop':
            h.session.controls.stop()
        elif change == 'pause':
            h.session.controls.pause()
        elif change == 'expiry':
            h.session._policy.max_agent_seconds = 0
        elif change == 'app':
            h.screen.states = [replace(after, bundle_id='com.apple.finder')]
        else:
            h.screen.states = [screen(el(7, 'AXTextArea', 'Different field', focused=True))]
        release.set()
        try:
            await task
        except (_Stopped, _Superseded, _SessionBudget):
            pass
        assert not h.actuator.payloads
        assert not h.session._in_flight
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)

@pytest.mark.asyncio
async def test_real_audit_fsync_is_offloop_before_act_and_never_stores_typed_text(tmp_path):
    import json
    import os
    import threading
    from types import SimpleNamespace
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers
    from agent_host.core.services.runtime_services import RuntimeServices
    from tests.unit.cu_live_fakes import notes

    loop_thread = threading.get_ident()
    entered, release = threading.Event(), threading.Event()
    records = []
    runtime = RuntimeServices(ipc_bridge=None, memory_manager=None, db_timeout_seconds=1,
        active_prompt_tasks={}, cancelled_prompt_requests=set(), client_prompt_index={},
        device_registry={}, pending_tool_confirmations={}, pending_screen_captures={})
    class Audit:
        def log_event(self, event, data):
            assert threading.get_ident() != loop_thread
            records.append((event, data))
            entered.set()
            release.wait(2)
            with (tmp_path / 'audit.jsonl').open('a') as output:
                output.write(json.dumps((event, data)) + '\n')
                output.flush()
                os.fsync(output.fileno())
    infra = object.__new__(InfrastructureHandlers)
    infra._config = SimpleNamespace(audit_include_prompt=True)
    infra._runtime = runtime
    infra._db_timeout_seconds = 1
    infra._audit_logger = Audit()
    state = notes('old')
    h = Harness([], [state])
    h.session._audit = infra._computer_audit
    action = validate_action('type_text',
        {'element_id': 7, 'text': 'PRIVATE_TYPED_VALUE', 'intent': 'replace'}, state)
    send = asyncio.create_task(h.session._send(action, state, None))
    try:
        for _ in range(100):
            if entered.is_set():
                break
            await asyncio.sleep(.001)
        assert entered.is_set()
        assert not h.actuator.payloads
        # Stop executes on the live loop while the audit worker holds its fsync.
        h.session.controls.stop()
        assert not send.done()
        release.set()
        with pytest.raises(_Stopped):
            await send
        assert not h.actuator.payloads
        assert 'PRIVATE_TYPED_VALUE' not in json.dumps(records)
        assert 'PRIVATE_TYPED_VALUE' not in (tmp_path / 'audit.jsonl').read_text()
    finally:
        release.set()
        await asyncio.gather(send, return_exceptions=True)
        runtime.close_workers()

@pytest.mark.asyncio
async def test_no_act_after_audit_stop_clears_durable_inflight_checkpoint():
    from tests.unit.test_cu_checkpoints import attach
    from tests.unit.test_cu_flow_efficiency import CountingStore
    from agent_host.computer_use.task_memory import TaskNotebook
    before = screen(el(1, 'AXButton', 'Bold'))
    h = Harness([], [before])
    store = CountingStore()
    attach(h, store)
    h.session.notebook = TaskNotebook('temporary task')
    entered, release = asyncio.Event(), asyncio.Event()
    async def slow(record):
        entered.set()
        await release.wait()
    h.session._audit = slow
    action = validate_action('click', {'element_id': 1, 'intent': 'click'}, before)
    task = asyncio.create_task(h.session._send(action, before, None))
    try:
        await entered.wait()
        assert store.writes[-1]['in_flight']
        h.session.controls.stop()
        release.set()
        with pytest.raises(_Stopped):
            await task
        assert not h.actuator.payloads
        assert not store.writes[-1]['in_flight']
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)

@pytest.mark.asyncio
@pytest.mark.parametrize('kind', ['computer_done', 'computer_ask'])
async def test_owner_control_during_nonact_audit_replans_without_late_success_or_question(kind):
    from agent_host.computer_use.types import SessionPolicy
    from tests.unit.cu_live_fakes import act, done, notes
    first = done('Text') if kind == 'computer_done' else act('ask_user', question='Which?')
    h = Harness([first, done('Text')], [notes('Text')],
                policy=SessionPolicy(ask_timeout_s=.02, settle_ms=0))
    entered, release = asyncio.Event(), asyncio.Event()
    blocked = False
    async def audit(record):
        nonlocal blocked
        if record['type'] == kind and not blocked:
            blocked = True
            entered.set()
            await release.wait()
        await h.audit(record)
    h.session._audit = audit
    task = asyncio.create_task(h.run())
    try:
        await asyncio.wait_for(entered.wait(), .2)
        h.session.controls.pause()
        h.session.controls.resume()
        release.set()
        outcome = await task
        assert outcome.ok
        assert len(h.reasoner.calls) == 2
        assert not h.ui.of('ask')
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)

@pytest.mark.asyncio
async def test_final_audit_is_owned_and_awaited_through_repeated_cancellation():
    from tests.unit.cu_live_fakes import done, notes
    h = Harness([done('Text')], [notes('Text')])
    entered, release = asyncio.Event(), asyncio.Event()
    async def audit(record):
        if record['type'] == 'computer_session_end':
            entered.set()
            await release.wait()
        await h.audit(record)
    h.session._audit = audit
    task = asyncio.create_task(h.session.run('temporary task'))
    try:
        await asyncio.wait_for(entered.wait(), .2)
        task.cancel()
        await asyncio.sleep(0)
        task.cancel()
        await asyncio.sleep(0)
        assert not task.done()
        release.set()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert any(record['type'] == 'computer_session_end' for record in h.audits)
        assert h.ui.of('state')[-1]['state'] == 'stopped'
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)

@pytest.mark.asyncio
async def test_synchronous_late_answers_have_bounded_owned_audit_queue():
    from tests.unit.cu_live_fakes import notes
    h = Harness([], [notes('Text')])
    for index in range(33):
        assert h.session.add_steering('temporary answer', ask_id=f'closed-{index}') == 'dropped'
    assert len(h.session._pending_audit) == 32
    assert h.session.controls.stopped
    outcome = await h.run()
    assert not outcome.ok and not h.actuator.payloads and not h.reasoner.calls
    assert not h.session._pending_audit
    assert len([r for r in h.audits if r['type'] == 'computer_ask_late_answer']) == 32
