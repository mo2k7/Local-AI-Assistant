"""The shell side of best-of-N with real edits: what a variant changed, landing the winner
(through the lander, the audit and the `shell.landed` event), discarding the rest."""

from __future__ import annotations

import os
import shutil

import pytest

from agent_host.adapters.tools.shell.held_edits import ShellHeldEdits
from agent_host.contracts.ports.access import bind_held_edits, reset_held_edits
from tests.unit.test_shell_edit_landing import _edit, ph  # noqa: F401  (fixture)

WINNER = "run-" + "e" * 32


async def held_edit(ph, edit):  # noqa: F811
    token = bind_held_edits()
    try:
        ph["app"].edit = edit
        await _edit(ph, "sed -i s/hello/bye/ notes.txt")
    finally:
        reset_held_edits(token)
    run, = [p for p in ph["app"].runs if p.get("vm") == "edit"]
    return run["vm_workspace"]["id"]


@pytest.mark.asyncio
async def test_diff_then_release_lands_through_the_lander_and_tells_the_app(ph) -> None:  # noqa: F811
    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    adapter = ShellHeldEdits(ph["plugin"])
    diff = adapter.diff(ws)
    change, = diff.changes
    assert (change.root, change.relative, change.kind) == (str(ph["proj"]), "notes.txt",
                                                           "changed")
    assert change.diff == "--- a/notes.txt\n+++ b/notes.txt\n@@ -1 +1 @@\n-hello\n+bye\n"
    assert diff.digest.startswith("sha256:") and not diff.truncated
    sent = []

    async def send(action, payload):
        sent.append((action, payload))
        return True

    landing = await adapter.release(ws, task_id="task-1", run_id=WINNER, request_id=WINNER,
                                    session_id="chat-1", send=send,
                                    expected_digest=diff.digest)
    assert (landing.landed, landing.refused, landing.conflicts) == (1, 0, 0)
    assert landing.undo_tokens[0].startswith("land-")
    assert landing.summary.startswith("Changes to your folders: 1 landed")
    assert (ph["proj"] / "notes.txt").read_text() == "bye\n"
    (action, payload), = sent
    assert action == "landed" and payload["request_id"] == WINNER
    assert [c["relative"] for c in payload["landed"]] == ["notes.txt"]
    assert not ph["plugin"]._registry().is_held(ws)


@pytest.mark.asyncio
async def test_diff_kinds_notes_and_digest(ph) -> None:  # noqa: F811
    ws = await held_edit(ph, ("added.txt", "new file\n"))
    registry = ph["plugin"]._registry()
    clone = registry.held_clones(ws)[str(ph["proj"])]
    (ph["proj"] / "gone.txt").write_text("x\n")              # in the real folder only
    os.symlink("/etc/hosts", os.path.join(clone, "link"))
    with open(os.path.join(clone, "blob.bin"), "wb") as handle:
        handle.write(b"\x00\xff" * 10)
    registry.record_held(ws, [{"root": str(ph["proj"]), "clone": clone}], [
        {"root": str(ph["proj"]), "relative": rel, "kind": "upsert"}
        for rel in ("gone.txt", "link", "blob.bin")])
    adapter = ShellHeldEdits(ph["plugin"])
    first = adapter.diff(ws)
    kinds = {c.relative: (c.kind, c.note) for c in first.changes}
    assert kinds == {"added.txt": ("added", None), "gone.txt": ("deleted", None),
                     "link": ("link", "a link; links never land"),
                     "blob.bin": ("added", "binary or larger than 256 KB")}
    added = next(c for c in first.changes if c.relative == "added.txt")
    assert added.diff == "--- /dev/null\n+++ b/added.txt\n@@ -0,0 +1 @@\n+new file\n"
    with open(os.path.join(clone, "added.txt"), "w") as handle:
        handle.write("edited again\n")
    assert adapter.diff(ws).digest != first.digest           # what the owner saw has changed


