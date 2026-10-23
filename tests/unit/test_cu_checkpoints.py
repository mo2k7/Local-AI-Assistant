import json
import os

import pytest

from agent_host.adapters.computer_checkpoints import EncryptedComputerCheckpoints
from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.crypto import CryptoBox
from agent_host.computer_use.live_session import LiveSession
from tests.unit.cu_live_fakes import Harness, act, done, screen


@pytest.fixture
def store(tmp_path):
    return EncryptedComputerCheckpoints(tmp_path / "progress", CryptoBox(os.urandom(32)))


def test_encrypted_roundtrip_and_cross_task_binding(store):
    a, b = "a" * 32, "b" * 32
    store.save(a, {"task": "private task"})
    assert store.load(a) == {"task": "private task"}
    data = (store._root / (a + ".enc")).read_bytes()
    assert b"private task" not in data
    (store._root / (b + ".enc")).write_bytes(data)
    (store._root / (b + ".enc")).chmod(0o600)
    with pytest.raises(AdapterError):
        store.load(b)


@pytest.mark.parametrize("name", ["../bad", "/tmp/bad", "a" * 33, "z" * 32])
def test_checkpoint_paths_are_not_user_selectable(store, name):
    with pytest.raises(AdapterError):
        store.save(name, {})


def test_corruption_symlink_and_expiry_fail_closed(store, monkeypatch, tmp_path):
    key = "a" * 32
    store.save(key, {})
    file = store._root / (key + ".enc")
    file.write_text("broken")
    with pytest.raises(AdapterError):
        store.load(key)
    file.unlink()
    file.symlink_to(tmp_path / "secret")
    with pytest.raises(AdapterError):
        store.load(key)
    file.unlink()
    store.save(key, {})
    import agent_host.adapters.computer_checkpoints as module

    now = module.time.time()
    monkeypatch.setattr(module.time, "time", lambda: now + store.TTL_SECONDS + 1)
    with pytest.raises(AdapterError):
        store.load(key)


def test_interrupted_atomic_write_keeps_old_checkpoint(store, monkeypatch):
    key = "a" * 32
    store.save(key, {"step": 1})

    def fail(*args, **kwargs):
        raise OSError("test interrupted rename")

    monkeypatch.setattr(os, "replace", fail)
    with pytest.raises(AdapterError):
        store.save(key, {"step": 2})
    assert store.load(key) == {"step": 1}
    assert len(list(store._root.iterdir())) == 1


def attach(h, store, resume_id=None):
    h.session = LiveSession(
        h.reasoner,
        h.screen,
        h.actuator,
        h.ui,
        h.guard,
        h.prompt,
        h.audit,
        h.session._policy,
        checkpoints=store,
        resume_id=resume_id,
    )


@pytest.mark.asyncio
async def test_live_progress_survives_budget_and_resumes_without_grants(store):
    from agent_host.computer_use.types import SessionPolicy

    h = Harness(
        [act("set_plan", steps=["Finish reading"]), done()],
        [screen()],
        policy=SessionPolicy(settle_ms=0, max_model_calls=1),
    )
    attach(h, store)
    result = await h.run("Read the document")
    assert not result.ok and result.checkpoint_id
    raw = store.load(result.checkpoint_id)
    assert "Finish reading" in json.dumps(raw)
    assert "allowed" not in raw and "screen" not in raw
    again = Harness([done(), done(), done()], [screen()])
    attach(again, store, result.checkpoint_id)
    resumed = await again.run("Read the document")
    assert not resumed.ok and resumed.verified == "partial"
    assert 'Not finished: "Finish reading"' in resumed.error
    assert resumed.error.startswith("Stopped: the agent kept calling done")
    assert again.actuator.payloads == []


@pytest.mark.asyncio
async def test_resume_cannot_substitute_task_or_replay_inflight_action(store):
    h = Harness([done()], [screen()])
    attach(h, store)
    result = await h.run("Original task")
    assert result.ok
    again = Harness([done()], [screen()])
    attach(again, store, result.checkpoint_id)
    assert not (await again.run("Different task")).ok
    data = store.load(result.checkpoint_id)
    data["in_flight"] = True
    store.save(result.checkpoint_id, data)
    again = Harness([done()], [screen()])
    attach(again, store, result.checkpoint_id)
    assert "uncertain" in (await again.run("Original task")).error.lower()
    assert not again.actuator.payloads


@pytest.mark.asyncio
async def test_resumed_denial_blocks_nearby_reworded_canvas_click(store):
    state = screen(tier="canvas")
    h = Harness(
        [act("click", x=100, y=100, why_coordinates="canvas"), done()], [state], decisions=["deny"]
    )
    attach(h, store)
    saved = await h.run("Inspect drawing")
    assert saved.ok and saved.checkpoint_id and len(h.prompt.asked) == 1
    again = Harness(
        [act("right_click", x=103, y=100, why_coordinates="canvas"), done()],
        [state],
        decisions=["once"],
    )
    attach(again, store, saved.checkpoint_id)
    await again.run("Inspect drawing")
    assert not again.actuator.payloads and not again.prompt.asked


@pytest.mark.asyncio
async def test_saved_task_allowance_does_not_authorize_resumed_navigation(store):
    state = screen(app="Safari", bundle="com.apple.Safari", url="https://example.com/")
    steps = [act("navigate", url="https://example.com/article?q=reference"), done()]
    h = Harness(steps, [state], decisions=["task"])
    attach(h, store)
    saved = await h.run("Read article")
    assert saved.ok and len(h.actuator.payloads) == 1
    again = Harness(steps, [state], decisions=["deny"])
    attach(again, store, saved.checkpoint_id)
    await again.run("Read article")
    assert len(again.prompt.asked) == 1 and not again.actuator.payloads
