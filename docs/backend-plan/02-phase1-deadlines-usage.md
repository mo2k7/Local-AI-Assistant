# 02 · Phase 1: approval deadlines (R1) and token usage (R6)

Status: ready for implementation. It implements D-02 and D-16 of `00-architecture.md`. Line
references were checked against `redesign/main` at `d74e315` on 2026-10-23.

Read `CLAUDE.md` and `00-architecture.md` first. Where this spec and either of them disagree, they
win. Stop and raise it; don't diverge quietly.

---

## 1. Outcome

After this phase the owner gets three things they don't have today:

1. **A real countdown on every owner-approval card.** The backend sends the card's deadline, so the
   T05 Approval card shows "Denies in 1:56" instead of "Denies itself if you don't answer". The
   window becomes 120 s by default and can be set from 30 to 600 s.
2. **An honest closed state.** When the host denies a card because nobody answered, the card says
   "Denied · no answer in time". The host sends that resolution, so the timed-out state is real.
   Today it is never reported, and a card left alone looks pending forever. A Stop while a card is
   open closes the card as denied.
3. **Token usage for each answer.** Every final `result` reports what the model calls in that prompt
   used: input, output and thinking tokens, number of calls, model, mode, Deep Think and duration.
   The timeline's end node shows "18,420 tokens · gemini-2.5-pro". The receipt's Usage tab renders
   real fields, and P2 fills them in for every task.

The phase removes these `STUB(Txx)` markers (`handoff/status/STUBS.md`):

| Where | Task | Item | Removed in |
|---|---|---|---|
| `ui/AIAgentUI/Views/Approval/ApprovalCard.swift:93` | T05 | R1 | WP 1.3 |
| `ui/AIAgentUI/Views/Receipt/ReceiptPresentation.swift:32` | T10 | R6 | WP 1.5 |
| `ui/AIAgentUI/Views/Receipt/ReceiptPresentation.swift:547` | T10 | R6 | WP 1.5 |

After this phase the R1 and R6 counts in `STUBS.md` are both 0.

The composer has no usage surface: no file in `ui/AIAgentUI/Views/Composer/` mentions tokens or
usage, so it gets no work here. The timeline's end node is where per-run usage is "real" in P1.

---

## 2. Scope

**In scope**
- One approval window: `AI_AGENT_APPROVAL_TIMEOUT_S`, default 120 s, clamped to 30–600 s with a
  warning (D-02).
- `expires_at_ms` and `timeout_ms` on every T0 card (`IPCApprovalPort`), computed before the card
  is sent.
- The T0 wait runs exempt from the prompt timeout, so the deadline on the wire is exact.
- The request-scoped `approval.resolved` event, exactly one per T0 card.
- One `approval_resolved` audit record per T0 card. It holds ids and enums only and fails closed.
- Host card keys (`approval_id`, `expires_at_ms`, `timeout_ms`, `task_id`, `action_id`, `digest`,
  `preapproved`, `via`, `ref`) are stripped from every model-authored argument map sent to the app.
- The contract types `ModelCallUsage` and `Usage` and the usage sink (ContextVar) in `contracts`;
  `UsageMeter` in `core`. `GeminiClient` reports every successful generation, including computer-use
  agent steps and Deep Think thoughts.
- `usage` on every final `result` of a prompt.
- Swift: `approval.resolved` → `RunEvent.approvalResolved`, deadline sanity, `result.usage`
  decoding, the timeline usage line, field-level optional `Usage`, and the receipt Usage tab without
  the capability flag.
- Feature names `system.approval_events` and `result.usage` in `auth.hello`.
- `docs/redesign-protocol.md` sections and examples for all of the above (D-23).

**Out of scope**
- `task_id` on cards, events and usage, the receipt store, and `task.finished` carrying usage. These
  are P2 (`03-phase2-tasks-receipts-undo.md`, D-03/D-04). §6.6 defines the hand-off.
- `action_id` on cards ("Edit in Settings"): P4 (`05-…`, D-08). P1 only reserves and strips the key.
- `steps_run` and `steps_total` in usage: P5 (`06-…`, D-13). P1 reserves the fields; they stay
  absent.
- `via: "plan_review"` (pre-approval satisfies the card): P5 (`06-…`, D-12). P1 reserves the value.
- Computer-use guard cards (`computer_use/live_ipc.py` `GUARD_TIMEOUT_S`, `timeout_s`): unchanged
  (D-02).
- The computer-use **task** approval card (`orchestrator.py:1605-1700`, `computer.approval_request`
  / `computer.approval_resolved`): its wire is unchanged. It keeps reading the shared window value
  (P1-D1, §11).
- The `request_permission` card (`orchestrator.py:295-436`): its wire is unchanged apart from the
  host-key stripping every model card gets. It keeps reading the shared window value (P1-D1).
- Embedding calls (`memory/embeddings.py`): not counted as usage (P1-D9).

---

## 3. Preconditions

**Merged first: P0** (`01-phase0-hotfix-foundations.md`). P1 uses these P0 components by the
names fixed in 00 §4:

| From P0 | Name assumed here | Used for |
|---|---|---|
| X-2 | `IPCBridge.send_task_event(*, client, request_id, domain, action, payload, require_in_flight=True, task_seq=None) -> Awaitable[bool]`. It sends `SystemMessage.task_event(request_id, …)` with the prompt's request id as the envelope id, no global `seq`, and the bridge-allocated `task_seq` (P0-D9). From P2 on, `approval.resolved` goes through P2's `TaskJournal.emit` instead (reached as `current_task().events`), which adds `task_id` and allocates `task_seq` per task (P0-D17, P2-D13). | `approval.resolved` |
| X-5 | `contracts/ports/clock.py` `Clock` with `wall_ms() -> int` (unix epoch ms) and `monotonic_ms() -> int` (integer ms), and P0's `SystemClock` (`agent_host/memory/clock.py`). | deadlines, `at_ms`, waits |
| X-10 | `docs/redesign-protocol.md` and `tests/unit/test_redesign_protocol_doc.py` (`<!-- example: name -->` blocks) | wire docs |

These are P0's canonical names (A-13). Don't add a second clock or a second event sender.

**Work package order.** WP 1.1 → WP 1.2 → WP 1.3, and WP 1.4 → WP 1.5. The two chains are
independent.

**Features the app needs.** The Swift side gates on the data itself (P1-D11): a card without
`expires_at_ms` shows the stand-in line, and a `result` without `usage` shows no usage. The backend
still advertises `system.approval_events` (WP 1.3) and `result.usage` (WP 1.5) in `auth.hello`
`features` for diagnostics and later phases. Neither goes into Swift's `requiredBackendFeatures`
(D-11).

---

## 4. Decisions applied

**D-02 · Approval wait 120 s, configurable, deadline on the wire**
- `resolve_approval_timeout_s` (WP 1.1) gives one window: default 120 s, `AI_AGENT_APPROVAL_TIMEOUT_S`
  clamped to 30–600 s with a warning.
- `IPCApprovalPort._ask` computes `expires_at_ms` and `timeout_ms` before it sends the card (WP 1.2).
- The host stays the only party that times out (C3/C16). Swift only displays the deadline and never
  sends anything when it reaches 0:00.
- The T0 wait (files apply included) runs inside `exempt_from_prompt_timeout()`, injected at
  composition. A prompt timeout therefore can't end a card early, and a card can't outlive its
  prompt.
- Guard timeouts are unchanged.

**D-10 · Events.** `approval.resolved` is request-scoped. It uses the prompt's request id as the
envelope id, carries `task_seq` and no global `seq`, and is sent with `require_in_flight=False`, so
it still arrives after Stop.

**D-11 · Feature negotiation.** Both new features are additive. Old apps ignore them, and new apps
keep the honest fallback against old backends.

**D-16 · Usage**
- Sources: the Gemini SDK `usage_metadata` (`prompt_token_count`, `candidates_token_count`,
  `thoughts_token_count`), summed per request now and per task from P2.
- `usage` goes on the final `result`; P2 adds it to `task.finished`.
- A token field is absent when no call reported it. It is never sent as zero.

**D-21 · Model-facing surface.** Unchanged: P1 adds no model tool, schema or IPC method.

**D-22 · Audit.** The `approval_resolved` record holds ids, enums, counts and durations only. It is
written before the event and before the tool learns the decision, and it fails closed (P1-D5).

**D-23 · Wire doc.** `docs/redesign-protocol.md` gains three sections with examples (§7).

### Spec-level decisions

| Id | Decision | Why |
|---|---|---|
| P1-D1 | Deadline fields and `approval.resolved` apply to **T0 cards** (`IPCApprovalPort`) only. `request_permission` and the computer-use task approval keep their own wire. Both still read the one window value, so all three default to 120 s. | 00 §2 defines T0 as the `IPCApprovalPort` cards. `request_permission` is a legacy alert built from model-authored arguments, and the app identifies its steps by exact argument equality (`RunEventMapper.canonicalKey`), so host fields added to its PENDING card would split one step into two. The computer-use protocol is out of scope. |
| P1-D2 | Every T0 wait runs inside `timeout_exempt()` in the port itself, not in each tool. | One place makes `expires_at_ms` exact for files apply, shell and any future T0 tool. The shell's own exemption (`shell/plugin.py:532`) nests harmlessly (`PromptClock` counts depth). |
| P1-D3 | `via` ∈ `card`, `stop`, `host`, `plan_review`. P1 never emits `plan_review`; P5 does (D-12). | It records who ended the card without adding decision values. |
| P1-D4 | A cancelled wait is classified as follows: client gone → `disconnected`/`host`; else the request was cancelled by its owner → `deny`/`stop`; else → `deny`/`host`. | Stop, disconnect and shutdown all cancel the prompt task. Only the connection state and the cancelled-request set tell them apart. |
| P1-D5 | The port writes one `approval_resolved` audit record before it emits the event and returns. If that write raises and the resolution was `once` or `always`, the resolution becomes `deny`/`host`. | Evidence of timeouts and stops, and audit-before-act (D-22). It only ever makes things stricter. |
| P1-D6 | `HOST_CARD_KEYS = {approval_id, expires_at_ms, timeout_ms, task_id, action_id, digest, preapproved, via, ref}` are stripped from model-authored arguments now, including the keys later phases start sending: `task_id` (reserved; P2 sends it on no card in v1), `action_id` (P4), `digest`, `preapproved`, `via` (P5) and `ref` (P7). | The model must never be able to forge a key the app reads as host data. Reserving them before the app reads them leaves no window. No schema in `schemas/` declares any of them (a test proves it). |
| P1-D7 | The 30–600 s clamp lives in env resolution. The port accepts any finite timeout > 0. | Tests use sub-second windows. Production values always pass through the clamp. |
| P1-D8 | Usage flows through a ContextVar sink in `contracts/types/usage.py`. `GeminiClient` reports after every successful `generate_content`, sync and async. The orchestrator binds one `UsageMeter` per prompt. | It catches every generation call (first turn, continuations, retries, the live-web audit, Plan Mode nudges, computer-use agent steps) without touching the `computer_use` package or each call site. `asyncio.to_thread` copies the context, so worker-thread calls report into the right meter. |
| P1-D9 | Only `generate_content` counts. `embed_content` (memory) doesn't. | D-16 names the generation counters. Embeddings report no `usage_metadata` of that shape. |
| P1-D10 | A token field is present if at least one call reported it. `calls_reported` is the number of calls that reported any counter. `model_calls` is always present. | "Absent, not zero" (D-16), plus an honest signal when coverage is partial. |
| P1-D11 | Swift gates the countdown and usage on the presence of the data, not on `features`. | Data presence is exact; a feature flag could only be looser. Both features are still advertised. |
| P1-D12 | Swift ignores `timeout_ms` (the app and backend share one clock). A missing or ≤ 0 `expires_at_ms` gives no deadline. | It keeps one source of truth for the countdown. |
| P1-D13 | Swift maps `disconnected` and `undelivered` to `.deny` and ignores unknown decision values. | The app never shows a resolution it can't name. In practice these two never reach the app that showed the card. |
| P1-D14 | Swift `Usage` fields become optional and `ReceiptCapabilities` is deleted. Rows render per field. | One flag for "usage exists" can't express D-16's per-field absence. |
| P1-D15 | Usage reaches the timeline through `ChatState.lastResultUsage`, which is set synchronously before the completion is handled. It is not a new `RunEvent` case. | The timeline ledger is driven by `TimelineLiveSnapshot`, and the `RunEventStream` consumer is asynchronous, so the usage could land after the run ended. P2's `RunEvent.finished(TaskReceipt)` carries task usage. |
| P1-D16 | `Usage.models` keeps at most 8 distinct ids, in first-use order. | It bounds payload size. One prompt uses one model in practice. |

---

## 5. Current code (verified)

**Approvals (Python)**

