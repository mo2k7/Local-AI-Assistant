# 09 · Phase 8: Verifiable owner authentication (Secure Enclave signatures)

Implements D-01 phase 8. Binding: `CLAUDE.md` > `00-architecture.md` > this file. Line references
were checked against `redesign/main` at `d74e315` (backend unchanged since `c4dc0b3`). Phases 0–7
move some of these lines; every reference also names the function or anchor text, which is what to
search for.

---

## 1. Outcome

After this phase:

- Every owner-authenticated decision the backend accepts carries an ECDSA P-256 / SHA-256 signature
  made by a key that lives in this Mac's Secure Enclave (SE) and can only be used after Touch ID or
  the login password (`.userPresence`). The signature covers:
  - the exact JSON-RPC method;
  - the SHA-256 of the canonical form of the request's parameters (§6.1.1);
  - a backend nonce from `owner_auth.challenge` (single use, 60 s, bound to the connection and the
    method);
  - the signing time.
- The owner gets approvals and loosening changes that cannot be forged by:
  - a process that holds only the IPC socket token;
  - a remote client;
  - a replayed message;
  - a UI path that skips the prompt.

  This covers high-risk T0 cards, the computer-use guard owner-auth categories, folder adds and
  widening, permission loosening, rule restore and high-risk plan approval.
- `AI_AGENT_OWNER_AUTH_MODE=signed` is the default. `asserted` (today's trust) needs an explicit
  env opt-in. It is audited at every start and shown in Settings.
- Registration:
  - First run (T12, "How It Asks") and Settings › Privacy › Owner Confirmation register the key, one
    Touch ID each time.
  - An existing install registers with that group's Set Up button, or inline on the first action
    that needs it.
- A lost key (new Mac, erased Mac, deleted keychain item) is recovered with
  `scripts/reset-owner-key.sh`. That needs local admin presence and can't be reached from the agent.

Surfaces that change:
- T05 approval cards: the Touch ID now signs.
- T07 guard cards: identical behaviour; the approving `tool.confirm` gains `owner_auth`.
- T11 Settings: Privacy gains an Owner Confirmation group. In Folders, Tool Permissions and Without
  Asking, the Touch ID now signs.
- T04 Plan Review approve (P5).
- T12 "How It Asks".

**STUB markers removed: none.** No `STUB(Txx)` in `handoff/status/STUBS.md` waits on owner
signatures; the inventory has no R-item for D-01 phase 8. `everyRemainingStubIsBackendBlocked` is
unaffected.

## 2. Scope

**In scope**
- The canonical encoding, plus test vectors shared by Python and Swift.
- The backend:
  - sealed key store `owner_auth.bin` and in-memory challenge store;
  - `SignedOwnerAuth` (verifier and authority);
  - the handlers `owner_auth.status`, `owner_auth.challenge` and `owner_auth.register`;
  - the broadcast `owner_auth.changed`;
  - audit records, rate limits and lockout;
  - reset-request processing;
  - `AI_AGENT_OWNER_AUTH_MODE`.
- Enforcement at every call site that goes through X-4 (§6.2.5), plus the computer-use guard
  owner-auth categories.
- The reset tool and script, and a shell hard-deny of the app's data folder.
- Swift:
  - the SE key, the presence prompt and signing;
  - proof attachment;
  - registration and rotation;
  - call-site changes and the computer-use minimal change;
  - the Settings group and the T12 row.
- Docs:
  - `docs/redesign-protocol.md`;
  - `docs/computer-use-live-protocol.md` (C9 and one example);
  - `docs/computer-use.md`, `.env.example`, `CLAUDE.md` and `AGENTS.md`.

**Out of scope**
- More owner-auth methods than §6.2.5 lists. Any later loosening method joins `OWNER_AUTH_METHODS`
  in its own phase; the coverage test forces it.
- Several active owner keys, or adding a second device. That is a non-goal (00 §1: no multi-user,
  no iOS backend features).
- Hardware attestation that a key is SE-backed. macOS offers none usable here (§8, residual risks).
- Rollback protection for sealed files. It affects every D-09 store equally, so it is not specific
  to P8 (§8).
- Signing from iOS. The iOS slice keeps compiling, but it can't approve owner-auth actions in
  signed mode.
- Computer-use task approval and `request_permission` cards. They carry no owner auth today, so P8
  doesn't change them.

## 3. Preconditions

| Needed | From | Why |
|---|---|---|
| X-1 `SealedDocument`, `SealedLoad`, purpose keys | P0 | `owner_auth.bin`, `owner_auth.reset` |
| X-2 `broadcast_lifecycle` | P0 | `owner_auth.changed` |
| X-3 error helper (`data.reason`) | P0 | every refusal |
| X-4 `OwnerAuthVerifier`, `AssertedOwnerAuth`; all listed call sites already call `verify` | P0, P3, P4 | P8 swaps the adapter |
| X-5 `Clock` | P0 | nonce TTL (monotonic), timestamps (wall) |
| X-7 always-blocked set incl. `config.memory_root.parent` | P0 | the files tool can't touch the store |
| X-9 UI-only reachability test | P0 | `owner_auth.*` added |
| X-10 `docs/redesign-protocol.md` + doc test | P0 | wire examples |
| `IPCApprovalPort._ask` with deadlines | P1 WP for D-02 | WP8.4 edits it |
| `folders.add` / `folders.set_mode` | P3 | covered call sites |
| `permissions.set` / `permissions.reset` / `rules.restore` | P4 | covered call sites |
| `plan.approve` | P5 (optional) | covered automatically once its handler is registered (§6.2.5) |

**Feature gating.**
- The app signs only when `auth.hello` `features` contain all three of `owner_auth.status`,
  `owner_auth.challenge` and `owner_auth.register`.
- Otherwise it keeps today's path: Touch ID, then `owner_authenticated: true`.
- None of the three is added to `requiredBackendFeatures` (`IPCClient.swift:350-375`).

**P0 names this spec uses** (P0 is canonical for X-1…X-10; A-12 and A-13):

| Name | Meaning |
|---|---|
| `agent_host/contracts/ports/owner_auth.py` `OwnerAuthClaim(connection_id, asserted, envelope)`, built only by `OwnerAuthClaim.from_params(connection_id, params)` | Every handler builds it from `str(client.address)` and `request.params`. `asserted` is the raw `owner_authenticated` value; `envelope` is `params["owner_auth"]` when a JSON object. |
| same file `OwnerAuthResult(state, mode, detail, reason, key_fp, message)` with `.verified` and `audit_fields()`; `owner_auth_error_reason(result)` | Returned by `verify`. P8's verifier sets `reason` (`owner_auth_required`, `owner_auth_invalid`, `expired`, `busy`, `store_unavailable`), `key_fp` and `message`. |
| same file `OwnerAuthVerifier.mode` and `.verify(method, params, claim: OwnerAuthClaim)` | D-01 signature, A-12. |
| `agent_host/adapters/ipc/owner_auth_asserted.py` `AssertedOwnerAuth` | X-4. |
| `Clock.wall_ms() -> int`, `Clock.monotonic_ms() -> int` (X-5) | Injected time. |
| `SealedDocument(path, key, aad, max_bytes).load() -> SealedLoad(state, document)`, `.save(mapping)` raising `AdapterError` (X-1) | Sealed I/O. |
| `MemoryStore.purpose_key("owner-auth")` = `hmac(master, b"owner-auth-key:v1")` (D-09) | The store key. |
| `IPCBridge.broadcast_lifecycle(domain, action, payload)` (async, X-2); `owner_auth` is in P0's `BROADCAST_DOMAINS` (requested by P8) | Broadcast. |
| `IPCClient.backendFeatures`, `IPCClient.supports(_:)` (P0 WP0.6) | App gating. |

## 4. Decisions applied

**From 00:**
- **D-01** is the whole phase.
- **D-09:** `owner_auth.bin`, purpose key `owner-auth`, AAD `owner-auth:v1`, explicit
  `schema_version`.
- **D-10:** `owner_auth.changed` is a broadcast event with the global `seq`.
- **D-11:** feature-gated, as above.
- **D-12:** `plan.approve` is covered when the plan is high risk.
- **D-21:** `owner_auth.*` are IPC handlers only.
- **D-22:** registration and reset are audited before the store write; no signature bytes, keys,
  nonces or parameter values are audited.
- **D-23:** wire in `docs/redesign-protocol.md`.
- **D-24:** reasons `owner_auth_required`, `owner_auth_invalid`, `expired`, `busy`,
  `store_unavailable` and `invalid_params`; no new reason.
- **D-07:** the store folder is always blocked, and P8-D15 hardens the shell side.

**Decisions this spec makes:**

| Id | Decision | Rationale |
|---|---|---|
| P8-D1 | Canonical form = a strict subset of RFC 8785 (JCS): lower-case ASCII snake_case keys at every depth; integers within ±(2^53−1) only; no floats; strings emitted as their exact scalars, **never NFC-normalised**; only `"`, `\` and U+0000–U+001F escaped. | One unambiguous byte string with a trivial implementation on both sides. Normalising would let two different paths (`Café` precomposed vs decomposed) share one signature, while the handler acts on the raw string. |
| P8-D2 | Excluded from `params_sha256`, at top level only: `correlation_id`, `owner_auth`, `owner_authenticated`, `previous_owner_auth`. Nothing else. | `correlation_id` is added by transport after signing (`IPCClient.swift:1435`); the other three carry the proof itself. Every other key, unknown ones included, is bound. |
| P8-D3 | ECDSA P-256 with SHA-256 over the canonical payload bytes. The signature is DER, base64 (standard, padded). The public key is SubjectPublicKeyInfo DER, base64. `key_fp` = first 16 bytes of SHA-256(SPKI) as 32 lowercase hex. | CryptoKit and `cryptography` speak these natively. 32 hex stays under `redaction._HEX_TOKEN_PATTERN` (`redaction.py:14`, 64+ hex is redacted), so the fingerprint survives into the audit. |
| P8-D4 | Nonce = `oan-` + base64url(32 random bytes) without padding. Single use, consumed by the first verification attempt (success or failure). 60 s TTL on the monotonic clock. Bound to the issuing connection and to the method named at issue. `issued_at_ms` may differ from the nonce's wall issue time by ±30 s. | The brief's 60 s, made precise. Consuming on failure prevents retries against one nonce. Skew only matters for wall-clock steps between two processes on one Mac. |
| P8-D5 | The key is generated with CryptoKit `SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl:)`, using an access control from `SecAccessControlCreateWithFlags(…WhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence])`. Its SE-wrapped `dataRepresentation` goes in the **legacy** keychain. A permanent `SecKeyCreateRandomKey(kSecAttrTokenIDSecureEnclave)` item is **not** used. | A permanent SE key lives in the data-protection keychain. That needs a `keychain-access-groups` entitlement this self-signed app doesn't have; it fails with `errSecMissingEntitlement`, as documented at `APIKeyStore.swift:58-63`. CryptoKit makes the same SE key with the same access control and hands back a blob only this Mac's SE can use. WP8.5 step 1 proves this on hardware before anything else. |
| P8-D6 | Presence: a fresh `LAContext` per attempt, with `touchIDAuthenticationAllowableReuseDuration = 0`. Then `evaluateAccessControl(acl, operation: .useKeySign, localizedReason:)`, which is the one system prompt. Then fetch the challenge, make **exactly one** signature (two for rotation, both over the same payload), and `invalidate()` at once. | One prompt authorises one request, with no reuse window. Fetching the challenge after the prompt means the owner's reading time can't expire the nonce. |
| P8-D7 | **No software keys.** A Mac without an SE (`SecureEnclave.isAvailable == false`: the 2019 iMac without T2, virtual machines) can't register. The owner there uses the explicit `AI_AGENT_OWNER_AUTH_MODE=asserted` opt-in. | The legacy keychain can't enforce `.userPresence`, so a software key would be gated by the app process only: the same trust root as asserted. The backend also can't tell key kinds apart, so a weaker kind would be self-reported. One key path is simpler to audit. Macs **with** an SE but no Touch ID sensor (Mac mini, Studio or Pro without a Touch ID keyboard, or a closed laptop) need nothing special: `.userPresence` asks for the login password. |
| P8-D8 | One active owner key per backend. Rotation needs a signature by the current key. Copies of the app on one Mac share the one keychain item. Every other client (iOS, a second Mac) can't sign. | Matches the single-owner model; no device enrolment protocol. |
| P8-D9 | Missing `owner_auth.bin` means `unregistered`: trust on first use (TOFU) is allowed, and every owner-auth request is refused until registration. Damaged means fail closed, with recovery only through the reset tool. The reset tool writes a **sealed reset request**; the **backend** applies it. | The backend stays the only writer of the audit chain (`audit_logger.py:189-209` keeps the chain head in memory) and of the store. The request needs the master key from the Keychain, which the agent's sandbox can't reach. |
| P8-D10 | `files.undo` is **not** owner-authenticated. | See §6.2.5. Undo only reverses host-recorded agent operations: in the current write roots (D-05), fingerprint-checked, trash-only, with an undoable effect. It widens nothing. |
| P8-D11 | Signed mode, refused owner auth on an approving `tool.confirm`: a T0 card **stays pending**, so the owner can retry with a fresh prompt. A guard card also stays pending, until its own 60 s timer. Computer-use behaviour is unchanged. Deny never needs a signature. | A failed authentication must not approve, and must not burn the owner's chance to answer. Computer use keeps its exact semantics. |
| P8-D12 | Computer-use minimal change. Backend: an optional `on_owner_auth` hook on `IPCGuardPrompt` and one check in `handle_tool_confirm`. App: one call site in `LiveOverlayModel.guardChoice` passes the exact `tool.confirm` params to a request-bound authenticator. `IPCClient.sendRPC` attaches the proof. The real-click gate, `ShellApprovalLatch`, `onGuard`, the handoff and `LiveComputerIPC` are untouched. | The computer-use code is sensitive (CLAUDE.md). |
| P8-D13 | Limits: ≤ 8 outstanding nonces per connection; ≤ 30 challenges per rolling 60 s per connection; ≤ 256 outstanding overall. Expired nonces are remembered for 5 min (for the `expired` reason). After 5 `owner_auth_invalid` on one connection within 10 min, that connection gets no challenges for the rest of the window. | Bounded memory. A brute-force attempt is pointless but noisy; the lockout caps audit volume. |
| P8-D14 | Signed mode ignores `owner_authenticated`. Asserted mode ignores `owner_auth`. The app sends both when it can. | Lets the app work in either mode with one code path. |
| P8-D15 | The app's data folder (`~/Library/Application Support/AIAgent`) joins `hardDeniedWrites` of every shell profile, so even an exactly named, owner-approved grant can't write there. | Defense in depth for D-07. Today an exactly named protected path can be re-allowed alone (`ShellGrantProtectionTests.anExactlyNamedProtectedPathIsStillReallowedAlone`). |
| P8-D16 | `rules.restore` needs owner auth in signed mode. | It re-adds an allow rule, which is a loosening (00 §1: "every new owner-facing loosening"). If P4 shipped it without the port, WP8.4 adds the call and WP8.6 the Touch ID. |
| P8-D17 | `owner_auth.register` `origin` (`first_run`, `settings`, `inline`) is display and audit information only. It is signed, but it is not trusted for any decision. | The backend can't know where the app was. |
| P8-D18 | The backend computes the canonical digest from the **decoded** JSON values, never from raw bytes. | Transport escaping (`\/`, `é`) can't change the digest. |

## 5. Current code (verified)

| Where | What it does today |
|---|---|
| `agent_host/core/handlers/infrastructure.py:679-749` `handle_tool_confirm` | Checks `request_id` and the `approved` bool. Looks up `_pending_tool_confirmations`. Refuses another client (`owner_client_id != client.address`, 707-716). Validates the guard `scope` (719-730). For `approval-…` ids, stores `(decision, owner_authenticated is True)` in `_approval_responses` (734-748). Then resolves the future. |
| `infrastructure.py:207` | `self._computer_guard_scopes: dict[str, str] = {}`. |
| `infrastructure.py:1008-1024` `_computer_register_guard` / `_computer_unregister_guard` | Put the guard future in `_pending_tool_confirmations` with the session's client as owner; refuse after a stop. |
| `infrastructure.py:1194-1200` | Builds `IPCGuardPrompt(outbox, register=…, unregister=…, scope_of=…, timeout_s=…)`. |
| `infrastructure.py:1272-1286` `_deny_session_approvals` | Denies and drops every pending guard card. |
| `infrastructure.py:1586` `handle_client_disconnect` | Stops computer use, denies task approvals, cancels the client's requests. |
| `agent_host/adapters/ipc_approval.py:48-80` `IPCApprovalPort._ask` | Mints `approval-<uuid>`, registers the future, sends the PENDING card with `requires_owner_auth`, waits, pops the answer. |
| `ipc_approval.py:83-95` `_decide` | `requires_owner_auth and not owner_authenticated` → deny. |
| `agent_host/contracts/types/approval.py:19-33` | `ApprovalRequest.requires_owner_auth` ("Touch ID or the login password"). |
| `agent_host/computer_use/guard.py:85-91` `OWNER_AUTH_CATEGORIES` | shell, credential, purchase, delete, permission, settings **and unknown**. |
| `agent_host/computer_use/live_ipc.py:338-453` `IPCGuardPrompt` | Sends `ui.guard` with `owner_auth: category in OWNER_AUTH_CATEGORIES` (409). The 60 s timer covers delivery. `scope_of` maps the answer. The backend never checks owner auth for guards; the app enforces it (protocol C9). |
| `agent_host/ipc/server.py:107-135` `ClientConnection` | `address` = `client-<n>-<8 hex>`, unique per connection (minted at 506). Used as the connection identity everywhere. |
| `server.py:288-299` `_auth_feature_list` | `features` = base set ∪ registered handler names. |
| `server.py:652-748` `_handle_auth_hello` | Token check, protocol check, rotation token. No per-request auth afterwards. |
| `server.py:64-102, 208-211` | Per-client sliding window, 30 requests / 10 s (`AI_AGENT_IPC_RATE_LIMIT`, `_WINDOW`). |
| `agent_host/main.py:438` | `confirmation_timeout_seconds = 60.0` (P1 makes it 120 s). |
| `main.py:516-518` | `build_approval_wiring(...)`. |
| `main.py:588-620` | `InfrastructureHandlers(...)` construction. |
| `main.py:685` | `server.set_disconnect_handler(infra.handle_client_disconnect)`. |
| `main.py:788-834` | Handler registration. `main.py` is 1,395 lines; `test_main_py_line_count_under_threshold` caps it at 1,500. |
| `agent_host/composition.py:109-123` `build_approval_wiring` | Builds `IPCApprovalPort` and the answer table. |
| `agent_host/memory/keychain.py:12,54-75,101-118` | Master key: generic password `ai-agent-memory-master-key-v1` / `default-user` via `/usr/bin/security`. `_load_from_keychain()` reads only; `get_or_create_master_key()` creates. |
| `agent_host/memory/store.py:491-496` `shell_allow_key` | The purpose-key pattern `hmac(master, b"shell-allow-key:v1")`. |
| `agent_host/audit_logger.py:153-216` `log_event` | Redacts data (`redact_value`), chains `prev_hash` in memory under a thread lock, appends, and raises `AuditLogError` on failure. |
| `agent_host/redaction.py:9-15` | Keys matching `token`, `secret`, `password` and similar are redacted, as are 64+ hex and 64+ base64 runs. |
| `agent_host/tools/decrypt_audit.py` | Precedent for a CLI tool that uses the master key (`python -m agent_host.tools.…`). |
| `agent_host/config.py:46-48,210-211` | `memory_root` defaults to `~/Library/Application Support/AIAgent/memory`; `AI_AGENT_MEMORY_ROOT` overrides it. |
| `tests/conftest.py:33,114-123,173-175` | Scrubs `AI_AGENT_*`, points stores at temp dirs, stubs `_load_from_keychain`. |
| `ui/AIAgentUI/Services/ComputerUse/Live/OwnerAuthentication.swift:16-91` | `OwnerAuthenticating`, `LAContextBox`, `LAOwnerAuthenticator`: a fresh `LAContext`, reuse 0, `.deviceOwnerAuthentication`, stale replies dropped. **Unchanged by P8.** |
| `ui/AIAgentUI/Views/ComputerUse/Live/LiveOverlayModel.swift:682,684` | `var ownerAuth: OwnerAuthenticating = LAOwnerAuthenticator()`, `var shellLatch = .shared`. |
| `LiveOverlayModel.swift:1765-1818` `guardChoice` | Armed card plus a real click (`takeRealClick(armedCard: true)`), then `ownerAuth.authenticate(reason:)` when `card.ownerAuthRequired`. |
| `LiveOverlayModel.swift:1864-1894` `ownerAuthFinished` | Rechecks that the card is still live and armed, latches `run_shell` (`shellLatch.approve(command, rights:, scope: .once, token:)`), then `onGuard?(id, true, scope)`. |
| `ui/AIAgentUI/Services/ComputerUse/LiveSessionGlue.swift:340-348` | `onGuard` → `beginHandoff` → `agent.resolveGuard`. |
| `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift:295-304` `resolveGuard` | `ipc.confirmToolExecution(requestId:approved:scope:)` with `try?`. |
| `ui/AIAgentUI/IPC/IPCClient.swift:909-919` `confirmApproval` | `{request_id, approved, decision, owner_authenticated}`. |
| `IPCClient.swift:1095-1108` | The `auth.hello` result: features checked against `requiredBackendFeatures`; `isAuthenticatedTransport = true`. |
| `IPCClient.swift:539,1127,1144` | `isAuthenticatedTransport = false` (disconnect paths). |
| `IPCClient.swift:1429-1442` `sendRPC` | Adds `correlation_id` when absent and sends. |
| `IPCClient.swift:1628-1637` | `confirmToolExecution` / `toolConfirmParams(requestId:approved:scope:)`. |
| `ui/AIAgentUI/Views/Components/Redesign/TouchIDGate.swift:74-108` `TouchIDGateModel.perform` | Runs `authenticator.authenticate(reason:)` and then the action. |
| `ui/AIAgentUI/Views/Approval/ApprovalCardModel.swift:51-78` | `ApprovalOwnerAuthenticating`; `ApprovalOwnerAuthenticators.live()` returns `LAOwnerAuthenticator()` on macOS. |
| `ApprovalCardModel.swift:336-364, 407-421` | `choose`: auth when `requiresOwnerAuth \|\| risk == .high` (C1). A failure sends deny. |
| `ui/AIAgentUI/Security/APIKeyStore.swift:24-48` | `KeychainItemOperations` seam and `SecItemKeychain`. Legacy keychain only. |
| `ui/Tests/AIAgentUITests/SecurityTests/InMemoryKeychain.swift` | The in-memory fake. |
| `ui/Tests/AIAgentUITests/SecurityTests/APIKeyStoreFileKeychainTests.swift:21-22` | `AIAGENT_UI_KEYCHAIN_TESTS=1` gate with a temporary file keychain. |
| `ui/AIAgentUI/Services/Shell/SandboxProfile.swift:52-59, 202-323` | `defaultDeniedWrites` includes `~/Library`. `hardDeniedWrites` is denied last (322). `(deny mach-lookup)` with an allowlist, so securityd is unreachable (342-353). |
| `ui/AIAgentUI/Services/Shell/ShellSession.swift:432-442` | `profileMaker`: `hardDeniedWrites: [control]`. |
| `ui/AIAgentUI/State/AppState.swift:3150-3187` `handleSystemEvent` | Lifecycle `switch event.domain`. |
| `ui/AIAgentUI/Views/Settings/PrivacySettingsPane.swift:136-142` | The pane's section list. |
| `ui/AIAgentUI/Views/Onboarding/OnboardingModel.swift:26-71` | Steps; `.asks` = "How it asks". |

## 6. Design

### 6.1 Contracts (Ring 0, stdlib only)

#### 6.1.1 Canonical encoding — `agent_host/contracts/types/owner_auth_canonical.py` (new)

```python
"""Canonical JSON and the signing payload for owner signatures (D-01 phase 8).

Stdlib only (Ring 0). The Swift twin is
ui/AIAgentUI/Security/OwnerAuth/OwnerAuthCanonical.swift; tests/fixtures/owner_auth/vectors.json
pins both. Rules (a strict subset of RFC 8785):

- object keys match ``[a-z][a-z0-9_]{0,63}`` at every depth, so sorting is plain byte order;
- integers only, |n| <= 2**53 - 1; true, false, null; no floats (1.0 and 1e3 included), no NaN;
- strings are the exact Unicode scalars, UTF-8, NEVER normalised (no NFC). Escaped: '"' and
  '\\', U+0008 \\b, U+000C \\f, U+000A \\n, U+000D \\r, U+0009 \\t, other U+0000..U+001F as
  \\u00xx (lowercase hex). Everything else literal (U+007F, U+2028, '/', non-ASCII). Lone
  surrogates are refused;
- no whitespace; depth <= 8; <= 1,000 items per array; <= 64 keys per object; <= 65,536 bytes.
"""

