"""The connection a run's prompt talks to: it turns the run's messages into run events.

The orchestrator sends a run's progress exactly as for a chat prompt. ``RunClient`` sits
where the owner's connection would be: status, stream, thought, tool and result messages
become ``RunEvent``s (the app reads ``run.*`` notifications, never the run's raw chat
stream); what the app must act on is forwarded raw: shell/computer/screen/device system
events and approval cards (also mirrored as ``approval`` events for the Inbox).

It presents the owner's own address, so approval answers (``tool.confirm``), device
capabilities and cancellation work exactly as for the owner's chat.
"""

from __future__ import annotations

import json
import logging
from typing import TYPE_CHECKING, Any, Final

from agent_host.contracts.types.runs import RunEventKind, RunState
from agent_host.core.runs.executor import RESTARTED_REASON, RunOutcome
from agent_host.core.services.ipc_bridge import IPCBridge

if TYPE_CHECKING:
    from agent_host.core.runs.run_manager import RunHandle

logger = logging.getLogger(__name__)

# System events the app acts on for a run (its engines and approval cards).
FORWARDED_DOMAINS: Final = frozenset({"shell", "computer", "screen", "device", "approval"})
_SUMMARY_CHARS: Final = 200
_CANCELLED_CODE: Final = -32800
DAILY_LIMIT_REASON: Final = "Daily limit reached"


def _obj(value: object) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _clip(text: object, limit: int = _SUMMARY_CHARS) -> str:
    return " ".join(str(text or "").split())[:limit]


def tool_summary(name: str, arguments: Any) -> str:
    """A short, owner-facing line for a tool call: never its raw output."""
    args = arguments if isinstance(arguments, dict) else {}
    if name == "shell":
        return _clip(args.get("command") or args.get("action") or "")
    target = next((args[key] for key in ("path", "url", "query", "task", "content")
                   if isinstance(args.get(key), str) and args[key]), "")
    action = args.get("action") if isinstance(args.get("action"), str) else ""
    return _clip(" ".join(part for part in (action, target) if part))


def _decision(value: object) -> str:
    text = str(value or "").lower()
    if text in {"once", "always", "approved", "allow", "allowed", "true"}:
        return "approved"
    if text in {"timeout", "timedout", "timed_out", "expired"}:
        return "expired"
    return "denied"


