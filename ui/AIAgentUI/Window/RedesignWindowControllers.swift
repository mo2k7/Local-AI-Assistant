#if os(macOS)
//
//  RedesignWindowControllers.swift
//  AIAgentUI
//
//  Redesign T13 (integration): the app's windows besides the floating panel.
//    - `AgentWindowController`: the full window, Timeline | Terminal tabs (T02 / T06).
//      The workspace and capture panel share one task surface; pending cards pin Timeline.
//    - `PlanReviewWindowController`: T04's plan review (1100 × 720, min 960 × 560).
//    - `ReceiptWindowController`: T10's receipt window with Task History.
//    - `OnboardingWindowController`: T12's first-run setup (720 × 520, fixed).
//  The workspace uses native titlebar/content bounds. Other windows retain transparent,
//  full-size-content titlebars with space for the system traffic lights.
//

import AppKit
import SwiftUI

@MainActor
enum RedesignWindow {
    /// Configure native or full-size chrome before SwiftUI negotiates content bounds.
    static func make<Content: View>(
        title: String, size: CGSize, minSize: CGSize, resizable: Bool = true,
        nativeChrome: Bool = false, content: Content
    ) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if !nativeChrome { style.insert(.fullSizeContentView) }
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: style,
                              backing: .buffered, defer: false)
        window.title = title
        window.titleVisibility = nativeChrome ? .visible : .hidden
        window.titlebarAppearsTransparent = !nativeChrome
        window.isMovableByWindowBackground = !nativeChrome
        if nativeChrome {
            window.backgroundColor = .windowBackgroundColor
            window.isOpaque = true
            window.toolbarStyle = .unified
        }
        window.isReleasedWhenClosed = false
        window.minSize = minSize
        // Install SwiftUI only after the titlebar/content-area contract is final.
        let host = NSHostingController(rootView: content)
        if nativeChrome {
            // AppKit owns window dimensions; child ideal/minimum sizes cannot resize it.
            host.sizingOptions = []
        }
        window.contentViewController = host
        window.setContentSize(size)
        window.center()
        return window
    }

    static func bringForward(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Full window (Timeline | Terminal)

@MainActor
final class AgentWindowModel: ObservableObject {
    @Published private var requestedSection: AgentWorkspaceSection = .timeline
    @Published var sidebarVisibility: NavigationSplitViewVisibility = .all
    @Published var showsInspector = false
    @Published var sessionQuery = ""

    var section: AgentWorkspaceSection {
        get { DesktopTaskPresentation.hasPendingApproval ? .timeline : requestedSection }
        set { requestedSection = newValue }
    }

    /// A pending decision always has a visible route. Restore the requested tab
    /// after the host resolves it; selecting Terminal never answers a card.
    var tab: TerminalWindowTab {
        get { section == .terminal ? .terminal : .timeline }
        set { section = newValue == .terminal ? .terminal : .timeline }
    }
}

@MainActor
final class AgentWindowController: NSObject, NSWindowDelegate {
    static let shared = AgentWindowController()
    /// Room for the run board's four columns beside the run inspector (Session 4).
    static let size = CGSize(width: 1440, height: 900)
    static let minSize = CGSize(width: 720, height: 480)

    let model = AgentWindowModel()
    /// Session 4: the Workspaces → Runs window, shown once the backend speaks `run.*`.
    private(set) lazy var workspace = WorkspaceEnvironment.live(appState: .shared)
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }
    /// Session 6: whether the owner is looking at this window (run notifications).
    var isWindowKey: Bool { window?.isKeyWindow == true }

    func show(tab: TerminalWindowTab, appState: AppState = .shared) {
        if FloatingPanelController.shared.isVisible && DesktopTaskPresentation.hasPendingApproval {
            FloatingPanelController.shared.show()
            return
        }
        FloatingPanelController.shared.hideForWorkspace()
        DesktopTaskPresentation.shared.surface = .workspace
        model.tab = tab
        if tab == .terminal {
            workspace.navigation.revealTerminal()
        }
        if window == nil {
            let made = RedesignWindow.make(
                title: "AI Agent", size: Self.size, minSize: Self.minSize,
                nativeChrome: true, content: AgentWindowView(model: model, appState: appState, workspace: workspace))
            made.delegate = self
            window = made
        }
        bringForward()
    }

    /// Reuse the single task surface, and never cover its pending approval with Settings.
    func showSettings(appState: AppState = .shared, link: SettingsDeepLink? = nil) {
        show(tab: .timeline, appState: appState)
        if DesktopWorkspacePolicy.openSettings(model: model, navigation: .shared) {
            AppNavigation.shared.inlineSettingsDeepLink = link
        }
    }

    func bringForward() {
        if let window { RedesignWindow.bringForward(window) }
    }

    /// Session 4: the chat's Open in Run Board for a delegated agent.
    func revealRun(_ id: RunID) async -> Bool {
        guard await workspace.reveal(id) else { return false }
        show(tab: .timeline)
        return true
    }

    /// Session 4: Inbox and Skills open in the workspace window's sidebar when it's up.
    func openWorkspaceDestination(_ destination: WorkspaceDestination) -> Bool {
        guard workspace.open(destination) else { return false }
        show(tab: .timeline)
        return true
    }

    func hideForPanel() { window?.orderOut(nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !DesktopTaskPresentation.hasPendingApproval
    }

    /// Projects (Session 4): a chat delete waiting behind Undo goes through when the window closes.
    func windowWillClose(_ notification: Notification) {
        Task { await workspace.flushPendingUndo() }
    }
}

/// Projects (Session 4): a chat opened from the sidebar, in the same task surface the window
/// always shows (composer, timeline, approvals), switched to that chat first.
struct WorkspaceChatSurface: View {
    let sessionID: String
    @ObservedObject var appState: AppState

    /// Runs again once the chat appears in the list (it may open before the list arrives).
    private struct ChatSurfaceKey: Hashable {
        let sessionID: String
        let listed: Bool
    }

    var body: some View {
        DesktopTaskSurface(surface: .workspace, appState: appState)
            .environment(\.nativeWorkspace, true)
            .task(id: ChatSurfaceKey(sessionID: sessionID,
                                     listed: appState.sessions.contains { $0.sessionId == sessionID })) {
                // Switches to the chat, or loads the open chat's history if it never arrived.
                await appState.showChat(sessionID, while: {
                    !Task.isCancelled && !DesktopTaskPresentation.hasPendingApproval
                })
            }
    }
}

/// The workspace hosts the exact task view used by capture, including the shared
/// draft, attachments, session picker, status, approvals and existing Stop path.
struct AgentWindowView: View {
    @ObservedObject var model: AgentWindowModel
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    @ObservedObject private var presentation = DesktopTaskPresentation.shared
    /// Session 4's Workspaces → Runs window; the single-task view stays until `run.*` answers.
    let workspace: WorkspaceEnvironment

    var body: some View {
        Group {
            if presentation.showsRunWorkspace(available: workspace.availability.isAvailable) {
                WorkspaceRootView(env: workspace, settings: {
                    AnyView(InlineSettingsView(appState: appState, isPresented: Binding(
                        get: { true },
                        set: { if !$0 { workspace.navigation.destination = .board(workspace.currentWorkspaceID) } }),
                        deepLink: Binding(get: { AppNavigation.shared.inlineSettingsDeepLink },
                                          set: { AppNavigation.shared.inlineSettingsDeepLink = $0 })))
                }, chat: { sessionID in
                    AnyView(WorkspaceChatSurface(sessionID: sessionID, appState: appState))
                }, terminal: {
                    if DesktopTaskPresentation.hasPendingApproval {
                        return AnyView(DesktopTaskSurface(surface: .workspace, appState: appState)
                            .environment(\.nativeWorkspace, true))
                    }
                    return AnyView(TerminalPanelView(state: .shared, chat: chatState,
                        approvalResponder: appState.approvalResponder, executionMode: appState.executionMode,
                        sessionId: appState.activeSessionId, onOpenShellRules: {
                            AppNavigation.shared.inlineSettingsDeepLink = .pane(.withoutAsking)
                            workspace.navigation.destination = .settings
                        }))
                })
                .frame(minWidth: AgentWindowController.minSize.width,
                       minHeight: AgentWindowController.minSize.height)
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                legacy
            }
        }
        .onChange(of: appState.sessions) { _, sessions in workspace.legacySessions = sessions }
    }

    private var legacy: some View {
        DesktopWorkspaceView(model: model, appState: appState)
            .frame(minWidth: AgentWindowController.minSize.width,
                   minHeight: AgentWindowController.minSize.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.nativeWorkspace, true)
            .background {
                if model.section != .timeline {
                    TimelineRecorderDriver(appState: appState, chatState: chatState,
                                           connectionState: .shared, recorder: .shared)
                }
            }
            .onChange(of: DesktopTaskPresentation.hasPendingApproval) { _, pending in
                if pending { PlanReviewWindowController.shared.revealPendingDecision() }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Task Details", systemImage: "sidebar.trailing") {
                        model.showsInspector.toggle()
                    }
                    .disabled(DesktopTaskPresentation.hasPendingApproval)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help("Show context and connection details")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Compact Panel", systemImage: "rectangle.compress.vertical") {
                        FloatingPanelController.shared.show()
                    }
                    .disabled(DesktopTaskPresentation.hasPendingApproval)
                    .help(DesktopTaskPresentation.hasPendingApproval
                        ? "Answer the visible decision first" : "Continue in the compact panel")
                }
                ToolbarItem(placement: .primaryAction) {
                    if chatState.status.isBusy || appState.isSendingPrompt {
                        Button("Stop", systemImage: "stop.fill") {
                            Task { @MainActor in await appState.cancel() }
                        }
                        .help("Stop the current task")
                    }
                }
            }
    }
}

