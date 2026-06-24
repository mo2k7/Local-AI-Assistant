# iOS Floating Agent Search Bar — Implementation Plan

**Status:** Draft
**Created:** 2026-04-05
**Scope:** Multi-surface AI agent access on iOS — floating search, system-wide invocation, live status
**Target:** iOS 18.0+ (iPhone 15 Pro+ for Action Button, iPhone 14 Pro+ for Dynamic Island)

---

## Table of Contents

1. [Vision & Constraints](#1-vision--constraints)
2. [Architecture Overview](#2-architecture-overview)
3. [Phase 1: In-App Floating Search Overlay](#phase-1-in-app-floating-search-overlay)
4. [Phase 2: App Intents + Spotlight Integration](#phase-2-app-intents--spotlight-integration)
5. [Phase 3: Control Center + Lock Screen Widgets](#phase-3-control-center--lock-screen-widgets)
6. [Phase 4: Live Activity + Dynamic Island Status](#phase-4-live-activity--dynamic-island-status)
7. [Phase 5: Custom Keyboard Extension](#phase-5-custom-keyboard-extension)
8. [Phase 6: Share Extension](#phase-6-share-extension)
9. [Shared Infrastructure](#shared-infrastructure)
10. [File Manifest](#file-manifest)
11. [Implementation Priority](#implementation-priority)

---

## 1. Vision & Constraints

### Vision
The user taps a floating trigger (or swipes, presses Action Button, invokes Siri) from ANYWHERE on their iPhone. A fast, minimal search bar appears. They type a prompt. The AI agent executes with full capabilities (file search, web browse, notes, image generation, OCR) and streams the response back in real-time. The agent is fully autonomous — it calls tools, chains results, and presents a polished answer.

### iOS Hard Constraints (Non-Negotiable)
1. **No cross-app floating windows.** iOS does not provide `SYSTEM_ALERT_WINDOW` equivalent. Period.
2. **No TextField in widgets.** Only Button and Toggle (via AppIntent) are interactive.
3. **No TextField in Dynamic Island or Live Activities.** Display-only with tap-to-open.
4. **No background execution beyond 30s** without specific entitlements (BGTask, location, audio, VoIP).
5. **Widget extensions: 30MB memory limit.** Keyboard extensions: ~60MB.
6. **App Group required** for data sharing between main app and extensions.

### What IS Possible
1. **In-app floating overlay** — Full interactive search bar within own app using UIWindow
2. **Spotlight integration** — User swipes down, types query, sees agent results inline
3. **Control Center button** — 1-tap launch to agent search screen
4. **Action Button** — Physical hardware button triggers agent (iPhone 15 Pro+)
5. **Siri voice** — Use non-conflicting App Shortcut phrases such as "Search with AI Agent" or "Launch AI Agent"
6. **Dynamic Island** — Show agent execution status while user is in other apps
7. **Keyboard extension** — Agent button accessible in ANY app's text field
8. **Share extension** — "Analyze this" from any app's Share Sheet

---

## 2. Architecture Overview

### New Xcode Targets Required

| Target | Type | Purpose |
|--------|------|---------|
| AIAgentWidget | Widget Extension | Control Center + Lock Screen + Home Screen widgets |
| AIAgentKeyboard | Keyboard Extension | System-wide agent keyboard |
| AIAgentShare | Share Extension | Contextual agent from Share Sheet |
| AIAgentIntents | App Intents Extension | Spotlight + Siri + Shortcuts integration |

### Shared Framework

All extensions need access to the agent's core capabilities. Create a shared framework:

```
AIAgentCore.framework (embedded in all targets)
├── GeminiService.swift          (extracted from IOSGeminiService)
├── ToolExecutor.swift           (extracted from IOSToolExecutor)
├── GeminiAPITypes.swift         (already exists)
├── AgentSession.swift           (shared session state)
├── AppGroupStorage.swift        (shared UserDefaults + file access)
└── StreamingManager.swift       (SSE streaming shared logic)
```

### App Group Container

```
group.com.aiagent.shared/
├── Library/
│   ├── agent_state.json         (current agent status for Live Activity)
│   ├── api_key.keychain         (shared API key)
│   └── recent_queries.json      (recent prompts for quick access)
├── Documents/
│   ├── generated_images/        (shared image output)
│   └── notes.sqlite             (shared notes DB)
└── tmp/
    └── streaming_buffer.json    (real-time response chunks)
```

---

## Phase 1: In-App Floating Search Overlay

**Goal:** A floating, draggable AI agent bubble within the app that expands into a quick-search bar. Always accessible on top of any screen in the app.

### 1.1 Floating Agent Bubble

A small circular button (brain icon) that floats in the corner of the app. The user can drag it anywhere. Tap to expand into a search bar.

**New file:** `ui/AIAgentUI/Views/Components/FloatingAgentBubble.swift`

```swift
// Floating draggable agent trigger button
// - Persists across all views via UIWindow overlay
// - Drag gesture to reposition
// - Tap to expand into FloatingSearchBar
// - Long-press for quick actions menu
// - Pulsing animation when agent is thinking
// - Badge for unread results
```

### 1.2 Floating Search Bar

When the bubble is tapped, it expands (with spring animation) into a full search bar with:
- Text input field with auto-focus
- Mode selector (Direct / Plan / Teacher) as compact pills
- Recent queries dropdown
- Cancel / collapse button
- Streaming response area (expands downward as results arrive)

**New file:** `ui/AIAgentUI/Views/Components/FloatingSearchBar.swift`

```swift
// Expandable floating search interface
// - TextField with @FocusState
// - Compact mode: just the text field + send button
// - Expanded mode: text field + streaming response + tool call cards
// - Dismiss on swipe down or tap outside
// - Blur/dim background behind it
// - Respects keyboard avoidance
// - Max height: 70% of screen
```

### 1.3 UIWindow Overlay Controller

The floating bubble lives in a separate UIWindow above the main app content.

**New file:** `ui/AIAgentUI/Window/FloatingSearchController.swift`

```swift
#if os(iOS)
import UIKit
import SwiftUI

/// Manages a floating UIWindow that hosts the agent bubble + search bar.
/// The window sits at windowLevel .statusBar + 1 so it floats above all
/// app content but below system UI.
///
/// Touch pass-through: transparent areas pass touches to the main window.
/// This uses the hitTest override pattern.
final class FloatingSearchController {
    static let shared = FloatingSearchController()
    
    private var overlayWindow: PassThroughWindow?
    private var hostingController: UIHostingController<FloatingAgentBubble>?
    
    // PassThroughWindow: subclass of UIWindow that returns nil from
    // hitTest for transparent areas, allowing touches to pass through
    // to the main app window below.
    
    func setup(windowScene: UIWindowScene) {
        let window = PassThroughWindow(windowScene: windowScene)
        window.windowLevel = .statusBar + 1
        window.backgroundColor = .clear
        window.isHidden = false
        // ... host SwiftUI view
    }
    
    func showBubble() { ... }
    func hideBubble() { ... }
    func expandToSearchBar() { ... }
    func collapseToButton() { ... }
}

class PassThroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let result = super.hitTest(point, with: event) else { return nil }
        // If the hit view is the root (transparent) view, pass through
        return result === rootViewController?.view ? nil : result
    }
}
#endif
```

### 1.4 Floating Search State

**New file:** `ui/AIAgentUI/State/FloatingSearchState.swift`

```swift
// ObservableObject managing floating search lifecycle
// - isExpanded: bool (bubble vs search bar)
// - currentQuery: String
// - isStreaming: bool
// - streamedResponse: String
// - toolCalls: [ToolCallEvent]
// - position: CGPoint (bubble position, persisted to UserDefaults)
// - recentQueries: [String] (last 10)
```

### 1.5 Integration with Existing IOSGeminiService

The floating search calls the existing `IOSGeminiService.shared.sendPrompt()` — no new backend logic needed. Tool execution goes through `IOSToolExecutor.shared`.

### 1.6 UX Flow

```
User sees floating brain bubble in bottom-right corner
    → Taps bubble
    → Bubble expands with spring animation into search bar
    → Keyboard appears, cursor in text field
    → User types: "find all receipts from March"
    → Taps send (or hits return)
    → Search bar expands downward showing:
        [Thinking...] → [Calling search_files...] → [Found 7 files]
        → Streaming markdown response
    → User can:
        - Tap a result to open it
        - Swipe down to collapse (response stays in bubble badge)
        - Tap X to dismiss entirely
```

---

## Phase 2: App Intents + Spotlight Integration

**Goal:** User swipes down from home screen, types a query, and the agent responds inline in Spotlight. Also enables Siri voice invocation and Action Button binding.

### 2.1 Define App Intents

**New file:** `ui/AIAgentUI/Intents/AskAgentIntent.swift`

```swift
import AppIntents

/// Query intent — the primary entry point for Spotlight and Siri.
/// User provides a natural language query; agent executes with full tools.
struct AskAgentIntent: AppIntent {
    static var title: LocalizedStringResource = "Search with AI Agent"
    static var description = IntentDescription("Ask the AI agent to search, analyze, or create")
    static var openAppWhenRun = true  // Opens app to show full results
    
    @Parameter(title: "Query", description: "What do you want the agent to do?")
    var query: String
    
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        // 1. Start agent execution via IOSGeminiService
        // 2. Return immediate dialog with "Working on it..."
        // 3. Open app to FloatingSearchBar with query pre-filled
        // 4. Stream results in-app
        
        let response = try await AgentRunner.shared.executeQuick(query: query)
        return .result(dialog: "\(response.summary)") {
            AgentResultSnippetView(result: response)
        }
    }
}
```

### 2.2 Register App Shortcuts

**New file:** `ui/AIAgentUI/Intents/AgentShortcuts.swift`

```swift
import AppIntents

/// Registers shortcuts that appear in Spotlight, Shortcuts app, and Siri.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskAgentIntent(),
            phrases: [
                "Ask \(.applicationName) \(\.$query)",
                "Search with \(.applicationName) for \(\.$query)",
                "\(.applicationName) find \(\.$query)",
                "Hey \(.applicationName), \(\.$query)",
            ],
            shortTitle: "Ask Agent",
            systemImageName: "brain.head.profile"
        )
        
        AppShortcut(
            intent: QuickSearchIntent(),
            phrases: [
                "Search my files with \(.applicationName)",
                "\(.applicationName) search files",
            ],
            shortTitle: "Search Files",
            systemImageName: "doc.text.magnifyingglass"
        )
        
        AppShortcut(
            intent: BrowseWebIntent(),
            phrases: [
                "Browse the web with \(.applicationName)",
                "\(.applicationName) look up \(\.$query)",
            ],
            shortTitle: "Web Search",
            systemImageName: "globe"
        )
    }
}
```

### 2.3 Quick Action Intents

**New file:** `ui/AIAgentUI/Intents/QuickActionIntents.swift`

```swift
/// Quick file search — optimized for speed, returns results fast
struct QuickSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "Quick File Search"
    @Parameter(title: "Search Query") var query: String
    
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let results = await IOSToolExecutor.shared.executeTool(
            name: "search_files",
            arguments: ["query": query, "limit": 5]
        )
        return .result(dialog: "Found \(results.count) files matching '\(query)'")
    }
}

/// Web browse — search and summarize
struct BrowseWebIntent: AppIntent {
    static var title: LocalizedStringResource = "Web Search"
    @Parameter(title: "Query") var query: String
    
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await IOSToolExecutor.shared.executeTool(
            name: "browse_web",
            arguments: ["search_query": query]
        )
        return .result(dialog: result["summary"] as? String ?? "Search complete")
    }
}
```

### 2.4 Spotlight Indexing

**New file:** `ui/AIAgentUI/Intents/SpotlightIndexer.swift`

```swift
import CoreSpotlight

/// Index recent agent interactions so they appear in Spotlight search.
/// When user searches Spotlight, their past agent queries show up as results.
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    
    func indexInteraction(query: String, response: String, sessionId: String) {
        let item = CSSearchableItem(
            uniqueIdentifier: sessionId,
            domainIdentifier: "com.aiagent.interactions",
            attributeSet: {
                let attrs = CSSearchableItemAttributeSet(contentType: .text)
                attrs.title = query
                attrs.contentDescription = String(response.prefix(200))
                attrs.keywords = query.split(separator: " ").map(String.init)
                return attrs
            }()
        )
        CSSearchableIndex.default().indexSearchableItems([item])
    }
}
```

---

## Phase 3: Control Center + Lock Screen Widgets

**Goal:** One-tap agent launch from Control Center and Lock Screen.

### 3.1 Widget Extension Target

**New target:** `AIAgentWidget` (Widget Extension)

**New file:** `ui/AIAgentWidget/AIAgentWidgets.swift`

```swift
import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Control Center Widget

@available(iOS 18.0, *)
struct AgentControlWidget: ControlWidget {
    static let kind = "com.aiagent.control"
    
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: LaunchAgentIntent()) {
                Label("Ask Agent", systemImage: "brain.head.profile")
            }
        }
        .displayName("AI Agent")
        .description("Quick launch to AI Agent search")
    }
}

/// Intent that opens the app directly to the floating search bar
struct LaunchAgentIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Agent Search"
    static var openAppWhenRun = true
    
    func perform() async throws -> some IntentResult {
        // Post notification to expand floating search bar on launch
        await MainActor.run {
            NotificationCenter.default.post(
                name: .expandFloatingSearch,
                object: nil
            )
        }
        return .result()
    }
}
```

### 3.2 Lock Screen Widget

```swift
// MARK: - Lock Screen Widget

struct AgentLockScreenWidget: Widget {
    let kind = "com.aiagent.lockscreen"
    
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AgentTimelineProvider()) { entry in
            AgentLockScreenView(entry: entry)
        }
        .configurationDisplayName("AI Agent")
        .description("Quick access to AI Agent")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

struct AgentLockScreenView: View {
    let entry: AgentEntry
    
    var body: some View {
        // Circular: brain icon (taps to open app)
        // Rectangular: "Ask Agent" + last query preview
        Button(intent: LaunchAgentIntent()) {
            Image(systemName: "brain.head.profile")
                .font(.title2)
        }
    }
}
```

### 3.3 Home Screen Widget

```swift
// MARK: - Home Screen Widget (Medium Size)

struct AgentHomeWidget: Widget {
    let kind = "com.aiagent.home"
    
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AgentTimelineProvider()) { entry in
            AgentHomeWidgetView(entry: entry)
        }
        .configurationDisplayName("AI Agent")
        .description("Recent queries and quick actions")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AgentHomeWidgetView: View {
    let entry: AgentEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header with brain icon
            HStack {
                Image(systemName: "brain.head.profile")
                Text("AI Agent")
                    .font(.headline)
            }
            
            // Quick action buttons (each triggers an AppIntent)
            Button(intent: LaunchAgentIntent()) {
                Label("Ask Agent", systemImage: "magnifyingglass")
            }
            
            Button(intent: QuickSearchIntent(query: "recent files")) {
                Label("Recent Files", systemImage: "doc.text")
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
```

---

## Phase 4: Live Activity + Dynamic Island Status

**Goal:** When the agent is executing a multi-step task, show progress in the Dynamic Island and Lock Screen so the user can switch to other apps while waiting.

### 4.1 Activity Attributes

**New file:** `ui/AIAgentUI/LiveActivity/AgentActivityAttributes.swift`

```swift
import ActivityKit

struct AgentActivityAttributes: ActivityAttributes {
    /// Static context — set once when activity starts
    struct ContentState: Codable, Hashable {
        var status: AgentActivityStatus
        var toolName: String?
        var progress: String       // "Searching files..." / "Browsing web..."
        var resultPreview: String?  // First 100 chars of response
        var stepCount: Int         // e.g., 2 of 5 tools completed
        var totalSteps: Int
    }
    
    let query: String      // The user's original prompt
    let sessionId: String
}

enum AgentActivityStatus: String, Codable {
    case thinking
    case callingTool
    case streaming
    case complete
    case error
}
```

### 4.2 Live Activity Manager

**New file:** `ui/AIAgentUI/LiveActivity/AgentLiveActivityManager.swift`

```swift
import ActivityKit

/// Manages Live Activity lifecycle for agent execution.
/// Creates activity when agent starts, updates on each tool call,
/// completes when response is ready.
@MainActor
final class AgentLiveActivityManager {
    static let shared = AgentLiveActivityManager()
    
    private var currentActivity: Activity<AgentActivityAttributes>?
    
    func startActivity(query: String, sessionId: String) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        
        let attributes = AgentActivityAttributes(
            query: query,
            sessionId: sessionId
        )
        let initialState = AgentActivityAttributes.ContentState(
            status: .thinking,
            progress: "Thinking...",
            stepCount: 0,
            totalSteps: 0
        )
        
        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: .init(state: initialState, staleDate: nil),
                pushType: nil  // Update locally, not via push
            )
        } catch {
            // Live Activities not available
        }
    }
    
    func updateToolCall(name: String, step: Int, total: Int) async {
        let state = AgentActivityAttributes.ContentState(
            status: .callingTool,
            toolName: name,
            progress: "Using \(name)...",
            stepCount: step,
            totalSteps: total
        )
        await currentActivity?.update(.init(state: state, staleDate: nil))
    }
    
    func updateStreaming(preview: String) async {
        let state = AgentActivityAttributes.ContentState(
            status: .streaming,
            progress: "Responding...",
            resultPreview: String(preview.prefix(100)),
            stepCount: 0,
            totalSteps: 0
        )
        await currentActivity?.update(.init(state: state, staleDate: nil))
    }
    
    func complete(summary: String) async {
        let finalState = AgentActivityAttributes.ContentState(
            status: .complete,
            progress: "Done",
            resultPreview: String(summary.prefix(100)),
            stepCount: 0,
            totalSteps: 0
        )
        await currentActivity?.end(
            .init(state: finalState, staleDate: nil),
            dismissalPolicy: .after(.now + 300)  // Dismiss after 5 min
        )
        currentActivity = nil
    }
}
```

### 4.3 Dynamic Island Views

**New file:** `ui/AIAgentWidget/AgentLiveActivityView.swift`

```swift
import WidgetKit
import SwiftUI
import ActivityKit

struct AgentLiveActivityView: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            // LOCK SCREEN BANNER
            HStack(spacing: 12) {
                // Animated brain icon
                Image(systemName: context.state.status == .thinking
                    ? "brain.head.profile.fill"
                    : "brain.head.profile")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .symbolEffect(.pulse, isActive: context.state.status != .complete)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.query)
                        .font(.caption)
                        .lineLimit(1)
                    
                    Text(context.state.progress)
                        .font(.subheadline.bold())
                    
                    if let preview = context.state.resultPreview {
                        Text(preview)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                
                Spacer()
                
                if context.state.totalSteps > 0 {
                    Text("\(context.state.stepCount)/\(context.state.totalSteps)")
                        .font(.caption.monospacedDigit())
                        .padding(6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                }
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.8))
            
        } dynamicIsland: { context in
            DynamicIsland {
                // EXPANDED (long-press)
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "brain.head.profile")
                        .font(.title2)
                        .foregroundStyle(.blue)
                }
                
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.totalSteps > 0 {
                        Text("\(context.state.stepCount)/\(context.state.totalSteps)")
                            .font(.caption.monospacedDigit())
                    }
                }
                
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.progress)
                        .font(.subheadline.bold())
                }
                
                DynamicIslandExpandedRegion(.bottom) {
                    if let preview = context.state.resultPreview {
                        Text(preview)
                            .font(.caption)
                            .lineLimit(3)
                    } else {
                        Text(context.attributes.query)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                // COMPACT (pill, left side)
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(.blue)
            } compactTrailing: {
                // COMPACT (pill, right side)
                Text(context.state.status == .complete ? "Done" : "...")
                    .font(.caption2)
            } minimal: {
                // MINIMAL (tiny, other island active)
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(.blue)
            }
        }
    }
}
```

---

## Phase 5: Custom Keyboard Extension

**Goal:** An AI agent button accessible in ANY app's keyboard. The user taps the agent button, types a prompt, and gets results injected into the current text field or displayed in an expandable area.

This is the **most powerful** technique for truly system-wide agent access.

### 5.1 Keyboard Extension Target

**New target:** `AIAgentKeyboard` (Custom Keyboard Extension)

**New file:** `ui/AIAgentKeyboard/AgentKeyboardViewController.swift`

```swift
import UIKit
import SwiftUI

/// Custom keyboard controller that provides both:
/// 1. A standard keyboard with an "Agent" button in the toolbar
/// 2. An expandable agent interface when the button is tapped
///
/// The agent button appears above the keyboard. When tapped, the keyboard
/// area transforms into a prompt input + streaming response view.
///
/// Full Access required for: network (Gemini API), App Group (shared data)
class AgentKeyboardViewController: UIInputViewController {
    
    private var isAgentModeActive = false
    private var hostingController: UIHostingController<AgentKeyboardView>?
    private let agentState = KeyboardAgentState()
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        // Create the SwiftUI view for the agent interface
        let view = AgentKeyboardView(
            state: agentState,
            insertText: { [weak self] text in
                self?.textDocumentProxy.insertText(text)
            },
            deleteBackward: { [weak self] in
                self?.textDocumentProxy.deleteBackward()
            },
            switchToSystemKeyboard: { [weak self] in
                self?.advanceToNextInputMode()
            }
        )
        
        let hosting = UIHostingController(rootView: view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.view.backgroundColor = .clear
        
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        
        // Set keyboard height (expandable)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        
        hostingController = hosting
    }
    
    func setAgentMode(_ active: Bool) {
        isAgentModeActive = active
        // Adjust keyboard height
        let height: CGFloat = active ? 400 : 60  // Agent toolbar is 60pt
        view.frame.size.height = height
    }
}
```

### 5.2 Keyboard Agent View

**New file:** `ui/AIAgentKeyboard/AgentKeyboardView.swift`

```swift
/// SwiftUI view hosted inside the keyboard extension.
///
/// Two modes:
/// 1. Toolbar mode (collapsed): Single row with agent button + quick actions
/// 2. Agent mode (expanded): Full prompt input + streaming response
struct AgentKeyboardView: View {
    @ObservedObject var state: KeyboardAgentState
    let insertText: (String) -> Void
    let deleteBackward: () -> Void
    let switchToSystemKeyboard: () -> Void
    
    var body: some View {
        VStack(spacing: 0) {
            if state.isExpanded {
                // EXPANDED: Full agent interface
                agentInterface
            } else {
                // COLLAPSED: Toolbar with agent button
                agentToolbar
            }
        }
        .background(Color(.systemGroupedBackground))
    }
    
    var agentToolbar: some View {
        HStack(spacing: 12) {
            // Globe button (switch keyboard)
            Button(action: switchToSystemKeyboard) {
                Image(systemName: "globe")
            }
            
            Divider().frame(height: 24)
            
            // Agent button (main trigger)
            Button {
                withAnimation(.spring(response: 0.3)) {
                    state.isExpanded = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain.head.profile")
                    Text("Ask Agent")
                        .font(.caption.bold())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.blue)
                .foregroundStyle(.white)
                .clipShape(Capsule())
            }
            
            Spacer()
            
            // Quick actions
            Button { /* paste last response */ } label: {
                Image(systemName: "doc.on.clipboard")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }
    
    var agentInterface: some View {
        VStack(spacing: 8) {
            // Header with collapse button
            HStack {
                Text("AI Agent")
                    .font(.subheadline.bold())
                Spacer()
                Button {
                    withAnimation { state.isExpanded = false }
                } label: {
                    Image(systemName: "chevron.down")
                }
            }
            .padding(.horizontal)
            
            // Prompt input
            HStack {
                TextField("Ask anything...", text: $state.query)
                    .textFieldStyle(.roundedBorder)
                
                Button {
                    Task { await state.executeQuery() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(state.query.isEmpty || state.isExecuting)
            }
            .padding(.horizontal)
            
            // Response area (scrollable)
            if !state.response.isEmpty || state.isExecuting {
                ScrollView {
                    VStack(alignment: .leading) {
                        if state.isExecuting {
                            HStack {
                                ProgressView()
                                Text(state.statusText)
                                    .font(.caption)
                            }
                        }
                        
                        Text(state.response)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal)
                }
                .frame(maxHeight: 200)
                
                // Insert response into text field
                Button {
                    insertText(state.response)
                    withAnimation { state.isExpanded = false }
                } label: {
                    Label("Insert Response", systemImage: "text.insert")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .padding(.bottom, 8)
            }
        }
    }
}
```

### 5.3 Keyboard Agent State

**New file:** `ui/AIAgentKeyboard/KeyboardAgentState.swift`

```swift
/// State management for the keyboard extension agent.
/// Uses App Group shared container for API key and session data.
/// Calls Gemini API directly (no backend dependency).
@MainActor
class KeyboardAgentState: ObservableObject {
    @Published var isExpanded = false
    @Published var query = ""
    @Published var response = ""
    @Published var isExecuting = false
    @Published var statusText = "Ready"
    
    private let geminiService: KeyboardGeminiService
    
    init() {
        // Load API key from App Group shared UserDefaults
        let sharedDefaults = UserDefaults(suiteName: "group.com.aiagent.shared")
        let apiKey = sharedDefaults?.string(forKey: "gemini_api_key") ?? ""
        self.geminiService = KeyboardGeminiService(apiKey: apiKey)
    }
    
    func executeQuery() async {
        guard !query.isEmpty else { return }
        isExecuting = true
        response = ""
        statusText = "Thinking..."
        
        let stream = geminiService.sendPrompt(query)
        do {
            for try await event in stream {
                switch event {
                case .text(let chunk):
                    response += chunk
                case .toolCall(let call):
                    statusText = "Using \(call.name)..."
                case .complete:
                    statusText = "Done"
                    isExecuting = false
                case .error(let msg):
                    statusText = "Error: \(msg)"
                    isExecuting = false
                default:
                    break
                }
            }
        } catch {
            statusText = "Failed: \(error.localizedDescription)"
            isExecuting = false
        }
    }
}
```

---

## Phase 6: Share Extension

**Goal:** "Analyze this" from any app's Share Sheet. User selects text/URL/image, taps Share, selects "Ask Agent," gets analysis.

### 6.1 Share Extension Target

**New target:** `AIAgentShare` (Share Extension)

**New file:** `ui/AIAgentShare/ShareViewController.swift`

```swift
import UIKit
import SwiftUI

class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        
        // Extract shared content
        guard let extensionItem = extensionContext?.inputItems.first as? NSExtensionItem,
              let attachments = extensionItem.attachments else {
            dismiss()
            return
        }
        
        Task {
            let content = await extractContent(from: attachments)
            showAgentUI(with: content)
        }
    }
    
    func showAgentUI(with content: SharedContent) {
        let view = ShareAgentView(
            content: content,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        )
        let hosting = UIHostingController(rootView: view)
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.view.frame = view.bounds
        hosting.didMove(toParent: self)
    }
}
```

### 6.2 Share Agent View

**New file:** `ui/AIAgentShare/ShareAgentView.swift`

```swift
/// UI presented when user shares content to "Ask Agent"
/// Shows the shared content, a prompt field, and streaming response.
struct ShareAgentView: View {
    let content: SharedContent
    let onDismiss: () -> Void
    @State private var additionalPrompt = ""
    @State private var response = ""
    @State private var isAnalyzing = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Shared content preview
                GroupBox("Shared Content") {
                    Text(content.preview)
                        .font(.caption)
                        .lineLimit(5)
                }
                
                // Additional instructions
                TextField("Additional instructions (optional)...", text: $additionalPrompt)
                    .textFieldStyle(.roundedBorder)
                
                // Analyze button
                Button {
                    Task { await analyze() }
                } label: {
                    Label(isAnalyzing ? "Analyzing..." : "Analyze with Agent",
                          systemImage: "brain.head.profile")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAnalyzing)
                
                // Response
                if !response.isEmpty {
                    ScrollView {
                        Text(response)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                
                Spacer()
            }
            .padding()
            .navigationTitle("AI Agent")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
    }
    
    func analyze() async {
        isAnalyzing = true
        let prompt = """
        Analyze the following content:
        ---
        \(content.text)
        ---
        \(additionalPrompt.isEmpty ? "Provide a summary and key insights." : additionalPrompt)
        """
        // Call Gemini via shared service...
    }
}
```

---

## Shared Infrastructure

### App Group Configuration

Add to all targets' entitlements:
```xml
<key>com.apple.security.application-groups</key>
<array>
    <string>group.com.aiagent.shared</string>
</array>
```

### Shared Gemini Service (Lightweight)

**New file:** `ui/AIAgentCore/SharedGeminiService.swift`

```swift
/// Lightweight Gemini client for use in extensions.
/// Extensions have strict memory limits (30-60MB), so this is a
/// stripped-down version of IOSGeminiService that only handles
/// single-turn prompts without tool calling.
///
/// For full tool execution, the extension deep-links to the main app.
final class SharedGeminiService: Sendable {
    let apiKey: String
    let model: String
    
    init(apiKey: String, model: String = "gemini-2.5-flash") {
        self.apiKey = apiKey
        self.model = model
    }
    
    func quickPrompt(_ text: String) async throws -> String {
        // Single REST call to Gemini, no streaming, no tools
        // Suitable for extensions with tight memory/time constraints
    }
    
    func streamPrompt(_ text: String) -> AsyncThrowingStream<String, Error> {
        // SSE streaming, no tools
        // For keyboard extension where we want real-time response
    }
}
```

### Shared App Group Storage

**New file:** `ui/AIAgentCore/AppGroupStorage.swift`

```swift
/// Shared storage accessible by all extension targets via App Group.
final class AppGroupStorage {
    static let suiteName = "group.com.aiagent.shared"
    static let shared = AppGroupStorage()
    
    private let defaults: UserDefaults
    
    init() {
        self.defaults = UserDefaults(suiteName: Self.suiteName)!
    }
    
    var apiKey: String? {
        get { defaults.string(forKey: "gemini_api_key") }
        set { defaults.set(newValue, forKey: "gemini_api_key") }
    }
    
    var recentQueries: [String] {
        get { defaults.stringArray(forKey: "recent_queries") ?? [] }
        set { defaults.set(Array(newValue.prefix(20)), forKey: "recent_queries") }
    }
    
    var lastResponse: String? {
        get { defaults.string(forKey: "last_response") }
        set { defaults.set(newValue, forKey: "last_response") }
    }
    
    func addRecentQuery(_ query: String) {
        var queries = recentQueries
        queries.removeAll { $0 == query }
        queries.insert(query, at: 0)
        recentQueries = queries
    }
}
```

---

## File Manifest

### New Xcode Targets (4)

```
AIAgentWidget/        (Widget Extension)
AIAgentKeyboard/      (Keyboard Extension)
AIAgentShare/         (Share Extension)
AIAgentCore/          (Shared Framework)
```

### New Files (~25 files)

```
PHASE 1 — In-App Floating Search:
  ui/AIAgentUI/Views/Components/FloatingAgentBubble.swift
  ui/AIAgentUI/Views/Components/FloatingSearchBar.swift
  ui/AIAgentUI/Window/FloatingSearchController.swift
  ui/AIAgentUI/State/FloatingSearchState.swift

PHASE 2 — App Intents + Spotlight:
  ui/AIAgentUI/Intents/AskAgentIntent.swift
  ui/AIAgentUI/Intents/AgentShortcuts.swift
  ui/AIAgentUI/Intents/QuickActionIntents.swift
  ui/AIAgentUI/Intents/SpotlightIndexer.swift

PHASE 3 — Widgets:
  ui/AIAgentWidget/AIAgentWidgets.swift
  ui/AIAgentWidget/AgentLiveActivityView.swift
  ui/AIAgentWidget/WidgetBundle.swift

PHASE 4 — Live Activity:
  ui/AIAgentUI/LiveActivity/AgentActivityAttributes.swift
  ui/AIAgentUI/LiveActivity/AgentLiveActivityManager.swift

PHASE 5 — Keyboard Extension:
  ui/AIAgentKeyboard/AgentKeyboardViewController.swift
  ui/AIAgentKeyboard/AgentKeyboardView.swift
  ui/AIAgentKeyboard/KeyboardAgentState.swift
  ui/AIAgentKeyboard/KeyboardGeminiService.swift
  ui/AIAgentKeyboard/Info.plist

PHASE 6 — Share Extension:
  ui/AIAgentShare/ShareViewController.swift
  ui/AIAgentShare/ShareAgentView.swift
  ui/AIAgentShare/Info.plist

SHARED:
  ui/AIAgentCore/SharedGeminiService.swift
  ui/AIAgentCore/AppGroupStorage.swift
```

### Modified Files

```
ui/project.yml               — Add 4 new targets
ui/Package.swift              — Add ActivityKit dependency
ui/AIAgentUI/App/AIAgentUIApp.swift — Setup FloatingSearchController on launch
ui/AIAgentUI/App/AIAgent-iOS.entitlements — Add App Group
ui/AIAgentUI/App/Info-iOS.plist — Add Live Activity support
```

---

## Implementation Priority

```
                        Impact
                          ^
                          |
     Phase 5              |    Phase 2
     (Keyboard)           |    (Spotlight + Siri)
     System-wide          |    System-wide
     Full agent           |    Apple-native
                          |
    ──────────────────────┼──────────────────── Effort →
                          |
     Phase 1              |    Phase 3
     (Floating bubble)    |    (Widgets)
     In-app only          |    Launch buttons
     Full agent           |    
                          |
     Phase 6              |    Phase 4
     (Share ext)          |    (Live Activity)
     Contextual           |    Status display
```

### Recommended Order

1. **Phase 1** (Floating bubble) — Highest ROI, fully within existing app, no new targets needed
2. **Phase 2** (App Intents) — System-wide reach, Apple-sanctioned, no App Store risk
3. **Phase 4** (Live Activity) — Great UX for multi-step agent execution
4. **Phase 3** (Widgets) — Quick-launch buttons, low effort
5. **Phase 5** (Keyboard) — Highest capability, but most complex (new target, Full Access)
6. **Phase 6** (Share Extension) — Contextual agent, nice-to-have
