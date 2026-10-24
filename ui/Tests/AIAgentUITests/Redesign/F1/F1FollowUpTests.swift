import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// F1 follow-ups: the wave-1 requests applied to T00 / T01 / AppState / ResponseBubble and
/// adopted at the wave-1 call sites.
@Suite("F1 · wave-1 follow-ups")
@MainActor
struct F1FollowUpTests {
    static let uiRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // F1
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI")

    static func source(_ path: String) throws -> String {
        try String(contentsOf: uiRoot.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: T02 Q1 · Theme.info

    @Test("Theme.info is --info (#5856D6) in light and the dark system indigo")
    func infoToken() {
        #expect(Theme.light.info == ThemeRGBA(hex: 0x5856D6))
        #expect(Theme.dark.info == ThemeRGBA(hex: 0x5E5CE6))
        #expect(ComposerPalette.color(.info) == Theme.info)
    }

    @Test("The composer no longer stubs --info")
    func composerUsesThemeInfo() throws {
        let composer = try Self.source("Views/Composer/ComposerView.swift")
        #expect(!composer.contains("systemIndigo"))
        #expect(!composer.contains("ComposerPalette.info"))
        #expect(!composer.contains("no `Theme.info` token"))
        let timeline = try Self.source("Views/Timeline/TimelineNodeViews.swift")
        #expect(!timeline.contains("ComposerPalette.info"))
    }

    // MARK: T11 Q4 · Theme.Tile and the knob shadow

    @Test("Settings tile colours and knob shadow live in Theme")
    func tiles() throws {
        #expect(Theme.Tile.grayValue == ThemeRGBA(hex: 0x8E8E93))
        #expect(Theme.Tile.blueValue == ThemeRGBA(hex: 0x007AFF))
        #expect(Theme.Tile.graphiteValue == ThemeRGBA(hex: 0x48484A))
        #expect(Theme.Tile.greenValue == ThemeRGBA(hex: 0x34C759))
        #expect(Theme.Tile.tealValue == ThemeRGBA(hex: 0x5AC8FA))
        #expect(Theme.Tile.orangeValue == ThemeRGBA(hex: 0xFF9500))
        #expect(Theme.Tile.purpleValue == ThemeRGBA(hex: 0xAF52DE))
        #expect(Theme.Tile.glyphValue == ThemeRGBA(hex: 0xFFFFFF))
        #expect(Theme.knobShadow == ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.25)))

        let expected: [SettingsTile: Color] = [
            .gray: Theme.Tile.gray, .blue: Theme.Tile.blue, .graphite: Theme.Tile.graphite,
            .green: Theme.Tile.green, .teal: Theme.Tile.teal, .orange: Theme.Tile.orange,
            .purple: Theme.Tile.purple,
        ]
        for tile in SettingsTile.allCases {
            #expect(tile.color == expected[tile], "\(tile)")
        }
        let chrome = try Self.source("Views/Settings/SettingsChrome.swift")
        #expect(!chrome.contains("STUB(T11)"))
        #expect(!chrome.contains("ThemeRGBA(hex:"))
    }

    // MARK: T10 → T00 · SegmentedPill options

    @Test("SegmentedPill defaults are unchanged; .tall is 26 pt, radius 6 in an 8 pt track")
    func segmentedPillMetrics() {
        #expect(SegmentedPill<String>.Metrics.regular.height == Theme.Size.segment)
        #expect(SegmentedPill<String>.Metrics.regular.segmentRadius == Theme.Radius.segment)
        #expect(SegmentedPill<String>.Metrics.regular.trackRadius == Theme.Radius.segmentTrack)
        #expect(SegmentedPill<String>.Metrics.tall.height == 26)
        #expect(SegmentedPill<String>.Metrics.tall.segmentRadius == 6)
        #expect(SegmentedPill<String>.Metrics.tall.trackRadius == 8)

        var selection = "a"
        let pill = SegmentedPill(selection: Binding(get: { selection }, set: { selection = $0 }),
                                 segments: [.init("a", title: "A")])
        #expect(pill.metrics == .regular)
        #expect(pill.fillsWidth == false)
        #expect(SegmentedPill<String>.Segment("a", title: "A").badge == nil)
    }

    @Test("A badged segment reads its count after the title")
    func segmentBadgeLabel() {
        let badged = SegmentedPill<String>.Segment("changes", title: "Changes", badge: "48")
        #expect(SegmentedPill<String>.accessibilityLabel(for: badged) == "Changes, 48")
        let plain = SegmentedPill<String>.Segment("usage", title: "Usage")
        #expect(SegmentedPill<String>.accessibilityLabel(for: plain) == "Usage")
    }

    @Test("Receipt tabs use the tall, filling pill with quieter counts")
    func receiptTabsAdoptPillOptions() throws {
        let sections = try Self.source("Views/Receipt/ReceiptSections.swift")
        #expect(sections.contains("metrics: .tall"))
        #expect(sections.contains("fillsWidth: true"))
        #expect(sections.contains("badge: $0.count"))
    }

    // MARK: T05 → T00 · per-button accessibility ids

    @Test("EqualButtonRow buttons carry their item id")
    func equalButtonRowIdentifiers() throws {
        let item = EqualButtonRow.Item(id: "approval.allowOnce", title: "Allow Once") {}
        #expect(EqualButtonRow.accessibilityIdentifier(for: item) == "approval.allowOnce")
        let row = try Self.source("Views/Components/Redesign/EqualButtonRow.swift")
        #expect(row.contains(".accessibilityIdentifier(Self.accessibilityIdentifier(for: item))"))
        #expect(row.contains(".accessibilityElement(children: .contain)"))
        // Still no default button and no key but Esc.
        #expect(!row.contains(".defaultAction)"))
    }

    // MARK: T10 → T01 · CreatedItem.kind, TaskReceipt.undoneAt

    @Test("CreatedItem.kind round-trips and counts notes only")
    func createdKind() throws {
        let items = [
            CreatedItem(name: "Rules", location: "Notes › Personal", detail: "Checklist", kind: .note),
            CreatedItem(name: "Invoices", location: "~/Documents", detail: "Folder", kind: .folder),
            CreatedItem(name: "a.txt", location: "~/Documents", detail: "File", kind: .file),
        ]
        let data = try JSONEncoder().encode(items)
        #expect(try JSONDecoder().decode([CreatedItem].self, from: data) == items)
        #expect(String(decoding: data, as: UTF8.self).contains("\"kind\":\"folder\""))
        #expect(ReceiptBuilder.noteCount(in: items) == 1)
        #expect(ReceiptBuilder.noteCount(in: Array(items.dropFirst())) == 0)
    }

    @Test("Undo All copy doesn't call a created folder a note")
    func confirmBodyCountsNotesOnly() {
        let r = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        let undoable = r.operations.filter { $0.status == .done }
        let folders = [CreatedItem(name: "Invoices", location: "~/Documents", detail: "Folder", kind: .folder)]
        let body = ReceiptUndoCopy.confirmBody(undoable: undoable, all: r.operations,
                                               noteCount: ReceiptBuilder.noteCount(in: folders))
        #expect(!body.contains("note"))
    }

    @Test("TaskReceipt.undoneAt comes from the facts; the band reads it with no extra parameter")
    func undoneAtOnTheReceipt() throws {
        let undone = RedesignFixtures.tidyDownloadsReceipt(.undone)
        #expect(undone.undoneAt == RedesignFixtures.tidyDownloadsUndoneAt)
        #expect(RedesignFixtures.tidyDownloadsReceipt(.succeeded).undoneAt == nil)

        let model = ReceiptModel(receipt: undone, journal: Journal(undoBackend: InMemoryUndoBackend()),
                                 capabilities: .preview, clock: .fixture)
        #expect(model.undoneAt == RedesignFixtures.tidyDownloadsUndoneAt)
        #expect(model.whenLine == "Undone 10:51 · 2m 14s")

        // Additive on the wire: a receipt encoded without the field still decodes.
        var object = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RedesignFixtures.tidyDownloadsReceipt(.succeeded))) as? [String: Any])
        object.removeValue(forKey: "undoneAt")
        let decoded = try JSONDecoder().decode(TaskReceipt.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.undoneAt == nil)
    }

    @Test("An in-view Undo All stamps undoneAt and keeps the note sentence for notes only")
    func inViewUndoStampsReceipt() async {
        let model = ReceiptModel(receipt: RedesignFixtures.tidyDownloadsReceipt(.succeeded),
                                 journal: Journal(undoBackend: InMemoryUndoBackend()),
                                 capabilities: .preview, clock: .fixture)
        await model.refreshEligibility()
        await model.undoAll()
        #expect(model.receipt.outcome == .undone)
        #expect(model.receipt.undoneAt == ReceiptClock.fixture.now())
        #expect(model.receipt.sentence.hasSuffix("The note stays."))
    }

    // MARK: T11 Q3 · AppState.memoryService

    @Test("Privacy reads memories through AppState.memoryService, not a cast")
    func memoryServiceAccessor() throws {
        let appState = try Self.source("State/AppState.swift")
        #expect(appState.contains("var memoryService: any MemoryListing { ipcClient }"))
        let privacy = try Self.source("Views/Settings/PrivacySettingsPane.swift")
        #expect(privacy.contains("MemoryItemsModel(service: appState.memoryService)"))
        #expect(!privacy.contains("as? any MemoryListing"))
    }

    // MARK: T02 Q3 · ResponseBubble timeline presentation

    @Test("ResponseBubble defaults to the chat presentation; the live log uses .timeline")
    func responseBubblePresentation() throws {
        let row = MessageRowModel(role: .assistant, content: "Done.")
        #expect(ResponseBubble(row: row).presentation == .chat)
        #expect(ResponseBubble(row: row, presentation: .timeline).presentation == .timeline)
        #expect(TimelineTextContent.presentation == .timeline)
        #expect(ResponseBubble.timelineFontSize == 14)
        // 14 pt on a 1.5 line (21 pt) over the system font's ~16.7 pt line, ±0.5.
        #expect(abs(ResponseBubble.timelineLineSpacing - (21 - 16.7)) <= 0.5)

        let timeline = try Self.source("Views/Timeline/TimelineNodeViews.swift")
        #expect(!timeline.contains("padding(.horizontal, -ThemeConstants.spacingM)"))
        // The chat panel's caller is unchanged.
        let panel = try Self.source("Views/MainPanelView.swift")
        #expect(panel.contains("ResponseBubble(row: row, animate: row.isStreaming)"))
    }
}
