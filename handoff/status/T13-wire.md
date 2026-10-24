# T13-wire · Integration (wiring) — status

Branch `redesign/13-wiring` (from `redesign/main` at cf8b15c). Code commit 9201fc7. The app was not launched.

## Shipped

**New, T13-owned**

| File | What |
|---|---|
| `ui/AIAgentUI/Navigation/AppNavigation.swift` | Where views send the owner: the ⌘K palette model, the Settings overlay / window deep links, the full window, the receipt window, the log. `TimelineRunRecorder.shared` (one recorder for the panel and the full window). |
| `Navigation/ApprovalCardRegistry.swift` | One `ApprovalCardModel` per `approval_id` for every surface; the Esc owner (newest pending card); host presence (a Touch ID prompt is dropped only when the last surface goes). `ReportingApprovalResponder`: `tool.confirm`, then `runEventStream.approvalAnswered`. |
| `Navigation/RunEventRouter.swift` | Attaches T01's `RunEventStream` to `AppState`; `approvalResolved` → registry, `planProposed` → plan coordinator, `finished` → receipts. |
| `Navigation/PlanReviewCoordinator.swift` | Review Plan → `PlanReviewModel`; attaches the shared `files apply` card; `applyFinished`. |
| `Navigation/ReceiptCenter.swift` | Receipts by run, the notifier, `ReceiptActions` (save-panel export, share sheet, Terminal tab, notes drawer / Finder reveal). |
| `Navigation/BackendLogView.swift` | "Show Log": the app's backend log, read only, with Copy. |
| `App/AppNotificationRouter.swift` | Notification delegate: receipt clicks → receipt window; everything else forwarded unchanged to `GuardNotificationResponder` (installed first). |
| `App/OnboardingGate.swift` | `didOnboard` decision; existing installs with a saved key are marked onboarded. |
| `App/PanelHotkeyRouter.swift` | ⌘K → palette while the panel is key, else the panel; ⌘⇧K / ⌘⌥K → the panel; posts `.panelHotkeyPressed`; nothing but the post while setup is open. |
| `App/LaunchAtLoginController.swift` | Moved out of the app file, internal (T11 Q1). |
| `Window/RedesignWindowControllers.swift` | Full window (Timeline \| Terminal, one tab at a time), plan review window, receipt / Task History window, first-run setup window. |
| `Window/TrafficLightLayout.swift` | Centres the panel's real traffic lights in the 52 pt header. |
| `ui/Tests/AIAgentUITests/Redesign/Integration/*` | 42 tests (below). |

**Changed (named by requests)**: `App/AIAgentUIApp.swift` (Settings scene → Settings 1a over the shared store, old `SettingsView` + tabs removed, menu bar ⌘⇧K), `App/AppDelegate.swift` (launch gate, hotkey routing, ⌘⌥N, window hooks, notification router, run events), `State/AppState.swift` (run event stream, reporting responder, `onToolCallObserved`, `sendPrompt(text:extraInputPaths:)` on a shared `submitPrompt`), `State/ChatState.swift` (composer focus request), `State/ShellState.swift` (output observers, `startCwd`), `Views/Approval/ApprovalCard.swift` (injected block + footer), `ApprovalCardView.swift` (`ApprovalCardHost(model:…)`, `escapeTriggersDeny`), `Views/ComputerUse/Live/GuardCardView.swift` (uses the injected-block card), `Views/Timeline/*` (shared card + Edit in Settings + Esc owner, Review Plan, receipt slot, Show Log, More tooltip), `Views/Components/MessageListView.swift`, `WelcomeView.swift`, `Views/MainPanelView.swift` (palette, Settings deep link, log overlay, Esc owner), `MainContentAreaView.swift` (closures, `\.openTerminalPanel`, viewer frame), `MainInputAreaView.swift`, `Views/Composer/*` (focus request; two quick actions removed), `Views/Shell/*` (shared card, observers, running cwd), `Views/DocumentViewer/DocumentChatSession.swift`, `Views/Notes*` (focus request, `Theme.info`, ⌘⌥N tooltips; `NotesComposerFocus.swift` deleted), `Views/Onboarding/OnboardingServices.swift` (stub line), `Views/Settings/GeneralSettingsPane.swift` (uses `LaunchAtLoginController`), `Window/FloatingPanelController.swift` (`window`, `isKeyAndVisible`, button layout), `Window/GlobalHotkey.swift` (`PanelHotkey`), `Window/NotesPanelController.swift` (uses `window`), `ui/AIAgent.xcodeproj/project.pbxproj` (274 missing files added).

