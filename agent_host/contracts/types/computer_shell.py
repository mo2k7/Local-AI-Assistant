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
from dataclasses import dataclass, replace
from typing import Any

SHELL_INSTALL_PROTECTION = "shell.install_protection.v1"
INSTALL_PROTECTION_UNAVAILABLE = (
    "Shell commands are unavailable because this app does not support backend install protection. "
    "Update the app and backend together; nothing was run."
)


@dataclass(frozen=True)
class ComputerShellRights:
    """The sandbox rights one computer-use ``run_shell`` needs beyond the default profile
    (Ruling 75), as the chat shell's classifier works them out: network access, writes to
    exact paths outside the allowed roots (including the protected ``.git`` paths a
    repository-creating or config-writing git command needs), and LaunchServices
    (``open``). The SHELL card shows them; the owner's approval (Touch ID) covers exactly
    the command plus these rights, for that one run (an elevated run, Ruling 28)."""

    network: bool = False
    extra_write_paths: tuple[str, ...] = ()
    allow_open: bool = False
    #: Ruling 77f: a single ``git init``/``git clone`` the app runs as this argv (no shell),
    #: the only run that may create a ``.git``.
    git_argv: tuple[str, ...] = ()

    @property
    def elevated(self) -> bool:
        return (self.network or bool(self.extra_write_paths) or self.allow_open
                or bool(self.git_argv))

    def to_payload(self) -> dict[str, Any]:
        """The ``rights`` object of a ``run_shell`` act and ``shell_rights`` of its card."""
        payload: dict[str, Any] = {
            "network": self.network,
            "extra_write_paths": list(self.extra_write_paths),
            "allow_open": self.allow_open,
        }
        if self.git_argv:
            payload["git_argv"] = list(self.git_argv)
        return payload


#: ``assess(command, cwd)``: the rights the command needs, or the refusal text for the
#: model (an interactive / full-screen / password / app-control command, sudo, ...).
ShellAssessor = Callable[[str, str], ComputerShellRights | str]


@dataclass(frozen=True)
class ComputerShellContext:
    """The chat shell's sandbox configuration and model-text redactor.

    ``allowed_roots`` are the only folders a command may write to, ``home`` is the shell's
    HOME and starting folder and ``base_path`` its PATH: exactly the values a chat
    ``shell.run`` carries. ``redact`` strips terminal controls and masks every known secret
    (the shell tool's ``redact``); it must be applied before any command output reaches a
    prompt, a note or history. ``assess`` classifies a command exactly as the chat shell
    does and returns the rights it needs (Ruling 75).
    """

    allowed_roots: tuple[str, ...]
    home: str
    base_path: str
    redact: Callable[[str], str]
    #: The chat shell's classifier for computer use (Ruling 75). None: no rights are
    #: granted beyond the default sandbox.
    assess: ShellAssessor | None = None
    hard_denied_writes: tuple[str, ...] = ()

    def for_capabilities(self, capabilities: set[str]) -> ComputerShellContext:
        """An older native engine must never silently ignore A-17's denies."""
        if SHELL_INSTALL_PROTECTION in capabilities and self.hard_denied_writes:
            return self
        return replace(self, assess=lambda *_: INSTALL_PROTECTION_UNAVAILABLE)

    def sandbox_payload(self) -> dict[str, Any]:
        """The ``act.shell`` object (docs/computer-use-live-protocol.md)."""
        return {
            "allowed_roots": list(self.allowed_roots),
            "home": self.home,
            "base_path": self.base_path,
            "hard_denied_writes": list(self.hard_denied_writes),
        }
