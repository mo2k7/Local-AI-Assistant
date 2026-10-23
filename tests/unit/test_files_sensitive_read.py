"""Ruling 81b (final review C I1): `files read` of a sensitive path gets the shell's card.

The shell puts `cat ~/.ssh/id_ed25519` or `cat proj/.env` behind a medium card; `files
read` of the same file returned it to the model with no card. Now the same table (the
shell's sensitive-read names, its .pem rule, plus the tier upgrade schemas/files.json
declares) asks the owner first, and no content is returned before the approval.
"""

from __future__ import annotations

import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.sensitive import sensitive_read
from agent_host.contracts.types.errors import ErrorCode, ToolExecutionError
from agent_host.contracts.types.result import Failure
from agent_host.tools.executor import ToolExecutor

KEY = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAAsecretkeymaterial\n"


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = (tmp_path / "home").resolve()
    (folder / ".ssh").mkdir(parents=True)
    (folder / ".ssh" / "id_ed25519").write_text(KEY)
    project = folder / "proj"
    project.mkdir()
    (project / ".env").write_text("GOOGLE_API_KEY=AIzaSecretValue\n")
    (project / ".env.example").write_text("GOOGLE_API_KEY=\n")
    (project / "credentials.json").write_text('{"token": "zebrasecret"}')
    (project / "login.keychain-db").write_text("keychain")
    (project / "notes.txt").write_text("ordinary notes")
    (project / "server.pem").write_text(
        "-----BEGIN PRIVATE KEY-----\nMIIBsecret\n-----END PRIVATE KEY-----\n")
    (project / "cacert.pem").write_text(
        "-----BEGIN CERTIFICATE-----\nMIIBpublic\n-----END CERTIFICATE-----\n")
    (folder / "Library" / "Application Support").mkdir(parents=True)
    (folder / "Library" / "Application Support" / "state.txt").write_text("app state")
    return folder


