"""Bounded readiness patterns and paging of complete, already-redacted log snapshots."""

from __future__ import annotations

import os
import shlex
from collections.abc import Mapping
from typing import Any

import regex


def readiness(arguments: Mapping[str, Any]) -> tuple[Any, int]:
    pattern = arguments.get("ready_pattern")
    timeout = arguments.get("ready_timeout_s", 30)
    if pattern is None and "ready_timeout_s" not in arguments:
        return None, 30
    if arguments.get("background") is not True:
        raise ValueError("Readiness options require background=true.")
    if not isinstance(pattern, str) or not 1 <= len(pattern) <= 200:
        raise ValueError("ready_pattern must be a non-empty regex of at most 200 characters.")
    if isinstance(timeout, bool) or not isinstance(timeout, int) or not 1 <= timeout <= 120:
        raise ValueError("ready_timeout_s must be an integer from 1 to 120.")
    try:
        return regex.compile(pattern), timeout
    except regex.error:
        raise ValueError("ready_pattern is not a valid regular expression.") from None


def matches(pattern: Any, text: str) -> bool:
    # The regex engine enforces the CPU deadline; wait_for alone cannot stop a
    # backtracking C matcher. Run this off the event loop as an additional guard.
    return pattern.search(text, timeout=0.025, concurrent=True) is not None


def page(
    text: str, tail_lines: int, since_offset: int | None, *, live: bool = False
) -> dict[str, Any]:
    if (
        isinstance(tail_lines, bool)
        or not isinstance(tail_lines, int)
        or not 1 <= tail_lines <= 500
    ):
        raise ValueError("tail_lines must be an integer from 1 to 500.")
    if since_offset is not None and (
        isinstance(since_offset, bool) or not isinstance(since_offset, int) or since_offset < 0
    ):
        raise ValueError("since_offset must be a non-negative line offset.")
    lines = text.splitlines(keepends=True)
    start = (
        max(0, len(lines) - tail_lines) if since_offset is None else min(since_offset, len(lines))
    )
    selected = lines[start : start + tail_lines]
    next_offset = start + len(selected)
    if live and selected and next_offset == len(lines) and not text.endswith("\n"):
        next_offset -= 1  # Replay an unfinished line when it is extended.
    return {
        "output": "".join(selected),
        "offset": start,
        "next_offset": next_offset,
        "total_lines": len(lines),
        "log_reset": since_offset is not None and since_offset > len(lines),
    }


# A fixed read-only program. The original descriptor remains held by the app, so
# the inode cannot be recycled while the job is retained. Open first, then verify
# the descriptor: neither a replacement nor a path race can select another file.
_PINNED_READER = r"""use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK S_ISREG);
sysopen(my $f, $ARGV[0], O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or die "log unavailable\n";
my @s = stat($f);
die "log replaced\n" unless @s && $s[0] == $ARGV[1] && $s[1] == $ARGV[2]
  && S_ISREG($s[2]) && $s[3] == 1 && $s[4] == $<;
while (1) { my $n = sysread($f, my $b, 65536);
  die "log read failed\n" unless defined $n; last unless $n; print $b; }
"""


def pinned_read_command(path: str, device: int | None, inode: int | None) -> str:
    if (
        not os.path.isabs(path)
        or "\0" in path
        or type(device) is not int
        or type(inode) is not int
        or device < 0
        or inode <= 0
    ):
        raise ValueError("No pinned log identity is available for that job.")
    return shlex.join(["/usr/bin/perl", "-e", _PINNED_READER, "--", path, str(device), str(inode)])
