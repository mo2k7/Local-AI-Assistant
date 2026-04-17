//
//  QuickActionIntents.swift
//  AIAgentUI
//
//  Focused App Intents for common agent actions:
//  file search, web search, and note creation.
//
//  Wave 3b rewrite: schema-adopted intents NEVER perform narrow
//  actions (spec §2.3 "always delegate").  Each `perform()` builds a
//  combined prompt containing the user's original criteria PLUS a
//  schema-routing preamble, then hands off to `EngineAdapter.submitQuery`
//  so the full agent loop chooses the right tools (search + summary,
//  search + open, create-note + link, …).
//
//  Apple Intelligence schemas
//  --------------------------
//  Per the task + spec §2.2:
//    - `QuickFileSearchIntent`  → `.files.search`
//    - `WebSearchIntent`        → `.browser.search`
//    - `CreateNoteIntent`       → `.notes.create`
//
//  The `@AssistantIntent(schema:)` macro ships with iOS 26 SDKs that
//  expose Apple Intelligence App Intents.  When it is unavailable on
//  the build host we leave the intents as plain `AppIntent` — the
//  always-delegate behaviour is identical either way and Wave 5 can
//  add the macro with a one-line diff.  See the per-intent TODO
//  comments for the exact attribute form.
//

#if os(iOS)

import AppIntents
import Foundation

// MARK: - Quick File Search
//
// TODO(iOS 26 macro): @AppIntent(schema: .files.search) — NOT POSSIBLE YET
//
// Schema-macro adoption investigation (Wave 5 polish):
//   * The iOS 26 SDK exposes `@AppIntent(schema:)` (renamed from the
//     Wave-3 `@AssistantIntent(schema:)`; the older attribute is
//     deprecated).
//   * `AssistantSchemas.FilesIntent` does NOT expose a `.search`
//     accessor — only `.openFile`, `.createFolder`, `.deleteFiles`,
//     `.renameFile`, `.moveFiles`.  Spec §2.2 row 5 pre-dates the
//     shipped SDK.
//   * Browser has `.search`, but that shape requires
//     `ShowInAppSearchResultsIntent` conformance (associated
//     `Criteria`, static `searchScopes`), which is out-of-scope here.
// Resolution: keep as plain `AppIntent` until either (a) Files adds a
// search schema, or (b) we reshape this intent into the Browser search
// schema — a follow-up task.

/// File search entry point.  When Apple Intelligence parses "find my
/// resume" it routes here — but we do NOT just run `search_files`.
/// The full agent sees the original text + routing hint and decides
/// whether to search + summarise, search + open, or another chain.
struct QuickFileSearchIntent: AppIntent {

    static let title: LocalizedStringResource = "Search Files with AI Agent"

    nonisolated(unsafe) static var description: IntentDescription =
        "Search for files on your device by name, content, or type using the AI agent."

    static let openAppWhenRun = false

    @Parameter(
        title: "Query",
        description: "What file are you looking for?",
        requestValueDialog: IntentDialog("What file are you looking for?")
    )
    var query: String

    @Parameter(title: "Session", description: "Session to continue")
    var sessionID: String?

    init() {
        self.query = ""
        self.sessionID = nil
    }

    init(query: String, sessionID: String? = nil) {
        self.query = query
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "What file are you looking for?")
        }

        // §2.3 — always delegate.  Combine user text + routing hint.
        let prompt = """
        [Apple Intelligence routed this query to files.search]
        User request: \(trimmed)
        Decide what tools to use. The user may want file search plus \
        summary, file search plus open, or other combinations.
        """

        let threadedID = sessionID.flatMap(UUID.init(uuidString:)) ?? UUID()
        let result = await EngineAdapter.submitQuery(
            prompt,
            sessionID: threadedID,
            originatingSchema: "files.search"
        )
        return .result(dialog: "\(result.spokenDialog)")
    }
}

// MARK: - Web Search
//
// TODO(iOS 26 macro): @AppIntent(schema: .browser.search)
//
// Schema-macro adoption investigation (Wave 5 polish):
//   * iOS 26 exposes `@AppIntent(schema: .browser.search)`, which maps
//     to the `ShowInAppSearchResultsIntent` protocol.  That protocol
//     requires an associated `Criteria: SearchCriteria` type and a
//     static `searchScopes` declaration (plus the `criteria` property
//     takes the place of our current free-form `query` string).
//   * The task scope explicitly defers "full schema-shape conformance"
//     to a follow-up, so we keep plain `AppIntent` for now.  The
//     `originatingSchema: "browser.search"` routing hint already
//     tells the engine what Apple Intelligence intended.
// Resolution: adopt the macro in the same pass that reshapes
// `@Parameter var query: String` into a `SearchCriteria` type.

