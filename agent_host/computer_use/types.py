# agent_host/computer_use/types.py
from dataclasses import dataclass


@dataclass
class Screenshot:
    image_b64: str
    width_pt: int
    height_pt: int
    ocr_text: str = ""


@dataclass
class ExecResult:
    ok: bool
    error: str = ""


@dataclass
class SessionPolicy:
    max_steps: int = 40
    max_seconds: float = 300.0
    loop_repeat_limit: int = 4


@dataclass
class StepEvent:
    kind: str            # "step" | "done" | "error"
    text: str = ""
    action: dict | None = None
    high_stakes: bool = False
    error: str = ""
