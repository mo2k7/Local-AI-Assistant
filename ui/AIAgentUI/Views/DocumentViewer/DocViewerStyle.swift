//
//  DocViewerStyle.swift
//  AIAgentUI
//
//  Redesign (T09): copy deck, metrics and document-ink colours for the document viewer
//  (reference/DocViewer.anatomy.md / .copy.md, variant a). UI colours come from `Theme`.
//

import SwiftUI

// MARK: - Copy

enum DocViewerCopy {
    // Header
    static let makeNote = "Make a Note"
    static let openInPreview = "Open in Preview"
    static let done = "Done"
    static let readOnly = "read only"

    static func fileSubtitle(folder: String, pages: Int?, size: String?) -> String {
        var parts = [folder]
        if let pages { parts.append("\(pages) page\(pages == 1 ? "" : "s")") }
        if let size { parts.append(size) }
        parts.append(readOnly)
        return parts.joined(separator: " · ")
    }

    // Chat header
    static let askAboutPDF = "Ask about this PDF"
    static let askAboutDocument = "Ask about this document"
    static let askAboutPage = "Ask about this page"

    /// Right side of the chat header. Only R9 scope may say "Reads this file only".
    static func scopeLabel(_ scope: DocChatScope) -> String {
        switch scope {
        case .scopedToFile: return "Reads this file only"
        case .attachedFile: return "Attaches this file"
        case .webPage: return "Sends the page’s address"
        }
    }

    // Empty state
    static let emptyTitle = "What would you like to know?"

    static func emptyBody(_ scope: DocChatScope, isPDF: Bool) -> String {
        switch scope {
        case .scopedToFile:
            return "Answers point to the page and passage they come from. Select any text in the PDF to ask about it."
        case .attachedFile:
            let select = isPDF ? " Select any text in the PDF to ask about it." : ""
            return "Your question goes to the agent with this file attached. It can still use its other tools." + select
        case .webPage:
            return "Your question goes to the agent with this page’s address. It can still use its other tools."
        }
    }

    // Composer
    /// After Ask About This the owner types the question; nothing is sent for them (C30).
    static let askSelectedPlaceholder = "Ask about the selected passage…"
    static func askPlaceholder(_ name: String) -> String { "Ask about \(name)…" }
    static func userQuote(page: Int, text: String) -> String {
        "p. \(page) · “\(truncate(text, to: 160))”"
    }

    // Agent lines
    static func reading(_ pages: [Int]) -> String {
        "Reading page\(pages.count > 1 ? "s" : "") \(pages.map(String.init).joined(separator: ", "))…"
    }
    static func read(_ pages: [Int]) -> String {
        "Read page\(pages.count > 1 ? "s" : "") \(pages.map(String.init).joined(separator: ", "))"
    }
    static let thinking = "Thinking…"
    static func citeLabel(page: Int) -> String { "p. \(page)" }
    static func citeTip(page: Int) -> String { "Show on page \(page)" }
    static let sendFailed = "Couldn’t send this question. Check the connection and try again."
    static let noAnswer = "No answer came back."

    // Selection bar
    static let askAboutThis = "Ask About This"

    // Proposed edits
    static let pendingEditsNote = "Nothing is saved until you allow it."
    static let showingCopy = "Showing the annotated copy. The original PDF is unchanged."
    static let before = "Before"
    static let after = "After"
    static let proposedTag = "Proposed"
    static func savedResult(_ copyName: String) -> String { "Saved “\(copyName)” next to the original" }
    static let discardedResult = "Discarded. The PDF is unchanged."
    static func savedToast(_ copyName: String) -> String { "Saved \(copyName)" }

    // Toasts
    static let passageSaved = "Saved the passage to Notes"
    static let documentNoteSaved = "Saved a note about this file to Notes"
    static let openedInPreview = "Opened in Preview"

    // Suggestions (generic, production). The PHYS 210 questions are fixture data.
    struct Suggestion: Hashable, Sendable {
        let question: String
        let short: String
        let icon: IconKey
    }

    static let liveSuggestions: [Suggestion] = [
        Suggestion(question: "Summarize this document", short: "Summary", icon: .summary),
        Suggestion(question: "What are the main points?", short: "Main points", icon: .search),
        Suggestion(question: "List the dates and deadlines in it", short: "Dates", icon: .search),
    ]

    static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 3)) + "…"
    }
}

// MARK: - Metrics (anatomy, 1 px = 1 pt)

