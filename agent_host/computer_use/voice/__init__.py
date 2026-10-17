# agent_host/computer_use/voice/__init__.py
"""Voice channel for computer-use (§9 of docs/computer-use-updated.md).

Backend-centric: the Swift app streams raw mic PCM over IPC; VAD/STT/TTS all run
here in Python. Everything ML-heavy (faster-whisper, Kokoro, Silero) is behind a
small interface and imported lazily — if a model isn't installed the pipeline
degrades to silence rather than breaking the backend, so the whole channel is
opt-in without a hard dependency.
"""

from agent_host.computer_use.voice.control import BackendVoiceControlClient
from agent_host.computer_use.voice.stt import (
    NullSTT,
    SpeechToText,
    load_default_stt,
)
from agent_host.computer_use.voice.tts import (
    NullTTS,
    TextToSpeech,
    load_default_tts,
)
from agent_host.computer_use.voice.vad import (
    NullVAD,
    VoiceActivityDetector,
    load_default_vad,
)

__all__ = [
    "BackendVoiceControlClient",
    "SpeechToText",
    "NullSTT",
    "load_default_stt",
    "TextToSpeech",
    "NullTTS",
    "load_default_tts",
    "VoiceActivityDetector",
    "NullVAD",
    "load_default_vad",
]