@pytest.mark.asyncio
async def test_discard_returns_the_clones_and_remaining_checks_them(ph) -> None:  # noqa: F811
    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    adapter = ShellHeldEdits(ph["plugin"])
    clones = adapter.discard(ws)
    assert len(clones) == 1 and clones[0].endswith(f"/workspaces/{ws}/0")
    assert not ph["plugin"]._registry().is_held(ws)
    assert adapter.remaining(clones) == clones
    shutil.rmtree(clones[0])
    assert adapter.remaining(clones) == ()
    assert adapter.remaining(("/etc",)) == ()                # never looks outside the base
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_release_refuses_when_the_copy_changed_after_review(ph) -> None:  # noqa: F811
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    adapter = ShellHeldEdits(ph["plugin"])
    reviewed = adapter.diff(ws).digest
    clone = ph["plugin"]._registry().held_clones(ws)[str(ph["proj"])]
    with open(os.path.join(clone, "notes.txt"), "w") as handle:
        handle.write("something the owner never saw\n")
    with pytest.raises(AdapterError, match="changed since you reviewed"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=reviewed)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"
    assert ph["plugin"]._registry().is_held(ws)          # still held: the owner can review again


@pytest.mark.asyncio
async def test_release_refuses_a_diff_too_long_to_review(ph, monkeypatch) -> None:  # noqa: F811
    import agent_host.adapters.tools.shell.held_edits as module
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    monkeypatch.setattr(module, "MAX_SHOWN", 0)
    adapter = ShellHeldEdits(ph["plugin"])
    diff = adapter.diff(ws)
    assert diff.truncated and diff.changes == ()
    with pytest.raises(AdapterError, match="too many changes to review"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=diff.digest)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_a_fifo_in_the_copy_never_blocks_the_diff(ph) -> None:  # noqa: F811
    import asyncio

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    registry = ph["plugin"]._registry()
    clone = registry.held_clones(ws)[str(ph["proj"])]
    os.mkfifo(os.path.join(clone, "pipe"))
    registry.record_held(ws, [{"root": str(ph["proj"]), "clone": clone}],
                         [{"root": str(ph["proj"]), "relative": "pipe", "kind": "upsert"}])
    diff = await asyncio.wait_for(asyncio.to_thread(ShellHeldEdits(ph["plugin"]).diff, ws), 5)
    pipe = next(c for c in diff.changes if c.relative == "pipe")
    assert (pipe.kind, pipe.diff, pipe.note) == ("added", None, "binary or larger than 256 KB")


@pytest.mark.asyncio
async def test_a_large_file_changed_with_the_same_size_and_time_changes_the_digest(ph) -> None:  # noqa: F811
    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    registry = ph["plugin"]._registry()
    clone = registry.held_clones(ws)[str(ph["proj"])]
    big = os.path.join(clone, "big.bin")
    with open(big, "wb") as handle:
        handle.write(b"a" * 300_000)                         # over the 256 KB diff limit
    registry.record_held(ws, [{"root": str(ph["proj"]), "clone": clone}],
                         [{"root": str(ph["proj"]), "relative": "big.bin", "kind": "upsert"}])
    adapter = ShellHeldEdits(ph["plugin"])
    reviewed = adapter.diff(ws).digest
    status = os.stat(big)
    with open(big, "r+b") as handle:
        handle.write(b"b")                                   # same size
    os.utime(big, ns=(status.st_atime_ns, status.st_mtime_ns))  # and the same time
    assert adapter.diff(ws).digest != reviewed


@pytest.mark.asyncio
async def test_a_file_too_large_to_verify_never_lands(ph, monkeypatch) -> None:  # noqa: F811
    import agent_host.adapters.tools.shell.held_edits as module
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    monkeypatch.setattr(module, "MAX_HASH_BYTES", 2)
    adapter = ShellHeldEdits(ph["plugin"])
    diff = adapter.diff(ws)
    with pytest.raises(AdapterError, match="too large to verify"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=diff.digest)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_a_copy_swapped_between_the_recheck_and_the_copy_lands_nothing(ph, monkeypatch) -> None:  # noqa: F811
    import agent_host.adapters.tools.shell.held_edits as module
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    adapter = ShellHeldEdits(ph["plugin"])
    reviewed = adapter.diff(ws).digest
    clone = ph["plugin"]._registry().held_clones(ws)[str(ph["proj"])]
    original_scan = module.ShellHeldEdits._scan

    def scan_then_swap(self, workspace_id):
        result = original_scan(self, workspace_id)          # the re-check passes ...
        with open(os.path.join(clone, "notes.txt"), "w") as handle:
            handle.write("swapped after the re-check\n")    # ... then the copy is swapped
        return result

    monkeypatch.setattr(module.ShellHeldEdits, "_scan", scan_then_swap)
    with pytest.raises(AdapterError, match="changed after you reviewed it; nothing was applied"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=reviewed)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"
    assert ph["plugin"]._registry().is_held(ws)


