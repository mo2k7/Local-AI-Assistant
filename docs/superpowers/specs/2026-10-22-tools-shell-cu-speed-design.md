# Faster computer use, a real shell, and fewer, better tools

Date: 2026-10-22. Owner decisions were collected in chat on 2026-10-22 (about 70 answers). Anything marked **[my call]** was decided by Claude and is open to owner review.

## Why

The owner uses this agent daily and wants it to do real, complex work on their Mac without babysitting it. There are three problems today:

1. **Computer use is slow, and it has planning bugs.**
   - It never applies the owner's thinking setting, so every step runs at the model's slow default.
   - Every perceive captures a 1920 px PNG, including the safety re-check, which never looks at the image.
   - When the model returns several calls in one reply, the whole reply is thrown away.
   - The model is told the wrong screenshot scale, so coordinate clicks miss.
   - It reports success on the model's word.
2. **The agent has no terminal.**
   - Computer use's `run_shell` discards all output.
   - It needs Touch ID for every command.
   - It can't be used from chat.
3. **There are too many narrow tools.** 12 tools with overlapping jobs make prompts bigger and wrong-tool choices more likely. Some, like `generate_image` and `planner`, the owner doesn't want.

Success means:
- computer use takes clearly fewer seconds per step on the same task;
- the agent can run terminal commands safely from chat and from computer use;
- the model sees 6 tools instead of 12;
- results get better (fewer calls, more accurate, faster, compact without losing accuracy);
- every security invariant in `CLAUDE.md` still holds.

## Goals

- **G1:** Faster computer-use steps, and the planning bugs fixed.
- **G2:** A persistent, sandboxed bash shell usable from chat and from computer use, with a live terminal panel.
- **G3:** Tools consolidated to `files`, `shell`, `browse_web`, `read_screen`, `manage_notes` and `computer_use`, with each one much better than the tools it replaces.
- **G4:** Long computer-use tasks run on their own inside the approved scope. The agent pauses only at approvals and alerts the owner.
- **G5:** Live verification on the owner's Mac, with the owner present to approve.

## Non-goals

- The Plan Mode redesign. That is a separate project next. This one makes only the minimum change: drop the `planner` call.
- iOS. iOS keeps the old tool names for now and may break until it is updated.
- The Claude Design reskin. It comes after this project; new UI pieces use the current style.
- Changing the model. The owner's selected model is always used, never substituted.

## Anti-goals: this fails even if it works when

- any security invariant in `CLAUDE.md` is weakened (path sandboxing, schema validation, SSRF protection, the append-only audit log, secure defaults, guard cards that need a real click, the pre-action check, audit-before-act);
- a speed-up removes or skips the fresh pre-action check, the guard or the audit record;
- the window-title check is relaxed. The owner said keep it exact;
- an approval can be satisfied by anything other than the owner's real click or Touch ID;
- output gets shorter by dropping information the model needed.

## Constraints

- Hexagonal rings: contracts → core → adapters. New ports go in contracts and are wired in `agent_host/main.py` or `composition.py`.
- Python 3.13 with Poetry, SwiftUI on macOS 14+, JSON-RPC over WebSocket. Every protocol change updates `docs/computer-use-live-protocol.md` and its fixtures.
- Every tool input is validated against `schemas/*.json` through `tools/executor.py`.
- Tests stay hermetic: no network, no production Keychain, no real input.

---

## Part 1: Computer-use speed and planning fixes (build first)

All of these were owner-approved.

1. **Thinking follows the owner's deep-think toggle.** On means high thinking; off means low (`thinking_level=low` on Gemini 3, a small budget on 2.5).
   - Pass the flag from session start (`core/handlers/infrastructure.py`) to `Reasoner`, and into `agent_step_generate`'s `thinking_config` (`gemini_client.py` ~575).
2. **Lighter perceives.**
   - The model's screenshot becomes JPEG (quality ~80) with a ~1440 px long edge. Redaction still happens before encoding.
   - Pre-action checks and `observe` polls request `want_image: false`, so Swift skips capture, annotation and encoding. If a pre-check fails, one full perceive is taken before replanning.
   - The reasoner's PNG-only signature check accepts JPEG.
3. **True image scale in the prompt.** Tell the model the real image-to-points ratio, read from the encoded image, not the display's backing scale (`reasoner.py` `_header_text`).
4. **Multi-call replies are used.** Apply notebook calls (`set_plan`, `remember`, `complete_step`), then run the first real action through the normal path (`_validated`, guard, permission, pre-check, audit). Any later actions are dropped with a history note. Add a counter.
5. **Settle wait.** After a click, key or navigate whose post-check fingerprint is unchanged, take one image-less re-read after ~300 ms before judging "no visible effect".
6. **Batched form typing.** Routines (`action_plan.py`) may include `type_text` into non-secure fields with no Return or Tab. Each step still gets the guard, the permission check, the pre-check and audit-before-act.
7. **Smaller prompt.**
   - About 200 actionable or visible elements go to the model; the pre-check and guard still use the full map.
   - Explicitly cache the system prompt and tool declarations.
   - Notebook-only turns (`set_plan`, `remember` and similar) don't resend the screenshot.