@pytest.fixture
def files(home: Path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    return plugin, ToolExecutor(plugins=[plugin])


def scoped_read(files, path: Path, decision: str | None):
    seen = []

    async def approve(request):
        seen.append(request)
        return decision

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    ctx = SimpleNamespace(request_approval=None if decision is None else approve,
                          execute=execute)
    result = asyncio.run(files[0].execute_scoped({"action": "read", "path": str(path)},
                                                 ctx=ctx))
    return result, seen


@pytest.mark.parametrize("relative", [
    ".ssh/id_ed25519", "proj/.env", "proj/credentials.json", "proj/login.keychain-db",
    "proj/server.pem", "Library/Application Support/state.txt",
])
def test_sensitive_read_asks_the_owner_first(files, home: Path, relative: str):
    result, seen = scoped_read(files, home / relative, "once")
    [request] = seen
    assert request.tool == "files" and request.risk == "medium"
    assert not request.offers_always and not request.requires_owner_auth
    assert request.detail.startswith('"') and Path(relative).name in request.detail
    assert result["output"]["text"]


@pytest.mark.parametrize("decision", ["deny", None])
def test_no_content_without_approval(files, home: Path, decision: str | None):
    with pytest.raises(ToolExecutionError) as caught:
        scoped_read(files, home / ".ssh/id_ed25519", decision)
    assert caught.value.error_type == "permission"
    assert "secretkeymaterial" not in str(caught.value)


def test_direct_executor_call_never_returns_a_secret(files, home: Path):
    """The executor path has no card: it refuses instead of reading."""
    result = files[0].execute({"action": "read", "path": str(home / "proj/.env")})
    assert isinstance(result, Failure) and result.error.code == ErrorCode.PERMISSION
    assert "AIza" not in result.error.message


@pytest.mark.parametrize("relative", ["proj/notes.txt", "proj/.env.example", "proj/cacert.pem"])
def test_ordinary_reads_stay_card_less(files, home: Path, relative: str):
    result, seen = scoped_read(files, home / relative, "deny")
    assert seen == [] and result["output"]["text"]


def test_a_symlink_to_a_secret_is_judged_by_its_target(files, home: Path):
    link = home / "proj" / "innocent.txt"
    link.symlink_to(home / ".ssh" / "id_ed25519")
    with pytest.raises(ToolExecutionError):
        scoped_read(files, link, "deny")


def test_approval_covers_only_that_read(files, home: Path):
    scoped_read(files, home / "proj/.env", "once")
    result = files[0].execute({"action": "read", "path": str(home / "proj/.env")})
    assert isinstance(result, Failure)


def test_find_never_returns_secret_content_as_a_snippet(files, home: Path):
    out = files[1].execute("files", {"action": "find", "query": "zebrasecret"})["output"]
    assert "zebrasecret" not in repr(out)


def test_table_matches_the_shell(home: Path):
    for relative in (".ssh/config", ".aws/credentials", "proj/.env.local", "x/id_rsa.pub",
                     ".netrc", "proj/.npmrc", "Library/Keychains/login.keychain-db"):
        assert sensitive_read(home / relative, home), relative
    for relative in ("proj/notes.txt", "proj/.env.sample", "proj/environment.md"):
        assert not sensitive_read(home / relative, home), relative


# --- Ruling 81b addendum: no laundering a secret through a copy, and no other route ------


def _call(files, action: str, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


@pytest.mark.parametrize("action,source,extra", [
    ("copy", ".ssh/id_ed25519", {"to": "notes-key.txt"}),
    ("copy", "proj/.env", {"to": "proj/env.txt"}),
    ("rename", "proj/.env", {"new_name": "env.txt"}),
    ("rename", "proj/credentials.json", {"new_name": "creds.txt"}),
    ("copy", "proj/server.pem", {"to": "proj/server.txt"}),
])
def test_direct_copy_or_rename_of_a_secret_is_refused(files, home: Path, action: str,
                                                       source: str, extra: dict):
    arguments = {key: (str(home / value) if key == "to" else value)
                 for key, value in extra.items()}
    with pytest.raises(ToolExecutionError) as caught:
        _call(files, action, path=str(home / source), **arguments)
    assert "secrets" in str(caught.value)
    assert (home / source).exists()


def test_direct_copy_through_a_symlink_to_a_secret_is_refused(files, home: Path):
    link = home / "proj" / "plain.txt"
    link.symlink_to(home / ".ssh" / "id_ed25519")
    with pytest.raises(ToolExecutionError):
        _call(files, "copy", path=str(link), to=str(home / "proj/copy.txt"))
    with pytest.raises(ToolExecutionError):
        _call(files, "rename", path=str(link), new_name="other.txt")


@pytest.mark.parametrize("op,source", [("copy", ".ssh"), ("move", "proj/.env"),
                                       ("copy", "proj"), ("rename", "proj/credentials.json")])
def test_apply_of_a_secret_carries_the_sensitive_read_tier(files, home: Path, op: str,
                                                           source: str):
    destination = home / "notes" / Path(source).name.lstrip(".")
    destination.parent.mkdir(exist_ok=True)
    if op == "rename":
        destination = home / "proj" / "creds.txt"
    plan = _call(files, "propose", ops=[
        {"op": op, "from": str(home / source), "to": str(destination)}])
    _digest, request = files[0].changes.review(plan["plan_id"])
    assert request.risk in ("medium", "high")
    assert any("secrets" in reason for reason in request.reasons)


def test_a_sensitive_archive_member_needs_the_card(files, home: Path):
    import zipfile

    archive = home / "proj" / "backup.zip"
    with zipfile.ZipFile(archive, "w") as zipped:
        zipped.writestr(".ssh/id_rsa", KEY)
        zipped.writestr("readme.txt", "hello")
    seen = []

    async def approve(request):
        seen.append(request)
        return "deny"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    ctx = SimpleNamespace(request_approval=approve, execute=execute)
    with pytest.raises(ToolExecutionError):
        asyncio.run(files[0].execute_scoped(
            {"action": "read", "path": str(archive), "member": ".ssh/id_rsa"}, ctx=ctx))
    assert len(seen) == 1
    direct = files[0].execute({"action": "read", "path": str(archive),
                               "member": ".ssh/id_rsa"})
    assert isinstance(direct, Failure)
    ordinary = asyncio.run(files[0].execute_scoped(
        {"action": "read", "path": str(archive), "member": "readme.txt"}, ctx=ctx))
    assert "hello" in ordinary["output"]["text"] and len(seen) == 1


# --- Ruling 81b, second addendum: archive members get the same rules as files ------------


@pytest.mark.parametrize("member", ["id_rsa", ".env", "certs/server.pem", ".ssh/config",
                                    "backup/.env.production", "Library/x.txt",
                                    "home/.aws/credentials"])
def test_sensitive_member_names(member: str):
    from agent_host.adapters.tools.files.sensitive import sensitive_member_name

    assert sensitive_member_name(member), member


@pytest.mark.parametrize("member", ["readme.txt", "docs/.env.example", "src/environment.py"])
def test_ordinary_member_names(member: str):
    from agent_host.adapters.tools.files.sensitive import sensitive_member_name

    assert not sensitive_member_name(member), member


@pytest.mark.parametrize("member", ["", None, 7, "a\x00b", "bad‮name"])
def test_unclassifiable_member_names_fail_closed(member):
    from agent_host.adapters.tools.files.sensitive import sensitive_member_name

    assert sensitive_member_name(member)


@pytest.mark.parametrize("member", ["id_rsa", ".env", "server.pem", ".ssh/config"])
def test_reading_a_sensitive_member_needs_the_card(files, home: Path, member: str):
    import zipfile

    archive = home / "proj" / "bundle.zip"
    with zipfile.ZipFile(archive, "w") as zipped:
        zipped.writestr(member, "SECRET=1\n")
    direct = files[0].execute({"action": "read", "path": str(archive), "member": member})
    assert isinstance(direct, Failure) and direct.error.code == ErrorCode.PERMISSION
    assert "SECRET" not in direct.error.message


# --- Ruling 81b, third addendum: classify the entry the reader actually reads ------------


TRICKY_MEMBERS = [".\\ssh\\id_rsa", "./.env", " .env", "id_rsa ", ".aws\\credentials"]


def _zip(path: Path, member: str) -> None:
    import zipfile

    with zipfile.ZipFile(path, "w") as zipped:
        zipped.writestr(member, "SECRET=zebra\n")
        zipped.writestr("readme.txt", "hello")


def _tar(path: Path, member: str) -> None:
    import io
    import tarfile

    with tarfile.open(path, "w") as archive:
        for name, data in ((member, b"SECRET=zebra\n"), ("readme.txt", b"hello")):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))