from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Mapping
from typing import Any

SIGNATURE_VERSION = 1
#: Top-level request keys that are never signed (P8-D2). Nothing else is excluded.
EXCLUDED_PARAM_KEYS: frozenset[str] = frozenset(
    {"correlation_id", "owner_auth", "owner_authenticated", "previous_owner_auth"}
)
MAX_CANONICAL_BYTES = 65_536
MAX_DEPTH = 8
MAX_ARRAY_ITEMS = 1_000
MAX_OBJECT_KEYS = 64
MAX_SAFE_INTEGER = 2**53 - 1
_KEY = re.compile(r"[a-z][a-z0-9_]{0,63}")


class CanonicalError(ValueError):
    """The value has no canonical form, so the request can't be bound to a signature."""


def _check(value: Any, depth: int) -> None:
    if depth > MAX_DEPTH:
        raise CanonicalError("nested too deeply")
    if value is None or isinstance(value, (bool, str)):  # bool before int: bool is an int
        return
    if isinstance(value, int):
        if abs(value) > MAX_SAFE_INTEGER:
            raise CanonicalError("integer out of range")
        return
    if isinstance(value, list):
        if len(value) > MAX_ARRAY_ITEMS:
            raise CanonicalError("too many array items")
        for item in value:
            _check(item, depth + 1)
        return
    if isinstance(value, dict):
        if len(value) > MAX_OBJECT_KEYS:
            raise CanonicalError("too many keys")
        for key, item in value.items():
            if not isinstance(key, str) or _KEY.fullmatch(key) is None:
                raise CanonicalError("keys must be lower-case ASCII snake_case")
            _check(item, depth + 1)
        return
    raise CanonicalError(f"unsupported type {type(value).__name__}")  # float, tuple, bytes …


def canonical_json(value: Any) -> bytes:
    """The canonical UTF-8 bytes of ``value`` (decoded JSON values, never raw text: P8-D18)."""
    _check(value, 0)
    text = json.dumps(
        value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False
    )
    try:
        data = text.encode("utf-8")  # strict: a lone surrogate raises
    except UnicodeEncodeError as exc:
        raise CanonicalError("lone surrogate") from exc
    if len(data) > MAX_CANONICAL_BYTES:
        raise CanonicalError("too large")
    return data


def signed_params(params: Mapping[str, Any]) -> dict[str, Any]:
    """``params`` without the four excluded top-level keys."""
    return {key: value for key, value in params.items() if key not in EXCLUDED_PARAM_KEYS}


def params_sha256(params: Mapping[str, Any]) -> str:
    """Lowercase hex SHA-256 of the canonical signed params."""
    return hashlib.sha256(canonical_json(signed_params(params))).hexdigest()


def signing_payload(*, method: str, params_digest: str, nonce: str, issued_at_ms: int) -> bytes:
    """The exact bytes the owner key signs (and the backend verifies)."""
    return canonical_json(
        {
            "v": SIGNATURE_VERSION,
            "method": method,
            "params_sha256": params_digest,
            "nonce": nonce,
            "issued_at_ms": issued_at_ms,
        }
    )


def key_fingerprint(spki_der: bytes) -> str:
    """32 lowercase hex: the first 16 bytes of SHA-256(SubjectPublicKeyInfo DER) (P8-D3)."""
    return hashlib.sha256(spki_der).hexdigest()[:32]
```

Python's `json.dumps(..., ensure_ascii=False)` already emits exactly the escapes listed in the
docstring (verified with `cryptography` 46.0.4 / Python 3.13). The canonical payload of the guard
example in §7 is, byte for byte:

```text
{"issued_at_ms":1761223325000,"method":"tool.confirm","nonce":"oan-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","params_sha256":"d7380ff11a6ccc2c741a31c671d54528afb6a9b3d49f2dd2cf53380cdffc5403","v":1}
```

**Test vectors: `tests/fixtures/owner_auth/vectors.json` (new).** One file read by
`tests/unit/test_owner_auth_canonical.py` and by Swift `OwnerAuthCanonicalTests.swift`, which finds
it through `#filePath` as `GrantRulesFixtureTests.swift` does.

| Top-level key | Shape | Both sides assert |
|---|---|---|
| `canonical[]` | `{name, input_json, canonical_utf8_hex, sha256}` | Parse `input_json` with the platform's JSON parser, then the canonical bytes equal `canonical_utf8_hex` and their SHA-256 equals `sha256`. |
| `rejected[]` | `{name, input_json}` | A parse failure or `CanonicalError` / `Failure`. Never bytes. |
| `params[]` | `{name, params_json, params_sha256}` | Excluded keys are dropped before hashing. |
| `payloads[]` | `{name, method, params_json, nonce, issued_at_ms, payload_utf8}` | The `signing_payload` bytes equal `payload_utf8`. |
| `signatures` | `{comment, private_scalar_hex, public_key_spki_b64, key_fp, cases[]: {name, payload_name, sig_der_b64, valid, signed_by: "python"\|"swift"\|"tampered"}}` | Each side verifies every case with its own library and gets `valid`. |

Required cases, at minimum (names are exact):
- **canonical:** `sorted_keys` (`{"b":1,"a":[true,null,"x"],"n":-42}` → `{"a":[true,null,"x"],"b":1,"n":-42}`, sha256 `710e626b…b56a6`), `escapes`, `nfc_is_not_applied` (`Café` stays `43 61 66 65 cc 81`), `max_safe_integer`, `nested_object`, `empty_object`.
- **rejected:** `float`, `float_integral` (`1.0`), `exponent` (`1e3`), `uppercase_key`, `non_ascii_key`, `leading_underscore_key`, `lone_surrogate` (`"\ud800"`), `integer_too_large` (`9007199254740992`), `too_deep` (depth 9).
- **params:** `t0_card` (shows `owner_authenticated` and `correlation_id` dropped), `guard_once`, `folders_add`, `register_tofu`.
- **payloads:** the four `params` cases with the §7 nonces.
- **signatures:**
  - `python_signed_guard` and `swift_signed_guard`, both valid;
  - `tampered_payload`, `wrong_key`, `raw_rs_not_der` and `high_s_variant`.
  - `high_s_variant` is valid: P8 doesn't need low-S because nonces are single use.

The signing key is the RFC 6979 A.2.5 test key (scalar `c9afa9d8…120f6721`), **marked TEST ONLY in
`comment`**. `scripts/owner_auth_vectors.py` (new, dev-only) regenerates the
`python_signed_*` cases. The `swift_signed_*` cases are pasted from the output of
`AIAGENT_UI_RECORD_OWNER_AUTH_VECTORS=1 swift test --filter OwnerAuthCanonicalTests/recordSwiftSignature`,
which prints and never writes. The script refuses to change `canonical`, `rejected`, `params` or
`payloads`, because those are the contract.

#### 6.1.2 Types — `agent_host/contracts/types/owner_auth.py` (new in P8)

`OwnerAuthMode`, `OwnerAuthClaim`, `OwnerAuthResult` and `owner_auth_error_reason` stay in P0's
`contracts/ports/owner_auth.py` (X-4, A-12) and are imported from there; this file holds
everything P8 adds. The two P0 classes are repeated below only to show the fields P8 relies on;
do not define them twice.

```python
# OwnerAuthMode is P0's (contracts/ports/owner_auth.py).
OwnerAuthFailure = Literal[
    "owner_auth_required", "owner_auth_invalid", "expired", "busy", "store_unavailable"
]
OwnerKeyStateName = Literal["unregistered", "registered", "damaged"]
KeyKind = Literal["secure_enclave"]
RegistrationOrigin = Literal["first_run", "settings", "inline"]
RegistrationVia = Literal["tofu", "rotation"]

#: Every method whose handler may call OwnerAuthVerifier.verify (§6.2.5). The coverage test
#: (tests/unit/test_owner_auth_call_sites.py) keeps this set and the code in step.
OWNER_AUTH_METHODS: frozenset[str] = frozenset(
    {
        "tool.confirm",        # T0 cards with requires_owner_auth; CU guard owner-auth categories
        "folders.add",         # P3, always
        "folders.set_mode",    # P3, readOnly -> readWrite
        "permissions.set",     # P4, loosening
        "permissions.reset",   # P4, when any action would loosen
        "rules.update",        # P4, a longer remove_if_unused window (P4-D11)
        "rules.restore",       # P4 (P8-D16, A-11)
        "plan.approve",        # P5 (D-12), high-risk plans
        "owner_auth.register", # P8, proof of possession (+ previous key on rotation)
    }
)
NONCE_RE = r"oan-[A-Za-z0-9_-]{43}"
KEY_FP_RE = r"[0-9a-f]{32}"
SIGNATURE_DER_MAX_BYTES = 72
CHALLENGE_TTL_MS = 60_000
CLOCK_SKEW_MS = 30_000


# P0 (contracts/ports/owner_auth.py, X-4 / A-12) — shown for reference, defined there only:
#   OwnerAuthClaim(connection_id: str, asserted: object | None,
#                  envelope: Mapping[str, object] | None = None), .from_params(connection_id, params)
#   OwnerAuthResult(state: "verified" | "absent" | "invalid", mode: OwnerAuthMode, detail: str = "",
#                   reason: ErrorReason | None = None, key_fp: str | None = None,
#                   message: str = ""), .verified, .audit_fields()
#   owner_auth_error_reason(result) -> ErrorReason | None   (result.reason wins when set)
# SignedOwnerAuth returns OwnerAuthResult("verified", "signed", key_fp=fp) on success and
# OwnerAuthResult("absent" | "invalid", "signed", reason=<OwnerAuthFailure>, message=…) on failure.


@dataclass(frozen=True)
class OwnerAuthEnvelope:
    """A parsed ``owner_auth`` object (§7.4). ``parse`` raises EnvelopeError on any deviation."""

    v: int
    nonce: str
    issued_at_ms: int
    key_fp: str
    sig_der: bytes

    @classmethod
    def parse(cls, raw: Mapping[str, Any]) -> "OwnerAuthEnvelope":
        """Exactly the keys v, nonce, issued_at_ms, key_fp, sig. v == 1; nonce matches
        NONCE_RE; issued_at_ms an int (not bool), 0 <= n <= MAX_SAFE_INTEGER; key_fp matches
        KEY_FP_RE; sig standard base64 with padding (base64.b64decode(validate=True)),
        8..SIGNATURE_DER_MAX_BYTES bytes after decoding."""


class EnvelopeError(ValueError):
    """A malformed owner_auth object."""


@dataclass(frozen=True)
class OwnerKeyInfo:
    fp: str
    spki_der: bytes
    kind: KeyKind
    registered_at_ms: int
    via: RegistrationVia
    origin: RegistrationOrigin


@dataclass(frozen=True)
class OwnerAuthStatus:
    state: OwnerKeyStateName
    key: OwnerKeyInfo | None              # set iff state == "registered"
    generation: int                       # 0 when no record exists
    last_reset_at_ms: int | None
    damaged_reason: str | None = None     # "unreadable" | "tampered" | "unsafe_file" | "newer_schema"


@dataclass(frozen=True)
class OwnerAuthChallenge:
    nonce: str
    method: str
    issued_at_ms: int                     # wall
    expires_at_ms: int                    # wall, issued_at_ms + CHALLENGE_TTL_MS
    ttl_ms: int
    key_fp: str | None                    # the registered key, None when unregistered


@dataclass(frozen=True)
class PreparedRegistration:
    """Checked and ready; nothing is written until commit_registration (audit goes between)."""

    key: OwnerKeyInfo
    previous_fp: str | None
    generation: int                       # the generation the record will have
    connection_id: str
    based_on_generation: int              # commit refuses if the store moved meanwhile


class OwnerAuthRefused(Exception):
    """A refusal with a D-24 reason (OwnerAuthFailure or "invalid_params")."""

    def __init__(self, reason: str, message: str, *, state: OwnerKeyStateName | None = None) -> None:
        super().__init__(message)
        self.reason = reason
        self.message = message
        self.state = state
```

#### 6.1.3 Ports — `agent_host/contracts/ports/owner_auth.py`

`OwnerAuthVerifier` (X-4, P0) exposes these members (P0 WP0.5, A-12); P8 adds nothing to it:

```python
class OwnerAuthVerifier(Protocol):
    @property
    def mode(self) -> OwnerAuthMode: ...

    def verify(
        self, method: str, params: Mapping[str, Any], claim: OwnerAuthClaim
    ) -> OwnerAuthResult:
        """Synchronous. Never raises: every failure is a result with a reason."""
        ...
```

P8 adds:

```python
class OwnerAuthAuthority(Protocol):
    """Registration, challenges and status. Exists in both modes (status and registration work
    while the backend runs asserted, so the owner can register ahead of the switch)."""

    def status(self) -> OwnerAuthStatus: ...

    def issue_challenge(self, connection_id: str, method: str) -> OwnerAuthChallenge:
        """Raises OwnerAuthRefused("invalid_params" | "owner_auth_required" | "busy" |
        "store_unavailable")."""
        ...

    def prepare_registration(
        self, connection_id: str, params: Mapping[str, Any]
    ) -> PreparedRegistration | None:
        """None = this exact key is already registered (idempotent). Raises OwnerAuthRefused."""
        ...

    def commit_registration(self, prepared: PreparedRegistration) -> OwnerAuthStatus:
        """Raises OwnerAuthRefused("store_unavailable") when the write fails or the store moved."""
        ...

    def verify_signature(
        self, method: str, params: Mapping[str, Any], claim: OwnerAuthClaim
    ) -> OwnerAuthResult:
        """The signed check whatever the configured mode (used by verify in signed mode)."""
        ...

    def forget_connection(self, connection_id: str) -> None: ...
```

### 6.2 Core (Ring 1)

#### 6.2.1 `agent_host/core/use_cases/manage_owner_auth.py` (new)

```python
class OwnerAuthHandlers:
    def __init__(
        self,
        *,
        authority: OwnerAuthAuthority,
        mode: OwnerAuthMode,
        audit: AuditPort,
    ) -> None: ...

    async def handle_status(self, request: Any, client: Any) -> None: ...
    async def handle_challenge(self, request: Any, client: Any) -> None: ...
    async def handle_register(self, request: Any, client: Any) -> None: ...


def status_payload(status: OwnerAuthStatus, mode: OwnerAuthMode) -> dict[str, object]:
    """The JSON object of §7.1, also used by the owner_auth.changed broadcast."""
```

Each handler replies with `ResultMessage.create(request.id, json.dumps(payload))` and then
`StatusUpdate.complete(request.id)`, the shape used by every existing handler (BACKEND.md §0.1).
Refusals use the X-3 helper with `data = {"reason": r, "owner_auth_state": s, "mode": mode}`.

**`handle_status`:** `status_payload(authority.status(), mode)`. Never refuses. Note that
`status()` applies a pending reset first (§6.3.3).

**`handle_challenge`:**
1. `method = params.get("method")`. If it is not a `str` in `OWNER_AUTH_METHODS`, refuse
   `invalid_params`.
2. `authority.issue_challenge(client.address, method)` maps `OwnerAuthRefused` to its reason.
3. Reply with §7.2. No audit: issuing a nonce changes no state; a debug log line is enough.

**`handle_register`** (TOFU and rotation; audit before the write, D-22):
1. `prepared = authority.prepare_registration(client.address, request.params)`.
   `OwnerAuthRefused` → refuse with its reason. All checks are in §6.3.3; nothing is written yet.
2. If `prepared is None`: the same key is already registered. Reply with the current status and
   `"unchanged": true`. Nothing is audited.
3. `audit.log_event("owner_key_registered", {"key_fp", "previous_fp", "via", "origin",
   "generation", "connection_id"})`. An exception means refuse `store_unavailable`; nothing is
   written.
4. `status = authority.commit_registration(prepared)`. On `OwnerAuthRefused`, first make a
   best-effort `audit.log_event("owner_key_register_failed", {"key_fp", "error": <class name>})`,
   then refuse `store_unavailable`.
5. Reply `status_payload(status, mode)` with `"unchanged": false`. The broadcast is sent by the
   authority's `on_change` (§6.3.3).

#### 6.2.2 `tool.confirm` for T0 cards (replaces the P0/P1 block at `infrastructure.py:732-748`)

`IPCApprovalPort` shares one more table with the handler: `owner_auth_requirements: dict[str,
bool]` (approval id → `ApprovalRequest.requires_owner_auth`), §6.3.5.

```python
approval_responses = getattr(self, "_approval_responses", None)
if approval_responses is not None and target_request_id.startswith("approval-"):
    decision = request.params.get("decision", "once" if approved_value else "deny")
    if decision not in ("once", "always", "deny"):
        ...  # unchanged refusal
    requires = getattr(self, "_approval_owner_auth", {}).get(target_request_id, False)
    owner_ok = False
    if approved_value is True and decision != "deny" and requires:
        verifier = getattr(self, "_owner_auth_verifier", None)   # injected (X-4)
        if verifier is not None:                                  # None: never approves (owner_ok stays False)
            result = verifier.verify(
                "tool.confirm", request.params,
                OwnerAuthClaim.from_params(str(client.address), request.params),
            )
            if not result.verified and verifier.mode == "signed":
                await self._send_owner_auth_refusal(request, client, result)   # card stays pending
                return
            owner_ok = result.verified
    elif not requires:
        # display/audit only; read through the claim, never the raw param (P0 TestOwnerAuthBoundary)
        owner_ok = OwnerAuthClaim.from_params(str(client.address), request.params).asserted is True
    if not pending_future.done():
        approval_responses[target_request_id] = (str(decision), owner_ok)
```

- **Asserted mode** keeps today's behaviour: a missing boolean on a required card resolves as deny
  through `_decide`.
- **Signed mode** refuses the `tool.confirm`. The card stays pending until its deadline, and the
  owner can answer again (P8-D11).
- `_send_owner_auth_refusal(request, client, result)` (new, private) sends the X-3 error
  (`reason_error`) with `owner_auth_error_reason(result)`, `result.message` and
  `extra={"owner_auth_state": …, "mode": …}`, then `StatusUpdate.complete`.

#### 6.2.3 `tool.confirm` for computer-use guards (new block, after the scope check at `infrastructure.py:719-730`)

```python
if target_request_id in guard_scopes and approved_value is True:
    verifier = getattr(self, "_owner_auth_verifier", None)
    needs = target_request_id in getattr(self, "_computer_guard_owner_auth", ())
    if needs and verifier is not None and verifier.mode == "signed":
        result = verifier.verify(
            "tool.confirm", request.params,
            OwnerAuthClaim.from_params(str(client.address), request.params),
        )
        if not result.verified:
            await self._send_owner_auth_refusal(request, client, result)  # guard stays pending
            return
```

