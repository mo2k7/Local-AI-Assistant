# Conversation-first memory and response delivery

Status: implementation and verification completed on 2026-10-26. All observed failures were resolved and their relevant suites rerun. Local main integration is recorded below.

Source branch: `codex/conversation-first-memory`, based on `5008be3`. Integration target: local `main`, under the owner's explicit merge authorization. No GitHub push.

## Owner decisions

- Conversation first: automatically retain accepted messages, completed actions and replies, with separate controls for this conversation and cross-conversation recall.
- Keep the selected model and reasoning settings. Deliver real generated answer chunks immediately; preserve quality on complex work.
- Show only provider-supplied reasoning summaries, separately from answers and trusted application status. No text selection, Copy action or export path for summaries. Collapse when the answer starts.
- The final reasoning design selection is **Wave underline**, period **1.15 seconds**. Use the open layout, compact preview, clean inline formatting, content-sized expansion and reduced-motion support.
- The original five-minute target was missed and was disclosed during the work. Neither instantaneous model responses nor zero defects are claimed.

Decision receipts and local previews are in `design-proposals/2026-10-25-memory/`. The first short speed questionnaire did not record a reliable submission; the later nine-question receipt is authoritative.

## Memory behavior

| UI choice | Existing wire value | Behavior |
| --- | --- | --- |
| Across conversations | `on` | Retain this conversation and retrieve eligible cross-conversation memories. |
| This conversation | `ephemeral` | Retain this conversation across restarts without cross-conversation retrieval or learning. The historical wire spelling is retained for compatibility. |
| Temporary | `off` | Keep new conversation context in RAM only. Do not recall old saved history or cross-conversation memory. Existing saved records are not silently deleted. |

The two Privacy controls map to these modes. Enabling cross-conversation recall enables conversation retention; disabling conversation retention disables cross-conversation recall. Turning retention back on does not retroactively save prior temporary turns. An active request keeps the strictest retention selected during that request, including OFF→ON changes. The orchestrator captures an opaque revocable lease synchronously before queuing storage work. A worker that starts after request cleanup still holds the revoked lease, so removing active bookkeeping cannot reopen persistence.

Accepted input and completed action results are saved independently of a final model reply. Checkpoints are redacted, bounded and encrypted. Outputless shell actions include the requested command or batch and working directory; the checkpoint explicitly distinguishes requested intent and the reported result. Shell output remains the model-facing redacted output, never the terminal drawer stream. Screenshots are not copied into memory.

Recall combines recent turns, the original conversation anchor, matching older turns, bounded progress and eligible semantic memories. Recent unfinished requests retain their instruction even after 85 actions and after restart. Temporary progress retains bounded instruction anchors in RAM. Long histories and context remain bounded; this is not unlimited perfect recall.

Automatic indexing records ordinary conversation outcomes as **assistant-reported, not independently verified**. Exact deletion tombstones prevent automatic reconstruction from the same source. Source scope, deletion and edits are revalidated after embedding work. Legacy recovery advances in bounded batches over eligible saved history, with one batch embedding request where supported. A request-local cache avoids repeated source-session reads; the final privacy check remains fresh.

