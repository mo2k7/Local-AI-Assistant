//
//  NotesDrawerModel.swift
//  AIAgentUI
//
//  Redesign T08 (Notes 1b, List and reader side by side): everything the drawer
//  shows that can be computed without a view. Pure and tested
//  (`ui/Tests/AIAgentUITests/Redesign/T08`).
//
//  Source: reference/NotesPanel.logic.md (TYPES, preview0, match, sections, tags,
//  countLabel) and the live `Note` model (State/Note.swift).
//

import Foundation

// MARK: - Kind

/// The eight note types the agent makes (`manage_notes` `note_type`), plus `.note`
/// for notes without a type (the session pad and tabs the owner writes).
enum NoteKind: String, CaseIterable, Sendable {
    case summary, points, study, table, timeline, formula, flash, cheat, note

    /// The kind stored in `NoteItem.kind` (the prototype's type keys).
    init(kind: String) {
        self = NoteKind(rawValue: kind) ?? .note
    }

    /// The backend's `note_type` (schemas/manage_notes.json) → kind.
    static func fromBackend(_ type: String?) -> NoteKind {
        switch type?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "summary": return .summary
        case "key_points": return .points
        case "study_guide": return .study
        case "comparison_table": return .table
        case "timeline": return .timeline
        case "formula_sheet": return .formula
        case "flashcards": return .flash
        case "cheat_sheet": return .cheat
        default: return .note
        }
    }

    /// Type chip and row subtitle label (logic `TYPES`). `.note` is the app's own label.
    var label: String {
        switch self {
        case .summary: return "Summary"
        case .points: return "Key Points"
        case .study: return "Study Guide"
        case .table: return "Comparison"
        case .timeline: return "Timeline"
        case .formula: return "Formula Sheet"
        case .flash: return "Flashcards"
        case .cheat: return "Cheat Sheet"
        case .note: return "Note"
        }
    }

    var icon: IconKey {
        switch self {
        case .summary: return .summary
        case .points: return .points
        case .study: return .study
        case .table: return .table
        case .timeline: return .timeline
        case .formula: return .formula
        case .flash: return .flash
        case .cheat: return .cheat
        case .note: return .note
        }
    }

    /// The tile colour token (logic `TYPES[t][1]`).
    enum Tone: Sendable, Equatable {
        case accent, success, info, warning, toolCall, neutral
    }

    var tone: Tone {
        switch self {
        case .summary, .points: return .accent
        case .study, .flash: return .success
        case .table: return .info
        case .timeline: return .warning
        case .formula: return .toolCall
        case .cheat, .note: return .neutral
        }
    }
}

// MARK: - Dates

enum NotesDateLabel {
    /// Row and reader date: "Today", "Yesterday", "Oct 20", or "Oct 20, 2025" in another year.
    static func short(_ date: Date, now: Date, calendar: Calendar = .current,
                      locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdyyyy")
        return formatter.string(from: date)
    }

    /// "In 8 days" (copy deck); "Today" and "In 1 day" for the near cases.
    static func countdown(to date: Date, now: Date, calendar: Calendar = .current) -> String? {
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: date)
        guard let days = calendar.dateComponents([.day], from: start, to: end).day, days >= 0 else { return nil }
        if days == 0 { return "Today" }
        return days == 1 ? "In 1 day" : "In \(days) days"
    }
}

// MARK: - Timeline

/// One timeline row. `NoteBlock.keyValue` rows of a `.timeline` note are
/// `[date, event, state]` (T01 fixture convention); state is `past`, `next`, `key` or "".
struct NoteTimelineEntry: Hashable, Sendable {
    enum State: String, Sendable { case past, next, key, upcoming = "" }

    let when: String
    let what: String
    let state: State
    /// "In 8 days" on the next date and the first key date ahead, when the date is known.
    let tag: String?
}

enum NoteTimeline {
    /// Builds the rows the reader draws. Tags need a date the app can read; a
    /// row whose date can't be read gets no tag.
    static func entries(rows: [[String]], now: Date, calendar: Calendar = .current) -> [NoteTimelineEntry] {
        var keyTagged = false
        return rows.map { row in
            let when = row.first ?? ""
            let what = row.count > 1 ? row[1] : ""
            let state = NoteTimelineEntry.State(rawValue: row.count > 2 ? row[2] : "") ?? .upcoming
            var tag: String?
            let parsed = parseDate(when, now: now, calendar: calendar)
            switch state {
            case .next:
                tag = parsed.flatMap { NotesDateLabel.countdown(to: $0, now: now, calendar: calendar) }
            case .key where !keyTagged:
                if let parsed, parsed >= calendar.startOfDay(for: now) {
                    tag = NotesDateLabel.countdown(to: parsed, now: now, calendar: calendar)
                    keyTagged = tag != nil
                }
            default:
                break
            }
            return NoteTimelineEntry(when: when, what: what, state: state, tag: tag)
        }
    }

