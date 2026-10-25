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
import stat
import tempfile
import time
from collections import Counter
from collections.abc import Callable, Collection, Iterator, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlsplit

from agent_host.adapters.tools._path_security import default_blocked_set
from agent_host.adapters.tools.shell.program_paths import is_tool_cache_path
from agent_host.contracts.ports.roots import BlockedSet, fold_path


_REGISTRY_HOSTS = {
    "pip": frozenset({"pypi.org", "files.pythonhosted.org"}),
    "pip3": frozenset({"pypi.org", "files.pythonhosted.org"}),
    "uv": frozenset({"pypi.org", "files.pythonhosted.org"}),
    "npm": frozenset({"registry.npmjs.org"}),
    "pnpm": frozenset({"registry.npmjs.org"}),
    "yarn": frozenset({"registry.npmjs.org"}),
    "cargo": frozenset({"crates.io", "static.crates.io", "index.crates.io"}),
    "go": frozenset({"proxy.golang.org", "sum.golang.org"}),
    "brew": frozenset({"formulae.brew.sh", "ghcr.io"}),
}


def infer_network_hosts(command: str) -> frozenset[str] | None:
    """Conservative host scope; never authorizes a command or changes read-only rules.

    Dynamic destinations and unsupported commands have no inferred scope. With the
    experimental flag enabled, the plugin refuses them rather than widening egress.
    """
    from agent_host.adapters.tools.shell.egress_proxy import normalise_host

    if "$" in command or "`" in command:
        return None
    scan = _scan(command)
    if scan.unterminated:
        return None
    try:
        segments, functions = _segments(_tokenize(scan.text))
        if functions:
            return None
        hosts: set[str] = set()
        for segment in segments:
            words = list(segment.words)
            while words and _ASSIGN_RE.match(words[0]):
                words.pop(0)
            if not words:
                continue
            name = os.path.basename(words[0]).lower()
            if name in _REGISTRY_HOSTS:
                hosts.update(_REGISTRY_HOSTS[name])
                continue
            if name in {"cd", "echo", "printf", "pwd", "true", "false"}:
                continue
            if name not in {"curl", "wget"} and not (name == "git" and words[1:2] == ["clone"]):
                return None
            urls = [word for word in words[1:] if "://" in word]
            if not urls:
                return None
            for url in urls:
                parsed = urlsplit(url)
                if (parsed.scheme not in {"http", "https"} or not parsed.hostname
                        or parsed.username is not None or parsed.password is not None
                        or (name == "git" and parsed.scheme != "https")):
                    return None
                hosts.add(normalise_host(parsed.hostname))
        return frozenset(hosts) if 0 < len(hosts) <= 32 else None
    except (ValueError, _ParseError):
        return None

APP_CONTROL_REFUSAL = "Use computer use to control apps."

