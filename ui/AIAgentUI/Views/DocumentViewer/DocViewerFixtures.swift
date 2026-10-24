//
//  DocViewerFixtures.swift
//  AIAgentUI
//
//  Redesign (T09): PHYS 210 syllabus fixtures for Previews and tests ONLY (DEBUG). The
//  live viewer never reaches this file: `DocumentViewerModal(url:)` builds its document
//  from disk and its chat from `DocumentChatSession`.
//
//  `phys210()` typesets RedesignFixtures.phys210Syllabus (doc-data.js) into a real
//  six-page PDF in memory, in the prototype's page style, so Previews exercise the same
//  PDFKit path (PDFSelection search, annotations, thumbnails) as a real file.
//

#if DEBUG && os(macOS)
import AppKit
import PDFKit
import SwiftUI

enum DocViewerDemo: String, CaseIterable, Identifiable {
    // The prototype's demo switcher.
    case start, answer, select, quote, edit, saved
    // Transient and production states.
    case attached, reading, streaming, discarded, notFound, live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "Start"
        case .answer: return "Answer with Links"
        case .select: return "Text Selected"
        case .quote: return "Asked About a Passage"
        case .edit: return "Proposed Edit"
        case .saved: return "Saved Copy"
        case .reading: return "Reading Pages"
        case .streaming: return "Streaming Answer"
        case .discarded: return "Edit Denied"
        case .notFound: return "Not in the Document"
        case .live: return "Live (no page data)"
        case .attached: return "Passage Attached"
        }
    }
}

@MainActor
enum DocViewerFixtures {
    static let syllabus = RedesignFixtures.phys210Syllabus
    static let url = URL(fileURLWithPath: "/Users/mo/Documents/School/PHYS 210/Syllabus-PHYS210.pdf")
    static let copyName = "Syllabus-PHYS210 (annotated).pdf"
    static let subtitle = "\(syllabus.folder) · \(syllabus.pageCount) pages · \(syllabus.size) · read only"
    static let editSummary = "7 proposed changes: 6 highlights on page 4 and a note on page 1. Nothing is saved until you allow it."
    static let quoteQuestion = "What does this mean for me?"
    static let selectionText = "Late assignments lose 10% of their mark for each day late, up to three days."
    static let notFoundAnswer = "I couldn’t find that in this syllabus. It covers the schedule, grading, course policies and resources; ask about one of those."

    // MARK: Questions and answers

    static var suggestions: [DocViewerCopy.Suggestion] {
        let short = ["mid": ("Midterm", IconKey.search), "grade": ("Grading", .search),
                     "late": ("Late policy", .search), "annotate": ("Highlight deadlines", .hl)]
        return syllabus.questions.map { question in
            let (title, icon) = short[question.key] ?? (question.question, .search)
            return DocViewerCopy.Suggestion(question: question.question, short: title, icon: icon)
        }
    }

    static func question(_ key: String) -> RedesignFixtures.DocQuestion {
        syllabus.questions.first { $0.key == key }!
    }

    static func passage(_ id: String) -> (page: Int, passage: RedesignFixtures.DocPassage)? {
        for (index, page) in syllabus.pages.enumerated() {
            if let passage = page.first(where: { $0.id == id }) { return (index + 1, passage) }
        }
        return nil
    }

    static func quote(for passage: RedesignFixtures.DocPassage) -> String {
        switch passage.kind {
        case "row": return passage.text
        case "kv", "table": return passage.rows.first?.joined(separator: " ") ?? passage.text
        case "ul": return passage.items.first ?? passage.text
        default: return passage.text
        }
    }

    static func link(_ citation: DocCitation, number: Int) -> DocCitationLink {
        DocCitationLink(number: number, citation: citation, quote: passage(citation.passageID).map { quote(for: $0.passage) })
    }

    static func answer(_ parts: [RedesignFixtures.DocAnswerPart], pages: [Int]) -> DocCitedAnswer {
        var numbers: [String: Int] = [:]
        let segments: [DocAnswerSegment] = parts.map { part in
            switch part {
            case .text(let text): return .text(text)
            case .citation(let citation):
                let number = numbers[citation.passageID] ?? (numbers.count + 1)
                numbers[citation.passageID] = number
                return .cite(link(citation, number: number))
            }
        }
        return DocCitedAnswer(segments: segments, pagesRead: pages, answerFound: true)
    }

