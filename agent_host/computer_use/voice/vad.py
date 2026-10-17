# agent_host/computer_use/voice/vad.py
"""Voice-activity detection (voice v3).

The reflex layer of §9: faster and dumber than the reasoning loop on purpose —
it decides *when* the user is talking so speech onset can fire an interrupt
without waiting on STT or Gemini. Silero VAD (small, on-device, very low CPU) is
the pick; imported lazily so the backend runs without it (continuous mode simply
stays off, push-to-talk still works).
"""

from __future__ import annotations

import logging
import os
from typing import Any, Protocol

logger = logging.getLogger(__name__)

# Silero operates on fixed 30ms/512-sample windows at 16 kHz.
SILERO_SAMPLE_RATE = 16000
SILERO_WINDOW_SAMPLES = 512


class VoiceActivityDetector(Protocol):
    def is_speech(self, pcm16_window: bytes) -> bool: ...
    @property
    def available(self) -> bool: ...
    def reset(self) -> None: ...


class NullVAD:
    """No engine: never reports speech. Continuous barge-in is disabled;
    push-to-talk (explicit end_utterance) is unaffected."""

    @property
    def available(self) -> bool:
        return False

    def is_speech(self, pcm16_window: bytes) -> bool:
        return False

    def reset(self) -> None:
        return None


class SileroVAD:
    """Silero VAD via torch.hub, lazily loaded. Degrades to unavailable when
    torch / the model aren't present."""

    def __init__(self, threshold: float = 0.5):
        self._threshold = threshold
        self._model: Any = None
        self._torch: Any = None
        self._failed = False

    def _ensure(self) -> bool:
        if self._model is not None:
            return True
        if self._failed:
            return False
        try:
            import torch  # type: ignore
            model, _utils = torch.hub.load(
                repo_or_dir="snakers4/silero-vad", model="silero_vad", trust_repo=True)
            self._model = model
            self._torch = torch
            logger.info("Silero VAD ready (threshold=%.2f)", self._threshold)
            return True
        except Exception as exc:
            logger.warning("VAD unavailable (Silero not usable): %s", exc)
            self._failed = True
            return False

    @property
    def available(self) -> bool:
        return self._ensure()

    def reset(self) -> None:
        if self._model is not None:
            try:
                self._model.reset_states()
            except Exception:
                pass

    def is_speech(self, pcm16_window: bytes) -> bool:
        if not self._ensure() or not pcm16_window:
            return False
        try:
            import numpy as np  # type: ignore
            audio = np.frombuffer(pcm16_window, dtype=np.int16).astype("float32") / 32768.0
            tensor = self._torch.from_numpy(audio)
            prob = float(self._model(tensor, SILERO_SAMPLE_RATE).item())
            return prob >= self._threshold
        except Exception as exc:
            logger.warning("VAD inference failed: %s", exc)
            return False


def load_default_vad() -> VoiceActivityDetector:
    """Pick a VAD from env, defaulting to Silero (degrades if missing). Set
    ``AI_AGENT_VOICE_VAD=off`` to force off (push-to-talk only)."""
    choice = os.environ.get("AI_AGENT_VOICE_VAD", "silero").strip().lower()
    if choice in ("off", "none", "null", ""):
        return NullVAD()
    return SileroVAD()