async def _swap_after_recheck(ph, monkeypatch, ws, change):  # noqa: F811
    import agent_host.adapters.tools.shell.held_edits as module
    original_scan = module.ShellHeldEdits._scan

    def scan_then_change(self, workspace_id):
        result = original_scan(self, workspace_id)          # the re-check passes ...
        change()                                             # ... then the copy changes
        return result

    monkeypatch.setattr(module.ShellHeldEdits, "_scan", scan_then_change)
    adapter = ShellHeldEdits(ph["plugin"])
    return adapter


@pytest.mark.asyncio
async def test_reviewed_as_changed_then_deleted_after_the_recheck_lands_nothing(ph, monkeypatch) -> None:  # noqa: F811
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "bye\n"))
    reviewed = ShellHeldEdits(ph["plugin"]).diff(ws).digest
    clone = ph["plugin"]._registry().held_clones(ws)[str(ph["proj"])]
    adapter = await _swap_after_recheck(ph, monkeypatch, ws,
                                        lambda: os.unlink(os.path.join(clone, "notes.txt")))
    with pytest.raises(AdapterError, match="nothing was applied"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=reviewed)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"   # never sent to the Trash


@pytest.mark.asyncio
async def test_reviewed_as_deleted_then_recreated_after_the_recheck_lands_nothing(ph, monkeypatch) -> None:  # noqa: F811
    from agent_host.contracts.types.errors import AdapterError

    ws = await held_edit(ph, ("notes.txt", "hello\n"))      # same bytes: no change yet
    registry = ph["plugin"]._registry()
    clone = registry.held_clones(ws)[str(ph["proj"])]
    os.unlink(os.path.join(clone, "notes.txt"))              # the version deletes the file
    reviewed = ShellHeldEdits(ph["plugin"]).diff(ws)
    assert [(c.relative, c.kind) for c in reviewed.changes] == [("notes.txt", "deleted")]

    def recreate():
        with open(os.path.join(clone, "notes.txt"), "w") as handle:
            handle.write("came back\n")

    adapter = await _swap_after_recheck(ph, monkeypatch, ws, recreate)
    with pytest.raises(AdapterError, match="nothing was applied"):
        await adapter.release(ws, task_id="t", run_id=WINNER, request_id=WINNER,
                              session_id="chat-1", send=None, expected_digest=reviewed.digest)
    assert (ph["proj"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_the_end_state_comes_from_the_same_read_as_the_diff(ph, monkeypatch) -> None:  # noqa: F811
    import hashlib

    import agent_host.adapters.tools.shell.held_edits as module

    ws = await held_edit(ph, ("notes.txt", "shown\n"))
    clone = ph["plugin"]._registry().held_clones(ws)[str(ph["proj"])]
    real_inspect = module._inspect
    reads = {"clone": 0}

    def inspect(root, relative):
        kind, data, fingerprint = real_inspect(root, relative)
        if root == clone:
            reads["clone"] += 1
            if reads["clone"] > 1:                           # a second look sees other bytes
                swapped = b"swapped between reads\n"
                return kind, swapped, hashlib.sha256(swapped).hexdigest()
        return kind, data, fingerprint

    monkeypatch.setattr(module, "_inspect", inspect)
    diff, _, reviewed = ShellHeldEdits(ph["plugin"])._scan(ws)
    change, = diff.changes
    assert "+shown" in (change.diff or "")
    assert reviewed[str(ph["proj"])]["notes.txt"] == hashlib.sha256(b"shown\n").hexdigest()
    assert reads["clone"] == 1                               # one read of the copy per path
