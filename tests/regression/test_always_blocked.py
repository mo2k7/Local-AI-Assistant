"""P0 WP0.1: owner approval never opens an always-blocked files path.

All paths and secrets are fixtures. Removing the path deny must make these fail
even when an ordinary sensitive-read approval is available.
"""

import asyncio
import os
import time
import unicodedata
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools._path_security import normalize_user_path
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.errors import ErrorCode, ToolExecutionError
from agent_host.contracts.types.result import Failure, Success
from agent_host.tools.executor import ToolExecutor


@pytest.fixture
def owner_home(tmp_path, monkeypatch):
    home = (tmp_path / "home").resolve()
    for relative in (".ssh/id_ed25519", "Library/Application Support/AIAgent/pairing-auth-token",
                     "Library/Preferences/private.txt", "Documents/ok.txt"):
        target = home / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("LOCAL_FIXTURE_SECRET" if "Documents" not in relative else "ordinary")
    monkeypatch.setenv("HOME", str(home))
    return home


def test_read_ssh_key_refused_under_home_root(owner_home):
    plugin = FilesPlugin(allowed_roots=[owner_home], plan_store=InMemoryPlanStore())
    result = plugin.execute({"action": "read", "path": str(owner_home / ".ssh/id_ed25519")})
    assert isinstance(result, Failure)
    assert result.error.code == ErrorCode.PERMISSION
    assert result.error.context.get("reason") == "blocked_path"
    assert result.error.context.get("blocked") == "~/.ssh"


@pytest.mark.parametrize("relative", [
    ".ssh/id_ed25519", "Library/Application Support/AIAgent/pairing-auth-token",
    "Library/Preferences/private.txt",
])
def test_sensitive_read_approval_cannot_lift_always_blocked(owner_home, relative):
    plugin = FilesPlugin(allowed_roots=[owner_home], plan_store=InMemoryPlanStore())
    executor = ToolExecutor(plugins=[plugin])
    cards = []

    async def approve(request):
        cards.append(request)
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(executor.execute, "files", arguments)

    with pytest.raises(ToolExecutionError, match="always-blocked") as caught:
        asyncio.run(plugin.execute_scoped(
            {"action": "read", "path": str(owner_home / relative)},
            ctx=SimpleNamespace(request_approval=approve, execute=execute),
        ))
    assert caught.value.error_type == "permission"
    assert cards == []
    assert "LOCAL_FIXTURE_SECRET" not in str(caught.value)


@pytest.mark.parametrize("relative", [".ssh/nope", "LIBRARY/not-here", ".SSH/nope"])
def test_blocked_check_precedes_existence(owner_home, relative):
    result = normalize_user_path(str(owner_home / relative), allowed_roots=[], must_exist=True)
    assert isinstance(result, Failure)
    assert result.error.code == ErrorCode.PERMISSION
    assert result.error.context.get("reason") == "blocked_path"


def test_dangling_link_into_blocked_reports_blocked(owner_home):
    link = owner_home / "Documents/link"
    link.symlink_to(owner_home / ".ssh/missing")
    result = normalize_user_path(str(link), allowed_roots=[owner_home], must_exist=True)
    assert isinstance(result, Failure)
    assert result.error.context.get("reason") == "blocked_path"


def test_documents_still_readable(owner_home):
    plugin = FilesPlugin(allowed_roots=[owner_home], plan_store=InMemoryPlanStore())
    output = ToolExecutor(plugins=[plugin]).execute(
        "files", {"action": "read", "path": str(owner_home / "Documents/ok.txt")}
    )["output"]
    assert output["text"] == "ordinary"


def injected(home, *, roots=None, **kwargs):
    from agent_host.adapters.tools._path_security import build_blocked_set

    roots = roots or [home]
    return FilesPlugin(allowed_roots=roots, plan_store=InMemoryPlanStore(),
                       blocked=build_blocked_set(home=home, allowed_roots=roots), **kwargs)


def assert_blocked(result):
    assert isinstance(result, Failure), result
    assert "always-blocked" in result.error.message
    assert "LOCAL_FIXTURE_SECRET" not in result.error.message