/// Web search entry point.  "Look up X online" routes here via Apple
/// Intelligence; we hand the query (+ routing hint) to the full agent
/// so it can pick `browse_web`, `browse_web` + summary, or a multi-tool
/// chain like browse + create-note.
struct WebSearchIntent: AppIntent {

    static let title: LocalizedStringResource = "Search the Web with AI Agent"

    nonisolated(unsafe) static var description: IntentDescription =
        "Search the web and get a summary of results using the AI agent."

    static let openAppWhenRun = false

    @Parameter(
        title: "Query",
        description: "What do you want to search for on the web?",
        requestValueDialog: IntentDialog("What should I search the web for?")
    )
    var query: String

    @Parameter(title: "Session", description: "Session to continue")
    var sessionID: String?

    init() {
        self.query = ""
        self.sessionID = nil
    }

    init(query: String, sessionID: String? = nil) {
        self.query = query
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "What should I search the web for?")
        }

        let prompt = """
        [Apple Intelligence routed this query to browser.search]
        User request: \(trimmed)
        Decide what tools to use. The user may want a web search plus \
        summary, a specific-site lookup, or follow-up tools like note \
        creation after the search.
        """

        let threadedID = sessionID.flatMap(UUID.init(uuidString:)) ?? UUID()
        let result = await EngineAdapter.submitQuery(
            prompt,
            sessionID: threadedID,
            originatingSchema: "browser.search"
        )
        return .result(dialog: "\(result.spokenDialog)")
    }
}

// MARK: - Create Note
//
// TODO(iOS 26 macro): @AppIntent(schema: .notes.create) — NOT POSSIBLE YET
//
// Schema-macro adoption investigation (Wave 5 polish):
//   * `AssistantSchemas.Intent` does NOT expose a `.notes` root in the
//     iOS 26 SDK.  The closest shipped schemas are
//     `.journal.createEntry`, `.wordProcessor.create`, and
//     `.reader.*` — none of which match the "quick note" intent shape.
//   * Until Apple ships a notes schema root, keep as plain
//     `AppIntent`.  The `originatingSchema: "notes.create"` hint is
//     still threaded through `EngineAdapter.submitQuery` so the
//     always-delegate prompt carries the right routing.
// Resolution: re-evaluate when a Notes schema ships (tracked with
// this TODO in the file).

/// Note creation entry point.  "Jot down…" routes here via Apple
/// Intelligence; the full agent decides whether to just `manage_notes`
/// or to also browse + create (for "take a note with the top 3 news
/// headlines").
struct CreateNoteIntent: AppIntent {

    static let title: LocalizedStringResource = "Create a Note with AI Agent"

    nonisolated(unsafe) static var description: IntentDescription =
        "Create a new note using the AI agent. The note is stored in the agent's session."

    static let openAppWhenRun = false

    @Parameter(
        title: "Content",
        description: "The content of the note",
        requestValueDialog: IntentDialog("What should the note say?")
    )
    var content: String

    @Parameter(title: "Title", description: "An optional title for the note")
    var title: String?

    @Parameter(title: "Session", description: "Session to continue")
    var sessionID: String?

    init() {
        self.content = ""
        self.title = nil
        self.sessionID = nil
    }

    init(content: String, title: String? = nil, sessionID: String? = nil) {
        self.content = content
        self.title = title
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else {
            return .result(dialog: "What should the note say?")
        }

        let titleLine = (title?.isEmpty == false)
            ? "Title: \(title!)"
            : "Title: (let the agent choose)"

        let prompt = """
        [Apple Intelligence routed this query to notes.create]
        User request: create a note with this content:
        \(trimmedContent)
        \(titleLine)
        Decide what tools to use. The user may want just a note or a \
        multi-step chain (e.g. browse + summarise + save).
        """

        let threadedID = sessionID.flatMap(UUID.init(uuidString:)) ?? UUID()
        let result = await EngineAdapter.submitQuery(
            prompt,
            sessionID: threadedID,
            originatingSchema: "notes.create"
        )
        return .result(dialog: "\(result.spokenDialog)")
    }
}

#endif