| Where | What it does today |
|---|---|
| `agent_host/adapters/ipc_approval.py:28-40` | `IPCApprovalPort.__init__(ipc_bridge, pending, responses, *, timeout_s=60.0)`. |
| `agent_host/adapters/ipc_approval.py:48-80` | `_ask` mints `approval-<uuid4>`, registers the future, sends `ToolCallNotification.approval_request` with `require_in_flight=True`, and waits `asyncio.wait_for(future, 60 s)`. Undelivered, timeout and `ConnectionError` → `"deny"`. Nothing tells the app, and `CancelledError` propagates silently. |
| `agent_host/adapters/ipc_approval.py:83-95` | `_decide`: anything but a valid owner `once`/`always` → `"deny"`; `always` needs `offers_always`; `requires_owner_auth` needs `owner_authenticated`. |
| `agent_host/contracts/types/approval.py:14-36` | `Risk`, `ApprovalDecision = Literal["once","always","deny"]`, `DECISIONS`, frozen `ApprovalRequest`, `ApprovalRequester`. |
| `agent_host/contracts/ports/approval.py:11-14` | `ApprovalPort.requester(*, client, request_id)`. |
| `agent_host/composition.py:109-123` | `build_approval_wiring(ipc_bridge, pending, *, timeout_s)` builds the port and classifier. |
| `agent_host/main.py:438` | `confirmation_timeout_seconds = 60.0` (a literal, no env). |
| `agent_host/main.py:455-456` | The prompt timeout (default 300 s, max 900 s) from env. |
| `agent_host/main.py:516-518` | `build_approval_wiring(ipc_bridge, pending_tool_confirmations, timeout_s=confirmation_timeout_seconds)`. |
| `agent_host/main.py:547`, `:608` | The same value goes to `PromptOrchestrator` and `InfrastructureHandlers`. |
| `agent_host/core/orchestrator.py:373-395` | The `request_permission` wait: `wait_for(future, self._confirmation_timeout_seconds)`. Not exempt. |
| `agent_host/core/orchestrator.py:1640-1700` | The computer-use task approval: it sends `timeout_seconds` (line 1659), waits exempt (1680-1692) and emits `computer.approval_resolved`. |
| `agent_host/core/orchestrator.py:244-251` | `approval_requester` binds the port to one prompt. |
| `agent_host/core/orchestrator.py:2339-2361` | Files: `execute_scoped` with `FileToolContext(request_approval=…)`. The approval wait sits outside the tool timeout and is **not** exempt from the prompt timeout. |
| `agent_host/adapters/tools/files/plugin.py:189-221` | `execute_scoped`: for `apply`, `await ctx.request_approval(request)` (line 207); only `"once"` makes a permit. |
| `agent_host/adapters/tools/shell/plugin.py:521-534` | Shell: `with ctx.timeout_exempt(): decision = await ctx.request_approval(request)`. |
| `agent_host/core/reliability.py:89-145` | `PromptClock` (depth-counted exemption) and `exempt_from_prompt_timeout()`. |
| `agent_host/core/reliability.py:149-183` | `run_with_prompt_timeout`: exempt time doesn't count, and expiry is never fired while exempt. |
| `agent_host/core/reliability.py:186-214` | `TimeoutBudget` (`confirmation_timeout_seconds` is used only by `phase_timeout("confirmation")`, which nothing calls). |
| `agent_host/core/handlers/infrastructure.py:528-541` | `TimeoutBudget` built per prompt. |
| `agent_host/core/handlers/infrastructure.py:557-597` | `run_with_prompt_timeout(orchestrator.process_prompt(…))`; a timeout → `prompt_timeout` error. |
| `agent_host/core/handlers/infrastructure.py:621-672` | `handle_cancel`: `_mark_cancelled(request_id)`, pops the **request-keyed** pending confirmation (never a T0 `approval-…` one), `task.cancel()`. |
| `agent_host/core/handlers/infrastructure.py:679-765` | `handle_tool_confirm`: unknown id → "No pending confirmation" (697-705); same-client check (707-715); T0 answers go into `approval_responses` (735-748); first answer wins (`pending_future.done()`). |
| `agent_host/core/handlers/infrastructure.py:1586-1603` | Disconnect: `cancel_requests_for_client` → `task.cancel()`. |
| `agent_host/core/services/runtime_services.py:128-135` | `_mark_cancelled` adds to the cancelled set shared with `IPCBridge._cancelled` (`main.py:407-413`). |
| `agent_host/core/services/ipc_bridge.py:50-61` | `client_is_connected(client)`. |
| `agent_host/core/services/ipc_bridge.py:63-73` | In-flight check, using `_cancelled`. |
| `agent_host/contracts/types/ipc_messages.py:228-233` | `_without_approval_id` (Ruling 21) drops only `approval_id`. |
| `agent_host/contracts/types/ipc_messages.py:236-275` | `ToolCallNotification.create` strips; `approval_request` is the only builder that may set `approval_id`. |
| `agent_host/contracts/types/ipc_messages.py:325-347` | `ResultMessage.create(request_id, content, tool_calls=None)`; strips `approval_id` from `tool_calls`. |
| `agent_host/ipc/server.py:288-299` | `_auth_feature_list`: base set plus registered handlers. |
| `agent_host/main.py:724-765` | `handle_version` lists features. |

**Usage (Python)**

| Where | What it does today |
|---|---|
| `agent_host/gemini_client.py:865-959` | `_execute_with_retry`: sync `models.generate_content` (lines 897-901), then `_parse_response`. Runs in a worker thread (`run_blocking_with_timeout` uses `asyncio.to_thread`, `runtime_services.py:179-193`). |
| `agent_host/gemini_client.py:620-667` | `_aio_generate_with_retry`: async `aio.models.generate_content`, used by `agent_step_generate` (565-618), which computer use calls (`computer_use/reasoner.py:333`). Returns the raw response. |
| `agent_host/gemini_client.py:961-1029` | `_parse_response` keeps `raw_response`. Nothing reads `usage_metadata`. |
| `agent_host/core/orchestrator.py:525-2672` | `process_prompt`: every model call (1022-1056 and the continuation retries) and every final `result` is in this one function. |
| `agent_host/core/orchestrator.py:748, 845, 1294, 1397, 2487, 2502, 2555, 2572` | The eight final `ResultMessage.create(...)` sends. |
| `agent_host/core/orchestrator.py:2080` | `await self._computer_use_launcher(...)`: the computer-use session runs in the prompt task's context. |
| `agent_host/core/handlers/infrastructure.py:1128` | `Reasoner(self._gemini_client, …)`: computer use uses the same `GeminiClient`. |
| `google-genai` 1.62.0 | `GenerateContentResponse.usage_metadata: GenerateContentResponseUsageMetadata` with `prompt_token_count`, `candidates_token_count`, `thoughts_token_count` (Optional[int]). Thoughts are reported for thinking models even with `include_thoughts=False`. |

**Swift**

| Where | What it does today |
|---|---|
| `ui/AIAgentUI/Models/Redesign/RunEventStream.swift:25-64` | `AgentHostMessage` (status/stream/toolCall/result/failure); `.system` → nil. |
| `…/RunEventStream.swift:95-96` | `.result` → `[.runCompleted]`. |
| `…/RunEventStream.swift:217, 223-230` | The card's `deadline` comes from `expires_at_ms` (`.int`/`.double`), with no sanity check. |
| `…/RunEventStream.swift:324-328` | `approvalAnswered` (the app reports its own answer; never `.timedOut`). |
| `ui/AIAgentUI/Models/Redesign/RunModels.swift:54-56, 66-80` | `ApprovalRequest.deadline`; `ApprovalDecision {deny, allowOnce, alwaysAllow, timedOut}`. |
| `ui/AIAgentUI/Navigation/RunEventRouter.swift:49-62` | `.approvalResolved` → `ApprovalCardRegistry.hostResolved`. |
| `ui/AIAgentUI/Navigation/ApprovalCardRegistry.swift:42-64` | One model per approval id. `hostResolved` for an unknown id is dropped. |
| `ui/AIAgentUI/Views/Approval/ApprovalCardModel.swift:380-391` | `hostResolved(_:)`: the only path to `.resolvedByHost`. |
| `ui/AIAgentUI/Views/Approval/ApprovalCard.swift:93-94` | `STUB(T05)` with `noDeadline` "Denies itself if you don't answer". |
| `…/ApprovalCard.swift:268-277, 462-465` | The timer reads the host deadline once a second (display only). |
| `ui/AIAgentUI/State/AppState.swift:881-917` | IPC callbacks feed `runEventStream`. |
| `…/AppState.swift:3150-3192` | `handleSystemEvent`: the lifecycle `seq` guard, then a domain switch (`default: break`). |
| `ui/AIAgentUI/IPC/IPCClient.swift:211-216` | `IPCSystemEvent {domain, action, payload, seq}`. |
| `…/IPCClient.swift:420, 480-484, 1207-1244` | `onComplete(content)`; `dispatcher.onComplete(requestId, content)`; `handleComplete(requestId:content:)`. |
| `ui/AIAgentUI/IPC/StreamingParser.swift:210, 289-296` | `onComplete: ((String, String?) -> Void)?`; `handleResult`. |
| `ui/AIAgentUI/IPC/MessageProtocol.swift:279-294` | `ResultResponse.ResultData {content, toolCalls}`, synthesized `Decodable`. |
| `ui/AIAgentUI/Models/Redesign/ReceiptModels.swift:94-103` | `Usage`, with all fields non-optional. |
| `ui/AIAgentUI/Views/Receipt/ReceiptPresentation.swift:27-39, 516-580` | `ReceiptCapabilities.usageAvailable` (live = false); `ReceiptUsage` rows and line. |
| `ui/AIAgentUI/Views/Timeline/TimelineModel.swift:268-283, 460, 595-600` | `TimelineRunRecord`; `TimelineItem.Kind.endDone(duration:)`. |
| `ui/AIAgentUI/Views/Timeline/TimelineNodeViews.swift:236-237, 939-954` | `TimelineEndDoneContent(duration:receipt:)`. |
| `ui/AIAgentUI/Views/Timeline/TimelineLive.swift:29-42` | `liveSnapshot(chat:app:isConnected:)`. |
| `ui/AIAgentUI/State/ChatState.swift:25-31` | `@Published status`, `currentToolCall`. |

---

## 6. Design

### 6.1 Contracts (Ring 0; stdlib only)

#### `agent_host/contracts/types/approval.py` (extend)

```python
from typing import Final, Literal, get_args

APPROVAL_TIMEOUT_ENV: Final = "AI_AGENT_APPROVAL_TIMEOUT_S"
APPROVAL_TIMEOUT_DEFAULT_S: Final = 120.0
APPROVAL_TIMEOUT_MIN_S: Final = 30.0
APPROVAL_TIMEOUT_MAX_S: Final = 600.0

# Keys only the host may put in a card's arguments (Ruling 21, generalised; P1-D6).
# Reserved and stripped from model arguments from P1 on, before any phase sends them:
# action_id (P4), digest / preapproved / via (P5, requested by P5), ref (P7, requested by
# P7); task_id stays reserved. plan_id is NOT a host key: it is a real files-apply argument.
HOST_CARD_KEYS: Final[frozenset[str]] = frozenset(
    {"approval_id", "expires_at_ms", "timeout_ms", "task_id", "action_id",
     "digest", "preapproved", "via", "ref"}
)

ApprovalResolution = Literal["once", "always", "deny", "timedOut", "disconnected", "undelivered"]
ApprovalVia = Literal["card", "stop", "host", "plan_review"]
RESOLUTIONS: frozenset[str] = frozenset(get_args(ApprovalResolution))
VIAS: frozenset[str] = frozenset(get_args(ApprovalVia))


@dataclass(frozen=True)
class ApprovalOutcome:
    """How one T0 card ended. Built by the host only; never from model or app text.

    ``decision`` is the effective resolution (after ``_decide``), not what the app asked for.
    Ids, enums and integers only: never the title, detail, command or reasons.
    """

    approval_id: str          # "approval-<uuid4>"
    request_id: str           # the prompt's request id (envelope id); task_id comes in P2
    tool: str                 # ApprovalRequest.tool
    decision: ApprovalResolution
    via: ApprovalVia
    owner_authenticated: bool # True only when decision is once/always and the answer carried it
    at_ms: int                # wall clock at resolution (Clock.wall_ms)
    waited_ms: int            # monotonic ms from the deadline computation to resolution
    timeout_ms: int           # the window this card had
    rule_id: str | None = None  # P4 (requested by P4): the "always" rule saved or found

    def __post_init__(self) -> None:
        if not self.approval_id.startswith("approval-") or len(self.approval_id) > 64:
            raise ValueError("approval_id must be an 'approval-' id")
        if self.decision not in RESOLUTIONS:
            raise ValueError(f"Unknown approval resolution: {self.decision!r}")
        if self.via not in VIAS:
            raise ValueError(f"Unknown approval via: {self.via!r}")
        for name in ("at_ms", "waited_ms", "timeout_ms"):
            value = getattr(self, name)
            if isinstance(value, bool) or not isinstance(value, int) or value < 0:
                raise ValueError(f"{name} must be an int >= 0")
        if self.decision in ("once", "always") and self.via not in ("card", "plan_review"):
            raise ValueError("Only the owner (card or plan review) can approve")
        if self.decision in ("timedOut", "disconnected", "undelivered") and self.via != "host":
            raise ValueError("Host resolutions must say via='host'")
        if self.via == "stop" and self.decision != "deny":
            raise ValueError("Stop always denies")
        if self.owner_authenticated and self.decision not in ("once", "always"):
            raise ValueError("owner_authenticated is recorded only on an approval")
        if self.rule_id is not None and self.decision != "always":
            raise ValueError("rule_id is set only on an always answer")

    @property
    def effective(self) -> ApprovalDecision:
        """What the tool receives: ``once``/``always`` as decided, anything else ``deny``."""
        return self.decision if self.decision in ("once", "always") else "deny"  # type: ignore[return-value]

    def to_wire(self) -> dict[str, object]:
        """``approval.resolved`` payload minus ``task_seq`` and ``task_id`` (added by the
        bridge in P1, by P2's ``TaskJournal.emit`` from P2 on). ``rule_id`` only when set (P4)."""
        wire: dict[str, object] = {"approval_id": self.approval_id, "decision": self.decision,
                                   "via": self.via, "at_ms": self.at_ms}
        if self.rule_id is not None:
            wire["rule_id"] = self.rule_id
        return wire

    def to_audit(self, *, risk: str) -> dict[str, object]:
        """The ``approval_resolved`` audit record (D-22: ids, enums, numbers only)."""
        return {"approval_id": self.approval_id, "request_id": self.request_id,
                "tool": self.tool, "risk": risk, "decision": self.decision, "via": self.via,
                "owner_authenticated": self.owner_authenticated,
                "waited_ms": self.waited_ms, "timeout_ms": self.timeout_ms}


# P2's receipt hook. It also gets the request, because a receipt row needs the card's risk and
# host-built title (requested by P2).
ApprovalOutcomeSink = Callable[[ApprovalOutcome, ApprovalRequest], None]
```