@pytest.mark.parametrize("entry", [".ssh", ".gnupg", ".aws", ".config", ".kube",
                                  ".docker", ".netrc", ".git-credentials", "Library",
                                  ".local/share/ai-agent"])
def test_every_blocked_home_entry_refused(owner_home, entry):
    file = owner_home / entry
    if entry not in {".netrc", ".git-credentials"}:
        file /= "fixture.txt"
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text("LOCAL_FIXTURE_SECRET")
    plugin = injected(owner_home)
    for action in ("read", "info"):
        result = plugin.execute({"action": action, "path": str(file)})
        assert_blocked(result)
        assert result.error.context["blocked"] == "~/" + entry


@pytest.mark.parametrize("directory", [".sshx", "Library2", ".configs",
                                     ".local/share/ai-agent-notes"])
def test_sibling_names_not_blocked(owner_home, directory):
    file = owner_home / directory / "a.txt"
    file.parent.mkdir(parents=True)
    file.write_text("ordinary")
    # The older shell sensitive-name table also cards `.sshx`; preserve that
    # approval boundary while proving D-07 itself does not deny the sibling.
    plugin = injected(owner_home)
    executor = ToolExecutor(plugins=[plugin])

    async def approve(_):
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(executor.execute, "files", arguments)

    result = asyncio.run(plugin.execute_scoped({"action": "read", "path": str(file)},
        ctx=SimpleNamespace(request_approval=approve, execute=execute)))
    assert result["output"]["text"] == "ordinary"


@pytest.mark.parametrize("spelling", ["LIBRARY/Keychains/login.keychain-db",
                                    ".SSH/id_ed25519", "Documents/../.ssh/id_ed25519"])
def test_uppercase_and_dotdot_spelling_refused(owner_home, spelling):
    assert_blocked(injected(owner_home).execute(
        {"action": "read", "path": str(owner_home / spelling)}
    ))


def test_nfd_spelling_refused(tmp_path):
    from agent_host.adapters.tools._path_security import build_blocked_set

    home = tmp_path / "Mu\u0308ller"
    blocked = build_blocked_set(home=home)
    result = normalize_user_path(unicodedata.normalize("NFC", str(home / ".ssh/x")),
                                 allowed_roots=[home], must_exist=True, blocked=blocked)
    assert_blocked(result)


@pytest.mark.parametrize("directory", [False, True])
def test_symlink_file_or_dir_into_blocked_refused(owner_home, directory):
    link = owner_home / "Documents/key"
    link.symlink_to(owner_home / (".ssh" if directory else ".ssh/id_ed25519"))
    path = link / "id_ed25519" if directory else link
    assert_blocked(injected(owner_home).execute({"action": "read", "path": str(path)}))


def test_blocked_entry_that_is_a_symlink_blocks_its_target(tmp_path):
    home, keys = tmp_path / "home", tmp_path / "keys"
    home.mkdir()
    keys.mkdir()
    (keys / "id_ed25519").write_text("LOCAL_FIXTURE_SECRET")
    (home / ".ssh").symlink_to(keys)
    result = injected(home, roots=[home, keys]).execute(
        {"action": "read", "path": str(keys / "id_ed25519")}
    )
    assert_blocked(result)


def test_symlink_swapped_after_check_is_not_followed(owner_home):
    from agent_host.adapters.tools.files.read import read_file

    file = owner_home / "Documents/ok.txt"
    checked = normalize_user_path(str(file), allowed_roots=[owner_home], must_exist=True)
    file.unlink()
    file.symlink_to(owner_home / ".ssh/id_ed25519")
    with pytest.raises((OSError, ValueError)):
        read_file(checked.unwrap(), {})


def test_firmlink_spelling_refused(owner_home):
    result = injected(owner_home).execute({"action": "read", "path":
                                          "/System/Volumes/Data" + str(owner_home / ".ssh/x")})
    assert_blocked(result)