enum AgentWindowCopy {
    static let emptyTimeline = "Ask a question or describe a task below."
}

// MARK: - Plan review

@MainActor
final class PlanReviewWindowController: NSObject, NSWindowDelegate {
    static let shared = PlanReviewWindowController()

    private var window: NSWindow?
    private weak var shownModel: PlanReviewModel?

    func show(_ model: PlanReviewModel) {
        guard !DesktopTaskPresentation.hasPendingApproval else {
            revealTaskSurface()
            return
        }
        if window == nil || shownModel !== model {
            window?.delegate = nil
            window?.close()
            let made = RedesignWindow.make(
                title: "Review Plan",
                size: CGSize(width: PlanReviewMetrics.windowWidth, height: PlanReviewMetrics.windowHeight),
                minSize: CGSize(width: PlanReviewMetrics.minWidth, height: PlanReviewMetrics.minHeight),
                content: PlanReviewWindow(model: model))
            made.delegate = self
            window = made
            shownModel = model
        }
        if let window { RedesignWindow.bringForward(window) }
    }

    /// A live decision belongs to the shared task surface, never the detail window.
    func revealPendingDecision() {
        guard window?.isVisible == true else { return }
        window?.orderOut(nil)
        revealTaskSurface()
    }

    private func revealTaskSurface() {
        if DesktopTaskPresentation.shared.surface == .workspace {
            AgentWindowController.shared.bringForward()
        } else {
            FloatingPanelController.shared.show()
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        shownModel = nil
    }
}

// MARK: - Receipt and Task History

@MainActor
final class ReceiptWindowController: NSObject, NSWindowDelegate {
    static let shared = ReceiptWindowController()
    static let size = CGSize(width: 980, height: 660)
    static let minSize = CGSize(width: 720, height: 480)

