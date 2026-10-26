# Owner signing foundations checkpoint

Branch: `codex/desktop-owner-auth`, based on `bdd5130`. Approved scope:
`docs/superpowers/plans/2026-10-26-desktop-reliability.md`, the independent WP8.5 native key,
presence, wire and signing slice. This is **not WP8.5 or P8 completion**.

## Implemented

- Exact wire payload/status/challenge types; request hashes use the unchanged canonical encoder.
  Method set includes binding A-22 / review M16 and M17 additions.
- Legacy generic-password Keychain store via existing injected `KeychainItemOperations`.
  Device-only, non-synchronizing, add-only creation, bounded stored record decoding, restored
  public SPKI validation, explicit absent versus locked/corrupt failure, staged recovery.
  Keychain calls execute on a dedicated actor, with noninteractive LAContexts.
- CryptoKit Secure Enclave factory only, DER SPKI public key and DER ECDSA signatures.
  No permanent SecKey item, entitlement workaround, or software fallback.
- Fresh LAContext with zero reuse and `.useKeySign` presence; one signature lease, idempotent
  invalidation, stale reply rejection and cancellation. Factories are never initialized by
  a shared/default service; all dependencies are explicit.
- Injected service refresh/reconciliation and exact-request signing. Presence precedes the
  challenge; method, fingerprint, nonce syntax and challenge times are checked. Task cancellation
  and disconnect cancel pending presence and discard proofs. Foreign keys fail closed in
  asserted mode too. A challenge fingerprint mismatch prevents subsequent signing.
- A bounded, ephemeral, single-use proof vault binds method and the canonical params digest.
- Fourteen fake-only regression tests with test-only software P256 keys and InMemoryKeychain.

## Binding review and deferred integration

Review C2 requires a per-launch enrollment secret through a local launch channel and loopback
registration. P4/WP8.2 dependencies and that path are absent; no registration RPC is implemented
or called here. `owner_auth.register` is explicitly refused by this signing engine. Review L24
cuts rotation; no rotate API exists. Staging is a recovery/test seam only.

The factory and presence implementations are uninstalled source. Hardware SE create/restore/sign
proof and the real **one prompt per signature** proof remain a mandatory gate before live wiring.
No real keychain item, SE key, Touch ID prompt, app launch, system setting, provider request,
backend verifier/default/feature advertisement, enrollment UI, or approval call site was changed.
Existing asserted app behavior is untouched. The isolated service itself deliberately refuses
legacy/unknown/not-yet-enrolled paths; a future call-site adapter must preserve the existing
legacy authenticator under the specified feature gate.

Still required: signed app hardware proof; temporary-file-Keychain integration test; P4/WP8.2
backend authority/enrollment/verifier/replay/nonce enforcement; launch secret; full app hook and
transport exact-proof consumption; request-bound authorizer and UI; project.pbxproj membership
(the existing canonical file also lacks it); full debug/release and UI suites; iOS build.
Client single-use proofs are **not** a claim of backend replay prevention.

## Real verification

Tests were written before implementation. The initial bare `swiftc` attempt failed because it
could not find the Testing module; this was not a behavioral RED. A later focused cancellation
regression produced a real RED: `cancellingTaskDismissesPendingPresence` failed because
`presence.cancelCalls` was 0. Adding the cancellation handler produced GREEN. See
`.build/owner-signing-red.log` and `.build/owner-signing-green.log`.

To avoid the app's unrelated modules, `.build/owner-signing-check/` is a temporary SwiftPM package
with product/test module named AIAgentApp/OwnerTests. It copies the **actual unchanged canonical
source, all five new owner-auth sources, existing APIKeyStore.swift, the exact AnyCodable struct
extracted from MessageProtocol.swift**, and existing InMemoryKeychain plus OwnerSigningTests.
It uses Apple's actual CryptoKit, LocalAuthentication and Security frameworks and Swift Testing.
No production adapter is invoked by the tests.

Commands (stable compiler/SDK selected per command, no system setting change):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift test --package-path .build/owner-signing-check
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build -c release --package-path .build/owner-signing-check
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build --package-path ui --scratch-path .build/owner-signing-ui --skip-update
```

- Scoped module debug + tests: exit 0, **14 tests passed** (final green log).
- Scoped module release: exit 0, build complete (final `.build/owner-signing-release.log`).
- Full UI debug attempt: exit 1. Existing `NotesDrawerStyle.swift:170` expression could not be
  type-checked in reasonable time, followed by a compiler stack trace. Full output is
  `.build/owner-signing-ui-build.log`. No full UI test/release success is claimed.
- Initial mixed stable compiler / globally selected beta SDK attempt failed SDK compatibility;
  corrected using per-command DEVELOPER_DIR. `.build/owner-signing-check.log` records the scoped
  debug build. No toolchain settings were changed.
- `git diff --check`: passed. Canonical source and vectors are unchanged.
