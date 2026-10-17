"""Security acceptance tests for the LangGraph tool pipeline.

These tests prove that, on the LangGraph path, tool calls go through the
same safeguards as the live orchestrator path:

* an invalid-schema tool call is rejected before anything executes;
* execution goes through the REAL ``ToolExecutor``: plugin ``validate``,
  rate limit, circuit breaker and per-call idempotency ids;
* ``apply_ops`` waits for the existing ``tool.confirm`` handshake, answered
  through the REAL ``InfrastructureHandlers.handle_tool_confirm``.  If
  approved it executes; if denied or timed out it does not;
* ``computer_use`` never fabricates success and never reaches its plugin.
"""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any
from unittest.mock import AsyncMock, MagicMock

import pytest
from langchain_core.messages import AIMessage, ToolMessage

from agent_host.adapters.langchain.graph.agent_graph import build_agent_graph, tool_node
from agent_host.contracts.types.domain import ExecutionMode, MemoryMode, MemoryContextBundle, PreparedPrompt
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Success
from agent_host.core.handlers.infrastructure import InfrastructureHandlers
from agent_host.core.reliability import ToolCircuitBreaker
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutor

SCHEMAS_DIR = Path(__file__).resolve().parents[2] / "schemas"
REQUEST_ID = "req-guard-1"
CLIENT_ADDRESS = "client-A"


# =========================================================================
# Doubles
# =========================================================================


class SpyPlugin:
    """Minimal ToolPlugin that records every execute/validate call."""

    def __init__(
        self,
        name: str,
        *,
        results: list[Any] | None = None,
        validate_error: Exception | None = None,
    ) -> None:
        self._name = name
        self._results = list(results or [])
        self._validate_error = validate_error
        self.executed: list[dict[str, Any]] = []
        self.validated: list[dict[str, Any]] = []

    @property
    def name(self) -> str:
        return self._name

    @property
    def description(self) -> str:
        return f"spy {self._name}"

    @property
    def input_schema(self) -> dict[str, Any]:
        return {"type": "object", "properties": {}}

    def validate(self, arguments: dict[str, Any]) -> dict[str, Any]:
        self.validated.append(dict(arguments))
        if self._validate_error is not None:
            raise self._validate_error
        return arguments

    def execute(self, arguments: Any) -> Any:
        self.executed.append(dict(arguments))
        if self._results:
            return self._results.pop(0)
        return Success({"ok": True, "summary": f"{self._name} ran"})

    def health_check(self) -> Any:
        return Success(True)


class FakeClient:
    def __init__(self, address: str = CLIENT_ADDRESS) -> None:
        self.address = address
        self.sent: list[dict[str, Any]] = []

    async def send(self, payload: bytes) -> None:
        self.sent.append(json.loads(payload))


class FakeRequest:
    def __init__(self, params: dict[str, Any]) -> None:
        self.id = "confirm-1"
        self.method = "tool.confirm"
        self.params = params


def _ipc_bridge(captured: list[dict[str, Any]]) -> MagicMock:
    bridge = MagicMock()
    bridge.is_request_in_flight.return_value = True
    bridge.client_is_connected.return_value = True

    async def _send(*, client: Any, request_id: str, payload: bytes, require_in_flight: bool) -> None:
        captured.append(json.loads(payload))

    bridge.send_request_message = AsyncMock(side_effect=_send)
    return bridge


def _confirm_handler(pending: dict[str, Any]) -> InfrastructureHandlers:
    """The real tool.confirm handler, bound to the shared pending registry."""
    infra = InfrastructureHandlers.__new__(InfrastructureHandlers)
    infra._pending_tool_confirmations = pending
    return infra


def _ai(*calls: tuple[str, dict[str, Any], str]) -> AIMessage:
    return AIMessage(
        content="",
        tool_calls=[{"name": n, "args": a, "id": i} for n, a, i in calls],
    )


