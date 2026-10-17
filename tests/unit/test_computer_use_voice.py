# tests/unit/test_computer_use_voice.py
"""Voice v1: the ternary ask_user outcome + the out-of-band signal channel the
session polls twice per iteration (§9). All headless — a scripted voice client
stands in for mic/STT/TTS."""
import asyncio

from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import CUTurn, MockOSActionClient, ScriptedGeminiCU
from agent_host.computer_use.types import Screenshot, SessionPolicy, VoiceSignal


def _collect(session, task):
    async def go():
        return [e async for e in session.run(task)]
    return asyncio.run(go())


def _screens(n=4):
    return [Screenshot(f"s{i}", 1000, 1000) for i in range(n)]


class ScriptedVoice:
    """Emits a fixed queue of signals from poll_signal(), records speech, and
    answers wait_for_reply() from a separate reply queue."""

    def __init__(self, signals=None, replies=None):
        self._signals = list(signals or [])
        self._replies = list(replies or [])
        self.spoken: list[str] = []

    async def poll_signal(self):
        return self._signals.pop(0) if self._signals else None

    async def speak(self, text):
        self.spoken.append(text)

    async def wait_for_reply(self, timeout):
        return self._replies.pop(0) if self._replies else None


def test_no_voice_client_behaves_as_before():
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 1, "y": 1})], False),
        CUTurn("done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "t")
    assert events[-1].kind == "done"


def test_hard_stop_before_reasoning_aborts_like_kill_switch():
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([CUTurn("x", [("click_at", {"x": 1, "y": 1})], False)])
    voice = ScriptedVoice(signals=[VoiceSignal(kind="hard_stop")])
    events = _collect(
        ComputerUseSession(gem, os_c, SessionPolicy(), voice=voice), "t")
    assert events[-1].kind == "error" and events[-1].error == "voice_stop"
    assert os_c.executed == []  # stopped before any action ran


def test_hard_stop_after_reasoning_still_preempts():
    # poll #1 returns nothing; poll #2 (post-reason) returns hard_stop → the
    # in-flight plan must not be dispatched.
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([CUTurn("about to click", [("click_at", {"x": 1, "y": 1})], False)])
    voice = ScriptedVoice(signals=[None, VoiceSignal(kind="hard_stop")])
    events = _collect(
        ComputerUseSession(gem, os_c, SessionPolicy(), voice=voice), "t")
    assert events[-1].error == "voice_stop"
    assert os_c.executed == []


def test_interjection_is_threaded_into_reasoning():
    captured = {}

    class RecordingGem:
        def __init__(self):
            self._i = 0

        async def next_actions(self, task, transcript, user_interjection=None):
            captured.setdefault("interjections", []).append(user_interjection)
            self._i += 1
            if self._i == 1:
                return CUTurn("navigating", [("navigate", {"url": "https://x"})], False)
            return CUTurn("done", [], True)

    os_c = MockOSActionClient(screens=_screens())
    voice = ScriptedVoice(signals=[VoiceSignal(kind="interject", transcript="check AMD instead")])
    _collect(ComputerUseSession(RecordingGem(), os_c, SessionPolicy(), voice=voice), "check NVDA")
    # the first reasoning call saw the interjection
    assert captured["interjections"][0] == "check AMD instead"


def test_interjection_after_reasoning_is_queued_not_dropped():
    seen = []

    class RecordingGem:
        def __init__(self):
            self._i = 0

        async def next_actions(self, task, transcript, user_interjection=None):
            seen.append(user_interjection)
            self._i += 1
            if self._i >= 2:
                return CUTurn("done", [], True)
            return CUTurn("act", [("click_at", {"x": 1, "y": 1})], False)

    os_c = MockOSActionClient(screens=_screens())
    # poll#1 (turn0) None; poll#2 (turn0) interject → must appear on turn1
    voice = ScriptedVoice(signals=[None, VoiceSignal(kind="interject", transcript="wait, use Chrome")])
    _collect(ComputerUseSession(RecordingGem(), os_c, SessionPolicy(), voice=voice), "t")
    assert seen[0] is None
    assert seen[1] == "wait, use Chrome"  # queued from the post-reason poll


def test_ask_user_speaks_pauses_and_resumes_with_reply():
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([
        CUTurn("", [], False, ask_user="Which stock — NVDA or AMD?"),
        CUTurn("NVDA is up today.", [], True),
    ])
    voice = ScriptedVoice(replies=[VoiceSignal(kind="interject", transcript="NVDA please")])
    events = _collect(
        ComputerUseSession(gem, os_c, SessionPolicy(), voice=voice), "check a stock")

    kinds = [e.kind for e in events]
    assert "ask" in kinds and "listening" in kinds
    ask_ev = next(e for e in events if e.kind == "ask")
    assert "NVDA or AMD" in ask_ev.text
    assert voice.spoken and voice.spoken[0] == "Which stock — NVDA or AMD?"
    assert events[-1].kind == "done"


def test_ask_user_reply_is_carried_back_to_model():
    captured = {}

    class RecordingGem:
        def __init__(self):
            self._i = 0

        async def next_actions(self, task, transcript, user_interjection=None):
            self._i += 1
            if self._i == 1:
                return CUTurn("", [], False, ask_user="Confirm?")
            # second call: the transcript should hold the ask_user reply
            captured["exchanges"] = list(transcript.exchanges)
            return CUTurn("proceeding", [], True)

    os_c = MockOSActionClient(screens=_screens())
    voice = ScriptedVoice(replies=[VoiceSignal(kind="interject", transcript="yes go ahead")])
    _collect(ComputerUseSession(RecordingGem(), os_c, SessionPolicy(), voice=voice), "t")
    ex = captured["exchanges"][-1]
    assert ex.calls == [("ask_user", {"question": "Confirm?"})]
    assert ex.reply_text == "yes go ahead"


def test_ask_user_hard_stop_reply_aborts():
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([CUTurn("", [], False, ask_user="Proceed?")])
    voice = ScriptedVoice(replies=[VoiceSignal(kind="hard_stop")])
    events = _collect(
        ComputerUseSession(gem, os_c, SessionPolicy(), voice=voice), "t")
    assert events[-1].kind == "error" and events[-1].error == "voice_stop"


def test_final_answer_is_spoken():
    os_c = MockOSActionClient(screens=_screens())
    gem = ScriptedGeminiCU([
        CUTurn("navigating", [("navigate", {"url": "https://x"})], False),
        CUTurn("The answer is 42.", [], True),
    ])
    voice = ScriptedVoice()
    _collect(ComputerUseSession(gem, os_c, SessionPolicy(), voice=voice), "t")
    assert voice.spoken == ["The answer is 42."]
