"""Session 3: Markdown run reports (the app renders the same text to PDF)."""

from types import MappingProxyType

from agent_host.contracts.types.runs import RunSpec, RunState
from agent_host.core.mission.facts import RunFacts
from agent_host.core.mission.report import md_inline, render_report, report_filename
from tests.unit.mission_fakes import snapshot


def facts(rid, **over):
    values = dict(run_id=rid, answer="The **M4** costs $599.", answer_truncated=False,
                  steps=("Searched apple.com", "| # <b>"), tools=MappingProxyType({}),
                  approvals=2, approvals_denied=1, finished_outcome="done")
    values.update(over)
    return RunFacts(**values)


def run(task="Compare M4 laptop prices", **fields):
    values = dict(state=RunState.DONE, started_ms=1_700_000_000_000,
                  ended_ms=1_700_000_192_000, tokens=12_345, cost_usd=0.0421, files_touched=3)
    values.update(fields)
    return snapshot(RunSpec(task, model="gemini-3-flash"), **values)


def test_report_markdown_has_sections_and_escapes_untrusted_text():
    snap = run()
    doc = render_report(snap, facts(snap.id, answer="Use <script>alert(1)</script> **now**"),
                        paths=("/Users/me/notes|x.md",), now_ms=1_700_000_200_000)
    md = doc.markdown
    assert md.startswith("# Compare M4 laptop prices\n")
    headings = [line for line in md.splitlines() if line.startswith("## ")]
    assert headings == ["## Steps", "## Files changed", "## Result"]
    assert "| State | Done |" in md and "| Tokens | 12,345 |" in md
    assert "| Duration | 3 min 12 s |" in md and "| Model | gemini-3-flash |" in md
    assert "| Approvals | 2 (1 denied) |" in md and "| Files changed | 3 |" in md
    assert "2. \\| \\# \\<b\\>" in md
    assert "- /Users/me/notes\\|x.md" in md
    assert "&lt;script>alert(1)&lt;/script> **now**" in md and "<script>" not in md


def test_report_marks_estimated_cost():
    snap = run()
    md = render_report(snap, facts(snap.id), paths=None, now_ms=0).markdown
    assert "| Cost | ≈ $0.0421 |" in md
    assert "## Files changed" not in md


def test_report_without_facts_or_end():
    snap = run(state=RunState.WORKING, ended_ms=None, task="Line one\nline two")
    doc = render_report(snap, None, paths=None, now_ms=0)
    assert doc.title == "Line one"
    assert "| State | Working |" in doc.markdown and "| Duration | — |" in doc.markdown
    assert "_No answer yet._" in doc.markdown and "## Steps" not in doc.markdown


def test_truncated_answer_says_so():
    snap = run()
    md = render_report(snap, facts(snap.id, answer_truncated=True), paths=None, now_ms=0).markdown
    assert "The answer was cut to 64,000 characters." in md


def test_filename_is_sanitized():
    assert report_filename("Fix: the/build? *now*") == "Run report - Fix the build now.md"
    assert report_filename("") == "Run report.md"
    assert len(report_filename("x" * 300)) <= 84


def test_md_inline_flattens_newlines_and_escapes():
    assert md_inline("a\nb_c [d]") == "a b\\_c \\[d\\]"


def test_doc_wire():
    snap = run()
    wire = render_report(snap, facts(snap.id), paths=None, now_ms=0).to_wire()
    assert set(wire) == {"title", "filename", "markdown"}
