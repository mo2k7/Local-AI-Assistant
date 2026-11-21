# Backend redesign wire contract

This document grows with the verified backend work packages. Existing shell and computer-use
envelopes remain defined in [shell-protocol.md](shell-protocol.md) and
[computer-use-live-protocol.md](computer-use-live-protocol.md).

It is the single contract for redesign methods, events, error reasons and enums (D-23 in
[backend-plan/00-architecture.md](backend-plan/00-architecture.md)). Every named JSON example
is checked by `tests/unit/test_redesign_protocol_doc.py`; wire changes update this document
and its examples in the same commit. Empty sections are foundations for later work packages,
not claims that those features are available. Only advertised features enable a surface.

## 0. Conventions

- JSON-RPC 2.0 over the authenticated local WebSocket. Requests use
  `{"jsonrpc": "2.0", "id": <string>, "method": <string>, "params": {…}}`. Redesign handlers
  ignore unknown params keys (the app adds `correlation_id`).
- Method replies use `{"type": "result", "result": {"content": <JSON-encoded string>}}`.
  The content is a JSON object encoded as a string, decoded in Swift with `decodeJSONPayload`.
- Times are unix epoch milliseconds, integers, named `*_ms`.
- Enum values are the Swift raw values from `contracts/models.md` (§4).
- Feature detection: the app enables a surface only when its method or event family is in
  `auth.hello.features` (§5). Nothing new is added to Swift's `requiredBackendFeatures`.
  `IPCClient.backendFeatures` is populated only after successful authentication and feature
  negotiation, and cleared on disconnect or transport failure. `supports(_:)` and the
  forwarding `AppState.backendFeatures` / `supportsBackendFeature(_:)` expose this set.
- Mutating redesign methods validate → audit → commit → reply → broadcast. A loosening is
  refused with `store_unavailable` if its audit write fails. A narrowing applies even if its
  audit or store write fails, and its result then carries `"audit": "store_unavailable"`
  (A-6). Audit records hold ids, enums, counts, lengths and digests —
  never typed, command, correction, edit or note text, or credentials (D-22).
  Digests use `sha256:` followed by the
  first 32 lowercase hexadecimal characters of SHA-256 (H5); no raw 64-character digest.
- Request-scoped redesign events contain only ids, enums and counts (A-18). Paths and content
  belong in the appropriate RPC result, never the plaintext outbox or operation journal.
- Example names: `<method>.params` / `<method>.result` per method,
  `event.<domain>.<action>` per event, `error.<reason>[.<case>]` per error example.

## 1. Owner authentication

App-managed launches set `AI_AGENT_LAUNCH_SECRETS_STDIN=1` and send one UTF-8 JSON
line on a private stdin pipe, then close it. Version 1 is capped at 4096 bytes
including the newline; duplicate/unknown fields, malformed values, a missing
newline or conflicting handoff flags refuse startup. `ipc_token` is a fresh
256-bit URL-safe credential for that launch, never an argument, initial environment
variable, persisted file or pairing credential. `api_key` is optional; when present
it wins over provider dotenv. Neither value appears in launcher diagnostics. Explicit
CLI integrations retain their process-owned `AI_AGENT_IPC_AUTH_TOKEN` path. The old
API-key-only stdin flag is bounded too and cannot be combined with the new envelope.

<!-- example: launch.secrets.v1 -->
```json
{"version": 1, "ipc_token": "fixture_local_launch_token_0123456789_abcdef", "api_key": "fixture-provider-key"}
```

The primary listener binds loopback. The optional pairing listener requires TLS
1.2 or later and a separate credential. Reconnect tokens are bound to their listener
realm and pairing generation. Revoking pairing ends its listener, connections and
reconnect authority while retaining the local owner channel. A loopback connection
to the pairing listener is still a paired client, never the local owner. The server
derives this from its own listener and the actual socket peer, not client-supplied
names or headers. Protocol traces contain frame metadata only, since a result string
or malformed frame can contain a credential.

WP0.7 is in progress: the sealed store and listener primitives exist; Settings/controller
wiring and daemon lifecycle are not yet complete. No pairing capability is advertised.

