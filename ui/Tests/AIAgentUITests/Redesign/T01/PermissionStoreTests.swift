import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeShellAllowList: ShellAllowListing {
    var commands: [String]
    var listError: Error?
    private(set) var removed: [String] = []

    init(_ commands: [String] = []) { self.commands = commands }

    func shellAllowList() async throws -> [String] {
        if let listError { throw listError }
        return commands
    }

    func shellAllowRemove(_ command: String) async throws {
        removed.append(command)
        commands.removeAll { $0 == command }
    }
}

@Suite("T01 PermissionStore")
@MainActor
struct PermissionStoreTests {
    let home = URL(fileURLWithPath: "/Users/mo")

    private func fixtureStore() async -> (PermissionStore, InMemoryPermissionBackend) {
        let backend = RedesignFixtures.permissionBackend()
        let store = PermissionStore(backend: backend, homeDirectory: home)
        await store.refresh()
        return (store, backend)
    }

    // MARK: Levels

    @Test func highRiskCanNeverBeAllowEvenWithOwnerAuth() async {
        let (store, backend) = await fixtureStore()
        await #expect(throws: PermissionError.highRiskCannotBeAllow("shell.sudo")) {
            try await store.setLevel(.allow, for: "shell.sudo", ownerAuthenticated: true)
        }
        #expect(store.level(for: "shell.sudo") == .askFirst)
        #expect(!backend.calls.contains { $0.hasPrefix("setLevel") })
    }

    @Test func looseningNeedsTouchIDAndNeverReachesTheBackendWithout() async {
        let (store, backend) = await fixtureStore()
        try? await store.setLevel(.never, for: "files.trash")          // tighten first
        await #expect(throws: PermissionError.needsTouchID("files.trash")) {
            try await store.setLevel(.askFirst, for: "files.trash")
        }
        #expect(store.level(for: "files.trash") == .never)
        #expect(backend.calls.filter { $0.hasPrefix("setLevel files.trash askFirst") }.isEmpty)
    }

    @Test func looseningAnyActionNeedsOwnerAuth() async {
        // CONFLICTS C14: loosening anything needs owner auth, not only high risk.
        let (store, _) = await fixtureStore()
        await #expect(throws: PermissionError.needsTouchID("notes.del")) {
            try await store.setLevel(.allow, for: "notes.del")
        }
        try? await store.setLevel(.allow, for: "notes.del", ownerAuthenticated: true)
        #expect(store.level(for: "notes.del") == .allow)
    }

    @Test func tighteningIsInstantAndForwardsToTheBackend() async throws {
        let (store, backend) = await fixtureStore()
        try await store.setLevel(.never, for: "shell.sudo")
        #expect(store.level(for: "shell.sudo") == .never)
        #expect(backend.levels["shell.sudo"] == .never)
        #expect(backend.calls.contains("setLevel shell.sudo never auth=false"))
    }

    @Test func ownerAuthenticatedLooseningPassesTheFlagThrough() async throws {
        let (store, backend) = await fixtureStore()
        try await store.setLevel(.never, for: "files.perm")
        try await store.setLevel(.askFirst, for: "files.perm", ownerAuthenticated: true)
        #expect(backend.calls.contains("setLevel files.perm askFirst auth=true"))
        #expect(store.isChanged(ToolActionCatalog.action(id: "files.perm")!))
    }

    @Test func resetNeedsAuthOnlyWhenItLoosens() async throws {
        let (store, _) = await fixtureStore()
        try await store.setLevel(.never, for: "web.search")
        await #expect(throws: PermissionError.needsTouchID("web.search")) {
            try await store.reset(.web)
        }
        try await store.reset(.web, ownerAuthenticated: true)
        #expect(store.level(for: "web.search") == .allow)
    }

    @Test func catalogMatchesSettingsPrototype() {
        #expect(ToolActionCatalog.all.count == 18)
        let high = ToolActionCatalog.all.filter(\.isHighRisk).map(\.id)
        #expect(high == ["files.trash", "files.perm", "shell.out", "shell.sudo", "computer.buy", "system.set", "system.kc"])
        #expect(ToolActionCatalog.all.allSatisfy { !($0.isHighRisk && $0.defaultLevel == .allow) })
    }

    // MARK: Live backend

    @Test func liveLevelsAndFoldersAreUnavailableNotDefaults() async {
        let store = PermissionStore(backend: LivePermissionBackend(shell: FakeShellAllowList()), homeDirectory: home)
        await store.refresh()
        #expect(store.levelsState == .unavailable(LivePermissionBackend.unavailableMessage))
        #expect(store.foldersState == .unavailable(LivePermissionBackend.unavailableMessage))
        #expect(store.levels.isEmpty)
        #expect(store.level(for: "files.read") == nil)
        #expect(store.folders.isEmpty)
        await #expect(throws: PermissionError.unavailable(LivePermissionBackend.unavailableMessage)) {
            try await store.setLevel(.never, for: "files.read")
        }
        await #expect(throws: PermissionError.unavailable(LivePermissionBackend.unavailableMessage)) {
            try await store.addFolder("~/Movies", mode: .readOnly, ownerAuthenticated: true)
        }
    }

    @Test func liveRulesMapShellCommandsWithHonestDefaults() async throws {
        let shell = FakeShellAllowList(["git status --short", "swift test"])
        let store = PermissionStore(backend: LivePermissionBackend(shell: shell), homeDirectory: home)
        await store.reloadRules()
        #expect(store.rulesState == .loaded)
        #expect(store.rules.map(\.target) == ["git status --short", "swift test"])
        let rule = try #require(store.rules.first)
        #expect(rule.tool == .shell && rule.verb == "Run" && rule.uses == 0 && rule.lastUsed == nil)
        #expect(rule.origin == "Approved from a card" && rule.removeIfUnused == .never)
        #expect(rule.id == LivePermissionBackend.rule(forShellCommand: "git status --short").id)   // stable

        try await store.removeRule(rule)
        #expect(shell.removed == ["git status --short"])
        #expect(store.rules.map(\.target) == ["swift test"])

        await #expect(throws: PermissionError.unavailable(LivePermissionBackend.unavailableMessage)) {
            try await store.setRemoveIfUnused(.days30, for: store.rules[0])
        }
    }

    @Test func liveMethodNotFoundReadsAsUnavailable() async {
        let shell = FakeShellAllowList()
        shell.listError = IPCRequestError.backend(message: "Method not found", code: -32601)
        let store = PermissionStore(backend: LivePermissionBackend(shell: shell), homeDirectory: home)
        await store.reloadRules()
        #expect(store.rulesState == .unavailable(LivePermissionBackend.unavailableMessage))
    }

    // MARK: Folders

    @Test func folderLooseningNeedsAuthTighteningDoesNot() async throws {
        let (store, _) = await fixtureStore()
        await #expect(throws: PermissionError.needsTouchID("folders")) {
            try await store.setFolderMode(.readWrite, for: "~/Pictures")
        }
        try await store.setFolderMode(.readOnly, for: "~/Code")
        #expect(store.folders.first { $0.path == "~/Code" }?.mode == .readOnly)
        await #expect(throws: PermissionError.needsTouchID("folders")) {
            try await store.addFolder("~/Movies", mode: .readOnly)
        }
        try await store.addFolder("~/Movies", mode: .readOnly, ownerAuthenticated: true)
        #expect(store.folders.contains(FolderAccess(path: "~/Movies", mode: .readOnly)))
        try await store.removeFolder("~/Movies")
        #expect(!store.folders.contains { $0.path == "~/Movies" })
    }

    // MARK: Always Blocked (display only)

    @Test func isBlockedCoversLibrarySSHAndKeychains() async {
        let (store, _) = await fixtureStore()
        #expect(store.isBlocked(URL(fileURLWithPath: "/Users/mo/Library/Caches/x")))
        #expect(store.isBlocked(URL(fileURLWithPath: "/Users/mo/Library")))
        #expect(store.isBlocked(URL(fileURLWithPath: "/Users/mo/.ssh/id_ed25519")))
        #expect(store.isBlocked(URL(fileURLWithPath: "/Users/mo/library/preferences")))   // case-insensitive volume
        #expect(store.isBlocked(URL(fileURLWithPath: "/Library/Keychains/System.keychain")))
        #expect(store.isBlocked(URL(fileURLWithPath: "/Users/mo/Documents/../Library/Mail")))
        #expect(store.isBlocked(path: "~/.ssh"))
        #expect(!store.isBlocked(URL(fileURLWithPath: "/Users/mo/LibraryNotes/a.txt")))
        #expect(!store.isBlocked(URL(fileURLWithPath: "/Users/mo/Documents/Library.pdf")))
        #expect(!store.isBlocked(path: "~/Downloads"))
        await #expect(throws: PermissionError.self) {
            try await store.addFolder("~/Library", mode: .readOnly, ownerAuthenticated: true)
        }
        #expect(alwaysBlocked == ["~/Library", "~/.ssh", "Keychains"])
    }
}
