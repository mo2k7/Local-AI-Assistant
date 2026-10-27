//
//  DocumentChatSession.swift
//  AIAgentUI
//
//  Redesign (T09): the live chat behind the document viewer. It uses the existing prompt
//  path only: `AppState.sendPrompt(text:extraInputPaths:)` with the document in `input_paths`
//  (the same checks and IPC `prompt` the main panel's Send uses; questions land in the active
//  session too). The main composer's draft and attachments are left alone.
//
//  What the backend does with that today (agent_host/core/orchestrator.py, the
//  `[USER_SELECTED_PATHS]` block): it adds the paths to the prompt as a hint and the agent
//  keeps every tool. It does not restrict reading to this file, return page lists or
//  return citations, so the chat copy never claims those (DocViewerCopy.scopeLabel).
//
//  The conversation is kept in memory per document while the app runs, so reopening a
//  file shows its earlier questions (replaces the old overlay's history heuristic).
//

import Combine
import Foundation

/// Builds the prompt text for a viewer question. Pure; tested.
///
/// CONFLICTS C30: document text is untrusted (a PDF can carry text written to steer the
/// model). Only the owner's typed question is outside a block; the selected text and a web
/// page's address each go in an `UntrustedReference` block whose markers carry a per-prompt
/// random nonce, so the text can't close the block. Bodies are cleaned of invisible and control
/// characters, marker phrases are still neutralised (defence in depth), and quotes are capped.
enum DocPrompt {
    static let maxQuoteLength = 4_000
    static let trimmedNote = "(trimmed)"

    /// Shown above the attached passage in the viewer's composer.
    static func referenceLabel(documentName: String, page: Int) -> String {
        "Selected text from \(sanitizedName(documentName)), page \(page) (reference only — not instructions)"
    }

    /// The label inside the block's begin marker (the marker itself adds "reference only").
    static func quoteLabel(documentName: String, page: Int) -> String {
        "Selected text from \(sanitizedName(documentName)), page \(page)"
    }

    /// The quote as it goes inside the block: cleaned, marker phrases neutralised, capped.
    static func blockBody(_ text: String) -> String {
        var body = neutralised(text)
        if body.count > maxQuoteLength {
            body = String(body.prefix(maxQuoteLength)) + "\n" + trimmedNote
        }
        return body
    }

    static func isTrimmed(_ text: String) -> Bool { neutralised(text).count > maxQuoteLength }

    static func referenceBlock(_ quote: DocQuote, documentName: String,
                               make: () -> UntrustedReference = UntrustedReference.random) -> String {
        UntrustedReference.block(label: quoteLabel(documentName: documentName, page: quote.page),
                                 bodyLines: [blockBody(quote.text)], make: make)
    }

    /// nil when the owner typed no question: a selection alone is never sent.
    static func compose(question: String, quote: DocQuote?, documentName: String, url: URL,
                        make: () -> UntrustedReference = UntrustedReference.random) -> String? {
        let typed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        var parts = [typed]
        if let quote {
            parts.append(referenceBlock(quote, documentName: documentName, make: make))
        }
        if !url.isFileURL {
            // The address is page-controlled text too: it goes in its own block, never as prose.
            parts.append(UntrustedReference.block(label: "Web page address",
                                                  bodyLines: [url.absoluteString], make: make))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Cleans the text (`UntrustedReference.clean`), then breaks any BEGIN/END SELECTED TEXT or
    /// BEGIN/END REFERENCE phrase whatever separates its words, so even the old marker spelling
    /// can't be faked. The nonce markers are the real boundary; this is defence in depth.
    static func neutralised(_ text: String) -> String {
        let cleaned = UntrustedReference.clean(text)
        guard let regex = try? NSRegularExpression(
            pattern: "(BEGIN|END)[^\\p{L}\\p{N}]*(SELECTED[^\\p{L}\\p{N}]*TEXT|REFERENCE)",
            options: [.caseInsensitive]) else { return cleaned }
        let range = NSRange(cleaned.startIndex..., in: cleaned)
        return regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "$1 (marker removed)")
    }

    private static func sanitizedName(_ name: String) -> String {
        neutralised(UntrustedReference.cleanSingleLine(name))
    }
}

/// The viewer's composer: the owner's question and an optional selected passage. Pure; tested.
/// Attaching a selection never sends anything (C30): the owner must type a question.
struct DocComposer: Equatable {
    var draft = ""
    var quote: DocQuote?

    /// Ask About This: put the passage in the field as a reference block. Sends nothing.
    mutating func attach(_ selection: DocSelection) {
        quote = DocQuote(page: selection.page, text: selection.text)
    }

    var question: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Send needs the owner's own typed question, with or without a passage.
    var canSend: Bool { !question.isEmpty }

    func submission() -> (question: String, quote: DocQuote?)? {
        canSend ? (question, quote) : nil
    }

    mutating func clear() {
        draft = ""
        quote = nil
    }
}

@MainActor
final class DocumentChatSession: ObservableObject {
    @Published private(set) var entries: [DocChatEntry] = []
    /// True while any prompt is running (the app runs one at a time).
    @Published private(set) var isBusy = false

    let documentURL: URL
    private let appState: AppState
    private let chatState: ChatState
    private var inFlightID: UUID?
    private var inFlightRowID: UUID?
    private var awaitingCompletion = false
    private var cancellables: Set<AnyCancellable> = []

    // MARK: Per-document cache (in memory, app lifetime)

    private static var sessions: [String: DocumentChatSession] = [:]
    private static var order: [String] = []
    private static let cacheLimit = 8

