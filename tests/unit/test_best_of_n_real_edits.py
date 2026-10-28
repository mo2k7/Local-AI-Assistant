"""Best-of-N with real edits, end to end over the real clone-and-land (Session 3, landing 2).

Session 5's ShellPlugin, WorkspaceRegistry and Lander, the held-edits adapter and BestOfN, with
the app simulated (EditApp clones each workspace and edits the clone, then the discard notice
removes copies). Two variants edit their own copies; the real folder doesn't change until the
owner chooses one; then exactly the reviewed version lands, with undo, and every copy is gone.
"""

from __future__ import annotations

import contextlib
import shutil

import pytest

from agent_host.adapters.tools.shell.held_edits import ShellHeldEdits
from agent_host.contracts.ports.access import bind_held_edits, reset_held_edits
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.held_edits import held_workspace_id
from agent_host.contracts.types.runs import RunSpec
from agent_host.contracts.types.tool_context import ShellToolContext
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.orchestration.best_of_n import BestOfN
from tests.unit.mission_fakes import Clock, FakeRuns
from tests.unit.test_best_of_n import Lander, Spend
from tests.unit.test_shell_edit_landing import ADDR, ph  # noqa: F401  (fixture)


async def variant_edit(ph, run_id: str, text: str) -> None:  # noqa: F811
    """One shell edit by a held variant's prompt (its request id is its run id)."""
    async def approve(request):
        return "once"

    ph["app"].edit = ("notes.txt", text)
    ctx = ShellToolContext(
        request_id=run_id, session_id="chat-1", client_address=ADDR,
        execution_mode=ExecutionMode.DIRECT, request_approval=approve,
        send_event=ph["app"].send_event, send_control=ph["app"].send_control,
        client_connected=lambda: True,
        client_capabilities=frozenset({"shell", "shell.install_protection.v1"}),
        timeout_exempt=contextlib.nullcontext)
    token = bind_held_edits()
    try:
        await ph["plugin"].execute({"action": "run", "command": "sed -i s/a/b/ notes.txt"},
                                   ctx=ctx)
    finally:
        reset_held_edits(token)


def make(ph):  # noqa: F811
    runs = FakeRuns()
    base = ph["plugin"]._registry().lander.workspaces_base
    removed: list[str] = []

    async def app_discards(group_id, workspace_ids):   # the app's ClonedWorkspace.discard
        for workspace_id in workspace_ids:
            removed.append(workspace_id)
            shutil.rmtree(base / workspace_id, ignore_errors=True)

    best = BestOfN(runs, Spend(), Lander(runs), RunFactsBook(), Clock(),
                   held=ShellHeldEdits(ph["plugin"]), on_discarded=app_discards,
                   discard_wait_s=1.0)
    return best, runs, removed, base


@pytest.mark.asyncio
async def test_two_versions_edit_their_own_copies_and_only_the_chosen_one_lands(ph):  # noqa: F811
    best, runs, removed, base = make(ph)
    group = await best.start(RunSpec("Fix the notes", mode=ExecutionMode.DIRECT), 2,
                             edits=True)
    a, b = (v.run_id for v in group.variants)
    await variant_edit(ph, a, "A's version\n")
    await variant_edit(ph, b, "B's version\n")
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"     # nothing landed yet
    assert (base / held_workspace_id(a) / "0" / "notes.txt").read_text() == "A's version\n"
    assert (base / held_workspace_id(b) / "0" / "notes.txt").read_text() == "B's version\n"

    runs.finish(a)
    runs.finish(b)
    reviewed = best.diff(group.group_id, a)
    change, = reviewed.changes
    assert change.diff == ("--- a/notes.txt\n+++ b/notes.txt\n@@ -1 +1 @@\n-hello\n"
                           "+A's version\n")
    sent = []

    async def send(action, payload):
        sent.append((action, payload))
        return True

    chosen = await best.choose(group.group_id, a, expected_digest=reviewed.digest, send=send)
    assert (ph["proj"] / "notes.txt").read_text() == "A's version\n"
    assert chosen.landing is not None and chosen.landing.landed == 1
    assert chosen.clones_left == 0
    assert removed == [held_workspace_id(a), held_workspace_id(b)]
    assert not (base / held_workspace_id(a)).exists()
    assert not (base / held_workspace_id(b)).exists()
    registry = ph["plugin"]._registry()
    assert not registry.is_held(held_workspace_id(a))
    assert not registry.is_held(held_workspace_id(b))
    assert [action for action, _ in sent] == ["landed"]
    # The landing is filed under the winner's prompt (Session 5's request_id), so rewinding the
    # winning run finds it like any of its own changes.
    token, = chosen.landing.undo_tokens
    assert registry.lander.undo.tokens_for({a}, 0) == [token]
    assert registry.lander.undo.tokens_for({b}, 0) == []
    # The landing is undoable like any other: the original comes back from the Trash.
    registry.lander.undo.reverse(token)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_a_version_edited_after_review_lands_nothing(ph):  # noqa: F811
    best, runs, removed, base = make(ph)
    group = await best.start(RunSpec("Fix the notes", mode=ExecutionMode.DIRECT), 2,
                             edits=True)
    a, _ = (v.run_id for v in group.variants)
    await variant_edit(ph, a, "reviewed\n")
    runs.finish(a)
    reviewed = best.diff(group.group_id, a).digest
    (base / held_workspace_id(a) / "0" / "notes.txt").write_text("swapped after review\n")
    with pytest.raises(AdapterError, match="changed since you reviewed"):
        await best.choose(group.group_id, a, expected_digest=reviewed, send=None)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"
    assert best.get(group.group_id).chosen_run_id is None and removed == []
