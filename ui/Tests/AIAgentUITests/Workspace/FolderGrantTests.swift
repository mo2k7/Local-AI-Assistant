#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Owner report: "I tried adding a folder to my workspace; it said 'Couldn't add that folder'
// and I didn't understand." (1) The app refused iCloud Drive and CloudStorage provider
// folders the backend allows (CLAUDE.md Rulings 83e/83h/84c; contracts/ports/roots.py
// `cloud_relative`). (2) Every failure became the same sentence.

@MainActor
private final class GrantAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

private let home = URL(fileURLWithPath: "/Users/mo")

private func blocked(_ path: String) -> Bool {
    PermissionStore.isBlocked(PermissionStore.url(forDisplayPath: path, home: home), home: home)
}

@Suite("Adding a workspace folder")
@MainActor
struct FolderGrantTests {
    // MARK: The app's early check mirrors the backend's cloud rule

    @Test func iCloudDriveAndCloudStorageProviderFoldersAreOrdinaryFolders() {
        for path in [
            "~/Library/Mobile Documents/com~apple~CloudDocs",            // iCloud Drive itself
            "~/Library/Mobile Documents/com~apple~CloudDocs/Thesis",
            "~/Library/CloudStorage/Dropbox/Work",                        // inside a provider
            "~/Library/CloudStorage/GoogleDrive-mo@example.com/My Drive/Notes",
            "~/Library/CloudStorage/OneDrive-Personal/Documents",
            "~/library/mobile documents/COM~APPLE~CLOUDDOCS/x",          // case-insensitive volume
            "/System/Volumes/Data/Users/mo/Library/CloudStorage/Dropbox/Work",  // data-volume alias
            "~/Library/CloudStorage/Dropbox/Re\u{0301}sume\u{0301}",     // decomposed é (NFC folding)
        ] {
            #expect(!blocked(path), "\(path)")
        }
    }

    @Test func everythingElseInLibraryAndSSHStaysBlocked() {
        for path in [
            "~/Library",
            "~/Library/CloudStorage",                                     // the bare container
            "~/Library/CloudStorage/Dropbox",                             // a provider root, as the backend
            "~/Library/Mobile Documents",
            "~/Library/Mobile Documents/com~apple~Pages",                 // another app's container
            "~/Library/Mobile Documents/com~apple~Pages/Documents",
            "~/Library/Caches",
            "~/Library/Caches/x",
            "~/.ssh",
            "~/.ssh/id_ed25519",
            "~/Library/Mobile Documents/com~apple~CloudDocs/Keychains",   // Keychains anywhere
            "/System/Volumes/Data/Users/mo/Library/Caches",
        ] {
            #expect(blocked(path), "\(path)")
        }
    }

    @Test func aLinkInICloudDriveThatResolvesIntoLibraryStaysBlocked() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = root.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let caches = root.appendingPathComponent("Library/Caches")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let link = cloud.appendingPathComponent("Shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: caches)
        #expect(PermissionStore.isBlocked(link, home: root))
        #expect(!PermissionStore.isBlocked(cloud.appendingPathComponent("Real"), home: root))
    }

    // MARK: Each failure says what happened

    private func store(failing: PermissionError? = nil) -> (PermissionStore, InMemoryPermissionBackend) {
        let backend = InMemoryPermissionBackend()
        backend.failure = failing
        return (PermissionStore(backend: backend, homeDirectory: home), backend)
    }

    private func failure(_ work: () async throws -> Void) async -> WorkspaceFolderGrantFailure? {
        do {
            try await work()
            return nil
        } catch let failure as WorkspaceFolderGrantFailure {
            return failure
        } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    @Test func aBlockedFolderIsRefusedBeforeAnyApproval() async {
        let (permissions, backend) = store()
        var asked = false
        let result = await failure {
            try await WorkspaceFolderGrant.grant("/Users/mo/Library/Caches", permissions: permissions,
                                                 authorize: { asked = true; return true })
        }
        #expect(result == .blocked)
        #expect(!asked)
        #expect(!backend.calls.contains { $0.hasPrefix("addFolder") })
    }

    @Test func aCancelledApprovalAddsNothing() async {
        let (permissions, backend) = store()
        let result = await failure {
            try await WorkspaceFolderGrant.grant("/Users/mo/Projects/ledger", permissions: permissions, authorize: { false })
        }
        #expect(result == .approvalCancelled)
        #expect(!backend.calls.contains { $0.hasPrefix("addFolder") })
    }

    @Test func aBackendRefusalKeepsItsOwnReason() async {
        let (permissions, _) = store(failing: .backend("That folder holds a protected folder (~/.ssh)."))
        let result = await failure {
            try await WorkspaceFolderGrant.grant("/Users/mo", permissions: permissions, authorize: { true })
        }
        #expect(result == .refused("That folder holds a protected folder (~/.ssh)."))
    }

    @Test func anICloudDriveFolderIsGranted() async throws {
        let (permissions, backend) = store()
        let path = "/Users/mo/Library/Mobile Documents/com~apple~CloudDocs/Thesis"
        try await WorkspaceFolderGrant.grant(path, permissions: permissions, authorize: { true })
        #expect(backend.folders.contains { $0.path == path })
    }

    @Test func eachFailureHasItsOwnMessage() async {
        let cases: [(Error, String)] = [
            (WorkspaceFolderGrantFailure.blocked,
             "That folder is inside a protected location (~/Library, ~/.ssh or Keychains), so the agent can never use it. Pick a folder outside it."),
            (WorkspaceFolderGrantFailure.approvalCancelled, "Not added. Approval was cancelled."),
            (WorkspaceFolderGrantFailure.refused("It's the app's install folder."), "Not added. It's the app's install folder."),
            (CocoaError(.fileWriteUnknown), "Couldn't add that folder. Nothing changed."),
        ]
        for (error, message) in cases {
            let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: GrantAllowAuth())
            let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                           grantFolder: { _ in throw error })
            let added = await env.addWorkspace(folder: "/Users/mo/Projects/ledger")
            #expect(added == nil)
            #expect(env.toast == message)
            #expect(env.workspaces.workspaces.count == 1)
        }
    }
}
#endif
