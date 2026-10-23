"""Command classifier for the ``shell`` tool.

The model that writes these commands is an untrusted principal. This module
decides whether a command can run without an approval card (``read_only``)
and what the card must say: network use, sudo, writes outside the allowed
folders, or a refusal for programs the tool cannot run.

Rules of thumb, all conservative:

* Read-only means every segment of the command is an allowlisted program
  with safe flags, with no output redirection, no dynamic code and no read
  of a sensitive file. Everything else is risky.
* Anything the classifier cannot analyse with certainty (command or process
  substitution, variable expansion, ``eval``/``source``/``exec``, pipes or
  here-documents into interpreters, unknown programs, quoted operators,
  unparseable text) is risky with ``confident=False``.
* Over-approximation is the safe direction: an extra card costs a click,
  a missed one lets the model act unseen. The ``sandbox-exec`` profile is
  the second line of defence for writes the classifier misjudges.

The classifier cannot see shell session state (functions, aliases, exported
variables such as ``PAGER`` or ``GIT_EXTERNAL_DIFF``, ``CDPATH``). Commands
that change that state are risky, and the session runner must keep it from
changing what a later read-only command does.
"""

from __future__ import annotations

import glob
import itertools
import os
import re
import shlex
from collections.abc import Sequence
from dataclasses import dataclass, field
from pathlib import Path

APP_CONTROL_REFUSAL = "Use computer use to control apps."

_INTERACTIVE_REFUSAL = (
    "'{name}' needs an interactive terminal (full-screen program, editor or pager), "
    "which the shell tool doesn't support. Use a non-interactive command instead, "
    "for example cat, head, grep or sed."
)
_PASSWORD_REFUSAL = (
    "'{name}' asks for a password, and the shell tool never handles passwords. "
    "Use sudo (which authenticates with Touch ID) instead."
)
_SSH_REFUSAL = (
    "ssh without a remote command opens an interactive session, which the shell tool "
    "doesn't support. Pass the command to run, for example: ssh host 'uptime'."
)
_SUDO_PASSWORD_REFUSAL = (
    "sudo must authenticate with Touch ID; reading a password (-S or -A) isn't supported."
)
_SUDO_SHELL_REFUSAL = (
    "An interactive root shell (sudo -s or sudo -i) isn't supported. "
    "Run each command with sudo instead."
)
_SUDO_EDIT_REFUSAL = (
    "sudoedit and sudo -e open an editor, which the shell tool doesn't support."
)

SENSITIVE_READ_REASON = "reads sensitive file"
_OUTSIDE_REASON = "writes outside the allowed folders or to protected home files"


@dataclass(frozen=True)
class CommandAssessment:
    """What the approval card needs to know about one shell command."""

    read_only: bool
    reasons: tuple[str, ...]  # human text shown on the card
    network: bool
    sudo: bool
    outside_writes: tuple[str, ...]  # absolute, symlink-resolved paths
    refusal: str | None  # interactive/full-screen/password/app-control → message
    confident: bool  # False ⇒ treated as risky
    offers_always: bool = True  # False ⇒ the card must not offer "Always allow"


# ---------------------------------------------------------------------------
# Program tables (names are matched lower-cased: APFS is case-insensitive, so
# ``RM`` or ``OSASCRIPT`` find the same binaries).
# ---------------------------------------------------------------------------

