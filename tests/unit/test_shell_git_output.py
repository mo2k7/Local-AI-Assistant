"""Ruling 59 output filter, and the Ruling 53 exclusions checked with git itself."""

from __future__ import annotations

import os
import random
import re
import shutil
import subprocess
import time
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell import classifier
from agent_host.adapters.tools.shell.git_output import _mentions_sensitive_name, filter_git_output

from .test_shell_perf import _budget, _sensitive_text_cases

GIT = shutil.which("git")
needs_git = pytest.mark.skipif(GIT is None, reason="git not installed")
perf = pytest.mark.skipif(os.environ.get("AI_AGENT_SKIP_PERF") == "1",
                          reason="AI_AGENT_SKIP_PERF=1")
OMITTED = re.compile(r"\[sensitive file omitted: \d+ lines\]")

# The reviewer's shapes (folder, prefix, substring, case, Unicode, quoting).
SHAPES = [
    "deep/nest/.SSH/known_hosts", "a/.Aws", "cfg/a=.gcp/k.json", "b:.gnupg", ".docker/config.json",
    "kube/.Kube/config", "My Folder/.config/gh/hosts.yml", ".env.production.local",
    "services/api/.Env", ".envrc", "home/Library/Keychains/login.keychain-db",
    "backup.keychain-db.bak", "U/x/library/cookies/Cookies.binarycookies", "deep/.netrc",
    ".git-credentials", "pkg/.NPMRC", "py/.pypirc", "gcloud/application_default_credentials.json",
    "gcloud/my credentials.json.old", "ssh dir/id_rsa.pub", "ssh/ID_ED25519", "ssh/id_ecdsa_sk",
    "tls/server.KEY", "tls/client.p12", "tls/cert.PFX", "tls/chain.pem", "ünï/.env", "日本/id_rsa",
    "tab\tname.key", "nl\nname.p12", "x/Credentials.JSON", "k=id_rsa_backup/data",
    "foo:.envx/bar", "app/.p12", "z/.ssh", "deep/a.KeyChain/inner/f", "LIBRARY/KEYCHAINS/x",
    "s p a c e/.env local", "ſsh-dir/.ſsh/config",
]
PUBLIC = {"README.md": "PUBLIC_README", "src/main.py": "PUBLIC_SRC",
          "Library/notes.txt": "PUBLIC_LIBNOTES", "tls/README": "PUBLIC_TLS",
          "my.envrc.txt": "PUBLIC_ENVRCLIKE", "webpack.config.js": "PUBLIC_WEBPACK"}


def _section(path: str, body: str = "+SECRET\n") -> str:
    return (f"diff --git a/{path} b/{path}\nindex 1..2 100644\n--- a/{path}\n+++ b/{path}\n"
            f"@@ -1 +1 @@\n{body}")


# ---------------------------------------------------------------------------
# Unit behaviour
# ---------------------------------------------------------------------------


def test_text_without_diffs_is_unchanged() -> None:
    text = "commit abc1234\nAuthor: me\n\n    message mentioning .env and id_rsa\n"
    assert filter_git_output(text) == (text, 0)


def test_sensitive_section_is_replaced_and_ordinary_kept() -> None:
    text = ("commit 0123456789abcdef0123456789abcdef01234567\n\n    msg\n\n"
            + _section(".env") + _section("src/app.py", "+PUBLIC\n"))
    out, count = filter_git_output(text)
    assert count == 1
    assert "SECRET" not in out and "+PUBLIC" in out
    assert OMITTED.search(out) and out.startswith("commit 0123456789")


def test_commit_header_ends_a_sensitive_section() -> None:
    text = (_section("deploy/id_rsa") + "commit 0123456789abcdef0123456789abcdef01234567\n"
            "Author: a\n" + _section("README.md", "+PUBLIC\n"))
    out, count = filter_git_output(text)
    assert count == 1 and "SECRET" not in out
    assert "commit 0123456789" in out and "+PUBLIC" in out


