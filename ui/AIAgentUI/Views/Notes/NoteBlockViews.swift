//
//  NoteBlockViews.swift
//  AIAgentUI
//
//  Redesign T08: the reader's blocks (anatomy `rd.blocks`), one `NoteBlock`
//  rendered by a `switch`. `keyValue` rows are drawn by the note's kind:
//  formula sheet (`fx`), timeline (`tl`) or key/value (`kv`), the T01 fixture
//  convention. Paragraph text is markdown (bold, italic, code, links, `[[note]]`
//  links); a paragraph that is a code fence or an image line is drawn as one.
//

import SwiftUI

struct NoteBlockView: View {
    let block: NoteBlock
    let kind: NoteKind
    var now: Date = Date()

    var body: some View {
        switch block {
        case .heading(let text):
            Text(noteInlineMarkdown(text))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.fg1)
                .notesLineHeight(1.3, size: 13.5)
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            NoteParagraphView(text: text)
        case .quote(let text, _):
            NoteQuoteView(text: text)
        case .bullets(let items):
            NoteBulletsView(items: items)
        case .checklist(let items):
            NoteChecklistView(items: items)
        case .table(let rows):
            NoteTableView(rows: rows)
        case .keyValue(let rows):
            switch kind {
            case .formula: NoteFormulaView(rows: rows)
            case .timeline: NoteTimelineView(entries: NoteTimeline.entries(rows: rows, now: now))
            default: NoteKeyValueView(rows: rows)
            }
        case .flashcards(let cards):
            if cards.isEmpty {
                EmptyView()
            } else {
                FlashcardDeckView(cards: cards)
            }
        }
    }
}

// MARK: - Paragraph (p)

/// `400 13px/1.55`. Code fences draw mono; an image line loads with `NoteImageView`.
struct NoteParagraphView: View {
    let text: String

    var body: some View {
        if let code = Self.codeFence(text) {
            Text(code)
                .font(.system(size: 12, weight: .regular).monospaced())
                .foregroundStyle(Theme.fg1)
                .notesLineHeight(1.45, size: 12)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.insetFill))
        } else if let image = Self.imageLine(text) {
            NoteImageView(altText: image.alt, imageRef: image.ref)
        } else {
            Text(noteInlineMarkdown(text))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Theme.fg1)
                .notesLineHeight(1.55, size: 13)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func codeFence(_ text: String) -> String? {
        guard text.hasPrefix("```\n"), text.hasSuffix("\n```") else { return nil }
        return String(text.dropFirst(4).dropLast(4))
    }

    static func imageLine(_ text: String) -> (alt: String, ref: String)? {
        guard text.hasPrefix("!["), text.hasSuffix(")"), !text.contains("\n"),
              let close = text.range(of: "](") else { return nil }
        let alt = String(text[text.index(text.startIndex, offsetBy: 2)..<close.lowerBound])
        let ref = String(text[close.upperBound..<text.index(before: text.endIndex)])
        return ref.isEmpty ? nil : (alt, ref)
    }
}

// MARK: - Quote (q)

/// Blue callout: padding 9 11, radius 9, `primary-blue` 9%, brain icon, `400 12.5px/1.45`.
struct NoteQuoteView: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Icon(.brain, size: 12, weight: .medium)
                .foregroundStyle(Theme.accent.ink(share: 0.8))
                .padding(.top, 1)
            Text(noteInlineMarkdown(text))
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Theme.fg1)
                .notesLineHeight(1.45, size: 12.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.tint(9)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Bullets (ul)

/// Gap 7; each row a 14 pt marker column and the text, `400 13px/1.5`. Items
/// that start "1. " (numbered markdown) show the number as the marker.
struct NoteBulletsView: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let parts = Self.marker(item)
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(parts.marker)
                        .foregroundStyle(Theme.fg2)
                        .frame(minWidth: 14, alignment: .leading)
                        .fixedSize()
                        .padding(.trailing, parts.marker == "•" ? 0 : 4)
                    Text(noteInlineMarkdown(parts.text))
                        .foregroundStyle(Theme.fg1)
                        .notesLineHeight(1.5, size: 13)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 13, weight: .regular))
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func marker(_ item: String) -> (marker: String, text: String) {
        guard let dot = item.firstIndex(of: "."), item[..<dot].allSatisfy(\.isNumber), !item[..<dot].isEmpty else {
            return ("•", item)
        }
        let rest = item[item.index(after: dot)...]
        guard rest.first == " " else { return ("•", item) }
        return (String(item[...dot]), String(rest.dropFirst()))
    }
}

// MARK: - Checklist

struct NoteChecklistView: View {
    let items: [NoteChecklistItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Icon(item.done ? .checkCircle : .circle, size: 12, weight: .medium)
                        .foregroundStyle(item.done ? Theme.success : Theme.fg2)
                    Text(noteInlineMarkdown(item.text))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(item.done ? Theme.fg2 : Theme.fg1)
                        .notesLineHeight(1.5, size: 13)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(item.done ? "Done" : "Not done")
            }
        }
    }
}

// MARK: - Table

/// Radius 9, 0.5 stroke; header row on `fg-1` 5% in `600 11px` `fg-2`; first
/// column `600 12px`; cells padding 7 9; columns `1.1fr` then `1fr` each.
struct NoteTableView: View {
    let rows: [[String]]