_READ_ONLY_PLAIN = frozenset({
    "ls", "cat", "head", "tail", "wc", "grep", "rg", "stat", "which", "pwd", "echo",
    "du", "df", "uname", "printenv",
})
_FULL_SCREEN = frozenset({
    "vim", "vi", "nvim", "view", "vimdiff", "nano", "pico", "emacs", "less", "more",
    "most", "top", "htop", "btop", "man", "info", "tmux", "screen", "watch",
})
_PASSWORD_PROGRAMS = frozenset({"passwd", "login", "su"})
_APP_CONTROL = frozenset({"osascript", "shortcuts", "launchctl", "killall", "pkill", "automator"})
_DEFAULTS_WRITES = frozenset({"write", "delete", "import", "rename"})
_REPLS = frozenset({"python", "python3", "node", "irb", "ipython"})
_PYTHON_RE = re.compile(r"python3(\.\d+)?$")
_SHELLS = frozenset({"sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh"})
_INTERPRETERS = frozenset({
    "python", "python3", "node", "deno", "bun", "ruby", "irb", "perl", "php", "lua",
    "rscript", "swift", "tclsh", "expect", "awk", "gawk", "ipython", "pwsh",
})
_DYNAMIC = frozenset({"eval", "source", ".", "exec"})
_SHELL_KEYWORDS = frozenset({
    "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case",
    "esac", "in", "function", "select", "coproc", "{", "}", "[[", "]]", "!", "((", "))",
})
_NETWORK = frozenset({
    "curl", "wget", "ssh", "scp", "sftp", "rsync", "ftp", "telnet", "nc", "netcat", "ncat",
    "socat", "ping", "ping6", "traceroute", "dig", "nslookup", "host", "whois", "pip",
    "pip3", "pipx", "brew", "npm", "npx", "yarn", "pnpm", "bun", "deno", "gem", "bundle",
    "cargo", "go", "poetry", "uv", "uvx", "conda", "mamba", "mas", "softwareupdate",
    "docker", "podman", "kubectl", "helm", "gh", "aws", "gcloud", "gsutil", "az",
    "heroku", "vercel", "netlify", "fly", "flyctl", "http", "https", "xh", "aria2c",
    "nmap", "mosh", "rclone", "lynx", "w3m", "links",
})
# Wrappers run another command: (options taking a value, leading positionals to skip).
_WRAPPERS: dict[str, tuple[frozenset[str], int]] = {
    "nohup": (frozenset(), 0),
    "time": (frozenset(), 0),
    "nice": (frozenset({"-n", "--adjustment"}), 0),
    "timeout": (frozenset({"-s", "-k", "--signal", "--kill-after"}), 1),
    "gtimeout": (frozenset({"-s", "-k", "--signal", "--kill-after"}), 1),
    "command": (frozenset(), 0),
    "builtin": (frozenset(), 0),
    "caffeinate": (frozenset({"-t", "-w"}), 0),
    "stdbuf": (frozenset({"-i", "-o", "-e"}), 0),
    "xargs": (frozenset({"-E", "-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s", "-d", "-a"}), 0),
}
# Programs that write: (card reason, which positionals are written, value options).
_WRITERS: dict[str, tuple[str, str, frozenset[str]]] = {
    "rm": ("deletes files", "all", frozenset()),
    "rmdir": ("deletes directories", "all", frozenset()),
    "unlink": ("deletes files", "all", frozenset()),
    "mv": ("moves or renames files", "all",
           frozenset({"-t", "-S", "--target-directory", "--suffix"})),
    "cp": ("copies files", "last", frozenset({"-t", "-S", "--target-directory", "--suffix"})),
    "ln": ("creates links", "last", frozenset({"-t", "-S", "--target-directory", "--suffix"})),
    "install": ("installs files", "last",
                frozenset({"-m", "-o", "-g", "-t", "-S", "-B", "-f", "-M", "-T"})),
    "ditto": ("copies files", "last", frozenset({"--arch"})),
    "mkdir": ("creates directories", "all", frozenset({"-m", "--mode"})),
    "touch": ("creates or updates files", "all", frozenset({"-r", "-t", "-d", "-A"})),
    "tee": ("writes files", "all", frozenset()),
    "truncate": ("changes file sizes", "all",
                 frozenset({"-s", "-r", "--size", "--reference"})),
    "chmod": ("changes permissions", "after_first", frozenset()),
    "chown": ("changes ownership", "after_first", frozenset()),
    "chgrp": ("changes ownership", "after_first", frozenset()),
    "chflags": ("changes file flags", "after_first", frozenset()),
}
_GIT_READ_ONLY = frozenset({"status", "log", "diff", "show", "branch"})
_GIT_NETWORK = frozenset({"push", "pull", "fetch", "clone", "ls-remote", "submodule"})
_GIT_MUTATING = frozenset({
    "reset", "checkout", "rebase", "commit", "merge", "cherry-pick", "revert", "stash",
    "restore", "switch", "clean", "rm", "mv", "add", "tag", "am", "apply", "gc", "prune",
    "filter-branch", "filter-repo", "reflog", "update-ref", "notes", "worktree", "init",
    "config", "branch",
})
_GIT_SAFE_GLOBALS = frozenset({
    "--no-pager", "-P", "--no-optional-locks", "--no-replace-objects",
    "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs",
})
_GIT_VALUE_GLOBALS = frozenset({
    "-c", "--config-env", "--git-dir", "--work-tree", "--namespace", "--exec-path",
    "--super-prefix", "--attr-source",
})
_GIT_BRANCH_READ_ONLY_LONG = frozenset({
    "--all", "--remotes", "--verbose", "--list", "--show-current", "--contains",
    "--no-contains", "--merged", "--no-merged", "--sort", "--format", "--points-at",
    "--color", "--no-color", "--column", "--no-column", "--abbrev", "--no-abbrev",
    "--ignore-case", "--omit-empty", "--quiet",
})
_FIND_UNSAFE = frozenset({
    "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf",
    "-fls",
})
_PS_VALUE_OPTS = frozenset({"-o", "-O", "-p", "-U", "-u", "-G", "-g", "-t", "-M", "-N"})
_SUDO_VALUE_CHARS = frozenset("ugphCDrtUTcR")
_SUDO_LONG_VALUE = frozenset({
    "--user", "--group", "--host", "--prompt", "--close-from", "--chdir", "--role",
    "--type", "--other-user", "--command-timeout", "--login-class", "--chroot",
})
_SSH_VALUE_CHARS = frozenset("BbcDEeFIiJLlmOoPpQRSWw")
_SSH_NO_SESSION_FLAGS = frozenset("NWOGVQ")
_SYSTEM_BIN_DIRS = frozenset({
    "/bin", "/usr/bin", "/sbin", "/usr/sbin", "/usr/local/bin", "/opt/homebrew/bin",
})

# ---------------------------------------------------------------------------
# Lexing
# ---------------------------------------------------------------------------

