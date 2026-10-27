"""Projects (Session 4): a run in a project's workspace gets a chat in that project."""

from __future__ import annotations

from types import SimpleNamespace

import pytest

from agent_host.core.runs.prompt_executor import PromptRunExecutor

pytestmark = pytest.mark.asyncio


class _Memory:
    def __init__(self) -> None:
        self.created: list[dict] = []

    def create_session(self, **kwargs):
        self.created.append(kwargs)
        return SimpleNamespace(session_id=f"s-{len(self.created)}")

    def get_session(self, _session_id):
        return None


def _executor(memory: _Memory) -> PromptRunExecutor:
    async def nothing(*_args, **_kwargs):
        return None
    return PromptRunExecutor(handle_prompt=nothing, handle_cancel=nothing, memory=memory, active_tasks={})


@pytest.mark.parametrize(("workspace", "project"), [
    ("ledger-app", "ledger-app"), ("general", None), ("default", None), ("../bad", None),
])
async def test_a_runs_chat_belongs_to_its_workspaces_project(workspace: str, project: str | None) -> None:
    memory = _Memory()
    run = SimpleNamespace(session_id=None, spec=SimpleNamespace(task="Summarize Q3", workspace_id=workspace))
    session_id = await _executor(memory)._session(run)  # noqa: SLF001 - the run's chat, as the executor makes it
    assert session_id == "s-1"
    assert memory.created[-1]["project_id"] == project
