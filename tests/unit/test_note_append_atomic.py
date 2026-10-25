"""Regression probes for acknowledged note appends and predecessor history."""

import asyncio
import concurrent.futures
import threading
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.manage_notes.handler import handle
from agent_host.memory.store import MemoryStore
from agent_host.memory.types import MemoryMode


@pytest.fixture
def stores(tmp_path):
    key = b"k" * 32
    root = tmp_path / "memory"
    return MemoryStore(root, master_key=key), MemoryStore(root, master_key=key)


def context(store, session_id):
    async def blocking(*, func, args=(), kwargs=None, **_):
        return await asyncio.to_thread(func, *args, **(kwargs or {}))

    async def resolve(_sid, note_id, *_args):
        return note_id

    return SimpleNamespace(
        memory_manager=store,
        session_id=session_id,
        db_timeout_seconds=5,
        request_id="fixture",
        method="fixture",
        run_blocking=blocking,
        resolve_note_id=resolve,
        execution_mode="direct",
        resolved_user_prompt="",
    )


@pytest.mark.asyncio
async def test_concurrent_appends_from_separate_stores_preserve_both_additions(stores):
    first, second = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    note = first.create_note(sid, title="Target", content="Original")
    nid = note["note_id"]
    contexts = [context(first, sid), context(second, sid)]
    barrier = asyncio.Barrier(2)

    for ctx in contexts:
        original = ctx.run_blocking

        async def gated(*, _blocking=original, **kwargs):
            result = await _blocking(**kwargs)
            if kwargs["label"] == "notes.fetch_target":
                await asyncio.wait_for(barrier.wait(), 3)
            return result

        ctx.run_blocking = gated

    results = await asyncio.wait_for(
        asyncio.gather(
            *(
                handle(ctx, {"action": "create", "target": nid, "content": addition})
                for ctx, addition in zip(contexts, ["Addition A", "Addition B"], strict=True)
            )
        ),
        5,
    )
    assert all(result["ok"] for result in results)
    content = first.get_note(sid, nid)["content"]
    assert content in {
        "Original\n\n---\n\nAddition A\n\n---\n\nAddition B",
        "Original\n\n---\n\nAddition B\n\n---\n\nAddition A",
    }
    versions = first.list_note_versions(sid, nid)
    assert len(versions) == 2
    assert {v["content"] for v in versions} in (
        {"Original", "Original\n\n---\n\nAddition A"},
        {"Original", "Original\n\n---\n\nAddition B"},
    )
    with first._db_connection() as conn:
        rows = conn.execute("SELECT content_enc FROM note_versions WHERE note_id = ?", (nid,))
        assert all("Original" not in row["content_enc"] for row in rows)


@pytest.mark.asyncio
async def test_deleted_target_returns_failure_instead_of_success_or_crash(stores):
    first, second = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    note = first.create_note(sid, title="Target", content="Original")
    nid = note["note_id"]
    ctx = context(first, sid)
    original = ctx.run_blocking

    async def delete_between_fetch_and_append(**kwargs):
        result = await original(**kwargs)
        if kwargs["label"] == "notes.fetch_target":
            assert second.delete_note(sid, nid)
        return result

    ctx.run_blocking = delete_between_fetch_and_append
    result = await handle(ctx, {"action": "create", "target": nid, "content": "Addition"})
    assert result["ok"] is False
    assert first.get_note(sid, nid) is None
    assert first.list_note_versions(sid, nid) == []


def test_append_does_not_replace_undecryptable_content(stores):
    first, _ = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    nid = first.create_note(sid, content="Original")["note_id"]
    with first._db_connection() as conn:
        conn.execute("UPDATE notes SET content_enc = ? WHERE note_id = ?", (b"broken", nid))
    assert first.append_note(sid, nid, content="Addition") is None
    with first._db_connection() as conn:
        row = conn.execute("SELECT content_enc FROM notes WHERE note_id = ?", (nid,)).fetchone()
        assert row["content_enc"] == b"broken"
    assert first.list_note_versions(sid, nid) == []


def test_failed_encryption_rolls_back_content_and_version(stores, monkeypatch):
    from agent_host.memory.crypto import CryptoBox

    first, _ = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    nid = first.create_note(sid, content="Original")["note_id"]
    encrypt = CryptoBox.encrypt_text

    def fail_addition(self, text, **kwargs):
        if "Addition" in text:
            raise RuntimeError("fixture encryption failure")
        return encrypt(self, text, **kwargs)

    monkeypatch.setattr(CryptoBox, "encrypt_text", fail_addition)
    with pytest.raises(RuntimeError, match="fixture encryption failure"):
        first.append_note(sid, nid, content="Addition")
    assert first.get_note(sid, nid)["content"] == "Original"
    assert first.list_note_versions(sid, nid) == []


@pytest.mark.parametrize(
    "existing,addition,expected",
    [
        ("", " Addition ", "Addition"),
        (" Original ", "", "Original"),
        ("Original", "Addition", "Original\n\n---\n\nAddition"),
    ],
)
def test_append_preserves_note_metadata_and_markdown_spacing(stores, existing, addition, expected):
    first, _ = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    original = first.create_note(sid, content=existing, title="Pinned", tab_order=3)
    nid = original["note_id"]
    first.update_note(sid, nid, is_pinned=True)
    updated = first.append_note(sid, nid, content=addition)
    assert updated["content"] == expected
    assert updated["title"] == "Pinned"
    assert updated["is_pinned"] is True
    assert updated["tab_order"] == 3
    assert updated["created_at"] == original["created_at"]


def test_manager_append_requires_session_and_keeps_cross_session_boundary(stores, monkeypatch):
    from agent_host.memory import manager as module

    first, _ = stores
    monkeypatch.setattr(module, "get_or_create_master_key", lambda: SimpleNamespace(raw=b"k" * 32))
    manager = module.MemoryManager(first.root_dir)
    sid = manager.create_session(title="Fixture").session_id
    other = manager.create_session(title="Other").session_id
    nid = manager.create_note(sid, content="Original")["note_id"]
    assert manager.append_note(sid, nid, content="Addition")["content"].endswith("Addition")
    assert manager.append_note(other, nid, content="Forbidden") is None
    with pytest.raises(ValueError, match="Unknown session"):
        manager.append_note("missing", nid, content="Forbidden")


def test_store_serializes_an_append_held_after_reading_the_old_content(stores, monkeypatch):
    from agent_host.memory.crypto import CryptoBox

    first, second = stores
    sid = first.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    nid = first.create_note(sid, content="Original")["note_id"]
    entered, release = threading.Event(), threading.Event()
    decrypt = CryptoBox.decrypt_text

    def pause_after_decryption(self, payload, aad=b""):
        text = decrypt(self, payload, aad=aad)
        if aad == nid.encode() and threading.current_thread().name == "append-First":
            entered.set()
            assert release.wait(5)
        return text

    def append(store, addition):
        threading.current_thread().name = "append-" + addition
        return store.append_note(sid, nid, content=addition)

    monkeypatch.setattr(CryptoBox, "decrypt_text", pause_after_decryption)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        a = pool.submit(append, first, "First")
        try:
            assert entered.wait(3)
            b = pool.submit(append, second, "Second")
            # A non-atomic implementation can finish B while A holds a stale
            # read, then overwrite B after release. Either schedule must retain B.
            try:
                b.result(timeout=0.3)
            except TimeoutError:
                pass
        finally:
            release.set()
        assert a.result(timeout=5) is not None
        assert b.result(timeout=5) is not None
    assert first.get_note(sid, nid)["content"] == "Original\n\n---\n\nFirst\n\n---\n\nSecond"
