"""Totals from a big CSV or sheet in two tool calls (integrator, 2026-10-27: a totals helper took
26+ iterations). The real files plugin and its sandboxed reader, the real executor, schema
validator and hooks. The "model" does only what the tool results ask: a read that says it is
truncated is followed, an aggregate without a table to show is rendered. The common path
must be one read and one aggregate, with exact totals."""

from __future__ import annotations

import csv
import io
from decimal import Decimal
from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.artifact import ArtifactPlugin
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.accounting import PromptIdentity, bind_prompt_identity, \
    reset_prompt_identity
from agent_host.contracts.types.memory_arch import ModelConfig
from agent_host.core.execution.artifacts import ArtifactStore, capture_read
from agent_host.core.execution.plan_service import PlanService
from agent_host.core.execution.semantic_results import SemanticResultService
from agent_host.core.execution.tool_hooks import ToolHooks, files_reader
from agent_host.observability import reset_request_context, set_request_context
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutor

SCHEMAS = Path(__file__).resolve().parents[3] / "schemas"
CATEGORIES = ("Groceries", "Rent", "Travel, client visits", "Utilities", "Dining out")
SCOPE = "general"


def ledger(rows: int) -> list[list[str]]:
    """A realistic bank export: quoted commas and quotes, refunds, varied widths."""
    out = []
    for n in range(1, rows + 1):
        cents = (n * 7919) % 250_000 - (12_500 if n % 17 == 0 else 0)
        amount = f"{Decimal(cents) / 100:.2f}"
        memo = f'Card {n % 9999:04d} "{CATEGORIES[n % 5].split(",")[0]}" order #{n * 31}'
        out.append([f"2026-{(n % 12) + 1:02d}-{(n % 28) + 1:02d}", CATEGORIES[n % 5], memo,
                    amount, "Checking" if n % 4 else "Credit card"])
    return out


def expected_totals(rows: list[list[str]]) -> dict[str, str]:
    totals: dict[str, Decimal] = {}
    for row in rows:
        totals[row[1]] = totals.get(row[1], Decimal(0)) + Decimal(row[3])
    return {k: format(v, "f") for k, v in totals.items()}


@pytest.fixture
def env(tmp_path: Path):
    store = ArchStore(tmp_path / "mem", key=b"t" * 32)
    artifacts = ArtifactStore(store)
    semantic = SemanticResultService(store, store, family_enabled=lambda _f: True)
    plans = PlanService(artifacts, semantic, lambda: ModelConfig("gemini", "gemini-3.6-flash"))
    folder = tmp_path / "Finance"
    folder.mkdir()
    executor = ToolExecutor()
    executor.register(FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[folder]))
    executor.register(ArtifactPlugin(store=artifacts, plans=plans, scope_for=lambda _r: SCOPE))
    executor.set_hooks(ToolHooks(journal=None, artifacts=artifacts, scope_for=lambda _r: SCOPE,
                                 request_id=lambda: "r-1",
                                 continue_read=files_reader(executor)))
    tokens = set_request_context(correlation_id="c", request_id="r-1", method="prompt",
                                 browse_profile="default")
    ident = bind_prompt_identity(PromptIdentity("s1", "gemini-3.6-flash"))
    yield executor, SchemaValidator(SCHEMAS), folder, artifacts
    reset_prompt_identity(ident)
    reset_request_context(tokens)


def totals_like_the_model(executor, validator, path: Path, group: str, column: str):
    calls: list[str] = []

    def call(tool: str, args: dict) -> dict:
        validator.validate_tool_call(tool, args)          # the orchestrator's own gate
        calls.append(tool)
        result = executor.execute(tool, args)
        assert result.get("ok"), result
        return result["output"]

    read = call("files", {"action": "read", "path": str(path)})
    while read.get("truncated") and isinstance(read.get("next"), dict) and len(calls) < 80:
        read = call("files", {"action": "read", "path": str(path), **read["next"]})
    assert read.get("as_table"), "a large table comes back as an artifact"
    artifact = read["as_table"]["artifact"]
    totals = call("artifact", {"action": "aggregate", "id": artifact["id"],
                               "group_by": [group],
                               "metrics": [{"fn": "sum", "column": column, "as": "total"},
                                           {"fn": "count_rows", "as": "n"}]})
    if "table_markdown" not in totals:
        call("artifact", {"action": "render", "id": totals["artifact"]["id"]})
    return calls, read, totals