class Harness:
    """Real validator + real ToolExecutor + real confirm handler around tool_node."""

    def __init__(
        self,
        plugins: list[SpyPlugin],
        *,
        circuit_breaker: ToolCircuitBreaker | None = None,
        confirmation_timeout_seconds: float = 2.0,
        execution_mode: ExecutionMode = ExecutionMode.DIRECT,
        overrides: dict[str, Any] | None = None,
    ) -> None:
        self.captured: list[dict[str, Any]] = []
        self.client = FakeClient()
        self.pending: dict[str, Any] = {}
        self.executor = ToolExecutor(plugins=plugins, circuit_breaker=circuit_breaker)
        self.plugins = {p.name: p for p in plugins}
        self.execution_mode = execution_mode
        bound = {}
        for name in [p.name for p in plugins] + ["computer_use", "manage_notes"]:
            tool = MagicMock()
            tool.ainvoke = AsyncMock(side_effect=AssertionError("bound tool must never run"))
            bound[name] = tool
        self.cfg: dict[str, Any] = {
            "ipc_bridge": _ipc_bridge(self.captured),
            "client": self.client,
            "request_id": REQUEST_ID,
            "tools_by_name": bound,
            "validator": SchemaValidator(SCHEMAS_DIR),
            "tool_executor": self.executor,
            "tool_timeout_seconds": 5.0,
            "pending_tool_confirmations": self.pending,
            "confirmation_timeout_seconds": confirmation_timeout_seconds,
            "destructive_tool_names": frozenset({"apply_ops"}),
            "plan_mode_allowed_tools": frozenset({"search_files", "planner", "plan_ops"}),
            "async_plugins": {},
            "audit_logger": None,
            "event_bus": None,
            "mode_handler": None,
        }
        self.cfg.update(overrides or {})
        self.confirm = _confirm_handler(self.pending)

    def state(self, message: AIMessage) -> dict[str, Any]:
        return {
            "messages": [message],
            "request_id": REQUEST_ID,
            "execution_mode": self.execution_mode,
            "chain_depth": 1,
            "teacher_completion_tools_used": [],
        }

    async def run(self, message: AIMessage) -> list[dict[str, Any]]:
        result = await tool_node(self.state(message), {"configurable": self.cfg})
        return [json.loads(m.content) for m in result["messages"]]

    async def run_answering(
        self, message: AIMessage, approved: bool | None, *, client: FakeClient | None = None,
    ) -> list[dict[str, Any]]:
        """Run tool_node and answer the pending confirmation via IPC tool.confirm.

        ``approved=None`` never answers (exercises the timeout path).
        """
        task = asyncio.create_task(self.run(message))
        if approved is not None:
            for _ in range(200):
                if REQUEST_ID in self.pending:
                    break
                await asyncio.sleep(0.005)
            assert REQUEST_ID in self.pending, "tool_node never asked for confirmation"
            await self.confirm.handle_tool_confirm(
                FakeRequest({"request_id": REQUEST_ID, "approved": approved}),
                client or self.client,
            )
        return await asyncio.wait_for(task, timeout=5.0)

    def statuses(self) -> list[str]:
        return [m.get("status", "") for m in self.captured if m.get("type") == "status"]


# =========================================================================
# Schema validation
# =========================================================================


class TestSchemaValidation:
    @pytest.mark.asyncio
    async def test_missing_required_field_rejected_before_execution(self) -> None:
        spy = SpyPlugin("search_files")
        h = Harness([spy])

        [result] = await h.run(_ai(("search_files", {}, "c1")))

        assert result["ok"] is False
        assert "validation failed" in result["error"].lower()
        assert spy.executed == [] and spy.validated == []

    @pytest.mark.asyncio
    async def test_unknown_property_rejected_before_execution(self) -> None:
        spy = SpyPlugin("search_files")
        h = Harness([spy])

        [result] = await h.run(_ai(("search_files", {"query": "x", "evil": True}, "c1")))

        assert result["ok"] is False
        assert spy.executed == []

    @pytest.mark.asyncio
    async def test_invalid_apply_ops_never_prompts_or_executes(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy])

        [result] = await h.run(_ai(("apply_ops", {"plan_id": 123}, "c1")))

        assert result["ok"] is False
        assert spy.executed == []
        assert "awaiting_approval" not in h.statuses()

    @pytest.mark.asyncio
    async def test_missing_validator_fails_closed(self) -> None:
        spy = SpyPlugin("search_files")
        h = Harness([spy], overrides={"validator": None})

        [result] = await h.run(_ai(("search_files", {"query": "x"}, "c1")))

        assert result["ok"] is False
        assert spy.executed == []

    @pytest.mark.asyncio
    async def test_async_plugin_validated_against_schema_first(self) -> None:
        notes = MagicMock()
        notes.execute = AsyncMock(return_value=Success({"note_id": "n1"}))
        ctx = object()
        h = Harness([], overrides={"async_plugins": {"manage_notes": notes}, "note_tool_ctx": ctx})

        [bad] = await h.run(_ai(("manage_notes", {"action": "explode"}, "c1")))
        notes.execute.assert_not_called()
        assert bad["ok"] is False

        [good] = await h.run(_ai(("manage_notes", {"action": "create", "title": "t"}, "c2")))
        notes.execute.assert_awaited_once()
        assert notes.execute.await_args.kwargs["ctx"] is ctx
        assert good == {"note_id": "n1"}