Phases 0–7 use asserted mode: a method needing owner authentication carries
`"owner_authenticated": true`, the JSON literal. Missing or `false` means
`owner_auth_required`; other values (`"true"`, `1`, an object) mean `owner_auth_invalid`.
The request must arrive on an authenticated socket, and an answer to a card must come from
the connection that received it. The backend cannot verify biometrics in this mode.
P8 replaces the claim with a Secure Enclave signature behind the same `OwnerAuthVerifier`
port. `tool.confirm` keeps its T0 behavior: an unverified claim means unauthenticated, and
a card requiring owner authentication is then denied. A verifier failure denies without
logging claim or signature content. The administrator contract remains in section 9.

<!-- example: tool.confirm.owner_authenticated -->
```json
{"request_id": "approval-2f0c8a4e-5b1d-4c7e-9a63-1e2d3c4b5a69", "approved": true,
 "decision": "once", "owner_authenticated": true}
```

## 2. Errors

`{"type": "error", "error": {"code": <int>, "message": <display text>, "data": {"reason": <reason>, …}}}`.
The app branches on `data.reason` only; `message` is display text. This table fixes the redesign
vocabulary; `contracts/types/ipc_errors.py` supplies the shared implementation.

The Swift RPC client throws `IPCRequestError.refused(reason:message:data:)` when `data.reason`
is a string, retaining the original message and every data field. Its `reason` and
`refusalData` accessors expose them to later feature-specific error mapping. Unknown string
reasons remain available for forward compatibility. Missing or non-string reasons retain
the existing `.backend(message:code:)` behavior; transport errors are unchanged. This adds
no method or backend feature.

| Reason | Code | Meaning |
|---|---|---|
| `invalid_params` | -32602 | A param is missing, of the wrong type, or out of range. |
| `not_found` | -32600 | The named item does not exist (any more). |
| `owner_auth_required` | -32600 | The method needs owner authentication and the request has none. |
| `owner_auth_invalid` | -32600 | The owner-authentication claim is malformed or did not verify. |
| `above_floor` | -32600 | The requested level is looser than the host floor allows. |
| `locked` | -32600 | The item is host-mandatory and cannot be changed. |
| `version_conflict` | -32600 | The store changed since the version the app sent. |
| `store_unavailable` | -32603 | The store is damaged or unwritable, or the audit write failed. |
| `not_owner` | -32600 | The request came from a connection that does not own the item. |
| `not_in_flight` | -32600 | The task or request is not running. |
| `busy` | -32600 | Another operation on the same item is in progress. |
| `expired` | -32600 | A time-limited token or window has passed. |
| `superseded` | -32600 | A newer item replaced the one named. |
| `capability_missing` | -32600 | The backend or the Mac lacks a needed capability. |
| `blocked_path` | -32600 | The path is in an always-blocked location (D-07). |
| `outside_ceiling` | -32600 | The path is outside `AI_AGENT_ALLOWED_ROOTS`. |
| `cap` | -32600 | A count or size cap was reached. |
| `spend_limit_reached` | -32600 | Today's model spend reached the owner's daily limit (Session 3, [mission-protocol.md](mission-protocol.md)). |
| `chat_busy` | -32600 | The chat is still answering an earlier prompt: one prompt per chat at a time (Session 6). Correct it with `prompt.steer`, stop it, or wait. A prompt sent after the earlier one's answer went out is never refused for this: it waits until that prompt finishes saving, then runs (Stop cancels the wait); only a save still running after 120 s is refused, saying the last answer is still being saved. |
| `read_only` | -32600 | The workspace is Read Only, so nothing may change its files (Session 3: best-of-N versions with real edits). |

Extra `data` fields by reason:

| Reason | Field | Type | Meaning |
|---|---|---|---|
| `blocked_path` | `blocked` | string | Label of the blocked location, e.g. `~/.ssh`. |
| `blocked_path` | `index` | int | Position in `input_paths` (prompt only). |
| `spend_limit_reached` | `spent_usd` | number | Today's spend so far, US dollars. |
| `spend_limit_reached` | `limit_usd` | number | The owner's daily limit, US dollars. |

<!-- example: error.blocked_path.input_paths -->
```json
{"jsonrpc": "2.0", "id": "req-1", "type": "error",
 "error": {"code": -32600,
           "message": "Invalid request: Invalid input_paths[0]: Path '/Users/me/.ssh/id_ed25519' is in an always-blocked location (~/.ssh). The agent can never read or change anything there, by any path or link; do not retry.",
           "data": {"reason": "blocked_path", "index": 0, "blocked": "~/.ssh"}}}
```

A prompt, run start or model call refused by the daily spend cap:

<!-- example: error.spend_limit_reached.prompt -->
```json
{"jsonrpc": "2.0", "id": "req-2", "type": "error",
 "error": {"code": -32600,
           "message": "Today's spend limit ($2.00) is reached. Raise it to continue.",
           "data": {"reason": "spend_limit_reached", "spent_usd": 2.5, "limit_usd": 2.0}}}
```

## 3. Events

- **Broadcast** (domains `permissions`, `rules`, `folders`, `privacy`, `notes`, `owner_auth`):
  sent to every authenticated client with a global `seq`, strictly increasing per backend
  process and shared with existing `session`/`notes`/`memory` events. The app drops a `seq`
  at or below the last seen and resets on disconnect.
- **Request-scoped** (domains `task`, `step`, `plan`, `approval`, `doc`): envelope `id` is the
  prompt request id, there is no `system.seq`, and payload `task_seq` starts at 1 and increases
  per request. Failed sends may leave gaps. The app drops a `task_seq` at or below the last seen
  for that request. From P2 the task journal owns allocation and passes it to the bridge.
- Old apps ignore unknown domains; new apps ignore unknown actions.
- Request-scoped event payloads contain only ids, enums and counts (A-18). Paths, model text,
  quotes, diffs and plan operations travel in RPC results. Each phase owns its payload schema;
  the generic helpers validate the JSON shape, domains, action and sequence.
- With the outbox enabled, each request message carries wire `meta`: `message_id`,
  `request_id`, a per-request `sequence` (from 1), `queued_at` and `ephemeral`. The outbox
  persists nothing and tracks no acknowledgements (owner decision, 2026-10-27): the app never
  sent `ipc.ack` and there is no replay, so the former ACK journal `ipc_outbox.jsonl` only
  filled to its cap across restarts and then refused every final result. The first start of
  this version deletes that file (never a backup beside it). `ipc.ack` is still answered for
  older clients, always `{"acked": false, ...}`, and changes nothing. Payloads and raw
  transport errors are never persisted; a future replay must use the `outbox` purpose key.
- `meta.ephemeral` identifies a message whose content must not be retained by any store
  (for example the protocol trace). Answer `stream` chunks and provider `thought` summaries
  always carry `ephemeral: true`, even for a retained conversation. When the owner has made a
  request private, its owner-bound deliveries use the ephemeral policy. Outbox `queued_at` is
  a Unix-seconds number; it is not an epoch-millisecond `*_ms` field.
- `thought.text` is a provider-supplied summary and, like streamed answer text, is untrusted
  presentation content. It is distinct from the host's trusted status and approvals; it
  cannot authorize an action. These messages use the existing prompt/stream transport and
  do not add a lifecycle-event domain or a new advertised feature. The host emits summaries
  only when the prompt's `thought_summaries` parameter is the JSON literal `true` and the
  provider supplies text, capped at 16,000 characters per model-call iteration. A
  `thought.done` marker signals a summary boundary, not completion of the request.

These examples specify the envelopes. P2 and P3 define the final event payloads; P0 adds
no event producer or feature flag.

<!-- example: envelope.broadcast -->
```json
{"jsonrpc": "2.0", "id": "6f1c2b9e-0d4a-4a8e-9b51-3c2d7e8f9a10", "type": "system",
 "system": {"event": "lifecycle", "domain": "folders", "action": "changed",
            "payload": {"version": 4}, "seq": 12}}
```

<!-- example: envelope.request_scoped -->
```json
{"jsonrpc": "2.0", "id": "req-42", "type": "system",
 "system": {"event": "lifecycle", "domain": "task", "action": "started",
            "payload": {"task_seq": 1}}}
```

The following examples show a fresh outbox for each request. `message_id` and `queued_at`
are illustrative generated values. The last example is a prompt result whose `content` is
plain answer text; redesign RPC results use the JSON-encoded content described in §0. The
content is sent to the client and kept nowhere else.

<!-- example: envelope.stream -->
```json
{"jsonrpc": "2.0", "id": "req-stream", "type": "stream", "delta": "Hello", "done": false,
 "meta": {"message_id": "00000000-0000-4000-8000-000000000001", "request_id": "req-stream",
          "sequence": 1, "queued_at": 1700000000.0, "ephemeral": true}}
```

