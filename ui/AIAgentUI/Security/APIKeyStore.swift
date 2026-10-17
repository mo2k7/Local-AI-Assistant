//
//  APIKeyStore.swift
//  AIAgentUI
//
//  Keychain-backed storage for the Gemini API key on macOS.
//  The iOS slice has its own equivalent (`IOSKeychainService`); this is the
//  macOS counterpart, deliberately using the SAME Keychain item coordinates
//  so a key written on one platform is readable by the other.
//
//  Status: Active - replaces plaintext UserDefaults storage of the API key.
//

#if os(macOS)

import Foundation
import Security
import os.log

/// Secure storage for the Gemini API key, backed by the macOS Keychain.
///
/// Security properties:
/// - Stored as a generic password under `com.aiagent.credentials` / `gemini-api-key`.
/// - `kSecAttrSynchronizable: false` — never leaves this Mac via iCloud Keychain.
/// - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — device-local, excluded
///   from backups, readable by the backend launcher after the first unlock.
///
/// Why the *legacy* (file-based) Keychain and not the data-protection Keychain:
/// this app ships with `com.apple.security.app-sandbox = false` and no
/// `keychain-access-groups` entitlement (see `App/AIAgent.entitlements`).
/// `kSecUseDataProtectionKeychain` would fail those calls with
/// `errSecMissingEntitlement` (-34018), so we stay on the legacy keychain,
/// which an unsandboxed app may use with no entitlement at all.
///
/// All `Sec*` calls are synchronous and may block on a Keychain ACL prompt
/// (macOS asks for permission when the app's code identity changes), so every
/// public entry point hops off the caller's actor before touching them.
final class APIKeyStore: @unchecked Sendable {

    /// Shared instance used by the app. Tests should construct their own with a
    /// distinct `service` so they never touch the production Keychain entry.
    static let shared = APIKeyStore()

    private let service: String
    private let account: String
    private let logger = Logger(subsystem: "com.aiagent", category: "APIKeyStore")

    /// UserDefaults key previously used to hold the key in plaintext. Read once
    /// for migration, then scrubbed.
    private let legacyDefaultsKey = "gemini_api_key"

    init(
        service: String = "com.aiagent.credentials",
        account: String = "gemini-api-key"
    ) {
        self.service = service
        self.account = account
    }

    // MARK: - Public API

    /// Persists `key` to the Keychain, replacing any existing value.
    @discardableResult
    func save(_ key: String) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !trimmed.isEmpty else {
            logger.warning("Refusing to store an empty API key")
            return false
        }
        let success = await Task.detached(priority: .userInitiated) { [self] in
            write(data)
        }.value
        if success {
            logger.info("API key saved to Keychain")
        }
        return success
    }

    /// Reads the key from the Keychain, or nil when absent/unreadable.
    func load() async -> String? {
        let data = await Task.detached(priority: .userInitiated) { [self] in read() }.value
        guard let data, let key = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Removes the key from the Keychain and scrubs any legacy plaintext copy.
    @discardableResult
    func delete() async -> Bool {
        let success = await Task.detached(priority: .userInitiated) { [self] in erase() }.value
        if success {
            logger.info("API key deleted from Keychain")
        }
        scrubLegacyPlaintextCopy()
        return success
    }

    /// True when a key is stored, without reading its value.
    func hasKey() async -> Bool {
        await Task.detached(priority: .userInitiated) { [self] in exists() }.value
    }

    /// Resolution order used at launch:
    ///   1. Keychain (the only place we ever write).
    ///   2. Legacy plaintext `UserDefaults` — migrated into the Keychain and
    ///      then scrubbed, so an existing install upgrades transparently.
    ///   3. `GOOGLE_API_KEY` / `GEMINI_API_KEY` from the process environment
    ///      (developer workflow: `swift build` launched from a shell).
    ///
    /// Note the backend's own `.env` file is deliberately NOT consulted here.
    /// It remains the backend's last-resort fallback; a key configured in
    /// Settings is passed to the child as `GOOGLE_API_KEY`, which wins because
    /// `load_dotenv()` does not override variables already in the environment.
    func resolve() async -> String? {
        if let stored = await load() {
            return stored
        }

        if let legacy = UserDefaults.standard.string(forKey: legacyDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            if await save(legacy) {
                logger.info("Migrated API key from UserDefaults into the Keychain")
                scrubLegacyPlaintextCopy()
            }
            return legacy
        }

        for name in ["GOOGLE_API_KEY", "GEMINI_API_KEY"] {
            if let value = ProcessInfo.processInfo.environment[name]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }

        return nil
    }

    // MARK: - Validation

    /// Shape check for a Google AI Studio key.
    ///
    /// This exists because the failure it catches is silent and expensive: a
    /// credential the Gemini API won't accept is taken by every local code
    /// path and only rejected by Google at backend startup, seconds later and
    /// far from this field.
    /// - `AQ.…` is a newer-format Google Cloud API key. Gemini rejects it with
    ///   `401 ACCESS_TOKEN_TYPE_UNSUPPORTED` (verified on both the AI Studio and
    ///   Vertex endpoints), so it is not an OAuth token — but it won't work here.
    /// - `ya29.…` is a real (short-lived) OAuth access token.
    static func validationMessage(for key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter a key."
        }
        if trimmed.hasPrefix("AQ.") {
            return "That's a Google Cloud API key (starts with \"AQ.\"), which the Gemini API "
                + "doesn't accept. Create a Gemini key at aistudio.google.com/apikey — "
                + "it starts with \"AIza\"."
        }
        if trimmed.hasPrefix("ya29.") {
            return "That's an OAuth access token, not an API key. "
                + "Create a key at aistudio.google.com/apikey — it starts with \"AIza\"."
        }
        if !trimmed.hasPrefix("AIza") {
            return "Gemini API keys start with \"AIza\". Check the key you pasted."
        }
        if !(35...45).contains(trimmed.count) {
            return "That key looks the wrong length — Gemini API keys are about 39 characters."
        }
        if trimmed.contains(where: { $0.isWhitespace }) {
            return "That key contains whitespace. Paste it without line breaks."
        }
        return nil
    }

    // MARK: - Legacy cleanup

    /// Deletes the plaintext copy that older builds wrote to
    /// `~/Library/Preferences/com.aiagent.AIAgentApp.plist`.
    private func scrubLegacyPlaintextCopy() {
        guard UserDefaults.standard.object(forKey: legacyDefaultsKey) != nil else { return }
        UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        logger.info("Removed plaintext API key copy from UserDefaults")
    }

    // MARK: - Keychain primitives

    private func write(_ data: Data) -> Bool {
        // SecItemAdd fails with errSecDuplicateItem if an entry already exists,
        // so replace rather than update — the ACL is reset alongside the value.
        _ = erase()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecValueData as String: data,
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            log("SecItemAdd", status: status)
            return false
        }
        return true
    }

    private func read() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecReturnData as String: kCFBooleanTrue!,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            log("SecItemCopyMatching", status: status)
            return nil
        }
        return result as? Data
    }

    private func erase() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]

        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess else {
            log("SecItemDelete", status: status)
            return false
        }
        return true
    }

    private func exists() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecReturnData as String: kCFBooleanFalse!,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    private func log(_ operation: String, status: OSStatus) {
        let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "Unknown error"
        logger.warning("\(operation) failed: \(message) (OSStatus \(status))")
    }
}

#endif
