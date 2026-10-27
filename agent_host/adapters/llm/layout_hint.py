"""A cheap model's layout guess for a task the rules couldn't place (Session 3).

One short call on the cheapest model. The reply is constrained to the six intent names and
parsed strictly, so the task text (untrusted) can only ever choose among fixed layouts.
The call goes through ``GeminiClient``, so the spend cap and usage accounting apply.
"""

from __future__ import annotations

import asyncio
from typing import Any, Final

from agent_host.contracts.types.workspace_layout import LayoutIntent

HINT_MODEL: Final = "gemini-2.5-flash-lite"
MAX_TASK_CHARS: Final = 2_000
INSTRUCTION: Final = (
    "You label a task for a desktop agent so its window shows the right panels. Reply with "
    "exactly one word: code (programming, repositories, builds, tests), research (web "
    "research, comparisons, finding facts), document (reading or writing documents and "
    "PDFs), data (spreadsheets, CSV files, tables, charts), computer (operating apps on the "
    "screen), or chat (anything else)."
)
_CHOICES: Final = [intent.value for intent in LayoutIntent]


class GeminiLayoutHint:
    def __init__(self, client: Any, *, model: str = HINT_MODEL, timeout_s: float = 2.0) -> None:
        self._client, self._model, self._timeout_s = client, model, timeout_s

    async def hint(self, task: str) -> LayoutIntent | None:
        try:
            reply = await asyncio.wait_for(self._client.classify_text(
                model=self._model, instruction=INSTRUCTION, text=task[:MAX_TASK_CHARS],
                choices=list(_CHOICES)), self._timeout_s)
        except Exception:
            return None
        if not isinstance(reply, str):
            return None
        try:
            return LayoutIntent(reply.strip())
        except ValueError:
            return None
