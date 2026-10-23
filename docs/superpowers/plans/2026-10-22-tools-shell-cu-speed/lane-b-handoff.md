# Lane B handoff

Worktree: `/Users/muhammadabdullah/Developer/ai-agent-lane-b`.
Base: T0 on `main`, `8851a60393538436bab05e381c660603c6df614f`.
Stack: `lane-b/removals` → `lane-b/files` → `lane-b/browse-web`.
Final implementation head: `2069267`; the handoff commit adds documentation and PDF fixture attributes only.
Nothing pushed or merged. No main-checkout edits, production Keychain access, app launch, or live-site testing. WebKit tests run headless against isolated local origins with injected DNS/transport. (Correction, LB fix wave: the former OS-sandbox test only sandboxed a python child of the launcher; WebKit's networking XPC process is launched by launchd and is not confined. It was replaced by a page-path STUN/TURN-to-loopback test.)

## Task results

| Task | Status | Commit | Tests added / migrated |
| --- | --- | --- | --- |
| B1 remove image generation | Partial: behavior removed; two inert compatibility fields await Lane A cleanup below | `cfa250c` | `test_generate_image_absent`; image catalog/client/Swift tests migrated; full suite 2683 passed, 8 skipped |
| B2 remove planner/unified-planning | Done | `cb2b261` | `test_planner_absent_and_plan_mode_starts` exercises the actual Plan-mode tool path; full suite 2638 passed, 8 skipped |
| B3 remove LangGraph path | Done | `beac980` | `test_retired_langgraph_flag_is_ignored`; actual legacy CU forwarding/approval coverage retained; full suite 2284 passed, 8 skipped |
| B4 files find | Done | `e35b605` | Eight tests in `test_files_find.py`: concurrent Spotlight/scanner, ranking, no Spotlight results, path confinement, filters, bounded/no-symlink scanning; wider 110 passed |
| B5 files read/info | Done, including final review fixes below | `9104f9e` | 39 cases in `test_files_read.py`; synthetic PDF/Office/iWork/image/text/archive fixtures, real CPU Vision OCR, huge/binary/encrypted input, zip expansion, byte/page continuations, binary-codec refusal and explicit Office omissions |
| B6 files changes and old plugin removal | Done in owned files, including final review fixes; stale callers outside ownership listed below | `828cee1` | 23 mutation/undo/approval cases in `test_files_changes.py`; two real-server owner/foreign-client approval cases in `test_files_approval_ipc.py`; migrated schema/executor/IPC/golden/Swift fixtures; queued cancellation covered for every direct mutation |
| B7 parallel search | Done | `5cffd81` | Six tests in `test_browse_search_merge.py`: concurrent elapsed time, reciprocal-rank agreement, engine outage, tracking dedupe, domain diversity/top ten, timeout without executor-shutdown delay; wider 46 passed |
| B8 extraction | Done | `6490d9f` | Nine tests in `test_browse_extract.py`: article/docs/product/forum fixtures, tables/code/links, paragraph cap, fallback, hidden injection, compact post-policy payload; wider 64 passed |
| B9 JavaScript rendering | Done with conservative redirect fallback documented below | `b597143` | 39 cases in `test_browse_render.py`: real script + JSON fetch, IPv4/IPv6/private/metadata blocking, HTTP and HTTPS redirect refusal, rebinding/numeric dialing, HTTP CONNECT, response/request limits, browser proxy-auth refusal, subresource policy, compression refusal, OS isolation, TLS verification, cancellation/idle cleanup, crawler/raw/cache/injection/egress/login-wall integration, hydrated History API navigation |

Each task has its own conventional commit and Codex co-author trailer. Failing tests were observed before implementation. Final review corrections are `b82db00` (B5/B6/B9 safety and completeness) and `2069267` (B9 SPA document identity) on `lane-b/browse-web`; integrate the final stack tip to include them. The review and handoff commits are intentional additions to the one-commit-per-task sequence.

## Final verification

All Poetry commands used the Lane B Python 3.13.16 venv by prefixing `env -u VIRTUAL_ENV -u CONDA_PREFIX`.

| Command | Result |
| --- | --- |
| `poetry run pytest -q` | `2357 passed, 8 skipped, 11 warnings in 106.07s (0:01:46)`; exit 0 on final implementation head |
| `poetry run pytest tests/unit/test_files_read.py tests/unit/test_files_changes.py tests/unit/test_browse_render.py -q` | `98 passed in 32.78s` before the final crawler cache/raw regression; all cases included in the final full gate |
| `poetry run pytest tests/unit/test_browse_render.py -q` | `39 passed in 24.63s`, including the final SPA correction |
| `poetry run pytest tests/unit/test_browse_extract.py tests/unit/test_browse_search_merge.py tests/unit/test_browse_web_security.py tests/unit/test_browse_web_compliance.py tests/unit/test_browse_attestation_refresh.py tests/unit/test_main_tool_output.py tests/unit/test_main_tool_output_hardening.py -q` | `64 passed in 2.24s` before B9; those cases also pass in the final full suite |
| `poetry run ruff check` over the files package, new/changed browse modules except the pre-existing handler violations, and new files/browse tests | `All checks passed!` |
| `poetry run mypy agent_host/adapters/tools/files agent_host/adapters/tools/browse_web` | `Success: no issues found in 37 source files` |
| `poetry run mypy agent_host` | Existing failure only: `agent_host/adapters/tools/read_screen/handler.py:49: error: Incompatible types in assignment (expression has type "object", variable has type "dict[Any, Any] | None")` |
| `swift build --package-path ui --scratch-path .build/lane-b` | `Build complete! (1.34 secs.)`; existing unhandled-resource warnings |
| `swift test --package-path ui/AIAgentCore --scratch-path .build/lane-b-core --filter 'IntentCopyTests\|ToolAllowlistTests\|TierResolverTests'` | `Executed 72 tests, with 0 failures` |
| `swift test --package-path ui --scratch-path .build/lane-b --filter toolResultFormatter` | `Test run with 4 tests passed` |
| `poetry check` | Exit 0; existing Poetry metadata deprecation warnings |
| `git diff --check` | Clean |

Local detailed logs and execution ledger are in the ignored `.superpowers/sdd/2026-10-22-lane-b-codex/` directory. The handoff intentionally records the summary evidence in Git rather than committing coverage/temporary artifacts.

Baseline failures recorded without unrelated fixes:

- Original full suite: `test_guard_check_600_nested_elements_under_200ms`, first error `AssertionError: 0.599s per check`. This timing test passed in the final full run.
- The mypy error above was verified on an untouched T0 source snapshot. Other original mypy errors disappeared with the retired modules.
- Existing Ruff findings: `gemini_client.py` E402, and browse handler E402 at `import sys as _sys` / F401 at `import drawbridge`; confirmed on pre-change source.
- One renderer diagnostic run was interrupted after eight passing tests because cancellation during Playwright startup left its driver task alive. That run is not a pass. The fix owns the manager/startup task before awaiting; repeated startup-timeout and infinite-script cases pass in the final run.
- A review-fix run produced `4 failed, 26 passed` when idle proxy connections delayed shutdown until the outer timeout. A new deterministic idle-client test reproduced the cause; Python 3.13 server shutdown now closes clients before waiting. The subsequent renderer run passed all 33 cases then present; later boundary tests are included in the final gate.

## Ownership follow-up for Claude / I1

The owner was asked for a narrow exception to update the following callers, but no explicit answer arrived. They remain unchanged under the supplied ownership rule. These are integration work, not permission bypasses:

1. `agent_host/core/handlers/infrastructure.py` still passes `image_timeout_seconds` to `TimeoutBudget`. B1 therefore retains inert default fields in `Config` and `TimeoutBudget`. Remove the caller argument and both compatibility fields together. Image env parsing, generation, and phase handling are already gone.
2. The same Lane A file still checks `search_files` in its core-tool health list. Replace that entry with `files` during integration.
3. `agent_host/adapters/modes/direct/handler.py` still says `plan_ops` is optional. Update its own file-plan wording to `files action=propose` to prevent an unnecessary invalid model call.
4. `agent_host/tools/executor.py` retains old tool names in its rate-limit table. Give `files` its intended table entry and remove obsolete entries.
5. `agent_host/memory/guardrails.py` still classifies old `apply_ops` / `open_item` names. Update classification for the new tool family without allowing a read grant to authorize apply. The actual `files apply` gate is independent and enforced by the T0 owner approval port.

No files under the forbidden CU/shell/approval paths, and neither approval contract file, were changed. I1 must reconcile the shared-file edits below with Lane A; do not overwrite either lane wholesale.

## Shared edits and implementation decisions

- `composition.py`: replaced only retired file-plugin imports/registrations with `FilesPlugin`, injecting the existing plan store and operation journal.
- `main.py`: file tool-name sets, CLI registration, and T0 action classifier registration. The global destructive set retains CU; `files apply` uses its scoped hard approval gate.
- `orchestrator.py`: file action-level Plan-mode restrictions; mandatory successful `files propose`; scoped approval on the original request task; actual execution remains through `ToolExecutor`; executing notification occurs only after approval. A files read grant cannot bypass apply. A new frozen `FileToolContext` carries requester + executor; existing approval types/ports are untouched.
- `system_prompt.py`: own file/image/planner routing entries. iOS-specific old declarations/routing remain under the iOS non-goal.
- Swift `TierResolver`, `AppState`, `ToolResultFormatter`: own tool entries and action-aware file tiers/formatting. New browse payload uses `text`; formatters still understand historical `content` payloads. Other name sites (allowlist/settings/Siri/IntentCopy/FloatingSearch) were migrated.
- Plan Mode retains its states. B2 validates file plans locally in supplied order until B6 consumes that builder; no solver dependency remains.
- B4 registers the new tool only in B6, when all its actions and hard gate exist. Existing scanner exclusion/traversal rules are reused, and Spotlight results undergo the same final path/exclusion checks.
- B5 adds `member`, `offset`, and `encoding` read arguments for archive selection and lossless continuation. Heavy parsers use isolated workers, CPU/wall/output limits and parent RSS monitoring: Darwin rejects RLIMIT_AS/RLIMIT_DATA for this interpreter. Actual Vision OCR runs on CPU; native NSDictionary options avoid the observed PyObjC bridge crash. An encrypted-ZIP fixture intentionally sets the encrypted flag to test refusal before decompression.
- B5 text encodings are now restricted to canonical, stateless text codecs. Binary transforms (`bz2`, `zlib`, aliases) and unsupported/stateful codecs are refused before decoder construction. Office limits remain bounded at 200 table rows, 50 columns and 4,000 escaped characters per cell. Any content lost to those caps produces `truncated: true`, explicit `omissions`, and a cannot-read-completely message; ordinary character/page continuation still works, but omitted table dimensions require a smaller export.
- B6 retains conflict handling, verification, stop-on-error, per-operation results, journaling, idempotency, and Trash semantics. Hard-delete opt-in cannot revive permanent deletion. Exact untruncated diffs, reviewed-plan digests, pre-apply fingerprints, cancellation revocation, and bounded expiring undo prevent stale/cross-plan authorization or overwriting later owner changes. Trees are limited to 5,000 items for mutation snapshots/undo; undo records expire after one hour and are capped at 200. Old implementation-specific FTS/cache/colocation tests were retired with that search engine; retained behavior tests now exercise the real `files` executor.
- B7 uses a dedicated bounded engine executor plus `asyncio.gather`. The six-second caller deadline does not wait for default-executor shutdown. In-flight synchronous network calls are not force-killed; their fetch timeout is capped and late results are ignored. Engine caches combine rather than returning early and suppressing other sources.
- B8 preserves safety, privacy, copyright and crawler processing before compacting output. It emits one copy of text (at most 12,000 characters), with Markdown tables and up to ten useful links. Paragraph boundaries are preferred; an oversized single paragraph falls back to a line/word boundary. The existing 80,000-character raw injection scan budget remains. `published` reflects page metadata, not the HTTP Date header.
- B9 adds a macOS `sandbox-exec` profile in addition to the specified HTTP/CONNECT SSRF proxy. (Correction, LB fix wave / Ruling 66: the profile confines only the launcher's own process tree; WebKit's networking XPC service is started by launchd and is not confined, so it does not stop WebRTC or other direct TCP/UDP. Direct-socket APIs are removed from every page realm by the init script, verified per render by a fail-closed capability canary.) DNS uses the existing DoH resolver/cache, all returned IPs are checked, and sockets dial numeric vetted addresses. TLS stays end-to-end and verified. Limits: 60 requests, 4 MiB per response/connection, 12 MiB per page, 2,000,000 DOM characters, 15-second rendering budget plus bounded cleanup. Downloads, service workers, WebSockets, POSTs, popups and permissions are disabled.
- Final B9 review found that WebKit does not intercept HTTP redirect hops. Retrieval is therefore owned by an HTTPX streaming client with automatic redirects and environment proxy/TLS overrides disabled. It alone has the ephemeral proxy credential; browser requests that escape routing cannot authenticate. Every retrieved URL is checked before HTTP or CONNECT traffic. All renderer 3xx responses are refused before fulfillment, preserving correct origin/base/CSP semantics rather than placing a redirected document under the wrong URL. Static fetching still follows vetted redirects and supplies its final URL as the render entry. A render-time redirect returns explicit static fallback. Responses that ignore `Accept-Encoding: identity` are also refused before decompression; their wire size cannot hide an expanded-body memory bomb. This is a conservative supported-surface limitation, documented in README.
- Actual rendered navigation status and response headers now reach extraction. Restrictive crawler headers survive subsequent navigation and merge with static-page directives; `nosnippet` also suppresses raw HTML output and `noarchive` prevents response caching.
- SPA `pushState`/`replaceState` changes retain the actual fetched document identity. An init script records its source URL in a per-render immutable window property before page code executes; one evaluation snapshots that identity, current URL and DOM together. Response headers come from the fetched document, while the final URL still passes policy checks. No extra document fetch is made for a History API change.
- Fixture-local `.gitattributes` marks generated PDFs as binary so Git does not treat required cross-reference padding as source whitespace or normalize fixture bytes. PDF content is unchanged.
- Renderer startup cancellation requires retaining the Playwright manager before `start()` completes. Normal shutdown uses public APIs; a bounded failure-only fallback references the owned driver's transport process if its startup/pipe cannot stop. This dependency-sensitive path has regression coverage. `sandbox-exec` is deprecated by macOS; renderer fails closed if it is unavailable rather than enabling direct egress.

## Dependencies and installation

Removed: `unified-planning`, `langchain-core`, `langchain-google-genai`, `langgraph`, `langgraph-checkpoint`, and unused transitives.

Added direct Poetry dependencies: `python-docx`, `openpyxl`, `python-pptx`, `pyobjc-framework-vision`, `pyobjc-framework-quartz`, `charset-normalizer`, `trafilatura`, `playwright`, and `httpx >=0.28.1,<0.29` (already present transitively; promoting it changed no installed version). The lock records exact versions. Trafilatura installation also updated urllib3 2.6.3 → 2.8.0; browse security tests pass on that lock.

From the worktree / integrated checkout:

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX poetry env use python3.13
env -u VIRTUAL_ENV -u CONDA_PREFIX poetry install
env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run playwright install webkit
```

Do not inherit an unrelated active virtualenv. The first prescribed Poetry invocation inherited PromptForge's venv and modified its installed packages. That was disclosed and recovered using Poetry: the original 13 dependency versions were restored and 60 added distributions removed. Remaining metadata side effect: the editable PromptForge distribution version was refreshed from 1.2.0 to its source version 1.5.0. No PromptForge source edits were intended. Subsequent work used the verified Lane B `.venv` only.

Documentation used for new dependencies: [Trafilatura extraction API](https://trafilatura.readthedocs.io/en/latest/corefunctions.html), [Playwright browser contexts](https://playwright.dev/python/docs/api/class-browsercontext), [Playwright launch/proxy options](https://playwright.dev/python/docs/api/class-browsertype), [HTTPX raw streaming](https://www.python-httpx.org/async/), [HTTPX proxy configuration](https://www.python-httpx.org/advanced/proxies/), installed Playwright/HTTPX source, and the local macOS `sandbox-exec(1)` manual.

## Independent review

One independent read-only reviewer examined T0 through `b597143312e284ae1e7e6014353e9ce893cef1bb`, including executable file/read/search/render paths, approval wiring, removals and tests. It found five issues: redirect policy bypass, binary codecs, direct-mutation cancellation, lost rendered crawler headers, and silent Office content loss. Each received a failing regression before correction. Related tests also caught escaped-cell truncation, idle-proxy shutdown and crawler raw/cache reuse.

All original findings were closed by source re-review at `b82db00`. The same reviewer then caught one introduced correctness regression: History API URL changes incorrectly lost the source document lookup. Two failing local-SPA cases reproduced it; `2069267` fixes it. The focused re-review confirmed that P2 closed and found no further concrete issue in that delta. The reviewer does not run tests/builds; executable evidence is the actual commands above. No live-app behavior is claimed.
