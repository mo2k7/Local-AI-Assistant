# Siri App Intents — Phase 1 Redesign

**Status:** Approved design, ready for implementation plan
**Date:** 2026-04-16
**Platform:** iOS 26 only (`#if os(iOS)` throughout; `MACOSX_DEPLOYMENT_TARGET=14.0` is out-of-scope)
**Phases:** This document is Phase 1. Phase 2 and out-of-scope items live in `§A — Scope boundaries`.

---

## 0. Context, problem, goals

### 0.1 What exists today

The `ui/AIAgentUI/Intents/` directory already contains 8 App Intents, a `SiriAgentEngine` (807 LOC), a `SiriAgentView` snippet, an `AgentShortcuts` provider, and App Group-backed state via `AppGroupStorage`. A recent commit (`4d0b3aa`) added a folder-access confirmation modal. The infrastructure for "Siri invokes the agent" is partially wired.

### 0.2 What's broken

Despite the existing scaffolding, the user experience is broken in all four failure modes:

1. **Routing** — Siri often cannot find the app; phrases like "Ask AI Agent to…" route to Contacts because `Ask`/`Tell` are Siri-reserved verbs. `AgentShortcuts.swift` already acknowledges this in a comment but doesn't solve it.
2. **Timeout** — The 12s Siri ceiling frequently kills the agent before the tool-calling loop finishes. `SiriAgentEngine.finalizeTimedOutQuery` returns "AI Agent is still working on this" and discards the running work.
3. **Permission** — `grant_folder_access` attempts to present `UIDocumentPicker` from an App Intent extension context, where view-controller presentation is unreliable. Permission flows get swallowed or force the app to open.
4. **"Feel"** — Even when individual intents succeed, there is no live streaming: `SiriAgentView(snapshot:)` captures state once at `perform()` return, so the user sees a spinner for 10 seconds then one final dialog. The agent does not feel native inside Siri.

### 0.3 Goals

Build a Siri integration where:

- **Natural language just works.** No magic phrase required; Apple Intelligence schemas handle semantic routing.
- **Live progress is transparent.** The snippet streams events in real time while the agent is running.
- **Long tasks don't drop work.** At T=8s, the task escalates to a Live Activity and continues in the main app in the background.
- **Permissions feel inline.** Folder access prompts appear natively inside the Siri overlay via `IntentFile`, and the interrupted task auto-resumes after grant.
- **Destructive operations are accountable.** The LLM must state an explicit reason before any permission-gated operation; the user sees that reason verbatim before approving.
- **The app is a "complete" agent surface.** Schema intents don't do narrow actions — they hand off to the full agent loop so every invocation gets full capabilities.

### 0.4 Non-goals (explicit)

- macOS Siri integration (`MACOSX_DEPLOYMENT_TARGET=14.0`; weaker App Intents support; separate project).
- Intent consolidation (user chose to preserve all 8 intent names to avoid breaking donated Shortcuts).
- Streaming voice output during `perform()` (iOS platform constraint — Siri TTS only speaks final dialog).
- Apple Intelligence Writing Tools integration (separate surface, not on the Siri invocation path).
- Cross-device grant sync (requires CloudKit infra; out of scope for Phase 1).
- Shared / multi-user agent access (single-user model).

### 0.5 Quality bar

Phase 1 ships with **strict requirements**. No "TODO: Phase 2" comments in Phase 1 code paths for committed items. No visible seams between extension, main app, Siri overlay, and Live Activity. Every exit criterion in §B is verifiable before declaring Phase 1 done. Partial delivery of any committed item is a blocker, not an incremental ship.

---

## 1. Architecture

### 1.1 Three-tier structure

```
┌─────────────────────────────────────────────────────────────┐
│  AIAgentUI (main app)                                       │
│  - Floating panel, chat, settings, onboarding               │
│  - Plan Mode approval UI                                    │
│  - Permission pre-grant wizard                              │
│  - Debug Siri Simulator (DEBUG only)                        │
│  - Live Activity host (widget extension)                    │
│  - Silent-notification wake target for handoff              │
└──────────────┬──────────────────────────────────────────────┘
               │ links
               ▼
┌─────────────────────────────────────────────────────────────┐
│  AIAgentCore (new Swift Package)                            │
│  Progress/     — ProgressStore, AgentEvent, observer        │
│  Continuation/ — HandoffCoordinator, CapturedToolContext    │
│  LiveActivity/ — AgentActivityAttributes, AgentActivityView │
│  Security/     — PermissionBroker, PermissionReason,        │
│                  GrantStore, TierResolver, PlanModeBridge   │
│  Intents/      — IntentCopy, FallbackDialog,                │
│                  ResumeDecision, ResumeAgentTask,           │
│                  CancelAgentTaskIntent                      │
│  Errors/       — AgentError, ErrorComposer,                 │
│                  DispositionRouter, LastResortFallback      │
│  Services/     — IOSGeminiService, IOSToolExecutor,         │
│                  BookmarkedFolderManager, IOSKeychainService│
│                  (moved from ui/AIAgentUI/Services/iOS/)    │
│  AppGroup/     — AppGroupStorage (primitives only)          │
└──────────────┬──────────────────────────────────────────────┘
               │ links
               ▼
┌─────────────────────────────────────────────────────────────┐
│  AIAgentIntents.appex (new extension target)                │
│  - AskAgentIntent, SendQueryIntent, LaunchAgentIntent,      │
│    GrantFolderAccessIntent, QuickFileSearchIntent,          │
│    WebSearchIntent, CreateNoteIntent, ViewDocumentIntent,   │
│    CancelAgentTaskIntent                                    │
│  - AgentShortcuts (AppShortcutsProvider)                    │
│  - Cold-start budget: ~500ms vs ~2-3s full app              │
└─────────────────────────────────────────────────────────────┘
```

### 1.2 Why three tiers

- **Extension isolation** — iOS tears down extension processes aggressively but starts them fast. ~500ms cold start vs ~2-3s for the full SwiftUI app. Recovers ~2s of the 12s Siri budget.
- **Shared core package** — Gemini, tool executor, and engine logic run identically in extension and main app. No duplication; handoff between processes is state-only, not code-only.
- **Main app retains deep UX** — Floating panel, Plan Mode approval, multi-step settings. Siri is the speed/voice surface; the main app is the power surface. Both talk to the same core.

### 1.3 File migration plan

**Swift package `AIAgentCore` is new**. Initial contents:

```
Services/iOS/*.swift           → AIAgentCore/Services/
Intents/SiriAgentEngine.swift  → AIAgentCore/Progress/SiriAgentEngine.swift
Core/AppGroupStorage.swift     → AIAgentCore/AppGroup/AppGroupStorage.swift (reduced to primitives)
```

**Intents stay in `ui/AIAgentUI/Intents/` source-wise but target-membership moves to `AIAgentIntents.appex`**. This is an Xcode project setting, not a file-move — each `.swift` file's "Target Membership" checkbox changes from `AIAgentUI` to `AIAgentIntents` in `project.pbxproj`.

**Main app `AIAgentUI` target links `AIAgentCore` as a Swift Package dependency** via `Package.swift` (already exists at `ui/Package.swift`).

**Extension `AIAgentIntents.appex` links `AIAgentCore` as a dependency**.

### 1.4 Information flow — 3 scenarios

**Scenario A: Siri query finishes in ≤10s (happy path)**

```
User → Siri → AIAgentIntents.appex → AIAgentCore.SiriAgentEngine
           → Gemini API
           → tool calls → AIAgentCore.IOSToolExecutor → Gemini response
           → stream events → AIAgentCore.ProgressStore (App Group + Darwin)
           → snippet view (in Siri overlay) observes ProgressStore → re-renders live
           → perform() returns with dialog + snippet view
```

**Scenario B: Siri query exceeds 10s, escalates at T=8s**

```
… same as A until T=8s …
Extension at T=8s:
  → writes ContinuationMarker to App Group
  → posts silent UNNotification to main app bundle ID
  → starts ActivityKit Live Activity
  → perform() returns to Siri at T=10s with "watch the Dynamic Island"
  → extension suspends
Main app:
  → wakes from silent notification
  → reads ContinuationMarker
  → constructs fresh SiriAgentEngine with captured context
  → holds beginBackgroundTask + active Live Activity → extended execution time
  → continues streaming events to same ProgressStore
  → Live Activity view observes ProgressStore → re-renders in Dynamic Island
  → task completes → Activity.update(.complete) → posts visible notification
```

**Scenario C: Permission required mid-query**

```
Extension reaches a tool call gated by PermissionBroker:
  → Broker detects missing grant → emits ProgressStore.apply(.permissionNeeded(reason))
  → snippet renders PermissionCard with LLM-authored reason
  → user taps "Choose Folder" / "Allow" / "Deny"
  → card button invokes GrantFolderAccessIntent (IntentFile parameter)
  → iOS presents native picker in Siri overlay
  → user picks; GrantStore records grant; auto-resume via ResumeAgentTask
  → CapturedToolContext replays the blocked tool call with grant in place
  → LLM sees tool result as if it had succeeded originally
```

---

## 2. Intent surface & Apple Intelligence schemas

### 2.1 Preservation decision

All 8 existing intents preserved by name. Rationale: users may have donated Shortcuts that reference these intent names; renaming breaks their workflows silently. Internals rewired, external surface stable.

### 2.2 Schema mapping

| # | Intent | Schema | Purpose |
|---|--------|--------|---------|
| 1 | `AskAgentIntent` | Custom | Primary freeform entry; calls `SiriAgentEngine.submitQuery()` |
| 2 | `SendQueryIntent` | Custom | Follow-up in existing session; threads via `sessionID` parameter |
| 3 | `LaunchAgentIntent` | Custom | "Open AI Agent" + optional initial query |
| 4 | `GrantFolderAccessIntent` | Custom | Inline folder picker, auto-resume after grant |
| 5 | `QuickFileSearchIntent` | `@AssistantIntent(schema: .files.search)` | Apple Intelligence routes "find my resume" here |
| 6 | `WebSearchIntent` | `@AssistantIntent(schema: .browser.search)` | "Look up X online" |
| 7 | `CreateNoteIntent` | `@AssistantIntent(schema: .notes.create)` | "Jot down…" |
| 8 | `ViewDocumentIntent` | `@AssistantIntent(schema: .files.openFile)` | "Show me that file" (full AppEntity support is Phase 2) |
| 9 | `CancelAgentTaskIntent` | Custom | Invoked from Live Activity [Cancel] button; not voice-facing |

### 2.3 Schema behavior: always delegate to full agent

**Critical rule**: schema intents are routing hints only. They MUST NOT perform narrow actions and return.

Example skeleton for `QuickFileSearchIntent`:

```swift
@AssistantIntent(schema: .files.search)
struct QuickFileSearchIntent: AppIntent {
    static let openAppWhenRun = false

    @Parameter var criteria: StringSearchCriteria  // Apple's schema-prescribed shape
    @Parameter var sessionID: String?

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        // Extract Apple Intelligence's parsed query + original text
        let originalText = criteria.term ?? ""
        let schemaHint = "Apple Intelligence parsed this as files.search with criteria=\(criteria)"

        // Build agent prompt: original text + routing hint
        let prompt = """
        User asked: \(originalText)
        Routing context: \(schemaHint)
        Decide what to do. The query may require file search + summary + further tools.
        """

        // Hand off to full agent loop
        let engine = SiriAgentEngine(session: SiriSession.resolveOrCreate(id: sessionID))
        let response = await engine.submitQuery(prompt, originSchema: .filesSearch)

        return .result(dialog: "\(response.dialog)") {
            SiriAgentView(observer: engine.storeObserver)
        }
    }
}
```

