# agent_host/computer_use/gemini_cu.py
import base64

from google.genai import types

from agent_host.computer_use.ports import CUTurn
from agent_host.computer_use.types import Screenshot

MODEL = "gemini-2.5-computer-use-preview-10-2025"

_CUSTOM_FUNCTIONS = [
    {"name": "open_app", "description": "Open a macOS application by name",
     "parameters": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]}},
    {"name": "run_shell", "description": "Run a shell command in zsh",
     "parameters": {"type": "object", "properties": {"command": {"type": "string"}}, "required": ["command"]}},
    {"name": "keyboard_shortcut", "description": "Press a keyboard shortcut, e.g. ['cmd','t']",
     "parameters": {"type": "object", "properties": {"keys": {"type": "array", "items": {"type": "string"}}}, "required": ["keys"]}},
]


def parse_response(resp) -> CUTurn:
    text_parts: list[str] = []
    calls: list[tuple[str, dict]] = []
    cand = (resp.candidates or [None])[0]
    parts = getattr(getattr(cand, "content", None), "parts", []) or []
    for p in parts:
        if getattr(p, "text", None):
            text_parts.append(p.text)
        fc = getattr(p, "function_call", None)
        if fc is not None:
            calls.append((fc.name, dict(fc.args or {})))
    text = " ".join(text_parts).strip()
    return CUTurn(text=text, calls=calls, done=(len(calls) == 0))


class GeminiCU:
    def __init__(self, client, model: str = MODEL):
        self._client = client
        self._model = model

    async def next_actions(self, task: str, screenshot: Screenshot, history: list) -> CUTurn:
        config = types.GenerateContentConfig(tools=[
            types.Tool(computer_use=types.ComputerUse(environment=types.Environment.ENVIRONMENT_BROWSER)),
            types.Tool(function_declarations=_CUSTOM_FUNCTIONS),
        ])
        contents = self._build_contents(task, screenshot, history)
        resp = self._client.models.generate_content(model=self._model, contents=contents, config=config)
        return parse_response(resp)

    def _build_contents(self, task, screenshot, history):
        # First turn: task text + screenshot; later turns include prior function_results.
        # Full multi-turn content assembly is calibrated against the live API in Plan 5.
        img = types.Part.from_bytes(data=base64.b64decode(screenshot.image_b64), mime_type="image/jpeg")
        return [types.Content(role="user", parts=[types.Part(text=task), img])]
