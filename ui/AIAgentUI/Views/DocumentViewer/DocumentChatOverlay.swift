//
//  DocumentChatOverlay.swift
//  AIAgentUI
//
//  Redesign (T09): the chat column on the right of the document viewer 1a
//  (reference/DocViewer.anatomy.md, the `chatW` column). It renders a transcript of
//  `DocChatEntry` values and reports what the owner asks; it doesn't know where answers
//  come from. Live answers come from `DocumentChatSession` (the existing prompt path);
//  Previews use fixtures.
//
//  Page links render only for `.cited` answers (host-verified, BACKEND.md R9). The live
//  path produces `.plain` answers until R9 ships, so it shows no links or page lists.
//

import SwiftUI

struct DocumentChatOverlay: View {
    let entries: [DocChatEntry]
    let scope: DocChatScope
    let isPDF: Bool
    let documentName: String
    let isBusy: Bool
    let suggestions: [DocViewerCopy.Suggestion]
    /// The owner's question and the selected passage (a reference block, never sent alone).
    @Binding var composer: DocComposer
    /// Bumped to move keyboard focus into the field (after Ask About This).
    var focusRequest: Int = 0
    var activePassageID: String?
    /// A proposal raised by the host (R9). Shown on the agent entry that proposes it.
    var proposal: DocEditProposal?
    let onAsk: (String, DocQuote?) -> Void
    let onCite: (DocCitationLink) -> Void
    var onDecideEdit: (ApprovalDecision, Bool) -> Void = { _, _ in }

