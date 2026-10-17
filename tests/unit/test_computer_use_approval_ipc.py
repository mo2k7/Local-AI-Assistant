# tests/unit/test_computer_use_approval_ipc.py
"""Per-action approvals over the EXISTING tool-confirmation channel.

``run_computer_session`` wires an approver that registers a unique
``cu-approval-<uuid>`` key in ``_pending_tool_confirmations``, sends a
``computer``/``approval_request`` lifecycle event carrying the exact action,
and waits for the same client's ``tool.confirm``. The brakes (computer.stop /
⌘⌥Esc, disconnect) must resolve a pending approval as DENIED immediately and
clean up the entry — no timeout hang. Free text (task / output / approval
detail) reaches the audit log only as a hash + length unless
``audit_include_prompt`` is on.
"""

import asyncio
import base64
import json
import time
from types import SimpleNamespace

from agent_host.computer_use.ports import CUTurn, ScriptedGeminiCU
from agent_host.core.handlers.infrastructure import InfrastructureHandlers


class Req:
    def __init__(self, rid, params):
        self.id = rid
        self.params = params


class Client:
    def __init__(self, address="client-A"):
        self.address = address
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data.decode("utf-8")))


class Audit:
    def __init__(self):
        self.events: list[tuple[str, dict]] = []

    def log_event(self, name, payload):
        self.events.append((name, payload))

    def named(self, name):
        return [p for n, p in self.events if n == name]


class Runtime:
    def __init__(self):
        self.cancelled_for: list[str] = []

    def cancel_requests_for_client(self, address):
        self.cancelled_for.append(address)
        return 0


class Bridge:
    """Answers capture/execute like the Swift agent and (optionally) answers
    approval prompts through the real ``tool.confirm`` handler."""

    def __init__(self, answer=None, confirm_client=None):
        self.sent: list[dict] = []
        self.infra: InfrastructureHandlers | None = None
        self.answer = answer
        self.confirm_client = confirm_client
        self.approval_requests: list[dict] = []
        self._shots = 0

    def is_request_in_flight(self, request_id):
        return True

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        data = json.loads(payload.decode("utf-8"))
        sysd = data.get("system") or {}
        entry = {
            "envelope_id": request_id,
            "require_in_flight": require_in_flight,
            "type": data.get("type"),
            "action": sysd.get("action"),
            "payload": sysd.get("payload") or {},
        }
        self.sent.append(entry)
        await asyncio.sleep(0)
        p = entry["payload"]
        op_rid = p.get("request_id")
        if entry["action"] == "capture" and op_rid:
            self._shots += 1
            self.infra._computer_registry.resolve(op_rid, {
                "image_data": base64.b64encode(f"shot-{self._shots}".encode()).decode(),
                "width_pt": 1280, "height_pt": 800,
            })
        elif entry["action"] == "execute" and op_rid:
            self.infra._computer_registry.resolve(op_rid, {"ok": True})
        elif entry["action"] == "approval_request":
            self.approval_requests.append(p)
            if self.answer is not None:
                decision = self.answer(p)
                if decision is not None:
                    asyncio.get_running_loop().create_task(
                        self._confirm(self.confirm_client or client, p["approval_id"], decision))
        return True

    async def _confirm(self, client, approval_id, approved):
        await asyncio.sleep(0)
        await self.infra.handle_tool_confirm(
            Req("confirm-rpc", {"request_id": approval_id, "approved": approved}), client)

    def actions(self):
        return [e["action"] for e in self.sent if e["action"]]

    def executed(self):
        return [e["payload"]["action"] for e in self.sent if e["action"] == "execute"]


def make_infra(turns, *, answer=None, timeout=30.0, config=None, confirm_client=None):
    bridge = Bridge(answer=answer, confirm_client=confirm_client)
    audit = Audit()
    infra = InfrastructureHandlers(
        runtime=Runtime(), orchestrator=None, tool_executor=None, gemini_client=None,
        audit_logger=audit, config=config, server=None, ipc_bridge=bridge,
        memory_manager=None, tools=[], base_system_instruction="",
        active_prompt_tasks={}, cancelled_prompt_requests=set(), client_prompt_index={},
        pending_tool_confirmations={}, pending_screen_captures={}, pending_tool_proxies={},
        device_registry={}, db_timeout_seconds=1.0, confirmation_timeout_seconds=timeout,
        tool_timeout_seconds=1.0, model_timeout_seconds=1.0,
        deep_think_model_timeout_multiplier=1.0, teacher_model_timeout_multiplier=1.0,
        continuation_model_timeout_multiplier=1.0, model_timeout_max_seconds=1.0,
        prompt_timeout_seconds=1.0, prompt_timeout_max_seconds=1.0, plan_mode_nlp_state={},
    )
    bridge.infra = infra
    infra._gemini_cu = ScriptedGeminiCU(turns)
    return infra, bridge, audit


