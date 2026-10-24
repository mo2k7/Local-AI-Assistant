# Captured tool outputs

These 45 pass/fail outputs were produced by real toolchains on macOS, not written
to match the parser. `captures.json` records each exact command, exit code, fixture
source, SHA-256 of raw bytes, and SHA-256 of the checked-in text. `versions.json`
records actual versions and the isolated tool downloads/checksums. Expected counts
and diagnostics in `test_shell_result_parsers.py` were reviewed against these files.

`capture.py` is an explicit developer utility, never a pytest fixture. Run with:

```
poetry run python -m tests.fixtures.shell.tool_outputs.capture TOOLCHAIN_ROOT
```

It requires the prepared isolated toolchain tree; it performs no downloads or
installs. Each command runs under `sandbox-exec` with network denied, a temporary
HOME/cache root, writes confined to that root, and production home/Keychain access
denied. It checks the expected process exit before accepting an output. Only the
existing secret redactor, path substitutions (`/fixture`, `/tools`, `/repo`) and
trailing-whitespace/blank-EOF normalization transform the raw output; timing,
ordering and tool messages are retained. The raw hash remains unchanged.

Go's `PASS: TestName` is masked by the existing generic-secret rule. The parser
counts the remaining PASS markers; redaction was not weakened for diagnostics.
Apple's `gcc` is a Clang compatibility driver, not GNU GCC. Its launcher may print
a denied OS temporary lookup-cache write before invoking the compiler; the capture
retains those messages. These fixtures prove that driver's format, not a GNU GCC
installation. Swift explicitly uses the native build engine and disables the
inner SwiftPM sandbox while the outer capture sandbox remains enforced. The beta
compiler's XCTest discovery may also print nested-sandbox denials; both tests
still execute and the full output/exit are retained. Default SwiftBuild limitations
are documented separately in the Task 5 evidence.

All tests consume these text files offline. No toolchain binaries, package caches,
downloaded dependencies, or raw temporary outputs are committed.
