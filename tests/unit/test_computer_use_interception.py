# tests/unit/test_computer_use_interception.py
"""The §7 interception machinery: ``run_computer_session`` drives the real
perceive→reason→act loop and returns the REAL terminal outcome, and the
envelope fix keeps capture/execute round-trips deliverable — lifecycle events
must ride an IPC-bridge-known request id (the per-op uuid lives in the
payload; using it as the envelope id is silently dropped by the bridge)."""

import asyncio
import hashlib
import json

from agent_host.computer_use.backend_os_client import BackendOSActionClient, PendingRegistry
from agent_host.computer_use.ports import CUTurn, ScriptedGeminiCU
from agent_host.core.handlers.infrastructure import InfrastructureHandlers


class FakeClient:
    address = ("127.0.0.1", 9)

    def __init__(self):
        self.sent: list[bytes] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(data)


class FakeAudit:
    def __init__(self):
        self.events: list[tuple[str, dict]] = []

    def log_event(self, name: str, payload: dict) -> None:
        self.events.append((name, payload))


class LoopbackBridge:
    """Records lifecycle sends and answers capture/execute like the Swift agent."""

    def __init__(self):
        self.sent: list[dict] = []
        self.infra: InfrastructureHandlers | None = None
        self._shots = 0

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        data = json.loads(payload.decode("utf-8"))
        sysd = data.get("system") or {}
        entry = {
            "envelope_id": request_id,
            "require_in_flight": require_in_flight,
            "action": sysd.get("action"),
            "payload": sysd.get("payload") or {},
        }
        self.sent.append(entry)
        await asyncio.sleep(0)  # yield so tests can interleave (kill switch)
        op_rid = entry["payload"].get("request_id")
        if entry["action"] == "capture" and op_rid:
            self._shots += 1  # unique image per capture: no_progress never trips
            self.infra._computer_registry.resolve(op_rid, {
                "image_data": f"shot-{self._shots}",
                "width_pt": 1280,
                "height_pt": 800,
            })
        elif entry["action"] == "execute" and op_rid:
            self.infra._computer_registry.resolve(op_rid, {"ok": True})
        return True


def make_infra(turns):
    bridge = LoopbackBridge()
    audit = FakeAudit()
    infra = InfrastructureHandlers(
        runtime=None,
        orchestrator=None,
        tool_executor=None,
        gemini_client=None,
        audit_logger=audit,
        config=None,
        server=None,
        ipc_bridge=bridge,
        memory_manager=None,
        tools=[],
        base_system_instruction="",
        active_prompt_tasks={},
        cancelled_prompt_requests=set(),
        client_prompt_index={},
        pending_tool_confirmations={},
        pending_screen_captures={},
        pending_tool_proxies={},
        device_registry={},
        db_timeout_seconds=1.0,
        confirmation_timeout_seconds=1.0,
        tool_timeout_seconds=1.0,
        model_timeout_seconds=1.0,
        deep_think_model_timeout_multiplier=1.0,
        teacher_model_timeout_multiplier=1.0,
        continuation_model_timeout_multiplier=1.0,
        model_timeout_max_seconds=1.0,
        prompt_timeout_seconds=1.0,
        prompt_timeout_max_seconds=1.0,
        plan_mode_nlp_state={},
    )
    bridge.infra = infra
    infra._gemini_cu = ScriptedGeminiCU(turns)
    return infra, bridge, audit


def test_session_returns_real_outcome_and_streams_events():
    turns = [
        CUTurn(text="clicking the result", calls=[("click_at", {"x": 500, "y": 500})], done=False),
        CUTurn(text="The first sentence says hello.", calls=[], done=True),
    ]
    infra, bridge, audit = make_infra(turns)

    outcome = asyncio.run(infra.run_computer_session(
        task="read the page", client=FakeClient(), envelope_request_id="prompt-1"))

    assert outcome["ok"] is True
    assert "first sentence" in outcome["output"].lower()
    assert outcome["steps"] == 1

    actions = [e["action"] for e in bridge.sent]
    assert actions == ["capture", "execute", "step", "capture", "done"]


def test_envelope_uses_in_flight_request_id_not_op_uuid():
    """Regression: the per-op uuid as envelope id is silently dropped by the
    bridge (require_in_flight gates unknown ids) — first capture then times
    out and the session dies without ever reaching the Swift agent."""
    turns = [CUTurn(text="done", calls=[], done=True)]
    infra, bridge, _ = make_infra(turns)

    asyncio.run(infra.run_computer_session(
        task="t", client=FakeClient(), envelope_request_id="prompt-77"))

    assert bridge.sent, "no lifecycle events sent"
    for entry in bridge.sent:
        assert entry["envelope_id"] == "prompt-77"
    # capture round-trips still carry their own correlation id in the payload
    captures = [e for e in bridge.sent if e["action"] == "capture"]
    assert captures and all(
        e["payload"]["request_id"] and e["payload"]["request_id"] != "prompt-77"
        for e in captures
    )


def test_audit_trail_start_action_end():
    turns = [
        CUTurn(text="", calls=[("type_text_at", {"x": 1, "y": 1, "text": "hi"})], done=False),
        CUTurn(text="typed it", calls=[], done=True),
    ]
    infra, bridge, audit = make_infra(turns)

    asyncio.run(infra.run_computer_session(
        task="type hi", client=FakeClient(), envelope_request_id="p1"))

    names = [n for n, _ in audit.events]
    assert names[0] == "computer_session"
    assert audit.events[0][1]["phase"] == "start"
    assert "computer_action" in names
    assert names[-1] == "computer_session"
    # audit_include_prompt is off by default: hash + length, never the text
    assert audit.events[-1][1] == {
        "phase": "end", "ok": True, "steps": 1,
        "output_sha256": hashlib.sha256(b"typed it").hexdigest(),
        "output_chars": len("typed it"),
    }
    # the action is audited verbatim, before-execution semantics are covered
    # by ordering: computer_action precedes the terminal event
    action_payload = dict(audit.events[names.index("computer_action")][1])
    assert action_payload["action"]["type"] == "type_text"