8. **History keeps meaning.** History lines show the target's role and label, not just a renumbered `element_id`. Invalid replies and cycle notices are folded together so they don't push real steps out of the 25-item window.
9. **No pointless re-perceive** after a reply fails to parse. Nothing was acted on, and the pre-check still guarantees freshness before any act.
10. **Honest done check.** `done` succeeds only when:
    - every plan step was marked complete, each verified against the screen **at the moment it was completed** (the existing `complete_step` check), and
    - the summary's evidence is visible on the final screen.

    This makes multi-app tasks possible **[my call]**. There is no extra model call. If it fails, the result is an honest partial result listing what remains.
11. **Running on its own.** Long tasks continue inside the approved scope. When a guard card appears, the session pauses and posts a macOS notification with a sound and the card summary. Approving still needs the real click on the card. The current budgets stay (1 h active, 2000 model calls), and time spent waiting for the owner is not counted.
12. **Timing metrics.** The per-step model, perceive and act durations already go to the end-of-session audit metrics. Add a before/after comparison on a fixed fake-IO scenario as proof.

**Expected effect [estimate, to be measured]:** 3–10 s less per step from thinking, 0.3–1.5 s from perceives, and whole turns saved by items 4, 5, 6 and 9.

---

## Part 2: The `shell` tool

### Behaviour (owner decisions)

- **Shell and session:**
  - `/bin/bash`, one persistent session per chat: `cd` and exported variables carry over.
  - Clean environment: the owner's `PATH` plus essentials. Shell profile files and secret environment variables are not loaded.
- **Interactive programs:** non-interactive commands only. Full-screen programs (vim, top, less) and password prompts are refused with a clear message. REPLs are allowed, with the model sending input lines.
- **Time limits:** 120 s by default. With approval, up to 30 min.
- **Background jobs:** allowed and tracked in the panel with Stop. All are killed when the chat ends.
- **Approval:**
  - Read-only commands run without a card.
  - Risky commands show an inline card with Allow once, Always allow and Deny. Risky means: deletes or overwrites, network use, installs, writes outside allowed folders, process control, git history changes, sudo.
  - "Always allow" remembers the **exact command line** only. It is stored encrypted, survives restarts, and is listed in Settings where each entry can be revoked.
  - Network commands always need approval; "always allow" is still exact-match.
- **Where it can write:**
  - Writes are allowed inside `allowed_roots`. Reads are allowed anywhere in the home folder.
  - A command that needs to write outside the allowed folders shows a clear card naming the paths, and **Touch ID is required**.
  - Enforced with `sandbox-exec`: the default profile allows writes only to `allowed_roots` and temporary folders. An approved outside-write runs under a profile that adds only the named paths **[my call: per-command profile extension rather than no sandbox]**.
- **Sensitive home paths (owner decision, 2026-10-22).**
  - `allowed_roots` defaults to the whole home folder. So the sandbox also **denies writes** to these paths, even inside home:
    - dotfiles at the top of home (`~/.*`) and `~/.ssh`;
    - `~/Library`, which includes Keychains, LaunchAgents and preferences;
    - shell profiles;
    - `~/.config`.
  - A command that needs one of them is treated as an outside-write: a card listing the paths, plus Touch ID.
  - Read-only commands with no card are still refused for reading `~/.ssh`, `.env` files, `~/Library/Keychains` and `*.keychain*`. These need a card, matching `read_document`'s raised tier.
- **App control (owner decision).**
  - `open <file|app|url>` always needs an approval card and is never "always allowed". It replaces `open_item`.
  - `osascript`, `shortcuts`, `launchctl`, `defaults write`, `killall`/`pkill`, and `automator` are **refused** with the message "use computer use for controlling apps".
- **Network sandbox (owner decision).** The default sandbox profile **denies network**. Only commands approved as network commands run with network allowed. A misclassified command that needs the network fails, and must be re-run as an approved network command.
- **sudo:**
  - sudo uses macOS's built-in Touch ID for sudo (`pam_tid` in `/etc/pam.d/sudo_local`). The agent never handles a password.
  - Touch ID for sudo isn't enabled on this Mac yet. The app shows a one-time guided setup; it never edits `/etc` itself.
  - Until it is enabled, sudo commands are refused with a message that explains how to enable it.
  - **Every** sudo command shows a card plus Touch ID and runs with `sudo -k`, so sudo's 5-minute credential cache never applies. sudo and outside-write commands are never "always allowed" **[my call]**.
