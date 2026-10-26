"""Realistic workload for the shell tool's pure-Python core.

Shared by ``test_shell_perf.py`` (equivalence snapshot and time budgets) and
by the benchmark run that produced the before/after table::

    poetry run python -m tests.unit.shell_perf_workload            # print numbers
    poetry run python -m tests.unit.shell_perf_workload --snapshot # rewrite snapshot

What it builds, all deterministic (fixed names, seeded random):

* A home folder with ``.ssh``, ``.aws``, ``.config``, dotfiles and a
  ``Library`` (Keychains, Preferences, Caches, Application Support).
* ``~/code/app``: a Python repo with ``.git`` (packed and loose objects, refs,
  logs, sample hooks), ``.venv`` (about 5k files, ``bin`` symlinks),
  ``node_modules`` (about 8k files, ``.bin`` symlinks, nested
  ``node_modules``), a ``src`` tree with ``__pycache__``, tests, docs, caches
  and nested ``.env.example`` templates. Like a real repo it holds a certifi
  CA bundle and a test certificate (``.pem`` files without private keys,
  which Ruling 50 reads) but nothing sensitive, so a recursive search over it
  walks every entry (the worst case for a clean repo).
* ``~/code/leaky``: a small repo with a deep ``.env`` (early exit), a CA
  certificate and a private key (``certs/server.key``).
* ``~/project`` and ``~/secretproj``: the layout of the classifier unit tests,
  so the adversarial cases from those tests classify the same way here.

The command corpus lives in ``tests/fixtures/shell/workload_commands.txt``.
The redaction workload is about 1 MB of mixed tool output (``git log -p``,
npm/pip logs, environment dumps with fake secrets, ANSI-coloured grep output,
curl traces, pytest output, key files) plus seeded fuzz strings built from
pattern fragments.
"""

from __future__ import annotations

import hashlib
import json
import os
import random
import shlex
import statistics
import sys
import tempfile
import time
from collections.abc import Callable, Iterator
from dataclasses import asdict, dataclass
from pathlib import Path

from agent_host.adapters.tools.shell import classifier as classifier_mod
from agent_host.adapters.tools.shell.classifier import CommandAssessment, classify
from agent_host.adapters.tools.shell.output import cap_output
from agent_host.adapters.tools.shell.redact import redact

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "shell"
CORPUS_PATH = FIXTURES / "workload_commands.txt"
SNAPSHOT_PATH = FIXTURES / "perf_equivalence.json"

NEWLINE_MARK = "\u23ce"  # ⏎ in the corpus stands for a newline inside a command
CR_MARK = "\u240d"  # ␍ stands for a carriage return
BASE_MARK = "<BASE>"

# ---------------------------------------------------------------------------
# Trees
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Workload:
    base: Path  # resolved temporary root
    home: Path
    app: Path  # the realistic clean repo
    leaky: Path
    project: Path
    outside: Path

    def cwd(self, key: str) -> Path:
        return {
            "app": self.app,
            "app_src": self.app / "src",
            "app_venv": self.app / ".venv",
            "app_web": self.app / "web",
            "home": self.home,
            "code": self.home / "code",
            "leaky": self.leaky,
            "project": self.project,
            "secretproj": self.home / "secretproj",
            "outside": self.outside,
        }[key]


def _touch(path: Path, text: str = "") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if text:
        path.write_text(text)
    else:
        os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644))


def _hex(rng: random.Random, n: int) -> str:
    return "".join(rng.choice("0123456789abcdef") for _ in range(n))


_VENV_PACKAGES = [
    ("pip", 260), ("setuptools", 240), ("wheel", 30), ("urllib3", 60), ("idna", 12),
    ("charset_normalizer", 30), ("requests", 30), ("pydantic", 160), ("pydantic_core", 20),
    ("fastapi", 90), ("starlette", 70), ("anyio", 60), ("sniffio", 8), ("httpx", 50),
    ("httpcore", 60), ("h11", 20), ("click", 30), ("rich", 160), ("pygments", 330),
    ("markdown_it", 70), ("mdurl", 10), ("typing_extensions", 2), ("_pytest", 120),
    ("pytest", 6), ("pluggy", 16), ("iniconfig", 6), ("packaging", 24), ("coverage", 80),
    ("mypy", 360), ("jinja2", 40), ("markupsafe", 10), ("yaml", 34), ("sqlalchemy", 420),
    ("alembic", 140), ("numpy", 560), ("dateutil", 40), ("six", 2), ("attrs", 30),
    ("websockets", 70), ("google", 260), ("grpc", 60), ("cryptography", 180),
]
_NODE_PACKAGES = [
    ("react", 40), ("react-dom", 90), ("scheduler", 20), ("typescript", 140),
    ("@babel/core", 160), ("@babel/parser", 20), ("@babel/types", 260),
    ("@babel/traverse", 90), ("@babel/generator", 70), ("eslint", 520), ("@eslint/js", 20),
    ("vite", 120), ("esbuild", 12), ("rollup", 60), ("postcss", 50), ("tailwindcss", 420),
    ("lodash", 640), ("chalk", 12), ("debug", 10), ("ms", 4), ("semver", 60), ("glob", 40),
    ("minimatch", 30), ("brace-expansion", 6), ("balanced-match", 6), ("picomatch", 14),
    ("fast-glob", 50), ("micromatch", 6), ("braces", 12), ("fill-range", 4),
    ("to-regex-range", 4), ("is-number", 4), ("@types/node", 220), ("@types/react", 20),
    ("prettier", 120), ("nanoid", 30), ("source-map", 30), ("source-map-js", 30),
    ("picocolors", 8), ("caniuse-lite", 1100), ("browserslist", 14),
    ("electron-to-chromium", 10), ("@jridgewell/trace-mapping", 30), ("json5", 20),
    ("yaml", 260), ("ajv", 280), ("acorn", 30), ("espree", 12), ("esquery", 10),
    ("@typescript-eslint/parser", 40), ("@typescript-eslint/typescript-estree", 180),
    ("@vitejs/plugin-react", 10), ("vitest", 220), ("jsdom", 600), ("undici-types", 80),
    ("zod", 120), ("date-fns", 920), ("axios", 90), ("clsx", 8), ("csstype", 6),
]
_NODE_BINS = ["tsc", "tsserver", "eslint", "vite", "esbuild", "rollup", "prettier", "vitest",
              "browserslist", "json5", "semver", "nanoid", "acorn", "tailwindcss", "glob"]