_OP_CHARS = frozenset(";&|<>()")
_OPS = (
    "&>>", ";;&", "<<<", "&&", "||", "|&", ";;", ";&", ">>", ">|", ">&", "<<", "<>",
    "<&", "&>", ";", "&", "|", "<", ">", "(", ")",
)
_SEPARATORS = frozenset({";", "&", "&&", "||", "|", "|&", ";;", ";&", ";;&", "(", ")"})
_CONTROL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")
_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=")
_TILDE_OTHER_RE = re.compile(r"^~[^/]|=~[^/]")
_GLOB_CHARS = frozenset("*?[")
# Brief: ~/.ssh/**, **/.env*, ~/Library/Keychains/**, *.keychain*. Also the credential
# stores from memory/guardrails.SENSITIVE_PATH_PATTERNS (read_document's raised tier),
# minus its folder-wide /Library/, /System/ and /private/ markers, which would card
# nearly every path (on macOS /tmp resolves under /private).
_SENSITIVE_TEXT_RE = re.compile(
    r"(?i)(?:^|[/:=])\.(?:ssh|aws|gcp|gnupg|docker|kube|config)(?:/|$)"
    r"|(?:^|[/:=])\.env"
    r"|library/keychains|\.keychain|library/cookies"
    r"|(?:^|[/:=])\.(?:netrc|git-credentials|npmrc|pypirc)$"
    r"|credentials\.json"
    r"|(?:^|[/:=])id_(?:rsa|dsa|ecdsa|ed25519)"
    r"|\.(?:pem|key|p12|pfx)$"
)
_GLOB_LIMIT = 500
_CWD_LIMIT = 16


class _ParseError(Exception):
    pass


@dataclass
class _Scan:
    text: str  # the command with unquoted newlines turned into ';'
    op_runs: list[str]  # unquoted operator runs, in order
    cmd_subst: bool = False
    proc_subst: bool = False
    var_expansion: bool = False
    brace_expansion: bool = False
    unterminated: bool = False


def _scan(command: str) -> _Scan:
    """Walk the command with bash quoting rules and note what shlex can't see."""
    out: list[str] = []
    runs: list[str] = []
    run: list[str] = []
    scan = _Scan(text="", op_runs=runs)
    state: str | None = None  # None, "'" or '"'
    brace_open = brace_sep = False
    i, n = 0, len(command)

    def flush() -> None:
        if run:
            runs.append("".join(run))
            run.clear()

    def dollar(at: int) -> None:
        nxt = command[at + 1] if at + 1 < n else ""
        if nxt == "(":
            scan.cmd_subst = True
        elif nxt and not nxt.isspace() and nxt != '"':
            scan.var_expansion = True

    while i < n:
        c = command[i]
        if state is None:
            if c == "\\":
                if i + 1 < n and command[i + 1] == "\n":
                    i += 2  # line continuation
                    continue
                flush()
                out.append(command[i:i + 2])
                i += 2
                continue
            if c in "'\"":
                flush()
                state = c
            elif c == "`":
                flush()
                scan.cmd_subst = True
            elif c == "$":
                flush()
                dollar(i)
            elif c == "\n":
                flush()
                runs.append(";")
                out.append(" ; ")
                brace_open = False
                i += 1
                continue
            elif c in _OP_CHARS:
                if c == "(" and run and run[-1] in "<>":
                    scan.proc_subst = True
                run.append(c)
                brace_open = False
            elif c in " \t":
                flush()
                brace_open = False
            else:
                flush()
                if c == "{":
                    brace_open, brace_sep = True, False
                elif c == "," or (c == "." and command[i + 1:i + 2] == "."):
                    brace_sep = brace_sep or brace_open
                elif c == "}" and brace_open and brace_sep:
                    scan.brace_expansion = True
            out.append(c)
            i += 1
            continue
        if state == "'":
            if c == "'":
                state = None
        else:  # double quotes
            if c == "\\" and i + 1 < n and command[i + 1] == "\n":
                i += 2  # bash drops a backslash-newline inside double quotes too
                continue
            if c == "\\" and i + 1 < n:
                out.append(command[i:i + 2])
                i += 2
                continue
            if c == '"':
                state = None
            elif c == "`":
                scan.cmd_subst = True
            elif c == "$":
                dollar(i)
            elif c == "," and brace_open:
                brace_sep = True
        out.append(c)
        i += 1
    flush()
    scan.unterminated = state is not None
    scan.text = "".join(out)
    return scan


