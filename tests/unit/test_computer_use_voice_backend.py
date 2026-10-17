# tests/unit/test_computer_use_voice_backend.py
"""BackendVoiceControlClient: PCM buffering → STT → signal classification,
stop-word reflex, half-duplex muting, and TTS playback — all with fake engines
so no model download is needed."""
import asyncio

from agent_host.computer_use.voice.control import BackendVoiceControlClient
from agent_host.computer_use.voice.stt import NullSTT
from agent_host.computer_use.voice.tts import NullTTS, SpeechAudio


class FakeSTT:
    def __init__(self, text): self._text = text
    @property
    def available(self): return True
    def transcribe(self, pcm16, sample_rate): return self._text


class FakeTTS:
    def __init__(self): self.calls = []
    @property
    def available(self): return True
    def synthesize(self, text):
        self.calls.append(text)
        return SpeechAudio(pcm16=b"\x00\x01" * 8, sample_rate=24000)


def test_end_utterance_transcribes_to_interject():
    vc = BackendVoiceControlClient(stt=FakeSTT("check AMD instead"))
    async def go():
        vc.push_frame(b"\x00\x01" * 100)
        await vc.end_utterance()
        return await vc.poll_signal()
    sig = asyncio.run(go())
    assert sig.kind == "interject" and sig.transcript == "check AMD instead"


def test_stop_word_becomes_hard_stop():
    vc = BackendVoiceControlClient(stt=FakeSTT("wait stop please"))
    async def go():
        vc.push_frame(b"\x00\x01" * 100)
        await vc.end_utterance()
        return await vc.poll_signal()
    assert asyncio.run(go()).kind == "hard_stop"


def test_no_stt_available_yields_nothing():
    vc = BackendVoiceControlClient(stt=NullSTT())
    async def go():
        vc.push_frame(b"\x00\x01" * 100)
        await vc.end_utterance()
        return await vc.poll_signal()
    assert asyncio.run(go()) is None


def test_poll_signal_is_nonblocking_and_empty_by_default():
    vc = BackendVoiceControlClient()
    assert asyncio.run(vc.poll_signal()) is None


def test_wait_for_reply_times_out():
    vc = BackendVoiceControlClient()
    assert asyncio.run(vc.wait_for_reply(0.01)) is None


def test_wait_for_reply_returns_queued_signal():
    vc = BackendVoiceControlClient()
    async def go():
        await vc.submit_transcript("yes go ahead")
        return await vc.wait_for_reply(1.0)
    sig = asyncio.run(go())
    assert sig.kind == "interject" and sig.transcript == "yes go ahead"


def test_note_partial_transcript_fires_stopword_reflex():
    vc = BackendVoiceControlClient()
    async def go():
        vc.note_partial_transcript("no wait, stop!")
        return await vc.poll_signal()
    assert asyncio.run(go()).kind == "hard_stop"


def test_speak_synthesizes_and_plays_out():
    played = []
    async def speak_out(audio): played.append(audio)
    tts = FakeTTS()
    vc = BackendVoiceControlClient(tts=tts, speak_out=speak_out)
    asyncio.run(vc.speak("hello there"))
    assert tts.calls == ["hello there"]
    assert len(played) == 1 and played[0].sample_rate == 24000


def test_speak_noop_without_tts():
    played = []
    async def speak_out(audio): played.append(audio)
    vc = BackendVoiceControlClient(tts=NullTTS(), speak_out=speak_out)
    asyncio.run(vc.speak("hello"))
    assert played == []


def test_half_duplex_drops_interject_but_keeps_stopword_while_speaking():
    vc = BackendVoiceControlClient()
    vc._speaking = True  # simulate mid-TTS
    async def go():
        await vc.submit_transcript("some chatter")          # interject → dropped
        vc.note_partial_transcript("stop")                  # stop-word → kept
        return await vc.poll_signal()
    sig = asyncio.run(go())
    assert sig.kind == "hard_stop"