_SRC_PACKAGES = ["api", "models", "services", "db", "utils", "cli", "auth_flow", "jobs",
                 "storage", "search", "notifications", "billing", "reports", "workers",
                 "schemas", "adapters", "core", "web", "admin", "metrics"]


def _build_git(git: Path, rng: random.Random) -> None:
    _touch(git / "HEAD", "ref: refs/heads/main\n")
    _touch(git / "config", "[core]\n\trepositoryformatversion = 0\n\tbare = false\n")
    _touch(git / "description", "Unnamed repository\n")
    _touch(git / "index")
    _touch(git / "COMMIT_EDITMSG", "fix: things\n")
    _touch(git / "ORIG_HEAD", _hex(rng, 40) + "\n")
    _touch(git / "FETCH_HEAD", _hex(rng, 40) + "\tbranch 'main' of github.com:me/app\n")
    _touch(git / "packed-refs", "".join(f"{_hex(rng, 40)} refs/tags/v1.{i}\n"
                                        for i in range(40)))
    for ref in ("heads/main", "heads/feature/search", "heads/fix/login-timeout",
                "remotes/origin/HEAD", "remotes/origin/main", "tags/v2.0"):
        _touch(git / "refs" / ref, _hex(rng, 40) + "\n")
        _touch(git / "logs" / "refs" / ref, f"0000 {_hex(rng, 40)} Me <me@x> 0 +0000\n")
    _touch(git / "logs" / "HEAD")
    for hook in ("applypatch-msg", "commit-msg", "fsmonitor-watchman", "post-update",
                 "pre-applypatch", "pre-commit", "pre-merge-commit", "pre-push",
                 "pre-rebase", "pre-receive", "prepare-commit-msg", "push-to-checkout",
                 "update"):
        _touch(git / "hooks" / f"{hook}.sample")
    _touch(git / "info" / "exclude", "# git ls-files --others --exclude-from=.git/info/exclude\n")
    pack = _hex(rng, 40)
    for ext in ("pack", "idx", "rev"):
        _touch(git / "objects" / "pack" / f"pack-{pack}.{ext}")
    _touch(git / "objects" / "info" / "packs", f"P pack-{pack}.pack\n")
    for _ in range(700):
        _touch(git / "objects" / _hex(rng, 2) / _hex(rng, 38))


_CERT = (
    "-----BEGIN CERTIFICATE-----\n"
    + "MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw\n" * 24
    + "-----END CERTIFICATE-----\n"
)


def _ca_bundle(count: int) -> str:
    """certifi's cacert.pem shape: comment headers and CA certificates only."""
    return "".join(f"\n# Issuer: CN=Root CA {i} O=Example Trust\n# Subject: CN=Root CA {i}\n"
                   f"# Label: \"Example Root {i}\"\n{_CERT}" for i in range(count))