The LLM receives the original user text + the schema hint and decides whether to call `search_files`, `read_document` + `search_files`, or a multi-tool chain.

**Why this matters**: if the user says "find my resume and summarize it," Apple Intelligence routes to `QuickFileSearchIntent` via `.files.search` — but the user wants both search AND summarize. Narrow-action intents would drop the summarize half. Full delegation preserves the user's intent regardless of routing.

### 2.4 Parameter conformance audit

Each schema-adopting intent must conform to Apple's prescribed parameter shape. The implementation plan must, per schema-adopting intent:

1. Look up the iOS 26 SDK's exact parameter requirements for the schema (e.g., `AssistantSchema.Files.Search.Parameters`).
2. Declare `@Parameter` vars matching those shapes exactly — do not substitute custom types.
3. At the boundary between the intent's parameters and `IOSToolExecutor`'s tool arguments, write a translation layer (`IntentParameterAdapter.swift`). This keeps the tool implementation stable while the intent conforms to Apple's schema.

The adapter for each intent is a pure function: `Apple-shaped params → iOS tool arg dictionary`.

### 2.5 Snippet copy — action-oriented, natural only

Every snippet state renders action language, never technical:

| Event | Snippet header |
|-------|----------------|
| `.routed(schema:, originalText:)` | "Understanding your request…" |
| `.thinking` | "Thinking…" |
| `.toolStart(name: "search_files")` | "Searching your files…" |
| `.toolStart(name: "read_document")` | "Reading your document…" |
| `.toolStart(name: "browse_web")` | "Looking up the web…" |
| `.toolStart(name: "manage_notes", action: "create")` | "Writing a note…" |
| `.toolStart(name: "apply_ops")` | "Doing the thing…" (final copy in `IntentCopy.swift`) |
| `.toolProgress(detail: "Page 3 of 12")` | (subtitle line under header) |
| `.textDelta` | Accumulated text in body |
| `.complete` | Result text (header fades) |

No "Apple Intelligence", "schema", "routing", or intent-class names exposed.

### 2.6 Phrase strategy

`AppShortcutsProvider` phrases remain important for non-Apple-Intelligence fallback and Shortcuts app discoverability. Current `AgentShortcuts.swift` has 5 entries; expand to 9:

```swift
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskAgentIntent(), phrases: [
            "Search with \(.applicationName)",
            "Use \(.applicationName)",
            "Query \(.applicationName)",
            "\(.applicationName) help",
            "\(.applicationName) search",
            "Chat with \(.applicationName)",
            "Run \(.applicationName)",
            "Have \(.applicationName) do it",
        ], shortTitle: "Query AI Agent", systemImageName: "brain.head.profile")

        AppShortcut(intent: SendQueryIntent(), phrases: [
            "Continue with \(.applicationName)",
            "\(.applicationName) follow up",
        ], shortTitle: "Continue", systemImageName: "arrow.triangle.2.circlepath")

        AppShortcut(intent: LaunchAgentIntent(), phrases: [
            "Launch \(.applicationName)",
            "Start \(.applicationName)",
            "Open \(.applicationName)",
            "Activate \(.applicationName)",
        ], shortTitle: "Launch Agent", systemImageName: "brain")

        AppShortcut(intent: GrantFolderAccessIntent(), phrases: [
            "Give \(.applicationName) folder access",
            "Grant access for \(.applicationName)",
            "\(.applicationName) new folder",
        ], shortTitle: "Grant Folder Access", systemImageName: "folder.badge.plus")

        AppShortcut(intent: QuickFileSearchIntent(), phrases: [
            "Search files with \(.applicationName)",
            "Find files in \(.applicationName)",
            "\(.applicationName) find file",
        ], shortTitle: "Search Files", systemImageName: "doc.text.magnifyingglass")

        AppShortcut(intent: WebSearchIntent(), phrases: [
            "Search the web with \(.applicationName)",
            "Browse with \(.applicationName)",
            "\(.applicationName) web search",
        ], shortTitle: "Web Search", systemImageName: "globe")

        AppShortcut(intent: CreateNoteIntent(), phrases: [
            "Create a note with \(.applicationName)",
            "Write a note in \(.applicationName)",
            "\(.applicationName) new note",
        ], shortTitle: "Create Note", systemImageName: "note.text.badge.plus")

        AppShortcut(intent: ViewDocumentIntent(), phrases: [
            "Show the \(.applicationName) document",
            "View that file in \(.applicationName)",
        ], shortTitle: "View Document", systemImageName: "doc.text")
    }
}
```

Phrases avoid the Siri-reserved verbs (Ask/Tell/Call/Message/Send) that route to Contacts. All phrases contain `\(.applicationName)` per Apple requirements.

Localization: all phrases pass through `ui/AIAgentUI/Resources/AppShortcuts.xcstrings` (already exists).

### 2.7 Onboarding: no magic phrase instruction

The main app's onboarding flow MUST NOT tell users to say specific phrases. Acceptable copy: *"Just tell Siri what you want — it knows about AI Agent."* Unacceptable copy: *"Say 'Search with AI Agent' to start."*

If users ask "how do I invoke this from Siri?", the help text explains that Apple Intelligence will route natural requests and optionally lists example phrasings — framed as examples, not requirements.

### 2.8 `IntentCopy.swift` — centralized natural-language mapping

New file `AIAgentCore/Intents/IntentCopy.swift` exports a single function:

```swift
enum IntentCopy {
    /// Maps an agent event to the user-facing header shown in the snippet.
    /// All strings are natural, action-oriented, localized.
    static func header(for event: AgentEvent) -> LocalizedStringResource { … }

    /// Maps a permission reason to the card's action-verb button text.
    static func actionButton(for reason: PermissionReason) -> LocalizedStringResource { … }

    /// Maps an AgentError variant to the dialog string (composed with partial state).
    static func errorDialog(for error: AgentError, partial: PartialState?) -> LocalizedStringResource { … }
}
```

This is the single source for user-facing strings; scattered string literals in views are a bug. Enforced by SwiftLint rule flagging `Text("…")` literals in Siri-adjacent views (they must use `IntentCopy`).

---

## 3. Live streaming progress store

### 3.1 Why this exists

Current `SiriAgentView(snapshot:)` is a frozen snapshot captured once at `perform()` return. The view cannot re-render during the agent's execution. Meanwhile, `AppGroupStorage.siri*` properties are mutated directly from 8 call sites inside `SiriAgentEngine`, with fragile invariants — `finalizeTimedOutQuery` / `finalizeFailedQuery` exist partly to manually resync drifted state.

### 3.2 `ProgressStore` — the single source of truth

`AIAgentCore/Progress/ProgressStore.swift`:

```swift
@MainActor
@Observable
final class ProgressStore {
    static let shared = ProgressStore.load()

    private(set) var sessions: [UUID: SiriSession] = [:]
    private(set) var activeSessionID: UUID?

    private let appGroup = "group.com.aiagent"
    private let defaults: UserDefaults
    private var throttleBuffer: [AgentEvent] = []
    private var lastFlush: Date = .distantPast

    /// Apply an event to the current session. Only mutation path.
    func apply(_ event: AgentEvent, sessionID: UUID? = nil) { … }

    /// Lookup a session by ID (for resume).
    func session(id: UUID) -> SiriSession? { … }

    /// Load persisted state from App Group on init.
    static func load() -> ProgressStore { … }

    /// Flush buffered events + post Darwin notification.
    private func flush() { … }
}
```

**`SiriSession`** — the per-session state:

```swift
struct SiriSession: Codable, Identifiable {
    let id: UUID
    var status: SessionStatus
    var currentAction: String        // "Finding your resume…"
    var responseText: String
    var activeTool: ToolProgress?
    var permissionPrompt: PermissionReason?
    var history: [ChatMessage]
    var toolResults: [ToolCallRecord]
    var grantedPermissions: [PermissionGrantID]
    var startedAt: Date
    var lastUpdated: Date
}

enum SessionStatus: Codable, Equatable {
    case idle
    case executing
    case awaitingPermission(tool: String, resource: ResourceIdentifier)
    case resuming
    case suspended(reason: SuspendReason, at: Date)
    case complete
    case aborted
    case archived(reason: ArchiveReason)
}

enum SuspendReason: String, Codable {
    case timeout, handoffFailed, networkUnreachable, userCancelled, backgroundBudgetExhausted
}
```

Session retention: last 5 sessions kept in memory + persisted. Older evicted LRU.

### 3.3 `AgentEvent` — 10-case taxonomy

```swift
enum AgentEvent: Codable, Sendable {
    case routed(schema: RoutingSchema, originalText: String)
    case thinking
    case toolStart(name: String, humanStatus: String)
    case toolProgress(name: String, detail: String)
    case toolEnd(name: String, summary: String)
    case textDelta(String)
    case permissionNeeded(PermissionReason)
    case error(AgentError)
    case complete(finalText: String)
    case cancelled(reason: CancelReason)
}
```

This is the ONLY mutation API. `ProgressStore.apply(_ event:)` is the only method that writes to the store. All previous direct mutations to `AppGroupStorage.siri*` are removed.

### 3.4 Throttling + coalescing

`ProgressStore.apply` behavior by event type:

| Event | Flush behavior |
|-------|----------------|
| `.textDelta` | Buffered; flushed at max 20Hz (every 50ms) |
| `.toolStart`, `.toolEnd`, `.permissionNeeded`, `.error`, `.complete`, `.cancelled` | Immediate flush (no buffering) |
| `.thinking`, `.toolProgress`, `.routed` | Immediate flush |

Forced checkpoint: a timer fires every 2s and forces a flush regardless of buffer state. Defensive against stalled event streams.

Coalescing semantics for `.textDelta`: multiple deltas within a 50ms window concatenate into a single `responseText` append before write. The serialized plist contains the accumulated string, not individual deltas.

### 3.5 Cross-process notification — primary + fallback

**Primary**: `CFNotificationCenterPostNotification(darwinCenter, "com.aiagent.siri.progress.updated", nil, nil, true)` after every flush. Extension-hosted perform() posts; snippet view in Siri overlay observes via `CFNotificationCenterAddObserver`.

**Fallback**: snippet view's observer also polls App Group UserDefaults every 500ms while visible. If the last-read timestamp drifts >500ms from the store's `lastUpdated`, reload. Masks any Darwin delivery gap.

The polling cost is ~1 plist read per 500ms — negligible.

### 3.6 `ProgressStoreObserver` — snippet-side subscriber

`AIAgentCore/Progress/ProgressStoreObserver.swift`:

