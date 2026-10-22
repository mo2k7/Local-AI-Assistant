import os
from dataclasses import replace

import pytest

from agent_host.adapters.computer_checkpoints import EncryptedComputerCheckpoints
from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.document_actions import DocumentRead
from agent_host.computer_use.ports import ActResult
from agent_host.contracts.types.computer_scope import TaskScope
from agent_host.memory.crypto import CryptoBox
from tests.unit.cu_live_fakes import Harness, act, done, el, screen


@pytest.mark.asyncio
async def test_eight_forward_read_chunks_are_progress_on_unchanged_screen():
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    results = [
        ActResult(
            True,
            "",
            "ax",
            {},
            None,
            document=DocumentRead("x" * 4000, i * 4000, (i + 1) * 4000, 32000, "a" * 64, i == 7),
        )
        for i in range(8)
    ]
    h = Harness(
        [*(act("read_text", element_id=1, offset=i * 4000) for i in range(8)), done("Document")],
        [state],
        results=results,
    )
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 8


@pytest.mark.asyncio
async def test_repeating_same_read_is_still_bounded():
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    result = ActResult(
        True, "", "ax", {}, None, document=DocumentRead("x", 0, 1, 100, "a" * 64, False)
    )
    h = Harness(
        [*(act("read_text", element_id=1) for _ in range(12)), done("Document")],
        [state],
        results=[result] * 12,
    )
    assert not (await h.run()).ok
    assert len(h.actuator.payloads) < 12


def test_expired_encrypted_progress_is_pruned_on_next_store_access(tmp_path):
    store = EncryptedComputerCheckpoints(tmp_path / "checkpoints", CryptoBox(os.urandom(32)))
    store.save("a" * 32, {"task": "private"})
    path = store._root / ("a" * 32 + ".enc")
    os.utime(path, (1, 1))
    store.save("b" * 32, {"task": "new"})
    assert not path.exists()


def prepared_undo(state, *, results=None):
    h = Harness([], [state], results=results)
    target = state.elements[0]
    action = validate_action(
        "edit_text",
        {
            "intent": "edit",
            "element_id": target.id,
            "revision": "a" * 64,
            "match": "old",
            "text": "new",
        },
        state,
    )
    entry = replace(h.session._undo_entry(action, target, None, state), document_revision="b" * 64)
    h.session._undo_stack.append(entry)
    return h, entry


@pytest.mark.asyncio
async def test_document_undo_refuses_other_window_and_scope():
    state = screen(el(1, "AXTextArea", "Text", value="new"), title="Approved")
    h, entry = prepared_undo(state)
    h.screen.states = [replace(state, window_title="Private")]
    await h.session._undo()
    assert not h.actuator.payloads
    h, entry = prepared_undo(state)
    h.session._scope = TaskScope.from_mapping({"mode": "research", "hosts": ["example.com"]})
    await h.session._undo()
    assert not h.actuator.payloads


@pytest.mark.asyncio
async def test_unknown_undo_blocks_repeat_and_completion_and_is_durable(tmp_path):
    from agent_host.computer_use.task_memory import TaskNotebook

    state = screen(el(1, "AXTextArea", "Text", value="new"))
    h, entry = prepared_undo(
        state, results=[ActResult(False, "outcome_unknown: interrupted", "ax", {}, None)]
    )
    store = EncryptedComputerCheckpoints(tmp_path / "checkpoints", CryptoBox(os.urandom(32)))
    h.session._checkpoints = store
    h.session._checkpoint_id = "a" * 32
    h.session.notebook = TaskNotebook("Edit document")
    await h.session._undo()
    assert h.session._uncertain_action
    assert store.load("a" * 32)["in_flight"] is True
    await h.session._undo()
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_stop_during_checkpoint_prevents_dispatch(tmp_path):
    import threading

    started, release = threading.Event(), threading.Event()

    class Store:
        calls = 0

        def save(self, key, value):
            self.calls += 1
            if value["in_flight"]:
                started.set()
                release.wait(timeout=2)

        def load(self, key):
            raise AssertionError("not a resume")

    import asyncio

    state = screen(el(1, "AXTextArea", "Text"))
    h = Harness([act("type_text", element_id=1, text="new"), done()], [state])
    h.session._checkpoints = Store()
    h.session._checkpoint_id = "a" * 32
    task = asyncio.create_task(h.run())
    await asyncio.wait_for(asyncio.to_thread(started.wait, 2), 3)
    h.session.controls.stop()
    release.set()
    result = await task
    assert not result.ok and not h.actuator.payloads


def test_equidistant_duplicate_target_is_not_guessed():
    old = el(1, "AXButton", "Save", frame=(100, 100, 40, 20))
    h = Harness([], [screen(old)])
    fresh = screen(
        replace(old, id=2, frame=(99, 100, 40, 20)), replace(old, id=3, frame=(101, 100, 40, 20))
    )
    assert h.session._match(old, fresh) is None