# =========================================================================
# ToolExecutor pipeline
# =========================================================================


class TestToolExecutorPipeline:
    @pytest.mark.asyncio
    async def test_rate_limit_enforced(self) -> None:
        spy = SpyPlugin("search_files")
        h = Harness([spy])
        h.executor._RATE_LIMIT_MAX_CALLS = {"search_files": 1}

        first, second = await h.run(_ai(
            ("search_files", {"query": "a"}, "c1"),
            ("search_files", {"query": "b"}, "c2"),
        ))

        assert first["ok"] is True
        assert second["ok"] is False
        assert "rate limit" in second["error"].lower()
        assert len(spy.executed) == 1

    @pytest.mark.asyncio
    async def test_circuit_breaker_opens(self) -> None:
        failure = Failure(AgentError(code=ErrorCode.INTERNAL, message="boom", retryable=False))
        spy = SpyPlugin("search_files", results=[failure])
        h = Harness([spy], circuit_breaker=ToolCircuitBreaker(failure_threshold=1))

        first, second = await h.run(_ai(
            ("search_files", {"query": "a"}, "c1"),
            ("search_files", {"query": "b"}, "c2"),
        ))

        assert first["ok"] is False and "boom" in first["error"]
        assert second["ok"] is False and "circuit breaker" in second["error"].lower()
        assert len(spy.executed) == 1

    @pytest.mark.asyncio
    async def test_plugin_validate_runs_before_execute(self) -> None:
        spy = SpyPlugin("search_files", validate_error=ValueError("bad folder"))
        h = Harness([spy])

        [result] = await h.run(_ai(("search_files", {"query": "a"}, "c1")))

        assert result["ok"] is False and "bad folder" in result["error"]
        assert len(spy.validated) == 1 and spy.executed == []

    @pytest.mark.asyncio
    async def test_same_tool_twice_gets_distinct_idempotency_ids(self) -> None:
        spy = SpyPlugin("search_files")
        h = Harness([spy])

        results = await h.run(_ai(
            ("search_files", {"query": "a"}, "c1"),
            ("search_files", {"query": "a"}, "c2"),
        ))

        assert [r["ok"] for r in results] == [True, True]
        assert len(spy.executed) == 2
        assert not any(r.get("idempotent_replay") for r in results)

    @pytest.mark.asyncio
    async def test_runs_off_loop_with_tool_timeout(self) -> None:
        spy = SpyPlugin("search_files")
        calls: list[dict[str, Any]] = []

        async def run_blocking(**kwargs: Any) -> Any:
            calls.append(kwargs)
            return await asyncio.to_thread(kwargs["func"], *kwargs["args"])

        h = Harness([spy], overrides={"run_blocking": run_blocking, "tool_timeout_seconds": 7.5})

        [result] = await h.run(_ai(("search_files", {"query": "a"}, "c1")))

        assert result["ok"] is True
        assert calls[0]["label"] == "tool.execute"
        assert calls[0]["timeout_seconds"] == 7.5
        assert calls[0]["func"] == h.executor.execute

    @pytest.mark.asyncio
    async def test_missing_executor_fails_closed(self) -> None:
        h = Harness([SpyPlugin("search_files")], overrides={"tool_executor": None})

        [result] = await h.run(_ai(("search_files", {"query": "a"}, "c1")))

        assert result["ok"] is False


