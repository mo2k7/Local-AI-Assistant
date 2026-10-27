"""The `artifact` tool end to end through the real ToolExecutor, schema validator, executor
hooks (table capture, effect journal) and the notes handoff (spec §12–§15, M4 exit)."""

from __future__ import annotations

import json
from decimal import Decimal
from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.adapters.tools.artifact import ArtifactPlugin
from agent_host.contracts.types.accounting import PromptIdentity, bind_prompt_identity, \
    reset_prompt_identity
from agent_host.contracts.types.memory_arch import EffectState, ModelConfig
from agent_host.core.execution.artifacts import ArtifactStore
from agent_host.core.execution.effects import EffectJournal
from agent_host.core.execution.plan_service import PlanService
from agent_host.core.execution.procedures import ProcedureRegistry
from agent_host.core.execution.semantic_results import SemanticResultService
from agent_host.core.execution.tool_hooks import ToolHooks
from agent_host.observability import reset_request_context, set_request_context
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutor
from agent_host.tools.executor import ToolExecutionError

SCHEMAS = Path(__file__).resolve().parents[3] / "schemas"
ROWS = "date,vendor,amount,memo\n" + "\n".join(
    f"2026-10-{(n % 28) + 1:02d},{'Acme' if n % 3 else 'Bolt'},{n}.25,{'Uber' if n % 2 else 'Lunch'}"
    for n in range(1, 241))
RUN = "run-" + "b" * 32


class FakeFiles:
    """Stands in for the files plugin's read result (the real one needs folder grants)."""

    name = "files"
    description = "files"
    input_schema: dict = {}

    def health_check(self):
        from agent_host.contracts.types.result import Success
        return Success({"ok": True})

    def execute(self, arguments):
        from agent_host.contracts.types.result import Success
        if arguments.get("action") == "read":
            return Success({"ok": True, "kind": "text", "text": ROWS, "truncated": False,
                            "path": arguments["path"]})
        return Success({"ok": True, "output": {"undo_token": "u-1"}})


@pytest.fixture
def env(tmp_path: Path):
    store = ArchStore(tmp_path / "mem", key=b"t" * 32)
    artifacts = ArtifactStore(store)
    semantic = SemanticResultService(store, store, family_enabled=lambda _f: True)
    plans = PlanService(artifacts, semantic, lambda: ModelConfig("gemini", "gemini-3.6-flash"))
    executor = ToolExecutor()
    executor.register(FakeFiles())
    executor.register(ArtifactPlugin(store=artifacts, plans=plans,
                                     scope_for=lambda _rid: "project:books",
                                     procedures=ProcedureRegistry(store)))
    from agent_host.observability import get_request_context
    executor.set_hooks(ToolHooks(
        journal=EffectJournal(store, request_id=lambda: str(
            get_request_context().get("request_id") or "")),
        artifacts=artifacts, scope_for=lambda _rid: "project:books",
        request_id=lambda: str(get_request_context().get("request_id") or "")))
    validator = SchemaValidator(SCHEMAS)
    tokens = set_request_context(correlation_id="c", request_id=f"{RUN}.1", method="prompt",
                                 browse_profile="default")
    ident = bind_prompt_identity(PromptIdentity("s1", "gemini-3.6-flash"))
    yield executor, validator, store, artifacts
    reset_prompt_identity(ident)
    reset_request_context(tokens)


def call(executor, validator, args: dict) -> dict:
    validator.validate_tool_call("artifact", args)          # the orchestrator's own gate
    return executor.execute("artifact", args)


def test_a_large_table_read_comes_back_as_an_exact_artifact(env):
    executor, _, _, artifacts = env
    result = executor.execute("files", {"action": "read", "path": "/books/oct.csv"})
    out = result["output"]
    assert out["text"] == "" and out["as_table"]["artifact"]["rows"] == 240
    assert len(out["as_table"]["first_rows"]) == 20 and out["as_table"]["more_rows"] == 220
    artifact_id = out["as_table"]["artifact"]["id"]
    meta, table = artifacts.load(artifact_id, scope="project:books")
    assert meta.complete and table.rows[0] == {"date": "2026-10-02", "vendor": "Acme",
                                               "amount": "1.25", "memo": "Uber"}


def test_exact_totals_by_group_without_the_model_reading_rows(env):
    executor, validator, _, _ = env
    read = executor.execute("files", {"action": "read", "path": "/books/oct.csv"})
    artifact_id = read["output"]["as_table"]["artifact"]["id"]
    totals = call(executor, validator, {"action": "aggregate", "id": artifact_id,
                                        "group_by": ["vendor"],
                                        "metrics": [{"fn": "sum", "column": "amount",
                                                     "as": "total"},
                                                    {"fn": "count_rows", "as": "n"}]})
    rows = {r["vendor"]: r for r in totals["output"]["result_rows"]}
    expected_bolt = sum(Decimal(f"{n}.25") for n in range(1, 241) if n % 3 == 0)
    assert rows["Bolt"]["total"] == format(expected_bolt, "f")
    assert rows["Bolt"]["n"] == "80" and rows["Acme"]["n"] == "160"


def test_schema_refuses_unknown_actions_and_fields(env):
    executor, validator, _, _ = env
    from agent_host.schema_validator import ValidationFailedError
    with pytest.raises(ValidationFailedError):
        validator.validate_tool_call("artifact", {"action": "delete_everything"})
    with pytest.raises(ValidationFailedError):
        validator.validate_tool_call("artifact", {"action": "read", "id": "x", "shell": "rm"})