    static func exchange(_ key: String) -> [DocChatEntry] {
        let q = question(key)
        return [.user(q.question),
                .agent(.done(.cited(answer(q.answer, pages: q.pagesRead))), pagesRead: q.pagesRead,
                       proposesEdit: q.proposesEdit)]
    }

    static func firstCitation(_ key: String) -> DocCitationLink? {
        answer(question(key).answer, pages: question(key).pagesRead).citations.first
    }

    static var explainMiss: [DocChatEntry] {
        let text = syllabus.explanations["p5-miss"] ?? ""
        let missQuote = "If you miss Midterm 1 for an illness or emergency, tell the instructor within 48 hours. Its weight moves to the final exam."
        return [.user(quoteQuestion, quote: DocQuote(page: 5, text: missQuote)),
                .agent(.done(.cited(answer([.text(text), .citation(DocCitation(page: 5, passageID: "p5-miss"))],
                                           pages: [5]))), pagesRead: [5])]
    }

    // MARK: Proposed edit

    static var editMarks: [DocEditMark] {
        var marks: [DocEditMark] = syllabus.editPassageIDs.compactMap { id in
            guard let (page, passage) = passage(id) else { return nil }
            return .highlight(page: page, passageID: id, quote: quote(for: passage))
        }
        marks.append(.note(page: 1, text: syllabus.stickyNote))
        return marks
    }

    static let editApproval = ApprovalRequest(
        id: "approval-fixture-doc-copy", risk: .low, tool: "Files", icon: "folderPlus",
        title: "Save an annotated copy",
        sentence: "Save a copy of the syllabus with 6 deadlines highlighted and a note on page 1.",
        verbatim: "Highlight 6 lines on page 4\nAdd a note on page 1\nSave as ~/Documents/School/PHYS 210/Syllabus-PHYS210 (annotated).pdf",
        target: "~/Documents/School/PHYS 210",
        whatHappens: "A new PDF appears next to the original. The original isn’t changed.",
        undo: .canUndo("Delete the copy to undo."),
        permission: "granted folder access to ~/Documents",
        why: "You asked me to highlight the graded deadlines.",
        askedBy: "Document chat · Syllabus-PHYS210.pdf",
        deadline: nil, offersAlways: false, requiresOwnerAuth: false)

    // MARK: The PDF

    /// The syllabus as a real PDF (490 × 634 pt pages) plus each passage's rectangle.
    static func phys210() -> DocPDFController {
        let (document, rects) = SyllabusTypesetter.typeset(syllabus)
        let controller = DocPDFController(document: document)
        controller.passageRects = rects
        controller.fixedScale = 1
        return controller
    }

    static func document() -> DocViewerDocument {
        DocViewerDocument(fixtureURL: url, name: syllabus.name, subtitle: subtitle, pdf: phys210())
    }
}

// MARK: - Fixture host (Previews, snapshot tests)

@MainActor
final class DocViewerFixtureModel: ObservableObject {
    @Published var entries: [DocChatEntry] = []
    @Published var proposal: DocEditProposal?
    @Published var isBusy = false
    let document: DocViewerDocument
    let demo: DocViewerDemo
    private(set) var initialCitation: DocCitationLink?
    private(set) var initialQuote: DocQuote?

