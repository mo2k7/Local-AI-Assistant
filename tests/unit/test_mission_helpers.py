"""Session 3 (item 3): a lead's agents in Mission Control and in its report, and a Best-of-N
group exported as one report."""

from __future__ import annotations

from types import MappingProxyType

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.mission import (
    Approach, BestOfGroup, BestOfState, BestOfVariant,
)
from agent_host.contracts.types.runs import RunEventKind, RunId, RunSpec, RunState
from agent_host.core.mission.facts import RunFacts
from agent_host.core.mission.report import HelperResult, render_group_report, render_report
from tests.unit.mission_fakes import FakeRuns, snapshot
from tests.unit.test_mission_handlers import build, call
from tests.unit.test_mission_service import control

AT = 1_700_000_000_000
RID_A = RunId("run-0123456789abcdef0123456789abcdef")
RID_B = RunId("run-fedcba9876543210fedcba9876543210")
GROUP = "bestof-00112233445566778899aabbccddeeff"


def _footer_cut(markdown: str) -> str:
    """Everything before the "Exported from AI Agent on <local time>" footer."""
    return markdown.split("\n---\n", 1)[0]


# -- Mission Control rows -------------------------------------------------------------------


def test_mission_rows_carry_parent_and_lead_session():
    runs = FakeRuns()
    lead = runs.add(snapshot(RunSpec("Compare site builders"), state=RunState.WORKING))
    child = runs.add(snapshot(RunSpec("Research hugo", parent=lead.id), state=RunState.WORKING))
    chat = runs.add(snapshot(RunSpec("Research astro", lead_session="session-1"),
                             state=RunState.DONE, ended_ms=5_000))
    service, _ = control(runs)
    snap = service.snapshot()
    rows = {row.run_id: row for row in snap.live + snap.ended}
    assert (rows[lead.id].parent, rows[lead.id].lead_session) == (None, None)
    assert (rows[child.id].parent, rows[child.id].lead_session) == (lead.id, None)
    assert (rows[chat.id].parent, rows[chat.id].lead_session) == (None, "session-1")
    wire = rows[child.id].to_wire()
    assert wire["parent"] == lead.id and wire["lead_session"] is None
    assert rows[chat.id].to_wire()["lead_session"] == "session-1"


# -- A lead's report ------------------------------------------------------------------------


def _lead():
    return snapshot(RunSpec("Compare site builders"), state=RunState.DONE, started_ms=AT,
                    ended_ms=AT + 60_000, cost_usd=0.03)


def test_lead_report_includes_its_agents():
    helpers = (
        HelperResult("Research hugo", RunState.DONE, 0.0123, "Hugo: Go.\n# Fastest builds"),
        HelperResult("Research | astro", RunState.STOPPED, 0.5, "Astro ships <b>little</b> JS",
                     cut_short=True),
        HelperResult("Research jekyll", RunState.WORKING, 0.001, ""),
    )
    md = render_report(_lead(), None, paths=None, now_ms=AT, helpers=helpers).markdown
    headings = [line for line in md.splitlines() if line.startswith("## ")]
    assert headings == ["## Agents", "## Result"]
    assert md[md.index("## Agents"):md.index("## Result")] == (
        "## Agents\n\n"
        "| Agent | State | Cost |\n"
        "|---|---|---|\n"
        "| Research hugo | Done | ≈ $0.0123 |\n"
        "| Research \\| astro | Stopped, cut short by its budget | ≈ $0.5000 |\n"
        "| Research jekyll | Working | ≈ $0.0010 |\n\n"
        "### 1. Research hugo\n\n"
        "> Hugo: Go.\n"
        "> \\# Fastest builds\n\n"
        "### 2. Research \\| astro\n\n"
        "> Astro ships \\<b\\>little\\</b\\> JS\n\n"
        "### 3. Research jekyll\n\n"
        "_No answer yet._\n\n")


def test_a_long_agent_answer_is_shortened_in_the_lead_report():
    long = "x" * 2_500
    md = render_report(_lead(), None, paths=None, now_ms=AT,
                       helpers=(HelperResult("Research hugo", RunState.DONE, 0.01, long),)).markdown
    assert f"> {'x' * 2_000}\n> …\n\n_Shortened. The agent's own report has its whole answer._" in md


def test_a_report_without_agents_has_no_agents_section():
    md = render_report(_lead(), None, paths=None, now_ms=AT, helpers=()).markdown
    assert "## Agents" not in md


@pytest.mark.asyncio
async def test_run_report_of_a_lead_lists_its_own_agents_in_start_order():
    env = build()
    lead = env.runs.add(snapshot(RunSpec("Compare site builders"), state=RunState.DONE,
                                 ended_ms=9_000)).id
    a = env.runs.add(snapshot(RunSpec("Research hugo", parent=lead), state=RunState.DONE,
                              started_ms=2_000, ended_ms=5_000, cost_usd=0.01)).id
    env.runs.add(snapshot(RunSpec("Unrelated run"), state=RunState.DONE, ended_ms=6_000))
    b = env.runs.add(snapshot(RunSpec("Research astro", parent=lead), state=RunState.STOPPED,
                              started_ms=3_000, ended_ms=7_000, cost_usd=0.5,
                              reason="Stopped at the budget")).id
    env.facts.on_event(env.runs.event(a, RunEventKind.TEXT, delta="Hugo is fast."))
    env.facts.on_event(env.runs.event(b, RunEventKind.TEXT, delta="Astro is"))
    md = (await call(env, "run.report", run_id=lead)).content()["markdown"]
    assert md[md.index("## Agents"):md.index("## Result")] == (
        "## Agents\n\n"
        "| Agent | State | Cost |\n"
        "|---|---|---|\n"
        "| Research hugo | Done | ≈ $0.0100 |\n"
        "| Research astro | Stopped, cut short by its budget | ≈ $0.5000 |\n\n"
        "### 1. Research hugo\n\n"
        "> Hugo is fast.\n\n"
        "### 2. Research astro\n\n"
        "> Astro is\n\n")
    assert "Unrelated" not in md


