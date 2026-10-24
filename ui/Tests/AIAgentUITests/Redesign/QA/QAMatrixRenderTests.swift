#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// T13-QA · the offline part of the QA matrix (tasks/13-integration-qa.md): light, dark,
// Reduce Motion, the 300 × 400 minimum panel, and 200+ item lists (Plan, Terminal, Notes).
// Renders go through the surfaces' own static snapshot paths (ImageRenderer can't draw
// scroll views or AppKit text). PNGs are written only when `T13QA_RENDER_DIR` is set:
//   T13QA_RENDER_DIR="$PWD/handoff/diff/QA" swift test --package-path ui --filter QAMatrix

enum QAMode: String, CaseIterable, Sendable {
    case light, dark, reduceMotion
    var scheme: ColorScheme { self == .dark ? .dark : .light }
}

@MainActor
private func render<V: View>(_ view: V, mode: QAMode, staticPath: Bool = true) -> CGImage? {
    let content = view
        .environment(\.staticSnapshotRendering, staticPath)
        .environment(\.receiptRendersStatically, staticPath)
        .environment(\.colorScheme, mode.scheme)
        .forceReducedMotion(mode == .reduceMotion)
    var image: CGImage?
    NSAppearance(named: mode == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        image = renderer.cgImage
    }
    return image
}

@MainActor
private func write(_ image: CGImage?, _ name: String) throws {
    guard let dir = ProcessInfo.processInfo.environment["T13QA_RENDER_DIR"], let image else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(name).png"))
}

/// Mean luminance of the opaque pixels (0 black … 1 white), sampled on a grid.
private func meanLuminance(_ image: CGImage) -> Double {
    let rep = NSBitmapImageRep(cgImage: image)
    var total = 0.0
    var count = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 7) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.5 else { continue }
            total += 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            count += 1
        }
    }
    return count == 0 ? 0 : total / Double(count)
}

@Suite("T13-QA · QA matrix renders")
@MainActor
struct QAMatrixRenderTests {
    // MARK: 300 × 400 minimum panel