class RunClient:
    run_admitted: Final = True  # infra: a run's prompt is admitted by the RunManager

    def __init__(self, run: RunHandle) -> None:
        self._run = run
        self.request_id = run.prompt_id  # the prompt this client carries (one per start)
        self._owner: Any = run.client
        self._completed = False
        self._error: dict[str, Any] | None = None
        self._streamed = False
        self._open_approvals: dict[str, str] = {}   # approval_id → tool
        self._legacy_cards: dict[str, str] = {}     # tool → approval_id (the prompt's request id)

    # -- connection surface ------------------------------------------------------------

    @property
    def held_edits(self) -> bool:
        """A best-of-N variant with real edits: its prompt binds ``held_edits`` (Session 3)."""
        return self._run.spec.held_edits

    @property
    def address(self) -> str:
        return str(getattr(self._owner, "address", f"runs#{self._run.run_id}"))

    @property
    def is_connected(self) -> bool:
        if self._owner is None or self._run.background:
            return True
        return IPCBridge.client_is_connected(self._owner)

    def __getattr__(self, name: str) -> Any:
        if name.startswith("_") or self._owner is None:
            raise AttributeError(name)
        return getattr(self._owner, name)

    async def send(self, payload: bytes) -> None:
        try:
            message = json.loads(payload.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return
        if not isinstance(message, dict) or message.get("id") != self.request_id:
            return  # e.g. the reply to the executor's own cancel request
        try:
            await self._translate(message, payload)
        except Exception as exc:  # the run's mirror must never fail the run's own prompt
            logger.warning("run %s: a %s message wasn't mirrored (%s)", self._run.run_id,
                           message.get("type"), type(exc).__name__)

    async def _translate(self, message: dict[str, Any], payload: bytes) -> None:
        kind = message.get("type")
        if kind == "status":
            self._on_status(message)
        elif kind == "stream":
            if delta := str(message.get("delta") or ""):
                self._streamed = True
                self._run.emit(RunEventKind.TEXT, {"delta": delta})
        elif kind == "thought":
            thought = _obj(message.get("thought"))
            if text := str(thought.get("text") or ""):
                self._run.emit(RunEventKind.THOUGHT, {"delta": text})
        elif kind == "tool_call":
            await self._on_tool(message, payload)
        elif kind == "result":
            self._on_result(message)
        elif kind == "error":
            self._error = _obj(message.get("error")) or {"message": "Unknown error"}
        elif kind == "system":
            await self._on_system(message, payload)

    # -- translation -------------------------------------------------------------------

    def _on_status(self, message: dict[str, Any]) -> None:
        status, detail = str(message.get("status") or ""), _clip(message.get("detail"))
        if status == "complete":
            self._completed = True
            return
        if status == "streaming":
            return
        text = f"Using {detail}" if status == "calling_tool" and detail else (
            detail or status.replace("_", " ").capitalize())
        if text:
            self._run.emit(RunEventKind.STATUS, {"text": text})
            self._run.set_step(text)

    async def _on_tool(self, message: dict[str, Any], raw: bytes) -> None:
        tool = _obj(message.get("tool"))
        name, status = str(tool.get("name") or "tool"), str(tool.get("status") or "")
        arguments = tool.get("arguments")
        if status == "pending":
            await self._forward(raw)
            self._open_card(name, arguments if isinstance(arguments, dict) else {})
            return
        if (approval_id := self._legacy_cards.pop(name, None)) is not None:
            decision = "approved" if status in {"executing", "success"} else (
                "expired" if "timed out" in str(tool.get("error") or "").lower() else "denied")
            self._close_card(approval_id, decision)
        summary = (tool.get("result") if status == "success" else
                   tool.get("error") if status == "failed" else tool_summary(name, arguments))
        self._run.emit(RunEventKind.TOOL, {"name": name, "status": status or "executing",
                                           "summary": _clip(summary)})
        self._run.set_current_tool(name if status == "executing" else None)
        if status == "executing":
            line = tool_summary(name, arguments)
            self._run.set_step(f"{name}: {line}" if line else f"Using {name}")
        self._streamed = False

    def _open_card(self, name: str, arguments: dict[str, Any]) -> None:
        approval_id = arguments.get("approval_id")
        if isinstance(approval_id, str) and approval_id:
            payload = {
                "approval_id": approval_id, "tool": name,
                "title": _clip(arguments.get("title") or f"Allow {name}"),
                "detail": str(arguments.get("detail") or "")[:4000],
                "risk": str(arguments.get("risk") or "medium"),
                "requires_owner_auth": arguments.get("requires_owner_auth") is True,
                "expires_at_ms": arguments.get("expires_at_ms")
                if isinstance(arguments.get("expires_at_ms"), int) else None,
            }
        else:
            # A confirm card answered by request id (tool.confirm{request_id: <prompt id>}).
            approval_id = self.request_id
            self._legacy_cards[name] = approval_id
            payload = {
                "approval_id": approval_id, "tool": name, "title": f"Allow {name}",
                "detail": json.dumps(arguments, ensure_ascii=False, default=str)[:4000],
                "risk": "medium", "requires_owner_auth": False, "expires_at_ms": None,
            }
        self._open_approvals[approval_id] = name
        self._run.emit(RunEventKind.APPROVAL, payload)
        self._run.approvals(+1)

    def _close_card(self, approval_id: str, decision: str) -> None:
        if self._open_approvals.pop(approval_id, None) is None:
            return
        self._run.emit(RunEventKind.APPROVAL_RESOLVED, {"approval_id": approval_id,
                                                        "decision": decision})
        self._run.approvals(-1)

    def _on_result(self, message: dict[str, Any]) -> None:
        result = _obj(message.get("result"))
        content = str(result.get("content") or "")
        if content and not self._streamed:
            self._run.emit(RunEventKind.TEXT, {"delta": content})
        self._streamed = False
        usage = result.get("usage")
        if isinstance(usage, dict):
            models = usage.get("models") if isinstance(usage.get("models"), list) else []
            self._run.record_usage_counts(
                str(models[-1]) if models else "", *(
                    int(usage[key]) if isinstance(usage.get(key), int) else 0
                    for key in ("tokens_in", "tokens_out", "tokens_thinking", "tokens_cached")))

    async def _on_system(self, message: dict[str, Any], raw: bytes) -> None:
        system = _obj(message.get("system"))
        domain = system.get("domain")
        if domain not in FORWARDED_DOMAINS:
            return  # task/step/plan/doc journal events belong to a chat's own timeline
        await self._forward(raw)
        payload = _obj(system.get("payload"))
        if domain == "approval" and system.get("action") == "resolved":
            approval_id = payload.get("approval_id")
            if isinstance(approval_id, str):
                self._close_card(approval_id, _decision(payload.get("decision")))

    async def _forward(self, raw: bytes) -> None:
        if self._owner is None or not IPCBridge.client_is_connected(self._owner):
            return
        try:
            await self._owner.send(raw)
        except Exception as exc:  # a closing socket must not fail the run's prompt
            logger.debug("run %s: forward failed (%s)", self._run.run_id, type(exc).__name__)

    # -- outcome -----------------------------------------------------------------------

    def close_open_cards(self) -> None:
        for approval_id in list(self._open_approvals):
            self._close_card(approval_id, "denied")

    def outcome(self) -> RunOutcome:
        self.close_open_cards()
        if self._error is not None:
            data = _obj(self._error.get("data"))
            reason = data.get("reason")
            if reason == "busy":
                return RunOutcome(RunState.QUEUED, requeue=True)
            if self._error.get("code") == _CANCELLED_CODE:
                # Only a stop someone asked for has a reason (the owner's, a disconnect, a
                # budget); a bare cancel is the backend shutting down under the run.
                return RunOutcome(RunState.STOPPED, reason="" if self._run.stopping else RESTARTED_REASON)
            message = _clip(self._error.get("message") or "The run failed", 2000)
            if reason == "spend_limit_reached":
                return RunOutcome(RunState.FAILED, reason=DAILY_LIMIT_REASON, error=message)
            return RunOutcome(RunState.FAILED, error=message)
        if self._completed:
            return RunOutcome(RunState.DONE)
        if self._run.stopping:
            return RunOutcome(RunState.STOPPED)
        if self._owner is not None and not IPCBridge.client_is_connected(self._owner):
            return RunOutcome(RunState.STOPPED, reason="The app disconnected")
        return RunOutcome(RunState.FAILED, error="The run ended without an answer")
