"""Facts about a shell command line that the classifier doesn't report.

The classifier (S1) decides read-only vs risky and is used as-is. The ``shell`` tool also
needs:

* the simple commands of the line (from the classifier's own lexer, so both agree);
* the programs it would look up through PATH (Ruling 58);
* the argv of a sudo command, which the app executes WITHOUT a shell (Ruling 47);
* whether it opens apps or files (the sandbox re-allows LaunchServices only for an
  approved ``open``, Ruling 27);
* the ``.git`` paths a repository-creating git command writes, which the sandbox denies
  unless an approved run re-allows them (Rulings 48 / 57).

Getting any of these wrong fails closed: a missed write path makes the sandbox deny the
write; anything unparseable gets a card or a refusal.
"""

from __future__ import annotations

import bisect
import functools
import os
import re
import shlex
import stat
import subprocess
import tempfile
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import (
    PROGRAM_FOLDER_REFUSAL,
    is_broad_folder,
    refused_grant_root,
    _ASSIGN_RE,
    _OPS,
    _ParseError,
    _scan,
    _segments,
    _tokenize,
)

# Programs that run the next word(s) as another program.
_WRAPPERS = frozenset({
    "nohup", "time", "nice", "timeout", "gtimeout", "command", "builtin", "caffeinate",
    "stdbuf", "xargs", "env", "sudo", "exec", "doas",
})

# A sudo command reaches the app as argv and is executed with no shell, so nothing a
# shell would expand or interpret may appear in it (Ruling 47), nor (Ruling 82a, the
# app's rule) a C1 control, a bidi control or a line/paragraph separator.
_SUDO_FORBIDDEN = re.compile(
    "[|;&<>()$`*?\\[\\]{}~!#\\\\\n\r\t\x00-\x08\x0b-\x1f\x7f-\x9f"
    "\u200e\u200f\u202a-\u202e\u2066-\u2069\u2028\u2029]")
SUDO_SPLIT_REFUSAL = (
    "sudo runs only one simple command, executed directly without a shell: no pipes, "
    "';', '&&', '||', '&', redirections, $ or backtick substitutions, globs, '~', "
    "backslashes, comments or newlines. Split the work into separate commands, run only "
    "the part that needs root with sudo, and use absolute paths."
)
SUDO_OPTION_REFUSAL = (
    "sudo options aren't supported (the app always runs `sudo -k -- <command>`). "
    "Use `sudo <program> <arguments>`."
)
SUDO_FORM_REFUSAL = "Start the command with sudo and name the program to run, e.g. `sudo ls /var/root`."


def simple_commands(command: str) -> list[list[str]] | None:
    """Words of each simple command, leading ``VAR=value`` words dropped; None if unparseable."""
    scan = _scan(command)
    if scan.unterminated:
        return None
    try:
        segments, _ = _segments(_tokenize(scan.text))
    except (ValueError, _ParseError):
        return None
    out: list[list[str]] = []
    for segment in segments:
        words = list(segment.words)
        while words and _ASSIGN_RE.match(words[0]):
            words.pop(0)
        if words:
            out.append(words)
    return out


#: Ruling 82b: programs that detach a process from the command that started it.
_DETACHERS = frozenset({"nohup", "setsid", "disown"})
#: Wrappers that run the next word as the program (a detacher may follow them).
_PREFIX_WRAPPERS = frozenset({"env", "time", "nice", "command", "builtin", "exec", "caffeinate",
                              "stdbuf"})

# --- Ruling 85d: reading a command for job control the way the app's bash 3.2 does -------
#
# The check may over-refuse, but it must never miss a job that outlives the command. So the
# reader follows bash 3.2's own rules where it can, and whatever it can't follow is decided
# by a raw scan that can only over-refuse.


class _Unparsed(Exception):
    """Text the job reader can't follow the way bash 3.2 does."""


_WORD, _OP = "word", "op"
_QUOTED = 1  # word flag: quoting or a backslash in it (so not a reserved word)
_RISKY = 2  # word flag: an expansion that can end the rest of the list (bash exits it on error)


@dataclass
class _Found:
    """What a scan met: the bodies of command substitutions (each runs as its own command),
    and whether an expansion can fail (``${x:?}``, ``$((1/0))``, ``$$``)."""

    subs: list[str] = field(default_factory=list)
    risky: bool = False


_GROUP_SPECIALS = {
    '"': re.compile(r'[\\"$`]'),
    "`": re.compile(r"[\\`$]"),
    ")": re.compile(r"""[\\()'"`$#]"""),
    "}": re.compile(r"""[\\}'"`$]"""),
    "]": re.compile(r"""[\\\[\]'"`$]"""),
}
_GROUP_OPENERS = {")": "(", "]": "["}
#: Parameter expansions that can't fail without ``set -u`` (a shell changer, below).
_PLAIN_PARAM = re.compile(r"\$\{#?[A-Za-z_][A-Za-z0-9_]*(?:\[[@*]\])?(?::?[-+][^}]*)?\}")


def _group(s: str, i: int, close: str, found: _Found | None, *, comments: bool = False,
           ansi: bool = False) -> int:
    """bash 3.2's ``parse_matched_pair``: ``s[i:]`` follows an opener; the index after its
    closer. Quotes, backticks, ``$(``, ``${`` and ``$[`` nest; a ``#`` after a blank starts a
    comment only in a command group read with ``comments``. Command substitutions met on
    the way (but not inside another one) go to ``found.subs``."""
    n = len(s)
    if close == "'":
        if not ansi:
            end = s.find("'", i)
            if end < 0:
                raise _Unparsed
            return end + 1
        while i < n:  # $'…': a backslash escapes the next character
            if s[i] == "'":
                return i + 1
            i += 2 if s[i] == "\\" else 1
        raise _Unparsed
    specials, opener = _GROUP_SPECIALS[close], _GROUP_OPENERS.get(close)
    start, depth, dollar_at = i, 1, -2
    while True:
        m = specials.search(s, i)
        if m is None:
            raise _Unparsed
        j = m.start()
        ch = s[j]
        if ch == "#":
            i = j + 1
            if comments and (j == start or s[j - 1] in " \t\n"):
                end = s.find("\n", j)
                if end < 0:
                    raise _Unparsed
                i = end + 1
        elif ch == "\\":
            i = j + 2
        elif ch == close:
            depth -= 1
            if depth == 0:
                return j + 1
            i = j + 1
        elif ch == opener:
            depth += 1
            i = j + 1
        elif ch == "$":
            if j + 1 < n and s[j + 1] in "({[":
                i = _dollar(s, j, found, comments=None if close == '"' else True)
            else:
                dollar_at, i = j, j + 1
        elif ch == "`":
            end = _group_end(s, j + 1, "`")
            if found is not None:
                found.subs.append(_unbackslash(s[j + 1:end - 1]))
            i = end
        elif found is None:  # a quote inside a grouping construct
            i = _group_end(s, j + 1, ch, ansi=ch == "'" and dollar_at == j - 1)
        else:
            i = _group(s, j + 1, ch, found, ansi=ch == "'" and dollar_at == j - 1)


@functools.lru_cache(maxsize=4096)
def _group_end(s: str, i: int, close: str, comments: bool = False, ansi: bool = False) -> int:
    """``_group`` with nothing to record, remembered: ``_command_end`` reads a group twice,
    and without this every nested group would be read 2**depth times."""
    return _group(s, i, close, None, comments=comments, ansi=ansi)


def _command_end(s: str, i: int, comments: bool | None) -> int:
    """The index after the ``)`` of a command group whose text starts at ``s[i]``.
    ``comments`` None: bash matches it without ``#`` comments and runs it with them (a
    ``$(…)`` in double quotes or a here-document, a ``<(…)``), so the two must agree."""
    if comments is not None:
        return _group_end(s, i, ")", comments)
    end = _group_end(s, i, ")")
    if _group_end(s, i, ")", True) != end:
        raise _Unparsed
    return end


def _dollar(s: str, i: int, found: _Found | None, *, comments: bool | None) -> int:
    """``$(``, ``${`` or ``$[`` at ``s[i]``: the index after the construct."""
    kind = s[i + 1]
    if kind == "{":
        end = _group(s, i + 2, "}", found) if found is not None else _group_end(s, i + 2, "}")
        if found is not None and not _PLAIN_PARAM.fullmatch(s, i, end):
            found.risky = True
        return end
    if kind == "[":  # $[…]: arithmetic
        end = _group(s, i + 2, "]", found) if found is not None else _group_end(s, i + 2, "]")
        if found is not None:
            found.risky = True
        return end
    end = _command_end(s, i + 2, comments)
    body = s[i + 2:end - 1]
    if body.startswith("(") and body.endswith(")"):
        # bash's own test: $((…)) is arithmetic. It isn't run; what it expands is.
        if found is not None:
            found.risky = True
            _group(s, i + 2, ")", found, comments=bool(comments))
    elif found is not None:
        found.subs.append(body)
    return end


def _unbackslash(text: str) -> str:
    """The command inside backticks: ``\\\\``, ``\\``` and ``\\$`` lose their backslash."""
    return re.sub(r"\\([\\`$])", r"\1", text)


_HEREDOC_SPECIALS = re.compile(r"[\\$`]")


def _heredoc_expansions(body: str, found: _Found) -> None:
    """A here-document whose delimiter is unquoted expands ``$`` and backticks in its body."""
    i = 0
    while (m := _HEREDOC_SPECIALS.search(body, i)) is not None:
        j = m.start()
        if body[j] == "\\":
            i = j + 2
            continue
        found.risky = True
        if body[j] == "`":
            end = _group(body, j + 1, "`", None)
            found.subs.append(_unbackslash(body[j + 1:end - 1]))
            i = end
        elif body.startswith(("$(", "${", "$["), j):
            i = _dollar(body, j, found, comments=None)
        else:
            i = j + 1


@dataclass
class _Lexed:
    items: list[tuple[str, str, int]]  # (_WORD or _OP, text, flags)
    subs: list[str]  # command substitution bodies, each read as a command of its own


_CONTINUES = frozenset({"|", "|&", "&&", "||"})  # a newline after one of these is a blank