<!-- example: envelope.thought -->
```json
{"jsonrpc": "2.0", "id": "req-thought", "type": "thought",
 "thought": {"text": "Checking the requirements.", "done": false},
 "meta": {"message_id": "00000000-0000-4000-8000-000000000001", "request_id": "req-thought",
          "sequence": 1, "queued_at": 1700000000.0, "ephemeral": true}}
```

<!-- example: envelope.ephemeral_result -->
```json
{"jsonrpc": "2.0", "id": "req-private", "type": "result", "result": {"content": "Completed."},
 "meta": {"message_id": "00000000-0000-4000-8000-000000000001", "request_id": "req-private",
          "sequence": 1, "queued_at": 1700000000.0, "ephemeral": true}}
```

| Domain | Action | Scope | Phase | Payload |
|---|---|---|---|---|

## 4. Methods

Every method here is UI-only (§6). Each implemented method gets a row and
`<method>.params` / `<method>.result` examples in its own work package.

| Method | Phase | Owner auth | Errors |
|---|---|---|---|

## 5. Features

Names each completed phase adds to `auth.hello.features`.

| Feature | Phase | Enables |
|---|---|---|
| `shell.install_protection.v1` | P0 WP0.1 | Mandatory native install/real-venv write protection (§9). |
| `spend.*` | Session 3 | The daily spend limit (always registered; [mission-protocol.md](mission-protocol.md) §5). |
| `mission.snapshot` | Session 3 | The mission-control overview (with the run manager). |
| `layout.*` | Session 3 | Task-aware layouts: pin, undo, set (with the run manager). |
| `run.compare` | Session 3 | Compare two runs. |
| `run.report` | Session 3 | Markdown run reports. |
| `bestof.*` | Session 3 | Best-of-N runs (with the run manager). |
| `prompt.prepare` | Session 6 | Recall prepared while the owner types (`docs/usage-protocol.md` counts it as speculative). |
| `model.warm` | Session 6 | Pre-warm the provider connection while the owner types (no tokens). |
| `usage.live` | Session 6 | `usage.summary`, `usage.chat` and live `usage.changed` broadcasts ([usage-protocol.md](usage-protocol.md)). |

## 6. UI-only methods (D-21)

These are IPC handlers only: no schema in `schemas/`, no model function declaration, no
`system_prompt.py` mention, no device-proxy route. Guarded by
`tests/regression/test_ui_only_methods_unreachable.py` (`UI_ONLY_METHODS`); this list must equal
that constant. Listing a method family here reserves its boundary; it does not advertise it.

- `permissions.*`
- `rules.*`
- `folders.*`
- `task.*`
- `files.undo`
- `files.plan_update`
- `plan.approve`
- `prompt.steer`
- `prompt.pause`
- `prompt.resume`
- `shell.rerun`
- `shell.history`
- `privacy.*`
- `history.*`
- `audit.status`
- `owner_auth.*`
- `tool.confirm`
- `shell.allow_list`
- `shell.allow_remove`
- `layout.*`
- `mission.*`
- `spend.*`
- `bestof.*`
- `run.compare`
- `run.report`
- `skill.*`
- `inbox.*`
- `run.background`
- `usage.*`
- `model.warm`
- `prompt.prepare`
- `context.*`
- `arch.*`
- `knowledge.*`

Session 3's methods above are specified in [mission-protocol.md](mission-protocol.md); Session 2's
(`skill.*`, `inbox.*`, `run.background`) in [skills-inbox-protocol.md](skills-inbox-protocol.md).
The model-facing `skill` tool is a separate name: it reads skill text only. Session 6's
`usage.*` (the usage meter) is in [usage-protocol.md](usage-protocol.md); `model.warm` (no params,
reply `{"warmed": bool}`) opens the provider connection ahead of a prompt and costs no tokens;
`prompt.prepare` (`{text, session_id?}`, reply `{"prepared": bool}`) embeds a draft after the owner
paused typing, while their "Prepare answers while I type" setting is on, so recall is ready at Send;
the draft is held in memory until Send or 120 s, never stored, and its cost is counted (speculative).
Session 7's (`context.*`, `arch.*`, `knowledge.*`) are in [memory-architecture/protocol.md](memory-architecture/protocol.md).

## 7. Enums

<!-- Each phase adds its enums here (levels, folder modes, expiry, tools, outcomes). -->

## 8. Change log

