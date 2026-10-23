"""The chat shell's classifier, for computer use's ``run_shell`` (Task S7, Ruling 75).

A computer-use command runs in the same sandboxed engine as a chat command, so it gets
the same rights the chat shell would ask the owner for: network access, writes to exact
paths outside the allowed roots (``classify``'s outside writes plus the protected ``.git``
paths ``repo_creation_writes`` finds, Rulings 48/57/60/60c/67) and LaunchServices for
``open``. The computer-use SHELL card shows them and the owner's Touch ID approval covers
exactly that command plus those rights, for one run. What the chat shell refuses
(interactive, full-screen, password or app-control commands) is refused here too, and so
is ``sudo``: computer use has no privileged-run path.
"""

from __future__ import annotations

from collections.abc import Sequence
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import (
    ENV_INJECTION_REASON,
    OPTION_PROGRAM_REASONS,
    classify,
)
from agent_host.adapters.tools.shell.command_parts import (
    opens_app,
    repo_creation_writes,
    simple_commands,
)
from agent_host.contracts.types.computer_shell import ComputerShellRights

OPTION_PROGRAM_REFUSAL = (
    "it may run a program through archive or sync options (tar --to-command / -I / "
    "--checkpoint-action, rsync -e / --rsh / --rsync-path, zip -TT / --unzip-command, or "
    "options the shell can't analyse), so nothing was run. Use plain options."
)
ENV_REFUSAL = (
    "it sets environment variables a program may read as options or as a program to run "
    "(only LANG, LC_*, TZ, NO_COLOR, CLICOLOR, COLUMNS, LINES, TERM=dumb, PAGER=cat and "
    "GIT_PAGER=cat are allowed), so nothing was run. Pass options as arguments instead."
)
SUDO_REFUSAL = (
    "sudo can't run in computer use, so nothing was run. Use the chat's shell tool for "
    "commands that need root (the owner approves them there with Touch ID), or do the step "
    "without sudo."
)


def assess_for_computer_use(
    command: str, *, cwd: str, allowed_roots: Sequence[Path], home: Path
) -> ComputerShellRights | str:
    """The rights ``command`` needs when run from ``cwd``, or the refusal for the model."""
    assessment = classify(command, cwd=Path(cwd), allowed_roots=list(allowed_roots), home=home)
    if assessment.refusal is not None:
        return assessment.refusal
    if assessment.sudo:
        return SUDO_REFUSAL
    if OPTION_PROGRAM_REASONS & set(assessment.reasons):
        return OPTION_PROGRAM_REFUSAL
    if ENV_INJECTION_REASON in assessment.reasons:
        return ENV_REFUSAL
    commands = simple_commands(command) or []
    repo = repo_creation_writes(commands, cwd=cwd, home=home)
    extra = tuple(dict.fromkeys([*assessment.outside_writes, *repo.paths]))
    return ComputerShellRights(
        network=assessment.network, extra_write_paths=extra, allow_open=opens_app(commands)
    )
