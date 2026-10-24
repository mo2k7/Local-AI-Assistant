//
//  FoldersPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › Folders: allowed folders (Read Only / Read and Change, Add
//  Folder) and Always Blocked (~/Library, ~/.ssh, Keychains).
//
//  Live, the backend reads `allowed_roots` from the environment at startup and has no folder
//  IPC (BACKEND.md R10), so the list shows as unavailable. Always Blocked is information
//  only: `allowed_roots` + `_path_security.py` are the enforcement (CONFLICTS C10).
//  Swift never grants access itself: adding or loosening goes through owner auth and then
//  the backend (`PermissionStore`), removing and narrowing are instant.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct FoldersPane: View {
    static let intro = "AI Agent reads and changes files only inside these folders. Commands outside them ask first."
    // STUB(T11): folder access isn't available from the app yet — BACKEND.md R10.
    static let unavailableText = "Folder access can’t be changed from the app yet. AI Agent uses the folders it was started with (AI_AGENT_ALLOWED_ROOTS, or your home folder)."
    static let blockedInfoNote = "For information only until folder access moves into Settings."

    /// Always Blocked rows (Settings.logic.md `blocked`).
    static let blockedRows: [(path: String, detail: String)] = [
        ("~/Library", "App data and caches"),
        ("~/.ssh", "SSH keys"),
        ("Keychains", "Only through Read passwords and tokens, with Touch ID"),
    ]

    let store: PermissionStore
    let gate: TouchIDGateModel
    let capabilities: SettingsCapabilities
    let actions: SettingsActions

    var body: some View {
        let loaded = store.foldersState == .loaded
        VStack(alignment: .leading, spacing: 18) {
            SettingsIntro(text: Self.intro)

            SettingsGroup(
                title: "Allowed Folders",
                action: .init(title: "Add Folder…", icon: .plus,
                              isEnabled: loaded && capabilities.canAddFolders) { addFolder() }
            ) {
                switch store.foldersState {
                case .loaded where store.folders.isEmpty:
                    SettingsNoticeRow(text: "No folders yet. AI Agent can’t read or change files until you add one.")
                case .loaded:
                    ForEach(Array(store.folders.enumerated()), id: \.element.id) { index, folder in
                        if index > 0 { SettingsRowDivider() }
                        folderRow(folder)
                    }
                case .unavailable, .failed:
                    SettingsNoticeRow(text: Self.unavailableText, icon: .info)
                        .accessibilityIdentifier("settings.folders.unavailable")
                case .idle, .loading:
                    SettingsNoticeRow(text: "Loading folders…")
                }
            }

            SettingsGroup(
                title: "Always Blocked",
                note: loaded ? "Can’t be added, even with approval." : Self.blockedInfoNote
            ) {
                ForEach(Array(Self.blockedRows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { SettingsRowDivider() }
                    SettingsFormRow(icon: .lock, iconColor: Theme.fg2, label: "", mono: row.path, sub: row.detail)
                }
            }
        }
    }

    private func folderRow(_ folder: FolderAccess) -> some View {
        SettingsFormRow(icon: .folder, iconColor: Theme.accent, label: "", mono: folder.path) {
            SegmentedPill(
                selection: Binding(get: { folder.mode }, set: { setMode($0, for: folder) }),
                segments: [
                    .init(FolderAccess.Mode.readOnly, title: "Read Only"),
                    .init(FolderAccess.Mode.readWrite, title: "Read and Change"),
                ]
            )
            .fixedSize()
            .accessibilityLabel("\(folder.path): \(folder.mode == .readOnly ? "Read Only" : "Read and Change")")
            SettingsRemoveButton(accessibilityLabel: "Remove \(folder.path)") { remove(folder) }
        }
    }

    // MARK: Changes

    /// Read Only → Read and Change loosens: Touch ID sheet, then owner auth. The reverse is instant.
    private func setMode(_ mode: FolderAccess.Mode, for folder: FolderAccess) {
        guard mode != folder.mode else { return }
        if mode == .readWrite {
            actions.confirm(.touchID(
                message: "Let AI Agent change files in \(folder.path), not only read them.",
                onConfirm: {
                    authenticate {
                        try await store.setFolderMode(mode, for: folder.path, ownerAuthenticated: true)
                    }
                }
            ))
        } else {
            run { try await store.setFolderMode(mode, for: folder.path) }
        }
    }

    private func remove(_ folder: FolderAccess) {
        run {
            try await store.removeFolder(folder.path)
            actions.toast("\(folder.path) removed. Tasks there will ask first.")
        }
    }

    /// Adding a folder grants access: pick it, then owner auth, then the backend. Added Read Only.
    private func addFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = Self.displayPath(for: url)
        if store.isBlocked(url) {
            actions.toast("\(path) is always blocked.")
            return
        }
        authenticate {
            try await store.addFolder(path, mode: .readOnly, ownerAuthenticated: true)
            actions.toast("Added \(path) as Read Only.")
        }
        #endif
    }

    static func displayPath(for url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    private func authenticate(_ change: @escaping @MainActor () async throws -> Void) {
        gate.perform(
            requiresOwnerAuth: true,
            reason: ToolPermissionsModel.authReason,
            action: { run(change) },
            onResult: { outcome in
                if outcome == .failed || outcome == .cancelled {
                    actions.toast("Nothing changed. Touch ID didn’t go through.")
                }
            }
        )
    }

    private func run(_ change: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await change()
            } catch {
                actions.toast(ToolPermissionsModel.message(for: error))
            }
        }
    }
}

#if DEBUG
@MainActor
private final class PreviewApprovingFolderAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func cancel() {}
}

private struct FoldersPanePreview: View {
    @State var store: PermissionStore
    var capabilities: SettingsCapabilities = .inMemory

    var body: some View {
        ScrollView {
            FoldersPane(store: store, gate: TouchIDGateModel(authenticator: PreviewApprovingFolderAuthenticator()),
                        capabilities: capabilities, actions: .preview)
                .frame(maxWidth: 620)
                .padding(EdgeInsets(top: 18, leading: 26, bottom: 30, trailing: 26))
        }
        .frame(width: 760, height: 560)
        .task { await store.reloadFolders() }
        .redesignPreviewCanvas()
    }
}

#Preview("Folders · Light") {
    FoldersPanePreview(store: RedesignFixtures.permissionStore()).preferredColorScheme(.light)
}
#Preview("Folders · Dark") {
    FoldersPanePreview(store: RedesignFixtures.permissionStore()).preferredColorScheme(.dark)
}
#Preview("Folders · Reduce Motion") {
    FoldersPanePreview(store: RedesignFixtures.permissionStore()).forceReducedMotion()
}
#Preview("Folders · Unavailable (live)") {
    let backend = RedesignFixtures.permissionBackend()
    backend.failure = .unavailable(LivePermissionBackend.unavailableMessage)
    return FoldersPanePreview(store: PermissionStore(backend: backend), capabilities: .live).preferredColorScheme(.light)
}
#endif
