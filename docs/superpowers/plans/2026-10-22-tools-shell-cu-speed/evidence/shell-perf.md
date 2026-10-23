# Shell core performance: before and after (task P1)

Branch `lane-a/perf-shell`. Measured on 2026-10-22 on the development Mac (Apple M2 Pro,
macOS, Python 3.13.16, no coverage) while other agents were running
in parallel (load average 11 to 26), so expect a spread of about 1.5x
between runs.

Reproduce: `poetry run python -m tests.unit.shell_perf_workload`. The "before"
column ran the same harness against the pre-optimisation code (commit
`251e0ae`, exported with `git archive`). Runs were interleaved
(before, after, before, after, ...). The table shows the third pair, which ran
at the lowest load. The other two pairs gave the same speedups within the
noise (walks 3.5x to 5x, redact 1 MB 3.2x to 4.7x).

## Workload

- **Corpus:** `tests/fixtures/shell/workload_commands.txt`, 877 commands in
  three sections.
  - **typical (514):** git status/log/diff/show/branch in many forms; ls,
    find, grep, cat, head, tail, wc, du, df and ps; python, node, npm, pip,
    poetry, brew and curl; writes; compound pipelines, redirections, cd
    chains and quoting edge cases.
  - **walk (30):** recursive grep and rg.
  - **adversarial (333):** every case from `test_shell_classifier.py`.
- **Trees:** built deterministically in a temporary folder by
  `tests/unit/shell_perf_workload.py`.
  - `~/code/app` has 15,203 entries:
    - `.git` with packed refs, a pack and 700 loose objects
    - `.venv` with 5,020 entries and `bin` symlinks
    - `node_modules` with 8,000+ entries, `.bin` symlinks and nested
      `node_modules`
    - a `src` tree with `__pycache__`, plus tests, docs, caches and nested
      `.env.example` files
  - A home folder with `.ssh`, `.aws`, `.config`, dotfiles and `Library`.
  - A small leaky repo with a deep `.env`.
- **Redaction input:** 1 MB of mixed output: `git log -p`, npm and pip
  logs, environment dumps with fake secrets, ANSI-coloured grep, curl
  traces, pytest output and key files. Also 3,000 seeded fuzz strings.

## Results

| Metric | Before | After | Speedup |
|---|---|---|---|
| `classify()` typical command, per call (p50 / p95) | 0.272 / 0.545 ms | 0.175 / 0.313 ms | 1.6x / 1.7x |
| `classify()` whole non-walking corpus (818 commands), p50 | 268 ms | 158 ms | 1.7x |
| Recursive walk, `rg TODO` over the app repo, cold | 290 ms | 59 ms | 4.9x |
| Recursive walk, `rg TODO` over the app repo, warm (p50 / p95) | 274 / 277 ms | 57 / 60 ms | 4.8x |
| `grep -rn` over the app repo, warm p50 | 275 ms | 58 ms | 4.7x |
| `rg` over `src` only, warm p50 | 9.2 ms | 2.0 ms | 4.5x |
| `rg` over `node_modules`, warm p50 | 133 ms | 24 ms | 5.5x |
| `rg --hidden` over `~/code` (sensitive hit after the clean repo), warm p50 | 275 ms | 59 ms | 4.7x |
| `grep -r … ~` (protected-folder early exit), warm p50 | 0.39 ms | 0.19 ms | 2.1x |
| `redact()` 1 MB mixed output (p50 / p95) | 228 / 230 ms | 70 / 72 ms | 3.3x |
| `redact()` 30 KB (one capped result), p50 | 3.7 ms | 1.55 ms | 2.4x |
| `cap_output()` 10 MB, p50 | 0.015 ms | 0.015 ms | 1.0x (already O(limit)) |

"Cold" means the first call after the tree is built. The OS caches cannot be
purged without root, so cold and warm differ only by Python-side warm-up.

## Each optimisation, in order

| Commit | Change | Effect | Equivalence evidence |
|---|---|---|---|
| `3a19222` | Prefix-led regex pair for sensitive path names. The template `sub` only runs when the text contains `.env.`. | Full walk 305 → 95 ms | Differential test against the canonical `_SENSITIVE_TEXT_RE` on 150k generated paths (random case plus the Unicode look-alikes), all workload paths and all corpus tokens. Five regex mutants are all caught. |
| `8ac56ec` | `_walk`: os.walk semantics, with symlink status taken from `DirEntry` instead of an `lstat` per entry and per descent | Full walk 95 → 58 ms | Differential test against `os.walk`, with and without pruning. The tree has symlinks to a dir, to a file, a dangling one, a loop and a parent, plus an unreadable dir. Link names are checked against `os.path.islink`. |
| `bf051a6` | Per-call `_Resolver` memo and a per-word `_resolve_all` cache. Nothing is kept between calls. | Typical p50 0.275 → 0.173 ms | A test retargets a symlink between two calls (the memo must not survive). Snapshot equivalence. |
| `8046846` | Redaction finders (the pattern runs only where it can start) and a required-substring skip. The ANSI strip only runs when ESC is present. Each one is pinned to the SHA-256 of its pattern. | Redact 1 MB 225 → 72 ms | At every position of the framed examples, per-alternative texts, fuzz and 64 KB of real output, the finder must match wherever its pattern does. An independent sequential oracle is compared on fuzz. Mutants are all caught. The oracle caught a wrong `github_pat_` finder during development. |

On top of all of that, `test_optimisations_preserve_every_classification_and_redaction`
compares against `tests/fixtures/shell/perf_equivalence.json`, which was
snapshotted from the pre-optimisation code. It covers every field of all 877
classifications and the exact output bytes (length and SHA-256) of 48
redaction samples, the 1 MB mix and 3,000 fuzz strings. It stays green at
every commit.

## Budgets (`tests/unit/test_shell_perf.py`)

| Budget | Value | Measured after |
|---|---|---|
| classify typical p95 | < 2 ms | 0.31 to 0.6 ms |
| walk app repo, cold | < 250 ms | 59 to 85 ms |
| walk app repo, warm median of 7 | < 200 ms | 57 to 70 ms |
| redact 1 MB, median of 5 | < 220 ms | 70 to 73 ms |
| cap_output 10 MB, median of 51 | < 0.1 ms | 0.015 ms |

- **Coverage:** runs with coverage tracing (the default `pytest`) get 2x;
  measured tracing cost on these paths is 1.0 to 1.8x.
- **Skip switch:** `AI_AGENT_SKIP_PERF=1` skips the budgets, never the
  equivalence tests.
- **Reverts:** run against the pre-optimisation code, the walk budgets
  (488 and 556 ms) and the redact budget (345 ms) fail.