    init(demo: DocViewerDemo) {
        self.demo = demo
        document = DocViewerFixtures.document()
        let pdf = document.pdf!
        switch demo {
        case .start, .live:
            break
        case .attached:
            entries = DocViewerFixtures.exchange("grade")
            initialQuote = DocQuote(page: 5, text: DocViewerFixtures.selectionText)
            pdf.scrollTo(passageID: "p5-late", page: 5, quote: DocViewerFixtures.selectionText)
        case .answer:
            entries = DocViewerFixtures.exchange("mid")
            initialCitation = DocViewerFixtures.firstCitation("mid")
        case .select:
            entries = DocViewerFixtures.exchange("grade")
            pdf.select(DocViewerFixtures.selectionText, onPage: 5)
            pdf.scrollTo(passageID: "p5-late", page: 5, quote: DocViewerFixtures.selectionText)
            if let rect = pdf.passageRects["p5-late"] {
                let point = DocStaticGeometry(controller: pdf, paneWidth: 638).point(for: rect.rect, onPage: 5)
                pdf.simulateSelection(DocSelection(page: 5, text: DocViewerFixtures.selectionText,
                                                   anchor: CGPoint(x: point.x + 20, y: point.y)))
            }
        case .quote:
            entries = DocViewerFixtures.explainMiss
            initialCitation = DocViewerFixtures.link(DocCitation(page: 5, passageID: "p5-miss"), number: 1)
        case .edit, .saved, .discarded:
            entries = DocViewerFixtures.exchange("annotate")
            proposal = makeProposal(status: demo == .edit ? .pending
                                    : demo == .saved ? .saved(copyName: DocViewerFixtures.copyName) : .discarded)
            if demo != .discarded {
                pdf.showProposal(DocViewerFixtures.editMarks, as: demo == .edit ? .pending : .saved)
                pdf.scrollTo(passageID: "p4-a1", page: 4, quote: nil)
            }
        case .reading:
            let q = DocViewerFixtures.question("mid")
            entries = [.user(q.question), .agent(.working(label: DocViewerCopy.thinking), pagesRead: q.pagesRead)]
            isBusy = true
        case .streaming:
            let q = DocViewerFixtures.question("late")
            let text = DocViewerFixtures.answer(q.answer, pages: q.pagesRead).plainText
            entries = [.user(q.question), .agent(.streaming(String(text.prefix(70))), pagesRead: q.pagesRead)]
            isBusy = true
        case .notFound:
            entries = [.user("Is there a field trip?"),
                       .agent(.done(.cited(DocCitedAnswer(segments: [.text(DocViewerFixtures.notFoundAnswer)],
                                                          pagesRead: [1, 2, 3, 4, 5, 6], answerFound: false))),
                              pagesRead: [1, 2, 3, 4, 5, 6])]
        }
        // Applied here as well as on appear, so snapshots (no onAppear) match Previews.
        if let initialCitation { pdf.reveal(initialCitation, reduceMotion: true) }
    }

    var scope: DocChatScope { demo == .live ? .attachedFile : .scopedToFile }
    var suggestions: [DocViewerCopy.Suggestion] {
        demo == .live ? DocViewerCopy.liveSuggestions : DocViewerFixtures.suggestions
    }

    private func makeProposal(status: DocEditStatus) -> DocEditProposal {
        DocEditProposal(id: "edit-fixture", approval: DocViewerFixtures.editApproval,
                        summary: DocViewerFixtures.editSummary, marks: DocViewerFixtures.editMarks,
                        status: status) { [weak self] decision, _ in
            // Fixture stand-in for the host's `doc.edit_resolved`. Nothing is written.
            switch decision {
            case .allowOnce, .alwaysAllow: self?.proposal?.status = .saved(copyName: DocViewerFixtures.copyName)
            case .deny, .timedOut: self?.proposal?.status = .discarded
            }
        }
    }

    /// The prototype's canned answers, shown after a short "Reading pages…" line.
    func ask(_ question: String, quote: DocQuote?) {
        guard !isBusy else { return }
        let lower = question.lowercased()
        let key: String? = quote != nil ? nil
            : ["highlight", "annotat", "deadline", "mark"].contains(where: lower.contains) ? "annotate"
            : ["midterm", "exam"].contains(where: lower.contains) ? "mid"
            : ["grade", "weight", "worth", "calculat"].contains(where: lower.contains) ? "grade"
            : ["late", "extension"].contains(where: lower.contains) ? "late" : nil
        let body: DocCitedAnswer
        if let quote {
            let pid = DocViewerFixtures.syllabus.pages[quote.page - 1].first { quote.text.hasPrefix(String($0.text.prefix(20))) }?.id
            let text = pid.flatMap { DocViewerFixtures.syllabus.explanations[$0] }
                ?? "That passage is on page \(quote.page). In short, it’s part of the syllabus’s rules for this course; ask something more specific and I’ll answer from the rest of the document."
            body = DocViewerFixtures.answer([.text(text)] + (pid.map { [.citation(DocCitation(page: quote.page, passageID: $0))] } ?? []),
                                            pages: [quote.page])
        } else if let key {
            let q = DocViewerFixtures.question(key)
            body = DocViewerFixtures.answer(q.answer, pages: q.pagesRead)
        } else {
            body = DocCitedAnswer(segments: [.text(DocViewerFixtures.notFoundAnswer)], pagesRead: [1, 2, 3, 4, 5, 6],
                                  answerFound: false)
        }
        let agent = DocChatEntry.agent(.working(label: DocViewerCopy.thinking), pagesRead: body.pagesRead,
                                       proposesEdit: key == "annotate")
        entries.append(.user(question, quote: quote))
        entries.append(agent)
        isBusy = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, let index = self.entries.firstIndex(where: { $0.id == agent.id }) else { return }
            self.entries[index].kind = .agent(phase: .done(.cited(body)), pagesRead: body.pagesRead,
                                              proposesEdit: key == "annotate")
            self.isBusy = false
            if key == "annotate" { self.proposal = self.makeProposal(status: .pending) }
        }
    }
}

