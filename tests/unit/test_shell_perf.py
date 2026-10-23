"""Equivalence and performance budgets for the shell tool's pure-Python core.

``test_optimisations_preserve_every_classification_and_redaction`` compares
``classify()`` and ``redact()`` against a snapshot taken from the code before
any optimisation (``tests/fixtures/shell/perf_equivalence.json``): every field
of every assessment over the workload corpus, and the exact redacted bytes of
every sample. It never skips. Regenerate the snapshot only for an intentional
behaviour change: ``poetry run python -m tests.unit.shell_perf_workload --snapshot``.

The time budgets below are about 3x the post-optimisation numbers measured on
the development Mac (see
``docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/evidence/shell-perf.md``),
scaled up again while coverage tracing is active. A slowdown shows up as a
failure, while ordinary machine noise does not. Set ``AI_AGENT_SKIP_PERF=1``
to skip the budgets on slow or loaded machines.
"""

from __future__ import annotations

import json
import os
import random
import re
import sys
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell import classifier
from agent_host.adapters.tools.shell.redact import redact

from .shell_perf_workload import (
    SNAPSHOT_PATH,
    Workload,
    build_workload,
    fuzz_samples,
    load_corpus,
    mixed_output,
    normalize,
    redaction_samples,
    reference_redact,
    run_entry,
    sha,
)


@pytest.fixture(scope="module")
def workload(tmp_path_factory: pytest.TempPathFactory) -> Workload:
    return build_workload(tmp_path_factory.mktemp("shell-perf"))


@pytest.fixture(scope="module")
def snapshot() -> dict:
    return json.loads(SNAPSHOT_PATH.read_text(encoding="utf-8"))


# ---------------------------------------------------------------------------
# Equivalence (never skipped)
# ---------------------------------------------------------------------------


def test_optimisations_preserve_every_classification_and_redaction(
    workload: Workload, snapshot: dict
) -> None:
    corpus = load_corpus()
    expected = snapshot["classify"]
    assert [(e["section"], e["cwd"], e["command"]) for e in expected] == [
        (e.section, e.cwd, e.command) for e in corpus
    ], "corpus changed: regenerate the snapshot from the pre-optimisation code"
    mismatches = []
    for entry, want in zip(corpus, expected, strict=True):
        got = normalize(run_entry(workload, entry), workload.base)
        if got != want["result"]:
            mismatches.append((entry.cwd, entry.command, want["result"], got))
    assert not mismatches, mismatches[:5]

    samples = dict(redaction_samples())
    samples["mixed_1mb"] = mixed_output()
    for want in snapshot["redact"]:
        out = redact(samples[want["name"]])
        assert (len(out), sha(out)) == (want["length"], want["sha256"]), want["name"]
    fuzz = [redact(text) for text in fuzz_samples()]
    assert sha("\x00".join(fuzz)) == snapshot["redact_fuzz_sha256"]
    for text, want_out in snapshot["redact_examples"].items():
        assert redact(text) == want_out, text


def test_redact_matches_the_sequential_reference_on_fuzz() -> None:
    # Differential check against the original one-pattern-at-a-time algorithm.
    for text in fuzz_samples(1500):
        assert redact(text) == reference_redact(text), text


def _reference_sensitive_text(text: str) -> bool:
    return bool(classifier._SENSITIVE_TEXT_RE.search(
        classifier._ENV_TEMPLATE_RE.sub(r"\1", text)))


_PATH_WORDS = [
    "ssh", "aws", "gcp", "gnupg", "docker", "kube", "config", "env", "envrc", "example",
    "sample", "template", "dist", "local", "library", "Library", "keychains", "Keychains",
    "cookies", "keychain", "keychain-db", "netrc", "git-credentials", "npmrc", "pypirc",
    "credentials", "json", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "rsa", "pem", "key",
    "p12", "pfx", "home", "src", "node_modules", "id", "_", "-", "x", "",
]
# Every character Python's case-insensitive matching treats as equal to an
# ASCII letter, beyond its own two cases (checked exhaustively below).
_FOLD_EXTRAS = {"i": "İı", "k": "K", "s": "ſ"}


def _mangle_case(word: str, rng: random.Random) -> str:
    out = []
    for ch in word:
        options = [ch.lower(), ch.upper(), *_FOLD_EXTRAS.get(ch.lower(), "")]
        out.append(rng.choice(options) if rng.random() < 0.3 else ch)
    return "".join(out)


def _sensitive_text_cases(count: int) -> list[str]:
    rng = random.Random(4321)
    seps = ["/", ":", "=", ".", "\n", "", " ", "~", "/.", "=.", ":."]
    cases = []
    for _ in range(count):
        parts = [rng.choice(["", "/", "~/", "./", "="])]
        for _ in range(rng.randint(1, 7)):
            parts.append(rng.choice(seps))
            parts.append(_mangle_case(rng.choice(_PATH_WORDS), rng))
        if rng.random() < 0.2:
            parts.append(rng.choice(["\n", "/", "\n\n", "x"]))
        cases.append("".join(parts))
    return cases


