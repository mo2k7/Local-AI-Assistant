//
//  OpenDocumentInAppIntent.swift
//  AIAgentUI — Intents (Siri snippet → main-app open handoff)
//
//  Opens a document in the main AI Agent app when the user taps a
//  document card in the Siri snippet.  Unlike `ViewDocumentIntent`
//  (`openAppWhenRun = false`, stays in Siri), this intent has
//  `openAppWhenRun = true` so iOS foregrounds the app and routes
//  through the usual document-viewer deep-link path.
//
//  Why a dedicated intent instead of a `Link(destination: aiagent://…)`:
//  Siri's `ShowsSnippetView` context SILENTLY IGNORES `Link` taps —
//  the URL is never dispatched to `onOpenURL`.  `Button(intent:)`
//  is Apple's supported interactive primitive in snippet views
//  (iOS 17+), so every tap target in `SiriAgentView` must use it.
//

#if os(iOS)

import AppIntents
import Foundation

struct OpenDocumentInAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Document in AI Agent"

    static let description: IntentDescription = IntentDescription(
        "Opens the selected document in the AI Agent app.",
        categoryName: "Agent"
    )

    /// Foreground the app so the viewer can render.
    static let openAppWhenRun: Bool = true

    @Parameter(title: "File Path")
    var filePath: String

    init() {
        self.filePath = ""
    }

    init(filePath: String) {
        self.filePath = filePath
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }

        // Stash the path in the App Group so the main app can pick it
        // up on foreground and dispatch to the document viewer.
        let defaults = UserDefaults(suiteName: "group.com.aiagent") ?? .standard
        defaults.set(trimmed, forKey: "pendingOpenDocumentPath")
        defaults.set(Date().timeIntervalSince1970, forKey: "pendingOpenDocumentAt")

        // Post a distributed notification the main app observes on
        // foreground to trigger the viewer immediately (vs. waiting
        // for a scene-activation polling tick).
        NotificationCenter.default.post(
            name: Notification.Name("aiagent.pendingOpenDocument"),
            object: nil,
            userInfo: ["path": trimmed]
        )

        return .result()
    }
}

#endif
