//
//  SkillModeStore.swift
//  AIAgentUI
//
//  Session 2 · The composer's Code · Research · Assistant pill, remembered per chat (owner
//  decision; default Assistant). Sent with each prompt as `skill_mode`; skills tagged with
//  `modes:` only show in those modes.
//

import Foundation

@MainActor
final class SkillModeStore: ObservableObject {
    static let shared = SkillModeStore()

    private let defaults: UserDefaults
    /// Bumped on every change so views that read `mode(for:)` refresh.
    @Published private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(_ sessionID: String) -> String { "skillMode.\(sessionID)" }

    /// Session 6: the composer reads this in its body (every keystroke and chat switch);
    /// remembered after the first read instead of asking `UserDefaults` each time.
    private var cache: [String: SkillMode] = [:]

    func mode(for sessionID: String?) -> SkillMode {
        guard let sessionID, !sessionID.isEmpty else { return .assistant }
        if let cached = cache[sessionID] { return cached }
        let mode = defaults.string(forKey: Self.key(sessionID)).flatMap(SkillMode.init(rawValue:)) ?? .assistant
        cache[sessionID] = mode
        return mode
    }

    func set(_ mode: SkillMode, for sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { return }
        defaults.set(mode.rawValue, forKey: Self.key(sessionID))
        cache[sessionID] = mode
        revision += 1
    }
}
