# WP0.7 — Local IPC and iOS pairing (in progress)

Status: **Partial; not Done, not integrated.** Branch
`codex/backend-p0-wp0.7-local-ipc-pairing`, based on `ee0fd44` after verified WP0.5.
Implementation checkpoint: `b4d1bc6` (WIP, not integrated).
The branch now incorporates verified WP0.8 integration `e34e6bd` (implementation
`e260027`). Its three overlapping registry/store/test conflicts were resolved by
keeping the single shared purpose-key helper with all 12 purposes, including
`pairing`, `audit-log` and `audit-chain`; no existing derivation bytes changed.
Main remains `5008be3`. PA-25 in `00-architecture.md` records the open app-versus-daemon
lifecycle choice; an owner question is pending. Continue independent WP0.8 while it is
pending, then return here before P1. No full verification/completion claim for this package.

## Implemented foundations

- App launch now generates a fresh 256-bit URL-safe token and passes it with an optional
  provider key in a bounded version-1 JSON stdin envelope. No token file, argv or initial
  child environment carries the local credential. Every contained secret is individually
  redacted from child output; failed writes fail launch, with existing ownership/cancellation
  and drain safeguards retained. The old plaintext pairing getter is disabled pending the
  new Settings model; Settings no longer falls back to the local token. No owner file is
  read, migrated or deleted by this work session.
- Python validates the complete bounded envelope before applying the provider key, clears
  handoff flags and retains the local token in a repr-hidden frozen value. Invalid, oversized,
  duplicate/unknown-field or truncated handoffs fail without exposing contents. The legacy
  key-only stdin path is now bounded. Main passes the token directly to run_server; explicit
  process-owned CLI/test token configuration remains, but the PYTEST_CURRENT_TEST production
  fallback was removed. The existing test fixture already supplies its own explicit token.
- Primary IPC listens only on loopback, independent of inherited bind settings. Optional TLS
  pairing-listener primitives share the real registry/handlers but have a separate token and
  auth realm, actual peer metadata and generation-bound reconnect tokens. Revocation invalidates
  authority before awaiting socket closure, including delayed sends and pending listener startup.
  Local connections survive. Paired clients cannot reach pairing-management methods or negotiate
  their features. These primitives are **not yet wired to production Settings/controller RPCs**.
- Opt-in protocol traces now contain frame metadata only. Redaction previously missed credentials
  inside result.content JSON strings and malformed/truncated frames; regression tests reproduced
  that disclosure. Frame payloads are no longer persisted.
- Added the separate `pairing` purpose key, stdlib credential-store port/value and a strict v1
  SealedDocument wrapper. Loads fail closed, save/revoke retain private modes and authenticated
  encryption, secrets are omitted from repr, and legacy plaintext tokens are never imported.
  The whole `pairing` directory joins the always-blocked set even under shared storage parents.
  Tests verify files/prompt refusal and the shell's existing fresh sensitive-read card.

No new Swift file, model tool, feature advertisement or stub removal. All 62 stubs remain.
No shell implementation/classifier changes. No push, main merge, app launch, owner data,
production Keychain, external site or other worktree access.

## Current-code adaptations and remaining work

The spec's BackendLauncher path is stale: it is under `ui/AIAgentUI/IPC/`, not Services.
Normal app startup was already loopback because its explicit CLI host wins over the stale
wildcard environment value. The **daemon** is the confirmed unconditional wildcard bind.
Do not repeat the earlier incorrect inference that normal app startup listened everywhere.
The existing API-key pipe, process ownership, TLS provisioning helper, authenticated broadcasts,
metadata outbox and real liveness were reused/preserved.

Remaining: resolve PA-25, then implement the owner-only controller, enable/revoke Settings
controls, TLS activation, launch/daemon migration and multi-process/restart behavior. Use
OwnerAuthVerifier, audit-before-loosening, immediate narrowing despite audit/store failure,
background bounded handlers and capability-gated honest UI. Add pairing methods to the
canonical UI-only registry/doc examples, and add their P8 signed-auth integration requirement.
Remove the temporary nil pairing-token accessor when the real Settings model owns that state.
Review custom endpoint startup and explicit CLI scripts under the selected lifecycle; do not
silently retain a wildcard/legacy-token bypass. The existing daemon script is unchanged and
will now be refused by the primary listener's loopback rule; this is an incomplete migration,
not a finished user flow. The sealed credential wrapper is not yet composed into main.

