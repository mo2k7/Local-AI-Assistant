"""The M0 slice wired into the app: manifests stored per prompt, the UI-only context.manifest
RPC, the selected model's context limit, and the composition root."""

from __future__ import annotations

import asyncio
import base64
import json
import stat
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.composition import MemoryArchServices, build_memory_architecture
from agent_host.config import Config
from agent_host.core.knowledge.manifests import ManifestLog, manifest_wire
from agent_host.core.use_cases.manage_memory_arch import MemoryArchUseCases
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


@pytest.fixture
def manager(tmp_path, monkeypatch) -> MemoryManager:
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"w" * 32).decode())
    return MemoryManager(tmp_path / "memory")


def _manifest(manager: MemoryManager, prompt: str = "hello"):
    session = manager.create_session(memory_mode=MemoryMode.ON)
    return manager.prepare_prompt_context(session_id=session.session_id, prompt=prompt,
                                          memory_mode=MemoryMode.ON).manifest


def test_a_manifest_round_trips_through_the_encrypted_store(manager, tmp_path):
    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    log = ManifestLog(store, store)
    manifest = _manifest(manager, "Sort my receipts by vendor")
    log.record("req-1", "s1", manifest)            # no running loop: written inline
    assert log.get_any_scope("req-1") == manifest
    store.checkpoint_wal()
    raw = (tmp_path / "arch" / "arch.db").read_bytes()
    assert b"Sort my receipts" not in raw and b"memory_policy" not in raw


def test_the_index_is_bounded_and_old_manifests_are_forgotten(manager, tmp_path):
    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    log = ManifestLog(store, store, max_kept=3)
    manifests = [_manifest(manager, f"prompt {n}") for n in range(5)]
    for n, manifest in enumerate(manifests):
        log.write(f"req-{n}", "s", manifest)
    assert log.get_any_scope("req-0") is None and log.get_any_scope("req-1") is None
    assert log.get_any_scope("req-4") == manifests[4]


def test_manifest_wire_counts_reasons_and_never_carries_text(manager):
    wire = manifest_wire(_manifest(manager, "secret plan: move to Lisbon"))
    assert wire["by_reason"] == {"mandatory_instruction": 2}
    assert wire["omitted"] == [{"label": "session_note", "why": "empty_note"}]
    assert wire["coverage"] == "partial"     # no embedding service in this test: a declared gap
    assert "Lisbon" not in json.dumps(wire)


class _Client:
    def __init__(self) -> None:
        self.sent: list[dict] = []
        self.is_local_owner = True

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def _call(handler, params) -> dict:
    client = _Client()
    asyncio.run(handler(SimpleNamespace(id="rpc-1", params=params), client))
    return client.sent[-1]


def test_context_manifest_rpc_replies_and_refuses_bad_params(manager, tmp_path):
    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    log = ManifestLog(store, store)
    log.write("req-9", "s", _manifest(manager))
    handler = MemoryArchUseCases(manifests=log).handlers()["context.manifest"]
    reply = _call(handler, {"request_id": "req-9"})
    body = json.loads(reply["result"]["content"])
    assert body["request_id"] == "req-9" and body["manifest"]["items"] == 2
    assert _call(handler, {"request_id": ""})["error"]["data"]["reason"] == "invalid_params"
    assert _call(handler, {"request_id": "nope"})["error"]["data"]["reason"] == "not_found"
    unavailable = MemoryArchUseCases(manifests=None).handlers()["context.manifest"]
    assert _call(unavailable, {"request_id": "x"})["error"]["data"]["reason"] == "store_unavailable"


def test_the_context_limit_comes_from_the_cached_catalog_never_a_fetch():
    gemini = SimpleNamespace(model_name="gemini-3.6-flash", _cached_models=[
        {"name": "gemini-3.6-flash", "input_token_limit": 1_048_576, "output_token_limit": 65_536}],
        list_models=lambda **_: pytest.fail("no network on the prompt path"))
    services = MemoryArchServices(store=None, gemini_client=gemini)
    assert services.input_limit(None) == 1_048_576
    assert services.input_limit("models/gemini-3.6-flash") == 1_048_576
    assert services.input_limit("gemini-9-ultra") is None     # unknown: no limit is invented
    services.record_manifest("r", "s", object())               # no store: a no-op, never raises


