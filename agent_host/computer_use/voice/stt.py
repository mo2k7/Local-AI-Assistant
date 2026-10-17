# agent_host/computer_use/voice/stt.py
"""Speech-to-text behind a tiny interface.

The concrete engine (faster-whisper — pip-installable, taps CPU int8 on Mac; the
doc notes WhisperKit is faster on-device but lives in Swift) is imported lazily,
so a backend with no model installed still boots and simply reports no STT.
"""

from __future__ import annotations

import logging
import os
from typing import Any, Protocol

logger = logging.getLogger(__name__)


class SpeechToText(Protocol):
    def transcribe(self, pcm16: bytes, sample_rate: int) -> str: ...
    @property
    def available(self) -> bool: ...


class NullSTT:
    """No engine installed: transcribes to empty string. Voice interjections
    silently do nothing, but the rest of the loop is unaffected."""

    @property
    def available(self) -> bool:
        return False

    def transcribe(self, pcm16: bytes, sample_rate: int) -> str:
        return ""


class FasterWhisperSTT:
    """faster-whisper adapter. Lazily loads the model on first use so import of
    this module is cheap and never fails when the package is absent."""

    def __init__(self, model_size: str = "base.en", device: str = "cpu",
                 compute_type: str = "int8"):
        self._model_size = model_size
        self._device = device
        self._compute_type = compute_type
        self._model: Any = None
        self._failed = False

    def _ensure(self) -> bool:
        if self._model is not None:
            return True
        if self._failed:
            return False
        try:
            from faster_whisper import WhisperModel  # type: ignore
            self._model = WhisperModel(
                self._model_size, device=self._device, compute_type=self._compute_type)
            logger.info("faster-whisper STT ready (%s/%s)", self._model_size, self._device)
            return True
        except Exception as exc:  # not installed / model download failed
            logger.warning("STT unavailable (faster-whisper not usable): %s", exc)
            self._failed = True
            return False

    @property
    def available(self) -> bool:
        return self._ensure()

    def transcribe(self, pcm16: bytes, sample_rate: int) -> str:
        if not self._ensure() or not pcm16:
            return ""
        try:
            import numpy as np  # type: ignore
            audio = np.frombuffer(pcm16, dtype=np.int16).astype("float32") / 32768.0
            segments, _info = self._model.transcribe(
                audio, language="en", vad_filter=False)
            return " ".join(seg.text for seg in segments).strip()
        except Exception as exc:
            logger.warning("STT transcription failed: %s", exc)
            return ""


def load_default_stt() -> SpeechToText:
    """Pick an STT engine from env, defaulting to faster-whisper (which itself
    degrades to unavailable if the package/model is missing). Set
    ``AI_AGENT_VOICE_STT=off`` to force it off."""
    choice = os.environ.get("AI_AGENT_VOICE_STT", "faster-whisper").strip().lower()
    if choice in ("off", "none", "null", ""):
        return NullSTT()
    model = os.environ.get("AI_AGENT_VOICE_STT_MODEL", "base.en")
    return FasterWhisperSTT(model_size=model)
