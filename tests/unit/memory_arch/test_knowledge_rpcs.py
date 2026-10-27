"""M10 (spec §20.2, §21.1): the memory inspector's backend. UI-only knowledge.* RPCs answer only
the Mac app's own connection; the owner sees each memory's text, kind, trust and provenance,
current or not, and can forget (with undo), correct, make a preference, state one, and read a
memory's history. The real MemoryManager, KnowledgeService and arch.db."""

from __future__ import annotations

import asyncio
import base64
import json
import time
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.core.knowledge.knowledge import LEGACY_PREFIX, KnowledgeService
from agent_host.core.use_cases.manage_memory_arch import MemoryArchUseCases
from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


class _Embed:
    def embed_content(self, *, model, contents, config):
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.5] * 768) for _ in contents])


class _Client:
    def __init__(self, owner: bool = True) -> None:
        self.is_local_owner = owner
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def _call(handlers, method, params, *, owner=True):
    client = _Client(owner)
    asyncio.run(handlers[method](SimpleNamespace(id="rpc-1", params=params), client))
    reply = client.sent[-1]
    if "error" in reply:
        return reply
    return json.loads(reply["result"]["content"])


@pytest.fixture
def world(tmp_path, monkeypatch):
    from agent_host.composition import adopt_legacy_memories, govern_recall

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"r" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=_Embed())))
    store = ArchStore(tmp_path / "arch", key=b"k" * 32)
    clock = {"offset": 0}               # real time (legacy memories carry real times), movable
    knowledge = KnowledgeService(store, store, legacy=manager,
                                 clock_ms=lambda: time.time_ns() // 1_000_000 + clock["offset"])
    govern_recall(manager, knowledge)
    session = manager.create_session(title="Trips").session_id
    manager.record_interaction(session_id=session, memory_mode=MemoryMode.ON,
                               user_prompt="I prefer metric units for every trip plan.",
                               assistant_response="Noted.", model_name="m")
    adopt_legacy_memories(manager, knowledge)
    handlers = MemoryArchUseCases(manifests=None, knowledge=knowledge,
                                  session_title=lambda sid: "Trips" if sid == session else "")
    return manager, knowledge, handlers.handlers(), session, clock


def _preference(listing):
    return next(r for r in listing["records"] if r["kind"] == "owner_preference")


def test_a_paired_device_cant_read_or_change_memory(world):
    _, _, handlers, _, _ = world
    for method, params in (("knowledge.list", {}), ("knowledge.forget", {"id": "x"}),
                           ("knowledge.remember", {"text": "t"})):
        reply = _call(handlers, method, params, owner=False)
        assert reply["error"]["data"]["reason"] == "owner_auth_required"


def test_the_owner_sees_each_memory_with_its_text_kind_trust_and_provenance(world):
    _, _, handlers, session, _ = world
    listing = _call(handlers, "knowledge.list", {})
    pref = _preference(listing)
    assert pref["text"] == "I prefer metric units for every trip plan."   # legacy text, read through
    assert (pref["trust"], pref["owner_stated"], pref["state"]) == ("owner_stated", True, "active")
    assert pref["source"] == {"origin": "migration", "session_id": session,
                              "session_title": "Trips", "message_id": pref["source"]["message_id"]}
    assert pref["source"]["message_id"] and pref["id"].startswith(LEGACY_PREFIX)
    history = next(r for r in listing["records"] if r["kind"] == "inferred_note")
    assert history["trust"] == "assistant_inferred" and history["owner_stated"] is False


def test_forget_takes_effect_at_once_can_be_undone_then_is_purged(world):
    manager, _, handlers, session, clock = world
    pref = _preference(_call(handlers, "knowledge.list", {}))
    forgot = _call(handlers, "knowledge.forget", {"id": pref["id"]})
    assert forgot["record"]["state"] == "forgotten"
    assert forgot["undo_until_ms"] > time.time_ns() // 1_000_000
    assert pref["id"] not in {r["id"] for r in _call(handlers, "knowledge.list", {})["records"]}
    assert _call(handlers, "knowledge.undo_forget", {"id": pref["id"]})["record"]["state"] == \
        "active"
    _call(handlers, "knowledge.forget", {"id": pref["id"]})
    clock["offset"] += 31_000                                    # past the 30 s undo window
    _call(handlers, "knowledge.list", {})                        # listing purges what expired
    memory_id = pref["id"][len(LEGACY_PREFIX):]
    assert memory_id not in {m.memory_id for m in manager.store.list_session_memories(session)}
    undo = _call(handlers, "knowledge.undo_forget", {"id": pref["id"]})
    assert undo["error"]["data"]["reason"] == "expired"


def test_correcting_supersedes_and_history_keeps_both(world):
    _, _, handlers, _, _ = world
    pref = _preference(_call(handlers, "knowledge.list", {}))
    fixed = _call(handlers, "knowledge.correct",
                  {"id": pref["id"], "text": "I prefer metric units, but miles for running."})
    assert fixed["record"]["text"] == "I prefer metric units, but miles for running."
    assert fixed["record"]["trust"] == "owner_stated" and fixed["superseded"] == pref["id"]
    versions = _call(handlers, "knowledge.history", {"id": fixed["record"]["id"]})["versions"]
    assert [v["state"] for v in versions] == ["active", "superseded"]
    everything = _call(handlers, "knowledge.list", {"include_inactive": True})["records"]
    assert next(r for r in everything if r["id"] == pref["id"])["superseded_by"] == \
        fixed["record"]["id"]


def test_only_the_owner_makes_a_preference(world):
    _, _, handlers, _, _ = world
    note = next(r for r in _call(handlers, "knowledge.list", {})["records"]
                if r["kind"] == "inferred_note")
    made = _call(handlers, "knowledge.make_preference", {"id": note["id"]})["record"]
    assert (made["kind"], made["trust"]) == ("owner_preference", "owner_approved")
    stated = _call(handlers, "knowledge.remember",
                   {"text": "Answer in British English.", "kind": "preference"})["record"]
    assert (stated["kind"], stated["trust"], stated["source"]["origin"]) == (
        "owner_preference", "owner_stated", "owner")
    bad = _call(handlers, "knowledge.remember", {"text": "", "kind": "preference"})
    assert bad["error"]["data"]["reason"] == "invalid_params"
    other = _call(handlers, "knowledge.list", {"scope": "project:elsewhere"})
    assert stated["id"] in {r["id"] for r in other["records"]}   # general reads into a project


def test_every_memory_shows_its_project_and_changes_touch_only_that_copy(world):
    _, knowledge, _, _, _ = world
    from agent_host.contracts.types.memory_arch import Provenance, RecordKind, TrustClass

    in_a = knowledge.remember(kind=RecordKind.OWNER_PREFERENCE, scope="project:a",
                              text="Use the ledger template.", trust=TrustClass.OWNER_STATED,
                              provenance=Provenance("owner"))
    handlers = MemoryArchUseCases(
        manifests=None, knowledge=knowledge,
        projects=lambda: [("a", "Ledger App"), ("b", "Garden")]).handlers()
    everything = _call(handlers, "knowledge.list", {"scope": "all"})
    assert everything["projects"] == [{"id": "a", "name": "Ledger App"},
                                      {"id": "b", "name": "Garden"}]
    by_id = {r["id"]: r for r in everything["records"]}
    assert by_id[in_a.record_id]["project"] == {"id": "a", "name": "Ledger App"}
    general = [r for r in everything["records"] if r["scope"] == "general"]
    assert general and all(r["project"] == {"id": "", "name": ""} for r in general)
    assert len(everything["records"]) == len(by_id)                 # general listed once
    # Another project can't touch A's copy; A's own scope can.
    other = _call(handlers, "knowledge.forget", {"id": in_a.record_id, "scope": "project:b"})
    assert other["error"]["data"]["reason"] == "not_found"
    mine = _call(handlers, "knowledge.forget", {"id": in_a.record_id, "scope": "project:a"})
    assert mine["record"]["state"] == "forgotten" and mine["record"]["scope"] == "project:a"
    added = _call(handlers, "knowledge.remember", {"text": "Round to cents.", "kind": "preference",
                                                   "scope": "project:b"})["record"]
    assert added["scope"] == "project:b" and added["project"]["name"] == "Garden"
