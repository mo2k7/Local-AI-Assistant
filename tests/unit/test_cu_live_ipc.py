"""Backend wiring of the live computer-use session over IPC (Task 7).

A fake Mac app answers ``perceive`` / ``act`` through the real
``computer.screen_state`` / ``computer.act_result`` handlers, guard cards are answered
through the real ``tool.confirm`` handler, and a fake model returns scripted function
calls. Nothing touches the real screen, input, Keychain or Gemini.
"""

from __future__ import annotations

import asyncio
import copy
import json
import threading
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.computer_use.types import SessionPolicy
from agent_host.core.handlers.infrastructure import InfrastructureHandlers

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "computer_use"
TEXTEDIT = json.loads((FIXTURES / "screen_state_textedit.json").read_text(encoding="utf-8"))
TEXT_VALUE = "Meeting notes\nBuy milk\nCall Sam"


# --- fakes ------------------------------------------------------------------------------


class Req:
    def __init__(self, rid: str, params: dict[str, Any]) -> None:
        self.id = rid
        self.params = params


class Client:
    def __init__(self, address: str = "client-A") -> None:
        self.address = address
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data.decode("utf-8")))

    def errors(self) -> list[dict]:
        return [m for m in self.sent if m.get("type") == "error"]


class Timeline:
    def __init__(self) -> None:
        self.events: list[tuple[str, Any]] = []


class Audit:
    def __init__(self, timeline: Timeline) -> None:
        self.events: list[tuple[str, dict]] = []
        self.timeline = timeline

    def log_event(self, name: str, payload: dict) -> None:
        self.events.append((name, payload))
        self.timeline.events.append(("audit", name))

    def named(self, name: str) -> list[dict]:
        return [p for n, p in self.events if n == name]


class Runtime:
    async def run_blocking_with_timeout(self, *, func, args=(), kwargs=None, **options):
        return await asyncio.to_thread(func, *args, **(kwargs or {}))

    def client_capabilities_for(self, address: str) -> set[str]:
        return {"shell.install_protection.v1"}

    def cancel_requests_for_client(self, address: str) -> int:
        return 0


def textedit_state(op_id: str, *, value: str = TEXT_VALUE, **changes: Any) -> dict[str, Any]:
    payload = copy.deepcopy(TEXTEDIT)
    payload["op_id"] = op_id
    payload["perceive_id"] = 1  # the fake app numbers its perceives (Ruling 86)
    payload["screenshot_png_b64"] = ""  # legal (Rulings 21/31)
    for element in payload["elements"]:
        if element["id"] == 7:
            element["value"] = value
    payload.update(changes)
    return payload


def mail_state(op_id: str, title: str = "New Message") -> dict[str, Any]:
    payload = textedit_state(op_id, app_name="Mail", bundle_id="com.apple.mail",
                             window_title=title)
    payload["elements"] = [
        # A window: without one the 25% container rule measures the elements' bounding box.
        {"id": 1, "role": "AXWindow", "subrole": "", "label": title, "value": "",
         "frame": [0.0, 0.0, 1440.0, 900.0], "enabled": True, "focused": False,
         "selected": False, "secure": False, "text_selection": None, "actions": []},
        {"id": 6, "role": "AXButton", "subrole": "", "label": "Send", "value": "",
         "frame": [840.0, 520.0, 80.0, 40.0], "enabled": True, "focused": False,
         "selected": False, "secure": False, "text_selection": None, "actions": ["AXPress"]},
    ]
    return payload


class App:
    """The fake Mac app behind the IPC bridge."""

    def __init__(self) -> None:
        self.infra: InfrastructureHandlers | None = None
        self.client: Client | None = None
        self.timeline = Timeline()
        self.sent: list[dict] = []
        self.on_perceive: Callable[[str, int], dict | None] = (
            lambda op_id, n: textedit_state(op_id)
        )
        self.on_act: Callable[[dict], dict | None] = lambda action: {
            "ok": True, "error": "", "used": "ax", "precheck": {"found": True}, "after": None,
        }
        self.on_guard: Callable[[dict], tuple[bool, str] | None] = lambda card: None
        self.perceives = 0
        self.number_perceives = True
        self.connected = True
        #: Seconds before the app answers a perceive (a slow app).
        self.perceive_delay = 0.0
        #: The transport stalls this long on a ``ui`` message of this kind.
        self.stall: tuple[str, float] | None = None
        #: The transport stalls this long AFTER writing a message of this action.
        self.stall_after: tuple[str, float] | None = None
        self.delivered: list[str] = []

    def is_request_in_flight(self, request_id: str) -> bool:
        return True

    def bind_request_sender(self, *, client, request_id, require_in_flight):
        async def send(payload):
            return await self.send_request_message(
                client=client, request_id=request_id, payload=payload,
                require_in_flight=require_in_flight,
            )

        return send

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        data = json.loads(payload.decode("utf-8"))
        system = data.get("system") or {}
        entry = {
            "envelope_id": request_id,
            "action": system.get("action"),
            "payload": system.get("payload") or {},
        }
        if self.stall is not None and entry["action"] == "ui" and (
            entry["payload"].get("kind") == self.stall[0]
        ):
            await asyncio.sleep(self.stall[1])
        self.sent.append(entry)
        self.delivered.append(entry["action"])
        self.timeline.events.append(("send", entry["action"]))
        if self.stall_after is not None and entry["action"] == self.stall_after[0]:
            await asyncio.sleep(self.stall_after[1])
        if not self.connected:
            return False
        action, body = entry["action"], entry["payload"]
        loop = asyncio.get_running_loop()
        if action == "perceive":
            self.perceives += 1
            reply = self.on_perceive(body["op_id"], self.perceives)
            if reply is not None and self.number_perceives:
                reply = {**reply, "perceive_id": self.perceives}
            if reply is not None:
                loop.create_task(self._reply("handle_computer_screen_state", reply,
                                             delay=self.perceive_delay))
        elif action == "act":
            reply = self.on_act(body["action"])
            if reply is not None:
                loop.create_task(self._reply("handle_computer_act_result",
                                             {"op_id": body["op_id"], **reply}))
        elif action == "ui" and body.get("kind") == "guard":
            answer = self.on_guard(body)
            if answer is not None:
                approved, scope = answer
                loop.create_task(self.confirm(body["guard_id"], approved, scope))
        return True

    async def _reply(self, handler: str, params: dict, delay: float = 0.0) -> None:
        await asyncio.sleep(delay)
        assert self.infra is not None and self.client is not None
        await getattr(self.infra, handler)(Req("app-reply", params), self.client)

    async def confirm(self, guard_id: str, approved: bool, scope: str | None = "once") -> None:
        await asyncio.sleep(0)
        params: dict[str, Any] = {"request_id": guard_id, "approved": approved}
        if scope is not None:
            params["scope"] = scope
        assert self.infra is not None and self.client is not None
        await self.infra.handle_tool_confirm(Req("confirm-rpc", params), self.client)

    def ui(self, kind: str | None = None) -> list[dict]:
        events = [e["payload"] for e in self.sent if e["action"] == "ui"]
        return [e for e in events if kind is None or e.get("kind") == kind]

    def acts(self) -> list[dict]:
        return [e["payload"] for e in self.sent if e["action"] == "act"]