SHELL_TURNS = [
    CUTurn("", [("run_shell", {"command": "open -a Calculator"})], False),
    CUTurn("finished", [], True),
]


def test_approved_run_shell_executes_via_tool_confirm():
    infra, bridge, audit = make_infra(SHELL_TURNS, answer=lambda p: True)
    outcome = asyncio.run(infra.run_computer_session(
        task="open calc", client=Client(), envelope_request_id="prompt-1"))

    assert outcome["ok"] is True
    assert bridge.executed() == [{"type": "run_shell", "command": "open -a Calculator"}]
    req = bridge.approval_requests[0]
    assert req["summary"] == "open -a Calculator"          # the exact command
    assert req["kind"] == "run_shell"
    assert req["approval_id"].startswith("cu-approval-")
    assert req["approval_id"] != "prompt-1"
    # prompt shown before execution, dismissed after
    acts = bridge.actions()
    assert acts.index("approval_request") < acts.index("approval_resolved") < acts.index("execute")
    resolved = [e["payload"] for e in bridge.sent if e["action"] == "approval_resolved"]
    assert resolved == [{"approval_id": req["approval_id"], "decision": "approved"}]
    assert infra._pending_tool_confirmations == {}
    assert infra._computer_approval_ids == set()
    (approval,) = audit.named("computer_approval")
    assert approval["decision"] == "approved"
    assert "detail" not in approval and approval["detail_chars"] == len("open -a Calculator")


def test_denied_run_shell_is_not_executed():
    infra, bridge, audit = make_infra(SHELL_TURNS, answer=lambda p: False)
    asyncio.run(infra.run_computer_session(
        task="open calc", client=Client(), envelope_request_id="prompt-1"))
    assert bridge.executed() == []
    assert [a["decision"] for a in audit.named("computer_approval")] == ["denied"]
    assert infra._pending_tool_confirmations == {}


def test_unanswered_approval_times_out_closed():
    infra, bridge, audit = make_infra(SHELL_TURNS, answer=None, timeout=0.05)
    asyncio.run(infra.run_computer_session(
        task="open calc", client=Client(), envelope_request_id="prompt-1"))
    assert bridge.executed() == []
    assert [a["decision"] for a in audit.named("computer_approval")] == ["timeout"]
    assert infra._pending_tool_confirmations == {}


def test_other_client_cannot_approve():
    other = Client("client-B")
    infra, bridge, audit = make_infra(
        SHELL_TURNS, answer=lambda p: True, timeout=0.2, confirm_client=other)
    asyncio.run(infra.run_computer_session(
        task="open calc", client=Client("client-A"), envelope_request_id="prompt-1"))
    assert bridge.executed() == []
    assert any("same client" in json.dumps(m) for m in other.sent)
    assert [a["decision"] for a in audit.named("computer_approval")] == ["timeout"]


async def _wait_for_prompt(bridge, deadline_s=5.0):
    t0 = time.monotonic()
    while not bridge.approval_requests:
        assert time.monotonic() - t0 < deadline_s, "approval prompt never sent"
        await asyncio.sleep(0.005)


def _brake_test(brake):
    """Start a session whose run_shell approval is never answered (30s
    timeout), pull the brake, and require a prompt DENIED resolution."""
    loop_turns = [CUTurn("", [("run_shell", {"command": "say hi"})], False)]
    infra, bridge, audit = make_infra(loop_turns, answer=None, timeout=30.0)
    client = Client()

    async def go():
        sess = asyncio.create_task(infra.run_computer_session(
            task="loop", client=client, envelope_request_id="prompt-k"))
        await _wait_for_prompt(bridge)
        assert len(infra._pending_tool_confirmations) == 1
        t0 = time.monotonic()
        await brake(infra, client)
        outcome = await asyncio.wait_for(sess, timeout=5.0)
        return outcome, time.monotonic() - t0

    outcome, elapsed = asyncio.run(go())
    assert elapsed < 2.0, f"brake took {elapsed:.2f}s (should not wait for the 30s timeout)"
    assert outcome["ok"] is False and outcome["output"] == "killed"
    assert bridge.executed() == []
    assert [a["decision"] for a in audit.named("computer_approval")] == ["denied"]
    assert infra._pending_tool_confirmations == {}
    assert infra._computer_approval_ids == set()
    resolved = [e["payload"]["decision"] for e in bridge.sent if e["action"] == "approval_resolved"]
    assert resolved == ["denied"]
    return infra


def test_computer_stop_denies_pending_approval_immediately():
    async def brake(infra, client):
        await infra.handle_computer_stop(Req("stop-1", {}), client)

    _brake_test(brake)


