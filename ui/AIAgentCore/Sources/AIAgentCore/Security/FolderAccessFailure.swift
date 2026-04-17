//
//  FolderAccessFailure.swift
//  AIAgentCore — Security module (Wave 3c follow-up, closes §A #41)
//
//  Typed 7-variant enum for the folder-access failure modes
//  enumerated in spec §6.8.  Produced by `GrantFolderAccessIntent`,
//  `ResumeAgentTask`, and the IntentFile-picker glue; consumed by
//  `ErrorComposer` + `DispositionRouter` for user-facing dialog
//  selection and session disposition routing.
//
//  Why an enum rather than a sea of ad-hoc error constants: each
//  variant carries the exact data the UI copy + the LLM
//  continuation-prompt need to adapt.  Untyped strings drift; an
//  enum gives us exhaustive switch coverage + Codable persistence
//  when a failure is captured into `CapturedToolContext` for
//  later resume.
//

import Foundation

/// Failure modes for folder-access operations — spec §6.8.
///
/// Exhaustive.  Each variant has a natural-language dialog template
/// available via ``userFacingDialog`` and an LLM-continuation hint
/// available via ``llmContinuationHint`` so the agent can adapt its
/// plan after the failure surfaces.
public enum FolderAccessFailure: Error, Codable, Sendable, Equatable {

    // MARK: - Variants (spec §6.8 canonical 7)

    /// User explicitly denied the picker or permission card.
    /// Engine surfaces the denial dialog; LLM plans alternatives.
    case userDenied(path: String?)

    /// `IntentFile` picker API unavailable on this device (or the
    /// SDK surface doesn't expose the folder-content-type filter).
    /// Engine falls back to handoff-to-app so the main app can host
    /// a traditional `UIDocumentPicker`.
    case pickerAPIUnavailable(reason: String)

    /// User picked a folder but the target file the agent was
    /// seeking isn't inside it.  Detected from an empty or
    /// mismatched tool result.  Engine apologises + offers to
    /// try a different folder.
    case pickedWrongFolder(pickedPath: String, expectedContentHint: String?)

    /// Previously-persisted security-scoped bookmark became stale
    /// (folder renamed, moved, or `resolvingBookmarkData` raised
    /// `.isStale`).  `BookmarkedFolderManager.refresh(for:)` should
    /// attempt re-resolution; on failure the engine re-prompts
    /// via the original granting flow.
    case bookmarkStale(originalPath: String)

    /// iCloud file not yet downloaded.  Progress fraction (if
    /// known) is in 0.0–1.0; estimated bytes remaining is optional.
    /// Engine streams "Downloading X MB from iCloud…" into the
    /// snippet and continues once the download completes.
    case iCloudNotDownloaded(path: String, progress: Double?, bytesRemaining: Int?)

    /// User granted an iCloud parent folder whose children are
    /// mostly not-yet-downloaded.  Triggers a T3 attestation
    /// offering to narrow the grant to the top-level only so the
    /// agent doesn't inadvertently trigger a large iCloud sync.
    case iCloudLargeParent(path: String, totalItems: Int, undownloadedItems: Int)

    /// The operation logically requires access to multiple
    /// folders (e.g. "compare file in A with file in B") and one
    /// or more grants are missing.  Each missing path is listed;
    /// the LLM issues sequential `request_permission` calls to
    /// gather the remaining grants.
    case multipleFoldersNeeded(granted: [String], missing: [String])

    // MARK: - User-facing dialog templates

    /// Natural-language dialog shown in the Siri snippet for this
    /// failure.  Production code composes the final dialog through
    /// `ErrorComposer`; this is the authoritative copy for each
    /// variant (spec §6.8).
    public var userFacingDialog: String {
        switch self {
        case .userDenied:
            return "Okay, skipping that. I'll try without folder access."
        case .pickerAPIUnavailable:
            return "I need to open briefly to ask for access."
        case .pickedWrongFolder(_, let hint):
            if let hint, !hint.isEmpty {
                return "That folder doesn't contain \(hint). Want me to try a different one?"
            }
            return "I couldn't find what you asked for in that folder. Want me to try a different one?"
        case .bookmarkStale(let path):
            return "The folder \(lastComponent(of: path)) moved since you granted it. Can I ask for access again?"
        case .iCloudNotDownloaded(let path, let progress, _):
            let name = lastComponent(of: path)
            if let p = progress {
                let pct = Int((p * 100.0).rounded())
                return "Downloading \(name) from iCloud… \(pct)%."
            }
            return "Downloading \(name) from iCloud…"
        case .iCloudLargeParent(_, let total, let undownloaded):
            return "This folder has \(total) items, \(undownloaded) need to download. Want me to search just the top level?"
        case .multipleFoldersNeeded(_, let missing):
            return missing.count == 1
                ? "I also need access to \(lastComponent(of: missing[0]))."
                : "I need access to \(missing.count) more folders to do this."
        }
    }

    // MARK: - LLM continuation hint

    /// Compact hint the engine injects into the LLM's context so
    /// the model can plan an alternative or next step.  Not shown
    /// to the user; consumed by the agent loop only.
    public var llmContinuationHint: String {
        switch self {
        case .userDenied:
            return "User denied folder access. Do not retry. Offer alternatives that don't require that folder."
        case .pickerAPIUnavailable:
            return "Inline picker unavailable. The engine will hand off to the main app; continue from there."
        case .pickedWrongFolder(_, let hint):
            let qualifier = hint.map { " Looking for: \($0)." } ?? ""
            return "The folder the user picked doesn't contain the expected content.\(qualifier) Ask them to pick another folder or try a different search strategy."
        case .bookmarkStale(let path):
            return "Cached bookmark for \(path) became stale. Re-prompt for access via grant_folder_access."
        case .iCloudNotDownloaded:
            return "File is in iCloud but not yet downloaded. The system is fetching it; wait a moment and retry the same tool call."
        case .iCloudLargeParent(_, _, let undownloaded):
            return "Granted folder has \(undownloaded) undownloaded iCloud items. Prefer narrower queries (top-level only) to avoid large syncs."
        case .multipleFoldersNeeded(_, let missing):
            return "Still need access to: \(missing.joined(separator: ", ")). Request each one via request_permission + grant_folder_access."
        }
    }

    // MARK: - Disposition hint

    /// Should the engine suspend the session or continue executing
    /// after this failure?  Maps onto `DispositionRouter` semantics.
    public var shouldContinueExecuting: Bool {
        switch self {
        case .userDenied, .bookmarkStale, .multipleFoldersNeeded:
            return true   // LLM adapts; engine keeps going
        case .pickedWrongFolder:
            return true   // LLM re-prompts
        case .pickerAPIUnavailable:
            return false  // hand-off required
        case .iCloudNotDownloaded, .iCloudLargeParent:
            return true   // wait + retry or narrow scope
        }
    }

    // MARK: - Helpers

    private func lastComponent(of path: String) -> String {
        (path as NSString).lastPathComponent.isEmpty
            ? path
            : (path as NSString).lastPathComponent
    }
}
