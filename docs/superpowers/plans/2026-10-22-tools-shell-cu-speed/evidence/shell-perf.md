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
  three sections (897 after Rulings 49-50, see the end).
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

## Follow-up: Rulings 49 and 50 (intended behaviour changes)

### What changed

- **Ruling 49 (`f4f2257`):** the walk now stops at 60,000 entries (was
  20,000) or after 300 ms of wall-clock time per `classify()` call,
  whichever comes first. The result is the same as the old cap: not
  read-only, not confident, "too large to check". The clock is checked per
  directory and every 256 entries, the git object-store scan honours it,
  and `.pem` reads count against it.
- **Ruling 50, as corrected (`e0ebe3c`, then `5bdf8ce`):**
  - `.key`, `.p12`, `.pfx` and `id_*` stay sensitive by name.
  - A `.pem` file is not sensitive only when the whole file is UTF-8 made
    solely of CERTIFICATE, TRUSTED CERTIFICATE or X509 CRL armour blocks
    plus blank and `#` comment lines. The file must be at most 512 KB
    (certifi's real `cacert.pem` is 271 KB; checking it takes 1.1 ms).
    Everything else fails closed.
  - Git history reads (`diff`, `show`, `log`, `blame`, `grep` and others)
    judge path names only.

### Workload changes

The workload now holds a ~250 KB certifi bundle in `.venv`, a test
certificate in `node_modules`, and a certificate plus a private key in the
leaky repo. The corpus has 897 commands.

Against the pre-rulings code on this workload, 19 classifications change,
all intended:
- CA-only `.pem` reads and every recursive search over the repo become
  read-only. Before, the certifi bundle made every repo-wide `rg` or
  `grep -r` risky.
- The over-60k case now reports "too large to check".

### Re-measured

Medians of three runs at load average 6 to 7.

| Metric | P1 after | After Rulings 49-50 |
|---|---|---|
| classify typical (p50 / p95) | 0.175 / 0.313 ms | 0.179 / 0.330 ms |
| walk app repo, warm p50 (now validates the 250 KB CA bundle) | 57 ms | 59 ms |
| walk app repo, cold | 59 ms | 61 ms |
| `rg` node_modules, warm p50 | 24 ms | 25 ms |
| walk ~40k-entry node_modules (new, `test_shell_walk_limits.py`) | n/a | ~88 ms (inside the 300 ms cap) |
| redact 1 MB, p50 | 70 ms | 70 ms |
| cap_output 10 MB, p50 | 0.015 ms | 0.015 ms |

The budgets are unchanged and still pass with and without coverage.
Coverage tracing makes the repo walk about 2x slower now (118 ms), because
the line-by-line `.pem` check is traced.

## Follow-up: Ruling 53 (`3839f5c`)

**The rule.** Auto-approved git reads that can print file contents
(`diff` and `show` always; `log` unless every option is name, stat or
message-only) now end their `hardened_command` with exclusion pathspecs.
Each is anchored at the repo root, `:(top,exclude,glob,icase)`, and together
they cover every name the classifier treats as sensitive, plus `*.pem`.

**Guards found during verification:**
- `git show` revisions are peeled to commits (`REV^{commit}`), because
  pathspecs don't filter blob objects.
- `--literal-pathspecs` makes a content read not read-only.
- `env_overrides` pins `GIT_LITERAL_PATHSPECS=0` for every hardened read.

**Verification.** Checked with real git 2.54 on a repo whose history holds
`.env`, `certs/server.pem` and `deploy/id_rsa`. Nothing leaked through
`log -p`, `show`, `diff A B`, directory pathspecs, a subdirectory, `-C`, a
blob id or a tag pointing at a blob, and ordinary files still showed.

**Effect on the corpus and timing.** No classification's read-only result
changed. 40 corpus hardened commands changed shape. Performance is
unchanged: the change only builds strings.

## Review fix round 1 (`cc9899d`, `aa4098d`)

### What changed

- **One table for names and exclusions.** A single `_SENSITIVE_NAMES` table
  now generates the name regex, its fast form and 106 git exclusion
  pathspecs, covering file and folder forms, `:`/`=` contexts and
  trailing-newline forms. The old list missed folder and substring shapes.
  The generated regex equals the old definition on 150k paths.
- **`git show` over ref sets** (`--all`, `--tags`, …) is no longer
  auto-approved.
- **`git log -L`, and `--follow` with patches,** get a card, because git
  refuses them with the exclusions.
- **`git show` option values** (measured with git 2.54) are not peeled.
- **`~/…` `.pem` words** are content-checked after expansion.
- **Huge folders:** the walk polls its clock while listing a single folder.

### Performance

Factoring the generated regex by leading token keeps the walk at the
hand-written speed: 17 ms of regex time over the 15k workload paths, and a
64 ms full repo walk at load average 3 (the earlier 59 ms walk was measured
before `.pem` content checks existed).

### Snapshot

Two intended changes:
- `git log -L 1,20:src/app/main.py` now gets a card.
- `cat ~/code/leaky/certs/ca.pem` is now read-only.

In addition, 39 hardened commands carry the longer exclusion list.

## Review fix round 2 (`78e1e49`, `8e16ae7`)

### Exclusion cost

The benchmark is `git log -p` on the reviewer's repo (10,000 files, 31
commits; median of 9 runs; load average about 6):

| Exclusions | Time | Ratio | Coverage gaps (git-matcher fuzz, 60k paths) |
|---|---|---|---|
| none | 66 ms | 1.00x | n/a |
| round 1: 106 glob pathspecs | 531 ms | 8.1x | 0 |
| round 2: 23 default-magic pathspecs | 116 ms | 1.77x | 0 (seeds 1-3) |

**Why round 2 is faster.** Git spends about 2 ms per pathspec here. In
default pathspec matching `*` also matches `/`, so one pattern covers a name
as a file or a folder at any depth, and table rows share character-class
patterns.

**What it also hides.** It keeps `webpack.config.js`, `web.config`,
`.dockerignore` and `environment.ts` visible. It does hide a few ordinary
names (pinned in a test): `en.keys.json`, `monkey.keyboard.js`,
`valid_rss_feed.py`.

### Output filter (Ruling 59)

`filter_git_output` is applied by S4a to hardened git content reads. It
filters 1 MB in about 37 ms, and a pathological 1 MB header in about 52 ms.

## Review fix round 3 (`0825467`, `0159383`)

### End-to-end cost

The benchmark is `git log -p` on the reviewer's repo: 1.72 MB of output,
medians, load average about 3.5.

| Step | Time | vs plain |
|---|---|---|
| plain `git log -p` | 62 ms | 1.00x |
| hardened command (23 exclusions, pinned config) | 126 ms | 2.04x |
| output filter, no sensitive file (round 2: 67 ms) | 31 ms | +0.50x |
| hardened command + filter | 157 ms | 2.55x |
| output filter with one sensitive file (precise pass) | 79 ms | |

### Filter fast path

One check runs over all header-like lines (a cheap superset of the exact
name check). If nothing could be sensitive, the output is returned as is;
otherwise the output is cut at headers and only extended headers are read.
A differential test checks the fast path against the line-by-line filter.