def _lex(command: str) -> _Lexed:
    """Words and unquoted operators of ``command``, following bash 3.2's token rules (Rulings
    82b addendum, 85d). Single, double and ``$'…'`` quotes and backslashes are honoured; a
    ``#`` that starts a word comments out the rest of its line; a here-document body is
    skipped to its delimiter line (its ``$(…)`` still run when the delimiter is unquoted);
    ``$((…))``, ``((…))``, ``$[…]`` and ``${…}`` are parts of one word, so a ``<<`` in them
    is never a here-document; ``$(…)``, backticks and ``<(…)`` are commands of their own.
    A newline is the operator ``"\\n"``. Raises _Unparsed for what it can't follow."""
    items: list[tuple[str, str, int]] = []
    found = _Found()  # the substitutions of every word; ``risky`` is per word
    word: list[str] = []
    started = quoted = False
    heredoc_next: bool | None = None  # after << / <<-: the next word is a delimiter (strip tabs?)
    heredocs: list[tuple[str, bool, int]] = []  # (delimiter, strip tabs, item index; -1: quoted)
    i, n = 0, len(command)

    def flush() -> None:
        nonlocal started, quoted, heredoc_next
        if word or started:
            text = "".join(word)
            if heredoc_next is not None:
                heredocs.append((text, heredoc_next, -1 if quoted else len(items)))
                heredoc_next = None
            items.append((_WORD, text, (_QUOTED if quoted else 0) | (_RISKY if found.risky else 0)))
        word.clear()
        started = quoted = found.risky = False

    def skip_bodies(at: int) -> int:
        """The index after the bodies of the pending here-documents that start at ``at``."""
        for delimiter, strip_tabs, index in heredocs:
            body_start = body_end = at
            while at < n:
                end = command.find("\n", at)
                line = command[at:] if end < 0 else command[at:end]
                body_end, at = at, n if end < 0 else end + 1
                if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                    break
            else:
                body_end = n  # no delimiter line: bash reads the body to the end, too
            if index >= 0:
                body = _Found()
                _heredoc_expansions(command[body_start:body_end], body)
                found.subs.extend(body.subs)
                if body.risky:
                    kind, text, flags = items[index]
                    items[index] = (kind, text, flags | _RISKY)
        heredocs.clear()
        return at

    while i < n:
        c = command[i]
        nxt = command[i + 1] if i + 1 < n else ""
        if c == "\\":
            if nxt and nxt != "\n":
                word.append(nxt)
                started = quoted = True
            i += 2
        elif c == "$" and nxt == "'":
            end = _group(command, i + 2, "'", None, ansi=True)
            word.append(command[i + 2:end - 1])
            started = quoted = True
            i = end
        elif c == "$" and nxt and nxt in "({[":
            end = _dollar(command, i, found, comments=True)
            word.append(command[i:end])
            started, i = True, end
        elif c == "$" and nxt == "$":  # $$, the shell's own pid (kill $$)
            found.risky = True
            word.append(c)
            started, i = True, i + 1
        elif c == "`":
            end = _group(command, i + 1, "`", None)
            found.subs.append(_unbackslash(command[i + 1:end - 1]))
            word.append(command[i:end])
            started, i = True, end
        elif c in "'\"":
            end = _group(command, i + 1, c, found if c == '"' else None)
            word.append(command[i + 1:end - 1])
            started = quoted = True
            i = end
        elif c == "#" and not word and not started:
            end = command.find("\n", i)  # a comment: up to (not including) the newline
            i = n if end < 0 else end
        elif c == "(" and nxt == "(" and not started and _arith_command_end(command, i) > 0:
            end = _arith_command_end(command, i)
            _group(command, i + 2, ")", found)
            found.risky = True
            word.append(command[i:end])
            started, i = True, end
        elif c in "<>" and nxt == "(":  # <(…) / >(…): process substitution, part of the word
            end = _command_end(command, i + 2, None)
            found.subs.append(command[i + 2:end - 1])
            word.append(command[i:end])
            started, i = True, end
        elif c in " \t":
            flush()
            i += 1
        elif c == "\n":
            flush()
            heredoc_next = None  # `<<` with no word before the newline: a syntax error
            if not (items and items[-1][0] == _OP and items[-1][1] in _CONTINUES):
                items.append((_OP, "\n", 0))
            i = skip_bodies(i + 1)
        elif c in ";&|<>()":
            if (c in "<>" and word and not quoted and heredoc_next is None
                    and "".join(word).isdigit()):
                word.clear()  # an fd number (`2>/dev/null`), not a word of the command
                started = False
            flush()
            op = next(o for o in _OPS if command.startswith(o, i))
            items.append((_OP, op, 0))
            i += len(op)
            if op == "<<":
                strip_tabs = command.startswith("-", i)
                i += 1 if strip_tabs else 0
                heredoc_next = strip_tabs
        else:
            word.append(c)
            started = True
            i += 1
    flush()
    return _Lexed(items, found.subs)


def _arith_command_end(s: str, i: int) -> int:
    """``((`` at ``s[i]``: the index after ``((…))`` when bash 3.2 reads it as an arithmetic
    command (``parse_arith_cmd``), else -1 (two subshell parens)."""
    end = _group(s, i + 2, ")", None)
    return end + 1 if s.startswith(")", end) else -1


_SEPARATOR_OPS = frozenset({"\n", ";", "&", "&&", "||", "|", "|&", ";;", ";&", ";;&"})
_PIPES = frozenset({"|", "|&"})
#: bash refuses these after an empty command (a syntax error: nothing on that line runs).
_NEEDS_COMMAND = frozenset({";", "&", "&&", "||", "|", "|&"})
_OPENING = {"if": "if", "while": "loop", "until": "loop", "for": "loop", "select": "loop",
            "case": "case", "{": "{"}
_MIDDLE = {"then": "if", "elif": "if", "else": "if", "do": "loop"}
_CLOSING = {"fi": "if", "done": "loop", "esac": "case", "}": "{"}
#: Commands that can end the rest of a list (or the shell) before a later ``wait`` runs.
_LIST_ENDERS = frozenset({"exit", "exec", "return", "break", "continue", "kill", "pkill",
                          "killall", "logout", "suspend", "let", "[["})
#: Builtins that change how later commands behave (errexit, aliases, a ``wait`` function,
#: read-only variables, traps): with one anywhere, no ``wait`` is trusted.
_SHELL_CHANGERS = frozenset({"set", "shopt", "enable", "alias", "unalias", "readonly",
                             "declare", "typeset", "local", "trap", "source", ".", "eval",
                             "function"})
#: bash's own read-only variables: assigning one ends the list.
_READONLY_VARS = frozenset({"SHELLOPTS", "BASHOPTS", "EUID", "UID", "PPID", "BASH_VERSINFO"})


@dataclass(eq=False)
class _Frame:
    """An open compound command: ``(``, ``{``, ``if``, ``loop`` or ``case``."""

    kind: str
    parent: _Frame | None
    unwaitable: bool  # runs in a subshell (a ``(…)``, piped, or backgrounded as a whole)
    state: str = ""  # case: "head", "pattern" or "body"
    patterns: bool = False  # case: this arm has a pattern word


def _leading(words: Sequence[str]) -> list[str]:
    """The program names a simple command starts with: assignments dropped, wrappers followed."""
    out: list[str] = []
    for word in words:
        if _ASSIGN_RE.match(word):
            continue
        name = _base(word)
        out.append(name)
        if name not in _PREFIX_WRAPPERS:
            break
    return out


def _assigns_readonly(word: str) -> bool:
    name = re.split(r"[\[+=]", word, maxsplit=1)[0]
    return bool(_ASSIGN_RE.match(word)) and name in _READONLY_VARS