- **Folders macOS protects:** Desktop, Documents, Downloads and iCloud Drive.
  - The shell child is TCC-disclaimed, so it doesn't inherit the app's macOS privacy (TCC) grants.
  - Access to those folders may trigger a macOS prompt for bash on first use, or fail.
  - This is accepted. The terminal shows a hint when a command fails with `Operation not permitted`. The live test checks it **[my call]**.
- **Secrets:** known secret patterns (API keys, tokens, private keys, `.env`-style assignments) are masked before output reaches the model, the UI transcript or the audit log.
- **Output to the model [my call]:** combined stdout/stderr, capped at ~30k characters as head plus tail, with an omitted-bytes marker. The exit code, duration and current directory are always included.
- **Audit:** the command, its approval decision, exit code and duration go to the encrypted audit log. Output is never stored there.
- **Computer use:** it uses the same shell, but inside computer use **every** command still needs Touch ID (owner decision), keeping the existing exact-bytes approval latch.

### Architecture

- **Where it runs:** in the Mac app, so it can reuse the safe launch (`ShellRunner`: TCC-disclaimed child, new process group, group kill with a grace period) and `LAOwnerAuthenticator`.
- **What's new in Swift:**
  - a `ShellSession` actor: a long-lived bash on a PTY, with sentinel framing to find where each command ends and its exit code, and byte-capped output pipes;
  - a background-job registry;
  - `sandbox-exec` profile generation;
  - the terminal drawer UI.
- **Backend:**
  - a `shell` plugin (adapter) with a schema and tier;
  - a command classifier: read-only vs risky, network, outside-write and sudo detection. It works from a parsed argv for simple commands, and treats anything it can't parse confidently (pipes into `sh`, `eval`, command substitution in risky positions) as risky;
  - an IPC request/stream to the app: `shell.run`, `shell.output` (streamed), `shell.done`, `shell.stop`;
  - the exact-command allow store, encrypted at rest through the existing storage adapter.
- **Defence in depth:** the classifier decides whether a card is shown, and `sandbox-exec` caps what any command can write regardless. A command the classifier misjudges still can't write outside the allowed folders.
- **Known gap (documented):** processes that call `setsid` or double-fork escape the group kill. The sandbox still applies to them.

### Chat approval cards (replacing the alert)

- An inline card in the conversation, driven by data from the tool call rather than hard-coded tool names (today: `AppState.swift:4303`).
- It shows the exact command or change, the reason, and consequences such as paths outside the allowed folders or network use.
- Buttons: Allow once, Always allow (where offered) and Deny, with equal visual weight. Touch ID is triggered on Allow when required.
- Used for `shell` and for `files` apply.

---

## Part 3: Tool consolidation

| New tool | Replaces | Notes |
|---|---|---|
| `files` | `search_files`, `read_document`, `plan_ops`, `apply_ops`, `create_directory` | actions: `find`, `read`, `info`, `propose`, `apply`, plus direct small changes |
| `shell` | `open_item`; computer use's `run_shell` engine | Part 2 |
| `browse_web` | the same tool | improved |
| `read_screen` | the same tool | kept separate (fast look) |
| `manage_notes` | the same tool | image embedding removed |
| `computer_use` | the same tool | Part 1 |
| deleted | `generate_image`, `planner` (+ `unified-planning`, its hash pin and store) | |

Old names are removed with no aliases.

### `files`

- **Direct small changes:** creating one folder, renaming one file or copying one file applies immediately and returns an Undo token. Moves, bulk operations (more than one item) and deletes produce a reviewable proposal that the owner approves on an inline card. Deletes still go to the Trash (the `apply_ops` safety net is preserved).
- **find:** queries Spotlight (`mdfind`, scoped to the allowed roots and home) **and** the app's own scanner at the same time, then merges, de-duplicates and ranks the results. Spotlight is not just a fallback.
  - Ranking uses name match, content match, recency and path proximity to `folder_hint`.
  - Results are compact: path, kind, size, modified date, and a match snippet for content hits.
  - The scanner covers what Spotlight misses: excluded folders, hidden files on request, and very fresh files.
- **read:** reads every type it reasonably can:
  - text and code;
  - PDF;
  - Office (`.docx`, `.xlsx`, `.pptx`) as clean text and tables;
  - iWork (`.pages`, `.numbers`, `.key`) through their embedded preview or PDF, or `textutil` where it works **[my call: best available on-device route]**;
  - images through on-device Vision OCR;
  - archives (list contents and read members);
  - other types through `textutil` or `mdls` metadata.

  Output is compact and structured, with paging through `byte_range` or a page or sheet selector.