Follow-up fixes now clear the native client's rotation token, authenticated state and pending
hello when its bootstrap credential changes, and bind asynchronous hello acceptance/cleanup to
that credential generation. Unchanged normalized credentials retain reconnect behavior. Local
launch validation now runs before credentials/environment/TLS setup, canonicalizes localhost,
supports a clean IPv6 child host and uses the same explicit port in the child and client URL.
Host identity discovery is injected by the Mac composition root; fixture launchers do not
implicitly query the owner's Tailscale process/interfaces. The non-Mac construction site keeps
its unavailable stub initializer. These changes have focused verification only.

Review still needed: `connect(toWebSocketURL:)` currently moved the socket-connect await into
its authentication catch, which could disconnect an existing connection on an invalid new
URL. Preserve the original socket-error behavior and add a regression before declaring this
package complete. Add explicit WSS-preservation and malformed-port/fragment cases to the
endpoint tests. Full matrix, final diff review, production wiring and WP note completion
remain mandatory before integration. Real Mac/iOS/Tailscale validation remains owner-run
under the no-app/no-external-network constraint.

## Tests first — real output

Raw logs are in `.build/backend-evidence/wp0.7-*` (ignored). New Python handoff tests before
implementation, exit 1 (`handoff-red`):

```text
============================== 29 failed in 0.38s ==============================
```

The failures cover the missing launch protocol and direct main wiring plus the existing
unbounded legacy read. Native harmless-child fixtures before implementation, exit 1
(`native-handoff-red`):

```text
Build complete! (59.29 secs.)
Caught error: launchFailed("Backend exited with code 4\n\nERROR: missing stdin flag")
Caught error: launchFailed("Backend exited with code 3\n\nERROR: local token leaked into env")
✘ Test run with 2 tests failed after 0.347 seconds with 2 issues.
```

Listener boundaries before implementation, exit 1 (`listeners-red`):

```text
============================== 11 failed in 0.40s ==============================
```

Additional delayed-send/trace regressions, exit 1 (`revoke-trace-red`):

```text
================== 2 failed, 1 passed, 11 deselected in 0.36s ==================
```

The concurrent-start revoke case already passed. The trace failure showed fixture credentials
in serialized result strings; the delayed-send failure showed revoked transport liveness.
A subsequent intermediate run caught a `data` versus `payload` local variable typo, fixed
before the focused green run.

Store tests initially failed collection because the module was absent (`store-red`, exit 2):

```text
=============================== 1 error in 0.10s ===============================
```

Existing boundary tests expanded for the new store/purpose (`store-boundary-red`, exit 1):

```text
========================= 2 failed, 15 passed in 0.33s =========================
```

Missing handoff doc example (`doc-red`, exit 1), then the Settings local-token disclosure
(`settings-red`, exit 1):

```text
======================= 1 failed, 11 deselected in 0.33s =======================
======================= 1 failed, 29 deselected in 0.30s =======================
```

## Focused verification only

Initial handoff/launcher Python suite (`handoff-python`, exit 0):

```text
============================== 60 passed in 0.89s ==============================
```

Initial full BackendStartupRegressionTests (`native-handoff`, exit 0):

```text
Build complete! (97.82 secs.)
✔ Test run with 8 tests passed after 1.239 seconds.
```

IPC runtime/auth/listeners/handoff (`ipc-focused`, exit 0):

```text
============================== 77 passed in 7.17s ==============================
```

Store/purpose/blocked/private-file/shell-read suites (`store-focused`, exit 0):

```text
============================= 194 passed in 1.28s ==============================
```

New foundations, paths, doc examples, architecture and relevant boundaries
(`foundations-focused`, exit 0):

```text
============================= 137 passed in 1.83s ==============================
```

Ruff/mypy (`partial-ruff`, `partial-mypy`, exit 0):

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 209 source files
```

`git diff --check` passed. Python runs used the isolated Poetry environment, fake HOME and
CFFIXED_USER_HOME; latest focused runs elevated ResourceWarning and PytestUnraisableExceptionWarning
to errors. Native tests use the existing isolated scratch/cache paths and fake home, no
production app or Keychain. Final native focused run after the Settings/token-generation changes
(`native-handoff-final`, exit 0):

```text
Build complete! (67.15 secs.)
✔ Test run with 9 tests passed after 1.484 seconds.
```

All verification processes have completed. Full Python/native suites, release and Xcode builds
have **not** run for this partial package; this is a WIP checkpoint, not permission to integrate.

## Follow-up after verified WP0.8

The merged registry regression first caught omission of `pairing`
(`purpose-merge-red`, exit 1). After preserving it in `memory/purpose_keys.py`,
the combined purpose, pairing store/path/listener, audit, Keychain and secret
handoff suites passed (`audit-merge-focused`, exit 0):

```text
============================== 1 failed in 0.41s ===============================
============================= 194 passed in 2.20s ==============================
```

The latter run used fake HOME/CFFIXED_USER_HOME and elevated ResourceWarning and
PytestUnraisableExceptionWarning to errors. WP0.8's full verification is recorded
in its own note; it does not establish full verification of this partial pairing
branch. PA-25 is still unanswered.

Credential/endpoint regressions before the fixes (`native-credential-endpoint-red`, exit 1):

```text
✘ Test run with 26 tests failed after 4.313 seconds with 26 issues.
```

They reproduced old rotation-token reuse, stale authenticated features, a pending hello
timing out instead of being invalidated, and unsafe endpoints reaching credential setup.
The expanded shape checks (`native-endpoint-shapes-red`, exit 1) additionally reproduced
localhost/default-port disagreement and plain IPv6 loopback incorrectly invoking TLS setup:

```text
✘ Test run with 28 tests failed after 5.372 seconds with 30 issues.
```

After the fixes (`native-credential-endpoint-green`, exit 0), the same two complete suites
passed over loopback fakes/harmless child fixtures:

```text
✔ Test run with 28 tests passed after 2.089 seconds.
```

Latest partial lint/type checks (`followup-ruff`, `followup-mypy`, both exit 0):

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 212 source files
```

