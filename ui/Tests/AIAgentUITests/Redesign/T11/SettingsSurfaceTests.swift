import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeMemoryService: MemoryListing {
    var entries: [String: String]   // id → text
    private(set) var deleted: [String] = []

    init(_ entries: [String: String]) { self.entries = entries }

    func listMemories(sessionId: String, limit: Int) async throws -> [IPCMemoryEntry] {
        try entries.sorted { $0.key < $1.key }.map { id, text in
            let json = """
            {"memory_id":"\(id)","kind":"fact","fact_key":"k","content":"\(text)","confidence":1,
             "trust_flags":[],"policy_flags":[],"updated_at":0}
            """
            return try JSONDecoder().decode(IPCMemoryEntry.self, from: Data(json.utf8))
        }
    }

    func deleteMemory(sessionId: String, memoryId: String) async throws -> Bool {
        deleted.append(memoryId)
        return entries.removeValue(forKey: memoryId) != nil
    }
}

@Suite("T11 Settings surface")
@MainActor
struct SettingsSurfaceTests {
    // MARK: Deep links

    @Test func deepLinksOpenTheRightPaneAndTarget() {
        let id = RedesignFixtures.alwaysAllowRules[1].id
        #expect(SettingsDeepLink.rule(id).pane == .withoutAsking)
        #expect(SettingsDeepLink.rule(id).scrollTarget == SettingsAnchor.rule(id))
        #expect(SettingsDeepLink.toolPermissions(.shell).pane == .toolPermissions)
        #expect(SettingsDeepLink.toolPermissions(.shell).scrollTarget == SettingsAnchor.tool(.shell))
        #expect(SettingsDeepLink.pane(.privacy).scrollTarget == nil)
    }