`ApprovalDecision`, `DECISIONS`, `ApprovalRequest`, `ApprovalRequester` and `PermissionClass` are
unchanged. The tool-facing contract stays `once | always | deny`.

#### `agent_host/contracts/types/ipc_messages.py` (modify)

- Replace `_without_approval_id` (lines 228-233) with:

  ```python
  def _without_host_keys(arguments: Any) -> Any:
      """Model tool arguments minus every host-only card key (Ruling 21, P1-D6)."""
      if isinstance(arguments, dict) and not HOST_CARD_KEYS.isdisjoint(arguments):
          return {k: v for k, v in arguments.items() if k not in HOST_CARD_KEYS}
      return arguments
  ```

  Import `HOST_CARD_KEYS` from `agent_host.contracts.types.approval`. Use it in
  `ToolCallNotification.create` (line 259) and `ResultMessage.create` (line 343). Keep the old name
  as an alias (`_without_approval_id = _without_host_keys`) so existing imports in tests keep
  working.
- `ToolCallNotification.approval_request` is unchanged in code. Its docstring now says the fields
  carry `approval_id`, `expires_at_ms` and `timeout_ms`, all host-built.
- `ResultMessage.create` gains a keyword-only `usage`:

  ```python
  @classmethod
  def create(cls, request_id: str, content: str,
             tool_calls: Optional[list[dict[str, Any]]] = None, *,
             usage: Optional[Mapping[str, Any]] = None) -> "ResultMessage":
      ...
      if usage is not None:
          result_data["usage"] = dict(usage)
  ```

#### `agent_host/contracts/types/usage.py` (new)

```python
"""Token usage per prompt (D-16). Stdlib only.

The model client reports one ``ModelCallUsage`` per successful generation through
``report_model_usage``. Whoever owns the running prompt (the orchestrator, P1) or task (P2)
binds a ``UsageSink`` in the current context; with no sink bound, reports are dropped.
Counts only: no prompt, response or model text ever enters these types.
"""

from __future__ import annotations

import contextvars
import logging
from dataclasses import dataclass
from typing import Final, Literal, Protocol

UsageMode = Literal["direct", "plan", "teacher"]
MAX_MODELS: Final = 8
MAX_MODEL_ID_CHARS: Final = 120
logger = logging.getLogger(__name__)


def _count(value: object) -> int | None:
    """A token counter as the SDK may report it: a non-negative int, else unknown."""
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


@dataclass(frozen=True)
class ModelCallUsage:
    model: str                        # the model id the host called (never model output)
    prompt_tokens: int | None = None      # usage_metadata.prompt_token_count
    candidates_tokens: int | None = None  # usage_metadata.candidates_token_count
    thoughts_tokens: int | None = None    # usage_metadata.thoughts_token_count

    def __post_init__(self) -> None:
        if not isinstance(self.model, str) or not self.model.strip():
            raise ValueError("model id required")
        if len(self.model) > MAX_MODEL_ID_CHARS:
            raise ValueError("model id too long")
        for name in ("prompt_tokens", "candidates_tokens", "thoughts_tokens"):
            value = getattr(self, name)
            if value is not None and _count(value) is None:
                raise ValueError(f"{name} must be an int >= 0 or None")

    @classmethod
    def from_counters(cls, model: str, prompt: object, candidates: object,
                      thoughts: object) -> "ModelCallUsage":
        """Coerces whatever the SDK returned: anything not a non-negative int is unknown."""
        return cls(model=model.strip()[:MAX_MODEL_ID_CHARS], prompt_tokens=_count(prompt),
                   candidates_tokens=_count(candidates), thoughts_tokens=_count(thoughts))

    @property
    def reported(self) -> bool:
        return any(v is not None for v in
                   (self.prompt_tokens, self.candidates_tokens, self.thoughts_tokens))


@dataclass(frozen=True)
class Usage:
    """Summed usage for one prompt (P1) or task (P2). Wire: ``to_wire``."""

    model_calls: int
    calls_reported: int
    models: tuple[str, ...]           # distinct, first-use order, at most MAX_MODELS
    tokens_in: int | None             # Σ prompt_tokens over calls that reported it
    tokens_out: int | None            # Σ candidates_tokens
    tokens_thinking: int | None       # Σ thoughts_tokens
    duration_ms: int
    mode: UsageMode
    deep_think: bool
    steps_run: int | None = None      # P5 (D-13); absent until then
    steps_total: int | None = None    # P5, Plan Mode only

    def __post_init__(self) -> None:
        if self.calls_reported > self.model_calls or self.model_calls < 0:
            raise ValueError("calls_reported must be <= model_calls")
        if (self.model_calls == 0) != (len(self.models) == 0):
            raise ValueError("models is empty iff no model call was made")
        if len(self.models) > MAX_MODELS:
            raise ValueError("too many models")
        if self.mode not in ("direct", "plan", "teacher"):
            raise ValueError("unknown mode")

    def to_wire(self) -> dict[str, object]:
        wire: dict[str, object] = {
            "model_calls": self.model_calls,
            "calls_reported": self.calls_reported,
            "duration_ms": self.duration_ms,
            "mode": self.mode,
            "deep_think": self.deep_think,
        }
        if self.models:
            wire["model"] = self.models[0]
            wire["models"] = list(self.models)
        for key, value in (("tokens_in", self.tokens_in), ("tokens_out", self.tokens_out),
                           ("tokens_thinking", self.tokens_thinking),
                           ("steps_run", self.steps_run), ("steps_total", self.steps_total)):
            if value is not None:
                wire[key] = value
        return wire


class UsageSink(Protocol):
    def record(self, call: ModelCallUsage) -> None:
        """Called from any thread. Must not block or raise."""
        ...


_USAGE_SINK: contextvars.ContextVar[UsageSink | None] = contextvars.ContextVar(
    "usage_sink", default=None
)


def bind_usage_sink(sink: UsageSink) -> contextvars.Token[UsageSink | None]:
    return _USAGE_SINK.set(sink)


def reset_usage_sink(token: contextvars.Token[UsageSink | None]) -> None:
    _USAGE_SINK.reset(token)


def report_model_usage(call: ModelCallUsage) -> None:
    """Never raises: usage accounting must not break a model call."""
    sink = _USAGE_SINK.get()
    if sink is None:
        return
    try:
        sink.record(call)
    except Exception as exc:  # a broken sink loses usage, never an answer
        logger.warning("usage sink failed: %s", type(exc).__name__)
```

Leave `agent_host/contracts/types/__init__.py` unchanged. It re-exports only `result` and `errors`,
not `approval` or the other siblings. Callers import from `agent_host.contracts.types.usage`.

### 6.2 Core (Ring 1)

#### `agent_host/core/reliability.py` (extend)

```python
def resolve_approval_timeout_s(raw: str | None, *, warn: Callable[[str], None]) -> float:
    """D-02: the owner-approval window in seconds.

    1. ``raw`` None or blank → APPROVAL_TIMEOUT_DEFAULT_S, no warning.
    2. ``float(raw.strip())`` fails, or the value is NaN/±inf → default, warning.
    3. value < APPROVAL_TIMEOUT_MIN_S → MIN, warning; value > APPROVAL_TIMEOUT_MAX_S → MAX, warning.
    4. otherwise the value.
    Warnings name the env var and the value used, and quote at most 32 characters of ``raw``.
    """
```

#### `agent_host/core/services/ipc_bridge.py` (no change)

`IPCBridge.is_request_cancelled(request_id) -> bool` is P0's (X-2, WP0.4, added at P1's request):
True when the request's owner (or its disconnect) cancelled it (``_mark_cancelled``).

#### `agent_host/core/services/usage_meter.py` (new)

```python
class UsageMeter:
    """Sums ModelCallUsage for one prompt (keyed by request id in P1, task id from P2).

    Thread-safe: GeminiClient reports from asyncio.to_thread workers. After ``freeze`` every
    later report is ignored (a model call that timed out and finished late never changes a
    sent or stored total).
    """

    def __init__(self, *, key: str, mode: UsageMode, deep_think: bool,
                 monotonic_ms: Callable[[], int] = lambda: time.monotonic_ns() // 1_000_000
                 ) -> None: ...   # integer ms, like Clock.monotonic_ms (A-13)

    @property
    def key(self) -> str: ...

    def record(self, call: ModelCallUsage) -> None: ...   # UsageSink

    def snapshot(self) -> Usage: ...                      # cumulative, at call time

    def freeze(self) -> Usage: ...                        # final snapshot; later records dropped
```

The algorithm for `record`, under a `threading.Lock`:

1. If frozen, return.
2. `model_calls += 1`.
3. If `call.model` isn't in `models` and `len(models) < MAX_MODELS`, append it.
4. If `call.reported`, increment `calls_reported`.
5. For each of `prompt_tokens`, `candidates_tokens`, `thoughts_tokens` that isn't None, add it to
   `tokens_in`, `tokens_out` or `tokens_thinking` respectively. An accumulator starts as None and
   becomes an int on its first add.

`snapshot` builds a `Usage` with
`duration_ms = monotonic_ms() - started_ms` and `steps_run = steps_total = None`.
P5 adds a setter.

`freeze` sets the flag, then returns `snapshot()` taken at that moment.

#### `agent_host/core/orchestrator.py` (modify `process_prompt`)

1. Right after `context_tokens = set_request_context(...)` (line 544), add:

   ```python
   usage_meter = UsageMeter(key=request_id, mode=execution_mode.value, deep_think=deep_think)
   usage_token = bind_usage_sink(usage_meter)
   ```

2. Inside the `try:` (line 551), define one helper next to `_send_mode_status`:

   ```python
   def _final_result(content: str,
                     tool_calls: list[dict[str, Any]] | None = None) -> bytes:
       """A final ``result`` for this prompt; every one carries usage (D-16, P1-D10)."""
       return ResultMessage.create(request_id, content, tool_calls,
                                   usage=usage_meter.snapshot().to_wire()).to_bytes()
   ```

3. Replace the eight `payload=ResultMessage.create(request_id, …).to_bytes()` sends (lines 748,
   845, 1294, 1397, 2487, 2502, 2555, 2572) with `payload=_final_result(…)`, keeping the same
   content and tool-call arguments. No other `ResultMessage.create` call in the orchestrator
   changes. (There are none: `grep -n "ResultMessage.create" agent_host/core/orchestrator.py` must
   list only these eight before the change.)
4. In the outer `finally:` (line 2671), add `reset_usage_sink(usage_token)` before
   `reset_request_context(context_tokens)`.
5. The computer-use session (`await self._computer_use_launcher(...)`, line 2080) runs inside this
   context, so its `agent_step_generate` calls report into the same meter. Nothing else changes in
   the orchestrator or in `computer_use/`.

The only new imports are core → core (`UsageMeter`) and core → contracts (`bind_usage_sink`,
`reset_usage_sink`).

### 6.3 Adapters (Ring 2) and infrastructure

#### `agent_host/adapters/ipc_approval.py` (rewrite `IPCApprovalPort`)

```python
class IPCApprovalPort:
    def __init__(
        self,
        ipc_bridge: Any,
        pending_tool_confirmations: dict[str, tuple[str, asyncio.Future[bool]]],
        approval_responses: dict[str, tuple[str, bool]],
        *,
        timeout_s: float = APPROVAL_TIMEOUT_DEFAULT_S,
        clock: Clock | None = None,
        timeout_exempt: Callable[[], AbstractContextManager[object]] = contextlib.nullcontext,
        audit: AuditPort | None = None,
        outcome_sink: ApprovalOutcomeSink | None = None,
    ) -> None:
        """``timeout_s`` must be finite and > 0 (the 30–600 s clamp is applied by
        ``resolve_approval_timeout_s`` at composition, P1-D7). ``clock`` None uses
        ``time.time``/``time.monotonic``. ``timeout_exempt`` is the prompt-timeout exemption
        (``core.reliability.exempt_from_prompt_timeout``), injected so this adapter never
        imports core. ``outcome_sink`` is P2's receipt hook (§6.6)."""
```

Raise `ValueError` for a non-finite or non-positive `timeout_s`. The private fallback clock is a
two-method class in this file (`wall_ms = time.time_ns() // 1_000_000`,
`monotonic_ms = time.monotonic_ns() // 1_000_000`). Composition always injects P0's clock.

`requester()` is unchanged. Here is the `_ask(client, request_id, approval)` algorithm. The numbers
are normative:

1. `approval_id = f"approval-{uuid.uuid4()}"`. `timeout_ms = int(round(self._timeout_s * 1000))`.
2. `started_ms = clock.monotonic_ms()`. `expires_at_ms = clock.wall_ms() + timeout_ms`. Both are
   taken **before** anything is registered or sent. (P5 inserts its pre-approval branch before
   this step, §6.3.7 of `06-…`; it reuses steps 7–11.)