def test_csv_totals_are_one_read_and_one_aggregate(env):
    executor, validator, folder, artifacts = env
    rows = ledger(3_000)
    buffer = io.StringIO()
    csv.writer(buffer).writerows([["Date", "Category", "Description", "Amount", "Account"],
                                  *rows])
    assert len(buffer.getvalue()) > 150_000           # several reads' worth at 40k each
    path = folder / "statement-2026.csv"
    path.write_text(buffer.getvalue(), encoding="utf-8")

    calls, read, totals = totals_like_the_model(executor, validator, path, "Category", "Amount")

    assert calls == ["files", "artifact"]
    artifact = read["as_table"]["artifact"]
    assert artifact["complete"] and artifact["rows"] == 3_000
    assert read["truncated"] is False and "next" not in read
    assert "page" not in read["note"].lower() and "append" not in read["note"].lower()
    got = {r["Category"]: r["total"] for r in totals["result_rows"]}
    assert got == expected_totals(rows)
    assert {r["Category"]: r["n"] for r in totals["result_rows"]} == {c: "600" for c in CATEGORIES}
    assert "| Travel, client visits |" in totals["table_markdown"]
    _meta, table = artifacts.load(artifact["id"], scope=SCOPE)
    assert table.rows[-1]["Description"] == rows[-1][2]          # quotes kept exactly


def test_sheet_totals_are_one_read_and_one_aggregate(env):
    openpyxl = pytest.importorskip("openpyxl")
    executor, validator, folder, artifacts = env
    rows = ledger(1_250)                                          # 13 sheet pages of 100 rows
    workbook = openpyxl.Workbook()
    sheet = workbook.active
    sheet.append(["Date", "Category", "Description", "Amount", "Account"])
    for date, category, memo, amount, account in rows:
        sheet.append([date, category, memo.replace("order", "order | ref"),
                      float(amount), account])
    path = folder / "budget.xlsx"
    workbook.save(path)

    calls, read, totals = totals_like_the_model(executor, validator, path, "Category", "Amount")

    assert calls == ["files", "artifact"]
    artifact = read["as_table"]["artifact"]
    assert artifact["columns"] == ["Date", "Category", "Description", "Amount", "Account"]
    assert artifact["complete"] and artifact["rows"] == 1_250
    expected = {k: Decimal(v) for k, v in expected_totals(rows).items()}
    assert {r["Category"]: Decimal(r["total"]) for r in totals["result_rows"]} == expected
    _meta, table = artifacts.load(artifact["id"], scope=SCOPE)
    assert "order | ref" in table.rows[100]["Description"]      # a page's first row is data
    assert all(r["Date"] != "---" for r in table.rows)


def test_a_long_text_that_isnt_a_table_is_not_read_to_the_end(env):
    executor, _validator, folder, _ = env
    path = folder / "notes.txt"
    path.write_text("".join(f"Day {i}: we walked{', then rested' * (i % 4)} and wrote it up.\n"
                            for i in range(4_000)))
    read = executor.execute("files", {"action": "read", "path": str(path)})["output"]
    assert read["truncated"] and "next" in read and "as_table" not in read


def _part(text: str, *, next_args: dict | None) -> dict:
    out = {"kind": "text", "text": text, "truncated": next_args is not None, "path": "/f.csv"}
    if next_args is not None:
        out["next"] = next_args
    return {"ok": True, "output": out}


