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
    GIT_PROTECTED_REASON,
    HEAD_NAME_REASON,
    OPTION_PROGRAM_REASONS,
    classify,
)
import os

from agent_host.adapters.tools.shell.command_parts import (
    GitCreation,
    git_config_run,
    git_creation,
    leaves_background_processes,
    opens_app,
    path_folder_grant,
    repo_creation_writes,
    simple_commands,
)
from agent_host.contracts.ports.roots import BlockedSet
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
GIT_PROTECTED_REFUSAL = (
    "it writes a protected file inside a repository's .git folder (only git's ordinary "
    "data there, such as objects, refs, logs, index and HEAD, can be written, and only "
    "inside your allowed folders), so nothing was run. Use git commands for repository "
    "changes; the owner changes git settings, hooks and info files in their own terminal."
)
#: Ruling 84a: the sandbox denies a HEAD outside git's own HEAD locations for every run.
HEAD_NAME_REFUSAL = (
    "it creates or changes a file named HEAD where git doesn't keep one, which the sandbox "
    "never allows (with it, git could read a folder as a repository), so nothing was run. "
    "Use another name."
)
#: Ruling 82b (the chat shell's text; computer use has no background runs, the model
#: then starts long-running servers from the chat).
BACKGROUND_IDIOM_TEXT = ("Background processes are killed when the command ends; "
                         "use background: true.")
SUDO_REFUSAL = (
    "sudo can't run in computer use, so nothing was run. Use the chat's shell tool for "
    "commands that need root (the owner approves them there with Touch ID), or do the step "
    "without sudo."
)


def assess_for_computer_use(
    command: str, *, cwd: str, allowed_roots: Sequence[Path], home: Path, base_path: str = "",
    blocked: BlockedSet | None = None,
) -> ComputerShellRights | str:
    """The rights ``command`` needs when run from ``cwd``, or the refusal for the model.
    ``base_path``: the shell's base PATH (no grant inside one of its folders, Ruling 77j)."""
    # Ruling 82b: a computer-use run is always foreground, so what it backgrounds dies.
    if leaves_background_processes(command):
        return BACKGROUND_IDIOM_TEXT
    assessment = classify(command, cwd=Path(cwd), allowed_roots=list(allowed_roots), home=home,
                          blocked=blocked)
    if assessment.refusal is not None:
        return assessment.refusal
    if assessment.sudo:
        return SUDO_REFUSAL
    if GIT_PROTECTED_REASON in assessment.reasons:
        return GIT_PROTECTED_REFUSAL
    if HEAD_NAME_REASON in assessment.reasons:
        return HEAD_NAME_REFUSAL
    on_path = path_folder_grant(assessment.outside_writes, home=home, base_path=base_path)
    if on_path is not None:
        return on_path
    if OPTION_PROGRAM_REASONS & set(assessment.reasons):
        return OPTION_PROGRAM_REFUSAL
    if ENV_INJECTION_REASON in assessment.reasons:
        return ENV_REFUSAL
    commands = simple_commands(command) or []
    repo = repo_creation_writes(commands, cwd=cwd, home=home)
    # Ruling 77f: `.git` only through one simple git init/clone run as argv.
    paths = [p for p in repo.paths if os.path.basename(p).lower() != ".git"]
    argv: tuple[str, ...] = ()
    if paths:  # Ruling 77g (J1): config writes only as one allowlisted git argv run
        config_run = git_config_run(command, paths, roots=list(allowed_roots))
        if isinstance(config_run, str):
            return f"it {config_run}, so nothing was run."
        argv, paths = config_run.argv, list(config_run.paths)
    creation = git_creation(command, cwd=cwd, roots=list(allowed_roots), home=home)
    if isinstance(creation, str):
        return f"it {creation}, so nothing was run."
    if isinstance(creation, GitCreation):
        argv = creation.argv
        git_dir = os.path.join(creation.dest, ".git")
        paths += ([creation.dest, git_dir] if creation.clone or not os.path.lexists(creation.dest)
                  else [git_dir])
    extra = tuple(dict.fromkeys([*assessment.outside_writes, *paths]))
    # A local clone needs no network (the app forbids every protocol but https/file).
    network = creation.network if isinstance(creation, GitCreation) else assessment.network
    return ComputerShellRights(
        network=network, extra_write_paths=extra, allow_open=opens_app(commands),
        git_argv=argv,
    )