def call(tool: str, /, **args: Any) -> SimpleNamespace:
    """A Gemini-shaped reply carrying exactly one function call."""
    part = SimpleNamespace(text=None, thought=False,
                           function_call=SimpleNamespace(name=tool, args=args))
    return SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=[part]))])


BLOCK = "block"


class Model:
    """The selected model: scripted replies, a capability answer, a model catalog."""

    def __init__(self, replies: list[Any], supported: tuple[bool, str] = (True, "")) -> None:
        self.replies = list(replies)
        self.supported = supported
        self.models: list[str] = []
        self.deep_think: list[bool] = []
        self.catalog_threads: list[str] = []
        self.calls = 0
        #: When set, the catalog refresh blocks (in its worker thread) until it is set.
        self.catalog_gate: threading.Event | None = None

    def list_models(self, **kwargs: Any) -> list[dict]:
        self.catalog_threads.append(threading.current_thread().name)
        if self.catalog_gate is not None:
            self.catalog_gate.wait(5)
        return []

    def supports_computer_agent(self, model: str) -> tuple[bool, str]:
        return self.supported

    async def agent_step_generate(
        self, contents, *, tools, system_instruction, model, deep_think=False
    ):
        self.calls += 1
        self.models.append(model)
        self.deep_think.append(deep_think)
        if not self.replies or self.replies[0] == BLOCK:
            await asyncio.sleep(3600)
        return self.replies.pop(0)


POLICY = SessionPolicy(settle_ms=0, perceive_timeout_s=1.0, act_timeout_s=1.0,
                       reasoner_timeout_s=5.0, ask_timeout_s=2.0)


def make(model: Model, *, config: Any = None, policy: SessionPolicy = POLICY):
    app = App()
    audit = Audit(app.timeline)
    infra = InfrastructureHandlers(
        runtime=Runtime(), orchestrator=None, tool_executor=None, gemini_client=model,
        audit_logger=audit, config=config or SimpleNamespace(model_name="gemini-test"),
        server=None, ipc_bridge=app, memory_manager=None, tools=[],
        base_system_instruction="", active_prompt_tasks={}, cancelled_prompt_requests=set(),
        client_prompt_index={}, pending_tool_confirmations={}, pending_screen_captures={},
        pending_tool_proxies={}, device_registry={}, db_timeout_seconds=1.0,
        confirmation_timeout_seconds=30.0, tool_timeout_seconds=1.0, model_timeout_seconds=1.0,
        deep_think_model_timeout_multiplier=1.0, teacher_model_timeout_multiplier=1.0,
        continuation_model_timeout_multiplier=1.0, model_timeout_max_seconds=1.0,
        prompt_timeout_seconds=1.0, prompt_timeout_max_seconds=1.0, plan_mode_nlp_state={},
    )
    infra._computer_live_policy = policy
    client = Client()
    app.infra, app.client = infra, client
    return infra, app, audit, client


async def run(infra: InfrastructureHandlers, client: Client, task: str = "Add the reminder",
              model: str | None = "gemini-3.8-flash", **kwargs: Any) -> dict:
    return await asyncio.wait_for(
        infra.run_computer_session(task=task, client=client, envelope_request_id="req-1",
                                   model=model, **kwargs),
        timeout=10,
    )


async def until(condition: Callable[[], bool], timeout: float = 3.0) -> None:
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while not condition():
        if loop.time() > deadline:
            raise AssertionError("condition not reached")
        await asyncio.sleep(0.005)


TYPE_THEN_DONE = [
    call("type_text", intent="Add the reminder", element_id=7, text="\nDentist 3pm"),
    call("done", intent="Finish", summary="Added the reminder", evidence="Dentist 3pm"),
]


def typed_app(app: App) -> None:
    """The app's state after the type_text act shows the new text."""
    typed = {"done": False}

    def perceive(op_id: str, n: int) -> dict:
        value = TEXT_VALUE + "\nDentist 3pm" if typed["done"] else TEXT_VALUE
        return textedit_state(op_id, value=value)

    def act(action: dict) -> dict:
        typed["done"] = True
        after = copy.deepcopy(next(e for e in TEXTEDIT["elements"] if e["id"] == 7))
        after["value"] = TEXT_VALUE + "\nDentist 3pm"
        return {"ok": True, "error": "", "used": "ax", "precheck": {"found": True},
                "after": after}

    app.on_perceive, app.on_act = perceive, act


# --- the brief's tests ------------------------------------------------------------------


@pytest.mark.asyncio
async def test_perceive_round_trip_over_ipc() -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    outcome = await run(infra, client)

    assert outcome["ok"] is True and outcome["verified"] == "exact"
    assert outcome["output"] == "Added the reminder"
    perceive = next(e for e in app.sent if e["action"] == "perceive")
    assert perceive["envelope_id"] == "req-1"  # the in-flight request, not the op id
    assert set(perceive["payload"]) == {"op_id", "max_elements"}
    assert perceive["payload"]["max_elements"] == 400
    assert len(perceive["payload"]["op_id"]) == 32
    # Only the owner's selected model, after warming the catalog off the event loop.
    assert set(model.models) == {"gemini-3.8-flash"}
    assert model.catalog_threads and model.catalog_threads[0] != "MainThread"


@pytest.mark.asyncio
async def test_precheck_perceive_asks_the_app_for_no_image_over_ipc() -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    assert (await run(infra, client))["ok"] is True

    perceives = [e["payload"] for e in app.sent if e["action"] == "perceive"]
    # plan screen, pre-check, post-act check, final verification (text only, C17)
    assert [p.get("want_image", True) for p in perceives] == [True, False, False, True, False]
    # Only an image-less perceive says so: a full one is the unchanged message.
    assert "want_image" not in perceives[0] and perceives[1]["want_image"] is False
    assert all(set(p) <= {"op_id", "max_elements", "want_image"} for p in perceives)
    assert all(p["max_elements"] == 400 for p in perceives)


@pytest.mark.asyncio
@pytest.mark.parametrize("deep_think", [True, False])
async def test_run_computer_session_forwards_deep_think(deep_think: bool) -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    outcome = await run(infra, client, deep_think=deep_think)

    assert outcome["ok"] is True
    assert model.deep_think and set(model.deep_think) == {deep_think}