| Phase | WP | Change |
|---|---|---|
| P0 | WP0.1 | Added install protection and its feature gate. |
| P0 | WP0.1 / A-24 | Retained exact-command administrator escalation with fresh owner approval. |
| P0 | WP0.3 | Added the conventions, error vocabulary and UI-only reachability contract. |
| P0 | WP0.6 | Added app feature accessors and preserved structured RPC refusals in Swift. |
| P0 | WP0.4 | Added structured error builders, ordered event helpers, authenticated broadcasts, and metadata-only ACK storage. |
| P0 | WP0.5 | Routed owner authentication through its replaceable port and added the shared millisecond clock. |

## 9. Backend install protection (A-17 / H2) and administrator commands (A-24)

The backend advertises `shell.install_protection.v1` in `auth.hello.features`. The app records
the authenticated feature set and clears it on disconnect. It advertises its matching device
capability only when that backend feature is present; otherwise shell commands are unavailable.
The backend refuses chat-shell runs and computer-use shell actions on an older app, before
requesting approval or sending an act. Other computer-use actions are unaffected.

Both `shell.run` and the `shell` object of `computer.act` carry `hard_denied_writes`, computed
by the backend at startup from its install root and the real `.venv` target. This is host
configuration, never a model input or approval-card grant. The list is required, nonempty,
limited to 32 absolute non-root paths of at most 4096 UTF-8 bytes each, without NUL. Invalid or
missing data refuses execution. A changed list replaces the native session and ends its jobs.

All sandboxed command paths, including approved git argv runs, apply these denies after every
grant. Ancestors cannot be renamed or removed to move the protected tree out of its policy.
Ordinary sibling files remain writable. A-24 in `backend-plan/00-architecture.md` explicitly
retains chat sudo as an administrator exception. The agent may request it, but nothing runs
until the owner approves that exact command with owner authentication. Each run also uses
`sudo -k` for fresh macOS Touch ID escalation. The card is high risk, never offers Always Allow,
and discloses that the command runs outside the sandbox and can change the agent's code,
environment and stored data. Mandatory denies still apply to every later sandboxed run;
computer-use `run_shell` continues to refuse sudo.

<!-- example: shell.install_protection.sandbox -->
```json
{
  "allowed_roots": ["/Users/me/Documents"],
  "home": "/Users/me",
  "base_path": "/usr/bin:/bin:/usr/sbin:/sbin",
  "hard_denied_writes": ["/Users/me/Developer/ai-agent", "/Users/me/envs/ai-agent"]
}
```

The existing T0 approval fields carry the administrator scope; there is no new approval path
or model-supplied permission. Missing/failed owner authentication, denial, timeout, disconnect,
an Always response or a replay authorizes nothing. `detail` is the exact, normalized argv
displayed to the owner. The real wire adds the host-minted `approval_id`.

<!-- example: shell.admin_approval -->
```json
{
  "tool": "shell",
  "title": "Run administrator command",
  "detail": "sudo -k /usr/bin/printf 'admin marker'",
  "reasons": [
    "Runs as administrator outside the shell sandbox. Can change the agent's code, environment and stored data.",
    "runs as root (sudo)"
  ],
  "risk": "high",
  "offers_always": false,
  "requires_owner_auth": true
}
```

## 13. Owner approval deadlines and resolutions (P1)

`system.approval_events` advertises T0 deadline and resolution support. The app checks this
feature before consuming deadline fields or host resolutions. A positive `expires_at_ms` is
Unix milliseconds; `timeout_ms` describes the host's window. The app displays a countdown and
never approves, denies or sends a message because the countdown reached zero. The default
launch-environment window is 120 seconds, clamped to 30–600. The approval port exempts its wait
from the prompt timeout; a prompt's total exempt T0 approval wait is capped at 15 minutes.
Legacy `request_permission` and computer-use task approval keep their existing envelopes.

<!-- example: approval.deadline -->
```json
{"approval_id":"approval-123","title":"Run command","detail":"pwd","reasons":[],"risk":"medium","offers_always":false,"requires_owner_auth":false,"expires_at_ms":1793000120000,"timeout_ms":120000}
```

Each T0 card gets one request-scoped `approval.resolved` attempt after the audit write and before
the tool receives its result. Delivery is best effort after disconnect. It carries the prompt
id as envelope id, a task sequence and no lifecycle sequence. Decisions are `once`, `always`,
`deny`, `timedOut`, `disconnected` and `undelivered`; `via` is `card`, `stop` or `host` in P1
(`plan_review` is reserved for P5). An audit failure changes an approval to `deny`/`host`.
A host denial supersedes the app's optimistic owner answer. Existing tools still receive the
Ruling 82d `timeout`/`undelivered` distinctions, so unanswered cards never become sticky denials.
The event and audit contain ids, enums, counts and timings; they never contain card details.

