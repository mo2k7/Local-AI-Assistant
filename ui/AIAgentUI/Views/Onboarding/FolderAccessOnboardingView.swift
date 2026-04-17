//
//  FolderAccessOnboardingView.swift
//  AIAgentUI
//
//  First-launch pre-grant wizard for folder access.  Wave 3b Agent K.
//
//  Per spec §6.2
//  (`docs/superpowers/specs/2026-04-16-siri-intents-design.md`):
//
//  - Shown on first main-app launch after an API key is configured.
//  - Lets the user pre-grant Documents / Downloads / iCloud Drive so
//    Siri can answer inline instead of stopping to ask every time.
//  - "Skip for now" is always allowed — onboarding never blocks the
//    app.
//
//  Integration seams:
//
//  - Selected folders call `BookmarkedFolderManager.shared.addBookmark(for:)`
//    to persist the security-scoped bookmark.  (Existing API; the
//    spec's `store(_:for:)` shape is not present in current code.)
//  - A `Grant` is written to `GrantStore.shared.createGrant(reason:source:)`
//    with `source = .onboardingPreGrant`.  `PermissionReason.init`
//    throws if the purpose/consequence prose fails validation; we
//    catch and keep the bookmark (the grant simply won't cover this
//    folder until re-authorized).  A Wave 5 follow-up may relax the
//    validation for pre-grant paths.
//

#if os(iOS)

import SwiftUI
import UniformTypeIdentifiers
import AIAgentCore

/// Recommended folders offered on first launch.
enum RecommendedFolder: String, CaseIterable, Identifiable, Hashable {
    case documents = "Documents"
    case downloads = "Downloads"
    case iCloudDrive = "iCloud Drive"

    var id: String { rawValue }

    var displayName: String { rawValue }

    var systemImage: String {
        switch self {
        case .documents:   return "doc.text"
        case .downloads:   return "arrow.down.circle"
        case .iCloudDrive: return "icloud"
        }
    }

    var subtitle: String {
        switch self {
        case .documents:   return "Usual place for files on this device"
        case .downloads:   return "Where Safari + AirDrop save files"
        case .iCloudDrive: return "Your iCloud Drive files"
        }
    }

    /// Best-effort resolution of the folder URL.  `iCloudDrive` uses
    /// the Mobile Documents container path.  All paths are returned
    /// regardless of whether they currently exist — the security-
    /// scoped bookmark APIs fail gracefully for missing targets.
    var defaultURL: URL? {
        let fm = FileManager.default
        switch self {
        case .documents:
            return fm.urls(for: .documentDirectory, in: .userDomainMask).first
        case .downloads:
            // Downloads is not always present in the sandbox; fall
            // back to ~/Library/Caches if needed.
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        case .iCloudDrive:
            // iOS exposes iCloud Drive via `ubiquityIdentityToken`.
            // The bookmarkable path lives under
            // ~/Library/Mobile Documents/com~apple~CloudDocs.
            let home = URL(fileURLWithPath: NSHomeDirectory())
            return home
                .appendingPathComponent("Library")
                .appendingPathComponent("Mobile Documents")
                .appendingPathComponent("com~apple~CloudDocs")
        }
    }
}

/// Folder-access onboarding wizard.
///
/// `onFinish` is invoked when the user either completes or skips the
/// wizard.  The caller sets its "folders onboarded" flag in the
/// callback so the sheet never reappears.
@available(iOS 17.0, *)
struct FolderAccessOnboardingView: View {

