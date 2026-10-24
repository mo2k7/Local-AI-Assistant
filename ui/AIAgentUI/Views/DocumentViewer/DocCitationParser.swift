//
//  DocCitationParser.swift
//  AIAgentUI
//
//  Redesign (T09): turns the host's structured citation data (BACKEND.md R9, `result.doc`)
//  into page links. It accepts ONLY that structured payload, checked against the open
//  document. Page references written in the model's prose ("see p. 4") are never turned
//  into links: the model is untrusted, and only host-verified citations may link.
//
//  STUB(T09): nothing sends `result.doc` yet — BACKEND.md R9. The live chat therefore
//  never shows page links or "Read pages …"; this parser is exercised by tests and
//  Previews until the backend ships R9.
//

import Foundation

enum DocCitationParser {

    /// R9 `result.doc`.
    struct Payload: Decodable, Equatable {
        let path: String
        let pagesRead: [Int]
        let citations: [Citation]
        let droppedCitations: Int?
        let answerFound: Bool
        let pageKind: String?

        enum CodingKeys: String, CodingKey {
            case path
            case pagesRead = "pages_read"
            case citations
            case droppedCitations = "dropped_citations"
            case answerFound = "answer_found"
            case pageKind = "page_kind"
        }
    }

    struct Citation: Decodable, Equatable {
        let n: Int
        let page: Int
        let passageID: String
        let quote: String

        enum CodingKeys: String, CodingKey {
            case n, page, quote
            case passageID = "passage_id"
        }
    }

    static let maxQuoteLength = 2_000
    static let maxCitations = 200
    static let maxPages = 10_000

    /// Parses `docJSON` (the `doc` object) and the final answer text, where the host has
    /// replaced each verified citation with `[n]`. Returns nil when the payload is missing,
    /// malformed, or about another file. Citations that fail a check are dropped and their
    /// markers removed; a bracketed number with no citation stays plain text.
    static func parse(answerText: String, docJSON: Data, documentURL: URL, pageCount: Int) -> DocCitedAnswer? {
        guard pageCount > 0, pageCount <= maxPages,
              let payload = try? JSONDecoder().decode(Payload.self, from: docJSON) else { return nil }
        guard samePath(payload.path, documentURL) else { return nil }
        let validPages = 1...pageCount
        guard payload.pagesRead.allSatisfy(validPages.contains) else { return nil }
        let pagesRead = Array(Set(payload.pagesRead)).sorted()
        guard payload.citations.count <= maxCitations else { return nil }

        var accepted: [Int: DocCitationLink] = [:]
        var rejected = Set<Int>()
        for citation in payload.citations {
            if accepted[citation.n] != nil || rejected.contains(citation.n) {
                // Duplicate numbers are ambiguous: trust neither.
                accepted[citation.n] = nil
                rejected.insert(citation.n)
                continue
            }
            if isValid(citation, validPages: validPages, pagesRead: Set(pagesRead)) {
                accepted[citation.n] = DocCitationLink(
                    number: citation.n,
                    citation: DocCitation(page: citation.page, passageID: citation.passageID),
                    quote: citation.quote)
            } else {
                rejected.insert(citation.n)
            }
        }

        let segments = segments(of: answerText, accepted: accepted, rejected: rejected)
        return DocCitedAnswer(segments: segments, pagesRead: pagesRead, answerFound: payload.answerFound)
    }

    static func isValid(_ citation: Citation, validPages: ClosedRange<Int>, pagesRead: Set<Int>) -> Bool {
        guard (1...999).contains(citation.n), validPages.contains(citation.page),
              pagesRead.contains(citation.page) else { return false }
        let quote = citation.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, citation.quote.count <= maxQuoteLength else { return false }
        return passageIDMatches(citation.passageID, page: citation.page)
    }

    /// `p<page>-<12 lowercase hex>` (R9: "p<page>-" + sha256(normalised quote)[:12]).
    static func passageIDMatches(_ id: String, page: Int) -> Bool {
        let prefix = "p\(page)-"
        guard id.hasPrefix(prefix) else { return false }
        let hex = id.dropFirst(prefix.count)
        return hex.count == 12 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func segments(of text: String, accepted: [Int: DocCitationLink],
                         rejected: Set<Int>) -> [DocAnswerSegment] {
        var result: [DocAnswerSegment] = []
        var buffer = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "[", let close = text[index...].firstIndex(of: "]") {
                let inner = text[text.index(after: index)..<close]
                if (1...3).contains(inner.count), inner.allSatisfy(\.isASCII), inner.allSatisfy(\.isNumber),
                   let number = Int(inner) {
                    if let link = accepted[number] {
                        if !buffer.isEmpty { result.append(.text(buffer)); buffer = "" }
                        result.append(.cite(link))
                        index = text.index(after: close)
                        continue
                    }
                    if rejected.contains(number) {
                        index = text.index(after: close)
                        continue
                    }
                }
            }
            buffer.append(text[index])
            index = text.index(after: index)
        }
        if !buffer.isEmpty { result.append(.text(buffer)) }
        return result
    }

    private static func samePath(_ path: String, _ url: URL) -> Bool {
        guard url.isFileURL, path.hasPrefix("/") else { return false }
        let lhs = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        let rhs = url.standardizedFileURL.resolvingSymlinksInPath().path
        return lhs == rhs
    }
}
