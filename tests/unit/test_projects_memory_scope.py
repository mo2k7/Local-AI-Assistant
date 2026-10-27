"""Projects (Session 4): a project's memory is private.

A chat in project A reads and writes A's memory, plus only the owner's general preferences and
profile facts. A normal chat reads and writes general only. Nothing ever reads another project.
A session's project is part of its signed row, so moving a chat can't be forged in the database.
"""

from __future__ import annotations

import base64
import sqlite3

import pytest

from agent_host.memory.crypto import compute_hmac
from agent_host.memory.manager import MemoryManager
from agent_host.memory.store import MemoryStoreError
from agent_host.memory.types import MemoryKind, MemoryMode


class _Embeddings:
    model_name = "custom"

    def embed(self, *_args, **_kwargs):
        return tuple([0.1] * 8)


@pytest.fixture
def manager(tmp_path, monkeypatch) -> MemoryManager:
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"p" * 32).decode("ascii"))
    memory = MemoryManager(tmp_path / "memory")
    memory.set_embedding_service(_Embeddings())
    return memory


def _remember(manager: MemoryManager, session_id: str, kind: MemoryKind, key: str, content: str) -> None:
    manager.store.upsert_semantic_memory(
        session_id, kind=kind, fact_key=key, content=content, confidence=0.9,
        source_message_id=f"m-{key}", trust_flags=(), policy_flags=(),
        embedding_service=manager._embedding_service,  # noqa: SLF001 - the manager's own service
    )


def _recalled(manager: MemoryManager, session_id: str) -> set[str]:
    hits = manager._retrieve_semantic_hits(session_id=session_id, query="quarterly report deadline")  # noqa: SLF001
    return {hit.content for hit in hits}


# ---- the signed session row ---------------------------------------------------------------


def test_a_session_keeps_its_project_across_reloads(manager: MemoryManager) -> None:
    session = manager.create_session(title="Plan Q3", project_id="ledger-app")
    assert session.project_id == "ledger-app"
    assert manager.get_session(session.session_id).project_id == "ledger-app"
    assert [s.project_id for s in manager.list_sessions() if s.session_id == session.session_id] == ["ledger-app"]
    normal = manager.create_session(title="Groceries")
    assert manager.get_session(normal.session_id).project_id is None


def test_an_old_rows_signature_is_unchanged(manager: MemoryManager) -> None:
    store = manager.store
    expected = compute_hmac(store._master_key, "s-1|Title|on|12.5")  # noqa: SLF001
    assert store._compute_session_hmac(session_id="s-1", title="Title", memory_mode="on",  # noqa: SLF001
                                       updated_at=12.5) == expected
    assert store._compute_session_hmac(session_id="s-1", title="Title", memory_mode="on",  # noqa: SLF001
                                       updated_at=12.5, project_id="ledger-app") != expected


def test_moving_a_chat_re_signs_it_and_every_other_change_keeps_its_project(manager: MemoryManager) -> None:
    session = manager.create_session(title="Draft", project_id="ledger-app")
    moved = manager.set_session_project(session.session_id, project_id="thesis")
    assert moved.project_id == "thesis"
    manager.rename_session(session.session_id, title="Draft v2")
    manager.set_session_mode(session.session_id, memory_mode=MemoryMode.EPHEMERAL)
    reloaded = manager.get_session(session.session_id)
    assert (reloaded.title, reloaded.memory_mode, reloaded.project_id) == ("Draft v2", MemoryMode.EPHEMERAL, "thesis")
    out = manager.set_session_project(session.session_id, project_id=None)
    assert out.project_id is None
    assert manager.get_session(session.session_id).project_id is None


def test_a_project_set_in_the_database_without_the_key_is_refused(manager: MemoryManager) -> None:
    session = manager.create_session(title="Groceries")
    with sqlite3.connect(manager.store.db_path) as conn:
        conn.execute("UPDATE sessions SET project_id = 'ledger-app' WHERE session_id = ?", (session.session_id,))
    with pytest.raises(MemoryStoreError, match="HMAC"):
        manager.store.get_session(session.session_id)


def test_moving_to_an_invalid_project_is_refused(manager: MemoryManager) -> None:
    session = manager.create_session(title="Draft")
    with pytest.raises(ValueError):
        manager.set_session_project(session.session_id, project_id="../other")
    with pytest.raises(ValueError):
        manager.create_session(title="x", project_id="general")


# ---- isolation ----------------------------------------------------------------------------


