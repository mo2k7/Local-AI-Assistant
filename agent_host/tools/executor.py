"""Tool execution runtime for validated tool calls."""

from __future__ import annotations

import logging
import threading
import time
from typing import Any, Mapping, Sequence

# ToolExecutionError's canonical definition is in contracts; re-exported here.
from agent_host.contracts.types.errors import ToolExecutionError  # noqa: F401
from agent_host.contracts.types.events import ToolExecutionCompleted, ToolExecutionStarted
from agent_host.contracts.types.result import Failure, Success
from agent_host.core.reliability import (
    ReliabilityError,
    ToolCircuitBreaker,
    ToolIdempotencyStore,
    ToolResultEnvelope,
)

logger = logging.getLogger(__name__)


# Failures caused by the request itself (a wrong path, a bad argument, a refused or
# cancelled action) say nothing about the tool's health and never trip its breaker.
_OWNER_ERROR_TYPES = frozenset({"validation", "not_found", "permission", "cancelled"})


class ToolExecutor:
    """Executes tool plugins via a formal registry.

    All plugins are injected via the constructor or :meth:`register`.
    This class has **zero** imports from ``agent_host.adapters`` —
    plugin creation is the responsibility of the composition root
    (``main.py``).
    """

    # Rate limiting: token-bucket style per tool
    # Limits set very high so the model can call tools as many times as needed.
    _RATE_LIMIT_WINDOW_SECONDS = 60.0
    _RATE_LIMIT_MAX_CALLS: dict[str, int] = {
        "files": 999999,
        "browse_web": 999999,
    }

    def __init__(
        self,
        *,
        plugins: Sequence[Any] = (),
        event_bus: Any | None = None,
        circuit_breaker: ToolCircuitBreaker | None = None,
        idempotency_store: ToolIdempotencyStore | None = None,
    ) -> None:
        self._plugins: dict[str, Any] = {}
        self._event_bus = event_bus
        self._circuit_breaker = circuit_breaker or ToolCircuitBreaker()
        self._idempotency_store = idempotency_store or ToolIdempotencyStore()
        # Rate limiting state: tool_name -> list of call timestamps
        self._rate_limit_calls: dict[str, list[float]] = {}
        self._rate_limit_lock = threading.Lock()
        # Register each plugin with validation
        for plugin in plugins:
            self.register(plugin)

    # ------------------------------------------------------------------
    # Registry API
    # ------------------------------------------------------------------

    def register(self, plugin: Any) -> None:
        """Register a plugin.  Validates protocol conformance."""
        from agent_host.contracts.ports.tool import ToolPlugin

        if not isinstance(plugin, ToolPlugin):
            logger.warning(
                "Plugin %r does not satisfy ToolPlugin protocol, skipping",
                plugin,
            )
            return
        name = plugin.name
        if name in self._plugins:
            logger.warning("Overwriting plugin '%s'", name)
        self._plugins[name] = plugin
        logger.info("Registered plugin: %s", name)

    def unregister(self, name: str) -> bool:
        """Remove a plugin by name.  Returns True if it existed."""
        return self._plugins.pop(name, None) is not None

    def get(self, name: str) -> Any | None:
        """Look up a registered plugin by name."""
        return self._plugins.get(name)

    def list_plugins(self) -> list[str]:
        """Return the names of all registered plugins."""
        return list(self._plugins.keys())

    def get_health_status(self) -> dict[str, dict[str, Any]]:
        """Run health_check on every plugin and return a summary."""
        status: dict[str, dict[str, Any]] = {}
        for name, plugin in self._plugins.items():
            try:
                result = plugin.health_check()
                status[name] = {"ok": isinstance(result, Success), "error": None}
            except Exception as exc:
                status[name] = {"ok": False, "error": str(exc)}
        return status

    # ------------------------------------------------------------------
    # Rate limiting
    # ------------------------------------------------------------------

    def _check_rate_limit(self, tool_name: str) -> None:
        """Enforce per-tool rate limiting using a sliding window."""
        max_calls = self._RATE_LIMIT_MAX_CALLS.get(tool_name)
        if max_calls is None or max_calls >= 100_000:
            return
        with self._rate_limit_lock:
            now = time.time()
            window_start = now - self._RATE_LIMIT_WINDOW_SECONDS
            calls = self._rate_limit_calls.setdefault(tool_name, [])
            # Prune old entries
            calls[:] = [ts for ts in calls if ts > window_start]
            if len(calls) >= max_calls:
                raise ToolExecutionError(
                    f"Rate limit exceeded for '{tool_name}': max {max_calls} calls "
                    f"per {int(self._RATE_LIMIT_WINDOW_SECONDS)}s window"
                )
            calls.append(now)

    # ------------------------------------------------------------------
    # Execution
    # ------------------------------------------------------------------

    def set_hooks(self, hooks: Any | None) -> None:
        """Session 7: ``admit(tool, args)`` before a call (an effect intent, or a refusal when
        an interrupted identical effect must be checked first), ``settle(admission, ok,
        result)`` after it, and ``transform(tool, args, result)`` (large tables become
        artifacts). Hooks never decide authorization; the tools still do, every time."""
        self._hooks = hooks

    def execute(self, tool_name: str, arguments: Mapping[str, Any]) -> dict[str, Any]:
        validated_arguments = self.validate(tool_name, arguments)
        request_id = str(validated_arguments.pop("_request_id", "") or "")
        tool_call_id = str(validated_arguments.pop("_tool_call_id", "") or "")
        idempotency_key = ""
        if request_id and tool_call_id:
            idempotency_key = self._idempotency_store.key(tool_name, request_id, tool_call_id)
            cached = self._idempotency_store.get(idempotency_key)
            if cached is not None:
                cached["idempotent_replay"] = True
                return cached
        hooks = getattr(self, "_hooks", None)
        admission = hooks.admit(tool_name, validated_arguments) if hooks is not None else None
        refusal = getattr(admission, "refusal", "")
        if refusal:
            return {"tool": tool_name, "ok": False, "output": {"error": refusal},
                    "error_code": "reconcile_first", "retryable": True, "side_effects": []}
        try:
            result = self.execute_validated(tool_name, validated_arguments)
        except BaseException:
            if hooks is not None:
                hooks.settle(admission, ok=False, result=None)
            raise
        if hooks is not None:
            hooks.settle(admission, ok=bool(result.get("ok")), result=result.get("output"))
            result = hooks.transform(tool_name, validated_arguments, result)
        if idempotency_key:
            self._idempotency_store.put(idempotency_key, result)
        return result

    def validate(self, tool_name: str, arguments: Mapping[str, Any]) -> dict[str, Any]:
        """Validate tool selection and arguments before execution."""
        plugin = self.get(tool_name)
        if plugin is None:
            raise ToolExecutionError(f"Unsupported tool: {tool_name}", error_type="not_found")
        if not isinstance(arguments, Mapping):
            raise ToolExecutionError(f"Tool '{tool_name}' arguments must be an object", error_type="validation")
        validated = dict(arguments)
        validate_method = getattr(plugin, "validate", None)
        if callable(validate_method):
            try:
                validated_result = validate_method(validated)
            except ToolExecutionError:
                raise
            except Exception as exc:
                raise ToolExecutionError(
                    f"Tool '{tool_name}' validation failed: {exc}",
                    error_type="validation",
                ) from exc
            if isinstance(validated_result, Mapping):
                validated = dict(validated_result)
        return validated

    def execute_validated(self, tool_name: str, arguments: Mapping[str, Any]) -> dict[str, Any]:
        plugin = self.get(tool_name)
        if plugin is None:
            raise ToolExecutionError(f"Unsupported tool: {tool_name}", error_type="not_found")
        # Rate limiting
        self._check_rate_limit(tool_name)
        breaker = self._breaker_key(plugin, tool_name, arguments)
        try:
            self._circuit_breaker.before_call(breaker)
        except ReliabilityError as exc:
            raise ToolExecutionError(str(exc), error_type="circuit_open", retryable=True) from exc

        started_at = time.time()
        started_perf = time.perf_counter()
        audit_id = f"{tool_name}:{int(started_at * 1000)}"

        if self._event_bus:
            self._event_bus.publish(ToolExecutionStarted(
                event_type="tool.execution.started",
                source="tool_executor",
                payload={"tool": tool_name},
            ))

        try:
            result = plugin.execute(arguments)
        except ToolExecutionError as exc:
            if exc.error_type not in _OWNER_ERROR_TYPES:
                self._circuit_breaker.after_call(breaker, success=False)
            if self._event_bus:
                latency_ms = max(0.0, (time.perf_counter() - started_perf) * 1000.0)
                self._event_bus.publish(ToolExecutionCompleted(
                    event_type="tool.execution.completed",
                    source="tool_executor",
                    payload={
                        "tool": tool_name,
                        "ok": False,
                        "latency_ms": round(latency_ms, 3),
                    },
                ))
            raise
        except ReliabilityError as exc:
            self._circuit_breaker.after_call(breaker, success=False)
            raise ToolExecutionError(str(exc), error_type="circuit_open", retryable=True) from exc
        except Exception as exc:  # pragma: no cover - defensive wrapper
            self._circuit_breaker.after_call(breaker, success=False)
            if self._event_bus:
                latency_ms = max(0.0, (time.perf_counter() - started_perf) * 1000.0)
                self._event_bus.publish(ToolExecutionCompleted(
                    event_type="tool.execution.completed",
                    source="tool_executor",
                    payload={
                        "tool": tool_name,
                        "ok": False,
                        "latency_ms": round(latency_ms, 3),
                    },
                ))
            raise ToolExecutionError(self._format_unexpected_tool_error(tool_name, exc)) from exc

        # Unwrap Result type from plugin.
        if isinstance(result, Failure):
            err = result.error
            code = err.code.value if hasattr(err, "code") else "internal"
            if code not in _OWNER_ERROR_TYPES:
                self._circuit_breaker.after_call(breaker, success=False)
            if self._event_bus:
                latency_ms = max(0.0, (time.perf_counter() - started_perf) * 1000.0)
                self._event_bus.publish(ToolExecutionCompleted(
                    event_type="tool.execution.completed",
                    source="tool_executor",
                    payload={
                        "tool": tool_name,
                        "ok": False,
                        "latency_ms": round(latency_ms, 3),
                    },
                ))
            raise ToolExecutionError(
                err.message if hasattr(err, "message") else str(err),
                error_type=code,
                retryable=getattr(err, "retryable", False),
            )
        output = result.value if hasattr(result, "value") else result

        if not isinstance(output, Mapping):
            self._circuit_breaker.after_call(breaker, success=False)
            raise ToolExecutionError(f"Tool '{tool_name}' returned invalid output payload")

        finished_at = time.time()
        latency_ms = max(0.0, (time.perf_counter() - started_perf) * 1000.0)
        output_payload = dict(output)
        success = bool(output_payload.get("ok", True))
        self._circuit_breaker.after_call(breaker, success=success)
        envelope = ToolResultEnvelope(
            ok=success,
            output=output_payload,
            error_code=str(output_payload.get("error_code", "")),
            retryable=bool(output_payload.get("retryable", False)),
            side_effects=list(output_payload.get("side_effects", []))
            if isinstance(output_payload.get("side_effects"), list)
            else [],
            audit_id=audit_id,
        ).to_dict()

        if self._event_bus:
            self._event_bus.publish(ToolExecutionCompleted(
                event_type="tool.execution.completed",
                source="tool_executor",
                payload={
                    "tool": tool_name,
                    "ok": success,
                    "latency_ms": round(latency_ms, 3),
                },
            ))

        return {
            "tool": tool_name,
            "ok": success,
            "timestamp": finished_at,
            "started_at": started_at,
            "finished_at": finished_at,
            "latency_ms": round(latency_ms, 3),
            "output": output_payload,
            "envelope": envelope,
            "error_code": envelope["error_code"],
            "retryable": envelope["retryable"],
            "side_effects": envelope["side_effects"],
            "audit_id": audit_id,
        }

    @staticmethod
    def _breaker_key(plugin: Any, tool_name: str, arguments: Mapping[str, Any]) -> str:
        """Circuit-breaker scope: per action when the plugin says so, else per tool."""
        keyer = getattr(plugin, "circuit_key", None)
        if callable(keyer):
            try:
                key = keyer(arguments)
            except Exception:
                key = None
            if isinstance(key, str) and key:
                return key
        return tool_name

    @staticmethod
    def _format_unexpected_tool_error(tool_name: str, exc: BaseException) -> str:
        detail = str(exc).strip()
        if detail:
            return f"Tool '{tool_name}' failed with {exc.__class__.__name__}: {detail}"
        return f"Tool '{tool_name}' failed with {exc.__class__.__name__}"
