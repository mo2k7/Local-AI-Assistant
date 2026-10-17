# agent_host/computer_use/voice/control.py
"""Backend implementation of the ``VoiceControlClient`` port.

Owns the mic-side buffering and the STT/TTS engines. The Swift app streams raw
PCM frames (push-to-talk in v1; continuous + VAD in v3); this class turns a
completed utterance into a ``VoiceSignal`` the session polls for, and renders
the agent's speech through TTS to a frontend playback callback.

Blocking model work (STT transcription, TTS synthesis) is offloaded with
``asyncio.to_thread`` so a poll or a speak never freezes the event loop — the
same discipline the reasoning call follows, and the reason a hard_stop can
always get through.
"""

from __future__ import annotations

import asyncio
import logging
from typing import Awaitable, Callable

from agent_host.computer_use.types import VoiceSignal
from agent_host.computer_use.voice.stt import NullSTT, SpeechToText
from agent_host.computer_use.voice.tts import NullTTS, SpeechAudio, TextToSpeech
from agent_host.computer_use.voice.vad import (
    SILERO_WINDOW_SAMPLES,
    NullVAD,
    VoiceActivityDetector,
)

logger = logging.getLogger(__name__)

# ~600ms of trailing silence (in 512-sample/32ms windows) ends an utterance.
_SILENCE_WINDOWS_TO_END = 19
_BYTES_PER_WINDOW = SILERO_WINDOW_SAMPLES * 2  # int16

# A small fixed set of stop-words: routed through a keyword check so a stop
# always fires regardless of what the agent is doing. A false positive just
# pauses (cheap); a missed real "stop" is the expensive failure, so the set is
# deliberately generous.
DEFAULT_STOP_WORDS = ("stop", "wait", "hold on", "halt", "cancel", "abort", "nevermind", "never mind")


class BackendVoiceControlClient:
    def __init__(
        self,
        stt: SpeechToText | None = None,
        tts: TextToSpeech | None = None,
        speak_out: Callable[[SpeechAudio], Awaitable[None]] | None = None,
        vad: VoiceActivityDetector | None = None,
        *,
        sample_rate: int = 16000,
        stop_words: tuple[str, ...] = DEFAULT_STOP_WORDS,
    ):
        self._stt = stt if stt is not None else NullSTT()
        self._tts = tts if tts is not None else NullTTS()
        self._vad = vad if vad is not None else NullVAD()
        self._speak_out = speak_out
        self._sample_rate = sample_rate
        self._stop_words = tuple(w.lower() for w in stop_words)
        self._signals: asyncio.Queue[VoiceSignal] = asyncio.Queue()
        self._buffer = bytearray()
        # Half-duplex flag (v3): while the agent is speaking we ignore ordinary
        # interjections but still honor stop-words, sidestepping echo
        # cancellation for now.
        self._speaking = False
        # Continuous VAD state (v3): a window carry-buffer plus onset/offset
        # tracking so speech onset starts an utterance and trailing silence ends
        # it, with no push-to-talk key.
        self._window_carry = bytearray()
        self._in_speech = False
        self._silence_windows = 0

    # ── mic side (driven by IPC frame handlers) ──────────────────────────
    def push_frame(self, pcm16: bytes) -> None:
        """Append a raw PCM16 frame to the current utterance buffer."""
        if pcm16:
            self._buffer.extend(pcm16)

    def reset_buffer(self) -> None:
        self._buffer.clear()

    async def end_utterance(self) -> None:
        """End-of-turn (push-to-talk release / VAD offset): transcribe the
        buffered audio and enqueue the resulting signal."""
        pcm = bytes(self._buffer)
        self._buffer.clear()
        if not pcm or not self._stt.available:
            return
        text = await asyncio.to_thread(self._stt.transcribe, pcm, self._sample_rate)
        if text.strip():
            await self.submit_transcript(text)

    async def submit_transcript(self, text: str) -> None:
        """Classify a finished transcript into a signal and enqueue it. Public
        so a frontend that does its own STT (WhisperKit) can feed transcripts
        directly."""
        await self._signals.put(self._classify(text))

    @property
    def continuous_available(self) -> bool:
        return self._vad.available

    async def feed_continuous(self, pcm16: bytes) -> None:
        """v3 barge-in: run streaming frames through VAD. Speech onset starts an
        utterance; ~600ms of trailing silence ends it and triggers STT. While
        the agent is speaking we skip VAD entirely (half-duplex) so its own
        voice can't self-trigger — the stop-word reflex still runs via
        ``note_partial_transcript``."""
        if not self._vad.available:
            return
        if self._speaking:
            return
        self._window_carry.extend(pcm16)
        while len(self._window_carry) >= _BYTES_PER_WINDOW:
            window = bytes(self._window_carry[:_BYTES_PER_WINDOW])
            del self._window_carry[:_BYTES_PER_WINDOW]
            speech = self._vad.is_speech(window)
            if speech:
                self._in_speech = True
                self._silence_windows = 0
                self._buffer.extend(window)
            elif self._in_speech:
                self._silence_windows += 1
                self._buffer.extend(window)  # keep trailing context
                if self._silence_windows >= _SILENCE_WINDOWS_TO_END:
                    self._in_speech = False
                    self._silence_windows = 0
                    self._vad.reset()
                    await self.end_utterance()

    def note_partial_transcript(self, text: str) -> None:
        """Fast stop-word path on a live partial transcript (v3): fires a
        hard_stop immediately, even while TTS is playing."""
        if self._contains_stop_word(text):
            # put_nowait: this must not await; it's the reflex path.
            self._signals.put_nowait(VoiceSignal(kind="hard_stop", transcript=text.strip()))

    def _classify(self, text: str) -> VoiceSignal:
        if self._contains_stop_word(text):
            return VoiceSignal(kind="hard_stop", transcript=text.strip())
        return VoiceSignal(kind="interject", transcript=text.strip())

    def _contains_stop_word(self, text: str) -> bool:
        low = (text or "").lower()
        return any(w in low for w in self._stop_words)

    # ── VoiceControlClient port ──────────────────────────────────────────
    async def poll_signal(self) -> VoiceSignal | None:
        while True:
            try:
                sig = self._signals.get_nowait()
            except asyncio.QueueEmpty:
                return None
            # Half-duplex: while speaking, drop plain interjections (likely the
            # agent's own voice echoing back) but always let stop-words through.
            if self._speaking and sig.kind == "interject":
                continue
            return sig

    async def wait_for_reply(self, timeout: float) -> VoiceSignal | None:
        try:
            return await asyncio.wait_for(self._signals.get(), timeout)
        except asyncio.TimeoutError:
            return None

    async def speak(self, text: str) -> None:
        if not text or not self._tts.available or self._speak_out is None:
            return
        self._speaking = True
        try:
            audio = await asyncio.to_thread(self._tts.synthesize, text)
            if audio is not None:
                await self._speak_out(audio)
        except Exception as exc:
            logger.warning("voice speak failed: %s", exc)
        finally:
            self._speaking = False