def test_content_lines_never_start_a_section() -> None:
    text = _section(".aws/credentials", "+SECRET\n+diff --git a/ok b/ok\n SECRET2\n-SECRET3\n")
    out, count = filter_git_output(text)
    assert count == 1 and "SECRET" not in out


@pytest.mark.parametrize("header", [
    'diff --git "a/.\\305\\277sh/config" "b/.\\305\\277sh/config"',  # .ſsh, quoted UTF-8
    'diff --git "a/tab\\tname.key" "b/tab\\tname.key"',
    "diff --git a/My Folder/.config/x b/My Folder/.config/x",
    "diff --git a/x.txt b/.npmrc",
    "diff --git .env .env",  # --no-prefix
    "diff --git SRC/x.key DST/x.key",  # --src/dst-prefix
    "diff --cc .env.production.local",
    "diff --combined tls/cert.PFX",
    "\x1b[1mdiff --git a/.ssh/id b/.ssh/id\x1b[m",
])
def test_headers_name_sensitive_files(header: str) -> None:
    out, count = filter_git_output(f"{header}\n+SECRET\n")
    assert count == 1 and "SECRET" not in out, header


@pytest.mark.parametrize("lines", [
    "rename from .env\nrename to config.txt\n",
    "copy from tls/server.key\ncopy to backup.txt\n",
    "--- a/x.p12\n+++ b/x.txt\n",
    "Binary files a/blob.pfx and b/blob.pfx differ\n",
])
def test_path_lines_inside_a_section_name_sensitive_files(lines: str) -> None:
    text = f"diff --git a/plain b/other\nsimilarity index 90%\n{lines}+SECRET\n"
    out, count = filter_git_output(text)
    assert count == 1 and "SECRET" not in out


@pytest.mark.parametrize("path", ["README.md", "webpack.config.js", ".dockerignore",
                                  "src/environment.ts", "Library/notes.txt", "docs/ssh-setup.md"])
def test_ordinary_files_are_untouched(path: str) -> None:
    text = _section(path, "+PUBLIC\n")
    assert filter_git_output(text) == (text, 0)


def test_fast_output_name_regex_matches_the_canonical_one() -> None:
    for text in _sensitive_text_cases(100_000) + SHAPES:
        want = bool(classifier._OUTPUT_NAME_RE.search(re.sub(r"\s+", "/", text)))
        assert _mentions_sensitive_name(text) is want, repr(text)


# ---------------------------------------------------------------------------
# Real git output (no exclusions: the filter alone)
# ---------------------------------------------------------------------------


@pytest.fixture(scope="module")
def shapes_repo(tmp_path_factory: pytest.TempPathFactory) -> tuple[Path, dict[str, str]]:
    repo = tmp_path_factory.mktemp("gitout").resolve() / "repo"
    repo.mkdir()
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(repo.parent),
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@b",
           "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@b"}

    def git(*args: str) -> None:
        subprocess.run([GIT or "git", *args], cwd=repo, env=env, check=True, capture_output=True)

    def write(version: str) -> None:
        for i, shape in enumerate(SHAPES):
            target = repo / shape
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("".join(f"SECRET{i:02d}-line{j}-{version}\n" for j in range(3)))
        for path, marker in PUBLIC.items():
            target = repo / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f"{marker} {version}\n")
        (repo / "bin" / ".ssh").mkdir(parents=True, exist_ok=True)
        (repo / "bin" / ".ssh" / "blob.bin").write_bytes(b"\x00SECRETBIN" + version.encode())

    git("init", "-q", "-b", "main")
    write("v1")
    git("add", "-A")
    git("commit", "-qm", "c1")
    write("v2")
    git("add", "-A")
    git("commit", "-qm", "c2")
    # A merge with conflicts in a sensitive and an ordinary file (combined diffs).
    git("checkout", "-qb", "side")
    (repo / ".env.production.local").write_text("SECRET07-side\n")
    (repo / "README.md").write_text("PUBLIC_README side\n")
    git("commit", "-qam", "side")
    git("checkout", "-q", "main")
    (repo / ".env.production.local").write_text("SECRET07-main\n")
    (repo / "README.md").write_text("PUBLIC_README main\n")
    git("commit", "-qam", "main")
    subprocess.run([GIT or "git", "merge", "-q", "side"], cwd=repo, env=env, capture_output=True)
    (repo / ".env.production.local").write_text("SECRET07-merged\n")
    (repo / "README.md").write_text("PUBLIC_README merged\n")
    git("add", "-A")
    git("commit", "-qm", "merge")
    write("v3")
    git("add", "-A")
    git("commit", "-qm", "c3")
    write("staged")
    git("add", "-A")
    write("work")
    return repo, env


