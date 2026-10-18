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
    def cancel_requests_for_client(self, address: str) -> int:
        return 0


def textedit_state(op_id: str, *, value: str = TEXT_VALUE, **changes: Any) -> dict[str, Any]:
    payload = copy.deepcopy(TEXTEDIT)
    payload["op_id"] = op_id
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
        self.connected = True

    def is_request_in_flight(self, request_id: str) -> bool:
        return True

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        data = json.loads(payload.decode("utf-8"))
        system = data.get("system") or {}
        entry = {
            "envelope_id": request_id,
            "action": system.get("action"),
            "payload": system.get("payload") or {},
        }
        self.sent.append(entry)
        self.timeline.events.append(("send", entry["action"]))
        if not self.connected:
            return False
        action, body = entry["action"], entry["payload"]
        loop = asyncio.get_running_loop()
        if action == "perceive":
            self.perceives += 1
            reply = self.on_perceive(body["op_id"], self.perceives)
            if reply is not None:
                loop.create_task(self._reply("handle_computer_screen_state", reply))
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

    async def _reply(self, handler: str, params: dict) -> None:
        await asyncio.sleep(0)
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


def call(name: str, **args: Any) -> SimpleNamespace:
    """A Gemini-shaped reply carrying exactly one function call."""
    part = SimpleNamespace(text=None, thought=False,
                           function_call=SimpleNamespace(name=name, args=args))
    return SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=[part]))])


BLOCK = "block"


class Model:
    """The selected model: scripted replies, a capability answer, a model catalog."""

    def __init__(self, replies: list[Any], supported: tuple[bool, str] = (True, "")) -> None:
        self.replies = list(replies)
        self.supported = supported
        self.models: list[str] = []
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

    async def agent_step_generate(self, contents, *, tools, system_instruction, model):
        self.calls += 1
        self.models.append(model)
        if not self.replies or self.replies[0] == BLOCK:
            await asyncio.sleep(3600)
        return self.replies.pop(0)


POLICY = SessionPolicy(perceive_timeout_s=1.0, act_timeout_s=1.0, reasoner_timeout_s=5.0,
                       ask_timeout_s=2.0)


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
              model: str | None = "gemini-3.8-flash") -> dict:
    return await asyncio.wait_for(
        infra.run_computer_session(task=task, client=client, envelope_request_id="req-1",
                                   model=model),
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
    call("done", intent="Finish", summary="Added the reminder", evidence="#7 ends with it"),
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
        call("done", intent="Finish", summary="Sent", evidence="Sent folder"),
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
    model = Model(list(TYPE_THEN_DONE))
    infra, app, audit, client = make(model, policy=SessionPolicy(perceive_timeout_s=0.05,
                                                                act_timeout_s=1.0))
    late: list[str] = []

    def perceive(op_id: str, n: int) -> dict | None:
        if n == 1:
            late.append(op_id)  # never answered in time
            return None
        return textedit_state(op_id)

    app.on_perceive = perceive
    task = asyncio.create_task(run(infra, client))
    await until(lambda: app.perceives >= 2)
    await infra.handle_computer_screen_state(Req("late", textedit_state(late[0])), client)
    await asyncio.wait_for(task, timeout=5)
    dropped = audit.named("computer_late_reply")
    assert dropped and dropped[0]["op_id"] == late[0] and dropped[0]["kind"] == "perceive"


@pytest.mark.asyncio
async def test_outcome_unknown_act_result_is_never_retried() -> None:
    model = Model([
        call("click", intent="Bold", element_id=8),
        call("done", intent="Finish", summary="ok", evidence="screen"),
    ])
    infra, app, audit, client = make(model)

    def perceive(op_id: str, n: int) -> dict:
        state = textedit_state(op_id)
        for element in state["elements"]:
            if element["id"] == 8:
                element["enabled"] = True
        return state

    app.on_perceive = perceive
    app.on_act = lambda action: {"ok": False, "error": "outcome_unknown: AX timed out",
                                 "used": "ax", "precheck": {"found": True}, "after": None}
    outcome = await run(infra, client)
    assert outcome["ok"] is True
    assert len(app.acts()) == 1  # an unknown outcome is never retried (Ruling 50)


@pytest.mark.asyncio
async def test_steer_routes_to_the_session_and_answers_only_the_open_question() -> None:
    model = Model([
        call("ask_user", intent="Ask", question="Which colour?"),
        call("done", intent="Finish", summary="ok", evidence="screen"),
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
    model = Model([BLOCK, call("done", intent="Finish", summary="ok", evidence="screen")])
    infra, app, audit, client = make(model)
    task = asyncio.create_task(run(infra, client))
    await until(lambda: model.calls == 1)
    model.replies.pop(0)  # let the re-plan answer
    await infra.handle_computer_voice_end(Req("v", {"transcript": "use the blue one"}), client)
    outcome = await asyncio.wait_for(task, timeout=5)
    assert outcome["ok"] is True
    assert app.ui("heard")[0]["text"] == "use the blue one"
    # Continuous (always-on) mic frames are not accepted: push-to-talk only.
    await infra.handle_computer_voice_frame(Req("f", {"pcm_b64": "AAAA", "continuous": True}),
                                            client)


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
    assert audit.named("computer_late_reply")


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
        state["elements"][0]["label"] = long_label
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
