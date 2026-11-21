import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit

/// Visual self-check helper: renders the palette's prototype states to PNG under
/// `handoff/diff/03/`. Opt-in, so a normal test run never writes files:
/// `T03_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T03SnapshotRenderTests`
@Suite("T03 snapshot render", .enabled(if: ProcessInfo.processInfo.environment["T03_WRITE_SNAPSHOTS"] == "1"))
@MainActor
struct T03SnapshotRenderTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func write<V: View>(_ view: V, scheme: ColorScheme, to url: URL) throws {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let palette = Theme.palette(for: scheme)
            let renderer = ImageRenderer(content: view
                .environment(\.colorScheme, scheme)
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

    @Test func renderPaletteStates() throws {
        let dir = Self.repoRoot.appendingPathComponent("handoff/diff/03")
        for state in PalettePreviewState.allCases {
            try write(PalettePreviewPanel(state: state), scheme: .light,
                      to: dir.appendingPathComponent("app-\(state.rawValue).png"))
            try write(PalettePreviewPanel(state: state, busy: true), scheme: .light,
                      to: dir.appendingPathComponent("app-\(state.rawValue)-running.png"))
        }
        for state in [PalettePreviewState.default, .drill, .task] {
            try write(PalettePreviewPanel(state: state), scheme: .dark,
                      to: dir.appendingPathComponent("app-\(state.rawValue)-dark.png"))
        }
        try write(PalettePreviewPanel(state: .default, side: .left), scheme: .light,
                  to: dir.appendingPathComponent("app-edge-flip.png"))
        try write(PalettePreviewPanel(state: .task, busy: true, side: .left), scheme: .dark,
                  to: dir.appendingPathComponent("app-edge-flip-dark.png"))
    }

    /// The live catalog with test input (what the app lists: no screen or file groups,
    /// stubs shown as unavailable).
    @Test func renderLiveCatalog() throws {
        let dir = Self.repoRoot.appendingPathComponent("handoff/diff/03")
        var input = PaletteLiveInput()
        input.sessions = [
            SessionListItem(sessionId: "a", title: "This session", memoryMode: .on, updatedAt: 3, status: "active"),
            SessionListItem(sessionId: "b", title: "Clean up Downloads", memoryMode: .on, updatedAt: 2, status: "active"),
            SessionListItem(sessionId: "c", title: "Study guide from Week 6 slides", memoryMode: .on, updatedAt: 1,
                            status: "active"),
        ]
        input.activeSessionId = "a"
        input.shell.totalCount = 12
        input.shell.lastExit = 0
        input.shell.latestCommand = "du -sh ~/Downloads/* | sort -rh | head -5"
        input.shell.latestDetail = "Exit 0 · 2.4 s"
        var actions = PaletteActions()
        actions.ask = { _, _, done in done(true) }
        actions.stop = {}
        actions.setMode = { _ in }
        actions.setDeepThink = { _ in }
        actions.switchSession = { _ in }
        actions.openTerminal = {}
        actions.openNotes = {}
        let idle = PaletteLiveCatalog.build(input, actions: actions)
        try write(PaletteSnapshotPanel(model: PaletteModel(isOpen: true), catalog: idle), scheme: .light,
                  to: dir.appendingPathComponent("app-live-idle.png"))

        input.agentState = .running
        input.runningTask = .init(title: "Clean up Downloads", startedAt: Date().addingTimeInterval(-7.2),
                                  stepLabel: "Running command")
        input.shell.runningCount = 1
        input.shell.runningCommand = "du -sh ~/Downloads/* | sort -rh | head -5"
        input.shell.latestDetail = "3.2G  Xcode_26.0.1.xip"
        let running = PaletteLiveCatalog.build(input, actions: actions)
        try write(PaletteSnapshotPanel(model: PaletteModel(isOpen: true, query: "skip the installers please"),
                                       catalog: running), scheme: .light,
                  to: dir.appendingPathComponent("app-live-running-correction.png"))
        try write(PaletteSnapshotPanel(model: PaletteModel(isOpen: true, selection: 1), catalog: running),
                  scheme: .dark, to: dir.appendingPathComponent("app-live-running-dark.png"))
    }
}

/// A 420 × 680 stand-in panel with a given catalog (snapshots only).
private struct PaletteSnapshotPanel: View {
    let model: PaletteModel
    let catalog: PaletteCatalog

    var body: some View {
        PaletteOverlay(model: model, catalog: catalog, previewPresentation: .inline(.right))
            .frame(width: 420, height: 680)
            .background(RoundedRectangle(cornerRadius: 20).fill(Theme.panelBackground))
            .padding(.trailing, 330)
            .padding(24)
            .environment(\.staticSnapshotRendering, true)
    }
}
#endif
