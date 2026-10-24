#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Fix lane D · T13-QA items for 12 First Run (handoff/diff/12/report.md #3, #12, #13, #15) and
// Q-QA-colour (white glyphs through `Theme.onFill`).

@Suite("T12 QA fixes")
struct OnboardingQAFixTests {
    private static let folder = "ui/AIAgentUI/Views/Onboarding"

    /// 12-#13: the step is read-only, so the empty notice points to where a folder is added.
    @Test func emptyFoldersNoticePointsToSettings() {
        #expect(OnboardingCopy.foldersEmpty.contains("Settings › Folders"))
        #expect(!OnboardingCopy.foldersEmpty.contains("until you add one"))
    }

    /// 12-#3: a locked rail step is drawn once in `fg-3`: label-only style (no `.plain`
    /// disabled dimming), still `.disabled` for VoiceOver and clicks.
    @Test func lockedRailStepIsDimmedOnce() throws {
        let text = try QASource.read("\(Self.folder)/OnboardingView.swift")
        let start = try #require(text.range(of: "private func railItem("))
        let rail = String(text[start.lowerBound...].prefix(3_000))
        #expect(rail.contains(".buttonStyle(OnboardingRailButtonStyle())\n        .disabled(!canVisit)"))
        #expect(!rail.contains(".buttonStyle(.plain)"))
        #expect(rail.contains(".foregroundStyle(canVisit ? Theme.fg1 : Theme.fg3)"))
    }

    /// 12-#12 / #15: the folder text column is measured at its flex basis, and icons sit in
    /// their 14 pt boxes so text lines up row to row.
    @Test func folderAndRiskRowSlots() throws {
        let text = try QASource.read("\(Self.folder)/SetupRows.swift")
        #expect(text.contains(".frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity, alignment: .leading)"))
        #expect(text.contains("Icon(Self.icon(for: risk), size: 14)\n                .foregroundStyle(tone)\n                .frame(width: 14)"))
        #expect(text.contains("Icon(.folder, size: 14)\n                .foregroundStyle(Theme.accent)\n                .frame(width: 14)"))
    }

    /// Q-QA-colour and shared rule 10: no white literals, no bold icons.
    @Test func noWhiteLiteralsOrBoldIcons() throws {
        for name in ["OnboardingView.swift", "SetupRows.swift", "OnboardingModel.swift", "OnboardingServices.swift",
                     "OnboardingPreviews.swift"] {
            let text = try QASource.read("\(Self.folder)/\(name)")
            #expect(try QASource.matches(QASourceRulesTests.literalColourPattern, in: text).isEmpty, "\(name)")
            #expect(try QASource.matches(#"Icon\([^)]*weight:\s*\.(bold|heavy|black)"#, in: text).isEmpty, "\(name)")
        }
    }
}
#endif