@pytest.mark.parametrize("storage", ["memory_root", "audit_log_path"])
def test_private_var_alias_for_storage(tmp_path, storage):
    from agent_host.adapters.tools._path_security import build_blocked_set

    # pytest's macOS temp root lives under /private/var; verify the actual alias.
    assert str(tmp_path).startswith("/private/var/"), "This regression requires macOS temp paths"
    target = tmp_path / "private-state/item"
    target.parent.mkdir()
    target.write_text("LOCAL_FIXTURE_SECRET")
    alias = Path(str(target).removeprefix("/private"))
    argument = alias if storage == "audit_log_path" else alias.parent
    blocked = build_blocked_set(home=tmp_path / "home", **{storage: argument})
    for spelling in (target, alias):
        assert_blocked(normalize_user_path(str(spelling), allowed_roots=[tmp_path],
                                          must_exist=True, blocked=blocked))


class FixtureSpotlight:
    def __init__(self, paths):
        self.paths = paths

    async def query(self, *_args):
        return self.paths


def test_find_never_returns_or_reads_blocked(owner_home):
    from agent_host.adapters.tools._path_security import build_blocked_set
    from agent_host.adapters.tools.files.scan import FileScanner

    reads = []
    blocked = build_blocked_set(home=owner_home)

    def head(path, size):
        reads.append(path)
        return path.read_bytes()[:size]

    scanner = FileScanner([owner_home], blocked=blocked, read_head=head)
    plugin = injected(owner_home, scanner=scanner, spotlight=FixtureSpotlight([
        owner_home / ".ssh/id_ed25519", owner_home / "Library/Preferences/private.txt",
    ]))
    result = plugin.execute({"action": "find", "query": "FIXTURE", "include_hidden": True})
    assert isinstance(result, Success)
    assert not result.value["results"]
    assert all(blocked.match(str(path)) is None for path in reads)


def test_scan_prunes_blocked_directories(owner_home):
    from agent_host.adapters.tools._path_security import build_blocked_set
    from agent_host.adapters.tools.files.scan import FileScanner

    seen = []
    blocked = build_blocked_set(home=owner_home)

    def checked_lstat(path):
        seen.append(path)
        return os.lstat(path)

    scanner = FileScanner([owner_home], blocked=blocked, lstat=checked_lstat)
    asyncio.run(scanner.query("fixture", limit=100, include_hidden=True))
    assert seen  # The ordinary document was considered.
    assert all(blocked.match(path) is None for path in seen)


@pytest.mark.parametrize("arguments", [
    {"action": "create_folder", "path": ".config/new"},
    {"action": "rename", "path": ".ssh/id_ed25519", "new_name": "exposed.txt"},
    {"action": "copy", "path": ".ssh/id_ed25519", "to": "Documents/exposed.txt"},
    {"action": "copy", "path": "Documents/ok.txt", "to": ".ssh/copy.txt"},
])
def test_direct_change_of_blocked_path_refused(owner_home, arguments):
    request = {k: str(owner_home / v) if k in {"path", "to"} else v
               for k, v in arguments.items()}
    assert_blocked(injected(owner_home).execute(request))
    assert not (owner_home / ".config/new").exists()
    assert not (owner_home / "Documents/exposed.txt").exists()
    assert not (owner_home / ".ssh/exposed.txt").exists()
    assert not (owner_home / ".ssh/copy.txt").exists()
    assert (owner_home / ".ssh/id_ed25519").read_text() == "LOCAL_FIXTURE_SECRET"


@pytest.mark.parametrize("kind", ["move", "copy", "delete"])
@pytest.mark.parametrize("blocked_source", [True, False])
def test_propose_with_blocked_src_or_dest_refused(owner_home, kind, blocked_source):
    plugin = injected(owner_home)
    source = owner_home / (".ssh/id_ed25519" if blocked_source else "Documents/ok.txt")
    destination = owner_home / ("Documents/copy.txt" if blocked_source else ".ssh/copy.txt")
    op = {"op": kind, "from": str(source)}
    if kind != "delete":
        op["to"] = str(destination)
    elif not blocked_source:
        op["from"] = str(owner_home / ".ssh/id_ed25519")
    with pytest.raises(ValueError, match="always-blocked"):
        plugin.changes.propose({"ops": [op]})
    assert plugin.changes.store.plan_count == 0


