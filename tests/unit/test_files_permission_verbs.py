"""request_permission for `files` carries a free-text verb, not the files action enum.

Lane B I1: "Read"/"Find" prompted the owner (and could block a read), "Rename" was
stored as a ``files:apply`` grant, and "Delete"/"Apply" asked the owner twice (once on
the permission card, once on the exact-plan apply card). The verb is classified
deliberately: read verbs need no card, direct-change verbs get one card and a
``files:change`` grant, verbs that can only run through propose/apply defer to the
apply card, and unknown verbs get an ordinary card with their own grant class.
"""

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.files import FilesPlugin
from agent_host.composition import build_approval_wiring
from agent_host.contracts.types.approval import PermissionClass
from agent_host.core.orchestrator import PromptOrchestrator

READ_VERBS = [
    "read", "Read", "READ", "Find", "Search", "List", "Info", "View", "Open for reading",
    "open-for-read", "Inspect", "Search for invoices", "Read the PDF", "Propose",
    "Viewing", "Searching files",
]
DIRECT_CHANGE_VERBS = [
    "Create", "Create folder", "create_folder", "Write", "Rename", "Renaming", "Copy",
    "Copy file", "Undo", "Make a new folder",
]
APPLY_GATED_VERBS = [
    "Move", "Moving", "Trash", "Delete", "Delete old logs", "Apply", "apply", "Remove",
    "Organize Downloads", "Organise", "Find and delete duplicates",
]
UNKNOWN_VERBS = ["Process", "Frobnicate", "Handle it"]


@pytest.mark.parametrize("verb", READ_VERBS)
def test_read_verbs_need_no_permission(verb: str) -> None:
    assert FilesPlugin.permission_class({"action": verb}) == PermissionClass(
        "read", required=False
    )


@pytest.mark.parametrize("verb", DIRECT_CHANGE_VERBS)
def test_direct_change_verbs_are_the_change_class(verb: str) -> None:
    assert FilesPlugin.permission_class({"action": verb}) == PermissionClass(
        "change", required=True, deferred=False
    )


@pytest.mark.parametrize("verb", APPLY_GATED_VERBS)
def test_apply_gated_verbs_defer_to_the_apply_card(verb: str) -> None:
    assert FilesPlugin.permission_class({"action": verb}) == PermissionClass(
        "change", required=True, deferred=True
    )


@pytest.mark.parametrize("verb", UNKNOWN_VERBS)
def test_unknown_verbs_get_an_ordinary_card(verb: str) -> None:
    permission = FilesPlugin.permission_class({"action": verb})
    assert permission.required is True and permission.deferred is False
    assert permission.action_class not in {"read", "change", "apply"}


class _Bridge:
    def __init__(self, pending: dict, answer: bool | None) -> None:
        self.pending = pending
        self.answer = answer
        self.cards = 0

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        if b'"status": "pending"' in payload:
            self.cards += 1
            if self.answer is not None:
                for _owner, future in list(self.pending.values()):
                    if not future.done():
                        future.set_result(self.answer)
        return True

    def is_request_in_flight(self, _request_id: str) -> bool:
        return True


def _orchestrator(answer: bool | None) -> PromptOrchestrator:
    orch = PromptOrchestrator.__new__(PromptOrchestrator)
    pending: dict = {}
    bridge = _Bridge(pending, answer)
    # The real wiring registers the files classifier (no manual registration here).
    port, _responses, classifier = build_approval_wiring(bridge, pending, timeout_s=1)
    orch._permission_classifier = classifier
    orch._approval_port = port
    orch._destructive_tool_names = {"computer_use"}
    orch._validator = SimpleNamespace(get_schema=lambda tool: {"security": {"tier": "T1"}})
    orch._session_permission_grants = {}
    orch._pending_tool_confirmations = pending
    orch._confirmation_timeout_seconds = 0.2
    orch._ipc_bridge = bridge
    orch._audit_logger = SimpleNamespace(log_event=lambda *a, **k: None)
    return orch


async def _ask(orch: PromptOrchestrator, verb: str, request_id: str = "r1") -> dict:
    return await orch._handle_permission_request(
        arguments={"tool": "files", "action": verb},
        request_id=request_id,
        session_id="s",
        client=SimpleNamespace(address="c"),
    )


@pytest.mark.parametrize("verb", ["Read", "Find", "Search", "List", "View"])
def test_read_verb_is_never_blocked_by_an_unanswered_card(verb: str) -> None:
    orch = _orchestrator(answer=None)  # The owner never answers.
    result = asyncio.run(_ask(orch, verb))
    assert result["granted"] is True
    assert orch._ipc_bridge.cards == 0
    assert orch._session_permission_grants == {}


@pytest.mark.parametrize("verb", ["Rename", "Copy", "Create folder", "Write"])
def test_change_verb_prompts_once_and_stores_files_change(verb: str) -> None:
    orch = _orchestrator(answer=True)
    first = asyncio.run(_ask(orch, verb, "r1"))
    second = asyncio.run(_ask(orch, "Rename", "r2"))
    assert first["granted"] is True and second["granted"] is True
    assert orch._ipc_bridge.cards == 1  # The second change verb reuses the grant.
    assert orch._session_permission_grants == {"s": {"files:change"}}


@pytest.mark.parametrize("verb", ["Apply", "apply", "Delete", "Move", "Trash"])
def test_apply_gated_verb_defers_without_a_card_or_grant(verb: str) -> None:
    orch = _orchestrator(answer=True)
    result = asyncio.run(_ask(orch, verb))
    assert result["granted"] is True
    assert "confirm" in result["note"]
    assert orch._ipc_bridge.cards == 0  # Only the exact-plan apply card asks.
    assert orch._session_permission_grants == {}


def test_change_grant_never_stored_as_files_apply() -> None:
    orch = _orchestrator(answer=True)
    for index, verb in enumerate(DIRECT_CHANGE_VERBS + UNKNOWN_VERBS):
        asyncio.run(_ask(orch, verb, f"r{index}"))
    assert "files:apply" not in orch._session_permission_grants.get("s", set())


def test_unknown_verb_grant_does_not_cover_change() -> None:
    orch = _orchestrator(answer=True)
    asyncio.run(_ask(orch, "Process", "r1"))
    asyncio.run(_ask(orch, "Rename", "r2"))
    assert orch._ipc_bridge.cards == 2


def test_executed_files_actions_classify_like_their_verbs() -> None:
    """The enum values are verbs too; every one maps to its intended class."""
    expected = {
        "find": "read", "read": "read", "info": "read", "propose": "read",
        "create_folder": "change", "rename": "change", "copy": "change", "undo": "change",
        "apply": "change",
    }
    for action, action_class in expected.items():
        assert FilesPlugin.permission_class({"action": action}).action_class == action_class
    assert FilesPlugin.permission_class({"action": "apply"}).deferred is True
