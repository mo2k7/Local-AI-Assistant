"""Long interrupted runs retain their instructions as well as their latest evidence."""

import base64

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.store import MemoryStoreError
from agent_host.memory.types import MemoryMode


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"a" * 32).decode())
    return MemoryManager(tmp_path / "memory")


def _record_run(manager, mode, *, count, output_size=0):
    session = manager.create_session(memory_mode=mode)
    args = {"session_id": session.session_id, "memory_mode": mode, "request_id": "long-run"}
    manager.record_progress(
        **args, event_id="request", content="Original instruction: build the Cedar Lantern report."
    )
    for number in range(1, count + 1):
        manager.record_progress(
            **args, event_id=f"tool:{number}",
            content=f"Action {number} completed. " + "output " * output_size,
        )
    return session


@pytest.mark.parametrize("mode", [MemoryMode.ON, MemoryMode.EPHEMERAL])
def test_original_request_survives_eighty_five_actions_and_restart(manager, mode):
    session = _record_run(manager, mode, count=85)
    restarted = MemoryManager(manager.root_dir)

    prepared = restarted.prepare_prompt_context(
        session_id=session.session_id, memory_mode=mode, prompt="What was the original task?"
    )

    assert "Original instruction: build the Cedar Lantern report." in prepared.augmented_prompt
    assert "Action 85 completed." in prepared.augmented_prompt
    assert restarted.list_session_messages(session.session_id) == []


def test_temporary_long_run_keeps_original_request_without_writing_to_disk(manager):
    session = _record_run(manager, MemoryMode.OFF, count=85)

    prepared = manager.prepare_prompt_context(
        session_id=session.session_id, memory_mode=MemoryMode.OFF, prompt="What was the task?"
    )

    assert "Original instruction: build the Cedar Lantern report." in prepared.augmented_prompt
    assert "Action 85 completed." in prepared.augmented_prompt
    assert len(manager._temporary_progress[session.session_id]) <= 80
    assert manager.store.list_progress(session.session_id) == []


def test_large_tool_outputs_cannot_spend_the_request_anchor_budget(manager):
    session = _record_run(manager, MemoryMode.ON, count=6, output_size=600)

    prepared = manager.prepare_prompt_context(
        session_id=session.session_id, memory_mode=MemoryMode.ON, prompt="Continue."
    )

    assert "Original instruction: build the Cedar Lantern report." in prepared.augmented_prompt
    assert "Action 6 completed." in prepared.augmented_prompt
    assert len(prepared.augmented_prompt) < 18000


def test_request_anchors_outside_recent_window_still_require_authentication(manager):
    session = _record_run(manager, MemoryMode.ON, count=85)
    with manager.store._db_connection() as conn:
        conn.execute(
            "UPDATE conversation_progress SET content_enc = 'corrupted' "
            "WHERE session_id = ? AND event_id = 'request'",
            (session.session_id,),
        )

    with pytest.raises(MemoryStoreError, match="authentication"):
        manager.prepare_prompt_context(
            session_id=session.session_id, memory_mode=MemoryMode.ON, prompt="Continue."
        )
