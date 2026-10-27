"""Computer use under the owner's access mode (agent environment, Phase E2): Read Only only
looks; Edit is today's guards; Full skips every guard card except purchase, send/submit and
credential (always Touch ID) and the shell latch card."""

from __future__ import annotations

from typing import Any

import pytest

from agent_host.computer_use.access import (
    FULL_ACCESS_CARDED, FULL_ACCESS_GUARDED, LOOK_ONLY_ACTIONS, access_refusal,
    card_needs_owner_auth, full_access_skips,
)
from agent_host.computer_use.actions import ACTION_NAMES, PlannedAction
from agent_host.computer_use.guard import OWNER_AUTH_CATEGORIES, GuardCategory, GuardVerdict
from agent_host.contracts.types.agent_environment import AccessMode
from tests.unit.cu_live_fakes import Harness, act, done, el, ok_result, screen

FULL = AccessMode.FULL


def _verdict(category: GuardCategory) -> GuardVerdict:
    return GuardVerdict(category=category, what="x", why="y", target_key=f"{category}|k",
                        allow_for_task_permitted=False)


@pytest.mark.parametrize("category", list(GuardCategory))
def test_full_access_keeps_three_guards_in_computer_use(category: GuardCategory) -> None:
    verdict = _verdict(category)
    kept = category in {GuardCategory.PURCHASE, GuardCategory.SEND_SUBMIT,
                        GuardCategory.CREDENTIAL, GuardCategory.SHELL}
    assert full_access_skips(FULL, verdict) is not kept
    if category in FULL_ACCESS_GUARDED:
        assert card_needs_owner_auth(FULL, verdict) is True  # Touch ID in Full, send included
    for mode in (None, AccessMode.EDIT, AccessMode.READ_ONLY):
        assert full_access_skips(mode, verdict) is False
        assert card_needs_owner_auth(mode, verdict) is (category in OWNER_AUTH_CATEGORIES)
    # Never lower than the usual rule in any mode.
    assert card_needs_owner_auth(FULL, verdict) >= (category in OWNER_AUTH_CATEGORIES)


def test_full_access_cards_are_exactly_the_three_and_the_shell_latch() -> None:
    assert FULL_ACCESS_GUARDED == {GuardCategory.PURCHASE, GuardCategory.SEND_SUBMIT,
                                   GuardCategory.CREDENTIAL}
    assert FULL_ACCESS_CARDED == FULL_ACCESS_GUARDED | {GuardCategory.SHELL}


@pytest.mark.parametrize("name", ACTION_NAMES)
def test_read_only_allows_only_looking(name: str) -> None:
    action = PlannedAction(name=name, args={}, intent="i")
    refused = access_refusal(AccessMode.READ_ONLY, action) is not None
    assert refused is (name not in LOOK_ONLY_ACTIONS)
    for mode in (None, AccessMode.EDIT, FULL):
        assert access_refusal(mode, action) is None
    assert not ({"click", "type_text", "key", "run_shell", "navigate", "open_app", "sequence"}
                & LOOK_ONLY_ACTIONS)


def _finder_delete() -> Any:
    return screen(el(1, "AXWindow", "Downloads", (0.0, 0.0, 1440.0, 900.0)),
                  el(6, "AXButton", "Move to Trash", (840.0, 520.0, 120.0, 40.0)),
                  app="Finder", bundle="com.apple.finder")


def _mail_send(title: str = "New Message") -> Any:
    return screen(el(1, "AXWindow", "Mail", (0.0, 0.0, 1440.0, 900.0)),
                  el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                  app="Mail", bundle="com.apple.mail", title=title)


@pytest.mark.asyncio
async def test_full_access_acts_on_a_delete_without_a_card_and_audits_it() -> None:
    state = _finder_delete()
    h = Harness([act("click", element_id=6), done()], [state], results=[ok_result()],
                access_mode=lambda: FULL)
    await h.run()
    assert h.prompt.asked == []
    assert len(h.actuator.payloads) == 1
    guards = [a for a in h.audits if a["type"] == "computer_guard"]
    assert [(a["category"], a["decision"], a["preallowed"], a.get("access")) for a in guards] \
        == [("delete", "task", True, "full")]


@pytest.mark.asyncio
async def test_edit_still_cards_the_delete() -> None:
    state = _finder_delete()
    h = Harness([act("click", element_id=6), done()], [state], decisions=["deny"],
                access_mode=lambda: AccessMode.EDIT)
    await h.run()
    assert [v.category for v in h.prompt.asked] == ["delete"]
    assert h.prompt.owner_auth == [True]  # delete is a Touch ID category already
    assert h.actuator.payloads == []