    private static let formats = ["MMM d", "MMMM d", "MMM d, yyyy", "MMMM d, yyyy", "yyyy-MM-dd", "d MMM", "d MMMM", "d MMM yyyy"]

    /// Reads "Oct 30", "October 30", "Oct 30, 2026", "2026-10-30" or "30 Oct".
    /// A date without a year takes the year that puts it within six months of `now`.
    static func parseDate(_ text: String, now: Date, calendar: Calendar = .current) -> Date? {
        let cleaned = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.rangeOfCharacter(from: .decimalDigits) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        for format in formats {
            formatter.dateFormat = format
            guard let date = formatter.date(from: cleaned) else { continue }
            if format.contains("yyyy") { return date }
            var parts = calendar.dateComponents([.month, .day], from: date)
            parts.year = calendar.component(.year, from: now)
            guard var resolved = calendar.date(from: parts) else { return nil }
            let halfYear: TimeInterval = 183 * 86_400
            if resolved < now.addingTimeInterval(-halfYear),
               let next = calendar.date(byAdding: .year, value: 1, to: resolved) {
                resolved = next
            } else if resolved > now.addingTimeInterval(halfYear),
                      let previous = calendar.date(byAdding: .year, value: -1, to: resolved) {
                resolved = previous
            }
            return resolved
        }
        return nil
    }
}

// MARK: - List, search and tags

struct NotesDrawerSection: Identifiable, Hashable {
    enum Kind: Hashable { case pinned, group(String) }

    let kind: Kind
    let notes: [NoteItem]

    var id: String {
        switch kind {
        case .pinned: return "pinned"
        case .group(let name): return "group:\(name)"
        }
    }

    var label: String {
        switch kind {
        case .pinned: return "Pinned"
        case .group(let name): return name
        }
    }

    var icon: IconKey {
        switch kind {
        case .pinned: return .pin
        case .group: return .folder
        }
    }
}

enum NotesDrawerFilter {
    /// Tag chips after "All" (variant b shows nine).
    static let tagLimit = 9

    /// Logic `match`: the tag must be on the note; the query is matched against
    /// title, group, tags and the preview text, case-insensitively.
    static func matches(_ note: NoteItem, query: String, tag: String?) -> Bool {
        if let tag, !note.tags.contains(tag) { return false }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return note.title.lowercased().contains(q)
            || note.group.lowercased().contains(q)
            || note.tags.contains { $0.lowercased().contains(q) }
            || previewText(note).lowercased().contains(q)
    }

    /// Pinned first, then one section per group in `groups` order (groups not
    /// listed follow in the order they first appear). Empty sections are dropped.
    static func sections(_ notes: [NoteItem], groups: [String] = [], query: String, tag: String?) -> [NotesDrawerSection] {
        let shown = notes.filter { matches($0, query: query, tag: tag) }
        var result: [NotesDrawerSection] = []
        let pinned = shown.filter(\.pinned)
        if !pinned.isEmpty { result.append(NotesDrawerSection(kind: .pinned, notes: pinned)) }
        var order = groups
        for note in notes where !order.contains(note.group) { order.append(note.group) }
        for group in order {
            let items = shown.filter { !$0.pinned && $0.group == group }
            if !items.isEmpty { result.append(NotesDrawerSection(kind: .group(group), notes: items)) }
        }
        return result
    }

    /// The most used tags, most first; ties keep the order tags first appear in.
    static func topTags(_ notes: [NoteItem], limit: Int = tagLimit) -> [String] {
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for note in notes {
            for tag in note.tags {
                counts[tag, default: 0] += 1
                if firstSeen[tag] == nil { firstSeen[tag] = firstSeen.count }
            }
        }
        let sorted = counts.keys.sorted { lhs, rhs in
            let l = counts[lhs] ?? 0, r = counts[rhs] ?? 0
            if l != r { return l > r }
            return (firstSeen[lhs] ?? 0) < (firstSeen[rhs] ?? 0)
        }
        return Array(sorted.prefix(limit))
    }

    /// Header count: "8", or "3 of 8" while a search or tag hides some.
    static func countLabel(shown: Int, total: Int) -> String {
        shown == total ? "\(total)" : "\(shown) of \(total)"
    }