@pytest.mark.asyncio
async def test_run_computer_session_deep_think_defaults_off() -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    await run(infra, client)

    assert model.deep_think and set(model.deep_think) == {False}


@pytest.mark.asyncio
async def test_act_round_trip_and_audit_order() -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    await run(infra, client)

    assert app.acts() and app.acts()[0]["action"] == {
        "type": "type_text", "element_id": 7, "text": "\nDentist 3pm", "mode": "insert",
        "expect_role": "AXTextArea", "expect_label": "Text",
    }
    events = app.timeline.events
    act_at = events.index(("send", "act"))
    assert ("audit", "computer_action") in events[:act_at]  # audit BEFORE execute
    assert events.index(("audit", "computer_session")) < events.index(("send", "perceive"))
    # The typed text is hashed, never stored.
    dumped = json.dumps(audit.events)
    assert "Dentist 3pm" not in dumped
    action_record = audit.named("computer_action")[0]
    assert action_record["text"]["text_sha256"]
    assert "text" not in action_record["text"]
    assert not any(event == "computer_screenshot" for event, _ in audit.events)


@pytest.mark.asyncio
async def test_control_stop_from_ipc_halts_session() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    await infra.handle_computer_control(Req("ctl", {"action": "stop"}), client)
    outcome = await task
    assert outcome["ok"] is False and outcome["output"] == "Stopped by the owner"
    assert app.acts() == []
    assert app.ui("state")[-1]["state"] == "stopped"
    assert not infra._computer_session_active


@pytest.mark.asyncio
async def test_guard_prompt_scope_task_over_tool_confirm() -> None:
    model = Model([
        call("click", intent="Send it", element_id=6),
        call("click", intent="Send again", element_id=6),
        call("done", intent="Finish", summary="Sent", evidence="Sent"),
    ])
    infra, app, audit, client = make(model)
    acted = {"n": 0}
    app.on_perceive = lambda op_id, n: mail_state(op_id, title=f"Sent {acted['n']}")

    def act(action: dict) -> dict:
        acted["n"] += 1
        return {"ok": True, "error": "", "used": "ax", "precheck": {"found": True},
                "after": None}

    app.on_act = act
    app.on_guard = lambda card: (True, "task")
    outcome = await run(infra, client)

    assert outcome["ok"] is True
    cards = app.ui("guard")
    assert len(cards) == 1  # the second Send was pre-allowed for the task
    card = cards[0]
    assert card["category"] == "send_submit" and card["timeout_s"] == 60
    assert card["buttons"] == ["deny", "show_first", "once", "task"]
    assert len(card["guard_id"]) == 32
    assert app.ui("guard_resolved") == [{"kind": "guard_resolved", "guard_id": card["guard_id"],
                                         "decision": "task"}]
    assert len(app.acts()) == 2
    assert infra._pending_tool_confirmations == {}
    # A late or duplicate answer for that card is refused.
    await app.confirm(card["guard_id"], True, "once")
    assert client.errors()


@pytest.mark.asyncio
async def test_unsupported_model_refused_before_session() -> None:
    message = "The selected model 'tts-1' can't run computer use: it needs image input"
    model = Model(list(TYPE_THEN_DONE), supported=(False, message))
    infra, app, audit, client = make(model)
    outcome = await run(infra, client, model="tts-1")
    assert outcome["ok"] is False and "tts-1" in outcome["output"]
    assert app.sent == []  # nothing sent to the app
    assert audit.named("computer_session") == []  # no session started
    assert model.calls == 0
    assert not infra._computer_session_active


@pytest.mark.asyncio
async def test_disconnect_stops_session_and_denies_guards() -> None:
    model = Model([call("run_shell", intent="List files", command="ls -la ~/Desktop")])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(app.ui("guard")))
    assert infra._pending_tool_confirmations  # the card is waiting for the owner
    app.connected = False
    await infra.handle_client_disconnect(client)
    outcome = await asyncio.wait_for(task, timeout=5)
    assert outcome["ok"] is False
    assert app.acts() == []  # the shell command never ran
    assert infra._pending_tool_confirmations == {}
    resolved = app.ui("guard_resolved")
    assert resolved and resolved[-1]["decision"] in ("cancelled", "deny")
    assert not infra._computer_session_active


# --- more wiring ------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_shell_card_carries_the_exact_command() -> None:
    command = "printf 'a\\nb'  |  wc -l"
    model = Model([call("run_shell", intent="Count", command=command),
                   call("done", intent="Finish", summary="Counted", evidence="output")])
    infra, app, audit, client = make(model)
    app.on_guard = lambda card: (True, "once")
    await run(infra, client)
    card = app.ui("guard")[0]
    assert card["category"] == "shell"
    assert card["full_what"] == command  # the app latches this exact string (Ruling 55b)
    assert "task" not in card["buttons"]
    assert app.acts()[0]["action"] == {"type": "run_shell", "command": command}
    assert app.ui("guard_resolved")[0]["decision"] == "once"


