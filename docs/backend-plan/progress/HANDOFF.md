# Backend plan handoff — eight P0 packages verified; WP0.7 partial

Checkpoint: 2026-10-26. **The P0–P8 objective is not complete.** The goal tracker
currently reports `usageLimited`. This is an accurate stop checkpoint, not a
production-ready or flawless-runtime claim. No verification process is running.

## Workspace and refs

- Work only in `/Users/muhammadabdullah/Developer/ai-agent-backend`.
- Current branch: `codex/backend-p0-wp0.7-local-ipc-pairing`.
- Current implementation checkpoint: **`df28f54`**, explicitly WIP and not integrated.
- Its preceding merge **`71ee5bf`** incorporates verified audit integration **`e34e6bd`**.
- `codex/backend-plan`: **`e34e6bd`**. Its tree exactly matched verified WP0.8
  implementation **`e260027`** after integration.
- `main`: **`5008be334b55d91a249d85ed26177c73d090843b`**, rechecked at this checkpoint.
- Main/infra synchronization was already completed and fully verified as **`ac222a7`**.
- Never touch `/Users/muhammadabdullah/Developer/ai-agent-codex-audit` or another
  worktree. No push, merge into main or product-app launch was performed.

## Completed packages

All are integrated only into `codex/backend-plan`. The individual notes preserve
source-anchor adaptations, failed-first tests, full output and residual limits.

| Package | Integration | Verified implementation/checkpoint | Note |
|---|---|---|---|
| WP0.1 — always-blocked paths and A-24 | `708782a` | `3cc2125` | [WP0.1](WP0.1.md) |
| WP0.1b — shell sensitive reads | `5f7e2f2` | `401078d`, implementation `4356a9e` | [WP0.1b](WP0.1b.md) |
| WP0.2 — sealed documents and purpose keys | `d17be12` | `ebafe04` | [WP0.2](WP0.2.md) |
| WP0.3 — protocol skeleton and UI-only reachability | `fe00668` | `1d0f8fc` | [WP0.3](WP0.3.md) |
| WP0.6 — Swift feature/reason plumbing | `fa3a06e` | `0ff63a6` | [WP0.6](WP0.6.md) |
| WP0.4 — events, errors, authenticated broadcast/outbox | `eae3429` | `d15a746` | [WP0.4](WP0.4.md) |
| WP0.5 — owner-auth and clock ports | `e9c9e4c` | `fd84066` | [WP0.5](WP0.5.md) |
| WP0.8 — encrypted audit and keyed integrity | `e34e6bd` | `e260027` | [WP0.8](WP0.8.md) |

**WP0.7 is partial. P1–P8 have not been implemented. All 62 UI stub markers
remain.** No partial pairing code was merged into the integration branch. Its
PA-25/progress documentation alone was previously cherry-picked as `9241abe`.

## Latest complete verification — WP0.8 / integration e34e6bd

The final Python run included the last archive-flush failure-preservation fix.
Raw logs are under ignored `.build/backend-evidence/wp0.8-*`; complete commands
and failure history are recorded in [WP0.8.md](WP0.8.md).

```text
TOTAL                                                      29217   4522    85%
================= 6655 passed, 8 skipped in 655.07s (0:10:55) ==================
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 210 source files
Build complete! (17.24 secs.)
✔ Test run with 1722 tests passed after 309.130 seconds.
Build complete! (144.64 secs.)
** BUILD SUCCEEDED **
```

Every command exited 0. ResourceWarning and PytestUnraisableExceptionWarning were
errors. There were no Python warnings; Python skipped node ids and native opt-in
skip messages exactly match WP0.5. All 74 real CLI shell workloads passed.
CoreGraphics confirmed one active, awake display before the native run, and
AXElementMapTests passed in full (1.521 seconds). **No display-asleep failure
exception was used for WP0.8.** This later awake pass also covers the unchanged
Swift sources from earlier packages that used the explicit eight-AX-test exception.

