# agent_host/computer_use/ports.py
from collections.abc import Mapping
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, Protocol

from agent_host.computer_use.screen_state import (
    Element,
    ScreenState,
    parse_element,
    parse_screen_state,
)
from agent_host.computer_use.document_actions import DocumentRead

if TYPE_CHECKING:
    from agent_host.computer_use.actions import PlannedAction
    from agent_host.computer_use.guard import Decision, GuardVerdict


# ── Live computer use (live_session.py) ──────────────────────────────────
# The live loop talks to the Mac app through these ports; the IPC adapters that
# implement them (Task 7) speak the protocol in docs/computer-use-live-protocol.md.


class PerceptionError(RuntimeError):
    """The app could not perceive (it replied with ``error``); the message is its text."""


def screen_state_from_payload(payload: Mapping[str, Any]) -> ScreenState:
    """Parse a ``computer.screen_state`` payload for the session.

    Raises ``PerceptionError`` when the app reported an error (no Screen Recording
    permission, app hung, ...) and plain ``ValueError`` when the payload is malformed, so
    the two can be told apart. ``error`` is checked before anything else is parsed.
    """
    if isinstance(payload, Mapping):
        error = payload.get("error")
        if isinstance(error, str) and error:
            raise PerceptionError(error)
    state = parse_screen_state(payload)
    if state.perceive_id < 0:
        # Ruling 86: without its perceive_id an act could not name the screen it was
        # checked against, so the state is unusable (a perceive error).
        raise ValueError("screen_state: 'perceive_id' is required")
    return state


@dataclass(frozen=True)
class ShellRunReport:
    """How a computer-use ``run_shell`` ended in the app's shell engine (S7,
    ``act_result.shell``): untrusted numbers for the post-act audit record, and the shell's
    working directory afterwards (the backend classifies the next command against it)."""

    cwd: str
    exit_code: int | None
    signal: int | None
    duration_ms: int
    truncated_bytes: int
    timed_out: bool
    stopped: bool
    #: False when the engine refused the run before spawning anything (M7).
    ran: bool = True
    #: Ruling 77e: unsafe new ``.git`` folders the app moved aside after the run.
    git_quarantined: int = 0


def _report_int(raw: Mapping[str, Any], key: str, *, optional: bool) -> int | None:
    value = raw.get(key)
    if value is None and optional:
        return None
    if (isinstance(value, bool) or not isinstance(value, int | float)
            or (isinstance(value, float) and not value.is_integer())
            or not -(2**31) <= value < 2**53):
        raise ValueError(f"act_result: 'shell.{key}' must be an integer")
    return int(value)


def shell_report_from_payload(raw: Any) -> ShellRunReport:
    """Validate ``act_result.shell``. Raises ``ValueError`` if malformed."""
    if not isinstance(raw, Mapping):
        raise ValueError("act_result: 'shell' must be an object")
    cwd = raw.get("cwd")
    if not isinstance(cwd, str) or not cwd.startswith("/") or "\x00" in cwd or len(cwd) > 4096:
        raise ValueError("act_result: 'shell.cwd' must be an absolute path")
    flags = {key: raw.get(key, False) for key in ("timed_out", "stopped")}
    flags["ran"] = raw.get("ran", True)
    if not all(isinstance(value, bool) for value in flags.values()):
        raise ValueError("act_result: 'shell.timed_out', 'stopped' and 'ran' must be booleans")
    duration = _report_int(raw, "duration_ms", optional=False)
    truncated = _report_int(raw, "truncated_bytes", optional=False)
    assert duration is not None and truncated is not None
    if duration < 0 or truncated < 0:
        raise ValueError("act_result: 'shell' counts must not be negative")
    return ShellRunReport(
        cwd=cwd, exit_code=_report_int(raw, "exit_code", optional=True),
        signal=_report_int(raw, "signal", optional=True), duration_ms=duration,
        truncated_bytes=truncated, timed_out=flags["timed_out"], stopped=flags["stopped"],
        ran=flags["ran"],
        git_quarantined=max(0, _report_int(raw, "git_quarantined", optional=True) or 0),
    )


@dataclass(frozen=True)
class ActResult:
    """A ``computer.act_result``: did the action run, and the target re-read after it."""

    ok: bool
    error: str
    used: str
    precheck: Mapping[str, Any]
    after: Element | None
    #: Ruling 92: UTF-16 units of a type_text's text actually entered (Return/Tab
    #: included) when typing stopped part-way; ``None`` when the app did not say.
    typed_chars: int | None = None
    document: DocumentRead | None = None
    #: S7: a ``run_shell``'s output as the app's shell engine gave it to the model
    #: (``ShellRunResult.modelOutput``: one redaction pass over the raw output). Untrusted:
    #: the session redacts it again and caps it before the model sees it. ``""`` when the
    #: app did not send one (an older app, or any other action).
    output: str = ""
    #: S7: how a ``run_shell`` that reached the app's shell engine ended (``None`` for any
    #: other action, an older app, or a command refused before the engine).
    shell: ShellRunReport | None = None


