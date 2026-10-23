"""Rulings 83e and 84c addendum: iCloud Drive and file-provider folders are ordinary files.

Two places are carved out of the ``~/Library`` protected tier (writes) and the
sensitive-read tier (the schema's ``^~/Library/`` pattern as applied on the Mac):

- ``~/Library/Mobile Documents/com~apple~CloudDocs/`` (the iCloud Drive folder itself);
- the inside of each provider folder, ``~/Library/CloudStorage/<provider>/...``.

The rest of Mobile Documents (other apps' iCloud containers), the bare ``CloudStorage``
folder level, and anything not inside a provider folder are ``~/Library`` again. The
dotfile, ``.git``, sensitive-name and allowed-folder rules still apply inside the carve-out.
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
PROVIDER_ROOT = "Library/CloudStorage/GoogleDrive-x"
PAGES = "Library/Mobile Documents/com~apple~Pages"


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = (tmp_path / "home").resolve()
    for relative in (ICLOUD, PROVIDER, PROVIDER_ROOT, PAGES, "Desktop", "Library/LaunchAgents",
                     "Library/Preferences"):
        (folder / relative).mkdir(parents=True)
    (folder / PAGES / "x.txt").write_text("pages draft")
    (folder / PROVIDER_ROOT / "doc.txt").write_text("drive doc")
    (folder / "Library/CloudStorage/loose.txt").write_text("not in a provider")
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
    f"{PROVIDER_ROOT}/doc.txt",
    "Library/Mobile Documents/com~apple~CloudDocs",  # the iCloud Drive folder itself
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


@pytest.mark.parametrize("relative", [
    f"{PAGES}/x.txt",  # another app's iCloud container
    PAGES,
    "Library/Mobile Documents/iCloud~md~obsidian/Documents/note.md",
    "Library/Mobile Documents/com~apple~CloudDocsx/y",  # not the iCloud Drive folder
    "Library/Mobile Documents/com~apple~CloudDocs.bak/y",
    "Library/CloudStorage/loose.txt",  # the bare CloudStorage level
    PROVIDER_ROOT,  # a provider folder itself is not inside one
    "Library/CloudStorage/.hidden-store",
    "library/mobile documents/COM~APPLE~PAGES/x.txt",  # APFS folds the same folder
    "library/cloudstorage/loose.txt",
])
def test_the_rest_of_mobile_documents_and_cloud_storage_stays_protected(
    home: Path, relative: str
):
    assert protected_destination(home / relative, home) is not None


def test_cloud_files_are_not_sensitive_reads(home: Path):
    assert not sensitive_read(home / ICLOUD / "report.txt", home)
    assert not sensitive_read(home / PROVIDER / "slides.txt", home)
    assert not sensitive_read(home / PROVIDER_ROOT / "doc.txt", home)
    assert not sensitive_member_name(f"{ICLOUD}/report.txt")
    assert not sensitive_member_name(f"{PROVIDER_ROOT}/doc.txt")


@pytest.mark.parametrize("relative", [
    f"{PAGES}/x.txt",
    "Library/Mobile Documents/iCloud~md~obsidian/Documents/note.md",
    "Library/Mobile Documents/com~apple~CloudDocsx/y.txt",
    "Library/CloudStorage/loose.txt",
    PROVIDER_ROOT,
    "library/mobile documents/COM~APPLE~PAGES/x.txt",
])
def test_other_icloud_containers_and_the_bare_cloud_storage_level_get_a_card(
    home: Path, relative: str
):
    assert sensitive_read(home / relative, home)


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
    assert sensitive_member_name(f"{PAGES}/x.txt")
    assert sensitive_member_name("Library/CloudStorage/loose.txt")
    assert not sensitive_member_name(f"{PROVIDER_ROOT}/doc.txt")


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


def test_a_provider_folder_file_is_ordinary(files, home: Path):
    path = home / PROVIDER_ROOT / "doc.txt"
    result, seen = scoped(files, {"action": "read", "path": str(path)})
    assert not seen and result["output"]["text"] == "drive doc"
    out = call(files, "copy", path=str(path), to=str(home / "Desktop/doc.txt"))
    assert out["ok"] and (home / "Desktop/doc.txt").read_text() == "drive doc"
    into = call(files, "copy", path=str(home / "Desktop/doc.txt"),
                to=str(home / PROVIDER_ROOT / "doc-copy.txt"))
    assert into["ok"]


def test_another_apps_icloud_container_gets_a_card_and_is_not_copied_directly(
    files, home: Path
):
    pages = home / PAGES / "x.txt"
    result, seen = scoped(files, {"action": "read", "path": str(pages)}, decision="deny")
    assert len(seen) == 1 and isinstance(result, ToolExecutionError)
    assert "pages draft" not in str(result)
    allowed, seen = scoped(files, {"action": "read", "path": str(pages)})
    assert len(seen) == 1 and allowed["output"]["text"] == "pages draft"
    with pytest.raises(ToolExecutionError, match="secrets"):
        call(files, "copy", path=str(pages), to=str(home / "Desktop/x.txt"))
    assert not (home / "Desktop/x.txt").exists()


def test_writing_into_another_apps_icloud_container_is_refused(files, home: Path):
    with pytest.raises(ToolExecutionError, match="protected"):
        call(files, "copy", path=str(home / ICLOUD / "report.txt"), to=str(home / PAGES / "r.txt"))
    with pytest.raises(ToolExecutionError, match="protected"):
        call(files, "copy", path=str(home / ICLOUD / "report.txt"),
             to=str(home / "Library/CloudStorage/loose-copy.txt"))
    assert not (home / PAGES / "r.txt").exists()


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
