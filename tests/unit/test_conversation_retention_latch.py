"""Active requests keep the strictest retention chosen before completion."""

import base64

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"l" * 32).decode())
    return MemoryManager(tmp_path / "memory")


def _start(manager, session_id, request_id="active"):
    manager.record_progress(
        session_id=session_id, memory_mode=MemoryMode.ON, request_id=request_id,
        event_id="request", content="Original public instruction.",
    )


def _finish(manager, session_id, request_id="active"):
    manager.record_progress(
        session_id=session_id, memory_mode=MemoryMode.ON, request_id=request_id,
        event_id="tool:1", content="TEMPORARY_ACTION_SENTINEL",
    )
    manager.record_interaction(
        session_id=session_id, memory_mode=MemoryMode.ON, request_id=request_id,
        user_prompt="Original public instruction.",
        assistant_response="TEMPORARY_FINAL_SENTINEL", model_name="test-model",
    )


@pytest.mark.parametrize("setter", ["set_session_mode", "ensure_session"])
def test_turn_crossing_temporary_mode_does_not_resume_saving_when_retention_returns(
    manager, setter,
):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    _start(manager, session_id)
    set_mode = getattr(manager, setter)
    set_mode(session_id, memory_mode=MemoryMode.OFF)
    set_mode(session_id, memory_mode=MemoryMode.ON)

    _finish(manager, session_id)

    assert manager.get_session(session_id).memory_mode == MemoryMode.ON
    assert manager.store.list_messages(session_id) == []
    progress = manager.store.list_progress(session_id)
    assert [row["event_id"] for row in progress] == ["request"]
    prepared = manager.prepare_prompt_context(
        session_id=session_id, memory_mode=MemoryMode.ON, prompt="What happened?",
    )
    assert "TEMPORARY_ACTION_SENTINEL" in prepared.augmented_prompt
    assert "TEMPORARY_FINAL_SENTINEL" in prepared.augmented_prompt
    restarted = MemoryManager(manager.root_dir)
    prepared = restarted.prepare_prompt_context(
        session_id=session_id, memory_mode=MemoryMode.ON, prompt="What happened?",
    )
    assert "TEMPORARY_ACTION_SENTINEL" not in prepared.augmented_prompt
    assert "TEMPORARY_FINAL_SENTINEL" not in prepared.augmented_prompt


def test_request_close_is_ram_only_and_new_request_can_save(manager, monkeypatch):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    _start(manager, session_id)
    manager.set_session_mode(session_id, memory_mode=MemoryMode.OFF)
    manager.set_session_mode(session_id, memory_mode=MemoryMode.ON)

    def no_storage(*_args, **_kwargs):
        pytest.fail("request_closed must not read or write the database")

    with monkeypatch.context() as patch:
        patch.setattr(manager, "get_session", no_storage)
        patch.setattr(manager.store, "append_progress", no_storage)
        manager.record_progress(
            session_id=session_id, memory_mode=MemoryMode.ON, request_id="active",
            event_id="request_closed", content="",
        )

    assert manager._request_retention == {}
    _start(manager, session_id, request_id="fresh")
    _finish(manager, session_id, request_id="fresh")
    assert len(manager.store.list_messages(session_id)) == 2
    assert all(row["event_id"] != "request_closed"
               for row in manager.store.list_progress(session_id))


def test_delete_session_releases_active_retention_latches(manager):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    _start(manager, session_id)
    manager.delete_session(session_id)
    assert manager._request_retention == {}


def test_worker_captured_before_close_cannot_save_after_close(manager, monkeypatch):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    _start(manager, session_id)
    original = manager._effective_write_mode

    def close_before_deciding_mode(session_id, mode):
        # Simulate closure after the worker captures its lease but before it
        # decides whether to retain text. The captured reference must be revoked.
        manager.record_progress(
            session_id=session_id, memory_mode=mode, request_id="active",
            event_id="request_closed", content="",
        )
        return original(session_id, mode)

    monkeypatch.setattr(manager, "_effective_write_mode", close_before_deciding_mode)
    manager.record_interaction(
        session_id=session_id, memory_mode=MemoryMode.ON, request_id="active",
        user_prompt="Late worker", assistant_response="DO_NOT_SAVE_LATE", model_name="test",
    )
    assert manager.store.list_messages(session_id) == []
    assert manager._request_retention == {}


def test_mode_refresh_failure_cannot_erase_the_owner_temporary_choice(manager, monkeypatch):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    _start(manager, session_id)

    def failed_refresh(_session_id):
        raise RuntimeError("simulated refresh failure after mode update")

    with monkeypatch.context() as patch:
        patch.setattr(manager.store, "get_session", failed_refresh)
        with pytest.raises(RuntimeError, match="refresh failure"):
            manager.set_session_mode(session_id, memory_mode=MemoryMode.OFF)
    manager.set_session_mode(session_id, memory_mode=MemoryMode.ON)
    _finish(manager, session_id)
    assert manager.store.list_messages(session_id) == []
