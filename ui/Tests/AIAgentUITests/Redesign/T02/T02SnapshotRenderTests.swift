import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit

/// Visual self-check helper: renders every preview state to PNG under
/// `handoff/diff/01/` (live log) and `handoff/diff/02/` (composer).
/// Opt-in, so a normal test run never writes files:
/// `T02_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T02SnapshotRenderTests`
@Suite("T02 snapshot render", .enabled(if: ProcessInfo.processInfo.environment["T02_WRITE_SNAPSHOTS"] == "1"))
@MainActor
struct T02SnapshotRenderTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func write<V: View>(_ view: V, scheme: ColorScheme, to url: URL) throws {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view
                .environment(\.staticSnapshotRendering, true)
                .environment(\.colorScheme, scheme)
                .padding(20)
                .background(scheme == .dark ? Theme.dark.deskBottom.color : Theme.light.deskTop.color))
            renderer.scale = 1
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff) {
                data = bitmap.representation(using: .png, properties: [:])
            }
        }
        guard let data else { Issue.record("render failed for \(url.lastPathComponent)"); return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    @Test func renderLiveLogStates() throws {
        let dir = Self.repoRoot.appendingPathComponent("handoff/diff/01")
        for state in TimelinePreviewState.allCases {
            try write(TimelinePreviewPanel(state: state), scheme: .light,
                      to: dir.appendingPathComponent("app-\(state.rawValue).png"))
        }
        for state in [TimelinePreviewState.idle, .running, .waiting, .done] {
            try write(TimelinePreviewPanel(state: state), scheme: .dark,
                      to: dir.appendingPathComponent("app-\(state.rawValue)-dark.png"))
        }
    }

    /// The 300 × 400 minimum panel (shared rules; T13-QA Q-QA-2 / Q-QA-3).
    @Test func renderMinimumPanel() throws {
        let log = Self.repoRoot.appendingPathComponent("handoff/diff/01")
        for state in [TimelinePreviewState.idle, .running, .waiting, .done, .failed] {
            for scheme in [ColorScheme.light, .dark] {
                try write(TimelinePreviewPanel(state: state, width: 300, height: 400), scheme: scheme,
                          to: log.appendingPathComponent("app-min-\(state.rawValue)\(scheme == .dark ? "-dark" : "").png"))
            }
        }
        let composer = Self.repoRoot.appendingPathComponent("handoff/diff/02")
        for state in [ComposerPreviewState.idle, .draft, .planDeep, .running, .talking] {
            try write(ComposerPreviewPanel(state: state, width: 300), scheme: .light,
                      to: composer.appendingPathComponent("app-min-\(state.rawValue).png"))
        }
    }

    @Test func renderComposerStates() throws {
        let dir = Self.repoRoot.appendingPathComponent("handoff/diff/02")
        for state in ComposerPreviewState.allCases {
            try write(ComposerPreviewPanel(state: state), scheme: .light,
                      to: dir.appendingPathComponent("app-\(state.rawValue).png"))
        }
        for state in [ComposerPreviewState.idle, .draft, .running] {
            try write(ComposerPreviewPanel(state: state), scheme: .dark,
                      to: dir.appendingPathComponent("app-\(state.rawValue)-dark.png"))
        }
    }
}
#endif
