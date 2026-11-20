#if os(macOS)
import AppKit
import SwiftUI
import Foundation
import Testing
@testable import AIAgentApp

@Suite("Timeline animation scope") @MainActor
struct TimelineAnimationScopeTests {
    private func source(_ name: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while root.path != "/" {
            let path = root.appendingPathComponent("ui/AIAgentUI/Views/Timeline/" + name)
            if FileManager.default.fileExists(atPath: path.path) {
                return try String(contentsOf: path, encoding: .utf8)
            }
            root.deleteLastPathComponent()
        }
        throw NSError(domain: "Missing checked-in animation source", code: 1)
    }

    @Test func repeatingLifecycleDoesNotOpenAnimationTransactions() throws {
        let header = try source("TimelineHeaderView.swift")
        let nodes = try source("TimelineNodeViews.swift")
        let ring = header.components(separatedBy: "struct TimelineRing:")[1]
            .components(separatedBy: "// MARK: - Header")[0]
        let halo = nodes.components(separatedBy: "struct TimelineHalo:")[1]
            .components(separatedBy: "struct TimelineSpinner:")[0]
        let spinner = nodes.components(separatedBy: "struct TimelineSpinner:")[1]
            .components(separatedBy: "struct TimelineDots:")[0]
        // Their loops run on Core Animation layers (TimelineLoopLayer): no SwiftUI animation
        // transaction at all, so nothing repeating reaches the hosting view's layout or siblings
        // (a repeatForever re-laid out the whole thread every frame).
        for visual in [ring, halo, spinner] {
            #expect(!visual.contains("withAnimation"))
            #expect(!visual.contains("repeatForever"))
            #expect(visual.contains("TimelineLoopLayer("))
        }
    }

    @Test func nativeParentAndSiblingTransactionsStayUnanimated() async throws {
        let probe = TimelineTransactionProbe()
        let root = HStack {
            VStack {
                TimelineRing(size: 28, color: .blue, isActive: true)
                TimelineHalo(color: .blue).frame(width: 22, height: 22)
                TimelineSpinner(color: .blue)
            }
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
        // Never ordered front, focused or attached to the owner's windows.
        for width: CGFloat in [320, 420, 280, 320] {
            host.frame.size.width = width
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(probe.names.contains("parent") && probe.names.contains("sibling"))
        #expect(probe.animated.isEmpty)
    }
}

@MainActor private final class TimelineTransactionProbe {
    var names = Set<String>()
    var animated: [String] = []
    func record(_ name: String, _ transaction: Transaction) {
        names.insert(name)
        if transaction.animation != nil { animated.append(name) }
    }
}
#endif
