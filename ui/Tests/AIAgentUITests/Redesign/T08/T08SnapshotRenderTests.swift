import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit

/// Visual self-check helper: renders the drawer's states to PNG under
/// `handoff/diff/08/`. Opt-in, so a normal test run never writes files:
/// `T08_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T08SnapshotRenderTests`
@Suite("T08 snapshot render", .enabled(if: ProcessInfo.processInfo.environment["T08_WRITE_SNAPSHOTS"] == "1"))
@MainActor
struct T08SnapshotRenderTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func write<V: View>(_ view: V, scheme: ColorScheme, to url: URL) throws {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let palette = scheme == .dark ? Theme.dark : Theme.light
            let renderer = ImageRenderer(content: view
                .environment(\.staticSnapshotRendering, true)
                .environment(\.colorScheme, scheme)
                .padding(24)
                .background(LinearGradient(colors: [palette.deskTop.color, palette.deskBottom.color],
                                           startPoint: .top, endPoint: .bottom)))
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

    @Test func renderDrawerStates() throws {
        let dir = Self.repoRoot.appendingPathComponent("handoff/diff/08")
        for state in NotesDrawerPreviewState.allCases {
            try write(NotesDrawerPreview(state: state), scheme: .light,
                      to: dir.appendingPathComponent("app-\(state.rawValue).png"))
        }
        for state in [NotesDrawerPreviewState.study, .flash, .quizDone, .timeline, .large, .closed] {
            try write(NotesDrawerPreview(state: state), scheme: .dark,
                      to: dir.appendingPathComponent("app-\(state.rawValue)-dark.png"))
        }
    }
}
#endif
