"""Headless end-to-end live computer use (Task 14, step 2).

The real ``LiveSession``, the real IPC handlers (``computer.screen_state``,
``computer.act_result``, ``computer.control``, ``tool.confirm``) and ``live_ipc``, driven by a
scripted fake Mac app that answers ``perceive`` / ``act`` with fixture-shaped screen states
and a scripted reasoner. No network, no real model, no real screen or input.
"""

from __future__ import annotations

import asyncio
import json
import socket
import time
from typing import Any

import pytest

from agent_host.computer_use.live_session import SCREEN_CHANGED_PREFIX
from agent_host.core.services.ipc_bridge import IPCBridge
from tests.unit.test_cu_live_ipc import (
    App,
    Client,
    Model,
    Req,
    call,
    make,
    run,
    until,
)

WINDOW = [0.0, 0.0, 1440.0, 900.0]
SUBJECT_FRAME = [400.0, 200.0, 600.0, 30.0]
SEND_FRAME = [840.0, 520.0, 80.0, 40.0]
BOLD_FRAME = [500.0, 160.0, 48.0, 24.0]


@pytest.fixture(autouse=True)
def no_network(monkeypatch: pytest.MonkeyPatch) -> None:
    """Any socket connection fails the test: the reasoner is scripted, the app is fake."""

    def refuse(*args: Any, **kwargs: Any) -> None:
        raise AssertionError("network access in the live computer-use e2e test")

    monkeypatch.setattr(socket.socket, "connect", refuse)
    monkeypatch.setattr(socket, "create_connection", refuse)


def element(id: int, role: str, label: str, frame: list[float], **extra: Any) -> dict[str, Any]:
    out: dict[str, Any] = {
        "id": id, "role": role, "subrole": "", "label": label, "value": "", "frame": frame,
        "enabled": True, "focused": False, "selected": False, "secure": False,
        "text_selection": None, "actions": ["AXPress"] if role == "AXButton" else [],
    }
    out.update(extra)
    return out


class Compose:
    """A Mail compose window: a Subject field, a Bold button and a Send button."""

    def __init__(self) -> None:
        self.subject = ""
        self.title = "New Message"
        self.bold = False

    def state(self, op_id: str) -> dict[str, Any]:
        return {
            "op_id": op_id,
            "screenshot_png_b64": "",  # legal: the model then works from elements only
            "width_pt": 1440, "height_pt": 900, "scale": 2.0,
            "app_name": "Mail", "bundle_id": "com.apple.mail",
            "window_title": self.title, "url": "",
            "elements": [
                element(1, "AXWindow", self.title, WINDOW),
                element(4, "AXTextField", "Subject", SUBJECT_FRAME, value=self.subject,
                        focused=True, text_selection=[len(self.subject), 0]),
                element(5, "AXButton", "Bold", BOLD_FRAME, selected=self.bold),
                element(6, "AXButton", "Send", SEND_FRAME),
            ],
            "truncated": False,
            "tier": "ax",
        }

    def act(self, action: dict[str, Any]) -> dict[str, Any]:
        ok = {"ok": True, "error": "", "used": "ax", "precheck": {"found": True},
              "after": None}
        if action["type"] == "type_text":
            self.subject += action["text"]
            after = element(4, "AXTextField", "Subject", SUBJECT_FRAME, value=self.subject,
                            focused=True, text_selection=[len(self.subject), 0])
            return {**ok, "after": after}
        if action["type"] == "click" and action.get("element_id") == 6:
            self.title = "Sent"
        if action["type"] == "click" and action.get("element_id") == 5:
            self.bold = not self.bold
            self.title = "New Message — Edited"
        return ok


def wire(app: App, compose: Compose) -> None:
    app.on_perceive = lambda op_id, n: compose.state(op_id)
    app.on_act = compose.act


def last_state(app: App) -> str:
    return app.ui("state")[-1]["state"]