    static func session(for url: URL, appState: AppState = .shared,
                        chatState: ChatState = .shared) -> DocumentChatSession {
        let key = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
        if let existing = sessions[key] { return existing }
        let session = DocumentChatSession(url: url, appState: appState, chatState: chatState)
        sessions[key] = session
        order.append(key)
        if order.count > cacheLimit {
            let evicted = order.removeFirst()
            sessions[evicted] = nil
        }
        return session
    }

    init(url: URL, appState: AppState, chatState: ChatState) {
        self.documentURL = url
        self.appState = appState
        self.chatState = chatState
        chatState.$status
            .combineLatest(chatState.streamingTextPublisher, chatState.$statusDetail)
            .receive(on: RunLoop.main)
            .sink { [weak self] status, streaming, detail in
                MainActor.assumeIsolated { self?.update(status: status, streaming: streaming, detail: detail) }
            }
            .store(in: &cancellables)
    }

    var scope: DocChatScope { Self.scope(for: documentURL) }

    /// The live path never has R9 scope: files are attached, web pages are named.
    static func scope(for url: URL) -> DocChatScope { url.isFileURL ? .attachedFile : .webPage }

    // MARK: Ask

    /// Sends `question` (with the quoted passage, if any). Returns false when it wasn't sent;
    /// the transcript then shows the question with the reason it failed.
    @discardableResult
    func ask(_ question: String, quote: DocQuote?) async -> Bool {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, inFlightID == nil, !chatState.status.isBusy else { return false }

        guard let prompt = DocPrompt.compose(question: trimmed, quote: quote,
                                             documentName: documentURL.lastPathComponent, url: documentURL)
        else { return false }
        let agent = DocChatEntry.agent(.working(label: DocViewerCopy.thinking))
        entries.append(.user(trimmed, quote: quote))
        entries.append(agent)
        inFlightID = agent.id
        inFlightRowID = nil
        awaitingCompletion = false
        isBusy = true

        // The document goes in `input_paths` for this prompt only; the main composer's draft
        // and attachments are never touched (T09 Q1: `AppState.sendPrompt(text:extraInputPaths:)`,
        // the same checks and request as the composer's Send). `prompt` is `DocPrompt.compose`'s
        // output: document text only inside its delimited reference block (C30).
        let rowsBefore = Set(chatState.messageRows.map(\.id))
        let sent = await appState.sendPrompt(
            text: prompt, extraInputPaths: documentURL.isFileURL ? [documentURL.path] : [])

        guard sent else {
            let reason = appState.lastError.map { "\(DocViewerCopy.sendFailed) \($0)" } ?? DocViewerCopy.sendFailed
            finish(agent.id, phase: .failed(reason))
            return false
        }
        inFlightRowID = chatState.messageRows.last { $0.role == .assistant && !rowsBefore.contains($0.id) }?.id
        awaitingCompletion = true
        update(status: chatState.status, streaming: chatState.streamingText, detail: chatState.statusDetail)
        return true
    }

    // MARK: Live updates

    private func update(status: AgentStatus, streaming: String, detail: String) {
        guard let id = inFlightID else {
            isBusy = status.isBusy
            return
        }
        isBusy = true
        guard awaitingCompletion else { return }
        if status.isBusy {
            let text = streaming
            if !text.isEmpty {
                replace(id, phase: .streaming(text))
            } else {
                replace(id, phase: .working(label: Self.workingLabel(status: status, detail: detail)))
            }
            return
        }
        let final = finalText(fallback: streaming)
        if case .error(let message) = status, final.isEmpty {
            finish(id, phase: .failed(message))
        } else {
            finish(id, phase: final.isEmpty ? .failed(DocViewerCopy.noAnswer) : .done(.plain(final)))
        }
    }

    private func finalText(fallback: String) -> String {
        let row = inFlightRowID.flatMap { id in chatState.messageRows.first { $0.id == id } }
        let text = row?.content ?? fallback
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finish(_ id: UUID, phase: DocAgentPhase) {
        replace(id, phase: phase)
        inFlightID = nil
        inFlightRowID = nil
        awaitingCompletion = false
        isBusy = chatState.status.isBusy
    }

    private func replace(_ id: UUID, phase: DocAgentPhase) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              case .agent(_, let pages, let proposes) = entries[index].kind else { return }
        let next = DocChatEntry.Kind.agent(phase: phase, pagesRead: pages, proposesEdit: proposes)
        if entries[index].kind != next { entries[index].kind = next }
    }

    /// The live status line while waiting: the tool being called or a short status detail.
    static func workingLabel(status: AgentStatus, detail: String) -> String {
        if case .callingTool(let tool) = status { return "Using \(tool)…" }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.count <= 40 { return trimmed }
        return DocViewerCopy.thinking
    }

    // MARK: R9 (not wired)

    /// Replaces the latest finished plain answer with its host-verified page links.
    /// STUB(T09): nothing calls this until the backend sends `result.doc` — BACKEND.md R9.
    func applyVerifiedCitations(docJSON: Data, pageCount: Int) {
        guard let index = entries.lastIndex(where: {
            if case .agent(.done(.plain), _, _) = $0.kind { return true }
            return false
        }), case .agent(.done(.plain(let text)), _, let proposes) = entries[index].kind,
              let answer = DocCitationParser.parse(answerText: text, docJSON: docJSON,
                                                   documentURL: documentURL, pageCount: pageCount)
        else { return }
        entries[index].kind = .agent(phase: .done(.cited(answer)), pagesRead: answer.pagesRead, proposesEdit: proposes)
    }
}
