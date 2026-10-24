# Terminal upgrades — Tasks 6 onward

Task5 closed with `20c862b` (native paths/toolchain compatibility), after `ee88451`
(prompt detection past the cap) and `7189671` (completed collector lifetime).
The default beta Swift Build limitation remains as documented in `terminal-review.md`;
this work does not claim that build engine succeeds under the strict sandbox.

## Task 6 — diagnostic-preserving output

The original final Python head/tail cap was only the last of three loss points.
Swift stopped raw model capture at 1 MiB, and the backend kept only the first/last
200,000 characters. A final selector alone could not recover errors already lost.

The pipeline now has distinct bounds:

1. Drawer: existing 1 MiB raw-input cap, with its existing streaming redactor.
2. Model: at most 32 MiB contiguous raw capture, one complete Swift redaction pass.
3. Wire: diagnostic-preserving selection of that redacted text, at most 4,000,000
   UTF-8 bytes. This stays within the server's 16 MiB JSON-frame limit even when
   Unicode is escaped. Per-line metadata is allocated only for retained lines.
4. Backend: retains a compliant wire string whole, applies sensitive-section
   filtering and the independent redactor, then selects at most 30,000 characters.

Both selectors prioritize the first 40/last 120 LF-delimited lines, then errors and
file:line diagnostics with two context lines, then warnings. Gaps identify omitted
line ranges. Oversized mandatory lines are clipped within the same budget. A tiny
budget that cannot hold mandatory lines plus markers retains a bounded prefix.
Python `SelectedOutput.omitted_ranges` reports completely omitted lines. The
legacy fast `cap_output` helper and its existing performance assertion remain.

Raw-capture loss, drawer loss, and already-redacted selection omissions are separate
counters. `output_has_gaps` explicitly reports non-contiguous wire selection.
**Security:** section filters cannot safely process fragments whose identifying
diff headers may have been omitted. A required section filter plus a true/malformed
gap flag withholds the output and requests a narrower diff/log. A contiguous payload
is filtered before model selection. No drawer text is used as model output.

### Evidence

All exact commands, statuses and logs are under
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`:

- RED: `task6-python-red` (missing selector API), `task6-pipeline-red` (eight
  diagnostic/section-filter failures), `task6-swift-red` (missing wire selector),
  `task6-e2e-red` (real 20 MB log loses its first buried error).
- Review RED/GREEN: `task6-review-python-red` / `task6-review-python-green` and
  corresponding Swift logs cover exception names such as `ModuleNotFoundError`
  and context crossing the first-40/last-120 boundaries. Python: 18 tests passed.
- `task6-e2e-green1`: all seven real-engine output workloads passed, 33.13 s;
  includes 20 MB with three buried compiler errors, 10 MB mixed output, secret
  masking, Unicode/binary handling and a prompt after the drawer cap. No app launch.
- `task6-swift-final`: 1,004 passed, zero issues, 35.449 s (91.083 s wrapper).
- Additional full-check repairs are committed as `0496b41` and documented in
  `task6-gate-repairs.md`.

Final gates on frozen source: `task6-shell-python-final` **2,004 passed, zero
failures/errors/skips**, 224.26 s (226.238 s wrapper), including all shell unit tests,
the full real-engine workload suite and architecture rules. The 20 MB regression
took 4.981 s in this covered run. `task6-ruff-final` checks the entire repository
cleanly; `task6-mypy-final` reports zero issues in 189 source files. Protocol fixtures
and both languages' documentation checks are included in the passing suites.

### Toolchain preparation authorized by the owner

After the missing-toolchain question, the owner explicitly authorized safe work
without restrictions. Official Go/Rust/Node archives were downloaded into the ignored
worktree scratch area and verified against the official SHA-256 manifests. No
downloaded installer has been executed. `toolchains/download-plan.json` records
versions, URLs, hashes and npm package integrity metadata; `toolchain-preparation`
and `node-toolchain-preparation` logs record success. Captured fixture generation
and Task7 implementation begin after Task6 commits. Tests continue to use local
projects/origins and isolated homes.