    @Test func sidebarMatchesVariantA() {
        #expect(SettingsPane.sidebarGroups.map(\.title) == [nil, "Permissions", nil])
        // Agent environment plan D3/G1 adds Agent Environment under Permissions, after Folders.
        #if os(macOS)
        #expect(SettingsPane.sidebarGroups.flatMap(\.panes) ==
                [.general, .model, .toolPermissions, .withoutAsking, .folders, .agentEnvironment, .privacy])
        #else
        #expect(SettingsPane.sidebarGroups.flatMap(\.panes) ==
                [.general, .model, .toolPermissions, .withoutAsking, .folders, .privacy])
        #endif
        #expect(SettingsPane.withoutAsking.title == "Allowed Without Asking")
        #expect(SettingsPane.withoutAsking.label == "Without Asking")
    }

    @Test func findsSettingsByLabelAndSearchTermsAcrossPanes() {
        let key = SettingsSearchResult.matches("  GEMINI  key  ", actions: []).first
        #expect(key?.pane == .model)
        #expect(key?.anchor == SettingsAnchor.section("API key"))
        let history = SettingsSearchResult.matches("audit", actions: []).first
        #expect(history?.pane == .privacy)
        #expect(history?.anchor == SettingsAnchor.section("Memory and History"))
        #expect(SettingsSearchResult.matches("always allow", actions: []).first?.pane == .withoutAsking)
        #expect(SettingsSearchResult.matches("  ", actions: []).isEmpty)
        #expect(SettingsSearchResult.matches("audit nonexistent", actions: []).isEmpty)
    }

    @Test func permissionSearchUsesTheCurrentCatalogueAndTargetsTheAction() {
        let action = ToolAction(id: "shell.sudo", tool: .shell, label: "Commands with sudo",
                                detail: "", defaultLevel: .askFirst, isHighRisk: true)
        let matches = SettingsSearchResult.matches("shell sudo", actions: [action])
        #expect(matches.map(\.anchor) == [SettingsAnchor.action(action.id)])
        #expect(matches.first?.pane == .toolPermissions)
        #expect(SettingsSearchResult.matches("sudo", actions: []).isEmpty)
        #expect(SettingsSearchResult.matches("Model", actions: []).first?.anchor == SettingsAnchor.top)
    }

    @Test func historyGoesBackAndForward() {
        var history = SettingsHistory(.general)
        #expect(!history.canGoBack)
        history.go(.privacy)
        history.go(.folders)
        history.goBack()
        #expect(history.current == .privacy)
        #expect(history.canGoForward)
        history.goForward()
        #expect(history.current == .folders)
        history.go(.folders)   // same pane: no new entry
        history.goBack()
        #expect(history.current == .privacy)
    }

    // MARK: Without Asking

    @Test func unusedRulesSplitOutAndUsageReadsLikeTheDesign() {
        let now = RedesignFixtures.today(12, 0)
        let calendar = RedesignFixtures.calendar
        let rules = RedesignFixtures.alwaysAllowRules
        let stale = rules.filter { RuleUsage.isStale($0, now: now, calendar: calendar) }
        #expect(stale.map(\.target) == ["github.com"])
        let locale = Locale(identifier: "en_GB")
        #expect(RuleUsage.text(for: rules[0], now: now, calendar: calendar, locale: locale) == "Used 31 times · last today 10:41")
        #expect(RuleUsage.text(for: rules[4], now: now, calendar: calendar, locale: locale) == "Not used in 31 days")
        #expect(RuleUsage.text(for: rules[2], now: now, calendar: calendar, locale: locale) == "Used 22 times · last Sunday")
    }

    @Test func liveRulesAreNeverCalledUnusedAndSayUsageIsNotRecorded() async throws {
        let store = PermissionStore(backend: LivePermissionBackend(shell: T11FakeShell(["git status --short"])))
        await store.refresh()
        #expect(store.rulesState == .loaded)
        let rule = try #require(store.rules.first)
        #expect(!RuleUsage.isStale(rule))
        #expect(RuleUsage.text(for: rule) == "Usage isn’t recorded yet")
        #expect(rule.scope == "in any folder")
    }

    @Test func removingARuleAsksFirstBecauseItCantBeUndone() async {
        let shell = T11FakeShell(["git status --short"])
        let store = PermissionStore(backend: LivePermissionBackend(shell: shell))
        await store.refresh()
        let rule = store.rules[0]
        final class Flag { var value = false }
        let confirmed = Flag()
        let sheet = WithoutAskingPane.removeSheet(for: rule) { confirmed.value = true }
        #expect(sheet.title == "Remove This Rule?")
        #expect(sheet.cancelTitle == "Cancel")
        #expect(sheet.confirmTitle == "Remove Rule")
        #expect(sheet.message.contains("Run git status --short"))
        #expect(!confirmed.value)
        #expect(shell.removed.isEmpty)   // building the sheet removes nothing
        sheet.onConfirm()
        #expect(confirmed.value)
    }

    @Test func liveCapabilitiesAreHonest() {
        #expect(!SettingsCapabilities.live.canEditRuleExpiry)   // R3
        #expect(!SettingsCapabilities.live.canAddFolders)       // R10
    }

    // MARK: Sheets: equal buttons, Esc = Cancel, no default

    @Test func touchIDSheetUsesTheEqualDecisionRow() {
        let sheet = SettingsSheetRequest.touchID(message: "x", onConfirm: {})
        #expect(sheet.title == "Touch ID Required")
        #expect(sheet.confirmTitle == "Use Touch ID")
        #expect(sheet.confirmIcon == .fp)
        #expect(sheet.footnote == "Or press Touch ID on your keyboard")
        // T00 Sheet → EqualButtonRow: only Cancel (deny) gets Esc; nothing gets Return.
        let items: [EqualButtonRow.Item] = [
            .init(id: "cancel", title: sheet.cancelTitle, role: .deny) {},
            .init(id: "confirm", title: sheet.confirmTitle, icon: sheet.confirmIcon) {},
        ]
        #expect(EqualButtonRow.keyBinding(for: items[0], in: items, escapeTriggersDeny: true) == .cancelAction)
        #expect(EqualButtonRow.keyBinding(for: items[1], in: items, escapeTriggersDeny: true) == nil)
        #expect(!EqualButtonRow.isFocusable(items[1], allowsKeyboardActivation: false))
    }

    // MARK: Folders (R10, C10)

    @Test func liveFoldersAreUnavailableAndBlockedListIsInformationOnly() async {
        let store = PermissionStore(backend: LivePermissionBackend(shell: T11FakeShell()))
        await store.refresh()
        #expect(store.foldersState == .unavailable(LivePermissionBackend.unavailableMessage))
        #expect(store.folders.isEmpty)
        #expect(FoldersPane.blockedRows.map(\.path) == alwaysBlocked)
    }

    @Test func addingAFolderNeedsOwnerAuthAndRemovingDoesNot() async {
        let backend = RedesignFixtures.permissionBackend()
        let store = PermissionStore(backend: backend, homeDirectory: URL(fileURLWithPath: "/Users/mo"))
        await store.refresh()
        await #expect(throws: PermissionError.needsTouchID("folders")) {
            try await store.addFolder("~/Movies", mode: .readOnly)
        }
        try? await store.removeFolder("~/Pictures")
        #expect(!store.folders.contains { $0.path == "~/Pictures" })
        #expect(FoldersPane.displayPath(for: URL(fileURLWithPath: "/Users/mo/Movies"),
                                        home: URL(fileURLWithPath: "/Users/mo")) == "~/Movies")
    }

    // MARK: Privacy (C11)

    @Test func deleteHistoryDeletesChatsOnlyAndSaysTheAuditLogIsKept() {
        let message = PrivacySettingsPane.deleteMessage(chats: 214)
        #expect(message.hasPrefix("This removes 214 chats from this Mac"))
        #expect(message.contains("The audit log is kept"))
        #expect(!message.contains("their receipts and the audit log"))
        #expect(PrivacySettingsPane.deleteSub.contains("The audit log is kept."))
        #expect(PrivacySettingsPane.deleteMessage(chats: 1).hasPrefix("This removes 1 chat "))
    }

    @Test func sentToGeminiMatchesThisRepo() {
        let rows = PrivacySettingsPane.sentToGemini.map(\.text)
        #expect(rows.contains { $0.contains("that app only") && $0.contains("password fields blacked out") })
        #expect(PrivacySettingsPane.auditSub.contains("AI_AGENT_AUDIT_INCLUDE_PROMPT"))
        #expect(PrivacySettingsPane.auditSub.contains("left out"))
        // No claim the repo can't back: it isn't "never" sent while idle, and passwords shown
        // in a plain field can appear in a screenshot (docs/computer-use.md).
        #expect(!rows.contains { $0.contains("Never: passwords") })
    }

    // MARK: Memory items (memory.list / memory.delete)

    @Test func memoryItemsLoadAndRemoveThroughTheBackend() async {
        let service = FakeMemoryService(["m1": "Prefers metric units", "m2": "Uses zsh"])
        let model = MemoryItemsModel(service: service)
        await model.load(sessionId: "s1")
        #expect(model.state == .loaded)
        #expect(model.items.map(\.text) == ["Prefers metric units", "Uses zsh"])
        let removed = await model.remove(model.items[0], sessionId: "s1")
        #expect(removed)
        #expect(service.deleted == ["m1"])
        #expect(model.items.map(\.id) == ["m2"])
    }

    @Test func memoryItemsWithoutAServiceAreUnavailable() async {
        let model = MemoryItemsModel(service: nil)
        await model.load(sessionId: "s1")
        guard case .unavailable = model.state else {
            Issue.record("expected unavailable, got \(model.state)")
            return
        }
        #expect(model.items.isEmpty)
    }

    // MARK: No fixture reachable from the live path

    @Test func liveRootUsesTheLiveBackend() throws {
        let source = try String(contentsOf: Self.settingsFile("SettingsWindowView.swift"), encoding: .utf8)
        let liveRoot = try #require(source.range(of: "struct SettingsRootView")).lowerBound
        let windowStart = try #require(source.range(of: "// MARK: - Window")).lowerBound
        let body = String(source[liveRoot..<windowStart])
        #expect(body.contains("LivePermissionBackend(shell: appState.shellAllowListService)"))
        #expect(body.contains("capabilities: .live"))
        #expect(!body.contains("InMemory"))
        #expect(!body.contains("RedesignFixtures"))
    }

    @Test func fixturesOnlyAppearInDebugBlocks() throws {
        let dir = Self.settingsFile("")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            var depth = 0
            for line in text.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if DEBUG") { depth += 1; continue }
                if depth > 0 && trimmed.hasPrefix("#if") { depth += 1; continue }
                if depth > 0 && trimmed.hasPrefix("#endif") { depth -= 1; continue }
                if depth == 0 && !trimmed.hasPrefix("//") {
                    #expect(!trimmed.contains("RedesignFixtures"), "\(file.lastPathComponent): \(trimmed)")
                    #expect(!trimmed.contains("InMemoryPermissionBackend"), "\(file.lastPathComponent): \(trimmed)")
                }
            }
        }
    }

    /// `ui/AIAgentUI/Views/Settings/<name>`, found from this file's path.
    static func settingsFile(_ name: String) -> URL {
        var url = URL(fileURLWithPath: #filePath)   // ui/Tests/AIAgentUITests/Redesign/T11/<file>
        for _ in 0..<5 { url.deleteLastPathComponent() }   // → ui
        return url.appendingPathComponent("AIAgentUI/Views/Settings", isDirectory: true)
            .appendingPathComponent(name)
    }
}