enum DocViewerMetrics {
    static let windowRadius: CGFloat = 12
    static let titleBarHeight: CGFloat = 52
    static let railWidth: CGFloat = 92
    static let thumbSize = CGSize(width: 52, height: 67)
    /// The "Proposed" FreeText tag on a proposed edit (T09 Deviation 9: square, not a pill).
    static let proposedTagSize = CGSize(width: 54, height: 16)
    static let chatWidth: CGFloat = 370
    static let chatHeaderHeight: CGFloat = 36
    static let editBarMinHeight: CGFloat = 38
    static let selectionBarOffset: CGFloat = 40
    static let toastBottom: CGFloat = 24
    static let toastHide: Duration = .milliseconds(2200)
    static let flashDuration: Double = 0.6
    static let scrollDuration: Double = 0.35
    /// The page link scrolls the passage to this distance below the pane's top edge.
    static let scrollTopInset: CGFloat = 90

    enum Fonts {
        static let title = Font.system(size: 14, weight: .semibold)
        static let subtitle = Font.system(size: 11.5, weight: .medium)
        static let badge = Font.system(size: 8, weight: .bold)
        static let thumbNumber = Font.system(size: 10.5, weight: .medium)
        static let chatTitle = Font.system(size: 12.5, weight: .semibold)
        static let chatScope = Font.system(size: 11, weight: .medium)
        static let emptyTitle = Font.system(size: 15, weight: .semibold)
        static let emptyBody = Font.system(size: 12.5, weight: .regular)
        static let suggestion = Font.system(size: 13, weight: .regular)
        static let message = Font.system(size: 13.5, weight: .regular)
        static let quote = Font.system(size: 12, weight: .regular).italic()
        static let toolLine = Font.system(size: 11.5, weight: .regular)
        static let cite = Font.system(size: 10.5, weight: .semibold)
        static let result = Font.system(size: 12, weight: .medium)
        static let chip = Font.system(size: 11.5, weight: .medium)
        static let quoteChip = Font.system(size: 11.5, weight: .regular).italic()
        static let referenceLabel = Font.system(size: 10.5, weight: .semibold)
        static let field = Font.system(size: 13.5, weight: .regular)
        static let editBar = Font.system(size: 12, weight: .medium)
        static let segment = Font.system(size: 11.5, weight: .semibold)
        static let selectionButton = Font.system(size: 12, weight: .semibold)
        static let toast = Font.system(size: 12.5, weight: .medium)
    }

    /// Ink on the white PDF page and the file badge. These are document colours from the
    /// anatomy (the page is paper, not UI chrome), so they don't follow light/dark.
    enum DocInk {
        static let pdfBadge = ThemeRGBA(hex: 0xE5484D)
        static let thumbRing = ThemeRGBA(0, 0, 0, 0.12)
        static let thumbShadow = ThemeRGBA(0, 0, 0, 0.15)
        /// Thumbnail lift `0 1px 3px rgba(0,0,0,.15)` (anatomy:48).
        static let thumbLift = ThemeShadow(y: 1, blur: 3, color: thumbShadow)
        /// Page shadow `0 1px 2px rgba(0,0,0,.12), 0 6px 18px rgba(0,0,0,.08)` (anatomy:102).
        static let pageShadowNear = ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.12))
        static let pageShadowFar = ThemeShadow(y: 6, blur: 18, color: ThemeRGBA(0, 0, 0, 0.08))
        static let paper = ThemeRGBA(255, 255, 255, 1)
        /// Active passage: rgba(0,122,255,.13) fill, 2 pt rgba(0,122,255,.35) ring.
        static let activeFill = ThemeRGBA(0, 122, 255, 0.13)
        static let activeRing = ThemeRGBA(0, 122, 255, 0.35)
        static let flashRing = ThemeRGBA(0, 122, 255, 0.45)
        /// Proposed edits: dashed rgba(201,140,0,.85), fill rgba(255,214,10,.25) → .5 saved.
        static let proposedStroke = ThemeRGBA(201, 140, 0, 0.85)
        static let proposedFill = ThemeRGBA(255, 214, 10, 0.25)
        static let savedFill = ThemeRGBA(255, 214, 10, 0.5)
        static let tagFill = ThemeRGBA(201, 140, 0, 0.16)
        static let tagInk = ThemeRGBA(hex: 0x7A5200)
        static let stickyPending = ThemeRGBA(255, 230, 128, 0.7)
        static let stickySaved = ThemeRGBA(hex: 0xFFE680)
        static let stickyBorder = ThemeRGBA(hex: 0xC98C00)
        static let stickyInk = ThemeRGBA(hex: 0x3A3000)
        static let thumbMark = ThemeRGBA(hex: 0xFFD60A)
    }
}
