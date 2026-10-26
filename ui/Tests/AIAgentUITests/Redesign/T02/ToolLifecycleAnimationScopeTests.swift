#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Tool lifecycle animation scope") @MainActor
struct ToolLifecycleAnimationScopeTests {
    @Test(arguments: [ToolCallStatus.pending, .executing, .success, .failed])
    func repeatingToolIconDoesNotAnimateParentOrSibling(status: ToolCallStatus) async throws {
        let probe = ToolLifecycleTransactionProbe()
        let root = HStack {
            ToolCallLifecycleIcon(status: status)
            Color.clear.frame(width: 120, height: 80)
                .transaction { probe.record("sibling", $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction { probe.record("parent", $0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        // Invisible native host: no owner window, focus or task is touched.
        for width: CGFloat in [320, 420, 280, 320] {
            host.frame.size.width = width
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(probe.names.contains("parent") && probe.names.contains("sibling"))
        #expect(probe.animated.isEmpty)
    }
}

@MainActor private final class ToolLifecycleTransactionProbe {
    var names = Set<String>()
    var animated: [String] = []
    func record(_ name: String, _ transaction: Transaction) {
        names.insert(name)
        if transaction.animation != nil { animated.append(name) }
    }
}
#endif
