"""Output cap for shell results sent to the model."""

from __future__ import annotations

import re
from dataclasses import dataclass

DEFAULT_OUTPUT_LIMIT = 30_000


def _marker(omitted: int) -> str:
    return f"\n…[{omitted} chars omitted]…\n"


def cap_output(text: str, limit: int = DEFAULT_OUTPUT_LIMIT) -> str:
    """Return ``text`` unchanged if it fits in ``limit`` characters.

    Otherwise keep its head and tail around a marker naming the exact number
    of characters dropped. The result is never longer than ``limit``.
    """
    if len(text) <= limit:
        return text
    if limit <= 0:
        return ""
    # Size the marker for the largest possible omitted count; the real count
    # can only have as many digits or fewer, so the result stays in bounds.
    keep = limit - len(_marker(len(text)))
    if keep < 0:
        return text[:limit]
    head_len = (keep + 1) // 2
    tail_len = keep - head_len
    head = text[:head_len]
    tail = text[len(text) - tail_len:] if tail_len else ""
    return head + _marker(len(text) - head_len - tail_len) + tail


@dataclass(frozen=True)
class SelectedOutput:
    text: str
    omitted_ranges: tuple[tuple[int, int], ...]


_ERROR = re.compile(r"\b(?:[a-z_]*error|failed|traceback|panic|fatal)\b", re.IGNORECASE)
_WARNING = re.compile(r"\bwarning:", re.IGNORECASE)
_LOCATION = re.compile(r"^\S+:\d+(?::\d+)?:")


def _gap(first: int, last: int) -> str:
    return f"\n… [lines {first}–{last} omitted] …\n"


def select_for_model(text: str, cap: int = DEFAULT_OUTPUT_LIMIT) -> SelectedOutput:
    """Select only AFTER redaction and section filtering. Counts LF-delimited lines.

    Head/tail remain present; bounded error/context space is reserved before clipping
    long mandatory lines. Errors get their context next, warnings last.
    Oversized mandatory lines are clipped individually. For a budget too small even
    for one character per mandatory line plus gap markers, only a prefix can fit.
    ``omitted_ranges`` describes completely omitted lines, not partial-line clipping.
    """
    if len(text) <= cap:
        return SelectedOutput(text, ())
    cap = max(0, cap)
    parts = text.split("\n")
    lines = [line + "\n" for line in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    n = len(lines)
    mandatory = sorted(set(range(min(40, n))) | set(range(max(0, n - 120), n)))
    marker_cost = len(_gap(n, n))
    gaps = int(n > len(mandatory))
    if cap < len(mandatory) + gaps * marker_cost:
        prefix = text[:cap]
        first_omitted = prefix.count("\n") + (1 if not prefix or prefix.endswith("\n") else 2)
        ranges = ((first_omitted, n),) if first_omitted <= n else ()
        return SelectedOutput(prefix, ranges)
    selected = {i: lines[i] for i in mandatory}
    used = sum(map(len, selected.values()))
    # Long head/tail lines must not consume the diagnostics' entire budget.
    # Reserve bounded space for non-overlapping error contexts before clipping
    # mandatory lines. No source-sized index set is needed; contexts arrive in order.
    reserve = 0
    reserve_limit = max(0, cap - gaps * marker_cost - len(mandatory)) // 2
    last_context = -1
    for i, line in enumerate(lines):
        if reserve >= reserve_limit:
            break
        error = _ERROR.search(line) is not None
        diagnostic = error or (_WARNING.search(line) is None and _LOCATION.match(line) is not None)
        if diagnostic:
            new = [j for j in range(max(0, i - 2, last_context + 1), min(n, i + 3))
                   if j not in selected]
            if new:
                reserve = min(reserve_limit, reserve + sum(len(lines[j]) for j in new) + 2 * marker_cost)
            last_context = min(n - 1, i + 2)
    if used + gaps * marker_cost + reserve > cap:
        per_line = (cap - gaps * marker_cost - reserve) // len(mandatory)
        selected = {i: cap_output(lines[i], per_line) for i in mandatory}
        # Even a tiny per-line budget must not join distinct source lines.
        selected = {i: (s[:-1] + "\n" if lines[i].endswith("\n") and not s.endswith("\n")
                        else s) for i, s in selected.items()}
        used = sum(map(len, selected.values()))

    def add(indices: range | tuple[int, ...]) -> bool:
        nonlocal used, gaps
        new = {i: lines[i] for i in indices if i not in selected}
        cost, next_gaps = used + sum(map(len, new.values())), gaps
        added: set[int] = set()
        for i in new:
            left = i == 0 or i - 1 in selected or i - 1 in added
            right = i == n - 1 or i + 1 in selected or i + 1 in added
            next_gaps += 1 - int(left) - int(right)
            added.add(i)
        if cost + next_gaps * marker_cost > cap:
            return False
        selected.update(new)
        used, gaps = cost, next_gaps
        return True

    for priority in ("error", "warning"):
        for i, line in enumerate(lines):
            error = _ERROR.search(line) is not None
            warning = _WARNING.search(line) is not None
            matches = ((error or (not warning and _LOCATION.match(line) is not None))
                       if priority == "error" else warning and not error)
            if matches and not add(range(max(0, i - 2), min(n, i + 3))):
                add((i,))

    rendered: list[str] = []
    omitted: list[tuple[int, int]] = []
    previous = -1
    for i, line in sorted(selected.items()):
        if i > previous + 1:
            omitted.append((previous + 2, i))
            rendered.append(_gap(previous + 2, i))
        rendered.append(line)
        previous = i
    if previous < n - 1:
        omitted.append((previous + 2, n))
        rendered.append(_gap(previous + 2, n))
    return SelectedOutput("".join(rendered), tuple(omitted))
