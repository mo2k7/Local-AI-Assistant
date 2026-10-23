"""A computer-use ``run_shell``'s output, made safe for the model (Task S7).

The app runs the command in its sandboxed ``ShellSession`` and returns
``ShellRunResult.modelOutput`` (one redaction pass over the raw output, Ruling 62h). That
text is still untrusted, so before it enters history (and so any prompt) the backend runs
the shell tool's own model-text pipeline over it again (strip controls, then redact;
docs/shell-protocol.md §3.2.1), injected by the composition root, and caps the result at
``MAX_SHELL_OUTPUT_CHARS`` with an explicit marker. Without a redactor, or when redaction
fails, the output is withheld (fail closed). Nothing here is ever written to the audit log.
"""

from __future__ import annotations

import logging
from collections.abc import Callable

from agent_host.computer_use.reasoner import MAX_SHELL_OUTPUT_CHARS

logger = logging.getLogger(__name__)

#: Characters kept from each end of the app's output before redaction (as the chat shell
#: does, docs/shell-protocol.md §3.2): the cap keeps only the ends, so the middle never
#: reaches the model anyway.
KEEP_CHARS = 200_000
NO_OUTPUT = "(no output)"
WITHHELD = "(output withheld: it could not be checked for secrets)"


def _marker(omitted: int) -> str:
    return f"\n…[{omitted} chars omitted]…\n"


def cap_output(text: str, limit: int = MAX_SHELL_OUTPUT_CHARS) -> str:
    """``text`` if it fits in ``limit`` characters, else its head and tail around a marker
    naming how many characters were dropped. Never longer than ``limit``."""
    if len(text) <= limit:
        return text
    keep = limit - len(_marker(len(text)))
    if keep <= 0:
        return text[:limit]
    head_len = (keep + 1) // 2
    tail_len = keep - head_len
    tail = text[len(text) - tail_len:] if tail_len else ""
    return text[:head_len] + _marker(len(text) - head_len - tail_len) + tail


def model_output(raw: str, redact: Callable[[str], str] | None) -> str:
    """The text the model sees for a command's output: bounded, redacted, capped."""
    if not raw:
        return NO_OUTPUT
    if redact is None:
        return WITHHELD
    if len(raw) > 2 * KEEP_CHARS:
        raw = raw[:KEEP_CHARS] + _marker(len(raw) - 2 * KEEP_CHARS) + raw[-KEEP_CHARS:]
    try:
        text = redact(raw)
    except Exception as exc:  # a broken redactor must never let raw output through
        # Only the type: the message could quote the output.
        logger.error("computer-use: shell output redaction failed (%s); output withheld",
                     type(exc).__name__)
        return WITHHELD
    if not isinstance(text, str):
        return WITHHELD
    return cap_output(text) if text else NO_OUTPUT