Embedding configuration moved from retired `text-embedding-004` to `gemini-embedding-001`, explicitly using 768 dimensions. Model identity is stored with derived vectors so stale vectors can be rebuilt from retained source text. See [Google deprecations](https://ai.google.dev/gemini-api/docs/deprecations) and [embedding documentation](https://ai.google.dev/gemini-api/docs/embeddings). An embedding outage can delay derived recall/indexing; saved transcripts remain durable.

## Streaming and privacy

- Gemini callbacks separate answer deltas from provider reasoning summaries and retain signed continuation parts, including empty signature tails. Complete validated tool calls remain required before execution.
- The owner task binds the request-scoped IPC sender before the provider worker emits callbacks. Delivery preserves order and bounded backpressure. Cancellation/replacement suppresses stale UI delivery.
- `thought_summaries: true` explicitly opts a client into the new `thought` message. Old clients receive no unknown thought messages.
- Real answer deltas are not replayed as a second synthetic stream. The authoritative final result completes the row. Partial failures retain useful text and offer an explicit Continue draft; retries never automatically resubmit tools.
- Explicit local/no-tools prompts avoid the redundant live-web verification generation. Ambiguous and fresh-information prompts keep the audit; tool authorization is unchanged. Plan drafts remain withheld until their existing checks pass.
- Live chunks and summaries never enter the durable outbox. Temporary results/cards use in-memory delivery tracking; session privacy changes immediately tighten active delivery, including a tool already running and OFF→ON transitions.
- Prompt previews were removed from ordinary INFO logs. Protocol traces omit prompt/stream/thought content and ephemeral payloads, including oversized or invalid frames.
- The Swift cache excludes temporary rows and streaming updates, retains previously saved history, and filters deleted conversations. Validation and cache commit occur on the same main-actor turn.

Important limits: the retained Swift bootstrap cache is the existing plaintext UserDefaults JSON cache; this change does not claim that every retained copy is encrypted. Security audit/operation records retain their existing independent rules. This is not a comprehensive audit of every pre-existing tool exception log. A synchronous provider HTTP read cannot be forcibly interrupted immediately; cancellation suppresses delivery while the read ends on progress or timeout. OS screenshots can still capture visible summaries.

## Native rendering

Updates are frame-coalesced, monotonic by UTF-8 growth, and scoped to the captured response row. Stale snapshots cannot shrink a newer frame or attach to the next request. Completion discards only the relevant row's queued frame. Scroll work is coalesced and cancelled work does not execute; manual scroll position is respected. The live timeline does not delay answer text for a reveal effect.

The selected Wave underline is a separate 100 × 9 pt canvas, with a 1.15-second cycle and a maximum 30 Hz schedule. It stops on completion and is static under Reduce Motion. Summary formatting strips interactive attributes and escapes control characters after Markdown decoding. The first 600 characters form a stable compact preview; expansion measures the actual formatted text up to 180 pt. Formatting work is cached separately from the wave animation. There is no full-width empty summary card.

## Verification evidence

Evidence directory: `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`. Checks use the existing wrapper with isolated HOME/caches, scrubbed credentials and no production Keychain in tests.

| Gate | Result |
| --- | --- |
| Provider streaming/signature/cancellation | 146 passed (`provider-stream-verified`) |
| Current combined memory, retention races, request anchors and RPCs | 140 passed (`memory-retention-final`) |
| Streaming/delivery/trace/recovery combined gate | 174 passed (current backend review gate) |
| Delayed storage dispatch after request cleanup + retention/adapter regressions | 77 passed (`memory-queued-retention-green`), after two deterministic failing regressions |
| Early perception cancellation/timeout/control lifecycle | 337 passed with RuntimeWarning treated as error (`perception-lifecycle-final`), after five deterministic failing regressions |
| Guard normalization/security regressions | 758 passed (`guard-normalization-green`); exact ASCII/Unicode parity, original 200 ms limit preserved |
| Mid-tool OFF/OFF→ON transport transitions | 102 passed (`ephemeral-mode-transition-final`) |
| Outputless shell checkpoint + existing shell/memory checks | 49 passed (`shell-memory-action-green-v2`); later integration gate included these tests |
| Final whole-project Ruff | Passed (`conversation-handoff-lint`) |
| Whole backend mypy after hardening | Passed, 195 files (`conversation-complete-types`) |
| Focused frozen Swift memory/streaming/privacy | 69 passed (`memory-stream-ui-frozen-final`) |
| Full Swift before selected wave | 1,715 passed (`memory-stream-ui-full-final-v2`) |
| Final broad Python run | 6,120 passed, 8 skipped, 1 fixture failure (`conversation-complete-python`); corrected and rerun below |
| Corrected shell equivalence/performance suite | 35 passed (`shell-equivalence-final`), original snapshot and budgets unchanged |
| Stable signing + launcher ownership/cache suites | 34 passed (`stable-signing-final`); shell syntax checks passed |
| Final selected-wave focused Swift | 50 passed (`thought-wave-final-green`) |
| Wave full Swift before scroll fix | 1,722 passed (`thought-wave-full-final`) |
| Final full Swift including manual scroll fix | 1,725 passed, exit 0 (`conversation-complete-swift`), 311.415 s tests / 316.879 s wrapper |
| Manual scroll intent and frame coalescing | 10 passed (`manual-scroll-green`), after the live scroll jump and failing API regressions |
| Xcode macOS app build | Passed (`conversation-complete-xcode`), signing disabled, private derived data, 56.571 s |
| Final preview packaging | Resources present; assembled preview signed and strict code-sign verification passed |

The first full Swift run caught a stale source-wiring assertion; its update preserves and strengthens the row-capture ordering check. The rerun above is green. The paused unrelated `WindowSurfaceTests` are explicitly excluded. Existing opt-in Keychain, accessibility and snapshot tests remain skipped; their absence is not live-runtime proof.

Earlier broad Python run: **6,008 passed, 8 skipped, 2 failed**. The 10 MB shell workload exceeded its 10 s budget (10.63 s) and passed unchanged in isolation. Accurate OCR returned empty text once, then passed its unchanged six-test suite and a diagnostic cold/warm repeat (44.051 s / 0.654 s, exact fixture text). The original OCR cause was not established; only assertion diagnostics were improved, without weaker limits or replacement OCR. The next full run passed both earlier native failures, but the oversized-label safety check took 0.233 s against its 0.2 s budget. Its isolated cases passed unchanged; profiling identified repeated ASCII normalization as a real hot path. An unawaited perception coroutine warning also triggered lifecycle investigation. Follow-up gates above verify exact ASCII normalization with less repeated work, and direct cancellation ownership of the screen coroutine under the same timeout. These changes preserve the safety rules and were regression-tested before broad verification.

The final broad run's sole failure was a non-hermetic test assumption: `cp .env /tmp/x` expected `/tmp/x` to be a directory, but that shared path did not exist. The fixture now creates an owned temporary destination outside its allowed home and normalizes that path to the unchanged golden spelling. The production classifier, original snapshot and performance thresholds were not changed. All 35 tests in that suite passed afterward. The complete Python run was not repeated after this test-fixture-only correction or the separately verified launcher tests; its historical exit status remains recorded accurately.

## Repeated Keychain prompts

The manually assembled preview had been ad-hoc signed, whose designated requirement was a per-build code hash. Rebuilding therefore invalidated the identity previously allowed to read the saved key. The preview is now signed with the owner's existing Apple Development certificate and the fixed `com.aiagent.AIAgentApp` identifier. A changed, re-signed bundle fixture satisfied the original certificate-based requirement; receipt: `.superpowers/live-memory/stable-signing.json`. The live app launched connected/Ready without an observed password prompt, and existing TCC grants were recognized.

Both launch scripts now stop if stable signing is missing, ad-hoc, failing, explicitly revoked or unverifiable; they no longer silently launch an identity that loses credential access on every build. The signing tests use mocked commands and never access the real Keychain. No stored password, credential ACL, system authentication setting or permission grant was weakened. macOS can still require authentication when its Keychain is locked or the signing identity changes; this removes the repeated prompt caused by build identity churn.

## Live walkthrough

The preview runs from `.superpowers/live-memory/AIAgentMemoryPreview.app` with backend history in `.superpowers/live-memory/data`. It uses the owner's selected Gemini 3.8 Flash and unchanged reasoning setting. Normal credential access was explicitly authorized and manually approved. It shares the application's bundle ID and therefore ordinary Swift preferences and backend log location; it is not a fully isolated macOS user profile. Only log metadata/categories were inspected for startup diagnosis; credentials were not printed.

- Original fictional Cedar Lantern chat: Thursday; recommended `cedar-lantern-launch-checklist-thursday.md`; no file created.
- Same-chat recall after restart: correct project, day, exact filename and no-file status.
- Initial cross-chat test failed, exposing the retired embedding model. After repair, the original saved chat was recovered correctly without retyping the facts.
- Updated live delivery: correct recall finished in **5.5 s**, versus **10.6 s** in the earlier similar check. A provider summary was visible by about 4.8 s and collapsed when the answer arrived. This is one uncontrolled comparison, not a benchmark or an instantaneous-response guarantee.
- Longer 12-section checklist completed in **23.7 s**, retaining the correct facts and identifying proposed content. Exact first-answer latency was not captured for this run.
- Privacy settings showed both new controls and correctly reflected Temporary mode in a fresh disposable session. A fictional Larch/copper test fact was acknowledged in **2.8 s** and recalled in the same temporary chat in **2.5 s**.
- After quitting and relaunching, the Temporary chat had no restored messages and correctly said the fictional fact was unknown (**4.1 s**). A read-only check of the isolated SQLite store found zero saved messages/progress for that temporary session.
- On the final Swift binary, a retained-only Harbor Mosaic/Monday test generated eight proposed review sections (**22.3 s**). After another quit/relaunch, its messages were restored and the model recalled Harbor Mosaic/Monday correctly (**3.5 s**), while saying Cedar Lantern's launch day was unavailable in this conversation.
- The wave was visible while thinking, the summary collapsed as the answer began, and expansion showed formatted text without literal Markdown markers or the old empty card. On the final binary, right-clicking summary text produced no Copy menu.
- Final Swift source binary SHA-256: `ba2555b730f5466a35838b5406f96945162dd56fdd8bc6dc839f452a2543bd0c`. Preview receipt: `.superpowers/live-memory/final-binary.json`; the copied bundle is signed with the existing Apple Development identity.

A final ten-step live response completed in **22.4 s**. After scrolling to the original message at 1.7 s, the reading position remained at the top through thinking and completion. The earlier build had jumped back to the bottom; native scroll intent now pauses following immediately.

No real project files were created by these model prompts. No desktop FPS or zero-jitter claim is made from headless checks.

## Backend-plan integration notes

No `docs/backend-plan/` work package was implemented. Preserve the other checkout's existing backend-plan edits.

Additive storage changes: encrypted `conversation_progress` keyed by deterministic `(session, request, event)` identity; authenticated instruction/completion lookup; optional idempotent final-turn message keys; semantic vector model metadata; authenticated internal recovery markers. Preserve identity/AAD validation, tombstone behavior, source scope and request pairing during any markdown-memory migration.

`MemoryPort.record_progress` now defines reserved `request` and RAM-only `request_closed` lifecycle events. The orchestrator closes retention leases on every exit. New transport bindings associate the exact active owner task with its session, so privacy changes can tighten current sends without per-chunk DB reads. `MemoryPort.begin_request` is synchronous and RAM-only; all subsequent progress/final writes carry its opaque lease. Preserve this pre-dispatch capture when adapting storage.

Changes to `agent_host/adapters/tools/shell/*`: **none**. Changes to `SandboxProfile.swift`: **none**. Changes to `ShellSession.swift`: **none**. Shell-related behavior changes are confined to orchestrator memory checkpoints and response delivery; no classifier, sandbox right, approval or execution rule was weakened.

Commits so far: `def6db9`, `65a740a`, `b94d2bd`, `7cb3916`, `6745eb1`, `9244de9`, `8cef2bd`, `695eeea`, `480473f`, `cfa1233`, `a7adac0`, `c68783c`, `e538a19`. Handoff/plan commits follow these implementation commits.

Integration: local `main` was fast-forwarded from `5008be3` to the verified feature history (`d312a87` before this final receipt update). The unrelated backend-plan files were preserved byte-for-byte; the paused untracked WindowSurfaceTests remain only in the audit worktree. This receipt update is fast-forwarded with the same branch. No push was performed.
