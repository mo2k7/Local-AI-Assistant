//
//  GrantedFoldersSettingsView.swift
//  AIAgentUI
//
//  Revocation UI for folder grants.  Wave 3b Agent K.
//
//  Per spec §6.6
//  (`docs/superpowers/specs/2026-04-16-siri-intents-design.md`):
//
//  Lists every folder grant currently held by `GrantStore.shared`
//  with a Revoke button per row and a "Revoke all folder access"
//  button at the bottom.
//
//  ### Revocation semantics
//
//  1. `GrantStore.shared.revoke(grantID:)` — removes the grant record.
//  2. `BookmarkedFolderManager.shared.clearBookmarks()` (bulk) or a
//     per-folder bookmark removal — the current
//     `BookmarkedFolderManager` API doesn't expose a per-folder
//     `remove(for:)` primitive, so we drop the grant first and the
//     bookmark becomes unusable on the next broker check.
//  3. If the folder is currently used by an active session, the spec
//     calls for a `.permissionRevoked` event.  That event isn't in
//     the current `AgentEvent` taxonomy (the Progress module's enum
//     is frozen at 10 cases); Wave-2-phase-2 adds it.  For now we
//     revoke silently — the next tool call in the active session
//     will hit `findMatching → nil` and re-prompt naturally.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

@available(iOS 17.0, *)
struct GrantedFoldersSettingsView: View {

    @State private var grants: [Grant] = []
    @State private var refreshTick: Int = 0
    @State private var confirmRevokeAll: Bool = false

    var body: some View {
        List {
            Section {
                ForEach(folderGrants, id: \.id) { grant in
                    GrantedFolderRow(
                        grant: grant,
                        onRevoke: { revoke(grant) }
                    )
                }
                if folderGrants.isEmpty {
                    emptyState
                }
            } header: {
                Text("Granted Folders")
            } footer: {
                Text("AI Agent can only read files inside folders listed here. Revoking a folder clears any cached access immediately.")
                    .font(.footnote)
            }

            if !folderGrants.isEmpty {
                Section {
                    Button(role: .destructive) {
                        confirmRevokeAll = true
                    } label: {
                        HStack {
                            Image(systemName: "trash")
                            Text("Revoke all folder access")
                        }
                    }
                    .accessibilityIdentifier("grantedFolders.revokeAll")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("grantedFolders.list")
        .navigationTitle("Granted Folders")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: refreshTick) { _, _ in reload() }
        .alert("Revoke all folder access?", isPresented: $confirmRevokeAll) {
            Button("Cancel", role: .cancel) {}
            Button("Revoke all", role: .destructive) {
                revokeAll()
            }
        } message: {
            Text("AI Agent will ask again next time it needs to read a folder. Bookmarked folders will also be cleared.")
        }
    }

    // MARK: - Data

    /// Filtered list of grants whose resource is a folder.  Session
    /// grants (short-lived `.single`/`.session`) are excluded — they
    /// clear automatically and don't belong in the Settings list per
    /// the spec's "persistent grants only" guidance.
    private var folderGrants: [Grant] {
        grants
            .filter { grant in
                if case .folder = grant.reason.resource { return true }
                return false
            }
            .sorted(by: { lhs, rhs in
                (lhs.lastUsed ?? lhs.createdAt) > (rhs.lastUsed ?? rhs.createdAt)
            })
    }

    private func reload() {
        grants = GrantStore.shared.allPersistentGrants()
    }

    // MARK: - Actions

    private func revoke(_ grant: Grant) {
        GrantStore.shared.revoke(grantID: grant.id)
        refreshTick &+= 1
    }

    private func revokeAll() {
        for grant in folderGrants {
            GrantStore.shared.revoke(grantID: grant.id)
        }
        // Bulk bookmark clear — finer-grained removal isn't exposed
        // by the current `BookmarkedFolderManager` API.
        BookmarkedFolderManager.shared.clearBookmarks()
        refreshTick &+= 1
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: ThemeConstants.spacingS) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title)
                .foregroundStyle(Color.textSecondary)
            Text("No folder grants yet")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.textPrimary)
            Text("Folders you grant to AI Agent will appear here. You can revoke any of them at any time.")
                .font(.caption)
                .foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ThemeConstants.spacingL)
    }
}

// MARK: - Row

@available(iOS 17.0, *)
struct GrantedFolderRow: View {
    let grant: Grant
    let onRevoke: () -> Void

    @State private var confirmRevoke: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: ThemeConstants.spacingM) {
            Image(systemName: "folder.fill")
                .font(.title3)
                .foregroundStyle(Color.primaryBlue)
                .frame(width: 28, alignment: .leading)

            VStack(alignment: .leading, spacing: ThemeConstants.spacingXS) {
                Text(folderName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)

                Text(abbreviatedPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: ThemeConstants.spacingS) {
                    Text(sourceLabel)
                    Text("·")
                    Text(lastUsedLabel)
                }
                .font(.caption2)
                .foregroundStyle(Color.textSecondary)
            }

            Spacer(minLength: ThemeConstants.spacingS)

            Button(role: .destructive) {
                confirmRevoke = true
            } label: {
                Text("Revoke")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.danger)
            .accessibilityIdentifier("grantedFolders.row.revokeButton")
        }
        .padding(.vertical, ThemeConstants.spacingXS)
        .confirmationDialog(
            "Revoke access to \(folderName)?",
            isPresented: $confirmRevoke,
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive, action: onRevoke)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("AI Agent will ask for access again the next time it needs this folder.")
        }
    }

    private var folderPath: String {
        if case .folder(let p) = grant.reason.resource { return p }
        return grant.reason.resource.displayString
    }

    private var folderName: String {
        (folderPath as NSString).lastPathComponent.isEmpty
            ? folderPath
            : (folderPath as NSString).lastPathComponent
    }

    /// Show `~/Library/…/LastComponent` rather than the full sandbox
    /// path when the URL lives under the user home.
    private var abbreviatedPath: String {
        let home = NSHomeDirectory()
        if folderPath.hasPrefix(home) {
            let suffix = String(folderPath.dropFirst(home.count))
            return "~" + suffix
        }
        return folderPath
    }

    private var sourceLabel: String {
        switch grant.source {
        case .userConfirmed:      return "granted via Siri"
        case .onboardingPreGrant: return "granted during setup"
        case .inlinePicker:       return "granted via inline picker"
        case .planModeApproval:   return "granted via plan approval"
        case .autoT0:             return "auto-granted (T0)"
        }
    }

    // Hoisted to a single static instance — allocating a formatter per row
    // render is wasteful. (L)
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private var lastUsedLabel: String {
        guard let lastUsed = grant.lastUsed else {
            return "never used"
        }
        return "last used " + Self.relativeFormatter.localizedString(for: lastUsed, relativeTo: Date())
    }
}

#endif
