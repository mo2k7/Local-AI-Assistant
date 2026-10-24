//
//  OnboardingGate.swift
//  AIAgentUI
//
//  Redesign T13 (integration) for T12's first-run setup window.
//
//  The setup window shows before the panel while `didOnboard` is false. People who already
//  use the app are not sent through setup: when a Gemini key is already saved (the Keychain
//  item, or the legacy plaintext copy `APIKeyStore` migrates), `didOnboard` is set silently
//  (T13 decision, T12 open question 3). A key that only comes from the environment or the
//  backend's `.env` is not "saved", so setup still shows; it prefills the key and Check Key
//  finishes it.
//

import Foundation

#if os(macOS)

enum OnboardingGate {
    /// Same key as `@AppStorage("didOnboard")` (T12).
    static let didOnboardKey = "didOnboard"
    /// `APIKeyStore`'s legacy plaintext key (migrated into the Keychain on first read).
    static let legacyKeyDefaultsKey = "gemini_api_key"

    enum Decision: Equatable {
        /// Show the setup window; skip the startup permission prompts (setup asks on its own step).
        case showSetup
        /// Already set up: the panel and the usual startup checks.
        case showPanel
        /// An existing install with a saved key: record `didOnboard` and show the panel.
        case markOnboardedAndShowPanel
    }

    /// Pure decision (tested).
    static func decide(didOnboard: Bool, hasSavedKey: Bool) -> Decision {
        if didOnboard { return .showPanel }
        return hasSavedKey ? .markOnboardedAndShowPanel : .showSetup
    }

    /// Reads the flag and whether a key is saved (existence only; the key is never read),
    /// records `didOnboard` for an existing install, and returns what launch should show.
    @MainActor
    static func resolve(defaults: UserDefaults = .standard,
                        hasKeychainKey: () async -> Bool = { await APIKeyStore.shared.hasKey() }) async -> Decision {
        let didOnboard = defaults.bool(forKey: didOnboardKey)
        if didOnboard { return .showPanel }
        let legacy = defaults.string(forKey: legacyKeyDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let saved = !legacy.isEmpty ? true : await hasKeychainKey()
        let decision = decide(didOnboard: false, hasSavedKey: saved)
        if decision == .markOnboardedAndShowPanel {
            defaults.set(true, forKey: didOnboardKey)
        }
        return decision
    }

    /// Setup finished (Ready › Open AI Agent).
    static func markOnboarded(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: didOnboardKey)
    }
}
#endif
