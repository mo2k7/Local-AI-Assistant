# Wave 5 — Manual Xcode Project Wiring

Waves 1–4 delivered the Swift sources + tests + schemas + Python hooks. This wave is the set of **manual Xcode GUI steps** the user must perform to wire everything into the `AIAgent` project so the `AIAgentUI` app and the new `AIAgentIntents.appex` extension target both build and link `AIAgentCore`.

Each step below is deterministic — follow in order. Git-commit after each major step so incremental progress is recoverable.

---

## 1. Link `AIAgentCore` as a local Swift Package

The package lives at `ui/AIAgentCore/` (beside `ui/AIAgentUI/`, `ui/AIAgentWidget/`).

**Xcode → AIAgent project → Package Dependencies → +**

- **Add Local…** → select `ui/AIAgentCore/`.
- Product: `AIAgentCore`.
- Add to targets: `AIAgentUI`, `AIAgentWidget`. **Not** added to the new extension target yet — we create it in step 2.

After adding: `Package Dependencies` pane should list `AIAgentCore` with the right products checked.

Verify: build `AIAgentUI`; it should compile.

---

## 2. Create the `AIAgentIntents.appex` App Intents Extension target

**File → New → Target → App Intents Extension** (or Intents Extension → App Intents).

- Product Name: `AIAgentIntents`.
- Team / Organization Identifier: match the app's.
- Embed in Application: `AIAgentUI`.
- Language: Swift.
- Include UI Extension: **No** (we host the snippet in the main `AIAgentUI` app's `SiriAgentView`; App Intents run inside this extension but the snippet view is loaded from the main bundle).

After creation, Xcode scaffolds `AIAgentIntents/` with an `Info.plist` and a placeholder intent. Delete the placeholder.

**Target Membership surgery** — for each of these files, uncheck `AIAgentUI` membership and check `AIAgentIntents`:

```
ui/AIAgentUI/Intents/AskAgentIntent.swift
ui/AIAgentUI/Intents/SendQueryIntent.swift
ui/AIAgentUI/Intents/LaunchAgentIntent.swift
ui/AIAgentUI/Intents/GrantFolderAccessIntent.swift
ui/AIAgentUI/Intents/QuickActionIntents.swift
ui/AIAgentUI/Intents/ViewDocumentIntent.swift
ui/AIAgentUI/Intents/AgentShortcuts.swift
```

Link `AIAgentCore` to the `AIAgentIntents` target: **Target → AIAgentIntents → General → Frameworks → + → AIAgentCore**.

Verify: build. Extension target should compile standalone.

---

## 3. Move iOS services to `AIAgentCore/Sources/AIAgentCore/Services/`

The `SiriAgentEngine` references `ToolExecutorProtocol` (defined in `AIAgentCore/Intents/ResumeAgentTask.swift`) but the real implementations (`IOSToolExecutor`, `IOSGeminiService`, etc.) still live in `ui/AIAgentUI/Services/iOS/`.

Two options:

### 3a. Move the files (recommended long-term)

Drag-copy these files in Finder into `ui/AIAgentCore/Sources/AIAgentCore/Services/`:

```
IOSGeminiService.swift
IOSToolExecutor.swift          ← add ToolExecutorProtocol conformance
IOSKeychainService.swift
IOSNoteStore.swift
IOSPromptRouter.swift
IOSSessionStore.swift
BookmarkedFolderManager.swift
GeminiAPITypes.swift
```

Then:

- In Xcode, remove the references from `AIAgentUI` target and re-add from the new location as part of the `AIAgentCore` package.
- Update `public` visibility on all types that main app + extension must access.
- Update all main-app-side imports to `import AIAgentCore`.

### 3b. Adapter shim (faster, keeps current layout)

Leave the service files in `ui/AIAgentUI/Services/iOS/`. Create a new file `ui/AIAgentUI/Services/iOS/LLMProviderAdapter.swift`:

```swift
import AIAgentCore

extension IOSGeminiService: LLMProvider {
    public func sendPrompt(_ config: PromptConfigurationContract) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        // Adapt PromptConfigurationContract → existing PromptConfiguration,
        // translate sendPrompt's events → LLMStreamEvent.
        ...
    }
    public func cancelCurrentRequest() async { /* existing impl */ }
}

extension IOSToolExecutor: ToolExecutorProtocol {
    public func execute(tool: String, args: [String: Any], sessionID: UUID) async throws -> String {
        // Adapt existing execute(name:arguments:) signature, JSON-serialize result.
        ...
    }
}
```

This adapter lets the engine use the existing implementations without file moves. Downside: two targets (main app + extension) both need the adapter file, so shared code duplication.

**Choose 3a for clean hexagonal layout, 3b for minimal churn during Phase 1.**

---

## 4. Entitlements

### 4a. App Group (already partly set up, verify)

All three targets need the App Group `group.com.aiagent` enabled:

- `AIAgentUI` — ✓ should already be in `AIAgentUI.entitlements`.
- `AIAgentWidget` — ✓ should be in `AIAgentWidget.entitlements`.
- `AIAgentIntents` (new) — **add**. Go to target → Signing & Capabilities → + Capability → App Groups → add `group.com.aiagent`.

### 4b. Live Activities

Main app's `Info-iOS.plist` must include:

```xml
<key>NSSupportsLiveActivities</key>
<true/>
<key>NSSupportsLiveActivitiesFrequentUpdates</key>
<true/>
```

Widget target already supports this (since `AgentLiveActivityView.swift` is shipped).

### 4c. Background modes (main app)

Main app's Info.plist:

```xml
<key>UIBackgroundModes</key>
<array>
    <string>remote-notification</string>
    <string>processing</string>
</array>
```

`remote-notification` enables the silent-UNNotification wake from `HandoffCoordinator.escalate()`. `processing` reserves a task window for longer background execution (used by the main-app-side engine after handoff).

### 4d. NSUserActivityTypes (continuity)

Main app's Info.plist should declare the continuation user activity types:

```xml
<key>NSUserActivityTypes</key>
<array>
    <string>com.aiagent.siri.continuation</string>
    <string>com.aiagent.siri.permission-grant-resume</string>
</array>
```

---

## 5. Widget target: Live Activity

The widget file already exists (`ui/AIAgentWidget/AgentLiveActivityView.swift`) using a richer `AgentActivityAttributes` shape than Wave 1's.

**Reconcile the two shapes.** Two options:

### 5a. Replace widget attributes with Wave 1's

Edit `AgentLiveActivityView.swift` to use `AIAgentCore.AgentActivityAttributes`. Remove any local declaration of `AgentActivityAttributes` in the widget target. Map the richer rendering (progressText, totalSteps, etc.) onto the Wave 1 fields (currentAction, activeToolName, progressFraction).

### 5b. Keep both and pick per-rendering

If Wave 1's simpler attributes are insufficient for the widget's desired UI fidelity, extend `AIAgentCore.AgentActivityAttributes.ContentState` with additional fields and keep the widget using the extended shape.

---

## 6. Run the test plan

- `cd ui/AIAgentCore && swift test` — should report 376/0/1.
- Xcode → scheme `AIAgentUI` → build + run on iPhone simulator — app should launch.
- Xcode → scheme `AIAgentIntents` → build — extension should compile.
- On-device: trigger "Hey Siri, find my resume" — intent should fire.

---

## 7. Commit checkpoints

Suggested commit granularity after each step:

```
git commit -m "chore(xcode): link AIAgentCore package to AIAgentUI + AIAgentWidget"
git commit -m "chore(xcode): create AIAgentIntents.appex extension target"
git commit -m "chore(xcode): migrate intent files to AIAgentIntents target membership"
git commit -m "chore(xcode): add App Group + Live Activities entitlements to intents extension"
git commit -m "feat(siri): wire IOSGeminiService + IOSToolExecutor to AIAgentCore protocols"
```

---

## 7b. XCUITest target + accessibility identifiers

`tests/e2e/*.swift` expects a `AIAgentUITests` XCUITest target with the `ui/AIAgentUITests.xctestplan` test plan attached. In Xcode:

- **File → New → Target → UI Testing Bundle** → name `AIAgentUITests`, parent `AIAgentUI`.
- Add `tests/e2e/*.swift` as the test sources. Remove the auto-generated placeholder.
- Select the new target, **Build Phases → Compile Sources** — ensure all 6 Swift files are in the list.
- **Scheme → Edit Scheme → Test** → add `AIAgentUITests` + select `AIAgentUITests.xctestplan` from the drop-down.

The XCUI tests query views by ~30 accessibility identifiers (see `tests/e2e/XCUIHelpers.swift` for the full list, e.g. `onboarding.container`, `permissionCard.actionButton`, `simulator.fireButton`). These identifiers need to be added to the matching views — this is a fill-in step across:

- `ui/AIAgentUI/Views/Onboarding/FolderAccessOnboardingView.swift` — identifiers with the `onboarding.*` prefix
- `ui/AIAgentUI/Views/Settings/GrantedFoldersSettingsView.swift` — `grantedFolders.*` prefix
- `ui/AIAgentUI/Views/Siri/PermissionCard.swift` + `PermissionCardVariants.swift` — `permissionCard.*` prefix
- `ui/AIAgentUI/Views/Siri/SiriAgentView.swift` — `siriAgentView.*` prefix
- `ui/AIAgentUI/Debug/SiriSimulatorView.swift` — `simulator.*` prefix
- `ui/AIAgentUI/Views/InlineSettingsView.swift` — `debug.*` + `settings.*` prefix

Apply `.accessibilityIdentifier("<id>")` to the matching view. The test helper `XCUIHelpers.Identifiers` struct documents each expected ID.

The **app also needs to honor launch arguments** from the test plan: `-UI_TEST`, `-DEBUG_SIMULATOR`, `-FIXTURE_NAME`, `-PERMISSION_MODE`, and `AIAGENT_PRE_GRANTED_FOLDERS` environment variable. Add a `UITestLaunchArgumentsReader` in `AIAgentUIApp.swift` that parses these at `init` and routes them to the appropriate singletons (e.g., pre-populates `GrantStore`, toggles `SiriSimulatorController.permissionMode`, pre-selects the fixture name).

## 8. Deferred (Phase 2)

These are out-of-scope for the Wave 5 wiring:

- AppEntity declarations for agent search results (Phase 2 P2.2).
- IntentDonation feedback loop (P2.3).
- Per-tool allowlist UI in Settings (P2.5).