    private var window: NSWindow?

    /// The receipt's window with Task History beside it, or Task History alone when nil.
    func show(_ receipt: TaskReceipt?, state: ReceiptViewState = .init()) {
        let center = ReceiptCenter.shared
        let store = TaskHistoryStore.shared
        store.failedOpen = nil
        store.present(receipt, state: state)
        if window == nil {
            let content = AnyView(LiveTaskHistoryView(store: store, center: center))
            let made = RedesignWindow.make(title: "Task History", size: Self.size, minSize: Self.minSize,
                                           content: content)
            made.delegate = self
            window = made
        }
        if window?.isVisible != true || receipt == nil {
            Task { await store.refresh() }
        }
        if let window { RedesignWindow.bringForward(window) }
    }

    func windowWillClose(_ notification: Notification) {
        ReceiptCenter.shared.cancelPendingOpen()
        window = nil
    }
}

// MARK: - First-run setup

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?
    /// Runs when the owner closes the window without finishing (the panel shows; setup
    /// shows again next launch because `didOnboard` stays false).
    private var onClosedEarly: (@MainActor () -> Void)?
    private var finishing = false

    var isOpen: Bool { window?.isVisible == true }

    func show(model: OnboardingModel,
              onFinish: @escaping @MainActor () -> Void,
              onClosedEarly: @escaping @MainActor () -> Void,
              onOpenSettings: @escaping @MainActor (SettingsDeepLink) -> Void) {
        self.onClosedEarly = onClosedEarly
        if window == nil {
            let view = OnboardingView(
                model: model,
                onFinish: { [weak self] in
                    self?.finishing = true
                    self?.window?.close()
                    onFinish()
                },
                onOpenSettings: onOpenSettings)
            let made = RedesignWindow.make(
                title: "Set Up AI Agent", size: OnboardingView.windowSize, minSize: OnboardingView.windowSize,
                resizable: false, content: view)
            made.styleMask.remove(.miniaturizable)
            made.delegate = self
            window = made
        }
        if let window { RedesignWindow.bringForward(window) }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        if !finishing { onClosedEarly?() }
        finishing = false
        onClosedEarly = nil
    }
}
#endif