    var body: some View {
        let width = rows.map(\.count).max() ?? 0
        let fractions = (0..<width).map { $0 == 0 ? CGFloat(1.1) : 1 }
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                NotesFractionRow(fractions: fractions) {
                    ForEach(0..<width, id: \.self) { c in
                        cell(c < row.count ? row[c] : "", row: r, column: c)
                    }
                }
                .background(r == 0 ? Theme.insetFill : Theme.clear)
                .overlay(alignment: .top) {
                    if r > 0 { Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private func cell(_ text: String, row: Int, column: Int) -> some View {
        let font: Font
        let size: CGFloat
        if row == 0 {
            font = .system(size: 11, weight: .semibold); size = 11
        } else {
            font = .system(size: 12, weight: column == 0 ? .semibold : .regular); size = 12
        }
        let color: Color = row == 0 ? Theme.fg2 : (text == "Built in" ? Theme.success.ink : Theme.fg1)
        return Text(noteInlineMarkdown(text))
            .font(font)
            .foregroundStyle(color)
            .notesLineHeight(1.3, size: size)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
    }
}

// MARK: - Formula sheet (fx)

/// Rows `[name, formula, note]` in a radius-9 box: name `600 11px` and note
/// `400 11px` in `fg-2`, the formula `500 15px` SF Mono, selectable.
struct NoteFormulaView: View {
    let rows: [[String]]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let name = row.first ?? ""
                let expr = row.count > 1 ? row[1] : ""
                let note = row.count > 2 ? row[2] : ""
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.fg2)
                        Spacer(minLength: 0)
                        if !note.isEmpty {
                            Text(note)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(Theme.fg2)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Text(expr)
                        .font(.system(size: 15, weight: .medium).monospaced())
                        .tracking(-0.2)
                        .foregroundStyle(Theme.fg1)
                        .notesLineHeight(1.3, size: 15)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .overlay(alignment: .top) {
                    if index > 0 { Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }
}

// MARK: - Key / value (kv, cheat sheet)

/// Gap 2; rows `1.15fr | 1fr`, gap 10, padding 5 8, radius 6, every other row on
/// `fg-1` 4%. Key `500 12px` SF Mono (selectable), value `400 12px` `fg-2`.
struct NoteKeyValueView: View {
    let rows: [[String]]

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                NotesFractionRow(fractions: [1.15, 1], spacing: 10) {
                    Text(row.first ?? "")
                        .font(.system(size: 12, weight: .medium).monospaced())
                        .foregroundStyle(Theme.fg1)
                        .notesLineHeight(1.4, size: 12)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(noteInlineMarkdown(row.count > 1 ? row[1] : ""))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Theme.fg2)
                        .notesLineHeight(1.4, size: 12)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(index % 2 == 0 ? Theme.fg1.opacity(0.04) : Theme.clear))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Timeline (tl)

/// Rows `52 | 16 | 1fr`, min height 34: date in SF Mono, a rail with a 9 pt dot
/// (past grey, next blue, key orange, ahead hollow), the event, and an "In 8 days"
/// tag on the next date and the first key date ahead.
struct NoteTimelineView: View {
    let entries: [NoteTimelineEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                row(entry)
            }
        }
    }

    private func row(_ entry: NoteTimelineEntry) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(entry.when)
                .font(.system(size: 11.5, weight: .medium).monospaced())
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 1)
                .frame(width: 52, alignment: .leading)
            Color.clear.frame(width: 16, height: 1)
            NotesFlowLayout(spacing: 6, alignment: .center) {
                Text(noteInlineMarkdown(entry.what))
                    .font(.system(size: 12.5, weight: entry.state == .key ? .semibold : .regular))
                    .foregroundStyle(entry.state == .past ? Theme.fg2 : Theme.fg1)
                    .notesLineHeight(1.35, size: 12.5)
                    .fixedSize(horizontal: false, vertical: true)
                if let tag = entry.tag {
                    Text(tag)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(entry.state == .next ? Theme.accent.ink : Theme.warning.ink(share: 0.62))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(entry.state == .next ? Theme.accent.tint(13) : Theme.warning.tint(15)))
                        .fixedSize()
                }
            }
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 34, alignment: .top)
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Theme.glassStroke)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .padding(.leading, 5)
                Circle()
                    .fill(dotFill(entry.state))
                    .overlay(Circle().strokeBorder(dotRing(entry.state), lineWidth: 1.5))
                    .frame(width: 9, height: 9)
                    .padding(.leading, 1)
                    .padding(.top, 3)
            }
            .frame(width: 16, alignment: .topLeading)
            .padding(.leading, 52)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityState(entry.state))
    }

    private func dotFill(_ state: NoteTimelineEntry.State) -> Color {
        switch state {
        case .past: return Theme.fg1.opacity(0.25)
        case .next: return Theme.accent
        case .key: return Theme.warning
        case .upcoming: return Theme.inputBackground
        }
    }

    private func dotRing(_ state: NoteTimelineEntry.State) -> Color {
        switch state {
        case .past: return Theme.clear
        case .next: return Theme.accent
        case .key: return Theme.warning
        case .upcoming: return Theme.fg1.opacity(0.3)
        }
    }

    private func accessibilityState(_ state: NoteTimelineEntry.State) -> String {
        switch state {
        case .past: return "Past"
        case .next: return "Next"
        case .key: return "Key date"
        case .upcoming: return ""
        }
    }
}