@needs_git
@pytest.mark.parametrize("args", [
    ["log", "-p"], ["log", "-p", "--cc"], ["log", "-p", "-m"], ["log", "-p", "-c"],
    ["show"], ["show", "HEAD~1"], ["show", "--cc", "HEAD~1"], ["diff", "HEAD~4", "HEAD"],
    ["diff"], ["diff", "--cached"], ["diff", "--binary", "HEAD~1"],
    ["log", "-p", "--word-diff"], ["log", "-p", "--color-words"], ["log", "--stat", "-p"],
    ["log", "--patch-with-raw"], ["log", "-p", "--color=always"], ["log", "-p", "-M", "-C"],
    ["log", "-p", "--no-prefix"], ["log", "-p", "--src-prefix=S/", "--dst-prefix=D/"],
    ["log", "-p", "--format=%s"], ["log", "-p", "--oneline"],
    ["-c", "core.quotePath=false", "log", "-p"],
])
def test_real_git_output_keeps_no_sensitive_content(
    shapes_repo: tuple[Path, dict[str, str]], args: list[str],
) -> None:
    repo, env = shapes_repo
    raw = subprocess.run([GIT or "git", "--no-pager", *args], cwd=repo, env=env,
                         capture_output=True).stdout.decode("utf-8", "replace")
    assert "SECRET" in raw, args  # the unfiltered output does leak
    out, count = filter_git_output(raw)
    assert count > 0
    assert "SECRET" not in out, (args, [line for line in out.splitlines() if "SECRET" in line][:5])
    for marker in PUBLIC.values():
        if marker in raw:
            assert marker in out, (args, marker)


# ---------------------------------------------------------------------------
# The Ruling 53 exclusions, judged by git's own pathspec matcher
# ---------------------------------------------------------------------------

FRAGMENTS = [
    "ſ", "K", "İ", "ı", "", "a", "x", ".", ".ssh", ".SSH", "ssh", ".env",
    "env", ".Env", "library", "Library/", "keychains", "Keychains", "cookies", ".keychain",
    ".KEYCHAIN", "credentials", ".json", "credentials.json", "CREDENTIALS.JSON", "id_", "id_rsa",
    "ID_RSA", "id_ed25519", "id_dsa", "id_ecdsa", "rsa", ".key", ".KEY", ".p12", ".pfx", ".pem",
    "=", ":", " ", "é", "\n", ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".gcp", ".aws",
    ".gnupg", ".docker", ".kube", ".config", "-", "_", "bak", ".bak", "日本", "[x]", "*", "?",
    "\\", "\t", "/",
]


def _index_repo(tmp_path: Path, paths: list[str]) -> tuple[Path, dict[str, str]]:
    repo = tmp_path / "idx"
    repo.mkdir()
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(tmp_path), "GIT_CONFIG_NOSYSTEM": "1"}
    subprocess.run([GIT or "git", "init", "-q"], cwd=repo, env=env, check=True)
    blob = subprocess.run([GIT or "git", "hash-object", "-w", "--stdin"], cwd=repo, env=env,
                          input=b"x", capture_output=True, check=True).stdout.decode().strip()
    data = b"".join(f"100644 {blob}\t".encode() + p.encode() + b"\0" for p in paths)
    subprocess.run([GIT or "git", "update-index", "--add", "-z", "--index-info"], cwd=repo,
                   env=env, input=data, check=True, capture_output=True)
    return repo, env