def test_disconnect_denies_pending_approval_immediately():
    async def brake(infra, client):
        await infra.handle_client_disconnect(client)

    infra = _brake_test(brake)
    assert infra._runtime.cancelled_for == ["client-A"]


def test_computer_start_path_uses_same_approval_channel():
    infra, bridge, audit = make_infra(SHELL_TURNS, answer=lambda p: True)
    client = Client()

    async def go():
        await infra.handle_computer_start(Req("rpc-5", {"task": "open calc"}), client)
        await asyncio.wait_for(asyncio.gather(*list(infra._computer_start_tasks)), 5.0)

    asyncio.run(go())
    assert bridge.executed() == [{"type": "run_shell", "command": "open -a Calculator"}]
    prompts = [e for e in bridge.sent if e["action"] == "approval_request"]
    assert prompts and all(e["envelope_id"] == "rpc-5" for e in prompts)
    assert all(e["require_in_flight"] is False for e in bridge.sent)
    # no prompt-request status updates on the RPC path (nothing tracks that id)
    assert not [e for e in bridge.sent if e["type"] == "status"]


def test_computer_start_stop_while_waiting_does_not_hang():
    infra, bridge, audit = make_infra(
        [CUTurn("", [("run_shell", {"command": "say hi"})], False)], answer=None, timeout=30.0)
    client = Client()

    async def go():
        await infra.handle_computer_start(Req("rpc-6", {"task": "loop"}), client)
        await _wait_for_prompt(bridge)
        # the client's message loop is free: computer.stop is handled now
        await infra.handle_computer_stop(Req("stop-2", {}), client)
        await asyncio.wait_for(asyncio.gather(*list(infra._computer_start_tasks)), 2.0)

    asyncio.run(go())
    assert bridge.executed() == []
    assert infra._pending_tool_confirmations == {}


def test_prompt_path_reflects_awaiting_approval_status():
    infra, bridge, audit = make_infra(SHELL_TURNS, answer=lambda p: True)
    asyncio.run(infra.run_computer_session(
        task="open calc", client=Client(), envelope_request_id="prompt-9"))
    statuses = [e for e in bridge.sent if e["type"] == "status"]
    assert statuses and all(e["envelope_id"] == "prompt-9" for e in statuses)


# ── audit: free text only as hash + length unless audit_include_prompt ────

SECRET_TASK = "pay the rent of SECRET-TASK-41 from my checking account"
SECRET_OUTPUT = "Paid. Confirmation SECRET-OUTPUT-77."


def test_audit_hashes_task_and_output_by_default():
    import hashlib

    turns = [CUTurn("", [("click_at", {"x": 1, "y": 1})], False),
             CUTurn(SECRET_OUTPUT, [], True)]
    infra, bridge, audit = make_infra(turns)
    asyncio.run(infra.run_computer_session(
        task=SECRET_TASK, client=Client(), envelope_request_id="p"))

    start = audit.named("computer_session")[0]
    end = audit.named("computer_session")[-1]
    assert start == {
        "phase": "start",
        "task_sha256": hashlib.sha256(SECRET_TASK.encode()).hexdigest(),
        "task_chars": len(SECRET_TASK),
    }
    assert end["output_sha256"] == hashlib.sha256(SECRET_OUTPUT.encode()).hexdigest()
    assert "output" not in end and "task" not in start
    dumped = json.dumps(audit.events)
    assert "SECRET-TASK-41" not in dumped
    assert "SECRET-OUTPUT-77" not in dumped


def test_audit_hashes_approval_detail_by_default():
    turns = [CUTurn("", [("type_text_at", {"x": 1, "y": 1, "text": "my password is SECRET-PW-9"})],
                    False),
             CUTurn("ok", [], True)]
    infra, bridge, audit = make_infra(turns, answer=lambda p: False)
    asyncio.run(infra.run_computer_session(task="t", client=Client(), envelope_request_id="p"))
    (approval,) = audit.named("computer_approval")
    assert approval["decision"] == "denied"
    assert approval["kind"] == "high_stakes_text"
    assert "SECRET-PW-9" not in json.dumps(audit.events)  # denied → never logged as an action


def test_audit_includes_text_when_opted_in():
    turns = [CUTurn(SECRET_OUTPUT, [], True)]
    infra, bridge, audit = make_infra(turns, config=SimpleNamespace(audit_include_prompt=True))
    # a grounding nudge fires first; answer again after it
    infra._gemini_cu = ScriptedGeminiCU([CUTurn(SECRET_OUTPUT, [], True)] * 2)
    asyncio.run(infra.run_computer_session(
        task=SECRET_TASK, client=Client(), envelope_request_id="p"))
    start = audit.named("computer_session")[0]
    end = audit.named("computer_session")[-1]
    assert start["task"] == SECRET_TASK
    assert end["output"] == SECRET_OUTPUT
    assert "task_sha256" in start  # hash still recorded for correlation
