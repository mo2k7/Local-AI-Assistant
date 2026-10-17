"""Receive the Gemini API key from the launching app over stdin.

The macOS app used to pass the key as ``GOOGLE_API_KEY`` in the child's
environment, which any process of the same user can read (``ps eww``). It now
sets only ``AI_AGENT_API_KEY_STDIN=1`` and writes the key to the child's stdin.
This must run before ``load_dotenv()`` so the key saved in Settings wins over
``.env`` (python-dotenv never overrides an existing variable).
"""

from __future__ import annotations

import os
import sys
from typing import TextIO

API_KEY_STDIN_FLAG = "AI_AGENT_API_KEY_STDIN"


def consume_api_key_from_stdin(stream: TextIO | None = None) -> bool:
    """Read one line from stdin into this process's environment.

    Returns False (and reads nothing) unless the flag is set. Exits non-zero if
    the flag is set but no key arrives — never fall back to a stale key.
    Setting ``os.environ`` after exec is not visible to ``ps eww``.
    """
    if os.environ.get(API_KEY_STDIN_FLAG) != "1":
        return False
    os.environ.pop(API_KEY_STDIN_FLAG, None)
    key = (stream if stream is not None else sys.stdin).readline().strip()
    if not key:
        print(
            "Error: API key handoff expected on stdin but none was received.",
            file=sys.stderr,
        )
        raise SystemExit(2)
    os.environ["GOOGLE_API_KEY"] = key
    return True
