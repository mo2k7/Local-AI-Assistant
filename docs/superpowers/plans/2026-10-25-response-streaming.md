# Approved response delivery upgrade

Owner decisions: `design-proposals/2026-10-25-memory/speed-decisions.json` (submitted via local questionnaire).

Keep the selected model and existing reasoning effort. Prioritize quality on complex tasks. Improve transport and visible delivery instead of reducing reasoning quality. Stream answer text immediately. Show compact provider-supplied thought summaries while thinking, collapsed afterward, nonselectable and without Copy. Show actual elapsed time and delayed-response controls. Interrupted streams preserve partial text and offer explicit Continue; never auto-run a retry. Measure first visible text and completion separately.

## Work packages

- [x] Provider streaming: answer/summary separation, complete signed continuation content, cancellation, incomplete stream failures, tests.
- [x] Orchestration: real chunk forwarding, bounded safe output processing, remove unnecessary extra verification for explicit no-tools/memory-only prompts without weakening fresh-information handling, tests.
- [x] Swift: separate thought bubble, nonselectable/no-copy, immediate answer updates, elapsed/stop controls, explicit continuation for incomplete text, tests.
- [x] Live checks with the selected model, build/lint/type checks, record actual timings and limitations.

Memory work remains independently verified and committed. No GitHub push. Parallel workers own separate files and preserve existing edits. Do not publish raw tool arguments, private thought signatures, or fabricated reasoning in the bubble. No tool may execute before its complete validated call is available.

## Selected reasoning appearance

On 2026-10-25 the owner selected **Wave underline**, balanced 1.15-second period, from the local animated comparison. Receipt: `design-proposals/2026-10-25-memory/reasoning-motion-decision.json`. Use a small independent wave beneath the status, an open summary layout, sanitized inline formatting, a stable compact preview and expansion sized to content up to 180 points. Stop motion on completion and respect Reduce Motion. This replaces the original full-width summary card after its blank space and literal Markdown were observed live.

- [x] Reproduce formatting, preview churn and excessive-height problems with focused tests.
- [x] Implement the selected native variant without delaying answer delivery or moving summary text.
- [x] Verify the rebuilt app live and record final focused/full Swift results.

Final evidence: `handoff/status/2026-10-25-conversation-memory-and-streaming.md`. Final native suite: 1,725 passed; Xcode macOS build passed. Live retained/temporary/cross-chat scope checks and scroll-position preservation passed. Stable certificate signing replaces the preview's per-build identity, preserving previously granted credential access.