Native commands ran serially with fake HOME/CFFIXED_USER_HOME, isolated Swift and
module caches, `swift test --no-parallel`, release build and unsigned Xcode build
with package resolution disabled. The exact argv/exit/duration records are in
`wp0.8-native-results.json`. `xcodebuild test` was never used. Real Keychain and
AX opt-ins stayed unset. This complete matrix establishes the integration tree;
it does **not** establish full verification of the partial pairing branch.

WP0.8 implements default purpose-key AES-GCM plus an independent full HMAC chain,
immutable verified legacy migration/whole-segment rotation, private no-follow
storage, bounded cross-process writer locking, durable acknowledged appends,
redaction-safe public digests, and non-mutating offline export. Keychain reads
fail closed; exclusive key creation cannot replace an existing/concurrent key.
Review/failure tests cover damaged archives, partial writes, disappearance of the
original, failed flushes and preservation of the remaining copy. A full-run
prompt cancellation race was reproduced deterministically and fixed. The shell
workload fixture now verifies/decodes encrypted records and checks decoded secret
absence too. See [audit storage](../../audit-storage.md) for the exact format and
recovery limits.

Earlier full runs and isolated timing reruns remain recorded in the WP note.
The final full run passed the benchmark, every huge-label timing case, both
cancellation variants and all shell workloads without relaxing a threshold,
assertion or skip.

## WP0.7 current checkpoint

Branch history: initial foundations **`b4d1bc6`**, PA-25/progress **`4a21d1d`**,
verified-audit merge **`71ee5bf`**, latest boundary fixes **`df28f54`**.

Implemented but not fully composed:

- Fresh per-launch local IPC token plus optional provider key in a bounded,
  versioned stdin envelope, with private child-output redaction and existing
  child ownership/drain/cancellation protections retained.
- Primary loopback-only listener; optional TLS pairing-listener primitives with
  separate credentials/auth realm, generation-bound rotations and revocation
  before awaiting closure. Revoked transports cannot send delayed results.
- Separate sealed pairing credential port/store; legacy plaintext tokens are not
  imported. The pairing directory joins the always-blocked set. Protocol traces
  retain frame metadata only.
- Native bootstrap changes clear old reconnect tokens, authenticated features
  and pending hello requests. Hello acceptance and stale cleanup are bound to
  the credential generation; unchanged normalized credentials retain reconnects.
- Local launch addresses are validated before credentials, host discovery,
  environment lookup or TLS setup. Localhost and default ports are canonicalized;
  IPv6 uses a clean child host and matching client URL. Fixture host discovery is
  injected; the Mac composition root supplies production discovery explicitly.
  Non-Mac construction retains its unavailable stub initializer.

**Settings enable/revoke, the authoritative controller, TLS activation and
app/daemon lifecycle/migration are not complete.** No pairing feature or method
is advertised. The temporary nil pairing-token accessor remains. The legacy
daemon script still requests a wildcard bind, which the new primary listener
refuses; that is an incomplete migration and must not be shipped as a finished
pairing flow.

Latest partial evidence, all in `.build/backend-evidence/wp0.7-*`:

```text
============================== 1 failed in 0.41s ===============================
============================= 194 passed in 2.20s ==============================
✘ Test run with 26 tests failed after 4.313 seconds with 26 issues.
✘ Test run with 28 tests failed after 5.372 seconds with 30 issues.
✔ Test run with 28 tests passed after 2.089 seconds.
All checks passed!
Success: no issues found in 212 source files
```

The first failure caught omission of pairing during the purpose-registry merge;
all 12 purposes now use the one shared helper without changing existing key
bytes. The next red runs reproduced credential/endpoint failures before fixes.
The green run covers complete BackendFeatureSetTests and
BackendStartupRegressionTests with loopback fakes/harmless children. Python uses
fake HOME and warnings-as-errors. No new Swift file or stub removal was added.
The package still requires its complete verification matrix and final review.

## Owner decisions