def test_the_composition_root_opens_arch_db_and_wires_everything(manager, tmp_path):
    registered: dict[str, object] = {}
    server = SimpleNamespace(register_handler=lambda name, fn: registered.__setitem__(name, fn))
    orchestrator = SimpleNamespace(set_memory_arch=lambda services: setattr(
        orchestrator, "services", services))
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    services = build_memory_architecture(config=config, memory=manager,
                                         orchestrator=orchestrator,
                                         gemini=SimpleNamespace(model_name=""), server=server)
    assert orchestrator.services is services and services.manifests is not None
    assert set(registered) == {"context.manifest", "context.compact", "arch.flags",
                               "arch.flags_set", "knowledge.list", "knowledge.history",
                               "knowledge.forget", "knowledge.undo_forget", "knowledge.correct",
                               "knowledge.make_preference", "knowledge.remember"}
    db = Path(manager.root_dir) / "arch.db"
    assert db.exists() and stat.S_IMODE(db.stat().st_mode) == 0o600
    # The key is the memory master key's own purpose key: a second open reads the same data.
    services.record_manifest("req-a", "s", _manifest(manager))
    again = ArchStore(manager.root_dir, key=manager.store.purpose_key("memory-arch"))
    assert ManifestLog(again, again).get_any_scope("req-a") is not None


def test_a_paired_device_cannot_read_context_manifests(manager, tmp_path):
    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    log = ManifestLog(store, store)
    log.write("req-9", "s", _manifest(manager))
    handler = MemoryArchUseCases(manifests=log).handlers()["context.manifest"]
    device = _Client()
    device.is_local_owner = False
    asyncio.run(handler(SimpleNamespace(id="rpc-2", params={"request_id": "req-9"}), device))
    assert device.sent[-1]["error"]["data"]["reason"] == "owner_auth_required"


def test_the_composition_root_registers_the_artifact_tool_and_executor_hooks(manager):
    from agent_host.tools.executor import ToolExecutor

    executor = ToolExecutor()
    server = SimpleNamespace(register_handler=lambda name, fn: None)
    orchestrator = SimpleNamespace(set_memory_arch=lambda services: None)
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    services = build_memory_architecture(config=config, memory=manager, orchestrator=orchestrator,
                                         gemini=SimpleNamespace(model_name="gemini-3.6-flash"),
                                         server=server, tools=executor)
    assert "artifact" in executor.list_plugins()
    assert executor._hooks is not None and services.artifacts is not None
    from agent_host.adapters.tools.manage_notes import handler
    assert handler._ARTIFACT_RENDERER is not None
    handler.set_note_artifact_renderer(None)


def test_flags_rpc_lists_and_sets_and_env_forces_off(manager, tmp_path, monkeypatch):
    from agent_host.core.knowledge.flags import ArchFlags

    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    applied: list[tuple[str, bool]] = []
    flags = ArchFlags(store, env={"AI_AGENT_ARCH_DISABLE": "procedures"})
    uc = MemoryArchUseCases(manifests=None, flags=flags,
                            on_flag=lambda n, v: applied.append((n, v)))
    listing = json.loads(_call(uc.handlers()["arch.flags"], {})["result"]["content"])
    by_name = {f["name"]: f for f in listing["flags"]}
    assert by_name["procedures"]["enabled"] is False and by_name["procedures"]["forced_off"]
    assert by_name["structured_context"]["enabled"] is True
    reply = _call(uc.handlers()["arch.flags_set"], {"name": "semantic_reuse", "enabled": False})
    assert {f["name"]: f["enabled"] for f in json.loads(reply["result"]["content"])["flags"]}[
        "semantic_reuse"] is False
    assert applied == [("semantic_reuse", False)]
    assert ArchFlags(store, env={}).enabled("semantic_reuse") is False      # persisted
    bad = _call(uc.handlers()["arch.flags_set"], {"name": "x", "enabled": True})
    assert bad["error"]["data"]["reason"] == "invalid_params"
    flags.trip("adaptive_compaction", "validation kept failing")
    assert flags.enabled("adaptive_compaction") is False


def test_optimizations_not_built_yet_read_off_and_cannot_be_turned_on(tmp_path):
    """No flag may claim an optimization that isn't running (honest labels): explicit provider
    caching and prefix scheduling have no code path yet, so they read off and say why."""
    from agent_host.core.knowledge.flags import ArchFlags

    store = ArchStore(tmp_path / "arch", key=b"x" * 32)
    flags = ArchFlags(store, env={})
    by_name = {f["name"]: f for f in flags.snapshot()}
    not_built = {"provider_caching", "prefix_scheduling"}
    for name in not_built:
        flag = by_name[name]
        assert (flag["available"], flag["enabled"], flag["default"]) == (False, False, False)
        assert "isn't built yet" in flag["why"]
        assert flags.enabled(name) is False
        with pytest.raises(ValueError, match="isn't built yet"):
            flags.set(name, True)
        flags.set(name, False)                                   # turning it off is harmless
    assert all(f["available"] for name, f in by_name.items() if name not in not_built)
    store.put_doc("arch-flags", {"prefix_scheduling": True})     # a value stored by any build
    assert ArchFlags(store, env={}).enabled("prefix_scheduling") is False
    uc = MemoryArchUseCases(manifests=None, flags=flags, on_flag=None)
    refused = _call(uc.handlers()["arch.flags_set"], {"name": "provider_caching",
                                                      "enabled": True})
    assert refused["error"]["data"]["reason"] == "invalid_params"