@pytest.mark.asyncio
async def test_prompt_session_delivers_through_real_request_scoped_bridge() -> None:
    """The queue worker must retain its owning prompt's right to send to the app."""
    model = Model([
        call("type_text", intent="Type the subject", element_id=4, text="Dentist 3pm"),
        call("done", intent="Finish", summary="Subject entered",
             evidence="Dentist 3pm"),
    ])
    infra, app, audit, _ = make(model)
    compose = Compose()
    wire(app, compose)

    class Transport(Client):
        async def send(self, data: bytes) -> None:
            await super().send(data)
            message = json.loads(data)
            if message.get("system", {}).get("domain") == "computer":
                await app.send_request_message(
                    client=self, request_id="req-1", payload=data, require_in_flight=True
                )

    client = Transport()
    app.client = client
    owner = asyncio.current_task()
    assert owner is not None
    infra._ipc_bridge = IPCBridge(
        server=None, active_tasks={"req-1": owner}, cancelled_requests=set(),
    )
    # Unlike wait_for, timeout keeps this coroutine in the tracked prompt task.
    async with asyncio.timeout(10):
        outcome = await infra.run_computer_session(
            task="Enter the subject", client=client, envelope_request_id="req-1",
            model="gemini-3.8-flash",
        )

    assert outcome["ok"] is True, outcome
    assert compose.subject == "Dentist 3pm"
    assert len(app.acts()) == 1
    assert app.perceives >= 3  # initial, pre-check and verification
    assert app.ui("done")[0]["summary"] == "Subject entered"
    assert last_state(app) == "stopped"
    assert len(audit.named("computer_action")) == 1


@pytest.mark.asyncio
async def test_type_submit_allow_once_done_with_evidence() -> None:
    model = Model([
        call("type_text", intent="Type the subject", element_id=4, text="Dentist 3pm"),
        call("click", intent="Send the message", element_id=6),
        call("done", intent="Finish", summary="Sent the message",
             evidence="Sent"),
    ])
    infra, app, audit, client = make(model)
    compose = Compose()
    wire(app, compose)
    app.on_guard = lambda card: (True, "once")  # the owner clicks "Allow once"

    outcome = await run(infra, client)

    assert outcome["ok"] is True and outcome["output"] == "Sent the message"
    acts = app.acts()
    assert [a["action"]["type"] for a in acts] == ["type_text", "click"]
    assert acts[0]["action"]["text"] == "Dentist 3pm" and acts[1]["action"]["element_id"] == 6
    for act in acts:  # Rulings 84 / 86: every act carries its expiry and its perceive
        assert act["expires_at_ms"] > 0 and act["perceive_id"] >= 1
    [card] = app.ui("guard")
    assert card["category"] == "send_submit" and card["owner_auth"] is False
    assert "task" in card["buttons"]
    assert [r["decision"] for r in app.ui("guard_resolved")] == ["once"]
    assert app.ui("done")[0]["summary"] == "Sent the message"
    assert compose.subject == "Dentist 3pm" and compose.title == "Sent"
    assert last_state(app) == "stopped"
    # Audit before execute; the typed text itself is never stored.
    assert len(audit.named("computer_action")) == 2
    assert "Dentist 3pm" not in repr(audit.events)


@pytest.mark.asyncio
async def test_denied_send_is_refused_when_proposed_again() -> None:
    model = Model([
        call("click", intent="Send the message", element_id=6),
        call("click", intent="Just send it now", element_id=6),  # reworded re-proposal
        call("done", intent="Finish", summary="Not sent", evidence="New Message"),
    ])
    infra, app, audit, client = make(model)
    wire(app, Compose())
    app.on_guard = lambda card: (False, None)  # Deny

    outcome = await run(infra, client)

    assert outcome["ok"] is True
    assert app.acts() == []  # never sent
    assert len(app.ui("guard")) == 1  # the re-proposal is refused without a second card
    assert [r["decision"] for r in app.ui("guard_resolved")] == ["deny"]
    decisions = [g["decision"] for g in audit.named("computer_guard")]
    assert decisions == ["deny", "refused_previously_denied"]