def _jobs_outlive(items: list[tuple[str, str, int]]) -> bool:
    """Ruling 82b / 85d over the items of one command (not its substitutions): True when a
    job (a pipeline ended by ``&``, or a nohup/setsid/disown command) may outlive it.

    A job is excused only by a ``wait`` it surely reaches: a bare ``wait`` command at the top
    level, after the job in the same list (the same line, as bash reads and runs it: a syntax
    error anywhere in it stops all of it), run unconditionally (after ``;`` or ``&``, not in a
    pipeline), with no command in that list that can end it early and no shell changer
    anywhere. The job must be in the shell's own job table: not inside ``( )``, a pipeline or
    a compound that is itself backgrounded, and not disowned. Anything the walk can't follow
    excuses nothing."""
    stack: list[_Frame] = []
    frames: list[_Frame] = []  # every frame, parents first
    jobs: list[tuple[int, int, _Frame | None, bool]] = []  # (at, list, frame, wait may excuse)
    waits: list[tuple[int, int]] = []  # (at, list)
    enders: list[int] = []  # where a command that can end its list early ends
    list_starts = [0]
    confused = changed = target = risky = False
    words: list[tuple[str, int]] = []  # the current simple command (no keywords, no targets)
    has_tokens = False  # the current command has a word, a redirection or a closer
    closed: _Frame | None = None  # the compound the current command closed
    andor_closed: list[list[_Frame]] = [[]]  # per open frame: compounds closed in its and-or list
    prev_sep: str | None = None  # the separator before the current command (None: list start)
    skip = 0

    def end_command(sep: str | None, at: int) -> None:
        nonlocal changed, risky
        texts = [text for text, _ in words]
        lead = set(_leading(texts))
        list_no = len(list_starts) - 1
        if "disown" in lead or sep == "&" or _DETACHERS & lead:
            jobs.append((at, list_no, stack[-1] if stack else None, "disown" not in lead))
        if lead & _SHELL_CHANGERS:
            changed = True
        if (lead & _LIST_ENDERS or risky or any(flags & _RISKY for _, flags in words)
                or any(_assigns_readonly(text) for text in texts)):
            enders.append(at)
        risky = False
        if (texts == ["wait"] and not stack and prev_sep in (";", "&")
                and sep in (None, "\n", ";", "&&", "||")):
            waits.append((at, list_no))

    def push(kind: str, unwaitable: bool) -> _Frame:
        frame = _Frame(kind, stack[-1] if stack else None, unwaitable)
        stack.append(frame)
        frames.append(frame)
        andor_closed.append([])
        return frame

    def pop() -> _Frame:
        frame = stack.pop()
        andor_closed.pop()
        andor_closed[-1].append(frame)
        return frame

    for index, (kind, text, flags) in enumerate(items):
        if skip:
            skip -= 1
            continue
        top = stack[-1] if stack else None
        in_case_head = top is not None and top.kind == "case" and top.state != "body"
        if kind == _WORD:
            if target:  # a redirection's target (or a here-document delimiter)
                target = False
                risky = risky or bool(flags & _RISKY)
                continue
            if in_case_head:
                assert top is not None
                if top.state == "head":
                    if text == "in" and not flags & _QUOTED:
                        top.state = "pattern"
                elif text == "esac" and not flags & _QUOTED and not top.patterns:
                    closed, has_tokens = pop(), True
                else:
                    top.patterns = True
                continue
            if closed is not None:
                confused = True  # a word after `}`, `fi`, `done`, `esac` or `)`: bash refuses
            keyword = "" if flags & _QUOTED or has_tokens else text
            if keyword in _OPENING:
                frame = push(_OPENING[keyword], prev_sep in _PIPES)
                if keyword in ("for", "select", "case"):
                    has_tokens = True  # a header follows, not a command
                    frame.state = "head" if keyword == "case" else ""
            elif keyword in _MIDDLE:
                if top is None or top.kind != _MIDDLE[keyword]:
                    confused = True
            elif keyword in _CLOSING:
                if top is None or top.kind != _CLOSING[keyword]:
                    confused = True
                else:
                    closed = pop()
                has_tokens = True
            elif keyword in ("!", "time"):
                pass
            elif keyword == "function":
                changed = True
            else:
                words.append((text, flags))
                has_tokens = True
            continue
        # an operator
        if target:
            confused, target = True, False  # a redirection with no target
        if in_case_head:
            assert top is not None
            if top.state == "pattern" and text == ")":
                top.state, top.patterns, prev_sep = "body", False, ";"
                words, has_tokens = [], False
            elif not (text == "\n" or (top.state == "pattern" and text in ("(", "|"))):
                confused = True
            continue
        if text == "(":
            if (len(words) == 1 and closed is None and index + 1 < len(items)
                    and items[index + 1][:2] == (_OP, ")")):
                changed, skip = True, 1  # name(): a function definition; its body follows
                words, has_tokens = [], False
            elif has_tokens:
                confused = True
            else:
                push("(", True)
            continue
        if text == ")":
            end_command(")", index)
            if top is not None and top.kind == "(":
                closed = pop()
            else:
                confused = True
            words, has_tokens = [], True
            continue
        if text in _SEPARATOR_OPS:
            if text in _NEEDS_COMMAND and not has_tokens:
                confused = True
            end_command(text, index)
            if text == "&":
                for frame in andor_closed[-1]:
                    frame.unwaitable = True  # a compound backgrounded as a whole: a subshell
            if text in _PIPES and closed is not None:
                closed.unwaitable = True
            if text not in _CONTINUES:
                andor_closed[-1].clear()
            if text in (";;", ";&", ";;&"):
                if top is None or top.kind != "case" or text != ";;":
                    confused = True  # bash 3.2 has no ;& or ;;&
                else:
                    top.state, top.patterns = "pattern", False
            if text == "\n" and not stack:
                list_starts.append(index + 1)
            words, has_tokens, closed, prev_sep = [], False, None, text
            continue
        target = has_tokens = True  # a redirection
    if target or stack:
        confused = True
    end_command(None, len(items))

    if not jobs:
        return False
    if confused or changed:
        return True
    for frame in frames:  # a frame inside an unwaitable one is unwaitable too
        frame.unwaitable = frame.unwaitable or bool(frame.parent and frame.parent.unwaitable)
    first_ender: dict[int, int] = {}
    for end in enders:
        first_ender.setdefault(bisect.bisect_right(list_starts, end) - 1, end)
    last_wait: dict[int, int] = {}  # per list: the last wait no earlier command can skip
    for wait_at, list_no in waits:
        if first_ender.get(list_no, wait_at + 1) > wait_at:
            last_wait[list_no] = wait_at
    return any(not may_wait or (frame is not None and frame.unwaitable)
               or last_wait.get(list_no, -1) < at
               for at, list_no, frame, may_wait in jobs)


_JOB_AMPERSAND = re.compile(r"[<>|]&|&[&>]|&")
_DETACHER_WORD = re.compile(r"\b(?:nohup|setsid|disown)\b")
_MAX_NESTING = 64


def _raw_job_control(text: str) -> bool:
    """Ruling 85d fallback for text the reader can't follow: any ``&`` that isn't part of
    ``&&``, ``&>``, ``>&``, ``<&`` or ``|&``, and any nohup/setsid/disown, counts as job
    control. It can only over-refuse."""
    if any(m.group() == "&" for m in _JOB_AMPERSAND.finditer(text)):
        return True
    return bool(_DETACHER_WORD.search(text)
                or _DETACHER_WORD.search(re.sub(r"[\\'\"]", "", text)))


def _leaves(text: str, depth: int) -> bool:
    if depth > _MAX_NESTING:
        return _raw_job_control(text)
    try:
        lexed = _lex(text)
    except _Unparsed:
        return _raw_job_control(text)
    return _jobs_outlive(lexed.items) or any(_leaves(sub, depth + 1) for sub in lexed.subs)


def leaves_background_processes(command: str) -> bool:
    """Ruling 82b: ``command`` ends a pipeline with ``&`` (job control, not ``&&``) or runs
    nohup/setsid/disown, and no ``wait`` surely waits for it. A foreground run kills what is
    left in its process group when it ends, so such a server or watcher would be reported
    started and already be dead.

    Ruling 85d: this may over-refuse but never misses a real job. The command is read the
    way bash 3.2 reads it (``_lex``), each ``$(…)``, backtick and ``<(…)`` as a command of its
    own; text that can't be read that way gets a raw scan (``_raw_job_control``); and
    ``wait`` excuses a job only as ``_jobs_outlive`` says."""
    try:
        return _leaves(command, 0)
    except RecursionError:
        return _raw_job_control(command)
    finally:
        _group_end.cache_clear()  # don't keep the command's text alive


def path_folder_grant(
    paths: Sequence[str], *, home: Path | str, base_path: str
) -> str | None:
    """Ruling 77j (M2): the refusal when a write grant lies in a folder on the shell's base
    PATH (a program the owner runs could be replaced), else None. The app refuses the same
    grants (``ShellSession.refusedGrantRoot`` with its base PATH)."""
    folders = [d for d in base_path.split(":") if d.startswith("/")]
    for path in paths:
        if refused_grant_root(path, home, path_dirs=folders) is not None:
            return PROGRAM_FOLDER_REFUSAL.format(path=path)
    return None


def _base(word: str) -> str:
    return os.path.basename(word).lower()


def program_candidates(commands: Sequence[Sequence[str]]) -> list[str]:
    """Words that may be looked up as programs: each command's first word, and every
    later non-option word after a wrapper such as ``env``, ``xargs`` or ``nohup``
    (a superset, which only ever adds a card)."""
    names: list[str] = []
    for words in commands:
        if not words:
            continue
        first = words[0]
        if _base(first) in _WRAPPERS:
            names.extend(
                w for w in words[1:] if w and not w.startswith("-") and not _ASSIGN_RE.match(w)
            )
        else:
            names.append(first)
    return list(dict.fromkeys(names))


# Wrapper → (options that take a value, positionals before the wrapped program).
_UNWRAP: dict[str, tuple[frozenset[str], int]] = {
    "nohup": (frozenset(), 0),
    "time": (frozenset({"-f", "-o"}), 0),
    "nice": (frozenset({"-n", "--adjustment"}), 0),
    "timeout": (frozenset({"-s", "-k", "--signal", "--kill-after"}), 1),
    "gtimeout": (frozenset({"-s", "-k", "--signal", "--kill-after"}), 1),
    "command": (frozenset(), 0),
    "builtin": (frozenset(), 0),
    "exec": (frozenset({"-a"}), 0),
    "caffeinate": (frozenset({"-t", "-w"}), 0),
    "stdbuf": (frozenset({"-i", "-o", "-e"}), 0),
    "xargs": (frozenset({"-E", "-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s", "-d", "-a"}), 0),
    "env": (frozenset({"-u", "--unset", "-P", "-S", "--split-string", "-C", "--chdir"}), 0),
    "sudo": (frozenset({"-u", "-g", "-h", "-p", "-C", "-D", "-r", "-t", "-U", "-T", "-R",
                        "--user", "--group", "--host", "--prompt", "--close-from",
                        "--chdir", "--role", "--type", "--other-user", "--command-timeout",
                        "--login-class", "--chroot"}), 0),
}


def unwrap(words: Sequence[str]) -> list[str]:
    """The argv of the program a command really runs, past wrappers such as ``env``,
    ``nohup``, ``timeout 5`` or ``sudo -u x`` (their options and their values skipped).
    Empty when nothing runs (``command -v x`` only prints a path)."""
    argv = list(words)
    for _ in range(8):
        if not argv:
            return []
        name = _base(argv[0])
        spec = _UNWRAP.get(name)
        if spec is None:
            return argv
        value_opts, skip = spec
        i = 1
        while i < len(argv) and argv[i].startswith("-") and argv[i] != "-":
            option = argv[i]
            if option == "--":
                i += 1
                break
            if name == "command" and option in ("-v", "-V"):
                return []
            i += 2 if option.split("=", 1)[0] in value_opts and "=" not in option else 1
        if name == "env":
            while i < len(argv) and _ASSIGN_RE.match(argv[i]):
                i += 1
        argv = argv[i + skip:]
    return argv


def opens_app(commands: Sequence[Sequence[str]]) -> bool:
    """True if any command's program (after unwrapping) is ``open``."""
    for words in commands:
        argv = unwrap(words)
        if argv and _base(argv[0]) == "open":
            return True
    return False


def sudo_argv(command: str) -> tuple[tuple[str, ...] | None, str | None]:
    """``(("sudo", "-k", program, *args), None)`` or ``(None, refusal)``.

    The app checks ``argv[:2] == ["sudo", "-k"]`` and executes
    ``/usr/bin/sudo -k -- argv[2:]`` directly, so the card shows exactly what runs.
    """
    if _SUDO_FORBIDDEN.search(command):
        return None, SUDO_SPLIT_REFUSAL
    try:
        words = shlex.split(command, posix=True)
    except ValueError:
        return None, SUDO_SPLIT_REFUSAL
    if not words or words[0] not in ("sudo", "/usr/bin/sudo"):
        return None, SUDO_FORM_REFUSAL
    rest = words[1:]
    while rest and rest[0] == "-k":
        rest = rest[1:]
    if rest and rest[0] == "--":
        rest = rest[1:]
    if not rest:
        return None, SUDO_FORM_REFUSAL
    if rest[0].startswith("-"):
        return None, SUDO_OPTION_REFUSAL
    if _ASSIGN_RE.match(rest[0]):
        return None, SUDO_FORM_REFUSAL
    return ("sudo", "-k", *rest), None


