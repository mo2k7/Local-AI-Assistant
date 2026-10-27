"""Regression tests for the four security-review findings on the artifact dataflow (each failed
before its fix)."""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.accounting import (
    PromptIdentity, bind_prompt_identity, reset_prompt_identity,
)
from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.artifacts import ArtifactError, ArtifactStore, run_action, \
    ActionContext
from agent_host.core.execution.table_ops import TableError
from agent_host.core.execution.tool_hooks import ToolHooks

CSV = "a,b\n" + "\n".join(f"{n},x{n}" for n in range(400))


def test_a_join_that_would_explode_is_refused_before_it_builds_rows(monkeypatch):
    monkeypatch.setattr(ops, "MAX_ROWS", 1_000)
    left = ops.from_records([{"k": 1, "l": n} for n in range(100)])
    right = ops.from_records([{"k": 1, "r": n} for n in range(100)])     # 10,000 pairs
    with pytest.raises(TableError, match="join would make more than 1000 rows"):
        ops.join(left, right, on=["k"])


@pytest.mark.parametrize("text", ["1e100000", "-9E+5000", "1e-99999"])
def test_huge_exponents_are_text_not_numbers(text):
    assert ops.as_number(text) is None
    table = ops.from_records([{"v": text}])
    assert len(ops.render(table)) < 200
    with pytest.raises(TableError, match="non-numeric"):
        ops.aggregate(table, metrics=[{"fn": "sum", "column": "v"}])


def _captured(tmp_path: Path, allowed: set[str]):
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store, source_allowed=lambda path: path in allowed)
    hooks = ToolHooks(journal=None, artifacts=artifacts, scope_for=lambda _r: "general",
                      request_id=lambda: "chat-1")
    result = {"ok": True, "output": {"kind": "text", "text": CSV * 4, "truncated": False}}
    out = hooks.transform("files", {"action": "read", "path": "/Users/me/books/q3.csv"}, result)
    return artifacts, out["output"]["as_table"]["artifact"]["id"]


def test_a_captured_table_is_unreadable_once_its_folder_grant_is_gone(tmp_path):
    allowed = {"/Users/me/books/q3.csv"}
    artifacts, artifact_id = _captured(tmp_path, allowed)
    meta, _ = artifacts.load(artifact_id, scope="general")
    assert meta.sources == ("/Users/me/books/q3.csv",)              # the full path, not cut
    derived = run_action(artifacts, "filter", {"id": artifact_id, "where": [
        {"column": "a", "op": "<", "value": 5}]}, ActionContext(scope="general"))
    derived_id = derived["artifact"]["id"]
    allowed.clear()                                                  # the owner removed it
    for target in (artifact_id, derived_id):                         # derived ones too
        with pytest.raises(ArtifactError, match="no longer has access"):
            artifacts.load(target, scope="general")


def test_a_join_carries_both_sides_sources_so_either_revocation_blocks_it(tmp_path):
    allowed = {"/a.csv", "/b.csv"}
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store, source_allowed=lambda path: path in allowed)
    left = artifacts.save(ops.from_records([{"k": 1}]), scope="general", title="a",
                          made_by="files.read", sources=("/a.csv",))
    right = artifacts.save(ops.from_records([{"k": 1, "v": 2}]), scope="general", title="b",
                           made_by="files.read", sources=("/b.csv",))
    joined = run_action(artifacts, "join", {"id": left.artifact_id,
                                            "other_id": right.artifact_id, "on": ["k"]},
                        ActionContext(scope="general"))
    assert set(joined["artifact"]["sources"]) == {"/a.csv", "/b.csv"}
    allowed.discard("/b.csv")
    with pytest.raises(ArtifactError, match="no longer has access"):
        artifacts.load(joined["artifact"]["id"], scope="general")


def test_a_temporary_chat_never_writes_a_captured_table_to_disk(tmp_path):
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store)
    hooks = ToolHooks(journal=None, artifacts=artifacts, scope_for=lambda _r: "general",
                      request_id=lambda: "chat-1")
    result = {"ok": True, "output": {"kind": "text", "text": CSV * 4, "truncated": False}}
    token = bind_prompt_identity(PromptIdentity("s1", "gemini-3.6-flash", memory_mode="off"))
    try:
        out = hooks.transform("files", {"action": "read", "path": "/x.csv"}, result)
    finally:
        reset_prompt_identity(token)
    assert out is result and hooks.captured == 0                  # the read is untouched
    assert store._read("SELECT COUNT(*) AS n FROM evidence")[0]["n"] == 0