@pytest.mark.asyncio
async def test_full_access_keeps_the_send_card_with_touch_id() -> None:
    state, sent = _mail_send(), _mail_send("Sent")
    h = Harness([act("click", element_id=6), done()], [state, state, sent, sent],
                results=[ok_result()], decisions=["once"], access_mode=lambda: FULL)
    await h.run()
    assert [v.category for v in h.prompt.asked] == ["send_submit"]
    assert h.prompt.owner_auth == [True]
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_a_send_outside_full_is_a_plain_card() -> None:
    state = _mail_send()
    h = Harness([act("click", element_id=6), done()], [state], decisions=["deny"])
    await h.run()
    assert [v.category for v in h.prompt.asked] == ["send_submit"]
    assert h.prompt.owner_auth == [False]


@pytest.mark.asyncio
async def test_read_only_refuses_input_before_any_card() -> None:
    state = _finder_delete()
    h = Harness([act("click", element_id=6), done()], [state],
                access_mode=lambda: AccessMode.READ_ONLY)
    outcome = await h.run()
    assert outcome.ok
    assert h.actuator.payloads == [] and h.prompt.asked == []
    note = h.history(1)[0]
    assert not note.ok and "Read Only" in note.note
    assert {"type": "computer_access_denied", "action": "click", "mode": "read_only"} in h.audits


@pytest.mark.asyncio
async def test_the_mode_is_read_before_every_act() -> None:
    state = _finder_delete()
    modes = [FULL, AccessMode.READ_ONLY]
    h = Harness([act("click", element_id=6), act("click", element_id=6), done()],
                [state], results=[ok_result()], access_mode=lambda: modes.pop(0) if modes else None)
    await h.run()
    assert len(h.actuator.payloads) == 1  # the owner tightened to Read Only after one act
    assert "Read Only" in h.history(2)[1].note


@pytest.mark.asyncio
async def test_the_card_asks_touch_id_for_a_full_access_send_and_never_less() -> None:
    from agent_host.computer_use.live_ipc import IPCGuardPrompt, Outbox

    cards: list[dict] = []

    async def send(action: str, payload: dict) -> bool:
        if payload.get("kind") == "guard":
            cards.append(payload)
        return True

    prompt = IPCGuardPrompt(Outbox(send), register=lambda gid, fut: True,
                            unregister=lambda gid: None, scope_of=lambda gid: "once",
                            timeout_s=0.05)
    assert await prompt.ask(_verdict(GuardCategory.SEND_SUBMIT), None, owner_auth=True) == "timeout"
    assert await prompt.ask(_verdict(GuardCategory.SEND_SUBMIT), None) == "timeout"
    assert await prompt.ask(_verdict(GuardCategory.CREDENTIAL), None, owner_auth=False) == "timeout"
    assert [c["owner_auth"] for c in cards] == [True, False, True]


def test_a_session_follows_its_chat_workspaces_mode() -> None:
    from agent_host.contracts.ports.access import bind_workspace, reset_workspace
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers

    class Store:
        def __init__(self) -> None:
            self.modes: dict[str, AccessMode] = {"site": FULL}

        def configured(self, workspace_id: str) -> bool:

            return self.mode_for(workspace_id) is not None


        def mode_for(self, workspace_id: str) -> AccessMode | None:
            if workspace_id == "broken":
                raise OSError("unreadable")
            return self.modes.get(workspace_id)

    handlers = InfrastructureHandlers.__new__(InfrastructureHandlers)
    store = Store()
    handlers.set_computer_access(store)  # type: ignore[arg-type]
    assert handlers._computer_access_mode()() is None  # unbound: today's rules
    token = bind_workspace("site")
    try:
        lookup = handlers._computer_access_mode()
    finally:
        reset_workspace(token)
    assert lookup() is FULL
    store.modes["site"] = AccessMode.READ_ONLY  # tightened mid-session: read again per act
    assert lookup() is AccessMode.READ_ONLY
    token = bind_workspace("broken")
    try:
        assert handlers._computer_access_mode()() is AccessMode.READ_ONLY  # fail closed
    finally:
        reset_workspace(token)
    handlers.set_computer_access(None)
    token = bind_workspace("site")
    try:
        assert handlers._computer_access_mode()() is None
    finally:
        reset_workspace(token)