def _listed(repo: Path, env: dict[str, str], *pathspecs: str) -> set[str]:
    out = subprocess.run([GIT or "git", "ls-files", "-z", "--", ".", *pathspecs], cwd=repo,
                         env=env, capture_output=True, check=True).stdout
    return {p.decode() for p in out.split(b"\0") if p}


@needs_git
def test_exclusions_hide_every_path_the_name_regex_matches(tmp_path: Path) -> None:
    rng = random.Random(53)
    paths: set[str] = set()
    while len(paths) < 25_000:
        path = "/".join("".join(rng.choice(FRAGMENTS) for _ in range(rng.randint(1, 4)))
                        for _ in range(rng.randint(1, 4)))
        parts = path.split("/")
        if not any(p in ("", ".", "..") or p.lower() == ".git" for p in parts):
            paths.add(path)
    repo, env = _index_repo(tmp_path, sorted(paths))
    visible = _listed(repo, env, *classifier._GIT_SENSITIVE_EXCLUDES)
    # git's icase folds ASCII only, so judge with the ASCII-folding form of the
    # regex; Unicode look-alikes are the output filter's job (tested above).
    ascii_names = re.compile(classifier._SENSITIVE_TEXT_RE.pattern, re.ASCII)
    pem = re.compile(r"(?ia)\.pem$")
    gaps = [p for p in visible if ascii_names.search(p) or pem.search(p)]
    assert not gaps, gaps[:10]
    assert len(visible) > 1_000  # the fuzz isn't all sensitive


# Ordinary names the exclusions must leave visible, and the few they also hide.
VISIBLE = ["webpack.config.js", "vite.config.ts", "src/web.config", "app.config", ".dockerignore",
           "docker/Dockerfile", "src/environment.ts", "app.environment.json", "x.swp", "page.asp",
           "tsconfig.json", ".vscode/settings.json", "config/app.yml", "kubernetes/deploy.yaml",
           "docs/aws-setup.md", ".editorconfig", "pem_utils.py", "keyring.py", "cookies.py",
           "Library/notes.txt", "README.md", ".github/workflows/ci.yml"]
OVER_EXCLUDED = ["i18n/en.keys.json", "monkey.keyboard.js", "valid_rss_feed.py"]


@needs_git
def test_exclusions_keep_ordinary_names_visible(tmp_path: Path) -> None:
    repo, env = _index_repo(tmp_path, VISIBLE + OVER_EXCLUDED)
    visible = _listed(repo, env, *classifier._GIT_SENSITIVE_EXCLUDES)
    assert visible == set(VISIBLE)


# ---------------------------------------------------------------------------
# Cost
# ---------------------------------------------------------------------------