@pytest.mark.asyncio
async def test_kill_switch_mid_act_stops_everything() -> None:
    model = Model([
        call("click", intent="Make it bold", element_id=5),
        call("click", intent="And again", element_id=5),
        call("done", intent="Finish", summary="x", evidence="y"),
    ])
    infra, app, audit, client = make(model)
    compose = Compose()
    wire(app, compose)
    in_flight: list[str] = []

    async def deliver(msg_op: str) -> None:
        await until(lambda: bool(in_flight))
        # ⌘⌥Esc: the app halts locally and tells the backend to stop ...
        await infra.handle_computer_control(Req("kill", {"action": "stop"}), client)
        # ... and the act that was running reports it was halted.
        await infra.handle_computer_act_result(Req("late", {
            "op_id": msg_op, "ok": False, "error": "Stopped by the owner — nothing more was done",
            "used": "events", "precheck": {"found": True}, "after": None,
        }), client)

    def act(action: dict[str, Any]) -> None:
        op = app.acts()[-1]["op_id"]
        in_flight.append(op)
        asyncio.get_running_loop().create_task(deliver(op))
        return None  # the act is in flight when the kill switch fires

    app.on_act = act  # type: ignore[assignment]
    outcome = await run(infra, client)

    assert len(app.acts()) == 1  # nothing after the kill switch
    assert last_state(app) == "stopped"
    assert app.ui("done") == []
    assert outcome["ok"] is False
    assert model.calls == 1


@pytest.mark.asyncio
async def test_stale_perceive_id_is_refused_and_replanned() -> None:
    model = Model([
        call("click", intent="Make it bold", element_id=5),
        call("done", intent="Finish", summary="Re-planned", evidence="Bold"),
    ])
    infra, app, audit, client = make(model)
    compose = Compose()
    wire(app, compose)
    refused: list[dict[str, Any]] = []

    def act(action: dict[str, Any]) -> dict[str, Any]:
        sent = app.acts()[-1]
        assert sent["perceive_id"] == app.perceives  # the pre-check's own perceive
        refused.append(sent)
        # The app has perceived again since the backend's pre-check (Ruling 86).
        return {"ok": False, "used": "ax", "precheck": {"found": True}, "after": None,
                "error": f"{SCREEN_CHANGED_PREFIX} (perceive {sent['perceive_id']}, now "
                         f"{sent['perceive_id'] + 1}); nothing was done"}

    app.on_act = act
    outcome = await run(infra, client)

    assert outcome["ok"] is True and outcome["output"] == "Re-planned"
    assert len(app.acts()) == len(refused) == 1  # refused, never retried blindly
    assert model.calls == 2  # it re-planned on a fresh look
    assert compose.bold is False


@pytest.mark.asyncio
async def test_expired_act_does_nothing_and_is_not_retried() -> None:
    model = Model([
        call("click", intent="Make it bold", element_id=5),
        call("done", intent="Finish", summary="Gave up", evidence="New Message"),
    ])
    infra, app, audit, client = make(model)
    compose = Compose()
    wire(app, compose)

    async def read_late(op_id: str, expires_at_ms: int) -> None:
        # The app reads the act only after its expiry (a stalled main thread) ...
        await asyncio.sleep(max(0.0, expires_at_ms / 1000 - time.time()) + 0.05)
        assert int(time.time() * 1000) > expires_at_ms
        # ... and refuses it: nothing is performed.
        await infra.handle_computer_act_result(Req("expired", {
            "op_id": op_id, "ok": False, "error": "expired — nothing was done",
            "used": "ax", "precheck": {"found": True}, "after": None,
        }), client)

    def act(action: dict[str, Any]) -> None:
        sent = app.acts()[-1]
        asyncio.get_running_loop().create_task(read_late(sent["op_id"], sent["expires_at_ms"]))
        return None

    app.on_act = act  # type: ignore[assignment]
    outcome = await run(infra, client)

    assert outcome["ok"] is True and outcome["output"] == "Gave up"
    assert len(app.acts()) == 1  # an expired act is never retried
    assert compose.bold is False
    assert model.calls == 2


@pytest.mark.asyncio
async def test_high_risk_card_asks_for_owner_auth() -> None:
    model = Model([
        call("run_shell", intent="List the Desktop", command="ls ~/Desktop"),
        call("done", intent="Finish", summary="Not run", evidence="Denied"),
    ])
    infra, app, audit, client = make(model)
    wire(app, Compose())
    app.on_guard = lambda card: (False, None)

    await run(infra, client)

    [card] = app.ui("guard")
    assert card["category"] == "shell"
    assert card["owner_auth"] is True  # Ruling 100: Touch ID / login password
    assert card["full_what"] == "ls ~/Desktop" and card["what_truncated"] is False
    assert "task" not in card["buttons"]
    assert app.acts() == []


