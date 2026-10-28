import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// The live panel must never reach preview fixtures, and must keep the existing
/// security paths (inline approval host, legacy alert, Stop).
@Suite("T02 live path")
struct TimelineLivePathTests {
    static let uiRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // T02
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI")

    static let livePaths = [
        "Views/MainPanelView.swift",
        "Views/MainContentAreaView.swift",
        "Views/MainInputAreaView.swift",
        "Views/Components/MessageListView.swift",
        "Views/Timeline/TimelineModel.swift",
        "Views/Timeline/TimelineLive.swift",
        "Views/Timeline/TimelineNodeViews.swift",
        "Views/Timeline/TimelineHeaderView.swift",
        "Views/Composer/ComposerModel.swift",
        "Views/Composer/ComposerView.swift",
        "Views/Composer/ComposerTextView.swift",
        "Views/Composer/ComposerVoice.swift",
    ]

    static func source(_ path: String) throws -> String {
        try String(contentsOf: uiRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// Source with every `#if DEBUG … #endif` block removed (no nesting in these files).
    static func releaseSource(_ path: String) throws -> String {
        var out = "", skipping = false
        for line in try source(path).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "#if DEBUG" { skipping = true; continue }
            if skipping, trimmed == "#endif" { skipping = false; continue }
            if !skipping { out += line + "\n" }
        }
        return out
    }

    @Test func providerThoughtBubbleHasNoCopyOrSelectableText() throws {
        let source = try Self.source("Views/Timeline/TimelineNodeViews.swift")
        let start = try #require(source.range(of: "struct TimelineThinkingContent: View {"))
        let end = try #require(source.range(of: "struct TimelineToolContent: View {"))
        let bubble = String(source[start.lowerBound..<end.lowerBound])
        #expect(bubble.contains(".textSelection(.disabled)"))
        #expect(!bubble.contains(".textSelection(.enabled)"))
        #expect(!bubble.contains(".contextMenu"))
        #expect(!bubble.contains("NSPasteboard"))
        #expect(!bubble.contains("UIPasteboard"))
        #expect(bubble.contains("Model reasoning summary"))
    }

    @Test func noFixtureIsReachableFromTheLivePanel() throws {
        for path in Self.livePaths {
            let release = try Self.releaseSource(path)
            for name in ["RedesignFixtures", "TimelineFixtures", "PreviewApprovalResponder", "InMemory",
                         "simulateListening", "TimelinePreviewPanel", "ComposerPreviewPanel"] {
                #expect(!release.contains(name), "\(path) references \(name) outside #if DEBUG")
            }
        }
    }

    @Test func theInlineApprovalCardIsStillTheExistingHost() throws {
        let nodes = try Self.source("Views/Timeline/TimelineNodeViews.swift")
        // T13: the existing host over the one shared model per approval_id. Fix B (Q-01-1):
        // the row observes that model and hosts it in the `.bare` style under its own node.
        #expect(nodes.contains("model: registry.model(for: request, responder: responder),"))
        #expect(nodes.contains("ApprovalCardHost(\n                    model: model,\n                    style: .bare,"))
        #expect(nodes.contains("escapeTriggersDeny: registry.escapeTriggersDeny(for: request.approvalId)"))
        #expect(nodes.contains(".id(request.approvalId)"))
        // The legacy apply_ops / request_permission alert is still answered the same way.
        let panel = try Self.source("Views/MainPanelView.swift")
        #expect(panel.contains("respondToDestructiveToolConfirmation(approved: false)"))
        #expect(panel.contains("respondToDestructiveToolConfirmation(approved: true)"))
        // T13: the overlay opens through `AppNavigation`, with T11's deep link.
        #expect(panel.contains("InlineSettingsView(appState: appState, isPresented: showSettingsSheet,\n                                       deepLink: $navigation.inlineSettingsDeepLink)"))
        #expect(panel.contains("onDrop("))
        let content = try Self.source("Views/MainContentAreaView.swift")
        #expect(content.contains("TerminalDrawerView(state: .shared, availableHeight: proxy.size.height)"))
        #expect(content.contains("DocumentViewerModal(url: wrapper.url)"))
    }

    @Test func stopIsWiredToTheExistingCancel() throws {
        let input = try Self.source("Views/MainInputAreaView.swift")
        // Session 3: Stop goes through stopChat, which asks about a reply's live helpers first
        // and then ends in the same cancel.
        #expect(input.contains("await appState.stopChat()"))
        let gate = try Self.source("Mission/HelperControls.swift")
        #expect(gate.contains("await AppState.shared.cancel()"))
        #expect(input.contains("await appState.sendPrompt()"))
        let composer = try Self.source("Views/Composer/ComposerView.swift")
        #expect(composer.contains(".keyboardShortcut(\".\", modifiers: .command)"))
    }

    @Test func theTimelineNeverStartsItsOwnApprovalTimer() throws {
        // The host owns default-deny (C3/C16): the only timer near a card counts up, for display.
        let nodes = try Self.source("Views/Timeline/TimelineNodeViews.swift")
        #expect(!nodes.contains("confirmApproval"))
        #expect(!nodes.contains("asyncAfter"))
    }

    @MainActor @Test func inputFieldKeepsItsInitializer() {
        // DocumentChatOverlay (T09) builds InputField this way.
        var text = ""
        let binding = Binding(get: { text }, set: { text = $0 })
        _ = InputField(text: binding, placeholder: "Ask", isDisabled: false, accentColor: .blue,
                       isBusy: false, onAttach: nil, onSubmit: {})
    }
}