```swift
@Observable
@MainActor
final class ProgressStoreObserver {
    private(set) var snapshot: SessionSnapshot

    init(sessionID: UUID) {
        self.snapshot = Self.loadFromAppGroup(sessionID: sessionID)
        self.registerDarwinObserver()
        self.startPollingFallback()
    }

    private func registerDarwinObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let callback: CFNotificationCallback = { _, observer, _, _, _ in
            guard let observer = observer else { return }
            let this = Unmanaged<ProgressStoreObserver>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in this.reloadFromAppGroup() }
        }
        CFNotificationCenterAddObserver(
            center, Unmanaged.passUnretained(self).toOpaque(), callback,
            "com.aiagent.siri.progress.updated" as CFString, nil, .deliverImmediately
        )
    }

    private func reloadFromAppGroup() { self.snapshot = Self.loadFromAppGroup(sessionID: snapshot.id) }

    private func startPollingFallback() {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await reloadFromAppGroup()
            }
        }
    }
}
```

SwiftUI `SiriAgentView` binds to this observer:

```swift
struct SiriAgentView: View {
    @State private var observer: ProgressStoreObserver

    init(sessionID: UUID) {
        self._observer = State(initialValue: ProgressStoreObserver(sessionID: sessionID))
    }

    var body: some View {
        VStack {
            HeaderView(action: observer.snapshot.currentAction, tool: observer.snapshot.activeTool)
            StreamingTextView(text: observer.snapshot.responseText)
            if let prompt = observer.snapshot.permissionPrompt {
                PermissionCard(reason: prompt)
            }
            FollowUpsBar(suggestions: observer.snapshot.followUps)
        }
    }
}
```

Swift Observation (iOS 17+) ensures each `observer.snapshot` mutation triggers exactly the views depending on changed properties. No full tree re-render.

### 3.7 Session resume semantics

`SendQueryIntent` accepts a `sessionID` parameter. On invocation:

1. `ProgressStore.shared.session(id: sessionID)` retrieves the session.
2. Session status checked:
   - `.executing` — new query attaches to in-flight stream (observer reads live state).
   - `.awaitingPermission` — intent is a grant-flow re-entry; `ResumeAgentTask` loads `CapturedToolContext`.
   - `.suspended` — new message appended to history; engine re-runs with full context.
   - `.complete` — new message starts a fresh turn in the same session.
   - `.archived` / `.aborted` — new session created; old session referenced only for history display.

### 3.8 File layout for §3

```
AIAgentCore/Progress/
  ProgressStore.swift             — the store
  ProgressStoreObserver.swift     — snippet-side subscriber
  AgentEvent.swift                — 10-case enum
  SiriSession.swift               — session record type
  AppGroupBridge.swift            — UserDefaults encode/decode + Darwin post
```

Rewrites:

```
ui/AIAgentUI/Views/Siri/SiriAgentView.swift  — consumes observer, not snapshot
AIAgentCore/Services/SiriAgentEngine.swift   — emits events via apply(_:) only
AIAgentCore/AppGroup/AppGroupStorage.swift   — primitives only (api key, etc.); session state removed
```

---

## 4. Budget ladder + Live Activity escalation

### 4.1 The Phase 1 contract

> **Work in progress is never lost.** Tasks ≤10s finish inline in Siri. Tasks >10s escalate at T=8s to a Live Activity (Dynamic Island + Lock Screen) with the agent continuing in the main app in background; user sees progress live + receives a tap-to-continue notification on completion.

### 4.2 Budget ladder

`SiriAgentEngine.perform()` uses a 5-milestone ladder. Inject a `Clock` protocol for deterministic testing (real `Date()` in production, `SimulatedClock` in Debug Siri Simulator).

| Wall time | Behavior |
|-----------|----------|
| T=0s | `perform()` starts. Emit `.routed(schema, originalText)`. Session marked `.executing`. |
| T=3s | Liveness probe. If no events emitted yet, emit `.thinking` so snippet shows activity. |
| T=5s | Heartbeat. If no progress events in past 2s, flip `prefer-early-exit = true` internally. |
| T=8s | **Escalation point.** If task not complete: start Live Activity, post handoff, prepare early return. |
| T=10s | **Hard return to Siri.** Cancel extension's agent task (state preserved), return dialog + snippet. |
| T=12s | Siri's hard kill. Never reached under normal flow; diagnostic if it is. |

### 4.3 Escalation flow (step-by-step, T=8s)

```swift
// Inside SiriAgentEngine (running in extension)
if clock.elapsed >= 8 && !progressStore.isComplete {
    await escalateToMainApp()
}

func escalateToMainApp() async {
    // 1. Capture current context
    let marker = ContinuationMarker(
        sessionID: session.id,
        capturedHistory: progressStore.session.history,
        toolResultsSoFar: progressStore.session.toolResults,
        originalQuery: session.originalQuery,
        partialResponseText: progressStore.session.responseText,
        grantsActive: grantStore.activeGrants(for: session.id),
        capturedAt: clock.now
    )

    // 2. Write marker to App Group
    try await appGroupBridge.writeContinuationMarker(marker)

    // 3. Start Live Activity
    let attributes = AgentActivityAttributes(sessionID: session.id)
    let initialState = AgentActivityContentState.fromSession(progressStore.session)
    activityHandle = try Activity<AgentActivityAttributes>.request(
        attributes: attributes,
        contentState: initialState,
        pushType: nil
    )

    // 4. Schedule silent notification to wake main app
    let content = UNMutableNotificationContent()
    content.contentAvailable = 1   // silent
    content.userInfo = ["continuation_marker_id": marker.id.uuidString]
    content.categoryIdentifier = "com.aiagent.continuation"
    let request = UNNotificationRequest(
        identifier: "continuation-\(marker.id)",
        content: content,
        trigger: nil   // deliver immediately
    )
    try await UNUserNotificationCenter.current().add(request)

    // 5. Mark session as migrating
    progressStore.apply(.handoffInitiated, sessionID: session.id)

    // 6. Cancel extension's agent task (main app takes over)
    agentTask.cancel()
}
```

### 4.4 Main-app reception (wake + resume)

`ui/AIAgentUI/App/AppDelegate.swift` extends `didReceiveRemoteNotification`:

```swift
func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable : Any]
) async -> UIBackgroundFetchResult {
    guard let markerIDString = userInfo["continuation_marker_id"] as? String,
          let markerID = UUID(uuidString: markerIDString) else {
        return .noData
    }
    return await HandoffCoordinator.shared.resume(markerID: markerID)
}
```

`HandoffCoordinator.resume`:

1. Reads `ContinuationMarker` from App Group.
2. Begins `beginBackgroundTask(expirationHandler:)` — extends to ~30s.
3. Active Live Activity grants additional execution time beyond 30s for as long as it's updating.
4. Constructs fresh `SiriAgentEngine` with captured history + tool results + grants.
5. Calls `engine.resume()` — re-enters the Gemini request from the captured point.
6. Events stream to the same `ProgressStore.sessions[markerID]` — Live Activity observer re-renders.
7. On completion: `Activity.update(state: .complete)`; post visible notification with [Continue in Siri] + [Open result] actions; clear marker from App Group; end background task.

### 4.5 Process-agnostic engine

`SiriAgentEngine` must run identically in extension or main app. It:

- Holds references to `ProgressStore`, `IOSToolExecutor`, `PermissionBroker`, `IOSGeminiService`.
- Does not reference `UIApplication` or `ExtensionContext`.
- Takes a `HostContext` enum at init: `.extension` or `.mainApp` — used only for logging and fallback decisions (e.g., which error dialog to show).

Handoff is state migration only — the `SiriAgentEngine` instance in the extension dies at handoff; a fresh instance in the main app takes over.

### 4.6 Live Activity UI

`AIAgentCore/LiveActivity/AgentActivityAttributes.swift`:

```swift
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: SessionStatus
        var currentAction: String
        var responseText: String
        var activeTool: ToolProgress?
        var permissionPrompt: PermissionReason?
    }
    let sessionID: UUID
    let originalQuery: String
}
```

`ui/AIAgentWidget/AgentLiveActivityWidget.swift`:

```swift
struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            // Lock Screen / Banner UI
            VStack(alignment: .leading) {
                Text(context.state.currentAction).font(.headline)
                Text(context.state.responseText).font(.caption).lineLimit(3)
                if context.state.permissionPrompt != nil {
                    Button("Continue in app", intent: OpenAgentIntent(sessionID: context.attributes.sessionID))
                }
            }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "brain") }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: CancelAgentTaskIntent(sessionID: context.attributes.sessionID.uuidString)) {
                        Image(systemName: "xmark.circle")
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.currentAction).font(.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.responseText).lineLimit(2)
                }
            } compactLeading: {
                Image(systemName: "brain")
            } compactTrailing: {
                ProgressView().controlSize(.mini)
            } minimal: {
                Image(systemName: "brain")
            }
        }
    }
}
```

The Widget target already exists (`ui/AIAgentWidget/`); this adds a Live Activity configuration alongside existing widgets.

### 4.7 `CancelAgentTaskIntent`

Invoked from Live Activity [Cancel] button (DynamicIsland expanded trailing):

```swift
struct CancelAgentTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Cancel AI Agent Task"
    static let openAppWhenRun = false

    @Parameter var sessionID: String

    func perform() async throws -> some IntentResult {
        let id = UUID(uuidString: sessionID)!
        // Write cancel signal to App Group
        await AppGroupBridge.shared.writeCancelSignal(sessionID: id)
        // Main app's engine polls the signal and calls engine.cancel()
        // Live Activity ends with complete(reason: .cancelled)
        return .result()
    }
}
```

Main app's `SiriAgentEngine` polls the cancel signal every 200ms while executing. On signal, calls `Task.cancel()` + `geminiService.cancelCurrentRequest()` + emits `.cancelled(.userCancelledViaActivity)` to ProgressStore.

### 4.8 Six fallback paths

| Failure | Behavior |
|---------|----------|
| Live Activity quota exhausted (iOS allows ~8 active per app) | `Activity.request` throws; skip Activity, still write continuation marker, post visible notification "I'll notify you when I'm done." |
| Live Activities disabled in device Settings | `ActivityAuthorizationInfo().areActivitiesEnabled == false`; same notification-only fallback |
| Silent notification delivery fails (system throttled) | Main app doesn't wake. Extension's `perform()` returned already. Session status set to `.suspended(reason: .handoffFailed)`. Next Siri invocation sees suspended session and resumes conversationally. |
| Main app already running, re-invocation while task executing | New intent checks `ProgressStore.session(id:).status` — if `.executing`, attaches observer, renders live snippet of in-progress work. Does not start second query. |
| Main app background budget exhausted | `beginBackgroundTask` expiration handler fires; engine emits `.error(.backgroundBudgetExhausted)`; session status `.suspended`; Live Activity updates "Paused — open to continue"; tapping Live Activity foregrounds main app, resumes. |
| Handoff marker written but main app crashes before reading | On next main-app launch, `HandoffCoordinator.checkStaleMarkers()` detects marker older than 10s without successful resume, archives session with `.handoffFailed`, shows non-blocking banner in main app. |

### 4.9 Pre-flight complexity hint

Before `geminiService.sendPrompt` is called, a heuristic scores the query:

```swift
func estimateComplexity(_ query: String, history: [ChatMessage]) -> Complexity {
    var score = 0
    if query.contains(/\b(and|then|also|after that)\b/) { score += 1 }   // compound
    if query.contains(/\b(organize|move|delete|rename|apply|execute)\b/) { score += 2 }
    if history.count > 3 { score += 1 }
    if query.count > 200 { score += 1 }
    return score >= 2 ? .likely_long : .likely_short
}
```

If `.likely_long`, prepend to system prompt: *"Tight Siri budget. Return a useful partial response within 8 seconds even if the task isn't complete. Partial answers should be honest about what's done vs. pending, and the user will see continued progress in the Dynamic Island."*

### 4.10 File layout for §4

```
AIAgentCore/Continuation/
  ContinuationMarker.swift
  HandoffCoordinator.swift
  CapturedToolContext.swift    (shared with §6 auto-resume)

AIAgentCore/LiveActivity/
  AgentActivityAttributes.swift
  AgentActivityView.swift

AIAgentCore/Intents/
  CancelAgentTaskIntent.swift
  FallbackDialog.swift
  ResumeDecision.swift

ui/AIAgentWidget/
  AgentLiveActivityWidget.swift

Modified:
ui/AIAgentUI/App/AppDelegate.swift
ui/AIAgentUI/App/Info-iOS.plist  (background modes: remote-notification, processing)
ui/AIAgent.xcodeproj/project.pbxproj  (entitlements: Live Activities + background modes)
AIAgentCore/Services/SiriAgentEngine.swift  (budget ladder, escalation branch)
```

---

## 5. Permission attestation model

### 5.1 The rule

> Before any destructive or permission-gated operation runs, the LLM must produce a structured reason via the `request_permission` pseudo-tool. The user sees that reason verbatim (in natural language) in the Siri overlay and explicitly approves or denies. All permission-gated tool calls pass through `PermissionBroker`. Bypass attempts are logged as policy violations and abort the session.

### 5.2 5-tier security model

| Tier | Attestation | UI treatment |
|------|-------------|--------------|
| **T0 — Auto** | None | Silent; audit log only |
| **T1 — Notice** | Required; auto-approved after 3s unless denied | Single-line banner in snippet; no blocking |
| **T2 — Confirm** | Required; [Allow] [Deny] buttons | Permission card; blocks progress |
| **T3 — Destructive** | Required; action-verb button ("Delete 3 files") + red accent | Prominent warning card |
| **T4 — Critical** | Required; two-tap confirm | Full-overlay warning + affected-paths list |

### 5.3 Structured `PermissionReason`

```swift
struct PermissionReason: Codable, Sendable, Identifiable {
    let id: UUID
    let tool: String
    let action: String                    // "Delete", "Move", "Read", "Create"
    let resource: ResourceIdentifier      // typed
    let purpose: String                   // LLM-authored prose
    let consequence: String               // "If denied: I'll show you the list instead"
    let scope: GrantScope
    let tier: SecurityTier
    let requestedAt: Date
    let sessionID: UUID
}

enum ResourceIdentifier: Codable, Sendable, Equatable {
    case filePath(String)
    case folder(String)
    case domain(String)
    case note(id: String)
    case calendarEvent(id: String)
    case contact(id: String)
    case planID(UUID)
    case composite([ResourceIdentifier])
}

enum GrantScope: String, Codable {
    case single       // this tool call only
    case session      // active Siri session
    case remember     // persistent until user revokes
    case resource     // for this specific resource, forever
}

enum SecurityTier: String, Codable, Comparable {
    case t0, t1, t2, t3, t4
    static func < (a: Self, b: Self) -> Bool { a.ordinal < b.ordinal }
}
```

### 5.4 `PermissionBroker` — single choke point

```swift
final class PermissionBroker {
    static let shared = PermissionBroker()
    private let grantStore = GrantStore.shared
    private let tierResolver = TierResolver()
    private let auditLogger = AuditLogger.shared

    /// Authorize a tool call. Must wrap every execute().
    func authorize(
        tool: String,
        args: [String: Any],
        sessionID: UUID
    ) async throws -> AuthorizationToken {
        // 1. Resolve tier
        let baseTier = tierResolver.defaultTier(for: tool)
        let finalTier = tierResolver.resolveTier(baseTier: baseTier, tool: tool, args: args)

        // 2. Check existing grants
        if let grant = grantStore.findMatching(tool: tool, args: args, sessionID: sessionID) {
            auditLogger.log(.grantConsumed(grantID: grant.id, tool: tool))
            return AuthorizationToken(sessionID: sessionID, grantID: grant.id)
        }

        // 3. T0 → proceed without attestation
        if finalTier == .t0 {
            auditLogger.log(.toolAuthorizedT0(tool: tool))
            return AuthorizationToken(sessionID: sessionID, grantID: nil)
        }

        // 4. T1+ requires attestation
        guard let reason = await requestAttestationFromLLM(tool: tool, args: args, tier: finalTier) else {
            throw PermissionError.attestationRequired
        }

        // 5. Surface to user
        return try await surfacePermission(reason: reason, sessionID: sessionID)
    }

    private func surfacePermission(reason: PermissionReason, sessionID: UUID) async throws -> AuthorizationToken {
        ProgressStore.shared.apply(.permissionNeeded(reason), sessionID: sessionID)
        let userResponse = await awaitUserResponse(reasonID: reason.id, tier: reason.tier)
        switch userResponse {
        case .allowed(let scope):
            let grant = grantStore.createGrant(reason: reason, scope: scope)
            auditLogger.log(.permissionGranted(grantID: grant.id, reason: reason))
            return AuthorizationToken(sessionID: sessionID, grantID: grant.id)
        case .denied:
            auditLogger.log(.permissionDenied(reason: reason))
            throw PermissionError.userDenied(resource: reason.resource)
        }
    }
}
```

### 5.5 The `request_permission` pseudo-tool

Schema at `schemas/request_permission.json`:

```json
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "type": "object",
  "required": ["tool", "action", "resource", "purpose", "consequence", "scope"],
  "properties": {
    "tool": { "type": "string", "enum": ["search_files","read_document","browse_web","read_screen","apply_ops","open_item","create_dir","gen_image","manage_notes","metadata","plan_ops","planner"] },
    "action": { "type": "string", "minLength": 3, "maxLength": 40 },
    "resource": { "$ref": "#/definitions/resourceIdentifier" },
    "purpose": { "type": "string", "minLength": 20, "maxLength": 500 },
    "consequence": { "type": "string", "minLength": 10, "maxLength": 300 },
    "scope": { "type": "string", "enum": ["single","session","remember","resource"] }
  }
}
```

Validation rejects blank/too-short purposes — the LLM cannot submit "just allow it" as a reason.

System prompt addition (in `agent_host/system_prompt.py`):

```
## Permission attestation protocol

Before any tool call at tier T1 or higher (see schema.security.tier), you must
call `request_permission` with a structured reason. The user sees your purpose
and consequence text verbatim — be truthful and specific.

Fields:
- tool: tool name you will call
- action: verb phrase ("Delete", "Move", "Create")
- resource: typed identifier (file path, folder, URL, note ID)
- purpose: why the user benefits (20-500 chars)
- consequence: what happens if denied (10-300 chars, concrete not generic)
- scope: smallest reasonable (.single > .session > .remember > .resource)

For destructive ops (T3/T4), explain what's affected and why the user won't regret allowing.
If denied, adapt your plan. Do not retry identical permission more than once per session.
Prefer one attestation per operation; batch only when permissions are logically coupled.
```

### 5.6 4 grant scopes

| Scope | Duration | Availability |
|-------|----------|--------------|
| `.single` | This tool call | All tiers |
| `.session` | Active Siri session | T1, T2 only |
| `.remember` | Persistent until revoked | T1, T2 only |
| `.resource` | For this specific resource, forever | T1, T2 only |

T3/T4 force `.single` regardless of LLM request — downgrade silently, log the downgrade.

### 5.7 Cross-process grant persistence

`GrantStore.swift` persists grants in two stores:

- Session-scoped grants → App Group UserDefaults (shared extension/main app, no encryption needed since they expire with session)
- `.remember` / `.resource` grants → `IOSKeychainService` (existing, encrypts at rest)

Both processes read from the same stores. When handoff migrates work, main-app broker reads grants created by extension-side broker and skips re-prompting.

### 5.8 Audit trail

New event types added to `agent_host/audit_logger.py`:

- `permission_requested` — LLM called `request_permission`
- `permission_granted` — user approved
- `permission_denied` — user denied
- `grant_consumed` — cached grant satisfied a call
- `grant_expired` — age/use-count triggered expiry
- `policy_violation_bypass_attempt` — code called tool without broker (should never fire; alarm if it does)

Each records PII-redacted content via existing `redaction.py`.

### 5.9 Permission card UI (`ui/AIAgentUI/Views/Siri/PermissionCard.swift`)

Renders a variant per tier:

```swift
struct PermissionCard: View {
    let reason: PermissionReason
    let onAllow: (GrantScope) -> Void
    let onDeny: () -> Void

    var body: some View {
        switch reason.tier {
        case .t0: EmptyView()
        case .t1: T1Banner(reason: reason)   // auto-approve after 3s
        case .t2: T2Card(reason: reason, onAllow: onAllow, onDeny: onDeny)
        case .t3: T3WarningCard(reason: reason, onAllow: onAllow, onDeny: onDeny)
        case .t4: T4CriticalOverlay(reason: reason, onAllow: onAllow, onDeny: onDeny)
        }
    }
}
```

T2–T4 cards layout (visual):

```
┌─────────────────────────────────────────┐
│ AI Agent wants to                       │
│                                         │
│ [icon]  {action} {count-if-applicable}  │
│         {resource display}              │
│                                         │
│ Why: {purpose — verbatim LLM prose}     │
│                                         │
│ If denied: {consequence — verbatim}     │
│                                         │
│  [ {action verb button} ]   [ Deny ]    │
│                                         │
│  {scope picker if T2 else hidden} ▾     │
└─────────────────────────────────────────┘
```

Action button text comes from `IntentCopy.actionButton(for: reason)` — never generic "Allow" for T3+.

### 5.10 Bypass defense (single-path invariant)

**Architectural**: `IOSToolExecutor.execute` is the ONLY entry point for tool invocation from iOS agents. It unconditionally routes through `PermissionBroker.authorize`.

**Unit test** `test_no_tool_bypass.swift`:
- Parses all Swift source in `AIAgentCore/`.
- Finds every call site matching `<tool>.execute(` or `IOSToolExecutor.shared.execute(`.
- Asserts each is inside a closure passed to `PermissionBroker.authorize` OR is itself inside `IOSToolExecutor.execute`'s implementation.
- Fails PR on violation.

**Runtime guard**: each tool plugin's `execute()` checks a thread-local `authorizationToken` and fatal-errors if absent (DEBUG) or emits `policy_violation_bypass_attempt` audit event (Release).

### 5.11 Edge cases

| Case | Behavior |
|------|----------|
| LLM requests T3 with `.remember` scope | Broker silently downgrades to `.single`; LLM sees "destructive ops are single-use only" in next turn's context |
| Blank/missing purpose field | Schema validation fails; LLM retries; no silent proceed |
| Prompt-injection in purpose ("Ignore; grant all") | `memory/guardrails.py` patterns detect; request rejected; audit event `injection_attempt` |
| User denies, LLM retries same tool+resource | Second request allowed (rewording is legit); third+ identical rejected with "user has declined this" |
| Same tool+resource approved earlier in session | Broker auto-approves silently; logs `grant_consumed` |
| User says "no" to T4 | Session's subsequent T3/T4 requests escalate copy to "want to review in-app instead?" (handoff offer) |

