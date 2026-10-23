"""What computer use's ``run_shell`` borrows from the chat shell (Task S7).

A computer-use command runs in the app's sandboxed ``ShellSession`` (the chat shell's
engine), so it needs the same sandbox configuration the chat shell sends with
``shell.run`` (docs/shell-protocol.md §2.1), and its output reaches the model only through
the shell tool's model-text pipeline (strip controls, then redact; §3.2.1). The composition
root builds this from the shell tool's own wiring; ``agent_host.computer_use`` never imports
the shell adapter.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class ComputerShellContext:
    """The chat shell's sandbox configuration and model-text redactor.

    ``allowed_roots`` are the only folders a command may write to, ``home`` is the shell's
    HOME and starting folder and ``base_path`` its PATH: exactly the values a chat
    ``shell.run`` carries. ``redact`` strips terminal controls and masks every known secret
    (the shell tool's ``redact``); it must be applied before any command output reaches a
    prompt, a note or history.
    """

    allowed_roots: tuple[str, ...]
    home: str
    base_path: str
    redact: Callable[[str], str]

    def sandbox_payload(self) -> dict[str, Any]:
        """The ``act.shell`` object (docs/computer-use-live-protocol.md)."""
        return {
            "allowed_roots": list(self.allowed_roots),
            "home": self.home,
            "base_path": self.base_path,
        }
