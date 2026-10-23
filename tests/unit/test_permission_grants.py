"""T0: request_permission grants are keyed by (tool, action class), not tool alone."""

from agent_host.adapters.ipc_approval import PluginPermissionClassifier
from agent_host.contracts.types.approval import PermissionClass, grant_key


def test_grant_for_read_class_does_not_cover_apply_class():
    classifier = PluginPermissionClassifier()
    classifier.register(
        "files",
        lambda req: PermissionClass(
            "apply" if req.get("action") == "apply" else "read",
            required=req.get("action") == "apply",
        ),
    )
    read = classifier.classify("files", {"action": "read"})
    apply = classifier.classify("files", {"action": "apply"})
    assert grant_key("files", read) != grant_key("files", apply)


def test_skips_permission_honoured():
    classifier = PluginPermissionClassifier()
    classifier.register("shell", lambda req: PermissionClass("read_only", required=False))
    assert classifier.classify("shell", {"action": "ls"}).required is False


def test_tools_without_action_class_unchanged():
    classifier = PluginPermissionClassifier()
    cls = classifier.classify("manage_notes", {"action": "create"})
    assert cls == PermissionClass("default", required=True)
    assert grant_key("manage_notes", cls) == "manage_notes"


def test_classifier_errors_fail_closed():
    classifier = PluginPermissionClassifier()

    def boom(req):
        raise RuntimeError("bad")

    classifier.register("shell", boom)
    assert classifier.classify("shell", {}) == PermissionClass("default", required=True)


# --- wiring: orchestrator grants and tool.confirm decisions ----------------------------

import asyncio  # noqa: E402
from types import SimpleNamespace  # noqa: E402

import pytest  # noqa: E402

from agent_host.core.handlers.infrastructure import InfrastructureHandlers  # noqa: E402
from agent_host.core.orchestrator import PromptOrchestrator  # noqa: E402


class _Bridge:
    def __init__(self, pending):
        self.pending = pending
        self.asked = 0

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        if b'"status": "pending"' in payload:
            self.asked += 1
            # The owner approves the prompt that was just raised.
            for _owner, future in list(self.pending.values()):
                if not future.done():
                    future.set_result(True)
        return True


def _orchestrator(classifier):
    orch = PromptOrchestrator.__new__(PromptOrchestrator)
    orch._audit_logger = SimpleNamespace(log_event=lambda *a, **k: None)
    orch._destructive_tool_names = set()
    orch._validator = SimpleNamespace(get_schema=lambda tool: {"security": {"tier": "T2"}})
    orch._session_permission_grants = {}
    orch._pending_tool_confirmations = {}
    orch._ipc_bridge = _Bridge(orch._pending_tool_confirmations)
    orch._confirmation_timeout_seconds = 1.0
    orch._permission_classifier = classifier
    return orch


async def _ask(orch, action):
    return await orch._handle_permission_request(
        arguments={"tool": "files", "action": action},
        request_id=f"r-{action}",
        session_id="s",
        client=SimpleNamespace(address="c"),
    )


@pytest.mark.asyncio
async def test_orchestrator_grant_is_per_action_class():
    classifier = PluginPermissionClassifier()
    classifier.register(
        "files",
        lambda req: PermissionClass(
            "apply" if req.get("action") == "apply" else "read",
            required=req.get("action") != "find",
        ),
    )
    orch = _orchestrator(classifier)
    assert (await _ask(orch, "read"))["granted"] and orch._ipc_bridge.asked == 1
    assert (await _ask(orch, "read"))["granted"] and orch._ipc_bridge.asked == 1  # reused
    assert (await _ask(orch, "apply"))["granted"] and orch._ipc_bridge.asked == 2  # new prompt
    assert (await _ask(orch, "find"))["granted"] and orch._ipc_bridge.asked == 2  # not required


def _infra(responses):
    infra = InfrastructureHandlers.__new__(InfrastructureHandlers)
    infra._pending_tool_confirmations = {}
    infra._computer_guard_scopes = {}
    infra._approval_responses = responses
    return infra


class _Client:
    address = "c"

    def __init__(self):
        self.sent = []

    async def send(self, payload):
        self.sent.append(payload)


@pytest.mark.asyncio
async def test_tool_confirm_records_approval_decision_and_owner_auth():
    responses: dict = {}
    infra = _infra(responses)
    future = asyncio.get_running_loop().create_future()
    infra._pending_tool_confirmations["approval-1"] = ("c", future)
    request = SimpleNamespace(
        id="m1",
        params={"request_id": "approval-1", "approved": True, "decision": "always",
                "owner_authenticated": True},
    )
    await infra.handle_tool_confirm(request, _Client())
    assert future.result() is True
    assert responses == {"approval-1": ("always", True)}


@pytest.mark.asyncio
async def test_tool_confirm_rejects_unknown_decision():
    responses: dict = {}
    infra = _infra(responses)
    future = asyncio.get_running_loop().create_future()
    infra._pending_tool_confirmations["approval-2"] = ("c", future)
    request = SimpleNamespace(
        id="m2", params={"request_id": "approval-2", "approved": True, "decision": "forever"}
    )
    await infra.handle_tool_confirm(request, _Client())
    assert not future.done() and responses == {}
