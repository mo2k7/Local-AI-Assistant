//
//  FlashcardView.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Flashcard parsing and the notes drawer deck (Flip and Quiz, T08)
//

import SwiftUI

// MARK: - Flashcard Model

/// A single flashcard parsed from note content.
struct Flashcard: Identifiable {
    let id: Int
    let question: String
    let answer: String
}

// MARK: - Flashcard Parser

/// Parses flashcard content from a note.
/// Supported formats:
///   **Q:** question / **A:** answer, separated by --- dividers.
///   This canonical format is required.
enum FlashcardParser {

    static func parse(_ content: String) -> [Flashcard] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        // Split by --- dividers
        let blocks = normalized.components(separatedBy: "\n---\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var cards: [Flashcard] = []
        for (index, block) in blocks.enumerated() {
            if let card = parseQABlock(block, index: index) {
                cards.append(card)
            }
        }
        return cards
    }

    /// Parses a single Q/A block.
    /// Looks for **Q:** and **A:** markers.
    private static func parseQABlock(_ block: String, index: Int) -> Flashcard? {
        let lines = block.components(separatedBy: "\n")
        var questionLines: [String] = []
        var answerLines: [String] = []
        var inAnswer = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("**Q:**") {
                inAnswer = false
                let q = stripQAPrefix(trimmed, prefixes: ["**Q:**"])
                if !q.isEmpty { questionLines.append(q) }
            } else if trimmed.hasPrefix("**A:**") {
                inAnswer = true
                let a = stripQAPrefix(trimmed, prefixes: ["**A:**"])
                if !a.isEmpty { answerLines.append(a) }
            } else if inAnswer {
                answerLines.append(trimmed)
            } else {
                questionLines.append(trimmed)
            }
        }

