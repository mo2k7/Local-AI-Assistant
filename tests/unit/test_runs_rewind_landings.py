"""Rewind undoes a run's VM landings too (Session 1, part C): Session 5's LandingUndo records,
found by the run's prompt ids since the checkpoint, go back newest first together with the
files engine's own changes. What can't go back is reported with its reason, never forced.
Real files in temporary folders; the clone is a plain copy.
"""

from __future__ import annotations

import time
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.tools.shell.lander import Change, LandingUndo, snapshot
from agent_host.adapters.tools.shell.landing_rewind import landing_undos
from agent_host.adapters.tools.shell.plugin import ShellPlugin
from agent_host.contracts.ports.file_undo import ExternalUndo, PlanUndoResult
from agent_host.contracts.types.runs import RunId
from agent_host.core.runs.run_manager import _plan_problems
from tests.unit.runs_harness import ModelCall, RunHarness, call, text
from tests.unit.test_files_plan_undo import _RUN, _apply, files, home  # noqa: F401
from tests.unit.test_shell_lander import TASK, _lander, world  # noqa: F401


class _Clock:
    def __init__(self, at: float) -> None:
        self.at = at

    def __call__(self) -> float:
        return self.at


def _land_new(w: dict[str, Path], name: str, body: str, undo: LandingUndo, request_id: str) -> Any:
    baseline = snapshot(w["real"])
    (w["clone"] / name).write_text(body)
    return _lander(w, undo).land(real_root=w["real"], clone_root=w["clone"],
                                 changes=[Change(0, name, "upsert", size=len(body.encode()))],
                                 baseline=baseline, task_id=TASK, request_id=request_id)


def test_a_runs_landings_since_the_checkpoint_go_back_newest_first(world) -> None:  # noqa: F811
    clock = _Clock(1000.0)
    undo = LandingUndo(clock=clock)
    _land_new(world, "old.txt", "before\n", undo, "run-1")  # before the checkpoint: kept
    clock.at = 1005.0
    _land_new(world, "a.txt", "a\n", undo, "run-1")
    clock.at = 1010.0
    _land_new(world, "b.txt", "b\n", undo, "run-1.2")  # the run's resumed attempt
    _land_new(world, "other.txt", "o\n", undo, "run-9")  # another run's: never touched
    steps = landing_undos(undo, request_ids={"run-1", "run-1.2"}, since_ms=1_005_000)
    assert [(step.name, step.at_ms) for step in steps] == [("b.txt", 1_010_000), ("a.txt", 1_005_000)]
    assert [step.undo() for step in steps] == [("undone", None), ("undone", None)]
    assert not (world["real"] / "a.txt").exists() and not (world["real"] / "b.txt").exists()
    assert (world["real"] / "old.txt").exists() and (world["real"] / "other.txt").exists()
    assert landing_undos(None, request_ids={"run-1"}, since_ms=0) == []  # the shell isn't set up


def test_a_landing_changed_since_or_already_undone_stays_and_says_why(world) -> None:  # noqa: F811
    clock = _Clock(2000.0)
    undo = LandingUndo(clock=clock)
    first = _land_new(world, "a.txt", "a\n", undo, "run-1")
    clock.at = 2001.0
    _land_new(world, "b.txt", "b\n", undo, "run-1")
    steps = landing_undos(undo, request_ids={"run-1"}, since_ms=0)
    (world["real"] / "b.txt").write_text("the owner's edit\n")
    undo.reverse(first.landed[0].undo_token)  # the owner already pressed Undo on a.txt
    assert [(step.name, step.undo()) for step in steps] == [
        ("b.txt", ("cant_undo", "changed")), ("a.txt", ("cant_undo", "already_undone"))]
    assert (world["real"] / "b.txt").read_text() == "the owner's edit\n"


def test_a_landing_reached_through_a_link_is_never_touched(world) -> None:  # noqa: F811
    """Security (needs Session 5's checked reverse, slice B): after a landing, the folder on
    the way is swapped for a link to a place outside the granted folder, with the landed
    file moved there (same file, same fingerprint). A rewind must refuse, not move that
    outside file to the Trash or put anything back through the link."""
    undo = LandingUndo()
    (world["real"] / "dir").mkdir()
    (world["clone"] / "dir").mkdir()
    _land_new(world, "dir/a.txt", "landed\n", undo, "run-1")
    outside = world["home"] / "outside"
    outside.mkdir()
    (world["real"] / "dir").rename(world["real"] / "dir.old")
    (world["real"] / "dir.old" / "a.txt").rename(outside / "a.txt")
    (world["real"] / "dir").symlink_to(outside, target_is_directory=True)
    [step] = landing_undos(undo, request_ids={"run-1"}, since_ms=0)
    assert step.undo() == ("cant_undo", "changed")
    assert (outside / "a.txt").read_text() == "landed\n"  # never moved out from under the link


