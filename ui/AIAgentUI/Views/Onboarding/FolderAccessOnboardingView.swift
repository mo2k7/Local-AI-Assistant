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
                VStack(alignment: .leading, spacing: ThemeConstants.spacingL + 2) {
                    headerSection
                    recommendedSection
                    customSection
                    if let err = errorBanner {
                        banner(err)
                    }
                    Spacer(minLength: ThemeConstants.spacingM)
                }
                .padding(.horizontal, ThemeConstants.spacingXL)
                .padding(.top, ThemeConstants.spacingM)
                .padding(.bottom, 100) // leave room for the sticky footer
                .accessibilityIdentifier("onboarding.container")
            }
            .scrollIndicators(.hidden)
            .background(.ultraThinMaterial)
            .safeAreaInset(edge: .bottom) {
                footer
                    .padding(.horizontal, ThemeConstants.spacingXL)
                    .padding(.vertical, ThemeConstants.spacingM)
                    .background(.ultraThinMaterial)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip for now") {
                        skip()
                    }
                    .tint(.primaryBlue)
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
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            Text("Let AI Agent see your files")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text("AI Agent works entirely on this device. It only sees folders you grant — and you can change this anytime in Settings.")
                .font(.subheadline)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Pre-granting folders lets Siri answer right away instead of stopping to ask every time.")
                .font(.subheadline)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recommendedSection: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            Text("Recommended")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.textSecondary)
                .textCase(.uppercase)
                .tracking(0.4)

            VStack(spacing: ThemeConstants.spacingS) {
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
        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
            Text("Custom")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.textSecondary)
                .textCase(.uppercase)
                .tracking(0.4)

            Button {
                showingCustomPicker = true
            } label: {
                HStack(spacing: ThemeConstants.spacingM) {
                    Image(systemName: "plus.circle")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(Color.primaryBlue)
                    Text("Add another folder")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.textPrimary)
                    Spacer()
                }
                .padding(ThemeConstants.spacingM)
                .background(
                    RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                        .fill(.thinMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                        .stroke(Color.glassStroke, lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)

            if !customPickedURLs.isEmpty {
                VStack(alignment: .leading, spacing: ThemeConstants.spacingXS) {
                    ForEach(customPickedURLs, id: \.self) { url in
                        HStack(spacing: ThemeConstants.spacingS) {
                            Image(systemName: "folder.fill")
                                .font(.caption)
                                .foregroundStyle(Color.primaryBlue)
                            Text(url.lastPathComponent)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.textPrimary)
                            Spacer()
                        }
                    }
                }
                .padding(.leading, ThemeConstants.spacingXS)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: ThemeConstants.spacingM) {
            Button {
                continueWithSelection()
            } label: {
                HStack {
                    if isProcessing { ProgressView().controlSize(.small) }
                    Text(continueButtonLabel)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, ThemeConstants.spacingM)
            }
            .buttonStyle(.borderedProminent)
            .tint(.primaryBlue)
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
        HStack(spacing: ThemeConstants.spacingS) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color.warning)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(ThemeConstants.spacingM)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.warning.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.warning.opacity(0.25), lineWidth: 0.8)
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
            HStack(spacing: ThemeConstants.spacingM) {
                Image(systemName: folder.systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.primaryBlue)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.textPrimary)
                    Text(folder.subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(isSelected ? Color.primaryBlue : Color.textTertiary)
            }
            .padding(ThemeConstants.spacingM)
            .background(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                    .fill(isSelected ? Color.primaryBlue.opacity(0.08) : Color.clear)
                    .background(
                        RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                            .fill(.thinMaterial)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                    .stroke(isSelected ? Color.primaryBlue.opacity(0.4) : Color.glassStroke, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }
}

#endif
