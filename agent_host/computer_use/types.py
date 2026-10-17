# agent_host/computer_use/types.py
from dataclasses import dataclass, field


@dataclass
class Screenshot:
    image_b64: str
    width_pt: int
    height_pt: int
    ocr_text: str = ""
    # Frontmost-browser URL when the frontend can report it (via AppleScript);
    # empty otherwise. Feeds the URL the CU browser model requires per turn.
    url: str = ""


@dataclass
class Exchange:
    """One completed model→act→observe step, recorded by the session as a
    neutral fact (no ``google.genai`` types) so the reasoner can rebuild Gemini
    contents from it. Keeping this Google-free is what preserves the session's
    headless testability."""
    calls: list[tuple[str, dict]]            # what the model asked for
    result_screenshot: "Screenshot"          # the frame AFTER those calls ran
    result_url: str = ""                     # best-effort current URL, if known
    acknowledge_safety: bool = False         # echo safety_acknowledgement back
    reply_text: str = ""                     # user's answer to an ask_user turn


@dataclass
class Transcript:
    """The running conversation state the session threads to the reasoner."""
    initial: "Screenshot | None" = None      # first frame (before any action)
    exchanges: list[Exchange] = field(default_factory=list)

    def latest(self) -> "Screenshot | None":
        if self.exchanges:
            return self.exchanges[-1].result_screenshot
        return self.initial

    def substantive_action_count(self) -> int:
        """How many grounding actions (navigate/click/type/scroll/drag/key/
        open_app/run_shell) have been dispatched. §10 uses this to catch a
        confident answer that never touched real state."""
        grounding = {"click", "type_text", "scroll", "drag", "key",
                     "open_app", "run_shell", "navigate"}
        n = 0
        for ex in self.exchanges:
            for name, _args in ex.calls:
                # names here are model function names; map the substantive ones
                if name in {
                    "click_at", "double_click_at", "type_text_at", "scroll_at",
                    "scroll_document", "drag_and_drop", "key_combination",
                    "navigate", "go_back", "go_forward", "open_web_browser",
                    "open_app", "run_shell",
                }:
                    n += 1
                elif name in grounding:  # already-translated form, defensive
                    n += 1
        return n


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
    kind: str            # "step" | "done" | "error" | "ask" | "listening"
    text: str = ""
    action: dict | None = None
    high_stakes: bool = False
    error: str = ""


@dataclass
class VoiceSignal:
    """An out-of-band voice event the session polls for, in the same spirit as
    the ⌘⌥Esc kill switch: a fast, dumb channel that preempts the slow, smart
    reasoning loop. ``hard_stop`` aborts immediately; ``interject`` amends the
    task on the next reasoning turn."""
    kind: str                    # "interject" | "hard_stop"
    transcript: str | None = None