# -- A Best-of-N group's report -------------------------------------------------------------


def _group(state=BestOfState.CHOSEN, chosen: RunId | None = RID_B) -> BestOfGroup:
    return BestOfGroup(
        group_id=GROUP, task="Fix the flaky test", workspace_id="general",
        mode=ExecutionMode.DIRECT, state=state,
        variants=(BestOfVariant(RID_A, "A", Approach.DIRECT, "gemini-3-flash"),
                  BestOfVariant(RID_B, "B", Approach.THOROUGH, "gemini-3-flash")),
        chosen_run_id=chosen, follow_up_run_id=None, created_ms=AT)


def _sides(group: BestOfGroup):
    spec = RunSpec("Fix the flaky test", model="gemini-3-flash")
    a = snapshot(spec, run_id=RID_A, state=RunState.DONE, started_ms=AT, ended_ms=AT + 30_000,
                 tokens=9_000, cost_usd=0.012)
    b = snapshot(spec, run_id=RID_B, state=RunState.DONE, started_ms=AT, ended_ms=AT + 50_000,
                 tokens=14_000, cost_usd=0.019)
    fa = RunFacts(RID_A, "Retry the request.\nAdd a 2 s timeout.", False, (),
                  MappingProxyType({}), 0, 0, "done")
    fb = RunFacts(RID_B, "Retry the request.\nMock the <clock>.", False, (),
                  MappingProxyType({}), 0, 0, "done")
    return ((group.variants[0], a, fa), (group.variants[1], b, fb))


def test_best_of_group_report():
    group = _group()
    doc = render_group_report(group, _sides(group), now_ms=AT)
    assert doc.title == "Fix the flaky test"
    assert doc.filename == "Best-of-N report - Fix the flaky test.md"
    assert _footer_cut(doc.markdown) == (
        "# Fix the flaky test\n\n"
        "| | |\n"
        "|---|---|\n"
        "| Variants | 2 |\n"
        "| Chosen | B · Thorough |\n"
        "| Total cost | ≈ $0.0310 |\n\n"
        "| Variant | State | Tokens | Cost | Duration |\n"
        "|---|---|---|---|---|\n"
        "| A · Direct | Done | 9,000 | ≈ $0.0120 | 30 s |\n"
        "| B · Thorough (chosen) | Done | 14,000 | ≈ $0.0190 | 50 s |\n\n"
        "## A · Direct\n\n"
        "Retry the request.\n"
        "Add a 2 s timeout.\n\n"
        "## B · Thorough (chosen)\n\n"
        "Retry the request.\n"
        "Mock the &lt;clock>.\n")
    assert doc.markdown.endswith("._\n") and "_Exported from AI Agent on " in doc.markdown


def test_group_report_before_a_choice_and_with_a_run_no_longer_kept():
    group = _group(state=BestOfState.COMPARING, chosen=None)
    (va, a, fa), (vb, _, _) = _sides(group)
    md = render_group_report(group, ((va, a, fa), (vb, None, None)), now_ms=AT).markdown
    assert "| Chosen | Not chosen yet |" in md and "| Total cost | ≈ $0.0120 |" in md
    assert "| B · Thorough | No longer kept | — | — | — |" in md
    assert "## B · Thorough\n\n_This variant's run is no longer kept._\n" in md
    cancelled = render_group_report(_group(state=BestOfState.CANCELLED, chosen=None),
                                    ((va, a, fa), (vb, None, None)), now_ms=AT).markdown
    assert "| Chosen | Cancelled |" in cancelled


@pytest.mark.asyncio
async def test_bestof_report_rpc_exports_the_whole_group():
    env = build()
    group = (await call(env, "bestof.start", task="Fix the test", n=2,
                        approaches=["direct", "thorough"])).content()
    a, b = (v["run_id"] for v in group["variants"])
    env.runs.finish(a, cost_usd=0.01)
    env.facts.on_event(env.runs.event(a, RunEventKind.TEXT, delta="Patch A"))
    env.facts.on_event(env.runs.event(b, RunEventKind.TEXT, delta="Patch B"))
    doc = (await call(env, "bestof.report", group_id=group["group_id"])).content()
    assert doc["filename"] == "Best-of-N report - Fix the test.md"
    assert "## A · Direct\n\nPatch A\n" in doc["markdown"]
    assert "## B · Thorough\n\nPatch B\n" in doc["markdown"]
    assert "| Chosen | Not chosen yet |" in doc["markdown"]
    unknown = await call(env, "bestof.report", group_id="bestof-" + "9" * 32)
    assert unknown.reason() == "not_found"
    assert (await call(env, "bestof.report", group_id="nope")).reason() == "invalid_params"