def _one_mb(sensitive_every: int) -> str:
    sections = []
    for i in range(4000):
        path = ".env" if sensitive_every and i % sensitive_every == 0 else f"src/mod_{i}.py"
        sections.append(_section(path, "".join(f"+line {j} of {i}\n" for j in range(3))))
    text = "".join(sections)
    return (text * (1 + (1 << 20) // len(text)))[: 1 << 20]


def _median_ms(text: str) -> float:
    # The filter's own CPU time (it runs on this thread): a loaded machine's scheduler waits
    # don't count, so the budgets hold on any machine. Median of 5, as before.
    times = []
    for _ in range(5):
        start = time.thread_time()
        filter_git_output(text)
        times.append(time.thread_time() - start)
    return sorted(times)[2] * 1000


@perf
def test_filter_1mb_without_sensitive_files() -> None:
    # The usual case after the git exclusions: one check over the headers.
    assert _median_ms(_one_mb(0)) < _budget(50)  # measured ~15 ms


@perf
def test_filter_1mb_with_many_sensitive_files_is_linear() -> None:
    # Worst case: a sensitive file in every 7th section, each section read.
    whole = _one_mb(7)
    full = _median_ms(whole)
    assert full < _budget(130)  # measured ~42 ms
    # Linear: twice the input costs about twice the CPU (quadratic work would be about 4x).
    assert full / _median_ms(whole[: len(whole) // 2]) < 3.0


@perf
def test_filter_is_linear_on_a_pathological_header() -> None:
    # One 1 MB header with 500k separators: quadratic work would take minutes.
    header = "diff --git a/" + "x " * 500_000 + "b/y\n"
    full = _median_ms(header + "+data\n")
    assert full < _budget(150)  # measured ~52 ms
    # Linear: half the separators cost about half the CPU (quadratic would be about a quarter).
    half = "diff --git a/" + "x " * 250_000 + "b/y\n"
    assert full / _median_ms(half + "+data\n") < 3.0


@perf
@needs_git
def test_exclusions_cost_at_most_twice_the_plain_log(tmp_path: Path) -> None:
    repo = tmp_path / "bench"
    repo.mkdir()
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(tmp_path), "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@b", "GIT_COMMITTER_NAME": "a",
           "GIT_COMMITTER_EMAIL": "a@b"}
    subprocess.run([GIT or "git", "init", "-q"], cwd=repo, env=env, check=True)
    for commit in range(12):
        for f in range(4000):
            if commit == 0 or f % 12 == commit:
                target = repo / f"pkg{f % 100}" / f"mod{f}.py"
                target.parent.mkdir(exist_ok=True)
                target.write_text(f"value = {commit}\n")
        subprocess.run([GIT or "git", "add", "-A"], cwd=repo, env=env, check=True)
        subprocess.run([GIT or "git", "commit", "-qm", str(commit)], cwd=repo, env=env, check=True)

    def median(*extra: str) -> float:
        times = []
        for _ in range(5):
            start = time.perf_counter()
            subprocess.run([GIT or "git", "--no-pager", "log", "-p", *extra], cwd=repo, env=env,
                           capture_output=True, check=True)
            times.append(time.perf_counter() - start)
        return sorted(times)[2]

    plain = median()
    excluded = median("--", *classifier._GIT_SENSITIVE_EXCLUDES)
    # Measured ~1.9x on the reviewer's 10k-file repo; 2.5x allows machine noise.
    assert excluded < 2.5 * plain, (plain, excluded)


@needs_git
@pytest.mark.parametrize("command", [
    "git log -p", "git log -p -g", "git log -p -S SECRET38 --pickaxe-all", "git show HEAD~1",
    "git diff HEAD~4 HEAD", "git log -p --cc -m", "git log -p --word-diff", "git diff --cached",
])
def test_hardened_command_plus_filter_leaks_nothing(
    shapes_repo: tuple[Path, dict[str, str]], command: str,
) -> None:
    # git's ASCII-only icase lets .ſsh/config through the exclusions; the
    # filter (S4a) removes it at the sink.
    repo, env = shapes_repo
    result = classifier.classify(command, cwd=repo, allowed_roots=[repo.parent],
                                 home=repo.parent)
    assert result.read_only and result.hardened_command, (command, result)
    assert result.output_filter == "git_sensitive"
    run = subprocess.run(["/bin/sh", "-c", result.hardened_command], cwd=repo,
                         env={**env, **result.env_overrides}, capture_output=True)
    raw = run.stdout.decode("utf-8", "replace")
    out, _ = filter_git_output(raw)
    assert "SECRET" not in out, (command, [line for line in out.splitlines()
                                           if "SECRET" in line][:5])
    assert "fatal" not in run.stderr.decode("utf-8", "replace"), run.stderr


# ---------------------------------------------------------------------------
# Fix round 3 (review)
# ---------------------------------------------------------------------------

from agent_host.adapters.tools.shell.git_output import _filter_lines  # noqa: E402


@pytest.mark.parametrize("separator", ["\r", "\x1c", "\x1d", "\x1e", "\x85", " ",
                                       " ", "\x0b", "\x0c"])
@pytest.mark.parametrize("coloured", [False, True])
def test_only_newlines_end_lines(separator: str, coloured: bool) -> None:
    fake = "commit 0123456789abcdef0123456789abcdef01234567"
    text = (f"diff --git a/.env b/.env\n@@ -1 +1 @@\n+SECRET_A{separator}{fake}\n+SECRET_B\n"
            f"{separator}diff --git a/x b/x\n+SECRET_C\n")
    if coloured:
        text = "\x1b[1m" + text
    out, count = filter_git_output(text)
    assert "SECRET" not in out and count == 1, repr(out)


@pytest.mark.parametrize("coloured", [False, True])
def test_content_lines_after_the_first_hunk_are_not_path_lines(coloured: bool) -> None:
    text = ("diff --git a/db/schema.sql b/db/schema.sql\n--- a/db/schema.sql\n"
            "+++ b/db/schema.sql\n@@ -1,2 +1 @@\n--- reads DB url from .env\n"
            "+++ the .ssh/config note\n CREATE TABLE t();\n")
    if coloured:
        text = text.replace("diff --git", "\x1b[1mdiff --git", 1)
    assert filter_git_output(text) == (text, 0)


def test_binary_patch_ends_the_extended_header() -> None:
    text = ("diff --git a/img.png b/img.png\nindex 1..2 100644\nGIT binary patch\n"
            "literal 5\n--- a/.env\n\n")
    assert filter_git_output(text) == (text, 0)


def _fuzz_outputs(count: int) -> list[str]:
    rng = random.Random(59)
    headers = ["diff --git a/{p} b/{p}", "diff --cc {p}", "diff --combined {p}",
               "commit 0123456789abcdef0123456789abcdef01234567", "commit abc", "Author: a"]
    paths = ["src/a.py", ".env", "x/.ssh/k", "README.md", "a b/.config/x", '"a/.\\305\\277sh"',
             "tls/c.p12", "id_rsa", "LIBRARY/KEYCHAINS/x", "docs/env.md"]
    lines = ["index 1..2 100644", "--- a/{p}", "+++ b/{p}", "rename from {p}", "rename to {p}",
             "Binary files a/{p} and b/{p} differ", "@@ -1 +1 @@", "@@@ -1 -1 +1 @@@",
             "+content {p}", "-content", " context", "--- {p}", "GIT binary patch", "",
             "    message diff --git a/.env b/.env", "+line\rcommit 0123456", "\\ No newline"]
    out = []
    for _ in range(count):
        parts = []
        for _ in range(rng.randint(1, 40)):
            pool = headers if rng.random() < 0.2 else lines
            parts.append(rng.choice(pool).replace("{p}", rng.choice(paths)))
        out.append("\n".join(parts) + rng.choice(["", "\n"]))
    return out


@needs_git
def test_fast_path_equals_the_line_by_line_filter(
    shapes_repo: tuple[Path, dict[str, str]],
) -> None:
    repo, env = shapes_repo
    texts = _fuzz_outputs(3000)
    for args in (["log", "-p"], ["log", "-p", "--cc"], ["log", "--stat", "-p"],
                 ["log", "-p", "--word-diff"], ["diff", "--binary", "HEAD~1"]):
        texts.append(subprocess.run([GIT or "git", "--no-pager", *args], cwd=repo, env=env,
                                    capture_output=True).stdout.decode("utf-8", "replace"))
    for text in texts:
        assert filter_git_output(text) == _filter_lines(text), repr(text[:300])


def test_cheap_prefilter_is_a_superset_of_the_exact_check() -> None:
    from agent_host.adapters.tools.shell.git_output import _may_name_sensitive, _names_sensitive

    rng = random.Random(7)
    seps = [" ", "  ", "\t", "\n", "/", "//", " /", "\u3000", "\x85", "", "="]
    for text in _sensitive_text_cases(60_000):
        mixed = "".join(ch if ch != "/" else rng.choice(seps) for ch in text)
        for candidate in (text, mixed, f"diff --git a/{mixed} b/{mixed}"):
            if _names_sensitive(candidate):
                assert _may_name_sensitive(candidate), repr(candidate)