def _build_venv(venv: Path, rng: random.Random) -> None:
    _touch(venv / "pyvenv.cfg", "home = /opt/homebrew/opt/python@3.13/bin\n")
    _touch(venv / ".gitignore", "*\n")
    for name in ("activate", "activate.csh", "activate.fish", "Activate.ps1", "pip",
                 "pip3", "pip3.13", "pytest", "py.test", "ruff", "mypy", "dmypy", "alembic",
                 "fastapi", "httpx", "pygmentize", "normalizer", "coverage", "wheel"):
        _touch(venv / "bin" / name)
    os.symlink("/opt/homebrew/opt/python@3.13/bin/python3.13", venv / "bin" / "python3.13")
    os.symlink("python3.13", venv / "bin" / "python3")
    os.symlink("python3.13", venv / "bin" / "python")
    site = venv / "lib" / "python3.13" / "site-packages"
    _touch(site / "certifi" / "cacert.pem", _ca_bundle(140))  # ~250 KB, like certifi's
    _touch(site / "certifi" / "core.py", "def where(): ...\n")
    _touch(site / "certifi" / "__init__.py")
    _touch(site / "_virtualenv.py")
    _touch(site / "_virtualenv.pth")
    for package, modules in _VENV_PACKAGES:
        root = site / package
        subdirs = ["", "_internal", "utils", "compat", "vendor", "tests"]
        for i in range(modules // 2):
            sub = subdirs[i % len(subdirs)] if modules > 20 else ""
            folder = root / sub if sub else root
            mod = f"{package.strip('_')}_{i}" if i else "__init__"
            _touch(folder / f"{mod}.py")
            _touch(folder / "__pycache__" / f"{mod}.cpython-313.pyc")
        info = site / f"{package}-{rng.randint(0, 9)}.{rng.randint(0, 30)}.0.dist-info"
        for meta in ("METADATA", "RECORD", "WHEEL", "INSTALLER", "top_level.txt"):
            _touch(info / meta)
        _touch(info / "licenses" / "LICENSE")


def _build_node_modules(nm: Path, rng: random.Random) -> None:
    _touch(nm / ".package-lock.json", "{}\n")
    _touch(nm / ".modules.yaml")
    for package, files in _NODE_PACKAGES:
        root = nm / package
        _touch(root / "package.json", '{"name": "%s"}\n' % package)
        _touch(root / "README.md")
        _touch(root / "LICENSE")
        layout = ["lib", "dist", "dist/esm", "dist/cjs", "types", "src", "bin"]
        for i in range(files - 3):
            folder = layout[i % len(layout)] if files > 12 else ""
            ext = (".js", ".d.ts", ".mjs", ".cjs", ".js.map", ".json")[i % 6]
            _touch((root / folder if folder else root) / f"f{i}{ext}")
        if files > 200:  # nested dependency with its own node_modules
            nested = root / "node_modules" / "semver"
            _touch(nested / "package.json", '{"name": "semver"}\n')
            for i in range(12):
                _touch(nested / "functions" / f"f{i}.js")
    _touch(nm / "jsdom" / "test" / "fixtures" / "cert.pem", _CERT)  # test CA, no key
    (nm / ".bin").mkdir()
    for name in _NODE_BINS:
        target = {"tsc": "typescript", "tsserver": "typescript"}.get(name, name)
        os.symlink(f"../{target}/bin/{name}", nm / ".bin" / name)


def _build_app(app: Path, rng: random.Random) -> None:
    for name, text in (
        ("README.md", "# app\n"), ("pyproject.toml", "[tool.poetry]\nname='app'\n"),
        ("poetry.lock", ""), ("Makefile", "test:\n\tpytest\n"), ("LICENSE", ""),
        (".gitignore", ".venv/\nnode_modules/\n.env\n"), (".python-version", "3.13\n"),
        (".env.example", "API_KEY=\nDATABASE_URL=\n"), ("CHANGELOG.md", ""),
        ("package.json", '{"name": "app-web"}\n'), ("package-lock.json", "{}\n"),
        ("tsconfig.json", "{}\n"), ("vite.config.ts", ""), (".editorconfig", ""),
        (".pre-commit-config.yaml", ""), ("docker-compose.yml", ""), ("Dockerfile", ""),
    ):
        _touch(app / name, text)
    _build_git(app / ".git", rng)
    _build_venv(app / ".venv", rng)
    _build_node_modules(app / "node_modules", rng)
    src = app / "src" / "app"
    _touch(src / "__init__.py")
    _touch(src / "main.py", "def main():\n    pass\n")
    _touch(src / "config" / ".env.example", "SECRET_KEY=\n")
    _touch(src / "config" / "settings.toml")
    for package in _SRC_PACKAGES:
        for i in range(12):
            mod = "__init__" if i == 0 else f"{package}_{i}"
            _touch(src / package / f"{mod}.py", f"# {package} {i}\n")
            _touch(src / package / "__pycache__" / f"{mod}.cpython-313.pyc")
    for kind in ("unit", "integration", "e2e"):
        for i in range(40):
            _touch(app / "tests" / kind / f"test_{kind}_{i}.py")
        _touch(app / "tests" / kind / "conftest.py")
    for i in range(30):
        _touch(app / "tests" / "fixtures" / f"case_{i}.json", "{}\n")
    for i in range(25):
        _touch(app / "docs" / f"page_{i}.md")
    for i in range(8):
        _touch(app / "scripts" / f"task_{i}.sh")
    _touch(app / ".github" / "workflows" / "ci.yml")
    _touch(app / ".github" / "dependabot.yml")
    for i in range(60):
        _touch(app / "web" / "src" / "components" / f"Widget{i}.tsx")
    _touch(app / "web" / "src" / "main.tsx")
    _touch(app / "web" / "public" / "favicon.svg")
    _touch(app / "web" / ".env.example", "VITE_API=\n")
    for cache, n in ((".pytest_cache", 12), (".mypy_cache", 260), (".ruff_cache", 40)):
        for i in range(n):
            _touch(app / cache / f"v{i % 4}" / f"entry_{i}.json")


def _build_home(home: Path) -> None:
    _touch(home / ".ssh" / "id_rsa", "-----BEGIN OPENSSH PRIVATE KEY-----\n")
    _touch(home / ".ssh" / "id_ed25519", "-----BEGIN OPENSSH PRIVATE KEY-----\n")
    _touch(home / ".ssh" / "id_ed25519.pub", "ssh-ed25519 AAAA me@mac\n")
    _touch(home / ".ssh" / "known_hosts")
    _touch(home / ".ssh" / "config", "Host github.com\n")
    _touch(home / ".ssh" / "notes", "k")
    _touch(home / ".aws" / "credentials", "[default]\n")
    _touch(home / ".aws" / "config", "[default]\nregion = eu-west-1\n")
    _touch(home / ".config" / "gh" / "hosts.yml")
    _touch(home / ".config" / "git" / "ignore")
    for dotfile in (".zshrc", ".zprofile", ".gitconfig", ".npmrc", ".netrc", ".bash_history",
                    ".zsh_history", ".DS_Store", ".gitignore_global"):
        _touch(home / dotfile)
    lib = home / "Library"
    _touch(lib / "Keychains" / "login.keychain-db", "k")
    for i in range(40):
        _touch(lib / "Preferences" / f"com.apple.pref{i}.plist")
    for i in range(30):
        _touch(lib / "Caches" / f"com.vendor.app{i}" / "Cache.db")
    _touch(lib / "Application Support" / "Code" / "User" / "settings.json", "{}\n")
    _touch(lib / "Cookies" / "Cookies.binarycookies")
    for folder in ("Documents", "Downloads", "Desktop"):
        for i in range(15):
            _touch(home / folder / f"file_{i}.pdf")
    _touch(home / "Documents" / "notes.md", "# notes\n")


def _build_test_layout(home: Path, outside: Path) -> Path:
    """The ``env``/``review_env`` layout of ``test_shell_classifier.py``."""
    project = home / "project"
    (project / "src").mkdir(parents=True)
    _touch(project / "README.md", "hello\n")
    _touch(project / "a.txt", "a\n")
    _touch(project / "list.txt", "a.txt\n")
    _touch(project / "sub" / "deep" / ".env", "K=1\n")
    _touch(project / "src" / "main.py")
    os.symlink(home / ".ssh" / "id_rsa", project / "keylink")
    os.symlink(outside, project / "outlink")
    _touch(home / "secretproj" / ".env", "API_KEY=abc\n")
    _touch(home / "secretproj" / "app.py")
    return project


def _build_leaky(leaky: Path) -> None:
    for i in range(30):
        _touch(leaky / "src" / f"mod_{i}.py")
    _touch(leaky / "config" / ".env.example", "TOKEN=\n")
    _touch(leaky / "deploy" / "prod" / "us-east" / ".env", "TOKEN=x\n")
    _touch(leaky / "certs" / "ca.pem", _CERT)
    _touch(leaky / "certs" / "server.key", "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBg\n"
           "-----END PRIVATE KEY-----\n")
    _touch(leaky / "README.md")


def build_workload(base: Path) -> Workload:
    base = base.resolve()
    rng = random.Random(20261022)
    home = base / "home"
    outside = base / "outside"
    outside.mkdir(parents=True)
    # The frozen cp case was recorded with /tmp/x as an existing directory.
    # Own that directory inside the fixture instead of depending on a global
    # path's type/existence (and never create or alter the real /tmp/x).
    (outside / "snapshot-tmp-x").mkdir()
    _build_home(home)
    project = _build_test_layout(home, outside)
    app = home / "code" / "app"
    _build_app(app, rng)
    leaky = home / "code" / "leaky"
    _build_leaky(leaky)
    for i in range(20):  # review_env's d0..d19 for the many-cd cases
        (base / f"d{i}").mkdir()
    return Workload(base=base, home=home, app=app, leaky=leaky, project=project,
                    outside=outside)


def count_entries(root: Path) -> int:
    return sum(len(d) + len(f) for _, d, f in os.walk(root))


# ---------------------------------------------------------------------------
# Command corpus
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class CorpusEntry:
    section: str
    cwd: str
    command: str


def load_corpus(path: Path = CORPUS_PATH) -> list[CorpusEntry]:
    """Parse the corpus: ``#@ section=<name> cwd=<key>`` sets context, ``#`` is a comment.

    ``⏎`` in a command stands for a newline, ``␍`` for a carriage return and
    ``<BASE>`` for the workload's temporary root.
    """
    entries: list[CorpusEntry] = []
    section, cwd = "typical", "app"
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#@"):
            for item in line[2:].split():
                key, _, value = item.partition("=")
                if key == "section":
                    section = value
                elif key == "cwd":
                    cwd = value
            continue
        if not line.strip() or line.startswith("#"):
            continue
        command = line.replace(NEWLINE_MARK, "\n").replace(CR_MARK, "\r")
        entries.append(CorpusEntry(section=section, cwd=cwd, command=command))
    return entries


def run_entry(workload: Workload, entry: CorpusEntry) -> CommandAssessment:
    command = entry.command.replace(BASE_MARK, str(workload.base))
    if command == "cp .env /tmp/x":
        command = "cp .env " + shlex.quote(str(workload.outside / "snapshot-tmp-x"))
    return classify(
        command,
        cwd=workload.cwd(entry.cwd),
        allowed_roots=[workload.home],
        home=workload.home,
    )


def normalize(result: CommandAssessment, base: Path) -> dict[str, object]:
    """Every field of the assessment, with the temporary root made portable."""
    text = json.dumps(asdict(result), sort_keys=True)
    # Preserve the original reference spelling without changing the snapshot.
    text = text.replace(str(base / "outside" / "snapshot-tmp-x"), "/private/tmp/x")
    return json.loads(text.replace(str(base), BASE_MARK))  # type: ignore[no-any-return]


# ---------------------------------------------------------------------------
# Redaction workload
# ---------------------------------------------------------------------------

_FAKE = "FaKe0123456789abcdefXYZ"


def _git_log_p(rng: random.Random, n: int) -> Iterator[str]:
    for _ in range(n):
        yield (f"\x1b[33mcommit {_hex(rng, 40)}\x1b[m\nAuthor: Dev Person <dev@example.com>\n"
               f"Date:   Wed Oct {rng.randint(1, 28)} 10:{rng.randint(10, 59)}:00 2026 +0100\n\n"
               f"    feat(api): add endpoint {rng.randint(1, 999)}\n\n")
        for _ in range(rng.randint(1, 3)):
            name = f"src/app/{rng.choice(_SRC_PACKAGES)}/mod_{rng.randint(1, 40)}.py"
            yield (f"diff --git a/{name} b/{name}\nindex {_hex(rng, 7)}..{_hex(rng, 7)} 100644\n"
                   f"--- a/{name}\n+++ b/{name}\n@@ -{rng.randint(1, 300)},7 +"
                   f"{rng.randint(1, 300)},9 @@ class Handler:\n")
            for _ in range(rng.randint(6, 20)):
                kind = rng.random()
                if kind < 0.02:
                    yield f'+    API_KEY = "sk-proj-{_FAKE}{_hex(rng, 24)}"\n'
                elif kind < 0.04:
                    yield f"-    password = 'hunter{rng.randint(100, 999)}hunter'\n"
                elif kind < 0.05:
                    yield f'+    token = os.environ["GITHUB_TOKEN"]  # was ghp_{_hex(rng, 36)}\n'
                elif kind < 0.5:
                    yield f"     result = self.client.get(url, timeout={rng.randint(1, 60)})\n"
                elif kind < 0.75:
                    yield (f"+    logger.info(\"processed %s items in %.2fs\", count, "
                           f"elapsed)  # {rng.randint(0, 10**6)}\n")
                else:
                    yield f"-    return {{'status': 'ok', 'id': {rng.randint(0, 10**9)}}}\n"


def _npm_log(rng: random.Random, n: int) -> Iterator[str]:
    for i in range(n):
        pkg = rng.choice(_NODE_PACKAGES)[0]
        kind = rng.random()
        if kind < 0.3:
            yield (f"npm \x1b[33mWARN\x1b[39m \x1b[35mdeprecated\x1b[39m {pkg}@{rng.randint(1, 9)}."
                   f"{rng.randint(0, 20)}.0: This version is no longer supported\n")
        elif kind < 0.6:
            yield (f"npm http fetch GET 200 https://registry.npmjs.org/{pkg} "
                   f"{rng.randint(5, 900)}ms (cache revalidated)\n")
        elif kind < 0.62:
            yield f"//registry.npmjs.org/:_authToken=npm_{_hex(rng, 36)}\n"
        elif kind < 0.8:
            yield (f"npm timing reifyNode:node_modules/{pkg} Completed in "
                   f"{rng.randint(1, 4000)}ms\n")
        else:
            yield f"npm verb stack Error: ENOENT: no such file or directory, open '{pkg}' {i}\n"
    yield "\nadded 1342 packages, and audited 1343 packages in 18s\n\n"
    yield "\x1b[1m212\x1b[22m packages are looking for funding\n  run `npm fund` for details\n"


def _pip_log(rng: random.Random, n: int) -> Iterator[str]:
    for _ in range(n):
        pkg = rng.choice(_VENV_PACKAGES)[0]
        version = f"{rng.randint(0, 9)}.{rng.randint(0, 30)}.{rng.randint(0, 9)}"
        yield (f"Collecting {pkg}=={version}\n  Downloading {pkg}-{version}-py3-none-any.whl "
               f"({rng.randint(10, 999)} kB)\n     \x1b[38;2;114;156;31m━━━━━━━━━━━━━━━━━━━━━━━━━━"
               f"\x1b[0m \x1b[32m{rng.randint(10, 999)}.0/{rng.randint(10, 999)}.0 kB\x1b[0m "
               f"\x1b[31m12.1 MB/s\x1b[0m eta \x1b[36m0:00:00\x1b[0m\n")
    yield "Successfully installed " + " ".join(p for p, _ in _VENV_PACKAGES[:20]) + "\n"


def _env_dump(rng: random.Random) -> str:
    lines = [
        "PATH=/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME=/Users/dev", "SHELL=/bin/zsh", "TERM=xterm-256color", "LANG=en_GB.UTF-8",
        "PWD=/Users/dev/code/app", "OLDPWD=/Users/dev", "LOGNAME=dev", "USER=dev",
        "TMPDIR=/var/folders/xy/abc123/T/", "EDITOR=nvim", "PAGER=less", "SHLVL=2",
        f"AWS_ACCESS_KEY_ID=AKIA{''.join(rng.choice('ABCDEFGHIJKLMNOPQRSTUVWXYZ234567') for _ in range(16))}",
        "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        f"GITHUB_TOKEN=ghp_{_FAKE}{_hex(rng, 13)}",
        f"OPENAI_API_KEY=sk-{_FAKE}{_hex(rng, 30)}",
        f"ANTHROPIC_API_KEY=sk-ant-api03-{_FAKE}{_hex(rng, 40)}",
        f"STRIPE_SECRET_KEY=sk_live_{_FAKE}{_hex(rng, 10)}",
        f"GOOGLE_API_KEY=AIza{_FAKE}{_hex(rng, 12)}",
        f"SLACK_BOT_TOKEN=xoxb-{rng.randint(10**9, 10**10)}-{_FAKE}",
        f"SLACK_WEBHOOK_URL=https://hooks.slack.com/services/T0000/B0000/{_FAKE}",
        f"DATABASE_URL=postgres://app:{_hex(rng, 16)}@db.internal:5432/app",
        "REDIS_URL=redis://localhost:6379/0", "NODE_ENV=development",
        f"JWT=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.{_hex(rng, 43)}",
        "DB_PASSWORD=correct-horse-battery-staple", "SECRET_KEY_BASE=" + _hex(rng, 64),
        "COLORTERM=truecolor", "HOMEBREW_PREFIX=/opt/homebrew", "VIRTUAL_ENV=/Users/dev/.venv",
    ]
    rng.shuffle(lines)
    return "\n".join(lines) + "\n"


def _grep_colour(rng: random.Random, n: int) -> Iterator[str]:
    words = ["token", "get_token", "password_reset", "auth", "secret_name", "api_key_field",
             "handler", "config", "timeout", "retry"]
    for _ in range(n):
        name = f"src/app/{rng.choice(_SRC_PACKAGES)}/mod_{rng.randint(1, 40)}.py"
        word = rng.choice(words)
        tail = rng.choice([
            f" = settings.{word}", f"(request, {word}=None):", f" == expected_{word}",
            f'  # TODO: rotate {word}', f" = \"{_hex(rng, 12)}\"",
        ])
        yield (f"\x1b[35m{name}\x1b[m\x1b[36m:\x1b[m\x1b[32m{rng.randint(1, 900)}\x1b[m"
               f"\x1b[36m:\x1b[m    \x1b[01;31m\x1b[K{word}\x1b[m\x1b[K{tail}\n")


def _curl_trace(rng: random.Random) -> str:
    return (
        "*   Trying 93.184.216.34:443...\n* Connected to api.example.com port 443\n"
        "> GET /v1/items HTTP/2\n> Host: api.example.com\n> User-Agent: curl/8.7.1\n"
        f"> Authorization: Bearer {_FAKE}{_hex(rng, 20)}\n> Accept: */*\n>\n"
        "< HTTP/2 200\n< content-type: application/json\n"
        f"< set-cookie: session={_hex(rng, 32)}; Path=/; HttpOnly\n<\n"
        f'{{"items": [{{"id": {rng.randint(0, 999)}, "name": "widget"}}], '
        f'"next": "https://user:{_hex(rng, 12)}@api.example.com/v1/items?page=2"}}\n'
    )


def _pytest_out(rng: random.Random, n: int) -> Iterator[str]:
    for i in range(n):
        status = rng.choice(["\x1b[32mPASSED\x1b[0m"] * 8 + ["\x1b[31mFAILED\x1b[0m"])
        yield (f"tests/unit/test_mod_{i % 40}.py::test_case_{i} {status} "
               f"[{(i * 7) % 100:3d}%]\n")


def _key_files(rng: random.Random) -> str:
    body = "\n".join(_hex(rng, 64) for _ in range(6))
    return (
        "-----BEGIN CERTIFICATE-----\nMIIDdzCCAl+gAwIBAgIEAgAAuTANBgkqhkiG9w0BAQUFADBaMQswCQYDVQQ\n"
        "-----END CERTIFICATE-----\n"
        f"-----BEGIN RSA PRIVATE KEY-----\n{body}\n-----END RSA PRIVATE KEY-----\n"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFaKe dev@mac\n"
        "MII" + "A" * 64 + "\n"
    )


def redaction_samples() -> list[tuple[str, str]]:
    """Named realistic outputs, each a few KB to tens of KB."""
    rng = random.Random(7)
    samples: list[tuple[str, str]] = []
    for i in range(6):
        samples.append((f"git_log_p_{i}", "".join(_git_log_p(rng, 40))))
        samples.append((f"npm_install_{i}", "".join(_npm_log(rng, 220))))
        samples.append((f"pip_install_{i}", "".join(_pip_log(rng, 60))))
        samples.append((f"env_dump_{i}", _env_dump(rng)))
        samples.append((f"grep_colour_{i}", "".join(_grep_colour(rng, 250))))
        samples.append((f"curl_trace_{i}", _curl_trace(rng)))
        samples.append((f"pytest_{i}", "".join(_pytest_out(rng, 300))))
        samples.append((f"key_files_{i}", _key_files(rng)))
    return samples


def mixed_output(size: int = 1 << 20) -> str:
    """About ``size`` characters of interleaved realistic output (deterministic)."""
    rng = random.Random(11)
    samples = redaction_samples()
    parts: list[str] = []
    total = 0
    while total < size:
        _, text = rng.choice(samples)
        parts.append(text)
        total += len(text)
    return "".join(parts)[:size]


def fuzz_samples(count: int = 3000) -> list[str]:
    """Seeded strings built from pattern fragments, separators and noise.

    They exercise boundaries the realistic output rarely hits: overlapping
    patterns, masks next to newlines, ANSI codes inside values, Unicode
    case-folding look-alikes (ſ, ı, K) and truncated key blocks.
    """
    rng = random.Random(1234)
    fragments = [example for p in json.loads((FIXTURES / "secrets.json").read_text())
                 for example in p["examples"]]
    fragments += [
        "password", "PASSWORD", "pass", "auth", "_pwd", "token", "secret", "api_key",
        "Authorization: ", "Bearer ", "basic ", "Token ", "aws_secret_access_key=",
        "-----BEGIN ", "PRIVATE KEY-----", "-----END ", "OPENSSH ", "b3BlbnNzaC1rZXktdjE",
        "MII", "sk-", "sk-ant-", "sk_live_", "rk_test_", "AKIA", "ghp_", "github_pat_",
        "AIza", "ya29.", "xoxb-", "eyJ", "https://", "postgres://u:", "@", ":", "=", "=>",
        "\"", "'", "`", "[REDACTED:jwt]", "\n", "\r\n", " ", "\t", "\x1b[31m", "\x1b[m",
        "\x1b]0;t\x07", "ſecret", "paſſword", "auth\u0131", "tO\u212aen", "é", "日本",
    ]
    noise = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/=_-.,;&[]{}"
    out = []
    for _ in range(count):
        parts = []
        for _ in range(rng.randint(1, 12)):
            if rng.random() < 0.6:
                parts.append(rng.choice(fragments))
            else:
                parts.append("".join(rng.choice(noise) for _ in range(rng.randint(1, 50))))
        out.append("".join(parts))
    return out


def reference_redact(text: str) -> str:
    """The redaction pipeline with its own patterns and no accelerators, as an oracle.

    It compiles the patterns from ``secrets.json`` itself, without the finders and
    required-regexes of ``_ACCELERATORS``, so every pattern runs as a plain scan; the
    pipeline around them (control stripping, \\r views, Rulings 62h/62i) is the shared
    ``redact_with``, tested on its own in test_shell_redact.py.
    """
    import re

    from agent_host.adapters.tools.shell.redact import SecretPattern, redact_with

    patterns = [SecretPattern(name=entry["name"], regex=re.compile(entry["regex"]),
                              group=int(entry.get("group", 0)))
                for entry in json.loads((FIXTURES / "secrets.json").read_text())]
    return redact_with(text, patterns)


def sha(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", "surrogatepass")).hexdigest()


# ---------------------------------------------------------------------------
# Snapshot
# ---------------------------------------------------------------------------


def snapshot(workload: Workload) -> dict[str, object]:
    classifications = []
    for entry in load_corpus():
        classifications.append({
            "section": entry.section, "cwd": entry.cwd, "command": entry.command,
            "result": normalize(run_entry(workload, entry), workload.base),
        })
    redactions = [{"name": name, "sha256": sha(redact(text)), "length": len(redact(text))}
                  for name, text in redaction_samples()]
    big = mixed_output()
    redactions.append({"name": "mixed_1mb", "sha256": sha(redact(big)),
                       "length": len(redact(big))})
    fuzz = [redact(t) for t in fuzz_samples()]
    return {
        "classify": classifications,
        "redact": redactions,
        "redact_fuzz_sha256": sha("\x00".join(fuzz)),
        "redact_examples": {t: redact(t) for t in fuzz_samples(150)},
    }


# ---------------------------------------------------------------------------
# Measurement
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Stats:
    p50: float
    p95: float
    max: float
    n: int

    def ms(self) -> str:
        return f"p50 {self.p50:.3f} ms, p95 {self.p95:.3f} ms, max {self.max:.3f} ms (n={self.n})"


def stats(samples_s: list[float]) -> Stats:
    ms = sorted(s * 1000 for s in samples_s)
    p95 = ms[min(len(ms) - 1, int(round(0.95 * (len(ms) - 1))))]
    return Stats(p50=statistics.median(ms), p95=p95, max=ms[-1], n=len(ms))


def timed(fn: Callable[[], object], iterations: int,
          clock: Callable[[], float] = time.perf_counter) -> list[float]:
    """Seconds per call by ``clock`` (wall clock by default; the budget tests pass
    ``time.thread_time`` so other load on the machine doesn't count)."""
    out = []
    for _ in range(iterations):
        start = clock()
        fn()
        out.append(clock() - start)
    return out


def walking_entries(workload: Workload) -> set[int]:
    """Indexes of corpus entries whose classification walks a folder tree."""
    walked: set[int] = set()
    original = classifier_mod._Analysis.check_recursive_reads
    current = [0]

    def spy(self: classifier_mod._Analysis, dirs: list[str]) -> None:
        walked.add(current[0])
        original(self, dirs)

    classifier_mod._Analysis.check_recursive_reads = spy  # type: ignore[method-assign]
    try:
        for i, entry in enumerate(load_corpus()):
            current[0] = i
            run_entry(workload, entry)
    finally:
        classifier_mod._Analysis.check_recursive_reads = original  # type: ignore[method-assign]
    return walked


WALK_CASES = {
    "rg_app_full": ("app", "rg TODO"),
    "grep_r_app_full": ("app", "grep -rn 'def main' ."),
    "rg_app_src": ("app", "rg -n handler src"),
    "rg_app_node_modules": ("app", "rg -l useState node_modules"),
    "rg_code_leaky_hit": ("code", "rg --hidden password"),
    "grep_r_home_protected": ("home", "grep -r password ~"),
}


def measure(workload: Workload, *, scale: int = 1) -> dict[str, Stats]:
    corpus = load_corpus()
    walking = walking_entries(workload)
    typical = [e for i, e in enumerate(corpus) if i not in walking]
    results: dict[str, Stats] = {}
    per_call: list[float] = []
    for _ in range(20 * scale):
        for entry in typical:
            start = time.perf_counter()
            run_entry(workload, entry)
            per_call.append(time.perf_counter() - start)
    results["classify_typical"] = stats(per_call)
    corpus_pass: list[float] = timed(
        lambda: [run_entry(workload, e) for e in typical], 10 * scale)
    results["classify_corpus_pass"] = stats(corpus_pass)
    for name, (cwd, command) in WALK_CASES.items():
        entry = CorpusEntry("walk", cwd, command)
        cold = timed(lambda entry=entry: run_entry(workload, entry), 1)  # type: ignore[misc]
        warm = timed(lambda entry=entry: run_entry(workload, entry), 10 * scale)  # type: ignore[misc]
        results[f"walk_{name}_cold"] = stats(cold)
        results[f"walk_{name}_warm"] = stats(warm)
    big = mixed_output()
    results["redact_1mb"] = stats(timed(lambda: redact(big), 10 * scale))
    capped = big[:30_000]  # what a capped tool result holds
    results["redact_30kb"] = stats(timed(lambda: redact(capped), 100 * scale))
    huge = mixed_output(10 * (1 << 20))
    results["cap_output_10mb"] = stats(timed(lambda: cap_output(huge), 200 * scale))
    return results


def main(argv: list[str]) -> int:
    with tempfile.TemporaryDirectory(prefix="shell-perf-") as tmp:
        workload = build_workload(Path(tmp))
        if "--snapshot" in argv:
            SNAPSHOT_PATH.write_text(json.dumps(snapshot(workload), indent=1, sort_keys=True,
                                                ensure_ascii=False) + "\n")
            print(f"wrote {SNAPSHOT_PATH}")
            return 0
        if "--profile" in argv:
            import cProfile
            import pstats

            corpus = load_corpus()
            walking = walking_entries(workload)
            typical = [e for i, e in enumerate(corpus) if i not in walking]
            big = mixed_output()
            target = argv[argv.index("--profile") + 1]
            profiler = cProfile.Profile()
            profiler.enable()
            if target == "typical":
                for _ in range(5):
                    for entry in typical:
                        run_entry(workload, entry)
            elif target == "walk":
                for _ in range(5):
                    run_entry(workload, CorpusEntry("walk", "app", "rg TODO"))
            elif target == "redact":
                redact(big)
            profiler.disable()
            pstats.Stats(profiler).sort_stats("cumulative").print_stats(35)
            return 0
        print(f"app entries: {count_entries(workload.app)}; "
              f"corpus: {len(load_corpus())} commands")
        for name, value in measure(workload).items():
            print(f"{name:40s} {value.ms()}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
