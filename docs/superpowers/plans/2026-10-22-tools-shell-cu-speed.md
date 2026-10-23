# Faster computer use, real shell, fewer tools — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Codex: follow the "Codex instructions" section at the end instead of the sub-skill line.

**Goal:** Faster, more reliable computer use; a sandboxed persistent bash shell with inline approval cards; the tools cut from 12 to 6 (`files`, `shell`, `browse_web`, `read_screen`, `manage_notes`, `computer_use`), each better than what it replaces.

**Architecture:** There are two parallel lanes, each in its own git worktree and on its own branch chain:
- **Lane A** (Claude) does computer-use speed, the shell and the approval cards.
- **Lane B** (Codex) does the tool removals, `files` and `browse_web`.

Task T0 lands a shared approval contract on `main` before either lane starts, so the lanes never need each other's code. Lane A integrates and merges at the end (task I1).

**Tech Stack:** Python 3.13/Poetry backend (hexagonal rings), SwiftUI macOS 14+ app, JSON-RPC over WebSocket, Gemini via `google-genai`, Playwright WebKit (new, Lane B), `sandbox-exec` and a PTY (new, Lane A).

**Spec:** `docs/superpowers/specs/2026-10-22-tools-shell-cu-speed-design.md`. Read it in full before your first task.

## Global Constraints

