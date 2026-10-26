#if os(macOS)
//
//  RedesignWindowControllers.swift
//  AIAgentUI
//
//  Redesign T13 (integration): the app's windows besides the floating panel.
//    - `AgentWindowController`: the full window, Timeline | Terminal tabs (T02 / T06).
//      One tab shows at a time, so the window never holds two approval cards (C19).
//    - `PlanReviewWindowController`: T04's plan review (1100 × 720, min 960 × 560).
//    - `ReceiptWindowController`: T10's receipt window with Task History.
//    - `OnboardingWindowController`: T12's first-run setup (720 × 520, fixed).
//  Each window has a transparent, full-size-content title bar: the views keep space for the
//  system traffic lights and draw no fake ones.
//

import AppKit
import SwiftUI

@MainActor
enum RedesignWindow {
    /// A titled window with a transparent, full-size-content title bar.
    static func make<Content: View>(
        title: String, size: CGSize, minSize: CGSize, resizable: Bool = true, content: Content
    ) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: style,
                              backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: content)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = minSize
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
    @Published var tab: TerminalWindowTab = .timeline
}

@MainActor
final class AgentWindowController {
    static let shared = AgentWindowController()
    static let size = CGSize(width: 1100, height: 720)
    static let minSize = CGSize(width: 720, height: 480)

    let model = AgentWindowModel()
    private var window: NSWindow?

    func show(tab: TerminalWindowTab, appState: AppState = .shared) {
        model.tab = tab
        if window == nil {
            window = RedesignWindow.make(
                title: "AI Agent", size: Self.size, minSize: Self.minSize,
                content: AgentWindowView(model: model, appState: appState))
        }
        if let window { RedesignWindow.bringForward(window) }
    }
}

/// The full window. The tab switcher sits in the 52 pt header of whichever tab shows.
struct AgentWindowView: View {
    @ObservedObject var model: AgentWindowModel
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    @ObservedObject var shellState: ShellState = .shared
    @ObservedObject var recorder: TimelineRunRecorder = .shared

    var body: some View {
        Group {
            switch model.tab {
            case .terminal:
                TerminalPanelView(
                    state: shellState,
                    chat: chatState,
                    approvalResponder: appState.approvalResponder,
                    executionMode: appState.executionMode,
                    sessionId: appState.activeSessionId,
                    tabs: AnyView(tabs),
                    onOpenShellRules: { AppNavigation.shared.openSettingsWindow(.pane(.withoutAsking)) })
            case .timeline:
                timeline
            }
        }
        .frame(minWidth: AgentWindowController.minSize.width, minHeight: AgentWindowController.minSize.height)
        .background(Theme.panelBackground)
    }

    private var tabs: some View {
        TerminalWindowTabs(selection: $model.tab, state: shellState,
                           hasPendingShellApproval: hasPendingShellApproval)
    }

    private var hasPendingShellApproval: Bool {
        TerminalLive.pendingShellApproval(toolCall: chatState.currentToolCall,
                                         isCancellationInFlight: chatState.isCancellationInFlight) != nil
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                tabs
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 80)       // the traffic lights' space on the leading side
            .frame(height: 52)
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
            if chatState.messageRows.isEmpty {
                Text(verbatim: AgentWindowCopy.emptyTimeline)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MessageListView(
                    rows: chatState.messageRows,
                    sessionId: appState.activeSessionId,
                    hasOlderMessages: chatState.hasOlderMessages,
                    hasNewerMessages: chatState.hasNewerMessages,
                    isLoadingOlderMessages: chatState.isLoadingOlderMessages,
                    status: chatState.status,
                    statusDetail: chatState.statusDetail,
                    activeToolCall: chatState.currentToolCall,
                    approvalResponder: appState.approvalResponder,
                    browseNotice: chatState.activeBrowsePolicyNotice,
                    isCancellationInFlight: chatState.isCancellationInFlight,
                    ledger: recorder.ledger,
                    reconnectAndRetry: { prompt in
                        Task { @MainActor in
                            await appState.reconnect()
                            if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                        }
                    },
                    runAgain: { prompt in
                        if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                    },
                    stopResponse: { Task { @MainActor in await appState.cancel() } },
                    stopAndRetry: { prompt in
                        Task { @MainActor in
                            await appState.cancel()
                            if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                        }
                    },
                    editInSettings: { ruleID in AppNavigation.shared.editInSettings(ruleID: ruleID, inWindow: true) },
                    showLog: nil,
                    reviewPlan: { call in
                        PlanReviewCoordinator.shared.reviewPlan(call, taskTitle: MainContentAreaView.taskTitle(chatState))
                    },
                    receiptForRun: { ReceiptCenter.shared.receipt(forRun: $0) },
                    onLoadOlderMessages: { await appState.loadOlderMessages() },
                    onRestoreLatestMessages: { await appState.restoreLatestMessagesWindow() }
                )
            }
        }
    }
}

enum AgentWindowCopy {
    /// The Timeline tab before the first prompt. The composer is in the floating panel.
    static let emptyTimeline = "Nothing has run yet. Ask from the panel (⌘K) and the steps show here."
}

// MARK: - Plan review

@MainActor
final class PlanReviewWindowController: NSObject, NSWindowDelegate {
    static let shared = PlanReviewWindowController()

    private var window: NSWindow?
    private weak var shownModel: PlanReviewModel?

    func show(_ model: PlanReviewModel) {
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

    /// The receipt's window, or Task History when nil (the production state until R5).
    func show(_ receipt: TaskReceipt?) {
        let center = ReceiptCenter.shared
        let content: AnyView
        if let receipt {
            content = AnyView(ReceiptView(receipt: receipt, placement: .window, journal: center.journal,
                                          actions: center.actions(for: receipt, placement: .window)))
        } else {
            // Task History's honest empty state (T10's own R5 stub: no `task.list` yet).
            content = AnyView(TaskHistoryView())
        }
        if let window {
            window.contentViewController = NSHostingController(rootView: content)
        } else {
            let made = RedesignWindow.make(title: "Task History", size: Self.size, minSize: Self.minSize,
                                           content: content)
            made.delegate = self
            window = made
        }
        if let window { RedesignWindow.bringForward(window) }
    }

    func windowWillClose(_ notification: Notification) {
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