3. Register `self._pending[approval_id] = (str(client.address), future)`.
4. Inside `try:`
   1. Send the card with `send_request_message(..., require_in_flight=True)`. The arguments are
      today's seven fields plus `"expires_at_ms": expires_at_ms` and `"timeout_ms": timeout_ms`.
   2. If it was not delivered, the resolution is `("undelivered", "host")`. Skip the wait.
   3. Otherwise, `with self._timeout_exempt():` compute
      `remaining = max(0.0, (started_ms + timeout_ms - clock.monotonic_ms()) / 1000)` and
      `approved = await asyncio.wait_for(future, timeout=remaining)`. The resolution is decided in
      step 6.
5. Exceptions:
   - `asyncio.TimeoutError` → `("timedOut", "host")`.
   - `ConnectionError` → `("disconnected", "host")`.
   - `asyncio.CancelledError as exc` → keep `exc` and classify with P1-D4:
     `not bridge.client_is_connected(client)` → `("disconnected", "host")`; else
     `bridge.is_request_cancelled(request_id)` → `("deny", "stop")`; else `("deny", "host")`.
   - `finally:` pop `self._pending[approval_id]` and `answer = self._responses.pop(approval_id, None)`.
     There is no `await` between the wait ending and these pops, so a late `tool.confirm` finds no
     entry and gets "No pending confirmation" (`infrastructure.py:697-705`).
6. If no resolution was set in steps 4-5, `decision = _decide(approval, approved, answer)` (it is
   unchanged), and the resolution is `(decision, "card")`. `owner_authenticated` is the answer's flag
   only when `decision` is `once` or `always`; otherwise it is False.
7. Build `ApprovalOutcome(approval_id, request_id, approval.tool, decision, via,
   owner_authenticated, at_ms=clock.wall_ms(), waited_ms=clock.monotonic_ms() - started_ms,
   timeout_ms)`.
8. **Audit (P1-D5):** if `self._audit` is set, call
   `self._audit.log_event("approval_resolved", outcome.to_audit(risk=approval.risk))`. If it raises,
   log the error with the type name only. If `outcome.decision` was `once` or `always`, rebuild the
   outcome as `deny`/`host` with `owner_authenticated=False`. Don't audit a second time.
   **P4 hook (8a):** P4 inserts its "always" rule recording here, after the audit and only when
   the decision is still `always`, and sets `outcome = replace(outcome, rule_id=…)`
   (`05-…` §6.3.4). A failed audit therefore never leaves a rule behind.
9. **Sink:** if `self._outcome_sink` is set, call `self._outcome_sink(outcome, approval)` in
   `try/except Exception`. A failure is logged and ignored.
10. **Emit:** `self._bridge.send_task_event(client=client, request_id=request_id,
    domain="approval", action="resolved", payload=outcome.to_wire(), require_in_flight=False)`
    inside `try/except Exception`, where a failure is logged. P2 WP2.1 adds the task branch in
    front of it (P2-D13): when `(ctx := current_task()) is not None and ctx.events is not None`,
    `await ctx.events.emit(ctx.task_id, "approval", "resolved", outcome.to_wire(),
    require_in_flight=False)` instead (it adds `task_id` and allocates `task_seq` per task); the
    bridge call stays for requests without a task (tests, iOS proxy paths). On the cancelled path (5), wrap it as
    `await asyncio.shield(asyncio.ensure_future(...))` inside `try/except asyncio.CancelledError: pass`,
    then `raise exc`.
11. Return `outcome.effective`.

Invariants (each has a test in WP 1.2):
- Exactly one `approval.resolved` per `approval_id`, sent after the card.
- No path returns `once` or `always` unless `_decide` returned it for an owner answer and the audit
  record was written.
- The card and the event never contain `detail`-derived text other than the card's own
  `title`/`detail`/`reasons` fields (unchanged), and the event and audit contain none.

#### `agent_host/gemini_client.py` (modify)

Add one private helper and call it at the two success points:

```python
from agent_host.contracts.types.usage import ModelCallUsage, report_model_usage

def _report_usage(self, model_name: str, response: Any) -> None:
    """D-16: one report per successful generation; counters the SDK left out stay unknown."""
    metadata = getattr(response, "usage_metadata", None)
    try:
        call = ModelCallUsage.from_counters(
            model_name,
            getattr(metadata, "prompt_token_count", None),
            getattr(metadata, "candidates_token_count", None),
            getattr(metadata, "thoughts_token_count", None),
        )
    except ValueError:
        return  # empty/oversized model id: nothing honest to report
    report_model_usage(call)
```

- `_execute_with_retry`: immediately after `response = self._client.models.generate_content(...)`
  (lines 897-901) and before `return self._parse_response(response)`, call
  `self._report_usage(model_name, response)`.
- `_aio_generate_with_retry`: replace `return await self._client.aio.models.generate_content(...)`
  (lines 638-640) with `response = await …` then `self._report_usage(model_name, response)` and
  `return response`.
- Failed attempts (`APIError`, the retry loop) report nothing.
- `_parse_response`, `send_prompt_with_tools`, `send_continuation`, `agent_step_generate` and the
  `GeminiAdapter` don't change.

`gemini_client.py` sits outside the rings and already imports from `agent_host.contracts.types.errors`.
The new import keeps that pattern.

#### `agent_host/ipc/server.py` (modify `_auth_feature_list`, lines 290-297)

No edit to `_auth_feature_list` itself: `main.py` calls P0's
`server.advertise_feature("system.approval_events")` in WP 1.3 and
`server.advertise_feature("result.usage")` in WP 1.5 (P0-D18). Add the same strings to the
`handle_version` feature list in `main.py:730-764`, in the same WPs.

### 6.4 Composition

**`agent_host/main.py`**
- Line 438: replace with

  ```python
  confirmation_timeout_seconds = resolve_approval_timeout_s(
      os.environ.get(APPROVAL_TIMEOUT_ENV), warn=logger.warning
  )
  ```

  Import `resolve_approval_timeout_s` and `exempt_from_prompt_timeout` from
  `agent_host.core.reliability`, and `APPROVAL_TIMEOUT_ENV` from `agent_host.contracts.types.approval`.
  The variable keeps its name because it already flows to the orchestrator (547) and the handlers
  (608), and that is how `request_permission` and the computer-use task approval share the window
  (P1-D1).
- Lines 516-518 become:

  ```python
  approval_port, approval_responses, permission_classifier = build_approval_wiring(
      ipc_bridge, pending_tool_confirmations, timeout_s=confirmation_timeout_seconds,
      clock=clock, audit=audit_logger, timeout_exempt=exempt_from_prompt_timeout,
  )
  ```

  `clock` is the P0 clock instance built at composition (X-5).

**`agent_host/composition.py:109-123`**

```python
def build_approval_wiring(
    ipc_bridge: Any, pending_tool_confirmations: dict, *, timeout_s: float,
    clock: Clock, audit: AuditPort,
    timeout_exempt: Callable[[], AbstractContextManager[object]],
) -> tuple[Any, dict[str, tuple[str, bool]], Any]:
    ...
    port = IPCApprovalPort(ipc_bridge, pending_tool_confirmations, approval_responses,
                           timeout_s=timeout_s, clock=clock, audit=audit,
                           timeout_exempt=timeout_exempt)
```

**`.env.example`**: add a commented line `# AI_AGENT_APPROVAL_TIMEOUT_S=120` with the comment
"Owner-approval window in seconds (30–600; values outside clamp)".

