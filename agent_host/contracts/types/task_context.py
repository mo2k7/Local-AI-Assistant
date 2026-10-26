"""Task identity for one owner request (D-03, X-6). Stdlib only.

The prompt task binds a TaskContext; asyncio.to_thread and create_task copy it, so deep code
(files worker threads, the approval port, the shell and notes plugins) reads it without any
signature change. Nothing in the model's reach can set or read it.
"""

from __future__ import annotations

import re
import uuid
from contextvars import ContextVar, Token
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Final, Literal

if TYPE_CHECKING:
    from agent_host.contracts.ports.task_recorder import TaskEvents, TaskRecorder

TASK_ID_PATTERN: Final = re.compile(r"^task-[0-9a-f]{32}$")
TaskOrigin = Literal["prompt", "shell_rerun"]


def new_task_id() -> str:
    """The only way a task id is made (D-03): never from model or app input."""
    return "task-" + uuid.uuid4().hex


def is_task_id(value: object) -> bool:
    return isinstance(value, str) and TASK_ID_PATTERN.fullmatch(value) is not None


@dataclass(frozen=True)
class TaskContext:
    task_id: str
    request_id: str
    session_id: str
    origin: TaskOrigin
    started_at_ms: int
    # None when receipts are not wired (tests, iOS proxy paths): recording is skipped.
    recorder: TaskRecorder | None = field(default=None, compare=False, repr=False)
    # The task's request-scoped event emitter (P2-D13; requested by P1, P5, P7). None when
    # unwired: callers then fall back to the bridge or skip the event.
    events: TaskEvents | None = field(default=None, compare=False, repr=False)


_CURRENT_TASK: ContextVar[TaskContext | None] = ContextVar(
    "agent_host_current_task", default=None
)


def current_task() -> TaskContext | None:
    return _CURRENT_TASK.get()


def bind_task(context: TaskContext) -> Token[TaskContext | None]:
    return _CURRENT_TASK.set(context)


def reset_task(token: Token[TaskContext | None]) -> None:
    _CURRENT_TASK.reset(token)