<!-- example: approval.resolved -->
```json
{"jsonrpc":"2.0","id":"req-42","type":"system","system":{"event":"lifecycle","domain":"approval","action":"resolved","payload":{"approval_id":"approval-123","decision":"timedOut","via":"host","at_ms":1793000120000,"task_seq":2}}}
```

Only the host can set `approval_id`, `expires_at_ms`, `timeout_ms`, `task_id`, `action_id`,
`digest`, `preapproved`, `via` and `ref` in card arguments. All model-authored tool notifications
and result tool argument maps strip these keys. `plan_id` remains a real tool argument.

## 14. Final prompt usage (P1)

`result.usage` advertises usage support; the app gates on it. Successful sync, async and
streamed Gemini generations report into one context-bound, thread-safe meter, including thinking
and computer-use generations. Failed calls and embeddings are excluded. The final result freezes
the meter, and late worker completions cannot change it. A token field is omitted if no provider
call supplied it; a reported zero is retained. `model_calls` counts successful generations and
`calls_reported` counts calls supplying at least one counter. Distinct host-selected model ids
are capped at eight. `duration_ms` uses a monotonic clock. P1 supplies no task receipt, persisted
task usage or step counts; these remain dependent work in P2/P5. The timeline shows known usage,
labelled “reported tokens” when any token category is missing.

<!-- example: result.usage -->
```json
{"jsonrpc":"2.0","id":"req-42","type":"result","result":{"content":"Done.","usage":{"model_calls":1,"calls_reported":1,"model":"gemini-test","models":["gemini-test"],"tokens_in":100,"tokens_out":20,"tokens_thinking":5,"duration_ms":250,"mode":"direct","deep_think":false}}}
```

## Owner signatures: canonical form (P8 WP8.1 foundation)

The shared Python/Swift contract is pinned by `tests/fixtures/owner_auth/vectors.json`.
Decoded JSON values only: lowercase ASCII snake_case object keys (1–64 bytes), safe
integers within ±(2^53−1), booleans, null, exact Unicode strings, arrays and objects.
Floats, non-finite numbers, lone surrogates and other native types are refused. No Unicode
normalization is performed. Keys sort by UTF-8 bytes; strings use the JSON short escapes
and lowercase control-character escapes. Limits: depth 8, 1,000 items per array, 64 keys
per object, 65,536 canonical UTF-8 bytes.

Only top-level `correlation_id`, `owner_auth`, `owner_authenticated` and
`previous_owner_auth` are excluded from the signed parameter digest. All other fields
remain bound. The signing payload has exactly `v`, `method`, `params_sha256`, `nonce`
and `issued_at_ms`. The key fingerprint is the first 16 bytes of SHA-256 of SPKI DER,
encoded as 32 lowercase hex characters.