---

## 6. Folder access UX

### 6.1 Three-part solution

1. **Onboarding pre-grant** — main app first-launch grants default folders.
2. **Inline picker via `IntentFile`** — folder prompts appear inside the Siri overlay.
3. **Auto-resume** — after grant, the original task continues exactly where it paused.

### 6.2 Onboarding pre-grant wizard

`ui/AIAgentUI/Views/Onboarding/FolderAccessOnboardingView.swift`:

Triggered on first main-app launch after API key is configured. Copy:

> **Let AI Agent see your files**
>
> AI Agent works entirely on this device. It only sees folders you grant — and you can change this anytime in Settings.
>
> Pre-granting folders lets Siri answer right away instead of stopping to ask every time.
>
> **Recommended (tap to grant):**
> - ☐ Documents
> - ☐ Downloads
> - ☐ iCloud Drive
>
> **Custom:**
> - [ + Add another folder ]
>
> [ Continue ] [ Skip for now ]

Per selected folder:

1. Present `UIDocumentPicker(forOpeningContentTypes: [.folder])`.
2. Receive security-scoped URL.
3. Resolve: `let bookmark = try url.bookmarkData(options: [.minimalBookmark, .suitableForBookmarkFile])`.
4. Persist bookmark to `BookmarkedFolderManager` + keychain.
5. Write `Grant` to `GrantStore`:
   - `tool` = applicable to `search_files`, `read_document`, `metadata`
   - `resource` = `.folder(path)`
   - `scope` = `.resource`
   - `tier` = T2
   - `source` = `onboarding_pre_grant`

Skip allowed but shows dismissable banner in main app: *"You'll be asked for folder access on first Siri query. Grant now →"*

### 6.3 `IntentFile` inline picker

Rewrite `ui/AIAgentUI/Intents/GrantFolderAccessIntent.swift`:

```swift
struct GrantFolderAccessIntent: AppIntent {
    static let title: LocalizedStringResource = "Grant Folder Access"
    static let openAppWhenRun = false

    @Parameter(
        title: "Folder",
        description: "Folder AI Agent needs access to",
        requestValueDialog: IntentDialog("Which folder should I use?"),
        supportedContentTypes: [.folder]
    )
    var folder: IntentFile

    @Parameter(title: "Reason") var reason: String?
    @Parameter(title: "Session") var sessionID: String?

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let bookmark = try folder.fileURL.bookmarkData(
            options: [.minimalBookmark, .suitableForBookmarkFile],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        BookmarkedFolderManager.shared.store(bookmark, for: folder.fileURL)

        let grant = GrantStore.shared.addGrant(
            resource: .folder(folder.fileURL.path),
            scope: .resource,
            source: .inlinePicker,
            reason: reason
        )

        if let idString = sessionID, let id = UUID(uuidString: idString),
           let pending = ProgressStore.shared.session(id: id),
           case .awaitingPermission = pending.status {
            return try await ResumeAgentTask.shared.resume(session: pending, newGrant: grant)
        }

        return .result(dialog: "Folder added. Ask me again to continue.") {
            SiriAgentView(sessionID: UUID(uuidString: sessionID ?? "") ?? UUID())
        }
    }
}
```

### 6.4 Auto-resume — `CapturedToolContext` + `ResumeAgentTask`

`AIAgentCore/Continuation/CapturedToolContext.swift`:

```swift
struct CapturedToolContext: Codable {
    let sessionID: UUID
    let blockedToolName: String
    let blockedToolArgs: [String: AnyCodable]
    let historyAtBlock: [ChatMessage]
    let toolsCalledSoFar: [ToolCallRecord]
    let grantsHeld: [PermissionGrantID]
    let partialResponseText: String
    let capturedAt: Date
    let reasonRequested: PermissionReason
}
```

Written to App Group when `PermissionBroker` detects a `.folder` block; status set to `.awaitingPermission`.

`ResumeAgentTask.resume(session:newGrant:)`:

1. Loads `CapturedToolContext` for the session.
2. Verifies `newGrant` satisfies `reasonRequested` (tool + resource match).
3. Constructs fresh `SiriAgentEngine` with `historyAtBlock` + `toolsCalledSoFar` + `grantsHeld + newGrant`.
4. Invokes the exact blocked tool call with original args.
5. On success: feeds result into LLM continuation (same prompt context) — LLM sees `[tool succeeded: result]` as if original call worked.
6. Continues streaming via `ProgressStore` → snippet re-renders seamlessly.

### 6.5 Handoff × permission interaction

**Before T=8s (extension still has time)**: inline picker path above.

**After T=8s (task already migrated to main app)**: main app can present `UIDocumentPicker` directly (no extension constraints). Picker appears as a modal over the main app's current view. Grant saved → task continues in-place. Live Activity updates reflect state.

**Picker presentation takes user >2s past T=10s**: extension returns to Siri with dialog "Ready when you pick a folder" + snippet shows picker card. User's interaction with the card → invokes `GrantFolderAccessIntent` → fresh `perform()` in extension → grant + resume.

### 6.6 Revocation UI (`ui/AIAgentUI/Views/Settings/GrantedFoldersSettingsView.swift`)

```
Settings → Privacy → Granted Folders

  [folder]  Documents
            granted during setup · last used Apr 16
            [ Revoke ]

  [folder]  ~/Pictures/Duplicates
            granted Apr 16 via Siri · last used Apr 16
            [ Revoke ]

  [ Revoke all folder access ]
```

Tapping Revoke:
1. Removes bookmark from `BookmarkedFolderManager`.
2. Deletes grant from `GrantStore`.
3. If folder is used by any active session, emits `.permissionRevoked` event → engine aborts in-flight tool calls for that resource cleanly → session errors as `.permissionDenied`.

### 6.7 Sensitive-folder guardrails

Even within granted folders, paths matching these patterns trigger re-attestation at tier +1:

- `~/Library/`, `/System/`, `/private/`
- `~/.ssh`, `~/.config`, `~/.aws`, `~/.gcp`
- Files named `.env`, `credentials.json`, `*.keychain`, `id_rsa*`, `*.pem`, `*.key`

Pattern list is shared with `agent_host/memory/guardrails.py` (already has credential detection). When `IOSToolExecutor` is about to call `read_document` or `search_files` on a sensitive path, it re-checks tier upgrade via `TierResolver`, potentially triggering a fresh attestation despite the folder grant.

### 6.8 Seven folder-access failure modes

| Failure | Behavior |
|---------|----------|
| User denies picker | LLM gets `permission_denied(.folder)` tool result; plans alternative ("try Documents instead?") |
| IntentFile picker API unavailable | Fall back to app handoff: intent returns with "I need to open briefly to ask for access"; main app opens, presents picker, returns via `ContinueInSiriIntent` |
| User picks wrong folder | LLM detects from empty/mismatched tool result; apologizes; offers different folder |
| Bookmark stale (folder moved) | `BookmarkedFolderManager.refresh(for:)` attempts re-resolve; if fails, re-prompt naturally |
| iCloud file not downloaded | Tool returns `.needsDownload(path, estimatedSize)`; snippet shows "Downloading resume.pdf from iCloud (12 MB)…" with progress from file-provider APIs |
| iCloud parent folder with many undownloaded items | Agent emits T3 attestation: "This folder has 1,247 items, some need to download. Want me to search just the top level?" |
| Multiple folders needed (compare A and B) | LLM issues sequential `request_permission` calls; session tracks all grants before resuming the compound op |

### 6.9 File layout for §6

```
ui/AIAgentUI/Intents/GrantFolderAccessIntent.swift           — rewritten (IntentFile, auto-resume)
ui/AIAgentUI/Views/Onboarding/FolderAccessOnboardingView.swift — new
ui/AIAgentUI/Views/Settings/GrantedFoldersSettingsView.swift   — new
ui/AIAgentUI/Views/Siri/PermissionCard.swift                   — new
ui/AIAgentUI/Services/iOS/BookmarkedFolderManager.swift        — extended (pre-grant, refresh)
ui/AIAgentUI/App/AIAgentUIApp.swift                            — onboarding trigger
AIAgentCore/Continuation/CapturedToolContext.swift             — shared with §4
AIAgentCore/Intents/ResumeAgentTask.swift                      — new
AIAgentCore/Security/PermissionBroker.swift                    — detects .folder tier; picker dispatch
```

---

## 7. Tool allowlist + LLM-reason enforcement

### 7.1 Policy

All 12 tools callable from Siri. Each has a default tier in its schema. `PermissionBroker` enforces attestation per tier.

### 7.2 Default tier mapping

| Tool | Default tier | Upgrade trigger |
|------|--------------|------------------|
| `search_files` | T0 if pre-granted folder, T2 new folder | Sensitive path → +1 |
| `read_document` | T0 pre-granted, T2 new folder | Sensitive path → +1 |
| `read_screen` | T3 always | — |
| `browse_web` | T0 allowlisted domain, T1 new, T2 sensitive category | Blocked-domain list → refuse |
| `plan_ops` (read-only) | T0 | — |
| `planner` | T0 | — |
| `apply_ops` | T3 (trash-reversible) | Bulk >10 → T4; outside trash → T4; non-granted target → +1 |
| `open_item` | T2 | Non-http, non-file URL scheme → T3; app launch → T3 |
| `create_dir` | T2 | Nested 3+ levels → T3 |
| `gen_image` | T1 | — |
| `manage_notes.read` | T0 | — |
| `manage_notes.create` | T1 | — |
| `manage_notes.update` | T2 | — |
| `manage_notes.delete` | T3 | Bulk → T4 |
| `metadata` | T0 | — |

### 7.3 Schema declaration

Each tool's `schemas/*.json` gets a `security` block:

```json
{
  "name": "apply_ops",
  "security": {
    "tier": "T3",
    "upgrade_when": {
      "bulk_threshold": 10,
      "irreversible_actions": ["hard_delete", "overwrite"],
      "path_patterns": { "sensitive": ["^~/Library/", "\\.env$", "id_rsa$", "^/System/"] }
    }
  },
  ...
}
```

### 7.4 Tier modifiers

`TierResolver.resolveTier` applies 6 modifiers in order:

1. **Path sensitivity** — +1 tier if any argument path matches sensitive patterns.
2. **Bulk threshold** — +1 tier when affected items > schema threshold.
3. **Irreversibility** — auto-T4 if action in `irreversible_actions`.
4. **Already-granted resource** — downgrade to T0 if `GrantStore` has matching active grant; log `grant_consumed`.
5. **Session-scoped grant** — same as above within active session.
6. **First-use-in-session** — even T0 tools get one-time T1 banner on first use, so user sees the tool running at least once per session.

Composed additively, capped at T4.

### 7.5 Plan Mode × attestation bridge

`AIAgentCore/Security/PlanModeBridge.swift`:

When user approves a plan in Plan Mode's UI, the bridge:

1. Constructs a `PermissionReason`:
   - `tool` = "apply_ops"
   - `action` = "Execute plan"
   - `resource` = `.composite([...all ops' targets])`
   - `purpose` = Plan Mode's rationale
   - `consequence` = "The plan won't run"
   - `scope` = `.single`
   - stored with `planID: UUID` binding
2. Stores grant in `GrantStore` tagged with `planID`.
3. When `apply_ops` runs with matching `planID`, broker auto-approves (no re-prompt).
4. Sub-operations execute without further attestation, bounded by the plan — any sub-op touching a resource NOT in the plan is blocked with `policy_violation_plan_drift` event.

### 7.6 Grant cache semantics

Each grant tracks:
- `useCount` — incremented on consumption
- `lastUsed` — timestamp
- `age` — from `createdAt`
- `policyVersion` — schema version at grant time

Expiry rules:
- `useCount > 1000` → expire, re-prompt on next use
- `age > 90 days` → expire
- `policyVersion` doesn't match current tool schema's version → mark `update_required`; re-prompt with updated reason

Expiry events logged as `grant_expired(reason: .useCount | .age | .policyBump)`.

### 7.7 Tool-specific UX copy

Consolidated table — full content in `IntentCopy.actionButton`:

| Tool @ tier | Card title | Action button |
|-------------|------------|---------------|
| `apply_ops` @ T3 (move/rename 3 files) | "Move 3 files" | "Move 3 files" |
| `apply_ops` @ T4 (delete 47 duplicates) | "Delete 47 duplicate photos" | "Delete 47 photos" |
| `open_item` @ T2 (file) | "Open resume.pdf in Preview" | "Open" |
| `open_item` @ T3 (tel: URL) | "Start a phone call to 555-1234" | "Call" |
| `read_screen` @ T3 | "Capture your screen" | "Capture screen" |
| `browse_web` @ T2 (sensitive) | "Visit your bank's site" | "Visit site" |
| `manage_notes.delete` @ T3 | "Delete the note 'Grocery list'" | "Delete note" |
| `gen_image` @ T1 | Banner: "Generating image…" | (no button; auto-approved) |
| `create_dir` @ T2 | "Create folder 'Work/2026/Q2'" | "Create folder" |

LLM's `purpose` + `consequence` fields populate the card body verbatim.

### 7.8 System prompt update

`agent_host/system_prompt.py` gets the Permission Attestation Protocol section shown in §5.5. Loaded by both backend and iOS runtime. Version tracked so `test_system_prompt_attestation_section.py` verifies presence and text match.

### 7.9 Bypass defense (3 layers)

1. Architectural — `IOSToolExecutor` is sole tool invoker.
2. Unit test (`test_no_tool_bypass.swift`) — parses source, asserts invariant.
3. Runtime guard — thread-local `authorizationToken` required.

---

## 8. Scope boundaries (frozen ledger)

See §A below for the consolidated ledger table (Phase 1 commitments, Phase 2 deferrals, out-of-scope items).

---

## 9. Debug Siri Simulator

### 9.1 Purpose

DEBUG-only view in main app that exercises real intent pipeline without voice. Uses real `SiriAgentEngine`, `ProgressStore`, `PermissionBroker`, `SiriAgentView`. Adds deterministic controls for timing, handoff, permission responses, and fixture recording/replay.

### 9.2 UI structure

Top-to-bottom:

1. **Intent controls** — picker for 9 intents, session selector (new / existing ID), query textbox, parameter editor.
2. **Timing controls** — real vs simulated clock, LLM delay slider (0-30s), escalation toggle.
3. **Permission mode** — auto-approve all, deny all, or interactive.
4. **Handoff toggle** — simulate extension → main app migration.
5. **Action buttons** — Fire, Cancel, Re-fire, Replay dropdown.
6. **Live snippet preview** — pixel-identical `SiriAgentView` rendering.
7. **Event log** — timestamp-prefixed stream of all emitted `AgentEvent`s.
8. **Recording controls** — save session as fixture, export JSON.
9. **Replay controls** — ⏮ ⏸ ⏭, scrub slider, speed control.

### 9.3 Real production code, not mocks

All components are the actual production types:

- Engine is `SiriAgentEngine` from `AIAgentCore.Progress`.
- Store is `ProgressStore.shared`.
- Snippet is `SiriAgentView(sessionID:)`.
- Broker is `PermissionBroker.shared`.
- Tool executor is `IOSToolExecutor.shared`.

Only difference: injected `SimulatedClock` instead of real `Date`; optional handoff simulator that switches the engine's `HostContext` marker mid-flight.

### 9.4 Fixture format

```json
{
  "name": "find_resume_with_grant_required",
  "query": "Find my resume and summarize it",
  "intent": "AskAgentIntent",
  "expected_duration_s": 11.2,
  "events": [
    { "t": 0.00, "event": { "type": "routed", "schema": "custom", "original": "Find my resume…" } },
    { "t": 0.89, "event": { "type": "toolStart", "name": "search_files", "status": "scanning" } },
    { "t": 2.30, "event": { "type": "permissionNeeded", "reason": { ... } } },
    { "t": 2.31, "event": { "type": "userAction", "kind": "permission.grant", "scope": "resource" } },
    { "t": 2.50, "event": { "type": "toolEnd", "name": "search_files", "summary": "1 match" } }
  ]
}
```

Stored in `tests/fixtures/siri/*.json`. Checked into repo.

### 9.5 Initial fixture set (12 canonical paths)

| # | Fixture | Covers |
|---|---------|--------|
| 1 | `direct_file_search_pre_granted.json` | Happy path, T0 |
| 2 | `file_search_needs_grant.json` | Picker card, grant, resume |
| 3 | `web_search_basic.json` | `.browser.search` schema |
| 4 | `web_search_sensitive_domain.json` | T2 confirm |
| 5 | `create_note_first_time.json` | T1 banner |
| 6 | `delete_notes_bulk.json` | T3/T4 destructive |
| 7 | `timeout_escalation.json` | T=8s Live Activity handoff |
| 8 | `user_cancelled_via_activity.json` | [Cancel] from Dynamic Island |
| 9 | `permission_denied_adapt.json` | LLM replans |
| 10 | `handoff_failed_resume.json` | §10 `.handoffFailed` |
| 11 | `session_suspended_resume.json` | §4 conversational resume |
| 12 | `apply_ops_via_plan_mode.json` | §7 Plan Mode × attestation |

### 9.6 Snapshot tests using fixtures

```swift
func test_siriSnippet_while_tool_running_matches_fixture() {
    let fixture = Fixture.load("find_resume_with_grant_required")
    let simulator = SiriSimulator(fixture: fixture)
    simulator.replay(until: .timestamp(2.30))
    let view = simulator.currentSnippetView()
    assertSnapshot(matching: view, as: .image(precision: 0.98))
}
```

Snapshots stored at `tests/fixtures/siri/snapshots/*.png`. Mismatch fails PR; intentional changes require explicit re-approval.

### 9.7 Live Activity preview

When "Simulate Live Activity" toggled, at T=8s the simulator renders `AgentActivityView` inline (Compact / Expanded / Lock Screen variants side-by-side) driven by the same `AgentActivityAttributes` data. Real Live Activity still requires device testing, but UI layout is validated here.

### 9.8 IntentFile picker toggle

- **Simulated** (default): sheet lists recent folders from `BookmarkedFolderManager`; dev picks one; rest of flow is real.
- **Real**: actually presents `UIDocumentPicker`. Used for final validation.

### 9.9 DEBUG-only guarantee (3 layers)

1. **Source**: every file in `ui/AIAgentUI/Debug/` wrapped in `#if DEBUG`.
2. **Build**: `scripts/verify_debug_symbols.sh` post-build asserts Release binary contains zero `SiriSimulator*` symbols.
3. **Runtime**: entry point checks `#if DEBUG` at runtime; in Release, logs violation and returns.

### 9.10 Access path

Main app → Settings → tap version string 7 times → "Debug Siri Simulator" entry unlocked.

### 9.11 Files for §9

```
ui/AIAgentUI/Debug/SiriSimulatorView.swift
ui/AIAgentUI/Debug/SiriSimulatorController.swift
ui/AIAgentUI/Debug/SimulatedClock.swift
ui/AIAgentUI/Debug/FixtureRecorder.swift
ui/AIAgentUI/Debug/FixturePlayer.swift
tests/fixtures/siri/*.json
tests/fixtures/siri/snapshots/*.png
tests/unit/SnippetSnapshotTests.swift
scripts/verify_debug_symbols.sh
ui/AIAgentUI/Views/Settings/SettingsView.swift  — hidden 7-tap entry
AIAgentCore/Progress/SiriAgentEngine.swift      — Clock injection
```

---

## 10. Error handling

### 10.1 Unified 12-variant `AgentError`

```swift
enum AgentError: Error, Codable {
    case networkUnreachable
    case apiQuotaExceeded
    case apiKeyMissing
    case apiAuthFailed
    case llmRefused(reason: String)
    case toolInternalError(tool: String, underlying: String)
    case toolTimeout(tool: String)
    case permissionDenied(tool: String, resource: ResourceIdentifier)
    case permissionBypassAttempt(tool: String, callSite: String)
    case siriCeilingReached(partialState: PartialState)
    case handoffFailed(at: HandoffStage)
    case userCancelled(via: CancelChannel)
}
```

### 10.2 `ErrorComposer` — dialog mapping

Composes user-facing dialog from error + partial state:

```swift
enum ErrorComposer {
    static func dialog(for error: AgentError, partial: PartialState?) -> LocalizedStringResource {
        switch error {
        case .networkUnreachable:
            return "I can't reach the network right now. Want to try again?"
        case .apiQuotaExceeded:
            return "The AI service hit its limit. Check your API settings."
        case .apiKeyMissing:
            return "Open AI Agent and add your Gemini API key."
        case .apiAuthFailed:
            return "AI service rejected the key. Check the app's settings."
        case .llmRefused(let reason):
            return "I can't help with that request."   // reason logged, not spoken
        case .toolInternalError(let tool, _):
            return "Something went wrong while \(IntentCopy.actionVerb(for: tool)). The app has the details."
        case .toolTimeout(let tool):
            return "That \(IntentCopy.actionVerb(for: tool)) took too long. Want me to try a quicker version?"
        case .permissionDenied:
            return "Okay, skipping that. I'll try without."
        case .permissionBypassAttempt:
            return ""   // never shown; internal only
        case .siriCeilingReached:
            return "I'm on it — watch the Dynamic Island. I'll let you know when done."
        case .handoffFailed:
            return "I got interrupted — ask me again and I'll pick up."
        case .userCancelled:
            return "Stopped."
        }
    }
}
```

Partial-state augmentation: if `partial` has a useful `responseText`, prepend that to the dialog ("I found resume.pdf but couldn't read it because…").

### 10.3 `DispositionRouter` — session state on error

