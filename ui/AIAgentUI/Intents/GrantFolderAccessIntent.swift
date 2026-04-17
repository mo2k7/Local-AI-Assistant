//
//  GrantFolderAccessIntent.swift
//  AIAgentUI
//
//  Siri snippet action for granting folder access inline.
//
//  Wave 3b rewrite: adds an `IntentFile` parameter so Siri's native
//  folder picker appears *inside* the overlay on iOS that supports it
//  (spec §2.2 row 4, §6.3).  Falls back to the legacy
//  `grant_folder_access` tool path when no `IntentFile` is provided —
//  this is the route the existing in-snippet button flow uses today.
//
//  The resume handshake (auto-re-invoke blocked tool with the fresh
//  grant) is stubbed to use the legacy `SiriAgentEngine` flow because
//  `ResumeAgentTask` lives in `AIAgentCore` which isn't Xcode-linked
//  yet.  Wave 5 Xcode wiring replaces the stub with a real call to
//  `ResumeAgentTask.shared.resume(capturedContext:newGrantID:)`.
//

#if os(iOS)

import AppIntents
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Schema: Custom — this intent is not voice-facing; it runs from a
/// snippet button or a Shortcuts action that already knows a folder
/// needs to be granted.
struct GrantFolderAccessIntent: AppIntent {

    static let title: LocalizedStringResource = "Grant Folder Access"

    nonisolated(unsafe) static var description: IntentDescription = IntentDescription(
        "Grant AI Agent access to a folder directly from the Siri snippet so file tasks can continue inline.",
        categoryName: "Agent"
    )

    static let openAppWhenRun = false

    /// Native Siri folder picker.  When the system supports it, Siri
    /// presents the picker inside the overlay and delivers the chosen
    /// folder as an `IntentFile`.  When omitted (snippet-button flow),
    /// we fall back to the legacy `grant_folder_access` tool path.
    @Parameter(
        title: "Folder",
        description: "Folder AI Agent needs access to",
        requestValueDialog: IntentDialog("Which folder should I use?"),
        supportedContentTypes: [.folder]
    )
    var folder: IntentFile?

    /// LLM-authored rationale shown verbatim in the snippet.  Optional
    /// because the snippet-button flow may have already displayed it
    /// as part of the permission card.
    @Parameter(title: "Reason", description: "Why access is needed")
    var reason: String?

    /// Session identifier — when provided, auto-resume attempts to
    /// re-run the blocked tool call that triggered the grant.  See
    /// §6.4 (CapturedToolContext + ResumeAgentTask).
    @Parameter(title: "Session", description: "Session to resume after grant")
    var sessionID: String?

    init() {}

    init(folder: IntentFile? = nil, reason: String? = nil, sessionID: String? = nil) {
        self.folder = folder
        self.reason = reason
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        // Preferred path: Siri delivered an IntentFile directly.  We
        // persist a security-scoped bookmark so every subsequent tool
        // call sees the folder as granted, then tell the snippet we're
        // resuming.
        if let folder = folder {
            let dialog = persist(intentFile: folder)
            // Wave 5: on success, invoke
            //   ResumeAgentTask.shared.resume(capturedContext:, newGrantID:)
            // using the session's CapturedToolContext.  For now the
            // legacy engine already re-drives the blocked tool the
            // next time it runs, so we simply surface the ready state.
            let snapshot = SiriAgentEngine.shared.currentSnapshot()
            return .result(dialog: "\(dialog)") {
                SiriAgentView(snapshot: snapshot)
            }
        }

        // Fallback path: legacy `grant_folder_access` tool.  This
        // still works because `IOSToolExecutor.executeGrantFolderAccess`
        // presents a `UIDocumentPickerViewController` — the same shape
        // the user sees today.  Kept for compatibility with the
        // existing in-snippet button flow.
        let result = await EngineAdapter.requestFolderAccess(reason: reason)
        return .result(dialog: "\(result.shortSpokenDialog)") {
            SiriAgentView(snapshot: result.snapshot)
        }
    }

    // MARK: - Bookmark persistence

    /// Translate an `IntentFile` from Siri's native picker into a
    /// security-scoped bookmark `BookmarkedFolderManager` can read.
    /// Returns a user-visible dialog string (the caller wraps it in
    /// the Siri result).
    @MainActor
    private func persist(intentFile file: IntentFile) -> String {
        // IntentFile exposes the underlying file URL through `.fileURL`
        // (iOS 16+).  We treat the URL as security-scoped because Siri's
        // picker returns it that way.
        guard let url = file.fileURL else {
            return "I couldn't read that folder. Try granting access from the app's Settings screen."
        }

        let saved = BookmarkedFolderManager.shared.addBookmark(for: url)
        if saved {
            let folderName = url.lastPathComponent
            return "\(folderName) added. Continuing your task."
        }
        return "I already had access to that folder, or it couldn't be saved."
    }
}

#endif