No new IPC handler is registered.

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| Owner answers Allow Once on the card | `once`/`card`; audit, then event, then the tool runs | `test_approval_deadline.py::test_one_resolved_event_per_card[once]` |
| Owner answers Always where it isn't offered | `deny`/`card` (`_decide`) | `…::test_always_not_offered_resolves_deny` |
| Card needs owner auth, answer lacks it | `deny`/`card`, `owner_authenticated` false | `…::test_owner_auth_missing_resolves_deny_via_card` |
| No answer by the deadline | `timedOut`/`host`; the tool gets `deny`; the event arrives at the app | `…::test_timeout_denies_and_emits_timed_out` |
| `tool.confirm` after the deadline | "No pending confirmation"; nothing changes; no second event | `…::test_tool_confirm_after_expiry_is_refused` |
| `tool.confirm` and the timeout on the same loop tick | First wins (one loop thread). Either the future already holds the answer when `wait_for` returns, or the entry is gone | `…::test_late_answer_never_flips_a_timeout` |
| The prompt timeout is shorter than the card window | The wait is exempt: the card denies at its own deadline and the prompt carries on | `…::test_wait_is_exempt_from_prompt_timeout` |
| Card can't be delivered (request not in flight, socket gone) | `undelivered`/`host`; no wait; the event is attempted | `…::test_one_resolved_event_per_card[undelivered]` |
| Owner presses Stop while the card is open | Task cancelled → `deny`/`stop`; the event is delivered (`require_in_flight=False`); `CancelledError` propagates | `…::test_stop_resolves_deny_via_stop_and_still_delivers` |
| Client disconnects | `disconnected`/`host`; the event can't be delivered; audited | `…::test_disconnect_resolves_disconnected` |
| Backend shutdown cancels the prompt | `deny`/`host`; audited; the event is best effort | `…::test_other_cancellation_resolves_deny_via_host` |
| A second cancel arrives while the event is being sent | The shielded send completes; the original cancellation is re-raised | `…::test_resolution_survives_a_second_cancel` |
| Audit write fails on an approval | `deny`/`host`; the tool gets `deny` | `…::test_audit_failure_turns_approval_into_deny` |
| Event send raises | Logged; the decision stands | `…::test_event_send_failure_keeps_decision` |
| Answer from another window/client | Refused by the existing same-client check | existing `test_files_approval_ipc.py` (unchanged) |
| `AI_AGENT_APPROVAL_TIMEOUT_S` missing, bad, out of range | 120 s, or clamped, with a warning | `test_approval_timeout_config.py::*` |
| Crash while a card waits | Nothing is persisted; the app sees the connection drop and the card leaves (existing) | n/a (no state) |
| Two prompts' model calls at once | Each prompt task has its own context; worker threads copy it; meters never mix | `test_orchestrator_result_usage.py::test_concurrent_prompts_do_not_share_usage` |
| A model call times out and finishes later | It reports into the meter after the result was sent. P1 never re-reads it; P2 freezes first | `test_usage_meter.py::test_freeze_ignores_late_reports` |
| SDK omits `usage_metadata` or a counter | The call counts; the counter stays absent; `calls_reported` shows coverage | `test_gemini_usage_reporting.py::test_missing_usage_metadata_reports_call_without_counts` |
| SDK returns a bool, negative or str counter | Treated as unknown | `test_usage_contract.py::test_from_counters_coerces_bad_values_to_unknown` |
| Usage sink raises | Swallowed; the model call returns normally | `test_usage_contract.py::test_report_never_raises_when_sink_fails` |
| Prompt errors or is cancelled | No `result`, so no usage (P2's `task.finished` carries it) | `test_orchestrator_result_usage.py::test_error_path_sends_no_usage` |
| Old app, new backend | The extra card keys are read by name (old apps ignore them); the `approval` domain hits `default: break`; `result.usage` is an unknown key that `Decodable` ignores | `MessageProtocolTests.resultWithoutUsageDecodes` plus the inverse in WP 1.5 |
| New app, old backend | No `expires_at_ms` → the stand-in line; no event → cards close only on the owner's answer (as today); no `usage` → no usage line | Swift tests in WP 1.3/1.5 |

### 6.6 Hand-off to P2 (explicit dependency)

P2 (`03-phase2-tasks-receipts-undo.md`, D-03/D-04, X-6) completes task-level usage and approval
records. P1 gives it these seams, and P2 must use them rather than add parallel ones:

| Seam (P1) | What P2 does with it |
|---|---|
| `UsageMeter(key=…)` created in `process_prompt` | P2 (WP2.1, §6.2.4 item 14 of `03-…`) creates it with `key=ctx.task_id` and, in `process_prompt`'s outer `finally`, calls `TaskJournal.attach_usage(task_id, usage_meter.freeze().to_wire())` before the task finishes; `finish()` puts it on `task.finished` and in the sealed receipt. P6's `shell.rerun` tasks (D-14) create a meter too and attach it with `model_calls: 0`. |
| `bind_usage_sink` / `report_model_usage` | Unchanged. The binding moves with the meter. |
| `Usage` (contracts) | Reused unchanged as the receipt's and `task.finished`'s `usage`. P5 fills `steps_run`/`steps_total`. |
| `ApprovalOutcome` and `outcome_sink(outcome, request)` on `IPCApprovalPort` | `build_approval_wiring(..., outcome_sink=…)` gets P2's `record_approval_outcome`, which records one `ApprovalEntry` per card into `current_task().recorder` (P2 §6.3.3). `task_id` is not part of `to_wire()`: P2's `TaskJournal.emit` adds it to every request-scoped payload. `task_id` stays reserved in `HOST_CARD_KEYS`; no card carries it in v1. |
| Step 10 emitter | From P2 on, step 10 emits through `current_task().events` (P2's `TaskJournal.emit`, P2-D13), so `approval.resolved` shares the task's `task_seq` with `task.*` and `step.*`. |
| Swift `UsagePayload` → `Usage` | P2's `task.receipt` / `task.finished` decoders use `Usage(payload:)` for the receipt's `usage`. |

Until P2 merges, usage exists only on the prompt's final `result`, and approvals exist only as the
event plus the audit record. P2 must not change the field names in §7.

---

## 7. Wire contract

All three sections go into `docs/redesign-protocol.md` as "§ Approval deadline", "§ approval.resolved"
and "§ Result usage", with the `<!-- example: … -->` blocks below.

### 7.1 T0 approval card: deadline fields

The existing PENDING `tool_call` that `ToolCallNotification.approval_request` builds gains two
host-only argument keys:

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `expires_at_ms` | int | unix epoch ms; equals `wall_ms` at computation + `timeout_ms` | When the host denies by itself. Computed before the card is sent. |
| `timeout_ms` | int | 30 000–600 000 in production; equals the configured window × 1000 | The full window. |

Existing fields (`approval_id`, `title`, `detail`, `reasons`, `risk`, `offers_always`,
`requires_owner_auth`) are unchanged. A model-authored `expires_at_ms`, `timeout_ms`, `approval_id`,
`task_id` or `action_id` never reaches the app on any `tool_call` or `result.tool_calls` (P1-D6).

<!-- example: approval.card -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-7f3a2c",
  "type": "tool_call",
  "tool": {
    "name": "shell",
    "arguments": {
      "approval_id": "approval-2b9f0c1e-8d3a-4f7e-9a61-5c0d4e2f7b13",
      "title": "Run command",
      "detail": "git push origin main",
      "reasons": ["network"],
      "risk": "medium",
      "offers_always": true,
      "requires_owner_auth": false,
      "expires_at_ms": 1761223445000,
      "timeout_ms": 120000
    },
    "status": "pending",
    "result": "Run command"
  }
}
```

The answer is unchanged: `tool.confirm {request_id: approval_id, approved, decision,
owner_authenticated}`. An answer after `expires_at_ms` gets the existing error
`{"code": -32600, "message": "No pending confirmation for request: approval-…"}`.

### 7.2 Event `approval.resolved`

- Domain/action: `approval` / `resolved`. **Request-scoped** (D-10): the envelope `id` is the
  prompt's request id; the payload has `task_seq` and there is no global `seq`.
- Sent with `require_in_flight=False`: it arrives after Stop too.
- Exactly one per T0 `approval_id`, always after that card's `tool_call`.
- Never sent for guard cards, the computer-use task approval or `request_permission` (P1-D1).

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `approval_id` | string | `approval-<uuid4>` | The card. |
| `decision` | string | `once` \| `always` \| `deny` \| `timedOut` \| `disconnected` \| `undelivered` | The effective resolution (after host checks), not what the app asked. |
| `via` | string | `card` \| `stop` \| `host` \| `plan_review` | `card`: the owner's `tool.confirm`. `stop`: the owner's Stop. `host`: the host ended it (timeout, disconnect, delivery, shutdown, audit failure). `plan_review`: reserved for P5 (D-12). |
| `at_ms` | int | unix epoch ms | When the host resolved it. |
| `task_seq` | int | ≥ 1, strictly increasing within the request (within the task from P2) | Added by `send_task_event` (X-2) in P1, by `TaskJournal.emit` from P2. |
| `task_id` | string | – | Added by P2's `TaskJournal.emit`; absent in P1. |
| `rule_id` | string | `rule-<uuid4>` | **P4**: present only when `decision` is `always` and a rule was saved or already existed. |

These combinations are valid; any other is a host bug, and `ApprovalOutcome.__post_init__` rejects it:

| `decision` | allowed `via` |
|---|---|
| `once`, `always` | `card`, `plan_review` |
| `deny` | `card`, `stop`, `host` |
| `timedOut`, `disconnected`, `undelivered` | `host` |

<!-- example: event.approval.resolved -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-7f3a2c",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "approval",
    "action": "resolved",
    "payload": {
      "approval_id": "approval-2b9f0c1e-8d3a-4f7e-9a61-5c0d4e2f7b13",
      "decision": "timedOut",
      "via": "host",
      "at_ms": 1761223445004,
      "task_seq": 3
    }
  }
}
```

<!-- example: event.approval.resolved.stop -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-7f3a2c",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "approval",
    "action": "resolved",
    "payload": {
      "approval_id": "approval-2b9f0c1e-8d3a-4f7e-9a61-5c0d4e2f7b13",
      "decision": "deny",
      "via": "stop",
      "at_ms": 1761223371250,
      "task_seq": 3
    }
  }
}
```

Ordering: within the request, `tool_call` (the card) precedes `approval.resolved`. Across the
request, the event precedes the tool's own `executing`/`success`/`failed` for that action, because
the port emits before it returns. The app must not rely on the order relative to `stream` chunks.

### 7.3 `result.usage`

Every final `result` of a `prompt` request carries `result.usage` (a JSON object; the content
stays a string). It is not sent on `error`, cancellation or `prompt_timeout`.

| Field | Type | Presence | Meaning |
|---|---|---|---|
| `model_calls` | int ≥ 0 | always | Successful generation calls in this prompt (computer-use steps included). |
| `calls_reported` | int, 0…`model_calls` | always | Calls whose response reported at least one counter. Fewer than `model_calls` means the token sums are lower bounds. |
| `model` | string | iff `model_calls` ≥ 1 | The first model id called (host-resolved, e.g. `gemini-2.5-pro`). |
| `models` | string[] (1–8) | iff `model_calls` ≥ 1 | Distinct model ids in first-use order. |
| `tokens_in` | int ≥ 0 | iff a call reported `prompt_token_count` | Σ `prompt_token_count`. |
| `tokens_out` | int ≥ 0 | iff a call reported `candidates_token_count` | Σ `candidates_token_count`. |
| `tokens_thinking` | int ≥ 0 | iff a call reported `thoughts_token_count` | Σ `thoughts_token_count` (Deep Think and dynamic thinking). |
| `duration_ms` | int ≥ 0 | always | From prompt start to this result (monotonic). |
| `mode` | `direct` \| `plan` \| `teacher` | always | The execution mode. |
| `deep_think` | bool | always | The Deep Think toggle for this prompt. |
| `steps_run`, `steps_total` | int | **P5**; absent in P1 | Reserved (D-13). |

Total tokens, for display = `tokens_in + tokens_out + tokens_thinking` over the fields present.

<!-- example: result.usage -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-7f3a2c",
  "type": "result",
  "result": {
    "content": "Moved 14 files into Downloads/Archive.",
    "usage": {
      "model_calls": 7,
      "calls_reported": 7,
      "model": "gemini-2.5-pro",
      "models": ["gemini-2.5-pro"],
      "tokens_in": 18342,
      "tokens_out": 1270,
      "tokens_thinking": 3100,
      "duration_ms": 41200,
      "mode": "direct",
      "deep_think": false
    }
  }
}
```

<!-- example: result.usage.unreported -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-81c0d4",
  "type": "result",
  "result": {
    "content": "Here is the plan.",
    "usage": {
      "model_calls": 2,
      "calls_reported": 0,
      "model": "gemini-2.5-flash",
      "models": ["gemini-2.5-flash"],
      "duration_ms": 5300,
      "mode": "plan",
      "deep_think": true
    }
  }
}
```

<!-- example: result.usage.no_model_call -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-0a9e11",
  "type": "result",
  "result": {
    "content": "Which folder should I tidy?",
    "usage": {
      "model_calls": 0,
      "calls_reported": 0,
      "duration_ms": 120,
      "mode": "plan",
      "deep_think": false
    }
  }
}
```

### 7.4 Errors, idempotency, compatibility

- No new method, so there are no new error reasons. The `tool.confirm` errors are unchanged.
- Idempotency: the event is emitted once per card, by construction (§6.3, step 10).
  `ResultMessage` is unchanged in count.
- Backward compatibility:
  - Old apps read card arguments by key name and ignore unknown keys.
  - Their `handleSystemEvent` ignores the unknown `approval` domain (`AppState.swift:3150-3192`,
    `default: break`).
  - Their synthesized `Decodable` `ResultData` ignores `usage`.
- Forward compatibility: new apps ignore unknown `decision`, `via` and `action` values and any
  unknown usage keys.
- `features`: `system.approval_events` (WP 1.3) and `result.usage` (WP 1.5).

---

## 8. Security analysis

| Threat | Mitigation | Test (file::name) |
|---|---|---|
| The model forges a deadline, or an approval card, by putting host keys in its tool arguments | `_without_host_keys` on every `ToolCallNotification.create` and `ResultMessage.tool_calls` | `tests/unit/test_tool_call_approval_id.py::test_model_cannot_forge_deadline_fields`, `::test_result_message_tool_calls_drop_host_keys` |
| Stripping hides a real argument | No schema declares a host key | `tests/unit/test_tool_call_approval_id.py::test_no_schema_declares_a_host_card_key` |
| A timeout, disconnect, Stop or delivery failure becomes an approval | Every non-card path resolves to a deny-family value; `effective` maps them all to `deny`; `ApprovalOutcome` refuses `once`/`always` without `card`/`plan_review` | `tests/regression/test_approval_default_deny.py::test_no_host_resolution_approves`, `tests/unit/test_approval_contract.py::test_outcome_rejects_host_approval` |
| An answer after expiry approves | Pending entry popped with no await after the wait ends; `tool.confirm` → "No pending confirmation" | `tests/unit/test_approval_deadline.py::test_tool_confirm_after_expiry_is_refused`, `::test_late_answer_never_flips_a_timeout` |
| The deadline on the wire lies: the prompt timeout ends the card earlier | The wait is exempt from the prompt timeout (P1-D2) | `tests/unit/test_approval_deadline.py::test_wait_is_exempt_from_prompt_timeout` |
| Misconfiguration makes the window 0 or unbounded | Clamp 30–600 s, NaN/inf → 120 s | `tests/unit/test_approval_timeout_config.py::test_below_range_clamps_to_30_and_warns`, `::test_above_range_clamps_to_600_and_warns`, `::test_non_numeric_nan_inf_fall_back_to_default_and_warn` |
| The event or audit leaks command or detail text | `to_wire`/`to_audit` are fixed key sets of ids, enums and ints | `tests/unit/test_approval_deadline.py::test_resolved_payload_has_only_ids_and_enums`, `::test_audit_record_written_before_event_and_without_text` |
| An approval runs without an audit record | Audit before return; failure → deny (P1-D5) | `tests/unit/test_approval_deadline.py::test_audit_failure_turns_approval_into_deny` |
| Something other than the host emits `approval.resolved` (the model has no way to emit system events; a future code path might) | Single emitter | `tests/regression/test_approval_default_deny.py::test_approval_events_are_emitted_only_by_the_port` (AST scan: the `"approval"` domain, as `domain=` or an `.emit(` argument, appears only in `adapters/ipc_approval.py`) |
| The UI times a card out itself or sends Allow at 0:00 | Swift has no timer path to a decision; only `hostResolved` closes a card | `ui/Tests/AIAgentUITests/Redesign/T05/ApprovalCardTests.swift::onlyTheHostTimesACardOut` (existing), `::atZeroTheCardStaysPendingUntilTheHostSaysTimedOut` (new) |
| A forged or malformed event closes the wrong card or shows a false approval | Event comes only over the authenticated socket. Swift requires `approval-` ids and known decisions and ignores the rest. A card the owner answered ignores later host events. | `RunEventStreamTests::malformedApprovalEventIsIgnored`, `::unknownDecisionIsIgnored`, `ApprovalWiringTests::hostEventNeverOverridesTheOwnersAnswer` |
| Usage contains model or prompt text | `ModelCallUsage` takes counters and the host-resolved model id only; the wire is ints, enums and ids | `tests/unit/test_orchestrator_result_usage.py::test_usage_contains_no_text` |
| One prompt's usage bleeds into another's | ContextVar per prompt task; `to_thread` copies it | `tests/unit/test_orchestrator_result_usage.py::test_concurrent_prompts_do_not_share_usage` |
| Usage accounting breaks or slows a model call | `report_model_usage` never raises; the meter is O(1) per call under a lock | `tests/unit/test_usage_contract.py::test_report_never_raises_when_sink_fails` |
| A malformed `usage` breaks the app's result handling | Tolerant decode; `content` decodes regardless | `MessageProtocolTests::resultWithMalformedUsageKeepsContent` |
| Ring break: `computer_use` imports out, or core imports adapters | No change to `computer_use/`; reporting lives in `gemini_client.py` | `tests/unit/test_architecture_rules.py::test_computer_use_imports_nothing_outward`, `::test_no_imports_from_outer_rings`, `::test_no_external_framework_imports`, `::test_core_no_infrastructure_imports` (existing, must stay green) |

**What the UI must NOT do**
- Never deny, allow or close a card because the countdown reached 0:00. At 0:00 the card stays
  pending until `approval.resolved` (C3/C16).
- Never send `tool.confirm` with `timedOut`, `disconnected` or `undelivered` (they aren't valid
  answers, and `ApprovalDecision.wireDecision` is nil for `.timedOut`).
- Never extend or recompute a deadline from `timeout_ms`, and never show a countdown without
  `expires_at_ms`.
- Never let a host event replace the owner's answer already shown on a card.
- Never show token numbers that weren't sent. An absent field reads "Not reported", never "0".

**What the model can and cannot reach**
- It can't set, read or extend the approval window, the deadline, the `via`, or an
  `approval.resolved` event. All of these are host-built and outside every schema.
- It can't influence usage values. The counters come from the SDK response metadata and the model
  id from host resolution.
- It gains no tool, schema entry, routing entry or IPC method in this phase. X-9
  (`test_ui_only_methods_unreachable.py`) is unchanged because P1 adds no UI-only method.

