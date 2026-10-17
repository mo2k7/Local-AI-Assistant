# agent_host/computer_use/gemini_cu.py
"""Computer-use reasoning: turn (task, screen history) into the next actions.

This is the concrete ``GeminiCUClient`` port implementation. It does NOT own a
Gemini connection — it delegates every API call to the existing
``GeminiClient.computer_use_generate`` (async, event-loop-safe), and is the
place the multi-turn Gemini ``contents`` list is assembled from the session's
neutral transcript and the raw response is parsed into a ``CUTurn``.

Keeping contents-assembly here (not in ``session.py``) is what lets the session
stay free of ``google.genai`` types and remain headlessly testable via
``ScriptedGeminiCU``.
"""

from __future__ import annotations

import base64
from typing import Any

from google.genai import types

from agent_host.computer_use.ports import CUTurn
from agent_host.computer_use.types import Exchange, Screenshot, Transcript  # noqa: F401

# Custom (non-predefined) functions we add on top of the computer-use tool so
# the model can drive native macOS beyond the browser.
CUSTOM_FUNCTIONS: list[dict[str, Any]] = [
    {"name": "open_app",
     "description": "Open a macOS application by name, e.g. 'Safari', 'Calculator', 'Mail'.",
     "parameters": {"type": "object",
                    "properties": {"name": {"type": "string"}}, "required": ["name"]}},
    {"name": "run_shell",
     "description": "Run a zsh shell command on the Mac. Use only when no GUI path exists.",
     "parameters": {"type": "object",
                    "properties": {"command": {"type": "string"}}, "required": ["command"]}},
    {"name": "ask_user",
     "description": (
         "Speak a clarifying question to the user and pause for their reply, "
         "WITHOUT ending the session. Use when you genuinely need input to "
         "proceed (a choice, a confirmation, a missing detail). Do NOT use it "
         "to deliver a final answer — just stop and reply with text for that. "
         "The same grounding rule applies: never voice an answer you have not "
         "verified on the live screen."),
     "parameters": {"type": "object",
                    "properties": {"question": {"type": "string"}}, "required": ["question"]}},
]

# `search` returns no query argument from this model (verified), so it can't be
# executed deterministically; steer the model to `navigate` + typing instead.
EXCLUDED_PREDEFINED = ["search"]

# §10 (docs/computer-use-updated.md): the model must act like a person with no
# special tooling and, crucially, must GROUND before answering — never answer a
# current/external/user-specific question from training data. Grounding is also
# checked at runtime (session.py), but the instruction is the first line.
SYSTEM_INSTRUCTION = (
    "You are operating a real macOS computer on the user's behalf, the way a "
    "capable person would: by looking at the screen and using the mouse, "
    "keyboard, and apps. Each turn you receive the current screenshot and issue "
    "the single next action.\n\n"
    "GROUND BEFORE ANSWERING. For anything about current, external, or "
    "user-specific state — a price, the weather, what's on a calendar, the "
    "contents of an email — you must verify it on the live screen before "
    "reporting it. Never answer such questions from memory or prior knowledge; "
    "open the relevant app or site and read the real value. A confident final "
    "answer with no navigation, typing, or clicking behind it is not allowed.\n\n"
    "DEFAULT LIKE A PERSON when the task doesn't name a tool. Use the obviously "
    "relevant app: a browser + a general search engine for information, Mail for "
    "email, Calendar for schedule, System Settings for device state. Treat this "
    "as a soft default, not a rule — whatever is actually on screen, or what the "
    "user says next, overrides it.\n\n"
    "Prefer navigate{url} to reach a site directly. When you have completed the "
    "task, stop issuing actions and reply with the answer in plain language."
)