def test_landings_and_file_changes_go_back_together_newest_first(files, home: Path) -> None:  # noqa: F811
    (home / "inbox/report.txt").write_text("Q3", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"),
                           "to": str(home / "archive/report.txt")}])
    found = files[0].changes.plan_undo.plan(plan)
    assert found is not None
    moved_at = found[1][0].at_ms
    order: list[str] = []

    def step(name: str) -> ExternalUndo:
        def undo() -> tuple[str, str | None]:
            order.append(name)
            return "undone", None
        return ExternalUndo(at_ms=0, name=name, undo=undo)

    def broken() -> tuple[str, str | None]:
        raise OSError("the disk went away")

    external = [
        ExternalUndo(moved_at - 10, "older.txt", step("older.txt").undo),
        ExternalUndo(moved_at + 10, "newer.txt", step("newer.txt").undo),
        ExternalUndo(moved_at + 20, "kept.txt", lambda: ("cant_undo", "changed")),
        ExternalUndo(moved_at + 30, "broken.txt", broken),
        ExternalUndo(5, "before.txt", step("before.txt").undo),  # before the checkpoint
    ]
    results = files[0].changes.undo_since(
        since_ms=moved_at - 100, tokens=[], proposed_plans=[plan], request_ids=_RUN,
        now_ms=int(time.time() * 1000), external=external)
    assert [(r.name, r.outcome, r.reason) for r in results] == [
        ("broken.txt", "failed", "io"), ("kept.txt", "cant_undo", "changed"),
        ("newer.txt", "undone", None), ("report.txt", "undone", None), ("older.txt", "undone", None)]
    assert order == ["newer.txt", "older.txt"]
    assert (home / "inbox/report.txt").exists()


def test_the_rewind_says_why_a_landing_stays() -> None:
    assert _plan_problems([PlanUndoResult("a.txt", "cant_undo", "read_only"),
                           PlanUndoResult("b.txt", "cant_undo", "already_undone")]) == [
        "Can't undo a.txt: its workspace is Read Only now",
        "Can't undo b.txt: it was already undone"]


def _folder_then_answer(tmp_path: Path):
    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        return text("Made the folder.")
    return script


@pytest.mark.asyncio
async def test_rewind_puts_back_what_the_run_landed_from_its_vm(monkeypatch, tmp_path: Path) -> None:
    """End to end on the real backend: the run's landing after the checkpoint goes back."""
    world_root = tmp_path / "vm"
    real, clone, base, trash = (world_root / "real", world_root / "base" / TASK / "0",
                                world_root / "base", world_root / ".Trash")
    for folder in (real, clone, trash):
        folder.mkdir(parents=True)
    w = {"home": world_root, "real": real, "base": base, "trash": trash, "clone": clone}
    undo = LandingUndo()
    monkeypatch.setattr(ShellPlugin, "landing_undo", lambda self: undo)
    async with RunHarness(monkeypatch, tmp_path, _folder_then_answer(tmp_path)) as h:
        run_id = (await h.call("run.start", {"task": "Make a folder"}))["run"]["id"]
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value in {"done", "failed"}, timeout=10)
        assert h.run_manager.get(run_id).state.value == "done"
        first = h.run_manager.get(run_id).checkpoints[0]
        _land_new(w, "landed.txt", "from the VM\n", undo, run_id)
        _land_new(w, "elsewhere.txt", "another run\n", undo, "run-" + "f" * 32)
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        assert reply["undone"] == 1
        assert not (real / "landed.txt").exists() and (real / "elsewhere.txt").exists()
        assert (tmp_path / "alpha").is_dir()  # made before the checkpoint: kept
        run = h.run_manager._runs[RunId(run_id)]
        assert not [e for e in run.events if e.kind.value == "error"]


class _Refusing:
    """A LandingUndo whose reverse refuses with one of Session 5's exact messages."""

    def __init__(self, error: Exception) -> None:
        self.error = error

    def reverse(self, token: str) -> list[str]:
        raise self.error


@pytest.mark.parametrize(("error", "expected"), [
    (ValueError("Cannot undo: /r/site/a.txt: its folder is not a granted folder"), ("cant_undo", "outside_roots")),
    (ValueError("Cannot undo: /r/site/a.txt: its folder is gone or is now a link"), ("cant_undo", "outside_roots")),
    (ValueError("Cannot undo: /r/site/a.txt is inside a Read Only folder"), ("cant_undo", "read_only")),
    (ValueError("Cannot undo: /r/site/a.txt is an always-blocked location"), ("cant_undo", "blocked")),
    (ValueError("Cannot undo: /r/site/.git/hooks/pre-commit is a protected location"), ("cant_undo", "blocked")),
    (ValueError("Cannot undo: a folder on the way to /r/site/a.txt is now a link or a file "
                "(changed after it landed)"), ("cant_undo", "changed")),
    (ValueError("Cannot undo: the folder holding /r/site/a.txt is gone"), ("cant_undo", "changed")),
    (ValueError("Cannot undo: /r/site/a.txt is gone"), ("cant_undo", "changed")),
    (ValueError("Cannot undo: /r/site/a.txt changed after it landed"), ("cant_undo", "changed")),
    (ValueError("Cannot undo: /r/site/a.txt exists again"), ("cant_undo", "occupied")),
    (ValueError("Cannot undo: the kept original of /r/site/a.txt is gone"), ("cant_undo", "changed")),
    (ValueError("Unknown landing undo token"), ("cant_undo", "already_undone")),
    (PermissionError(13, "Operation not permitted"), ("failed", "permission")),
    (OSError(5, "Input/output error"), ("failed", "io")),  # a race mid-act: no paths reach the report
])
def test_every_landing_refusal_reads_as_its_reason(error: Exception, expected: tuple[str, str]) -> None:
    from agent_host.adapters.tools.shell.landing_rewind import _reverse

    assert _reverse(_Refusing(error), "land-1") == expected  # type: ignore[arg-type]