def test_busy_guard_rejects_concurrent_session():
    infra, _, _ = make_infra([CUTurn(text="x", calls=[], done=True)])
    infra._computer_session_active = True
    outcome = asyncio.run(infra.run_computer_session(
        task="t", client=FakeClient(), envelope_request_id="p"))
    assert outcome["ok"] is False
    assert "already running" in outcome["output"]


def test_sessions_run_sequentially_after_completion():
    turns = [CUTurn(text="done one", calls=[], done=True)]
    infra, bridge, _ = make_infra(turns)

    async def go():
        first = await infra.run_computer_session(
            task="a", client=FakeClient(), envelope_request_id="p1")
        second = await infra.run_computer_session(
            task="b", client=FakeClient(), envelope_request_id="p2")
        return first, second

    first, second = asyncio.run(go())
    assert first["ok"] and second["ok"]


def test_kill_switch_reports_killed():
    # one repeating action turn — the session would run to max_steps without stop()
    infra, bridge, _ = make_infra([
        CUTurn(text="", calls=[("click_at", {"x": 1, "y": 1})], done=False),
    ])

    async def go():
        sess = asyncio.create_task(infra.run_computer_session(
            task="loop", client=FakeClient(), envelope_request_id="pk"))
        for _ in range(500):
            await asyncio.sleep(0)
            if any(e["action"] == "step" for e in bridge.sent):
                break
        infra._computer_runner.stop()
        return await sess

    outcome = asyncio.run(go())
    assert outcome["ok"] is False
    assert outcome["output"] == "killed"


def test_unconfigured_reasoning_client_fails_closed():
    infra, _, _ = make_infra([])
    infra._gemini_cu = None
    outcome = asyncio.run(infra.run_computer_session(
        task="t", client=FakeClient(), envelope_request_id="p"))
    assert outcome["ok"] is False
    assert "not configured" in outcome["output"]


def test_computer_start_rpc_uses_relaxed_in_flight_gate():
    """The legacy RPC path has no in-flight prompt, so its lifecycle events
    must not be gated on one."""
    turns = [CUTurn(text="rpc done", calls=[], done=True)]
    infra, bridge, _ = make_infra(turns)

    class Req:
        id = "rpc-9"
        params = {"task": "via rpc"}

    async def go():
        await infra.handle_computer_start(Req(), FakeClient())
        # the session runs in the background so the client's message loop
        # stays free for capture/execute responses, tool.confirm and stop
        tasks = list(infra._computer_start_tasks)
        assert tasks
        await asyncio.gather(*tasks)

    asyncio.run(go())

    assert bridge.sent
    for entry in bridge.sent:
        assert entry["envelope_id"] == "rpc-9"
        assert entry["require_in_flight"] is False


def test_voice_frame_and_end_handlers_route_to_active_client():
    """The voice IPC handlers push PCM into / trigger STT on whatever voice
    client the running session installed."""
    import base64

    infra, bridge, _ = make_infra([CUTurn("x", [], True)])

    class FakeVoice:
        def __init__(self):
            self.frames = []
            self.transcripts = []
            self.ended = False

        def push_frame(self, pcm):
            self.frames.append(pcm)

        def note_partial_transcript(self, t):
            pass

        async def submit_transcript(self, t):
            self.transcripts.append(t)

        async def end_utterance(self):
            self.ended = True

    fake = FakeVoice()
    infra._computer_voice = fake

    class FrameReq:
        id = "vf"
        params = {"pcm_b64": base64.b64encode(b"\x01\x02").decode()}

    class EndReqTranscript:
        id = "ve"
        params = {"transcript": "check AMD instead"}

    class EndReqSTT:
        id = "ve2"
        params = {}

    asyncio.run(infra.handle_computer_voice_frame(FrameReq(), FakeClient()))
    asyncio.run(infra.handle_computer_voice_end(EndReqTranscript(), FakeClient()))
    asyncio.run(infra.handle_computer_voice_end(EndReqSTT(), FakeClient()))

    assert fake.frames == [b"\x01\x02"]
    assert fake.transcripts == ["check AMD instead"]
    assert fake.ended is True


def test_voice_handlers_noop_when_no_active_session():
    # No active session → no _computer_voice; handlers must not raise.
    infra, _, _ = make_infra([CUTurn("x", [], True)])
    infra._computer_voice = None

    class Req:
        id = "v"
        params = {"pcm_b64": ""}

    asyncio.run(infra.handle_computer_voice_frame(Req(), FakeClient()))
    asyncio.run(infra.handle_computer_voice_end(Req(), FakeClient()))


def test_cancelled_op_future_surfaces_as_normal_error():
    """registry.cancel_all() (kill switch) must not leak CancelledError — a
    BaseException would blow through `except Exception` and kill the prompt."""
    reg = PendingRegistry()
    sends: list[str] = []

    async def send_never_answers(action, rid, payload):
        sends.append(action)

    client = BackendOSActionClient(send_never_answers, reg, timeout=5.0)

    async def go():
        cap = asyncio.create_task(client.capture())
        await asyncio.sleep(0)
        reg.cancel_all()
        try:
            await cap
        except RuntimeError as exc:
            return f"runtime:{exc}"
        except asyncio.CancelledError:
            return "cancelled-leaked"
        return "no-error"

    assert asyncio.run(go()).startswith("runtime:")
