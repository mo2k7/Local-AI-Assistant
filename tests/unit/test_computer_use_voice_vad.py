# tests/unit/test_computer_use_voice_vad.py
"""v3 continuous VAD mode: speech onset starts an utterance, trailing silence
ends it and triggers STT, and half-duplex mutes VAD while the agent speaks."""
import asyncio

from agent_host.computer_use.voice.control import (
    _BYTES_PER_WINDOW,
    _SILENCE_WINDOWS_TO_END,
    BackendVoiceControlClient,
)


class FakeVAD:
    """Reports speech for windows whose first byte is non-zero."""

    def __init__(self):
        self.available = True
        self.resets = 0

    def is_speech(self, window):
        return window[:1] != b"\x00"

    def reset(self):
        self.resets += 1


class FakeSTT:
    def __init__(self, text):
        self._text = text
        self.calls = 0

    @property
    def available(self):
        return True

    def transcribe(self, pcm, sr):
        self.calls += 1
        return self._text


def _speech_window():
    return b"\x10" + b"\x00" * (_BYTES_PER_WINDOW - 1)


def _silence_window():
    return b"\x00" * _BYTES_PER_WINDOW


def test_continuous_off_without_vad():
    vc = BackendVoiceControlClient()  # NullVAD
    assert vc.continuous_available is False
    async def go():
        await vc.feed_continuous(_speech_window())
        return await vc.poll_signal()
    assert asyncio.run(go()) is None


def test_onset_then_silence_triggers_transcription_and_interject():
    stt = FakeSTT("what's the weather")
    vad = FakeVAD()
    vc = BackendVoiceControlClient(stt=stt, vad=vad)

    async def go():
        # a few speech windows...
        for _ in range(3):
            await vc.feed_continuous(_speech_window())
        # ...then enough silence to close the utterance
        for _ in range(_SILENCE_WINDOWS_TO_END):
            await vc.feed_continuous(_silence_window())
        return await vc.poll_signal()

    sig = asyncio.run(go())
    assert stt.calls == 1
    assert sig is not None and sig.kind == "interject"
    assert sig.transcript == "what's the weather"
    assert vad.resets == 1


def test_silence_only_never_triggers():
    stt = FakeSTT("x")
    vc = BackendVoiceControlClient(stt=stt, vad=FakeVAD())
    async def go():
        for _ in range(_SILENCE_WINDOWS_TO_END + 5):
            await vc.feed_continuous(_silence_window())
        return await vc.poll_signal()
    assert asyncio.run(go()) is None
    assert stt.calls == 0


def test_half_duplex_mutes_vad_while_speaking():
    stt = FakeSTT("agent's own echo")
    vc = BackendVoiceControlClient(stt=stt, vad=FakeVAD())
    vc._speaking = True
    async def go():
        for _ in range(3):
            await vc.feed_continuous(_speech_window())
        for _ in range(_SILENCE_WINDOWS_TO_END):
            await vc.feed_continuous(_silence_window())
        return await vc.poll_signal()
    # nothing captured because VAD was skipped during speech
    assert asyncio.run(go()) is None
    assert stt.calls == 0


def test_stop_word_in_continuous_utterance_is_hard_stop():
    stt = FakeSTT("wait stop")
    vc = BackendVoiceControlClient(stt=stt, vad=FakeVAD())
    async def go():
        for _ in range(2):
            await vc.feed_continuous(_speech_window())
        for _ in range(_SILENCE_WINDOWS_TO_END):
            await vc.feed_continuous(_silence_window())
        return await vc.poll_signal()
    assert asyncio.run(go()).kind == "hard_stop"