    let onFinish: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<RecommendedFolder> = []
    @State private var showingCustomPicker: Bool = false
    @State private var customPickedURLs: [URL] = []
    @State private var grantedCount: Int = 0
    @State private var isProcessing: Bool = false
    @State private var errorBanner: String? = nil

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerSection
                    recommendedSection
                    customSection
                    if let err = errorBanner {
                        banner(err)
                    }
                    Spacer(minLength: 12)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 100) // leave room for the sticky footer
                .accessibilityIdentifier("onboarding.container")
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .bottom) {
                footer
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip for now") {
                        skip()
                    }
                    .accessibilityIdentifier("onboarding.skipToolbarButton")
                }
            }
            .fileImporter(
                isPresented: $showingCustomPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                handleCustomFolderResult(result)
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Let AI Agent see your files")
                .font(.system(size: 28, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)

            Text("AI Agent works entirely on this device. It only sees folders you grant — and you can change this anytime in Settings.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Pre-granting folders lets Siri answer right away instead of stopping to ask every time.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recommendedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recommended")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            VStack(spacing: 8) {
                ForEach(RecommendedFolder.allCases) { folder in
                    RecommendedFolderRow(
                        folder: folder,
                        isSelected: selected.contains(folder),
                        toggle: { toggle(folder) }
                    )
                    .accessibilityIdentifier(Self.accessibilityID(for: folder))
                }
            }
        }
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Custom")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Button {
                showingCustomPicker = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 18, weight: .medium))
                    Text("Add another folder")
                        .font(.system(size: 15, weight: .medium))
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
            }
            .buttonStyle(.plain)

            if !customPickedURLs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(customPickedURLs, id: \.self) { url in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.blue)
                            Text(url.lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                        }
                    }
                }
                .padding(.leading, 4)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                continueWithSelection()
            } label: {
                HStack {
                    if isProcessing { ProgressView().controlSize(.small) }
                    Text(continueButtonLabel)
                        .font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isProcessing)
            .accessibilityIdentifier("onboarding.continueButton")

            Button("Skip") {
                skip()
            }
            .buttonStyle(.bordered)
            .disabled(isProcessing)
            .accessibilityIdentifier("onboarding.skipButton")
        }
    }

    private var continueButtonLabel: String {
        if selected.isEmpty && customPickedURLs.isEmpty {
            return "Continue"
        }
        let total = selected.count + customPickedURLs.count
        return total == 1 ? "Grant 1 folder" : "Grant \(total) folders"
    }

    private func banner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    // MARK: - Actions

    private func toggle(_ folder: RecommendedFolder) {
        if selected.contains(folder) {
            selected.remove(folder)
        } else {
            selected.insert(folder)
        }
    }

    private func handleCustomFolderResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                // Persist a bookmark immediately — the security-scoped
                // URL from `fileImporter` is only valid within this
                // scope.
                if BookmarkedFolderManager.shared.addBookmark(for: url) {
                    customPickedURLs.append(url)
                    persistGrant(for: url)
                } else {
                    errorBanner = "Could not save access to \(url.lastPathComponent). Try again?"
                }
            }
        case .failure(let error):
            errorBanner = "Folder pick failed: \(error.localizedDescription)"
        }
    }

    private func continueWithSelection() {
        isProcessing = true
        Task {
            for folder in selected {
                if let url = folder.defaultURL {
                    if BookmarkedFolderManager.shared.addBookmark(for: url) {
                        persistGrant(for: url)
                        grantedCount += 1
                    }
                    // Bookmark may fail when the URL isn't reachable
                    // (e.g. iCloud not signed in).  The wizard is
                    // non-blocking — skip silently.
                }
            }
            isProcessing = false
            onFinish()
            dismiss()
        }
    }

    private func skip() {
        onFinish()
        dismiss()
    }

    /// Accessibility identifier for the Wave-5 XCUI flow tests.  The
    /// test suite (see `tests/e2e/XCUIHelpers.swift`, `AID.onboarding…`)
    /// looks up each recommended-folder row by a deterministic string.
    fileprivate static func accessibilityID(for folder: RecommendedFolder) -> String {
        switch folder {
        case .documents:   return "onboarding.recommended.documents"
        case .downloads:   return "onboarding.recommended.downloads"
        case .iCloudDrive: return "onboarding.recommended.iCloudDrive"
        }
    }

    /// Write a `.resource`-scoped grant to `GrantStore` so the broker
    /// treats this folder as pre-authorized.  We construct a T2
    /// `PermissionReason` with onboarding-flavored purpose +
    /// consequence prose; validation ranges (20–500 chars purpose,
    /// 10–300 chars consequence) are comfortably satisfied.
    private func persistGrant(for url: URL) {
        let purpose = "You granted this folder during setup so AI Agent can answer your queries quickly without re-asking every time."
        let consequence = "If denied: AI Agent would have to ask again before reading anything from this folder."
        do {
            let reason = try PermissionReason(
                tool: "search_files",
                action: "Read",
                resource: .folder(url.path),
                purpose: purpose,
                consequence: consequence,
                scope: .resource,
                tier: .t2,
                sessionID: UUID()
            )
            _ = GrantStore.shared.createGrant(
                reason: reason,
                source: .onboardingPreGrant
            )
        } catch {
            // Swallow — onboarding never blocks.  The bookmark is
            // already persisted, so the user will be re-prompted
            // naturally on first Siri query.
            // (Diagnostic logging would go here once Wave 5 wires
            //  `AuditLog` into the main app.)
        }
    }
}

// MARK: - Row

@available(iOS 17.0, *)
struct RecommendedFolderRow: View {
    let folder: RecommendedFolder
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: folder.systemImage)
                    .font(.system(size: 18))
                    .foregroundStyle(.blue)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(folder.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelected ? Color.blue : Color.secondary.opacity(0.5))
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.blue.opacity(0.08) : Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? Color.blue.opacity(0.4) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

#endif