    @Environment(\.docViewerStaticRender) private var staticRender
    @ReducedMotion private var reduceMotion
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            transcript
            footer
        }
        .frame(width: DocViewerMetrics.chatWidth)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .leading) { hairline(vertical: true) }
        .onChange(of: focusRequest) { _, _ in fieldFocused = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Icon(.brain, size: 14, weight: .medium)
                .foregroundStyle(Theme.accent)
            Text(title)
                .font(DocViewerMetrics.Fonts.chatTitle)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(DocViewerCopy.scopeLabel(scope))
                .font(DocViewerMetrics.Fonts.chatScope)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: DocViewerMetrics.chatHeaderHeight)
        .overlay(alignment: .bottom) { hairline(vertical: false) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var title: String {
        if scope == .webPage { return DocViewerCopy.askAboutPage }
        return isPDF ? DocViewerCopy.askAboutPDF : DocViewerCopy.askAboutDocument
    }

    // MARK: Transcript

    @ViewBuilder
    private var transcript: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            if entries.isEmpty { emptyState }
            ForEach(entries) { entry in
                entryView(entry)
                    .transition(.riseIn())
            }
        }
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 10, trailing: 14))
        .frame(maxWidth: .infinity, alignment: .leading)

        if staticRender {
            // ImageRenderer can't draw a ScrollView: pin the end of the chat to the bottom.
            Color.clear
                .overlay(alignment: entries.isEmpty ? .top : .bottom) { content }
                .clipped()
                .frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    content
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: entries) { _, _ in
                    withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
                .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    private static let bottomID = "doc-chat-bottom"

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(DocViewerCopy.emptyTitle)
                .font(DocViewerMetrics.Fonts.emptyTitle)
                .foregroundStyle(Theme.fg1)
            Text(DocViewerCopy.emptyBody(scope, isPDF: isPDF))
                .font(DocViewerMetrics.Fonts.emptyBody)
                .foregroundStyle(Theme.fg2)
                .lineSpacing(12.5 * 0.45 - 2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(suggestions, id: \.self) { suggestion in
                    DocSuggestionRow(suggestion: suggestion, isDisabled: isBusy) {
                        onAsk(suggestion.question, nil)
                    }
                }
            }
            .padding(.horizontal, -8)
        }
        .padding(.top, 6)
    }

    @ViewBuilder
    private func entryView(_ entry: DocChatEntry) -> some View {
        switch entry.kind {
        case .user(let text, let quote):
            DocUserBubble(text: text, quote: quote)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .agent(let phase, let pages, let proposesEdit):
            DocAgentEntry(phase: phase, pagesRead: pages, activePassageID: activePassageID,
                          proposal: proposesEdit ? proposal : nil, onCite: onCite,
                          onDecideEdit: onDecideEdit)
        }
    }

    // MARK: Footer

    private var unaskedSuggestions: [DocViewerCopy.Suggestion] {
        let asked = Set(entries.compactMap { entry -> String? in
            if case .user(let text, _) = entry.kind { return text }
            return nil
        })
        return suggestions.filter { !asked.contains($0.question) }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !entries.isEmpty, !isBusy, !unaskedSuggestions.isEmpty {
                DocFlowLayout(spacing: 5, lineSpacing: 5) {
                    ForEach(unaskedSuggestions, id: \.self) { suggestion in
                        Button(suggestion.short) { onAsk(suggestion.question, nil) }
                            .buttonStyle(DocChipButtonStyle())
                            .help(suggestion.question)
                            .accessibilityLabel(suggestion.question)
                    }
                }
            }
            field
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12))
        .overlay(alignment: .top) { hairline(vertical: false) }
    }

    private var canSend: Bool { !isBusy && composer.canSend }

    /// The question line sits on top (the cursor waits there after Ask About This); the
    /// selected passage sits below it as a delimited reference block (C30).
    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Group {
                    if staticRender {
                        // ImageRenderer can't draw an NSTextField.
                        Text(composer.draft.isEmpty ? placeholder : composer.draft)
                            .foregroundStyle(composer.draft.isEmpty ? Theme.fg3 : Theme.fg1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("", text: $composer.draft, prompt: Text(placeholder).foregroundStyle(Theme.fg3))
                            .textFieldStyle(.plain)
                            .foregroundStyle(Theme.fg1)
                            .focused($fieldFocused)
                            .onSubmit(send)
                            .accessibilityLabel(placeholder)
                    }
                }
                .font(DocViewerMetrics.Fonts.field)
                .padding(.vertical, 6)
                Button(action: send) {
                    Icon(.arrowUp, size: 12, weight: .semibold)
                        .foregroundStyle(canSend ? Theme.onFill : Theme.fg3)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(canSend ? Theme.accent : Theme.fg1.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
            if let quote = composer.quote {
                DocReferenceBlock(quote: quote, documentName: documentName) {
                    composer.quote = nil
                }
                .transition(.riseIn())
            }
        }
        // CSS padding 6/10/6/6 sits inside a 1 pt border; `strokeBorder` draws inside the frame,
        // so the padding carries the border too: 28 + 2 × 7 = 42 pt (anatomy:276, 291).
        .padding(EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 7))
        .background(shape.fill(Theme.inputBackground))
        .overlay(shape.strokeBorder(fieldFocused ? Theme.focusRing : Theme.glassStroke, lineWidth: 1))
        .animation(Motion.resolved(Motion.hover, reduceMotion: reduceMotion), value: fieldFocused)
    }

    private var placeholder: String {
        composer.quote != nil ? DocViewerCopy.askSelectedPlaceholder : DocViewerCopy.askPlaceholder(documentName)
    }

    /// Sends only when the owner typed a question; a passage alone never sends (C30).
    private func send() {
        guard !isBusy, let submission = composer.submission() else { return }
        onAsk(submission.question, submission.quote)
    }

    private func hairline(vertical: Bool) -> some View {
        Rectangle()
            .fill(Theme.glassStroke)
            .frame(width: vertical ? Theme.Size.hairline : nil, height: vertical ? nil : Theme.Size.hairline)
    }
}

// MARK: - Reference block

/// The selected passage in the composer, shown as a delimited reference (C30): a header
/// saying it is reference only, the text (markers neutralised, capped with "(trimmed)"),
/// and a closing rule. It is what the prompt's BEGIN/END block carries.
struct DocReferenceBlock: View {
    let quote: DocQuote
    let documentName: String
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text(DocPrompt.referenceLabel(documentName: documentName, page: quote.page))
                    .font(DocViewerMetrics.Fonts.referenceLabel)
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onRemove) {
                    Icon(.x, size: 9, weight: .semibold)
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove the selected passage")
            }
            Text("“\(DocViewerCopy.truncate(DocPrompt.neutralised(quote.text), to: 240))”")
                .font(DocViewerMetrics.Fonts.quoteChip)
                .foregroundStyle(Theme.fg2)
                .lineLimit(3)
                .padding(.leading, 8)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.fg2.opacity(0.4)).frame(width: 2)
                }
            if DocPrompt.isTrimmed(quote.text) {
                Text(DocPrompt.trimmedNote)
                    .font(DocViewerMetrics.Fonts.referenceLabel)
                    .foregroundStyle(Theme.fg3)
            }
        }
        .padding(EdgeInsets(top: 5, leading: 8, bottom: 6, trailing: 6))
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.insetFill))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Theme.glassStroke, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows

private struct DocSuggestionRow: View {
    let suggestion: DocViewerCopy.Suggestion
    let isDisabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Icon(suggestion.icon, size: 13, weight: .medium)
                    .foregroundStyle(Theme.fg2)
                Text(suggestion.question)
                    .font(DocViewerMetrics.Fonts.suggestion)
                    .foregroundStyle(Theme.fg1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
    }
}

struct DocUserBubble: View {
    let text: String
    let quote: DocQuote?

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 13,
                                           bottomTrailingRadius: 4, topTrailingRadius: 13, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if let quote {
                Text(DocViewerCopy.userQuote(page: quote.page, text: quote.text))
                    .font(DocViewerMetrics.Fonts.quote)
                    .foregroundStyle(Theme.fg2)
                    .lineSpacing(12 * 0.45 - 2)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.accent.opacity(0.5)).frame(width: 2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(text)
                .font(DocViewerMetrics.Fonts.message)
                .foregroundStyle(Theme.fg1)
                .lineSpacing(13.5 * 0.45 - 3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 11))
        .background {
            ZStack {
                shape.fill(Theme.cardBackground)
                shape.fill(Theme.accent.opacity(0.13))
            }
        }
        .overlay(shape.strokeBorder(Theme.accent.opacity(0.18), lineWidth: Theme.Size.hairline))
        // `max-width: 88%` caps the content box; padding 11 + 11 and the 0.5 pt border come on
        // top of it (anatomy:217).
        .modifier(DocMaxWidth.Modifier(fraction: 0.88, extra: 2 * 11 + 2 * Theme.Size.hairline))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(quote.map { "You asked about page \($0.page): \(text)" } ?? "You: \(text)")
    }
}