# =========================================================================
# Destructive-op confirmation (apply_ops)
# =========================================================================


class TestApplyOpsConfirmation:
    @pytest.mark.asyncio
    async def test_approved_executes(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy])

        [result] = await h.run_answering(_ai(("apply_ops", {"plan_id": "p1"}, "c1")), True)

        assert result["ok"] is True
        assert len(spy.executed) == 1
        assert "awaiting_approval" in h.statuses()
        assert h.pending == {}
        ack = h.client.sent[0]
        assert ack["type"] == "result" and "approved" in ack["result"]["content"]

    @pytest.mark.asyncio
    async def test_denied_does_not_execute(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy])

        [result] = await h.run_answering(_ai(("apply_ops", {"plan_id": "p1"}, "c1")), False)

        assert result["ok"] is False
        assert "denied" in result["error"].lower() and "not executed" in result["error"].lower()
        assert spy.executed == []
        assert h.pending == {}

    @pytest.mark.asyncio
    async def test_timeout_does_not_execute(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy], confirmation_timeout_seconds=0.05)

        [result] = await h.run_answering(_ai(("apply_ops", {"plan_id": "p1"}, "c1")), None)

        assert result["ok"] is False and "timed out" in result["error"].lower()
        assert spy.executed == []
        assert h.pending == {}

    @pytest.mark.asyncio
    async def test_confirmation_from_other_client_is_ignored(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy], confirmation_timeout_seconds=0.3)
        intruder = FakeClient(address="client-B")

        [result] = await h.run_answering(
            _ai(("apply_ops", {"plan_id": "p1"}, "c1")), True, client=intruder,
        )

        assert result["ok"] is False and "timed out" in result["error"].lower()
        assert spy.executed == []
        assert intruder.sent[0]["type"] == "error"

    @pytest.mark.asyncio
    async def test_missing_confirmation_registry_fails_closed(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy], overrides={"pending_tool_confirmations": None})

        [result] = await h.run(_ai(("apply_ops", {"plan_id": "p1"}, "c1")))

        assert result["ok"] is False
        assert spy.executed == []

    @pytest.mark.asyncio
    async def test_plan_mode_blocks_apply_ops_without_prompting(self) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy], execution_mode=ExecutionMode.PLAN)

        [result] = await h.run(_ai(("apply_ops", {"plan_id": "p1"}, "c1")))

        assert result["ok"] is False and "plan mode" in result["error"].lower()
        assert spy.executed == []
        assert "awaiting_approval" not in h.statuses()


# =========================================================================
# computer_use
# =========================================================================


class TestComputerUse:
    @pytest.mark.asyncio
    async def test_no_launcher_never_fabricates_success(self) -> None:
        cu_plugin = SpyPlugin("computer_use")
        h = Harness([cu_plugin])

        [result] = await h.run_answering(_ai(("computer_use", {"task": "open Safari"}, "c1")), True)

        assert result["ok"] is False
        assert "not operated" in result["error"].lower()
        assert cu_plugin.executed == []

    @pytest.mark.asyncio
    async def test_requires_confirmation_and_denial_skips_launcher(self) -> None:
        launcher = AsyncMock(return_value={"ok": True, "output": "done", "steps": 2})
        h = Harness([SpyPlugin("computer_use")], overrides={"computer_use_launcher": launcher})

        [result] = await h.run_answering(_ai(("computer_use", {"task": "open Safari"}, "c1")), False)

        assert result["ok"] is False
        launcher.assert_not_awaited()
        assert "awaiting_approval" in h.statuses()

    @pytest.mark.asyncio
    async def test_approved_relays_real_outcome_via_launcher(self) -> None:
        cu_plugin = SpyPlugin("computer_use")
        launcher = AsyncMock(return_value={"ok": False, "output": "window not found", "steps": 4})
        h = Harness([cu_plugin], overrides={"computer_use_launcher": launcher})

        [result] = await h.run_answering(_ai(("computer_use", {"task": "open Safari"}, "c1")), True)

        launcher.assert_awaited_once_with(
            task="open Safari", client=h.client, envelope_request_id=REQUEST_ID,
        )
        assert result == {"ok": False, "output": "window not found", "actions_executed": 4}
        assert cu_plugin.executed == []

    @pytest.mark.asyncio
    async def test_launcher_exception_is_failure(self) -> None:
        launcher = AsyncMock(side_effect=RuntimeError("TCC denied"))
        h = Harness([SpyPlugin("computer_use")], overrides={"computer_use_launcher": launcher})

        [result] = await h.run_answering(_ai(("computer_use", {"task": "open Safari"}, "c1")), True)

        assert result["ok"] is False and "TCC denied" in result["error"]

    @pytest.mark.asyncio
    async def test_launcher_non_dict_outcome_is_failure(self) -> None:
        launcher = AsyncMock(return_value="sure, done!")
        h = Harness([SpyPlugin("computer_use")], overrides={"computer_use_launcher": launcher})

        [result] = await h.run_answering(_ai(("computer_use", {"task": "open Safari"}, "c1")), True)

        assert result["ok"] is False


