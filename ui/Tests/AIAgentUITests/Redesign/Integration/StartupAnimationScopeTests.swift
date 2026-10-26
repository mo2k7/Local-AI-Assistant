#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Startup animation scope", .serialized) @MainActor
struct StartupAnimationScopeTests {
    @Test(arguments: [false, true])
    func repeatingIconDoesNotAnimateParentOrSibling(reduceMotion: Bool) async throws {
        let probe = StartupTransactionProbe()
        let root = HStack {
            Image(systemName: "brain")
                .transaction { probe.record("icon", $0) }
                .modifier(StartupIconMotion(isLoading: true))
            Color.clear.frame(width: 120, height: 80)
                .transaction { probe.record("sibling", $0) }
        }
        .forceReducedMotion(reduceMotion)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction { probe.record("parent", $0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        // Never shown, activated or connected to the owner's application state.
        for width: CGFloat in [320, 420, 280, 320] {
            host.frame.size.width = width
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(probe.names.contains("parent") && probe.names.contains("sibling"))
        #expect(!probe.animated.contains("parent"))
        #expect(!probe.animated.contains("sibling"))
        if reduceMotion {
            #expect(!probe.animated.contains("icon"))
        }
    }
}

@MainActor private final class StartupTransactionProbe {
    var names = Set<String>()
    var animated = Set<String>()
    func record(_ name: String, _ transaction: Transaction) {
        names.insert(name)
        if transaction.animation != nil { animated.insert(name) }
    }
}
#endif
