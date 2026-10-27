//
//  SpeculativePrep.swift
//  AIAgentUI
//
//  Session 6 · Time to first token. After the owner pauses typing (1 s), the draft goes to the
//  backend (`prompt.prepare`), which embeds it for memory search, so recall is ready the moment
//  they press Send. One pending send at a time (a newer keystroke cancels it), nothing for
//  short drafts or an unchanged one, and nothing at all while the owner's "Prepare answers while
//  I type" setting (Settings › Privacy, on by default) is off. The draft is never stored.
//

import Foundation
import Observation

@MainActor @Observable
final class SpeculativePrep {
    static let shared = SpeculativePrep()
    static let defaultsKey = "prepareAnswersWhileTyping"
    static let minimumCharacters = 8

    /// The owner's setting (Settings › Privacy). On by default.
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.defaultsKey)
            if !isEnabled { pending?.cancel() }
        }
    }

    /// Sends `prompt.prepare` (set by the app; nil in tests and previews).
    @ObservationIgnored var send: (@MainActor (_ text: String, _ sessionID: String) async -> Void)?
    /// The chat the draft belongs to ("" for a new run).
    @ObservationIgnored var sessionID: @MainActor () -> String = { "" }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastSent: String?

    init(defaults: UserDefaults = .standard, pause: Duration = .milliseconds(1_000),
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.defaults = defaults
        self.pause = pause
        self.sleep = sleep
        isEnabled = defaults.object(forKey: Self.defaultsKey) as? Bool ?? true
    }

    /// The owner typed: (re)start the pause.
    func draftChanged(_ text: String) {
        pending?.cancel()
        pending = nil
        let draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, send != nil, draft.count >= Self.minimumCharacters, draft != lastSent else { return }
        let session = sessionID()
        pending = Task { @MainActor [weak self, pause, sleep] in
            await sleep(pause)
            guard !Task.isCancelled, let self, self.isEnabled, let send = self.send else { return }
            self.lastSent = draft
            await send(draft, session)
        }
    }
}