No new Swift file, IPC method, advertised feature or stub removal was introduced. The full
pairing package is still **not Done and not integrated**. At this checkpoint the goal tracker
reports `usageLimited`; no verification command is still running. The lifecycle question,
remaining review items and full verification must be resolved on resume.

## Follow-up after main sync (2026-10-26)

The verified main sync (`a691733`; see `MAIN-SYNC-2026-10-26.md`) was merged into
this partial pairing branch. Protocol traces retain metadata only, hash opaque
identifiers, bound JSON parsing to 64 KiB, and safely encode unpaired surrogates.
The trace regressions ran before the fix (`wp0.7-trace-red.log`, exit 1), then
the trace/boundary/ephemeral and IPC runtime suites passed (exit 0):

```text
======================= 3 failed, 13 deselected in 0.54s =======================
============================== 44 passed in 1.59s ==============================
============================== 23 passed in 7.82s ==============================
```

The TLS helper now includes IPv6 loopback SANs, handles the macOS LibreSSL SAN
format, and replaces an invalid or mismatched certificate/key pair. Tests used
temporary keys and certificates, fake interface and Tailscale discovery, and a
local socket-pair TLS handshake; no owner Keychain or network services were used.
The two test-first runs and final focused suite produced:

```text
2 failed in 1.11s
3 failed, 3 deselected in 1.66s
6 passed in 3.29s
```

The iPhone remote endpoint and certificate trust paths need additional security
work and verification. PA-25 remains unanswered, so listener lifecycle and
restoration are unresolved. This package remains incomplete and has not received
its full verification or been integrated into `codex/backend-plan`.

The uncomposed live-process controller was reviewed and corrected for exact
enable intent, honest pre-activation audit naming, and bounded outstanding
listener startup/drain work. Test-first behavioral failures included:

```text
8 failed, 11 deselected in 0.62s
2 failed, 19 deselected in 0.62s
```

The final controller, TLS helper, and architecture suites passed together
(`wp07-controller-tls-architecture-final.log`, exit 0), followed by full Ruff
and mypy checks (`wp07-sprint-{ruff,mypy}.log`, exit 0):

```text
============================== 55 passed in 5.34s ==============================
All checks passed!
Success: no issues found in 214 source files
```

This controller is deliberately not registered or composed. Its required
synchronous listener-fencing adapter, durable restart authority, and owner
lifecycle decision remain outstanding; passing fake-listener tests establishes
none of those behaviors.

The combined native run proved both reconnect fixes and all startup regressions
passed, while its new iPhone endpoint tests reproduced plaintext authentication
at the local fixture (`wp0.7-reconnect-green-ios-red.log`, exit 1):

```text
Build complete! (164.38 secs.)
✔ Suite BackendFeatureSetTests passed after 0.242 seconds.
✔ Suite BackendStartupRegressionTests passed after 1.610 seconds.
✘ Test run with 34 tests failed after 1.919 seconds with 11 issues.
```

The endpoint policy was then corrected at the shared iOS connection boundary
and Settings preview. Its GREEN verification is tracked separately; storage and
TLS certificate identity work remain incomplete.

The endpoint GREEN run completed successfully (exit 0;
`wp0.7-native-sprint-green.log`):

```text
Build complete! (145.91 secs.)
✔ Test run with 34 tests passed after 2.511 seconds.
```

The owner subsequently requested a local merge of all current work into main,
including this partial package, without pushing. That explicit snapshot request
does not mark WP0.7 Done or waive its remaining implementation and full gates.
The administrator amendment is now A-34 to avoid colliding with the owner's
new P9 A-24–A-33 plan; historical evidence above retains the original numbering.
