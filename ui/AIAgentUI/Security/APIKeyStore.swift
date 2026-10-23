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

/// The four `SecItem*` calls `APIKeyStore` makes, behind a seam so tests can
/// run the store's real logic against an in-memory keychain and never reach
/// securityd or the owner's login keychain. Each method takes the dictionary
/// exactly as `APIKeyStore` builds it; the production conformer passes it to
/// the Security framework unchanged.
protocol KeychainItemOperations: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributesToUpdate: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any], result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

/// Production backend: a straight pass-through to the Security framework.
struct SecItemKeychain: KeychainItemOperations {
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], attributesToUpdate: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
    }

    func copyMatching(_ query: [String: Any], result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        SecItemCopyMatching(query as CFDictionary, result)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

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

    /// Shared instance used by the app, on the real Keychain. Tests construct
    /// their own with an in-memory `keychain` so they never touch any Keychain.
    static let shared = APIKeyStore(keychain: SecItemKeychain())

    private let service: String
    private let account: String
    /// Where the `SecItem*` calls go. Deliberately no default: every store
    /// names its backend, so a test cannot reach the real Keychain by accident.
    let keychain: any KeychainItemOperations
    private let logger = Logger(subsystem: "com.aiagent", category: "APIKeyStore")

    /// UserDefaults key previously used to hold the key in plaintext. Read once
    /// for migration, then scrubbed.
    private let legacyDefaultsKey = "gemini_api_key"

    init(
        service: String = "com.aiagent.credentials",
        account: String = "gemini-api-key",
        keychain: any KeychainItemOperations
    ) {
        self.service = service
        self.account = account
        self.keychain = keychain
    }

    // MARK: - Public API

    /// Persists `key` to the Keychain, replacing any existing value.
    @discardableResult
    func save(_ key: String) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validationMessage(for: trimmed) == nil,
              let data = trimmed.data(using: .utf8) else {
            logger.warning("Refusing to store a malformed API key")
            return false
        }
        let success = await Task.detached(priority: .userInitiated) { [self] in
            // Read back what the Keychain now holds: a write is only a success
            // if the exact bytes come back.
            write(data) && read() == data
        }.value
        if success {
            logger.info("API key saved to Keychain (read-back verified)")
        } else {
            logger.warning("API key save failed or did not read back intact")
        }
        return success
    }

    /// Reads the key from the Keychain, or nil when absent/unreadable/corrupt.
    func load() async -> String? {
        let data = await Task.detached(priority: .userInitiated) { [self] in read() }.value
        guard let data, let key = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard Self.validationMessage(for: trimmed) == nil else {
            logger.warning("Stored API key failed its integrity check; ignoring it")
            return nil
        }
        return trimmed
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
           Self.validationMessage(for: legacy) == nil {
            if await save(legacy) {
                logger.info("Migrated API key from UserDefaults into the Keychain")
                scrubLegacyPlaintextCopy()
            }
            return legacy
        }

        for name in ["GOOGLE_API_KEY", "GEMINI_API_KEY"] {
            if let value = ProcessInfo.processInfo.environment[name]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               Self.validationMessage(for: value) == nil {
                return value
            }
        }

        return nil
    }

    // MARK: - Validation

    /// Plausible key lengths. Bounds only catch truncated/garbage pastes; real
    /// validity is decided by Google (`APIKeyVerifier`), never by a prefix.
    static let keyLengthRange = 20...512

    /// Format-agnostic integrity check (no vendor prefixes). Returns a
    /// user-facing problem, or nil when the value is structurally sound.
    /// Applied on save AND on every load, so a corrupted stored value is never
    /// handed to the backend.
    static func validationMessage(for key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter a key."
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return "That key contains spaces or line breaks. Paste it as a single line."
        }
        // Printable ASCII only: rejects control characters and invisible
        // paste junk (zero-width spaces, smart punctuation, non-breaking spaces).
        if trimmed.unicodeScalars.contains(where: { !(0x21...0x7E).contains($0.value) }) {
            return "That key contains hidden or special characters. Copy it again from its source."
        }
        if !keyLengthRange.contains(trimmed.count) {
            return trimmed.count < keyLengthRange.lowerBound
                ? "That key is too short — it may have been cut off when copying."
                : "That doesn't look like an API key (it's far too long)."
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
        // Update in place first: deleting before adding would lose the working
        // key whenever the add then failed.
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = keychain.update(match, attributesToUpdate: changes)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else {
            log("SecItemUpdate", status: updateStatus)
            return false
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecValueData as String: data,
        ]

        let status = keychain.add(query)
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
        let status = keychain.copyMatching(query, result: &result)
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

        let status = keychain.delete(query)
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
        return keychain.copyMatching(query, result: nil) == errSecSuccess
    }

    private func log(_ operation: String, status: OSStatus) {
        let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "Unknown error"
        logger.warning("\(operation) failed: \(message) (OSStatus \(status))")
    }
}

#endif