    /// Logic `preview0`: the text search also looks at (and a row preview would show).
    static func previewText(_ note: NoteItem) -> String {
        let kind = NoteKind(kind: note.kind)
        var out: [String] = []
        for block in note.blocks {
            switch block {
            case .flashcards(let cards):
                if kind == .flash, let first = cards.first {
                    return "\(cards.count) cards. \(first.front)"
                }
                out.append(cards.prefix(2).map(\.front).joined(separator: " · "))
            case .paragraph(let text):
                out.append(text)
            case .quote(let text, _):
                out.append(text)
            case .bullets(let items):
                out.append(items.prefix(2).joined(separator: " · "))
            case .checklist(let items):
                out.append(items.prefix(2).map(\.text).joined(separator: " · "))
            case .table(let rows):
                out.append(rows.dropFirst().compactMap(\.first).joined(separator: ", "))
            case .keyValue(let rows):
                switch kind {
                case .formula:
                    out.append(rows.prefix(3).compactMap { $0.count > 1 ? $0[1] : nil }.joined(separator: "   "))
                case .timeline:
                    out.append(rows.filter { ($0.count > 2 ? $0[2] : "") != "past" }.prefix(2)
                        .map { $0.prefix(2).joined(separator: " ") }.joined(separator: " · "))
                default:
                    out.append(rows.prefix(3).compactMap(\.first).joined(separator: "  "))
                }
            case .heading:
                break
            }
        }
        return String(out.joined(separator: " ").prefix(220))
    }
}

// MARK: - Live note → NoteItem

/// Converts the live `Note` (backend SQLite through `notes.*`) to the redesign's
/// `NoteItem`. Kind and tags come from the existing `<!-- note-type: -->` and
/// `<!-- tags: -->` comments; blocks are parsed from the markdown.
enum NoteItemMapper {
    /// STUB(T08): BACKEND.md R11 — notes have no group (course / project) field, so every
    /// note sits in one "Notes" group under Pinned until `group` ships on `notes.list`.
    static let liveGroup = "Notes"

    static func item(from note: Note, now: Date = Date(), calendar: Calendar = .current) -> NoteItem {
        let kind = NoteKind.fromBackend(note.noteType)
        let title = note.displayTitle
        let body = strippingLeadingTitle(note.displayContent, title: title)
        return NoteItem(
            id: note.id,
            title: title,
            kind: kind.rawValue,
            group: liveGroup,
            tags: note.tags,
            pinned: note.isPinned,
            // STUB(T08): BACKEND.md R11 — no `from_task_id` yet, so the "From:" link stays hidden.
            fromTaskID: nil,
            blocks: NoteBlockMapper.blocks(markdown: body, kind: kind, now: now, calendar: calendar),
            updated: note.updatedAt
        )
    }

