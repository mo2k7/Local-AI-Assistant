# agent_host/computer_use/voice/tts.py
"""Text-to-speech behind a tiny interface (voice v2).

Default engine is Kokoro-82M via MLX (Apache-2.0, on-device, no cloud round
trip). Imported lazily so a backend without it still boots; synthesis returns
PCM bytes that the frontend plays, keeping audio output on the Mac.
"""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass
from typing import Any, Protocol

logger = logging.getLogger(__name__)


@dataclass
class SpeechAudio:
    pcm16: bytes
    sample_rate: int


class TextToSpeech(Protocol):
    def synthesize(self, text: str) -> SpeechAudio | None: ...
    @property
    def available(self) -> bool: ...


class NullTTS:
    """No engine: the agent's words are delivered as text only (still shown in
    the UI via the `ask`/`done` events); nothing is spoken."""

    @property
    def available(self) -> bool:
        return False

    def synthesize(self, text: str) -> SpeechAudio | None:
        return None


class KokoroMLXTTS:
    """Kokoro-82M via mlx-audio. Lazily loads the model; degrades to unavailable
    when the package/weights are missing."""

    def __init__(self, voice: str = "af_heart", sample_rate: int = 24000):
        self._voice = voice
        self._sample_rate = sample_rate
        self._model: Any = None
        self._failed = False

    def _ensure(self) -> bool:
        if self._model is not None:
            return True
        if self._failed:
            return False
        try:
            from mlx_audio.tts.generate import load_model  # type: ignore
            self._model = load_model("prince-canuma/Kokoro-82M")
            logger.info("Kokoro-MLX TTS ready (voice=%s)", self._voice)
            return True
        except Exception as exc:
            logger.warning("TTS unavailable (Kokoro-MLX not usable): %s", exc)
            self._failed = True
            return False

    @property
    def available(self) -> bool:
        return self._ensure()

    def synthesize(self, text: str) -> SpeechAudio | None:
        text = (text or "").strip()
        if not text or not self._ensure():
            return None
        try:
            import numpy as np  # type: ignore
            results = self._model.generate(text=text, voice=self._voice)
            # mlx-audio yields segments with float32 audio; concatenate to int16.
            chunks = [seg.audio for seg in results]
            audio = np.concatenate(chunks) if chunks else np.zeros(0, dtype="float32")
            pcm16 = (np.clip(audio, -1.0, 1.0) * 32767).astype("int16").tobytes()
            return SpeechAudio(pcm16=pcm16, sample_rate=self._sample_rate)
        except Exception as exc:
            logger.warning("TTS synthesis failed: %s", exc)
            return None


def load_default_tts() -> TextToSpeech:
    """Pick a TTS engine from env, defaulting to Kokoro-MLX (which degrades to
    unavailable if missing). Set ``AI_AGENT_VOICE_TTS=off`` to force off."""
    choice = os.environ.get("AI_AGENT_VOICE_TTS", "kokoro").strip().lower()
    if choice in ("off", "none", "null", ""):
        return NullTTS()
    return KokoroMLXTTS()