def test_ascii_letter_case_folding_extras_are_complete() -> None:
    # _FOLD_EXTRAS (and the redaction finders) rely on this exact table.
    found: dict[str, str] = {}
    letters = re.compile(r"(?i)[a-z]")
    for cp in range(sys.maxunicode + 1):
        ch = chr(cp)
        if letters.fullmatch(ch) and not ch.isascii():
            for letter in "abcdefghijklmnopqrstuvwxyz":
                if re.fullmatch(f"(?i){letter}", ch):
                    found[letter] = found.get(letter, "") + ch
    assert found == _FOLD_EXTRAS


def test_fast_sensitive_text_matches_the_canonical_regex(workload: Workload) -> None:
    cases = _sensitive_text_cases(150_000)
    cases += [os.path.join(d, n) for d, ds, fs in os.walk(workload.base) for n in ds + fs]
    cases += [token for entry in load_corpus() for token in entry.command.split()]
    positives = 0
    for text in cases:
        want = _reference_sensitive_text(text)
        assert classifier._sensitive_text(text) is want, repr(text)
        positives += want
    assert 0.2 < positives / len(cases) < 0.8  # both outcomes well covered


def _walk_edge_tree(root: Path) -> Path:
    (root / "a" / "b" / "c").mkdir(parents=True)
    (root / "a" / "b" / "c" / "f.txt").write_text("x")
    (root / "a" / ".git" / "objects" / "ab").mkdir(parents=True)
    (root / "a" / ".git" / "objects" / "ab" / "obj").write_text("x")
    (root / "a" / ".git" / "refs").mkdir()
    (root / "files").mkdir()
    for i in range(30):
        (root / "files" / f"f{i}").write_text("x")
    os.symlink(root / "a", root / "link_to_dir")
    os.symlink(root / "files" / "f1", root / "link_to_file")
    os.symlink(root / "missing", root / "dangling")
    os.symlink("loop", root / "loop")
    os.symlink("..", root / "a" / "b" / "up")
    (root / "locked").mkdir()
    (root / "locked" / "hidden").write_text("x")
    (root / "locked").chmod(0)
    return root


def test_walk_matches_os_walk(tmp_path: Path) -> None:
    root = _walk_edge_tree(tmp_path / "tree")
    try:
        for prune in (False, True):
            ours, theirs = [], []
            for top, dirs, files, links in classifier._walk(str(root)):
                if prune and os.path.basename(top) == ".git":
                    dirs[:] = [d for d in dirs if d != "objects"]
                assert links == {n for n in dirs + files
                                 if os.path.islink(os.path.join(top, n))}, top
                ours.append((top, list(dirs), files))
            for top, dirs, files in os.walk(root, followlinks=False):
                if prune and os.path.basename(top) == ".git":
                    dirs[:] = [d for d in dirs if d != "objects"]
                theirs.append((top, list(dirs), files))
            assert ours == theirs
            assert len(ours) >= (6 if prune else 8)
    finally:
        (root / "locked").chmod(0o755)


def test_child_prefix_matches_os_path_join() -> None:
    for directory in ["/", "/a", "/a/", "a", "//a", "/a b/c"]:
        for name in ["x", ".env", "a b", "-"]:
            assert classifier._child_prefix(directory) + name == os.path.join(directory, name)


def test_resolve_memo_never_outlives_one_classify_call(tmp_path: Path) -> None:
    home = tmp_path.resolve() / "home"
    project = home / "project"
    project.mkdir(parents=True)
    (project / "notes.txt").write_text("x")
    (home / ".ssh").mkdir()
    (home / ".ssh" / "id_rsa").write_text("k")
    link = project / "current"
    link.symlink_to(project / "notes.txt")

    def run() -> bool:
        return classifier.classify("cat current", cwd=project, allowed_roots=[home],
                                   home=home).read_only

    assert run()
    link.unlink()
    link.symlink_to(home / ".ssh" / "id_rsa")  # retargeted between two commands
    assert not run()


def test_resolver_memoises_within_a_call(monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list[Path] = []
    real = classifier._safe_resolve

    def counting(path: Path) -> Path | None:
        calls.append(path)
        return real(path)

    monkeypatch.setattr(classifier, "_safe_resolve", counting)
    resolve = classifier._Resolver()
    assert resolve(Path("/tmp")) == resolve(Path("/tmp")) == real(Path("/tmp"))
    assert calls == [Path("/tmp")]


def test_corpus_covers_the_workload(workload: Workload) -> None:
    corpus = load_corpus()
    sections = {e.section for e in corpus}
    assert {"typical", "walk", "adversarial"} <= sections
    assert len(corpus) >= 400
    assert (workload.app / ".git" / "objects" / "pack").is_dir()
    assert len(list((workload.app / ".venv").rglob("*"))) >= 5000
    assert len(list((workload.app / "node_modules").rglob("*"))) >= 8000
    assert (workload.app / "src" / "app" / "config" / ".env.example").is_file()
    assert (workload.home / ".ssh" / "id_rsa").is_file()
    assert (workload.home / "Library" / "Keychains").is_dir()


def test_snapshot_file_is_current_format(snapshot: dict) -> None:
    assert set(snapshot) == {"classify", "redact", "redact_fuzz_sha256", "redact_examples"}
    assert Path(SNAPSHOT_PATH).name == "perf_equivalence.json"
