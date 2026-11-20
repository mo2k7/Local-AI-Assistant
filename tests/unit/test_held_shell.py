"""A held best-of-N variant in the shell (Session 3's landing 2 on Session 5's clone-and-land).

An approved edit runs only in the VM against the variant's own clone, and its changes are
recorded, not landed. A command that can't run there (non-portable, a VM that's down, an
install, a `mac` call) is refused before anything runs, never moved to the host engine. A
read-only command still runs.
"""

from __future__ import annotations

import pytest

from agent_host.adapters.tools.shell.plugin import HELD_EDIT_TEXT, HELD_MAC_TEXT
from agent_host.contracts.ports.access import bind_held_edits, reset_held_edits
from tests.unit.test_shell_edit_landing import _edit, ph  # noqa: F401  (fixture)


@pytest.fixture()
def held():
    token = bind_held_edits()
    yield
    reset_held_edits(token)


@pytest.mark.asyncio
async def test_held_edit_is_recorded_in_its_clone_not_landed(ph, held) -> None:  # noqa: F811
    ph["app"].edit = ("notes.txt", "the variant's version\n")
    result = await _edit(ph, "sed -i s/hello/bye/ notes.txt")
    run, = [p for p in ph["app"].runs if p.get("vm") == "edit"]
    assert run["vm_workspace"]["held"] is True
    assert run["vm_workspace"]["required"] is True   # the app must never run it on the host
    assert not [p for p in ph["app"].runs if p.get("landed") is not None]   # no shell.landed
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"            # nothing landed
    assert result["changes"] == ("Changes stay in this version's own copy until you choose it "
                                 "(1 file so far).")
    registry = ph["plugin"]._registry()
    ws = run["vm_workspace"]["id"]
    assert registry.is_held(ws)
    assert registry.pending(ws) == {str(ph["proj"]): ("notes.txt",)}


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["git commit -am x", "swift build",
                                     "pip install requests"])
async def test_held_edit_never_runs_on_the_host(ph, held, command) -> None:  # noqa: F811
    result = await _edit(ph, command)
    assert result["ok"] is False and result["refused"] == HELD_EDIT_TEXT
    assert ph["app"].runs == []                                            # nothing was sent


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["mac open -a Safari", "ls && mac xcodebuild -list"])
async def test_held_mac_calls_are_refused(ph, held, command) -> None:  # noqa: F811
    result = await _edit(ph, command)
    assert result["ok"] is False and result["refused"] == HELD_MAC_TEXT
    assert ph["app"].runs == []


@pytest.mark.asyncio
async def test_held_prepare_failure_never_falls_back_to_the_host(ph, held,  # noqa: F811
                                                                   monkeypatch) -> None:
    registry = ph["plugin"]._registry()

    def too_large(workspace_id, roots):
        raise ValueError("the folder is too large to track")

    monkeypatch.setattr(registry, "prepare", too_large)
    result = await _edit(ph, "sed -i s/hello/bye/ notes.txt")
    assert result["ok"] is False and result["refused"] == HELD_EDIT_TEXT
    assert ph["app"].runs == []


@pytest.mark.asyncio
async def test_held_read_only_commands_still_run(ph, held) -> None:  # noqa: F811
    result = await _edit(ph, "cat notes.txt")
    assert result.get("refused") is None
    assert len(ph["app"].runs) == 1 and ph["app"].runs[0].get("vm") != "edit"


@pytest.mark.asyncio
async def test_without_the_flag_edits_land_as_before(ph) -> None:  # noqa: F811
    ph["app"].edit = ("notes.txt", "landed\n")
    await _edit(ph, "sed -i s/hello/bye/ notes.txt")
    assert (ph["proj"] / "notes.txt").read_text() == "landed\n"
    run, = [p for p in ph["app"].runs if p.get("vm") == "edit"]
    assert "held" not in run["vm_workspace"]


@pytest.mark.asyncio
async def test_an_always_allowed_write_is_refused_too(ph, held) -> None:  # noqa: F811
    """An owner's Always rule doesn't make a non-portable write runnable for a held variant."""
    ph["plugin"]._allow_store.add("git commit -am x")
    result = await _edit(ph, "git commit -am x")
    assert result["ok"] is False and result["refused"] == HELD_EDIT_TEXT
    assert ph["app"].runs == []


@pytest.mark.asyncio
async def test_an_overflowing_change_list_means_nothing_lands(ph, held, monkeypatch) -> None:  # noqa: F811
    ph["app"].edit = ("notes.txt", "the variant's version\n")
    import agent_host.adapters.tools.shell.plugin as plugin_module
    real_land = plugin_module.ShellPlugin._land

    async def land_with_overflow(self, workspace_id, outcome, **kw):
        from dataclasses import replace
        return await real_land(self, workspace_id, replace(outcome, vm_changes_overflow=True),
                               **kw)

    monkeypatch.setattr(plugin_module.ShellPlugin, "_land", land_with_overflow)
    await _edit(ph, "sed -i s/hello/bye/ notes.txt")
    registry = ph["plugin"]._registry()
    run, = [p for p in ph["app"].runs if p.get("vm") == "edit"]
    (_, report), = registry.release(run["vm_workspace"]["id"], "task-x")
    assert report.landed == () and [r.relative for r in report.refused] == ["notes.txt"]
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
@pytest.mark.parametrize("attempt", ["", ".2"])
async def test_a_held_runs_workspace_is_named_after_the_run_not_the_attempt(ph, held,  # noqa: F811
                                                                          attempt) -> None:
    import contextlib

    from agent_host.contracts.types.tool_context import ShellToolContext
    from agent_host.contracts.ports.held_edits import held_workspace_id
    from agent_host.contracts.types.domain import ExecutionMode
    from tests.unit.test_shell_edit_landing import ADDR

    run_id = "run-" + "f" * 32

    async def approve(request):
        return "once"

    ph["app"].edit = ("notes.txt", "bye\n")
    ctx = ShellToolContext(
        request_id=run_id + attempt, session_id="chat-1", client_address=ADDR,
        execution_mode=ExecutionMode.DIRECT, request_approval=approve,
        send_event=ph["app"].send_event, send_control=ph["app"].send_control,
        client_connected=lambda: True,
        client_capabilities=frozenset({"shell", "shell.install_protection.v1"}),
        timeout_exempt=contextlib.nullcontext)
    await ph["plugin"].execute({"action": "run", "command": "sed -i s/a/b/ notes.txt"}, ctx=ctx)
    run, = [p for p in ph["app"].runs if p.get("vm") == "edit"]
    assert run["vm_workspace"]["id"] == held_workspace_id(run_id) == "held-" + run_id
