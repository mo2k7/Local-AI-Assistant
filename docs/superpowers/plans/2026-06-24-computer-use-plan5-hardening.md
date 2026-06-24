# Computer-Use — Plan 5: End-to-End Hardening & Live Calibration Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. `- [ ]` checkboxes. **Most tasks here are `⟦ON-DEVICE/LIVE⟧`** — they require an interactive Mac with Accessibility + Screen Recording granted and a valid Gemini key. Each task states an explicit pass criterion.

**Goal:** Take the wired pieces (Plans 1–4) and make computer-use *actually work and be safe* on a real Mac: permissions onboarding, live Gemini-CU calibration (function names/args, multi-turn screenshots), coordinate calibration, acceptance demos, error recovery, and performance.

**Architecture:** No new subsystems — this plan reconciles the assumptions in Plans 1–4 against reality and adds the onboarding + recovery glue.

## Global Constraints
- The fixtures in Plan 2 Task 2/6 and Plan 1 Task 1 **pin our assumed shapes**; calibration here changes those fixtures + impls together so unit tests stay the source of truth.
- Pass criteria are observable behaviors, not "looks done."

---

### Task 1: Permissions onboarding gate ⟦ON-DEVICE⟧

**Files:** Modify `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift`; add a small onboarding surface (reuse `PermissionsView` / `PermissionsManager`).
**Why:** `ComputerUseAgent.permissionsOK()` already refuses without Accessibility + Screen Recording; this makes the refusal *actionable*.

- [ ] **Step 1:** When a `computer.capture`/`execute` arrives and `permissionsOK()` is false, in addition to replying `error:"permissions_missing"`, post a notification that opens the existing permissions UI focused on `.accessibility` + `.screenRecording` (call `PermissionsManager.shared.requestPermission(.accessibility)` / `.screenRecording`).
- [ ] **Step 2:** Compile (`swift build --package-path ui`).
- [ ] **Pass criterion ⟦ON-DEVICE⟧:** With permissions revoked, starting a session shows the grant prompt; after granting, a re-run proceeds. Commit.

---

### Task 2: Live Gemini-CU calibration ⟦LIVE⟧

**Files:** Modify `agent_host/computer_use/gemini_cu.py` (`_build_contents`, `_CUSTOM_FUNCTIONS`), `agent_host/computer_use/translate.py` + its tests.
**Why:** Plans 2/6 pinned *assumed* predefined-function names (`click_at`, `type_text_at`, `scroll`, `drag_and_drop`, `key_combination`) and a single-turn content build. The live model dictates the real names/args and requires the **function_result + screenshot** multi-turn protocol.