    @Test(arguments: QAMode.allCases)
    func panelRendersAtTheMinimumSize(mode: QAMode) throws {
        for state in [TimelinePreviewState.idle, .running, .waiting, .done, .failed] {
            let image = try #require(render(TimelinePreviewPanel(state: state, width: 300, height: 400), mode: mode),
                                     "\(state)")
            #expect(image.width == 300 && image.height == 400, "\(state) \(image.width)×\(image.height)")
            try write(image, "min-panel-\(state.rawValue)-\(mode.rawValue)")
        }
        for state in [ComposerPreviewState.idle, .draft, .running] {
            let image = try #require(render(ComposerPreviewPanel(state: state, width: 300), mode: mode), "\(state)")
            // The composer must not ask for more than the panel's minimum width.
            #expect(image.width <= 300, "\(state) composer is \(image.width) wide")
            try write(image, "min-composer-\(state.rawValue)-\(mode.rawValue)")
        }
    }

    @Test func approvalCardFitsTheMinimumPanel() throws {
        for key in ["rm", "move", "mkdir"] {
            guard let request = RedesignFixtures.approvals[key] else { continue }
            let card = ApprovalCard(request: request, style: .inline) { _, _ in }
                .frame(width: 300 - 32)
            let image = try #require(render(card, mode: .light), "\(key)")
            #expect(image.width == 268, "\(key)")
            try write(image, "min-approval-\(key)")
        }
    }

    // MARK: Light · Dark · Reduce Motion

    @Test func surfacesRenderInLightDarkAndReduceMotion() throws {
        let surfaces: [(String, AnyView)] = [
            ("timeline", AnyView(TimelinePreviewPanel(state: .waiting))),
            ("composer", AnyView(ComposerPreviewPanel(state: .draft))),
            ("receipt", AnyView(ReceiptView(receipt: RedesignFixtures.tidyDownloadsReceipt(.partlySucceeded),
                                            placement: .timelineEnd,
                                            journal: Journal(undoBackend: UnavailableUndoBackend()))
                .frame(width: 396))),
            ("notes", AnyView(NotesDrawerPreview(state: .study))),
            ("terminal", AnyView(TerminalPanelDemoView(.done))),
        ]
        for (name, view) in surfaces {
            var luminance: [QAMode: Double] = [:]
            for mode in QAMode.allCases {
                let image = try #require(render(view, mode: mode), "\(name) \(mode)")
                #expect(image.width > 100 && image.height > 100, "\(name) \(mode)")
                luminance[mode] = meanLuminance(image)
                try write(image, "mode-\(name)-\(mode.rawValue)")
            }
            // Dark really is dark; Reduce Motion changes motion, not colour.
            #expect((luminance[.dark] ?? 1) < (luminance[.light] ?? 0) - 0.15, "\(name) \(luminance)")
            #expect(abs((luminance[.reduceMotion] ?? 0) - (luminance[.light] ?? 0)) < 0.05, "\(name) \(luminance)")
        }
    }

    // MARK: 200+ item lists

    @Test func terminalHandles250Commands() throws {
        let state = ShellState(stop: { _ in }, maxFinishedRuns: 400, notifyInterval: 0)
        for i in 0..<250 {
            let id = "run-\(i)"
            state.runStarted(runId: id, sessionId: "s1", command: "swift test --filter Case\(i)")
            state.appendOutput(runId: id, text: "Test Case\(i) passed\n")
            state.runFinished(runId: id, exitCode: i % 5 == 0 ? 1 : 0, durationMs: 900 + i, cwd: "/tmp",
                              timedOut: false, stopped: false, refused: nil)
        }
        #expect(state.runs.count == 250)
        let started = Date()
        let snapshot = TerminalPanelSnapshot.make(runs: state.runs, context: TerminalTaskContext(),
                                                  view: TerminalPanelViewState(), now: Date())
        #expect(Date().timeIntervalSince(started) < 1.0)
        #expect(snapshot.current.count + snapshot.earlier.count == 250)
        #expect(snapshot.chips.first { $0.filter == .all }?.count == 250)
        #expect(snapshot.chips.first { $0.filter == .failed }?.count == 50)

        var filtered = TerminalPanelViewState()
        filtered.filter = .failed
        let failed = TerminalPanelSnapshot.make(runs: state.runs, context: TerminalTaskContext(), view: filtered, now: Date())
        #expect((failed.current + failed.earlier).filter { !$0.isLive && $0.status == .failed }.count <= 50)

        let image = try #require(render(TerminalPanelContent(state: state, context: TerminalTaskContext(),
                                                             fixedNow: Date())
            .frame(width: 1100, height: 720), mode: .light))
        #expect(image.width == 1100)
        try write(image, "list-terminal-250")

        // Earlier open: every one of the 249 older commands is in the side list.
        var open = TerminalPanelViewState()
        open.earlierOpen = true
        let openSnapshot = TerminalPanelSnapshot.make(runs: state.runs, context: TerminalTaskContext(), view: open, now: Date())
        #expect(openSnapshot.sidebar.count >= 250)
        let openImage = try #require(render(TerminalPanelContent(state: state, context: TerminalTaskContext(),
                                                                 initial: open, fixedNow: Date())
            .frame(width: 1100, height: 720), mode: .dark))
        try write(openImage, "list-terminal-250-earlier-dark")
    }

    @Test func notesHandle220Notes() throws {
        let notes = NotesPreviewData.largeList
        #expect(notes.count >= 200)
        let started = Date()
        let sections = NotesDrawerFilter.sections(notes, groups: RedesignFixtures.noteGroups, query: "", tag: nil)
        #expect(Date().timeIntervalSince(started) < 1.0)
        #expect(sections.reduce(0) { $0 + $1.notes.count } >= notes.count)
        let image = try #require(render(NotesDrawerPreview(state: .large), mode: .light))
        try write(image, "list-notes-220")
        let dark = try #require(render(NotesDrawerPreview(state: .large), mode: .dark))
        try write(dark, "list-notes-220-dark")
    }

    @Test func planHandles220Changes() async throws {
        let plan = PlanReviewPlan(ops: PlanReviewFixtures.largePlan(), home: "/Users/qa")
        #expect(plan.count == 220)
        let model = PlanReviewFixtures.model(.large)
        await model.loadDiskInfo().value
        let view = PlanReviewView(model: model, showsWindowControls: true)
            .environment(\.planReviewStaticLayout, true)
            .frame(width: PlanReviewMetrics.windowWidth, height: PlanReviewMetrics.windowHeight)
        let image = try #require(render(view, mode: .light))
        #expect(CGFloat(image.width) == PlanReviewMetrics.windowWidth)
        try write(image, "list-plan-220")
    }
}
#endif