def _forcing_services(outcome_name: str = "KEEP") -> MemoryArchServices:
    from agent_host.contracts.types.memory_arch import CompactionOutcome
    from agent_host.core.knowledge.flags import ArchFlags

    services = MemoryArchServices(store=None, gemini_client=SimpleNamespace(
        model_name="gemini-3.6-flash"))
    services.flags = ArchFlags(None, env={})
    decision = SimpleNamespace(committed=False, outcome=CompactionOutcome[outcome_name],
                               archived=())
    services.compactor = SimpleNamespace(compact_context=lambda request: SimpleNamespace(
        history=request.history, decision=decision))
    return services


@pytest.mark.parametrize("outcome, reason, rearmed", [
    ("KEEP", "nothing_finished", False),
    ("CANNOT_VALIDATE", "kept_original", False),
    ("DEFER", None, True),               # a race or a pending call: tried again next step
])
def test_compact_now_says_why_nothing_was_stored_or_tries_again(outcome, reason, rearmed):
    services = _forcing_services(outcome)
    services.request_compaction("r1")
    assert asyncio.run(services.compact("r1", [], "gemini-3.6-flash")) is None
    assert services.forced_skip("r1") == reason
    assert services.forced_skip("r1") is None                  # said once
    assert ("r1" in services.forced) is rearmed
    services.forced.clear()                                     # automatic, not asked for:
    assert asyncio.run(services.compact("r2", [], "gemini-3.6-flash")) is None
    assert services.forced_skip("r2") is None                   # it stays quiet


def test_compact_now_in_a_temporary_chat_or_with_compaction_off_says_so():
    from agent_host.contracts.types.accounting import (
        PromptIdentity, bind_prompt_identity, reset_prompt_identity,
    )

    services = _forcing_services()
    services.request_compaction("r1")
    token = bind_prompt_identity(PromptIdentity("s1", "gemini-3.6-flash", memory_mode="off"))
    try:
        assert asyncio.run(services.compact("r1", [], "gemini-3.6-flash")) is None
    finally:
        reset_prompt_identity(token)
    assert services.forced_skip("r1") == "temporary_chat"
    assert "r1" not in services.forced         # used up: it never fires later by surprise
    services.flags.set("adaptive_compaction", False)
    services.request_compaction("r2")
    assert asyncio.run(services.compact("r2", [], "gemini-3.6-flash")) is None
    assert services.forced_skip("r2") == "turned_off" and "r2" not in services.forced


def test_compact_now_on_a_running_task_is_refused_while_compaction_is_off():
    from agent_host.core.knowledge.flags import ArchFlags

    flags = ArchFlags(None, env={"AI_AGENT_ARCH_DISABLE": "adaptive_compaction"})
    asked: list[str] = []
    uc = MemoryArchUseCases(manifests=None, flags=flags, on_flag=None,
                            compact_running=asked.append, fresh_window=lambda _s: True)
    refused = _call(uc.handlers()["context.compact"], {"request_id": "req-1"})
    assert refused["error"]["data"]["reason"] == "capability_missing"   # D-24 stable set
    assert refused["error"]["message"] == "Compaction is turned off right now."
    assert asked == []
    chat = json.loads(_call(uc.handlers()["context.compact"], {"session_id": "s-1"})[
        "result"]["content"])
    assert chat["where"] == "chat"     # a fresh window archives nothing: still allowed