# ---------------------------------------------------------------------------
# Repository creation (Rulings 48 / 57)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class RepoWrites:
    """``.git`` paths a command creates or rewrites, which the sandbox denies by default."""

    paths: tuple[str, ...] = ()
    # A git command whose repository couldn't be worked out (unknown cwd, --git-dir):
    # it gets an ordinary card, and the sandbox keeps its protected writes blocked.
    undetermined: str | None = None
    creates: bool = False  # init / clone / worktree add / submodule add, update --init
    configures: bool = False  # writes the repository's git config (Ruling 60)


_GIT_GLOBAL_VALUE = frozenset({"-c", "--exec-path", "--namespace", "--config-env",
                               "--super-prefix", "--list-cmds", "--attr-source"})
_INIT_VALUE = frozenset({"-b", "--initial-branch", "--template", "--separate-git-dir",
                         "--object-format", "--ref-format"})
_CLONE_VALUE = frozenset({
    "-o", "--origin", "-b", "--branch", "-u", "--upload-pack", "--reference",
    "--reference-if-able", "--separate-git-dir", "--depth", "--shallow-since",
    "--shallow-exclude", "-c", "--config", "--template", "-j", "--jobs", "--filter",
    "--server-option", "--bundle-uri", "--ref-format", "--revision",
})
_WORKTREE_ADD_VALUE = frozenset({"-b", "-B", "--reason"})
_SUBMODULE_ADD_VALUE = frozenset({"-b", "--branch", "--name", "--reference", "--depth"})
_SUBMODULE_UPDATE_VALUE = frozenset({"--reference", "--depth", "-j", "--jobs", "--filter"})
# `remote prune` and `remote set-head` write refs only, not config.
_REMOTE_WRITES = frozenset({"add", "set-url", "rename", "remove", "rm", "set-branches"})
_MAINTENANCE_WRITES = frozenset({"register", "start"})
_SUBMODULE_CONFIG_WRITES = frozenset({"init", "sync", "deinit", "set-url"})
_BRANCH_REWRITES = frozenset({
    "-m", "-M", "-c", "-C", "-d", "-D", "--delete", "--move", "--copy",
    "-u", "--set-upstream-to", "--unset-upstream", "--edit-description",
})
_BRANCH_LIST = frozenset({
    "-l", "--list", "-a", "--all", "-r", "--remotes", "--contains", "--no-contains",
    "--merged", "--no-merged", "--points-at", "--format", "--sort", "-v", "--verbose",
    "--show-current", "--column", "--no-column",
})
_CHECKOUT_CREATE = frozenset({"-b", "-B"})
_CHECKOUT_NO_GUESS = frozenset({"--", "--detach", "--no-guess", "--orphan", "-p", "--patch",
                                "--pathspec-from-file"})
_SWITCH_CREATE = frozenset({"-c", "-C", "--create", "--force-create"})
_SWITCH_NO_GUESS = frozenset({"--detach", "-d", "--no-guess", "--orphan"})
_CONFIG_VALUE = frozenset({"-f", "--file", "--blob", "--type", "--default", "--comment",
                           "--value", "--url"})
_CONFIG_OTHER_SCOPES = frozenset({"--global", "--system", "--blob"})
_CONFIG_READ_SUBS = frozenset({"get", "list"})
_CONFIG_WRITE_SUBS = frozenset({"set", "unset", "rename-section", "remove-section", "edit"})
_CONFIG_WRITE_FLAGS = frozenset({"--unset", "--unset-all", "--add", "--replace-all",
                                 "--rename-section", "--remove-section", "--edit", "-e"})
_CONFIG_READ_FLAGS = frozenset({"--get", "--get-all", "--get-regexp", "--get-urlmatch",
                                "--list", "-l", "--get-color", "--get-colorbool"})
_CREATING = frozenset({"git init", "git clone", "git worktree add", "git submodule add",
                       "git submodule update --init"})
_GITMODULES_PATH_RE = re.compile(r"^\s*path\s*=\s*(.+?)\s*$", re.MULTILINE)


def _positionals(args: Sequence[str], value_opts: frozenset[str]) -> tuple[list[str], set[str]]:
    """(positionals, flags seen) for a git subcommand's arguments."""
    positionals: list[str] = []
    flags: set[str] = set()
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--":
            positionals.extend(args[i + 1:])
            break
        if arg.startswith("-") and arg != "-":
            name = arg.split("=", 1)[0]
            flags.add(name)
            if "=" not in arg and name in value_opts:
                i += 1
        else:
            positionals.append(arg)
        i += 1
    return positionals, flags


def _humanish(repo: str) -> str:
    name = repo.rstrip("/")
    if name.endswith("/.git"):
        name = name[: -len("/.git")]
    name = re.split(r"[/:]", name)[-1]
    if name.endswith(".git"):
        name = name[:-4]
    return name or "repo"


def _git_dir(start: Path, *, own: bool = False) -> Path | None:
    """The common git directory of the repository containing ``start``: the nearest
    ``.git`` folder, or where a ``.git`` file's ``gitdir:`` points; for a linked worktree
    the main repository's git directory (its ``commondir``). With ``own``, the worktree's
    own git directory instead (where HEAD and info/ live)."""
    for folder in (start, *start.parents):
        dot = folder / ".git"
        if dot.is_dir():
            return dot
        if dot.is_file():
            try:
                text = dot.read_text(encoding="utf-8", errors="replace")[:4096]
            except OSError:
                return None
            match = re.match(r"gitdir:\s*(.+)", text.strip())
            if not match:
                return None
            target = Path(match.group(1).strip())
            target = _lexical(target if target.is_absolute() else folder / target)
            if own:
                return target
            try:
                common = (target / "commondir").read_text(encoding="utf-8").strip()
            except OSError:
                common = ""
            if common:
                return _lexical(Path(common) if os.path.isabs(common) else target / common)
            if target.parent.name == "worktrees":
                return target.parent.parent
            return target
    return None


def _lexical(path: Path) -> Path:
    return Path(os.path.normpath(str(path)))


def _git_argv(words: Sequence[str]) -> list[str] | None:
    """The git argv inside ``words`` (possibly behind wrappers), else None."""
    for index, word in enumerate(words):
        if _base(word) == "git":
            before = words[:index]
            if all(_base(w) in _WRAPPERS or w.startswith("-") or w.isdigit()
                   or _ASSIGN_RE.match(w) for w in before):
                return list(words[index:])
            return None
    return None


def repo_creation_writes(
    commands: Sequence[Sequence[str]], *, cwd: str | Path, home: str | Path
) -> RepoWrites:
    """Protected git paths a command writes, following literal ``cd`` between commands:
    ``<dest>/.git`` for ``git init``/``clone``/``worktree add``/``submodule add``/
    ``submodule update --init`` (Rulings 48/57), and ``<gitdir>/config`` for every git
    command that writes the repository's config (Ruling 60)."""
    current: Path | None = _lexical(Path(cwd))
    paths: list[str] = []
    creates = configures = False
    undetermined: str | None = None
    for words in commands:
        name = _base(words[0])
        if name == "cd":
            current = _cd(current, words[1:], Path(home))
            continue
        if name in ("pushd", "popd"):
            current = None
            continue
        argv = _git_argv(words)
        if argv is None:
            continue
        # Ruling 77 (M6): `git init ~/x` / `git -C ~/repo …` name home, as bash expands them.
        args = [str(home) + w[1:] if w == "~" or w.startswith("~/") else w for w in argv[1:]]
        found = _git_writes(args, current, Path(home))
        if found is None:
            continue
        sub, writes = found
        if writes is None:
            # Ruling 67 (N4): no refusal. The command gets an ordinary card without these
            # paths, and the sandbox keeps the protected git files blocked.
            undetermined = undetermined or sub
            continue
        if sub in _CREATING:
            creates = True
        if any(p.name == "config" for p in writes):
            configures = True
        # Symlinks resolved, as the classifier does for its write paths (and the app does).
        paths.extend(os.path.realpath(p) for p in writes)
    return RepoWrites(tuple(dict.fromkeys(paths)), undetermined=undetermined, creates=creates,
                      configures=configures)


#: Ruling 77f: the options a repository-creating run may carry (and the ones that take a
#: value). Anything else (``--template``, ``-c``, ``--upload-pack``, ``--bare``,
#: ``--separate-git-dir``, ``--recurse-submodules``, ...) gets no ``.git`` grant.
_GIT_CREATION_OPTIONS: dict[str, tuple[frozenset[str], frozenset[str]]] = {
    "init": (frozenset({"-q", "--quiet"}), frozenset({"-b", "--initial-branch"})),
    "clone": (frozenset({"-q", "--quiet", "--single-branch"}),
              frozenset({"-b", "--branch", "--depth", "-o", "--origin"})),
}
_SHELL_SYNTAX = frozenset(";&|<>()$`\n\r*?[]{}!#~\\\"'") - frozenset("~")
GIT_CREATION_HINT = (
    "creates a git repository in a form that can't get a repository grant: use one plain "
    "`git init [-q] [-b <branch>] <dir>` or `git clone [-q] [-b <branch>] [--depth <n>] "
    "[--single-branch] [-o <name>] <https-url or local repository> <dir>`, on its own"
)


#: Ruling 78f extension: a local clone source that isn't a `<dir>/.git`-backed repository.
LOCAL_CLONE_TEXT = (
    "clones a local repository that isn't a working copy with its own .git folder (a bare "
    "repository's hooks would run when the owner pushes to it), so it can't get a "
    "repository grant; clone from its https or ssh URL instead"
)


def _real_directory(path: str) -> bool:
    """``path`` is a directory itself (lstat: never a symlink, file or gitfile)."""
    try:
        return stat.S_ISDIR(os.lstat(path).st_mode)
    except OSError:
        return False


@dataclass(frozen=True)
class GitCreation:
    """Ruling 77f: a single, simple ``git init <dir>`` / ``git clone <url> <dir>`` that may
    get a ``.git`` grant. ``argv`` is what the app runs WITHOUT a shell (the destination
    and a local source made absolute); ``dest`` the absolute destination."""

    argv: tuple[str, ...]
    dest: str
    network: bool
    clone: bool


