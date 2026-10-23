# Lane B (Codex) — Tool removals, `files` tool, better `browse_web`

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Codex: follow the "Codex instructions" section at the end instead of the sub-skill line.

**Goal:** Faster, more reliable computer use; a sandboxed persistent bash shell with inline approval cards; the tools cut from 12 to 6 (`files`, `shell`, `browse_web`, `read_screen`, `manage_notes`, `computer_use`), each better than what it replaces.

**Architecture:** There are two parallel lanes, each in its own git worktree and on its own branch chain:
- **Lane A** (Claude) does computer-use speed, the shell and the approval cards.
- **Lane B** (Codex) does the tool removals, `files` and `browse_web`.

Task T0 lands a shared approval contract on `main` before either lane starts, so the lanes never need each other's code. Lane A integrates and merges at the end (task I1).

**Tech Stack:** Python 3.13/Poetry backend (hexagonal rings), SwiftUI macOS 14+ app, JSON-RPC over WebSocket, Gemini via `google-genai`, Playwright WebKit (new, Lane B), `sandbox-exec` and a PTY (new, Lane A).

**Spec:** `docs/superpowers/specs/2026-10-22-tools-shell-cu-speed-design.md`. Read it in full before your first task.


**This file:** Lane B tasks B1–B9 only. T0 (the approval contract you consume) is already on `main`; its interface is summarised below. Lane A (Claude) is in `2026-10-22-lane-a-claude.md`; never edit Lane A's files.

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

4. **A huge or binary file passed to `files read`** (a 2 GB video, `.dmg`, a password-protected PDF or zip). Expected: metadata plus a clear "can't read", never a crash or memory blowup. Pinned in B5.
5. **A JS-rendered page that requests private IPs or redirects to `localhost`/metadata IPs.** Expected: every renderer request goes through the SSRF-enforcing proxy and is blocked. Pinned in B9.

---

## T0 interface you consume (already on `main`; do not change it)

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

## Codex instructions (copy everything below this line to Codex)

```text
You are implementing Lane B of an approved plan in the repo at
"/Users/muhammadabdullah/Developer/Personal AI Agent" (path has spaces — quote it).

READ FIRST, fully:
- CLAUDE.md and AGENTS.md (project rules and security invariants — non-negotiable)
- docs/superpowers/specs/2026-10-22-tools-shell-cu-speed-design.md (the design)
- docs/superpowers/plans/2026-10-22-lane-b-codex.md (your plan: tasks B1–B9).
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
