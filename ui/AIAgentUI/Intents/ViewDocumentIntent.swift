//
//  ViewDocumentIntent.swift
//  AIAgentUI
//
//  Document viewer action for Siri.
//  Reads a document and returns its content preview as dialog.
//
//  Wave 3b rewrite: always delegates to the full agent (spec §2.3).
//  "Show me that file" may mean read + summarise, read + create-note,
//  or read + open — the LLM picks.  We compose a prompt with the file
//  path (which Siri/Shortcuts fills from an earlier search result) and
//  let the agent choose the tool chain.
//
//  Schema: `@AssistantIntent(schema: .files.openFile)` is the Phase-2
//  target; full AppEntity support lands with the broader AppEntity
//  work.  For now we stay plain `AppIntent` — the always-delegate
//  behaviour is preserved.
//

#if os(iOS)

import AppIntents
import Foundation
import SwiftUI

// TODO(iOS 26 macro): @AppIntent(schema: .files.openFile)
//
// Schema-macro adoption investigation (Wave 5 polish):
//   * iOS 26 exposes `@AppIntent(schema: .files.openFile)`, mapped to
//     the `OpenIntent` protocol.  `OpenIntent` requires a `target`
//     property that is a `FileEntity`/`AppEntity`, not a plain
//     `String` path (we currently carry `filePath: String`).
//   * Task scope defers the full entity reshape; this TODO carries the
//     exact attribute form for the follow-up.  The
//     `originatingSchema: "files.openFile"` hint is already threaded
//     through `EngineAdapter.submitQuery`.
// Resolution: adopt `@AppIntent(schema: .files.openFile)` in the same
// pass that promotes `filePath: String` → `FileEntity`.

/// Reads a document and returns a preview as Siri dialog.
/// Triggered from Shortcuts or follow-up actions after a file search.
struct ViewDocumentIntent: AppIntent {

    static let title: LocalizedStringResource = "View Document"

    nonisolated(unsafe) static var description: IntentDescription = IntentDescription(
        "View a document found by the AI Agent.",
        categoryName: "Agent"
    )

    static let openAppWhenRun = false

    @Parameter(
        title: "File Path",
        description: "Path to the document to view",
        requestValueDialog: IntentDialog("Which document should I open?")
    )
    var filePath: String

    @Parameter(title: "Session", description: "Session to continue")
    var sessionID: String?

    init() {
        self.filePath = ""
        self.sessionID = nil
    }

    init(filePath: String, sessionID: String? = nil) {
        self.filePath = filePath
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let idle = EngineAdapter.prepareVoiceLaunch()
            return .result(dialog: "Which document should I open?") {
                SiriAgentView(snapshot: idle.snapshot)
            }
        }

        // Pre-populate the document preview so the snippet shows the
        // file being considered while the engine is thinking.
        SiriAgentEngine.shared.loadDocument(path: trimmed)

        let fileName = URL(fileURLWithPath: trimmed).lastPathComponent
        let prompt = """
        [Apple Intelligence routed this query to files.openFile]
        User wants to see this document: \(trimmed)
        File name: \(fileName)
        Decide what tools to use. The user may want to read the file, \
        summarise it, extract specific information, or open it. Read \
        the document first, then answer any implicit follow-up.
        """

        let threadedID = sessionID.flatMap(UUID.init(uuidString:)) ?? UUID()
        let result = await EngineAdapter.submitQuery(
            prompt,
            sessionID: threadedID,
            originatingSchema: "files.openFile"
        )

        return .result(dialog: "\(result.spokenDialog)") {
            SiriAgentView(snapshot: result.snapshot)
        }
    }
}

#endif