def git_creation(command: str, *, cwd: str | Path, roots: Sequence[Path],
                 home: str | Path) -> GitCreation | str | None:
    """The repository-creating run ``command`` is, or why it can't get a grant (a ``str``),
    or None when it creates no repository at all."""
    commands = simple_commands(command)
    creating = any(
        (argv := _git_argv(words)) is not None and any(a.lower() in ("init", "clone")
                                                      for a in argv[1:2])
        for words in (commands or [])
    )
    if not creating and not re.search(r"\bgit\b.*\b(init|clone)\b", command):
        return None
    if commands is None or len(commands) != 1 or set(command) & _SHELL_SYNTAX:
        return GIT_CREATION_HINT
    try:
        words = shlex.split(command)
    except ValueError:
        return GIT_CREATION_HINT
    if len(words) < 2 or words[0] != "git" or words[1] not in _GIT_CREATION_OPTIONS:
        return GIT_CREATION_HINT
    sub = words[1]
    flags, valued = _GIT_CREATION_OPTIONS[sub]
    options: list[str] = []
    positionals: list[str] = []
    i = 2
    while i < len(words):
        word = words[i]
        name, eq, _ = word.partition("=")
        if word in flags:
            options.append(word)
        elif name in valued and eq and name.startswith("--"):
            options.append(word)
        elif word in valued:
            if i + 1 >= len(words) or words[i + 1].startswith("-"):
                return GIT_CREATION_HINT
            options += [word, words[i + 1]]
            i += 1
        elif word.startswith("-"):
            return GIT_CREATION_HINT
        else:
            positionals.append(word)
        i += 1
    if len(positionals) != (2 if sub == "clone" else 1):
        return GIT_CREATION_HINT
    base, home_path = Path(cwd), Path(home)

    def absolute(word: str) -> str:
        if word == "~" or word.startswith("~/"):
            word = str(home_path) + word[1:]
        return os.path.normpath(word if os.path.isabs(word) else str(base / word))

    dest = absolute(positionals[-1])
    # Ruling 77g (M4/M5): the app's own checks, so no card is shown for a run it refuses.
    if is_broad_folder(dest, home_path):
        return ("creates a repository in your home folder, a system folder or a folder that "
                "contains them, so it can't get a repository grant")
    low = dest.lower()
    home_low = str(home_path).lower().rstrip("/")
    if low.startswith(home_low + "/"):
        first = low[len(home_low) + 1:].split("/", 1)[0]
        if first.startswith(".") or first == "library":
            return "creates a repository inside a protected folder, so it can't get a grant"
    if sub == "clone" and os.path.lexists(dest):
        return "clones into a folder that already exists, so it can't get a repository grant"
    if sub == "init" and os.path.lexists(os.path.join(dest, ".git")):
        return "initialises a folder that already has a .git, so it can't get a repository grant"
    network = False
    argv = ["git", sub, *options]
    if sub == "clone":
        url = positionals[0]
        if url.startswith("https://") and "::" not in url:
            network = True
            argv.append(url)
        else:
            if url.startswith("file://"):
                url = url[len("file://"):]
            if "://" in url or "::" in url or (":" in url.split("/", 1)[0]):
                return GIT_CREATION_HINT
            source = os.path.realpath(absolute(url))
            if not any(_inside(source, os.path.realpath(r)) for r in roots):
                return ("clones a local repository from outside the allowed folders, so it "
                        "can't get a repository grant")
            # Ruling 78f extension: clone records its source as origin, and the owner's
            # push runs that repository's hooks. Only a repository whose git folder is a
            # real `.git` (whose hooks no command here can write) may be cloned, and it is
            # named as `<dir>/.git`, so git never falls back to `<dir>` read as a bare repo.
            git_dir = source if os.path.basename(source).lower() == ".git" else os.path.join(
                source, ".git")
            if not _real_directory(git_dir):
                return LOCAL_CLONE_TEXT
            argv.append(git_dir)
    argv.append(dest)
    return GitCreation(argv=tuple(argv), dest=dest, network=network, clone=sub == "clone")


#: Ruling 77g (J1): `git config` keys a grant may set: none of them can make git run a
#: program. Section/key lowercased; ``<name>`` is any subsection.
GIT_CONFIG_SAFE_KEYS = frozenset({
    "user.name", "user.email", "init.defaultbranch", "pull.rebase", "pull.ff", "push.default",
    "push.autosetupremote", "fetch.prune", "core.autocrlf", "core.eol", "merge.conflictstyle",
    "rerere.enabled", "rebase.autostash", "diff.renames", "log.date",
})
GIT_CONFIG_SAFE_SUBSECTION_KEYS = {
    "branch": frozenset({"remote", "merge", "rebase", "description"}),
    "remote": frozenset({"url", "pushurl", "fetch", "prune", "tagopt"}),
}
GIT_CONFIG_UNSAFE_TEXT = (
    "changes a git setting that can't be applied safely from here (it could make git run a "
    "program), so it gets no grant. The owner can run it themselves."
)
GIT_CONFIG_FORM_TEXT = (
    "changes git configuration in a form that can't get a grant: run that single git "
    "command on its own (no `&&`, `;`, pipes, redirects or variables)"
)
#: Ruling 77j: sparse-checkout turns on extensions.worktreeConfig and writes
#: .git/info/sparse-checkout, which no sandboxed run may write.
GIT_SPARSE_TEXT = (
    "runs git sparse-checkout, which changes protected git settings (extensions in "
    ".git/config and .git/info/sparse-checkout) that no command here can write; the owner "
    "can run it in their own terminal"
)
#: Rulings 77j (M1) and 78f: the remotes a config run may record.
GIT_REMOTE_TEXT = (
    "records a remote that can't get a grant: only a network URL (https://, ssh:// or "
    "user@host:path) can be saved as a remote, and a remote name only when it is already "
    "configured in this repository. Local paths and file:// can't be saved; fetch or pull "
    "from a local repository once instead (without --set-upstream)"
)


def git_config_key_safe(key: str) -> bool:
    """A `git config` key a grant may write (Ruling 77g); also the app's rule."""
    parts = key.split(".")
    if len(parts) < 2 or not all(parts):
        return False
    section, name = parts[0].lower(), parts[-1].lower()
    if len(parts) == 2:
        return f"{section}.{name}" in GIT_CONFIG_SAFE_KEYS or section == "color"
    return name in GIT_CONFIG_SAFE_SUBSECTION_KEYS.get(section, frozenset()) or section == "color"


@dataclass(frozen=True)
class GitConfigRun:
    """Ruling 77g: a single simple git command that writes an existing repository's
    config, run as ``argv`` without a shell; ``paths`` are its exact config paths."""

    argv: tuple[str, ...]
    paths: tuple[str, ...]


@dataclass(frozen=True)
class _GitArgvTable:
    """Ruling 77h: the exact argv a config-writing git subcommand may take. ``verbs``
    (when set) must be the first positional; ``valued`` options take the next word or
    ``--opt=value``; ``eq_only`` options are allowed only as ``--opt=value``."""

    flags: frozenset[str]
    valued: frozenset[str] = frozenset()
    eq_only: frozenset[str] = frozenset()
    verbs: frozenset[str] | None = None
    verb_optional: bool = False
    max_positionals: int = 4


#: Ruling 77h: identical in the app (ShellSession.gitConfigTables); a cross-language fixture
#: (tests/fixtures/shell/grant_rules.json "git_config_argv") pins both. Deliberately absent:
#: --receive-pack, --upload-pack, -u for fetch/pull, --exec, -c/--config, --template,
#: submodule foreach/update/add, --recurse-submodules, --upload-archive, --file/--global.
GIT_CONFIG_TABLES: dict[str, _GitArgvTable] = {
    "config": _GitArgvTable(
        flags=frozenset({"--local", "--add", "--replace-all", "--unset", "--unset-all", "--bool",
                         "--int", "--bool-or-int", "--all", "--append"}),
        valued=frozenset({"--type", "--comment", "--value"}),
        verbs=frozenset({"set", "unset"}), verb_optional=True, max_positionals=4),
    "remote": _GitArgvTable(
        flags=frozenset({"--tags", "--no-tags", "--push", "--add", "--delete", "-a", "--auto",
                         "-d"}),
        valued=frozenset({"-t", "--track", "-m", "--master"}),
        verbs=frozenset({"add", "set-url", "rename", "remove", "rm", "set-branches", "set-head"}),
        max_positionals=5),
    "branch": _GitArgvTable(
        flags=frozenset({"-m", "-M", "-c", "-C", "-d", "-D", "--delete", "--move", "--copy",
                         "--force", "-f", "--unset-upstream", "--edit-description", "-t",
                         "--track", "--no-track", "-q", "--quiet"}),
        valued=frozenset({"-u", "--set-upstream-to"}), eq_only=frozenset({"--track"}),
        max_positionals=2),
    "checkout": _GitArgvTable(
        flags=frozenset({"-t", "--track", "--no-track", "-q", "--quiet"}),
        valued=frozenset({"-b", "-B"}), eq_only=frozenset({"--track"}), max_positionals=1),
    "switch": _GitArgvTable(
        flags=frozenset({"-t", "--track", "--no-track", "-q", "--quiet", "--guess",
                         "--no-guess"}),
        valued=frozenset({"-c", "-C", "--create", "--force-create"}),
        eq_only=frozenset({"--track"}), max_positionals=1),
    "submodule": _GitArgvTable(
        flags=frozenset({"-q", "--quiet", "-f", "--force", "--all"}),
        verbs=frozenset({"init", "sync", "deinit", "set-url"}), max_positionals=8),
    "fetch": _GitArgvTable(
        flags=frozenset({"-q", "--quiet", "--prune", "-p", "--tags", "--no-tags",
                         "--set-upstream"}),
        valued=frozenset({"--filter", "--depth"}), max_positionals=4),
    "push": _GitArgvTable(
        flags=frozenset({"-u", "--set-upstream", "-q", "--quiet", "--tags", "--dry-run", "-n"}),
        max_positionals=4),
    "pull": _GitArgvTable(
        flags=frozenset({"--set-upstream", "-q", "--quiet", "--rebase", "--no-rebase",
                         "--ff-only", "--ff", "--no-ff"}),
        max_positionals=3),
}


