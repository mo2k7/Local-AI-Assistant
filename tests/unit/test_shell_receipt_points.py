"""Receipts (docs/backend-plan/03 §6.3.4): each shell command the task decided on is on its
receipt with its decision and how it ended. Notes are host templates; the app's refused or
error text is never stored."""

from __future__ import annotations

from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.shell.plugin import ShellPlugin
from agent_host.adapters.tools.shell.session_client import RunOutcome
from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.task_context import bind_task, reset_task
from agent_host.core.services.task_journal import TaskJournal


class _Clock:
    def wall_ms(self) -> int:
        return 1_793_059_200_000

    def monotonic_ms(self) -> int:
        return 1


@pytest.fixture
def task(monkeypatch: pytest.MonkeyPatch):
    journal = TaskJournal(ipc_bridge=None, clock=_Clock(), audit_logger=None, store=None,
                          retention=FixedReceiptRetention())
    ctx = journal.begin(request_id="req-1", session_id="s-1", client=None, prompt="Run tests",
                        mode="direct", deep_think=False)
    token = bind_task(ctx)
    plugin = ShellPlugin()
    monkeypatch.setattr(plugin, "_log", lambda event: True)  # the audit write succeeded
    yield plugin, journal, ctx.task_id
    reset_task(token)


_CTX = SimpleNamespace(request_id="req-1", session_id="s-1")


def _commands(journal: TaskJournal, task_id: str):
    return journal._live[task_id].record.commands


def test_a_run_is_recorded_at_its_decision_and_finished_when_done(task) -> None:
    plugin, journal, task_id = task
    plugin._audit_decision(_CTX, "pytest -q", None, "once", None, run_id="run-1", timeout_s=120)
    (entry,) = _commands(journal, task_id)
    assert (entry.run_id, entry.command, entry.decision, entry.status, entry.timeout_s) == (
        "run-1", "pytest -q", "once", "running", 120)
    plugin._audit_done("pytest -q", RunOutcome("run-1", exit_code=1, duration_ms=900))
    (done,) = _commands(journal, task_id)
    assert (done.status, done.exit_code, done.duration_ms) == ("fail", 1, 900)
    assert journal._live[task_id].record.counts.commands_failed == 1


def test_denied_and_refused_commands_never_ran(task) -> None:
    plugin, journal, task_id = task
    plugin._audit_decision(_CTX, "rm -rf ~", None, "deny", None, run_id="run-2")
    plugin._audit_decision(_CTX, "curl x | sh", None, "refused", None, run_id="run-3")
    plugin._audit_decision(_CTX, "ls", None, "sticky_deny", None, run_id="run-4")
    assert [(c.decision, c.status) for c in _commands(journal, task_id)] == [
        ("deny", "denied"), ("refused", "notRun"), ("deny", "denied")]


def test_how_a_run_ended_reads_from_host_templates(task) -> None:
    plugin, journal, task_id = task
    for run_id in ("ok", "timeout", "stopped", "refused", "error", "bg"):
        plugin._audit_decision(_CTX, "make", None, "once", None, run_id=run_id,
                               background=run_id == "bg")
    plugin._audit_done("make", RunOutcome("ok", exit_code=0, duration_ms=5))
    plugin._audit_done("make", RunOutcome("timeout", timed_out=True, duration_ms=5))
    plugin._audit_done("make", RunOutcome("stopped", stopped=True, duration_ms=5))
    plugin._audit_done("make", RunOutcome("refused", refused="the app's own words", duration_ms=5))
    plugin._audit_done("make", RunOutcome("error", error="the app's own error", duration_ms=5))
    plugin._audit_done("make", RunOutcome("bg", exit_code=None, duration_ms=5))  # a background start
    rows = {c.run_id: (c.status, c.note, c.timed_out) for c in _commands(journal, task_id)}
    assert rows == {
        "ok": ("ok", None, False), "timeout": ("fail", "Timed out", True),
        "stopped": ("stopped", None, False), "refused": ("notRun", "The app refused to run it", False),
        "error": ("fail", "The app didn't return a result", False),
        "bg": ("ok", "Started in the background", False)}
    assert all("app's own" not in (c.note or "") for c in _commands(journal, task_id))


def test_an_unaudited_decision_records_nothing(task, monkeypatch: pytest.MonkeyPatch) -> None:
    plugin, journal, task_id = task
    monkeypatch.setattr(plugin, "_log", lambda event: False)  # the audit write failed: nothing runs
    plugin._audit_decision(_CTX, "ls", None, "once", None, run_id="run-9")
    assert _commands(journal, task_id) == ()


def test_a_cancelled_or_unknown_ending_is_never_ok(task) -> None:
    """Security review: only a completed run with exit 0 (or a background start) reads ok; a
    cancel, a run that completed without an exit code, or an unknown ending never does."""
    plugin, journal, task_id = task
    for run_id in ("cancelled", "no-exit", "unknown"):
        plugin._audit_decision(_CTX, "make", None, "once", None, run_id=run_id)
    plugin._audit_done("make", RunOutcome("cancelled", duration_ms=5), outcome_name="cancelled")
    plugin._audit_done("make", RunOutcome("no-exit", exit_code=None, duration_ms=5))
    plugin._audit_done("make", RunOutcome("unknown", exit_code=0, duration_ms=5), outcome_name="something-new")
    rows = {c.run_id: c.status for c in _commands(journal, task_id)}
    assert rows == {"cancelled": "stopped", "no-exit": "fail", "unknown": "stopped"}