- **info:** metadata (size, dates, kind, Spotlight attributes).
- All path checks still go through `_path_security.py`.

### `browse_web`

- Search keeps the scraping engines (DuckDuckGo, Brave, Google). They are queried **in parallel**, results are merged, de-duplicated and re-ranked, and the top results are fetched in parallel. Today the engines are tried one after another.
- Better extraction: a readability-style main-content extractor replaces the generic BeautifulSoup-to-markdown output **[my call: library choice left to the builder; must be pure Python and permissively licensed]**.
- Pages that need JavaScript: when plain HTML is empty or a JS shell, the page is rendered in a sandboxed headless WebKit. The SSRF rules (DNS-over-HTTPS, private-IP block, redirect audit) apply to every request the renderer makes.
- Compact output: title, URL, a short summary-ready main text, key facts and tables, and sources. It stays complete, not truncated mid-thought.
- Robots.txt, rate limits and caching are unchanged.

### Removals

- **`generate_image`:**
  - the plugin and handler, `schemas/generate_image.json` and the Gemini image functions;
  - the image config (`image_timeout_seconds`, `image_output_root`, `image_model_override`), `ImageToolContext` and the `note-image://` writing;
  - the Swift result formatting and notes auto-open entries;
  - its tests.
  - `note-image://` *rendering* in notes stays if other features use it; otherwise it is removed.
- **`planner`:**
  - the plugin, schema and `planning/unified_planner.py`;
  - the `unified-planning` dependency, the `AI_AGENT_UNIFIED_PLANNING_HASH_PIN` environment variables and the `.ai-agent-security/unified_planning_hash_store.json` guard in tests;
  - the Plan Mode bootstrap call (`orchestrator.py` ~838–912) and planner nudges;
  - its tests, and the `CLAUDE.md`/`AGENTS.md` mentions.
  - `plan_ops` currently depends on the planning engine; the new `files` proposal validates on its own.
- **LangGraph chat path:** the app runs the legacy orchestrator path (`use_langgraph` defaults to false and isn't set in `.env`). Delete `adapters/langchain/` and the flag, keeping any computer-use launcher logic that only lived there by moving it to the legacy path. **The owner confirmed this deletion on 2026-10-22.**
- **Everywhere:** update all hard-coded tool-name sites, including the routing playbook (`system_prompt.py`), `destructive_tool_names`, `plan_mode_allowed_tools`, tiers, `TierResolver.swift`, `ToolAllowlist`, the Siri cards, `ToolResultFormatter` and `IntentCopy`.

### Tiers [my call]

| Tier | Tools |
|---|---|
| T0 | `files` find/read/info, `browse_web` |
| T1 | `manage_notes`, `files` direct small changes |
| T2 | `shell` read-only commands, `computer_use` (task approval) |
| T3 | `files` apply, risky `shell` commands, `read_screen` |

Plan Mode allows `files` find/read/info/**propose**, `browse_web`, `read_screen`, `manage_notes`, and `shell` read-only commands **[my call]**. `propose` replaces `plan_ops` as Plan Mode's mandatory plan step, so the clarify → discover → plan → approve → apply flow stays intact.

**Tiers are per action [my call].**
- A tool's tier depends on the action, and for `shell` on the command's assessment.
- `request_permission` session grants are keyed by `(tool, action-class)`. So a grant for `files.read` never covers `files.apply`, and a grant for read-only `shell` never covers risky commands.
- Read-only `shell` commands and `files` find/read/info skip `request_permission` entirely.

**Dependencies [my call].** Mac-only readers may add Python dependencies, because the backend always runs on the Mac:
- `python-docx`, `openpyxl` and `python-pptx` for Office files;
- `pyobjc-framework-Vision`/`Quartz` for OCR;
- `playwright` for WebKit rendering, behind a backend SSRF-enforcing proxy.

They are added with Poetry.

---

## Part 4: Live verification (owner present)

The app is launched only after the automated suites pass. The owner approves cards and Touch ID as prompted.

1. **Safari, read-only:** search and read two pages. Record seconds per step and model calls, against a baseline run taken before Part 1 if available.
2. **Shell:** create, list, read and run a script in a scratch folder. One risky command shows a card. One outside-write needs Touch ID. A background job is stopped. Secret masking is checked with a fake token.
3. **Native app:** write and edit text in TextEdit.
4. **Multi-app:** research in Safari, then write the findings into Notes.

Also check that the notification with a sound fires while a card waits. No purchases, logins or system-setting changes.

## Build order

1. Part 1 (speed).
2. Part 2 (shell and chat cards).
3. Part 3 (tools).
4. Part 4 (live run).

Each part lands on its own branch, gets reviewed, and is merged to `main`, then pushed (the owner authorized pushing).