**A-24 is accepted, implemented and verified. Do not ask again.** The owner chose
administrator commands after approval: each exact chat sudo command needs a
fresh high-risk card, owner authentication and `sudo -k` macOS escalation; never
Always Allow. Its card discloses unsandboxed access to agent code, environment
and stored data. Ordinary sandboxed runs retain mandatory install/real-venv write
denies, computer use still refuses sudo, and the files/prompt blocked boundary
is unchanged. No real sudo or physical Touch ID test was performed.

**PA-25 remains open and unanswered.** See [proposed amendment](../00-architecture.md#pa-25--pairing-lifecycle-with-the-existing-background-daemon-open).
A-15 settles local binding and separate credentials, but does not settle whether
iOS access survives closing the Mac app. Options already presented:

1. App-managed pairing (recommended): closing the app ends access, with explicit
   Settings copy and a migration for the legacy background daemon.
2. Background access retained: one authoritative background service and an
   authenticated local control/bootstrap protocol shared by Settings and daemon.

Neither option is accepted. Do not infer an answer from elapsed time or a generic
continue request, and do not build two independent pairing authorities. The
unresolved-overlap rule in [CODEX-PROMPT.md](../CODEX-PROMPT.md) required recording
this choice and continuing independent work; WP0.8 and the independent boundary
fixes are now done. P1 cannot start before P0 is complete.

## Resume order

1. The goal tracker is `usageLimited`; do not create a replacement goal or alter
   its budget/status to bypass that limit. Resume under the existing objective
   when the user/system restores execution.
2. Read this handoff and WP0.7, check clean state/ref ownership, and recheck main
   from this worktree. If main advances, integrate it into `codex/backend-plan`
   and rerun the full matrix before continuing, then bring it into the WP branch.
3. Finish the current review: the throwing `IPCClient.connect` moved its socket
   await inside the authentication catch, which could drop an existing connection
   when a new URL is invalid. Preserve original socket-error behavior and add a
   regression. Add positive WSS and invalid-port/fragment endpoint coverage.
4. Resolve PA-25 before choosing the pairing authority/lifecycle. Compose sealed
   credentials, owner-only enable/revoke, OwnerAuthVerifier, audit-before-loosening,
   immediate narrowing despite store/audit failure, bounded background handlers,
   explicit UI-only methods/doc examples and capability-gated honest Settings.
   Include the P8 signed-auth requirement; remove temporary unavailable accessors
   only when the real feature is live.
5. Run the complete Python/lint/type/native debug/test/release/Xcode matrix for
   finished WP0.7, paste actual output and self-review. Only then integrate it
   into `codex/backend-plan`, followed by P1 through P8 in binding dependency order.
6. Never push, merge into main, launch the product app, use owner data/Keychain or
   contact external websites. Tests use fixtures, fake HOME and isolated caches.

## Adaptations and remaining limits

The specs predate main. Every completed WP note records current-code anchors and
adaptations; [MAIN-SYNC-2026-10-25.md](MAIN-SYNC-2026-10-25.md) records the merged
infra/terminal conflicts and overlap regressions. Preserve the existing iCloud
Drive/CloudStorage exceptions (A-21), protected tree/move behavior, exact approved
plans, shell sandbox/privileged boundaries, per-connection rate limits and live
computer-use guards. WP0.7 preflight corrected the stale bind inference: normal
BackendLauncher already passed loopback explicitly; the daemon was the actual
unconditional wildcard listener.

A local audit HMAC without an external trusted checkpoint cannot detect replacing
all history with a complete earlier valid history across restart. Legacy public
SHA records are not retroactively authenticated. Corrupt or unsupported history
fails closed rather than being repaired or deleted; retention preserves whole
archives. P6 still owns asynchronous audit reporting/UI and later privacy work.

Automated fixtures/builds do not prove live product behavior, actual owner
Keychain, physical Touch ID, power-loss recovery or Mac/iOS/Tailscale operation.
All 62 UI stubs and P1–P8 remain. Preserve these limits in future status claims.
