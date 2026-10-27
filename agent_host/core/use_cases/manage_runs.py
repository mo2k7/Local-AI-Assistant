"""``run.*`` IPC: start, watch, steer and stop agent runs (docs/runs-protocol.md).

Replies are result messages whose ``content`` is a JSON string. Notifications use the system
lifecycle envelope, domain ``run``, the run id as the envelope id; one per-run ``seq``.
Errors carry a stable ``data.reason`` (contracts/types/ipc_errors.py).
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Awaitable, Callable
from typing import Any, Final

from agent_host.contracts.ports.runs import (
    RunEndedError,
    RunNotFoundError,
    TooManyRunsError,
    UnknownCheckpointError,
    UnknownQuestionError,
)
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import IncomingRequest, ResultMessage, SystemMessage
from agent_host.contracts.types.runs import (
    MAX_RULE_CHARS,
    MAX_STEER_CHARS,
    RunBudget,
    RunEvent,
    RunEventKind,
    RunId,
    RunSpec,
    SteerHow,
    is_run_id,
)
from agent_host.core.runs.chat_steering import ChatSteering, SteerNotOwnerError
from agent_host.core.runs.run_manager import RunManager

logger = logging.getLogger(__name__)

RUN_METHODS: Final = ("run.start", "run.stop", "run.list", "run.subscribe", "run.unsubscribe",
                      "run.steer", "run.pin", "run.unpin", "run.rewind", "run.resume",
                      "run.budget", "run.answer", "run.pause", "run.continue")
SessionExists = Callable[[str], Awaitable[bool]]


class _Refused(Exception):
    def __init__(self, reason: ErrorReason, message: str) -> None:
        super().__init__(message)
        self.reason, self.message = reason, message


def notification(event: RunEvent, snapshot: Callable[[], dict[str, Any]]) -> SystemMessage:
    """The wire message for one run event (§3)."""
    if event.kind is RunEventKind.STATE:
        return SystemMessage.lifecycle_event(event.id, domain="run", action="state",
                                             payload={"seq": event.seq, "run": snapshot()})
    if event.kind is RunEventKind.STEER_STATUS:
        return SystemMessage.lifecycle_event(event.id, domain="run", action="steer_status",
                                             payload={"id": event.id, "seq": event.seq,
                                                      **event.payload})
    return SystemMessage.lifecycle_event(event.id, domain="run", action="event",
                                         payload=event.to_wire())


class RunUseCases:
    def __init__(self, *, runs: RunManager, session_exists: SessionExists | None = None,
                 chat_steering: ChatSteering | None = None) -> None:
        self._runs, self._session_exists = runs, session_exists
        self._chat_steering = chat_steering
        self._subscriptions: dict[tuple[int, str], asyncio.Task[None]] = {}

    def register(self, server: Any) -> None:
        for method in RUN_METHODS:
            server.register_handler(method, getattr(self, "handle_" + method.split(".", 1)[1]))
        if self._chat_steering is not None:
            server.register_handler("prompt.steer", self.handle_prompt_steer)
            server.register_handler("prompt.pause", self.handle_prompt_pause)
            server.register_handler("prompt.continue", self.handle_prompt_continue)

    async def handle_prompt_pause(self, request: IncomingRequest, client: Any) -> None:
        """`prompt.pause{request_id}`: pause the owner's own chat prompt after this step."""
        await self._prompt_pause_control(request, client, pause=True)

    async def handle_prompt_continue(self, request: IncomingRequest, client: Any) -> None:
        """`prompt.continue{request_id}`: the paused chat prompt goes on."""
        await self._prompt_pause_control(request, client, pause=False)

    async def _prompt_pause_control(self, request: IncomingRequest, client: Any, *,
                                    pause: bool) -> None:
        async def control() -> dict[str, Any]:
            assert self._chat_steering is not None
            request_id = request.params.get("request_id")
            if not isinstance(request_id, str) or not 0 < len(request_id) <= 200:
                raise _Refused("invalid_params", "request_id must be a prompt request id")
            steering = self._chat_steering
            try:
                state = await (steering.pause(request_id, client) if pause
                               else steering.continue_(request_id, client))
            except SteerNotOwnerError:
                raise _Refused("not_owner", "That request belongs to another window") from None
            except LookupError:
                raise _Refused("not_in_flight", "That request has already finished") from None
            return {"state": state}
        await self._reply(request, client, control)

    async def handle_prompt_steer(self, request: IncomingRequest, client: Any) -> None:
        """`prompt.steer{request_id, text, how}`: correct the owner's own running chat prompt."""
        async def steer() -> dict[str, Any]:
            assert self._chat_steering is not None
            request_id = request.params.get("request_id")
            if not isinstance(request_id, str) or not 0 < len(request_id) <= 200:
                raise _Refused("invalid_params", "request_id must be a prompt request id")
            text = self._text(request, "text", MAX_STEER_CHARS)
            try:
                how = SteerHow(str(request.params.get("how", SteerHow.NEXT_STEP.value)))
            except ValueError:
                raise _Refused("invalid_params", "how must be next_step, queue or interrupt") from None
            try:
                return {"steer_id": await self._chat_steering.steer(request_id, client, text, how)}
            except SteerNotOwnerError:
                raise _Refused("not_owner", "That request belongs to another window") from None
            except LookupError:
                raise _Refused("not_in_flight", "That request has already finished") from None
        await self._reply(request, client, steer)

    # -- handlers --------------------------------------------------------------------

    async def handle_start(self, request: IncomingRequest, client: Any) -> None:
        async def start() -> dict[str, Any]:
            try:
                # Every app request carries a correlation_id; the spec refuses unknown fields.
                spec = RunSpec.from_wire({key: value for key, value in request.params.items()
                                          if key != "correlation_id"})
            except ValueError as exc:
                raise _Refused("invalid_params", str(exc)) from None
            if spec.continues_session is not None and self._session_exists is not None and (
                    not await self._session_exists(spec.continues_session)):
                raise _Refused("invalid_params", "That conversation no longer exists")
            try:
                run_id = await self._runs.start(spec, client=client)
            except ValueError as exc:  # continues a run that is still going
                raise _Refused("invalid_params", str(exc)) from None
            return {"run": self._runs.get(run_id).to_wire()}
        await self._reply(request, client, start)

    async def handle_stop(self, request: IncomingRequest, client: Any) -> None:
        async def stop() -> dict[str, Any]:
            return {"run": (await self._runs.stop(self._id(request))).to_wire()}
        await self._reply(request, client, stop)

    async def handle_list(self, request: IncomingRequest, client: Any) -> None:
        async def listing() -> dict[str, Any]:
            return {"runs": [snapshot.to_wire() for snapshot in self._runs.list()]}
        await self._reply(request, client, listing)

    async def handle_subscribe(self, request: IncomingRequest, client: Any) -> None:
        async def subscribe() -> dict[str, Any]:
            run_id = self._id(request)
            from_seq = request.params.get("from_seq", 0)
            if isinstance(from_seq, bool) or not isinstance(from_seq, int) or from_seq < 0:
                raise _Refused("invalid_params", "from_seq must be an integer >= 0")
            snapshot = self._runs.get(run_id)
            key = (id(client), run_id)
            if (previous := self._subscriptions.pop(key, None)) is not None:
                previous.cancel()
            task = asyncio.get_running_loop().create_task(self._forward(client, run_id, from_seq))
            self._subscriptions[key] = task
            task.add_done_callback(lambda done: self._forget(key, done))
            return {"run": snapshot.to_wire()}
        await self._reply(request, client, subscribe)

    async def handle_unsubscribe(self, request: IncomingRequest, client: Any) -> None:
        async def unsubscribe() -> dict[str, Any]:
            run_id = self._id(request)
            if (task := self._subscriptions.pop((id(client), run_id), None)) is not None:
                task.cancel()
            return {}
        await self._reply(request, client, unsubscribe)

    async def handle_steer(self, request: IncomingRequest, client: Any) -> None:
        async def steer() -> dict[str, Any]:
            run_id = self._id(request)
            text = self._text(request, "text", MAX_STEER_CHARS)
            try:
                how = SteerHow(str(request.params.get("how")))
            except ValueError:
                raise _Refused("invalid_params", "how must be next_step, queue or interrupt") from None
            return {"steer_id": await self._runs.steer(run_id, text, how)}
        await self._reply(request, client, steer)

    async def handle_pin(self, request: IncomingRequest, client: Any) -> None:
        async def pin() -> dict[str, Any]:
            run_id = self._id(request)
            rule = await self._runs.pin(run_id, self._text(request, "rule", MAX_RULE_CHARS))
            return {"rule_id": rule.rule_id}
        await self._reply(request, client, pin)

    async def handle_unpin(self, request: IncomingRequest, client: Any) -> None:
        async def unpin() -> dict[str, Any]:
            await self._runs.unpin(self._id(request), self._text(request, "rule_id", 64))
            return {}
        await self._reply(request, client, unpin)

    async def handle_rewind(self, request: IncomingRequest, client: Any) -> None:
        async def rewind() -> dict[str, Any]:
            run_id = self._id(request)
            checkpoint = self._text(request, "checkpoint", 64)
            snapshot, undone = await self._runs.rewind_with_count(run_id, checkpoint)
            return {"run": snapshot.to_wire(), "undone": undone}
        await self._reply(request, client, rewind)

    async def handle_resume(self, request: IncomingRequest, client: Any) -> None:
        async def resume() -> dict[str, Any]:
            return {"run": (await self._runs.resume(self._id(request))).to_wire()}
        await self._reply(request, client, resume)

    async def handle_pause(self, request: IncomingRequest, client: Any) -> None:
        async def pause() -> dict[str, Any]:
            return {"run": (await self._runs.pause(self._id(request))).to_wire()}
        await self._reply(request, client, pause)

    async def handle_continue(self, request: IncomingRequest, client: Any) -> None:
        async def go_on() -> dict[str, Any]:
            return {"run": (await self._runs.continue_run(self._id(request))).to_wire()}
        await self._reply(request, client, go_on)

    async def handle_budget(self, request: IncomingRequest, client: Any) -> None:
        async def budget() -> dict[str, Any]:
            run_id = self._id(request)
            try:
                caps = RunBudget.from_wire(request.params.get("budget"))
            except ValueError as exc:
                raise _Refused("invalid_params", str(exc)) from None
            return {"run": (await self._runs.set_budget(run_id, caps)).to_wire()}
        await self._reply(request, client, budget)

    async def handle_answer(self, request: IncomingRequest, client: Any) -> None:
        async def answer() -> dict[str, Any]:
            run_id = self._id(request)
            await self._runs.answer(run_id, self._text(request, "question_id", 64),
                                    self._text(request, "choice", 32))
            return {}
        await self._reply(request, client, answer)

    # -- connection lifecycle -------------------------------------------------------

    async def client_disconnected(self, client: Any) -> None:
        for key in [key for key in self._subscriptions if key[0] == id(client)]:
            if (task := self._subscriptions.pop(key, None)) is not None:
                task.cancel()
        await self._runs.client_disconnected(client)

    # -- internals -------------------------------------------------------------------

    async def _forward(self, client: Any, run_id: RunId, from_seq: int) -> None:
        async for event in self._runs.subscribe(run_id, from_seq=from_seq):
            message = notification(event, lambda: self._snapshot_wire(run_id))
            try:
                await client.send(message.to_bytes())
            except Exception:  # the connection went away: the subscription ends with it
                return

    def _snapshot_wire(self, run_id: RunId) -> dict[str, Any]:
        return self._runs.get(run_id).to_wire()

    def _forget(self, key: tuple[int, str], task: asyncio.Task[None]) -> None:
        if self._subscriptions.get(key) is task:
            del self._subscriptions[key]

    @staticmethod
    def _id(request: IncomingRequest) -> RunId:
        value = request.params.get("id")
        if not is_run_id(value):
            raise _Refused("invalid_params", "id must be a run id")
        return RunId(str(value))

    @staticmethod
    def _text(request: IncomingRequest, name: str, limit: int) -> str:
        value = request.params.get(name)
        if not isinstance(value, str) or not value.strip() or len(value) > limit:
            raise _Refused("invalid_params", f"{name} must be 1-{limit} characters")
        return value

    async def _reply(self, request: IncomingRequest, client: Any,
                     body: Callable[[], Awaitable[dict[str, Any]]]) -> None:
        try:
            result = await body()
        except _Refused as refused:
            await client.send(reason_error(request.id, refused.reason, refused.message).to_bytes())
            return
        except (RunNotFoundError, UnknownCheckpointError, UnknownQuestionError) as exc:
            what = {RunNotFoundError: "run", UnknownCheckpointError: "checkpoint",
                    UnknownQuestionError: "question"}[type(exc)]
            await client.send(reason_error(request.id, "not_found", f"No such {what}",
                                           extra={"what": what}).to_bytes())
            return
        except RunEndedError:
            await client.send(reason_error(request.id, "not_in_flight",
                                           "That run has already ended").to_bytes())
            return
        except TooManyRunsError as exc:
            await client.send(reason_error(request.id, "cap", str(exc)).to_bytes())
            return
        except ValueError as exc:  # a limit inside the engine (e.g. too many pinned rules)
            await client.send(reason_error(request.id, "invalid_params", str(exc)).to_bytes())
            return
        await client.send(ResultMessage.create(request.id, json.dumps(result)).to_bytes())
