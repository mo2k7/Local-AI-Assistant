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

import importlib
import json
import os
import random
import re
import sys
import time
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell import classifier
from agent_host.adapters.tools.shell.output import cap_output
from agent_host.adapters.tools.shell.redact import PATTERNS, SecretPattern, redact

from .shell_perf_workload import (
    FIXTURES,
    SNAPSHOT_PATH,
    CorpusEntry,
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
    stats,
    timed,
    walking_entries,
)


redact_mod = importlib.import_module("agent_host.adapters.tools.shell.redact")
SECRETS = FIXTURES / "secrets.json"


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
    workload: Workload, snapshot: dict, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Ruling 81d: a frozen walk clock, so machine load can never trip the time cap and
    # change a result (test_a_tripped_walk_time_cap_fails_safe covers the cap itself).
    from agent_host.adapters.tools.shell import classifier

    monkeypatch.setattr(classifier, "_walk_clock", lambda: 0.0)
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


def test_a_tripped_walk_time_cap_fails_safe(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    # Ruling 81d: when the walk runs out of time the command gets the stricter class
    # (a card), never a card-less read.
    from agent_host.adapters.tools.shell import classifier

    root = tmp_path.resolve()
    for i in range(30):
        (root / f"d{i}").mkdir()
        (root / f"d{i}" / "f.txt").write_text("x")
    home = root.parent / "elsewhere-home"
    calm = classifier.classify("grep -rn needle .", cwd=root, allowed_roots=[root], home=home)
    assert calm.read_only and calm.confident
    ticks = iter(range(0, 10**9, 1000))
    monkeypatch.setattr(classifier, "_walk_clock", lambda: float(next(ticks)))
    tripped = classifier.classify("grep -rn needle .", cwd=root, allowed_roots=[root], home=home)
    assert not (tripped.read_only and tripped.confident), tripped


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


def _walk_edge_tree(root: Path, *, inspectable: bool = False) -> Path:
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
    if not inspectable:
        os.symlink("loop", root / "loop")
    os.symlink("..", root / "a" / "b" / "up")
    (root / "locked").mkdir()
    (root / "locked" / "hidden").write_text("x")
    if not inspectable:
        (root / "locked").chmod(0)
    return root


def test_walk_matches_os_walk(tmp_path: Path) -> None:
    # C1 deliberately rejects incomplete walks; equivalence applies only to
    # inspectable trees. The error cases below must fail closed, not be skipped.
    root = _walk_edge_tree(tmp_path / "tree", inspectable=True)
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


@pytest.mark.parametrize("failure", ["loop", "locked"])
def test_walk_rejects_uninspectable_entries(tmp_path: Path, failure: str) -> None:
    root = _walk_edge_tree(tmp_path / "tree")
    if failure == "locked":
        (root / "loop").unlink()
    else:
        (root / "locked").chmod(0o755)
    try:
        with pytest.raises(OSError):
            list(classifier._walk(str(root)))
        result = classifier.classify("grep -r needle .", cwd=root, allowed_roots=[root],
                                     home=tmp_path / "home")
        assert not result.read_only and not result.confident, result
        assert result.offers_always is False, result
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


# ---------------------------------------------------------------------------
# Redaction accelerators
# ---------------------------------------------------------------------------


def _finder_texts() -> list[str]:
    examples = [example for entry in json.loads(SECRETS.read_text())
                for example in entry["examples"]]
    framed = [f"{pre}{ex}{post}" for ex in examples
              for pre, post in (("", ""), ("x", "x"), (" ", "\n"), ("_", "="), ("é", "日"))]
    big = mixed_output()
    return (framed + _alternative_texts() + fuzz_samples(1500)
            + [big[i:i + 4096] for i in range(0, 65536, 4096)])


def _alternative_texts() -> list[str]:
    """One text per literal alternative of each accelerated pattern."""
    body = "Ab0" * 20
    texts = [f"x {p}{'A' * 16} y" for p in (
        "AKIA", "ASIA", "ABIA", "ACCA", "AGPA", "AIDA", "AIPA", "ANPA", "ANVA", "AROA", "APKA",
        "ASCA")]
    texts += [f"{p}_{body}" for p in ("ghp", "gho", "ghu", "ghs", "ghr")]
    texts += [f"github_pat_{body}", f"sk-ant-{body}", f"MII{body}", f"AIza{body}",
              f"ya29.{body}", f"eyJ{body}.eyJ{body}.{body}"]
    texts += [f"sk-{kind}{body}" for kind in ("", "proj-", "svcacct-", "admin-")]
    texts += [f"{a}_{b}_{body}" for a in ("sk", "rk") for b in ("live", "test")]
    texts += [f"xox{c}-{body}" for c in "baprs"]
    keys = ["api_key", "api-key", "apikey", "access_key", "accesskey", "private_key",
            "client_secret", "secret", "token", "passwd", "password", "credential",
            "credentials", "pass", "auth", "_pass", "-auth", ".pwd", "x_pwd_y", "my.auth.z"]
    for key in keys:
        for variant in (key, key.upper(), key.replace("s", "ſ").replace("i", "ı")
                        .replace("k", "K")):
            texts += [f"{variant}=hunter2hunter2", f'{variant}: "hunter2 x"', f"{variant} => 'abcdef'"]
    for header in ("bearer", "BEARER", "Bearer"):
        texts.append(f"Authorization: {header} {body}")
    for kind in ("basic", "token", "BASIC", "Token"):
        texts += [f"authorization: {kind} {body}", f"AUTHORIZATION:{kind} {body}"]
    texts += [f"aws_secret_access_key = {'w' * 40}", f"AWSSECRETACCESSKEY:{'w' * 40}",
              f"aİws_secret_access_Key={'w' * 40}"]
    return texts


def test_every_accelerator_is_active() -> None:
    # A stale pin silently falls back to plain sub (correct but slow): catch it here.
    accelerated = {p.name for p in PATTERNS if p.finder is not None or p.required is not None}
    assert accelerated == set(redact_mod._ACCELERATORS)


@pytest.mark.parametrize("pattern", [p for p in PATTERNS if p.finder is not None],
                         ids=lambda p: p.name)
def test_finders_match_wherever_their_pattern_can_start(pattern: SecretPattern) -> None:
    assert pattern.finder is not None
    starts = 0
    for text in _finder_texts():
        for i in range(len(text) + 1):
            if pattern.regex.match(text, i):
                starts += 1
                assert pattern.finder.match(text, i), (pattern.name, text, i)
    assert starts > 0, pattern.name


@pytest.mark.parametrize("pattern", [p for p in PATTERNS if p.required is not None],
                         ids=lambda p: p.name)
def test_required_regex_is_found_in_every_match(pattern: SecretPattern) -> None:
    assert pattern.required is not None
    matches = 0
    for text in _finder_texts():
        for match in pattern.regex.finditer(text):
            matches += 1
            assert pattern.required.search(match.group(0)), (pattern.name, match.group(0))
    assert matches > 0


def test_stale_pin_falls_back_to_plain_sub() -> None:
    assert redact_mod._accelerator("github_token", "\\bgh_[a-z]+") == {}
    assert redact_mod._accelerator("not_accelerated", "x") == {}


# ---------------------------------------------------------------------------
# Time budgets (skipped with AI_AGENT_SKIP_PERF=1)
# ---------------------------------------------------------------------------

# Milliseconds, about 3x the post-optimisation numbers measured on the
# development Mac (Apple M2 Pro, Python 3.13, under load from parallel jobs;
# see the evidence file), on robust statistics: p95 over ~4k calls, medians of
# several runs. The walk and redact budgets sit below the pre-optimisation
# times (280-400 ms and 225-340 ms), so a revert fails them. cap_output takes
# ~0.016 ms; its budget is 6x because 3x of that is within timer and GC noise,
# and it still flags any O(n) copy of the 10 MB input (milliseconds).
BUDGET_CLASSIFY_TYPICAL_P95 = 2.0  # measured 0.31-0.6
BUDGET_WALK_REPO_COLD = 250.0  # measured 68-85
BUDGET_WALK_REPO_WARM_MEDIAN = 200.0  # measured 58-70
# Rulings 62j/62l: redact also runs the 62i lenient views: view 0 on every line holding
# a control sequence, the others only where a token character meets an escape or a
# sequence other than SGR/EL sits. This colour-heavy workload (40k escapes, almost every
# line coloured grep output) took 72-73 ms before Ruling 62h.
BUDGET_REDACT_1MB_MEDIAN = 450.0  # CPU ms; measured 250-260 idle, 270 at load 12.7 — a loose ceiling, the linearity test is the regression guard
BUDGET_CAP_OUTPUT_10MB_MEDIAN = 0.1  # measured 0.015-0.016
# The budgets are CPU time of this thread (time.thread_time), not wall clock: the
# work is single-threaded, and a loaded machine (load average 40+ seen on the dev host)
# would otherwise fail them without any regression.
CPU_CLOCK = time.thread_time
COLD_TO_WARM_MAX = 3.0
LINEARITY_MAX_RATIO = 2.6
# Coverage tracing (the default `poetry run pytest`) slows these paths by
# 1.0-1.8x (measured), so traced runs get twice the budget.
TRACED_SLOWDOWN = 2.0

perf = pytest.mark.skipif(os.environ.get("AI_AGENT_SKIP_PERF") == "1",
                          reason="AI_AGENT_SKIP_PERF=1")


def _budget(ms: float) -> float:
    monitoring = getattr(sys, "monitoring", None)
    traced = sys.gettrace() is not None or (
        monitoring is not None and monitoring.get_tool(monitoring.COVERAGE_ID) is not None)
    return ms * (TRACED_SLOWDOWN if traced else 1.0)


def _report(name: str, value: float, budget: float) -> None:
    print(f"\n[shell-perf] {name}: {value:.3f} ms (budget {budget:.3f} ms)")


@perf
def test_budget_classify_typical_command_p95(workload: Workload) -> None:
    walking = walking_entries(workload)
    typical = [e for i, e in enumerate(load_corpus()) if i not in walking]
    samples: list[float] = []
    for _ in range(5):
        for entry in typical:
            start = CPU_CLOCK()
            run_entry(workload, entry)
            samples.append(CPU_CLOCK() - start)
    p95 = stats(samples).p95
    budget = _budget(BUDGET_CLASSIFY_TYPICAL_P95)
    _report("classify typical p95", p95, budget)
    assert p95 < budget


@perf
def test_budget_recursive_walk_over_realistic_repo(workload: Workload) -> None:
    entry = CorpusEntry("walk", "app", "rg TODO")
    cold = stats(timed(lambda: run_entry(workload, entry), 1, CPU_CLOCK)).max
    # The fastest warm walk: a loaded machine (a landing check's -n 3 beside the Swift suite,
    # load 83) inflates even thread CPU through kernel contention, never below the real cost.
    warm = min(timed(lambda: run_entry(workload, entry), 7, CPU_CLOCK))
    assert run_entry(workload, entry).read_only  # the whole 15k-entry tree was walked
    # The one cold walk is filesystem-bound (cold dentry and attribute caches): its bound may
    # grow with the measured warm cost, so a cold-path regression (3x a warm walk) still fails.
    cold_budget = max(_budget(BUDGET_WALK_REPO_COLD), COLD_TO_WARM_MAX * warm)
    _report("walk repo cold", cold, cold_budget)
    _report("walk repo warm fastest", warm, _budget(BUDGET_WALK_REPO_WARM_MEDIAN))
    assert cold < cold_budget
    assert warm < _budget(BUDGET_WALK_REPO_WARM_MEDIAN)


@perf
def test_budget_redact_1mb_of_mixed_output() -> None:
    big = mixed_output()
    median = stats(timed(lambda: redact(big), 5, CPU_CLOCK)).p50
    _report("redact 1 MB median", median, _budget(BUDGET_REDACT_1MB_MEDIAN))
    assert median < _budget(BUDGET_REDACT_1MB_MEDIAN)


@perf
def test_redact_time_grows_linearly() -> None:
    """2 MB costs at most 2.6x of 1 MB (CPU time, medians): a quadratic regression
    fails this even when the absolute numbers drift with the machine."""
    one = mixed_output()
    two = mixed_output(2 << 20)
    one_ms = stats(timed(lambda: redact(one), 5, CPU_CLOCK)).p50
    two_ms = stats(timed(lambda: redact(two), 5, CPU_CLOCK)).p50
    print(f"\n[shell-perf] redact 2 MB / 1 MB: {two_ms / one_ms:.2f}x "
          f"(max {LINEARITY_MAX_RATIO}x)")
    assert two_ms <= LINEARITY_MAX_RATIO * one_ms


@perf
def test_budget_cap_output_10mb() -> None:
    huge = mixed_output(10 * (1 << 20))
    median = stats(timed(lambda: cap_output(huge), 51, CPU_CLOCK)).p50
    _report("cap_output 10 MB median", median, _budget(BUDGET_CAP_OUTPUT_10MB_MEDIAN))
    assert median < _budget(BUDGET_CAP_OUTPUT_10MB_MEDIAN)