- [ ] **Step 1 ⟦LIVE⟧:** Run one real `generate_content` with the computer_use tool against a captured screenshot; log the exact function-call `name`s and `args` keys returned.
- [ ] **Step 2:** Update `translate_call` (and its pinned test fixtures in `test_computer_use_translate.py`) to match the real names/arg keys. Run `poetry run pytest tests/unit/test_computer_use_translate.py -v` → PASS.
- [ ] **Step 3:** Implement the real multi-turn `_build_contents`: after the first turn, append, for each executed call, a `function_response` part carrying `{text: status/url}` + the new screenshot image (per the docs' `get_function_responses` shape), and the prior model turn. Keep `parse_response` (already unit-tested) unchanged.
- [ ] **Step 4 ⟦LIVE⟧ Pass criterion:** A 3–5 step browser task drives multiple real model turns to a final text answer (the loop terminates correctly). Commit.

---

### Task 3: Coordinate calibration ⟦ON-DEVICE⟧

**Files:** Possibly modify `ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift` (Plan 1 Task 2 Step 3 placeholder) and/or `ComputerUseAgent.doCapture` (`width_pt/height_pt` reporting).
**Why:** CGEvent global-coordinate origin + Retina scaling must map model coords to real pixels.

- [ ] **Step 1 ⟦ON-DEVICE⟧:** Run `MacActionExecutor().execute(.move(x: cx, y: cy))` for several known points; measure where the cursor lands vs. where a known UI element actually is on the captured screenshot.
- [ ] **Step 2:** If off, adjust: confirm `width_pt/height_pt` reported by `doCapture` are the values the Service denormalizes against, and confirm CGEvent uses top-left global points. Document the final mapping in a comment.
- [ ] **Pass criterion:** Clicking a denormalized model coordinate lands on the correct on-screen element within a few pixels, across the screen. Commit.

---

### Task 4: Acceptance — browser task E2E ⟦LIVE⟧

- [ ] **Step 1 ⟦LIVE⟧:** From a clean state, `computer.start{task:"Open Safari, go to en.wikipedia.org, search for 'computer mouse', and tell me the first sentence."}`.
- [ ] **Pass criterion:** The agent opens/uses Safari, navigates, searches, reads the result back as a final answer; the Spotlight overlay tracks each action; `⌘⌥Esc` stops it mid-run; the audit log shows every action. Record a screen capture of the run.

---

### Task 5: Acceptance — open_app + run_shell + native best-effort ⟦LIVE⟧

- [ ] **Step 1 ⟦LIVE⟧:** `task:"Open the Calculator app and compute 12 × 9"` (exercises `open_app` + native clicks).
- [ ] **Step 2 ⟦LIVE⟧:** `task:"Make a folder called demo on my Desktop"` (the model may choose `run_shell mkdir ~/Desktop/demo` or Finder).
- [ ] **Pass criterion:** Both complete; `run_shell` actions appear verbatim in the audit log; native-app clicks succeed often enough to be useful (note failure modes for a future Accessibility-API fallback). Commit any small fixes.

---

### Task 6: Error recovery & disconnection ⟦mix⟧

**Files:** `agent_host/computer_use/session.py` (loop), `runner.py`.
- [ ] **Step 1 (unit):** Add a session test: an `OSActionClient.execute` that returns `ExecResult(ok=False, error="boom")` for one step → the loop emits a `step` event with that error and **continues** (the model re-plans from the next screenshot), and a `capture` raising → emits `error` and stops cleanly. `poetry run pytest tests/unit/test_computer_use_session.py -v` → PASS.
- [ ] **Step 2 (unit):** `BackendOSActionClient` timeout (no resolve) → `asyncio.TimeoutError` surfaces as a session `error` event, registry cancelled. Add test with a sender that never resolves + a short timeout.
- [ ] **Pass criterion ⟦ON-DEVICE⟧:** Killing the app mid-session stops the backend session within the timeout without wedging. Commit.

---

### Task 7: Performance & overlay throttle ⟦ON-DEVICE⟧

**Files:** `ComputerUseAgent`/`PresenceOverlayController` (throttle), `gemini_cu`/`ScreenCaptureService` (image size).
- [ ] **Step 1:** Throttle `PresenceOverlayController.update()` to ≤20 Hz (drop redundant identical states).
- [ ] **Step 2 ⟦ON-DEVICE⟧:** Confirm per-step latency is dominated by the model call (~1–3s), not capture/encode; if capture is heavy, cap the JPEG longest side (the existing `maxDimension = 2048` is a good default — normalized coords stay valid regardless).
- [ ] **Pass criterion:** A 10-step task runs smoothly; the overlay doesn't stutter; CPU stays reasonable. Commit.

---

### Task 8: Docs + flag ⟦docs⟧

**Files:** `CLAUDE.md` (gotchas), `.env.example` (any new flags), a short `docs/computer-use.md` runbook (how to start a session, the kill switch, where the audit lives, the on-device permission requirements).
- [ ] **Step 1:** Write the runbook + note the privacy reality (screenshots → Google) and the full-autonomy/no-shell-blocklist decision. Commit.

---

## Self-Review
- **Spec coverage (§5 all, §7 safety, §8 testing):** permissions onboarding (Task 1) ✓, live model loop incl. multi-turn screenshots (Task 2) ✓, coordinate calibration (Task 3) ✓, acceptance browser + open_app/run_shell (Tasks 4–5) ✓, error recovery (Task 6) ✓, perf (Task 7) ✓, runbook/privacy/decision docs (Task 8) ✓.
- **Closes Plans 1–4 placeholders:** Plan 1 Task 2 Step 3 (coords) → Task 3; Plan 2 Task 2/6 assumed shapes → Task 2; Plan 4 overlay perf risk → Task 7.
- **Placeholders:** none — every step has an explicit observable pass criterion; `⟦LIVE⟧`/`⟦ON-DEVICE⟧` tags mark what can only be verified on your Mac.
