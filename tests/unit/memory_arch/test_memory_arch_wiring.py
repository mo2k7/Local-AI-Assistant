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
    assert set(registered) == {"context.manifest", "arch.flags", "arch.flags_set"}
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