@pytest.fixture
def three_scopes(manager: MemoryManager) -> dict[str, str]:
    a = manager.create_session(title="A chat", project_id="ledger-app").session_id
    a2 = manager.create_session(title="A other chat", project_id="ledger-app").session_id
    b = manager.create_session(title="B chat", project_id="thesis").session_id
    g = manager.create_session(title="Normal chat").session_id
    _remember(manager, a2, MemoryKind.TASK_STATE, "a-fact", "A: quarterly report deadline is Friday")
    _remember(manager, b, MemoryKind.TASK_STATE, "b-fact", "B: quarterly report deadline is chapter 3")
    _remember(manager, b, MemoryKind.PREFERENCE, "b-pref", "B: prefers footnotes for the quarterly report deadline")
    _remember(manager, g, MemoryKind.PREFERENCE, "g-pref", "G: prefers short answers about any quarterly report deadline")
    _remember(manager, g, MemoryKind.TASK_STATE, "g-task", "G: groceries quarterly report deadline list")
    return {"a": a, "b": b, "g": g}


def test_a_project_chat_sees_its_project_and_only_the_owners_general_preferences(
    manager: MemoryManager, three_scopes: dict[str, str],
) -> None:
    assert _recalled(manager, three_scopes["a"]) == {
        "A: quarterly report deadline is Friday",
        "G: prefers short answers about any quarterly report deadline",
    }


def test_another_project_never_sees_project_a(manager: MemoryManager, three_scopes: dict[str, str]) -> None:
    recalled = _recalled(manager, three_scopes["b"])
    assert not any(text.startswith("A:") for text in recalled)
    assert "B: quarterly report deadline is chapter 3" in recalled
    assert "G: groceries quarterly report deadline list" not in recalled


def test_a_normal_chat_sees_general_only(manager: MemoryManager, three_scopes: dict[str, str]) -> None:
    assert _recalled(manager, three_scopes["g"]) == {
        "G: prefers short answers about any quarterly report deadline",
        "G: groceries quarterly report deadline list",
    }


def test_the_store_filters_candidates_by_scope_before_ranking(
    manager: MemoryManager, three_scopes: dict[str, str],
) -> None:
    from agent_host.contracts.types.projects import GENERAL_SCOPE, MemoryScope
    rows = manager.store.semantic_index_candidates(limit=50, scope=MemoryScope("ledger-app"))
    sessions = {row["session_id"] for row in rows}
    assert three_scopes["b"] not in sessions
    kinds_from_general = {row["kind"] for row in rows if row["session_id"] == three_scopes["g"]}
    assert kinds_from_general == {"preference"}
    general_rows = manager.store.semantic_index_candidates(limit=50, scope=GENERAL_SCOPE)
    assert {row["session_id"] for row in general_rows} == {three_scopes["g"]}


def test_a_forged_scope_row_is_still_filtered_by_the_signed_session(
    manager: MemoryManager, three_scopes: dict[str, str],
) -> None:
    # Someone edits the raw column so project B's chat looks like it belongs to A: the SQL
    # prefilter would let it through, but the signed row doesn't match, so nothing of B's is read.
    with sqlite3.connect(manager.store.db_path) as conn:
        conn.execute("UPDATE sessions SET project_id = 'ledger-app' WHERE session_id = ?", (three_scopes["b"],))
    recalled = _recalled(manager, three_scopes["a"])
    assert not any(text.startswith("B:") for text in recalled)


def test_moving_a_chat_moves_what_it_taught_and_nothing_else(manager: MemoryManager) -> None:
    chat = manager.create_session(title="Chat", project_id="ledger-app").session_id
    _remember(manager, chat, MemoryKind.TASK_STATE, "before", "A: quarterly report deadline moved")
    reader_b = manager.create_session(title="B reader", project_id="thesis").session_id
    assert "A: quarterly report deadline moved" not in _recalled(manager, reader_b)
    # Memory belongs to the chat that taught it: moving the chat (deliberately, by the owner)
    # takes it along, and the project it left can't read it any more.
    manager.set_session_project(chat, project_id="thesis")
    assert "A: quarterly report deadline moved" in _recalled(manager, reader_b)
    reader_a = manager.create_session(title="A reader", project_id="ledger-app").session_id
    assert "A: quarterly report deadline moved" not in _recalled(manager, reader_a)


def test_a_move_tells_the_memory_layers_once_after_it_commits(manager: MemoryManager) -> None:
    moves: list[tuple[str, str, str]] = []
    manager.set_session_move_listener(lambda *move: moves.append(move))
    chat = manager.create_session(title="Chat", project_id="ledger-app").session_id
    manager.set_session_project(chat, project_id="thesis")
    manager.set_session_project(chat, project_id="thesis")  # no change: no call
    manager.set_session_project(chat, project_id=None)
    assert moves == [(chat, "project:ledger-app", "project:thesis"), (chat, "project:thesis", "general")]