def _csv_parts(count: int, rows_each: int) -> list[str]:
    parts = ["a,b\n"]
    for p in range(count):
        parts[-1] += "".join(f"{p},{i}\n" for i in range(rows_each))
        parts.append("")
    return parts[:-1]


def test_a_part_that_fails_keeps_what_was_read_and_says_so(tmp_path: Path):
    store = ArtifactStore(ArchStore(tmp_path / "m", key=b"k" * 32))
    texts = _csv_parts(3, 400)
    asked: list[dict] = []

    def reader(args):
        asked.append(dict(args))
        if args["byte_range"][0] == 2:
            return {"ok": False, "output": {"error": "folder no longer allowed"}}
        return _part(texts[1], next_args={"byte_range": [2, 3]})

    first = _part(texts[0], next_args={"byte_range": [1, 3]})
    captured = capture_read(first, store=store, scope=SCOPE, path_label="/f.csv",
                            arguments={"action": "read", "path": "/f.csv"},
                            continue_read=reader)
    assert captured is not None
    out = captured.output["output"]
    assert asked[0]["path"] == "/f.csv" and asked[0]["action"] == "read"
    assert out["as_table"]["artifact"]["rows"] == 800
    assert out["as_table"]["artifact"]["complete"] is False
    assert out["truncated"] is True and out["next"] == {"byte_range": [2, 3]}
    assert "800 rows" in out["note"]


def test_reading_on_stops_at_its_limits(tmp_path: Path, monkeypatch):
    from agent_host.core.execution import artifacts as module

    monkeypatch.setattr(module, "MAX_READ_PARTS", 3)
    store = ArtifactStore(ArchStore(tmp_path / "m", key=b"k" * 32))
    texts = _csv_parts(1, 400)
    seen: list[int] = []

    def reader(args):
        seen.append(args["byte_range"][0])
        start = args["byte_range"][0]
        return _part("".join(f"x{start},{i}\n" for i in range(10)),
                     next_args={"byte_range": [start + 1, 99]})

    captured = capture_read(_part(texts[0], next_args={"byte_range": [1, 99]}), store=store,
                            scope=SCOPE, path_label="/f.csv",
                            arguments={"action": "read", "path": "/f.csv"},
                            continue_read=reader)
    out = captured.output["output"]
    assert seen == [1, 2]                                         # 3 parts in all, then stop
    assert out["as_table"]["artifact"]["complete"] is False and out["next"]["byte_range"][0] == 3


def test_a_continuation_that_doesnt_move_on_stops(tmp_path: Path):
    store = ArtifactStore(ArchStore(tmp_path / "m", key=b"k" * 32))
    texts = _csv_parts(1, 400)
    calls = []

    def reader(args):
        calls.append(1)
        return _part("1,2\n", next_args={"byte_range": [1, 9]})   # the same place again

    captured = capture_read(_part(texts[0], next_args={"byte_range": [1, 9]}), store=store,
                            scope=SCOPE, path_label="/f.csv",
                            arguments={"action": "read", "path": "/f.csv"},
                            continue_read=reader)
    assert len(calls) == 1
    assert captured.output["output"]["as_table"]["artifact"]["complete"] is False


def test_a_markdown_table_parses_into_cells():
    from agent_host.core.execution.table_ops import from_text

    text = ("| Name | Note | Amount |\n| --- | --- | --- |\n"
            + "".join(f"| r{i} | a \\| b |  {i}.5 |\n" for i in range(3)) + "| r9 |  | 1 |")
    table = from_text(text)
    assert table.columns == ("Name", "Note", "Amount")
    assert table.rows[0] == {"Name": "r0", "Note": "a | b", "Amount": "0.5"}
    assert table.rows[-1] == {"Name": "r9", "Note": "", "Amount": "1"}
    continued = from_text("| r100 | x | 2 |\n| --- | --- | --- |\n| r101 | y | 3 |",
                          columns=table.columns)
    assert [r["Name"] for r in continued.rows] == ["r100", "r101"]
