"""Mutation, owner-consent and undo guarantees for the consolidated files tool."""

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore


import asyncio
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.files import FilesPlugin
from agent_host.composition import _build_strict_tool_executor
from agent_host.config import Config
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutor


@pytest.fixture
def files(tmp_path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    executor = ToolExecutor(plugins=[plugin])
    return plugin, executor


def call(files, action, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


async def apply(files, plan_id, *, decision="once", seen=None, **arguments):
    async def approve(request):
        if seen is not None:
            seen.append(request)
        return decision

    async def execute(args):
        return await asyncio.to_thread(files[1].execute, "files", args)

    context = SimpleNamespace(request_approval=approve, execute=execute)
    return await files[0].execute_scoped(
        {"action": "apply", "plan_id": plan_id, **arguments}, ctx=context
    )


def test_rename_direct_with_undo(files, tmp_path):
    original = tmp_path / "old.txt"
    original.write_text("keep me")
    result = call(files, "rename", path=str(original), new_name="new.txt")
    assert (tmp_path / "new.txt").read_text() == "keep me" and not original.exists()
    assert call(files, "undo", undo_token=result["undo_token"])["ok"]
    assert original.read_text() == "keep me" and not (tmp_path / "new.txt").exists()


def test_create_folder_direct_with_undo(files, tmp_path, monkeypatch):
    monkeypatch.setattr(files[0], "trash_directory", tmp_path / "trash", raising=False)
    path = tmp_path / "new"
    result = call(files, "create_folder", path=str(path))
    assert path.is_dir()
    assert call(files, "undo", undo_token=result["undo_token"])["ok"]
    assert not path.exists() and (tmp_path / "trash/new").is_dir()


def test_move_requires_propose_apply(files, tmp_path):
    with pytest.raises(ToolExecutionError):
        call(files, "move", path=str(tmp_path / "a"), to=str(tmp_path / "b"))
    with pytest.raises(ToolExecutionError):
        call(files, "rename", path=str(tmp_path / "a"), new_name="elsewhere/b")


def test_bulk_rename_requires_propose(files, tmp_path):
    with pytest.raises(ToolExecutionError):
        call(files, "rename", path=[str(tmp_path / "a"), str(tmp_path / "b")], new_name="x")


@pytest.mark.asyncio
async def test_apply_denied_changes_nothing(files, tmp_path):
    path = tmp_path / "keep.txt"
    path.write_text("safe")
    proposed = call(files, "propose", ops=[{"op": "delete", "from": str(path)}])
    with pytest.raises(ToolExecutionError, match="approval|denied"):
        await apply(files, proposed["plan_id"], decision="deny")
    assert path.read_text() == "safe"
    with pytest.raises(ToolExecutionError, match="approval"):
        call(files, "apply", plan_id=proposed["plan_id"])


@pytest.mark.asyncio
async def test_delete_goes_to_trash(files, tmp_path, monkeypatch):
    monkeypatch.setattr(files[0], "trash_directory", tmp_path / "trash", raising=False)
    # Even an old hard-delete opt-in must not revive permanent deletion.
    monkeypatch.setenv("AI_AGENT_ENABLE_HARD_DELETE", "true")
    path = tmp_path / "keep.txt"
    path.write_text("recoverable")
    proposed = call(files, "propose", ops=[{"op": "delete", "from": str(path)}])
    seen = []
    result = await apply(files, proposed["plan_id"], seen=seen)
    assert result["ok"] and not path.exists()
    assert (tmp_path / "trash/keep.txt").read_text() == "recoverable"
    assert seen[0].detail == "\n".join(proposed["diff_lines"])
    assert seen[0].risk == "high" and not seen[0].offers_always
    assert not seen[0].requires_owner_auth


@pytest.mark.asyncio
async def test_apply_idempotent(files, tmp_path):
    source, destination = tmp_path / "a", tmp_path / "b"
    source.write_text("one")
    proposed = call(
        files, "propose", ops=[{"op": "move", "from": str(source), "to": str(destination)}]
    )
    assert (await apply(files, proposed["plan_id"]))["ok"]
    replay = await apply(files, proposed["plan_id"])
    assert replay["ok"] and replay["output"]["idempotent_replay"]
    assert destination.read_text() == "one"


def test_outside_roots_refused(files, tmp_path):
    for action, arguments in [
        ("create_folder", {"path": str(tmp_path.parent / "outside")}),
        ("copy", {"path": str(tmp_path / "a"), "to": "/etc/escape"}),
        ("propose", {"ops": [{"op": "delete", "from": "/etc/passwd"}]}),
    ]:
        with pytest.raises(ToolExecutionError):
            call(files, action, **arguments)


def test_old_tool_names_absent_from_catalog(tmp_path, schemas_dir):
    retired = {
        "search_files",
        "read_document",
        "plan_ops",
        "apply_ops",
        "create_directory",
        "open_item",
    }
    advertised = {t["name"] for t in SchemaValidator(schemas_dir).get_all_tools_for_gemini()}
    executor, _ = _build_strict_tool_executor(
        Config(gemini_api_key="test", allowed_roots=[tmp_path]), None
    )
    assert not advertised & retired
    assert not set(executor.list_plugins()) & retired
    assert "files" in advertised and "files" in executor.list_plugins()


def test_plan_mode_plan_step_uses_files_propose():
    from agent_host.adapters.modes.plan.prompts import get_plan_mode_header
    from agent_host.adapters.modes.plan.state_machine import _PLAN_MODE_PLANNER_TOOLS

    header = get_plan_mode_header(False, True, 3)
    assert "files" in header and "propose" in header and "plan_ops" not in header
    assert _PLAN_MODE_PLANNER_TOOLS == {"files"}


def test_action_class_read_vs_apply(files):
    plugin = files[0]
    read = plugin.permission_class({"action": "read"})
    apply = plugin.permission_class({"action": "apply"})
    assert read.action_class != apply.action_class
    assert not plugin.permission_class({"action": "find"}).required
    assert apply.required and apply.deferred


def test_undo_refuses_to_overwrite_later_user_changes(files, tmp_path):
    original = tmp_path / "a"
    original.write_text("original")
    changed = call(files, "rename", path=str(original), new_name="b")
    original.write_text("new user data")
    with pytest.raises(ToolExecutionError):
        call(files, "undo", undo_token=changed["undo_token"])
    assert original.read_text() == "new user data"
    assert (tmp_path / "b").read_text() == "original"


def test_copy_undo_refuses_modified_copy(files, tmp_path):
    source = tmp_path / "a"
    source.write_text("original")
    changed = call(files, "copy", path=str(source), to=str(tmp_path / "b"))
    (tmp_path / "b").write_text("edited later")
    with pytest.raises(ToolExecutionError):
        call(files, "undo", undo_token=changed["undo_token"])
    assert (tmp_path / "b").read_text() == "edited later"


@pytest.mark.asyncio
async def test_approval_is_bound_to_exact_reviewed_plan(files, tmp_path):
    first, second = tmp_path / "first", tmp_path / "second"
    first.write_text("first")
    second.write_text("second")
    plan = call(
        files, "propose", ops=[{"op": "rename", "from": str(first), "to": str(tmp_path / "new")}]
    )
    other = call(files, "propose", ops=[{"op": "delete", "from": str(second)}])

    async def approve(_request):
        return "once"

    async def swap(args):
        return await asyncio.to_thread(
            files[1].execute, "files", {**args, "plan_id": other["plan_id"]}
        )

    with pytest.raises(ToolExecutionError, match="approval"):
        await files[0].execute_scoped(
            {"action": "apply", "plan_id": plan["plan_id"]},
            ctx=SimpleNamespace(request_approval=approve, execute=swap),
        )
    assert first.exists() and second.exists()


@pytest.mark.asyncio
async def test_cancelled_approval_cannot_mutate(files, tmp_path):
    source = tmp_path / "original"
    source.write_text("keep")
    plan = call(files, "propose", ops=[{"op": "delete", "from": str(source)}])
    waiting = asyncio.Event()

    async def approve(_request):
        waiting.set()
        await asyncio.Event().wait()

    async def execute(_args):
        pytest.fail("Executor reached before approval")

    task = asyncio.create_task(
        files[0].execute_scoped(
            {"action": "apply", "plan_id": plan["plan_id"]},
            ctx=SimpleNamespace(request_approval=approve, execute=execute),
        )
    )
    await waiting.wait()
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert source.read_text() == "keep"


@pytest.mark.asyncio
async def test_files_changed_during_approval_refused(files, tmp_path):
    source = tmp_path / "original"
    source.write_text("before")
    plan = call(files, "propose", ops=[{"op": "delete", "from": str(source)}])
    source.write_text("new owner content")
    with pytest.raises(ToolExecutionError, match="changed after proposal"):
        await apply(files, plan["plan_id"])
    assert source.read_text() == "new owner content"


def test_undo_expires_after_one_hour(files, tmp_path, monkeypatch):
    from agent_host.adapters.tools.files import undo

    current = 1000.0
    monkeypatch.setattr(undo.time, "monotonic", lambda: current)
    changed = call(files, "create_folder", path=str(tmp_path / "new"))
    current += 3601
    with pytest.raises(ToolExecutionError, match="expired"):
        call(files, "undo", undo_token=changed["undo_token"])
    assert (tmp_path / "new").is_dir()


@pytest.mark.asyncio
async def test_copy_never_places_a_link_pointing_outside_the_roots(files, tmp_path):
    """Ruling 81a (fourth addendum): files never creates symlinks; a folder holding one
    is refused (the shell copies it) and its links are never followed."""
    directory = tmp_path / "source"
    directory.mkdir()
    (directory / "external").symlink_to("/etc/passwd")
    with pytest.raises(ToolExecutionError, match="symbolic links"):
        call(files, "propose", ops=[
            {"op": "copy", "from": str(directory), "to": str(tmp_path / "copy")}
        ])
    assert not (tmp_path / "copy").exists()


@pytest.mark.asyncio
async def test_trash_failure_never_hard_deletes(files, tmp_path, monkeypatch):
    source = tmp_path / "keep"
    source.write_text("safe")
    plan = call(files, "propose", ops=[{"op": "delete", "from": str(source)}])

    def refuse(_path):
        raise OSError("Trash unavailable")

    monkeypatch.setattr(files[0].changes.engine, "_trash_with_identity", refuse)
    result = await apply(files, plan["plan_id"])
    assert not result["output"]["ok"]
    assert source.read_text() == "safe"


@pytest.mark.asyncio
@pytest.mark.parametrize("action", ["create_folder", "rename", "copy", "undo"])
async def test_cancelled_queued_direct_change_cannot_mutate(files, tmp_path, action):
    source = tmp_path / "original"
    source.write_text("keep")
    arguments = {
        "create_folder": {"path": str(tmp_path / "new")},
        "rename": {"path": str(source), "new_name": "new"},
        "copy": {"path": str(source), "to": str(tmp_path / "new")},
    }
    if action == "undo":
        changed = call(files, "rename", path=str(source), new_name="new")
        arguments["undo"] = {"undo_token": changed["undo_token"]}
    before = sorted((path.name, path.read_bytes()) for path in tmp_path.iterdir())
    loop = asyncio.get_running_loop()
    started, finished = asyncio.Event(), loop.create_future()

    def worker(args):
        loop.call_soon_threadsafe(started.set)
        try:
            result = files[1].execute("files", args)
        except ToolExecutionError as exc:
            result = exc
        loop.call_soon_threadsafe(finished.set_result, result)

    async def execute(args):
        return await asyncio.to_thread(worker, args)

    # The worker is started but cannot acquire the mutation lock until after Stop.
    with files[0].changes.lock:
        task = asyncio.create_task(files[0].execute_scoped(
            {"action": action, **arguments[action]},
            ctx=SimpleNamespace(request_approval=None, execute=execute),
        ))
        await asyncio.wait_for(started.wait(), 2)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    result = await asyncio.wait_for(finished, 2)
    assert isinstance(result, ToolExecutionError), result
    assert "cancelled" in str(result)
    assert sorted((path.name, path.read_bytes()) for path in tmp_path.iterdir()) == before