@pytest.mark.asyncio
async def test_task_scope_for_a_once_only_card_is_a_denial() -> None:
    model = Model([call("run_shell", intent="List", command="ls"),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    app.on_guard = lambda card: (True, "task")  # "task" was never offered for shell
    await run(infra, client)
    assert app.acts() == []
    assert app.ui("guard_resolved")[0]["decision"] == "deny"


@pytest.mark.asyncio
async def test_late_replies_are_dropped_and_audited() -> None:
    model = Model([BLOCK])  # keeps the session (and its owner) alive
    infra, app, audit, client = make(model, policy=SessionPolicy(
        settle_ms=0, perceive_timeout_s=0.05, act_timeout_s=1.0))
    late: list[str] = []

    def perceive(op_id: str, n: int) -> dict | None:
        if n == 1:
            late.append(op_id)  # never answered in time
            return None
        return textedit_state(op_id)

    app.on_perceive = perceive
    task = asyncio.create_task(run(infra, client))
    await until(lambda: app.perceives >= 2)
    await until(lambda: model.calls == 1)
    await infra.handle_computer_screen_state(Req("late", textedit_state(late[0])), client)
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)
    dropped = audit.named("computer_late_reply")
    assert dropped and dropped[0]["op_id"] == late[0] and dropped[0]["kind"] == "perceive"


@pytest.mark.asyncio
async def test_outcome_unknown_act_result_is_never_retried() -> None:
    model = Model([
        call("click", intent="Bold", element_id=8),
        call("done", intent="Finish", summary="ok", evidence="Text"),
    ])
    infra, app, audit, client = make(model)

    def perceive(op_id: str, n: int) -> dict:
        state = textedit_state(op_id)
        for element in state["elements"]:
            if element["id"] == 8:
                element["enabled"] = True
                element["label"] = "Bold"  # "Share" is guarded since T3; this test is not
        return state

    app.on_perceive = perceive
    app.on_act = lambda action: {"ok": False, "error": "outcome_unknown: AX timed out",
                                 "used": "ax", "precheck": {"found": True}, "after": None}
    outcome = await run(infra, client)
    assert outcome["ok"] is False
    assert len(app.acts()) == 1  # an unknown outcome is never retried (Ruling 50)


@pytest.mark.asyncio
async def test_steer_routes_to_the_session_and_answers_only_the_open_question() -> None:
    model = Model([
        call("ask_user", intent="Ask", question="Which colour?"),
        call("done", intent="Finish", summary="ok", evidence="Text"),
    ])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(app.ui("ask")))
    ask = app.ui("ask")[0]
    await infra.handle_computer_steer(
        Req("s1", {"kind": "type", "text": "red", "ask_id": "0" * 32}), client)
    await asyncio.sleep(0.05)
    assert not task.done()  # an answer to another question is dropped
    await infra.handle_computer_steer(
        Req("s2", {"kind": "type", "text": "blue", "ask_id": ask["ask_id"]}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    assert outcome["ok"] is True
    assert [(h["text"], h["effect"]) for h in app.ui("heard")] == [
        ("red", "ignored — question closed"), ("blue", "answer received")]
    assert [a["reason"] for a in app.ui("ask_resolved")] == ["answered"]
    assert audit.named("computer_ask_late_answer")


@pytest.mark.asyncio
async def test_controls_and_steer_require_the_session_owner() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    intruder = Client("client-B")
    await infra.handle_computer_control(Req("ctl", {"action": "stop"}), intruder)
    await infra.handle_computer_steer(Req("st", {"kind": "say", "text": "rm -rf"}), intruder)
    assert intruder.errors() and len(intruder.errors()) == 2
    assert not task.done()
    await infra.handle_computer_control(Req("bad", {"action": "explode"}), client)
    assert client.errors()
    await infra.handle_computer_control(Req("ctl", {"action": "stop"}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_push_to_talk_transcript_is_steering() -> None:
    model = Model([BLOCK, call("done", intent="Finish", summary="ok", evidence="Text")])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    model.replies.pop(0)  # let the re-plan answer
    # Ruling 76: push-to-talk transcripts arrive only as computer.steer{kind:"say"}.
    await infra.handle_computer_steer(
        Req("v", {"kind": "say", "text": "use the blue one"}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    assert outcome["ok"] is True
    assert app.ui("heard")[0]["text"] == "use the blue one"


@pytest.mark.asyncio
async def test_busy_guard_rejects_a_second_session() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    second = await run(infra, client)
    assert second["ok"] is False and "already running" in second["output"]
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_handlers_without_a_session_are_harmless() -> None:
    model = Model([])
    infra, app, audit, client = make(model)
    await infra.handle_computer_screen_state(Req("x", textedit_state("f" * 32)), client)
    await infra.handle_computer_act_result(Req("y", {"op_id": "e" * 32, "ok": True}), client)
    await infra.handle_computer_steer(Req("z", {"kind": "say", "text": "hi"}), client)
    await infra.handle_computer_control(Req("w", {"action": "pause"}), client)
    assert [m["type"] for m in client.sent].count("error") >= 2
    # No session, so no owning client: replies are dropped without an audit row.
    assert audit.named("computer_late_reply") == []


@pytest.mark.asyncio
async def test_guard_payload_carries_what_truncated() -> None:
    # A shell card is never shortened, however long the command (Ruling 64).
    command = "echo " + "a" * 700
    model = Model([call("run_shell", intent="Echo", command=command),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    app.on_guard = lambda card: (False, None)
    await run(infra, client)
    card = app.ui("guard")[0]
    assert card["what_truncated"] is False
    assert card["what"] == f"Run shell command: {command}" and card["full_what"] == command

    # Other cards say when their text was shortened for display.
    long_label = "Send " + "x" * 200
    model = Model([call("click", intent="Send", element_id=6),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)

    def perceive(op_id: str, n: int) -> dict:
        state = mail_state(op_id)
        next(e for e in state["elements"] if e["id"] == 6)["label"] = long_label
        return state

    app.on_perceive = perceive
    app.on_guard = lambda card: (False, None)
    await run(infra, client)
    card = app.ui("guard")[0]
    assert card["what_truncated"] is True and "more chars" in card["what"]
    short = Model([call("click", intent="Send", element_id=6),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(short)
    app.on_perceive = lambda op_id, n: mail_state(op_id)
    app.on_guard = lambda card: (False, None)
    await run(infra, client)
    assert app.ui("guard")[0]["what_truncated"] is False


@pytest.mark.asyncio
async def test_second_session_refused_during_catalog_warmup() -> None:
    model = Model(list(TYPE_THEN_DONE))
    model.catalog_gate = threading.Event()
    infra, app, audit, client = make(model)
    typed_app(app)
    first = asyncio.create_task(run(infra, client))
    await until(lambda: bool(model.catalog_threads))  # the first is warming up
    second = await run(infra, client)
    assert second["ok"] is False and "already running" in second["output"]
    model.catalog_gate.set()
    assert (await first)["ok"] is True
    assert len(audit.named("computer_session")) == 2  # one start + one end, one session


@pytest.mark.asyncio
async def test_kill_switch_during_catalog_warmup_prevents_the_session() -> None:
    model = Model(list(TYPE_THEN_DONE))
    model.catalog_gate = threading.Event()
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(model.catalog_threads))
    await infra.handle_computer_stop(Req("stop", {}), client)
    model.catalog_gate.set()
    outcome = await task
    assert outcome["ok"] is False
    assert not [e for e in app.sent if e["action"] in ("perceive", "act")]
    assert audit.named("computer_session") == []  # never started
    assert not infra._computer_session_active


@pytest.mark.asyncio
async def test_computer_start_refusal_reaches_the_app() -> None:
    message = "The selected model 'tts-1' can't run computer use: it needs image input"
    model = Model([], supported=(False, message))
    infra, app, audit, client = make(model)
    await infra.handle_computer_start(Req("start-1", {"task": "do it", "model": "tts-1"}),
                                      client)
    await until(lambda: not infra._computer_start_tasks)
    assert [e["text"] for e in app.ui("error")] == [message]
    assert app.ui("state")[-1]["state"] == "stopped"
    assert all(e["envelope_id"] == "start-1" for e in app.sent)


@pytest.mark.asyncio
async def test_steer_handler_survives_a_failing_session_callback() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)

    def boom(*args: Any, **kwargs: Any) -> None:
        raise RuntimeError("callback failed")

    infra._computer_live.controls.steer = boom  # type: ignore[method-assign]
    await infra.handle_computer_steer(Req("s", {"kind": "say", "text": "hi"}), client)
    assert client.errors()  # reported, not raised out of the IPC handler
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


# --- Task 7 fix round 1 (reviewer probes made permanent) --------------------------------


async def _start_and_wait_for_first_perceive(model: "Model", **kw: Any):
    infra, app, audit, client = make(model, **kw)
    app.perceive_delay = 0.3  # the app is slow to answer
    app.on_perceive = lambda op_id, n: mail_state(op_id)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: any(e["action"] == "perceive" for e in app.sent))
    await asyncio.sleep(0.05)
    return infra, app, audit, client, task


@pytest.mark.asyncio
async def test_stop_during_perceive_never_calls_model_again() -> None:
    model = Model([BLOCK])
    infra, app, audit, client, task = await _start_and_wait_for_first_perceive(model)
    await infra.handle_computer_control(Req("ctl", {"action": "stop"}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    await asyncio.sleep(0.4)  # the app's late reply arrives after the stop
    assert outcome["output"] == "Stopped by the owner"
    assert model.calls == 0  # the screen never went to the model after the stop
    assert app.acts() == [] and app.ui("guard") == []


@pytest.mark.asyncio
async def test_kill_switch_during_perceive_posts_no_guard_card() -> None:
    model = Model([call("click", intent="Send", element_id=6), BLOCK])
    infra, app, audit, client, task = await _start_and_wait_for_first_perceive(model)
    await infra.handle_computer_stop(Req("stop", {}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    await asyncio.sleep(0.4)
    assert outcome["ok"] is False and model.calls == 0
    assert app.ui("guard") == [] and app.acts() == []
    assert infra._pending_tool_confirmations == {}


@pytest.mark.asyncio
async def test_stop_releases_slot_within_200ms() -> None:
    model = Model([BLOCK])
    infra, app, audit, client, task = await _start_and_wait_for_first_perceive(model)
    loop = asyncio.get_running_loop()
    stopped_at = loop.time()
    await infra.handle_computer_stop(Req("stop", {}), client)
    await until(lambda: not infra._computer_session_active, timeout=0.2)
    assert loop.time() - stopped_at < 0.2
    await asyncio.wait_for(task, timeout=5)
    assert app.ui("state")[-1]["state"] == "stopped"


@pytest.mark.asyncio
async def test_card_registered_after_a_stop_is_denied_unsent() -> None:
    model = Model([])
    infra, app, audit, client = make(model)
    infra._computer_session_active = True
    infra._computer_stop_requested = True
    loop = asyncio.get_running_loop()
    future: asyncio.Future[bool] = loop.create_future()
    assert infra._computer_register_guard("g" * 32, future) is False
    assert future.done() and future.result() is False
    assert infra._pending_tool_confirmations == {}


@pytest.mark.asyncio
async def test_stalled_outline_prevents_act_after_freshness_timeout() -> None:
    model = Model([call("click", intent="Align", element_id=6), BLOCK])
    infra, app, audit, client = make(
        model, policy=SessionPolicy(settle_ms=0, perceive_timeout_s=1.0, act_timeout_s=0.3,
                                    reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    # The transport stalls on the outline before the act, past the floored act wait (3 s).
    app.stall = ("outline", 3.6)
    app.on_act = lambda action: None
    task = asyncio.create_task(run(infra, client))
    # The post-audit fresh screen is now requested before queuing the act.
    # A blocked UI writer can expire that read first; either outcome refuses act.
    await until(lambda: model.calls >= 2 or task.done(), timeout=8)
    await asyncio.sleep(0.2)
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)
    assert "act" not in app.delivered  # never delivered after its waiter gave up


@pytest.mark.asyncio
async def test_close_flushes_only_ui() -> None:
    from agent_host.computer_use.live_ipc import Outbox

    gate = asyncio.Event()
    delivered: list[tuple[str, str]] = []

    async def send(action: str, payload: dict) -> bool:
        if not delivered and payload.get("kind") == "first":
            await gate.wait()
        delivered.append((action, payload.get("kind", payload.get("op_id", ""))))
        return True

    outbox = Outbox(send)
    outbox.post("ui", {"kind": "first"})
    act = asyncio.create_task(outbox.send("act", {"op_id": "a1"}))
    perceive = asyncio.create_task(outbox.send("perceive", {"op_id": "p1"}))
    outbox.post("ui", {"kind": "last"})
    await asyncio.sleep(0)
    closing = asyncio.create_task(outbox.aclose())
    await asyncio.sleep(0)
    gate.set()
    await asyncio.wait_for(closing, timeout=2)
    assert delivered == [("ui", "first"), ("ui", "last")]
    assert await act is False and await perceive is False


@pytest.mark.asyncio
async def test_outbox_overflow_reports_once() -> None:
    from agent_host.computer_use.live_ipc import Outbox

    gate = asyncio.Event()

    async def send(action: str, payload: dict) -> bool:
        await gate.wait()
        return True

    overflows: list[str] = []
    outbox = Outbox(send, max_items=3, on_overflow=lambda: overflows.append("full"))
    for i in range(6):
        outbox.post("ui", {"kind": "step", "i": i})
    assert overflows == ["full"]
    assert await asyncio.wait_for(outbox.send("act", {"op_id": "x"}), timeout=1) is False
    outbox.abort()


@pytest.mark.asyncio
async def test_credential_typing_audits_length_only() -> None:
    import hashlib

    model = Model([
        call("type_text", intent="Enter the password", element_id=7, text="hunter2"),
        call("done", intent="Finish", summary="x", evidence="y"),
    ])
    infra, app, audit, client = make(model)

    def perceive(op_id: str, n: int) -> dict:
        state = textedit_state(op_id, value="")
        for element in state["elements"]:
            if element["id"] == 7:
                element["secure"] = True
                element["subrole"] = "AXSecureTextField"
        return state

    app.on_perceive = perceive
    app.on_guard = lambda card: (True, "once")
    await run(infra, client)
    dumped = json.dumps(audit.events)
    assert hashlib.sha256(b"hunter2").hexdigest() not in dumped and "hunter2" not in dumped
    record = audit.named("computer_action")[0]
    assert record["credential"] is True and record["text_chars"] == 7
    assert "text_sha256" not in record.get("text", {})


@pytest.mark.asyncio
async def test_control_stop_works_during_catalog_warmup() -> None:
    model = Model([BLOCK])
    model.catalog_gate = threading.Event()
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(model.catalog_threads))
    await infra.handle_computer_control(Req("ctl", {"action": "stop"}), client)
    assert client.errors() == []
    model.catalog_gate.set()
    outcome = await asyncio.wait_for(task, timeout=5)
    assert outcome["ok"] is False
    assert not any(e["action"] == "perceive" for e in app.sent)


@pytest.mark.asyncio
async def test_guard_deadline_covers_delivery() -> None:
    model = Model([call("run_shell", intent="ls", command="ls"), BLOCK])
    infra, app, audit, client = make(model)
    infra._computer_guard_timeout_s = 0.3
    app.stall = ("guard", 3600.0)  # the card never gets through
    task = asyncio.create_task(run(infra, client))
    # The card never got through, yet its default-deny timer still fired.
    await until(lambda: any(a["decision"] == "timeout" for a in audit.named("computer_guard")),
                timeout=3)
    assert app.acts() == []
    assert infra._pending_tool_confirmations == {}
    loop = asyncio.get_running_loop()
    stopped_at = loop.time()
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)
    assert loop.time() - stopped_at < 2.5
    guard_audits = [a for a in audit.named("computer_guard")]
    assert guard_audits and guard_audits[0]["decision"] == "timeout"


def test_voice_methods_unregistered() -> None:
    import importlib.util

    main_source = (Path(__file__).resolve().parents[2] / "agent_host" / "main.py").read_text(
        encoding="utf-8")
    assert "computer.voice_frame" not in main_source and "computer.voice_end" not in main_source
    assert not hasattr(InfrastructureHandlers, "handle_computer_voice_frame")
    assert not hasattr(InfrastructureHandlers, "handle_computer_voice_end")
    assert importlib.util.find_spec("agent_host.computer_use.voice") is None
    assert '"speak"' not in (Path(__file__).resolve().parents[2] / "agent_host" / "core"
                             / "handlers" / "infrastructure.py").read_text(encoding="utf-8")


@pytest.mark.asyncio
async def test_busy_refusal_on_computer_start_also_emits_stopped() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    await infra.handle_computer_start(Req("start-2", {"task": "again"}), client)
    await until(lambda: not infra._computer_start_tasks)
    mine = [e["payload"] for e in app.sent if e["envelope_id"] == "start-2"]
    assert [m["kind"] for m in mine] == ["error", "state"]
    assert mine[1]["state"] == "stopped"
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_tool_confirm_checks_the_owner_before_the_scope() -> None:
    model = Model([call("run_shell", intent="ls", command="ls"), BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(app.ui("guard")))
    guard_id = app.ui("guard")[0]["guard_id"]
    other = Client("client-B")
    await infra.handle_tool_confirm(
        Req("c", {"request_id": guard_id, "approved": True, "scope": "bogus"}), other)
    message = json.dumps(other.errors())
    assert "same client" in message and "scope" not in message
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_late_reply_from_another_client_is_not_audited() -> None:
    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    other = Client("client-B")
    await infra.handle_computer_screen_state(Req("x", textedit_state("a" * 32)), other)
    assert audit.named("computer_late_reply") == []
    await infra.handle_computer_screen_state(Req("y", textedit_state("b" * 32)), client)
    assert len(audit.named("computer_late_reply")) == 1
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_open_app_name_is_hashed_in_the_audit() -> None:
    model = Model([call("open_app", intent="Open Notes", name="Secret Project Notes"),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    await run(infra, client)
    record = audit.named("computer_action")[0]
    assert "name" not in record["payload"] and record["text"]["name_sha256"]
    assert "Secret Project Notes" not in json.dumps(audit.events)


def test_live_ipc_imports_only_stdlib_and_computer_use() -> None:
    import ast
    import sys

    from agent_host.computer_use import live_ipc

    tree = ast.parse(Path(live_ipc.__file__).read_text(encoding="utf-8"))
    imported: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            imported.add(node.module)
    local = {name for name in imported if name.startswith("agent_host")}
    assert all(name.startswith("agent_host.computer_use.") for name in local), local
    roots = {name.split(".")[0] for name in imported - local}
    assert roots <= set(sys.stdlib_module_names), roots - set(sys.stdlib_module_names)


# --- Task 7 fix round 2 -------------------------------------------------------------------


def _secure_textedit(op_id: str, n: int, *, focused: bool = False) -> dict:
    state = textedit_state(op_id, value="")
    for element in state["elements"]:
        if element["id"] == 7:
            element["secure"] = True
            element["subrole"] = "AXSecureTextField"
            element["focused"] = focused
    return state


@pytest.mark.asyncio
async def test_overflow_abort_delivers_no_queued_act() -> None:
    model = Model([call("click", intent="Align", element_id=6), BLOCK])
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=5.0, reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    app.stall = ("outline", 0.6)  # the transport stalls; step + act queue behind it
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(audit.named("computer_action")))  # the act is queued now
    await asyncio.sleep(0.05)
    outbox = infra._computer_live._ui._outbox
    outbox._max_items = outbox._queue.qsize()  # the next message overflows
    await infra.handle_computer_steer(Req("s", {"kind": "say", "text": "hi"}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    assert "act" not in app.delivered  # the queued act never reaches the app
    assert "not keeping up" in outcome["output"]


@pytest.mark.asyncio
async def test_abort_still_emits_stopped() -> None:
    model = Model([call("click", intent="Align", element_id=6), BLOCK])
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=5.0, reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    app.stall = ("outline", 0.6)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: bool(audit.named("computer_action")))
    await asyncio.sleep(0.05)
    outbox = infra._computer_live._ui._outbox
    outbox._max_items = outbox._queue.qsize()
    await infra.handle_computer_steer(Req("s", {"kind": "say", "text": "hi"}), client)
    await asyncio.wait_for(task, timeout=5)
    await asyncio.sleep(0.8)  # the stalled transport drains
    assert app.ui("state") and app.ui("state")[-1]["state"] == "stopped"


@pytest.mark.asyncio
async def test_credential_record_has_no_hashes() -> None:
    import hashlib

    password = "hunter2"
    intent = f"Type {password} into the password"
    model = Model([call("type_text", intent=intent, element_id=7, text=password),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    app.on_perceive = _secure_textedit
    app.on_guard = lambda card: (True, "once")
    await run(infra, client)
    dumped = json.dumps(audit.events)
    assert hashlib.sha256(intent.encode()).hexdigest() not in dumped
    assert password not in dumped
    action = audit.named("computer_action")[0]
    assert set(action) <= {"action", "category", "credential", "text_chars", "step"}
    assert action["credential"] is True and action["text_chars"] == 7
    guard = audit.named("computer_guard")[0]
    assert "text" not in guard and guard["credential"] is True


@pytest.mark.asyncio
async def test_key_into_secure_field_audited_without_combo() -> None:
    model = Model([call("key", intent="press", combo="h"),
                   call("key", intent="press", combo="shift+u"),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    app.on_perceive = lambda op_id, n: _secure_textedit(op_id, n, focused=True)
    app.on_guard = lambda card: (True, "once")
    await run(infra, client)
    records = audit.named("computer_action")
    assert records and all(r["credential"] is True for r in records)
    assert [r["key_count"] for r in records] == [1, 2]
    dumped = json.dumps(records)
    assert "shift+u" not in dumped and '"combo"' not in dumped


@pytest.mark.asyncio
async def test_act_payload_carries_expiry_before_timeout() -> None:
    import time as _time

    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=15.0, reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    typed_app(app)
    before = int(_time.time() * 1000)
    await run(infra, client)
    after = int(_time.time() * 1000)
    act = next(e["payload"] for e in app.sent if e["action"] == "act")
    assert set(act) == {"op_id", "action", "expires_at_ms", "perceive_id"}
    assert before + 14_000 <= act["expires_at_ms"] <= after + 14_000  # timeout - 1 s


@pytest.mark.asyncio
async def test_timed_out_act_after_the_write_carries_its_expiry() -> None:
    import time as _time

    model = Model([call("click", intent="Align", element_id=6), BLOCK])
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=3.2, reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    app.stall_after = ("act", 4.0)  # written, then the transport stalls past the timeout
    app.on_act = lambda action: None
    task = asyncio.create_task(run(infra, client))
    await until(lambda: "act" in app.delivered)
    sent_at = int(_time.time() * 1000)
    act = next(e["payload"] for e in app.sent if e["action"] == "act")
    # In the future when sent, and no later than the backend waits: an act the app reads
    # after the backend gave up is refused.
    assert sent_at < act["expires_at_ms"] <= sent_at + 3_200
    await until(lambda: model.calls >= 2, timeout=8)
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=5)


@pytest.mark.asyncio
async def test_start_during_inflight_act_says_finishing() -> None:
    model = Model([call("click", intent="Align", element_id=6), BLOCK])
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=3.0, reasoner_timeout_s=5.0, ask_timeout_s=2.0))
    app.on_act = lambda action: None  # the act is in flight (the app hasn't answered)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: "act" in app.delivered)
    await infra.handle_computer_stop(Req("stop", {}), client)
    await infra.handle_computer_start(Req("start-2", {"task": "again"}), client)
    await until(lambda: not infra._computer_start_tasks)
    errors = [e["payload"]["text"] for e in app.sent
              if e["envelope_id"] == "start-2" and e["payload"].get("kind") == "error"]
    assert errors == ["The previous action is still finishing — try again in a moment"]
    await asyncio.wait_for(task, timeout=5)



# --- Ruling 86: perceive ids --------------------------------------------------------------


@pytest.mark.asyncio
async def test_act_payload_carries_precheck_perceive_id() -> None:
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model)
    typed_app(app)
    await run(infra, client)
    act = next(e["payload"] for e in app.sent if e["action"] == "act")
    # perceive 1 planned; 2 prechecked; 3 rechecked after durable async audit.
    assert act["perceive_id"] == 3


@pytest.mark.asyncio
async def test_screen_state_without_perceive_id_is_rejected() -> None:
    from agent_host.computer_use.ports import PerceptionError, screen_state_from_payload

    payload = textedit_state("o" * 32)
    del payload["perceive_id"]
    with pytest.raises(ValueError) as info:
        screen_state_from_payload(payload)
    assert not isinstance(info.value, PerceptionError)
    for bad in (-1, "3", 2.5, True):
        with pytest.raises(ValueError):
            screen_state_from_payload({**payload, "perceive_id": bad})
    assert screen_state_from_payload({**payload, "perceive_id": 7}).perceive_id == 7

    model = Model([BLOCK])
    infra, app, audit, client = make(model)
    app.number_perceives = False
    app.on_perceive = lambda op_id, n: {k: v for k, v in textedit_state(op_id).items()
                                        if k != "perceive_id"}
    outcome = await run(infra, client)
    assert outcome["ok"] is False and "read the screen" in outcome["output"]
    assert model.calls == 0


# --- Task 7 fix round 3 -------------------------------------------------------------------


def _secure_code_field(op_id: str, n: int, *, focused: bool = False) -> dict:
    state = textedit_state(op_id, value="")
    for element in state["elements"]:
        if element["id"] == 7:
            element.update(secure=True, subrole="AXSecureTextField", focused=focused,
                           label="Code", role="AXTextField", frame=[400.0, 300.0, 200.0, 24.0])
    return state


_BARE_KEYS = {"action", "category", "credential", "text_chars", "key_count", "step", "undo",
              "of"}


@pytest.mark.asyncio
@pytest.mark.parametrize("include_prompt", [False, True])
async def test_click_retry_on_secure_field_record_is_bare(include_prompt: bool) -> None:
    model = Model([call("click", intent="Click the code field hunter2", element_id=7), BLOCK])
    infra, app, audit, client = make(model, config=SimpleNamespace(
        model_name="gemini-test", audit_include_prompt=include_prompt))
    app.on_perceive = _secure_code_field  # nothing changes: the click is retried
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls >= 2, timeout=8)
    await infra.handle_computer_stop(Req("stop", {}), client)
    await asyncio.wait_for(task, timeout=9)
    records = audit.named("computer_action")
    assert len(records) == 1  # uncertain effects are not blindly repeated
    for record in records:
        assert set(record) <= _BARE_KEYS, record
        assert record["credential"] is True and record["category"] == "secure_target"
    assert "hunter2" not in json.dumps(audit.events)


@pytest.mark.asyncio
@pytest.mark.parametrize("combo", ["return", "cmd+delete"])
@pytest.mark.parametrize("include_prompt", [False, True])
async def test_guard_record_for_key_into_secure_focus_is_bare(
    combo: str, include_prompt: bool
) -> None:
    model = Model([call("key", intent=f"press {combo}", combo=combo),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model, config=SimpleNamespace(
        model_name="gemini-test", audit_include_prompt=include_prompt))
    app.on_perceive = lambda op_id, n: _secure_code_field(op_id, n, focused=True)
    app.on_guard = lambda card: (True, "once")
    await run(infra, client)
    guards = audit.named("computer_guard")
    assert guards
    for record in guards:
        assert "text" not in record and record["credential"] is True
    assert "Code" not in json.dumps(guards)


# --- Ruling 100: owner authentication for high-risk cards ----------------------------------


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "category, owner_auth",
    [("shell", True), ("credential", True), ("purchase", True), ("delete", True),
     ("permission", True), ("settings", True), ("unknown", True), ("send_submit", False)],
)
async def test_guard_payload_owner_auth_for_high_risk_categories(
    category: str, owner_auth: bool
) -> None:
    from agent_host.computer_use.guard import OWNER_AUTH_CATEGORIES, GuardCategory, GuardVerdict
    from agent_host.computer_use.live_ipc import IPCGuardPrompt, Outbox

    assert {c.value for c in OWNER_AUTH_CATEGORIES} == {
        "shell", "credential", "purchase", "delete", "permission", "settings", "unknown"}
    cards: list[dict] = []

    async def send(action: str, payload: dict) -> bool:
        if payload.get("kind") == "guard":
            cards.append(payload)
        return True

    prompt = IPCGuardPrompt(Outbox(send), register=lambda gid, fut: True,
                            unregister=lambda gid: None, scope_of=lambda gid: "once",
                            timeout_s=0.05)
    verdict = GuardVerdict(category=GuardCategory(category), what="Do it", why="because",
                           target_key=f"{category}|x|AXButton|it",
                           allow_for_task_permitted=False)
    assert await prompt.ask(verdict, None) == "timeout"  # unanswered: default deny
    assert len(cards) == 1 and cards[0]["owner_auth"] is owner_auth


# --- Ruling 109: the exact command on a run_shell card ---------------------------------------


@pytest.mark.asyncio
async def test_guard_payload_carries_exact_command_for_run_shell_only() -> None:
    from agent_host.computer_use.actions import validate_action
    from agent_host.computer_use.guard import Guard
    from agent_host.computer_use.live_ipc import IPCGuardPrompt, Outbox
    from agent_host.computer_use.ports import screen_state_from_payload

    cards: list[dict] = []

    async def send(action: str, payload: dict) -> bool:
        if payload.get("kind") == "guard":
            cards.append(payload)
        return True

    prompt = IPCGuardPrompt(Outbox(send), register=lambda gid, fut: True,
                            unregister=lambda gid: None, scope_of=lambda gid: "once",
                            timeout_s=0.05)
    state = screen_state_from_payload({**textedit_state("p1"), "perceive_id": 1})
    command = "printf 'a\\nb'  |  wc -l"  # escapes and double spaces: never the display text
    shell = validate_action("run_shell", {"intent": "Count", "command": command}, state)
    verdict = Guard().check(shell, state)
    assert verdict is not None
    await prompt.ask(verdict, None, action=shell)
    assert cards[-1]["command"] == command == shell.args["command"]
    assert cards[-1]["what"] != command  # the display text differs; the app latches `command`
    # A SHELL-category card that is not run_shell (typing into a terminal) has no command.
    term = screen_state_from_payload({
        **textedit_state("p2"), "perceive_id": 2, "app_name": "Terminal",
        "bundle_id": "com.apple.Terminal"})
    typed = validate_action("type_text", {"intent": "x", "element_id": 7, "text": "ls\n"}, term)
    typed_verdict = Guard().check(typed, term)
    assert typed_verdict is not None and typed_verdict.category.value == "shell"
    await prompt.ask(typed_verdict, None, action=typed)
    assert "command" not in cards[-1]
    click = validate_action("click", {"intent": "x", "element_id": 8}, state)
    send_verdict = Guard().check(
        validate_action("click", {"intent": "Send it", "element_id": 8}, state), state)
    if send_verdict is not None:
        await prompt.ask(send_verdict, None, action=click)
        assert "command" not in cards[-1]


# --- Ruling 111: a run_shell act gets its own (longer) wait and expiry ------------------------


@pytest.mark.asyncio
async def test_run_shell_uses_shell_act_timeout_and_expiry() -> None:
    import contextlib
    import time as _time

    from agent_host.computer_use.live_ipc import IPCActuator, Outbox, PendingOps

    policy = SessionPolicy()
    assert policy.shell_act_timeout_s == 60.0
    assert policy.act_wait_for("run_shell") == 60.0
    assert policy.act_wait_for("click") == policy.act_wait_s == 15.0
    assert SessionPolicy(shell_act_timeout_s=float("nan")).act_wait_for("run_shell") == 60.0

    sent: list[dict] = []

    async def send(action: str, payload: dict) -> bool:
        sent.append(payload)
        return True

    actuator = IPCActuator(Outbox(send), PendingOps(), act_timeout_s=policy.act_timeout_s,
                           shell_act_timeout_s=policy.shell_act_timeout_s)
    for payload, wait in (({"type": "run_shell", "command": "sleep 30"}, 60.0),
                          ({"type": "click", "x": 1.0, "y": 2.0}, 15.0)):
        before = int(_time.time() * 1000)
        task = asyncio.create_task(actuator.act(payload, perceive_id=1))
        await until(lambda p=payload: bool(sent) and sent[-1]["action"] == p)
        after = int(_time.time() * 1000)
        expires = sent[-1]["expires_at_ms"]
        assert before + (wait - 1) * 1000 <= expires <= after + (wait - 1) * 1000
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task

    # The session waits as long as the app may still run the command (60 s, not 15 s).
    model = Model([call("run_shell", intent="Wait", command="sleep 20"), BLOCK])
    infra, app, audit, client = make(model, policy=SessionPolicy(settle_ms=0,
        perceive_timeout_s=1.0, act_timeout_s=1.0, reasoner_timeout_s=5.0, ask_timeout_s=2.0,
        shell_act_timeout_s=60.0))
    app.on_guard = lambda card: (True, "once")
    app.on_act = lambda action: None  # the command is still running
    session = asyncio.create_task(run(infra, client))
    await until(lambda: bool(app.acts()))
    act_msg = app.acts()[0]
    assert act_msg["expires_at_ms"] - int(_time.time() * 1000) > 50_000
    await asyncio.sleep(3.5)  # past the 3 s floor of an ordinary act
    assert model.calls == 1  # still waiting for the shell act; not timed out
    await infra.handle_computer_stop(Req("stop", {}), client)
    # The app halts locally, kills the command and answers the act it was running.
    await infra.handle_computer_act_result(Req("halted", {
        "op_id": act_msg["op_id"], "ok": False, "error": "halted — the owner stopped",
        "used": "events", "precheck": {"found": True}, "after": None}), client)
    await asyncio.wait_for(session, timeout=5)


@pytest.mark.asyncio
async def test_guard_payload_carries_action_name() -> None:
    # Ruling 109 addendum: every card names the planned action, so the app can tell a
    # run_shell card from other SHELL cards without parsing `what`.
    model = Model([call("run_shell", intent="List", command="ls ~/Desktop"),
                   call("click", intent="Send", element_id=6),
                   call("done", intent="Finish", summary="x", evidence="y")])
    infra, app, audit, client = make(model)
    app.on_perceive = lambda op_id, n: mail_state(op_id)
    app.on_guard = lambda card: (False, None)
    await run(infra, client)
    cards = app.ui("guard")
    assert [c["action"] for c in cards] == ["run_shell", "click"]
    assert cards[0]["command"] == "ls ~/Desktop" and "command" not in cards[1]
