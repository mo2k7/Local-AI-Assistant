import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Fix lane D · T13-QA items for 11 Settings (handoff/diff/11/report.md #2-#5, #12) and
// Q-QA-colour 4 (the iOS remote-Mac block).

@Suite("T11 QA fixes")
struct SettingsQAFixTests {
    private static let folder = "ui/AIAgentUI/Views/Settings"

    /// 11-#2: the zero-height scroll anchor sits in a spacing-0 stack, so the pane starts at the
    /// 18 pt padding, not 36.
    @Test func paneContentStartsAtTheTopPadding() throws {
        let text = try QASource.read("\(Self.folder)/SettingsWindowView.swift")
        let anchor = try #require(text.range(of: "Color.clear.frame(height: 0).id(SettingsAnchor.top)"))
        let before = text[text.startIndex..<anchor.lowerBound]
        let stack = try #require(before.range(of: "VStack(alignment: .leading, spacing: ", options: .backwards))
        #expect(text[stack.upperBound...].hasPrefix("0)"))
    }

    /// 11-#3 / #5: chevrons and row icons sit in 15 / 14 pt slots (logic:290, :173).
    @Test func chevronAndRowIconSlots() throws {
        let window = try QASource.read("\(Self.folder)/SettingsWindowView.swift")
        #expect(window.contains(".frame(width: 15, height: 22)"))
        #expect(!window.contains(".frame(width: 18, height: 22)"))
        let chrome = try QASource.read("\(Self.folder)/SettingsChrome.swift")
        #expect(chrome.contains("Icon(icon, size: 14)\n                    .foregroundStyle(iconColor)\n                    .frame(width: 14)"))
    }

    /// 11-#4: two-line rows get the CSS half-leading of 13/1.25 and 11.5/1.35.
    @Test func rowsCarryCssLineHeights() throws {
        let chrome = try QASource.read("\(Self.folder)/SettingsChrome.swift")
        #expect(chrome.contains(".settingsLineHeight(1.25, size: 13)"))
        #expect(chrome.contains(".settingsLineHeight(1.35, size: 11.5)"))
        #expect(try QASource.read("\(Self.folder)/WithoutAskingPane.swift").contains(".settingsLineHeight(1.45, size: 11.5)"))
    }

    /// 11-#12: the row is "Open at login" (Settings.copy.md:133); nothing in the pane says
    /// "Launch at login".
    @Test func openAtLoginCopy() throws {
        let text = try QASource.read("\(Self.folder)/GeneralSettingsPane.swift")
        let code = QASource.codeLines(text).map(\.code).joined(separator: "\n")
        #expect(!code.contains("Launch at login"))
        #expect(code.contains("\"Open at login could not be updated: "))
        #expect(code.contains("LaunchAtLoginController.runtimeSupport().isAvailable ? nil : Self.openAtLoginUnavailable"))
    }

    /// Q-QA-colour 4: the iOS remote-Mac block uses `Theme`, not BlueTheme colours or a
    /// prominent button.
    @Test func iOSRemoteMacBlockUsesTheme() throws {
        let text = try QASource.read("\(Self.folder)/GeneralSettingsPane.swift")
        #expect(try QASource.matches(QASourceRulesTests.literalColourPattern, in: text).isEmpty)
        for banned in [".borderedProminent", "ThemeConstants.", ".primaryBlue", ".textSecondary", ".textPrimary",
                       "foregroundColor("] {
            #expect(!text.contains(banned), "\(banned)")
        }
        #expect(text.contains("private var remoteMacSection: some View"))
    }
}

@MainActor
private final class ReentrantMemoryService: MemoryListing {
    var beforeList: ((String) async throws -> Void)?
    var beforeDelete: (() async -> Void)?
    private(set) var listed: [String] = []
    private(set) var deleted: [String] = []

    func listMemories(sessionId: String, limit: Int) async throws -> [IPCMemoryEntry] {
        listed.append(sessionId)
        try await beforeList?(sessionId)
        return [IPCMemoryEntry(memoryId: "shared-id", kind: "fact", factKey: "k",
                               content: sessionId, confidence: 1, trustFlags: [], policyFlags: [],
                               updatedAt: 0)]
    }

    func deleteMemory(sessionId: String, memoryId: String) async throws -> Bool {
        deleted.append(sessionId)
        await beforeDelete?()
        return true
    }
}

@Suite("Chat-scoped saved memories")
@MainActor
struct PrivacyMemorySessionTests {
    @Test(arguments: [true, false])
    func lateListCompletionKeepsNewChat(_ fails: Bool) async {
        let service = ReentrantMemoryService()
        let model = MemoryItemsModel(service: service)
        service.beforeList = { [weak model] sessionID in
            if sessionID == "old" {
                await model?.load(sessionId: "new")
                if fails { throw URLError(.timedOut) }
            }
        }
        await model.load(sessionId: "old")
        #expect(model.state == .loaded)
        #expect(model.items.map(\.text) == ["new"])
    }

    @Test func oldRowCannotDeleteMemoryWithTheSameIDInNewChat() async throws {
        let service = ReentrantMemoryService()
        let model = MemoryItemsModel(service: service)
        await model.load(sessionId: "old")
        let stale = try #require(model.items.first)
        await model.load(sessionId: "new")
        #expect(await !model.remove(stale, sessionId: "new"))
        #expect(service.deleted.isEmpty)
    }

    @Test func finishingDeletionAfterSwitchKeepsNewChat() async throws {
        let service = ReentrantMemoryService()
        let model = MemoryItemsModel(service: service)
        await model.load(sessionId: "old")
        let item = try #require(model.items.first)
        service.beforeDelete = { [weak model] in await model?.load(sessionId: "new") }
        #expect(await model.remove(item, sessionId: "old"))
        #expect(service.deleted == ["old"])
        #expect(service.listed == ["old", "new"])
        #expect(model.items.map(\.text) == ["new"])
    }

    @Test func failedListCanBeRetried() async {
        let service = ReentrantMemoryService()
        let model = MemoryItemsModel(service: service)
        service.beforeList = { _ in throw URLError(.notConnectedToInternet) }
        await model.load(sessionId: "current")
        guard case .failed = model.state else {
            Issue.record("Expected a retryable read failure")
            return
        }
        service.beforeList = nil
        await model.load(sessionId: "current")
        #expect(model.state == .loaded)
        #expect(model.items.map(\.text) == ["current"])
    }
}
