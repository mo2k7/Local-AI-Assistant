"""Runs execute as prompts: the same pipeline, rules and tools as the owner's chat.

``PromptRunExecutor`` gives each run its own chat session (so its own conversation and
shell session), then hands ``handle_prompt`` a request whose id is the run's prompt id (the
run id; ``<run id>.<n>`` once a rewind or resume starts it again) and a ``RunClient`` in place
of the owner's connection. Stop goes through the real ``cancel``
handler, the same path as the Stop button.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable, Mapping
from typing import TYPE_CHECKING, Any

from agent_host.contracts.types.domain import MemoryMode
from agent_host.contracts.types.projects import scope_for_workspace
from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.contracts.types.runs import RunState
from agent_host.core.runs.executor import RunOutcome
from agent_host.core.runs.run_client import RunClient
from agent_host.core.services.blocking_workers import WorkerCapacityError

if TYPE_CHECKING:
    from agent_host.core.runs.run_manager import RunHandle

logger = logging.getLogger(__name__)

Handler = Callable[[Any, Any], Awaitable[None]]
_TITLE_CHARS = 80


def session_title(task: str) -> str:
    first = next((line.strip() for line in task.splitlines() if line.strip()), "Agent run")
    return first if len(first) <= _TITLE_CHARS else first[:_TITLE_CHARS - 1] + "…"


class PromptRunExecutor:
    def __init__(self, *, handle_prompt: Handler, handle_cancel: Handler, memory: Any,
                 active_tasks: Mapping[str, asyncio.Task[Any]]) -> None:
        self._handle_prompt, self._handle_cancel = handle_prompt, handle_cancel
        self._memory, self._active_tasks = memory, active_tasks

    async def execute(self, run: RunHandle) -> RunOutcome:
        if run.stopping:
            return RunOutcome(RunState.STOPPED)
        try:
            session_id = await self._session(run)
        except LookupError:
            return RunOutcome(RunState.FAILED, error="That conversation no longer exists.")
        except WorkerCapacityError:
            return RunOutcome(RunState.QUEUED, requeue=True)
        # Stop may have arrived before this run had a registered prompt to cancel.
        if run.stopping:
            return RunOutcome(RunState.STOPPED)
        run.begin_invocation()
        client = RunClient(run)
        spec = run.spec
        params: dict[str, Any] = {
            "prompt": spec.task, "session_id": session_id,
            "execution_mode": spec.mode.value, "deep_think": spec.deep_think,
            "thought_summaries": True,
            # Session 2 binds the run's skills; Session 5 its workspace's access mode.
            "skill_mode": spec.skill_mode, "skills": list(spec.skills),
            "workspace_id": spec.workspace_id,
            # Attached files: handle_prompt checks each one exactly as for a chat prompt.
            "input_paths": list(spec.input_paths),
        }
        if spec.model:
            params["model"] = spec.model
        try:
            await self._handle_prompt(
                IncomingRequest(id=client.request_id, method="prompt", params=params), client)
        except WorkerCapacityError:  # the backend's workers are busy: try again shortly
            return RunOutcome(RunState.QUEUED, requeue=True)
        task = self._active_tasks.get(client.request_id)
        if task is not None:
            # The prompt's own Stop, timeout and error paths end it; never cancel it from here.
            await asyncio.wait({task})
        return client.outcome()

    async def stop(self, run: RunHandle) -> None:
        await self._handle_cancel(
            IncomingRequest(id=f"stop-{run.run_id}", method="cancel",
                            params={"request_id": run.prompt_id}),
            RunClient(run))

    async def _session(self, run: RunHandle) -> str:
        if run.session_id is not None:
            if await asyncio.to_thread(self._memory.get_session, run.session_id) is None:
                raise LookupError(run.session_id)
            return run.session_id
        # Projects (Session 4): a run in a project's workspace gets a chat in that project, so
        # it reads and writes that project's memory and nothing else.
        # An agent delegated from a chat starts in the default workspace (Session 3): it belongs
        # to its lead chat's (signed) project, so project context never leaks into general.
        lead = getattr(run.spec, "lead_session", None)
        lead_record = await asyncio.to_thread(self._memory.get_session, lead) if lead else None
        if lead_record is not None:
            project_id = lead_record.project_id
        else:
            try:
                project_id = scope_for_workspace(run.spec.workspace_id).project_id
            except ValueError:
                project_id = None
        record = await asyncio.to_thread(
            self._memory.create_session, title=session_title(run.spec.task),
            memory_mode=MemoryMode.ON, project_id=project_id)
        run.session_id = str(record.session_id)
        return run.session_id