## Wiring table (`tasks/13-integration-qa.md`)

| Row | State |
|---|---|
| Approval card → Edit in Settings → Without Asking, rule pulses | Done (panel: overlay; full window: Settings window). |
| Timeline task ends → receipt at end of timeline; notification if panel hidden | Wired (`RunEvent.finished`). No live data: BACKEND R5. |
| Receipt (panel) window button → receipt window with Task History | Done. |
| Receipt → Open in Terminal Tab → Terminal tab, command selected | Opens the Terminal tab. Selecting the command needs a run id on `CommandRecord` (R5). |
| Receipt → Created › Open → notes drawer, note selected | Opens the drawer (files / folders: Finder reveal). Selecting the note needs its id on `CreatedItem` (R5 / R11). |
| Palette → Tools › Permissions → Tool Permissions at that tool | Done (`openSettings` → overlay at `.toolPermissions(tool)`). |
| Plan (≥ N changes) → Review Plan → plan review window | Done, N = 1. |
| Computer Use approval → `ApprovalCard(.floating)` beside target | Done (`GuardCardView` on the injected-block card; placement unchanged). |
| Doc viewer proposed edit → `ApprovalCard(.bare)` | Stays `STUB(T09)`: BACKEND R9. |
| First launch, `didOnboard == false` → setup window; Ready → panel | Done. |
| Setup values → same PermissionStore Settings reads | Done (`AppSettingsStores.shared.permissions`). |

## Decisions