struct DocViewerFixtureView: View {
    @StateObject private var model: DocViewerFixtureModel

    init(demo: DocViewerDemo) {
        _model = StateObject(wrappedValue: DocViewerFixtureModel(demo: demo))
    }

    var body: some View {
        DocViewerLayout(
            document: model.document, entries: model.entries, scope: model.scope, isBusy: model.isBusy,
            suggestions: model.suggestions, proposal: $model.proposal,
            actions: DocViewerActions(
                ask: { model.ask($0, quote: $1) },
                notePassage: { _, done in done(DocViewerCopy.passageSaved) },
                noteDocument: { done in done(DocViewerCopy.documentNoteSaved) },
                openInPreview: { done in done(DocViewerCopy.openedInPreview) },
                dismiss: {}),
            initialCitation: model.initialCitation, initialQuote: model.initialQuote)
        .frame(width: 1100, height: 720)
        .clipShape(RoundedRectangle(cornerRadius: DocViewerMetrics.windowRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DocViewerMetrics.windowRadius, style: .continuous)
            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.base)
    }
}

// MARK: - Typesetting

/// Lays the syllabus out like the prototype page (490 pt wide, padding 44 46 40, Charter).
@MainActor
enum SyllabusTypesetter {
    static let pageSize = CGSize(width: 490, height: 634)
    static let padding = (top: CGFloat(44), side: CGFloat(46), bottom: CGFloat(40))
    static let ink = ThemeRGBA(hex: 0x1D1D1F).platformColor
    static let grey = ThemeRGBA(hex: 0x555555).platformColor
    static let footerInk = ThemeRGBA(hex: 0x8A8A8E).platformColor
    static let rule = ThemeRGBA(hex: 0xCCCCCC).platformColor

