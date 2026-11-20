//
//  ComposerVoice.swift
//  AIAgentUI
//
//  Redesign T02: hold the mic button, or hold fn while the pointer is over the
//  composer, to talk. Reuses the existing on-device `PushToTalk` unchanged
//  (audio never leaves the Mac; unavailable → "Voice unavailable — type instead").
//  Words land in the field only; nothing is sent until the owner presses ⏎.
//

import SwiftUI

#if os(macOS)
import AppKit
#endif

/// The speech recognizer behind the composer's mic (`PushToTalk`, on-device only); a seam so
/// tests can drive partial and final results.
@MainActor
protocol ComposerSpeechEngine: AnyObject {
    var isListening: Bool { get }
    func begin(source: TalkSource)
    func end()
    func cancel()
}

#if os(macOS)
extension PushToTalk: ComposerSpeechEngine {}
#endif

@MainActor
final class ComposerVoice: ObservableObject {
    @Published private(set) var isTalking = false
    /// Released, waiting for the recognizer's final words; the words heard stay on screen.
    @Published private(set) var isFinishing = false
    @Published private(set) var partial = ""
    @Published private(set) var startedAt: Date?

    /// The live words are on screen (talking, or finishing after release).
    var showsLiveWords: Bool { isTalking || isFinishing }

    /// Final words of an utterance (to append to the field).
    var onFinal: ((String) -> Void)?
    /// Why voice can't run (shown in the composer banner).
    var onUnavailable: ((String) -> Void)?

    /// How long the recognizer may take to finalize a long utterance after release.
    static let finalTimeout: TimeInterval = 6
    /// The longest utterance (computer use's is 60 s).
    static let maxUtterance: TimeInterval = 180
    /// Belt and braces: if the recognizer says nothing at all after release, the words already
    /// shown are used after this long (it reports a drop at once, see `Callbacks.onDropped`).
    static let finalGrace: Duration = .milliseconds(Int(finalTimeout * 1_000) + 500)

    struct Callbacks {
        let onPartial: @MainActor (String) -> Void
        let onFinal: @MainActor (String) -> Void
        let onUnavailable: @MainActor (String) -> Void
        /// The utterance ended without final words (an error, a timeout, a lost release).
        let onDropped: @MainActor () -> Void
    }

    private let makeEngine: (@MainActor (Callbacks) -> ComposerSpeechEngine)?
    private let sleep: @Sendable (Duration) async -> Void
    private var speech: ComposerSpeechEngine?
    /// The last non-empty words heard in this utterance: never lost once shown.
    private var lastHeard = ""
    /// Released with nothing shown yet: the field stays editable, but a final that still
    /// arrives (a quick "yes" can have no partial) lands.
    private var awaitingQuietFinal = false
    private var fallback: Task<Void, Never>?

    /// Starts the background check for SpeechAnalyzer, so the first utterance can use it.
    func prepare() {
        #if os(macOS)
        SpeechAnalyzerReadiness.prepare()
        #endif
    }

    #if os(macOS)
    private var flagsMonitor: Any?
    private var fnHeld = false
    #endif

    init(engine: (@MainActor (Callbacks) -> ComposerSpeechEngine)? = nil,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        if let engine {
            makeEngine = engine
        } else {
            #if os(macOS)
            makeEngine = { callbacks in
                PushToTalk(onPartial: callbacks.onPartial, onFinal: callbacks.onFinal,
                           onUnavailable: callbacks.onUnavailable, onDropped: callbacks.onDropped,
                           isSuspended: { false },
                           finalTimeout: ComposerVoice.finalTimeout, maxSession: ComposerVoice.maxUtterance)
            }
            #else
            makeEngine = nil
            #endif
        }
        self.sleep = sleep
    }

    private func engine() -> ComposerSpeechEngine? {
        if let speech { return speech }
        guard let makeEngine else { return nil }
        let made = makeEngine(Callbacks(
            onPartial: { [weak self] text in self?.heard(text) },
            onFinal: { [weak self] text in self?.finalWords(text) },
            onUnavailable: { [weak self] reason in
                guard let self else { return }
                self.deliverPending()
                self.onUnavailable?(reason)
            },
            onDropped: { [weak self] in self?.deliverPending() }))
        speech = made
        return made
    }

    /// Mic button or fn pressed.
    func begin(fromKey: Bool) {
        guard !isTalking else { return }
        if isFinishing { deliverPending() }  // the previous utterance's words land first
        guard let engine = engine(), !engine.isListening else { return }
        partial = ""
        lastHeard = ""
        isTalking = true
        startedAt = Date()
        engine.begin(source: fromKey ? .key : .button)
    }

    /// Released: capture stops. The words heard stay on screen until the final words arrive;
    /// if they never do (or are empty), the words heard are what lands in the field.
    func end() {
        guard isTalking else { return }
        speech?.end()
        isTalking = false
        startedAt = nil
        let heardNothing = lastHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if heardNothing {
            finish()
            awaitingQuietFinal = true
        } else {
            isFinishing = true
        }
        fallback?.cancel()
        fallback = Task { @MainActor [weak self, sleep] in
            await sleep(Self.finalGrace)
            guard !Task.isCancelled, let self, self.isFinishing || self.awaitingQuietFinal else { return }
            self.deliverPending()
        }
    }

    /// Esc while talking: drop the utterance, insert nothing.
    func cancel() {
        speech?.cancel()
        finish()
    }

    /// The view goes away: stop listening, keep the words heard.
    func stopKeepingWords() {
        if isTalking { speech?.end() }
        deliverPending()
    }

    private func heard(_ text: String) {
        guard showsLiveWords else { return }
        partial = text
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastHeard = text }
    }

    private func finalWords(_ text: String) {
        guard showsLiveWords || awaitingQuietFinal else { return }  // cancelled, or already delivered
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? lastHeard : text
        finish()
        deliver(words)
    }

    private func deliverPending() {
        let words = lastHeard
        finish()
        deliver(words)
    }

    private func deliver(_ words: String) {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onFinal?(words)
    }

    private func finish() {
        fallback?.cancel()
        fallback = nil
        awaitingQuietFinal = false
        isTalking = false
        isFinishing = false
        partial = ""
        lastHeard = ""
        startedAt = nil
    }

    #if DEBUG
    /// Previews only: show the listening state with these words.
    func simulateListening(_ words: String) {
        isTalking = true
        partial = words
        startedAt = Date().addingTimeInterval(-3)
    }
    #endif

    #if os(macOS)
    /// Watches fn while `isArmed()` (pointer over the composer and the field usable).
    func startFnMonitor(isArmed: @escaping @MainActor () -> Bool) {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let fnDown = event.modifierFlags.contains(.function)
                && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            MainActor.assumeIsolated {
                guard let self else { return }
                if fnDown, !self.fnHeld, isArmed() {
                    self.fnHeld = true
                    self.begin(fromKey: true)
                } else if !fnDown, self.fnHeld {
                    self.fnHeld = false
                    self.end()
                }
            }
            return event
        }
    }

    func stopFnMonitor() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        fnHeld = false
    }
    #endif
}