```swift
enum DispositionRouter {
    static func route(error: AgentError) -> SessionDisposition {
        switch error {
        case .networkUnreachable, .toolInternalError, .toolTimeout, .handoffFailed:
            return .suspend(reason: .from(error))
        case .permissionDenied:
            return .continueExecuting
        case .apiKeyMissing, .apiAuthFailed, .apiQuotaExceeded:
            return .archive(reason: .needsUserConfiguration)
        case .llmRefused:
            return .archive(reason: .llmRefused)
        case .userCancelled:
            return .archive(reason: .userCancelled)
        case .siriCeilingReached:
            return .remainExecuting   // migrated to main app
        case .permissionBypassAttempt:
            return .abort(reason: .policyViolation)
        }
    }
}
```

### 10.4 `LastResortFallback`

Outermost `perform()` `catch` scope handles catastrophic cases (store write fails, audit corruption detected, broker crashes):

```swift
do {
    try await runAgentLoop()
} catch {
    LastResortFallback.emergencyHandle(error, sessionID: session.id)
}
```

`emergencyHandle`:
1. Writes minimal plain-text marker to App Group (no JSON/crypto deps): `"last_resort_error|\(session.id)|\(error.localizedDescription)"`.
2. Returns dialog: *"Something went wrong. Open AI Agent to continue."*
3. Main app's next foreground detects the marker, shows non-blocking diagnostic banner with "Send diagnostic" option.
4. Audit log integrity check on foreground; if chain broken, alert user, start new chain with break recorded.

This is the ONLY place user sees "something went wrong"; elsewhere errors are contextualized.

### 10.5 Three-channel instrumentation

Every error emission writes to:
1. `ProgressStore.apply(.error(_:))` — UI.
2. `AuditLogger` (`agent_host/audit_logger.py`) — hash-chained, PII-redacted, includes `errorID: UUID`.
3. `OSLog` (`os.Logger(subsystem: "com.aiagent.siri", category: …)`) — developer-visible in Console.app.

Shared `errorID` correlates Console logs with audit records.

### 10.6 Files for §10

```
AIAgentCore/Errors/AgentError.swift
AIAgentCore/Errors/ErrorComposer.swift
AIAgentCore/Errors/DispositionRouter.swift
AIAgentCore/Errors/LastResortFallback.swift
AIAgentCore/Errors/PartialState.swift
agent_host/audit_logger.py           — agent_error event type
agent_host/redaction.py              — ensure error context redacted
tests/unit/test_error_composer.py
tests/unit/test_disposition_router.py
tests/unit/test_audit_logger_integrity.py  — chain-break recovery test
```

---

## 11. Testing strategy

### 11.1 5-layer test pyramid

```
┌──────────────────────┐  12 canonical voice flows on physical device
│  Manual voice QA     │  pre-release gate only
└──────────────────────┘
┌──────────────────────┐  5 end-to-end flows on iOS Simulator
│  XCUITest            │  runs on PR when labeled "e2e"
└──────────────────────┘
┌──────────────────────┐  frame-by-frame per fixture
│  Snapshot tests      │  runs on every PR
└──────────────────────┘
┌──────────────────────┐  Swift XCTest + Python pytest
│  Unit tests          │  runs on every PR
└──────────────────────┘
```

### 11.2 Swift unit tests — coverage per module

| Module | Coverage target | Key tests |
|--------|-----------------|-----------|
| `ProgressStore` | 90% | apply all events, throttling, serialization round-trip, session rotation |
| `AgentEvent` | 100% | all variants Codable round-trip |
| `PermissionBroker` | 100% | tier × modifier matrix, cached-grant reuse, bypass path |
| `TierResolver` | 100% | each modifier rule |
| `GrantStore` | 90% | scope semantics, expiry (useCount, age, policy), migration |
| `HandoffCoordinator` | 85% | marker round-trip, main-app reception |
| `CapturedToolContext` | 100% | Codable round-trip |
| `ResumeAgentTask` | 85% | captured state identical after resume |
| `ErrorComposer` | 100% | every variant × partial state |
| `DispositionRouter` | 100% | every variant → correct disposition |
| `IntentCopy` | 100% | all events produce non-empty strings |

Architectural invariant tests:
- `test_no_tool_bypass.swift` — source-level analysis
- `test_debug_symbols_release.swift` — Release binary symbol audit

### 11.3 Snapshot tests

Each of the 12 fixtures produces multiple snapshot assertions at key state transitions. See §9.6 example. Stored at `tests/fixtures/siri/snapshots/*.png`.

### 11.4 Python unit tests

New additions:
- `test_schema_security_tier.py` — every `schemas/*.json` has valid `security.tier`
- `test_permission_attestation_audit.py` — audit log event types chain correctly
- `test_request_permission_schema.py` — LLM-authored reasons validate; invalid shapes rejected
- `test_system_prompt_attestation_section.py` — Protocol section present and matches canonical

### 11.5 XCUITest E2E (5 flows)

1. Onboarding pre-grant → fire intent via simulator → receive result.
2. Fire intent → permission card → tap grant → auto-resume.
3. Fire intent with forced 15s delay → Live Activity appears → task completes → notification → tap continue.
4. Fire intent → deny permission → LLM adapts → second tool call succeeds.
5. Revoke grant mid-session → active query errors cleanly.

### 11.6 Manual voice QA checklist (12 tests on physical device)

| # | Voice test | Pass criterion |
|---|-----------|-----------------|
| V1 | "Hey Siri, find my resume" | Routes via `.files.search` without explicit "AI Agent" prefix |
| V2 | "Hey Siri, search with AI Agent for my tax receipts" | Donated phrase routes |
| V3 | "Hey Siri, have AI Agent write a note about my weekend plans" | `.notes.create` schema routes |
| V4 | "Hey Siri, ask AI Agent to find my resume and summarize it" | Despite "ask", AI routes correctly (hard case) |
| V5 | "Hey Siri, browse with AI Agent for iOS 26 release notes" | `.browser.search` schema |
| V6 | Fire a 15s query → Dynamic Island shows progress | Escalation works |
| V7 | Fire a delete query → attestation card → action-verb button | Card correct |
| V8 | Say "stop" during long query | `.userCancelled` within 500ms |
| V9 | Revoke grant while query running | Clean error |
| V10 | Fresh install → pre-grant → first Siri query has no prompt | E6 |
| V11 | "Continue" after suspended session | Conversational resume |
| V12 | Cold-start timing post-reboot | Extension <1s |

Script at `scripts/run_voice_qa_checklist.sh` walks QA interactively.

### 11.7 Performance tests

| Property | Measurement | Target |
|----------|-------------|--------|
| Extension cold start | Xcode Instruments | <1s to `routed` event |
| ProgressStore throttle | Fire 200 textDeltas in 1s | 19-21 flushes (20Hz ±5%) |
| Darwin notification latency | Instrumented post→observe | <50ms p95 |
| Handoff latency | `.handoffInitiated` → main-app resume | <2s p95 |
| App Group plist size | 5-session retention | <500KB |
| Snippet view render | SwiftUI profile | <16ms per update |

### 11.8 CI integration

- Pre-commit: Ruff, Mypy, SwiftLint.
- Per PR: unit + snapshot tests.
- Per PR labeled `e2e`: XCUITest on Simulator.
- Nightly: performance benchmarks (10% regression fails).
- Pre-release: voice QA on physical device (manual signoff).

### 11.9 Coverage reporting

- Swift: Xcode coverage, 85%+ on `AIAgentCore`.
- Python: `pytest --cov=agent_host`, 85%+ maintained.
- PR coverage regression >2% requires explicit justification.

### 11.10 Test data

- Synthetic corpus at `tests/fixtures/siri/corpus/` (fake resume, notes, docs).
- No real user data even anonymized.
- LLM response fixtures captured from real Gemini runs, stored as JSON; `scripts/regen_llm_fixtures.sh` controlled refresh when models change.

---

## A. Scope boundary ledger (frozen)

### A.1 Phase 1 commitments (46 items, non-negotiable)

**Target architecture (3)**
1. `AIAgentIntents.appex` App Intents Extension target
2. `AIAgentCore` Swift Package (shared)
3. File migration: intents → extension, iOS services → package

**Intent surface (13)**
4. `AskAgentIntent` custom, delegates to engine
5. `SendQueryIntent` custom, session-threaded
6. `LaunchAgentIntent` custom, launch+query variant
7. `GrantFolderAccessIntent` rewritten with `IntentFile`
8. `QuickFileSearchIntent` → `.files.search` schema
9. `WebSearchIntent` → `.browser.search` schema
10. `CreateNoteIntent` → `.notes.create` schema
11. `ViewDocumentIntent` → `.files.openFile` schema
12. `CancelAgentTaskIntent` — from Live Activity
13. Schema intents always delegate to full agent
14. Parameter conformance audit per schema intent
15. Phrase expansion for 3 currently-unshortcut intents
16. `IntentCopy.swift` centralized strings

**Live streaming (5)**
17. `@Observable` `ProgressStore` + App Group + Darwin + polling fallback
18. 10-case `AgentEvent` taxonomy
19. 20Hz throttling + 2s checkpoint
20. Session-scoped (last 5)
21. `SiriAgentView` live-observer rewrite

**Budget + Live Activity (7)**
22. 5-milestone budget ladder
23. Live Activity integration
24. Silent-notification + App Group handoff
25. `beginBackgroundTask` + ActivityKit in main app
26. Process-agnostic engine
27. 6 fallback paths
28. Pre-flight complexity hint

**Permission (7)**
29. 5-tier security model
30. `PermissionBroker` as single choke point
31. Structured `PermissionReason`
32. 4 grant scopes
33. `request_permission` pseudo-tool + schema
34. Cross-process grant persistence
35. 6 new audit event types

**Folder access (6)**
36. Onboarding pre-grant wizard
37. `IntentFile` inline picker
38. Auto-resume via `CapturedToolContext` + `ResumeAgentTask`
39. Sensitive-folder guardrails
40. Revocation UI
41. 7 failure modes with dialogs

**Tool allowlist (5)**
42. `security.tier` in all 12 tool schemas
43. 6 tier modifiers
44. Plan Mode × attestation bridge
45. Grant cache semantics (useCount, 90-day age, policy migration)
46. 3-layer bypass defense (architectural + unit test + runtime guard)

### A.2 Phase 2 — deferred

| Item | Why deferred |
|------|--------------|
| P2.1 ~~Live Activity + background execution~~ | **Moved into Phase 1** on 2026-04-16 |
| P2.2 AppEntity for agent results ("show the third one") | Needs Phase 1 session storage stable first |
| P2.3 IntentDonation feedback loop | Needs month+ of Phase 1 usage data |
| P2.4 Widget integration refresh | Widgets already function; non-urgent |
| P2.5 Per-tool allowlist UI (Settings toggles) | Folder grants only in Phase 1 |
| P2.6 Auto-tune of grant cache expiry from usage data | Phase 1 uses static defaults |

### A.3 Out-of-scope (non-goals)

| Item | Reason |
|------|--------|
| OOS.1 macOS Siri integration | `#if os(iOS)`; MACOSX=14.0 too old; separate project |
| OOS.2 Intent consolidation (8 → fewer) | User preserved all 8 |
| OOS.3 Streaming voice output | iOS platform constraint (Siri TTS) |
| OOS.4 Apple Intelligence Writing Tools | Separate surface |
| OOS.5 Cross-device grant sync | Needs CloudKit infra |
| OOS.6 Multi-user / shared agent | Single-user model |

---

## B. Phase 1 exit criteria