struct DocAgentEntry: View {
    let phase: DocAgentPhase
    let pagesRead: [Int]?
    let activePassageID: String?
    let proposal: DocEditProposal?
    let onCite: (DocCitationLink) -> Void
    let onDecideEdit: (ApprovalDecision, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            toolLine
            answer
            if let proposal, case .done = phase {
                switch proposal.status {
                case .pending:
                    ApprovalCard(request: proposal.approval, style: .bare) { decision, ownerAuthenticated in
                        onDecideEdit(decision, ownerAuthenticated)
                    }
                    .id(proposal.id)
                    .padding(.top, 2)
                case .saved(let copyName):
                    resultLine(DocViewerCopy.savedResult(copyName), icon: .check,
                               color: Theme.ink(\.success, share: 0.75))
                case .discarded:
                    resultLine(DocViewerCopy.discardedResult, icon: .x, color: Theme.fg2)
                case .failed(let reason):
                    resultLine(reason, icon: .x, color: Theme.fg2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var toolLine: some View {
        switch phase {
        case .working(let label):
            HStack(spacing: 6) {
                DocSpinner()
                Text(pagesRead.map(DocViewerCopy.reading) ?? label)
            }
            .font(DocViewerMetrics.Fonts.toolLine)
            .foregroundStyle(Theme.fg2)
            .accessibilityElement(children: .combine)
        case .streaming, .done:
            if let pagesRead, !pagesRead.isEmpty {
                HStack(spacing: 6) {
                    Icon(.doc, size: 11, weight: .semibold)
                    Text(DocViewerCopy.read(pagesRead))
                }
                .font(DocViewerMetrics.Fonts.toolLine)
                .foregroundStyle(Theme.fg2)
                .accessibilityElement(children: .combine)
            }
        case .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var answer: some View {
        switch phase {
        case .working:
            EmptyView()
        case .streaming(let text):
            (Text(DocMarkdown.inline(text)) + Text(Image(systemName: "poweron")).foregroundStyle(Theme.accent))
                .font(DocViewerMetrics.Fonts.message)
                .foregroundStyle(Theme.fg1)
                .lineSpacing(13.5 * 0.55 - 3)
                .fixedSize(horizontal: false, vertical: true)
        case .done(.plain(let text)):
            Text(DocMarkdown.inline(text))
                .font(DocViewerMetrics.Fonts.message)
                .foregroundStyle(Theme.fg1)
                .lineSpacing(13.5 * 0.55 - 3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .done(.cited(let cited)):
            DocCitedText(answer: cited, activePassageID: activePassageID, onCite: onCite)
        case .failed(let reason):
            resultLine(reason, icon: .x, color: Theme.fg2)
        }
    }

    private func resultLine(_ text: String, icon: IconKey, color: Color) -> some View {
        HStack(spacing: 7) {
            Icon(icon, size: 11, weight: .semibold)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DocViewerMetrics.Fonts.result)
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }
}

/// Text with inline page links ("p. 4" chips), flowing like the prototype's inline buttons.
struct DocCitedText: View {
    let answer: DocCitedAnswer
    let activePassageID: String?
    let onCite: (DocCitationLink) -> Void

    var body: some View {
        DocFlowLayout(spacing: 0, lineSpacing: 3) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                switch token {
                case .word(let word):
                    Text(word)
                        .font(DocViewerMetrics.Fonts.message)
                        .foregroundStyle(Theme.fg1)
                case .cite(let link):
                    DocCiteChip(link: link, isActive: link.id == activePassageID) { onCite(link) }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private enum Token {
        case word(String)
        case cite(DocCitationLink)
    }

    private var tokens: [Token] {
        var result: [Token] = []
        for segment in answer.segments {
            switch segment {
            case .text(let text):
                var word = ""
                for character in RichMarkdownText.unicodeMath(text) {  // inline TeX as Unicode math
                    if character.isWhitespace {
                        word.append(character)
                    } else if let last = word.last, last.isWhitespace {
                        result.append(.word(word))
                        word = String(character)
                    } else {
                        word.append(character)
                    }
                }
                if !word.isEmpty { result.append(.word(word)) }
            case .cite(let link):
                result.append(.cite(link))
            }
        }
        return result
    }
}

struct DocCiteChip: View {
    let link: DocCitationLink
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(DocViewerCopy.citeLabel(page: link.page))
                .font(DocViewerMetrics.Fonts.cite)
                .foregroundStyle(isActive ? Theme.onFill : Theme.ink(\.primaryBlue, share: 0.75))
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Capsule().fill(isActive ? Theme.accent : Theme.accent.opacity(0.13)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 2)
        .help(DocViewerCopy.citeTip(page: link.page))
        .accessibilityLabel(DocViewerCopy.citeTip(page: link.page))
    }
}

/// 10 pt ring spinner in the tool-call colour (dvSpin .8s). Static under Reduce Motion.
struct DocSpinner: View {
    @ReducedMotion private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.statusToolCall.opacity(0.25), lineWidth: 1.6)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(Theme.statusToolCall, style: StrokeStyle(lineWidth: 1.6, lineCap: .butt))
                .padding(0.8)
                .rotationEffect(.degrees(spinning ? 360 : 0))
        }
        .frame(width: 10, height: 10)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: Motion.spinnerPeriod).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// 24 pt capsule chip (suggestions under the chat).
struct DocChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DocViewerMetrics.Fonts.chip)
            .foregroundStyle(Theme.fg1)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(configuration.isPressed ? Theme.neutralFillHover : Theme.cardBackground))
            .overlay(Capsule().strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
    }
}

/// Inline Markdown for answers, without links: a model-written link must not become a
/// click target inside the viewer.
enum DocMarkdown {
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var attributed = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in attributed.runs where run.link != nil {
            attributed[run.range].link = nil
        }
        return attributed
    }
}

/// Hugs its content but never grows past `fraction` of the width offered (max-width: 88%),
/// plus `extra` for the padding and border CSS adds outside the content box. Never wider than
/// the width offered.
struct DocMaxWidth: Layout {
    let fraction: CGFloat
    var extra: CGFloat = 0

    struct Modifier: ViewModifier {
        let fraction: CGFloat
        var extra: CGFloat = 0
        func body(content: Content) -> some View { DocMaxWidth(fraction: fraction, extra: extra) { content } }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.map { min($0, $0 * fraction + extra) }
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Left-to-right wrapping layout: items keep their size; lines wrap at the proposed width.
struct DocFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Static rendering (snapshots)

private struct DocViewerStaticRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Snapshot tests set this: scroll views are replaced with clipped stacks and the PDF is
    /// drawn as page images, because `ImageRenderer` can't draw `ScrollView` or `PDFView`.
    var docViewerStaticRender: Bool {
        get { self[DocViewerStaticRenderKey.self] }
        set { self[DocViewerStaticRenderKey.self] = newValue }
    }
}