    static func serif(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "Charter-Bold" : "Charter-Roman", size: size)
            ?? NSFont(name: bold ? "Georgia-Bold" : "Georgia", size: size)
            ?? .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static func attributed(_ text: String, font: NSFont, lineHeight: CGFloat, color: NSColor = ink,
                           kern: CGFloat = 0, alignment: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.alignment = alignment
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style, .kern: kern,
        ])
    }

    static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    static func typeset(_ fixture: RedesignFixtures.DocFixture) -> (PDFDocument, [String: (page: Int, rect: CGRect)]) {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            return (PDFDocument(), [:])
        }
        var rects: [String: (page: Int, rect: CGRect)] = [:]
        let previous = NSGraphicsContext.current
        for (index, passages) in fixture.pages.enumerated() {
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            var y = padding.top
            for (blockIndex, passage) in passages.enumerated() {
                if blockIndex > 0 { y += 10 }
                let top = y
                y = draw(passage, at: y, context: context,
                         reservesTag: fixture.editPassageIDs.contains(passage.id))
                let rect = CGRect(x: padding.side - 4, y: top - 2,
                                  width: pageSize.width - padding.side * 2 + 8, height: y - top + 4)
                // Page space (bottom-left origin).
                rects[passage.id] = (index + 1, CGRect(x: rect.minX, y: pageSize.height - rect.maxY,
                                                       width: rect.width, height: rect.height))
            }
            let footer = attributed("PHYS 210 · Fall 2026 · \(index + 1)", font: .systemFont(ofSize: 9.5),
                                    lineHeight: 9.5, color: footerInk, alignment: .center)
            footer.draw(with: CGRect(x: 0, y: pageSize.height - padding.bottom - 9.5, width: pageSize.width, height: 12),
                        options: [.usesLineFragmentOrigin])
            context.restoreGState()
            context.endPDFPage()
        }
        NSGraphicsContext.current = previous
        context.closePDF()
        return (PDFDocument(data: data as Data) ?? PDFDocument(), rects)
    }

    /// Draws one block with its top at `y`; returns its bottom. A row that can carry the
    /// "Proposed" tag keeps the tag's `auto` column free (`88px 1fr auto; gap 10px`,
    /// anatomy:160), so the tag never lands on its text.
    private static func draw(_ passage: RedesignFixtures.DocPassage, at top: CGFloat, context: CGContext,
                             reservesTag: Bool = false) -> CGFloat {
        let x = padding.side
        let width = pageSize.width - padding.side * 2
        var y = top
        func put(_ text: NSAttributedString, _ x: CGFloat, _ width: CGFloat, _ y: CGFloat) -> CGFloat {
            let height = height(text, width: width)
            text.draw(with: CGRect(x: x, y: y, width: width, height: height), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return height
        }
        switch passage.kind {
        case "title":
            y += put(attributed(passage.text, font: serif(22, bold: true), lineHeight: 26.4, kern: -0.3), x, width, y)
        case "sub":
            y += put(attributed(passage.text, font: serif(12), lineHeight: 16.8, color: grey), x, width, y)
        case "h":
            y += 6
            y += put(attributed(passage.text, font: .systemFont(ofSize: 13, weight: .bold), lineHeight: 16.9, kern: 0.2),
                     x, width, y)
        case "p":
            y += put(attributed(passage.text, font: serif(12), lineHeight: 18.6), x, width, y)
        case "ul":
            for (index, item) in passage.items.enumerated() {
                if index > 0 { y += 4 }
                _ = put(attributed("•", font: serif(12), lineHeight: 18), x, 12, y)
                y += put(attributed(item, font: serif(12), lineHeight: 18), x + 12, width - 12, y)
            }
        case "kv":
            y += 6
            for (index, row) in passage.rows.enumerated() {
                if index > 0 { y += 4 }
                let key = put(attributed(row[0], font: serif(11.5, bold: true), lineHeight: 16.7), x, 92, y)
                let value = put(attributed(row[1], font: serif(11.5), lineHeight: 16.7), x + 102, width - 102, y)
                y += max(key, value)
            }
        case "table":
            let gap: CGFloat = 8
            let available = width - gap * 2
            let widths = [1.2, 0.6, 1.6].map { available * $0 / 3.4 }
            context.setFillColor(ink.cgColor)
            context.fill(CGRect(x: x, y: y, width: width, height: 1))
            y += 1
            for (index, row) in passage.rows.enumerated() {
                if index > 0 {
                    context.setFillColor(rule.cgColor)
                    context.fill(CGRect(x: x, y: y, width: width, height: 0.5))
                    y += 0.5
                }
                y += 4
                var cx = x
                var rowHeight: CGFloat = 0
                for (column, cell) in row.enumerated() {
                    let font = serif(11.5, bold: index == 0)
                    rowHeight = max(rowHeight, put(attributed(cell, font: font, lineHeight: 16.1), cx, widths[column], y))
                    cx += widths[column] + gap
                }
                y += rowHeight + 4
            }
            context.setFillColor(ink.cgColor)
            context.fill(CGRect(x: x, y: y, width: width, height: 1))
            y += 1
        case "row":
            y += 1
            let when = put(attributed(passage.when, font: serif(11.5, bold: true), lineHeight: 16.7), x, 88, y)
            let tagColumn = reservesTag ? 10 + DocViewerMetrics.proposedTagSize.width : 0
            let what = put(attributed(passage.text, font: serif(11.5), lineHeight: 16.7), x + 98,
                           width - 98 - tagColumn, y)
            y += max(when, what) + 1
        default:
            y += put(attributed(passage.text, font: serif(12), lineHeight: 18.6), x, width, y)
        }
        return y
    }
}
#endif