# =========================================================================
# End to end through the compiled graph
# =========================================================================


def _memory_manager() -> MagicMock:
    mm = MagicMock()
    bundle = MemoryContextBundle(session_id="s1", summary="", recent_turns=(), historical_turns=())
    mm.prepare_prompt_context.return_value = PreparedPrompt(
        augmented_prompt="apply my plan", context_bundle=bundle,
    )
    return mm


def _graph_state() -> dict[str, Any]:
    return {
        "messages": [],
        "request_id": REQUEST_ID,
        "session_id": "s1",
        "correlation_id": "corr",
        "client_address": CLIENT_ADDRESS,
        "user_prompt": "apply my plan",
        "model_name": "gemini-test",
        "execution_mode": ExecutionMode.DIRECT,
        "memory_mode": MemoryMode.ON,
        "verbosity_level": 1,
        "presentation_style": "readable_pro",
        "stream_animation_style": "wave_reveal",
        "browse_profile": "standard",
        "deep_think": False,
        "input_paths": [],
        "system_instruction": "",
        "augmented_prompt": "",
        "context_bundle": {},
        "resolved_user_prompt": "apply my plan",
        "chain_depth": 0,
        "max_chain_depth": 5,
        "final_response": "",
        "should_continue": True,
        "teacher_completion_tools_used": [],
        "last_non_terminal_result_text": "",
        "error": "",
        "error_code": 0,
    }


class TestCompiledGraph:
    @pytest.mark.parametrize("approved", [True, False])
    @pytest.mark.asyncio
    async def test_apply_ops_waits_for_tool_confirm(self, approved: bool) -> None:
        spy = SpyPlugin("apply_ops")
        h = Harness([spy])
        model = MagicMock()
        model.ainvoke = AsyncMock(side_effect=[
            _ai(("apply_ops", {"plan_id": "p1"}, "c1")),
            AIMessage(content="All done."),
        ])
        h.cfg.update({
            "model_with_tools": model,
            "memory_manager": _memory_manager(),
            "base_system_instruction": "sys",
            "runtime_services": None,
        })
        graph = build_agent_graph()

        task = asyncio.create_task(graph.ainvoke(_graph_state(), {"configurable": h.cfg}))
        for _ in range(400):
            if REQUEST_ID in h.pending:
                break
            await asyncio.sleep(0.005)
        assert REQUEST_ID in h.pending
        assert spy.executed == []  # nothing ran while awaiting approval
        await h.confirm.handle_tool_confirm(
            FakeRequest({"request_id": REQUEST_ID, "approved": approved}), h.client,
        )
        final_state = await asyncio.wait_for(task, timeout=5.0)

        assert len(spy.executed) == (1 if approved else 0)
        tool_msgs = [m for m in final_state["messages"] if isinstance(m, ToolMessage)]
        assert json.loads(tool_msgs[0].content)["ok"] is approved
        assert final_state["final_response"] == "All done."