def test_delete_of_link_pointing_into_blocked_refused(owner_home):
    link = owner_home / "Documents/link"
    link.symlink_to(owner_home / ".ssh/id_ed25519")
    with pytest.raises(ValueError, match="always-blocked"):
        injected(owner_home).changes.propose({"ops": [{"op": "delete", "from": str(link)}]})
    assert link.is_symlink()


def test_engine_refuses_forged_plan_with_blocked_path(owner_home):
    from agent_host.adapters.tools.files.operation_engine import FileOperationEngine

    store = InMemoryPlanStore()
    store.store_plan("forged", {"created_at": time.time(), "ops": [{
        "op": "move", "src": str(owner_home / ".ssh/id_ed25519"),
        "dest": str(owner_home / "Documents/exposed.txt"),
    }]})
    result = FileOperationEngine(plan_store=store, allowed_roots=[owner_home]).execute(
        {"plan_id": "forged"}
    ).unwrap()
    assert not result["ok"]
    assert "always-blocked" in str(result)
    assert (owner_home / ".ssh/id_ed25519").exists()
    assert not (owner_home / "Documents/exposed.txt").exists()


def test_undo_into_blocked_refused(owner_home):
    plugin = injected(owner_home)
    token = plugin.changes.undo.add("rename", owner_home / "Documents/ok.txt",
                                    owner_home / ".ssh/restored.txt")
    assert_blocked(plugin.execute({"action": "undo", "undo_token": token}))
    assert (owner_home / "Documents/ok.txt").exists()
    assert not (owner_home / ".ssh/restored.txt").exists()


def test_install_root_and_env_refused(tmp_path):
    from agent_host.adapters.tools._path_security import build_blocked_set

    root = tmp_path / "checkout"
    elsewhere = tmp_path / "credentials.env"
    elsewhere.write_text("LOCAL_FIXTURE_SECRET")
    blocked = build_blocked_set(home=tmp_path / "home", install_root=root, env_files=[elsewhere])
    plugin = FilesPlugin(allowed_roots=[tmp_path], plan_store=InMemoryPlanStore(), blocked=blocked)
    for relative in (".env", "agent_host/x.py", ".ai-agent-security/key"):
        file = root / relative
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("LOCAL_FIXTURE_SECRET")
        assert_blocked(plugin.execute({"action": "read", "path": str(file)}))
    assert_blocked(plugin.execute({"action": "read", "path": str(elsewhere)}))
    with pytest.raises(ValueError, match="always-blocked"):
        plugin.changes.propose({"ops": [{"op": "move", "from": str(root / ".env"),
                                        "to": str(tmp_path / "exposed.txt")}]})


@pytest.mark.parametrize("kind", ["copy", "move", "delete"])
def test_tree_operation_never_reads_or_moves_blocked_descendant(tmp_path, kind):
    from agent_host.adapters.tools._path_security import build_blocked_set

    source = tmp_path / "collection"
    secret = source / "agent-state/memory"
    secret.mkdir(parents=True)
    (secret / "memory.db").write_text("LOCAL_FIXTURE_SECRET")
    plugin = FilesPlugin(allowed_roots=[tmp_path], plan_store=InMemoryPlanStore(),
                         blocked=build_blocked_set(home=tmp_path / "home", memory_root=secret))
    op = {"op": kind, "from": str(source)}
    if kind != "delete":
        op["to"] = str(tmp_path / "duplicate")
    with pytest.raises(ValueError, match="always-blocked"):
        plugin.changes.propose({"ops": [op]})
    assert (secret / "memory.db").read_text() == "LOCAL_FIXTURE_SECRET"
    assert not (tmp_path / "duplicate").exists()


def test_symlinked_root_trash_refused(owner_home, tmp_path):
    from agent_host.adapters.tools.files.operation_engine import FileOperationEngine

    outside = tmp_path / "elsewhere"
    outside.mkdir()
    engine = FileOperationEngine(plan_store=InMemoryPlanStore(), allowed_roots=[owner_home])
    engine._trash_override = lambda: owner_home / ".Trash"
    (owner_home / ".Trash").symlink_to(outside)
    (owner_home / ".ai-agent-trash").symlink_to(outside)
    source = owner_home / "Documents/ok.txt"
    with pytest.raises((OSError, ValueError)):
        engine._move_path_to_trash(source)
    assert source.read_text() == "ordinary"
    assert list(outside.iterdir()) == []