def _git_config_positionals(argv: Sequence[str]) -> list[str] | str:
    """The positional words of a table-allowed config-writing git argv (verb included),
    or why it isn't one (Ruling 77h)."""
    if len(argv) < 2 or argv[0] != "git" or argv[1] not in GIT_CONFIG_TABLES:
        return GIT_CONFIG_FORM_TEXT
    if any(not a or "::" in a or "\n" in a or "\t" in a for a in argv):
        return GIT_CONFIG_UNSAFE_TEXT
    table = GIT_CONFIG_TABLES[argv[1]]
    positionals: list[str] = []
    i = 2
    while i < len(argv):
        word = argv[i]
        name, eq, _ = word.partition("=")
        if word in table.flags:
            pass
        elif eq and name.startswith("--") and (name in table.valued or name in table.eq_only):
            pass
        elif word in table.valued:
            if i + 1 >= len(argv) or argv[i + 1].startswith("-"):
                return GIT_CONFIG_FORM_TEXT
            i += 1
        elif word.startswith("-"):
            return GIT_CONFIG_FORM_TEXT
        else:
            positionals.append(word)
        i += 1
    if len(positionals) > table.max_positionals:
        return GIT_CONFIG_FORM_TEXT
    return positionals


def git_config_argv_problem(argv: Sequence[str]) -> str | None:
    """Ruling 77h: why ``argv`` is not exactly a table-allowed config-writing git command
    (the app's ``ShellSession.gitConfigArgvProblem`` applies the same rules)."""
    parsed = _git_config_positionals(argv)
    if isinstance(parsed, str):
        return parsed
    table = GIT_CONFIG_TABLES[argv[1]]
    positionals = parsed
    if table.verbs is not None:
        if positionals and positionals[0] in table.verbs:
            positionals = positionals[1:]
        elif not table.verb_optional:
            return GIT_CONFIG_FORM_TEXT
    if argv[1] == "config" and (not positionals or not git_config_key_safe(positionals[0])):
        return GIT_CONFIG_UNSAFE_TEXT
    return None


_REMOTE_USER = r"[A-Za-z0-9._~%+][A-Za-z0-9._~%+-]*"
_REMOTE_HOST = r"[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?"
_REMOTE_PORT = r"(?::[0-9]{1,5})?"
_HTTPS_URL = re.compile(
    rf"https://(?:{_REMOTE_USER}@)?{_REMOTE_HOST}{_REMOTE_PORT}(?:/[!-~]*)?")
_SSH_URL = re.compile(rf"ssh://(?:{_REMOTE_USER}@)?{_REMOTE_HOST}{_REMOTE_PORT}/[!-~]*")
_SCP_URL = re.compile(rf"{_REMOTE_USER}@{_REMOTE_HOST}:[!-~]+")
_REMOTE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


#: Ruling 78f extension: the most of a .git/config the remote-name check reads.
CONFIG_PARSE_LIMIT = 262_144
#: Ruling 78f addendum 4: git's own config parser, run as argv on a private copy.
GIT_PROGRAM = "/usr/bin/git"
_FAIL_CLOSED_PREFIXES = ("include.", "includeif.", "url.")


