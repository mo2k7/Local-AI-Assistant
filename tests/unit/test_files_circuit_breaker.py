"""One `files` circuit breaker used to cover every action (Lane B I2).

Three ordinary owner/model mistakes (a guessed path, a bad date, a stale plan)
disabled find, read and apply for 60 s. The breaker is now keyed per action and
only internal/adapter failures count.
"""

from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files import plugin as files_plugin_module
from agent_host.contracts.types.errors import AdapterError
from agent_host.tools.executor import ToolExecutionError, ToolExecutor


class NoSpotlight:
    async def query(self, text, roots, limit):
        return []


@pytest.fixture
def tree(tmp_path: Path) -> Path:
    root = tmp_path / "root"
    (root / "Documents" / "Projects").mkdir(parents=True)
    for index in range(120):
        (root / "Documents" / f"note-{index:03}.txt").write_text(f"note {index}\n")
    (root / "Documents" / "Projects" / "real.txt").write_text("hello world")
    return root


def _executor(root: Path) -> tuple[ToolExecutor, FilesPlugin]:
    plugin = FilesPlugin(
        allowed_roots=[root], plan_store=InMemoryPlanStore(), spotlight=NoSpotlight()
    )
    return ToolExecutor(plugins=[plugin]), plugin


def _fails(executor: ToolExecutor, arguments: dict) -> str:
    with pytest.raises(ToolExecutionError) as caught:
        executor.execute("files", arguments)
    return caught.value.error_type


def test_owner_errors_never_open_the_breaker(tree: Path) -> None:
    executor, _ = _executor(tree)
    real = tree / "Documents" / "Projects" / "real.txt"
    for index in range(5):
        _fails(executor, {"action": "read", "path": str(tree / f"missing{index}.txt")})
    for _ in range(5):
        _fails(executor, {"action": "find", "query": "note", "modified_after": "not a date"})
    for _ in range(5):
        _fails(executor, {"action": "apply", "plan_id": "unknown-plan"})
    for _ in range(5):
        _fails(executor, {"action": "info", "path": "/etc/passwd"})  # outside allowed roots
    assert executor.execute("files", {"action": "read", "path": str(real)})["output"]["text"] == (
        "hello world"
    )
    found = executor.execute("files", {"action": "find", "query": "real"})["output"]["results"]
    assert [Path(row["path"]).name for row in found] == ["real.txt"]


def test_internal_failures_open_only_that_action(
    tree: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor, _ = _executor(tree)
    real = tree / "Documents" / "Projects" / "real.txt"

    def broken_reader(path, arguments):
        raise AdapterError("reader worker crashed", source="files")

    monkeypatch.setattr(files_plugin_module, "read_file", broken_reader)
    for _ in range(3):
        assert _fails(executor, {"action": "read", "path": str(real)}) != "circuit_open"
    assert _fails(executor, {"action": "read", "path": str(real)}) == "circuit_open"
    # find and info keep working while read cools down.
    found = executor.execute("files", {"action": "find", "query": "note-01"})["output"]
    assert found["results"]
    assert executor.execute("files", {"action": "info", "path": str(real)})["output"]["size"] == 11


def test_files_errors_carry_owner_error_codes(tree: Path) -> None:
    executor, _ = _executor(tree)
    assert _fails(executor, {"action": "read", "path": str(tree / "nope.txt")}) in {
        "not_found", "validation"
    }
    assert _fails(executor, {"action": "find", "query": "x", "modified_after": "bad"}) == (
        "validation"
    )
