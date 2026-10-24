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

@MainActor
final class ComposerVoice: ObservableObject {
    @Published private(set) var isTalking = false
    @Published private(set) var partial = ""
    @Published private(set) var startedAt: Date?

    /// Final words of an utterance (to append to the field).
    var onFinal: ((String) -> Void)?
    /// Why voice can't run (shown in the composer banner).
    var onUnavailable: ((String) -> Void)?

    #if os(macOS)
    private var pushToTalk: PushToTalk?
    private var flagsMonitor: Any?
    private var fnHeld = false
    #endif

    init() {}

    #if os(macOS)
    private func engine() -> PushToTalk {
        if let pushToTalk { return pushToTalk }
        let made = PushToTalk(
            onPartial: { [weak self] text in self?.partial = text },
            onFinal: { [weak self] text in
                guard let self else { return }
                if self.isTalking { self.finishSession() }
                self.onFinal?(text)
            },
            onUnavailable: { [weak self] reason in
                guard let self else { return }
                self.finishSession()
                self.onUnavailable?(reason)
            },
            isSuspended: { false }
        )
        pushToTalk = made
        return made
    }
    #endif

    /// Mic button or fn pressed.
    func begin(fromKey: Bool) {
        guard !isTalking else { return }
        #if os(macOS)
        // The previous utterance is still finishing; PushToTalk would refuse to start.
        guard pushToTalk?.isListening != true else { return }
        partial = ""
        isTalking = true
        startedAt = Date()
        engine().begin(source: fromKey ? .key : .button)
        #endif
    }

    /// Released: capture stops, the final words follow through `onFinal`.
    func end() {
        guard isTalking else { return }
        #if os(macOS)
        pushToTalk?.end()
        #endif
        // Listening ends on release; the final words arrive a moment later (or never,
        // if PushToTalk drops the utterance), so the field never waits on them.
        finishSession()
    }

    /// Esc while talking: drop the utterance, send nothing.
    func cancel() {
        #if os(macOS)
        pushToTalk?.cancel()
        #endif
        finishSession()
    }

    private func finishSession() {
        isTalking = false
        partial = ""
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
