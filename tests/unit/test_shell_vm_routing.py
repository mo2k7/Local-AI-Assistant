"""Agent environment: which shell runs may use the agent's Linux VM, and the wire flag."""

from __future__ import annotations

import pytest

from agent_host.adapters.tools.shell.plugin import VM_PORTABLE_PROGRAMS, vm_portable


@pytest.mark.parametrize(
    "command",
    ["rg -n TODO src", "git log --oneline -5", "cat README.md | head -20",
     "find . -name '*.py' | wc -l", "python3 -c 'print(1)'", "jq .name package.json && pwd"],
)
def test_portable_read_only_commands(command: str) -> None:
    assert vm_portable(command)


@pytest.mark.parametrize(
    "command",
    ["mdfind kind:pdf", "defaults read com.apple.dock", "stat -f %z file", "date -r 0",
     "ls -G", "open .", "FOO=1 cat x", "cat x; plutil -p a.plist", "", "echo 'unterminated"],
)
def test_macos_only_or_divergent_commands_stay_on_the_host(command: str) -> None:
    assert not vm_portable(command)


def test_portable_set_has_no_macos_only_tools() -> None:
    assert not {"open", "mdfind", "defaults", "plutil", "osascript", "security", "stat",
                "date", "ls", "md5"} & VM_PORTABLE_PROGRAMS
