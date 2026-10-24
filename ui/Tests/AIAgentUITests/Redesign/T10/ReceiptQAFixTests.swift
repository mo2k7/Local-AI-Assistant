import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Fix lane D · T13-QA items for 10 Task Receipt (handoff/diff/10/report.md #10-#12).

@Suite("T10 QA fixes")
@MainActor
struct ReceiptQAFixTests {
    private static let folder = "ui/AIAgentUI/Views/Receipt"
    private static let files = ["ReceiptModel.swift", "ReceiptNotificationCard.swift", "ReceiptNotifier.swift",
                                "ReceiptPresentation.swift", "ReceiptPreviews.swift", "ReceiptSections.swift",
                                "ReceiptView.swift"]

    /// 10-#12, shared rule 10: icons are medium or semibold, never bold.
    @Test func noBoldIcons() throws {
        for name in Self.files {
            let hits = try QASource.matches(#"Icon\([^)]*weight:\s*\.(bold|heavy|black)"#,
                                            in: try QASource.read("\(Self.folder)/\(name)"))
            #expect(hits.isEmpty, "\(name): \(hits.map(\.line))")
        }
    }

    /// Q-QA-colour: the app tile glyph goes through `Theme.onFill`.
    @Test func notificationTileUsesOnFill() throws {
        let text = try QASource.read("\(Self.folder)/ReceiptNotificationCard.swift")
        #expect(try QASource.matches(#"Color\.white|\(\.white\)"#, in: text).isEmpty)
        #expect(text.contains("Theme.onFill"))
    }

    /// 10-#10: the notification sentence is `fg-2` at 1.4 (anatomy:47); card and window keep
    /// `fg-1` at 1.45. The colour is a parameter, so the card's choice isn't overridden inside.
    @Test func sentenceColourAndLineHeightAreParameters() async throws {
        let model = ReceiptPreviewFactory.model(.succeeded, state: ReceiptViewState())
        let standard = ReceiptSentence(model: model, size: 13)
        #expect(standard.lineHeight == 1.45)
        #expect(standard.color == Theme.fg1)
        let text = try QASource.read("\(Self.folder)/ReceiptNotificationCard.swift")
        #expect(text.contains("ReceiptSentence(model: model, size: 12.5, color: Theme.fg2, lineHeight: 1.4)"))
    }

    /// 10-#11: the window's action bar is sticky (follows short content, pinned when the column
    /// scrolls) and its background sits inside the 28 pt column padding.
    @Test func windowActionBarIsSticky() throws {
        let text = try QASource.read("\(Self.folder)/ReceiptView.swift")
        let start = try #require(text.range(of: "struct ReceiptWindowDetail"))
        let detail = String(text[start.lowerBound...])
        #expect(detail.contains("ViewThatFits(in: .vertical)"))
        let background = try #require(detail.range(of: ".background {"))
        let horizontal = try #require(detail.range(of: ".padding(.horizontal, 28)", range: background.upperBound..<detail.endIndex))
        #expect(horizontal.lowerBound > background.lowerBound)
    }
}