def test_a_temporary_chat_never_archives_for_compaction(tmp_path):
    import asyncio
    from types import SimpleNamespace

    from agent_host.composition import MemoryArchServices
    from agent_host.core.knowledge.flags import ArchFlags

    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    services = MemoryArchServices(store=store, gemini_client=SimpleNamespace(
        model_name="gemini-3.6-flash"))
    services.flags = ArchFlags(store, env={})
    services.compactor = SimpleNamespace(compact_context=lambda _r: pytest.fail(
        "compaction must not run for a temporary chat"))
    token = bind_prompt_identity(PromptIdentity("s1", "gemini-3.6-flash", memory_mode="off"))
    try:
        assert asyncio.run(services.compact("r1", [], "gemini-3.6-flash")) is None
    finally:
        reset_prompt_identity(token)


def test_plan_outputs_inherit_their_sources_and_lock_when_access_goes(tmp_path):
    from agent_host.contracts.types.memory_arch import ModelConfig
    from agent_host.core.execution.plan import Fence
    from agent_host.core.execution.plan_service import PlanService

    allowed = {"/Users/me/books/q3.csv"}
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store, source_allowed=lambda path: path in allowed)
    source = artifacts.save(ops.from_records([{"v": "1"}, {"v": "2"}]), scope="general",
                            title="q3", made_by="files.read", sources=("/Users/me/books/q3.csv",))
    plans = PlanService(artifacts, None, lambda: ModelConfig("gemini", "m"))
    out = plans.run({"steps": [{"id": "s", "op": "SOURCE_READ", "artifact": source.artifact_id},
                               {"id": "t", "op": "AGGREGATE", "input": "s",
                                "metrics": [{"fn": "sum", "column": "v", "as": "total"}]}]},
                    None, scope="general", fence=Fence(0, 0), current_fence=lambda: Fence(0, 0))
    total_id = out["outputs"]["t"]["artifact"]["id"]
    assert artifacts.load(total_id, scope="general")[0].sources == ("/Users/me/books/q3.csv",)
    allowed.clear()
    with pytest.raises(ArtifactError, match="no longer has access"):
        artifacts.load(total_id, scope="general")
    rerun = plans.run({"steps": [{"id": "s", "op": "SOURCE_READ",
                                  "artifact": source.artifact_id}]}, None, scope="general",
                      fence=Fence(0, 0), current_fence=lambda: Fence(0, 0))
    assert rerun["ok"] is False and "no longer has access" in rerun["error"]


def test_every_source_is_checked_not_only_absolute_looking_ones(tmp_path):
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store, source_allowed=lambda path: False)
    relative = artifacts.save(ops.from_records([{"v": 1}]), scope="general", title="t",
                              made_by="files.read", sources=("books/q3.csv",))
    with pytest.raises(ArtifactError, match="no longer has access"):
        artifacts.load(relative.artifact_id, scope="general")
    made_here = artifacts.save(ops.from_records([{"v": 1}]), scope="general", title="t",
                               made_by="create")                    # no file behind it
    assert artifacts.load(made_here.artifact_id, scope="general")[1].row_count == 1


def test_capture_stores_the_resolved_path_and_refuses_what_it_cant_resolve(tmp_path):
    store = ArchStore(tmp_path / "mem", key=b"q" * 32)
    artifacts = ArtifactStore(store, source_allowed=lambda path: True)
    result = {"ok": True, "output": {"kind": "text", "text": CSV * 4, "truncated": False}}
    hooks = ToolHooks(journal=None, artifacts=artifacts, scope_for=lambda _r: "general",
                      request_id=lambda: "chat-1",
                      resolve_path=lambda raw: "/Users/me/books/q3.csv" if raw == "q3.csv"
                      else None)
    out = hooks.transform("files", {"action": "read", "path": "q3.csv"}, result)
    meta, _ = artifacts.load(out["output"]["as_table"]["artifact"]["id"], scope="general")
    assert meta.sources == ("/Users/me/books/q3.csv",)
    untouched = hooks.transform("files", {"action": "read", "path": "??"}, result)
    assert untouched is result                     # can't name its source: not captured


@pytest.mark.parametrize("request_mode, stored_mode", [("on", "off"), ("on", "ephemeral"),
                                                        ("ephemeral", "on"), ("off", "on")])
def test_the_strictest_of_the_request_and_the_chat_mode_decides(tmp_path, monkeypatch,
                                                                request_mode, stored_mode):
    import base64

    from agent_host.composition import persist_allowed_for
    from agent_host.memory.manager import MemoryManager
    from agent_host.memory.types import MemoryMode

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"v" * 32).decode())
    memory = MemoryManager(tmp_path / "memory")
    session = memory.create_session(memory_mode=MemoryMode(stored_mode))
    allowed = persist_allowed_for(memory)
    token = bind_prompt_identity(PromptIdentity(session.session_id, "m",
                                                memory_mode=request_mode))
    try:
        assert allowed() is False
    finally:
        reset_prompt_identity(token)
    on = memory.create_session(memory_mode=MemoryMode.ON)
    token = bind_prompt_identity(PromptIdentity(on.session_id, "m", memory_mode="on"))
    try:
        assert allowed() is True
    finally:
        reset_prompt_identity(token)
