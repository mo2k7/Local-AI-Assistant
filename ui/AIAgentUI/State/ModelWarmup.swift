//
//  ModelWarmup.swift
//  AIAgentUI
//
//  Session 6 · Time to first token. When the owner starts typing, the backend opens its
//  connection to the model provider (`model.warm`), so pressing Send doesn't wait on a TCP +
//  TLS handshake. At most once every 25 s, only on a backend that offers it; it costs no
//  tokens and never shows anything.
//

import Foundation

@MainActor
final class ModelWarmup {
    static let shared = ModelWarmup()
    static let interval: Duration = .seconds(25)

    /// Sends `model.warm` (set by the app; nil in tests and previews).
    var send: (@MainActor () async -> Void)?
    private var last: ContinuousClock.Instant?
    private let now: () -> ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    /// The owner typed into a composer.
    func ownerIsTyping() {
        guard let send else { return }
        let time = now()
        if let last, time - last < Self.interval { return }
        last = time
        Task { await send() }
    }
}