def act_result_from_payload(payload: Mapping[str, Any]) -> ActResult:
    """Validate a ``computer.act_result`` payload. Raises ``ValueError`` if malformed."""
    if not isinstance(payload, Mapping):
        raise ValueError("act_result: payload must be an object")
    ok = payload.get("ok")
    if not isinstance(ok, bool):
        raise ValueError("act_result: 'ok' must be a boolean")
    error = payload.get("error", "")
    used = payload.get("used", "")
    precheck = payload.get("precheck", {})
    if not isinstance(error, str) or not isinstance(used, str):
        raise ValueError("act_result: 'error' and 'used' must be strings")
    if not isinstance(precheck, Mapping):
        raise ValueError("act_result: 'precheck' must be an object")
    raw_after = payload.get("after")
    after = None if raw_after is None else parse_element(raw_after, where="act_result.after")
    typed_chars = payload.get("typed_chars")
    if typed_chars is not None:
        if (
            isinstance(typed_chars, bool)
            or not isinstance(typed_chars, int | float)
            or (isinstance(typed_chars, float) and not typed_chars.is_integer())
            or typed_chars < 0
        ):
            raise ValueError("act_result: 'typed_chars' must be a non-negative integer")
        typed_chars = int(typed_chars)
    output = payload.get("output")
    if output is None:
        output = ""  # an older app omits it
    elif not isinstance(output, str):
        raise ValueError("act_result: 'output' must be a string")
    return ActResult(ok=ok, error=error, used=used, precheck=dict(precheck), after=after,
                     typed_chars=typed_chars,
                     document=DocumentRead.parse(payload["document"]) if "document" in payload else None,
                     output=output,
                     shell=shell_report_from_payload(payload["shell"])
                     if payload.get("shell") is not None else None)


class ScreenSource(Protocol):
    """Perceive the screen once (``perceive`` → ``computer.screen_state``).

    Raises ``PerceptionError`` when the app reports it could not perceive and
    ``ValueError`` for a malformed reply; the session times each call out itself. When it
    does, the adapter must drop any late reply for that ``op_id``.

    ``want_image=False`` asks the app to skip the screenshot capture, annotation and
    encoding (the state then has ``screenshot_png_b64 == ""``). Everything else is
    unchanged: the secure-field scan and the element map still run, so redaction state,
    targets, app, window title and URL are exactly what a full perceive reports. The
    session asks for no image only where nothing reads one (the pre-action check, the
    ``observe`` polls); the model plans on a full perceive, except a ``read_text``
    continuation screen (the pre-check's image-less one, reused).
    """

    async def perceive(self, *, want_image: bool = True) -> ScreenState: ...


class Actuator(Protocol):
    """Perform one ``act`` ActionPayload and return the app's ``act_result``.

    ``perceive_id`` names the screen the action was pre-checked against (Ruling 86);
    the app refuses an act whose perceive is no longer its latest.

    The session times each call out (``act_timeout_s``) and then treats the outcome as
    unknown (it re-perceives, never retries). The adapter must drop a late
    ``act_result`` for an ``op_id`` that already timed out.
    """

    async def act(self, payload: dict, *, perceive_id: int | None = None) -> ActResult: ...


class UiSink(Protocol):
    """Send one ``ui`` event (``kind`` plus its fields) to the app; must not block.

    It should not raise; LiveSession tolerates failures (a failing emit never replaces
    the session's outcome or a cancellation).
    """

    def emit(self, kind: str, **fields: Any) -> bool | None: ...


class GuardPrompt(Protocol):
    """Show the guard card and wait for the owner (or the 60 s default-deny timer).

    The adapter owns the ``guard_id``, emits ``ui`` ``guard`` / ``guard_resolved`` and
    maps ``tool.confirm`` to a decision. Anything it cannot map must come back "deny".
    The session may cancel ``ask`` (owner stop, take-over, pause, undo, or session
    cancellation): the adapter must then close the card and emit
    ``guard_resolved{decision: "cancelled"}``.
    """

    async def ask(
        self,
        verdict: "GuardVerdict",
        frame: tuple[float, float, float, float] | None,
        action: "PlannedAction | None" = None,
        *,
        owner_auth: bool = False,
    ) -> "Decision": ...


class Auditor(Protocol):
    """Await durable append of one record (BEFORE every act); never block the loop.

    Records never contain a screenshot. Free text (typed text, commands, intents, guard
    card text, summaries) sits under the record's ``"text"`` mapping, which the adapter
    hashes unless ``audit_include_prompt`` is on.
    """

    async def __call__(self, record: dict) -> None: ...
