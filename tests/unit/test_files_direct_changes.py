"""Direct (unapproved) copy and rename change exactly one regular file (Lane B I3, M3).

Spec: "renaming one file or copying one file applies immediately ... bulk operations
(more than one item) produce a reviewable proposal". A direct copy of a 300-item
folder used to succeed with no owner prompt, and a direct copy had no size bound.
Direct rename of a symlink renamed its target instead of the link.
"""

import asyncio
import os
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files import changes as changes_module
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor


@pytest.fixture
def files(tmp_path: Path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    return plugin, ToolExecutor(plugins=[plugin])


def call(files, action: str, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


def refused(files, action: str, **arguments) -> str:
    with pytest.raises(ToolExecutionError) as caught:
        call(files, action, **arguments)
    return str(caught.value)


@pytest.fixture
def photos(tmp_path: Path) -> Path:
    folder = tmp_path / "Photos"
    folder.mkdir()
    for index in range(300):
        (folder / f"IMG_{index:04}.jpg").write_bytes(os.urandom(64))
    return folder


def test_direct_copy_of_a_300_item_folder_is_refused(files, tmp_path: Path, photos: Path):
    message = refused(files, "copy", path=str(photos), to=str(tmp_path / "Photos copy"))
    assert "propose" in message
    assert not (tmp_path / "Photos copy").exists()


def test_direct_rename_of_a_folder_is_refused(files, tmp_path: Path, photos: Path):
    message = refused(files, "rename", path=str(photos), new_name="Renamed Photos")
    assert "propose" in message
    assert photos.is_dir() and len(list(photos.iterdir())) == 300
    assert not (tmp_path / "Renamed Photos").exists()


@pytest.mark.parametrize("action", ["copy", "rename"])
def test_symlink_to_a_folder_is_refused(files, tmp_path: Path, photos: Path, action: str):
    link = tmp_path / "Photos alias"
    link.symlink_to(photos, target_is_directory=True)
    arguments = (
        {"to": str(tmp_path / "copied")} if action == "copy" else {"new_name": "renamed"}
    )
    assert "propose" in refused(files, action, path=str(link), **arguments)
    assert link.is_symlink() and not (tmp_path / "copied").exists()
    assert not (tmp_path / "renamed").exists()


def test_folder_copy_via_propose_and_owner_approval(files, tmp_path: Path, photos: Path):
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(photos), "to": str(tmp_path / "Photos copy")}
    ])
    seen = []

    async def approve(request):
        seen.append(request)
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    result = asyncio.run(files[0].execute_scoped(
        {"action": "apply", "plan_id": plan["plan_id"]},
        ctx=SimpleNamespace(request_approval=approve, execute=execute),
    ))
    assert result["output"]["ok"] and len(seen) == 1
    assert len(list((tmp_path / "Photos copy").iterdir())) == 300


def test_single_file_copy_and_rename_still_apply_immediately(files, tmp_path: Path):
    report = tmp_path / "Q3 report.pdf"
    report.write_bytes(b"%PDF-1.4 " + os.urandom(4096))
    copied = call(files, "copy", path=str(report), to=str(tmp_path / "Q3 report copy.pdf"))
    assert (tmp_path / "Q3 report copy.pdf").read_bytes() == report.read_bytes()
    assert copied["undo_token"]
    renamed = call(files, "rename", path=str(report), new_name="Q3 final.pdf")
    assert (tmp_path / "Q3 final.pdf").exists() and not report.exists()
    assert call(files, "undo", undo_token=renamed["undo_token"])["ok"]
    assert report.exists()


def test_direct_copy_over_the_size_cap_needs_propose(
    files, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setattr(changes_module, "DIRECT_COPY_MAX_BYTES", 1024 * 1024)
    big = tmp_path / "export.mov"
    with big.open("wb") as handle:
        handle.truncate(1024 * 1024 + 1)  # sparse: no real disk use
    message = refused(files, "copy", path=str(big), to=str(tmp_path / "export copy.mov"))
    assert "propose" in message and "MB" in message
    assert not (tmp_path / "export copy.mov").exists()
    small = tmp_path / "clip.mov"
    small.write_bytes(b"x" * 1024)
    call(files, "copy", path=str(small), to=str(tmp_path / "clip copy.mov"))


def test_default_direct_copy_cap_is_256_mib():
    assert changes_module.DIRECT_COPY_MAX_BYTES == 256 * 1024 * 1024


def test_direct_rename_of_a_symlink_renames_the_link_not_its_target(files, tmp_path: Path):
    real = tmp_path / "real"
    real.mkdir()
    (real / "doc.txt").write_text("content")
    alias = tmp_path / "alias.txt"
    alias.symlink_to(real / "doc.txt")
    renamed = call(files, "rename", path=str(alias), new_name="renamed.txt")
    assert (real / "doc.txt").read_text() == "content"  # target untouched
    assert not alias.exists() and not alias.is_symlink()
    link = tmp_path / "renamed.txt"
    assert link.is_symlink() and link.read_text() == "content"
    assert call(files, "undo", undo_token=renamed["undo_token"])["ok"]
    assert alias.is_symlink() and not link.is_symlink()


def test_direct_rename_of_a_link_pointing_outside_keeps_the_link(files, tmp_path: Path):
    outside = tmp_path.parent / f"{tmp_path.name}-outside.txt"
    outside.write_text("secret")
    try:
        alias = tmp_path / "outside.txt"
        alias.symlink_to(outside)
        # Renaming the link itself inside the root never reads or moves the target.
        call(files, "rename", path=str(alias), new_name="still-outside.txt")
        assert (tmp_path / "still-outside.txt").is_symlink()
        assert outside.read_text() == "secret"
        # Copy follows the link, so an outside target stays refused.
        refused(files, "copy", path=str(tmp_path / "still-outside.txt"), to=str(tmp_path / "c"))
        assert not (tmp_path / "c").exists()
    finally:
        outside.unlink()