        let question = questionLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = answerLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !question.isEmpty, !answer.isEmpty else { return nil }
        return Flashcard(id: index, question: question, answer: answer)
    }

    /// Strips known Q/A prefixes from a line.
    private static func stripQAPrefix(_ line: String, prefixes: [String]) -> String {
        for prefix in prefixes {
            if line.hasPrefix(prefix) {
                var rest = String(line.dropFirst(prefix.count))
                // Remove trailing ** if the prefix was like **Q:
                if rest.hasSuffix("**") { rest = String(rest.dropLast(2)) }
                return rest.trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }
}

// MARK: - Deck state (Flip and Quiz)

/// Flip and Quiz for one flashcard note (reference/NotesPanel.logic.md `fc`,
/// `fcFlip`, `fcStep`, `fcMark`). Pure; the view only renders it.
struct FlashcardDeckState: Equatable, Sendable {
    enum Mode: String, Sendable { case flip, quiz }

    let count: Int
    private(set) var mode: Mode = .flip
    /// Card order (indices into the note's cards). Shuffle reorders it.
    private(set) var order: [Int]
    // Flip mode
    private(set) var index = 0
    private(set) var flipped = false
    // Quiz mode
    private(set) var queue: [Int]?
    private(set) var quizIndex = 0
    private(set) var shown = false
    private(set) var right = 0
    private(set) var missed: [Int] = []
    private(set) var done = false

    init(count: Int, mode: Mode = .flip) {
        self.count = max(0, count)
        self.order = Array(0..<max(0, count))
        self.mode = mode
    }

    private init(count: Int, mode: Mode, order: [Int]) {
        self.count = count
        self.mode = mode
        self.order = order
    }

    /// Positions (into `order`) the current quiz pass runs through.
    var quizQueue: [Int] { queue ?? Array(order.indices) }

    /// The card on screen, as an index into the note's cards; nil on the score screen.
    var currentCard: Int? {
        guard count > 0 else { return nil }
        switch mode {
        case .flip:
            return order[index]
        case .quiz:
            guard !done, quizIndex < quizQueue.count else { return nil }
            return order[quizQueue[quizIndex]]
        }
    }

    /// Whether the answer side is up.
    var showsAnswer: Bool { mode == .flip ? flipped : shown }

    /// "3 of 8" · "Card 2 of 8 · 1 right" · "6 of 8 right".
    var progress: String {
        switch mode {
        case .flip:
            return "\(index + 1) of \(count)"
        case .quiz:
            let total = quizQueue.count
            return done ? "\(right) of \(total) right" : "Card \(quizIndex + 1) of \(total) · \(right) right"
        }
    }

    // MARK: Actions

    /// Switching mode starts that mode over (logic `resetFc(k)`); a shuffle is kept.
    mutating func setMode(_ mode: Mode) {
        self = FlashcardDeckState(count: count, mode: mode, order: order)
    }

    /// Flip mode: turn the card. Quiz mode: reveal the answer (it can't be turned back).
    mutating func flip() {
        guard count > 0 else { return }
        switch mode {
        case .flip: flipped.toggle()
        case .quiz: if !done && !shown { shown = true }
        }
    }

    /// Flip mode: previous (−1) or next (+1), wrapping; the new card shows its question.
    mutating func step(_ delta: Int) {
        guard mode == .flip, count > 0 else { return }
        index = ((index + delta) % count + count) % count
        flipped = false
    }

    /// Flip mode: a new random order, back to the first card.
    mutating func shuffle<G: RandomNumberGenerator>(using generator: inout G) {
        guard mode == .flip, count > 1 else { return }
        order.shuffle(using: &generator)
        index = 0
        flipped = false
    }

    /// Quiz mode, after the answer shows: Missed It (false) or Got It (true).
    mutating func mark(gotIt: Bool) {
        guard mode == .quiz, shown, !done else { return }
        let q = quizQueue
        queue = q
        if gotIt { right += 1 } else { missed.append(q[quizIndex]) }
        quizIndex += 1
        shown = false
        if quizIndex >= q.count { done = true }
    }

    /// Score screen: a second pass over the missed cards only.
    mutating func reviewMissed() {
        guard mode == .quiz, done, !missed.isEmpty else { return }
        queue = missed
        missed = []
        quizIndex = 0
        right = 0
        done = false
        shown = false
    }

    /// Score screen: the whole deck again.
    mutating func startOver() {
        setMode(.quiz)
    }
}

// MARK: - Deck view

/// The reader's flashcards block (anatomy `isCards`): Flip / Quiz pill and
/// progress, the card (flips on Y in 300 ms; Reduce Motion cross-fades), and an
/// equal-width button row. Space flips or reveals, ← → move, 1 / 2 mark.
struct FlashcardDeckView: View {
    let cards: [NoteFlashcard]
    /// Nil until the owner acts; until then the deck is `preset` (Previews) or a fresh deck.
    @State private var state: FlashcardDeckState?
    @ReducedMotion private var reduceMotion
    @FocusState private var focused: Bool
    @Environment(\.staticSnapshotRendering) private var staticRendering
    @Environment(\.flashcardDeckPreset) private var preset

    init(cards: [NoteFlashcard]) {
        self.cards = cards
    }

    private var deck: FlashcardDeckState {
        if let state { return state }
        if let preset, preset.count == cards.count { return preset }
        return FlashcardDeckState(count: cards.count)
    }

    private func update(_ change: (inout FlashcardDeckState) -> Void) {
        var next = deck
        change(&next)
        state = next
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                modePill
                Spacer(minLength: 0)
                Text(deck.progress)
                    .font(.system(size: 11.5, weight: .medium).monospaced())
                    .foregroundStyle(Theme.fg2)
            }
            if let card = deck.currentCard, card < cards.count {
                cardView(cards[card], key: cardKey)
            } else {
                scoreCard
            }
            buttonRow
        }
        .focusable(!staticRendering)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) { handle { $0.flip() } }
        .onKeyPress(.leftArrow) { deck.mode == .flip ? handle { $0.step(-1) } : .ignored }
        .onKeyPress(.rightArrow) { deck.mode == .flip ? handle { $0.step(1) } : .ignored }
        .onKeyPress(characters: CharacterSet(charactersIn: "12")) { press in
            guard deck.mode == .quiz, deck.shown, !deck.done else { return .ignored }
            return handle { $0.mark(gotIt: press.characters == "2") }
        }
        .onAppear { if !staticRendering { focused = true } }
    }

    private var cardKey: String {
        switch deck.mode {
        case .flip: return "flip-\(deck.index)-\(deck.order)"
        case .quiz: return "quiz-\(deck.quizIndex)-\(deck.quizQueue)"
        }
    }

    private func handle(_ change: (inout FlashcardDeckState) -> Void) -> KeyPress.Result {
        withAnimation(flipAnimation) { update(change) }
        return .handled
    }

    private var flipAnimation: Animation {
        reduceMotion ? Motion.reducedFade : .easeInOut(duration: 0.3)
    }

    // MARK: Mode pill

    private var modePill: some View {
        HStack(spacing: 2) {
            modeButton(.flip, "Flip")
            modeButton(.quiz, "Quiz")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.neutralFillSmall))
    }

    private func modeButton(_ mode: FlashcardDeckState.Mode, _ label: String) -> some View {
        let on = deck.mode == mode
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            update { $0.setMode(mode) }
            focused = true
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.fg1 : Theme.fg2)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background {
                    if on {
                        // 0 1px 2px rgba(0,0,0,.1), 0 0 0 0.5px var(--glass-stroke)
                        shape.fill(Theme.inputBackground)
                            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                            .themeShadow(ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.1)))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Card

    private var hint: String {
        switch deck.mode {
        case .flip: return "Click or Space to flip"
        case .quiz: return deck.shown ? "Did you get it?" : "Answer in your head, then reveal"
        }
    }

    private func cardView(_ card: NoteFlashcard, key: String) -> some View {
        let back = deck.showsAnswer
        return Button {
            withAnimation(flipAnimation) { update { $0.flip() } }
            focused = true
        } label: {
            ZStack {
                cardFace(card, answer: false)
                    .opacity(back ? 0 : 1)
                    .rotation3DEffect(.degrees(reduceMotion ? 0 : (back ? 180 : 0)), axis: (x: 0, y: 1, z: 0))
                cardFace(card, answer: true)
                    .opacity(back ? 1 : 0)
                    .rotation3DEffect(.degrees(reduceMotion ? 0 : (back ? 0 : -180)), axis: (x: 0, y: 1, z: 0))
            }
        }
        .buttonStyle(.plain)
        .id(key)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(back ? "Answer: \(card.back)" : "Question: \(card.front)")
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
    }

    private func cardFace(_ card: NoteFlashcard, answer: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let green = Theme.statusStreaming
        return VStack(alignment: .leading, spacing: 6) {
            if answer {
                Text(noteInlineMarkdown(card.front))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Theme.fg2)
                    .notesLineHeight(1.35, size: 12)
                Text(noteInlineMarkdown(card.back))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(green.ink(share: 0.7))
                    .notesLineHeight(1.4, size: 16)
            } else {
                Text(noteInlineMarkdown(card.front))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .notesLineHeight(1.4, size: 16)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(minHeight: 156)
        .overlay(alignment: .topLeading) {
            Text(answer ? "ANSWER" : "QUESTION")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(answer ? green.ink : Theme.fg2)
                .padding(.leading, 14)
                .padding(.top, 12)
        }
        .overlay(alignment: .bottomTrailing) {
            Text(hint)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(Theme.fg3)
                .padding(.trailing, 14)
                .padding(.bottom, 10)
        }
        .background(shape.fill(Theme.cardBackground))
        .overlay(shape.strokeBorder(answer ? green.tint(40) : Theme.depthSurfaceStroke, lineWidth: 1))
        .themeShadow(.surface)
        .contentShape(shape)
    }

    private var scoreCard: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let miss = deck.missed.count
        return VStack(spacing: 6) {
            Text("\(deck.right) of \(deck.quizQueue.count)")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(Theme.fg1)
            Text(miss > 0
                 ? "You missed \(miss). They’re queued for another pass."
                 : "All right. These come back in 3 days for spaced review.")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Theme.fg2)
                .notesLineHeight(1.4, size: 12.5)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156)
        .background(shape.fill(Theme.cardBackground))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Buttons

    private struct DeckButton: Identifiable {
        let label: String
        var icon: IconKey?
        var kbd: String = ""
        let run: @MainActor () -> Void
        var id: String { label }
    }

    private var buttons: [DeckButton] {
        switch deck.mode {
        case .flip:
            return [
                DeckButton(label: "Previous", icon: .left, kbd: "←") { act { $0.step(-1) } },
                DeckButton(label: "Shuffle", icon: .shuffle) {
                    var generator = SystemRandomNumberGenerator()
                    act { $0.shuffle(using: &generator) }
                },
                DeckButton(label: "Next", icon: .right, kbd: "→") { act { $0.step(1) } },
            ]
        case .quiz where deck.done:
            var row = [DeckButton(label: "Start Over") { act { $0.startOver() } }]
            if !deck.missed.isEmpty {
                row.append(DeckButton(label: "Review \(deck.missed.count) Missed") { act { $0.reviewMissed() } })
            }
            return row
        case .quiz where deck.shown:
            return [
                DeckButton(label: "Missed It", icon: .x, kbd: "1") { act { $0.mark(gotIt: false) } },
                DeckButton(label: "Got It", icon: .check, kbd: "2") { act { $0.mark(gotIt: true) } },
            ]
        case .quiz:
            return [DeckButton(label: "Show Answer", kbd: "Space") { act { $0.flip() } }]
        }
    }

    private func act(_ change: (inout FlashcardDeckState) -> Void) {
        withAnimation(flipAnimation) { update(change) }
        focused = true
    }

    private var buttonRow: some View {
        HStack(spacing: 6) {
            ForEach(buttons) { button in
                Button(action: button.run) {
                    HStack(spacing: 6) {
                        if let icon = button.icon {
                            Icon(icon, size: 11, weight: .semibold)
                        }
                        Text(button.label)
                            .font(.system(size: 12, weight: .semibold))
                        if !button.kbd.isEmpty {
                            Text(button.kbd)
                                .font(.system(size: 10.5, weight: .medium).monospaced())
                                .foregroundStyle(Theme.fg2)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                }
                .buttonStyle(NotesHoverButtonStyle(radius: 8, fill: Theme.neutralFill, hoverFill: Theme.neutralFillHover,
                                                   foreground: Theme.fg1, hoverForeground: Theme.fg1,
                                                   stroke: Theme.glassStroke))
                .accessibilityLabel(button.label)
            }
        }
    }
}

// MARK: - Preview preset

private struct FlashcardDeckPresetKey: EnvironmentKey {
    static let defaultValue: FlashcardDeckState? = nil
}

extension EnvironmentValues {
    /// Starts a deck in a given state (Previews and snapshot tests show the quiz states).
    var flashcardDeckPreset: FlashcardDeckState? {
        get { self[FlashcardDeckPresetKey.self] }
        set { self[FlashcardDeckPresetKey.self] = newValue }
    }
}
