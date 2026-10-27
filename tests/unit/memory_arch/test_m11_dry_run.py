"""M11's dry run on the real backend (owner's condition: prove the cap and the report offline).
The real run_server, orchestrator, tools and memory; google-genai is the recorded mock behind
the same BudgetedClient a live run uses. Live mode is never reached here."""

from __future__ import annotations

import asyncio
import json
from decimal import Decimal

import pytest

from agent_host.core.evaluation.budget import HardBudget
from agent_host.core.evaluation.runner import build_plan
from tests.benchmarks.m11 import __main__ as cli
from tests.benchmarks.m11.mock_genai import MockGenAI


def _never(**_kwargs):
    raise AssertionError("a live client was created")


@pytest.fixture
def made(monkeypatch):
    clients: list[MockGenAI] = []

    def factory(**kwargs):
        client = MockGenAI(**kwargs)
        clients.append(client)
        return client
    return clients, factory


def test_a_dry_run_grades_answers_and_writes_a_report_through_the_real_backend(tmp_path, made):
    clients, factory = made
    plan = build_plan(model="gemini-3.6-flash", trials=1, arms=("B", "C"),
                      case_ids=("reasoning-train", "report-cold", "report-warm",
                                "report-changed", "followup-porto"))
    budget = HardBudget(Decimal("15"))
    result = asyncio.run(cli._execute(plan, budget, factory=factory, api_key="dry-run",
                                      dry_run=True))
    assert not result.stopped_by_budget and len(result.outcomes) == 10
    by = {(o.case_id, o.arm): o for o in result.outcomes}
    for arm in ("B", "C"):
        assert by[("reasoning-train", arm)].error == ""
        assert "16:20" in by[("reasoning-train", arm)].answer
        assert "May" in by[("followup-porto", arm)].answer
    status = budget.status()
    assert status.calls == sum(len(c.calls) for c in clients) > 0   # every call was budgeted
    assert status.spent > 0 and status.open_calls == 0
    assert sum(o.cost_usd for o in result.outcomes) == status.spent
    out = cli._write_report(tmp_path / "report", plan, result, budget,
                            "dry run: recorded mock responses, simulated costs")
    summary = json.loads((out / "report.json").read_text())
    reasoning = summary["families"]["novel_reasoning"]["arms"]
    assert reasoning["B"]["passed"] == 1 and reasoning["C"]["passed"] == 1
    # The mock answers the changed-data report with the old totals: the grader catches it, and
    # the report refuses to compare cost where quality didn't hold.
    refresh = summary["families"]["changed_input_refreshes"]
    assert refresh["arms"]["B"]["passed"] == 0 and refresh["c_vs_b"]["comparable"] is False
    markdown = (out / "report.md").read_text()
    assert "DRY RUN" in markdown and "Simulated" in markdown and "Measured**" not in markdown


def test_the_cap_stops_the_dry_run_before_any_call_that_would_cross_it(tmp_path, made):
    clients, factory = made
    plan = build_plan(model="gemini-3.6-flash", trials=1, arms=("C",),
                      case_ids=("reasoning-train", "followup-porto", "report-cold"))
    budget = HardBudget(Decimal("0.05"))
    result = asyncio.run(cli._execute(plan, budget, factory=factory, api_key="dry-run",
                                      dry_run=True))
    status = budget.status()
    assert result.stopped_by_budget and status.refused >= 1
    assert "didn't fit under the cap" in result.stop_reason
    assert status.spent <= budget.cap and status.open_calls == 0
    assert status.calls == sum(len(c.calls) for c in clients)   # refused calls never reached it
    out = cli._write_report(tmp_path / "capped", plan, result, budget, "dry run")
    summary = json.loads((out / "report.json").read_text())
    assert summary["totals"]["stopped_by_budget"] and summary["budget"]["refused"] >= 1
    assert "Stopped by the budget" in (out / "report.md").read_text()


def test_live_mode_refuses_without_the_owner_and_never_builds_a_client(monkeypatch, capsys):
    lines: list[str] = []
    monkeypatch.setenv("GOOGLE_API_KEY", "owner-key")
    # Not at a terminal: refused before anything else.
    assert cli.main(["--cases", "reasoning-train", "--trials", "1"], interactive=lambda: False,
                    live_factory=_never, print_=lines.append) == 3
    assert "interactive terminal" in lines[-1]
    # At a terminal, but the owner doesn't type RUN.
    lines.clear()
    assert cli.main(["--cases", "reasoning-train", "--trials", "1"], interactive=lambda: True,
                    ask=lambda _prompt: "yes", live_factory=_never, print_=lines.append) == 1
    assert lines[-1] == "Cancelled. Nothing was sent."
    # A cap above the owner's authorization is refused outright.
    lines.clear()
    assert cli.main(["--cap", "15.01", "--dry-run"], print_=lines.append) == 2
    assert "above the authorized $15" in lines[-1]
    # The plan always prints the catalog estimate and the cap first.
    lines.clear()
    cli.main(["--cases", "reasoning-train", "--trials", "1"], interactive=lambda: True,
             ask=lambda _prompt: "no", live_factory=_never, print_=lines.append)
    plan = lines[0]
    assert "estimated cost (PriceCatalog" in plan and "hard cap: $15.00" in plan
    assert "gemini-3.6-flash" in plan