Python and CryptoKit verify both languages' DER ECDSA P-256 signatures in the fixture,
including a valid high-S variant. Tampered payloads, wrong keys and raw r||s bytes fail.
The fixture private scalar is explicitly TEST ONLY, published in
[RFC 6979 A.2.5](https://www.rfc-editor.org/rfc/rfc6979.html#appendix-A.2.5).
`scripts/owner_auth_vectors.py` regenerates only `python_signed_*`; the native recorder
is opt-in with `AIAGENT_UI_RECORD_OWNER_AUTH_VECTORS=1` and never writes files.

This foundation advertises no owner-auth feature and changes no production approval
authority. Signed verification, nonce/enrollment storage and live Secure Enclave service
remain the later P8 work packages and their stated dependencies.

## 15. Tasks and receipts (P2)

Every prompt is a task (`task-<32 hex>`, minted by the backend). Its receipt is host facts only:
counts come from engine results and host events, problem titles and texts are host templates,
names are sanitised, and nothing in a receipt is model text. Feature keys (`auth.hello`):
`system.task_events` (the events), `task.list` and `task.receipt` (the methods, UI-only: only the
Mac's own app gets an answer, anything else `not_owner`). A host with the receipt undo engine also advertises `files.undo`. Older hosts
return null operation undo details and zero eligible operations.

**Events** are request-scoped (`domain` `task`; envelope `id` is the prompt's request id), each
with `task_id` and `task_seq`; a task's `started` comes first, `finished` once.

<!-- example: event.task.started -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b", "task_seq": 1, "parent_task_id": null, "plan_id": null, "request_id": "5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21", "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b", "origin": "prompt", "mode": "direct", "deep_think": false, "started_at_ms": 1792746000000}
```

<!-- example: event.task.updated -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b", "task_seq": 3, "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0, "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1, "undone": 0, "undo_eligible": 3, "commands": 1, "commands_failed": 0, "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0, "failed_calls": 0}, "amended": false}
```

<!-- example: event.task.finished -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b", "task_seq": 4, "outcome": "succeeded", "ending": "completed", "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0, "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1, "undone": 0, "undo_eligible": 3, "commands": 1, "commands_failed": 0, "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0, "failed_calls": 0}, "ended_at_ms": 1792746134000, "stopped_at_step": null, "problem_codes": [], "saved": true}
```

The prompt's final `result` carries its `task_id`:

<!-- example: result.task_id -->
```json
{"content": "Moved 2 invoices into Invoices and moved the installer to the Trash.", "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"}
```

**`task.list`** (`session_id` 1–128 chars, `before_ms` ≥ 0 exclusive, `limit` 1–100, default 50):
newest first; `next_before_ms` pages on; `retention` is the current policy, `store` `ok`,
`damaged` or `unavailable`. Errors: `invalid_params`, `not_owner`.

<!-- example: task.list.params -->
```json
{"limit": 50}
```

<!-- example: task.list.result -->
```json
{
  "tasks": [
    {
      "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
      "origin": "prompt",
      "parent_task_id": "task-0a1b2c3d4e5f60718293a4b5c6d7e8f9",
      "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b",
      "title": "Tidy Downloads",
      "mode": "direct",
      "state": "finished",
      "outcome": "succeeded",
      "started_at_ms": 1792746000000,
      "ended_at_ms": 1792746134000,
      "undone_at_ms": null,
      "stopped_at_step": null,
      "first_problem": null,
      "first_problem_title": null,
      "counts": {
        "planned": 3,
        "performed": 3,
        "moved": 2,
        "renamed": 0,
        "copied": 0,
        "trashed": 1,
        "created": 0,
        "skipped": 0,
        "locked": 0,
        "kept": 0,
        "folders": 1,
        "undone": 0,
        "undo_eligible": 3,
        "commands": 1,
        "commands_failed": 0,
        "approvals": 1,
        "approvals_denied": 0,
        "notes_created": 0,
        "problems": 0,
        "failed_calls": 0
      }
    }
  ],
  "next_before_ms": null,
  "retention": "days30",
  "store": "ok"
}
```

**`task.receipt`** returns the whole receipt for `task_id`. Set `check_undo` to true for
a bounded eligibility check on a finished task. Each recorded undo carries a state, a reason
when unavailable, and its expiration time. An unfinished check returns `unknown`.
The host rechecks every selected operation at mutation time.
Operations in recorded order with host `note`s; `saved` is false while the newest state isn't on
disk. Errors: `invalid_params`, `not_found` (unknown or purged), `store_unavailable` (damaged or
newer), `not_owner`.

<!-- example: task.receipt.params -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b", "check_undo": true}
```

<!-- example: task.receipt.result -->
```json
{
  "schema": 1,
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "parent_task_id": "task-0a1b2c3d4e5f60718293a4b5c6d7e8f9",
  "plan_ids": [
    "plan-4f2a9c1b7e3d"
  ],
  "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b",
  "request_id": "5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21",
  "origin": "prompt",
  "title": "Tidy Downloads",
  "mode": "direct",
  "deep_think": false,
  "state": "finished",
  "outcome": "succeeded",
  "ending": "completed",
  "started_at_ms": 1792746000000,
  "ended_at_ms": 1792746134000,
  "undone_at_ms": null,
  "stopped_at_step": null,
  "counts": {
    "planned": 3,
    "performed": 3,
    "moved": 2,
    "renamed": 0,
    "copied": 0,
    "trashed": 1,
    "created": 0,
    "skipped": 0,
    "locked": 0,
    "kept": 0,
    "folders": 1,
    "undone": 0,
    "undo_eligible": 3,
    "commands": 1,
    "commands_failed": 0,
    "approvals": 1,
    "approvals_denied": 0,
    "notes_created": 0,
    "problems": 0,
    "failed_calls": 0
  },
  "problems": [],
  "operations": [
    {
      "op_id": "op-1f2e3d4c5b6a79880716253443526170",
      "kind": "move",
      "source": "/Users/owner/Downloads/Invoice-0412.pdf",
      "destination": "/Users/owner/Documents/Invoices/Invoice-0412.pdf",
      "status": "done",
      "note": null,
      "step": 2,
      "plan_id": "plan-4f2a9c1b7e3d",
      "cause": "op",
      "at_ms": 1792746052000,
      "undo": {
        "state": "available",
        "reason": null,
        "until_ms": 1792832452000,
        "checked_at_ms": 1792746200000
      }
    },
    {
      "op_id": "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9",
      "kind": "move",
      "source": "/Users/owner/Downloads/Invoice-0413.pdf",
      "destination": "/Users/owner/Documents/Invoices/Invoice-0413.pdf",
      "status": "done",
      "note": null,
      "step": 2,
      "plan_id": "plan-4f2a9c1b7e3d",
      "cause": "op",
      "at_ms": 1792746052000,
      "undo": {
        "state": "available",
        "reason": null,
        "until_ms": 1792832452000,
        "checked_at_ms": 1792746200000
      }
    },
    {
      "op_id": "op-0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e",
      "kind": "trash",
      "source": "/Users/owner/Downloads/Setup.dmg",
      "destination": "/Users/owner/.Trash/Setup.dmg",
      "status": "done",
      "note": null,
      "step": 2,
      "plan_id": "plan-4f2a9c1b7e3d",
      "cause": "op",
      "at_ms": 1792746053000,
      "undo": {
        "state": "available",
        "reason": null,
        "until_ms": 1792832453000,
        "checked_at_ms": 1792746200000
      }
    }
  ],
  "operations_dropped": 0,
  "commands": [
    {
      "run_id": "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10",
      "command": "ls -la ~/Downloads",
      "command_truncated": false,
      "cwd": "/Users/owner",
      "exit_code": 0,
      "duration_ms": 412,
      "status": "ok",
      "note": null,
      "decision": "auto_read_only",
      "step": 1,
      "background": false,
      "started_at_ms": 1792746010000
    }
  ],
  "commands_dropped": 0,
  "approvals": [
    {
      "approval_id": "approval-7c0e4b1a-2f3d-4e5c-8b9a-1d2e3f4a5b6c",
      "tool": "files",
      "risk": "high",
      "what": "Apply file changes",
      "decision": "once",
      "auto_denied": false,
      "via_owner_auth": false,
      "via": "card",
      "at_ms": 1792746050000,
      "step": 2
    }
  ],
  "approvals_dropped": 0,
  "created": [],
  "created_dropped": 0,
  "saved": true,
  "undo_checked_at_ms": 1792746200000
}
```

**`files.undo`** reverses recorded changes after the owner chooses operations in the receipt.
Send the task ID and either `"all"` or 1–2,000 distinct operation IDs. The host audits the
request, processes the selection newest first, and reports each outcome. A missing task
returns `not_found`. A running task or concurrent undo returns `busy`. An unavailable
receipt or failed pre-action audit returns `store_unavailable`.

The 24-hour window starts when each change is recorded. A changed fingerprint, an occupied
destination or loss of write access can prevent reversal. The host uses Trash for reversals
that remove an item. A repeat request for an explicitly selected, already reversed operation
returns `already_undone`. Receipts created without undo records cannot be reversed through this method.

<!-- example: files.undo.params -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
 "op_ids": ["op-1f2e3d4c5b6a79880716253443526170", "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9"]}
```

<!-- example: files.undo.result -->
```json
{
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "results": [
    {"op_id": "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9", "status": "cant_undo", "reason": "occupied"},
    {"op_id": "op-1f2e3d4c5b6a79880716253443526170", "status": "undone"}
  ],
  "outcome": "succeeded",
  "undone_at_ms": null,
  "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0,
             "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1,
             "undone": 1, "undo_eligible": 2, "commands": 1, "commands_failed": 0,
             "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0,
             "failed_calls": 0}
}
```

<!-- example: error.busy.files_undo -->
```json
{"code": -32600, "message": "This task is still running.", "data": {"reason": "busy"}}
```
