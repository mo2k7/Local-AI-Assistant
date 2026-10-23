"""Ruling 83e: iCloud Drive and file-provider folders are ordinary user files.

``~/Library/Mobile Documents/**`` and ``~/Library/CloudStorage/**`` are carved out of the
``~/Library`` protected tier (writes) and the sensitive-read tier (the schema's
``^~/Library/`` pattern as applied on the Mac). The dotfile, ``.git``, sensitive-name
and allowed-folder rules still apply inside them.
"""

from __future__ import annotations

import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.protected import protected_destination
from agent_host.adapters.tools.files.sensitive import sensitive_member_name, sensitive_read
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor

ICLOUD = "Library/Mobile Documents/com~apple~CloudDocs"
PROVIDER = "Library/CloudStorage/GoogleDrive-owner@example.com/My Drive"


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = (tmp_path / "home").resolve()
    for relative in (ICLOUD, PROVIDER, "Desktop", "Library/LaunchAgents",
                     "Library/Preferences"):
        (folder / relative).mkdir(parents=True)
    (folder / ICLOUD / "report.txt").write_text("quarterly numbers")
    (folder / PROVIDER / "slides.txt").write_text("slides")
    (folder / ICLOUD / ".env").write_text("TOKEN=cloudsecret\n")
    (folder / "Library/Preferences/com.example.plist").write_text("<plist/>")
    return folder


@pytest.fixture
def files(home: Path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    return plugin, ToolExecutor(plugins=[plugin])


def call(files, action: str, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


def scoped(files, arguments, decision="once"):
    seen = []

    async def approve(request):
        seen.append(request)
        return decision

    async def execute(args):
        return await asyncio.to_thread(files[1].execute, "files", args)

    try:
        result = asyncio.run(files[0].execute_scoped(
            arguments, ctx=SimpleNamespace(request_approval=approve, execute=execute)))
    except ToolExecutionError as exc:
        result = exc
    return result, seen


# --- The tables ----------------------------------------------------------------------


@pytest.mark.parametrize("relative", [
    f"{ICLOUD}/report.txt", f"{ICLOUD}/Projects/new", f"{PROVIDER}/slides.txt",
    "library/mobile documents/com~apple~CloudDocs/x.txt",  # APFS folds the same folder
    "Library/CloudStorage/Dropbox/x",
])
def test_cloud_files_are_not_protected_destinations(home: Path, relative: str):
    assert protected_destination(home / relative, home) is None


@pytest.mark.parametrize("relative", [
    "Library/Mobile Documents",  # the folders themselves stay protected
    "Library/CloudStorage",
    "Library/LaunchAgents/x.plist",
    "Library/Preferences/x.plist",
    "Library/Mobile Documentsx/y",
    f"{ICLOUD}/proj/.envrc",
    f"{ICLOUD}/proj/.direnv/x",
    f"{ICLOUD}/proj/.git/hooks/pre-commit",
    f"{ICLOUD}/proj/.git/config",
])
def test_the_other_rules_still_apply_in_cloud_folders(home: Path, relative: str):
    assert protected_destination(home / relative, home) is not None


def test_cloud_files_are_not_sensitive_reads(home: Path):
    assert not sensitive_read(home / ICLOUD / "report.txt", home)
    assert not sensitive_read(home / PROVIDER / "slides.txt", home)
    assert not sensitive_member_name(f"{ICLOUD}/report.txt")


@pytest.mark.parametrize("relative", [
    f"{ICLOUD}/.env", f"{ICLOUD}/keys/id_rsa", f"{PROVIDER}/.aws/credentials",
    f"{ICLOUD}/login.keychain", f"{ICLOUD}/.ssh/config",
    "Library/Preferences/com.example.plist", "Library/Mobile Documents",
])
def test_sensitive_names_and_the_rest_of_library_still_get_a_card(home: Path, relative: str):
    assert sensitive_read(home / relative, home)


def test_archive_members_follow_the_same_carve_out():
    assert sensitive_member_name("Library/Preferences/x.plist")
    assert sensitive_member_name(f"{ICLOUD}/.env")


# --- Through the tool ------------------------------------------------------------------


def test_reading_an_icloud_file_needs_no_card(files, home: Path):
    result, seen = scoped(files, {"action": "read", "path": str(home / ICLOUD / "report.txt")})
    assert not seen
    assert result["output"]["text"] == "quarterly numbers"


def test_copying_icloud_files_needs_no_card(files, home: Path):
    out = call(files, "copy", path=str(home / ICLOUD / "report.txt"),
               to=str(home / "Desktop/report.txt"))
    assert out["ok"] and (home / "Desktop/report.txt").read_text() == "quarterly numbers"
    into = call(files, "copy", path=str(home / "Desktop/report.txt"),
                to=str(home / PROVIDER / "report.txt"))
    assert into["ok"]
    renamed = call(files, "rename", path=str(home / ICLOUD / "report.txt"),
                   new_name="report-2026.txt")
    assert renamed["ok"]
    made = call(files, "create_folder", path=str(home / ICLOUD / "Projects"))
    assert made["ok"]


def test_moving_a_folder_into_icloud_gets_the_plain_card(files, home: Path):
    (home / "Desktop" / "album").mkdir()
    (home / "Desktop" / "album" / "a.jpg").write_bytes(b"x")
    plan = call(files, "propose", ops=[
        {"op": "move", "from": str(home / "Desktop/album"), "to": str(home / ICLOUD / "album")}])
    result, seen = scoped(files, {"action": "apply", "plan_id": plan["plan_id"]})
    assert seen[0].risk == "medium" and not seen[0].requires_owner_auth
    assert result["output"]["ok"] and (home / ICLOUD / "album/a.jpg").exists()


def test_a_secret_in_icloud_still_gets_a_card(files, home: Path):
    result, seen = scoped(files, {"action": "read", "path": str(home / ICLOUD / ".env")},
                          decision="deny")
    assert len(seen) == 1 and isinstance(result, ToolExecutionError)
    assert "cloudsecret" not in str(result)
    with pytest.raises(ToolExecutionError, match="secrets"):
        call(files, "copy", path=str(home / ICLOUD / ".env"), to=str(home / "Desktop/env.txt"))


def test_the_rest_of_library_is_unchanged(files, home: Path):
    result, seen = scoped(files, {"action": "read",
                                  "path": str(home / "Library/Preferences/com.example.plist")},
                          decision="deny")
    assert len(seen) == 1 and isinstance(result, ToolExecutionError)
    with pytest.raises(ToolExecutionError, match="protected"):
        call(files, "copy", path=str(home / ICLOUD / "report.txt"),
             to=str(home / "Library/LaunchAgents/x.plist"))