1. **⌘K.** The Carbon hotkey consumes ⌘K globally, so the palette is routed in the hotkey handler, not with a SwiftUI shortcut: ⌘K toggles the palette while the floating panel is the key window, otherwise it shows / hides the panel as before. ⌘⇧K / ⌘⌥K always show / hide the panel, and the menu bar's Show / Hide Panel item now names ⌘⇧K (it used to name ⌘K, which no longer always toggles the panel). Hiding the panel by keyboard while working in it is now ⌘⇧K (or Esc with nothing else owning it, as before).
2. **Existing users are onboarded silently** when a Gemini key is saved: the Keychain item (existence check only) or the legacy plaintext copy `APIKeyStore` migrates. A key only in the environment or the backend's `.env` isn't "saved", so those owners see setup once; it prefills the key and Check Key finishes it. Open question below.
3. **First run skips the startup permission prompts** (accessibility / screen recording); setup asks on its own step. After setup or an early close the panel shows; the prompts run from the next launch.
4. **While setup is open the panel shortcut only tells setup** ("That works") and doesn't put the floating panel over the setup window.
5. **"Review Plan" for every proposed plan** (N = 1), on the `files propose` step. Nothing opens on its own (T04 open question 1).
6. **Full window = Timeline | Terminal, log only.** The composer stays in the floating panel (one composer, one focus target). The receipt is its own window (Task History); its Timeline / Terminal switch opens the full window.
7. **"Edit in Settings" lands in the panel's Settings overlay** (where the card is); from the full window it opens the Settings window.
8. **Settings scene hosts `SettingsWindowView` over a shared store** instead of `SettingsRootView`, which builds a private store: same view and data, so setup and the Settings window read the same `PermissionStore`.
9. **Attach Finder Selection / Read My Screen removed** from the composer's + menu and `/` commands (no backend item could add them; same ruling as T03's palette).
10. **Xcode project synced by script, not regenerated** (xcodegen would drop the owner's signing settings). macOS app + test targets only.
11. **No in-app receipt notification card.** The system notification covers a hidden panel; a visible panel shows the receipt at the end of the run.

## Security (unchanged)

- Real click, owner auth, latch: guard Allow still goes only through `model.guardChoice` → `takeRealClick`; the injected card adds no button, key, focus or Touch ID. All ComputerUse and T07 tests pass.
- Owner auth on cards: unchanged (`ApprovalCardModel`). Sharing a model can't skip it; a prompt is dropped (fail closed) when the last surface closes.
- Host-owned timeouts: no timer added; `.timedOut` comes only from the host; `ReportingApprovalResponder` never reports it.
- One answer per approval: one model per `approval_id`; double clicks across surfaces send one `tool.confirm`.
- Esc: only the newest pending card binds Esc; the full window shows one tab at a time; Esc never also stops a run while the palette or log is open.
- Sticky denials, ⌘⌥Esc, `Services/ComputerUse/Live/*`, `Services/Shell/*`, `Security/*`: not edited. Guard notification handling is forwarded unchanged.
- C23: a running row shows `shell.run`'s folder for display; Open in Terminal still uses only the finished `shell.done` folder through `TerminalCdLine`.
- C29 / C30: notes' Ask still only fills the composer (the focus request carries a caret, no text); the viewer's prompt is still `DocPrompt.compose`'s delimited block, now sent without borrowing the composer.
- Export writes only the file the owner picks in a save panel.

## Changed existing tests

- `Redesign/T02/TimelineLivePathTests.swift`: the inline card is the existing host over the shared model (`ApprovalCardHost(model: registry.model(…)`, Esc from the registry); the overlay opens through `AppNavigation` with the deep link.
- `Redesign/T02/ComposerModelTests.swift`: the two removed quick actions are asserted absent.
- `Redesign/T06/TerminalPanelSecurityTests.swift`: the waiting card is the host over the shared model; every "no second decision path" scan is kept.
- `Redesign/T08/NotesLivePathTests.swift`: `NotesComposerFocus.swift` is gone; Ask uses `ChatState.requestComposerFocus`, whose request carries no text; the "never sends" scan is kept.
- `Redesign/T09/DocViewerTests.swift`: the session uses `sendPrompt(text:extraInputPaths:)` and no longer borrows the composer.
No security assertion was removed or weakened.

## New tests (`Redesign/Integration/`, 42)

- Deep link lands on and pulses the rule (`EditInSettingsDeepLinkTests`: card rule id = Without Asking id; Settings hosted with an in-memory store consumes the link; pulse path).
- One Esc binding with several cards (`ApprovalWiringTests.onlyTheNewestPendingCardBindsEscape`, host scan).
- Shared model answers once (same instance for every surface; two clicks → one `tool.confirm`; plan window + chat card through `PlanReviewCoordinator`).
- `didOnboard` gating (`OnboardingGateTests`: matrix, fresh install, saved key, legacy key, first run skips prompts).
- Receipt notification routing doesn't touch guard notifications (`NotificationRoutingTests`).
- ⌘K opens the palette (`PaletteShortcutTests`: router, setup, menu item, welcome hint).
- Plus: host resolution, reported answers (never `.timedOut`), traffic lights, ⌘⌥N, composer focus, terminal observers / cwd, viewer prompt path, receipts, Settings scene, and `everyRemainingStubIsBackendBlocked`.

## Build / test

- `swift build --package-path ui`: clean; no warnings in touched files (only the pre-existing ones elsewhere).
- `swift build -c release --package-path ui`: Build complete, no errors and no warnings in touched files (release has no DEBUG, so no fixture is reachable from the live path).
- `swift test --package-path ui`: 1496 tests, 9 issues: the 8 known `AXElementMapTests` (`axWindow() → nil`) and `TerminalOpenInTerminalTests.aSlowProbeTimesOutToTheGenericWarning` (a 0.35 s timing check that took 3.2 s under full-suite load; passes alone). All 42 integration tests, all T07 / ComputerUse tests and every T0x suite pass.
- `xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp CODE_SIGNING_ALLOWED=NO`: BUILD SUCCEEDED (after adding the missing files). `xcodebuild test` wasn't tried (broken here, per CLAUDE.md).

## Requests

Resolved: T01 Q1 · T02 Q2, Q4, Q5 · T03 Q1–Q3 · T04 (window, shared card, `applyFinished`, T05 host init) · T05 → T13 (1–3) · T06 1–5, 7 · T07 Q1 · T08 Q1, Q2, Q3, Q5 · T09 Q1–Q3 · T10 (slot, notification click, window, actions, save-panel export) · T11 Q1, Q2 · T12 Q1, Q2.
Not T13's / not done: T01 Q2 (orchestrator note) · T02 Q6, T08 Q4, T09 Q4, T12 Q3 (backend R7 / R11 / R9 / R10) · T04 → F1 (`PlanReviewColors.info`, T04's) · T06 6 ANSI colours (low priority) · T07 Q2 (orchestrator) · T11 Q5 (`ShellAllowListRows` kept).

## Open questions

1. Owners whose key lives only in `.env` / the environment see setup once. Treat "app ran before" (e.g. `showInDock` already set) as onboarded too?
2. ⌘⇧K is now the "always hide/show the panel" key. Keep, or should Esc-to-hide be the documented way?
3. The traffic-light layout and the palette's ⌘K were not tried on a device (no app launch). The title-bar container is transparent; header clicks beside the buttons should pass through, but the on-device checklist should confirm.
4. Should the full window's Timeline tab get its own composer?