def _tokenize(text: str) -> list[str]:
    lexer = shlex.shlex(text, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = ""  # bash comments only start at a word boundary; never hide text
    return list(lexer)


def _is_punct(token: str) -> bool:
    return bool(token) and all(c in _OP_CHARS for c in token)


def _split_ops(run: str) -> list[str]:
    ops: list[str] = []
    i = 0
    while i < len(run):
        for op in _OPS:
            if run.startswith(op, i):
                ops.append(op)
                i += len(op)
                break
        else:
            raise _ParseError(run)
    return ops


@dataclass
class _Segment:
    words: list[str] = field(default_factory=list)
    redirects: list[tuple[str, str]] = field(default_factory=list)
    piped: bool = False
    heredoc: bool = False
    stdin_redirect: bool = False


def _segments(tokens: list[str]) -> tuple[list[_Segment], bool]:
    """Split tokens into simple commands. Returns (segments, defines_function)."""
    items: list[tuple[bool, str]] = []  # (is_operator, text)
    for token in tokens:
        if _is_punct(token):
            items.extend((True, op) for op in _split_ops(token))
        else:
            items.append((False, token))
    segments: list[_Segment] = []
    current = _Segment()
    defines_function = False
    i = 0
    while i < len(items):
        is_op, text = items[i]
        if is_op and text in _SEPARATORS:
            if text == "(" and i + 1 < len(items) and items[i + 1] == (True, ")"):
                defines_function = True
            if current.words or current.redirects:
                segments.append(current)
            current = _Segment(piped=text in ("|", "|&"))
            i += 1
            continue
        if is_op:
            if i + 1 >= len(items) or items[i + 1][0]:
                raise _ParseError(f"redirection {text} has no target")
            current.redirects.append((text, items[i + 1][1]))
            i += 2
            continue
        current.words.append(text)
        i += 1
    if current.words or current.redirects:
        segments.append(current)
    return segments, defines_function


def _split_args(
    args: Sequence[str], value_opts: frozenset[str]
) -> tuple[list[str], list[tuple[str, str]]]:
    """Return (positionals, [(option, value)]) for a getopt-style argument list."""
    positionals: list[str] = []
    values: list[tuple[str, str]] = []
    i = 0
    end_of_options = False
    while i < len(args):
        arg = args[i]
        if end_of_options or arg == "-" or not arg.startswith("-"):
            positionals.append(arg)
        elif arg == "--":
            end_of_options = True
        elif arg.startswith("--"):
            name, eq, value = arg.partition("=")
            if eq:
                values.append((name, value))
            elif name in value_opts and i + 1 < len(args):
                values.append((name, args[i + 1]))
                i += 1
        else:
            for j, ch in enumerate(arg[1:], start=1):
                opt = "-" + ch
                if opt in value_opts:
                    rest = arg[j + 1:]
                    if rest:
                        values.append((opt, rest))
                    elif i + 1 < len(args):
                        values.append((opt, args[i + 1]))
                        i += 1
                    break
        i += 1
    return positionals, values


def _safe_resolve(path: Path) -> Path | None:
    try:
        return path.resolve(strict=False)
    except (OSError, RuntimeError, ValueError):
        return None


def _under(path: Path, base: Path, *, fold_case: bool) -> bool:
    p, b = str(path), str(base).rstrip("/")
    if fold_case:
        p, b = p.lower(), b.lower()
    return p == b or p.startswith(b + "/") or (b == "" and p.startswith("/"))


# ---------------------------------------------------------------------------
# Analysis
# ---------------------------------------------------------------------------


class _Analysis:
    def __init__(self, cwd: Path | None, roots: list[Path], home: Path) -> None:
        self.home = home
        self.roots = roots
        self.cwds: list[Path | None] = [cwd]
        self.read_only = True
        self.confident = True
        self.network = False
        self.sudo = False
        self.offers_always = True
        self.refusal: str | None = None
        self.reasons: list[str] = []
        self.outside: list[str] = []

    # -- recording ---------------------------------------------------------

    def risky(self, reason: str, *, confident: bool = True) -> None:
        self.read_only = False
        if not confident:
            self.confident = False
        if reason not in self.reasons:
            self.reasons.append(reason)

    def refuse(self, message: str) -> None:
        self.risky("refused: " + message)
        if self.refusal is None:
            self.refusal = message

    def result(self) -> CommandAssessment:
        if self.outside:
            self.risky(_OUTSIDE_REASON)
        offers_always = (
            self.offers_always and not self.sudo and not self.outside and self.refusal is None
        )
        return CommandAssessment(
            read_only=self.read_only and self.refusal is None,
            reasons=tuple(self.reasons),
            network=self.network,
            sudo=self.sudo,
            outside_writes=tuple(self.outside),
            refusal=self.refusal,
            confident=self.confident,
            offers_always=offers_always,
        )

    # -- paths ---------------------------------------------------------------

    def _tilde_variants(self, token: str) -> list[str]:
        # Expand ~ the way bash does, but keep the literal too: a quoted '~' is a
        # plain directory name and the classifier can't tell the two apart.
        if token == "~" or token.startswith("~/"):
            return [str(self.home) + token[1:], token]
        return [token]

    def _resolve_all(self, token: str) -> list[Path | None]:
        out: list[Path | None] = []
        for variant in self._tilde_variants(token):
            path = Path(variant)
            if path.is_absolute():
                out.append(_safe_resolve(path))
            else:
                out.extend(None if c is None else _safe_resolve(c / path) for c in self.cwds)
        return out

    def _is_protected_home(self, path: Path) -> bool:
        if not _under(path, self.home, fold_case=True) or len(str(path)) <= len(str(self.home)):
            return False
        first = str(path)[len(str(self.home)) + 1:].split("/", 1)[0]
        return first.startswith(".") or first.lower() == "library"

    def write(self, token: str) -> None:
        for path in self._resolve_all(token):
            if path is None:
                self.risky("writes to a path whose location can't be determined",
                           confident=False)
                continue
            inside = any(_under(path, root, fold_case=False) for root in self.roots)
            if not inside or self._is_protected_home(path):
                text = str(path)
                if text not in self.outside:
                    self.outside.append(text)

    def _sensitive_path(self, path: Path) -> bool:
        return bool(_SENSITIVE_TEXT_RE.search(str(path)))

    def check_reads(self, tokens: Sequence[str]) -> None:
        for token in tokens:
            candidates = [token]
            if "=" in token:
                candidates.append(token.split("=", 1)[1])
            if token.startswith("-") and not token.startswith("--") and len(token) > 2:
                candidates.append(token[2:])
            for candidate in candidates:
                if candidate and self._candidate_is_sensitive(candidate):
                    self.risky(SENSITIVE_READ_REASON)
                    return

    def _candidate_is_sensitive(self, candidate: str) -> bool:
        if _SENSITIVE_TEXT_RE.search(candidate):
            return True
        for variant in self._tilde_variants(candidate):
            if _GLOB_CHARS & set(variant) and self._glob_is_sensitive(variant):
                return True
        return any(p is not None and self._sensitive_path(p)
                   for p in self._resolve_all(candidate))

    def _glob_is_sensitive(self, pattern: str) -> bool:
        bases = [None] if os.path.isabs(pattern) else self.cwds
        for base in bases:
            if base is None and not os.path.isabs(pattern):
                continue
            # include_hidden over-approximates bash (dotglob may be on in the session).
            matches = glob.iglob(pattern, root_dir=base, include_hidden=True)
            for count, match in enumerate(itertools.islice(matches, _GLOB_LIMIT + 1)):
                if count >= _GLOB_LIMIT:
                    self.risky("matches too many files to check", confident=False)
                    return False
                full = Path(match) if base is None else base / match
                resolved = _safe_resolve(full)
                if self._sensitive_path(full) or (
                    resolved is not None and self._sensitive_path(resolved)
                ):
                    return True
        return False

    def check_recursive_reads(self, dirs: Sequence[str]) -> None:
        """A recursive content search over a tree reads every file in it."""
        protected = [self.home / ".ssh", self.home / "Library" / "Keychains"]
        for token in dirs:
            for path in self._resolve_all(token):
                if path is None or not path.is_dir():
                    continue
                if any(_under(p, path, fold_case=True) for p in protected):
                    self.risky(SENSITIVE_READ_REASON)
                    return
                try:
                    names = [entry.name for entry in os.scandir(path)]
                except OSError:
                    continue
                if any(name.startswith(".env") or ".keychain" in name for name in names):
                    self.risky(SENSITIVE_READ_REASON)
                    return

    # -- driver -------------------------------------------------------------

    def run(self, command: str) -> None:
        if not command.strip():
            self.risky("empty command", confident=False)
            return
        if _CONTROL_RE.search(command):
            self.risky("contains control characters", confident=False)
            return
        scan = _scan(command)
        if scan.unterminated:
            self.risky("has unbalanced quotes and can't be parsed", confident=False)
            return
        if scan.cmd_subst:
            self.risky("uses command substitution ($(...) or backticks)", confident=False)
        if scan.proc_subst:
            self.risky("uses process substitution", confident=False)
        if scan.var_expansion:
            self.risky("uses shell expansion ($...) whose value can't be checked",
                       confident=False)
        if scan.brace_expansion:
            self.risky("uses brace expansion", confident=False)
        try:
            tokens = _tokenize(scan.text)
        except ValueError:
            self.risky("can't be parsed", confident=False)
            return
        if [t for t in tokens if _is_punct(t)] != scan.op_runs:
            self.risky("contains quoted or escaped shell operators", confident=False)
        if any(_TILDE_OTHER_RE.search(t) for t in tokens):
            self.risky("uses ~user or ~+ expansion", confident=False)
        try:
            segments, defines_function = _segments(tokens)
        except _ParseError:
            self.risky("can't be parsed", confident=False)
            return
        if defines_function:
            self.risky("defines a shell function", confident=False)
        if not segments:
            self.risky("contains no command", confident=False)
            return
        for segment in segments:
            self.segment(segment)

    def segment(self, seg: _Segment) -> None:
        for op, target in seg.redirects:
            self.redirect(op, target, seg)
        words = seg.words
        assigns = 0
        while assigns < len(words) and _ASSIGN_RE.match(words[assigns]):
            assigns += 1
        if assigns:
            self.risky("sets environment variables", confident=False)
        words = words[assigns:]
        if not words:
            return
        self.check_reads(words)
        self.program(words, seg, depth=0)

    def redirect(self, op: str, target: str, seg: _Segment) -> None:
        if op in (">", ">>", ">|", "&>", "&>>", ">&", "<>"):
            if op == ">&" and (target.isdigit() or target == "-"):
                return  # fd duplication such as 2>&1
            if target == "/dev/null" and op != "<>":
                return
            self.risky("redirects output to a file")
            self.write(target)
            if op == "<>":
                self.check_reads([target])
        elif op in ("<", "<&"):
            if op == "<&" and (target.isdigit() or target == "-"):
                return
            seg.stdin_redirect = True
            self.check_reads([target])
        else:  # << and <<<
            seg.heredoc = True
            self.risky("uses a here-document or here-string", confident=False)

    def program(self, words: Sequence[str], seg: _Segment, depth: int) -> None:
        if depth > 6:
            self.risky("nests too many command wrappers", confident=False)
            return
        raw, args = words[0], list(words[1:])
        if _GLOB_CHARS & set(raw):
            self.risky(f"runs a program named by a pattern ({raw})", confident=False)
            return
        if "/" in raw:
            if os.path.normpath(os.path.dirname(raw) or ".") not in _SYSTEM_BIN_DIRS:
                self.risky(f"runs a program by path ({raw})", confident=False)
                return
        name = os.path.basename(raw).lower() if "/" in raw else raw.lower()

        if name in _APP_CONTROL:
            self.refuse(APP_CONTROL_REFUSAL)
        elif name == "defaults":
            positionals, _ = _split_args(args, frozenset())
            if positionals and positionals[0].lower() in _DEFAULTS_WRITES:
                self.refuse(APP_CONTROL_REFUSAL)
            else:
                self.risky("reads or changes app preferences (defaults)")
        elif name in _FULL_SCREEN:
            self.refuse(_INTERACTIVE_REFUSAL.format(name=name))
        elif name in _PASSWORD_PROGRAMS:
            self.refuse(_PASSWORD_REFUSAL.format(name=name))
        elif name == "sudoedit":
            self.sudo = True
            self.refuse(_SUDO_EDIT_REFUSAL)
        elif name == "sudo":
            self.sudo_command(args, seg, depth)
        elif name == "ssh":
            self.ssh(args)
        elif name in _DYNAMIC:
            self.risky(f"evaluates dynamic code ({name})", confident=False)
            if name == "exec":
                inner = [a for a in args if not a.startswith("-")]
                if inner:
                    self.program(inner, seg, depth + 1)
        elif name == "env":
            self.env(args, seg, depth)
        elif name in _WRAPPERS:
            self.wrapper(name, args, seg, depth)
        elif name in _SHELLS:
            self.interpreter(name, args, seg, shell=True)
        elif name in _REPLS or _PYTHON_RE.match(name) or name in _INTERPRETERS:
            self.interpreter(name, args, seg, shell=False)
        elif name in _SHELL_KEYWORDS:
            self.risky(f"uses shell syntax the classifier doesn't analyse ({name})",
                       confident=False)
        elif name == "open":
            self.risky("opens an app or file")
            self.offers_always = False
        elif name == "git":
            self.git(args)
        elif name in _NETWORK:
            self.network_program(name, args)
        elif name in _WRITERS:
            self.writer(name, args)
        elif name == "kill":
            self.risky("sends signals to processes")
        elif name == "dd":
            self.risky("writes data (dd)")
            for arg in args:
                if arg.startswith("of="):
                    self.write(arg[3:])
        elif name == "cd":
            self.cd(args)
        elif name in ("find", "file", "date", "ps"):
            self.read_only_with_flags(name, args)
        elif name in _READ_ONLY_PLAIN:
            if name in ("grep", "rg"):
                self.search(name, args)
        else:
            self.risky(f"unrecognized program '{name}'", confident=False)

    # -- program handlers ---------------------------------------------------

    def sudo_command(self, args: list[str], seg: _Segment, depth: int) -> None:
        self.sudo = True
        self.risky("runs as root (sudo)")
        flags: set[str] = set()
        i = 0
        while i < len(args):
            arg = args[i]
            if arg == "--":
                i += 1
                break
            if arg.startswith("--"):
                name, eq, _ = arg.partition("=")
                flags.add(name)
                if not eq and name in _SUDO_LONG_VALUE:
                    i += 1
                i += 1
                continue
            if arg.startswith("-") and len(arg) > 1:
                for j, ch in enumerate(arg[1:], start=1):
                    flags.add("-" + ch)
                    if ch in _SUDO_VALUE_CHARS:
                        if j == len(arg) - 1:
                            i += 1  # value is the next word
                        break
                i += 1
                continue
            break
        inner = args[i:]
        if flags & {"-S", "--stdin", "-A", "--askpass"}:
            self.refuse(_SUDO_PASSWORD_REFUSAL)
            return
        if flags & {"-e", "--edit"}:
            self.refuse(_SUDO_EDIT_REFUSAL)
            return
        if flags & {"-D", "--chdir"}:
            self.risky("changes directory as root", confident=False)
        shell = flags & {"-s", "--shell", "-i", "--login"}
        if not inner:
            if shell:
                self.refuse(_SUDO_SHELL_REFUSAL)
            return
        if shell:
            self.risky("runs through a root shell", confident=False)
        self.program(inner, seg, depth + 1)

    def ssh(self, args: list[str]) -> None:
        self.network = True
        self.risky("uses the network (ssh)")
        positionals: list[str] = []
        flags: set[str] = set()
        i = 0
        while i < len(args):
            arg = args[i]
            if positionals or not arg.startswith("-") or arg == "-":
                positionals.append(arg)
            elif arg == "--":
                positionals.extend(args[i + 1:])
                break
            else:
                for j, ch in enumerate(arg[1:], start=1):
                    flags.add(ch)
                    if ch in _SSH_VALUE_CHARS:
                        if j == len(arg) - 1:
                            i += 1
                        break
            i += 1
        if len(positionals) == 1 and not (flags & _SSH_NO_SESSION_FLAGS):
            self.refuse(_SSH_REFUSAL)

    def env(self, args: list[str], seg: _Segment, depth: int) -> None:
        if all(a in ("-0", "--null") for a in args):
            return  # prints the environment
        i = 0
        while i < len(args):
            arg = args[i]
            if arg in ("-S", "--split-string") or arg.startswith(("-S", "--split-string=")):
                self.risky("runs a command string through env -S", confident=False)
                return
            if arg in ("-u", "-P", "-C", "--unset", "--chdir"):
                i += 2
                continue
            if arg.startswith("-"):
                i += 1
                continue
            if _ASSIGN_RE.match(arg):
                self.risky("sets environment variables", confident=False)
                i += 1
                continue
            break
        self.risky("runs a command through env")
        if args[i:]:
            self.program(args[i:], seg, depth + 1)

    def wrapper(self, name: str, args: list[str], seg: _Segment, depth: int) -> None:
        value_opts, skip = _WRAPPERS[name]
        i = 0
        while i < len(args) and args[i].startswith("-") and args[i] != "-":
            if args[i] == "--":
                i += 1
                break
            i += 2 if args[i] in value_opts else 1
        i += skip
        self.risky(f"runs another command through {name}", confident=name != "xargs")
        if args[i:]:
            self.program(args[i:], seg, depth + 1)

    def interpreter(self, name: str, args: list[str], seg: _Segment, *, shell: bool) -> None:
        if seg.piped:
            kind = "a shell interpreter" if shell else "an interpreter"
            self.risky(f"pipes into {kind} ({name})", confident=False)
        elif seg.heredoc:
            self.risky(f"feeds a here-document into an interpreter ({name})", confident=False)
        elif not args and not seg.stdin_redirect and (
            name in _REPLS or _PYTHON_RE.match(name)
        ):
            self.risky("interactive REPL")
        elif shell:
            self.risky(f"runs a shell ({name})", confident=False)
        else:
            self.risky(f"runs arbitrary code ({name})", confident=False)

    def git(self, args: list[str]) -> None:
        unsafe_global: str | None = None
        i = 0
        while i < len(args):
            arg = args[i]
            if arg == "-C":
                i += 2
                continue
            if arg in _GIT_SAFE_GLOBALS:
                i += 1
                continue
            if arg.startswith("-"):
                unsafe_global = unsafe_global or arg
                i += 2 if arg in _GIT_VALUE_GLOBALS else 1
                continue
            break
        if i >= len(args):
            self.risky("runs git")
            return
        sub, rest = args[i], args[i + 1:]
        low = sub.lower()
        remote_sub = rest[0].lower() if rest else ""
        if (
            low in _GIT_NETWORK
            or (low == "remote" and remote_sub in {"update", "prune", "show", "set-head"})
            or (low == "archive" and any(r.startswith("--remote") for r in rest))
        ):
            self.network = True
            self.risky(f"uses the network (git {low})")
            if low == "clone":
                positionals = [r for r in rest if not r.startswith("-")]
                if len(positionals) >= 2:
                    self.write(positionals[-1])
            return
        if unsafe_global:
            self.risky(f"git option {unsafe_global} can change what git runs")
            return
        if sub in _GIT_READ_ONLY:
            for k, r in enumerate(rest):
                if r.startswith("--output"):
                    self.risky(f"git {sub} --output writes a file")
                    _, eq, target = r.partition("=")
                    if not eq and k + 1 < len(rest):
                        target = rest[k + 1]
                    if target:
                        self.write(target)
                    return
                if r == "--ext-diff" or r.startswith("--open-files-in-pager"):
                    self.risky(f"git {sub} {r} runs another program")
                    return
            if sub == "branch" and not _git_branch_read_only(rest):
                self.risky("changes branches (git branch)")
            return
        if low in _GIT_MUTATING:
            self.risky(f"changes git history or working tree (git {low})")
        else:
            self.risky(f"runs git {low}")

    def network_program(self, name: str, args: list[str]) -> None:
        self.network = True
        self.risky(f"uses the network ({name})")
        if name == "curl":
            _, values = _split_args(args, frozenset({"-o", "--output", "--output-dir"}))
            for opt, value in values:
                if opt in ("-o", "--output", "--output-dir"):
                    self.write(value)
            if any(a == "--remote-name" or (a.startswith("-") and not a.startswith("--")
                                            and "O" in a) for a in args):
                self.write(".")
        elif name == "wget":
            value_opts = frozenset({"-O", "--output-document", "-P", "--directory-prefix"})
            _, values = _split_args(args, value_opts)
            targets = [v for opt, v in values if opt in value_opts]
            for target in targets or ["."]:
                self.write(target)
        elif name in ("scp", "rsync"):
            positionals, _ = _split_args(args, frozenset({"-i", "-P", "-o", "-F", "-e"}))
            if len(positionals) >= 2 and ":" not in positionals[-1]:
                self.write(positionals[-1])

    def writer(self, name: str, args: list[str]) -> None:
        reason, mode, value_opts = _WRITERS[name]
        self.risky(reason)
        positionals, values = _split_args(args, value_opts)
        targets = [v for opt, v in values if opt in ("-t", "--target-directory")]
        if mode == "all":
            targets += positionals
        elif mode == "last":
            if not targets:
                targets = positionals[-1:] if len(positionals) >= 2 else ["."]
        else:  # after_first
            targets += positionals[1:]
        for target in targets:
            self.write(target)

    def cd(self, args: list[str]) -> None:
        positionals = [a for a in args if a == "-" or not a.startswith("-")]
        target = positionals[0] if positionals else None
        new: list[Path | None]
        if target is None:
            new = [self.home]
        elif target == "-":
            new = [None]
        else:
            new = self._resolve_all(target)
        # cd can fail, so later segments may still run in any earlier directory.
        merged: list[Path | None] = []
        for c in self.cwds + new:
            if c not in merged:
                merged.append(c)
        if len(merged) > _CWD_LIMIT:
            merged = merged[:_CWD_LIMIT] + [None]
        self.cwds = merged

    def read_only_with_flags(self, name: str, args: list[str]) -> None:
        if name == "find":
            bad = next((a for a in args if a in _FIND_UNSAFE), None)
            if bad:
                self.risky(f"find {bad} runs commands, deletes or writes files")
        elif name == "file":
            if any(a == "--compile" or (a.startswith("-") and not a.startswith("--")
                                        and "C" in a) for a in args):
                self.risky("file -C writes a compiled magic file")
        elif name == "date":
            if any(a in ("-s", "--set", "-f") or a.startswith("--set=") for a in args):
                self.risky("sets the system date")
                return
            positionals, _ = _split_args(args, frozenset({"-r", "-v", "-z", "-I"}))
            if any(not p.startswith("+") for p in positionals):
                self.risky("sets the system date")
        elif name == "ps":
            i = 0
            while i < len(args):
                arg = args[i]
                if arg in _PS_VALUE_OPTS:
                    i += 2
                    continue
                dashed = arg.startswith("-")
                if (dashed and "E" in arg) or (not dashed and "e" in arg):
                    self.risky("may show other processes' environment variables")
                    return
                i += 1

    def search(self, name: str, args: list[str]) -> None:
        if name == "rg" and any(a.startswith(("--pre", "--hostname-bin")) for a in args):
            self.risky("rg --pre runs another program")
        short = [a for a in args if a.startswith("-") and not a.startswith("--")]
        follows = (
            any(a in ("--follow", "--dereference-recursive") for a in args)
            or (name == "rg" and any("L" in a for a in short))
            or (name == "grep" and any("R" in a or "S" in a for a in short))
        )
        if follows:
            # A symlink deep in the tree could lead anywhere, e.g. into ~/.ssh.
            self.risky("searches recursively following symlinks", confident=False)
        explicit_pattern = any(
            a in ("-e", "-f", "--regexp", "--file") or a.startswith(("--regexp=", "--file="))
            or (a.startswith("-") and not a.startswith("--") and a[1:2] in ("e", "f"))
            for a in args
        )
        if name == "grep":
            recursive = any(
                a in ("--recursive", "--dereference-recursive", "--directories=recurse")
                or (a.startswith("-") and not a.startswith("--") and ("r" in a or "R" in a))
                for a in args
            ) or any(a == "-d" and b == "recurse" for a, b in zip(args, args[1:], strict=False))
            if not recursive:
                return
        positionals = [a for a in args if not a.startswith("-")]
        dirs = positionals if explicit_pattern else positionals[1:]
        self.check_recursive_reads(dirs or ["."])


def _git_branch_read_only(rest: Sequence[str]) -> bool:
    listing = any(r in ("--list", "-l") for r in rest)
    for r in rest:
        if r.startswith("--"):
            if r.split("=", 1)[0] not in _GIT_BRANCH_READ_ONLY_LONG:
                return False
        elif r.startswith("-") and len(r) > 1:
            if any(c not in "arvlqi" for c in r[1:]):
                return False
        elif not listing:
            return False
    return True


def classify(
    command: str,
    *,
    cwd: Path,
    allowed_roots: Sequence[Path],
    home: Path,
) -> CommandAssessment:
    """Classify one shell command line for the approval card.

    ``cwd`` is the session's current directory, ``allowed_roots`` the folders
    the shell may write to, and ``home`` the owner's home folder (for ``~``
    and the protected home paths).
    """
    home_resolved = _safe_resolve(Path(home)) or Path(home)
    roots = [r for r in (_safe_resolve(Path(root)) for root in allowed_roots) if r is not None]
    analysis = _Analysis(_safe_resolve(Path(cwd)), roots, home_resolved)
    analysis.run(command)
    return analysis.result()