---

## 9. Work packages

### WP 1.1 · One approval window, 120 s default (S; depends on P0)

**Files**
- Modify `agent_host/contracts/types/approval.py`: add the `APPROVAL_TIMEOUT_*` constants.
- Modify `agent_host/core/reliability.py`: add `resolve_approval_timeout_s`.
- Modify `agent_host/main.py:438`: resolve from env (§6.4).
- Modify `agent_host/adapters/ipc_approval.py:35`: default `timeout_s=APPROVAL_TIMEOUT_DEFAULT_S`;
  validate finite > 0.
- Modify `.env.example`: the commented entry.
- Create `tests/unit/test_approval_timeout_config.py`.

**Steps**
1. Write the tests below and watch them fail.
2. Add the constants and the resolver.
3. Wire `main.py` and change the port default.
4. Run the full suite. `test_computer_use_task_approval.py` sets `_confirmation_timeout_seconds`
   directly and must stay green.

**Tests** (`tests/unit/test_approval_timeout_config.py`)
- `test_default_is_120_seconds`: given `raw` None or `"  "`, when resolved, then 120.0 and no warning.
- `test_value_inside_range_is_used`: given `"45"` and `"600"`, then 45.0 and 600.0, no warning.
- `test_below_range_clamps_to_30_and_warns`: given `"5"`, then 30.0 and one warning naming the env var.
- `test_above_range_clamps_to_600_and_warns`: given `"3600"`, then 600.0 and one warning.
- `test_non_numeric_nan_inf_fall_back_to_default_and_warn`: given `"abc"`, `"nan"`, `"inf"`,
  `"-inf"`, then 120.0 and a warning each.
- `test_warning_quotes_at_most_32_chars_of_raw`: given a 200-character value, the warning holds
  ≤ 32 of its characters.
- `test_port_default_matches_contract_default`: given `IPCApprovalPort(bridge, {}, {})`, its
  window is 120 s.
- `test_port_rejects_non_positive_or_non_finite_timeout`: given 0, -1, NaN or inf, then `ValueError`.
- `test_main_resolves_the_window_from_env`: AST check on `agent_host/main.py`. The assignment
  to `confirmation_timeout_seconds` calls `resolve_approval_timeout_s`, and no float literal is
  assigned to it.

**Acceptance**
- `poetry run pytest tests/unit/test_approval_timeout_config.py tests/unit/test_approval_contract.py tests/unit/test_computer_use_task_approval.py -q` passes.
- `poetry run pytest` passes with the baseline count + 9.
- `ruff` and `mypy` are clean.

### WP 1.2 · Deadline on T0 cards, `approval.resolved`, host-key stripping (M; depends on WP 1.1, P0 X-2/X-5/X-10)

**Files**
- Modify `agent_host/contracts/types/approval.py`: `HOST_CARD_KEYS`, `ApprovalResolution`,
  `ApprovalVia`, `RESOLUTIONS`, `VIAS`, `ApprovalOutcome`, `ApprovalOutcomeSink`.
- Modify `agent_host/contracts/types/ipc_messages.py`: `_without_host_keys` (with the alias); the
  `approval_request` docstring.
- Modify `agent_host/adapters/ipc_approval.py`: the new constructor and `_ask` (§6.3).
- Modify `agent_host/composition.py:109-123`: the new wiring parameters.
- Modify `agent_host/main.py:516-518`: pass `clock`, `audit_logger`, `exempt_from_prompt_timeout`.
- Modify `docs/redesign-protocol.md`: §7.1 and §7.2 with examples `approval.card`,
  `event.approval.resolved` and `event.approval.resolved.stop`.
- Modify `tests/unit/test_redesign_protocol_doc.py`: validate the new examples.
- Modify `tests/unit/test_approval_contract.py`. `FakeBridge` gains
  `send_task_event(**kw) -> True`, which records events, plus `client_is_connected` → True and
  `is_request_cancelled` → False. The existing seven tests must pass unchanged in intent.
- Modify `tests/unit/test_tool_call_approval_id.py`: the new tests below.
- Create `tests/unit/test_approval_deadline.py`.
- Create `tests/regression/test_approval_default_deny.py`.

**Steps**
1. Write the security tests first: stripping, default-deny, the single emitter, the exemption, the
   audit fail-closed. Watch them fail.
2. Add the contract types and `_without_host_keys`.
3. Rewrite `_ask` exactly per §6.3.
4. Add the bridge helper and the composition wiring.
5. Update the protocol doc and its test.
6. Run the full suite. `tests/unit/test_files_approval_ipc.py` (real server) must stay green. It now
   also sees an `approval.resolved` event, and its assertions on tool-call order are unaffected.

**Tests**

`tests/unit/test_approval_deadline.py` uses a fake `Clock` (`wall_ms` starts at 1_761_223_325_000;
`monotonic_ms` is real), `FakeBridge` and a fake `AuditPort` that records calls in order.
- `test_card_carries_expires_at_and_timeout_ms`: given a 0.2 s window, when a card is sent, then
  `timeout_ms == 200` and `expires_at_ms == 1_761_223_325_200`.
- `test_deadline_computed_before_send`: given a bridge that advances the fake wall clock by 5 s
  inside `send_request_message`, then `expires_at_ms` uses the pre-send value.
- `test_timeout_denies_and_emits_timed_out`: given no answer, then `"deny"` is returned and exactly
  one event `{decision: timedOut, via: host}` is sent.
- `test_tool_confirm_after_expiry_is_refused`: given an expired card, when
  `InfrastructureHandlers.handle_tool_confirm` is driven as in `test_files_approval_ipc.py`, then
  the reply is "No pending confirmation", and no second event or audit record appears.
- `test_late_answer_never_flips_a_timeout`: given the future set in the same tick the timeout
  fires, then the result matches the event (either both `once`/`card`, or both `timedOut`), never
  one of each.
- `test_wait_is_exempt_from_prompt_timeout`: given `run_with_prompt_timeout(ask(), 0.1)` and a port
  window of 0.4 s with the real `exempt_from_prompt_timeout`, then no `TimeoutError` at 0.1 s, and
  the card resolves `timedOut` after ≥ 0.4 s.
- `test_one_resolved_event_per_card` (parametrized over `once`, `always`, `deny`, `timedOut`,
  `undelivered`, `disconnected` and `stop`): given that path, then exactly one event is sent, it
  comes after the card, and its decision and via match the §7.2 table.
- `test_resolved_event_sent_without_in_flight_requirement`: then every recorded event has
  `require_in_flight=False`.
- `test_stop_resolves_deny_via_stop_and_still_delivers`: given `is_request_cancelled` → True and
  the task cancelled during the wait, then the event is `deny`/`stop` and `CancelledError` propagates.
- `test_disconnect_resolves_disconnected`: given `client_is_connected` → False and a cancel, then
  `disconnected`/`host`.
- `test_other_cancellation_resolves_deny_via_host`: given connected and not cancelled, when the
  task is cancelled, then `deny`/`host`.
- `test_resolution_survives_a_second_cancel`: given a cancel during the event send, then the event
  is still recorded and the original `CancelledError` is raised.
- `test_resolved_payload_has_only_ids_and_enums`: then the payload keys are exactly
  `{approval_id, decision, via, at_ms}` (the fake bridge adds nothing), the values are str/int, and
  the request's detail text appears nowhere in the event.
- `test_audit_record_written_before_event_and_without_text`: then the audit call precedes the event
  send, has event type `approval_resolved` and the §6.1 key set, and contains no `title`, `detail`
  or `reasons` value.
- `test_audit_failure_turns_approval_into_deny`: given an audit `log_event` that raises and an owner
  `once`, then `"deny"` is returned and the event is `deny`/`host`.
- `test_event_send_failure_keeps_decision`: given `send_task_event` raises and an owner `once`,
  then `"once"` is returned.
- `test_always_not_offered_resolves_deny`: then `deny`/`card`.
- `test_owner_auth_missing_resolves_deny_via_card`: then `deny`/`card` with no owner-auth claim.
- `test_outcome_sink_receives_the_final_outcome`: given an `outcome_sink`, then it receives one
  `(ApprovalOutcome, ApprovalRequest)` pair, the outcome equal to the emitted one and the request
  the card's, and a raising sink doesn't change the result.

`tests/unit/test_approval_contract.py` (add):
- `test_outcome_rejects_host_approval`: `ApprovalOutcome(decision="once", via="host", …)` raises
  `ValueError`, and so do `timedOut`/`card` and `always`/`stop`.
- `test_outcome_effective_maps_every_non_approval_to_deny`.

`tests/unit/test_tool_call_approval_id.py` (add):
- `test_model_cannot_forge_deadline_fields`: given model arguments with each `HOST_CARD_KEYS` key,
  when built through `create`, `pending`, `executing`, `success` and `failed`, then none of the keys
  survives and other keys are unchanged.
- `test_result_message_tool_calls_drop_host_keys`.
- `test_no_schema_declares_a_host_card_key`: no `schemas/*.json` top-level `properties` contains a
  `HOST_CARD_KEYS` member.
- `test_approval_request_keeps_host_fields`: `approval_request` keeps `expires_at_ms` and `timeout_ms`.

`tests/regression/test_approval_default_deny.py`:
- `test_no_host_resolution_approves`: for each of `timedOut`, `disconnected`, `undelivered`,
  `deny`/`stop`, `deny`/`host` and audit failure, driven through the real port, the return is `"deny"`.
- `test_approval_events_are_emitted_only_by_the_port`: an AST scan of `agent_host/` finds the
  string constant `"approval"` passed as `domain=`, or as the domain argument of an `.emit(` call
  (second positional), only in `adapters/ipc_approval.py`.

`tests/unit/test_redesign_protocol_doc.py` (add):
- `test_approval_examples_match_the_contract`: `approval.card` holds exactly the nine documented
  argument keys; each `event.approval.resolved*` payload minus `task_seq` equals
  `ApprovalOutcome(...).to_wire()` for the matching values, and its decision/via pair is valid.