def test_a_failing_listener_never_undoes_the_move(manager: MemoryManager) -> None:
    def broken(*_move):
        raise RuntimeError("layer down")
    manager.set_session_move_listener(broken)
    chat = manager.create_session(title="Chat").session_id
    assert manager.set_session_project(chat, project_id="thesis").project_id == "thesis"
    assert manager.get_session(chat).project_id == "thesis"


def test_the_public_read_rule(manager: MemoryManager) -> None:
    from agent_host.contracts.types.projects import GENERAL_SCOPE, MemoryScope
    a, b = MemoryScope("ledger-app"), MemoryScope("thesis")
    assert MemoryManager.scope_may_read(a, a, MemoryKind.TASK_STATE)
    assert MemoryManager.scope_may_read(a, GENERAL_SCOPE, MemoryKind.PREFERENCE)
    assert not MemoryManager.scope_may_read(a, GENERAL_SCOPE, MemoryKind.TASK_STATE)
    assert not MemoryManager.scope_may_read(a, b, MemoryKind.PREFERENCE)
    assert not MemoryManager.scope_may_read(GENERAL_SCOPE, a, MemoryKind.PREFERENCE)
    assert not MemoryManager.scope_may_read(a, None, MemoryKind.PREFERENCE)


def test_an_older_store_migrates_with_every_session_kept(tmp_path, monkeypatch) -> None:
    """A store from before Projects: no project_id column, rows signed with the original payload,
    messages and memory in place. Reopening adds the column and loses nothing."""
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"m" * 32).decode("ascii"))
    root = tmp_path / "memory"
    old = MemoryManager(root)
    old.set_embedding_service(_Embeddings())
    ids = []
    for index in range(25):
        session = old.create_session(title=f"Old chat {index}")
        old.store.append_message(session.session_id, role="user", content=f"note {index}", message_key="k")
        ids.append(session.session_id)
    _remember(old, ids[0], MemoryKind.PREFERENCE, "pref", "prefers quarterly report deadline summaries")
    with sqlite3.connect(old.store.db_path) as conn:
        conn.execute("ALTER TABLE sessions DROP COLUMN project_id")
        columns = {row[1] for row in conn.execute("PRAGMA table_info(sessions)")}
    assert "project_id" not in columns  # exactly an older store's shape

    reopened = MemoryManager(root)
    reopened.set_embedding_service(_Embeddings())
    listed = {s.session_id: s for s in reopened.list_sessions(limit=0)}
    assert set(ids) <= set(listed)
    assert all(listed[i].project_id is None for i in ids)                    # every old chat is a normal chat
    assert all(reopened.get_session(i).title == f"Old chat {n}" for n, i in enumerate(ids))
    assert [m.content for m in reopened.store.list_messages(ids[3])] == ["note 3"]
    with sqlite3.connect(reopened.store.db_path) as conn:
        assert "project_id" in {row[1] for row in conn.execute("PRAGMA table_info(sessions)")}
    # General memory still reaches normal chats, and an old chat can join a project.
    assert "prefers quarterly report deadline summaries" in _recalled(reopened, ids[1])
    moved = reopened.set_session_project(ids[2], project_id="ledger-app")
    assert moved.project_id == "ledger-app" and reopened.get_session(ids[2]).project_id == "ledger-app"


def test_a_realistic_older_store_keeps_every_count(tmp_path, monkeypatch) -> None:
    """Several workspaces' worth of chats, each with messages and memories, from before Projects:
    every count (chats, messages, memories) is the same after the migration."""
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"c" * 32).decode("ascii"))
    root = tmp_path / "memory"
    old = MemoryManager(root)
    old.set_embedding_service(_Embeddings())
    for workspace in ("ledger", "thesis", "recipes", "taxes"):
        for chat in range(6):
            session = old.create_session(title=f"{workspace} chat {chat}")
            for turn in range(4):
                old.store.append_message(session.session_id, role="user" if turn % 2 == 0 else "assistant",
                                         content=f"{workspace} {chat} turn {turn}", message_key=f"k{turn}")
            _remember(old, session.session_id, MemoryKind.TASK_STATE, f"{workspace}-{chat}",
                      f"{workspace} quarterly report deadline {chat}")

    def counts(manager: MemoryManager) -> tuple[int, int, int]:
        sessions = manager.list_sessions(limit=0)
        messages = sum(len(manager.store.list_messages(s.session_id)) for s in sessions)
        memories = sum(len(manager.store.list_session_memories(s.session_id)) for s in sessions)
        return len(sessions), messages, memories

    before = counts(old)
    with sqlite3.connect(old.store.db_path) as conn:
        conn.execute("ALTER TABLE sessions DROP COLUMN project_id")
    after_manager = MemoryManager(root)
    after_manager.set_embedding_service(_Embeddings())
    assert before == (24, 96, 24)
    assert counts(after_manager) == before
    assert all(s.project_id is None for s in after_manager.list_sessions(limit=0))