    /// Agent-made tabs start with "## <title>" (manage_notes `_compose_tab_content`);
    /// the reader already shows the title, so that first heading is dropped.
    static func strippingLeadingTitle(_ content: String, title: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstLine = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
        else { return trimmed }
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("#") else { return trimmed }
        let heading = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        guard !heading.isEmpty, heading.caseInsensitiveCompare(title.trimmingCharacters(in: .whitespaces)) == .orderedSame
        else { return trimmed }
        return String(trimmed.dropFirst(firstLine.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Markdown → `NoteBlock`s. The contract has eight cases; markdown the contract
/// can't name keeps its source in a paragraph, which the reader draws as markdown:
/// code fences (```), images (`![alt](ref)`), and numbered lists as bullets that
/// start with "1. ".
enum NoteBlockMapper {
    static func blocks(markdown: String, kind: NoteKind, now: Date, calendar: Calendar = .current) -> [NoteBlock] {
        if kind == .flash {
            let cards = FlashcardParser.parse(markdown)
            if !cards.isEmpty {
                return [.flashcards(cards.map { NoteFlashcard(front: $0.question, back: $0.answer) })]
            }
        }
        var out: [NoteBlock] = []
        for block in NoteMarkdownParser.parse(markdown) {
            switch block.kind {
            case .heading(_, let text):
                out.append(.heading(text))
            case .paragraph(let text):
                out.append(.paragraph(text))
            case .bullet(let items):
                out.append(bulletBlock(items, kind: kind, now: now, calendar: calendar))
            case .numbered(let items):
                out.append(.bullets(items.enumerated().map { "\($0.offset + 1). \($0.element)" }))
            case .quote(let text):
                out.append(.quote(text, source: ""))
            case .code(let code):
                out.append(.paragraph("```\n\(code)\n```"))
            case .table(let headers, let rows):
                out.append(tableBlock(headers: headers, rows: rows, kind: kind, now: now, calendar: calendar))
            case .image(let alt, let ref):
                out.append(.paragraph("![\(alt)](\(ref))"))
            }
        }
        if kind == .study {
            // Study guides written as **Q:** / **A:** pairs keep the old Study mode as a deck.
            let cards = FlashcardParser.parse(markdown)
            if cards.count >= 2 {
                out.append(.flashcards(cards.map { NoteFlashcard(front: $0.question, back: $0.answer) }))
            }
        }
        return out
    }

    // MARK: Bullets

    static func bulletBlock(_ items: [String], kind: NoteKind, now: Date, calendar: Calendar) -> NoteBlock {
        if let checklist = checklistItems(items) { return .checklist(checklist) }
        switch kind {
        case .timeline:
            if let rows = timelineRows(fromBullets: items, now: now, calendar: calendar) { return .keyValue(rows) }
        case .formula:
            if let rows = pairs(items, pattern: formulaPattern) { return .keyValue(rows.map { [$0.0, $0.1, ""] }) }
        case .cheat:
            if let rows = pairs(items, pattern: cheatPattern) { return .keyValue(rows.map { [$0.0, $0.1] }) }
        default:
            break
        }
        return .bullets(items)
    }

    /// "- [ ] text" / "- [x] text"; every item must be a box.
    static func checklistItems(_ items: [String]) -> [NoteChecklistItem]? {
        var result: [NoteChecklistItem] = []
        for item in items {
            let lower = item.lowercased()
            guard lower.hasPrefix("[ ]") || lower.hasPrefix("[x]") else { return nil }
            let text = item.dropFirst(3).trimmingCharacters(in: .whitespaces)
            result.append(NoteChecklistItem(text: text, done: lower.hasPrefix("[x]")))
        }
        return result.isEmpty ? nil : result
    }

    // "**Name**: `expr`", "Name — expr"
    private static let formulaPattern = try? NSRegularExpression(
        pattern: #"^\*{0,2}([^*:—–]{1,60}?)\*{0,2}\s*(?::|—|–)\s+(.+)$"#)
    // "`git status -s` — Short status"
    private static let cheatPattern = try? NSRegularExpression(
        pattern: #"^`([^`]+)`\s*(?::|—|–|-)\s*(.+)$"#)
    // "**Oct 30** — Last day", "Oct 30: Last day", "2026-10-30 - Last day"
    private static let timelinePattern = try? NSRegularExpression(
        pattern: #"^\*{0,2}([A-Za-z0-9 ,.-]{2,24}?)\*{0,2}\s*(?::|—|–|\s-)\s*(.+)$"#)

    private static func pairs(_ items: [String], pattern: NSRegularExpression?) -> [(String, String)]? {
        guard let pattern, !items.isEmpty else { return nil }
        var rows: [(String, String)] = []
        for item in items {
            let ns = item as NSString
            guard let match = pattern.firstMatch(in: item, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges == 3 else { return nil }
            rows.append((plain(ns.substring(with: match.range(at: 1))), plain(ns.substring(with: match.range(at: 2)))))
        }
        return rows
    }

    static func timelineRows(fromBullets items: [String], now: Date, calendar: Calendar) -> [[String]]? {
        guard let pattern = timelinePattern, !items.isEmpty else { return nil }
        var raw: [(when: String, what: String, bold: Bool, date: Date?)] = []
        for item in items {
            let ns = item as NSString
            guard let match = pattern.firstMatch(in: item, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges == 3 else { return nil }
            let when = plain(ns.substring(with: match.range(at: 1)))
            let whatRaw = ns.substring(with: match.range(at: 2))
            guard let date = NoteTimeline.parseDate(when, now: now, calendar: calendar) else { return nil }
            raw.append((when, plain(whatRaw), whatRaw.contains("**"), date))
        }
        return states(for: raw, now: now, calendar: calendar)
    }

    private static func states(for raw: [(when: String, what: String, bold: Bool, date: Date?)],
                               now: Date, calendar: Calendar) -> [[String]] {
        let today = calendar.startOfDay(for: now)
        let nextIndex = raw.indices
            .filter { raw[$0].date.map { $0 >= today } ?? false }
            .min { (raw[$0].date ?? .distantFuture) < (raw[$1].date ?? .distantFuture) }
        return raw.indices.map { i in
            let entry = raw[i]
            let state: String
            if let date = entry.date, date < today {
                state = "past"
            } else if i == nextIndex {
                state = "next"
            } else {
                state = entry.bold ? "key" : ""
            }
            return [entry.when, entry.what, state]
        }
    }

    // MARK: Tables

    static func tableBlock(headers: [String], rows: [[String]], kind: NoteKind, now: Date, calendar: Calendar) -> NoteBlock {
        switch kind {
        case .formula where headers.count >= 2:
            return .keyValue(rows.map { row in
                [plain(cell(row, 0)), plain(cell(row, 1)), plain(cell(row, 2))]
            })
        case .cheat where headers.count == 2:
            return .keyValue(rows.map { [plain(cell($0, 0)), plain(cell($0, 1))] })
        case .timeline where headers.count >= 2:
            let raw = rows.map { row in
                (when: plain(cell(row, 0)), what: plain(cell(row, 1)), bold: cell(row, 1).contains("**"),
                 date: NoteTimeline.parseDate(cell(row, 0), now: now, calendar: calendar))
            }
            return .keyValue(states(for: raw, now: now, calendar: calendar))
        default:
            return .table([headers] + rows)
        }
    }

    private static func cell(_ row: [String], _ index: Int) -> String {
        index < row.count ? row[index] : ""
    }

    /// Drops inline code ticks and bold markers (mono cells are drawn mono anyway).
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Ask

/// Ask never sends (CONFLICTS C29). It fills the main composer with an owner-voice
/// question line and the note as clearly delimited reference data; the owner
/// reviews it and presses Send. Notes can be model-written or hold text copied
/// from web pages and documents, so a note is never sent as the owner's words.
enum NoteAskPrompt {
    /// The longest note body put in the composer; longer bodies are cut with "…".
    static let maxBodyCharacters = 12_000
    /// The longest title on the question line.
    static let maxTitleCharacters = 200

    /// The phrases the old fixed markers used; copies in a note are still neutralised.
    static let endPhrase = "End of note"
    static let beginPhrase = "Note content (reference only"

    /// "Question about my note “<title>”: " — the caret goes right after it.
    static func questionLine(title: String) -> String {
        "Question about my note “\(singleLine(title))”: "
    }

    /// The text Ask puts in the composer, and where the caret goes (a UTF-16
    /// offset into `text`, right after the question line).
    struct ComposerDraft: Equatable {
        let text: String
        let caretUTF16Offset: Int
    }

    /// `existing` (the owner's draft) is kept as it is; the Ask text goes below it.
    static func composerDraft(existing: String, title: String, body: String,
                              make: () -> UntrustedReference = UntrustedReference.random) -> ComposerDraft {
        let question = questionLine(title: title)
        let block = referenceBlock(title: title, body: body, make: make)
        let hasDraft = !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let prefix = hasDraft ? existing + (existing.hasSuffix("\n") ? "\n" : "\n\n") : ""
        let text = prefix + question + "\n\n" + block
        return ComposerDraft(text: text, caretUTF16Offset: (prefix + question).utf16.count)
    }

    /// The fenced reference block (an `UntrustedReference` with a per-prompt nonce): title,
    /// then the body, cleaned and capped.
    static func referenceBlock(title: String, body: String,
                               make: () -> UntrustedReference = UntrustedReference.random) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = trimmed.count > maxBodyCharacters ? String(trimmed.prefix(maxBodyCharacters)) + "…" : trimmed
        return UntrustedReference.block(label: "Note content",
                                        bodyLines: ["Title: \(singleLine(title))", "", neutralised(cut)],
                                        make: make)
    }

    /// Cleans the text and defuses the old fixed-marker spellings (defence in depth; the nonce
    /// markers are the real boundary).
    static func neutralised(_ text: String) -> String {
        var out = UntrustedReference.clean(text)
        while out.contains("-----") {
            out = out.replacingOccurrences(of: "-----", with: "- - -")
        }
        for phrase in [endPhrase, beginPhrase] {
            let defused = "[quoted] " + phrase.lowercased().replacingOccurrences(of: " ", with: "-")
            out = out.replacingOccurrences(of: phrase, with: defused, options: .caseInsensitive)
        }
        if let regex = try? NSRegularExpression(pattern: "(BEGIN|END)[^\\p{L}\\p{N}]*REFERENCE",
                                                options: [.caseInsensitive]) {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "$1 (marker removed)")
        }
        return out
    }

    /// One line, markers defused, at most 200 characters.
    static func singleLine(_ title: String) -> String {
        let flat = UntrustedReference.cleanSingleLine(title)
            .trimmingCharacters(in: .whitespaces)
        let cut = flat.count > maxTitleCharacters ? String(flat.prefix(maxTitleCharacters)) + "…" : flat
        return neutralised(cut)
    }
}