def git_config_pairs(data: bytes) -> list[tuple[str, str | None]] | None:
    """Ruling 78f addendum 4: the ``(key, value)`` pairs git itself reads from ``data`` (a
    config file's bytes), or None when git can't parse it. The bytes are written to a
    private temp copy and parsed with ``git config --file <copy> --no-includes --null
    --list`` (argv, no shell; only GIT_CONFIG_NOSYSTEM, GIT_CONFIG_GLOBAL=/dev/null and a
    private HOME), which reads that one file and runs no hook or fsmonitor. A bare boolean
    key has the value None. The app's ``ShellSession.gitConfigPairs`` is identical."""
    if len(data) > CONFIG_PARSE_LIMIT:
        return None
    with tempfile.TemporaryDirectory(prefix="aia-gitconfig-") as folder:
        copy = os.path.join(folder, "config")
        fd = os.open(copy, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        env = {"GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": folder,
               "PATH": "/usr/bin:/bin"}
        try:
            done = subprocess.run(
                [GIT_PROGRAM, "config", "--file", copy, "--no-includes", "--null", "--list"],
                capture_output=True, env=env, timeout=10, cwd=folder, check=False)
        except (OSError, subprocess.SubprocessError):
            return None
    if done.returncode != 0:
        return None
    raw = done.stdout
    if raw and not raw.endswith(b"\0"):
        return None
    pairs: list[tuple[str, str | None]] = []
    for item in raw.split(b"\0")[:-1] if raw else []:
        try:
            text = item.decode("utf-8")
        except UnicodeDecodeError:
            return None
        key, newline, value = text.partition("\n")
        if not key or "\x00" in key:
            return None
        pairs.append((key, value if newline else None))
    return pairs


def remotes_from_pairs(pairs: list[tuple[str, str | None]] | None) -> frozenset[str]:
    """Rulings 78f addenda 2-4: the valid remotes of a parsed config: a remote counts only
    when it has a url and every url and pushurl it has is a network URL. Any include,
    includeIf or url (insteadOf) key, or a config git can't parse, counts none."""
    if pairs is None or any(k.lower().startswith(_FAIL_CLOSED_PREFIXES) for k, _ in pairs):
        return frozenset()
    urls: dict[str, list[tuple[str, str | None]]] = {}
    for key, value in pairs:
        section, _, rest = key.partition(".")
        name, dot, leaf = rest.rpartition(".")
        if section.lower() == "remote" and dot and leaf.lower() in ("url", "pushurl"):
            urls.setdefault(name, []).append((leaf.lower(), value))
    return frozenset(
        name for name, entries in urls.items()
        if _REMOTE_NAME.fullmatch(name) and any(k == "url" for k, _ in entries)
        and all(v is not None and git_remote_safe(v) for _, v in entries))


def configured_remotes(text: str) -> frozenset[str]:
    """The valid remotes a config text defines, judged by git's own parser (pinned by
    grant_rules.json "git_config_remotes"; the app's ``ShellSession.configuredRemotes``)."""
    data = text.encode("utf-8", "surrogatepass")
    if b"\0" in data:
        return frozenset()
    return remotes_from_pairs(git_config_pairs(data))


def configured_remotes_of(config_path: str) -> frozenset[str]:
    """``configured_remotes`` of the file at ``config_path``, read as an untouched file (no
    symlink, one link, the owner's, bounded); empty when it can't be read so."""
    data = read_untouched_file(config_path, CONFIG_PARSE_LIMIT)
    if data is None or b"\0" in data:
        return frozenset()
    return remotes_from_pairs(git_config_pairs(data))


def git_remote_safe(word: str, *, name_ok: bool = False,
                    remotes: frozenset[str] = frozenset()) -> bool:
    """Rulings 77j (M1) and 78f: ``word`` is a remote a config run may record: a network
    URL (https://, ssh://, user@host:path), or (``name_ok``, a slot where git takes a
    repository) a remote already configured in the repository (``remotes``). Local paths,
    file://, other schemes, ``transport::address`` and unknown names are not: git reads an
    unknown name as a path, and a local repository's hooks run on the owner's push. The
    app's ``ShellSession.gitRemoteSafe`` applies the same rule."""
    if not word or "::" in word or any(c.isspace() or ord(c) < 0x21 or ord(c) > 0x7e
                                       for c in word):
        return False
    if name_ok and word in remotes and _REMOTE_NAME.fullmatch(word):
        return True
    return bool(_HTTPS_URL.fullmatch(word) or _SSH_URL.fullmatch(word)
                or _SCP_URL.fullmatch(word))


def git_remote_problem(argv: Sequence[str], *, remotes: frozenset[str] = frozenset()) -> str | None:
    """Rulings 77j (M1) and 78f: why a config run's ``argv`` would record a remote that isn't
    a network URL (or a configured remote, where git takes a repository), or isn't a
    table-allowed argv at all; None when every remote it records or names is safe. The
    app's ``ShellSession.gitRemoteProblem`` applies the same rule."""
    problem = git_config_argv_problem(argv)
    if problem is not None:
        return problem
    parsed = _git_config_positionals(argv)
    pos = parsed if isinstance(parsed, list) else []
    slots: list[tuple[str, bool]] = []  # (word, a configured remote name is fine there)
    sub = argv[1]
    if sub == "remote" and pos:
        if pos[0] == "add":
            slots = [(w, False) for w in pos[2:3]]
        elif pos[0] == "set-url":
            slots = [(w, False) for w in pos[2:]]
    elif sub == "config":
        rest = pos[1:] if pos and pos[0] in ("set", "unset") else pos
        if len(rest) >= 2:
            parts = rest[0].lower().split(".")
            if len(parts) >= 3 and parts[0] == "remote" and parts[-1] in ("url", "pushurl"):
                slots = [(rest[1], False)]
            elif len(parts) >= 3 and parts[0] == "branch" and parts[-1] == "remote":
                slots = [(rest[1], True)]
    elif sub == "submodule" and pos[:1] == ["set-url"]:
        slots = [(w, False) for w in pos[2:3]]
    elif sub in ("fetch", "push", "pull") and pos:
        slots = [(pos[0], True)]
    for word, name_ok in slots:
        if not git_remote_safe(word, name_ok=name_ok, remotes=remotes):
            return GIT_REMOTE_TEXT
    return None


#: Ruling 78g: the most of a .gitmodules the classifier reads.
GITMODULES_LIMIT = 65_536
GITMODULES_TEXT = (
    "runs git submodule init/sync, which copies the URLs in .gitmodules into the repository's "
    "config, and .gitmodules has a URL that isn't a network URL (https://, ssh:// or "
    "user@host:path) or can't be read safely, so it gets no grant; the owner can run it"
)
_GITMODULES_KEY = re.compile(r"[A-Za-z][A-Za-z0-9-]*")


def gitmodules_problem(text: str) -> str | None:
    """Ruling 78g: why a .gitmodules can't be copied into config (an unparseable line or a
    URL that isn't a network URL); None when every URL is safe. Identical to the app's
    ``ShellSession.gitmodulesProblem`` (pinned by grant_rules.json "gitmodules")."""
    if len(text.encode("utf-8", "surrogatepass")) > GITMODULES_LIMIT or "\x00" in text:
        return GITMODULES_TEXT
    for raw in text.replace("\r\n", "\n").split("\n"):
        line = raw.strip(" \t")
        if not line or line[0] in "#;":
            continue
        if raw.endswith("\\"):
            return GITMODULES_TEXT
        if line.startswith("["):
            if not line.endswith("]") or line.count("]") != 1 or line[1:].lstrip(" \t").lower().startswith(
                    "include"):
                return GITMODULES_TEXT
            continue
        key, eq, value = line.partition("=")
        key = key.strip(" \t")
        if not _GITMODULES_KEY.fullmatch(key):
            return GITMODULES_TEXT
        if key.lower() != "url":
            continue
        value = value.strip(" \t")
        if not eq or not value:
            return GITMODULES_TEXT
        if '"' in value:
            if len(value) < 2 or value[0] != '"' or value[-1] != '"' or '"' in value[1:-1] \
                    or "\\" in value:
                return GITMODULES_TEXT
            value = value[1:-1]
        elif "#" in value or ";" in value:
            return GITMODULES_TEXT
        if not git_remote_safe(value):
            return GITMODULES_TEXT
    return None


def read_untouched_file(path: str, limit: int) -> bytes | None:
    """A file a sandboxed run could have touched, read only when it is (without following a
    symlink) a regular file of this user with one link; None otherwise (missing included).
    Over ``limit`` bytes also gives None."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_uid != os.getuid():
            return None
        data = os.read(fd, limit + 1)
        return None if len(data) > limit else data
    finally:
        os.close(fd)


def _gitmodules_check(words: Sequence[str], config_paths: Sequence[str]) -> str | None:
    """Ruling 78g: for `git submodule init`/`sync`, every .gitmodules URL must be safe."""
    parsed = _git_config_positionals(words)
    if not isinstance(parsed, list) or words[1] != "submodule" or parsed[:1] not in (["init"], ["sync"]):
        return None
    for config in config_paths:
        git_dir = os.path.dirname(config)
        if os.path.basename(git_dir) != ".git":
            return GITMODULES_TEXT
        gitmodules = os.path.join(os.path.dirname(git_dir), ".gitmodules")
        if not os.path.lexists(gitmodules):
            continue  # nothing to copy
        data = read_untouched_file(gitmodules, GITMODULES_LIMIT)
        if data is None:
            return GITMODULES_TEXT
        problem = gitmodules_problem(data.decode("utf-8", "replace"))
        if problem is not None:
            return problem
    return None


def git_config_run(
    command: str, config_paths: Sequence[str], *, roots: Sequence[Path | str] = ()
) -> GitConfigRun | str:
    """The argv run for a command whose classification needs ``config_paths`` (exact
    ``<gitdir>/config`` paths), or why it gets no grant (Rulings 77g, 77h, 77j, 78f).
    ``roots`` is unused since Ruling 78f (no local remote is ever recorded)."""
    del roots
    commands = simple_commands(command)
    if commands is None or len(commands) != 1 or set(command) & _SHELL_SYNTAX:
        return GIT_CONFIG_FORM_TEXT
    try:
        words = shlex.split(command)
    except ValueError:
        return GIT_CONFIG_FORM_TEXT
    if words[:2] == ["git", "sparse-checkout"]:
        return GIT_SPARSE_TEXT
    paths = tuple(p for p in config_paths if os.path.basename(p) == "config")
    if not paths:
        return GIT_CONFIG_FORM_TEXT
    # Ruling 78f extension: a remote name counts only when the repository configures it.
    remotes = frozenset.intersection(*(configured_remotes_of(p) for p in paths))
    problem = git_remote_problem(words, remotes=remotes) or _gitmodules_check(words, paths)
    if problem is not None:
        return problem
    return GitConfigRun(argv=tuple(words), paths=paths)


def _inside(path: str, root: str) -> bool:
    p, r = path.lower(), root.lower().rstrip("/")
    return p == r or p.startswith(r + "/")


def _cd(current: Path | None, args: Sequence[str], home: Path) -> Path | None:
    targets = [a for a in args if a != "--"]
    if not targets:
        return home
    if len(targets) != 1 or current is None:
        return None
    target = targets[0]
    if target == "-" or "$" in target or "`" in target:
        return None
    if target == "~" or target.startswith("~/"):
        target = str(home) + target[1:]
    elif target.startswith("~"):
        return None
    return _lexical(current / target)


def _git_writes(
    args: Sequence[str], cwd: Path | None, home: Path
) -> tuple[str, list[Path] | None] | None:
    """``(label, paths)`` for a git argv (without ``git``) that writes protected git files;
    paths is None when the repository can't be determined; None for any other git command."""
    base = cwd
    i = 0
    custom_git_dir = False
    overrides: dict[str, str] = {}
    while i < len(args) and args[i].startswith("-"):
        arg = args[i]
        name = arg.split("=", 1)[0]
        if name == "-C" and "=" not in arg:
            if i + 1 >= len(args):
                return None
            base = None if base is None or "$" in args[i + 1] else _lexical(base / args[i + 1])
            i += 2
            continue
        if name == "-c" and i + 1 < len(args):
            key, _, value = args[i + 1].partition("=")
            overrides[key.strip().lower()] = value.strip().lower()
        if name in ("--git-dir", "--work-tree", "--bare"):
            custom_git_dir = True
        if name in _GIT_GLOBAL_VALUE and "=" not in arg:
            i += 1
        elif name in ("--git-dir", "--work-tree") and "=" not in arg:
            i += 1
        i += 1
    if i >= len(args):
        return None
    sub, rest = args[i].lower(), list(args[i + 1:])
    if sub == "init":
        label = "git init"
        positionals, flags = _positionals(rest, _INIT_VALUE)
        if custom_git_dir or base is None:
            return label, None
        if "--bare" in flags:
            return label, []
        dest = _lexical(base / positionals[0]) if positionals else base
        return label, [dest / ".git"]
    if sub == "clone":
        label = "git clone"
        positionals, flags = _positionals(rest, _CLONE_VALUE)
        if custom_git_dir or base is None or not positionals:
            return label, None
        if flags & {"--bare", "--mirror"}:
            return label, []
        target = positionals[1] if len(positionals) > 1 else _humanish(positionals[0])
        return label, [_lexical(base / target) / ".git"]
    if sub == "worktree":
        positionals, _ = _positionals(rest, _WORKTREE_ADD_VALUE)
        if not positionals or positionals[0] != "add":
            return None
        label = "git worktree add"
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or len(positionals) < 2 or git_dir is None:
            return label, None
        return label, [_lexical(base / positionals[1]) / ".git", git_dir / "worktrees",
                       git_dir / "config"]
    if sub == "submodule":
        return _submodule_writes(rest, base, custom_git_dir)
    repo = _Repo(base=base, git_dir=_git_dir(base) if base is not None else None,
                 own_git_dir=_git_dir(base, own=True) if base is not None else None,
                 home=home, overrides=overrides)
    rule = _GIT_RULES.get(sub)
    if rule is None:
        return None
    value_opts, writes = rule
    kinds = writes(_flags(rest, value_opts), repo)
    if not kinds:
        return None
    label = f"git {sub}"
    if custom_git_dir or base is None:
        return label, None
    if repo.git_dir is None or repo.own_git_dir is None:
        return label, []  # outside a repository git fails on its own: nothing to re-allow
    return label, [repo.git_dir / "config" if kind == "config" else repo.own_git_dir / kind
                   for kind in sorted(kinds)]


@dataclass(frozen=True)
class _Args:
    pos: list[str]
    flags: set[str]
    values: dict[str, str]  # the last value given to each value-taking option


def _flags(rest: Sequence[str], value_opts: frozenset[str]) -> _Args:
    """Positionals, options and option values of a git subcommand. Short clusters such
    as ``-vD`` count as each letter; ``--`` is recorded as an option and ends options."""
    positionals: list[str] = []
    flags: set[str] = set()
    values: dict[str, str] = {}
    i = 0
    while i < len(rest):
        arg = rest[i]
        if arg == "--":
            flags.add("--")
            positionals.extend(rest[i + 1:])
            break
        if arg.startswith("--"):
            name, eq, value = arg.partition("=")
            flags.add(name)
            if eq:
                values[name] = value
            elif name in value_opts and i + 1 < len(rest):
                values[name] = rest[i + 1]
                i += 1
        elif arg.startswith("-") and arg != "-":
            for j, letter in enumerate(arg[1:], start=1):
                option = "-" + letter
                flags.add(option)
                if option in value_opts:
                    if j < len(arg) - 1:
                        values[option] = arg[j + 1:]  # the rest of the cluster
                    elif i + 1 < len(rest):
                        values[option] = rest[i + 1]
                        i += 1
                    break
        else:
            positionals.append(arg)
        i += 1
    return _Args(positionals, flags, values)


def _ref_exists(git_dir: Path, ref: str) -> bool:
    if (git_dir / ref).is_file():
        return True
    return any(name == ref for name in _packed_refs(git_dir))


def _packed_refs(git_dir: Path) -> list[str]:
    try:
        packed = (git_dir / "packed-refs").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return []
    return [line.split(" ", 1)[-1].strip()
            for line in packed[:1_048_576].splitlines() if not line.startswith(("#", "^"))]


_COMMIT_LIKE = re.compile(r"^(?:[0-9a-fA-F]{7,40}|HEAD|-|FETCH_HEAD|ORIG_HEAD)$|[~^:@]")
_CONFIG = frozenset({"config"})
_NOTHING: frozenset[str] = frozenset()


@dataclass(frozen=True)
class _Repo:
    """Where a git command runs: its directory, the repository's common git dir (config,
    refs), this worktree's own git dir (HEAD, info), the owner's home and ``-c`` values."""

    base: Path | None
    git_dir: Path | None
    own_git_dir: Path | None
    home: Path
    overrides: Mapping[str, str]


def _remote_branch_exists(git_dir: Path, name: str) -> bool:
    """``refs/remotes/<some remote>/<name>`` exists (loose or packed)."""
    remotes = git_dir / "refs" / "remotes"
    try:
        if any((remote / name).is_file() for remote in remotes.iterdir() if remote.is_dir()):
            return True
    except OSError:
        pass
    pattern = re.compile(r"^refs/remotes/[^/]+/" + re.escape(name) + "$")
    return any(pattern.match(ref) for ref in _packed_refs(git_dir))


def _may_create_branch(name: str, repo: _Repo) -> bool:
    """Whether ``git checkout/switch <name>`` creates a local branch from a remote one
    (git's guess), which records its upstream in .git/config: only when no file, local
    branch, tag or commit has that name and some remote has a branch called ``name``."""
    if repo.base is None:
        return True  # can't rule it out: undetermined (an ordinary card)
    if _COMMIT_LIKE.search(name) or (repo.base / name).exists() or repo.git_dir is None:
        return False
    if (_ref_exists(repo.git_dir, f"refs/heads/{name}")
            or _ref_exists(repo.git_dir, f"refs/tags/{name}")):
        return False
    return _remote_branch_exists(repo.git_dir, name)


_AUTOSETUP_RE = re.compile(r"(?im)^\s*autosetupmerge\s*=\s*([A-Za-z0-9]+)")
_AUTOSETUP_ALIASES = {"yes": "true", "on": "true", "1": "true", "no": "false", "off": "false",
                      "0": "false"}


def _autosetup_mode(repo: _Repo) -> str:
    """``branch.autoSetupMerge``: ``-c`` first, then the repo, ``~/.gitconfig`` and the
    XDG file (git's precedence); ``true`` when unset."""
    value = repo.overrides.get("branch.autosetupmerge")
    files = [repo.home / ".gitconfig", repo.home / ".config" / "git" / "config"]
    if repo.git_dir is not None:
        files.insert(0, repo.git_dir / "config")
    for path in files:
        if value is not None:
            break
        try:
            found = _AUTOSETUP_RE.findall(path.read_text(encoding="utf-8",
                                                         errors="replace")[:262_144])
        except OSError:
            continue
        if found:
            value = found[-1]
    mode = (value or "true").lower()
    return _AUTOSETUP_ALIASES.get(mode, mode)


def _is_remote_start(start: str | None, repo: _Repo) -> bool:
    if start is None:
        return False
    if "@{" in start or start.startswith("refs/remotes/"):
        return True
    if repo.git_dir is None:
        return False
    if (_ref_exists(repo.git_dir, f"refs/heads/{start}")
            or _ref_exists(repo.git_dir, f"refs/tags/{start}")):
        return False  # git prefers local branches and tags over remote-tracking refs
    return (_ref_exists(repo.git_dir, f"refs/remotes/{start}")
            or (start.startswith("remotes/") and _ref_exists(repo.git_dir, f"refs/{start}")))


def _has_upstream(start: str | None, repo: _Repo) -> bool:
    """Whether ``--track=inherit`` has something to copy: the start point (or the current
    branch) is a local branch with ``branch.<name>.merge`` in the repo config."""
    if repo.git_dir is None:
        return False
    if start is None:
        try:
            head = ((repo.own_git_dir or repo.git_dir) / "HEAD").read_text(encoding="utf-8")
        except OSError:
            return False
        if not head.startswith("ref: refs/heads/"):
            return False
        start = head[len("ref: refs/heads/"):].strip()
    if _is_remote_start(start, repo) or _COMMIT_LIKE.search(start):
        return False
    name = start.removeprefix("refs/heads/")
    try:
        config = (repo.git_dir / "config").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    section = re.search(r'(?im)^\s*\[branch\s+"' + re.escape(name) + r'"\]([^\[]*)', config)
    return bool(section and re.search(r"(?im)^\s*merge\s*=", section.group(1)))


def _creation_tracks(new: str | None, start: str | None, args: _Args, repo: _Repo) -> bool:
    """Rulings 60c/67: a new branch writes .git/config only when tracking is configured.

    ``--no-track``: never. ``--track``/``-t``/``--track=direct``: always.
    ``--track=inherit``: when the start point has an upstream to copy. Otherwise
    ``branch.autoSetupMerge`` decides: ``false`` never, ``always`` always, ``inherit``
    as above, ``simple`` for a remote-tracking start with the same branch name, and the
    default ``true`` for a remote-tracking start. Checked against real git 2.54.
    """
    if "--no-track" in args.flags:
        return False
    track = None
    if "--track" in args.flags:
        track = args.values.get("--track", "direct")
    elif "-t" in args.flags:
        track = "direct"
    if track == "inherit":
        return repo.base is None or _has_upstream(start, repo)
    if track is not None:
        return True
    if repo.base is None:
        return True  # undetermined (an ordinary card)
    mode = _autosetup_mode(repo)
    if mode == "false":
        return False
    if mode == "always":
        return True
    if mode == "inherit":
        return _has_upstream(start, repo)
    remote = _is_remote_start(start, repo)
    if mode == "simple":
        return remote and start is not None and new is not None and (
            start.rsplit("/", 1)[-1] == new)
    return remote


def _branch_rule(args: _Args, repo: _Repo) -> frozenset[str]:
    # Rename/copy/delete always rewrite .git/config (verified with git 2.54, even when
    # the branch has no config section), as do upstream and description edits.
    if args.flags & _BRANCH_REWRITES:
        return _CONFIG
    if args.flags & _BRANCH_LIST or not args.pos:
        return _NOTHING
    new = args.pos[0]
    start = args.pos[1] if len(args.pos) > 1 else None
    return _CONFIG if _creation_tracks(new, start, args, repo) else _NOTHING


def _switching_rule(create: frozenset[str], no_guess: frozenset[str]) -> _GitRule:
    def rule(args: _Args, repo: _Repo) -> frozenset[str]:
        created = args.flags & create
        if created:
            new = next((args.values[o] for o in sorted(created) if o in args.values), None)
            start = args.pos[0] if args.pos else None
            return _CONFIG if _creation_tracks(new, start, args, repo) else _NOTHING
        if args.flags & {"--track", "-t"}:  # creates a branch named after the remote one
            start = args.pos[0] if args.pos else None
            new = start.rsplit("/", 1)[-1] if start else None
            return _CONFIG if _creation_tracks(new, start, args, repo) else _NOTHING
        if args.flags & no_guess or "--no-track" in args.flags or len(args.pos) != 1:
            return _NOTHING
        return _CONFIG if _may_create_branch(args.pos[0], repo) else _NOTHING

    return rule


def _config_rule(args: _Args, repo: _Repo) -> frozenset[str]:
    if args.flags & _CONFIG_OTHER_SCOPES or (args.pos and args.pos[0] in _CONFIG_READ_SUBS):
        return _NOTHING
    named = args.values.get("--file", args.values.get("-f"))
    if named is not None:
        # Only a file that IS this repository's config matters (-f .git/config).
        if repo.base is None or repo.git_dir is None:
            return _NOTHING
        if os.path.realpath(repo.base / named) != os.path.realpath(repo.git_dir / "config"):
            return _NOTHING
    if (args.pos and args.pos[0] in _CONFIG_WRITE_SUBS) or args.flags & _CONFIG_WRITE_FLAGS:
        return _CONFIG
    if not args.flags & _CONFIG_READ_FLAGS and len(args.pos) >= 2:
        return _CONFIG
    return _NOTHING


def _sparse_rule(args: _Args, repo: _Repo) -> frozenset[str]:
    # init/set turn sparse checkout on (config) and write info/sparse-checkout; add only
    # rewrites info/sparse-checkout; reapply, disable and list touch neither (verified).
    if not args.pos:
        return _NOTHING
    if args.pos[0] in ("init", "set"):
        return frozenset({"config", "info"})
    return frozenset({"info"}) if args.pos[0] == "add" else _NOTHING


def _when(test: Callable[[_Args], bool]) -> _GitRule:
    return lambda args, repo: _CONFIG if test(args) else _NOTHING


# Rulings 60/60b/60c/67: git subcommand → (options taking a value, which protected git
# files it writes: "config" = <common git dir>/config, "info" = <git dir>/info).
# Checked against real git 2.54 (tests/unit/test_shell_command_parts.py::*real_git*).
_GitRule = Callable[[_Args, _Repo], frozenset[str]]
_GIT_RULES: dict[str, tuple[frozenset[str], _GitRule]] = {
    "branch": (frozenset({"-u", "--set-upstream-to", "--format", "--sort", "--points-at",
                          "--column"}), _branch_rule),
    "checkout": (frozenset({"-b", "-B", "--orphan", "--conflict", "--pathspec-from-file"}),
                 _switching_rule(_CHECKOUT_CREATE, _CHECKOUT_NO_GUESS)),
    "switch": (frozenset({"-c", "-C", "--create", "--force-create", "--orphan",
                          "--conflict"}),
               _switching_rule(_SWITCH_CREATE, _SWITCH_NO_GUESS)),
    "push": (frozenset({"--repo", "--receive-pack", "--exec", "-o", "--push-option"}),
             _when(lambda a: bool(a.flags & {"-u", "--set-upstream"}))),
    "pull": (frozenset(), _when(lambda a: "--set-upstream" in a.flags)),
    # --filter turns the repository into a partial clone (a promisor remote in config).
    "fetch": (frozenset({"--filter"}),
              _when(lambda a: bool(a.flags & {"--set-upstream", "--filter"}))),
    "remote": (frozenset(), _when(lambda a: bool(a.pos) and a.pos[0] in _REMOTE_WRITES)),
    # `maintenance register`/`start` set maintenance.auto in the repo config;
    # `unregister` and `gc` leave it alone (verified).
    "maintenance": (frozenset({"--schedule", "--task"}),
                    _when(lambda a: bool(a.pos) and a.pos[0] in _MAINTENANCE_WRITES)),
    "config": (_CONFIG_VALUE, _config_rule),
    "sparse-checkout": (frozenset(), _sparse_rule),
}


def _submodule_writes(
    rest: Sequence[str], base: Path | None, custom_git_dir: bool
) -> tuple[str, list[Path] | None] | None:
    k = 0
    while k < len(rest) and rest[k].startswith("-"):
        k += 1
    if k >= len(rest):
        return None
    action, args = rest[k], list(rest[k + 1:])
    if action in _SUBMODULE_CONFIG_WRITES:
        # init/sync/deinit/set-url edit submodule.<name>.* in the repo config (verified);
        # set-branch only edits .gitmodules.
        label = f"git submodule {action}"
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None:
            return label, None
        return label, ([git_dir / "config"] if git_dir is not None else [])
    if action == "add":
        label = "git submodule add"
        positionals, _ = _positionals(args, _SUBMODULE_ADD_VALUE)
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or git_dir is None or not positionals:
            return label, None
        target = positionals[1] if len(positionals) > 1 else _humanish(positionals[0])
        return label, [_lexical(base / target) / ".git", git_dir / "modules",
                       git_dir / "config"]
    if action == "update":
        positionals, flags = _positionals(args, _SUBMODULE_UPDATE_VALUE)
        if "--init" not in flags:
            return None
        label = "git submodule update --init"
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or git_dir is None:
            return label, None
        top = git_dir.parent
        try:
            listed = _GITMODULES_PATH_RE.findall(
                (top / ".gitmodules").read_text(encoding="utf-8", errors="replace")[:262_144]
            )
        except OSError:
            listed = []
        targets = [_lexical(top / p.strip('"')) for p in listed]
        targets += [_lexical(base / p) for p in positionals]
        return label, [*(t / ".git" for t in targets), git_dir / "modules",
                       git_dir / "config"]
    return None
