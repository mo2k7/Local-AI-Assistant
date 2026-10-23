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
    assert str(home / relative) in request.detail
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