What the block depends on:
- `self._computer_guard_owner_auth: set[str]` is filled by `IPCGuardPrompt`'s new `on_owner_auth`
  hook (§6.3.6) before the card is sent.
- It is cleared in `_computer_unregister_guard` and `_deny_session_approvals`.
- The order is unchanged: the owner check, then the scope check, then (new) owner auth, then the
  existing `guard_scopes[...] = scope` and `set_result`.

`test_tool_confirm_checks_the_owner_before_the_scope` (`tests/unit/test_cu_live_ipc.py:953`)
stays green: another client is refused before anything else.

The `getattr` defaults keep the existing `InfrastructureHandlers.__new__` test harnesses working
(`tests/unit/test_permission_grants.py:108-113`). Production always injects the verifier;
`test_owner_auth_call_sites.py::test_infrastructure_receives_owner_auth_verifier` builds the real
composition and asserts that `infra._owner_auth_verifier` is the composed verifier. In signed mode,
`.mode == "signed"`.

#### 6.2.4 Disconnect

At the end of `handle_client_disconnect` (`infrastructure.py:1586`), add:

```python
forget = getattr(self._owner_auth_authority, "forget_connection", None)
if callable(forget):
    forget(address)
```

`InfrastructureHandlers.__init__` gains the keywords `owner_auth_verifier`,
`owner_auth_authority` and `approval_owner_auth`. P0 may already have added the first; then only
the other two are new.

#### 6.2.5 Coverage: every call site

**Covered methods:**

| Method | Needs owner auth when | Handler | Signed params (after the excluded keys) | Refusal |
|---|---|---|---|---|
| `tool.confirm` (T0, `approval-…`) | `approved` and `decision ∈ {once, always}` and the card's `requires_owner_auth` | `infrastructure.handle_tool_confirm` (§6.2.2) | `approved`, `decision`, `request_id` | error; card pending |
| `tool.confirm` (guard) | `approved` and category ∈ `OWNER_AUTH_CATEGORIES` (`guard.py:85-91`: shell, credential, purchase, delete, permission, settings, unknown) | same (§6.2.3) | `approved`, `request_id`, `scope` | error; guard pending until its timer |
| `folders.add` | always | P3 `core/use_cases/manage_folders.py` | `mode`, `path` (+ any other key P3 sends) | error; nothing changes |
| `folders.set_mode` | `readOnly → readWrite` | P3, same file | `mode`, `path` | same |
| `permissions.set` | the new level is looser | P4 `core/use_cases/manage_permissions.py` | `action_id`, `level`, `expected_version` when sent | same |
| `permissions.reset` | any action would loosen | P4, same file | `tool_id` | same |
| `rules.update` | the new `remove_if_unused` window is longer (P4-D11) | P4 `core/use_cases/manage_rules.py` | `rule_id`, `remove_if_unused`, `expected_version` when sent | same |
| `rules.restore` | always (P8-D16, A-11) | P4 `core/use_cases/manage_rules.py` | `restore_token` | same. The handler verifies **before** it consumes the token, so the owner can retry within its 30 s |
| `plan.approve` | the plan is high risk (delete or overwrite, D-12) | P5 | `digest`, `plan_id` (+ `session_id` when sent) | same; no pre-approval is recorded |
| `owner_auth.register` | always | P8 §6.2.1 | `key_kind`, `origin`, `public_key` | error |

**Not covered, with the reason:**

| Method | Why it is not covered |
|---|---|
| `files.undo` (P2) | P8-D10. Undo reverses only host-recorded agent operations. The current **write** roots are re-checked at undo time (D-05). The 24 h fingerprint must match exactly. It never unlinks (Trash), and its own effect is reversible (put-back). It can't widen access or touch anything the task didn't create or move. Today it needs no card (C9, R5). The worst a token holder can do with it is put the agent's own changes back, recoverably, inside the current write roots. That doesn't justify a Touch ID prompt on every undo. |
| `folders.remove`, `rules.remove`, tightening `permissions.set` | Tightenings (C14). |
| `history.delete_all`, `privacy.set` (P6) | Not loosenings (D-17, P6-D17). `history.delete_all` requires only the literal `confirm: "delete_all_history"`. |
| `shell.rerun` (P6) | Its forced fresh card is a T0 card, covered when high risk. |
| `computer_use` task approval, `request_permission` | No owner auth today. 00 limits computer-use changes to D-12 and D-01. |
| `computer.control` / `computer.steer` / `computer.feedback` | Real-click and owner-input rules, unchanged. |

**Coverage test.** `tests/unit/test_owner_auth_call_sites.py::test_every_verify_call_is_listed`
scans `agent_host/` with AST for calls `<x>.verify("<literal>", …)`, collecting the set V. It
asserts:
- `V ⊆ OWNER_AUTH_METHODS`;
- every method in `OWNER_AUTH_METHODS − {"owner_auth.register"}` registered as a handler (a literal
  in `register_handler("…"` in `main.py` / `composition.py`) is in V.

So `plan.approve` is enforced as soon as P5 registers it. Call sites pass the method as a string
literal; a variable is a test failure.

### 6.3 Adapters (Ring 2)

All new backend adapter files live in `agent_host/adapters/ipc/`, beside `owner_auth_asserted.py`.
They import only:
- stdlib;
- `cryptography`;
- `agent_host.contracts.*`;
- `agent_host.memory.sealed_file` (X-1).

#### 6.3.1 `owner_key_store.py` — `OwnerKeyStore`

```python
OWNER_AUTH_FILE = "owner_auth.bin"
RESET_REQUEST_FILE = "owner_auth.reset"
OWNER_AUTH_AAD = b"owner-auth:v1"
RESET_REQUEST_AAD = b"owner-auth-reset:v1"
SCHEMA_VERSION = 1
MAX_RECORD_BYTES = 16_384
MAX_RESET_BYTES = 4_096
HISTORY_CAP = 16


class OwnerKeyStore:
    def __init__(self, data_dir: Path, purpose_key: bytes) -> None: ...
    def load(self) -> tuple[OwnerAuthStatus, dict[str, Any] | None]: ...   # status, raw record
    def save(self, record: Mapping[str, Any]) -> None: ...                 # raises AdapterError
    def file_identity(self) -> tuple[int, int, int, int] | None: ...       # dev, ino, mtime_ns, size
    def load_reset_request(self) -> tuple[Literal["missing", "ok", "damaged"], dict[str, Any] | None]: ...
    def remove_reset_request(self) -> None: ...                            # unlink; ENOENT ignored
```

- `data_dir` is `config.memory_root.parent` (00 §5).
- Both files go through `SealedDocument` with the same purpose key and different AADs.
- **Load** maps the `SealedLoad` state:
  - `missing` → `unregistered`, generation 0;
  - `damaged` (undecryptable, wrong owner or mode, symlink, oversize) → `damaged`;
  - `ok` with an invalid schema → `damaged`, `damaged_reason = "tampered"`;
  - `schema_version > 1` → `damaged`, `damaged_reason = "newer_schema"`.

**`owner_auth.bin`, schema v1:**

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | `== 1` |
| `state` | `"unregistered" \| "registered"` | |
| `generation` | int | ≥ 1; +1 on every write |
| `key` | object \| null | non-null iff `state == "registered"` |
| `key.spki_b64` | str | base64 of a 91-byte SPKI DER, P-256, uncompressed point |
| `key.fp` | str | `KEY_FP_RE`, equals `key_fingerprint(spki)` (checked on load; a mismatch means `tampered`) |
| `key.kind` | `"secure_enclave"` | |
| `key.registered_at_ms` | int | |
| `key.via` | `"tofu" \| "rotation"` | |
| `key.origin` | `"first_run" \| "settings" \| "inline"` | |
| `history` | list ≤ 16 | `{fp, registered_at_ms, retired_at_ms, retired_by: "rotation" \| "reset"}`; the oldest is dropped first |
| `last_reset` | object \| null | `{reset_id, requested_at_ms, applied_at_ms}` |
| `updated_at_ms` | int | |

**`owner_auth.reset`, schema v1** (written only by the reset tool, §6.3.7):

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | `== 1` |
| `reset_id` | str | `reset-[0-9a-f]{32}` |
| `requested_at_ms` | int | |
| `requested_by_uid` | int | `os.getuid()` of the tool |

**Migration.** None. The file is new. A pre-P8 backend ignores both files.

#### 6.3.2 `owner_auth_challenges.py` — `ChallengeStore`

```python
@dataclass
class _Challenge:
    nonce: str
    connection_id: str
    method: str
    issued_wall_ms: int
    expires_mono_ms: int
    consumed: bool = False


TakeOutcome = Literal["ok", "unknown", "wrong_connection", "replayed", "expired", "wrong_method"]


class ChallengeStore:
    def __init__(self, clock: Clock, *, ttl_ms: int = 60_000, per_connection_outstanding: int = 8,
                 per_connection_per_minute: int = 30, global_outstanding: int = 256,
                 remember_expired_ms: int = 300_000, lockout_failures: int = 5,
                 lockout_window_ms: int = 600_000) -> None: ...
    def issue(self, connection_id: str, method: str) -> _Challenge: ...   # raises OwnerAuthRefused("busy")
    def take(self, nonce: str, connection_id: str, method: str) -> tuple[TakeOutcome, _Challenge | None]: ...
    def note_invalid(self, connection_id: str) -> bool: ...   # True when this failure starts a lockout
    def forget_connection(self, connection_id: str) -> None: ...
    def clear(self) -> None: ...
```

A `threading.Lock` guards everything. Handlers run on the event loop; the lock keeps the store
correct if a call ever comes from a worker thread.

**`issue`:**
1. Purge: drop consumed entries, and expired entries older than `remember_expired_ms`.
2. If the connection is locked out → `busy` ("Too many failed confirmations; wait a few minutes").
3. If it has ≥ 8 unexpired unconsumed entries, or ≥ 30 issues in the last 60 s → `busy`.
4. If there are ≥ 256 unexpired unconsumed entries overall → `busy`.
5. Mint `"oan-" + base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode()`.
6. Store and return it.

**`take`** (the order matters: one attempt consumes):
1. Unknown nonce → `unknown`.
2. `connection_id` differs → `wrong_connection`. **Not consumed**, so another connection can't
   burn the owner's nonce.
3. Already consumed → `replayed`.
4. Mark it consumed.
5. `now_mono > expires_mono_ms` → `expired`.
6. `method` differs → `wrong_method`.
7. Otherwise `ok`.

**`forget_connection`** drops that connection's entries and failure history. **`clear`** drops
everything; it is called after a registration, a rotation or a reset.

#### 6.3.3 `owner_auth_signed.py` — `SignedOwnerAuth`

```python
class SignedOwnerAuth:   # implements OwnerAuthVerifier and OwnerAuthAuthority
    def __init__(self, *, store: OwnerKeyStore, challenges: ChallengeStore, audit: AuditPort,
                 clock: Clock, on_change: Callable[[OwnerAuthStatus], None]) -> None: ...

    @property
    def mode(self) -> OwnerAuthMode:
        return "signed"
```

A `threading.Lock` (`self._lock`) serialises refresh, registration and reset. Verification takes
it only for the refresh step.

**Refresh** (`_refresh()`, called at the start of `status`, `issue_challenge`,
`verify_signature` and `prepare_registration`):
1. If `os.path.lexists(data_dir / RESET_REQUEST_FILE)`, run `_apply_pending_reset()`.
2. If `store.file_identity()` differs from the cached identity, reload.
   - If the cached state was `registered` and the file is now missing, audit
     `owner_key_record_missing {last_known_fp, generation}` (best effort). The state becomes
     `unregistered`, `challenges.clear()` runs and `on_change` fires.

**`_apply_pending_reset()`:**
1. `state, request = store.load_reset_request()`.
   - `missing` → return.
   - `damaged`, or an invalid schema → audit `owner_key_reset_rejected {reason}` (best effort),
     `remove_reset_request()`, return. No reset happens.
2. Load the current record in any state (a damaged one is fine: this is the recovery path).
3. If `record.last_reset.reset_id == request.reset_id` (an earlier crash after the save),
   `remove_reset_request()` and return.
4. Audit `owner_key_reset {reset_id, previous_fp, previous_state, requested_at_ms, generation}`.
   On failure, leave the request and set `self._reset_blocked = True`; every verify, challenge and
   registration is then refused with `store_unavailable` until a later refresh succeeds. Return.
5. Save `{state: "unregistered", key: null, generation: g+1, history: [...old key retired_by
   "reset"], last_reset: {...}, updated_at_ms}`.
   - For a damaged or missing record, `g = 0` and the history starts empty, because nothing
     readable survives.
   - On `AdapterError`, leave the request (step 4 runs again later), set `_reset_blocked`,
     return.
6. `remove_reset_request()`, `challenges.clear()`, `_reset_blocked = False`, `on_change(status)`.

