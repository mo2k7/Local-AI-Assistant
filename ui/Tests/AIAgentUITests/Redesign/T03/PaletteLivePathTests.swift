import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

#if os(macOS)
/// Shared rules the palette touches: no fixture on the live path, stubs render as
/// unavailable, nothing is sent as a prompt while a run is active, card buttons
/// aren't keyboard-focusable, copy is verbatim.
@Suite("T03 palette live path")
struct PaletteLivePathTests {
    static let paletteRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // T03
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI/Views/Palette")

    static let liveFiles = [
        "PaletteModel.swift", "PaletteLiveCatalog.swift", "PaletteLiveHost.swift", "PaletteOverlay.swift",
        "PalettePreviewCard.swift", "PalettePreviewWindow.swift", "PaletteSearchField.swift",
    ]

    static func source(_ name: String) throws -> String {
        try String(contentsOf: paletteRoot.appendingPathComponent(name), encoding: .utf8)
    }

    /// Source with every `#if DEBUG … #endif` block removed.
    static func releaseSource(_ name: String) throws -> String {
        var out = "", skipping = false
        for line in try source(name).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if DEBUG") { skipping = true; continue }
            if skipping, trimmed == "#endif" { skipping = false; continue }
            if !skipping { out += line + "\n" }
        }
        return out
    }

    @Test func noFixtureIsReachableFromTheLivePalette() throws {
        for name in Self.liveFiles {
            let release = try Self.releaseSource(name)
            for fixture in ["PaletteFixtures", "RedesignFixtures", "InMemory", "PalettePreviewPanel",
                            "PalettePreviewState", "TimelineFixtures"] {
                #expect(!release.contains(fixture), "\(name) references \(fixture) outside #if DEBUG")
            }
        }
        let previews = try Self.source("PalettePreviews.swift")
        #expect(previews.hasPrefix("//") && previews.contains("#if DEBUG && os(macOS)"))
    }

    /// Corrections (`prompt.steer`) and Pause After This Step (`prompt.pause`) are real now: no
    /// stub is left, and a row the backend can't take still renders as unavailable.
    @Test func noStubsRemainAndUnsupportedRowsRenderAsUnavailable() throws {
        let catalog = try Self.source("PaletteLiveCatalog.swift")
        #expect(!catalog.contains("STUB(T03)"))
        #expect(catalog.contains("unavailableReason: PaletteCopy.notAvailableYet"))
        #expect(catalog.contains("unavailableReason: PaletteCopy.correctionsUnavailable"))
    }

    @Test func askNeverSendsWhileARunIsActive() throws {
        let host = try Self.source("PaletteLiveHost.swift")
        #expect(host.contains("guard !chatState.status.isBusy, !appState.isSendingPrompt else { return false }"))
        #expect(host.contains("await appState.sendPrompt(text: text, extraInputPaths: [])"))
        #expect(!host.contains("chatState.currentInput ="))
    }

    @Test func thePaletteNeverCoversAPendingApproval() throws {
        let host = try Self.source("PaletteLiveHost.swift")
        #expect(host.contains(".onChange(of: model.isOpen && isWaitingOnApproval, initial: true)"))
        #expect(host.contains("if covering { model.close() }"))
        #expect(host.contains("appState.pendingDestructiveToolCall != nil"))
    }

    @Test func cardButtonsAreNotKeyboardFocusable() throws {
        let card = try Self.source("PalettePreviewCard.swift")
        #expect(card.components(separatedBy: ".focusable(false)").count - 1 >= 2)
        let window = try Self.source("PalettePreviewWindow.swift")
        #expect(window.contains("override var canBecomeKey: Bool { false }"))
    }

    @Test func groupLabelsAndKeysAreVerbatim() {
        #expect(PaletteGroupKind.run.label == "Current Task")
        #expect(PaletteGroupKind.screen.label == "For What's on Screen")
        #expect(PaletteGroupKind.tasks.label == "Recent Tasks")
        #expect(PaletteGroupKind.files.label == "Recent Files")
        #expect(PaletteGroupKind.ask.label == "Ask the Agent")
        #expect(PaletteCopy.navigate == "↑↓ Navigate")
        #expect(PaletteCopy.escapeBack == "esc Back")
        #expect(PaletteCopy.placeholderFilter("Model") == "Filter model…")
        #expect(PaletteCopy.menuToast("Mode", "Plan", busy: true) == "Mode: Plan · from your next message")
    }

    @Test @MainActor func everyRowIsOneAccessibilityElementWithAFullLabel() {
        let item = PaletteItem(id: "d", group: .pinned, icon: .brain, tone: .info, title: "Deep Think",
                               subtitle: "On · stays on until you turn it off",
                               chip: PaletteChip(text: "On", tone: .info))
        #expect(PaletteRow.accessibilityLabel(item) == "Deep Think, On · stays on until you turn it off, On")
        let stub = PaletteItem(id: "p", group: .run, icon: .pause, title: "Pause After This Step",
                               subtitle: nil, run: nil, unavailableReason: "Not available yet")
        #expect(PaletteRow.accessibilityLabel(stub) == "Pause After This Step, Not available yet")
    }
}
#endif