def test_blocked_refusal_does_not_trip_breaker(owner_home, tmp_path):
    from agent_host.composition import _build_strict_tool_executor
    from agent_host.config import Config

    config = Config(gemini_api_key="fixture", allowed_roots=[owner_home],
                    memory_root=tmp_path / "state/memory", audit_log_path=tmp_path / "audit/log")
    executor, _ = _build_strict_tool_executor(config, event_bus=None)
    for _ in range(20):
        with pytest.raises(ToolExecutionError) as caught:
            executor.execute("files", {"action": "read", "path": str(owner_home / ".ssh/x")})
        assert caught.value.error_type == "permission"
        assert "always-blocked" in str(caught.value)
    assert executor.execute("files", {"action": "read", "path":
                                      str(owner_home / "Documents/ok.txt")})["output"]["text"] == (
        "ordinary"
    )


@pytest.mark.asyncio
async def test_input_paths_blocked_error_text_and_reason(owner_home, tmp_path, monkeypatch):
    import base64

    from agent_host import main
    from agent_host.config import Config
    from agent_host.ipc import hot_reload, server
    from agent_host.ipc.protocol import IncomingRequest
    from tests.unit.test_memory_session_history_rpc_regression import (
        _DummyClient, _DummyGeminiClient, _DummyReloadManager, _FakeServer,
        _continuation_ready_client, _create_test_session, _wait_for_fake_server,
    )

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"p" * 32).decode())
    monkeypatch.setattr(main, "GeminiClient", _continuation_ready_client(_DummyGeminiClient))
    monkeypatch.setattr(main, "_preload_plan_mode_nlp_classifier", lambda _: "fixture-model")
    monkeypatch.setattr(server, "IPCServer", _FakeServer)
    monkeypatch.setattr(hot_reload, "init_reload_manager", lambda **_: _DummyReloadManager())
    config = Config(gemini_api_key="fixture", memory_root=tmp_path / "state/memory",
                    audit_log_path=tmp_path / "audit/log", allowed_roots=[owner_home])
    run = asyncio.create_task(main.run_server(config=config, host="127.0.0.1",
                                               port=8765, verbose=False))
    try:
        fake = await _wait_for_fake_server()
        client = _DummyClient()
        session = await _create_test_session(fake, client)
        client.sent.clear()
        await fake.handlers["prompt"](IncomingRequest(id="blocked-attachment", method="prompt",
            params={"prompt": "Read this file", "session_id": session,
                    "input_paths": [str(owner_home / ".ssh/id_ed25519")]}), client)
        assert client.sent and client.sent[0]["type"] == "error"
        error = client.sent[0]["error"]
        assert error["message"].startswith("Invalid request: Invalid input_paths[0]: ")
        assert "always-blocked location (~/.ssh)" in error["message"]
        assert error["code"] == -32600
        assert error["data"] == {"reason": "blocked_path", "index": 0, "blocked": "~/.ssh"}
        assert not any(message.get("status") == "thinking" for message in client.sent)
    finally:
        if _FakeServer.latest is not None:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(run, 5) == main.EXIT_SUCCESS


@pytest.mark.parametrize("relative", ["Library/Mobile Documents/com~apple~CloudDocs",
                                     "Library/CloudStorage/Box"])
def test_cloud_read_and_change_keep_existing_scope(owner_home, relative):
    folder = owner_home / relative
    folder.mkdir(parents=True)
    file = folder / "report.txt"
    file.write_text("ordinary cloud file")
    plugin = injected(owner_home)
    read = plugin.execute({"action": "read", "path": str(file)})
    assert isinstance(read, Success)
    proposal = plugin.changes.propose({"ops": [{"op": "move", "from": str(file),
                                                "to": str(owner_home / "Documents/report.txt")}]})
    assert proposal["ok"]