**Acceptance**
- `poetry run pytest tests/unit/test_approval_deadline.py tests/unit/test_approval_contract.py tests/unit/test_tool_call_approval_id.py tests/regression/test_approval_default_deny.py tests/unit/test_files_approval_ipc.py tests/unit/test_redesign_protocol_doc.py -q` passes.
- The full suite, `ruff` and `mypy agent_host` are clean; the architecture tests are green.
- With the backend running and an old app, a shell card still answers normally (manual, owner's
  machine only; don't run it overnight, per the repo memory note).

### WP 1.3 · App: host deadline and `approval.resolved` (M; depends on WP 1.2)

**Files**
- Modify `agent_host/main.py`: `server.advertise_feature("system.approval_events")` (P0-D18) and
  the same string in the `handle_version` list (`:730-764`).
- Modify `ui/AIAgentUI/Models/Redesign/RunEventStream.swift`: the new `AgentHostMessage` case and
  init, the mapper, the deadline guard (§10).
- Modify `ui/AIAgentUI/Models/Redesign/RunModels.swift`: `ApprovalDecision.init?(hostWire:)`.
- Modify `ui/AIAgentUI/State/AppState.swift`: `routeRunSystemEvent` and its call in `handleSystemEvent`.
- Modify `ui/AIAgentUI/Navigation/ApprovalCardRegistry.swift`: early resolutions.
- Modify `ui/AIAgentUI/Views/Approval/ApprovalCard.swift:93`: remove `STUB(T05)` (§10).
- Modify `handoff/status/STUBS.md`: remove the row; R1 count 0.
- Modify the Swift tests listed in §10.

**Steps:** write the Swift tests first, then implement §10.1. Run `swift build`, `swift test` and
the release build.

**Tests:** listed in §10.4 (WP 1.3 group). Backend: add
`tests/unit/test_redesign_features.py::test_approval_events_feature_is_advertised` (P0 WP0.4
created the file). Given the composed `IPCServer`, `_auth_feature_list()` includes
`system.approval_events`. WP 1.5 adds `::test_result_usage_feature_is_advertised` to the same
file.

**Acceptance**
- `swift build --package-path ui`, `swift test --package-path ui` (only the 8 known
  `AXElementMapTests` may fail with the display asleep) and `swift build -c release --package-path ui`
  are clean.
- `grep -n "STUB(" ui/AIAgentUI/Views/Approval/ApprovalCard.swift` prints nothing.
- `everyRemainingStubIsBackendBlocked` is green.

### WP 1.4 · Usage metering and `result.usage` (M; depends on P0 X-10; independent of WP 1.1-1.3)

**Files**
- Create `agent_host/contracts/types/usage.py` (§6.1).
- Create `agent_host/core/services/usage_meter.py` (§6.2).
- Modify `agent_host/contracts/types/ipc_messages.py`: `ResultMessage.create(..., usage=)`.
- Modify `agent_host/gemini_client.py`: `_report_usage` and its two call points.
- Modify `agent_host/core/orchestrator.py`: meter binding, `_final_result`, the eight sites, `finally`.
- Modify `docs/redesign-protocol.md`: §7.3 with three examples.
- Modify `tests/unit/test_redesign_protocol_doc.py`.
- Create `tests/unit/test_usage_contract.py`, `tests/unit/test_usage_meter.py`,
  `tests/unit/test_gemini_usage_reporting.py` and `tests/unit/test_orchestrator_result_usage.py`.

**Steps**
1. Write the privacy, isolation and robustness tests first: no text in usage, concurrent prompts,
   a sink failure.
2. Add the contracts module, then the meter.
3. Add `_report_usage`, using a fake `genai` client whose `models.generate_content` and
   `aio.models.generate_content` return `types.GenerateContentResponse(usage_metadata=…)`.
4. Wire the orchestrator, then the doc.

**Tests**

`tests/unit/test_usage_contract.py`
- `test_from_counters_coerces_bad_values_to_unknown`: given `True`, `-1`, `"5"` or `3.0`, the
  counter is None; given `0`, it is 0.
- `test_model_call_usage_requires_model_id`: given an empty or 121-character id, `ValueError`.
- `test_usage_to_wire_omits_unknown_token_fields`: given `tokens_thinking=None`, the key is absent,
  never 0.
- `test_usage_to_wire_zero_calls`: no `model`/`models`, `model_calls == 0`.
- `test_usage_rejects_inconsistent_counts`: `calls_reported > model_calls` → `ValueError`.
- `test_report_without_sink_is_noop`.
- `test_report_never_raises_when_sink_fails`: a sink that raises → no exception, one warning.

`tests/unit/test_usage_meter.py`
- `test_sums_prompt_candidates_thoughts_across_calls`.
- `test_absent_fields_stay_absent_not_zero`: given three calls without thoughts, `tokens_thinking`
  is None.
- `test_partial_reporting_counts_calls_reported`: given 3 calls, 2 reported, then
  `calls_reported == 2` and `model_calls == 3`.
- `test_thread_safe_records`: given 64 threads × 100 records, the totals are exact.
- `test_freeze_ignores_late_reports`.
- `test_models_distinct_first_use_order_capped_at_8`.
- `test_duration_from_injected_monotonic`.

`tests/unit/test_gemini_usage_reporting.py`
- `test_sync_call_reports_usage_to_bound_sink`: given a bound meter and `send_prompt_with_tools`
  run through `asyncio.to_thread`, then one call with prompt/candidates/thoughts is recorded.
- `test_async_agent_step_reports_usage`: given `agent_step_generate` awaited in the bound context,
  then it is recorded (computer use is counted).
- `test_missing_usage_metadata_reports_call_without_counts`.
- `test_retry_failures_report_nothing`: given a 429 then success, then one record.
- `test_no_sink_bound_no_error`.
- `test_model_id_is_the_requested_model_not_response_text`: given the response's text says
  `"gemini-ultra"`, the recorded model is the resolved request model.

`tests/unit/test_orchestrator_result_usage.py`. It uses the real-server harness pattern of
`tests/unit/test_computer_use_task_approval.py`, with a fake `GeminiClient` that calls
`report_model_usage(ModelCallUsage(...))` inside each `send_prompt_with_tools` /
`send_continuation`, as the real client does.
- `test_final_result_carries_usage`: given two model calls, the final `result.usage` has
  `model_calls == 2` and the summed tokens, `mode` and `deep_think`.
- `test_result_without_reported_metadata_has_no_token_fields`.
- `test_concurrent_prompts_do_not_share_usage`: two prompts in two sessions whose fake calls report
  different counts, interleaved with `asyncio.sleep(0)`; each result holds only its own counts.
- `test_usage_contains_no_text`: every `usage` value is an int, a bool, an enum string or a model id
  from the fixed set the fake client used.
- `test_error_path_sends_no_usage`: given a model call that raises `GeminiAPIError`, then an
  `error` arrives and no `result.usage`.
- `test_computer_use_calls_counted`: given a stubbed `run_computer_session` that calls
  `report_model_usage` twice, after task approval the final result's `model_calls` includes those 2.
- `test_every_final_result_site_uses_the_helper`: an AST check on `orchestrator.py`. Inside
  `process_prompt`, `ResultMessage.create` appears only in `_final_result`.

`tests/unit/test_redesign_protocol_doc.py` (add):
- `test_usage_examples_match_the_contract`: each `result.usage*` example's `usage` equals
  `Usage(...).to_wire()` for the matching values.

**Acceptance**
- `poetry run pytest tests/unit/test_usage_contract.py tests/unit/test_usage_meter.py tests/unit/test_gemini_usage_reporting.py tests/unit/test_orchestrator_result_usage.py tests/unit/test_redesign_protocol_doc.py -q` passes.
- The full suite is green; `tests/unit/test_architecture_rules.py` is green (contracts stdlib-only;
  `computer_use` untouched).
- `git diff --stat agent_host/computer_use` is empty.

### WP 1.5 · App: usage on the timeline and in receipts (M; depends on WP 1.4)

**Files**
- Modify `agent_host/main.py`: `server.advertise_feature("result.usage")` (P0-D18) and the same
  string in the `handle_version` list (`:730-764`).
- Modify `tests/unit/test_redesign_features.py`: add `test_result_usage_feature_is_advertised`.
- Modify `ui/AIAgentUI/Models/Redesign/ReceiptModels.swift`: `Usage` with optional fields and
  `UsagePayload`.
- Modify `ui/AIAgentUI/IPC/MessageProtocol.swift`: `ResultData.usage`.
- Modify `ui/AIAgentUI/IPC/StreamingParser.swift`: `onComplete` gets the usage.
- Modify `ui/AIAgentUI/IPC/IPCClient.swift`: `onResultUsage`; `handleComplete(requestId:content:usage:)`.
- Modify `ui/AIAgentUI/State/ChatState.swift` and `AppState.swift`: `lastResultUsage`.
- Modify `ui/AIAgentUI/Views/Timeline/TimelineModel.swift`, `TimelineLive.swift` and
  `TimelineNodeViews.swift`: the usage line.
- Modify `ui/AIAgentUI/Views/Receipt/ReceiptPresentation.swift`, `ReceiptModel.swift` and
  `ReceiptView.swift`: remove `ReceiptCapabilities`; per-field rows; remove both `STUB(T10)` R6 markers.
- Modify `ui/AIAgentUI/Models/Redesign/RedesignFixtures.swift`: the fixture compiles against the new
  `Usage` init.
- Modify `handoff/status/STUBS.md`: remove the two rows; R6 count 0.
- Modify the Swift tests listed in §10.

**Steps:** write the Swift tests first, then implement §10.2 and §10.3.

**Acceptance:** as for WP 1.3, plus `grep -rn "STUB(" ui/AIAgentUI/Views/Receipt` prints nothing,
and `grep -rn "ReceiptCapabilities\|usageAvailable" ui` prints nothing.

---

## 10. App integration (Swift)

### 10.1 R1: deadline and host resolution (WP 1.3)

**`RunEventStream.swift`**

```swift
enum AgentHostMessage: Sendable, Equatable {
    // …existing cases…
    /// `approval.resolved` (request-scoped lifecycle event, BACKEND R1 / D-02).
    case approvalResolved(approvalID: String, decision: ApprovalDecision)
}

extension AgentHostMessage {
    /// The `approval` domain's events; nil for anything malformed or unknown (ignored).
    init?(systemEvent event: IPCSystemEvent) {
        guard event.domain == "approval", event.action == "resolved",
              let id = event.payload["approval_id"] as? String,
              id.hasPrefix("approval-"), id.count <= 64,
              let wire = event.payload["decision"] as? String,
              let decision = ApprovalDecision(hostWire: wire)
        else { return nil }
        self = .approvalResolved(approvalID: id, decision: decision)
    }
}
```

In `RunEventMapper`:
- Add `private var resolvedApprovals: Set<String> = []`.
- `case .approvalResolved(let id, let decision)` returns
  `resolvedApprovals.insert(id).inserted ? [.approvalResolved(id, decision)] : []`.
- `deadline(from:)` returns nil unless the value is `.int(ms)` with `ms > 0`, or `.double(ms)` with
  `ms.isFinite && ms > 0`. `timeout_ms` is not read (P1-D12).
- Update the header comment: deadlines and host resolutions now come from the host.

**`RunModels.swift`**

```swift
extension ApprovalDecision {
    /// `approval.resolved.decision` → what a closed card shows (P1-D13). Unknown values → nil.
    init?(hostWire: String) {
        switch hostWire {
        case "once": self = .allowOnce
        case "always": self = .alwaysAllow
        case "deny", "disconnected", "undelivered": self = .deny
        case "timedOut": self = .timedOut
        default: return nil
        }
    }
}
```

**`AppState.swift`**
- Add the seam beside `routeShellEvent` (line 3137):

  ```swift
  /// `approval.resolved` → the run event stream. True when the event was in the
  /// `approval` domain (consumed even when malformed). A seam: tests cannot build an AppState.
  static func routeRunSystemEvent(_ event: IPCSystemEvent, to stream: RunEventStream?) -> Bool {
      guard event.domain == "approval" else { return false }
      if let message = AgentHostMessage(systemEvent: event) { stream?.ingest(message) }
      return true
  }
  ```

- In `handleSystemEvent` (line 3150), call it right after the `routeShellEvent` line and **before**
  the `seq` guard: `if Self.routeRunSystemEvent(event, to: runEventStream) { return }`.

**`ApprovalCardRegistry.swift`**
- Add `private var earlyResolutions: [String: ApprovalDecision] = [:]` and
  `private var earlyOrder: [String] = []`, capped at `capacity`, oldest dropped first.
- `hostResolved(_:_:)`: when no model exists for the id, store the decision and return.
- `model(for:responder:)`: after building a new model, if `earlyResolutions` holds its id, remove
  it and call `model.hostResolved(decision)`. This covers an event overtaking its card. The
  `system` path and the `tool_call` path use different main-actor hops (`IPCClient.swift:480-499`),
  so this can happen.

**`ApprovalCard.swift:93-94`**

Replace the `STUB(T05)` comment with:

```swift
// Old backends (before BACKEND R1 / D-02) send no `expires_at_ms`: no countdown, this line.
static let noDeadline = "Denies itself if you don’t answer"
```

The countdown already renders whenever `request.deadline` is set (lines 462-465), and it stays
display-only.

`RunEventStream.approvalAnswered` stays. Old backends never send `approval.resolved`, and the
registry ignores the duplicate once the card holds the owner's answer
(`ApprovalCardRegistry.swift:58-64`).

### 10.2 R6: usage decoding and the timeline (WP 1.5)

**`ReceiptModels.swift`**

```swift
/// Usage for one prompt or task (D-16). A nil field was not reported — never shown as 0.
struct Usage: Hashable, Codable, Sendable {
    var model: String?
    var tokensIn: Int?
    var tokensOut: Int?
    var tokensThinking: Int?
    var modelCalls: Int
    var callsReported: Int
    var duration: TimeInterval?
    var stepsRun: Int?
    var stepsTotal: Int?
    var mode: AgentMode?
    var deepThink: Bool?

    init(model: String?, tokensIn: Int?, tokensOut: Int?, tokensThinking: Int? = nil,
         duration: TimeInterval?, stepsRun: Int?, stepsTotal: Int?, mode: AgentMode?,
         deepThink: Bool?, modelCalls: Int = 1, callsReported: Int? = nil)
    // callsReported nil → modelCalls (fixtures report fully)

    init(payload: UsagePayload)   // duration = durationMs / 1000

    /// in + out + thinking over the fields present; nil when none was reported.
    var totalTokens: Int? { get }
    /// Fewer calls reported counters than were made: the totals are lower bounds.
    var isPartial: Bool { callsReported < modelCalls }
}

/// `result.usage` (and, from P2, receipts and `task.finished`) as sent. Tolerant: a
/// wrong-typed or negative field decodes as nil; only a missing/invalid `model_calls`
/// fails (and then the whole usage is dropped, never the result).
struct UsagePayload: Decodable, Equatable, Sendable {
    let modelCalls: Int
    let callsReported: Int?
    let model: String?
    let models: [String]?
    let tokensIn: Int?
    let tokensOut: Int?
    let tokensThinking: Int?
    let durationMs: Int?
    let mode: AgentMode?
    let deepThink: Bool?
    let stepsRun: Int?
    let stepsTotal: Int?
    // CodingKeys: model_calls, calls_reported, model, models, tokens_in, tokens_out,
    // tokens_thinking, duration_ms, mode, deep_think, steps_run, steps_total.
    // Each optional field: `try? c.decodeIfPresent(…)`, ints kept only when >= 0,
    // `model` kept only when 1…120 characters, `callsReported` clamped to 0…modelCalls,
    // `mode` via AgentMode(rawValue:) (unknown → nil).
}
```

The existing fixture call `Usage(model:tokensIn:tokensOut:duration:stepsRun:stepsTotal:mode:deepThink:)`
in `RedesignFixtures.swift:155` compiles unchanged.

**`MessageProtocol.swift:286-294`**: `ResultData` gets `let usage: UsagePayload?` and an explicit
`init(from:)`:
- `content = try c.decode(String.self, forKey: .content)`;
- `toolCalls = try c.decodeIfPresent([SimpleToolCallData].self, forKey: .toolCalls)`;
- `usage = try? c.decodeIfPresent(UsagePayload.self, forKey: .usage)`.

**`StreamingParser.swift`**: `var onComplete: ((String, String?, UsagePayload?) -> Void)?`.
`handleResult` passes `result.usage`. Update the two test closures
(`RegressionFlowTests.swift:14`, `StreamingParserTests.swift:125`).

**`IPCClient.swift`**
- Add `var onResultUsage: ((Usage) -> Void)?` next to `onComplete` (line 420).
- The dispatcher binding (480-484) forwards the usage.
- `handleComplete(requestId:content:usage:)`: when the request is current and not a cancellation,
  call `onResultUsage?(Usage(payload: usage))` (if `usage` is non-nil) **immediately before**
  `onComplete?(content)` on the same main-actor turn.
- `IPCClient.onComplete` keeps its signature, so `MacOSGeminiService.swift:118` is unaffected.

**`ChatState.swift`**: `@Published var lastResultUsage: Usage?`.

**`AppState.swift`**
- Add the forwarding property `lastResultUsage` (the same pattern as `status`, lines 376-385).
- In `setupIPCCallbacks`, set `ipcClient.onResultUsage = { [weak self] usage in self?.lastResultUsage = usage }`.
- In `sendPrompt(text:extraInputPaths:)` (line 1467), set `lastResultUsage = nil` before the
  request is sent.

**Timeline**
- `TimelineLiveSnapshot` gains `var resultUsage: Usage?`, filled from `chat.lastResultUsage` in
  `TimelineLive.liveSnapshot`.
- `TimelineRunRecord` gains `var usage: Usage?`.
- In `TimelineRunLedger.observe`, after the approval-wait block and before
  `records[rowID] = record`, add `if record.usage == nil, let usage = live.resultUsage { record.usage = usage }`.
- `TimelineItem.Kind.endDone(duration: TimeInterval?, usage: Usage? = nil)`. Line 600 passes
  `usage: record.usage`; the existing `.endDone(duration: 4)` test still compiles.
- `TimelineNodeViews.swift:236`: `case .endDone(let duration, let usage)` →
  `TimelineEndDoneContent(duration:usage:receipt:)`, which shows a second line in `Theme.fg2`
  (12 pt) when `TimelineCopy.usage(usage)` is non-nil. The line is folded into the existing
  `.accessibilityElement(children: .combine)`.
- `TimelineCopy.usage(_ u: Usage?) -> String?` returns nil unless `u?.totalTokens` is non-nil.
  Otherwise it returns `"\(prefix)\(TimelineFormat.tokens(total)) tokens"` + `" · \(model)"` when
  `model` is present, where `prefix` is `"At least "` when `isPartial`. The model id passes
  through `TimelineFormat`'s existing invisible/bidi sanitizer (line 108) and is capped at 80
  characters. `TimelineFormat.tokens(_:)` is a grouping `NumberFormatter` (`.decimal`).

### 10.3 R6: receipt Usage tab (WP 1.5)

- Delete `ReceiptCapabilities` (`ReceiptPresentation.swift:27-39`) and every `capabilities:`
  parameter: `ReceiptView.swift:34, 42`, `ReceiptModel.swift:48, 54, 58, 113, 135, 137`, and
  `ReceiptPresentation.swift:529, 543, 573, 648-683`. Both `STUB(T10)` R6 comments go with it.
- `ReceiptUsage.taskDuration(_:)` prefers `endedAt − startedAt`, then `usage.duration`, then nil.
- `ReceiptUsage.rows(_:clock:)`, in order (a row is omitted when its source is nil, unless stated):
  1. "Model": `usage.model`.
  2. "Tokens":
     - `tokens(u)` when `totalTokens` is non-nil;
     - "No model calls" when `modelCalls == 0`;
     - otherwise "Not reported" (always shown).
  3. "Time": as today.
  4. "Steps": `"\(run) of \(total)"`, or `"\(run)"` when `stepsTotal` is nil. Omitted when
     `stepsRun` is nil.
  5. "Mode": `modeLabel`. "Deep Think on/off" only when `deepThink` is non-nil.
  6. "Started": as today.
- `ReceiptUsage.tokens(_:clock:)` formats as "18,420 (14,906 in · 3,514 out)", adding
  " · 3,100 thinking" when that field is present. Missing parts are omitted, and it is prefixed with
  "At least " when `isPartial`.
- `ReceiptUsage.line(_:clock:)` joins the present parts `[model, "N tokens (…)", duration, "Plan mode"]`
  with " · ".
- `ReceiptUsage.unavailableText` is removed. Its only use was the stub branch.

### 10.4 Swift tests

WP 1.3:

| File | Test | Given / When / Then |
|---|---|---|
| `ui/Tests/AIAgentUITests/Redesign/T01/RunEventStreamTests.swift` | `approvalResolvedSystemEventMapsToApprovalResolved` | Each wire decision → `AgentHostMessage(systemEvent:)` → mapper yields `.approvalResolved(id, mapped)`. |
| same | `unknownDecisionIsIgnored` | `decision: "task"` → nil → no event. |
| same | `malformedApprovalEventIsIgnored` | missing id / non-string / not `approval-` / 65+ chars → nil. |
| same | `duplicateResolutionYieldsOnce` | the same id twice → one event. |
| same | `nonPositiveOrNonNumericDeadlineIsIgnored` | `expires_at_ms` 0, −5, `"1700"`, `true`, `.double(.nan)` → `deadline == nil`. |
| same | `timeoutMsAloneGivesNoDeadline` | only `timeout_ms` → nil. |
| `ui/Tests/AIAgentUITests/Redesign/Integration/ApprovalWiringTests.swift` | `hostTimedOutEventClosesTheCardAsTimedOut` | `AppState.routeRunSystemEvent(IPCSystemEvent(domain:"approval", action:"resolved", payload:[…timedOut], seq:nil), to: stream)` → router → registry model `.resolvedByHost(.timedOut)`; headline `deniedTimeout`. |
| same | `resolutionThatArrivesBeforeTheCardIsApplied` | `hostResolved` for an unknown id, then `model(for:)` → the model is already `.resolvedByHost`. |
| same | `hostEventNeverOverridesTheOwnersAnswer` | Card answered `.once`; host `deny` arrives → still `.answered(.once)`. |
| same | `approvalEventsBypassTheLifecycleSeqGuard` | Source check: in `AppState.swift`, `routeRunSystemEvent(` appears before `if let seq = event.seq`. |
| same | `nonApprovalDomainsAreNotConsumed` | `routeRunSystemEvent` returns false for `session`, `notes`, `shell`. |
| `ui/Tests/AIAgentUITests/Redesign/T05/ApprovalCardTests.swift` | `atZeroTheCardStaysPendingUntilTheHostSaysTimedOut` | Deadline in the past → timer "0:00", `isOpen`, the responder sent nothing; then `hostResolved(.timedOut)` → closed with `timeoutNote`. |
| same | `noHostDeadlineShowsNoCountdown` (existing) | Keep; replace the `// STUB(T05) BACKEND.md R1` comment with `// old backend (no expires_at_ms)`. |
| same | `liveToolCallCarriesTheHostRequestIncludingItsDeadline` (existing) | Add `"timeout_ms": .int(120_000)` to the call; the deadline still comes only from `expires_at_ms`. |

These existing tests confirm the T05 countdown: `countdownIsDisplayOnlyAndTurnsRiskColourInTheLast20s`
(the deadline turns into "Denies in 1:56", urgent ≤ 20 s, stays open past 0),
`noDeadlineStandInShowsOnOpenCardsOnly`, `liveToolCallCarriesTheHostRequestIncludingItsDeadline`,
`RunEventStreamTests.hostDeadlineIsUsedWhenSent` and `onlyTheHostTimesACardOut`. The new tests
above cover the remaining gaps: real host events, ≤ 0 values, `timeout_ms` alone and a stale card
at zero.

WP 1.5:

| File | Test | Given / When / Then |
|---|---|---|
| `ui/Tests/AIAgentUITests/Redesign/T10/UsagePayloadTests.swift` (new) | `decodesTheDocumentedExample` | The §7.3 `result.usage` JSON → all fields; `Usage(payload:)` gives `totalTokens == 22712`. |
| same | `absentTokenFieldsStayNil` | The `unreported` example → token fields nil, `isPartial`. |
| same | `wrongTypedFieldBecomesNilNotFailure` | `tokens_in: "5"` → nil, and the others decode. |
| same | `negativeCountsRejected` | `tokens_out: -1` → nil. |
| same | `missingModelCallsDropsUsage` | No `model_calls` → decoding throws. |
| same | `unknownModeIsNil` | `mode: "turbo"` → nil. |
| `ui/Tests/AIAgentUITests/IPCTests/MessageProtocolTests.swift` | `resultDecodesUsage` / `resultWithMalformedUsageKeepsContent` / `resultWithoutUsageDecodes` | The `content` always decodes; usage only when valid. |
| `ui/Tests/AIAgentUITests/IPCTests/StreamingParserTests.swift` | `dispatcherPassesUsageWithCompletion` | A result line with usage → `onComplete` gets a non-nil payload. |
| `ui/Tests/AIAgentUITests/Redesign/T02/TimelineModelTests.swift` | `usageAttachesToTheLiveRunAndEndsWithIt` | A snapshot with `resultUsage` and the streaming row gone → the ended record has the usage. |
| same | `usageIsClearedForTheNextRun` | The next run's snapshot has `resultUsage == nil` → the new record's usage is nil. |
| same | `endDoneShowsTokensOnlyWhenReported` | `TimelineCopy.usage` is nil for nil or unreported usage; "18,420 tokens · gemini-2.5-pro" when reported; "At least …" when partial. |
| `ui/Tests/AIAgentUITests/Redesign/T10/ReceiptPresentationTests.swift` | `usageRowsShowOnlyWhatWasReported` / `zeroModelCallsSaysSo` / `notReportedTokensSaySo` / `partialUsageSaysAtLeast` / `thinkingTokensCountTowardTheTotal` | Row sets per §10.3. Replace the old `.live.usageAvailable == false` assertion (line 155). |
| `ui/Tests/AIAgentUITests/Redesign/T10/TaskHistoryAndNotifierTests.swift` | (line 39) | Replace the capability assertion with: a receipt whose usage has nil tokens renders "Not reported". |
| `ui/Tests/AIAgentUITests/Redesign/T10/ReceiptModelTests.swift` | (line 9) | Drop the `capabilities:` parameter from the helper. |
| `ui/Tests/AIAgentUITests/Redesign/Integration/SurfaceWiringTests.swift` | `everyRemainingStubIsBackendBlocked` (existing) | Stays green with 3 fewer stubs. |

No Swift security test is weakened. C3, C16 and C17 stay as ruled. No new rule goes into
`CONFLICTS.md`.

---

## 11. Rollout and compatibility

- **New app, old backend.**
  - Cards have no `expires_at_ms`, so they show the stand-in line.
  - No `approval.resolved` arrives, so a card left alone closes only when the owner answers or the
    call moves on (today's behaviour). `approvalAnswered` still reports the owner's own answers.
  - No `result.usage`, so there is no timeline usage line. Receipts don't exist live before P2.
- **Old app, new backend.**
  - The extra card keys and the `approval` events are ignored.
  - The window grows from 60 s to 120 s. Old apps show no countdown, so nothing they display
    becomes wrong.
  - `result.usage` is ignored by `Decodable`.
- **Window change affects three cards** (P1-D1): T0 cards (with a deadline on the wire),
  `request_permission` (legacy alert, no deadline shown) and the computer-use task approval. The
  last still reports `timeout_seconds`, which is now 120 by default, and the app's
  `ComputerUseApprovalRequest` already reads that value. Guard cards keep `GUARD_TIMEOUT_S`.
- **Migration order.** WP 1.1 alone changes only the window. WP 1.2 adds wire fields that no app
  depends on yet. WP 1.3 lights up the app side. WP 1.4 and WP 1.5 follow the same pattern for
  usage.
- **Downgrade.** P1 writes no persistent state: no sealed file, no schema change. An older backend
  ignores `AI_AGENT_APPROVAL_TIMEOUT_S` and returns to 60 s. The audit log keeps any
  `approval_resolved` records, which older readers treat as unknown event types (the audit format is
  unchanged).

---

## 12. Definition of done

On top of `00-architecture.md` §8:

1. `grep -n "60.0" agent_host/main.py` shows no approval-window literal.
   `AI_AGENT_APPROVAL_TIMEOUT_S` is documented in `.env.example`.
2. Every T0 card on the wire has `expires_at_ms` and `timeout_ms`. Every T0 card produces exactly
   one `approval.resolved` and one `approval_resolved` audit record.
3. No `ToolCallNotification.create` or `ResultMessage.tool_calls` output contains a `HOST_CARD_KEYS`
   key from model arguments.
4. `tests/regression/test_approval_default_deny.py` passes, and it fails if any non-card path in
   `_ask` returns `once`. Check by temporarily mutating the code locally; don't commit the mutation.
5. Every final `result` of a prompt carries `usage`. Token fields are absent when unreported, and
   `computer_use/` is unchanged (`git diff --stat` empty).
6. The `docs/redesign-protocol.md` examples `approval.card`, `event.approval.resolved`,
   `event.approval.resolved.stop`, `result.usage`, `result.usage.unreported` and
   `result.usage.no_model_call` exist and pass the doc test.
7. `STUBS.md` shows R1 = 0 and R6 = 0, and `grep -rn "ReceiptCapabilities" ui` is empty.
8. `auth.hello` `features` include `system.approval_events` and `result.usage`.
9. The PR description of each WP records the pytest pass/skip counts against the baseline
   (4,935 / 8) and the Swift test count against 1,593.

---

## 13. Open questions

None. The owner fixed the window in D-02 and the usage semantics in D-16. Copy decisions made here
(timeline "At least …", "Not reported", "No model calls") follow C-rule honesty and need no owner
input.

---

## Proposed amendment (to `00-architecture.md`, clarification only)

Accepted as **A-1** (2026-10-23): `request_permission` cards and the computer-use **task** approval
share the configurable window (default 120 s) but keep their current wire format. Only cards
raised through the approval port carry `expires_at_ms` / `timeout_ms` / `approval.resolved`.
This spec implements exactly that (P1-D1).