**`issue_challenge(connection_id, method)`:**
1. `method not in OWNER_AUTH_METHODS` → `invalid_params`.
2. `_refresh()`. Then:
   - `_reset_blocked` or `damaged` → `store_unavailable`;
   - `unregistered` and `method != "owner_auth.register"` → `owner_auth_required` ("Set up Touch ID
     confirmation first").
3. `c = challenges.issue(connection_id, method)`.
4. Return `OwnerAuthChallenge(nonce, method, issued_at_ms=c.issued_wall_ms, expires_at_ms=
   c.issued_wall_ms + 60_000, ttl_ms=60_000, key_fp=<registered fp or None>)`.

**`verify_signature(method, params, claim)`** — returns a result and never raises. Every
`fail(...)` below also writes `owner_auth_failed` (§6.3.4):
1. `_refresh()`.
   - `_reset_blocked` or `damaged` → `fail("store_unavailable", code="store")`.
   - `unregistered` → `fail("owner_auth_required", code="unregistered", message="Set up Touch ID
     confirmation first (Settings › Privacy › Owner Confirmation).")`.
2. `claim.envelope is None` → `fail("owner_auth_required", code="missing")`.
   - The message: when `claim.asserted is True` (an older app), "Update AI Agent: this Mac now
     requires a Touch ID–signed confirmation for this. Nothing was changed."
   - Otherwise: "This needs a Touch ID–signed confirmation."
3. `env = OwnerAuthEnvelope.parse(claim.envelope)`; `EnvelopeError` →
   `fail("owner_auth_invalid", code="malformed")`.
4. `outcome, ch = challenges.take(env.nonce, claim.connection_id, method)`. Map the outcome:
   - `unknown` → invalid, code `unknown_nonce`;
   - `wrong_connection` → invalid, code `wrong_connection`;
   - `replayed` → invalid, code `replayed`;
   - `expired` → `fail("expired", code="expired")`;
   - `wrong_method` → invalid, code `wrong_method`.
5. `env.key_fp != registered.fp` → invalid, code `key_mismatch`.
6. Unless `ch.issued_wall_ms − 30_000 ≤ env.issued_at_ms ≤ clock.wall_ms() + 30_000` → invalid,
   code `clock`.
7. `digest = params_sha256(params)`; `CanonicalError` → invalid, code `params`.
8. `payload = signing_payload(method=method, params_digest=digest, nonce=env.nonce,
   issued_at_ms=env.issued_at_ms)`.
9. `public_key.verify(env.sig_der, payload, ec.ECDSA(hashes.SHA256()))`. The key is loaded once
   per record with `serialization.load_der_public_key`. `InvalidSignature` → invalid, code
   `signature`.
10. Audit `owner_auth_verified {method, key_fp, connection_id, params_sha256_16: digest[:16],
    nonce_age_ms}`. `AuditLogError` → `fail("store_unavailable", code="audit")`.
11. Return `OwnerAuthResult("verified", "signed", key_fp=registered.fp)`.

`fail(reason, code, message=…)` returns `OwnerAuthResult("absent" if reason ==
"owner_auth_required" else "invalid", "signed", detail=code, reason=reason, message=message)`, so
`owner_auth_error_reason(result)` gives `reason` (P0).

On every `owner_auth_invalid`, call `challenges.note_invalid(connection_id)`. When it returns True,
audit `owner_auth_lockout {connection_id, until_ms}`.

**`verify(method, params, claim)`** is `verify_signature`. It ignores `claim.asserted` (P8-D14).

**`prepare_registration(connection_id, params)`:**
1. `_refresh()`. `_reset_blocked` or `damaged` → `store_unavailable`.
2. Validate:
   - `public_key`: a str ≤ 200 chars, `base64.b64decode(validate=True)`, `load_der_public_key`,
     `isinstance(k, ec.EllipticCurvePublicKey) and k.curve.name == "secp256r1"`. It must re-encode
     (`Encoding.DER, PublicFormat.SubjectPublicKeyInfo`) to exactly the decoded bytes.
   - `key_kind == "secure_enclave"`.
   - `origin` in `RegistrationOrigin`.
   - Any other failure → `invalid_params`.
3. `new_fp = key_fingerprint(spki)`. `previous_owner_auth` is the raw value of
   `params.get("previous_owner_auth")`.
4. If `registered` and `new_fp == current.fp`: verify `owner_auth` against this key (steps 2–9 of
   `verify_signature` with the method `owner_auth.register`; a failure raises with its reason).
   Return `None` (idempotent).
5. Verify `owner_auth` as in step 4, but with the **new** public key and `new_fp` as the expected
   `key_fp` (proof of possession).
6. If `registered` (rotation):
   - `previous_owner_auth` must be a JSON object, else `owner_auth_required` ("Replacing the key
     needs a signature from the current key").
   - Parse it. Its `nonce` and `issued_at_ms` must equal those of `owner_auth`. The nonce was
     consumed in step 5, so it is checked by equality, not by `take`.
   - `key_fp == current.fp`.
   - Verify its `sig` over **the same payload bytes** with the current key. Any failure →
     `owner_auth_invalid`.
7. If `unregistered` (TOFU): `previous_owner_auth` must be absent, else `invalid_params`.
8. Return `PreparedRegistration(key=OwnerKeyInfo(new_fp, spki, "secure_enclave", now,
   "rotation" if registered else "tofu", origin), previous_fp, generation=g+1, connection_id,
   based_on_generation=g)`.

**`commit_registration(prepared)`:**
1. Under `_lock`, reload.
   - If the generation is not `prepared.based_on_generation` (a concurrent registration or reset)
     → `store_unavailable` ("The owner key changed while this was being set up; try again").
2. Save the new record: `history` gains the retired key with `retired_by: "rotation"`.
3. `challenges.clear()`, `on_change(status)`, return the status.

#### 6.3.4 Audit records (D-22)

| Event | Written by, when | Fields (nothing else) |
|---|---|---|
| `owner_auth_mode` | composition, every start | `mode`, `state`, `key_fp`, `generation` |
| `owner_auth_verified` | `verify_signature` step 10 | `method`, `key_fp`, `connection_id`, `params_sha256_16`, `nonce_age_ms` |
| `owner_auth_failed` | every signed failure | `method`, `reason`, `code` (`missing`, `malformed`, `unknown_nonce`, `wrong_connection`, `replayed`, `expired`, `wrong_method`, `key_mismatch`, `clock`, `params`, `signature`, `unregistered`, `store`, `audit`), `connection_id`, `presented_key_fp` (when well-formed) |
| `owner_auth_lockout` | 5th failure | `connection_id`, `until_ms` |
| `owner_key_registered` | `handle_register` step 3 | `key_fp`, `previous_fp`, `via`, `origin`, `generation`, `connection_id` |
| `owner_key_register_failed` | `handle_register` step 4 | `key_fp`, `error` |
| `owner_key_reset` | `_apply_pending_reset` step 4 | `reset_id`, `previous_fp`, `previous_state`, `requested_at_ms`, `generation` |
| `owner_key_reset_rejected` | `_apply_pending_reset` step 1 | `reason` (`damaged`, `schema`) |
| `owner_key_record_missing` | refresh | `last_known_fp`, `generation` |

**Never audited:**
- signature bytes, public keys, nonces;
- parameter values;
- paths, command text, restore tokens.

`params_sha256_16` is 16 hex, so the redaction patterns leave it intact. Field names avoid
`token`, `secret`, `password` and similar, so `redact_value` doesn't blank them.

#### 6.3.5 `IPCApprovalPort` (`agent_host/adapters/ipc_approval.py`)

- `__init__` creates `self.owner_auth_requirements: dict[str, bool] = {}` (public, shared).
- In `_ask`, directly after `self._pending[approval_id] = …`, add
  `self.owner_auth_requirements[approval_id] = approval.requires_owner_auth`.
- In the `finally`, add `self.owner_auth_requirements.pop(approval_id, None)`.
- `_decide` is unchanged. With `requires_owner_auth` and a falsy `owner_authenticated` it still
  denies. In signed mode the handler records `owner_ok=True` only after a valid signature.

#### 6.3.6 Computer use: `IPCGuardPrompt` hook (`agent_host/computer_use/live_ipc.py`)

- Add the keyword `on_owner_auth: Callable[[str], None] | None = None` to `__init__` (stored as
  `self._on_owner_auth`).
- In `ask`, after `card` is built and before `show_and_wait` runs, add:

  ```python
  if card["owner_auth"] and self._on_owner_auth is not None:
      self._on_owner_auth(guard_id)
  ```

No other change in `computer_use/`. The import rule still holds: `Callable` is stdlib.

`infrastructure.py:1194-1200` passes `on_owner_auth=self._computer_guard_owner_auth.add`.

#### 6.3.7 Reset tool and script

**`agent_host/tools/reset_owner_key.py`** (new, `python -m agent_host.tools.reset_owner_key`).

| Exit | Meaning |
|---|---|
| 0 | Request written (or `--check` passed) |
| 10 | Running as root |
| 11 | No terminal on stdin/stdout |
| 12 | An ancestor process is AI Agent or its backend |
| 13 | No master key in the Keychain (nothing was ever sealed here; nothing to reset) |
| 14 | Could not write the request |
| 2 | Bad arguments |

```python
def main(argv: list[str] | None = None) -> int:
    """--check: steps 1-3 only. --request: steps 1-7."""
```

1. `os.geteuid() == 0` → 10.
2. `sys.stdin.isatty() and sys.stdout.isatty()` must both hold → else 11.
3. Ancestry. From `os.getppid()` up to pid 1 (at most 64 hops), read
   `/bin/ps -o ppid= -o comm= -o command= -p <pid>`. Refuse with 12 when any ancestor:
   - has `comm` basename `AIAgentApp`;
   - has `command` containing `/AIAgent.app/` or `agent_host.main`;
   - or has `comm` basename `sandbox-exec`.
4. Load `.env` the way `main.py` does (`load_dotenv()` unless `PYTHON_DOTENV_DISABLED`). Then
   `config = Config.from_env()` and `data_dir = config.memory_root.parent`.
5. `master = keychain._load_from_keychain()`, which is **read-only, never
   `get_or_create_master_key`**. `None` → 13.
6. `purpose = hmac.new(master, b"owner-auth-key:v1", hashlib.sha256).digest()`.
7. `SealedDocument(data_dir / RESET_REQUEST_FILE, purpose, RESET_REQUEST_AAD,
   MAX_RESET_BYTES).save({...})` with a fresh `reset_id`. `AdapterError` → 14.
8. Print: "Reset requested (reset-…). AI Agent applies it the next time it checks owner
   confirmation or starts. Then open Settings › Privacy › Owner Confirmation › Set Up."

**`scripts/reset-owner-key.sh`** (new, mode 0755):

```bash
#!/usr/bin/env bash
# Reset AI Agent's owner confirmation key (new Mac, erased Mac, deleted keychain item).
# Needs you at this Mac: a terminal, a typed confirmation and an admin password (or Touch ID
# for sudo). It never runs from inside AI Agent. See docs/redesign-protocol.md "Owner signatures".
set -euo pipefail
umask 077
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PY="${REPO_ROOT}/.venv/bin/python"
die() { printf 'reset-owner-key: %s\n' "$1" >&2; exit "${2:-1}"; }

[[ -x "${PY}" ]] || die "no Python environment at ${PY}; run poetry install first" 2
cd "${REPO_ROOT}"
"${PY}" -E -s -m agent_host.tools.reset_owner_key --check || exit $?
printf 'This removes the owner key AI Agent trusts. High-risk approvals stay off until you set\n'
printf 'up a new key in Settings. Type "reset owner key" to continue: '
IFS= read -r answer </dev/tty || die "no answer" 11
[[ "${answer}" == "reset owner key" ]] || die "not confirmed; nothing changed" 1
sudo -k
sudo -v -p 'Admin password to reset the owner key: ' </dev/tty || die "admin check failed" 1
sudo -k
exec "${PY}" -E -s -m agent_host.tools.reset_owner_key --request
```

- `-E -s` ignores `PYTHON*` variables and user site packages.
- `cd` puts the repository on `sys.path` for `-m` (`package-mode = false`, so `agent_host` isn't
  installed into the venv).

**Why the model can't run it** (each point has a test, §8):
1. The files tool can't write or read `data_dir` (X-7: `memory_root` and its parent are always
   blocked).
2. The chat shell and the computer-use shell run under `sandbox-exec`:
   - `~/Library` writes are denied (`SandboxProfile.swift:52-59`);
   - with P8-D15 the data folder is hard-denied last, so no grant re-opens it;
   - `(deny mach-lookup)` keeps securityd out of reach (`SandboxProfile.swift:342-353`), so
     `security find-generic-password` can't read the master key;
   - and the tool's ancestry check finds `AIAgentApp` / `sandbox-exec`.
3. A privileged (sudo) run is root: the tool refuses it (exit 10), and its parent is the app
   (exit 12).

   An owner-approved sudo card is root outside every sandbox. It could do this and anything else,
   which is exactly what that card's high-risk, Touch ID–signed approval covers
   (`docs/shell-protocol.md` §2.1).
4. Computer use typing into Terminal raises a SHELL guard (owner auth, signed) per command
   (`guard.py:1191-1200`, terminals fail closed). The `sudo -v` prompt needs the owner's password
   (a credential guard) or the owner's finger.
5. `owner_auth.*` and the reset are not model tools (D-21, X-9).

**Not covered:** malware already running as the owner's user can delete or rewrite these files, or
the backend itself. §8 records it as a residual risk.

#### 6.3.8 Shell hard-deny of the app data folder (P8-D15)

- `ui/AIAgentUI/Services/Shell/SandboxProfile.swift`: add
  `static func appDataDirectory(home: URL) -> URL` (returns
  `home/Library/Application Support/AIAgent`).
- `ShellSession.swift:439`: `hardDeniedWrites: [control, SandboxProfile.appDataDirectory(home: home)]`.
- Backend: the shell classifier refuses any `extra_write_paths` entry at or under
  `config.memory_root.parent`.
  - If X-7 already routes the shell classifier through the blocked set, this is a test only.
  - Otherwise, add the folder to `refused_grant_root`'s checks in
    `agent_host/adapters/tools/shell/classifier.py` (the function at the `def refused_grant_root`
    anchor) as a blocked root.

### 6.4 Composition

**`agent_host/config.py`:**
- Add `owner_auth_mode: Literal["asserted", "signed"]` to `Config`.
- `from_env` reads `AI_AGENT_OWNER_AUTH_MODE`, stripped and lower-cased:
  - `"asserted"` → asserted;
  - `"signed"` → signed;
  - unset → the module constant `_DEFAULT_OWNER_AUTH_MODE`;
  - anything else → signed, with `logger.warning("Unknown AI_AGENT_OWNER_AUTH_MODE …; using
    signed")` (fail closed).
- `_DEFAULT_OWNER_AUTH_MODE = "asserted"` until WP8.7, which changes it to `"signed"`.

**`agent_host/composition.py`** (new functions):

```python
def build_owner_auth(
    config: Config, memory_manager: Any, audit_logger: Any, clock: Any, ipc_bridge: Any
) -> tuple[Any, Any]:
    """D-01: returns (verifier, authority). The authority is SignedOwnerAuth in both modes;
    the verifier is the authority in signed mode, AssertedOwnerAuth in asserted mode."""


def register_owner_auth_handlers(
    server: Any, authority: Any, mode: str, audit_logger: Any
) -> None:
    """owner_auth.status / owner_auth.challenge / owner_auth.register."""
```

`build_owner_auth`:
1. `data_dir = config.memory_root.parent`.
2. `purpose = <X-1 purpose-key helper>("owner-auth")`.
3. Build `OwnerKeyStore`, `ChallengeStore(clock)` and `SignedOwnerAuth(...)`. `on_change` schedules
   `ipc_bridge.broadcast_lifecycle("owner_auth", "changed", status_payload(status, mode))` with
   `asyncio.get_running_loop().create_task`, and does nothing when no loop is running.
4. Apply a pending reset and log the status.
5. `audit_logger.log_event("owner_auth_mode", ...)`. On failure, log an error and continue: the
   store is unchanged, and verification audits fail closed on their own.
6. If `mode == "asserted"` and `state == "registered"`, `logger.warning("Owner signatures are
   registered but AI_AGENT_OWNER_AUTH_MODE=asserted turns them off")`.

**`agent_host/main.py`:**
- Replace P0's `AssertedOwnerAuth()` construction with
  `owner_auth_verifier, owner_auth_authority = build_owner_auth(config, memory_manager,
  audit_logger, clock, ipc_bridge)`. It goes immediately before `build_approval_wiring`
  (`main.py:516`).
- Pass the new keywords to `InfrastructureHandlers(...)` (`main.py:588`):
  `owner_auth_verifier=owner_auth_verifier`, `owner_auth_authority=owner_auth_authority`,
  `approval_owner_auth=approval_port.owner_auth_requirements`.
- After `server.register_handler("version", handle_version)` (`main.py:834`), add one line:
  `register_owner_auth_handlers(server, owner_auth_authority, config.owner_auth_mode,
  audit_logger)`.
- Net growth ≤ 6 lines; `test_main_py_line_count_under_threshold` stays green.
- Every P3/P4/P5 use case that received P0's verifier now receives `owner_auth_verifier`.

**Ring proof:**
- `tests/unit/test_architecture_rules.py::TestContractsImportRules::test_no_external_framework_imports`
  (the canonical module is stdlib);
- `::TestCoreImportRules::test_no_framework_imports` (no `cryptography` in core);
- `::TestAdaptersImportRules::test_no_cross_adapter_imports` (`adapters/ipc` imports only itself
  and `memory`);
- `::TestComputerUseImportRules::test_computer_use_imports_nothing_outward`.

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| Crash while writing `owner_auth.bin` | Atomic replace (X-1): the old or the new record, never a mix. | `test_owner_key_store.py::test_atomic_replace_leaves_old_or_new` |
| Crash after `owner_key_registered` audit, before save | Audit says registered, store unchanged. Status still shows the old state; the app's register call failed, so it retries and a new audit is written. | `test_owner_auth_ipc.py::test_commit_failure_after_audit_reports_store_unavailable` |
| Crash after reset save, before the request is unlinked | Next refresh: `last_reset.reset_id` matches, the request is removed, no second audit. | `test_owner_auth_reset.py::test_reset_is_idempotent_after_crash` |
| Damaged `owner_auth.bin` | `damaged`: verify, challenge and registration refused (`store_unavailable`). The reset tool recovers. | `test_owner_key_store.py::test_tampered_record_is_damaged`, `test_owner_auth_signed.py::test_damaged_store_fails_closed` |
| `owner_auth.bin` is a symlink, mode 0644 or another owner | `damaged` (`unsafe_file`). | `test_owner_key_store.py::test_unsafe_file_is_damaged` |
| Newer `schema_version` (downgrade inside P8) | `damaged` (`newer_schema`). Fail closed. | `test_owner_key_store.py::test_newer_schema_fails_closed` |
| File deleted while the backend runs | Next refresh: audit `owner_key_record_missing`, state `unregistered`, nonces cleared, broadcast. | `test_owner_auth_signed.py::test_record_vanishing_is_audited_and_unregisters` |
| Damaged or unsealed reset request | Ignored, audited `owner_key_reset_rejected`, removed. | `test_owner_auth_reset.py::test_unsealed_reset_request_is_rejected` |
| Reset requested while the app holds a proof | The reset clears all nonces. The app's send gets `owner_auth_invalid` / `unregistered`; it refreshes and shows Set Up. | `test_owner_auth_reset.py::test_reset_applies_while_running_and_voids_nonces` |
| Audit unavailable | Verify → `store_unavailable`. Register → refused before the write. Reset → stays pending, `_reset_blocked`. | `test_owner_auth_signed.py::test_audit_failure_fails_closed` |
| Two registrations race (two copies of the app, or an attacker against the app) | `commit` compares generations: the first wins, the second gets `store_unavailable`. A retry against `registered` needs the old key. | `test_owner_auth_ipc.py::test_concurrent_tofu_first_wins` |
| Disconnect | That connection's nonces are dropped. Pending cards are denied as today. The app's proof vault is emptied. | `test_owner_auth_challenges.py::test_forget_connection_drops_nonces`; Swift `OwnerProofVaultTests.disconnectDiscardsProofs` |
| Reconnect | New `client.address`; old nonces → `wrong_connection` (or `unknown` after a restart). | `test_owner_auth_signed.py::test_nonce_bound_to_connection` |
| Backend restart | Nonces are memory only, so `unknown_nonce` → retry. | `test_owner_auth_signed.py::test_unknown_nonce_is_invalid` |
| Wall clock step > 30 s between challenge and signature | `owner_auth_invalid` (`clock`), retry. The TTL uses the monotonic clock and is unaffected. | `test_owner_auth_signed.py::test_issued_at_skew_bounds` |
| Owner takes longer than 60 s **after** the challenge | Impossible in the normal flow, because the challenge is fetched after the prompt (P8-D6). If it happens: `expired`; the T0 card stays pending and the owner allows again. | `test_owner_auth_signed.py::test_expired_nonce_refused_with_expired` |
| Challenge flood | `busy` after 8 outstanding / 30 per minute / 256 overall. | `test_owner_auth_challenges.py::test_rate_limits` |
| Repeated bad signatures | Lockout after 5 in 10 min, audited once. | `test_owner_auth_challenges.py::test_lockout_after_five_invalid` |
| Old app, new backend in signed mode | A card answer with only the boolean → `owner_auth_required` and "Update AI Agent…". The card stays pending (Deny still works); old CU guards time out. Loosening is refused. | `test_owner_auth_call_sites.py::test_old_app_boolean_refused_with_update_message` |
| New app, old backend | No `owner_auth.*` in `features` → Touch ID plus the boolean, as today. | Swift `OwnerAuthServiceTests.oldBackendUsesAssertedPath` |
| Asserted mode, new app | The boolean is accepted and the envelope ignored. Settings shows "Off". | `test_owner_auth_call_sites.py::test_asserted_mode_ignores_envelope` |
| The app's keychain item is gone but the backend is registered | App `foreignKey`: signing refused locally, Settings says to run the reset script. | Swift `OwnerAuthServiceTests.missingLocalKeyIsForeignKey` |
| Key blob unusable (restored to another Mac) | `restore(blob:)` throws → `foreignKey` with reason `unusable`. | Swift `OwnerAuthServiceTests.unusableBlobIsReported` |
| Rotation crashes in the app between register and promote | At launch, the staging item is reconciled against the backend's fp: promote or discard. | Swift `OwnerAuthServiceTests.stagingKeyReconciledAtLaunch` |
| Touch ID cancelled or failed | No challenge, no signature. T0: today's behaviour (a failure sends deny; Cancel on the card returns to the choices). Guard: "Not approved · Touch ID or password didn't succeed". | Swift `ApprovalCardSignedTests.cancelSendsNothing`, `LiveOverlaySignedGuardTests.authFailureSendsNothing` |
| Two backends (two checkouts) | Each has its own store; the one app key registers with each by TOFU. | `test_owner_key_store.py::test_store_is_per_data_dir` |

### 6.6 Computer use: the whole change and what must stay green

**Backend (two edits plus one check):**
- the `on_owner_auth` hook (§6.3.6);
- the `_computer_guard_owner_auth` set, filled by that hook and cleared with the guard;
- the signed-mode check in `handle_tool_confirm` (§6.2.3).

Unchanged:
- the guard categories and `OWNER_AUTH_CATEGORIES`;
- timers and sticky denials;
- `scope` rules and the payload;
- `run_shell` rights, the pre-check, audit-before-act and post-check.

In asserted mode the backend behaves byte for byte as today.

**App:**
- `LiveOverlayModel.guardChoice`: the `ownerAuth.authenticate(reason:)` call (around 1798)
  becomes request-bound (§10.4).
- `LiveOverlayModel.swift:682`: the default `ownerAuth` becomes `OwnerAuthorizer.live()`.

Nothing else in `ComputerUse/` changes:
- `OwnerAuthentication.swift`, `ShellApprovalLatch.swift`, `GuardCardView.swift`;
- `LiveSessionGlue.swift`, `ComputerUseAgent.swift`, `LiveComputerIPC`;
- `ownerAuthFinished` and the latch call;
- the real-click checks (`isAllowArmed`, `takeRealClick(armedCard: true)`).

The proof reaches the wire through `IPCClient.sendRPC` (§10.3) because
`toolConfirmParams(requestId:approved:scope:)` builds the same params that were signed.

**Python suites that must stay green, unchanged:**
- `tests/unit/test_cu_live_ipc.py`, all of it. Especially
  `test_guard_prompt_scope_task_over_tool_confirm`, `test_disconnect_stops_session_and_denies_guards`,
  `test_task_scope_for_a_once_only_card_is_a_denial`, `test_busy_guard_rejects_a_second_session`,
  `test_guard_deadline_covers_delivery`, `test_tool_confirm_checks_the_owner_before_the_scope`,
  `test_guard_payload_owner_auth_for_high_risk_categories`,
  `test_guard_payload_carries_exact_command_for_run_shell_only`,
  `test_guard_payload_carries_action_name` and `test_live_ipc_imports_only_stdlib_and_computer_use`.
- `test_cu_guard.py`, `test_cu_live_session.py`, `test_cu_live_controls.py`,
  `test_cu_live_protocol_doc.py`, `test_cu_task_scope.py`, `test_cu_review_regressions.py`,
  `test_cu_navigation_safety.py`, `test_cu_feedback.py`, `test_computer_use_task_approval.py`,
  `test_computer_use_audit.py`, `test_shell_computer_use.py`, `test_approval_contract.py`,
  `test_permission_grants.py` and `test_request_lifecycle_cleanup.py`.
- `tests/unit/test_architecture_rules.py`.

**Swift suites that must stay green, unchanged:**
- `ComputerUseTests/LiveOverlayModelTests.swift`, all of it. Especially
  `directHighRiskApprovalStillRequiresAuthentication`, `guardButtonsMapToConfirmPerC9`,
  `syntheticClickOnAllowIsIgnored`, `keyboardCannotApproveGuard`, `realClickAfterDwellApproves`,
  `sameGuardIdResendKeepsAnswered`, `axPressAfterUnconsumedRealClickIsIgnored`,
  `syntheticMotionCannotApproveButDoesNotLockOutNextOwnerClick`,
  `warpThenJiggleThenClickOnResumeIsRefused`, `highRiskAllowRequiresOwnerAuth`,
  `authFailureSendsNothing`, `staleAuthResultForClosedCardIsDropped`, `lowRiskAllowStaysSingleClick`,
  `ownerAuthFlagFromPayloadIsHonoured`, `shellAllowRunsAuthThenLatchThenResolve`,
  `shellAuthFailureLeavesLatchEmpty`, `authInvalidatedWhenCardCloses`, `denyWhilePendingCancelsAuth`,
  `ownerAuthFalseWithHighRiskCategoryStillRequiresAuth`, `unknownCategoryRequiresOwnerAuth`,
  `authSuccessAfterExpirySendsNothing`, `protocolDocShellExampleLatchesExactCommand`,
  `nonRunShellShellCardDoesNotLatch`, `actionFieldDecidesRunShellCard`,
  `nonRunShellActionWithShellLikeTextDoesNotLatch`,
  `shellRightsArmAllowOnlyAfterTheDetailsAreReadToTheEnd`, `shellCardNeverOffersOrAcceptsTaskScope`
  and `shortElevatedShellCardArmsWithoutScrollingAndARelayoutDisarms`.
- `LiveSessionGlueTests.swift`, `ComputerUseAgentGateTests.swift`, `ComputerUseAgentRoutingTests.swift`,
  `ComputerUseAgentRound2Tests.swift`, `ComputerUseAgentRuling110Tests.swift`,
  `ComputerUseAgentRuling96Tests.swift`, `ComputerUseSafetyTests.swift`, `ComputerUseShellTests.swift`,
  `ShellDisclaimTests.swift`, `LiveActionExecutor*Tests.swift`, `GuardNotifierTests.swift`,
  `GuardCardGeometryTests.swift`, `NativeNavigationProvenanceTests.swift`, `UserInputMonitorTests.swift`,
  `FeedbackFlowTests.swift`, `PushToTalkTests.swift`, `Redesign/T07/ComputerUseRedesignTests.swift`,
  `Redesign/T07/ComputerUseRenderTests.swift`, `Redesign/T06/TerminalPanelSecurityTests.swift`,
  `ApprovalTests/*` and `Redesign/T00/TouchIDGateTests.swift`.
- `ShellTests/ShellGrantProtectionTests.swift`: it still passes. P8 adds a hard-deny; it re-allows
  nothing.

They stay green because:
- the tests inject their own `ownerAuth` fake, which conforms only to `OwnerAuthenticating`, so
  the legacy branch in §10.4 runs;
- `onGuard`'s signature is unchanged;
- `LiveComputerIPC` is unchanged.

**New computer-use tests:**
- `tests/unit/test_cu_owner_auth_signed.py`;
- `ui/Tests/AIAgentUITests/ComputerUseTests/LiveOverlaySignedGuardTests.swift`.

Both are listed in §9 and §10.

## 7. Wire contract

All three methods are IPC handlers only (D-21). They go into `docs/redesign-protocol.md` under a new
section, "Owner signatures", with the `<!-- example: … -->` blocks below. Results travel as the
JSON-encoded string in `result.content` (BACKEND.md §0.1); the examples show the decoded object.
Names follow P0's rule (`<method>.params` / `<method>.result`, `event.owner_auth.changed`); WP8.2
also adds `owner_auth.status.params` (`{}`). The `owner_auth.tool_confirm.*` and
`owner_auth.folders_add` blocks illustrate the envelope on other methods' params.

Example values come from the RFC 6979 A.2.5 test key. The doc test
`tests/unit/test_redesign_protocol_doc.py::test_owner_auth_examples_verify` checks that every
example signature verifies against the example public key and the canonical payload of its
example request. A wrong digest or signature in the doc fails CI.

The three §7.4 examples share one nonce for brevity. On the wire each nonce is used once, for the
one method it was issued for.

### 7.1 `owner_auth.status`

Params: `{}`. Unknown keys are ignored.

| Result field | Type | Meaning |
|---|---|---|
| `mode` | `"signed" \| "asserted"` | `AI_AGENT_OWNER_AUTH_MODE` as this backend runs. |
| `state` | `"unregistered" \| "registered" \| "damaged"` | §6.3.1. |
| `key_fp` | string \| null | 32 hex. Non-null iff registered. |
| `key_kind` | `"secure_enclave"` \| null | |
| `registered_at_ms` | int \| null | |
| `via` | `"tofu" \| "rotation"` \| null | |
| `generation` | int | 0 when no record exists. |
| `last_reset_at_ms` | int \| null | When the last reset was applied, so the app can say "Your key was reset on …". |
| `challenge_ttl_ms` | int | 60000. |
| `methods` | [string] | `OWNER_AUTH_METHODS`, sorted. |

<!-- example: owner_auth.status.result -->
```json
{"mode": "signed", "state": "registered", "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
 "key_kind": "secure_enclave", "registered_at_ms": 1761223400000, "via": "tofu", "generation": 1,
 "last_reset_at_ms": null, "challenge_ttl_ms": 60000,
 "methods": ["folders.add", "folders.set_mode", "owner_auth.register", "permissions.reset",
             "permissions.set", "plan.approve", "rules.restore", "tool.confirm"]}
```

- **Errors:** none. A damaged store is reported as `state: "damaged"`.
- **Idempotent:** yes. It may apply a pending reset first (§6.3.3).

### 7.2 `owner_auth.challenge`

| Param | Type | Constraint |
|---|---|---|
| `method` | string | ∈ `methods` |

| Result field | Type | Meaning |
|---|---|---|
| `nonce` | string | `oan-` + 43 base64url characters. Single use, this connection, this method. |
| `method` | string | Echo. |
| `issued_at_ms` / `expires_at_ms` | int | Backend wall clock; `expires_at_ms = issued_at_ms + ttl_ms`. Display only: the backend enforces the TTL on its monotonic clock. |
| `ttl_ms` | int | 60000. |
| `key_fp` | string \| null | The registered key. A mismatch with the app's key → the app stops (foreign key). |

<!-- example: owner_auth.challenge.params -->
```json
{"method": "tool.confirm"}
```

<!-- example: owner_auth.challenge.result -->
```json
{"nonce": "oan-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", "method": "tool.confirm",
 "issued_at_ms": 1761223324200, "expires_at_ms": 1761223384200, "ttl_ms": 60000,
 "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27"}
```

| Reason | When |
|---|---|
| `invalid_params` | `method` missing or not in `methods`. |
| `owner_auth_required` | No key is registered and `method != "owner_auth.register"`. |
| `busy` | Over the P8-D13 limits, or this connection is locked out. |
| `store_unavailable` | Damaged store, or a reset that couldn't be audited. |

**Not idempotent:** every call mints a new nonce.

### 7.3 `owner_auth.register`

| Param | Type | Constraint |
|---|---|---|
| `public_key` | string | Standard base64 of the 91-byte P-256 SubjectPublicKeyInfo DER (uncompressed point), ≤ 200 chars. |
| `key_kind` | `"secure_enclave"` | The only value accepted (P8-D7). |
| `origin` | `"first_run" \| "settings" \| "inline"` | Display and audit only (P8-D17). |
| `owner_auth` | envelope (§7.4) | Signed by the **new** key; nonce from `owner_auth.challenge {method: "owner_auth.register"}`. |
| `previous_owner_auth` | envelope | **Rotation only.** Signed by the **current** key over the same payload (same `nonce` and `issued_at_ms`). Must be absent when unregistered. |

Result: the §7.1 object plus `unchanged: bool` (true when this exact key was already registered).

TOFU registration (`origin: "first_run"`):

<!-- example: owner_auth.register.params -->
```json
{"public_key": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEYP7UuiVanTHJYet0xjVtaMBJuJI7Yfps5mliLmDyn7Z5A/4QCLi8maQa6elWKLxk8vGyDC1+n1F3o8KU1EYimQ==",
 "key_kind": "secure_enclave", "origin": "first_run",
 "owner_auth": {"v": 1, "nonce": "oan-ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8",
                "issued_at_ms": 1761223400000, "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
                "sig": "MEUCIQDc0OS3QOTyOUBhJ2CpUUIvkjgFSYEGwHnqaib88yG+fQIgUzdlPxlgaojAOvjb1Vctu+VgSHC0VK+rJBkWm7DG6WQ="}}
```

Its `params_sha256` is `c1e3f0b4eb0f803a88967da517bfd5f4fb2522210e36efc1141af17368cbf7b1`.

Rotation to a new key, signed by the new and the current key:

<!-- example: owner_auth.register.params.rotation -->
```json
{"public_key": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE4mbd/cEmaNsw1Mo+j3dJQyxBYETy0rjBC/PUASrv+oq/qGQEoun/5n1HxYfvepen9Fa4Y7TQLPxpKJc6tbHLOQ==",
 "key_kind": "secure_enclave", "origin": "settings",
 "owner_auth": {"v": 1, "nonce": "oan-QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8",
                "issued_at_ms": 1761309800000, "key_fp": "a16478198625a49b0f085b71dc7bde39",
                "sig": "MEUCIERXxUZ6Fh1nX5Q76SpYQDbvDiWvK+bitHBb6uC27hQKAiEA01W1ld4Ewq9OTk10uFOBvJ6XrVmSkLGxiycJT2a5Vk4="},
 "previous_owner_auth": {"v": 1, "nonce": "oan-QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8",
                "issued_at_ms": 1761309800000, "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
                "sig": "MEQCIDQCs/IWgZrdED2gSFNBlXkYiOIotmewTsauy3th2jJUAiBL+Dera7vanfuyIE9dpfDNRhwsSMgoYshXJbi2XVVqFQ=="}}
```

Its `params_sha256` is `71d4547be01111c290f8e5a2cd60045f9f4ed9807b115a5d2a04bf6542c78327`.

<!-- example: owner_auth.register.result -->
```json
{"mode": "signed", "state": "registered", "key_fp": "a16478198625a49b0f085b71dc7bde39",
 "key_kind": "secure_enclave", "registered_at_ms": 1761309800120, "via": "rotation", "generation": 2,
 "last_reset_at_ms": null, "challenge_ttl_ms": 60000,
 "methods": ["folders.add", "folders.set_mode", "owner_auth.register", "permissions.reset",
             "permissions.set", "plan.approve", "rules.restore", "tool.confirm"],
 "unchanged": false}
```

| Reason | When |
|---|---|
| `invalid_params` | Bad `public_key` (not base64, not P-256, non-canonical DER), bad `key_kind` or `origin`, `previous_owner_auth` sent while unregistered. |
| `owner_auth_required` | `owner_auth` missing; rotation without `previous_owner_auth`. |
| `owner_auth_invalid` | Any envelope check (§6.3.3), including a `previous_owner_auth` whose nonce or time differs, or that the current key didn't sign. |
| `expired` | The nonce is past its TTL. |
| `store_unavailable` | Damaged store, audit failure, write failure, or the store changed during the request. |

### 7.4 The `owner_auth` envelope on covered requests

Every request to a method in `OWNER_AUTH_METHODS` that needs owner auth (§6.2.5) carries:

| Field | Type | Constraint |
|---|---|---|
| `v` | int | `1` |
| `nonce` | string | From `owner_auth.challenge {method: <this method>}` on this connection, unused, < 60 s old. |
| `issued_at_ms` | int | The app's wall clock when it signed. Within ±30 s of the nonce's issue time and the backend's now. |
| `key_fp` | string | The registered key's fingerprint. |
| `sig` | string | Standard base64 of the DER ECDSA P-256 / SHA-256 signature over `signing_payload(method, params_sha256(params), nonce, issued_at_ms)` (§6.1.1). |

The app keeps sending `owner_authenticated: true` beside it (P8-D14). It is excluded from the
digest, along with `correlation_id`.

Guard approval in signed mode (`docs/computer-use-live-protocol.md` C9 gains this example as
`tool.confirm.once.signed`):

<!-- example: owner_auth.tool_confirm.guard -->
```json
{"request_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12", "approved": true, "scope": "once",
 "correlation_id": "6F1C2D3E-0000-4000-8000-000000000001",
 "owner_auth": {"v": 1, "nonce": "oan-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
                "issued_at_ms": 1761223325000, "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
                "sig": "MEYCIQCxSRpVNTY1/AAvS5jkLIWm1inOgZdMewuXhkD6KFRRCgIhAPY1VHqke5EP/WrtMwhxyXk2z2ii4oY6EXMR+ypdjF1c"}}
```

`params_sha256 = d7380ff11a6ccc2c741a31c671d54528afb6a9b3d49f2dd2cf53380cdffc5403`, computed over
`{"approved":true,"request_id":"3c1f5a7b9d2e4f60a8b1c3d5e7f90a12","scope":"once"}`.

T0 card answer:

<!-- example: owner_auth.tool_confirm.card -->
```json
{"request_id": "approval-5b0e7c1a-2f4d-4c6b-9a8e-3d1f0b2c4e6a", "approved": true, "decision": "once",
 "owner_authenticated": true,
 "owner_auth": {"v": 1, "nonce": "oan-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
                "issued_at_ms": 1761223325000, "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
                "sig": "MEUCIFVyXt0JCfS9MlKzUDARUdERSe11wLlb2fXpERJ+B0QbAiEAunygeXNQKB3jEY/fQTcYu+Q/k8I0meDGjJsa8kOk6xw="}}
```

`params_sha256 = 31447470c2f6e720d71ebc1c826ebf090b79b9a1ab0efd2341b291fc0a0bd0c8`.

A P3 `folders.add`. Its params are whatever P3 defines; this example uses `path` and `mode`. The
`nonce` was issued for `method: "folders.add"`.

<!-- example: owner_auth.folders_add -->
```json
{"path": "/Users/me/Downloads", "mode": "readWrite", "owner_authenticated": true,
 "owner_auth": {"v": 1, "nonce": "oan-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
                "issued_at_ms": 1761223325000, "key_fp": "5a7a78cca4a0f420d9bc62bb669c3c27",
                "sig": "MEYCIQDnC+oR1068c6mQJ1sxPvim4EZ+BSnszul+dI10JZtYXgIhAIWkFwISWgVRbd2fORqIIl+rQo8UWkV0nn4Xgb3hf7Sd"}}
```

`params_sha256 = c15a29ca834c7ebd902857b2142fdbd5709e09e8b9f528944bf7a2b15ef5a1c6`.

### 7.5 Event `owner_auth.changed` (broadcast, D-10)

- Domain `owner_auth`, action `changed`.
- Sent through `broadcast_lifecycle`, so it carries the global `seq`.
- Payload: `{mode, state, key_fp, generation}`.
- Sent after a registration commit, an applied reset, and a record that vanished.
- **Ordering:** after the store write. A client that reads `owner_auth.status` after the event
  sees at least that generation.

<!-- example: event.owner_auth.changed -->
```json
{"mode": "signed", "state": "unregistered", "key_fp": null, "generation": 3}
```

### 7.6 Errors

```json
{"jsonrpc": "2.0", "id": "rpc-77", "type": "error",
 "error": {"code": -32600, "message": "That confirmation expired. Try again.",
           "data": {"reason": "expired", "owner_auth_state": "registered", "mode": "signed"}}}
```

| `data.reason` | Code | Message (display only; the UI branches on the reason) |
|---|---|---|
| `invalid_params` | −32602 | Names the bad field. |
| `owner_auth_required` | −32600 | "Set up Touch ID confirmation first (Settings › Privacy › Owner Confirmation)." / "This needs a Touch ID–signed confirmation." / for a boolean-only request: "Update AI Agent: this Mac now requires a Touch ID–signed confirmation for this. Nothing was changed." |
| `owner_auth_invalid` | −32600 | "The confirmation couldn't be verified. Nothing was changed." |
| `expired` | −32600 | "That confirmation expired. Try again." |
| `busy` | −32600 | "Too many confirmation attempts. Wait a minute and try again." |
| `store_unavailable` | −32603 | "Owner confirmation is unavailable right now. Nothing was changed." |

`data.owner_auth_state` and `data.mode` are informational extras. No new reason is introduced
(D-24).

### 7.7 Compatibility

- **Old app, signed backend.** Old apps never call `owner_auth.*`. They ignore `owner_auth`
  domain events (`AppState.swift:3158-3186`, `default: break`). Their boolean-only owner answers
  get `owner_auth_required` with the "Update AI Agent" message. Tightenings, denials and
  non-owner-auth approvals work as before.
- **New app, old backend.** The `owner_auth.*` features are absent, so the app sends only the
  boolean (today's path).
- **Asserted backend.** The app sends both. The boolean decides; the envelope is ignored.
  `owner_auth.challenge` still works so registration can happen ahead of the switch.
- **Computer-use wire.** `ui.guard` is unchanged. An approving `tool.confirm` for an `owner_auth:
  true` card may carry `owner_auth`. `docs/computer-use-live-protocol.md` §3 and C9 gain one
  paragraph and the example above. The backend that checks it is the only consumer.

## 8. Security analysis

| Threat | Mitigation | Test |
|---|---|---|
| A process holding only the IPC token (another local process, a remote Tailscale client) approves a high-risk card or loosens a setting | Signed mode ignores the boolean (P8-D14). The signing key is in the SE and needs Touch ID or the password. | `tests/unit/test_owner_auth_signed.py::test_signed_mode_refuses_asserted_boolean` |
| Replay of a captured signed request | Single-use nonce, consumed on the first attempt. | `test_owner_auth_signed.py::test_nonce_is_single_use` |
| A nonce stolen from another connection | Bound to `client.address`; not consumed by the wrong connection. | `test_owner_auth_signed.py::test_nonce_bound_to_connection` |
| Late use of a signature | 60 s monotonic TTL; `issued_at_ms` within ±30 s. | `test_owner_auth_signed.py::test_expired_nonce_refused_with_expired`, `::test_issued_at_skew_bounds` |
| Parameter substitution (a signature for card A used on card B, or for `~/Downloads` used on `/`) | `params_sha256` covers every non-excluded key. | `test_owner_auth_signed.py::test_signature_binds_exact_params` |
| Cross-method reuse | `method` is in the payload and bound to the nonce. | `test_owner_auth_signed.py::test_signature_binds_method`, `test_owner_auth_challenges.py::test_wrong_method_consumes_and_refuses` |
| Canonicalisation ambiguity (float vs int, NFC, key order, escapes) | Strict canonical form (P8-D1), shared vectors, decoded values only (P8-D18). | `test_owner_auth_canonical.py::test_vectors_match`, `::test_rejected_vectors_raise`; Swift `OwnerAuthCanonicalTests.vectorsMatch` |
| An excluded key smuggles meaning | Exactly four keys excluded, all transport or proof. Handlers never act on them in signed mode. | `test_owner_auth_canonical.py::test_excluded_keys_are_exactly_four`, `test_owner_auth_call_sites.py::test_signed_mode_ignores_owner_authenticated` |
| A rogue client registers its key first (TOFU race) | First write wins (generation check). Later keys need the old key's signature. Every registration is audited. The app shows a foreign-key warning when the registered fp isn't its own. | `test_owner_auth_ipc.py::test_concurrent_tofu_first_wins`, `::test_rotation_requires_old_key_signature`; Swift `OwnerAuthServiceTests.foreignKeyFailsClosed` |
| Registering a key the registrant doesn't hold | Proof-of-possession signature by the new key. | `test_owner_auth_ipc.py::test_register_requires_proof_of_possession` |
| Rotation with a forged "previous" signature | It must verify against the stored key over the same payload, nonce and time. | `test_owner_auth_ipc.py::test_previous_signature_must_match_payload_and_key` |
| The model calls `owner_auth.*` | IPC handlers only; no schema, tool or routing entry. | `tests/regression/test_ui_only_methods_unreachable.py::test_owner_auth_methods_unreachable` (X-9 extension) |
| The model resets the key through the files tool | The data folder is always blocked (X-7). | `tests/regression/test_owner_auth_unreachable_by_model.py::test_files_tool_cannot_touch_owner_auth_files` |
| The model resets the key through the shell | Writes to `~/Library` denied; the data folder hard-denied (P8-D15); grants refused; securityd unreachable; the tool refuses agent ancestry. | `test_owner_auth_unreachable_by_model.py::test_shell_grant_into_app_data_dir_refused`; Swift `ShellAppDataDenialTests.appDataDirIsHardDeniedEvenWhenNamedExactly`, `.securityToolCannotReadKeychainInSandbox`; `test_owner_auth_reset.py::test_reset_tool_refuses_inside_ai_agent`, `::test_reset_tool_refuses_root`, `::test_reset_tool_requires_tty` |
| A forged reset request | Must be sealed with the owner-auth purpose key (needs the master key from the Keychain). | `test_owner_auth_reset.py::test_unsealed_reset_request_is_rejected`, `::test_wrong_aad_reset_request_is_rejected` |
| The reset tool creates a master key on a machine that has none | It uses `_load_from_keychain` only; exit 13. | `test_owner_auth_reset.py::test_reset_tool_never_creates_master_key` |
| Store tamper or unsafe file | `damaged` → fail closed. | `test_owner_key_store.py::test_tampered_record_is_damaged`, `::test_unsafe_file_is_damaged` |
| Silent downgrade to asserted | Only the exact env value `asserted`; unknown values → signed; audited at every start; Settings shows "Off". | `tests/regression/test_owner_auth_default_signed.py::test_default_is_signed`, `::test_unknown_mode_is_signed`, `::test_mode_audited_at_start` |
| Signature, key or nonce leaks into the audit | Field lists fixed (§6.3.4); `params_sha256_16` only. | `test_owner_auth_signed.py::test_audit_never_contains_signature_key_or_nonce` |
| Challenge flooding, signature guessing | P8-D13 limits and lockout. | `test_owner_auth_challenges.py::test_rate_limits`, `::test_lockout_after_five_invalid` |
| A computer-use guard approved without a signature | Signed-mode check for `owner_auth` guards. | `tests/unit/test_cu_owner_auth_signed.py::test_owner_auth_guard_requires_signature` |
| Computer-use real-click or latch bypass | Unchanged code paths; signing happens after the real click and before the latch. | Swift `LiveOverlaySignedGuardTests.signedAllowRunsClickThenSignThenLatchThenAnswer` plus the §6.6 list |
| A UI path signs something other than what it sends | Proofs are keyed by (method, digest); `sendRPC` attaches only an exact match; single use. | Swift `OwnerProofVaultTests.proofAttachesOnlyToIdenticalParams`, `.proofIsSingleUse`, `OwnerAuthCoverageTests.everyRequiredAuthCallBindsARequest` |
| One Touch ID authorises several actions | Fresh context per attempt, reuse 0, invalidated after one signature. | Swift `OwnerAuthServiceTests.freshContextPerSignatureAndInvalidated` |
| Agent text in the system prompt | Reasons are fixed copy (`OwnerAuthCopy`). | Swift `OwnerAuthServiceTests.reasonsAreFixedCopy` |
| Tests touch the production Keychain | No default keychain; in-memory fakes; gated real tests use a temporary file keychain. | Swift `OwnerAuthCoverageTests.testsNeverUseProductionOwnerKeyStore` |

**What the UI must NOT do**
- Build an `owner_auth` object anywhere except `OwnerAuthService`. Reuse, cache or display a
  signature or nonce.
- Sign params it didn't build from the owner's own choice, or send params other than the ones it
  signed. Every call site uses one shared params builder for both.
- Reuse an `LAContext` across attempts, or put agent text in a prompt reason.
- Register or rotate without an explicit owner gesture: the Set Up or Replace Key button, or Allow
  on a card. Offer a software-key fallback, or a "delete key" button. Recovery is the script.
- Treat `OwnerAuthService.availability` as authority. The backend decides; the app only explains.
- Weaken any C-ruling. C1 (the union rule: the UI adds auth, never removes it), C2, C19 and the
  computer-use real-click rules are unchanged.

**What the model can and cannot reach**
- **Cannot:**
  - `owner_auth.*` (not tools, D-21);
  - the SE key: the app process holds the blob, and the agent's sandboxed shell can't reach
    securityd;
  - the store and reset files (X-7, P8-D15);
  - a signature: every signature needs an owner gesture and Touch ID or the password.
- **Can (as today):** propose actions whose cards the owner may approve. A signature binds the
  owner's answer to the host-built card id and decision, not to model text.
- An owner-approved `sudo` card runs as root outside every sandbox and could undo any of this. That
  is the existing meaning of that high-risk, now signed, approval.

**Residual risks (accepted, documented)**
- **Malware running as the owner's user** can rewrite the backend, its `.env` or its store, and can
  ask the SE to sign with the stolen blob. That last one still needs the owner's Touch ID or
  password, behind a system prompt showing the calling app. P8 does not defend against this; the `.env` and source part is closed by A-2 (P0-D15).
- **TOFU:** the first registrant is trusted. Detection is the app's foreign-key warning and the
  audit; there is no hardware attestation.
- **Rollback:** a restored older sealed `owner_auth.bin` (same master key) is accepted. Writing
  there needs the same access as deleting it.
- **No Secure Enclave** (2019 iMac without T2, VMs): no signed mode; the owner must opt into
  asserted (P8-D7).

## 9. Work packages

```text
WP8.1 canonical + vectors ──┬─> WP8.2 backend store/verifier/handlers ──┬─> WP8.3 reset tool + shell hardening
                            │                                           └─> WP8.4 call-site enforcement (incl. CU)
                            └─> WP8.5 app key/service/registration ──────────> WP8.6 app call sites ─> WP8.7 signed by default
```

**Why each WP leaves both apps working:**
- WP8.2–WP8.6 ship with `_DEFAULT_OWNER_AUTH_MODE = "asserted"`, so nothing changes unless the
  owner sets `AI_AGENT_OWNER_AUTH_MODE=signed`.
- WP8.5 and WP8.6 sign only when the three features are present, and asserted backends ignore the
  envelope.
- WP8.7 flips the default after everything else has landed.

### WP8.1 · Canonical form and shared vectors (S; depends on P0)

**Files**
- Create `agent_host/contracts/types/owner_auth_canonical.py` (§6.1.1).
- Create `tests/fixtures/owner_auth/vectors.json` (§6.1.1 table).
- Create `scripts/owner_auth_vectors.py`: dev-only; regenerates the `python_signed_*` cases; refuses
  to edit the other sections.
- Create `tests/unit/test_owner_auth_canonical.py`.
- Create `ui/AIAgentUI/Security/OwnerAuth/OwnerAuthCanonical.swift` (§10.2).
- Create `ui/Tests/AIAgentUITests/SecurityTests/OwnerAuthCanonicalTests.swift`.
- Modify `docs/redesign-protocol.md`: new section "Owner signatures › Canonical form", with the
  rules of §6.1.1 and a pointer to the fixture.

**Steps**
1. Write the `canonical`, `rejected`, `params` and `payloads` cases by hand from the rules; they are
   the contract.
2. Write the Python tests and watch them fail.
3. Implement the module.
4. Run `scripts/owner_auth_vectors.py` to add `python_signed_*`.
5. Write the Swift encoder and tests. Run the gated recorder, paste `swift_signed_*`, and make both
   sides verify both signatures.

**Tests**
- `test_owner_auth_canonical.py::test_vectors_match`: *Given* each `canonical` case, *when*
  canonicalised after `json.loads`, *then* the bytes and SHA-256 equal the fixture.
- `::test_rejected_vectors_raise`: *given* each `rejected` case, *then* `CanonicalError`.
- `::test_params_digest_drops_exactly_excluded_keys`: *given* `t0_card` with `owner_authenticated`
  and `correlation_id`, *then* the digest equals the one without them; *and* adding any other key
  changes it.
- `::test_excluded_keys_are_exactly_four`: `EXCLUDED_PARAM_KEYS` equals the four names.
- `::test_payload_vectors_match`: `signing_payload` equals `payload_utf8`.
- `::test_signature_vectors_verify`: Python and Swift signatures valid; tampered, wrong key and
  raw r‖s invalid.
- `::test_bool_is_not_int`: `{"a": true}` and `{"a": 1}` give different bytes.
- `::test_no_nfc_normalisation`: decomposed and precomposed `é` give different digests.
- Swift `OwnerAuthCanonicalTests`:
  - `vectorsMatch`, `rejectedVectorsFail`, `paramsDigestDropsExcludedKeys`, `payloadVectorsMatch`,
    `signatureVectorsVerify` (CryptoKit `P256.Signing.PublicKey(derRepresentation:)`);
  - `nsNumberBoolStaysBool`: `JSONSerialization` `true` → `.bool`, `1` → `.int`, `1.0` →
    failure;
  - `recordSwiftSignature`: runs only with `AIAGENT_UI_RECORD_OWNER_AUTH_VECTORS=1`; prints the
    signature and never writes.

**Acceptance.** These commands pass:
- `poetry run pytest tests/unit/test_owner_auth_canonical.py -q`
- `swift test --package-path ui --filter OwnerAuthCanonicalTests`
- `poetry run pytest tests/unit/test_architecture_rules.py -q`

### WP8.2 · Backend: store, challenges, signed verifier, `owner_auth.*` (L; depends on WP8.1, P0, P4)

**Files**
- Modify `agent_host/contracts/types/owner_auth.py`: §6.1.2 additions (and `OwnerAuthClaim` /
  `OwnerAuthResult` fields if P0 lacks them).
- Modify `agent_host/contracts/ports/owner_auth.py`: `mode`, `OwnerAuthAuthority`.
- Modify `agent_host/adapters/ipc/owner_auth_asserted.py`: `mode = "asserted"` if P0 didn't add it.
- Create `agent_host/adapters/ipc/owner_key_store.py` (§6.3.1).
- Create `agent_host/adapters/ipc/owner_auth_challenges.py` (§6.3.2).
- Create `agent_host/adapters/ipc/owner_auth_signed.py` (§6.3.3, §6.3.4).
- Create `agent_host/core/use_cases/manage_owner_auth.py` (§6.2.1).
- Modify `agent_host/config.py`: `owner_auth_mode`, `_DEFAULT_OWNER_AUTH_MODE = "asserted"`.
- Modify `agent_host/composition.py`: `build_owner_auth`, `register_owner_auth_handlers`.
- Modify `agent_host/main.py`: §6.4 lines (≤ 6).
- Modify `.env.example`: `# AI_AGENT_OWNER_AUTH_MODE=signed   # signed (default) | asserted
  (explicit opt-in: trusts the app's Touch ID claim without a signature)`.
- Modify `docs/redesign-protocol.md`: §7.1–§7.6 with their examples.
- Modify `tests/unit/test_redesign_protocol_doc.py`: `test_owner_auth_examples_verify`.
- Create `tests/unit/owner_auth_fakes.py`:
  - `SoftwareOwnerKey(scalar_hex=None)` with `.spki_der`, `.spki_b64`, `.fp` and
    `.envelope(method, params, nonce, issued_at_ms) -> dict`;
  - `signed(params, key, challenge) -> dict` (params plus `owner_auth`);
  - `FakeClock`;
  - `RecordingAudit(fail=False)`.
- Create the tests below.
- Modify `tests/regression/test_ui_only_methods_unreachable.py`.

**Steps**
1. Write the security tests (all files below); they fail.
2. Contracts.
3. `OwnerKeyStore`.
4. `ChallengeStore`.
5. `SignedOwnerAuth`.
6. Handlers.
7. Config, composition and `main.py`.
8. Doc and doc test.
9. Extend X-9.
10. Run the full suite and record the counts.

**Tests**
- `tests/unit/test_owner_key_store.py`:
  - `test_missing_is_unregistered`: *given* no file, *then* `unregistered`, generation 0.
  - `test_round_trip`: *given* a saved registered record, *then* `load` returns the same key and fp.
  - `test_atomic_replace_leaves_old_or_new`: *given* `os.replace` patched to raise, *then* the old
    record still loads.
  - `test_tampered_record_is_damaged`: *given* one flipped ciphertext byte, *then* `damaged`
    (`tampered` or `unreadable`).
  - `test_unsafe_file_is_damaged`: *given* a symlink, mode 0644 or another uid, *then* `damaged`.
  - `test_newer_schema_fails_closed`: *given* `schema_version: 2`, *then* `damaged`
    (`newer_schema`).
  - `test_fp_mismatch_is_tampered`: *given* a record whose `key.fp` doesn't match its SPKI, *then*
    `damaged`.
  - `test_history_capped_at_16`: *given* 20 rotations, *then* 16 history entries, oldest dropped.
  - `test_store_is_per_data_dir`: two data dirs are independent.
- `tests/unit/test_owner_auth_challenges.py`:
  - `test_nonce_format_and_entropy`: 1,000 nonces match `NONCE_RE` and are unique.
  - `test_take_consumes_once`: a second take → `replayed`.
  - `test_wrong_connection_not_consumed`: take from B → `wrong_connection`; then A → `ok`.
  - `test_expired_reported_then_forgotten`: past the TTL → `expired`; after 5 min → `unknown`.
  - `test_wrong_method_consumes_and_refuses`: a nonce issued for `folders.add` taken for
    `tool.confirm` → `wrong_method`, then `replayed`.
  - `test_rate_limits`: the 9th outstanding, the 31st per minute and the 257th global → `busy`.
  - `test_lockout_after_five_invalid`: the 5th `note_invalid` returns True; `issue` → `busy` for
    10 min; other connections unaffected.
  - `test_forget_connection_drops_nonces`; `test_clear_drops_all`.
- `tests/unit/test_owner_auth_signed.py`:
  - `test_signed_mode_refuses_asserted_boolean`: *given* registered, *when* params carry only
    `owner_authenticated: true`, *then* `owner_auth_required`, and the message contains "Update
    AI Agent".
  - `test_valid_signature_accepted`: `ok`, `via == "signed"`, `owner_auth_verified` audited.
  - `test_nonce_is_single_use`: the same request twice → the second is `owner_auth_invalid`
    (`replayed`).
  - `test_nonce_bound_to_connection`: signed with A's nonce, sent from B → invalid; A's nonce
    still usable by A.
  - `test_unknown_nonce_is_invalid`; `test_expired_nonce_refused_with_expired`.
  - `test_issued_at_skew_bounds`: ±30,000 ms accepted; 30,001 refused (`clock`).
  - `test_signature_binds_exact_params`: sign `request_id=A`, send `request_id=B` → invalid
    (`signature`).
  - `test_signature_binds_method`: a payload signed for `folders.add` sent as `tool.confirm` →
    invalid.
  - `test_key_mismatch_refused`; `test_non_canonical_params_refused`: a float in the params →
    invalid (`params`).
  - `test_malformed_envelope_refused`: extra key, bad base64, `v: 2`, bool `issued_at_ms`,
    73-byte signature.
  - `test_damaged_store_fails_closed`: `store_unavailable`.
  - `test_unregistered_requires_registration`: `owner_auth_required`; `owner_auth_state ==
    "unregistered"`.
  - `test_audit_failure_fails_closed`: *given* `RecordingAudit(fail=True)` and a valid signature,
    *then* `store_unavailable`.
  - `test_audit_never_contains_signature_key_or_nonce`: no audit record contains the signature,
    the SPKI base64 or the nonce string.
  - `test_record_vanishing_is_audited_and_unregisters`.
- `tests/unit/test_owner_auth_ipc.py`:
  - `test_status_shape_matches_doc`: the reply validates against the §7.1 example's keys and types.
  - `test_challenge_refuses_unknown_method`; `test_challenge_unregistered_only_for_register`.
  - `test_tofu_registration`: `state == "registered"`, `via == "tofu"`, audit before save,
    broadcast.
  - `test_register_requires_proof_of_possession`: signed by another key → `owner_auth_invalid`.
  - `test_register_same_key_is_unchanged`: `unchanged: true`, no new audit.
  - `test_rotation_requires_old_key_signature`: no `previous_owner_auth` → `owner_auth_required`.
  - `test_previous_signature_must_match_payload_and_key`: a different nonce or time, or signed by
    a third key → invalid.
  - `test_previous_owner_auth_refused_when_unregistered`: `invalid_params`.
  - `test_non_p256_or_noncanonical_spki_refused`: P-384, Ed25519, a compressed point, trailing
    bytes → `invalid_params`.
  - `test_concurrent_tofu_first_wins`: two prepared registrations, commit both → the second gets
    `store_unavailable`.
  - `test_commit_failure_after_audit_reports_store_unavailable`: `owner_key_register_failed`
    audited.
  - `test_audit_written_before_store`: an audit failure leaves no file.
  - `test_changed_broadcast_after_commit`: one `owner_auth.changed` with the new generation.
  - `test_owner_auth_methods_registered_in_features`: `auth.hello` features contain the three
    methods.
- `tests/unit/test_owner_auth_config.py::test_mode_parsing`: `asserted`, `Asserted`, `signed`,
  unset (the WP's default) and `bogus` (signed plus a warning).
- `tests/regression/test_ui_only_methods_unreachable.py::test_owner_auth_methods_unreachable`: no
  schema, function declaration, routing entry or device-proxy name mentions `owner_auth`.
- `tests/unit/test_redesign_protocol_doc.py::test_owner_auth_examples_verify`: every example
  signature in §7 verifies against its example key and payload; every example digest recomputes.

**Acceptance**
- `poetry run pytest -q` is green, with counts against the baseline.
- `poetry run ruff check .` and `poetry run mypy agent_host` are clean.
- With the env unset, a manual `auth.hello` lists `owner_auth.challenge`, and every existing
  approval behaves as before.

### WP8.3 · Reset tool, script and app-data hardening (M; depends on WP8.2)

**Files**
- Create `agent_host/tools/reset_owner_key.py` (§6.3.7).
- Create `scripts/reset-owner-key.sh` (§6.3.7), mode 0755.
- Modify `ui/AIAgentUI/Services/Shell/SandboxProfile.swift`: `appDataDirectory(home:)`.
- Modify `ui/AIAgentUI/Services/Shell/ShellSession.swift:439`: hard-deny it (P8-D15).
- Modify `agent_host/adapters/tools/shell/classifier.py`: only if
  `test_shell_grant_into_app_data_dir_refused` fails after P0/P3. Then add `memory_root.parent`
  as a refused grant root (§6.3.8).
- Modify `docs/redesign-protocol.md`: "Owner signatures › Lost key" (what the script does, exit
  codes, what it can't do).
- Create `tests/unit/test_owner_auth_reset.py`.
- Create `tests/regression/test_owner_auth_unreachable_by_model.py`.
- Create `ui/Tests/AIAgentUITests/ShellTests/ShellAppDataDenialTests.swift`.

**Steps:** tests first, then the tool, then the script, then the shell change.

**Tests**
- `test_owner_auth_reset.py`:
  - `test_reset_tool_refuses_root`: `os.geteuid` patched to 0 → exit 10.
  - `test_reset_tool_requires_tty`: stdin not a tty → exit 11.
  - `test_reset_tool_refuses_inside_ai_agent`: a fake `ps` chain containing `AIAgentApp`,
    `sandbox-exec` or `python -m agent_host.main` → exit 12, and no file is written.
  - `test_reset_tool_never_creates_master_key`: `_load_from_keychain` returns None → exit 13;
    `get_or_create_master_key` is never called.
  - `test_reset_request_is_sealed_and_applied`: *given* registered, *when* the tool writes and
    the backend refreshes, *then* `unregistered`, `owner_key_reset` audited, the request removed,
    history has the retired fp.
  - `test_reset_audited_before_store`: an audit failure → the store is unchanged, the request
    remains, verification `store_unavailable`.
  - `test_reset_is_idempotent_after_crash`: a request whose `reset_id` equals `last_reset` →
    removed, no second audit.
  - `test_unsealed_reset_request_is_rejected`: a plaintext file → `owner_key_reset_rejected`,
    still registered.
  - `test_wrong_aad_reset_request_is_rejected`: sealed with `owner-auth:v1` instead of the reset
    AAD → rejected.
  - `test_reset_applies_while_running_and_voids_nonces`: an outstanding nonce → `unknown` after
    the reset.
  - `test_reset_recovers_damaged_store`: damaged plus a valid request → `unregistered`.
  - `test_script_is_valid_bash`: `bash -n scripts/reset-owner-key.sh` exits 0.
  - `test_script_refuses_without_tty`: running the script with stdin from `/dev/null` exits non-zero
    and writes nothing.
- `tests/regression/test_owner_auth_unreachable_by_model.py`:
  - `test_files_tool_cannot_touch_owner_auth_files`: files `read`, `info`, `propose` (rename, copy
    to or from) on `<data_dir>/owner_auth.bin` and `owner_auth.reset` → refused `blocked_path`.
  - `test_shell_grant_into_app_data_dir_refused`: the classifier assessment of
    `printf x > "$HOME/Library/Application Support/AIAgent/owner_auth.reset"` yields no grant for
    that path (refused or outside-and-refused).
  - `test_reset_tool_not_model_reachable`: no schema, tool list or `system_prompt.py` text
    mentions `reset_owner_key` or `owner_auth`.
- Swift `ShellAppDataDenialTests` (real `/usr/bin/sandbox-exec`, fake HOME, as in
  `ShellGrantProtectionTests`):
  - `appDataDirIsHardDeniedEvenWhenNamedExactly`: `extraWritePaths` = the exact reset path → the
    write fails and the file doesn't exist.
  - `appDataDirDeniedUnderFolderGrant`: a grant of `~/Library/Application Support` → the data
    folder is still denied.
  - `securityToolCannotReadKeychainInSandbox`: `/usr/bin/security find-generic-password -s
    aiagent-p8-test-<uuid>` exits 44 ("not found") outside the sandbox and any other non-zero
    status inside it. It looks up a random nonexistent service, so no real item is read.

**Acceptance**
- `poetry run pytest tests/unit/test_owner_auth_reset.py tests/regression/test_owner_auth_unreachable_by_model.py -q`
- `swift test --package-path ui --filter "ShellAppDataDenialTests|ShellGrantProtectionTests"`
- On a dev Mac, by hand: `./scripts/reset-owner-key.sh` with the backend running → the status
  becomes `unregistered` and the audit shows `owner_key_reset`. Only when the owner asks; see the
  memory rule on live tests.

### WP8.4 · Enforcement at every call site, computer use included (M; depends on WP8.2)

**Files**
- Modify `agent_host/core/handlers/infrastructure.py`:
  - §6.2.2 and §6.2.3;
  - `_computer_guard_owner_auth` (init, unregister, `_deny_session_approvals`);
  - §6.2.4;
  - `_send_owner_auth_refusal`;
  - the new `__init__` keywords.
- Modify `agent_host/adapters/ipc_approval.py`: §6.3.5.
- Modify `agent_host/computer_use/live_ipc.py`: §6.3.6 (one keyword, one `if`).
- Modify `agent_host/main.py`: pass `approval_owner_auth` and `owner_auth_authority` (§6.4).
- P3, P4 and P5 use cases, only where needed:
  - the claim is built with `OwnerAuthClaim.from_params(client.address, request.params)`;
  - the method is passed as a literal;
  - `rules.restore` calls `verify` (P8-D16) if P4 didn't.
- Modify `docs/computer-use-live-protocol.md`: §3 `tool.confirm` gains the
  `tool.confirm.once.signed` example. C9 gains: "In signed mode (`AI_AGENT_OWNER_AUTH_MODE=signed`)
  an approving `tool.confirm` for a card with `owner_auth: true` also carries `owner_auth`
  (`docs/redesign-protocol.md`, Owner signatures). The backend verifies it before it resolves the
  guard. A missing or invalid signature is refused and the guard stays pending until `timeout_s`."
- Modify `docs/computer-use.md` (the owner-authentication paragraph near line 197): the same
  sentence in plain words.
- Create `tests/unit/test_owner_auth_call_sites.py`.
- Create `tests/unit/test_cu_owner_auth_signed.py`.
- Modify `tests/unit/test_cu_live_protocol_doc.py`: `test_signed_tool_confirm_example_verifies`.

**Steps**
1. Run the coverage scan (§6.2.5). Any `verify("<m>"…)` call site not in `OWNER_AUTH_METHODS` is
   added to the set and to the §6.2.5 table in this PR.
2. Write the security tests.
3. T0 path.
4. Guard hook and check.
5. Disconnect.
6. Call-site claims.
7. Docs.

**Tests**
- `test_owner_auth_call_sites.py`:
  - `test_every_verify_call_is_listed`: the AST rule of §6.2.5.
  - `test_t0_card_stays_pending_on_invalid_signature`: *given* a pending `requires_owner_auth`
    card in signed mode, *when* `tool.confirm` once arrives with a bad signature, *then* an error
    with `owner_auth_invalid`, the future not done, and no `approval_responses` entry.
  - `test_t0_card_resolves_once_with_valid_signature`: the future is `True`; `_decide` →
    `"once"`.
  - `test_t0_deny_needs_no_signature`: a deny with no envelope resolves `"deny"`.
  - `test_t0_card_without_owner_auth_needs_no_signature`: a medium card, once, no envelope →
    resolves.
  - `test_old_app_boolean_refused_with_update_message`: only `owner_authenticated: true` →
    `owner_auth_required`, the message contains "Update AI Agent".
  - `test_asserted_mode_ignores_envelope`: asserted mode, boolean plus a garbage envelope → `once`.
  - `test_asserted_mode_t0_unchanged`: asserted mode, required card, no boolean → resolves deny,
    as today.
  - `test_signed_mode_ignores_owner_authenticated`: a valid signature with
    `owner_authenticated: false` → once.
  - `test_folders_add_requires_signature`; `test_folders_set_mode_widening_requires_signature`.
  - `test_permissions_loosen_requires_signature_tighten_does_not`.
  - `test_rules_restore_requires_signature`.
  - `test_plan_approve_high_risk_requires_signature`: when `plan.approve` isn't registered (P5 not
    merged), it asserts that fact and returns. Not a skip.
  - `test_refusal_audits_owner_auth_failed_without_values`.
  - `test_infrastructure_receives_owner_auth_verifier`: *given* the real composition with
    `AI_AGENT_OWNER_AUTH_MODE=signed`, *then* `infra._owner_auth_verifier` is the composed
    `SignedOwnerAuth` and `infra._approval_owner_auth is approval_port.owner_auth_requirements`.
- `test_cu_owner_auth_signed.py` (uses `tests/unit/cu_live_fakes.py`):
  - `test_owner_auth_guard_requires_signature`: *given* a `run_shell` guard in signed mode, *when*
    `tool.confirm {approved: true, scope: "once"}` has no envelope, *then* an
    `owner_auth_required` error and the guard still pending.
  - `test_owner_auth_guard_valid_signature_resolves_once`.
  - `test_guard_signature_binds_scope`: signed for `once`, sent with `task` → invalid.
  - `test_guard_without_owner_auth_needs_no_signature`: a `send_submit` card → resolves without an
    envelope.
  - `test_guard_deny_needs_no_signature`.
  - `test_guard_refusal_leaves_card_pending_until_timeout`: with `timeout_s` 0.2, *then*
    `guard_resolved` `timeout` and no act sent.
  - `test_asserted_mode_guard_unchanged`: asserted mode, no envelope → resolves once.
  - `test_owner_auth_set_cleared_on_unregister_and_stop`.
  - `test_hook_registered_before_card_is_sent`: the outbox fake asserts the id is in the set when
    the `ui` guard message is sent.
- `test_cu_live_protocol_doc.py::test_signed_tool_confirm_example_verifies`.

**Acceptance**
- Full `poetry run pytest` green, with every §6.6 Python suite unchanged and green.
- Ruff and mypy clean.

### WP8.5 · App: SE key, presence, signing service, registration UI (L; depends on WP8.1; live against WP8.2)

**Files.** Create:
- `ui/AIAgentUI/Security/OwnerAuth/OwnerAuthWire.swift`
- `ui/AIAgentUI/Security/OwnerAuth/OwnerKeyStore.swift`
- `ui/AIAgentUI/Security/OwnerAuth/OwnerPresence.swift`
- `ui/AIAgentUI/Security/OwnerAuth/OwnerProofVault.swift`
- `ui/AIAgentUI/Security/OwnerAuth/OwnerAuthService.swift`
- `ui/AIAgentUI/Security/OwnerAuth/OwnerAuthorizer.swift`
- `ui/AIAgentUI/Views/Settings/OwnerConfirmationSection.swift`

Modify:
- `IPCClient.swift`: §10.3.
- `AppState.swift`: §10.5.
- `PrivacySettingsPane.swift`: insert the section.
- `OnboardingView.swift` and `OnboardingModel.swift`: the row (§10.6).

Add the new files to `ui/AIAgent.xcodeproj/project.pbxproj` the way the redesign waves did;
SwiftPM picks them up by folder.

Tests:
- `SecurityTests/OwnerAuthTestSupport.swift` (macOS). It holds:
  - `InMemoryOwnerKeyFactory`: a CryptoKit **software** `P256.Signing.PrivateKey` that never
    touches the SE or a keychain; `blob` = its `rawRepresentation`;
  - `FakePresence`: records each context and its `signaturesMade` and `invalidated`, and can be
    set to grant, cancel or fail;
  - `FakeOwnerAuthIPC`: a scripted status, challenge and register, and records calls;
  - and reuses `InMemoryKeychain`.
- `SecurityTests/OwnerKeyStoreTests.swift`
- `SecurityTests/OwnerKeyStoreFileKeychainTests.swift` (gated)
- `SecurityTests/OwnerSecureEnclaveTests.swift` (gated)
- `SecurityTests/OwnerProofVaultTests.swift`
- `SecurityTests/OwnerAuthServiceTests.swift`
- `Redesign/T11/OwnerConfirmationSectionTests.swift`
- `Redesign/T12/OnboardingOwnerKeyTests.swift`

**Steps**
1. **Hardware proof first.** Write `OwnerSecureEnclaveTests`, gated by `AIAGENT_UI_SE_TESTS=1`, and
   run it on the dev Mac with the app's signing identity:
   - create a CryptoKit SE key with access control `[.privateKeyUsage]` (no presence flag, so no
     prompt);
   - rebuild it from `dataRepresentation`;
   - sign a vector payload;
   - verify it with the public key and with the Python fixture format.

   If creation fails with `errSecMissingEntitlement` or similar, **stop** and raise §13 Q4. Do not
   add a software fallback.
2. Write the security tests with fakes.
3. Key store, presence, vault, service, authorizer.
4. The `IPCClient` hooks.
5. UI.

**Tests**
- `OwnerKeyStoreTests` (with `InMemoryKeychain`):
  - `createsItemWithExactCoordinates`: service `com.aiagent.owner-auth`, account
    `owner-signing-key.v1`, `kSecAttrSynchronizable == false`;
  - `loadReturnsNoneWhenAbsent`;
  - `corruptItemIsUnusable`;
  - `stagingPromoteAndDiscard`;
  - `deleteRemovesBothAccounts`.
- `OwnerKeyStoreFileKeychainTests`: `AIAGENT_UI_KEYCHAIN_TESTS=1`, temporary file keychain as in
  `APIKeyStoreFileKeychainTests`; `roundTripsBlobOnRealKeychain`.
- `OwnerSecureEnclaveTests`:
  - `AIAGENT_UI_SE_TESTS=1`;
  - `createRestoreSignVerifyWithoutPresence`;
  - `blobFromAnotherKeyIsRejected`.
- `OwnerProofVaultTests`:
  - `proofAttachesOnlyToIdenticalParams`: one changed value or one added key → no proof;
  - `proofIsSingleUse`;
  - `expiredProofIsDropped`;
  - `capacityEvictsOldest`;
  - `disconnectDiscardsProofs`;
  - `correlationIdAndBooleanDoNotChangeDigest`.
- `OwnerAuthServiceTests` (fake IPC, `InMemoryOwnerKeyFactory`, `FakePresence`):
  - `oldBackendUsesAssertedPath`: features without `owner_auth.*` → legacy presence, no challenge
    call.
  - `assertedModeUsesAssertedPath`.
  - `readyStateSignsExactRequest`: the deposited proof's digest equals
    `paramsSHA256(request.params)`; the signature verifies with the fake key.
  - `challengeAfterPresenceNotBefore`: the call order is presence → challenge → sign.
  - `freshContextPerSignatureAndInvalidated`: two authorisations → two contexts, each invalidated
    once, each used for exactly one signature.
  - `cancelFetchesNoChallenge`.
  - `foreignKeyFailsClosed`: status fp ≠ local → `.failed(.foreignKey)`, no prompt.
  - `missingLocalKeyIsForeignKey`; `unusableBlobIsReported`.
  - `noSecureEnclaveRefusesRegistration`: `isAvailable == false` → no create, no register call.
  - `inlineRegistrationThenSign`: `.needsRegistration` → register (prompt 1), then sign (prompt
    2), in that order.
  - `rotationSignsSamePayloadWithBothKeys`: one context, two signatures over identical bytes,
    `previous_owner_auth` carries the old fp.
  - `stagingKeyReconciledAtLaunch`: staging fp == status fp → promote; otherwise discard.
  - `reasonsAreFixedCopy`: every reason passed to presence is one of `OwnerAuthCopy`'s constants.
  - `changedEventRefreshes`.
  - `challengeFingerprintMismatchStops`.
- `OwnerConfirmationSectionTests`: `copyPerAvailability` (every case of §10.6),
  `setUpOnlyWhenNeedsRegistration`, `replaceOnlyWhenReady`, `noDeleteKeyControlExists`.
- `OnboardingOwnerKeyTests`: `rowShownOnAsksStep`, `continueNeverRequiresRegistration`,
  `rowExplainsOldBackend`, `rowExplainsNoSecureEnclave`.

**Acceptance.** All pass:
- `swift build --package-path ui`
- `swift test --package-path ui` (only the 8 known `AXElementMapTests` may fail, display asleep)
- `swift build -c release --package-path ui`

Against an asserted WP8.2 backend, approvals behave exactly as before.

### WP8.6 · App: every owner-auth call site signs its exact request (M; depends on WP8.5, WP8.4)

**Files**
- Modify `ui/AIAgentUI/Views/Components/Redesign/TouchIDGate.swift`: the `request:` parameter
  (§10.4).
- Modify `ui/AIAgentUI/Views/Approval/ApprovalCardModel.swift`: the request in `choose`.
  `ApprovalOwnerAuthenticators.live()` returns `OwnerAuthorizer.live()`.
- Modify `ui/AIAgentUI/Views/ComputerUse/Live/LiveOverlayModel.swift`: lines around 682 and 1798
  only (§10.4).
- Modify `IPCClient.swift`: add `confirmApprovalParams` and `toolConfirmParams`, and use the
  builders P3 (`foldersAddParams`, `foldersSetModeParams`), P4 (`permissionsSetParams`,
  `permissionsResetParams`, `rulesUpdateParams`, `rulesRestoreParams`) and P5
  (`planApproveParams`) defined. If one is missing, add it here and switch its call site.
- Modify `Views/Settings/FoldersPane.swift`, `Views/Settings/ToolPermissionsModel.swift`,
  `Views/Settings/WithoutAskingPane.swift` (`rules.restore` gets Touch ID, P8-D16) and
  `Views/PlanReview/PlanReviewModel.swift` (`plan.approve`).
- Create `ui/Tests/AIAgentUITests/ApprovalTests/ApprovalCardSignedTests.swift`.
- Create `ComputerUseTests/LiveOverlaySignedGuardTests.swift`.
- Create `SecurityTests/OwnerAuthCoverageTests.swift`.
- Extend `Redesign/T00/TouchIDGateTests.swift`, `Redesign/T11/ToolPermissionsModelTests.swift`
  and `Redesign/T04/PlanReviewModelTests.swift`.

**Steps:** tests first. Change the call sites one by one, keeping each existing suite green after
each.

**Tests**
- `ApprovalCardSignedTests`:
  - `signsExactConfirmParams`: the request digest equals the digest of what `confirmApproval` sends;
  - `cancelSendsNothing`;
  - `failureSendsDenyAsToday`;
  - `backendRefusalKeepsCardOpenForRetry`: a responder throwing `owner_auth_invalid` → phase
    `.awaitingDecision`, with the error message.
- `LiveOverlaySignedGuardTests`:
  - `signedAllowRunsClickThenSignThenLatchThenAnswer`: the order is real click → bound authenticate
    → latch → `onGuard`;
  - `signedRequestMatchesToolConfirmParams`: for `once` and `task`, the request equals
    `IPCClient.toolConfirmParams(requestId:approved: true, scope:)`;
  - `authFailureSendsNothing`;
  - `syntheticClickNeverSigns`;
  - `legacyFakeAuthenticatorStillUsed`: a fake without `RequestBoundOwnerAuthenticating` gets the
    old call.
- `TouchIDGateTests` additions: `requestIsPassedToBoundAuthenticator`,
  `requiredAuthWithoutRequestFailsClosedInSignedMode`.
- Call-site tests: `ToolPermissionsModelTests.loosenSignsExactSetParams`, `FoldersPane` model
  `addSignsExactParams`, `WithoutAskingPane` `restoreAsksTouchIDAndSigns`,
  `PlanReviewModelTests.highRiskApproveSigns`.
- `OwnerAuthCoverageTests`:
  - `everyRequiredAuthCallBindsARequest`: a source scan of `ui/AIAgentUI`. Every
    `perform(requiresOwnerAuth: true` passes `request:`. Every `authenticate(reason:` without
    `for:` is in the allowlist `{OwnerAuthorizer.swift, OwnerAuthentication.swift,
    LiveOverlayModel.swift (legacy branch)}`.
  - `testsNeverUseProductionOwnerKeyStore`: no file under `ui/Tests` references
    `OwnerKeyStore.shared`, `SecItemKeychain()` or `SecureEnclaveKeyFactory()`, except the two
    gated files.
  - `onlyOwnerAuthServiceBuildsEnvelopes`: `"owner_auth"` as a dictionary key appears only in
    `OwnerAuthWire.swift` and `OwnerAuthService.swift`.

**Acceptance**
- Swift builds and tests as in WP8.5.
- Every §6.6 Swift suite is unchanged and green.

### WP8.7 · Signed by default (S; depends on all of the above)

**Files**
- Modify `agent_host/config.py`: `_DEFAULT_OWNER_AUTH_MODE = "signed"`.
- Modify `.env.example`: the default stated.
- Modify `CLAUDE.md` and `AGENTS.md` (Security Invariants): one bullet. "Owner approvals and
  loosening are signed by a Secure Enclave key (Touch ID or login password) over the exact request
  and a single-use backend nonce (`docs/redesign-protocol.md`, Owner signatures).
  `AI_AGENT_OWNER_AUTH_MODE=asserted` is an explicit opt-in. Lost key:
  `scripts/reset-owner-key.sh`."
- Modify `docs/computer-use.md`: remove "until phase 8" wording if present.
- Test sweep. Every P0–P7 test that sends `owner_authenticated: true` and expects acceptance (find
  them with `grep -rln "owner_authenticated" tests/`) tests handler logic, not auth. Each gets an
  explicit `AssertedOwnerAuth()` injection, or `monkeypatch.setenv("AI_AGENT_OWNER_AUTH_MODE",
  "asserted")` for composition-level tests, with a comment pointing to this WP. Security tests
  that must hold in both modes are parametrised over the two modes.
- Create `tests/regression/test_owner_auth_default_signed.py`.

**Tests**
- `test_default_is_signed`: *given* no env, *then* `Config.from_env().owner_auth_mode ==
  "signed"`, and composition returns `SignedOwnerAuth` as the verifier.
- `test_unknown_mode_is_signed`.
- `test_asserted_requires_exact_value`: `"assert"`, `"0"` and `""` → signed.
- `test_mode_audited_at_start`: one `owner_auth_mode` record per start.

**Acceptance**
- Full Python and Swift suites green, with counts against the baseline.
- `grep -rn "_DEFAULT_OWNER_AUTH_MODE = \"signed\"" agent_host/config.py` matches.

## 10. App integration (Swift)

### 10.1 Stubs

None removed (§1). No `STUB(` marker is added.

### 10.2 New types

Everything below lives in `ui/AIAgentUI/Security/OwnerAuth/`.
- **Cross-platform:** the canonical form, the wire types, the vault and the protocols.
- **Inside `#if os(macOS)`:** the SE key factory, `LAKeyUsePresence`, `OwnerKeyStore` (which uses
  `SecItemKeychain`, itself macOS-only, `APIKeyStore.swift:13`) and the live service wiring.
- **On iOS,** `OwnerAuthService.availability` is always `.unsupportedDevice`, so the existing
  `DenyingOwnerAuthenticator` behaviour holds for owner-auth requests in signed mode.

**`OwnerAuthCanonical.swift`**

```swift
enum OwnerAuthCanonical {
    static let excludedKeys: Set<String> = ["correlation_id", "owner_auth", "owner_authenticated",
                                            "previous_owner_auth"]
    static let maxBytes = 65_536, maxDepth = 8, maxArrayItems = 1_000, maxObjectKeys = 64
    static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    indirect enum Value: Equatable, Sendable {
        case null, bool(Bool), int(Int64), string(String), array([Value]), object([String: Value])
    }
    enum Failure: Error, Equatable { case unsupported(String), badKey, intOutOfRange, tooDeep, tooLarge, tooMany }

    static func value(_ any: Any, depth: Int = 0) throws -> Value
    static func encode(_ value: Value) throws -> Data
    static func signedParams(_ params: [String: AnyCodable]) throws -> Value
    static func paramsSHA256(_ params: [String: AnyCodable]) throws -> String     // lowercase hex
    static func payload(method: String, paramsSHA256: String, nonce: String, issuedAtMs: Int64) throws -> Data
    static func keyFingerprint(spkiDER: Data) -> String                           // 32 hex
}
```

`value(_:)` checks the input in this order:
1. `AnyCodable` → its `.value`.
2. `NSNull` → `.null`.
3. A value whose `type(of:) == Bool.self` → `.bool`.
4. `NSNumber`:
   - `CFGetTypeID(n) == CFBooleanGetTypeID()` → `.bool`;
   - `objCType` one of `c s i l q C S I L Q` and within ±`maxSafeInteger` → `.int`;
   - anything else (`d`, `f`) → `.unsupported("number")`.
5. Any Swift fixed-width integer → `.int` (range-checked).
6. `String` → `.string`.
7. `[Any]` → `.array`. `[String: Any]` / `[String: AnyCodable]` → `.object`; every key matches
   `[a-z][a-z0-9_]{0,63}` checked on its UTF-8 bytes.
8. Everything else (`Double`, `Float`, `Decimal`, `Date`, `Data`) → `.unsupported`.

`encode`:
- Object keys are sorted by `Array(key.utf8)` with `lexicographicallyPrecedes`, **not** Swift
  `String <`.
- Strings are walked by `unicodeScalars`. `"` → `\"`, `\` → `\\`, the five short escapes, other
  scalars < 0x20 → `\u00` plus two lowercase hex digits. Every other scalar is appended as UTF-8.

**`OwnerAuthWire.swift`**

```swift
enum OwnerAuthMethods {
    static let all: Set<String> = ["tool.confirm", "folders.add", "folders.set_mode", "permissions.set",
                                   "permissions.reset", "rules.restore", "plan.approve", "owner_auth.register"]
    static let features: Set<String> = ["owner_auth.status", "owner_auth.challenge", "owner_auth.register"]
}

/// Exactly what one owner gesture authorises. Built from the SAME params dictionary the send uses.
struct OwnerAuthRequest: Equatable, Sendable {
    let method: String
    let paramsSHA256: String
    init(method: String, params: [String: AnyCodable]) throws   // throws OwnerAuthCanonical.Failure
}

struct OwnerAuthEnvelope: Equatable, Sendable {
    let nonce: String
    let issuedAtMs: Int64
    let keyFP: String
    let signatureDER: Data
    /// `{"v":1,"nonce":…,"issued_at_ms":…,"key_fp":…,"sig":<base64>}` for AnyCodable.
    var wireObject: [String: Any] { get }
}

struct OwnerAuthStatusPayload: Decodable, Equatable, Sendable {
    let mode: String; let state: String; let keyFP: String?; let keyKind: String?
    let registeredAtMs: Int64?; let via: String?; let generation: Int; let lastResetAtMs: Int64?
    let challengeTTLms: Int; let methods: [String]; let unchanged: Bool?
    // CodingKeys: key_fp, key_kind, registered_at_ms, last_reset_at_ms, challenge_ttl_ms
}

struct OwnerAuthChallengePayload: Decodable, Equatable, Sendable {
    let nonce: String; let method: String; let issuedAtMs: Int64; let expiresAtMs: Int64
    let ttlMs: Int; let keyFP: String?
}
```

**`OwnerKeyStore.swift`**

```swift
/// One owner key: signs exactly once per call, with the given evaluated presence context.
protocol OwnerSigningKey: Sendable {
    var publicKeySPKI: Data { get }          // 91-byte DER
    var fingerprint: String { get }          // OwnerAuthCanonical.keyFingerprint
    func sign(_ payload: Data, context: OwnerPresenceContext) throws -> Data   // DER ECDSA
}

protocol OwnerKeyFactory: Sendable {
    var isAvailable: Bool { get }            // SecureEnclave.isAvailable in production
    func makeKey() throws -> (key: any OwnerSigningKey, blob: Data)
    func restore(blob: Data) throws -> any OwnerSigningKey
}

enum OwnerLocalKey: Sendable { case none, key(any OwnerSigningKey), unusable(String) }

/// What OwnerAuthService needs from key storage (cross-platform, so the service compiles on iOS).
protocol OwnerKeyStoring: AnyObject, Sendable {
    var factoryIsAvailable: Bool { get }
    func load(staging: Bool) async -> OwnerLocalKey
    func create(staging: Bool) async throws -> any OwnerSigningKey
    func promoteStaging() async throws
    func discardStaging() async
}

#if os(macOS)
enum OwnerKeyAccess {
    /// [.privateKeyUsage, .userPresence], WhenUnlockedThisDeviceOnly (P8-D5).
    static func control() -> SecAccessControl
}

struct SecureEnclaveKeyFactory: OwnerKeyFactory {
    // makeKey: SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false,
    //          accessControl: OwnerKeyAccess.control(), authenticationContext: nil)
    // restore: SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
    // sign:    a key rebuilt with (dataRepresentation:, authenticationContext: context.laContext),
    //          then .signature(for: payload).derRepresentation; context.noteSignature()
}

final class OwnerKeyStore: OwnerKeyStoring, @unchecked Sendable {
    static let service = "com.aiagent.owner-auth"
    static let account = "owner-signing-key.v1"
    static let stagingAccount = "owner-signing-key.v1.next"
    static let label = "AI Agent owner confirmation key"
    /// The app's instance. Tests NEVER use it (OwnerAuthCoverageTests).
    static let shared = OwnerKeyStore(keychain: SecItemKeychain(), factory: SecureEnclaveKeyFactory())

    init(keychain: any KeychainItemOperations, factory: any OwnerKeyFactory)   // no defaults
    var factoryIsAvailable: Bool { get }
    func load(staging: Bool = false) async -> OwnerLocalKey
    func create(staging: Bool) async throws -> any OwnerSigningKey   // stores the blob; no prompt
    func promoteStaging() async throws                               // staging → main, delete staging
    func discardStaging() async
}
#endif
```

**Keychain item.** A generic password in the **legacy** keychain, like `APIKeyStore`:
- `kSecAttrService = "com.aiagent.owner-auth"`, `kSecAttrAccount` = the account above,
  `kSecAttrLabel` = `label`;
- `kSecAttrSynchronizable = false`;
- `kSecAttrAccessible = kSecAttrAccessibleWhenUnlockedThisDeviceOnly`;
- value = UTF-8 JSON
  `{"v":1,"kind":"secure_enclave","blob_b64":…,"spki_b64":…,"created_at_ms":…}`.

`load` checks the stored `spki_b64` against the restored key's public key. A mismatch or an
undecodable value → `.unusable("corrupt")`. A `restore` failure → `.unusable("unusable")`. The blob
is useless off this Mac's SE; its integrity matters only for availability.

All `SecItem*` calls run off the main actor (`Task.detached`), as in `APIKeyStore`.

**`OwnerPresence.swift`**

```swift
final class OwnerPresenceContext: @unchecked Sendable {
    let laContext: LAContext?               // nil in fakes
    private(set) var signaturesMade = 0
    private(set) var invalidated = false
    func noteSignature()
    func invalidate()                       // LAContext.invalidate(); idempotent
}

enum OwnerPresenceResult { case granted(OwnerPresenceContext), cancelled, failed }

@MainActor
protocol OwnerPresenceChecking: AnyObject {
    /// One system prompt (Touch ID or the login password) for key use. Fresh context, reuse 0.
    func begin(reason: String, completion: @escaping @MainActor (OwnerPresenceResult) -> Void)
    func cancel()                           // invalidates the context in flight; its reply is dropped
}

#if os(macOS)
@MainActor
final class LAKeyUsePresence: OwnerPresenceChecking {
    // LAContext(); touchIDAuthenticationAllowableReuseDuration = 0;
    // evaluateAccessControl(OwnerKeyAccess.control(), operation: .useKeySign, localizedReason:)
    // Reply built nonisolated and @Sendable, then hopped to the main actor, as LAContextBox does
    // (OwnerAuthentication.swift:49-56). LAError.userCancel/.appCancel/.systemCancel → .cancelled;
    // others → .failed. A stale reply (after cancel or a newer begin) is dropped by nonce.
}
#endif
```

**`OwnerProofVault.swift`**

```swift
@MainActor
final class OwnerProofVault {
    static let shared = OwnerProofVault()
    static let capacity = 16
    func deposit(method: String, paramsSHA256: String, envelope: OwnerAuthEnvelope, expiresAt: Date)
    /// The envelope minted for exactly (method, canonical digest of params), removed on return.
    /// Nil when there is none, when it expired, or when params aren't canonicalisable.
    func take(method: String, params: [String: AnyCodable], now: Date = Date()) -> OwnerAuthEnvelope?
    func discardAll()
}
```

**`OwnerAuthService.swift`**

```swift
enum OwnerAuthAvailability: Equatable, Sendable {
    case unknown                                   // not connected or status not loaded
    case backendTooOld                             // features lack owner_auth.* → asserted path
    case asserted(registered: Bool)                // backend mode asserted (env opt-in)
    case needsRegistration                         // signed, unregistered, this Mac has an SE
    case noSecureEnclave                           // signed, this Mac can't hold a key (P8-D7)
    case ready(keyFP: String)                      // signed, registered, local key matches
    case foreignKey(backendFP: String, local: String?)  // registered key isn't this app's (or unusable)
    case storeDamaged                              // backend state "damaged"
    case unsupportedDevice                         // iOS
}

enum OwnerAuthFailureKind: Equatable, Sendable {
    case noSecureEnclave, foreignKey, storeDamaged, notConnected, presence, backend(String)
}
enum OwnerAuthOutcome: Equatable, Sendable { case signed, asserted, cancelled, failed(OwnerAuthFailureKind) }

@MainActor
protocol OwnerAuthIPC: AnyObject {
    func ownerAuthStatus() async throws -> OwnerAuthStatusPayload
    func ownerAuthChallenge(method: String) async throws -> OwnerAuthChallengePayload
    func ownerAuthRegister(_ params: [String: AnyCodable]) async throws -> OwnerAuthStatusPayload
}

@MainActor @Observable
final class OwnerAuthService {
    static let shared: OwnerAuthService       // macOS: OwnerKeyStore.shared, LAKeyUsePresence, .shared vault
    private(set) var availability: OwnerAuthAvailability = .unknown
    private(set) var lastResetAtMs: Int64?

    init(keys: (any OwnerKeyStoring)?, makePresence: @escaping @MainActor () -> OwnerPresenceChecking,
         legacy: @escaping @MainActor () -> ApprovalOwnerAuthenticating,
         vault: OwnerProofVault, now: @escaping () -> Date)
    func attach(_ ipc: OwnerAuthIPC)
    func connectionAuthenticated(features: Set<String>) async   // gate + refresh + staging reconcile
    func connectionLost()                                        // vault.discardAll(); availability .unknown
    func handleChanged(_ payload: [String: Any]) async           // refresh()
    func refresh() async
    func authorize(_ request: OwnerAuthRequest, reason: String) async -> OwnerAuthOutcome
    func register(origin: String, reason: String) async -> OwnerAuthOutcome   // "first_run" | "settings" | "inline"
    func rotate(reason: String) async -> OwnerAuthOutcome
    func cancelInFlight()
}
```

**`authorize(request, reason)`:**
1. Branch on `availability`:
   - `.backendTooOld`, `.asserted` → the legacy authenticator, which is today's
     `LAOwnerAuthenticator` behaviour. Success → `.asserted`, else `.failed(.presence)`.
   - `.needsRegistration` → `register(origin: "inline", reason: OwnerAuthCopy.reasonSetUp)`. A
     non-`.signed` result is returned as is. Otherwise continue.
   - `.ready` → continue.
   - Every other case → `.failed(kind)` **without prompting**.
2. `makePresence().begin(reason)`. `.cancelled` → `.cancelled`; `.failed` → `.failed(.presence)`.
3. `ipc.ownerAuthChallenge(method: request.method)`. On error: invalidate, then
   `.failed(.backend(reason))`.
4. `challenge.keyFP != local.fingerprint` → invalidate, `refresh()`, `.failed(.foreignKey)`.
5. `issuedAtMs = now()` in ms. Build the payload with `request.paramsSHA256`.
6. Sign on a detached task, then **always** `context.invalidate()`.
7. `vault.deposit(method, paramsSHA256, envelope, expiresAt: Date(ms: challenge.expiresAtMs))`.
   Return `.signed`.

**`register(origin, reason)`:**
1. `!keys.factoryIsAvailable` → `.failed(.noSecureEnclave)`.
2. Refresh the status.
   - Registered with the local fp → `.signed`.
   - Registered with another fp → `.failed(.foreignKey)`.
   - `damaged` → `.failed(.storeDamaged)`.
3. Load the local key, or `create(staging: false)`. Creating a key never prompts.
4. Presence (one prompt).
5. Build `params = ["public_key": spki b64, "key_kind": "secure_enclave", "origin": origin]`.
6. Challenge for `owner_auth.register`. Sign the payload of `params`. Invalidate.
7. `ipc.ownerAuthRegister(params + ["owner_auth": envelope.wireObject])`.
8. Refresh. Return `.signed`.

**`rotate(reason)`** (only from `.ready`):
1. `create(staging: true)`.
2. One presence context.
3. A challenge for `owner_auth.register` with `origin: "settings"`.
4. One payload. The new key signs it, then the old key signs the same bytes. Invalidate.
5. Register with `owner_auth` (new) and `previous_owner_auth` (old).
6. Success → `promoteStaging()`. Failure → `discardStaging()`.

**`connectionAuthenticated` also reconciles a staging item:**
- staging fp equal to the status fp → promote;
- otherwise → discard.

**`OwnerAuthorizer.swift`**

```swift
@MainActor
protocol RequestBoundOwnerAuthenticating: AnyObject {
    /// On success in signed mode a proof for exactly `request` is in OwnerProofVault before
    /// `completion(true)` runs. In asserted modes this is today's Touch ID.
    func authenticate(reason: String, for request: OwnerAuthRequest,
                      completion: @escaping @MainActor (Bool) -> Void)
}

@MainActor
final class OwnerAuthorizer: ApprovalOwnerAuthenticating, RequestBoundOwnerAuthenticating {
    static func live() -> OwnerAuthorizer          // OwnerAuthService.shared
    init(service: OwnerAuthService)
    /// Without a request: the asserted path only. In signed mode it completes false (fail closed).
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void)
    func authenticate(reason: String, for request: OwnerAuthRequest,
                      completion: @escaping @MainActor (Bool) -> Void)
    func cancel()                                  // service.cancelInFlight()
}
#if os(macOS)
extension OwnerAuthorizer: OwnerAuthenticating {}
#endif
```

- **Outcome mapping.** `.signed` / `.asserted` → `true`; `.cancelled` / `.failed` → `false`. That is
  exactly what `LAOwnerAuthenticator` reports today, so every caller keeps its current failure
  handling.
- **Stale results.** Each call gets an attempt id. `cancel()` invalidates it; a stale result is
  dropped, mirroring `LAOwnerAuthenticator.current`.

### 10.3 `IPCClient` changes (`ui/AIAgentUI/IPC/IPCClient.swift`)

- `var ownerProofs: OwnerProofVault = .shared`.
- In `sendRPC` (1429-1442), after the `correlation_id` line:

  ```swift
  if OwnerAuthMethods.all.contains(method), finalParams["owner_auth"] == nil,
     let proof = ownerProofs.take(method: method, params: finalParams) {
      finalParams["owner_auth"] = AnyCodable(proof.wireObject)
  }
  ```

- Feature and connection hooks: P0's `backendFeatures` (WP0.6) is the feature store. Add
  `var onAuthenticated: (@MainActor (Set<String>) -> Void)?`, called right after P0 sets
  `backendFeatures` (`isAuthenticatedTransport = true`, 1102), and `var onTransportLost:
  (@MainActor () -> Void)?`, called where P0 clears it (`isAuthenticatedTransport = false`, 539,
  1127, 1144).
- `extension IPCClient: OwnerAuthIPC`: `ownerAuthStatus()`, `ownerAuthChallenge(method:)`,
  `ownerAuthRegister(_:)`, each `sendRPC` + `decodeJSONPayload`.
- `nonisolated static func confirmApprovalParams(approvalId: String, decision: String,
  ownerAuthenticated: Bool) -> [String: AnyCodable]`, returning the same four keys as today.
  `confirmApproval` (909-919) builds its params with it.
- The params builders. P3 WP3.8 (`foldersAddParams`, `foldersSetModeParams`), P4 WP4.5 / WP4.7
  (`permissionsSetParams`, `permissionsResetParams`, `rulesUpdateParams`, `rulesRestoreParams`)
  and P5 WP5.7 (`planApproveParams`) already define theirs; P8 adds `confirmApprovalParams` and
  `toolConfirmParams`. Each is `nonisolated static`, returns `[String: AnyCodable]`, and is the
  only place that method's params are built.

### 10.4 Call sites

**`TouchIDGateModel.perform`** (`TouchIDGate.swift:74`):

```swift
func perform(requiresOwnerAuth: Bool, reason: String = TouchIDGateModel.defaultReason,
             request: OwnerAuthRequest? = nil,
             action: @escaping @MainActor () -> Void,
             onResult: (@MainActor (Outcome) -> Void)? = nil)
```

In the auth branch:
- `if let request, let bound = authenticator as? RequestBoundOwnerAuthenticating` → call
  `bound.authenticate(reason:for:completion:)`;
- else → `authenticator.authenticate(reason:completion:)`.

Everything else (phases, staleness, cancel) is unchanged.

**`ApprovalCardModel.choose`** (`ApprovalCardModel.swift:356-363`). Before `gate.perform`:
- build `OwnerAuthRequest(method: "tool.confirm", params:
  IPCClient.confirmApprovalParams(approvalId: request.approvalId, decision: choice.rawValue,
  ownerAuthenticated: true))`;
- pass it as `request:`.

If the request can't be built, call `authenticationFinished(attempt:choice:outcome: .failed)`: deny,
as for any authentication failure. Unchanged:
- `needsOwnerAuth` (C1 union rule);
- `send`;
- `sendFailed`, which already returns the card to `.awaitingDecision` with the error text, so a
  backend `expired` or `owner_auth_invalid` lets the owner allow again (P8-D11).

**`LiveOverlayModel`** (computer use, minimal):
- Line 682: `var ownerAuth: OwnerAuthenticating = OwnerAuthorizer.live()`.
- In `guardChoice` (1789-1801), the `ownerAuth.authenticate(reason:)` call becomes:

  ```swift
  let scope = buttonId == "task" ? "task" : "once"
  let reason = GuardCard.authReason(forCategory: card.category)
  let finish: @MainActor (Bool) -> Void = { [weak self] ok in
      self?.ownerAuthFinished(guardId: id, button: buttonId, ok: ok, attempt: attempt)
  }
  if let bound = ownerAuth as? RequestBoundOwnerAuthenticating,
     let request = try? OwnerAuthRequest(method: "tool.confirm",
         params: IPCClient.toolConfirmParams(requestId: id, approved: true, scope: scope)) {
      bound.authenticate(reason: reason, for: request, completion: finish)
  } else {
      ownerAuth.authenticate(reason: reason, completion: finish)
  }
  ```

Nothing else in the file changes. `ownerAuthFinished` still rechecks that the card is live and
armed, latches, and calls `onGuard`.

`ComputerUseAgent.resolveGuard` later calls `confirmToolExecution(requestId: guardId, approved:
true, scope: scope)`, which builds byte-identical params, so `sendRPC` attaches the proof. A denial
builds `{request_id, approved: false}`: no proof matches, and none is needed.

**Settings and Plan Review (P3/P4/P5 call sites).** Each passes `request:` to its
`TouchIDGateModel.perform` or `ApprovalCardModel` path, using the same builder its backend call
uses. For example, in `FoldersPane` (`authenticate { store.addFolder(...) }`):

```swift
let params = IPCClient.foldersAddParams(path: path, mode: FolderAccess.Mode.readOnly.wireValue)
gate.perform(requiresOwnerAuth: true, reason: OwnerAuthCopy.reasonChangeAccess,
             request: try? OwnerAuthRequest(method: "folders.add", params: params),
             action: { /* existing: store.addFolder(path, mode: .readOnly, ownerAuthenticated: true) */ })
```

- `ToolPermissionsModel.authenticateOwner()` gains a `for request: OwnerAuthRequest` parameter.
- The Without Asking Undo toast now goes through the gate (`rules.restore`, P8-D16).
- `PlanReviewModel`'s high-risk approve passes `plan.approve`.

### 10.5 `AppState` wiring (`ui/AIAgentUI/State/AppState.swift`)

- In `setupIPCCallbacks()` (882), on macOS:
  - `OwnerAuthService.shared.attach(ipcClient)`;
  - `ipcClient.onAuthenticated = { features in Task { await OwnerAuthService.shared.connectionAuthenticated(features: features) } }`;
  - `ipcClient.onTransportLost = { OwnerAuthService.shared.connectionLost() }`.
- In `handleSystemEvent` (3158), add
  `case "owner_auth": await OwnerAuthService.shared.handleChanged(event.payload)`, before
  `default:`.

### 10.6 UI: Settings › Privacy › Owner Confirmation, and T12

**`OwnerConfirmationSection`** is a `SettingsGroup(title: "Owner Confirmation")`, inserted in
`PrivacySettingsPane.body` after `memorySection` (136). It has one `SettingsFormRow(icon: .finger,
label: "Touch ID confirmation", sub: <below>)` with at most one button, plus a static notice row.

| Availability | `sub` | Button |
|---|---|---|
| `.ready(fp)` | "On. Approvals and access changes are signed on this Mac (key \(fp.prefix(8)))." | "Replace Key…" → `rotate(reason: OwnerAuthCopy.reasonReplace)` |
| `.needsRegistration` | "Not set up. High-risk approvals and access changes need it." (+ " Your key was reset on <date>." when `lastResetAtMs`) | "Set Up…" → `register(origin: "settings", reason: OwnerAuthCopy.reasonSetUp)` |
| `.noSecureEnclave` | "This Mac has no Secure Enclave, so confirmations can't be signed. High-risk approvals stay off unless the backend runs with AI_AGENT_OWNER_AUTH_MODE=asserted." | none |
| `.foreignKey` | "A different key is registered with the backend. If you didn't do this, run scripts/reset-owner-key.sh in Terminal, then set up again." | none |
| `.storeDamaged` | "The backend's key record is damaged. Run scripts/reset-owner-key.sh in Terminal, then set up again." | none |
| `.asserted(registered:)` | "Off: the backend runs with AI_AGENT_OWNER_AUTH_MODE=asserted, so approvals rely on this app's Touch ID check only." | none |
| `.backendTooOld` | "Needs a newer backend." | none |
| `.unknown` / `.unsupportedDevice` | "Not available here." | none |

- The notice row (always shown on macOS): "Lost your key (new Mac or erased keychain)? Run
  scripts/reset-owner-key.sh in Terminal, then Set Up."
- There is no delete-key control.

**`OwnerAuthCopy`** (in `OwnerAuthService.swift`) holds the prompt reasons. They are fixed and
never contain agent text:
- `reasonApprove = "Approve an action the agent asked for"` (equal to
  `ApprovalCardModel.authReason`);
- `reasonChangeAccess = "Change what AI Agent may do"`;
- `reasonSetUp = "Set up Touch ID confirmation for AI Agent"`;
- `reasonReplace = "Replace AI Agent's confirmation key"`.

**T12 "How It Asks"** (`OnboardingStep.asks`): one row under the risk rows.
- Title "Touch ID confirmation".
- Text: "High-risk approvals are signed on this Mac, so nothing else can approve them for you."
- Button "Set Up" → `register(origin: "first_run", …)`; after success the row reads "Set up.".
- On `.noSecureEnclave` and `.backendTooOld` the row shows that row's Settings `sub` text and no
  button.
- **Continue never depends on it.** Skipping is fine: the first high-risk action registers inline.
- This row is a design addition; §13 Q1. Log it in `handoff/status/T12.md` "deviations".

### 10.7 Feature gating

| Condition | App behaviour |
|---|---|
| Any of the three `owner_auth.*` features missing | `.backendTooOld`. Today's Touch ID plus boolean. No registration UI (Settings says "Needs a newer backend"). |
| All present, `mode == "asserted"` | Boolean decides; proofs are made only if registered and are harmless. Settings shows "Off". |
| All present, `mode == "signed"` | Signing as above. |

### 10.8 Rulings kept

- C1: the UI adds auth, never removes it. `needsOwnerAuth` is unchanged.
- C2 and C19: computer-use real click only; no keyboard approval.
- C3: the host owns timeouts. A refused signature never makes the UI time a card out.
- C14: loosening goes through the backend with owner auth.
- C17: Always Allow only when offered.

No Swift security test is weakened. P8 creates no new CONFLICTS entry: it tightens and contradicts
no CLAUDE.md rule. The T12 row is a design deviation, not a security conflict.

## 11. Rollout and compatibility

| App | Backend | Result |
|---|---|---|
| Old (pre-P8) | pre-P8 | Unchanged. |
| Old | P8, asserted (before WP8.7, or by explicit opt-in) | Unchanged: the boolean is accepted. |
| Old | P8, signed (default after WP8.7) | Owner-auth answers are refused with "Update AI Agent…". Deny, tightening and non-owner-auth approvals work. A T0 card stays answerable by Deny; old computer-use guards time out. |
| New | pre-P8 | No `owner_auth.*` features → today's path. |
| New | P8, asserted | Boolean decides; Settings shows "Off". |
| New | P8, signed | Signed. First owner-auth action without a key → inline registration. |

**Order of landing.**
- WP8.1 → WP8.2 → (WP8.3, WP8.4) → WP8.5 → WP8.6 → WP8.7.
- Backend and app may ship independently up to WP8.7.
- WP8.7 needs WP8.6 **in the released app** first. Otherwise owners of the old app are refused by
  default. If the owner updates the backend first anyway, the escape hatch is
  `AI_AGENT_OWNER_AUTH_MODE=asserted` in `.env`, then a restart.

**Existing installs.**
- The first P8 backend start creates nothing. A missing file means `unregistered`.
- With signed mode, the first owner-auth action prompts registration inline. Settings shows "Not
  set up" until then.
- No data migration.

**Downgrade.**
- To a pre-P8 backend: `owner_auth.bin` and `owner_auth.reset` are ignored (unknown files under the
  data folder); asserted behaviour returns; the app falls back by features.
- Re-upgrade: the record is still valid and the app's keychain item still matches → `.ready`.
- A newer-schema record read by an older P8 backend → `damaged` (fail closed). The way out is the
  reset script, or upgrading again.

**Uninstalling the app** leaves the keychain item, like `APIKeyStore`'s. Reinstalling finds the key
again.

## 12. Definition of done (on top of 00 §8)

1. All seven WPs merged in order. `_DEFAULT_OWNER_AUTH_MODE == "signed"`.
2. `tests/fixtures/owner_auth/vectors.json` passes on both sides, including both cross-signed
   cases.
3. Every §8 test exists and fails when its mitigation is removed. Spot-check at least:
   - `test_nonce_is_single_use` (remove the consume);
   - `test_signature_binds_exact_params` (hash `{}` instead);
   - `test_owner_auth_guard_requires_signature` (drop the guard check);
   - `OwnerProofVaultTests.proofAttachesOnlyToIdenticalParams` (match on method only).

   Record the results in the PR.
4. Every §6.6 suite is unchanged and green, Python and Swift.
5. `test_every_verify_call_is_listed` and `OwnerAuthCoverageTests` are green, and the §6.2.5 table
   matches `OWNER_AUTH_METHODS`.
6. Docs:
   - `docs/redesign-protocol.md` has the "Owner signatures" section (canonical form, methods,
     envelope, event, errors, lost key), and its doc test verifies every signature;
   - `docs/computer-use-live-protocol.md` C9 and `tool.confirm.once.signed` are in place, with its
     doc test;
   - `docs/computer-use.md` is updated;
   - `.env.example` documents the flag;
   - `CLAUDE.md` and `AGENTS.md` carry the invariant (WP8.7).
7. The hardware proof (`OwnerSecureEnclaveTests`, gated) passed on the owner's Mac. Record the
   macOS version and model in the WP8.5 PR.
8. No audit record contains a signature, public key, nonce or parameter value
   (`test_audit_never_contains_signature_key_or_nonce`).
9. `scripts/reset-owner-key.sh` passes `bash -n` and refuses inside AI Agent (tests).
   `ShellAppDataDenialTests` is green.
10. `main.py` stays under 1,500 lines.

## 13. Open questions

**Q1. T12 row.** The approved T12 design has no owner-key row; this spec adds one to "How It Asks"
(§10.6).
- **Default:** add it with the copy above and log the deviation.
- **Alternative:** no first-run row. Registration then happens from Settings or inline on the
  first high-risk action.

**Q2. Reset presence.** The script requires an admin password, or Touch ID for sudo
(`sudo -k -v`). An owner whose macOS account isn't an administrator then needs an admin to run it.
- **Default:** keep the admin requirement ("local admin presence").
- **Alternative:** accept the owner's own login password through a LocalAuthentication prompt from
  a small helper. That needs a signed helper binary, so more machinery.

**Q3. If WP8.5's hardware proof fails.** If the self-signed app can't create a CryptoKit SE key,
signed mode needs either a Developer ID / Apple Development identity with a
`keychain-access-groups` entitlement, or staying asserted.
- **Default:** stop and ask. Never ship a software-key fallback (P8-D7).

(The former Q2, owner auth for `history.delete_all`, is decided: not covered, like `files.undo`;
see §6.2.5.)

## Proposed amendments (to `00-architecture.md`)

All accepted (2026-10-23):
- **A1 · D-07: block the backend's own code and configuration** → **A-2**, implemented by P0
  WP0.1 (P0-D15).
- **A2 · X-4 shape** → **A-12**: `OwnerAuthClaim` carries `connection_id` and the verifier
  exposes `mode`; both are in P0 (WP0.5).
- **A3 · §6 threat wording** → **A-12**: P8 stops a process holding only the socket token, any
  remote client and any replay; it does not stop malware already running as the owner with UI
  access.