_INTERACTIVE_REFUSAL = (
    "'{name}' needs an interactive terminal (full-screen program, editor or pager), "
    "which the shell tool doesn't support. To read a file, use `files read` with a line "
    "range; otherwise use a non-interactive command such as cat, head, grep or sed -n."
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
_OUTSIDE_REASON = "writes outside the allowed folders"
_PROTECTED_REASON = "writes a protected file"
#: Ruling 77j: a write inside a repository's .git outside the allowlist below (or outside
#: the allowed folders). The sandbox denies it; no grant can re-open it.
GIT_PROTECTED_REASON = (
    "writes a protected file inside a repository's .git folder (the sandbox allows only "
    "git's ordinary data there: objects, refs, logs, index, HEAD and merge/rebase state)"
)
#: Ruling 84a: a write whose last path component is HEAD (any case) anywhere but git's own HEAD
#: locations in a git folder. The sandbox denies it for every run (a planted HEAD, with objects/, refs/ and config next to
#: it, makes git read a working copy as a bare repository); no grant can re-open it.
HEAD_NAME_REASON = (
    "creates or changes a file named HEAD where git doesn't keep one (the sandbox denies it: "
    "with it, git could read a folder as a repository and run its settings)"
)
#: Ruling 84b: the card text for an approved network run. SBPL can't limit a server to
#: loopback, so the card says what the run may do.
NETWORK_CARD_TEXT = (
    "uses the network; servers it starts can be reached from other devices on your network"
)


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
    # For read-only git commands: the command S4 executes instead of the raw
    # text, with config that stops repo or user settings from running programs.
    hardened_command: str | None = None
    # Environment S4 sets when executing hardened_command (empty otherwise).
    env_overrides: dict[str, str] = field(default_factory=dict)
    # Filter S4a applies to the output before redaction and capping (Ruling
    # 59): "git_sensitive" (git_output.filter_git_output) for hardened git
    # reads that can print file contents, else None.
    output_filter: str | None = None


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
_GIT_NETWORK = frozenset({
    "push", "pull", "fetch", "clone", "ls-remote", "submodule", "maintenance", "lfs",
    "send-email", "request-pull",
})
_GIT_MUTATING = frozenset({
    "reset", "checkout", "rebase", "commit", "merge", "cherry-pick", "revert", "stash",
    "restore", "switch", "clean", "rm", "mv", "add", "tag", "am", "apply", "gc", "prune",
    "filter-branch", "filter-repo", "reflog", "update-ref", "notes", "worktree", "init",
    "config", "branch",
})
# The card-less git reads that take revisions (Ruling 64): diff, show and log
# are parsed and rebuilt by _git_rev_args. status takes none; branch takes
# commits only as filter values (--contains, --merged, --points-at) and prints
# ref names, never paths or file contents, so it runs as written.
_GIT_DIFF_READS = frozenset({"diff", "show", "log"})
# Ruling 50: subcommands that read history judge path arguments by name only.
_GIT_HISTORY_READS = frozenset({
    "diff", "show", "log", "blame", "grep", "whatchanged", "cat-file", "format-patch",
    "archive", "annotate", "difftool", "range-diff",
})
# First layer: prepended to every auto-approved git read (status, branch, diff,
# show, log) so repo or user config can't start programs. It covers the
# fsmonitor hook (core.fsmonitor=), every repo hook such as post-index-change
# run by the index refresh (core.hooksPath=/dev/null), the pager
# (core.pager=cat, --no-pager), signature verifiers (gpg.*.program=false,
# log.showSignature=false) and the optional index write (--no-optional-locks).
# diff/show/log also get --no-ext-diff --no-textconv (diff.external, textconv
# drivers), and env_overrides sets GIT_NO_LAZY_FETCH=1 so a partial clone can't
# run remote.*.uploadpack. The second layer is the S3 shell environment:
# GIT_CONFIG_NOSYSTEM, GIT_ATTR_SOURCE set to the empty tree (worktree
# .gitattributes can't bind filter drivers), GIT_NO_LAZY_FETCH and hooksPath.
# Residual (documented): filter drivers bound by $GIT_DIR/info/attributes still
# apply; they run inside the sandbox, which bounds what they can write.
_GIT_HARDENING_GLOBALS = (
    "-c", "core.fsmonitor=", "-c", "core.hooksPath=/dev/null", "-c", "core.pager=cat",
    "-c", "gpg.program=false", "-c", "gpg.ssh.program=false", "-c", "gpg.x509.program=false",
    "-c", "log.showSignature=false",
    # Repo config that would move or rewrite the file headers the Ruling 59
    # output filter reads (the matching options are never auto-approved).
    "-c", "diff.srcPrefix=a/", "-c", "diff.dstPrefix=b/", "-c", "diff.noprefix=false",
    "-c", "diff.mnemonicPrefix=false", "-c", "diff.relative=false",
    "--no-optional-locks", "--no-pager",
)
# GIT_LITERAL_PATHSPECS=1 or GIT_NOGLOB_PATHSPECS=1 (exported earlier in the
# session) would turn the Ruling 53 exclusions into literal paths, and
# GIT_GLOB_PATHSPECS=1 would stop their "*" from matching "/", so all three
# are pinned off.
_GIT_HARDENING_ENV = {"GIT_NO_LAZY_FETCH": "1", "GIT_LITERAL_PATHSPECS": "0",
                      "GIT_GLOB_PATHSPECS": "0", "GIT_NOGLOB_PATHSPECS": "0"}
# Ruling 53: name checks can't see what `git log -p`, `git show <commit>`,
# `git diff A B` or a directory pathspec print from history, so every
# auto-approved git read that can print file contents gets exclusion
# pathspecs appended (_GIT_SENSITIVE_EXCLUDES, generated from the same table
# as _SENSITIVE_TEXT_RE plus *.pem, below) and git itself never prints a
# sensitive file. `top` anchors them at the repo root whatever the directory
# (or -C), and exclusions are additive, so pathspecs the model supplies can't
# cancel them. Templates (.env.example ...) are excluded too: simpler, safe.
# `git log` options that print no file contents (names and stats only). Any
# other option (-p, -u, -U, --patch, --cc, -m, --raw, -L, --word-diff ...)
# makes a log content-printing.
_GIT_LOG_NO_CONTENT = frozenset({
    "--oneline", "--graph", "--decorate", "--no-decorate", "--all", "--branches", "--tags",
    "--remotes", "--since", "--after", "--until", "--before", "--author", "--committer",
    "--grep", "--invert-grep", "--all-match", "--format", "--pretty", "--abbrev-commit",
    "--no-abbrev-commit", "--abbrev", "--date", "--relative-date", "--reverse", "--merges",
    "--no-merges", "--first-parent", "--max-count", "--skip", "--name-only", "--name-status",
    "--stat", "--shortstat", "--numstat", "--summary", "--follow", "--left-right",
    "--topo-order", "--date-order", "--no-color", "--color", "--source",
    "--regexp-ignore-case", "-i", "-n",
})
_GIT_LOG_COUNT_RE = re.compile(r"-\d+|-n\d+")
# git show/diff options that select a set of refs: a ref (a tag, say) can
# point at a blob, which pathspecs don't filter, or at a subtree, which
# rebases its paths past the exclusions (fix round 5, N1), and ref targets are
# never peeled, so these are never auto-approved on show or diff. git log
# walks only commits, so there they stay card-less (tested with real git).
_GIT_SHOW_REF_SETS = frozenset({
    "--all", "--tags", "--branches", "--remotes", "--glob", "--exclude", "--exclude-hidden",
    "--stdin", "--alternate-refs", "--reflog", "--bisect", "--indexed-objects",
    "--walk-reflogs", "-g", "--single-worktree",
})
# git show/log/diff options that take the next word as their value, measured
# with git 2.54 (the word after each was a blob id; none printed it). Their
# values are not revisions, so they are not peeled; and one followed by "--"
# takes the "--" as its value, so then "--" is no separator (Ruling 55).
_GIT_VALUE_OPTIONS = frozenset({
    "-n", "--max-count", "--skip", "--since", "--after", "--until", "--before", "--author",
    "--committer", "--grep", "--grep-reflog", "--min-age", "--max-age", "-S", "-G", "-I", "-O",
    "--date", "--encoding", "--decorate-refs", "--decorate-refs-exclude", "--diff-filter",
    "--word-diff-regex", "--color-moved-ws", "--anchored", "--find-object", "--skip-to",
    "--rotate-to", "--output-indicator-new", "--line-prefix", "--src-prefix", "--dst-prefix",
    "--inter-hunk-context", "--diff-algorithm", "--diff-merges", "-l", "--since-as-filter",
})
_GIT_RUNS_PROGRAMS = ("--ext-diff", "--textconv", "--open-files-in-pager")
# Exact options that are also prefixes of the dangerous ones above.
_GIT_SAFE_PREFIX_OPTIONS = frozenset({"--text"})
_DATE_LONG_OK = frozenset({
    "--utc", "--universal", "--date", "--reference", "--iso-8601", "--rfc-3339",
    "--rfc-email", "--rfc-2822", "--debug", "--help", "--version",
})
_GREP_LONG = frozenset({
    "--extended-regexp", "--fixed-strings", "--basic-regexp", "--perl-regexp", "--regexp",
    "--file", "--ignore-case", "--no-ignore-case", "--word-regexp", "--line-regexp",
    "--null-data", "--no-messages", "--invert-match", "--version", "--help", "--max-count",
    "--byte-offset", "--line-number", "--line-buffered", "--with-filename", "--no-filename",
    "--label", "--only-matching", "--quiet", "--silent", "--binary-files", "--text",
    "--directories", "--devices", "--recursive", "--dereference-recursive", "--include",
    "--exclude", "--exclude-from", "--exclude-dir", "--include-dir",
    "--files-without-match", "--files-with-matches", "--count", "--initial-tab", "--null",
    "--before-context", "--after-context", "--context", "--color", "--colour", "--binary",
    "--bz2decompress", "--decompress", "--mmap", "--no-group-separator",
    "--group-separator",
})
_GREP_LONG_VALUES = frozenset({
    "--regexp", "--file", "--max-count", "--label", "--binary-files", "--directories",
    "--devices", "--include", "--exclude", "--exclude-from", "--exclude-dir", "--include-dir",
    "--before-context", "--after-context", "--group-separator",
})
_RG_LONG_VALUES = frozenset({
    "--regexp", "--file", "--after-context", "--before-context", "--context", "--colors",
    "--color", "--context-separator", "--dfa-size-limit", "--encoding", "--engine",
    "--field-context-separator", "--field-match-separator", "--glob", "--iglob",
    "--ignore-file", "--max-columns", "--max-count", "--max-depth", "--maxdepth",
    "--max-filesize", "--path-separator", "--pre", "--pre-glob", "--regex-size-limit",
    "--replace", "--sort", "--sortr", "--threads", "--type", "--type-add", "--type-clear",
    "--type-not", "--hostname-bin", "--hyperlink-format",
})
_RG_LONG = _RG_LONG_VALUES | frozenset({
    "--binary", "--block-buffered", "--byte-offset", "--case-sensitive", "--column",
    "--count", "--count-matches", "--crlf", "--debug", "--files", "--files-with-matches",
    "--files-without-match", "--fixed-strings", "--follow", "--glob-case-insensitive",
    "--heading", "--no-heading", "--help", "--hidden", "--no-hidden", "--ignore-case",
    "--ignore-file-case-insensitive", "--include-zero", "--invert-match", "--json",
    "--line-buffered", "--line-number", "--line-regexp", "--max-columns-preview", "--mmap",
    "--multiline", "--multiline-dotall", "--no-config", "--no-ignore", "--no-ignore-dot",
    "--no-ignore-exclude", "--no-ignore-files", "--no-ignore-global", "--no-ignore-messages",
    "--no-ignore-parent", "--no-ignore-vcs", "--no-line-number", "--no-messages",
    "--no-mmap", "--no-pcre2-unicode", "--no-require-git", "--no-unicode", "--null",
    "--null-data", "--one-file-system", "--only-matching", "--passthru", "--pcre2",
    "--pcre2-version", "--pretty", "--quiet", "--search-zip", "--smart-case", "--stats",
    "--stop-on-nonmatch", "--text", "--trim", "--type-list", "--unrestricted", "--version",
    "--vimgrep", "--with-filename", "--no-filename", "--word-regexp",
    "--auto-hybrid-regex", "--no-auto-hybrid-regex", "--no-follow", "--ignore",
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
#: Ruling 77e: environment variables a command may be given without losing confidence;
#: anything else can feed a program options or another program (TAR_OPTIONS, RSYNC_RSH,
#: GIT_SSH_COMMAND, LD_PRELOAD, ...).
_SAFE_ENV_NAMES = frozenset({"LANG", "TZ", "NO_COLOR", "CLICOLOR", "COLUMNS", "LINES"})
_SAFE_ENV_VALUES = {"TERM": "dumb", "PAGER": "cat", "GIT_PAGER": "cat"}
ENV_INJECTION_REASON = (
    "sets environment variables a program may read as options or as a program to run")


def _env_assignment_safe(word: str) -> bool:
    """``NAME=value`` (or a bare ``NAME`` for export) is in the small safe set."""
    name, _, value = word.partition("=")
    name = name.split("[", 1)[0].rstrip("+")
    if name in _SAFE_ENV_NAMES or name.startswith("LC_"):
        return True
    return _SAFE_ENV_VALUES.get(name) == value
_TILDE_OTHER_RE = re.compile(r"^~[^/]|=~[^/]")
_GLOB_CHARS = frozenset("*?[")
# Sensitive names: ONE table that generates the name regex the classifier uses
# (_SENSITIVE_TEXT_RE and its fast form) and the pathspecs that keep git from
# printing such files from history (_GIT_SENSITIVE_EXCLUDES), so the two can't
# drift. Brief: ~/.ssh/**, **/.env*, ~/Library/Keychains/**, *.keychain*. Also
# the credential stores from memory/guardrails.SENSITIVE_PATH_PATTERNS
# (read_document's raised tier), minus its folder-wide /Library/, /System/ and
# /private/ markers, which would card nearly every path (on macOS /tmp
# resolves under /private). Kinds, as regexes over a path (case-insensitive;
# "start" is the text start or one of / : =):
#   component  start + T + (/ or end)    a file or folder named T
#   prefix     start + T                 a name starting with T
#   last       start + T + end           the last name is T
#   substring  T anywhere
#   suffix     T + end
#
# Each row also lists the git pathspecs (Ruling 53) that exclude every path its
# regex matches. They use git's default pathspec matching, where "*" and "?"
# also match "/", so "*X*" covers X as a file or folder name at any depth;
# rows may share a pattern (a character class standing for several names).
# git spends about 2 ms per pattern per `git log -p` on a 10k-file repo, so
# the forms are chosen for few patterns: test_shell_classifier.py checks with
# git itself that no path the regex matches escapes them, and lists the few
# ordinary names they also hide.
_NAME_TABLE: tuple[tuple[str, str, tuple[str, ...]], ...] = (
    ("component", ".ssh", ("*.ssh*",)),
    ("component", ".aws", ("*.aws*",)),
    ("component", ".gcp", ("*.gcp*",)),
    ("component", ".gnupg", ("*.gnupg*",)),
    ("component", ".docker", ("*.docker", "*.docker?", "*.docker/*")),  # not .dockerignore
    ("component", ".kube", ("*.kube*",)),
    # Exact, so webpack.config.js and web.config stay visible.
    ("component", ".config", (".config", ".config?*", "*[/:=].config", "*[/:=].config?*")),
    ("prefix", ".env", (".env*", "*[/:=].env*")),
    ("substring", "library/keychains", ("*library/[kc][eo][yo]*",)),
    ("substring", ".keychain", ("*.key*",)),
    ("substring", "library/cookies", ("*library/[kc][eo][yo]*",)),
    ("last", ".netrc", ("*.n[ep][tm]rc*",)),
    ("last", ".git-credentials", ("*.git-credentials*",)),
    ("last", ".npmrc", ("*.n[ep][tm]rc*",)),
    ("last", ".pypirc", ("*.pypirc*",)),
    ("substring", "credentials.json", ("*credentials.json*",)),
    ("prefix", "id_rsa", ("*id_[rde][sdc]*",)),
    ("prefix", "id_dsa", ("*id_[rde][sdc]*",)),
    ("prefix", "id_ecdsa", ("*id_[rde][sdc]*",)),
    ("prefix", "id_ed25519", ("*id_[rde][sdc]*",)),
    ("suffix", ".key", ("*.key*",)),
    ("suffix", ".p12", ("*.p[1f][2x]*",)),
    ("suffix", ".pfx", ("*.p[1f][2x]*",)),
)
# Names that count by name only when reading git history (Ruling 50: in the
# working tree a .pem is judged by its content).
_HISTORY_ONLY_TABLE: tuple[tuple[str, str, tuple[str, ...]], ...] = (
    ("suffix", ".pem", ("*.pem*",)),
)
_SENSITIVE_NAMES = tuple((kind, text) for kind, text, _ in _NAME_TABLE)
_HISTORY_ONLY_NAMES = tuple((kind, text) for kind, text, _ in _HISTORY_ONLY_TABLE)
_NAME_ANCHORED = frozenset({"component", "prefix", "last"})
_NAME_TAILS = {"component": "(?:/|$)", "prefix": "", "last": "$", "substring": "", "suffix": "$",
               "suffix_or_folder": "(?:/|$)"}


def _name_regex(kind: str, text: str) -> str:
    start = "(?:^|[/:=])" if kind in _NAME_ANCHORED else ""
    return start + re.escape(text) + _NAME_TAILS[kind]


def _fast_name_regexes(
    names: Sequence[tuple[str, str]],
) -> tuple[re.Pattern[str], re.Pattern[str]]:
    """The same language as _SENSITIVE_TEXT_RE, split so re can scan in C.

    re only skips ahead quickly when every alternative starts with an uncased
    literal. So the "^" alternatives become a match at position 0, anchored
    ones start with their "/", ":" or "=", and the others start at their
    first non-letter character, with the letters before it moved into a
    lookbehind. Python's case-insensitive matching is one character for one
    character, so a lookbehind matches exactly the text the word did.
    """
    at_start: list[str] = []
    by_lead: dict[str, list[str]] = {}
    for kind, text in names:
        tail = _NAME_TAILS[kind]
        if kind in _NAME_ANCHORED:
            at_start.append(re.escape(text) + tail)
            for lead in "/:=":
                by_lead.setdefault(lead, []).append(re.escape(text) + tail)
            continue
        j = next(i for i, ch in enumerate(text) if not ch.isalpha())  # an uncased lead
        behind = f"(?<={re.escape(text[:j + 1])})" if j else ""
        by_lead.setdefault(text[j], []).append(behind + re.escape(text[j + 1:]) + tail)
    anywhere = "|".join(f"{re.escape(lead)}(?:{_factor(rest)})"
                        for lead, rest in by_lead.items())
    return re.compile(f"(?i)(?:{_factor(at_start)})"), re.compile(f"(?i){anywhere}")


def _factor(alternatives: Sequence[str]) -> str:
    """Join regex alternatives, sharing each leading token (escaped char,
    lookbehind or char) once: ``\\.ssh|\\.aws`` becomes ``\\.(?:ssh|aws)``,
    so re rejects a position after one comparison. Same language."""
    groups: dict[str, list[str]] = {}
    for alt in alternatives:
        if alt.startswith("(?<="):
            head = alt[:alt.index(")") + 1]
        elif alt.startswith("\\"):
            head = alt[:2]
        else:
            head = alt[:1]
        groups.setdefault(head, []).append(alt[len(head):])
    return "|".join(head + (f"(?:{'|'.join(rests)})" if len(rests) > 1 else rests[0])
                    for head, rests in groups.items())


_SENSITIVE_TEXT_RE = re.compile(
    "(?i)" + "|".join(_name_regex(kind, text) for kind, text in _SENSITIVE_NAMES)
)
# Ruling 50 (corrected): .pem is not sensitive by name alone, because CA
# bundles such as certifi's cacert.pem (271 KB) are in every virtualenv. A
# .pem file is NOT sensitive only when the whole file (at most _PEM_SCAN_BYTES)
# is UTF-8 text made solely of CERTIFICATE / TRUSTED CERTIFICATE / X509 CRL
# armour blocks with base64 bodies, plus blank and '#' comment lines. Anything
# else fails closed: other labels, stray text, NUL bytes, larger files, read
# errors, symlinks (O_NOFOLLOW) and non-regular files. Git history reads judge
# .pem names only (the working tree says nothing about history).
_PEM_NAME_RE = re.compile(r"(?i)\.pem$")
_PEM_SCAN_BYTES = 512 * 1024
_PEM_PUBLIC_LABELS = frozenset({"CERTIFICATE", "TRUSTED CERTIFICATE", "X509 CRL"})
_PEM_BEGIN_RE = re.compile(r"-----BEGIN ([A-Z0-9 ]+)-----")
_PEM_BODY_RE = re.compile(r"[A-Za-z0-9+/=]+")
# Ruling 32: env templates carry no secrets (exact basenames, any case).
_ENV_TEMPLATE_RE = re.compile(r"(?i)(^|[/:=])\.env\.(?:example|sample|template|dist)(?=$|/)")

# Hot-path form of the two regexes above (the walk checks every entry of a
# tree); test_shell_perf.py checks it against _SENSITIVE_TEXT_RE. The template
# substitution runs only when the text contains ".env." (every template match
# does, so skipping it otherwise returns the same text).
_SENSITIVE_AT_START_RE, _SENSITIVE_ANYWHERE_RE = _fast_name_regexes(_SENSITIVE_NAMES)
# Ruling 59: names in git output (diff headers, ---/+++ lines), from the same
# table plus .pem. git_output turns whitespace into "/" first (a path may end
# at a space or tab, or start after one with --no-prefix), so a name may end
# at "/" as well as at the end (the folder of a file). Python's case folding
# catches .ſsh even where git's ASCII-only icase can't.
_OUTPUT_NAMES = tuple(
    ("component" if kind == "last" else "suffix_or_folder" if kind == "suffix" else kind, text)
    for kind, text in _SENSITIVE_NAMES + _HISTORY_ONLY_NAMES
)
_OUTPUT_NAME_RE = re.compile("(?i)" + "|".join(_name_regex(k, t) for k, t in _OUTPUT_NAMES))
_OUTPUT_AT_START_RE, _OUTPUT_ANYWHERE_RE = _fast_name_regexes(_OUTPUT_NAMES)
# Ruling 53 exclusions (see _GIT_HARDENING_ENV), from the same table, in
# table order without repeats.
_GIT_SENSITIVE_EXCLUDES = tuple(dict.fromkeys(
    f":(top,exclude,icase){pattern}"
    for _, _, patterns in _NAME_TABLE + _HISTORY_ONLY_TABLE
    for pattern in patterns
))
_ENV_TEMPLATE_HINT_RE = re.compile(r"(?i)\.env\.")
_GLOB_LIMIT = 500
# Ruling 49: a recursive search walks at most this many entries and spends at
# most this long per classify() call (clock checked per directory and every
# _CLOCK_EVERY entries); past either limit the command is not read-only.
_WALK_LIMIT = 60_000
_WALK_SECONDS = 0.300
_CLOCK_EVERY = 256
_GIT_OBJECT_STORES = frozenset({"objects", "lfs"})
_STDIO_FDS = frozenset({"0", "1", "2", "-", "0-", "1-", "2-"})
_FD_RE = re.compile(r"^\d+-?$")  # N (duplicate) or N- (move) of a descriptor
_DEV_FD_RE = re.compile(r"^/dev/(?:fd/|stdin$|stdout$|stderr$)")
_CWD_LIMIT = 16


def _sensitive_text(text: str) -> bool:
    """``_SENSITIVE_TEXT_RE.search(_ENV_TEMPLATE_RE.sub(r"\\1", text))``, faster."""
    if _ENV_TEMPLATE_HINT_RE.search(text):
        text = _ENV_TEMPLATE_RE.sub(r"\1", text)
    return bool(_SENSITIVE_AT_START_RE.match(text) or _SENSITIVE_ANYWHERE_RE.search(text))


_scandir = os.scandir  # test seam (slow-filesystem tests replace it)


def _walk(
    top: str, stop: Callable[[], bool] | None = None
) -> Iterator[tuple[str, list[str], list[str], set[str]]]:
    """``os.walk(top, followlinks=False)`` that also yields the symlink names.

    Same order, and the caller may prune ``dirnames`` in place. An unreadable
    directory or entry raises OSError so the caller requires a fresh card.
    The difference is cost: whether an entry is a symlink comes
    from the directory listing (``DirEntry.is_symlink``) instead of one
    ``lstat`` per entry, both in the caller and before each descent.
    ``stop`` is polled every _CLOCK_EVERY entries while a directory is listed
    (a single huge folder); when it returns True the walk just ends, and the
    caller must check its clock again.
    """
    stack = [top]
    while stack:
        current = stack.pop()
        dirnames: list[str] = []
        filenames: list[str] = []
        links: set[str] = set()
        with _scandir(current) as listing:
            for count, entry in enumerate(listing, start=1):
                if stop is not None and count % _CLOCK_EVERY == 0 and stop():
                    return
                is_dir = entry.is_dir()
                (dirnames if is_dir else filenames).append(entry.name)
                if entry.is_symlink():
                    links.add(entry.name)
        yield current, dirnames, filenames, links
        for name in reversed(dirnames):
            if name not in links:
                stack.append(os.path.join(current, name))


def _child_prefix(directory: str) -> str:
    """``os.path.join(directory, name) == _child_prefix(directory) + name`` for any name."""
    return directory if directory.endswith("/") else directory + "/"


def _store_has_sensitive_name(
    root: str, out_of_time: Callable[[], bool], blocked: Callable[[str], bool],
    linked: Callable[[str], bool],
) -> bool | None:
    """Name-only scan of a git object store (not charged to the entry budget).

    Store entries are compressed blobs, so .pem names count by name here.
    Returns None when the walk's time runs out.
    """
    for current, dirnames, filenames, links in _walk(root, out_of_time):
        if out_of_time():
            return None
        if blocked(current):
            return True
        prefix = _child_prefix(current)
        for name in itertools.chain(dirnames, filenames):
            full = prefix + name
            if blocked(full) or _sensitive_text(full) or _PEM_NAME_RE.search(full):
                return True
            if name in links and linked(full):
                return True
    return None if out_of_time() else False


def _read_bounded(path: str) -> bytes | None:
    """Up to _PEM_SCAN_BYTES + 1 bytes of a regular file, not following a final symlink.

    None when the file can't be opened or read, is a symlink (O_NOFOLLOW), or
    isn't a regular file (O_NONBLOCK keeps a FIFO from blocking the open).
    """
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(path, flags)
    except (OSError, ValueError):
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        chunks: list[bytes] = []
        size = 0
        while size <= _PEM_SCAN_BYTES:
            chunk = os.read(fd, _PEM_SCAN_BYTES + 1 - size)
            if not chunk:
                break
            chunks.append(chunk)
            size += len(chunk)
        return b"".join(chunks)
    except OSError:
        return None
    finally:
        os.close(fd)


def _pem_is_public_only(data: bytes) -> bool:
    """True only for certificate/CRL armour blocks plus blank and '#' lines."""
    if len(data) > _PEM_SCAN_BYTES or b"\x00" in data:
        return False
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return False
    label: str | None = None  # inside a block: its label
    for raw in text.split("\n"):
        line = raw.strip()
        if label is None:
            if not line or line.startswith("#"):
                continue
            begin = _PEM_BEGIN_RE.fullmatch(line)
            if begin is None or begin.group(1) not in _PEM_PUBLIC_LABELS:
                return False
            label = begin.group(1)
        elif line == f"-----END {label}-----":
            label = None
        elif not _PEM_BODY_RE.fullmatch(line):
            return False
    return label is None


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
    bracket_glob: bool = False
    locale_quote: bool = False
    history: bool = False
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

    def bang(at: int) -> None:
        # History expansion (interactive bash; the runner also disables it).
        nxt = command[at + 1] if at + 1 < n else ""
        if nxt and nxt not in " \t\n=(\"":
            scan.history = True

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
            elif c == "$" and command[i + 1:i + 2] == '"':
                # $"..." is locale quoting: bash drops the $ and (with no message
                # catalog) keeps the text. Drop it here too so paths match bash.
                flush()
                scan.locale_quote = True
                i += 1
                continue
            elif c == "$":
                flush()
                dollar(i)
            elif c == "!":
                flush()
                bang(i)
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
                if c == "[":
                    # Bracket expressions ([[:alpha:]], [^x], locale ranges) don't
                    # match the same way in Python's glob as in bash.
                    scan.bracket_glob = True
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
            elif c == "!":
                bang(i)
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


class _Resolver:
    """``_safe_resolve`` memoised for the length of one ``classify()`` call.

    The classifier never changes the filesystem, so within one call a path
    resolves the same way every time it is asked (each candidate word used to
    be resolved twice: once for the descriptor check, once for the sensitive
    check). Nothing is kept between calls: a symlink may change between two
    commands.
    """

    __slots__ = ("_memo",)

    def __init__(self) -> None:
        self._memo: dict[Path, Path | None] = {}

    def __call__(self, path: Path) -> Path | None:
        try:
            return self._memo[path]
        except KeyError:
            resolved = self._memo[path] = _safe_resolve(path)
            return resolved


#: Ruling 77: folders a write grant may never cover as a whole (equal to or containing
#: one of them): a subtree grant there would reach home, the system or every volume.
_REFUSED_GRANT_ROOTS = ("/", "/Users", "/Volumes", "/private", "/Library", "/System",
                        "/Applications", "/System/Volumes", "/System/Volumes/Data",
                        # Ruling 77g (M3): program and system areas the owner runs from.
                        "/opt/homebrew", "/usr/local", "/usr", "/opt", "/var", "/etc", "/bin",
                        "/sbin", "/cores", "/private/var", "/private/etc", "/private/tmp")
_DATA_VOLUME = "/system/volumes/data"


def _short_form(path: Path | str) -> str:
    """Ruling 77b: one comparable spelling of a path: case-folded (APFS), without the
    ``/System/Volumes/Data`` firmlink prefix and with ``/private/{tmp,var,etc}`` short."""
    text = str(path).lower()
    if text == _DATA_VOLUME:
        text = "/"
    elif text.startswith(_DATA_VOLUME + "/"):
        text = text[len(_DATA_VOLUME):]
    for private in ("/private/tmp", "/private/var", "/private/etc"):
        if text == private or text.startswith(private + "/"):
            text = text[len("/private"):]
    return text


def is_broad_folder(
    path: Path | str, home: Path | str, *, path_dirs: Sequence[str] = (),
    user_temp: str | None = None,
) -> bool:
    """Ruling 77/77g: ``path`` is (in any spelling) home, a refused root, a denied home
    subtree, or a folder containing one; Ruling 77j: or it lies in a refused subtree or a
    base-PATH folder. Pure path logic (shared with the app through
    ``tests/fixtures/shell/grant_rules.json``)."""
    if refused_grant_root(path, home, path_dirs=path_dirs, user_temp=user_temp) is not None:
        return True
    return _broad_root_folder(path, home)


def _broad_root_folder(path: Path | str, home: Path | str) -> bool:
    """Ruling 77/77g: ``path`` is home, a refused root, a denied home subtree, or contains one."""
    home_path = Path(home)
    roots = [*(Path(r) for r in _REFUSED_GRANT_ROOTS), home_path, home_path / ".ssh",
             home_path / ".config", home_path / "Library"]
    resolved = [Path(os.path.realpath(r)) for r in roots]
    if str(path).lower().rstrip("/") in ("/system/volumes", _DATA_VOLUME):
        return True
    return any(_short_under(root, path) for root in [*roots, *resolved])


#: Ruling 77j (M2): no grant at all (an exact file included) at or under these, in any
#: spelling; the per-user temporary folder (where the app keeps the session's own temp
#: folder) is the one exception under /private/var.
_REFUSED_GRANT_SUBTREES = ("/usr", "/bin", "/sbin", "/opt", "/Applications", "/Library",
                           "/System", "/private/etc", "/private/var", "/etc", "/var")


_CS_DARWIN_USER_TEMP_DIR = 65537  # <unistd.h>; os.confstr_names doesn't list it


def user_temp_dir() -> str:
    """The per-user temporary folder (``DARWIN_USER_TEMP_DIR``, as the app resolves it)."""
    try:
        folder = os.confstr(_CS_DARWIN_USER_TEMP_DIR) or ""
    except (OSError, ValueError):
        folder = ""
    return os.path.realpath(folder or tempfile.gettempdir())


def refused_grant_root(
    path: Path | str, home: Path | str, *, path_dirs: Sequence[str] = (),
    user_temp: str | None = None,
) -> str | None:
    """Ruling 77j (M2): the refused folder that ``path`` (a file or a folder) lies in: a
    system or program folder, or a folder on the base PATH; None if a grant may name it.
    Pure path logic (shared with the app through ``tests/fixtures/shell/grant_rules.json``)."""
    del home  # the same parameters as the app's rule; home folders are judged elsewhere
    text = str(path)
    if not text.startswith("/"):
        return None
    for folder in path_dirs:
        if folder.startswith("/") and folder.rstrip("/") and any(
                _short_under(text, spelling)
                for spelling in {folder, os.path.realpath(folder)}):
            return folder
    temp = user_temp if user_temp is not None else user_temp_dir()
    if temp.startswith("/") and temp.rstrip("/") and _short_under(text, temp):
        return None
    for root in _REFUSED_GRANT_SUBTREES:
        if any(_short_under(text, spelling) for spelling in {root, os.path.realpath(root)}):
            return root
    return None


#: Ruling 77j: what ordinary git work writes inside a .git folder (relative to it). Every
#: other path under any .git stays denied by the sandbox (the app's
#: ``SandboxProfile.gitAllowRegexSource``; both pinned by grant_rules.json).
GIT_WRITABLE_DIRS = ("objects", "refs", "logs", "rebase-merge", "rebase-apply", "sequencer",
                     "rr-cache")
GIT_WRITABLE_FILES = (
    "index", "HEAD", "ORIG_HEAD", "FETCH_HEAD", "MERGE_HEAD", "MERGE_MSG", "MERGE_MODE",
    "MERGE_RR", "MERGE_AUTOSTASH", "AUTO_MERGE", "REBASE_HEAD", "CHERRY_PICK_HEAD",
    "REVERT_HEAD", "COMMIT_EDITMSG", "SQUASH_MSG", "TAG_EDITMSG", "packed-refs",
    "packed-refs.new", "shallow", "gc.log", "gc.pid",
)
#: Ruling 81f: how APFS folds names, for the characters that fold to ASCII letters (the
#: app's ``SandboxProfile.apfsFold`` is identical). İ and ı don't fold to i on APFS.
_APFS_FOLD = {"\u017f": "s", "\u212a": "k", "\u00df": "ss", "\u1e9e": "ss", "\ufb00": "ff",
              "\ufb01": "fi", "\ufb02": "fl", "\ufb03": "ffi", "\ufb04": "ffl", "\ufb05": "st",
              "\ufb06": "st"}


def apfs_fold(text: str) -> str:
    """``text`` with ASCII letters lowercased and the non-ASCII letters APFS folds to ASCII
    replaced (Ruling 81f), so the ``.git`` patterns judge the name APFS would use."""
    return "".join(_APFS_FOLD.get(c, c.lower() if c.isascii() else c) for c in text)


#: Ruling 78b: a git folder is any component ending in ".git" (a working copy's .git or a
#: bare repository named proj.git); inside it, a linked worktree's worktrees/<n>/ and a
#: submodule's modules/**/ get the same allowlist.
_GIT_SUB = r"(?:(?:worktrees/[^/]+|modules(?:/[^/]+)+)/)?"
_GIT_ALLOW_RE = re.compile(
    r"\.git/" + _GIT_SUB + r"(?:(?:" + "|".join(map(re.escape, (d.lower() for d in GIT_WRITABLE_DIRS)))
    + r")(?:/|$)|(?:" + "|".join(map(re.escape, (f.lower() for f in GIT_WRITABLE_FILES)))
    + r"|bisect_[a-z_]+|index\.stash\.[0-9]+|next-index-[0-9]+)(?:\.lock)?$)", re.ASCII)
#: Inside ``objects``: alternates files, and the objects / objects/info entries themselves
#: (so a prepared folder can't be renamed into place with an alternates file inside).
_GIT_OBJECTS_DENY_RE = re.compile(
    r"\.git/" + _GIT_SUB + r"objects(?:/info(?:/(?:alternates|http-alternates))?)?$", re.ASCII)
#: 78b addendum: what git reads as configuration or runs, at ANY depth under a git folder,
#: so no allowlisted folder can be dressed up as a git folder a planted gitfile points at.
_GIT_CONFIG_LIKE_RE = re.compile(
    r"\.git/(?:.*/)?(?:(?:config|config\.worktree|commondir|gitdir)$|hooks(?:/|$))", re.ASCII)
_GIT_INFO_DIR_RE = re.compile(r"\.git/(?:.*/)?info(?:/|$)", re.ASCII)
#: What git writes in objects/info, re-allowed after the info deny (never alternates).
_GIT_OBJECTS_INFO_RE = re.compile(
    r"\.git/" + _GIT_SUB + r"objects/info/(?:[^/]+|commit-graphs/[^/]+)$", re.ASCII)
#: 81f addendum: no name with a non-ASCII byte under a git folder, judged as written. The
#: sandbox folds ſ/K/ﬁ/ß to ASCII before matching, so for those letters this is stricter
#: than the profile (the safe direction).
_GIT_NON_ASCII_RE = re.compile(r"\.[gG][iI][tT]/.*[^ -~]", re.DOTALL)
_GIT_INSIDE_FOLDED_RE = re.compile(r"\.git(?:/|$)", re.ASCII)


def git_dir_write_allowed(path: Path | str) -> bool:
    """Rulings 77j, 78b, 81f: False for a path inside any git folder (a component ending in
    ``.git``; or the entry itself) that ordinary git work doesn't write; True for
    allowlisted ones and for paths outside any git folder. Compared APFS-folded."""
    if _GIT_NON_ASCII_RE.search(str(path)):
        return False
    text = apfs_fold(str(path))
    if not _GIT_INSIDE_FOLDED_RE.search(text):
        return True
    if text.endswith(".git"):  # a git folder's entry, even inside an allowlisted folder
        return False
    # The app's profile rules in order (a later match wins).
    allowed = bool(_GIT_ALLOW_RE.search(text))
    if _GIT_OBJECTS_DENY_RE.search(text) or _GIT_CONFIG_LIKE_RE.search(text) or _GIT_INFO_DIR_RE.search(
            text):
        allowed = False
    if _GIT_OBJECTS_INFO_RE.search(text):
        allowed = True
    if _GIT_OBJECTS_DENY_RE.search(text) or _GIT_CONFIG_LIKE_RE.search(text):
        allowed = False
    return allowed


#: Ruling 84a (final rule): the app's ``SandboxProfile.headNameSource`` / ``headHomeSource``
#: (ASCII case classes, matched on the path as written, as the sandbox matches it). git's own
#: HEAD locations in a git folder (and its worktrees/<n>, modules/**): <gitdir>/HEAD,
#: logs/HEAD, refs/remotes/<r>/HEAD, logs/refs/remotes/<r>/HEAD.
_HEAD = "[hH][eE][aA][dD]"
_HEAD_NAME_RE = re.compile("/" + _HEAD + "$")
_HEAD_HOME_RE = re.compile(
    r"\.[gG][iI][tT]/(?:(?:[wW][oO][rR][kK][tT][rR][eE][eE][sS]/[^/]+"
    r"|[mM][oO][dD][uU][lL][eE][sS](?:/[^/]+)+)/)?(?:" + _HEAD
    + r"|[lL][oO][gG][sS]/" + _HEAD
    + r"|(?:[lL][oO][gG][sS]/)?[rR][eE][fF][sS]/[rR][eE][mM][oO][tT][eE][sS]/[^/]+/" + _HEAD
    + ")$")


def head_write_denied(path: Path | str) -> bool:
    """Ruling 84a (final rule): True when the sandbox denies writing ``path`` because its last
    component is ``HEAD`` (ASCII, any case) and it isn't one of git's own HEAD locations in a
    git folder. Pure path logic (shared with the app through
    ``tests/fixtures/shell/grant_rules.json`` ``head_name_paths``)."""
    text = str(path)
    return bool(_HEAD_NAME_RE.search(text)) and not _HEAD_HOME_RE.search(text)


def inside_git_dir(path: Path | str) -> bool:
    """Ruling 78b: ``path`` is a git folder (a component ending in ``.git``) or inside one."""
    return bool(_GIT_INSIDE_FOLDED_RE.search(apfs_fold(str(path))))


#: Ruling 81d: the clock the recursive-walk time cap reads (a test seam: the equivalence
#: test freezes it so a loaded machine can't trip the cap and change a result).
_walk_clock: Callable[[], float] = time.monotonic


def _short_under(path: Path | str, base: Path | str) -> bool:
    """``path`` is ``base`` or inside it, both in their short forms."""
    p, b = _short_form(path), _short_form(base).rstrip("/")
    return p == b or p.startswith(b + "/") or b == ""
#: Ruling 77: dest writers whose existing-directory destination gets one exact path per
#: source (``<dir>/<basename(src)>``), never the directory.
_DEST_WRITERS = frozenset({"cp", "mv", "ln", "install"})
#: At most this many expanded sources become exact paths; more fall back to a folder.
_MAX_DEST_SOURCES = 8
BROAD_GRANT_REFUSAL = (
    "it would need write access to all of {path}, which is or contains your home folder, a "
    "system folder or a protected folder, so it can't be approved. Name the specific files "
    "instead (for example `cp a.txt ~/a.txt`), or work inside your allowed folders."
)
PROTECTED_GRANT_REFUSAL = (
    "it would write into all of {path}, a protected folder, so it can't be approved. Name "
    "an exact file instead (such as ~/.zshrc), or use a new folder or one inside your "
    "allowed folders."
)
#: Ruling 84a addendum: a folder moved out of a git folder can carry git's HEAD (logs/, refs/,
#: refs/remotes/<r>/) and make the folder it lands in look like a repository.
GIT_MOVE_OUT_REFUSAL = (
    "it would move {path} out of a repository's .git folder (an entry from there can carry "
    "git's HEAD and make another folder look like a repository), so it can't be approved. "
    "Use git commands for repository changes."
)
PROGRAM_FOLDER_REFUSAL = (
    "it would write {path}, inside a system or program folder (programs the owner runs live "
    "there), so it can't be approved. Work inside your allowed folders instead."
)


#: Ruling 77b: tar options that run a program (GNU tar and bsdtar).
_TAR_EXEC_LONG = frozenset({
    "--to-command", "--checkpoint-action", "--use-compress-program", "--rsh-command",
    "--info-script", "--new-volume-script", "--rmt-command", "--index-file",
})
_TAR_KNOWN_LONG = frozenset({
    "--extract", "--get", "--create", "--append", "--update", "--list", "--file",
    "--directory", "--gzip", "--gunzip", "--bzip2", "--xz", "--lzma", "--zstd", "--compress",
    "--auto-compress", "--verbose", "--exclude", "--exclude-from", "--files-from",
    "--strip-components", "--keep-old-files", "--keep-newer-files", "--no-same-owner",
    "--no-same-permissions", "--preserve-permissions", "--same-permissions", "--totals",
    "--wildcards", "--no-wildcards", "--anchored", "--to-stdout", "--overwrite",
    "--no-overwrite-dir", "--unlink-first", "--one-file-system", "--dereference",
    "--numeric-owner", "--owner", "--group", "--mode", "--mtime", "--sort", "--format",
    "--options", "--include", "--null", "--no-recursion", "--recursion", "--transform",
    "--show-transformed-names", "--ignore-failed-read", "--quiet", "--help", "--version",
})
_TAR_VALUE_LETTERS = frozenset("fCTXbsIF")
_TAR_FLAG_LETTERS = frozenset("xcrutvzjJZaypPkmOShLlqwonUBWiK")
TAR_EXEC_REASON = "runs a program from tar options"
RSYNC_EXEC_REASON = "runs a program from rsync options (-e/--rsh/--rsync-path)"
ZIP_EXEC_REASON = "runs a program from zip options (-TT/--unzip-command)"
RSYNC_UNKNOWN_REASON = (
    "uses rsync options the classifier doesn't analyse (they may run a program)")
SSH_EXEC_REASON = "uses ssh/scp/sftp options outside the safe set (they may run a program)"
TAR_UNKNOWN_REASON = "uses tar options the classifier doesn't analyse (they may run a program)"
ZIP_UNKNOWN_REASON = "uses zip options the classifier doesn't analyse (they may run a program)"
#: Ruling 77d: reasons computer use refuses (a program run from archive/sync options).
OPTION_PROGRAM_REASONS = frozenset({TAR_EXEC_REASON, RSYNC_EXEC_REASON, ZIP_EXEC_REASON,
                                    TAR_UNKNOWN_REASON, ZIP_UNKNOWN_REASON,
                                    RSYNC_UNKNOWN_REASON, SSH_EXEC_REASON})
# ENV_INJECTION_REASON (defined with the safe env set) is refused by computer use too.


def _long_option_names(option: str, names: Collection[str]) -> bool:
    """Ruling 77d: getopt_long accepts an unambiguous PREFIX of a long option, so
    ``--unz`` is ``--unzip-command``. True when ``option`` (``=value`` dropped) is one of
    ``names`` or a prefix of one (at least one letter after ``--``)."""
    name = option.split("=", 1)[0]
    if not name.startswith("--") or len(name) < 3:
        return False
    return any(full == name or full.startswith(name) for full in names)


_RSYNC_EXEC_LONG = frozenset({"--rsh", "--rsync-path", "--daemon", "--config",
                              "--remote-option"})
#: Ruling 77g (M2): rsync is an allowlist like tar and zip.
_RSYNC_KNOWN_LONG = frozenset({
    "--archive", "--recursive", "--verbose", "--quiet", "--compress", "--delete",
    "--delete-after", "--delete-excluded", "--dry-run", "--progress", "--exclude", "--include",
    "--checksum", "--times", "--perms", "--links", "--human-readable", "--stats", "--partial",
    "--update", "--itemize-changes", "--no-perms", "--no-owner", "--no-group", "--size-only",
    "--ignore-existing", "--existing", "--backup", "--suffix", "--max-size", "--min-size",
    "--bwlimit", "--timeout", "--hard-links", "--copy-links", "--safe-links", "--one-file-system",
    "--relative", "--prune-empty-dirs", "--whole-file", "--inplace", "--append", "--sparse",
    "--numeric-ids", "--omit-dir-times", "--no-times", "--info", "--modify-window",
    "--exclude-from", "--include-from", "--files-from", "--from0", "--help", "--version",
})
_RSYNC_FLAG_LETTERS = frozenset("avrzqnPhcutlpogDHxRbkLKOmiEWSCI0123456789")
#: ssh/scp/sftp ``-o`` keys that run a program.
#: Ruling 77h: the only ssh ``-o`` keys that keep confidence (none runs a program or names
#: a file); every other key (ProxyCommand, LocalCommand, PermitLocalCommand,
#: KnownHostsCommand, PKCS11Provider, SecurityKeyProvider, Include, Match, ProxyJump,
#: IdentityAgent, ControlPath/Master, UserKnownHostsFile, ...) is dynamic code.
_SSH_SAFE_KEYS = frozenset({
    "port", "user", "connecttimeout", "batchmode", "stricthostkeychecking", "compression",
    "serveraliveinterval", "serveralivecountmax", "loglevel", "connectionattempts",
})
#: Ruling 77i: per-program ALLOWLISTS of short options (boolean letters, value letters).
#: Any other letter (scp/sftp -D, sftp -b/-s, -F, -S, -I, -J, -E, -O, ...), any long
#: option, and an ``-o`` key outside ``_SSH_SAFE_KEYS`` is dynamic code.
SSH_FAMILY_OPTIONS: dict[str, tuple[frozenset[str], frozenset[str]]] = {
    "ssh": (frozenset("46aCgkKnNqsTtvVxy"), frozenset("bBcDilLmopQRW")),
    "scp": (frozenset("346BCOpqrRTv"), frozenset("cilPo")),
    "sftp": (frozenset("46ACNpqrv"), frozenset("BcilPRo")),
}


def _ssh_option_key(value: str) -> str:
    """The ``-o`` key: split on any whitespace or ``=``."""
    return re.split(r"[\s=]", value.strip(), maxsplit=1)[0].lower()


def _ssh_family_dynamic(program: str, args: Sequence[str]) -> bool:
    """Ruling 77i: ``args`` (up to the first positional) use an option outside
    ``program``'s allowlist, or an ``-o`` key outside the safe set."""
    flags, valued = SSH_FAMILY_OPTIONS[program]
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--" or not arg.startswith("-") or arg == "-":
            return False  # options end at the first positional
        if arg.startswith("--"):
            return True
        letters = arg[1:]
        for j, ch in enumerate(letters):
            if ch in flags:
                continue
            if ch in valued:
                value = letters[j + 1:]
                if not value:
                    i += 1
                    value = args[i] if i < len(args) else ""
                if ch == "o" and _ssh_option_key(value) not in _SSH_SAFE_KEYS:
                    return True
                break
            return True
        i += 1
    return False


def _rsync_remote_shell_dynamic(args: Sequence[str]) -> bool:
    """Ruling 77i: rsync's ``-e``/``--rsh`` string must be plain ``ssh`` with options from
    the ssh allowlist; ``-M``/``--remote-option``, ``--rsync-path``, ``--daemon`` and
    ``--config`` always run something."""
    shells: list[str] = []
    for i, arg in enumerate(args):
        if arg.startswith("--"):
            name, eq, value = arg.partition("=")
            if _long_option_names(arg, frozenset({"--rsync-path", "--daemon", "--config",
                                                  "--remote-option"})):
                return True
            if _long_option_names(arg, frozenset({"--rsh"})):
                shells.append(value if eq else (args[i + 1] if i + 1 < len(args) else ""))
        elif arg.startswith("-") and arg != "-":
            letters = arg[1:]
            if "M" in letters:
                return True
            if "e" in letters:
                rest = letters[letters.index("e") + 1:]
                shells.append(rest or (args[i + 1] if i + 1 < len(args) else ""))
    for shell in shells:
        # rsync splits the string itself (not like a shell): only plain words separated by
        # single spaces are accepted, then split on those spaces (never shlex).
        if not _RSYNC_SHELL_RE.fullmatch(shell):  # fullmatch: `$` would allow a trailing newline
            return True
        words = shell.split(" ")
        # Only the literal words, never a path resolved at classification time (TOCTOU).
        if words[0] not in ("ssh", "/usr/bin/ssh") or not _ssh_options_only(words[1:]):
            return True
    return False


_RSYNC_SHELL_RE = re.compile(r"[A-Za-z0-9_./=:-]+( [A-Za-z0-9_./=:-]+)*")


def _ssh_options_only(words: Sequence[str]) -> bool:
    """Ruling 77i addendum: ``words`` are ONLY allowlisted ssh options and their values:
    no ``--``, no host, no command, no positional word at all."""
    flags, valued = SSH_FAMILY_OPTIONS["ssh"]
    i = 0
    while i < len(words):
        word = words[i]
        if not word.startswith("-") or word in ("-", "--") or word.startswith("--"):
            return False
        letters = word[1:]
        for j, ch in enumerate(letters):
            if ch in flags:
                continue
            if ch not in valued:
                return False
            value = letters[j + 1:]
            if not value:
                i += 1
                if i >= len(words):
                    return False
                value = words[i]
            if ch == "o" and _ssh_option_key(value) not in _SSH_SAFE_KEYS:
                return False
            break
        i += 1
    return True


_ZIP_EXEC_LONG = frozenset({"--unzip-command"})
_ZIP_KNOWN_LONG = frozenset({
    "--recurse-paths", "--quiet", "--verbose", "--junk-paths", "--exclude", "--include",
    "--move", "--update", "--freshen", "--delete", "--test", "--symlinks", "--no-extra",
    "--compression-method", "--suffixes", "--names-stdin", "--filesync", "--latest-time",
    "--copy-entries", "--grow", "--help", "--version", "--quiet",
})
_ZIP_FLAG_LETTERS = frozenset("rqvjmufdDyXlTzAJSo0123456789gk$@w")
_ZIP_VALUE_OPTS = frozenset({"-x", "-i", "-b", "-n", "-t", "-tt", "-P", "-Z", "-s", "-O"})


def _tar_short_exec(letters: str) -> bool:
    """Ruling 77e: a short tar token naming -I (compress program) or -F (volume script),
    anywhere in a bundle (even inside what may be a glued value: fail toward caution)."""
    return "I" in letters or "F" in letters


def _tar_short_known(letters: str) -> bool:
    """Every letter of a bundled short tar option is a known one (a value letter ends it)."""
    for ch in letters:
        if ch in _TAR_VALUE_LETTERS:
            return True
        if ch not in _TAR_FLAG_LETTERS:
            return False
    return True


def _under(path: Path, base: Path, *, fold_case: bool) -> bool:
    p, b = str(path), str(base).rstrip("/")
    if fold_case:
        p, b = p.lower(), b.lower()
    return p == b or p.startswith(b + "/") or (b == "" and p.startswith("/"))


# ---------------------------------------------------------------------------
# Analysis
# ---------------------------------------------------------------------------


class _Analysis:
    def __init__(
        self, cwd: Path | None, roots: list[Path], home: Path, resolve: _Resolver,
        blocked: BlockedSet | None = None,
    ) -> None:
        self.resolve = resolve
        self.blocked = blocked if blocked is not None else default_blocked_set(home=home)
        self._blocked_parent_cache: dict[str, bool] = {}
        # _resolve_all results by (word, directories it may run in).
        self._resolved_words: dict[tuple[str, tuple[Path | None, ...]],
                                   tuple[Path | None, ...]] = {}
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
        self.protected_write = False
        self.git_protected_write = False
        self.head_write = False  # Ruling 84a
        # Argument write targets of the segment being analysed: each entry lets
        # check_reads skip one occurrence of that word in the same segment only.
        self.seg_written: Counter[str] = Counter()
        # Auto-approved git reads to harden: (words, index of the subcommand, subcommand).
        self.git_hardening: list[tuple[list[str], int, str]] = []
        self.eval_depth = 0
        self.hardened: str | None = None
        self.hardened_prints_content = False
        self._walk_started: float | None = None  # first walk or key read of this call
        self._ref_lookups: dict[tuple[str, ...], Callable[[str], bool]] = {}
        self._pem_files: dict[str, bool] = {}  # Ruling 50 verdicts by path

    # -- recording ---------------------------------------------------------

    def risky(self, reason: str, *, confident: bool = True) -> None:
        self.read_only = False
        if reason == SENSITIVE_READ_REASON:
            # A name match can stop a scan before a later BlockedSet entry is
            # reached. Every sensitive read therefore needs a fresh card.
            self.offers_always = False
        if not confident:
            self.confident = False
            # Unknown expansion/code can conceal a blocked read target. It
            # cannot reuse an exact-command grant merely because the text matches.
            self.offers_always = False
        if reason not in self.reasons:
            self.reasons.append(reason)

    def refuse(self, message: str) -> None:
        self.risky("refused: " + message)
        if self.refusal is None:
            self.refusal = message

    def unknown_read_sources(self) -> None:
        self.risky("reads paths from a list whose targets can't be checked", confident=False)
        self.offers_always = False

    def result(self) -> CommandAssessment:
        if self.protected_write:
            self.risky(_PROTECTED_REASON)
        if self.git_protected_write:
            self.risky(GIT_PROTECTED_REASON)
        if self.head_write:
            self.risky(HEAD_NAME_REASON)
        if any(not self._is_protected_home(Path(p)) for p in self.outside):
            self.risky(_OUTSIDE_REASON)
        read_only = self.read_only and self.refusal is None
        hardened = self.hardened if read_only else None
        offers_always = (
            self.offers_always and not self.sudo and not self.outside and self.refusal is None
        )
        return CommandAssessment(
            read_only=read_only,
            reasons=tuple(self.reasons),
            network=self.network,
            sudo=self.sudo,
            outside_writes=tuple(self.outside),
            refusal=self.refusal,
            confident=self.confident,
            offers_always=offers_always,
            hardened_command=hardened,
            env_overrides=dict(_GIT_HARDENING_ENV) if hardened else {},
            output_filter="git_sensitive" if hardened and self.hardened_prints_content else None,
        )

    # -- paths ---------------------------------------------------------------

    def _tilde_variants(self, token: str) -> list[str]:
        # Expand ~ the way bash does, but keep the literal too: a quoted '~' is a
        # plain directory name and the classifier can't tell the two apart.
        if token == "~" or token.startswith("~/"):
            return [str(self.home) + token[1:], token]
        return [token]

    def _resolve_all(self, token: str) -> list[Path | None]:
        return [p for variant in self._tilde_variants(token)
                for p in self._resolve_variant(variant)]

    def _resolve_variant(self, variant: str) -> tuple[Path | None, ...]:
        """Where one spelling of a word resolves, in every directory it may run in."""
        key = (variant, tuple(self.cwds))
        cached = self._resolved_words.get(key)
        if cached is None:
            path = Path(variant)
            if path.is_absolute():
                cached = (self.resolve(path),)
            else:
                cached = tuple(None if c is None else self.resolve(c / path) for c in self.cwds)
            self._resolved_words[key] = cached
        return cached

    def _is_protected_home(self, path: Path) -> bool:
        # Ruling 77b: compared in the short form, so a firmlink, /private or case
        # spelling of home can't step around the check.
        p, h = _short_form(path), _short_form(self.home).rstrip("/")
        if is_tool_cache_path(Path(p), Path(h)):
            return False
        if not p.startswith(h + "/"):
            return False
        parts = p[len(h) + 1:].split("/")
        # Rulings 83e/84c (+ addendum): iCloud Drive and file-provider folders hold the owner's
        # documents and nothing in them runs automatically: inside iCloud Drive itself
        # (Mobile Documents/com~apple~CloudDocs, not the apps' containers beside it) and
        # inside one provider's folder under CloudStorage a write is an ordinary one (the
        # .git and sensitive-name rules still apply).
        if len(parts) > 3 and parts[0] == "library" and (
                (parts[1] == "mobile documents" and parts[2] == "com~apple~clouddocs")
                or parts[1] == "cloudstorage"):
            return False
        return parts[0].startswith(".") or parts[0] == "library"

    def _broad_folder(self, path: Path) -> bool:
        """Ruling 77: an existing folder that is or contains home, a refused system root
        or a denied home subtree (``~/.ssh``, ``~/.config``, ``~/Library``)."""
        if path.exists() and not path.is_dir():
            return False  # an existing file is granted exactly; a new path is a subtree
        return _broad_root_folder(path, self.home)

    def write(self, token: str, *, argument: bool = True, folder_grant: bool = False) -> None:
        """Record a write. ``folder_grant``: the command writes unknown names inside
        ``token`` (extract, clone, contents copy), so an existing protected folder there
        is refused (Ruling 77)."""
        if argument:
            self.seg_written[token] += 1
        for path in self._resolve_all(token):
            if path is None:
                self.risky("writes to a path whose location can't be determined",
                           confident=False)
                continue
            inside = (any(_under(path, root, fold_case=False) for root in self.roots)
                      or is_tool_cache_path(Path(_short_form(path)), Path(_short_form(self.home))))
            # Ruling 77j: inside a .git only git's ordinary data, and only inside the
            # allowed folders; everything else there gets no grant (the sandbox denies it).
            if inside_git_dir(path) and not (inside and git_dir_write_allowed(path)):
                self.git_protected_write = True
                continue
            # Ruling 84a: a HEAD outside every git folder is denied for every run; no grant.
            if head_write_denied(path):
                self.head_write = True
                continue
            protected = self._is_protected_home(path)
            if protected:
                self.protected_write = True
            if not inside or protected:
                # Ruling 77j: sandbox grants only (a sudo run has none: the owner sees
                # its writes on the Touch ID card).
                if (not self.sudo and refused_grant_root(path, self.home) is not None
                        and not self._broad_folder(path)):
                    self.refuse(PROGRAM_FOLDER_REFUSAL.format(path=path))
                    continue
                if self._broad_folder(path):
                    self.refuse(BROAD_GRANT_REFUSAL.format(path=path))
                    continue
                # Ruling 77j (M3): an existing protected home folder is never granted
                # whole (the app refuses it too); only exact files can be named.
                if not self.sudo and protected and path.is_dir():
                    self.refuse(PROTECTED_GRANT_REFUSAL.format(path=path))
                    continue
                text = str(path)
                if text not in self.outside:
                    self.outside.append(text)

    def _existing_dir(self, token: str) -> bool:
        """``token`` resolves (in some spelling and cwd) to an existing folder."""
        return any(p is not None and p.is_dir()
                   for p in self._resolve_all(token.rstrip("/") or "/"))

    def _sources(self, sources: Sequence[str]) -> list[str] | None:
        """The source words with globs expanded (in the one known cwd), or None when a
        name can't be worked out (contents copy ``src/``, an unknown cwd, too many)."""
        out: list[str] = []
        for src in sources:
            if src.endswith("/") or src in (".", ".."):
                return None  # the contents of src land in the folder: names unknown
            if _GLOB_CHARS & set(src):
                known = [c for c in self.cwds if c is not None]
                if len(known) != 1 or None in self.cwds:
                    return None
                base = known[0]
                matches = sorted(glob.glob(src if Path(src).is_absolute() else str(base / src)))
                if not matches:
                    return None
                out.extend(os.path.basename(m) for m in matches)
            else:
                out.append(os.path.basename(src))
        if not out or len(out) > _MAX_DEST_SOURCES or any(n in ("", ".", "..") for n in out):
            return None
        return out

    def write_into(self, dest: str, sources: Sequence[str], *, is_dir: bool = False) -> None:
        """Ruling 77, least privilege: a copy / move / link / install into an existing
        folder writes ``<dest>/<basename(src)>`` per source, never the folder itself."""
        if (is_dir or self._existing_dir(dest)) and sources:
            names = self._sources(sources)
            if names is not None:
                base = dest.rstrip("/")
                for name in names:
                    self.write(f"{base}/{name}" if base else f"/{name}", argument=False)
                self.seg_written[dest] += 1
                return
            self.write(dest, folder_grant=True)
            return
        self.write(dest)

    def _sensitive_path(self, path: Path) -> bool:
        text = str(path)
        return self._blocked_path(text) or _sensitive_text(text) or (
            bool(_PEM_NAME_RE.search(text)) and self._pem_is_sensitive(text)
        )

    def _blocked_path(self, path: str | Path) -> bool:
        """C1: a denied namespace needs a fresh card, even after an earlier Always."""
        text = os.path.normpath(str(path))
        parent = text.rpartition("/")[0] or "/"
        possible = self._blocked_parent_cache.get(parent)
        if possible is None:
            key = fold_path(parent)
            prefix = key.rstrip("/") + "/"
            # Most walk directories contain no denied namespace. Prove that once
            # per directory, preserving BlockedSet's cloud/lift/prefix semantics.
            possible = (self.blocked.match(parent) is not None or any(
                entry.key == key or entry.key.startswith(prefix) for entry in self.blocked.entries
            ))
            self._blocked_parent_cache[parent] = possible
        if possible and self.blocked.match(text) is not None:
            self.offers_always = False
            return True
        return False

    def _contains_blocked(self, path: Path) -> bool:
        if self._blocked_path(path):
            return True
        key = fold_path(str(path)).rstrip("/") + "/"
        if any(entry.key.startswith(key) for entry in self.blocked.entries):
            self.offers_always = False
            return True
        return False

    def _blocked_candidate(self, candidate: str) -> bool:
        for variant in self._tilde_variants(candidate):
            path = Path(variant)
            bases = [None] if path.is_absolute() else self.cwds
            for base in bases:
                if base is None and not path.is_absolute():
                    continue
                lexical = path if base is None else base / path
                if self._blocked_path(lexical):
                    return True
            for resolved in self._resolve_variant(variant):
                if resolved is not None and self._blocked_path(resolved):
                    return True
        return False

    def _linked_tree_is_sensitive(self, path: str) -> bool:
        target = self.resolve(Path(path))
        if target is None or self._contains_blocked(target) or self._sensitive_path(target):
            return True
        if target.is_dir():
            # The bounded, non-following walk cannot prove that a second link
            # deeper inside this external tree stays outside BlockedSet.
            self.risky("reads a folder link whose full contents can't be checked", confident=False)
            return True
        return False

    def _pem_is_sensitive(self, path: str) -> bool:
        """Ruling 50 for one .pem path; the read counts against the walk time."""
        verdict = self._pem_files.get(path)
        if verdict is not None:
            return verdict
        if self._out_of_time():
            self.risky("took too long to check the files it reads", confident=False)
            return True
        data = _read_bounded(path)
        verdict = self._pem_files[path] = data is None or not _pem_is_public_only(data)
        return verdict

    def _unresolved_pem_is_sensitive(self, candidate: str) -> bool:
        """Ruling 50 on the word as written (a symlinked .pem is sensitive)."""
        for index, variant in enumerate(self._tilde_variants(candidate)):
            path = Path(variant)
            bases: list[Path | None] = [None] if path.is_absolute() else list(self.cwds)
            for base in bases:
                if base is None and not path.is_absolute():
                    return True  # unknown directory
                full = path if base is None else base / path
                if index and not os.path.lexists(full):
                    continue  # the unexpanded "~/..." spelling names no file
                if self._pem_is_sensitive(str(full)):
                    return True
        return False

    def check_reads(self, tokens: Sequence[str], *, skip_written: bool = False) -> None:
        for token in tokens:
            if self._blocked_candidate(token):
                self.risky(SENSITIVE_READ_REASON)
                return
            if skip_written and self.seg_written[token] > 0:
                self.seg_written[token] -= 1
                continue  # this argument is a write target, reported as a write
            candidates = [token]
            if "=" in token:
                candidates.append(token.split("=", 1)[1])
            if token.startswith("-") and not token.startswith("--") and len(token) > 2:
                candidates.append(token[2:])
            for candidate in candidates:
                if not candidate:
                    continue
                if self._is_inherited_fd(candidate):
                    self.risky("uses an inherited file descriptor", confident=False)
                if self._candidate_is_sensitive(candidate):
                    self.risky(SENSITIVE_READ_REASON)
                    return

    def _is_inherited_fd(self, candidate: str) -> bool:
        # The persistent session may hold open descriptors (e.g. an approved
        # ``exec 3>~/.zshrc``), so /dev/fd/N and /dev/std* are not plain files.
        if _DEV_FD_RE.match(candidate):
            return True
        return any(p is not None and _DEV_FD_RE.match(str(p))
                   for p in self._resolve_all(candidate))

    def _candidate_is_sensitive(self, candidate: str) -> bool:
        if self._blocked_candidate(candidate):
            return True
        if _sensitive_text(candidate):
            return True
        # A glob word is never read as written: bash reads its matches, which
        # _glob_is_sensitive checks one by one (a file literally named like the
        # pattern is one of them). So the literal gets name checks only.
        literal = not (_GLOB_CHARS & set(candidate))
        if literal and _PEM_NAME_RE.search(candidate) and (
            self._unresolved_pem_is_sensitive(candidate)
        ):
            return True
        variants = self._tilde_variants(candidate)
        for variant in variants:
            if _GLOB_CHARS & set(variant) and self._glob_is_sensitive(variant):
                return True
        for index, variant in enumerate(variants):
            # variants[1] is the unexpanded "~/..." spelling, kept in case the
            # ~ was quoted: it only matters if such a path exists (M2).
            for path in self._resolve_variant(variant):
                if path is None:
                    continue
                content = literal and (index == 0 or os.path.lexists(path))
                if (self._sensitive_path if content else self._sensitive_name)(path):
                    return True
        return False

    def _sensitive_name(self, path: Path) -> bool:
        return self._blocked_path(path) or _sensitive_text(str(path))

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
                    self.offers_always = False
                    return False
                full = Path(match) if base is None else base / match
                resolved = self.resolve(full)
                if self._sensitive_path(full) or (
                    resolved is not None and self._sensitive_path(resolved)
                ):
                    return True
        return False

    def _recursive_paths(self, token: str) -> Iterator[Path | None]:
        for variant in self._tilde_variants(token):
            if not (_GLOB_CHARS & set(variant)):
                yield from self._resolve_variant(variant)
                continue
            bases = [None] if os.path.isabs(variant) else self.cwds
            for base in bases:
                if base is None and not os.path.isabs(variant):
                    yield None
                    continue
                matches = glob.iglob(variant, root_dir=base, include_hidden=True)
                for count, match in enumerate(itertools.islice(matches, _GLOB_LIMIT + 1)):
                    if count >= _GLOB_LIMIT or self._out_of_time():
                        self.risky("can't finish checking the matching folders", confident=False)
                        self.offers_always = False
                        return
                    full = Path(match) if base is None else base / match
                    if self._blocked_path(full):
                        self.risky(SENSITIVE_READ_REASON)
                        return
                    yield self.resolve(full)

    def check_recursive_reads(self, dirs: Sequence[str]) -> None:
        """A recursive content search over a tree reads every file in it.

        Walks each tree (bounded, without following symlinks) for sensitive
        names, hidden entries included: rg skips hidden files by default, but
        an ignore file can whitelist them (``!.aws/``), so this over-approximates.
        Git object stores are compressed binaries and receive name-only checks.
        """
        protected = [self.home / ".ssh", self.home / "Library" / "Keychains"]
        budget = [_WALK_LIMIT]
        for token in dirs:
            if self._blocked_candidate(token):
                self.risky(SENSITIVE_READ_REASON)
                return
            for path in self._recursive_paths(token):
                if path is None:
                    self.risky("searches a folder that can't be determined", confident=False)
                    self.offers_always = False
                    continue
                if not path.is_dir():
                    continue
                if self._contains_blocked(path):
                    self.risky(SENSITIVE_READ_REASON)
                    return
                if any(_under(p, path, fold_case=True) for p in protected):
                    self.risky(SENSITIVE_READ_REASON)
                    return
                try:
                    sensitive = self._tree_is_sensitive(path, budget=budget)
                except OSError:
                    self.risky("can't inspect every entry in the folder it reads", confident=False)
                    self.offers_always = False
                    return
                if sensitive:
                    self.risky(SENSITIVE_READ_REASON)
                    return
                if budget[0] <= 0:
                    self.risky("searches a folder tree too large to check", confident=False)
                    self.offers_always = False
                    return

    def _git_path_exists(self, globals_: Sequence[str]) -> Callable[[str], bool]:
        """Whether a word names an existing path where git runs (after any -C)."""
        subdirs = [self._tilde_variants(globals_[k + 1])[0]
                   for k in range(len(globals_) - 1) if globals_[k] == "-C"]
        bases = []
        for cwd in self.cwds:
            if cwd is not None:
                base = cwd
                for sub in subdirs:
                    base = base / sub
                bases.append(base)

        def exists(word: str) -> bool:
            path = self._tilde_variants(word)[0]
            return any(os.path.lexists(base / path) for base in bases)

        return exists

    def _git_bases(self, globals_: Sequence[str]) -> list[Path] | None:
        """The folders git runs in (cwd plus any -C), or None if one is unknown."""
        subdirs = [self._tilde_variants(globals_[k + 1])[0]
                   for k in range(len(globals_) - 1) if globals_[k] == "-C"]
        bases = []
        for cwd in self.cwds:
            if cwd is None:
                return None
            base = cwd
            for sub in subdirs:
                base = base / sub
            bases.append(base)
        return bases

    def check_git_reads(self, globals_: Sequence[str], *, whole_tree: bool = True) -> None:
        """History/pathspecs may read protected state without naming a disk path.

        Existing name exclusions cannot represent configured store locations.
        Conservatively card a repository containing one, including discovery
        from a child directory and linked metadata/common object directories.
        """
        for base in self._git_bases(globals_) or []:
            if whole_tree and self._contains_blocked(base):
                self.risky(SENSITIVE_READ_REASON)
                return
            store = _GitRefStore.find(base, allow_reftable=True)
            if store is None:
                continue
            paths = (store.work_tree, store.git_dir, store.common) if whole_tree else (
                store.git_dir, store.common,
            )
            for path in paths:
                resolved = self.resolve(path)
                if self._contains_blocked(path) or (
                    resolved is not None and self._contains_blocked(resolved)
                ):
                    self.risky(SENSITIVE_READ_REASON)
                    return

    def _git_ref_lookup(self, globals_: Sequence[str]) -> Callable[[str], bool]:
        """Whether a word names a ref of the repo git runs in (Ruling 64b).

        Checks what git's revision lookup tries: HEAD, @ and the special
        heads; all-caps names held as a file in the git dir (pseudorefs);
        and refs/<w>, refs/tags/<w>, refs/heads/<w>, refs/remotes/<w> and
        refs/remotes/<w>/HEAD, loose (in the common dir of a linked worktree
        too) or in packed-refs. Loose refs count only as regular files whose
        every path part matches a directory entry exactly, so "." or a
        folder (refs/tags) never counts and case-insensitive APFS can't turn
        INDEX into .git/index. Nothing is read until a word needs it, and
        one lookup serves both the check and the rebuild (fix round 5).
        Fails closed: when the repo can't be found or read (or uses
        reftable), every word counts as a ref.
        """
        key = tuple(globals_)
        cached = self._ref_lookups.get(key)
        if cached is not None:
            return cached
        stores: list[_GitRefStore | None] | None = None

        def names_ref(word: str) -> bool:
            nonlocal stores
            if _SPECIAL_HEAD_RE.match(word):
                return True
            if stores is None:
                bases = self._git_bases(globals_)
                stores = [_GitRefStore.find(base) for base in bases] if bases else [None]
            return any(store is None or store.names_ref(word) for store in stores)

        self._ref_lookups[key] = names_ref
        return names_ref

    def _out_of_time(self) -> bool:
        """True once this call's walks have used up _WALK_SECONDS."""
        now = _walk_clock()
        if self._walk_started is None:
            self._walk_started = now
        return now - self._walk_started > _WALK_SECONDS

    def _tree_is_sensitive(self, root: Path, *, budget: list[int]) -> bool:
        """True on a sensitive entry; False otherwise, with budget[0] <= 0 if a limit tripped."""
        for current, dirnames, filenames, links in _walk(str(root), self._out_of_time):
            if self._out_of_time():
                budget[0] = 0
                return False
            if self._blocked_path(current):
                return True
            if os.path.basename(current) == ".git":
                stores = [d for d in dirnames if d in _GIT_OBJECT_STORES]
                dirnames[:] = [d for d in dirnames if d not in _GIT_OBJECT_STORES]
                # Object stores are binary blobs: check names only, free of budget.
                for store in stores:
                    found = _store_has_sensitive_name(
                        os.path.join(current, store), self._out_of_time, self._blocked_path,
                        self._linked_tree_is_sensitive,
                    )
                    if found is None:
                        budget[0] = 0
                        return False
                    if found:
                        return True
            prefix = _child_prefix(current)
            for name in itertools.chain(dirnames, filenames):
                budget[0] -= 1
                if budget[0] <= 0:
                    return False
                if budget[0] % _CLOCK_EVERY == 0 and self._out_of_time():
                    budget[0] = 0
                    return False
                full = prefix + name
                if self._blocked_path(full) or _sensitive_text(full):
                    return True
                if _PEM_NAME_RE.search(name):
                    if self._out_of_time():
                        budget[0] = 0
                        return False
                    if self._pem_is_sensitive(full):
                        return True
                if name in links and self._linked_tree_is_sensitive(full):
                    return True
        if self._out_of_time():  # the walk may have stopped inside a huge folder
            budget[0] = 0
        return False

    # -- driver -------------------------------------------------------------

    def run(self, command: str, *, top: bool = True) -> None:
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
        if scan.bracket_glob:
            self.risky("uses a [...] glob pattern that can't be checked", confident=False)
        if scan.locale_quote:
            self.risky('uses $"..." locale quoting', confident=False)
        if scan.history:
            self.risky("uses ! history expansion", confident=False)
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
        if top and self.git_hardening:
            simple = len(segments) == 1 and not segments[0].redirects
            if not simple:
                self.risky("git reads can run without a card only as a single command "
                           "without redirection")
            else:
                words, at, sub = self.git_hardening[0]
                self.hardened = self._harden_git(words, at, sub)
                # Ruling 76b: blame prints file content, so the output filter applies.
                self.hardened_prints_content = (_git_prints_content(sub, words[at + 1:])
                                                or sub == "blame")
                if self.hardened is None:  # git_read_only parsed it, so never expected
                    self.risky(f"git {sub} arguments can't be rebuilt safely")

    def _harden_git(self, words: list[str], at: int, sub: str) -> str | None:
        """The git command S4 executes instead of the raw text (None: can't build it).

        status and branch: ``git <hardening -c options> --no-pager <original
        globals> <sub> <rest>``. diff, show and log are rebuilt from their
        parsed parts (Ruling 64): ``git <hardening> <globals> <sub>
        --no-ext-diff --no-textconv <options> --end-of-options <revisions,
        each peeled to ^{commit}> -- <pathspecs> [<Ruling 53 exclusions> when
        it can print file contents]``. No user word reaches git before the
        "--" unless it parsed as an option or as an allowlisted revision.
        """
        # shlex.join quotes every word; expand a leading ~ first, as bash did.
        words = [self._tilde_variants(w)[0] for w in words]
        original_globals: list[str] = []
        k = 1
        while k < at:
            if words[k] == "-C" and k + 1 < at:
                original_globals += words[k:k + 2]
                k += 2
                continue
            if words[k] not in ("--no-pager", "-P", "--no-optional-locks"):  # already set
                original_globals.append(words[k])
            k += 1
        rest = words[at + 1:]
        head = [words[0], *_GIT_HARDENING_GLOBALS, *original_globals, sub]
        if sub == "blame":  # Ruling 76b: rebuilt from its parsed parts
            blame = _git_blame_args(rest)
            if isinstance(blame, str):
                return None
            return shlex.join([*head, *blame[0], "--", blame[1]])
        if sub not in _GIT_DIFF_READS:
            return shlex.join([*head, *rest])
        parsed = _git_rev_args(sub, rest, self._git_path_exists(words[1:at]),
                               self._git_ref_lookup(words[1:at]))
        if isinstance(parsed, str):
            return None
        tail = list(_GIT_SENSITIVE_EXCLUDES) if _git_prints_content(sub, rest) else []
        # --end-of-options: an option that git reads as taking a value, but
        # the parser doesn't, can take only this word, never a revision (git
        # splits off the first "--" before it parses any option).
        return shlex.join(
            [*head, "--no-ext-diff", "--no-textconv", *parsed.options, "--end-of-options",
             *parsed.revisions, "--", *parsed.pathspecs, *tail]
        )

    def segment(self, seg: _Segment) -> None:
        for op, target in seg.redirects:
            self.redirect(op, target, seg)
        words = seg.words
        assigns = 0
        while assigns < len(words) and _ASSIGN_RE.match(words[assigns]):
            assigns += 1
        if any(not _env_assignment_safe(w) for w in words[:assigns]):
            self.risky(ENV_INJECTION_REASON, confident=False)
        words = words[assigns:]
        if not words:
            return
        if None in self.cwds:
            self.risky("runs in a directory that can't be determined", confident=False)
        saved, self.seg_written = self.seg_written, Counter()
        try:
            self.program(words, seg, depth=0)
            self.check_reads(words, skip_written=True)
        finally:
            self.seg_written = saved

    def redirect(self, op: str, target: str, seg: _Segment) -> None:
        if op in (">", ">>", ">|", "&>", "&>>", ">&", "<>"):
            if op == ">&" and target in _STDIO_FDS:
                return  # fd duplication or move such as 2>&1, >&-, 2>&1-
            if op == ">&" and _FD_RE.match(target):
                self.risky("writes to an inherited file descriptor", confident=False)
                return
            if target == "/dev/null" and op != "<>":
                return
            self.risky("redirects output to a file")
            self.write(target, argument=False)
            if op == "<>":
                self.check_reads([target])
        elif op in ("<", "<&"):
            if op == "<&" and target in _STDIO_FDS:
                return
            if op == "<&" and _FD_RE.match(target):
                self.risky("reads an inherited file descriptor", confident=False)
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
            if name == "eval" and self.eval_depth < 3:
                # eval runs its joined arguments as a command line: analyse that
                # too, so a cd or write inside it is tracked.
                self.eval_depth += 1
                self.run(" ".join(args), top=False)
                self.eval_depth -= 1
            elif name == "exec":
                inner = [a for a in args if not a.startswith("-")]
                if inner:
                    self.program(inner, seg, depth + 1)
                self.taint_cwd()
            else:
                self.taint_cwd()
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
            self.taint_cwd()
        elif name == "open":
            self.risky("opens an app or file")
            self.offers_always = False
        elif name == "git":
            self.git(args, list(words), depth)
        elif name in _NETWORK:
            self.network_program(name, args)
        elif name in _WRITERS:
            self.writer(name, args)
        elif name in ("tar", "bsdtar", "gtar"):
            self.tar(args)
        elif name == "unzip":
            self.unzip(args)
        elif name in ("declare", "typeset", "readonly", "local") and any(
            a.startswith("-") and not a.startswith("--") and set(a[1:]) & set("xg") for a in args
        ):
            # Ruling 77g (M1): exporting through another builtin is an env prefix too.
            self.risky(ENV_INJECTION_REASON, confident=False)
        elif name == "export":
            self.risky("exports environment variables")
            names = [a for a in args if not a.startswith("-")]
            if any(a.startswith("-") for a in args) or any(
                    not _env_assignment_safe(a) for a in names):
                self.risky(ENV_INJECTION_REASON, confident=False)
        elif name == "zip":
            self.zip(args)
        elif name == "kill":
            self.risky("sends signals to processes")
        elif name == "dd":
            self.risky("writes data (dd)")
            for arg in args:
                if arg.startswith("of="):
                    self.write(arg[3:])
        elif name == "cd":
            self.cd(args)
        elif name in ("pushd", "popd"):
            self.risky(f"changes the directory stack ({name})")
            targets = [a for a in args if not a.startswith(("-", "+"))]
            if name == "pushd" and targets and len(targets) == len(args):
                self.cd(targets[:1])
            else:
                self.taint_cwd()  # popd, or pushd rotating the stack
        elif name in ("find", "file", "date", "ps"):
            self.read_only_with_flags(name, args)
        elif name in _READ_ONLY_PLAIN:
            if name in ("grep", "rg"):
                self.search(name, args)
            elif name == "du":
                _, _, values, positionals = _parse_opts(args, "BdItX", frozenset({
                    "--block-size", "--max-depth", "--threshold", "--exclude",
                    "--exclude-from", "--files0-from", "--time-style",
                }))
                self.check_reads([value for _, value in values])
                if any(arg.split("=", 1)[0] == "--files0-from" for arg in args):
                    self.unknown_read_sources()
                self.check_recursive_reads(positionals or ["."])
            elif name == "ls" and any(
                arg == "--recursive" or (arg.startswith("-") and not arg.startswith("--")
                                          and "R" in arg) for arg in args
            ):
                positionals, _ = _split_args(args, frozenset({"--format", "--sort"}))
                self.check_recursive_reads(positionals or ["."])
        elif name in ("tr", "seq"):
            pass  # M6: they read only stdin or their arguments and write only stdout
        elif name in ("sort", "uniq", "sed"):
            problem = _text_filter_problem(name, args)  # M6: read-only within limits
            if problem:
                self.risky(problem)
        else:
            self.risky(f"runs a program the app doesn't recognise ({name})", confident=False)
            self.taint_cwd()  # it may be a function or script that changes directory

    def taint_cwd(self) -> None:
        """Later segments may run in a directory the classifier can't know."""
        if None not in self.cwds:
            self.cwds.append(None)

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
        if _ssh_family_dynamic("ssh", args):
            self.risky(SSH_EXEC_REASON, confident=False)  # Rulings 77g/77i
            self.taint_cwd()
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
                self.risky(ENV_INJECTION_REASON, confident=False)  # Ruling 77g (M1)
                return
            if arg in ("-u", "--unset") or arg.startswith(("-u", "--unset=")) or arg == "-i":
                self.risky(ENV_INJECTION_REASON, confident=False)  # Ruling 77g (M1)
            if arg in ("-u", "-P", "-C", "--unset", "--chdir"):
                i += 2
                continue
            if arg.startswith("-"):
                i += 1
                continue
            if _ASSIGN_RE.match(arg):
                if not _env_assignment_safe(arg):
                    self.risky(ENV_INJECTION_REASON, confident=False)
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
        # A known local service still needs an explicit network approval to bind.
        if (name in {"python", "python3"} or _PYTHON_RE.fullmatch(name)):
            leading = list(args)
            while leading and leading[0] in {"-u", "-B", "-E", "-I", "-s", "-S"}:
                leading.pop(0)
            if leading[:2] == ["-m", "http.server"]:
                self.network = True
                self.risky("uses the network (http.server)")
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

    def git(self, args: list[str], words: list[str], depth: int) -> None:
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
        if unsafe_global:
            # Recorded before any early return, e.g. `git -c core.sshCommand=… fetch`.
            self.risky(f"git option {unsafe_global} can change what git runs",
                       confident=False)
            self.offers_always = False
        if i >= len(args):
            self.risky("runs git")
            return
        sub, rest = args[i], args[i + 1:]
        low = sub.lower()
        # Ruling 76b blame accepts one exact, checked file, not a tree/pathspec.
        # Its metadata still needs C1 checks; unrelated working files do not.
        self.check_git_reads(args[:i], whole_tree=low != "blame")
        if low in _GIT_HISTORY_READS and any(_names_key_material(r) for r in rest):
            self.risky(SENSITIVE_READ_REASON)
        rest_positionals = [r for r in rest if not r.startswith("-")]
        remote_sub = rest_positionals[0].lower() if rest_positionals else ""
        if (
            low in _GIT_NETWORK
            or (low == "remote" and remote_sub in {"update", "prune", "show", "set-head"})
            or (low == "archive" and any(r.startswith("--remote") for r in rest))
        ):
            self.network = True
            self.risky(f"uses the network (git {low})")
            if low == "clone" and len(rest_positionals) >= 2:
                self.write(rest_positionals[-1], folder_grant=True)
            return
        if unsafe_global:
            return
        if sub in _GIT_READ_ONLY:
            reason = _git_content_read_problem(sub, rest, args[:i])
            if reason:
                self.risky(reason)
                return
            # words[0] is the program, so the subcommand sits at words[i + 1].
            self.git_read_only(sub, rest, words, i + 1, depth, self._git_path_exists(args[:i]))
            return
        if sub == "blame":  # Ruling 76b (+ addendum): one path, allowlisted options, card-less
            parsed_blame = _git_blame_args(rest)
            if isinstance(parsed_blame, str):
                self.risky(parsed_blame)
                return
            # No repository base change (-C, --git-dir, --work-tree, -c; GIT_DIR/GIT_WORK_TREE
            # in the env prefix are refused as env injection), and the path, resolved against
            # the cwd, inside the allowed folders (the output filter is no safety net here).
            if any(g not in ("--no-pager", "-P", "--no-optional-locks") for g in args[:i]):
                self.risky("runs git blame with a changed repository or setting")
                return
            resolved = self._resolve_all(parsed_blame[1])
            if not resolved or any(p is None or not any(_under(p, root, fold_case=False)
                                                        for root in self.roots) for p in resolved):
                self.risky("runs git blame on a file outside the allowed folders")
                return
            if depth == 0:
                self.git_hardening.append((words, i + 1, sub))
            return
        if low in _GIT_MUTATING:
            self.risky(f"changes git history or working tree (git {low})")
        else:
            self.risky(f"runs git {low}")

    def git_read_only(
        self, sub: str, rest: list[str], words: list[str], sub_at: int, depth: int,
        exists: Callable[[str], bool],
    ) -> None:
        for k, r in enumerate(rest):
            name = r.split("=", 1)[0]
            if "%G" in r or _long_prefix(name, ("--show-signature", "--verify-signatures")):
                # Signature checks run gpg/ssh-keygen (gpg.program) from config.
                self.risky(f"git {sub} {r} verifies signatures with an external program")
                return
            if name in _GIT_SAFE_PREFIX_OPTIONS:
                continue
            if _long_prefix(name, ("--output",)):
                self.risky(f"git {sub} --output writes a file")
                _, eq, target = r.partition("=")
                if not eq and k + 1 < len(rest):
                    target = rest[k + 1]
                if target:
                    self.write(target)
                return
            if _long_prefix(name, _GIT_RUNS_PROGRAMS):
                self.risky(f"git {sub} {r} can run another program")
                return
        if sub == "branch":
            if not _git_branch_read_only(rest):
                self.risky("changes branches (git branch)")
                return
        elif sub == "status":
            if any(r in ("--verbose", "-v", "-vv")
                   or (r.startswith("-") and not r.startswith("--") and "v" in r)
                   for r in rest):
                self.risky("git status -v shows diffs, which repo config can filter")
                return
        # diff / show / log: git expands pathspec patterns itself, over history too.
        unverifiable = [r for r in rest
                        if not r.startswith("-") and (_GLOB_CHARS & set(r) or ":(" in r)]
        if sub in _GIT_DIFF_READS and unverifiable:
            self.risky(f"git pathspec pattern {unverifiable[0]} can't be checked",
                       confident=False)
            return
        if sub in _GIT_DIFF_READS:
            parsed = _git_rev_args(sub, rest, exists, self._git_ref_lookup(words[1:sub_at]))
            if isinstance(parsed, str):
                self.risky(parsed)
                return
        if depth == 0:
            self.git_hardening.append((words, sub_at, sub))

    def network_program(self, name: str, args: list[str]) -> None:
        self.network = True
        self.risky(f"uses the network ({name})")
        if name == "sftp" and _ssh_family_dynamic("sftp", args):
            self.risky(SSH_EXEC_REASON, confident=False)  # Ruling 77g (M2)
            self.taint_cwd()
        if name == "curl":
            if any(a in ("-K", "--config") or a.startswith("--config=")
                   or (a.startswith("-") and not a.startswith("--") and "K" in a)
                   for a in args):
                self.risky("reads curl options (such as output paths) from a config file",
                           confident=False)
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
            if name == "rsync" and any(_long_option_names(arg, ("--files-from",)) for arg in args):
                self.unknown_read_sources()
            if name == "rsync" and _rsync_remote_shell_dynamic(args):
                self.risky(RSYNC_EXEC_REASON, confident=False)
                self.taint_cwd()
            if name == "rsync" and any(
                (a.startswith("--") and a.split("=", 1)[0] not in _RSYNC_KNOWN_LONG
                 and not _long_option_names(a, _RSYNC_EXEC_LONG))
                or (a.startswith("-") and not a.startswith("--") and len(a) > 1
                    and not set(a[1:]) <= _RSYNC_FLAG_LETTERS | set("eM"))
                for a in args
            ):
                self.risky(RSYNC_UNKNOWN_REASON, confident=False)  # Ruling 77g (M2)
                self.taint_cwd()
            if name == "scp" and _ssh_family_dynamic("scp", args):
                self.risky(SSH_EXEC_REASON, confident=False)
                self.taint_cwd()
            positionals, _ = _split_args(args, frozenset({"-i", "-P", "-o", "-F", "-e", "-S", "-J",
                                                          "-c", "-l", "-D", "-X"}))
            # These programs share some option spellings with different arities
            # (scp -l takes a value; rsync -l does not). Check every possible
            # operand, including values, rather than letting that ambiguity hide
            # a source. An absolute/local path may legitimately contain ':'.
            self.check_recursive_reads(list(dict.fromkeys([
                *positionals, *(arg for arg in args if not arg.startswith("-")),
            ])))
            if len(positionals) >= 2 and ":" not in positionals[-1]:
                sources = [p.split(":", 1)[-1] if ":" in p else p for p in positionals[:-1]]
                self.write_into(positionals[-1], sources)

    def writer(self, name: str, args: list[str]) -> None:
        reason, mode, value_opts = _WRITERS[name]
        if name == "install" and any(
            a == "--directory" or (a.startswith("-") and not a.startswith("--") and "d" in a)
            for a in args
        ):
            reason, mode = "creates directories", "all"  # install -d dir1 dir2 …
        self.risky(reason)
        positionals, values = _split_args(args, value_opts)
        targets = [v for opt, v in values if opt in ("-t", "--target-directory")]
        if (name in _DEST_WRITERS and mode != "all") or name == "mv":
            # Ruling 77: name the exact destination of each source.
            no_target_dir = any(a in ("-T", "--no-target-directory") for a in args)
            if targets:
                dest, sources, is_dir = targets[-1], positionals, True
            elif len(positionals) >= 2:
                dest, sources, is_dir = positionals[-1], positionals[:-1], False
            else:
                dest, sources, is_dir = ".", positionals, True
            if name in {"cp", "mv", "install"}:
                self.check_recursive_reads(sources)
            if name == "mv":
                # Ruling 84a (final rule): nothing strictly inside a git folder (an ancestor
                # component ends in .git), whatever its own name, moves out of one (a git
                # folder's own entry is the .git rule's: the sandbox never renames it).
                dests = [p for p in self._resolve_all(dest) if p is not None]
                for src in sources:
                    for path in self._resolve_all(src):
                        if (path is not None and inside_git_dir(path.parent)
                                and any(not inside_git_dir(d) for d in dests)):
                            self.refuse(GIT_MOVE_OUT_REFUSAL.format(path=path))
                            return
                for src in sources:  # moving removes the source
                    self.write(src)
            if no_target_dir:
                self.write(dest)
            else:
                self.write_into(dest, sources, is_dir=is_dir)
            return
        if mode == "all":
            targets += positionals
        elif mode == "last":
            if not targets:
                targets = positionals[-1:] if len(positionals) >= 2 else ["."]
        else:  # after_first
            targets += positionals[1:]
        for target in targets:
            self.write(target)
        if name in {"rm", "chmod", "chown", "chgrp"}:
            self.check_recursive_reads(targets)

    def tar(self, args: list[str]) -> None:
        """Ruling 77: ``tar -x`` writes unknown names into ``-C dir`` (or the cwd): a
        folder grant, refused for a broad or protected folder; ``-c``/``-r``/``-u`` write
        the ``-f`` archive."""
        tokens = list(args)
        if tokens and not tokens[0].startswith("-"):
            tokens[0] = "-" + tokens[0]  # old-style bundled letters: `tar xzf a.tgz`
        # Ruling 77b: options that run a program are dynamic code; unknown ones taint.
        exec_long = {a for a in tokens if _long_option_names(a, _TAR_EXEC_LONG)}
        if exec_long or any(a.startswith("-") and not a.startswith("--")
                            and _tar_short_exec(a[1:]) for a in tokens):
            self.risky(TAR_EXEC_REASON, confident=False)
            self.taint_cwd()
        unknown_long = [a.split("=", 1)[0] for a in tokens if a.startswith("--")
                        and a.split("=", 1)[0] not in _TAR_KNOWN_LONG
                        and not _long_option_names(a, _TAR_EXEC_LONG)]
        unknown_short = [a for a in tokens if a.startswith("-") and not a.startswith("--")
                         and not _tar_short_known(a[1:])]
        if unknown_long or unknown_short:
            self.risky(TAR_UNKNOWN_REASON, confident=False)
            self.taint_cwd()
        extract = create = False
        directories: list[str] = []
        archives: list[str] = []
        read_operands: list[tuple[bool, str]] = []
        if any(_long_option_names(arg, ("--files-from",))
               or (arg.startswith("-") and not arg.startswith("--") and "T" in arg)
               for arg in tokens):
            self.unknown_read_sources()
        i = 0
        while i < len(tokens):
            arg = tokens[i]
            if arg.startswith("--"):
                name, has_value, value = arg.partition("=")
                if name in ("--extract", "--get"):
                    extract = True
                elif name in ("--create", "--append", "--update"):
                    create = True
                elif name in ("--directory", "--file"):
                    if not has_value and i + 1 < len(tokens):
                        i += 1
                        value = tokens[i]
                    (directories if name == "--directory" else archives).append(value)
                    if name == "--directory":
                        read_operands.append((True, value))
            elif arg.startswith("-") and len(arg) > 1:
                letters = arg[1:]
                for j, ch in enumerate(letters):
                    if ch == "x":
                        extract = True
                    elif ch in "cru":
                        create = True
                    elif ch in "fCTXbs":
                        value = letters[j + 1:]
                        if not value and i + 1 < len(tokens):
                            i += 1
                            value = tokens[i]
                        if ch == "f":
                            archives.append(value)
                        elif ch == "C":
                            directories.append(value)
                            read_operands.append((True, value))
                        break
            elif arg != "-":
                read_operands.append((False, arg))
            i += 1
        if extract:
            self.risky("extracts an archive")
            self.write(directories[-1] if directories else ".", folder_grant=True)
        elif create:
            self.risky("creates an archive")
            # -C is relative to the preceding -C; it does not change the shell
            # cwd. Inspect operands in order without leaking that temporary base.
            saved_cwds = self.cwds
            try:
                for changes_base, operand in read_operands:
                    self.check_reads([operand])
                    self.check_recursive_reads([operand])
                    if changes_base:
                        self.cwds = self._resolve_all(operand)
            finally:
                self.cwds = saved_cwds
            for target in archives or ["."]:
                if target and target != "-":
                    self.write(target)
        else:
            self.risky("runs tar in a mode the classifier doesn't analyse", confident=False)

    def zip(self, args: list[str]) -> None:
        """``zip archive files…`` writes the archive; ``-TT``/``--unzip-command`` run a
        program (Ruling 77b)."""
        self.risky("creates an archive")
        if any(_long_option_names(arg, ("--names-stdin",))
               or (arg.startswith("-") and not arg.startswith("--") and "@" in arg)
               for arg in args):
            self.unknown_read_sources()
        if any(a.startswith("-TT") or _long_option_names(a, _ZIP_EXEC_LONG)
               or (not a.startswith("--") and a.startswith("-") and len(a) > 2 and "T" in a)
               for a in args):  # Ruling 77e: any bundle with T
            self.risky(ZIP_EXEC_REASON, confident=False)
            self.taint_cwd()
        # Ruling 77d: an allowlist; anything else may run a program and taints.
        unknown = [a for a in args if a.startswith("-") and a != "-" and not a.startswith("-TT")
                   and not (a.startswith("--") and (a.split("=", 1)[0] in _ZIP_KNOWN_LONG
                                                    or _long_option_names(a, _ZIP_EXEC_LONG)))
                   and not (not a.startswith("--") and (a in _ZIP_VALUE_OPTS
                                                        or set(a[1:]) <= _ZIP_FLAG_LETTERS))]
        if unknown:
            self.risky(ZIP_UNKNOWN_REASON, confident=False)
            self.taint_cwd()
        positionals, _ = _split_args(args, frozenset({"-TT", "--unzip-command", *_ZIP_VALUE_OPTS}))
        if positionals:
            self.write(positionals[0])
            self.check_recursive_reads(positionals[1:])

    def unzip(self, args: list[str]) -> None:
        self.risky("extracts an archive")
        _, values = _split_args(args, frozenset({"-d", "-x", "-P"}))
        directories = [v for o, v in values if o == "-d"]
        self.write(directories[-1] if directories else ".", folder_grant=True)

    def cd(self, args: list[str]) -> None:
        positionals = [a for a in args if a == "-" or not a.startswith("-")]
        target = positionals[0] if positionals else None
        new: list[Path | None]
        if target is None:
            new = [self.home]
        elif target == "-":
            new = [None]  # OLDPWD is never known
        else:
            new = self._resolve_all(target)
        # cd can fail, so later segments may still run in any earlier directory.
        merged: list[Path | None] = []
        for c in self.cwds + new:
            if c not in merged:
                merged.append(c)
        if len(merged) > _CWD_LIMIT:
            # Keep the newest directories; the dropped ones make the cwd unknown.
            known = [c for c in merged if c is not None]
            merged = known[-(_CWD_LIMIT - 1):] + [None]
        self.cwds = merged

    def read_only_with_flags(self, name: str, args: list[str]) -> None:
        if name == "find":
            if any(arg.split("=", 1)[0] == "-files0-from" for arg in args):
                self.unknown_read_sources()
            # Expression operands can themselves name folders; conservatively
            # check every non-option word, and '.' when no root was supplied.
            candidates = [arg for arg in args if not arg.startswith("-")]
            # BSD/GNU find allow leading traversal flags before the roots. An
            # expression's value is not a root (find -name '*.txt' reads '.').
            first = next((arg for arg in args if arg not in {"-H", "-L", "-P", "-E", "-X"}), "")
            implicit = not first or first.startswith("-") or first in {"!", "("}
            self.check_recursive_reads(candidates + (["."] if implicit else []))
            bad = next((a for a in args if a in _FIND_UNSAFE), None)
            if bad:
                self.risky(f"find {bad} runs commands, deletes or writes files")
        elif name == "file":
            if any(_long_prefix(a.split("=", 1)[0], ("--compile",))
                   or (a.startswith("-") and not a.startswith("--") and "C" in a)
                   for a in args):
                self.risky("file -C writes a compiled magic file")
        elif name == "date":
            unknown = next((a for a in args if a.startswith("--")
                            and a.split("=", 1)[0] not in _DATE_LONG_OK), None)
            if unknown or any(a in ("-s", "-f") for a in args):
                self.risky("may set the system date")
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
        if name == "grep":
            known, short_values, long_values = _GREP_LONG, "ABCDdefm", _GREP_LONG_VALUES
        else:
            known, short_values, long_values = _RG_LONG, "ABCEMTdefgjmrt", _RG_LONG_VALUES
        shorts, longs, opt_values, positionals = _parse_opts(args, short_values, long_values)
        long_names = [n for n, _ in longs]
        unknown = next((n for n in long_names if n not in known), None)
        if unknown:
            # Includes abbreviations (getopt_long accepts --recur for --recursive).
            self.risky(f"uses an unrecognized {name} option ({unknown})", confident=False)
        # Option values can name files too: -f/dev/stdin, --file=~/.ssh/x.
        self.check_reads([v for _, v in opt_values])
        if name == "rg" and set(long_names) & {"--pre", "--pre-glob", "--hostname-bin"}:
            self.risky("rg --pre runs another program")
        follows = (
            bool(set(long_names) & {"--follow", "--dereference-recursive"})
            or (name == "rg" and "L" in shorts)
            or (name == "grep" and ("R" in shorts or "S" in shorts))
        )
        if follows:
            # A symlink deep in the tree could lead anywhere, e.g. into ~/.ssh.
            self.risky("searches recursively following symlinks", confident=False)
            self.offers_always = False
        pattern_by_option = bool({"e", "f"} & set(shorts)) or bool(
            {"--regexp", "--file"} & set(long_names)
        )
        paths = positionals if pattern_by_option else positionals[1:]
        if name == "grep":
            recursive = (
                bool({"r", "R"} & set(shorts))
                or bool({"--recursive", "--dereference-recursive"} & set(long_names))
                or any(o in ("-d", "--directories") and v == "recurse" for o, v in opt_values)
            )
            if not recursive:
                return
        # Every non-option word is checked: guessing which one is the pattern
        # is how a real folder slips through.
        self.check_recursive_reads(positionals + ([] if paths else ["."]))


_GIT_PATHSPEC_MODES = frozenset({"--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs"})


def _git_content_read_problem(sub: str, rest: Sequence[str], globals_: Sequence[str]) -> str:
    """Why a content-printing git read can't be auto-approved (empty if it can).

    Every word is scanned, not just those before "--": an option that takes a
    value swallows a following "--" in git (Ruling 55). Revisions and
    pathspecs are judged by _git_rev_args (Ruling 64).
    """
    if sub not in ("diff", "show", "log") or not _git_prints_content(sub, rest):
        return ""
    words = list(rest)
    names = [w.split("=", 1)[0] for w in words]
    if any(g in _GIT_PATHSPEC_MODES for g in globals_):
        return ("git pathspec modes (--literal/--glob/--noglob-pathspecs) would disable the "
                "exclusions that keep sensitive files out of its output")
    if any(w in _GIT_VALUE_OPTIONS and nxt == "--" for w, nxt in zip(words, words[1:])):
        return f"git {sub} has an option that takes \"--\" as its value"
    if "--full-diff" in names:
        # Pathspecs then only choose commits: every file of them is printed.
        return f"git {sub} --full-diff prints files the exclusions can't hide"
    if sub in ("show", "diff") and any(n in _GIT_SHOW_REF_SETS for n in names):
        # Pathspecs don't filter blob objects, a ref can point at one, and a
        # ref at a subtree rebases its paths; ref targets aren't peeled.
        return f"git {sub} over a set of refs can print files the exclusions can't hide"
    if sub == "log" and any(w == "--follow" or w.startswith("-L") for w in words):
        # git refuses -L, and --follow with more than one pathspec, so these
        # can't run with the Ruling 53 exclusions.
        return ("git log -L or --follow with patches can't run with the exclusions that keep "
                "sensitive files out of its output")
    if any(n in _GIT_LAYOUT_OPTIONS or n.startswith("--output-indicator-") for n in names) or any(
        w.startswith("-") and not w.startswith("--") and "z" in w[1:] for w in words
    ):
        # These move or rewrite the file headers the output filter reads.
        return f"git {sub} output layout options hide file headers from the output filter"
    return ""


# Options that move or rewrite file headers (the output filter needs them as
# git prints them by default); -z (NUL-separated) is checked separately.
_GIT_LAYOUT_OPTIONS = frozenset({
    "--line-prefix", "--graph", "--src-prefix", "--dst-prefix", "--relative",
})

# Ruling 64, rule 1: the only revision syntax diff/show/log run without a
# card. A base is "@" or a ref name under git check-ref-format's rules (HEAD,
# FETCH_HEAD, branches, tags and hex object names all qualify) from a
# conservative character set with no ":", "{", "~" or "^"; it may be followed
# by ~N / ^N / ^ steps. Then "^A", "A^!", "A^@" and the ranges "A..B" and
# "A...B" (one side may be empty). Nothing else: no ^{type}, @{...}, :/text,
# :path, REV: or REV:path (rule 3 allows REV:path itself in two shapes).
_REF_BASE_RE = re.compile(r"[A-Za-z0-9._/+#,=%@-]+", re.ASCII)
_REV_STEPS_RE = re.compile(r"(?:~[0-9]*|\^[0-9]*)*", re.ASCII)


def _ref_name_ok(name: str) -> bool:
    if name == "@":
        return True
    if not _REF_BASE_RE.fullmatch(name) or name.startswith("-"):
        return False
    if name.startswith("/") or name.endswith(("/", ".")) or "//" in name or ".." in name:
        return False
    return all(part and not part.startswith(".") and not part.endswith(".lock")
               for part in name.split("/"))


def _single_revision_ok(word: str) -> bool:
    """A base followed by ~N / ^N steps (HEAD, main~2, abc1234^2~1)."""
    cut = len(word)
    for k, ch in enumerate(word):
        if ch in "~^":
            cut = k
            break
    return _ref_name_ok(word[:cut]) and bool(_REV_STEPS_RE.fullmatch(word[cut:]))


def _revision_ok(word: str) -> bool:
    """Ruling 64 rule 1: is this word an auto-approvable revision?"""
    for sep in ("...", ".."):
        if sep in word:
            left, _, right = word.partition(sep)
            return bool(left or right) and all(
                _single_revision_ok(side) for side in (left, right) if side)
    if word.startswith("^"):
        return _single_revision_ok(word[1:])
    if word.endswith(("^!", "^@")):
        return _single_revision_ok(word[:-2])
    return _single_revision_ok(word)


def _peel_revision(word: str) -> str:
    """REV -> REV^{commit} on each side (rule 2): a tree or blob id then fails."""
    for sep in ("...", ".."):
        if sep in word:
            left, _, right = word.partition(sep)
            return sep.join(f"{side}^{{commit}}" if side else "" for side in (left, right))
    if word.startswith("^"):
        return f"^{word[1:]}^{{commit}}"
    if word.endswith(("^!", "^@")):
        return f"{word[:-2]}^{{commit}}{word[-2:]}"
    return f"{word}^{{commit}}"


# Short diff options that take a value (git parse-options also takes it from
# the next word when the letter ends a bundle, as in "-pS needle"), and those
# whose optional value can only be attached (the rest of a bundle is theirs).
_GIT_SHORT_VALUE_LETTERS = frozenset("SGIOl")
_GIT_SHORT_OPTARG_LETTERS = frozenset("UMCBX")


def _bundle_takes_value(word: str) -> bool:
    """True for a short bundle such as ``-pS`` that ends in a value letter."""
    if word.startswith("--") or len(word) < 3:
        return False
    for k, ch in enumerate(word[1:], start=1):
        if ch in _GIT_SHORT_VALUE_LETTERS:
            return k == len(word) - 1
        if ch in _GIT_SHORT_OPTARG_LETTERS or ch.isdigit():
            return False
    return False


# Ruling 64b: an existing path given without "--" that could also be read as
# a revision (an object id or revision syntax) gets a card; refs are checked
# by _Analysis._git_ref_lookup.
_AMBIGUOUS_PATH_RE = re.compile(r"^[0-9a-fA-F]{4,64}$|[~^:@{}]|\.\.")
# HEAD, @ and the special heads (FETCH_HEAD, ORIG_HEAD ...) are always refs;
# other all-caps names are refs when $GIT_DIR holds a file of that name.
_SPECIAL_HEAD_RE = re.compile(r"^(?:@|[A-Z_]*HEAD|AUTO_MERGE)$")
_PSEUDO_REF_RE = re.compile(r"^[A-Z_]+$")


@dataclass(frozen=True)
class _GitRevArgs:
    """diff/show/log arguments as the canonical rebuild emits them (Ruling 64)."""

    options: tuple[str, ...]  # option values attached (--grep=x, -Sx)
    revisions: tuple[str, ...]  # peeled, in the user's order
    pathspecs: tuple[str, ...]


class _GitRefStore:
    """The refs of one repo, read lazily for Ruling 64b's ambiguity check."""

    def __init__(self, git_dir: Path, common: Path, work_tree: Path) -> None:
        self.git_dir = git_dir
        self.common = common
        self.work_tree = work_tree
        self._listings: dict[Path, frozenset[str] | None] = {}
        self._packed: bytes | None = None

    @classmethod
    def find(cls, base: Path, *, allow_reftable: bool = False) -> _GitRefStore | None:
        """The repo holding base; None when none is found or it can't be read."""
        try:
            current = base.resolve()
            for folder in (current, *current.parents):
                dot = folder / ".git"
                if dot.is_dir():
                    git_dir = dot
                elif dot.is_file():
                    text = dot.read_text(encoding="utf-8", errors="replace").strip()
                    if not text.startswith("gitdir:"):
                        return None
                    git_dir = (folder / text[len("gitdir:"):].strip()).resolve()
                else:
                    continue
                common = git_dir
                if (git_dir / "commondir").is_file():
                    pointer = (git_dir / "commondir").read_text(encoding="utf-8").strip()
                    common = (git_dir / pointer).resolve()
                if not allow_reftable and (
                    (common / "reftable").exists() or (git_dir / "reftable").exists()
                ):
                    return None
                return cls(git_dir, common, folder)
        except OSError:
            return None
        return None

    def _entries(self, folder: Path) -> frozenset[str] | None:
        if folder not in self._listings:
            try:
                self._listings[folder] = frozenset(os.listdir(folder))
            except OSError:
                self._listings[folder] = None
        return self._listings[folder]

    def _regular_file(self, root: Path, relative: str) -> bool:
        """relative names a regular file under root, each part matched exactly."""
        current = root
        for part in relative.split("/"):
            if part in ("", ".", ".."):
                return False
            entries = self._entries(current)
            if entries is None or part not in entries:
                return False
            current = current / part
        return current.is_file()

    def _packed_has(self, names: Sequence[str]) -> bool:
        if self._packed is None:
            try:
                data = (self.common / "packed-refs").read_bytes()
            except FileNotFoundError:
                data = b""
            self._packed = data if data.endswith(b"\n") else data + b"\n"
        # Lines are "<id> <name>"; a space can't occur in a ref name, so
        # " <name>\n" matches only that exact name.
        return any(b" " + name.encode("utf-8", "surrogateescape") + b"\n" in self._packed
                   for name in names)

    def names_ref(self, word: str) -> bool:
        try:
            if _PSEUDO_REF_RE.match(word) and (self._regular_file(self.git_dir, word)
                                               or self._regular_file(self.common, word)):
                return True
            candidates = (f"refs/{word}", f"refs/tags/{word}", f"refs/heads/{word}",
                          f"refs/remotes/{word}", f"refs/remotes/{word}/HEAD")
            return (any(self._regular_file(self.common, c) for c in candidates)
                    or self._packed_has(candidates))
        except (OSError, UnicodeError):
            return True


def _git_rev_args(
    sub: str, rest: Sequence[str], exists: Callable[[str], bool],
    names_ref: Callable[[str], bool],
) -> _GitRevArgs | str:
    """Split diff/show/log arguments into options, revisions and pathspecs.

    Returns the parts (revisions already peeled and REV:path rewritten), or
    the reason for a card. Rules (Ruling 64):

    * Options keep their order; a value option from _GIT_VALUE_OPTIONS (or a
      short bundle ending in a value letter) gets its separate value attached
      (``--grep foo`` -> ``--grep=foo``, ``-pS x`` -> ``-pSx``), so no value
      reaches git as a word of its own. If git takes a value the parser
      didn't expect, it can only take the --end-of-options the rebuild puts
      after the options.
      ``--no-index``, ``--end-of-options`` and ``--stdin`` get a card.
    * With the user's "--": every word before it must be a revision under
      _revision_ok (or, for show, REV:path) and every word after it is a
      pathspec.
    * Without "--" (Ruling 64b): a word naming an existing path is a
      pathspec (it moves after the "--", as git itself reads a non-revision
      path) unless it is ambiguous: hex-like, containing ``~^:@{}`` or
      ``..``, or naming an existing ref (``names_ref``); then it gets a
      card. Any other word must be a revision, else it gets a card.
    * REV:path: show peels it to ``REV^{commit}:path`` (relative paths get a
      card: the name check can't see where they point); diff allows only
      ``A:p B:p``, rewritten to ``A^{commit} B^{commit} -- :(top)p`` (``./p``
      and ``../p`` stay relative, as git reads them). ``REV:`` (a root tree)
      and every other colon form get a card.
    """
    options: list[str] = []
    positionals: list[str] = []
    pathspecs: list[str] = []
    dashdash = False
    i = 0
    while i < len(rest):
        word = rest[i]
        if word == "--":
            dashdash = True
            pathspecs = list(rest[i + 1:])
            break
        if word.startswith("-") and word != "-":
            if word in ("--no-index", "--end-of-options", "--stdin"):
                return f"git {sub} {word} can't run without a card"
            if word == "--not" and positionals:
                # The rebuild moves options before the revisions, and --not
                # negates only what follows it (fix round 5, N4).
                return f"git {sub} --not after a revision can't be rebuilt safely"
            if (word in _GIT_VALUE_OPTIONS or _bundle_takes_value(word)) and i + 1 < len(rest):
                value = rest[i + 1]
                if value == "--":
                    return f"git {sub} has an option that takes \"--\" as its value"
                if word.startswith("--"):
                    options.append(f"{word}={value}")
                elif value:
                    options.append(word + value)
                else:
                    return f"git {sub} option {word} has an empty value"
                i += 2
                continue
            options.append(word)
            i += 1
            continue
        positionals.append(word)
        i += 1

    revisions: list[str] = []
    rev_paths: list[tuple[str, str]] = []  # (REV, path) for diff
    paths_first: list[str] = []
    for word in positionals:
        is_path = not dashdash and exists(word)
        rev, colon, path = word.partition(":")
        if is_path:
            if _AMBIGUOUS_PATH_RE.search(word) or names_ref(word):
                return (f"git word {word!r} is both a revision and an existing path; "
                        "put paths after --")
            paths_first.append(word)
            continue
        if _revision_ok(word):
            if paths_first:
                return f"git {sub} revision {word!r} after a path; put paths after --"
            revisions.append(_peel_revision(word))
            continue
        if colon and sub in ("diff", "show"):
            if not _single_revision_ok(rev) or not path:
                return f"git {sub} {word!r} is not a revision form that can run without a card"
            if paths_first:
                return f"git {sub} revision {word!r} after a path; put paths after --"
            if sub == "show":
                if path in (".", "..") or path.startswith(("./", "../", "/")):
                    return (f"git show {word!r} names a relative path the sensitive-file "
                            "check can't place")
                revisions.append(f"{rev}^{{commit}}:{path}")
            else:
                rev_paths.append((rev, path))
            continue
        return f"git {sub} {word!r} is not a revision form that can run without a card"

    if rev_paths:
        if dashdash or len(rev_paths) != 2 or revisions or paths_first:
            return "git diff of REV:path words other than one path in two commits"
        (left, path), (right, other) = rev_paths
        if path != other or path in (".", "..") or path.startswith("/"):
            return "git diff of REV:path words other than one path in two commits"
        # "A:p B:p" -> "A B -- p": a folder's files then print with full
        # paths, which the exclusions and the output filter match. REV:p is
        # root-relative unless p starts with ./ or ../.
        relative = path.startswith(("./", "../"))
        revisions = [_peel_revision(left), _peel_revision(right)]
        paths_first = [path if relative else f":(top){path}"]
    return _GitRevArgs(tuple(options), tuple(revisions), tuple(paths_first + pathspecs))


#: Ruling 76b: the git blame options a card-less blame may carry (none reads a file,
#: runs a program or names a revision).
_GIT_BLAME_FLAGS = frozenset({"-w", "-M", "-C", "-e", "-s", "-l", "-n", "-f", "-t", "-c", "-p",
                              "--porcelain", "--line-porcelain", "--show-email", "--show-name",
                              "--show-number", "--root", "--minimal"})
_GIT_BLAME_RANGE = re.compile(r"[0-9]{1,9}(?:,[+-]?[0-9]{1,9})?")
_GIT_BLAME_DATE = re.compile(r"--date=[a-z-]{1,20}")


def _git_blame_args(rest: Sequence[str]) -> tuple[list[str], str] | str:
    """Ruling 76b: ``(options, path)`` of a ``git blame`` that may run without a card (one
    working-tree path, allowlisted options), else the reason it needs one."""
    options: list[str] = []
    paths: list[str] = []
    after_dashes = False
    i = 0
    while i < len(rest):
        word = rest[i]
        if after_dashes or not word.startswith("-"):
            paths.append(word)
        elif word == "--":
            after_dashes = True
        elif word in _GIT_BLAME_FLAGS or _GIT_BLAME_DATE.fullmatch(word):
            options.append(word)
        elif word == "-L" and i + 1 < len(rest) and _GIT_BLAME_RANGE.fullmatch(rest[i + 1]):
            options += [word, rest[i + 1]]
            i += 1
        elif word.startswith("-L") and _GIT_BLAME_RANGE.fullmatch(word[2:]):
            options.append(word)
        else:
            return "runs git blame"
        i += 1
    if len(paths) != 1 or not paths[0] or _GLOB_CHARS & set(paths[0]) or ":(" in paths[0]:
        return "runs git blame"
    return options, paths[0]


_SED_PRINT_SCRIPT = re.compile(r"(?:[0-9]{1,9}|\$)(?:,(?:[0-9]{1,9}|\$))?p|/[^/\\\n]*/p")


def _text_filter_problem(name: str, args: Sequence[str]) -> str | None:
    """M6: why ``sort``/``uniq``/``sed`` isn't a plain read here (None: it only reads its
    file arguments, which check_reads judges, and writes stdout)."""
    if name == "sort":
        i = 0
        while i < len(args):
            arg = args[i]
            if arg == "--":
                break
            if arg.startswith("--"):
                option = arg.split("=", 1)[0]
                if _long_prefix(option, ("--output", "--temporary-directory", "--compress-program",
                                         "--files0-from", "--random-source")):
                    return "sort writes or reads a file named by an option"
                if "=" not in arg and _long_prefix(option, ("--key", "--field-separator",
                                                            "--buffer-size", "--parallel")):
                    i += 1
            elif arg.startswith("-") and len(arg) > 1:
                for j, ch in enumerate(arg[1:], start=1):
                    if ch in "oT":
                        return "sort writes or reads a file named by an option"
                    if ch in "ktS":
                        if j == len(arg) - 1:
                            i += 1
                        break
            i += 1
        return None
    if name == "uniq":
        positionals, i = 0, 0
        while i < len(args):
            arg = args[i]
            if arg in ("-f", "-s", "-w"):
                i += 1
            elif not arg.startswith("-") or arg == "-":
                positionals += 1
            i += 1
        return "uniq writes its output to a file" if positionals > 1 else None
    # sed: only `sed -n [-E|-r] [-e] <N[,M]p | $p | /re/p> [files]`.
    rest = list(args)
    if not rest or rest[0] != "-n":
        return "runs sed with a script that can change files"
    rest = rest[1:]
    while rest and rest[0] in ("-E", "-r"):
        rest = rest[1:]
    if rest and rest[0] == "-e":
        rest = rest[1:]
    if not rest or not _SED_PRINT_SCRIPT.fullmatch(rest[0]) or any(a.startswith("-") for a in rest[1:]):
        return "runs sed with a script that can change files"
    return None


def _git_prints_content(sub: str, rest: Sequence[str]) -> bool:
    """True when a read-only git subcommand can print file contents (Ruling 53)."""
    if sub in ("diff", "show"):
        return True
    if sub != "log":
        return False
    for arg in rest:
        if arg == "--":
            break
        if not arg.startswith("-") or arg == "-":
            continue
        if arg.split("=", 1)[0] in _GIT_LOG_NO_CONTENT or _GIT_LOG_COUNT_RE.fullmatch(arg):
            continue
        return True
    return False


def _names_key_material(word: str) -> bool:
    """Name-only check of a git argument (path, REV:path, --opt=path, pathspec)."""
    return any(_sensitive_text(part) or _PEM_NAME_RE.search(part)
               for part in (word, word.rpartition(":")[2], word.partition("=")[2]) if part)


def _long_prefix(name: str, options: Sequence[str]) -> bool:
    """True if ``name`` is a long option that getopt_long could expand to one of ``options``."""
    return name.startswith("--") and len(name) > 2 and any(o.startswith(name) for o in options)


def _parse_opts(
    args: Sequence[str], short_values: str, long_values: frozenset[str]
) -> tuple[list[str], list[tuple[str, str | None]], list[tuple[str, str]], list[str]]:
    """Parse getopt_long style arguments.

    Returns (short option letters, [(long name, value)], [(option, value)] for
    every option that took a value, positionals).
    """
    shorts: list[str] = []
    longs: list[tuple[str, str | None]] = []
    values: list[tuple[str, str]] = []
    positionals: list[str] = []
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
            long_value: str | None = value if eq else None
            if not eq and name in long_values and i + 1 < len(args):
                long_value = args[i + 1]
                i += 1
            longs.append((name, long_value))
            if long_value is not None:
                values.append((name, long_value))
        else:
            for j, ch in enumerate(arg[1:], start=1):
                shorts.append(ch)
                if ch in short_values:
                    rest = arg[j + 1:]
                    if rest:
                        values.append(("-" + ch, rest))
                    elif i + 1 < len(args):
                        values.append(("-" + ch, args[i + 1]))
                        i += 1
                    break
        i += 1
    return shorts, longs, values, positionals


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
    blocked: BlockedSet | None = None,
) -> CommandAssessment:
    """Classify one shell command line for the approval card.

    ``cwd`` is the session's current directory, ``allowed_roots`` the folders
    the shell may write to, and ``home`` the owner's home folder (for ``~``
    and the protected home paths).
    """
    resolve = _Resolver()
    home_resolved = resolve(Path(home)) or Path(home)
    roots = [r for r in (resolve(Path(root)) for root in allowed_roots) if r is not None]
    analysis = _Analysis(resolve(Path(cwd)), roots, home_resolved, resolve,
                         blocked if blocked is not None else default_blocked_set(home=Path(home)))
    analysis.run(command)
    return analysis.result()
