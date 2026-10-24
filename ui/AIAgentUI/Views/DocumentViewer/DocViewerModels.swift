//
//  DocViewerModels.swift
//  AIAgentUI
//
//  Redesign (T09): value types behind the document viewer 1a "Page links".
//
//  Production data is honest: the backend sends no citations, page lists or proposed
//  edits today (handoff/requests/BACKEND.md R9), so the live chat only ever holds
//  `.plain` answers and `proposal` stays nil. The cited/proposal shapes exist for the
//  verified R9 payloads (`DocCitationParser`) and for Previews.
//

import Foundation

/// What the chat can honestly say about its scope. Drives header and empty-state copy.
enum DocChatScope: Equatable, Sendable {
    /// Today: the question goes through the normal `prompt` with the file in `input_paths`.
    /// The backend only adds a "user selected these paths" hint; the agent may use any tool.
    case attachedFile
    /// A web page: the question carries the page's address in the prompt.
    case webPage
    /// R9 `doc_context`: the host restricts the tools to this file and verifies citations.
    /// Nothing sends this yet; Previews use it to show the prototype's copy.
    case scopedToFile
}

/// A passage the owner selected (Ask About This) or quoted in a question.
struct DocQuote: Hashable, Sendable {
    let page: Int
    let text: String
}

/// One page link in an answer. `quote` is the host-verified exact text (R9); `passageID`
/// is the host's stable id. The PDF pane highlights by searching `quote` on `page`.
struct DocCitationLink: Hashable, Sendable, Identifiable {
    let number: Int
    let citation: DocCitation
    let quote: String?
    var id: String { citation.passageID }
    var page: Int { citation.page }
}

enum DocAnswerSegment: Hashable, Sendable {
    case text(String)
    case cite(DocCitationLink)
}

/// An answer whose page links were verified by the host (R9) or come from fixtures.
struct DocCitedAnswer: Hashable, Sendable {
    var segments: [DocAnswerSegment]
    var pagesRead: [Int]
    var answerFound: Bool

    var citations: [DocCitationLink] {
        var seen = Set<String>()
        return segments.compactMap { segment in
            guard case .cite(let link) = segment, seen.insert(link.id).inserted else { return nil }
            return link
        }
    }

    var plainText: String {
        segments.map { segment in
            switch segment {
            case .text(let text): return text
            case .cite(let link): return " (p. \(link.page))"
            }
        }.joined()
    }
}

enum DocAnswerBody: Hashable, Sendable {
    /// Today's answers: the model's text, no page data.
    case plain(String)
    /// R9 answers (or fixtures): text with verified page links.
    case cited(DocCitedAnswer)

    var plainText: String {
        switch self {
        case .plain(let text): return text
        case .cited(let answer): return answer.plainText
        }
    }
}

enum DocAgentPhase: Hashable, Sendable {
    /// Waiting for the first words. `label` is the live status ("Thinking…", a tool name)
    /// or, with R9 data, "Reading pages 3, 4, 5…".
    case working(label: String)
    /// Streamed text so far (plain; R9 citations arrive only with the final result).
    case streaming(String)
    case done(DocAnswerBody)
    case failed(String)
}

struct DocChatEntry: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case user(text: String, quote: DocQuote?)
        case agent(phase: DocAgentPhase, pagesRead: [Int]?, proposesEdit: Bool)
    }

    let id: UUID
    var kind: Kind

    static func user(_ text: String, quote: DocQuote? = nil, id: UUID = UUID()) -> DocChatEntry {
        DocChatEntry(id: id, kind: .user(text: text, quote: quote))
    }

    static func agent(_ phase: DocAgentPhase, pagesRead: [Int]? = nil, proposesEdit: Bool = false,
                      id: UUID = UUID()) -> DocChatEntry {
        DocChatEntry(id: id, kind: .agent(phase: phase, pagesRead: pagesRead, proposesEdit: proposesEdit))
    }

    var isInFlight: Bool {
        guard case .agent(let phase, _, _) = kind else { return false }
        switch phase {
        case .working, .streaming: return true
        case .done, .failed: return false
        }
    }
}

// MARK: - Proposed edits (R9; Previews only until the backend sends them)

/// A mark the host proposes for the copy. Drawn as in-memory `PDFAnnotation`s on the
/// displayed document only; the viewer never writes a file (CONFLICTS C12).
enum DocEditMark: Hashable, Sendable {
    /// Highlight one passage on `page` (`quote` is searched; `passageID` is the host id).
    case highlight(page: Int, passageID: String, quote: String)
    /// A note placed at the top right of `page`.
    case note(page: Int, text: String)

    var page: Int {
        switch self {
        case .highlight(let page, _, _), .note(let page, _): return page
        }
    }
}

enum DocEditStatus: Hashable, Sendable {
    case pending
    /// The host saved the copy (`doc.edit_resolved status: saved`).
    case saved(copyName: String)
    /// Deny, or the host discarded it.
    case discarded
    /// The host couldn't save it (e.g. the original changed).
    case failed(String)
}

/// A proposed set of edits, raised by the host with its T0 approval card. The owner answers
/// the card; the host (never Swift) writes the copy next to the original.
struct DocEditProposal: Identifiable {
    let id: String
    let approval: ApprovalRequest
    let summary: String
    let marks: [DocEditMark]
    var status: DocEditStatus
    /// Answers the host's card (`tool.confirm`). Never writes anything itself.
    let respond: @MainActor (ApprovalDecision, _ ownerAuthenticated: Bool) -> Void
}

/// Before / After for a pending proposal.
enum DocEditCompare: String, Hashable, Sendable {
    case before, after
}

// MARK: - Selection

/// The owner's live text selection in the PDF, in the PDF pane's coordinates.
struct DocSelection: Equatable, Sendable {
    let page: Int
    let text: String
    /// Top-left of the first selected line, in the PDF pane (SwiftUI, top-left origin).
    let anchor: CGPoint
}
