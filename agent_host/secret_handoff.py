"""Receive private launch credentials through a bounded, versioned stdin pipe.

The app sets only ``AI_AGENT_LAUNCH_SECRETS_STDIN=1`` in the child environment.
The legacy API-key-only flag remains available to explicit CLI integrations.
Consume either protocol before dotenv so the key saved in Settings wins.
"""

from __future__ import annotations

import json
import os
import re
import sys
from dataclasses import dataclass, field
from typing import Any, NoReturn
from typing import TextIO

API_KEY_STDIN_FLAG = "AI_AGENT_API_KEY_STDIN"
LAUNCH_SECRETS_STDIN_FLAG = "AI_AGENT_LAUNCH_SECRETS_STDIN"
MAX_HANDOFF_BYTES = 4096


@dataclass(frozen=True)
class LaunchSecrets:
    """Owned by one child process; never serialized, logged or exported."""

    ipc_token: str = field(repr=False)


def _refuse() -> NoReturn:
    print("Error: invalid or missing private launch-secret handoff.", file=sys.stderr)
    raise SystemExit(2) from None


def _read_line(stream: TextIO | None, *, require_newline: bool) -> str:
    try:
        line = (stream if stream is not None else sys.stdin).readline(MAX_HANDOFF_BYTES + 1)
        if (not line or len(line.encode("utf-8")) > MAX_HANDOFF_BYTES
                or (require_newline and not line.endswith("\n"))):
            _refuse()
        return line
    except (OSError, UnicodeError, ValueError):
        _refuse()


def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate field")
        result[key] = value
    return result


def consume_launch_secrets(stream: TextIO | None = None) -> LaunchSecrets | None:
    """Consume v1 of the app's stdin handoff, before dotenv/configuration loads.

    The local token stays in memory. The optional provider key is installed only
    after the complete envelope validates, preserving Settings-over-dotenv order.
    Neither secrets nor parsing exceptions appear in diagnostics.
    """
    if os.environ.get(LAUNCH_SECRETS_STDIN_FLAG) != "1":
        return None
    os.environ.pop(LAUNCH_SECRETS_STDIN_FLAG, None)
    if os.environ.pop(API_KEY_STDIN_FLAG, None) == "1":
        _refuse()
    line = _read_line(stream, require_newline=True)
    try:
        value = json.loads(line, object_pairs_hook=_unique_object)
        if (not isinstance(value, dict) or set(value) - {"version", "ipc_token", "api_key"}
                or type(value.get("version")) is not int or value["version"] != 1):
            _refuse()
        token = value.get("ipc_token")
        if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{32,256}", token):
            _refuse()
        if "api_key" in value:
            key = value["api_key"]
            if (not isinstance(key, str) or not key.strip()
                    or any(ord(char) < 32 for char in key)):
                _refuse()
            os.environ["GOOGLE_API_KEY"] = key.strip()
        return LaunchSecrets(ipc_token=token)
    except (ValueError, TypeError, RecursionError):
        _refuse()


def consume_api_key_from_stdin(stream: TextIO | None = None) -> bool:
    """Read one line from stdin into this process's environment.

    Returns False (and reads nothing) unless the flag is set. Exits non-zero if
    the flag is set but no key arrives — never fall back to a stale key.
    Setting ``os.environ`` after exec is not visible to ``ps eww``.
    """
    if os.environ.get(API_KEY_STDIN_FLAG) != "1":
        return False
    os.environ.pop(API_KEY_STDIN_FLAG, None)
    key = _read_line(stream, require_newline=False).strip()
    if not key:
        print(
            "Error: API key handoff expected on stdin but none was received.",
            file=sys.stderr,
        )
        raise SystemExit(2)
    os.environ["GOOGLE_API_KEY"] = key
    return True