def test_compact_now_schedules_a_running_task_or_freshens_an_idle_chat(manager, tmp_path):
    registered: dict[str, object] = {}
    server = SimpleNamespace(register_handler=lambda name, fn: registered.__setitem__(name, fn))
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    services = build_memory_architecture(config=config, memory=manager,
                                         orchestrator=SimpleNamespace(set_memory_arch=lambda s:
                                                                      None),
                                         gemini=SimpleNamespace(model_name="m"), server=server)
    compact = registered["context.compact"]
    running = json.loads(_call(compact, {"request_id": "req-42"})["result"]["content"])
    assert running["where"] == "running" and "req-42" in services.forced
    assert services._take_forced("req-42") is True and services._take_forced("req-42") is False
    session = manager.create_session(memory_mode=MemoryMode.ON)
    for n in range(6):
        manager.record_interaction(session_id=session.session_id, memory_mode=MemoryMode.ON,
                                   user_prompt=f"question {n}", assistant_response=f"answer {n}",
                                   model_name="m")
    before = manager.prepare_prompt_context(session_id=session.session_id, prompt="next",
                                            memory_mode=MemoryMode.ON).augmented_prompt
    assert "question 0" in before
    chat = json.loads(_call(compact, {"session_id": session.session_id})["result"]["content"])
    assert chat["where"] == "chat"
    after = manager.prepare_prompt_context(session_id=session.session_id, prompt="next",
                                           memory_mode=MemoryMode.ON).augmented_prompt
    recent = after.split("[RECENT_SESSION_CONTEXT]", 1)[1].split("[/RECENT_SESSION_CONTEXT]")[0]
    assert "question 5" in recent and "question 0" not in recent     # a fresh window
    assert len(manager.list_session_messages(session.session_id)) == 12  # nothing deleted
    empty = manager.create_session(memory_mode=MemoryMode.ON)
    refused = _call(compact, {"session_id": empty.session_id})
    assert refused["error"]["data"]["reason"] == "not_found"
    assert _call(compact, {})["error"]["data"]["reason"] == "invalid_params"


def test_the_composition_root_makes_one_ledger_with_the_journal_as_its_second_view(manager,
                                                                                   tmp_path):
    from agent_host.adapters.storage.usage_store import JsonUsageStore
    from agent_host.core.accounting.usage_journal import UsageJournal
    from agent_host.core.services.usage_ledger import UsageLedger

    clock = SimpleNamespace(wall_ms=lambda: 0, monotonic_ms=lambda: 0)
    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage.json"), clock)
    server = SimpleNamespace(register_handler=lambda *_a: None)
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    services = build_memory_architecture(
        config=config, memory=manager, server=server, usage=SimpleNamespace(ledger=ledger),
        orchestrator=SimpleNamespace(set_memory_arch=lambda s: None),
        gemini=SimpleNamespace(model_name="m"))
    assert isinstance(services.usage_journal, UsageJournal)
    assert ledger._journal is services.usage_journal          # one ledger, one intake


def test_the_composition_root_rolls_helpers_usage_into_their_lead_chat(manager, tmp_path):
    from agent_host.adapters.storage.usage_store import JsonUsageStore
    from agent_host.core.services.usage_ledger import UsageLedger

    clock = SimpleNamespace(wall_ms=lambda: 0, monotonic_ms=lambda: 0)
    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage.json"), clock)
    runs = SimpleNamespace(lead_session_of=lambda _r: "chat-lead",
                           helper_sessions_of=lambda _s: ["thread-h1"],
                           restore=lambda _records: [], set_durability=lambda _d: None)
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    build_memory_architecture(
        config=config, memory=manager, server=SimpleNamespace(register_handler=lambda *_a: None),
        usage=SimpleNamespace(ledger=ledger), runs=runs,
        orchestrator=SimpleNamespace(set_memory_arch=lambda s: None),
        gemini=SimpleNamespace(model_name="m"))
    assert ledger._lead_source is runs.lead_session_of
    assert ledger._helpers_source is runs.helper_sessions_of


def test_the_composition_root_puts_the_existing_memory_under_l3_governance(manager, tmp_path):
    from agent_host.core.knowledge.knowledge import KnowledgeService

    server = SimpleNamespace(register_handler=lambda *_a: None)
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    services = build_memory_architecture(
        config=config, memory=manager, server=server,
        orchestrator=SimpleNamespace(set_memory_arch=lambda s: None),
        gemini=SimpleNamespace(model_name="m"))
    assert isinstance(services.knowledge, KnowledgeService)
    assert manager._recall_governor is not None and manager._memory_saved_listener is not None
    assert manager._session_move_listener == services.knowledge.on_session_moved
    assert manager._recall_governor("general", "s") == frozenset()   # nothing forgotten yet


def test_the_memory_inspector_rpcs_are_registered_for_the_app_only(manager, tmp_path):
    registered: dict[str, object] = {}
    server = SimpleNamespace(register_handler=lambda name, fn: registered.__setitem__(name, fn))
    config = Config(gemini_api_key="test-key", memory_root=manager.root_dir)
    build_memory_architecture(config=config, memory=manager, server=server,
                              orchestrator=SimpleNamespace(set_memory_arch=lambda s: None),
                              gemini=SimpleNamespace(model_name="m"))
    names = {n for n in registered if n.startswith("knowledge.")}
    assert names == {"knowledge.list", "knowledge.history", "knowledge.forget",
                     "knowledge.undo_forget", "knowledge.correct", "knowledge.make_preference",
                     "knowledge.remember"}
    listing = json.loads(_call(registered["knowledge.list"], {})["result"]["content"])
    assert listing == {"scope": "general", "records": [], "projects": []}   # refusal: test_knowledge_rpcs