def test_another_projects_artifact_is_not_reachable(env, tmp_path):
    executor, validator, store, artifacts = env
    from agent_host.core.execution import table_ops as ops
    other = artifacts.save(ops.from_records([{"a": 1}]), scope="project:other", title="x",
                           made_by="test")
    with pytest.raises(ToolExecutionError, match="another project"):
        call(executor, validator, {"action": "describe", "id": other.artifact_id})


def test_a_plan_asks_once_per_value_then_reuses_unchanged_decisions(env):
    executor, validator, _, _ = env
    read = executor.execute("files", {"action": "read", "path": "/books/oct.csv"})
    artifact_id = read["output"]["as_table"]["artifact"]["id"]
    plan = {"family": "monthly", "steps": [
        {"id": "src", "op": "SOURCE_READ", "artifact": artifact_id},
        {"id": "kind", "op": "SEMANTIC_CLASSIFY", "input": "src", "column": "memo",
         "labels": ["travel", "meals"], "instructions": "travel or meals?"},
        {"id": "sum", "op": "AGGREGATE", "input": "kind", "group_by": ["memo_label"],
         "metrics": [{"fn": "count_rows", "as": "n"}]},
        {"id": "out", "op": "RENDER", "input": "sum", "format": "csv"}]}
    first = call(executor, validator, {"action": "pipeline", "plan": plan})["output"]
    assert first["status"] == "needs_decision"
    [decision] = first["decisions"]
    assert sorted(decision["values"]) == ["Lunch", "Uber"]          # 240 rows, two values
    assert decision["rows_per_value"] == {"Uber": 120, "Lunch": 120}
    done = call(executor, validator, {"action": "resume", "plan": plan,
                                      "decisions": {"kind": {"Uber": "travel",
                                                             "Lunch": "meals"}}})["output"]
    assert done["status"] == "done" and done["outputs"]["out"] == \
        "memo_label,n\r\ntravel,120\r\nmeals,120\r\n"
    # Next month, same values: nothing to ask; a fresh look asks again.
    again = call(executor, validator, {"action": "pipeline", "plan": plan})["output"]
    assert again["status"] == "done"
    fresh = call(executor, validator, {"action": "pipeline", "plan": plan,
                                       "independent": True})["output"]
    assert fresh["status"] == "needs_decision"


def test_saving_to_notes_hands_the_exact_table_to_manage_notes(env):
    executor, validator, _, artifacts = env
    from agent_host.adapters.tools.manage_notes import handler
    from agent_host.core.execution import table_ops as ops
    table = artifacts.save(ops.from_records([{"v": "A", "n": 2}]), scope="project:books",
                           title="t", made_by="test")
    plan = {"steps": [{"id": "s", "op": "SOURCE_READ", "artifact": table.artifact_id},
                      {"id": "save", "op": "EFFECT", "input": "s", "effect": "note",
                       "title": "Vendors"}]}
    out = call(executor, validator, {"action": "pipeline", "plan": plan})["output"]
    nxt = out["effects"][0]["next"]
    assert nxt["tool"] == "manage_notes" and nxt["arguments"]["from_artifact"]["id"]
    SchemaValidator(SCHEMAS).validate_tool_call("manage_notes", nxt["arguments"])
    handler.set_note_artifact_renderer(
        lambda _sid, aid, fmt: ops.render(artifacts.load(aid, scope="project:books")[1],
                                          fmt=fmt))
    try:
        assert handler._ARTIFACT_RENDERER("s1", nxt["arguments"]["from_artifact"]["id"],
                                          "markdown") == "| v | n |\n| --- | --- |\n| A | 2 |"
    finally:
        handler.set_note_artifact_renderer(None)


def test_run_effects_are_journaled_through_the_executor(env):
    executor, _, store, _ = env
    executor.execute("files", {"action": "rename", "path": "/a", "new_name": "b"})
    [effect] = store.effects(RUN)
    assert effect.tool == "files" and effect.action == "rename"
    assert effect.state == EffectState.COMMITTED and effect.undo_token_present


def test_procedures_through_the_tool(env):
    executor, validator, _, artifacts = env
    from agent_host.core.execution import table_ops as ops
    plan = {"steps": [
        {"id": "src", "op": "SOURCE_READ", "artifact": "$input.sheet"},
        {"id": "sum", "op": "AGGREGATE", "input": "src",
         "metrics": [{"fn": "sum", "column": "amount", "as": "total"}]},
        {"id": "check", "op": "VALIDATE", "input": "sum", "not_null": ["total"]},
        {"id": "out", "op": "RENDER", "input": "sum", "format": "csv"}]}
    saved = call(executor, validator, {"action": "save_procedure", "family": "totals",
                                       "title": "Monthly total", "plan": plan,
                                       "inputs": {"sheet": {"columns": ["amount"]}}})
    proc_id = saved["output"]["procedure"]["id"]
    good = artifacts.save(ops.from_records([{"amount": "2.50"}, {"amount": "1"}]),
                          scope="project:books", title="oct", made_by="test")
    ran = call(executor, validator, {"action": "run_procedure", "procedure_id": proc_id,
                                     "inputs": {"sheet": good.artifact_id}})["output"]
    assert ran["outputs"]["out"] == "total\r\n3.50\r\n"
    assert ran["procedure"]["validated"] and ran["procedure"]["state"] == "validating"
    wrong = artifacts.save(ops.from_records([{"cost": "9"}]), scope="project:books",
                           title="nov", made_by="test")
    fallback = call(executor, validator, {"action": "run_procedure", "procedure_id": proc_id,
                                          "inputs": {"sheet": wrong.artifact_id}})["output"]
    assert fallback["status"] == "fallback" and "Do the task directly" in fallback["note"]