- Every security invariant in `CLAUDE.md` holds: path sandboxing, schema validation through `tools/executor.py`, SSRF protection, the append-only encrypted audit log, secure defaults, guard cards approved only by a real click, the fresh pre-action check, audit-before-act, and Trash-based deletion.
- The pre-action check's window title stays an **exact** match.
- The owner's selected model is always used, never substituted.
- Old tool names are removed with **no aliases**. iOS is out of scope and may break.
- Hexagonal ring direction is enforced by `tests/unit/test_architecture_rules.py`. New ports go in `agent_host/contracts/`.
- Tests are hermetic: no network, no production Keychain, no real input, no app launch (except I1's live step, with the owner present).
- Ruff line length is 100. Domain value objects are `@dataclass(frozen=True)`. Adapters wrap infrastructure exceptions in `AdapterError`.
- Every wire change updates `docs/computer-use-live-protocol.md` and its fixtures and doc tests (computer use), or the new `docs/shell-protocol.md` (shell).
- Commit after each task with the trailer `Co-Authored-By: <your model> <noreply@…>`. **Never push and never merge to `main`** (only I1 does).

## Lanes, branches and worktrees

| Lane | Owner | Worktree | Branch chain (each one branches from the previous) |
|---|---|---|---|
| T0 | Claude | main checkout | `feat/approval-contract` → merged to `main` before the lanes start |
| A | Claude | `~/Developer/ai-agent-lane-a` | `lane-a/cu-speed` → `lane-a/shell` |
| B | Codex | `~/Developer/ai-agent-lane-b` | `lane-b/removals` → `lane-b/files` → `lane-b/browse-web` |
| I1 | Claude | main checkout | review both chains, merge to `main`, push, live test |

Set up each worktree:

```bash
git -C "/Users/muhammadabdullah/Developer/Personal AI Agent" worktree add ~/Developer/ai-agent-lane-b -b lane-b/removals main
cd ~/Developer/ai-agent-lane-b && poetry env use python3.13 && poetry install
```

Swift builds in a worktree use their own scratch path: `swift test --package-path ui --scratch-path .build/lane-b`.

**Shared files.** Both lanes touch these, so an edit there must change only your own tool's entries. Don't reorder, reformat or rename anything you don't own. I1 resolves the conflicts.
- `agent_host/composition.py`, `agent_host/main.py` (tool-name sets)
- `agent_host/system_prompt.py` (routing playbook: one entry per tool)
- `agent_host/core/orchestrator.py`
- `ui/AIAgentCore/Sources/AIAgentCore/Security/TierResolver.swift`, `ui/AIAgentUI/State/AppState.swift`, `ToolResultFormatter.swift`

**Lane A owns:**
- `agent_host/computer_use/**`, `agent_host/core/handlers/infrastructure.py`, and `agent_host/gemini_client.py` `agent_step_generate`/thinking
- `agent_host/adapters/tools/shell/**`, `schemas/shell.json`
- `ui/AIAgentUI/Services/ComputerUse/**`, `ui/AIAgentUI/Views/ComputerUse/**`, `ui/AIAgentUI/Services/Shell/**`, `ui/AIAgentUI/Views/Shell/**`, `ui/AIAgentUI/Views/Approval/**`

**Lane B owns:**
- `agent_host/adapters/tools/{files,browse_web,search_files,read_document,plan_ops,apply_ops,create_directory,open_item,planner,generate_image,manage_notes}/**` (`search_files` through `generate_image` are deleted)
- `agent_host/planning/**`, `agent_host/adapters/langchain/**`, `agent_host/adapters/modes/plan/**`
- `agent_host/gemini_client.py` image functions, the image config in `agent_host/config.py`
- the matching `schemas/*.json`, Swift name sites outside Lane A's folders, and the notes image rendering

## Review Focus

1. **Shell commands the classifier can't parse:** `eval`, `$(…)`, `curl … | sh`, aliases, `cd` into a symlink outside allowed roots. Expected: classified risky, and the sandbox still blocks writes outside allowed roots. Pinned in S1 and S4.
2. **A command that never ends its output** (`yes`, `cat /dev/urandom`) **or never returns** (`sleep 1e9`). Expected: output capped, timeout kills the process group, the session stays usable. Pinned in S3.
3. **A password or interactive prompt appears mid-command** (`sudo` with Touch ID cancelled, `ssh`, `git` credential prompt). Expected: detected, the command is stopped with a clear message, the session isn't left hung. Pinned in S3.
4. **A huge or binary file passed to `files read`** (a 2 GB video, `.dmg`, a password-protected PDF or zip). Expected: metadata plus a clear "can't read", never a crash or memory blowup. Pinned in B5.
5. **A JS-rendered page that requests private IPs or redirects to `localhost`/metadata IPs.** Expected: every renderer request goes through the SSRF-enforcing proxy and is blocked. Pinned in B9.

---

## T0 — Shared approval contract (Claude, on `main`, before the lanes)

**Files:**
- Create: `agent_host/contracts/types/approval.py`, `agent_host/contracts/ports/approval.py`, `agent_host/adapters/ipc_approval.py`, `tests/unit/test_approval_contract.py`
- Modify:
  - `agent_host/main.py`: wire `IPCApprovalPort` and handle `tool.approval_response`
  - `ui/AIAgentUI/IPC/IPCClient.swift`, `ui/AIAgentUI/State/AppState.swift`: show a generic alert for `tool.approval_request` instead of the hard-coded `apply_ops` names at around line 4303

**Interfaces (produced, used by A and B):**

```python
# contracts/types/approval.py   (as built on main)
Risk = Literal["low", "medium", "high"]
ApprovalDecision = Literal["once", "always", "deny"]

@dataclass(frozen=True)
class ApprovalRequest:
    tool: str; title: str; detail: str            # detail is never truncated
    reasons: tuple[str, ...]; risk: Risk
    offers_always: bool; requires_owner_auth: bool

ApprovalRequester = Callable[[ApprovalRequest], Awaitable[ApprovalDecision]]

@dataclass(frozen=True)
class PermissionClass:
    action_class: str = "default"; required: bool = True
def grant_key(tool: str, permission: PermissionClass) -> str  # "tool" or "tool:class"

# contracts/ports/approval.py
class ApprovalPort(Protocol):
    def requester(self, *, client: Any, request_id: str) -> ApprovalRequester: ...
class PermissionClassifier(Protocol):
    def classify(self, tool: str, request: Mapping[str, Any]) -> PermissionClass: ...
```

**How a tool gets approval (as built):**
- The orchestrator exposes `PromptOrchestrator.approval_requester(client=..., request_id=...) -> ApprovalRequester | None`. A tool's request-scoped context (the same pattern as `ScreenToolContext` in `contracts/types/tool_context.py`) carries that requester. The tool does `decision = await request_approval(ApprovalRequest(...))`.
- Per-action `request_permission` classes: register one rule per tool in `main.py` with `permission_classifier.register("files", lambda req: PermissionClass(...))`. `req` is the `request_permission` call's arguments (`tool`, `action`, `resource`, …). Rules that raise fail closed.
- The wiring is built by `composition.build_approval_wiring(...)`.

**Wire format (as built; it reuses the existing messages):**
- Backend → app: a `tool_call` notification with `status: "pending"`, `name` set to the tool, and `arguments` set to `{approval_id: "approval-<uuid>", title, detail, reasons, risk, offers_always, requires_owner_auth}`.
- App → backend: `tool.confirm {request_id: <approval_id>, approved, decision: "once"|"always"|"deny", owner_authenticated}`.
- An older app that sends only `approved` gets `once`/`deny`.
- The app recognises approvals with `ToolCall.isApprovalRequest` (in `Message.swift`).

The adapter returns `"deny"` in these cases: a timeout (60 s, the existing `confirmation_timeout_seconds`), a disconnect, `decision="always"` when `offers_always` is false, or `requires_owner_auth` without `owner_authenticated: true`.

**Per-action grants (also in T0, because both lanes need them).**
- `orchestrator.py` `_session_permission_grants` keys become `(tool, action_class: str)`. A tool reports its action class through a new optional plugin method `action_class(arguments) -> str`. The default is `"default"`, which gives the same behaviour as today for tools without it.
- A tool may also implement `skips_permission(arguments) -> bool`, so `files` find/read/info and read-only `shell` can skip `request_permission`.
- Tests:
  - `test_grant_for_read_class_does_not_cover_apply_class`
  - `test_skips_permission_honoured`
  - `test_tools_without_action_class_unchanged`

- [ ] **Step 1: Failing tests** in `tests/unit/test_approval_contract.py`, plus the three grant tests above in `tests/unit/test_permission_grants.py`:
  - `test_request_is_frozen_and_detail_untruncated`
  - `test_ipc_port_round_trip_once`
  - `test_timeout_denies`
  - `test_always_refused_when_not_offered`
  - `test_owner_auth_required_without_auth_denies`
  - `test_late_response_after_timeout_ignored`

  Use a fake outbox like the one in `tests/unit/test_cu_live_ipc.py`.
- [ ] **Step 2:** Run `poetry run pytest tests/unit/test_approval_contract.py -q`. Expected: FAIL (import error).
- [ ] **Step 3:** Implement the types, the port and `IPCApprovalPort(outbox, pending, timeout_s=60.0)`. Wire it in `main.py` and the response handler. Swift: decode the request, show the existing alert with title, detail and reasons, and send `once` or `deny`.
- [ ] **Step 4:**
  - Run `poetry run pytest tests/unit/test_approval_contract.py tests/unit/test_architecture_rules.py -q`. Expected: PASS.
  - Run `swift build --package-path ui`. Expected: success.
- [ ] **Step 5:** Commit, merge `feat/approval-contract` to `main`, push. Record the merge hash in the Codex instructions (`<T0_HASH>`).

---

## Lane A — Claude

### Branch `lane-a/cu-speed`

#### Task A1: Thinking follows the deep-think toggle

**Files:**
- Modify:
  - `agent_host/computer_use/reasoner.py` (`AgentModelClient`, `Reasoner.__init__`, `next_action`)
  - `agent_host/gemini_client.py` (`agent_step_generate` around line 546, a new `_build_agent_thinking_config`)
  - `agent_host/core/handlers/infrastructure.py` (`run_computer_session` around line 991)
  - the orchestrator `computer_use` interception, which passes the chat request's `deep_think`
- Test: `tests/unit/test_cu_reasoner.py`, `tests/unit/test_gemini_agent_thinking.py` (new)

**Interfaces:**
- `AgentModelClient.agent_step_generate(contents, *, tools, system_instruction, model, deep_think: bool = False)`
- `Reasoner(client, model, *, deep_think: bool = False)`
- `run_computer_session(..., deep_think: bool = False)`

- [ ] Failing tests:
  - `test_reasoner_passes_deep_think_to_client`: a fake client records `deep_think`.
  - `test_agent_thinking_low_when_off_gemini3`: `thinking_level == LOW` for `gemini-3.x`.
  - `test_agent_thinking_high_when_on`: reuses `_build_thinking_config`.
  - `test_agent_thinking_small_budget_when_off_gemini25`: budget 1024.
  - `test_run_computer_session_forwards_deep_think`.
- [ ] Run them. Expected: FAIL.
- [ ] Implement. When off: Gemini ≥3 uses level from env `AI_AGENT_CU_THINKING_LEVEL` (default `"low"`); 2.5 uses `AI_AGENT_CU_THINKING_BUDGET` (default 1024). Other models get no config.
- [ ] Run the tests and `tests/unit/test_cu*.py`. Expected: PASS.
- [ ] Commit.

#### Task A2: Image-less perceives for pre-check and observe

**Files:**
- Modify:
  - `agent_host/computer_use/ports.py` (`ScreenSource.perceive`)
  - `agent_host/computer_use/live_ipc.py:220` (`IPCScreenSource.perceive`)
  - `agent_host/computer_use/live_session.py` (the pre-check perceive around line 1397, the `observe` polls around 977–991, and a full re-perceive after a pre-check failure)
  - `tests/unit/cu_live_fakes.py`
  - Swift `Services/ComputerUse/ComputerUseAgent.swift:449`, `Services/ComputerUse/Live/ScreenStateProvider.swift:129`
  - `docs/computer-use-live-protocol.md` and fixtures
- Test: `tests/unit/test_cu_flow_efficiency.py`; Swift `ScreenStateProviderTests.swift`

**Interfaces:**
- `ScreenSource.perceive(*, want_image: bool = True) -> ScreenState`
- Wire: `perceive {op_id, max_elements, want_image}`, where a missing `want_image` means `true`.
- Swift: `capture(opId:maxElements:wantImage:)`. When `wantImage` is false it returns `screenshot_png_b64: ""` and skips capture and encoding, but **still runs the secure scan and AX map**.

- [ ] Failing tests:
  - `test_precheck_requests_no_image`
  - `test_observe_polls_request_no_image_final_has_image`
  - `test_failed_precheck_takes_one_full_perceive_before_replan`
  - `test_image_capture_count_drops` (the four-chunk read scenario: image captures ≤ the old count − 2)
  - Swift: `capturesNoScreenshotWhenNotWanted`, `secureScanStillRunsWithoutImage`
- [ ] Implement, then run the Python suite and `swift test --filter "ScreenState|ComputerUseAgent"`. Expected: PASS.
- [ ] Commit.

#### Task A3: JPEG screenshots at 1440 px and the true scale in the prompt

**Files:**
- Modify:
  - Swift `ScreenStateProvider.swift` around lines 137–183 and 245 (JPEG encode at quality 0.8), and `ScreenCaptureService.swift:132` (`maxLongEdge` 1440 for live capture)
  - `agent_host/computer_use/screen_state.py` (new field), `reasoner.py` (`_png_bytes` around line 441 becomes `_image_bytes`, plus `_header_text`)
  - the protocol doc and fixtures
- Test: `tests/unit/test_cu_reasoner.py`, `tests/unit/test_cu_screen_state.py`; Swift `ScreenStateProviderTests`

**Interfaces:**
- Wire: a new `screenshot_mime: "image/jpeg" | "image/png"` (missing means png). The field name `screenshot_png_b64` stays for compatibility and is documented as "image b64".
- `ScreenState.screenshot_mime: str = "image/png"`
- `reasoner.image_size(data: bytes, mime: str) -> tuple[int, int]` reads the PNG IHDR or the JPEG SOF0/SOF2 marker and raises `ValueError` on anything else.
- The header line becomes: `Screenshot is {w_px} x {h_px} pixels for {w_pt} x {h_pt} points (pixels = points x {w_px / w_pt:.3g}). Give x/y in points.`

- [ ] Failing tests:
  - `test_image_size_png_and_jpeg`
  - `test_image_size_rejects_garbage`
  - `test_header_uses_real_image_ratio` (a 1440 px image on a 1470 pt screen shows `x 0.98`)
  - `test_jpeg_sent_with_jpeg_mime`
  - `test_bad_mime_rejected_by_parser`
  - Swift: `encodesJPEGWithinLongEdge`
- [ ] Implement, run, commit.

#### Task A4: Use multi-call replies

**Files:**
- Modify: `reasoner.py` (`parse_reply` around line 470, `next_action`), `live_session.py` (the reply handling around lines 830–870)
- Test: `tests/unit/test_cu_reasoner.py`, `tests/unit/test_cu_live_session.py`

**Interfaces:**

```python
@dataclass(frozen=True)
class TurnPlan:
    notes: tuple[PlannedAction, ...]   # set_plan / remember / recall / complete_step, in order
    action: PlannedAction | None       # first non-notebook action, or None
    dropped: tuple[str, ...]           # names of later actions ignored
```

`Reasoner.next_action` returns `TurnPlan | InvalidTurn`. An `InvalidTurn` is returned only when no call validates.

- [ ] Failing tests:
  - `test_notes_then_action_both_applied`
  - `test_second_real_action_dropped_with_history_note`
  - `test_invalid_extra_call_does_not_discard_valid_action`
  - `test_action_still_goes_through_guard_and_precheck`
  - `test_multi_call_counter_in_end_metrics`
- [ ] Implement, run, commit.

#### Task A5: Settle re-read before "no visible effect"

**Files:**
- Modify: `live_session.py` (the post-check around line 1690), `types.py` (`SessionPolicy.settle_ms: int = 300`)
- Test: `tests/unit/test_cu_live_session.py`

**Behaviour:** after `click`, `double_click`, `key` or `navigate`, if the post-check fingerprint is unchanged:
1. sleep `settle_ms`;
2. call `perceive(want_image=False)`;
3. if it changed, take a full perceive and treat the action as effective;
4. otherwise keep the existing "no visible effect" path.

This happens at most once per action.

- [ ] Failing tests:
  - `test_late_change_counts_as_effect`
  - `test_no_change_still_reports_no_effect`
  - `test_settle_once_per_action`
  - `test_settle_not_counted_as_owner_wait`
- [ ] Implement, run, commit.

#### Task A6: Batched form typing in routines

**Files:**
- Modify: `agent_host/computer_use/action_plan.py:6`, the routine validation in `actions.py` (the `sequence` checker), and the `sequence` declaration (`action` enum)
- Test: `tests/unit/test_cu_long_task_features.py`

**Rule:** `type_text` is allowed in a routine only when all of these hold:
- the resolved target is not secure;
- the text contains no `\n`, `\r` or `\t`;
- the mode is `insert` or `replace_all`.

Every step still gets the guard, the permission check, the pre-check and audit-before-act (already per-step).

- [ ] Failing tests:
  - `test_routine_types_into_two_fields`
  - `test_routine_rejects_secure_field`
  - `test_routine_rejects_newline_or_tab`
  - `test_routine_type_step_still_guarded`
- [ ] Implement, run, commit.

#### Task A7: Smaller, cache-friendly prompt

**Files:**
- Modify: `screen_state.py` (`to_model_text`, which gains prioritization), `reasoner.py` (`build_contents`)
- Test: `tests/unit/test_cu_screen_state.py`, `test_cu_reasoner.py`

**Interfaces:** `to_model_text(limit: int = 200, *, prioritize: bool = True)`. Prioritization order:
1. focused elements;
2. elements with actions or text roles that are inside the window frame;
3. others in tree order.

Ids are unchanged, and the truncation marker is shown when the list is cut. The pre-check and guard keep using `state.elements` (the full map). In `build_contents`, put the stable parts (task, then notebook context) before the volatile parts (history, screen) so Gemini's implicit prefix caching applies. There is **no** explicit CachedContent.

- [ ] Failing tests:
  - `test_focused_and_actionable_kept_under_limit`
  - `test_guard_still_sees_unlisted_element`
  - `test_contents_stable_prefix_order`
- [ ] Implement, run, commit.

#### Task A8: History keeps meaning, no pointless re-perceive

**Files:**
- Modify: `reasoner.py` (`_history_text` around line 385), `live_session.py` (the invalid-reply path around line 866, and cycle and refusal notices around line 803)
- Test: `tests/unit/test_cu_reasoner.py`, `test_cu_live_session.py`

**Behaviour:**
- History lines show the target's role and label, from the action's `expect_role`/`expect_label`.
- Consecutive invalid replies or notices fold into one line with a count, so they don't fill the 25-item window.
- An invalid reply reuses the current state instead of perceiving again.

- [ ] Failing tests:
  - `test_history_shows_target_role_label`
  - `test_repeated_invalid_folded`
  - `test_invalid_reply_does_not_reperceive`
- [ ] Implement, run, commit.

#### Task A9: Honest done check

**Files:**
- Modify: `live_session.py` (`_finish`), `task_memory.py`
- Test: `tests/unit/test_cu_task_memory.py`, `test_cu_live_session.py`

**Behaviour:** `done` returns `ok=True` only when:
- the summary evidence is an exact substring of a non-secure element's label or value on a fresh final perceive (this already exists; keep it), **and**
- if a plan was set, every step is `complete`. Each step is verified when `complete_step` ran (existing check), not re-checked on the final screen, so multi-app tasks can finish.

Otherwise it returns `ok=False` with output `"Not finished: <remaining step titles>"` and `verified="partial"`.

- [ ] Failing tests:
  - `test_done_with_open_plan_steps_is_partial`
  - `test_done_all_steps_complete_ok`
  - `test_done_without_plan_uses_evidence_only`
- [ ] Implement, run, commit.

#### Task A10: Owner-away notification at guard cards

**Files:**
- Create: `ui/AIAgentUI/Services/ComputerUse/Live/GuardNotifier.swift`
- Modify: `LiveSessionGlue.swift` (it calls the notifier when `ui.guard` arrives)
- Test: `ui/Tests/AIAgentUITests/ComputerUseTests/GuardNotifierTests.swift`

**Interfaces:** `GuardNotifier(post: (title: String, body: String, sound: Bool) -> Void, isOwnerAway: () -> Bool)`.

It posts when the app isn't frontmost **or** there has been no owner input for 30 s. The body is the card's category title only; credential, shell and secure cards say "Approval needed" with no detail. The sound is on. Clicking the notification brings the overlay forward. Approval still needs the real click (unchanged).

- [ ] Failing tests:
  - `postsWhenAway`
  - `silentWhenPresent`
  - `credentialCardBodyHasNoDetail`
  - `onePostPerCard`
- [ ] Implement with `UNUserNotificationCenter`. Authorization is already requested in `PermissionsManager+Stub.swift:247`. Run and commit.

#### Task A11: Lane A efficiency evidence

- [ ] Add `test_step_cost_before_after` to `tests/scenarios/test_cu_benchmark.py` (it runs the real session on the benchmark's send task, so it lives with the benchmark, not in `tests/unit`): the same fake 6-step task, asserting fewer image captures and fewer model calls than the recorded baseline numbers. Save its JSON output to `docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/evidence/cu-efficiency.json`.
- [ ] Run the full set: `poetry run pytest tests/unit/test_cu*.py tests/unit/test_computer_use*.py tests/integration/test_cu_live_e2e.py tests/unit/test_architecture_rules.py -q`. Expected: all pass.
- [ ] Commit.

### Branch `lane-a/shell` (from `lane-a/cu-speed`)

#### Task S1: Command classifier, redaction and output cap (pure Python)

**Files:**
- Create: `agent_host/adapters/tools/shell/{__init__,classifier,redact,output}.py`, `tests/unit/test_shell_classifier.py`, `tests/unit/test_shell_redact.py`, `tests/fixtures/shell/secrets.json` (shared with Swift)

**Interfaces:**

```python
@dataclass(frozen=True)
class CommandAssessment:
    read_only: bool
    reasons: tuple[str, ...]        # human text shown on the card
    network: bool
    sudo: bool
    outside_writes: tuple[str, ...] # absolute paths outside allowed roots
    refusal: str | None             # interactive/full-screen/password programs → message
    confident: bool                 # False ⇒ treated as risky

def classify(command: str, *, cwd: Path, allowed_roots: Sequence[Path], home: Path) -> CommandAssessment
def redact(text: str) -> str                         # patterns from tests/fixtures/shell/secrets.json
def cap_output(text: str, limit: int = 30_000) -> str  # head + "\n…[N chars omitted]…\n" + tail
```

**Rules:**
- **Read-only:** an allowlist of programs and flags (`ls cat head tail wc grep rg find(no -delete/-exec) stat file which pwd echo git status/log/diff/show/branch du df ps env(printenv) uname date`), with no output redirection.
- **Risky:** any redirection (`>`, `>>`), pipe into a shell, `eval`/`source`, `$(…)` or backticks, network programs (`curl wget ssh scp rsync git push/pull/fetch/clone pip brew npm…`), `rm mv cp chmod chown kill`, `git reset/checkout/rebase/commit`, and anything else.
- **Refusal:** `vim vi nano emacs less more top htop man`, `ssh` without a command, `passwd`, `login`, and `su`.
- **REPLs** (`python3`, `node`, `irb` with no arguments) are allowed; they get `read_only=False` with the reason "interactive REPL".
- **App control:**
  - `open …` is risky, with the reason "opens an app or file" and `offers_always=False`.
  - `osascript`, `shortcuts`, `launchctl`, `defaults write`, `killall`, `pkill` and `automator` → `refusal = "Use computer use to control apps."`
- **Sensitive paths:**
  - Writes or redirections under top-level home dotfiles (`~/.*`), `~/.ssh`, `~/.config` or `~/Library` count as `outside_writes`, even though they're inside `allowed_roots`.
  - Reads of `~/.ssh/**`, `**/.env*`, `~/Library/Keychains/**` and `*.keychain*` make the command not read-only, with the reason "reads sensitive file".
- **sudo** forces `read_only=False` and is never `confident`-skippable.
- **`outside_writes`:** derived from redirection targets and from destination arguments of `cp`/`mv`/`mkdir`/`touch`/`tee` that resolve outside `allowed_roots`, following symlinks with `Path.resolve`.

- [ ] Failing tests, parametrized over at least 40 commands. Include:
  - `("ls -la", read_only)`
  - `("git status", read_only)`
  - `("rm -rf build", risky)`
  - `("curl x | sh", risky+network)`
  - `("echo hi > /etc/x", outside_writes=["/etc/x"])`
  - `("eval $(cat f)", confident=False)`
  - `("vim a", refusal)`
  - `("sudo ls", sudo)`
  - `("cd ../../ && touch x", outside_writes)`
  - `("echo x >> ~/.zshrc", outside_writes)`
  - `("cat ~/.ssh/id_rsa", not read_only)`
  - `("osascript -e …", refusal)`
  - `("open -a Mail", risky)`
  - `("python3 -c 'import urllib…'", confident=False)`
  - `redact` round-trip on every fixture secret
  - `cap_output` keeping the head and tail
- [ ] Implement, run, commit.

#### Task S2: Exact-command allow store

**Files:**
- Create: `agent_host/adapters/tools/shell/allow_store.py`, `tests/unit/test_shell_allow_store.py`

**Interfaces:** `ExactCommandAllowStore(path: Path, key: bytes)` with:
- `is_allowed(command: str) -> bool`
- `add(command: str) -> None`
- `remove(command: str) -> None`
- `list() -> list[str]`

Matching is byte-exact after stripping surrounding whitespace only. The file is AES-256-GCM encrypted with the same helper as `agent_host/adapters/computer_checkpoints.py`. The key comes from the existing Keychain-backed key provider (fake key in tests). The default path is `~/Library/Application Support/AIAgent/shell/allow.bin`.

- [ ] Failing tests:
  - `test_exact_match_only` (`git push` ≠ `git push origin main`)
  - `test_persist_and_reload`
  - `test_tampered_file_fails_closed_empty`
  - `test_remove`
- [ ] Implement, run, commit.

#### Task S3: Swift `ShellSession` (PTY bash, sandbox, kill, caps, jobs)

**Files:**
- Create: `ui/AIAgentUI/Services/Shell/{ShellSession,SandboxProfile,BackgroundJobs,ShellRedactor}.swift`, `ui/Tests/AIAgentUITests/ShellTests/*.swift`
- Reuse: the disclaimed spawn and `GroupKiller` from `Services/ComputerUse/Live/ShellApprovalLatch.swift:95-268` (extract the shared spawn helper into `Services/Shell/DisclaimedSpawn.swift`)

**Interfaces:**

```swift
struct ShellRunRequest { let runId: String; let command: String; let timeout: TimeInterval
                         let extraWritePaths: [URL]; let allowNetwork: Bool; let background: Bool }
struct ShellRunResult  { let exitCode: Int32?; let durationMs: Int; let cwd: String
                         let timedOut: Bool; let stopped: Bool; let refused: String?; let truncatedBytes: Int }
actor ShellSession {
  init(sessionId: String, allowedRoots: [URL], home: URL, path: String)
  func run(_ r: ShellRunRequest, onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult
  func stop(runId: String) async
  func terminate() async          // kills foreground + all background jobs
}
enum SandboxProfile { static func make(writeRoots: [URL], deniedWrites: [URL],
                                       extraWritePaths: [URL], allowNetwork: Bool) -> String }
```

**Behaviour:**
- **The shell:** one `/bin/bash --noprofile --norc` on a PTY, spawned disclaimed in its own process group, under `sandbox-exec -p <profile>`.
  - The profile allows all reads.
  - It allows writes only to `writeRoots` + `extraWritePaths` + `$TMPDIR` + `/dev/null`/`/dev/tty`, then **denies** `deniedWrites`, which wins over the allow rules. The defaults are home dotfiles, `~/.ssh`, `~/.config` and `~/Library`; `extraWritePaths` may re-allow specific approved paths.
  - Network is denied unless `allowNetwork`.
  - Changing `extraWritePaths` or `allowNetwork` restarts the sandboxed shell for that one run, then restores the default. cwd and exported variables are carried over by re-exporting a snapshot.
  - A failure with `Operation not permitted` under Desktop, Documents, Downloads or `~/Library/Mobile Documents` adds a TCC hint to the result.
- **Environment:** `PATH`, `HOME`, `TMPDIR`, `LANG`, `TERM=dumb` only.
- **Framing:** each run writes `command; printf '\n__AIA_END_<runId>_%d__\n' $?`, and the end marker is parsed.
- **Output:** capped at 1 MB per run to the UI. Output past the cap is counted in `truncatedBytes`.
- **Timeout:** SIGTERM to the group, then SIGKILL after 2 s, then a fresh shell restored to the same cwd.
- **Prompts:** a password or interactive prompt detected in the output (`/(?i)password[^\n]*:\s*$/`, `[y/N]`) stops the run with `refused: "Interactive prompt detected"`.
- **Redaction:** `ShellRedactor` masks the display output using the shared `tests/fixtures/shell/secrets.json` patterns (bundled as a resource).
- **Background jobs:** `background` runs `command &` and records its pid in `BackgroundJobs`.

- [ ] Failing Swift tests:
  - `persistsCwdAndExports`
  - `exitCodeParsed`
  - `writeOutsideRootsDeniedBySandbox`
  - `writeToDeniedDotfileBlockedInsideRoot`
  - `networkDeniedByDefault` (connect to `127.0.0.1` on a test listener fails)
  - `networkAllowedWhenApproved`
  - `extraWritePathAllowsOnlyThatPath`
  - `timeoutKillsGroupAndSessionRecovers`
  - `infiniteOutputCapped`
  - `passwordPromptStopsRun`
  - `backgroundJobListedAndKilledOnTerminate`
  - `secretsMaskedForDisplay`

  Real `/bin/bash` in a temp dir is fine: it's hermetic and has no network.
- [ ] Run `swift test --package-path ui --scratch-path .build/lane-a --filter Shell`. Expected: PASS.
- [ ] Commit.

#### Task S4: Backend `shell` tool and the shell IPC

**Files:**
- Create: `agent_host/adapters/tools/shell/{plugin,session_client}.py`, `schemas/shell.json`, `docs/shell-protocol.md`, `tests/unit/test_shell_tool.py`
- Swift: `Services/Shell/ShellIPCHandler.swift`
- Modify:
  - `composition.py` (register the plugin)
  - `main.py` (route `shell.output`/`shell.done`; add `shell` to `plan_mode_allowed_tools`)
  - `system_prompt.py` (one routing entry)
  - `TierResolver.swift`, `IPCClient.swift`

**Interfaces:**
- **Schema:** `{action: "run"|"jobs"|"stop", command?: string(1..8000), timeout_s?: int 1..1800 (default 120), background?: bool, job_id?: string}`. Security tier T2; the tier is raised per call by the assessment.
- **Wire:**
  - backend → app: `shell.run {run_id, session_id, command, timeout_s, extra_write_paths, allow_network, background}`, `shell.stop {run_id}`, `shell.end {session_id}`
  - `allow_network` is true only when the approved assessment has `network=True`. sudo commands are sent as `sudo -k <rest>`, so the credential cache never applies.
  - `action_class` is `"read_only"` or `"risky"` (T0 grants). `skips_permission` is true for read-only + confident.
  - app → backend: `shell.output {run_id, text}`, `shell.done {run_id, exit_code, duration_ms, cwd, timed_out, stopped, refused, truncated_bytes}`

**Flow for each `run`:**
1. `classify`; refusal → error result.
2. Plan Mode → only `read_only` is allowed.
3. Approval: `read_only` and `confident` → no card. Exact allow-store hit → no card, *except* sudo and outside-writes, which always ask. Otherwise → `ApprovalPort.request(ApprovalRequest(tool="shell", title="Run command", detail=command, reasons=…, risk=…, offers_always=not (sudo or outside_writes), requires_owner_auth=sudo or bool(outside_writes)))`.
4. `timeout_s > 120` adds the reason "runs up to N min" and requires approval.
5. Audit (before the run): `{type: "shell", command_sha256, decision, read_only, network, sudo, outside_writes}`, then after: `{exit_code, duration_ms}`. Output and the command text are not logged; the hash is.
6. Send `shell.run`, collect the output, and `redact` + `cap_output` it for the model.
7. The result to the model is `{exit_code, duration_ms, cwd, output, timed_out, stopped}`.
8. When the chat session ends, send `shell.end`.

**sudo:** if `/etc/pam.d/sudo_local` lacks `pam_tid.so` (the app reports `sudo_touch_id: bool` in `hello`), refuse sudo with setup instructions.

- [ ] Failing tests:
  - `test_read_only_runs_without_card`
  - `test_risky_asks_once`
  - `test_always_stores_exact`
  - `test_sudo_requires_owner_auth_and_never_always`
  - `test_outside_write_requires_owner_auth_and_passes_paths`
  - `test_plan_mode_blocks_risky`
  - `test_refusal_message`
  - `test_output_redacted_and_capped_for_model`
  - `test_audit_has_hash_not_text`
  - `test_session_end_sent`
  - `test_sudo_refused_without_pam_tid`
  - `test_every_sudo_cards_with_touch_id_and_k_flag` (two sudo runs in a row → two cards)
  - `test_allow_store_hit_never_skips_sudo_open_or_outside_write`
  - `test_network_flag_only_when_approved_network`
- [ ] Implement, run, commit.

#### Task S5: Inline approval cards in chat (replacing the T0 alert)

**Files:**
- Create: `ui/AIAgentUI/Views/Approval/ApprovalCardView.swift`, `ui/Tests/AIAgentUITests/ApprovalTests/ApprovalCardModelTests.swift`
- Modify: `MessageListView.swift` (render the card inline), `AppState.swift` (remove the T0 alert path), `Views/Settings/ToolAllowlistSettingsView.swift` (list and revoke the exact shell commands via `shell.allow_list`/`shell.allow_remove`)

**Behaviour:**
- The card shows the title, the full `detail` (scrollable, monospaced) and the reasons.
- Allow once, Always allow (only when `offers_always`) and Deny have equal visual weight.
- With `requires_owner_auth`, Allow runs `LAOwnerAuthenticator` and sends `owner_authenticated: true` only on success.
- Keyboard can't approve, matching computer-use policy for high risk. Medium and low cards accept a click.
- Exact-match "always" shows the note "Remembers this exact command only".
- A sudo refusal caused by missing Touch ID for sudo shows a one-time setup sheet. The sheet explains the exact `sudo_local` line and has a button that opens Terminal with the command pre-typed for the owner to run. The app never edits `/etc` itself.

- [ ] Failing tests:
  - `alwaysHiddenWhenNotOffered`
  - `ownerAuthFailureSendsDeny`
  - `detailNeverTruncated`
  - `responseSentOnce`
- [ ] Implement, run, commit.

#### Task S6: Terminal drawer

**Files:**
- Create: `ui/AIAgentUI/Views/Shell/TerminalDrawerView.swift`, `ui/AIAgentUI/State/ShellState.swift`, and tests
- Modify: `MainContentAreaView.swift` (drawer placement)

**Behaviour:**
- A bottom drawer that opens when a run starts and can be collapsed.
- Each run shows the command, streaming redacted output, the exit status and duration, and Stop.
- A background jobs list with Stop.
- History is collapsed by default.
- Respects Reduced Motion.
- `ShellState` is its own `ObservableObject`, kept separate from `ChatState` per `CLAUDE.md`.

- [ ] Failing tests:
  - `appendsStreamingChunksInOrder`
  - `stopSendsShellStop`
  - `drawerOpensOnRunStart`
- [ ] Implement, run, commit.

#### Task S7: Computer-use `run_shell` uses `ShellSession` and captures output

**Files:**
- Modify:
  - `Services/ComputerUse/Live/LiveActionExecutor.swift:551-561` (use `ShellSession` with this computer-use session's id, not `ShellRunner`)
  - `agent_host/computer_use/ports.py` (`ActResult.output: str = ""`)
  - `live_session.py` (put the redacted, capped output, at most 4000 characters, into the history note)
  - the protocol doc
- Test: `LiveActionExecutorTests.swift`, `tests/unit/test_cu_live_session.py`

**Unchanged:** the SHELL guard category, Touch ID on **every** computer-use shell command, the exact-bytes `ShellApprovalLatch`, and the 60 s cap.

- [ ] Failing tests:
  - `runShellReturnsOutput`
  - `runShellStillRequiresLatch`
  - `test_run_shell_output_in_history_redacted`
- [ ] Implement, run, commit. Then run the full Lane A suites (Python and `swift test --filter "ComputerUse|Shell|Approval"`).

---

## Lane B — Codex

### Branch `lane-b/removals` (from `main` at `<T0_HASH>`)

#### Task B1: Remove `generate_image`

**Files:** delete `agent_host/adapters/tools/generate_image/`, `schemas/generate_image.json`, and `tests/unit/test_gemini_image_generation.py`. Also delete or modify:
- `gemini_client.py:809-900` (`resolve_image_model`, `generate_image`)
- `adapters/llm/gemini_adapter.py:120`, `contracts/ports/llm_provider.py:52`
- `config.py` (the image fields: lines 51, 97–125, 152, 168, 235–290, 365–372)
- `main.py:445-450`, `composition.py` (`_build_async_plugins`)
- `response_formatter.py:567,737`, `ImageToolContext`, `tools/registry.py`
- Swift `ToolResultFormatter.swift:40,324` and `AppState.swift:4329`
- the mentions in tests: `test_langchain_*`, `test_schema_security_tier`, `test_adapters`, `test_ipc_runtime`, `test_error_boundaries`, `test_main_tool_output_hardening`, `ToolResultFormatterTests.swift`

Keep the `note-image://` rendering in `NoteMarkdownRenderer.swift`/`Note.swift` **only if** something other than `generate_image` writes those markers (grep for it). Otherwise remove it too.

- [ ] Add a failing test `tests/unit/test_tool_catalog.py::test_generate_image_absent`: the tool is not in `SchemaValidator(...).get_all_tools_for_gemini()` or in the composed executor.
- [ ] Remove the code and fix the references until `poetry run pytest -q` and `swift build --package-path ui --scratch-path .build/lane-b` pass.
- [ ] Commit.

#### Task B2: Remove `planner` and `unified-planning` (Plan Mode minimal change)

**Files:** delete `agent_host/adapters/tools/planner/`, `schemas/planner.json`, `agent_host/planning/unified_planner.py` and its tests. Also modify:
- `pyproject.toml`/`poetry.lock` (`poetry remove unified-planning`)
- `composition.py:34`, `main.py:1181`, `orchestrator.py` (lines 838–912 bootstrap, 991–996 and 1325 nudges)
- `adapters/modes/plan/state_machine.py:33,326,1194,1312`, `adapters/modes/plan/prompts.py:31-51`
- `tests/unit/test_test_isolation.py:62-72`, `tests/conftest.py:113-114`
- `CLAUDE.md` and `AGENTS.md` (the pin lines)

Remove `.ai-agent-security/unified_planning_hash_store.json`. `plan_ops` loses its engine dependency; it is replaced in B6 anyway. Plan Mode keeps its clarify → discover → plan → approve → apply states, minus the planner call. **Don't redesign Plan Mode.**

- [ ] Add a failing test `test_tool_catalog.py::test_planner_absent_and_plan_mode_starts`: a Plan Mode request reaches the discovery state with no planner call (use the existing plan-mode test fakes).
- [ ] Remove the code, fix the references, and run the full `poetry run pytest -q`. Expected: green except for documented failures that were already there.
- [ ] Commit.

#### Task B3: Remove the LangGraph chat path

**Context:** the app runs the legacy orchestrator; `use_langgraph` defaults to false (`config.py:132,333`) and is unset in `.env`.

**Files:** delete `agent_host/adapters/langchain/`, the `use_langgraph`/`langgraph_*` config, `main.py:582` branching, and the `tests/unit/test_langchain_*`, `test_agent_graph_*` and `tests/integration/test_graph_*` tests.

Before deleting, check whether `graph/tool_pipeline.py:188-196` (passing `scope`/`save_progress`/`resume_id` to the computer-use launcher) has an equivalent in the legacy orchestrator's `computer_use` interception. If not, add it there first, with a test in `tests/unit/test_computer_use_task_approval.py` (`test_legacy_path_forwards_scope_save_progress_resume`).

Remove the `langchain*`/`langgraph*` dependencies from `pyproject.toml` if nothing else imports them.

- [ ] Write the failing legacy-forwarding test (if needed), make it pass, then delete.
- [ ] Run the full `pytest -q` and `test_architecture_rules.py`. Expected: green.
- [ ] Commit.

### Branch `lane-b/files` (from `lane-b/removals`)

#### Task B4: `files` find (Spotlight and the scanner together)

**Files:**
- Create: `agent_host/adapters/tools/files/{__init__,plugin,find,spotlight,rank}.py`, `schemas/files.json`, `tests/unit/test_files_find.py`
- Reuse: the scanner engine from `agent_host/adapters/tools/search_files/` (move what's needed into `files/scan.py`) and `_path_security.py`

**Interfaces:**
- **Schema** (the whole tool; B5 and B6 add actions): `{action: "find"|"read"|"info"|"create_folder"|"rename"|"copy"|"propose"|"apply"|"undo", ...}`. Tier T0 for find/read/info, T1 for direct changes, T3 for apply.
- `find`: `{query, extensions?, folder_hint?, modified_after?, limit?=20, include_hidden?=false}`
- `SpotlightPort` in contracts: `async def query(text: str, roots: Sequence[Path], limit: int) -> list[Path]`. The adapter runs `mdfind -onlyin <root> <query>` with a 3 s timeout, wrapping errors in `AdapterError`.
- `find` runs Spotlight and the scanner **concurrently**, merges and dedupes by resolved path, filters through `_path_security`, then ranks: exact name > name prefix > content hit > fuzzy; within ties, recency, then closeness to `folder_hint`.
- Result rows: `{path, kind, size, modified, snippet?}`.

- [ ] Failing tests (fake `SpotlightPort` and a temp-dir scanner):
  - `test_merges_both_sources_deduped`
  - `test_spotlight_failure_still_returns_scan_results_and_note`
  - `test_paths_outside_allowed_roots_dropped`
  - `test_rank_exact_name_first`
  - `test_compact_rows`
  - `test_concurrent_not_sequential` (both fakes sleep 0.2 s; total < 0.35 s)
- [ ] Implement, run, commit.

#### Task B5: `files` read (all types) and info

**Files:**
- Create: `agent_host/adapters/tools/files/read/{__init__,text,pdf,office,iwork,image_ocr,archive,fallback}.py`, `tests/unit/test_files_read.py`, `tests/fixtures/files/*` (small sample docx, xlsx, pptx, pdf, png with text, zip, pages)

**Interfaces:**
- `read`: `{path, page?, sheet?, byte_range?, max_chars?=40000}` returns `{kind, text, tables?, pages?, truncated, next?}`.
- `info`: `{path}` returns `{kind, size, created, modified, uti, spotlight: {...}}` (via `mdls -plist`).

**Readers:**
- text and code: encoding detection;
- PDF: the existing reader;
- docx/xlsx/pptx: `python-docx`/`openpyxl`/`python-pptx`, added with Poetry, tables kept as Markdown;
- iWork: unzip to `preview.pdf`/QuickLook, else `textutil -convert txt`;
- images: on-device Vision OCR via `pyobjc-framework-Vision` (`VNRecognizeTextRequest`, accurate level), added with Poetry;
- archives: `zipfile`/`tarfile` listing, and reading one named member;
- fallback: `textutil`, then `mdls` metadata.

**Size guard:** files over 200 MB return `info` plus "too large to read; use page/byte_range". Encrypted PDFs and zips return "password-protected".

- [ ] Failing tests:
  - one per type using the fixtures
  - `test_huge_file_returns_info_not_text`
  - `test_encrypted_pdf_message`
  - `test_binary_unknown_returns_metadata`
  - `test_paging_next_token`
  - `test_path_outside_roots_rejected`
- [ ] Implement, run, commit.

#### Task B6: `files` changes (direct small changes, propose/apply), and delete the old 5 plugins

**Files:**
- Create: `agent_host/adapters/tools/files/{changes,undo}.py`, `tests/unit/test_files_changes.py`
- Delete: the `search_files`, `read_document`, `plan_ops`, `apply_ops`, `create_directory` and `open_item` plugins and schemas (`open_item` moves to `shell`, so its only job is deletion here)
- Modify: `composition.py` (register `files`; remove the old ones), `main.py` (`destructive_tool_names`, `plan_mode_allowed_tools`: `files` find/read/info/propose), `adapters/modes/plan/{state_machine.py,prompts.py}` (the mandatory plan step becomes `files` `propose` instead of `plan_ops`; the states are unchanged), `system_prompt.py` (the `files` routing entry; remove the old entries), and the Swift name sites (`TierResolver.swift`, `ToolAllowlist.swift`, `ToolAllowlistSettingsView.swift`, Siri cards, `ToolResultFormatter.swift`, `IntentCopy.swift`, `FloatingSearchState.swift`, `Services/ToolDeclarations.swift` Mac paths only)

**Interfaces:**
- **Direct:** `create_folder {path}`, `rename {path, new_name}`, `copy {path, to}` → `{ok, undo_token}`. Each is a single item inside allowed roots.
- **`undo {undo_token}`:** reverses the last direct change (rename back; trash the created folder or copy). Tokens expire after 1 h.
- **`propose {ops: [{op: "move"|"rename"|"copy"|"delete", from, to?}]}`** returns `{plan_id, summary, diff_lines}`.
- **`apply {plan_id}`:** calls `ApprovalPort.request(ApprovalRequest(tool="files", title="Apply file changes", detail=<diff_lines joined>, reasons=…, risk="high" if any delete else "medium", offers_always=False, requires_owner_auth=False))`, then executes. Deletes go to the **Trash** (keep `apply_ops` semantics: conflict handling, `verify_after`, `stop_on_error`, idempotency).

- [ ] Failing tests:
  - `test_rename_direct_with_undo`
  - `test_create_folder_direct_with_undo`
  - `test_move_requires_propose_apply`
  - `test_bulk_rename_requires_propose`
  - `test_apply_denied_changes_nothing`
  - `test_delete_goes_to_trash`
  - `test_apply_idempotent`
  - `test_outside_roots_refused`
  - `test_old_tool_names_absent_from_catalog`
  - `test_plan_mode_plan_step_uses_files_propose`
  - `test_action_class_read_vs_apply` (uses T0's `action_class`/`skips_permission`)
- [ ] Implement, run the full `pytest -q` and `swift build`, commit.

### Branch `lane-b/browse-web` (from `lane-b/files`)

#### Task B7: Parallel engines with merged ranking

**Files:**
- Modify: `adapters/tools/browse_web/handler.py` (`_execute_search_query` around line 2484)
- Create: `adapters/tools/browse_web/search_merge.py`, `tests/unit/test_browse_search_merge.py`

**Behaviour:**
- Query DuckDuckGo, Brave and Google concurrently (the existing per-engine parsers, `asyncio.gather` with a per-engine timeout of 6 s).
- Merge by normalized URL. Score = sum of reciprocal ranks across engines, plus a domain-diversity penalty. Keep the top 10.
- Fetch the top 3 in parallel (existing).
- An engine failure is noted, not fatal.

- [ ] Failing tests (fake engine responses):
  - `test_runs_engines_concurrently`
  - `test_rrf_merge_prefers_agreement`
  - `test_one_engine_down_still_returns`
  - `test_dedupe_tracking_params`
- [ ] Implement, run, commit.

#### Task B8: Main-content extraction and compact output

**Files:**
- Modify: `adapters/tools/browse_web/content.py` (lines 339 and 436)
- Create: `tests/unit/test_browse_extract.py`, `tests/fixtures/web/*.html` (article, docs page, product page, forum thread)

**Behaviour:**
- Use `trafilatura` (Apache-2.0, pure Python) for main content, with the existing BeautifulSoup path as the fallback when trafilatura returns under 200 characters.
- Output: `{title, url, published?, text (≤12000 chars, cut at a paragraph boundary), tables (Markdown), links_of_interest (≤10)}`.
- Prompt-injection scanning stays.

- [ ] Failing tests:
  - `test_article_main_text_no_nav_boilerplate`
  - `test_tables_kept_as_markdown`
  - `test_cut_at_paragraph_boundary`
  - `test_injection_scan_still_runs`
- [ ] Implement, run, commit.

#### Task B9: Render JavaScript pages behind an SSRF-enforcing proxy

**Files:**
- Create: `adapters/tools/browse_web/render.py`, `adapters/tools/browse_web/ssrf_proxy.py`, `tests/unit/test_browse_render.py`
- Modify: `handler.py` (use the renderer when plain HTML has under 200 characters of text, or a `<noscript>`/SPA-root signature)

**Behaviour:**
- Playwright WebKit (`poetry add playwright`; the install step `poetry run playwright install webkit` is documented in `README`), launched headless with `proxy={"server": "http://127.0.0.1:<port>"}`.
- `ssrf_proxy.py` is a local asyncio HTTP/CONNECT proxy. Every request host is resolved through the existing `dns.py` DNS-over-HTTPS resolver and refused if private, loopback, link-local or metadata, using the same checks as `security.py`. It connects to the **vetted IP** to prevent rebinding, and caps body size and request count (≤60 per page).
- The render timeout is 15 s. Downloads are disabled, as are service workers and permissions.

- [ ] Failing tests (no network: a local test server on `127.0.0.1` serving a JS page, with the proxy configured to treat the test server's IP as public via an injected resolver):
  - `test_js_page_text_extracted`
  - `test_proxy_blocks_private_ip`
  - `test_proxy_blocks_redirect_to_metadata_ip`
  - `test_proxy_blocks_dns_rebind` (the resolver flips the IP)
  - `test_render_timeout`
  - `test_plain_html_skips_renderer`
- [ ] Implement, run the full `pytest -q`, commit. Write the handoff note (see the Codex instructions).

---

## I1 — Integration and live test (Claude, after both lanes finish)

- [ ] Read Lane B's handoff note. Run a fresh code review of each branch chain against the spec and `CLAUDE.md` invariants (`superpowers:requesting-code-review`). Fix or send back what it finds.
- [ ] Merge in this order with `--no-ff`: `lane-a/cu-speed`, `lane-a/shell`, `lane-b/removals`, `lane-b/files`, `lane-b/browse-web`. Resolve conflicts in the shared files (see "Shared files"). Remove `open_item` routing in favour of `shell`.
- [ ] Run the full verification:
  - `poetry run pytest -q`
  - `poetry run ruff check` on changed files
  - `poetry run mypy agent_host`
  - `swift test --package-path ui`
  - the protocol doc tests

  Record the results in `docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/evidence/`.
- [ ] Merge to `main`, push to `origin`, remove the lane worktrees.
- [ ] **Live test** (owner present): run the spec's Part 4 scenarios (Safari reading, shell, TextEdit, Safari → Notes) and record step timings and results in `evidence/live.md`.

---

## Codex instructions (copy everything below this line to Codex)

```text
You are implementing Lane B of an approved plan in the repo at
"/Users/muhammadabdullah/Developer/Personal AI Agent" (path has spaces — quote it).

READ FIRST, fully:
- CLAUDE.md and AGENTS.md (project rules and security invariants — non-negotiable)
- docs/superpowers/specs/2026-10-22-tools-shell-cu-speed-design.md (the design)
- docs/superpowers/plans/2026-10-22-tools-shell-cu-speed.md (this plan). Your tasks: B1–B9.
  Also read "Global Constraints", "Lanes, branches and worktrees", "Shared files"
  and "Review Focus".

WORKSPACE — do not work in the main checkout (another agent works in parallel):
  git -C "/Users/muhammadabdullah/Developer/Personal AI Agent" worktree add \
      ~/Developer/ai-agent-lane-b -b lane-b/removals <T0_HASH>
  cd ~/Developer/ai-agent-lane-b && poetry env use python3.13 && poetry install
If your sandbox blocks git writes or worktree creation, STOP and tell the owner exactly
which command needs approval. Do not work uncommitted in the main checkout.

BRANCHES (stacked; create each from the previous when its tasks are done):
  lane-b/removals   : B1 generate_image removal, B2 planner removal, B3 LangGraph removal
  lane-b/files      : B4 find, B5 read/info, B6 changes + delete old file tools
  lane-b/browse-web : B7 parallel search, B8 extraction, B9 JS rendering + SSRF proxy

RULES
- Do tasks in order. For each: write the failing tests named in the task, run them and see
  them fail, implement, run them green, run the wider suite named in the task, then commit
  (one commit per task, conventional message, end with a Co-Authored-By trailer for you).
- Only edit files your lane owns (see "Lane B owns"). In shared files, touch only your own
  tool's entries — no reordering/reformatting. Never edit agent_host/computer_use/**,
  ui/**/ComputerUse/**, ui/**/Shell/**, ui/**/Approval/**, or agent_host/adapters/tools/shell/**.
- Use the ApprovalPort/ApprovalRequest contract already on main (agent_host/contracts/
  types/approval.py, contracts/ports/approval.py) for files apply. Don't change it; if it
  is insufficient, write the gap in your handoff note.
- Never weaken a security invariant: path checks via _path_security.py, schema validation
  via tools/executor.py, SSRF protections, Trash-based deletion, audit log.
- Poetry only (no requirements.txt). Python 3.13. ruff line-length 100.
- Do NOT launch the app, do NOT use real Keychain entries, do NOT push, do NOT merge into
  main, do NOT delete or rewrite other branches.
- Swift builds: swift build --package-path ui --scratch-path .build/lane-b
- Tests: poetry run pytest -q (full) / poetry run pytest <file> -q (targeted);
  poetry run ruff check <changed files>; poetry run mypy agent_host.
- If a pre-existing test fails before your change, record it (name + first error line) and
  move on; don't "fix" unrelated code.

WHEN DONE (or blocked), leave everything committed on the branches and write
docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/lane-b-handoff.md on lane-b/browse-web:
- per task: status (done / partial / blocked), commit hash, tests added
- exact final test commands and their pass/fail counts (paste summary lines)
- any deviation from the plan and why
- anything Lane A or the integrator must know (shared-file edits, new deps, install steps
  like `poetry run playwright install webkit`)
Then stop. The integrator (Claude) reviews and merges.
```