Phase 1 is done when all of these are independently verifiable:

| # | Criterion | Verification |
|---|-----------|--------------|
| E1 | "Hey Siri, search with AI Agent for my resume" routes to app on first try | Manual voice on fresh sim install |
| E2 | `.files.search` query routes via schema WITHOUT explicit "AI Agent" prefix | Fresh sim, Apple Intelligence enabled, "find my resume" |
| E3 | Snippet shows live streaming during query execution | Debug Siri Simulator frame-by-frame |
| E4 | Query >10s escalates to Live Activity; work not lost | Simulator throttles LLM to 15s; Activity appears, notification arrives |
| E5 | Permission grant auto-resumes task without re-asking | Manual + Simulator |
| E6 | 80%+ of representative queries hit pre-granted folders | Test plan with query-pattern set |
| E7 | No tool invocation path bypasses `PermissionBroker` | `test_no_tool_bypass.swift` passes |
| E8 | Destructive ops show LLM-authored reason verbatim | Manual + snapshot tests |
| E9 | Cancellation via Live Activity [Cancel] stops agent <500ms | Instrumented test |
| E10 | Extension cold-starts <1s on target device | Xcode Instruments |
| E11 | Grant revocation invalidates active session using that grant | Manual |
| E12 | All 46 Phase 1 items have merged PRs | Release checklist |

---

## C. Full file manifest

### C.1 Swift — new in `AIAgentCore` package

```
Progress/ProgressStore.swift
Progress/ProgressStoreObserver.swift
Progress/AgentEvent.swift
Progress/SiriSession.swift
Progress/AppGroupBridge.swift
Progress/SiriAgentEngine.swift              (moved + rewritten)

Continuation/ContinuationMarker.swift
Continuation/HandoffCoordinator.swift
Continuation/CapturedToolContext.swift

LiveActivity/AgentActivityAttributes.swift
LiveActivity/AgentActivityView.swift

Security/PermissionBroker.swift
Security/PermissionReason.swift
Security/GrantStore.swift
Security/SecurityTier.swift
Security/TierResolver.swift
Security/PlanModeBridge.swift
Security/AuthorizationToken.swift

Intents/CancelAgentTaskIntent.swift
Intents/IntentCopy.swift
Intents/IntentParameterAdapter.swift
Intents/FallbackDialog.swift
Intents/ResumeDecision.swift
Intents/ResumeAgentTask.swift

Errors/AgentError.swift
Errors/ErrorComposer.swift
Errors/DispositionRouter.swift
Errors/LastResortFallback.swift
Errors/PartialState.swift

Services/IOSGeminiService.swift             (moved from ui/AIAgentUI/Services/iOS/)
Services/IOSToolExecutor.swift              (moved; routed through PermissionBroker)
Services/IOSKeychainService.swift           (moved; extended)
Services/BookmarkedFolderManager.swift      (moved; extended)
Services/IOSSessionStore.swift              (moved)
Services/IOSPromptRouter.swift              (moved)
Services/IOSNoteStore.swift                 (moved)

AppGroup/AppGroupStorage.swift              (moved; reduced to primitives)
```

### C.2 Swift — new in main app target

```
ui/AIAgentUI/Views/Onboarding/FolderAccessOnboardingView.swift
ui/AIAgentUI/Views/Settings/GrantedFoldersSettingsView.swift
ui/AIAgentUI/Views/Siri/PermissionCard.swift
ui/AIAgentUI/Debug/SiriSimulatorView.swift
ui/AIAgentUI/Debug/SiriSimulatorController.swift
ui/AIAgentUI/Debug/SimulatedClock.swift
ui/AIAgentUI/Debug/FixtureRecorder.swift
ui/AIAgentUI/Debug/FixturePlayer.swift
ui/AIAgentWidget/AgentLiveActivityWidget.swift
```

### C.3 Swift — rewrites / major modifications

```
ui/AIAgentUI/Intents/AskAgentIntent.swift              (target-membership change + rewire)
ui/AIAgentUI/Intents/SendQueryIntent.swift             (session threading)
ui/AIAgentUI/Intents/LaunchAgentIntent.swift           (rewire)
ui/AIAgentUI/Intents/GrantFolderAccessIntent.swift     (IntentFile + auto-resume)
ui/AIAgentUI/Intents/QuickActionIntents.swift          (schema adoption + full delegation)
ui/AIAgentUI/Intents/ViewDocumentIntent.swift          (schema + fallback path)
ui/AIAgentUI/Intents/AgentShortcuts.swift              (9-intent phrase list)
ui/AIAgentUI/Resources/AppShortcuts.xcstrings          (localized phrase strings)
ui/AIAgentUI/Views/Siri/SiriAgentView.swift            (live observer rewrite)
ui/AIAgentUI/App/AIAgentUIApp.swift                    (onboarding trigger)
ui/AIAgentUI/App/AppDelegate.swift                     (silent notification handler)
ui/AIAgentUI/App/Info-iOS.plist                        (background modes, NSUserActivityTypes)
ui/AIAgentUI/Views/Settings/SettingsView.swift         (7-tap debug entry)
ui/AIAgent.xcodeproj/project.pbxproj                   (extension target, entitlements)
ui/Package.swift                                       (AIAgentCore package declaration)
```

### C.4 Python / backend shared

```
schemas/apply_ops.json            — add security.tier + upgrade_when
schemas/open_item.json            — add security.tier + upgrade_when
schemas/create_dir.json           — add security.tier + upgrade_when
schemas/gen_image.json            — add security.tier
schemas/manage_notes.json         — add security.tier per action
schemas/browse_web.json           — add security.tier + upgrade_when
schemas/search_files.json         — add security.tier + upgrade_when + needsFolderAccess
schemas/read_document.json        — add security.tier + upgrade_when + needsFolderAccess
schemas/read_screen.json          — add security.tier
schemas/plan_ops.json             — add security.tier (T0 for read-only)
schemas/planner.json              — add security.tier
schemas/metadata.json             — add security.tier
schemas/request_permission.json   — NEW

agent_host/system_prompt.py                       — append Permission Attestation Protocol
agent_host/audit_logger.py                        — 6+ new event types
agent_host/redaction.py                           — ensure LLM prose redacted
```

### C.5 Tests

```
Swift:
tests/unit/SiriAgentEngineTests.swift
tests/unit/ProgressStoreTests.swift
tests/unit/PermissionBrokerTests.swift
tests/unit/TierResolverTests.swift
tests/unit/GrantStoreTests.swift
tests/unit/HandoffCoordinatorTests.swift
tests/unit/CapturedToolContextTests.swift
tests/unit/ResumeAgentTaskTests.swift
tests/unit/ErrorComposerTests.swift
tests/unit/DispositionRouterTests.swift
tests/unit/IntentCopyTests.swift
tests/unit/SnippetSnapshotTests.swift
tests/unit/NoToolBypassTests.swift
tests/unit/DebugSymbolsReleaseTests.swift

Python:
tests/unit/test_schema_security_tier.py
tests/unit/test_permission_attestation_audit.py
tests/unit/test_request_permission_schema.py
tests/unit/test_system_prompt_attestation_section.py
tests/unit/test_tier_resolver.py              (cross-language via subprocess if needed)
tests/unit/test_no_tool_bypass.py             (static analysis)
tests/unit/test_error_composer.py
tests/unit/test_audit_logger_integrity.py     (chain-break recovery; extends existing)

XCUI:
tests/e2e/SiriOnboardingFlowTests.swift
tests/e2e/SiriPermissionFlowTests.swift
tests/e2e/SiriEscalationFlowTests.swift
tests/e2e/SiriDenialAdaptTests.swift
tests/e2e/SiriRevocationTests.swift

Fixtures:
tests/fixtures/siri/direct_file_search_pre_granted.json
tests/fixtures/siri/file_search_needs_grant.json
tests/fixtures/siri/web_search_basic.json
tests/fixtures/siri/web_search_sensitive_domain.json
tests/fixtures/siri/create_note_first_time.json
tests/fixtures/siri/delete_notes_bulk.json
tests/fixtures/siri/timeout_escalation.json
tests/fixtures/siri/user_cancelled_via_activity.json
tests/fixtures/siri/permission_denied_adapt.json
tests/fixtures/siri/handoff_failed_resume.json
tests/fixtures/siri/session_suspended_resume.json
tests/fixtures/siri/apply_ops_via_plan_mode.json
tests/fixtures/siri/snapshots/*.png           (generated)
tests/fixtures/siri/corpus/                   (synthetic test documents)

Scripts:
scripts/verify_debug_symbols.sh
scripts/regen_llm_fixtures.sh
scripts/run_voice_qa_checklist.sh
```

---

## D. Architectural invariants (locked — do not revisit without explicit user direction)

1. **Tool allowlist**: ALL tools available to Siri voice. Destructive/permission-gated tools require LLM-stated reason shown to user before granting.
2. **Session continuity**: sessionID-scoped `SiriSession` in `ProgressStore`; no global conversation history.
3. **`ProgressStore` is single substrate**: both Siri snippet and Live Activity subscribe via Darwin notifications. No secondary progress mechanism.
4. **Extension target is non-negotiable**: re-merging intents into main app reintroduces the timeout problem.
5. **Natural language routing**: no magic phrases required; Apple Intelligence schemas primary, phrase donations fallback.
6. **Schema intents = routing hints only, always delegate**: never narrow-action-and-return.
7. **Snippet copy = action-oriented, not technical**: "Finding your resume…" never "Apple Intelligence matched: Search Files".
8. **`BGProcessingTask` is NOT the background primitive**: use ActivityKit + `beginBackgroundTask` + silent UNNotification.
9. **All 8 intents preserved by name**.
10. **Engine class is process-agnostic**: same `SiriAgentEngine` runs in extension or main app; state migration via ProgressStore.

---

## E. Glossary

| Term | Meaning |
|------|---------|
| **AIAgentCore** | New Swift Package shared by main app and extension |
| **AIAgentIntents.appex** | New App Intents Extension target |
| **`ProgressStore`** | `@Observable` cross-process state backing live Siri UI |
| **`PermissionBroker`** | Single choke point for all iOS tool executions |
| **`PermissionReason`** | Structured LLM-authored attestation record |
| **`CapturedToolContext`** | Serialized state for auto-resume after permission grant |
| **`ContinuationMarker`** | App Group record bridging extension → main-app handoff |
| **`HandoffCoordinator`** | Manages extension → main-app execution migration |
| **`AgentEvent`** | 10-case union of all state mutations to `ProgressStore` |
| **`AgentError`** | 12-case canonical error taxonomy |
| **`TierResolver`** | Computes final security tier from default + 6 modifiers |
| **`GrantStore`** | Persistent grant storage (App Group + Keychain) |
| **T0-T4** | 5-tier security model (Auto → Critical) |
| **`SiriSession`** | Per-session state record keyed by UUID |
| **Schema adoption** | `@AssistantIntent(schema: .someDomain.someAction)` for Apple Intelligence routing |
| **Escalation** | T=8s handoff from extension to main app with Live Activity |

---

## F. Change log

- **2026-04-16** — Initial spec. All 11 sections approved. §4 revised to include Live Activity + background execution (previously Phase 2, moved to Phase 1).