def build_contents(task: str, transcript: Transcript,
                   user_interjection: str | None = None) -> list[types.Content]:
    """Assemble the full multi-turn contents list.

    Turn 0 is ``user(task + first screenshot)``. Each completed exchange adds a
    ``model(function_call...)`` turn and a ``user(function_response...)`` turn
    whose response parts carry the post-action screenshot — that image is the
    feedback the model replans from. A late voice interjection is appended as an
    extra user text part.
    """
    contents: list[types.Content] = []
    first = transcript.initial
    task_parts: list[types.Part] = [types.Part(text=task)]
    if first is not None:
        task_parts.append(types.Part.from_bytes(
            data=base64.b64decode(first.image_b64 or ""), mime_type="image/png"))
    contents.append(types.Content(role="user", parts=task_parts))

    for ex in transcript.exchanges:
        model_parts = [
            types.Part(function_call=types.FunctionCall(name=name, args=dict(args or {})))
            for name, args in ex.calls
        ]
        if model_parts:
            contents.append(types.Content(role="model", parts=model_parts))
        resp_parts: list[types.Part] = []
        for index, (name, _args) in enumerate(ex.calls):
            # The browser-environment model REQUIRES a 'url' field on every
            # function response. We track it from navigate() calls and (when
            # available) the frontmost browser; fall back to about:blank so the
            # field is always present.
            response: dict[str, Any] = {"url": ex.result_url or "about:blank"}
            if name == "ask_user":
                # Carry the user's spoken reply back to the model as the result
                # of its question.
                response["reply"] = ex.reply_text
            outcome = ex.outcome_for(index)
            if outcome.safety_acknowledged:
                # Sent ONLY after the user explicitly approved this action in
                # the approval prompt — never on our own authority.
                response["safety_acknowledgement"] = True
            if outcome.error:
                # Not executed (user declined, approval timed out, refused
                # URL scheme, ...). Say so, so the model can adapt or stop.
                response["error"] = outcome.error
            resp_parts.append(types.Part(function_response=types.FunctionResponse(
                name=name,
                response=response,
                parts=[types.FunctionResponsePart(
                    inline_data=types.FunctionResponseBlob(
                        mime_type="image/png",
                        data=base64.b64decode(ex.result_screenshot.image_b64 or ""),
                    ))],
            )))
        if resp_parts:
            contents.append(types.Content(role="user", parts=resp_parts))

    if user_interjection:
        contents.append(types.Content(
            role="user",
            parts=[types.Part(text=f"[The user just said: {user_interjection}]")],
        ))
    return contents


def parse_response(resp: Any) -> CUTurn:
    """Raw SDK response → CUTurn. Pulls out text and function calls, and lifts
    any ``safety_decision`` a call carries into ``CUTurn.safety`` (with the
    call's index) so the session can require real user approval for it."""
    text_parts: list[str] = []
    calls: list[tuple[str, dict]] = []
    safety: list[dict] = []
    ask_user: str | None = None
    cand = (getattr(resp, "candidates", None) or [None])[0]
    parts = getattr(getattr(cand, "content", None), "parts", None) or []
    for p in parts:
        if getattr(p, "text", None):
            text_parts.append(p.text)
        fc = getattr(p, "function_call", None)
        if fc is not None:
            args = dict(fc.args or {})
            if fc.name == "ask_user":
                # Ternary outcome — a spoken question, not an executable action.
                ask_user = str(args.get("question", "")).strip() or (ask_user or "")
                continue
            sd = args.pop("safety_decision", None)
            if sd is not None:
                safety.append({"function": fc.name, "decision": sd, "index": len(calls)})
            calls.append((fc.name, args))
    text = " ".join(text_parts).strip()
    return CUTurn(
        text=text, calls=calls, done=(len(calls) == 0 and ask_user is None),
        safety=safety, ask_user=ask_user,
    )


class GeminiComputerUseReasoner:
    """``GeminiCUClient`` port impl backed by the existing Gemini client.

    Holds a reference to the app's ``GeminiClient`` (or its adapter) and calls
    ``computer_use_generate`` — it creates no client of its own.
    """

    def __init__(self, gemini_client: Any, model: str | None = None):
        self._client = gemini_client
        # The model the USER selected for this session; never a substitute.
        self._model = model

    def with_model(self, model: str | None) -> "GeminiComputerUseReasoner":
        """A reasoner bound to ``model`` (same underlying client)."""
        return GeminiComputerUseReasoner(self._client, model=model)

    async def next_actions(self, task: str, transcript: Transcript,
                           user_interjection: str | None = None) -> CUTurn:
        contents = build_contents(task, transcript, user_interjection)
        resp = await self._client.computer_use_generate(
            contents,
            system_instruction=SYSTEM_INSTRUCTION,
            custom_functions=CUSTOM_FUNCTIONS,
            excluded_predefined_functions=EXCLUDED_PREDEFINED,
            environment="browser",
            model=self._model,
        )
        return parse_response(resp)