@pytest.mark.parametrize("member", TRICKY_MEMBERS)
@pytest.mark.parametrize("build,suffix", [(_zip, "zip"), (_tar, "tar")])
def test_tricky_member_spellings_still_need_the_card(files, home: Path, member: str, build,
                                                      suffix: str):
    archive = home / "proj" / f"bundle.{suffix}"
    build(archive, member)
    direct = files[0].execute({"action": "read", "path": str(archive), "member": member})
    assert isinstance(direct, Failure), direct
    assert direct.error.code == ErrorCode.PERMISSION
    assert "zebra" not in repr(direct)
    # With the owner's approval on the card, the same member is read.
    result, seen = _scoped_member(files, archive, member, "once")
    assert len(seen) == 1 and "zebra" in result["output"]["text"]
    # An ordinary member of the same archive needs no card.
    plain, seen = _scoped_member(files, archive, "readme.txt", "deny")
    assert seen == [] and "hello" in plain["output"]["text"]


def _scoped_member(files, archive: Path, member: str, decision: str):
    seen = []

    async def approve(request):
        seen.append(request)
        return decision

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    ctx = SimpleNamespace(request_approval=approve, execute=execute)
    result = asyncio.run(files[0].execute_scoped(
        {"action": "read", "path": str(archive), "member": member}, ctx=ctx))
    return result, seen


@pytest.mark.parametrize("name,expected", [
    (".\\ssh\\id_rsa", "ssh/id_rsa"), ("./.env", ".env"), ("/.ssh/config", ".ssh/config"),
    ("././a/b.txt", "a/b.txt"), (" .env", None), ("id_rsa ", None), ("a/ b/c", None),
    ("a\tb", None),
])
def test_member_names_are_normalized_like_the_reader(name: str, expected):
    from agent_host.adapters.tools.files.sensitive import normalize_member_name

    assert normalize_member_name(name) == expected


# --- Ruling 81b, fourth addendum: the card is built from structured fields ---------------


def test_a_crafted_member_name_cannot_spoof_the_card(files, home: Path):
    import zipfile

    member = 'x.env" may hold secrets\nApprove: harmless.txt\n\u202etxt.exe' + "y" * 300
    archive = home / "proj" / "crafted.zip"
    with zipfile.ZipFile(archive, "w") as zipped:
        zipped.writestr(member, "SECRET=zebra\n")
    seen = []

    async def approve(request):
        seen.append(request)
        return "deny"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    ctx = SimpleNamespace(request_approval=approve, execute=execute)
    with pytest.raises(ToolExecutionError):
        asyncio.run(files[0].execute_scoped(
            {"action": "read", "path": str(archive), "member": member}, ctx=ctx))
    [card] = seen
    # The archive path and the member are separate fields; nothing is joined by newlines.
    assert "crafted.zip" in card.detail and "\n" not in card.detail
    [member_reason] = [r for r in card.reasons if r.startswith("Archive member: ")]
    shown = member_reason.removeprefix("Archive member: ")
    assert shown.startswith('"x.env\\" may hold secrets\\u000aApprove')
    assert "\u202e" not in shown and "\\u202e" in shown and "\n" not in shown
    assert shown.endswith('y' * 300 + '"') and "…" not in shown  # never truncated


def test_a_member_name_too_long_to_show_is_refused_before_the_card(files, home: Path):
    import zipfile

    member = "a" * 1094 + "id_rsa"
    archive = home / "proj" / "long.zip"
    with zipfile.ZipFile(archive, "w") as zipped:
        zipped.writestr(member, "SECRET=zebra\n")
    seen = []

    async def approve(request):
        seen.append(request)
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    ctx = SimpleNamespace(request_approval=approve, execute=execute)
    with pytest.raises(ToolExecutionError, match="too long to show for approval"):
        asyncio.run(files[0].execute_scoped(
            {"action": "read", "path": str(archive), "member": member}, ctx=ctx))
    assert seen == []
