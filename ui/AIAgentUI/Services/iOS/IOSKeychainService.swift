//
//  IOSKeychainService.swift
//  AIAgentUI
//
//  Secure API key storage using the iOS Keychain.
//  Provides save/load/delete with automatic migration from UserDefaults.
//

#if os(iOS)

import Foundation
import Security
import os.log

/// Secure API key storage using the iOS Keychain.
///
/// Security properties:
/// - kSecAttrAccessible: afterFirstUnlockThisDeviceOnly (survives reboot, not in backups)
/// - kSecAttrSynchronizable: false (not synced to iCloud Keychain)
/// - Keys are device-local and encrypted by the Secure Enclave
@MainActor
final class IOSKeychainService: Sendable {
    static let shared = IOSKeychainService()

    private nonisolated let service = "com.aiagent.credentials"
    private nonisolated let apiKeyAccount = "gemini-api-key"
    private nonisolated let logger = Logger(subsystem: "com.aiagent", category: "Keychain")

    /// UserDefaults key used by the rest of the app for the Gemini API key.
    private nonisolated let userDefaultsKey = "gemini_api_key"

    /// Flag to ensure migration runs only once per launch.
    private var hasMigrated = false

    private init() {}

    // MARK: - API Key Operations

    /// Save API key to Keychain. Overwrites if exists.
    /// The synchronous `Sec*` calls are dispatched off the main actor. (M-5)
    @discardableResult
    nonisolated func saveAPIKey(_ key: String) async -> Bool {
        guard let data = key.data(using: .utf8) else {
            logger.warning("Failed to encode API key as UTF-8 data")
            return false
        }
        let account = apiKeyAccount
        let success = await Task.detached { [self] in save(data: data, account: account) }.value
        if success {
            logger.info("API key saved to Keychain")
        }
        return success
    }

    /// Load API key from Keychain. Returns nil if not found.
    nonisolated func loadAPIKey() async -> String? {
        let account = apiKeyAccount
        guard let data = await Task.detached { [self] in load(account: account) }.value else { return nil }
        guard let key = String(data: data, encoding: .utf8) else {
            logger.warning("Failed to decode API key data as UTF-8 string")
            return nil
        }
        return key
    }

    /// Delete API key from Keychain.
    @discardableResult
    nonisolated func deleteAPIKey() async -> Bool {
        let account = apiKeyAccount
        let success = await Task.detached { [self] in delete(account: account) }.value
        if success {
            logger.info("API key deleted from Keychain")
        }
        return success
    }

    /// Check if API key exists without loading it.
    nonisolated func hasAPIKey() async -> Bool {
        let account = apiKeyAccount
        return await Task.detached { [self] in exists(account: account) }.value
    }

    // MARK: - Migration

    /// Migrate API key from UserDefaults to Keychain (one-time).
    /// Reads from UserDefaults "gemini_api_key", saves to Keychain,
    /// then KEEPS the UserDefaults copy for App Group sharing with widgets.
    func migrateFromUserDefaultsIfNeeded() async {
        guard !hasMigrated else { return }
        hasMigrated = true

        // Skip if Keychain already has the key.
        guard await !hasAPIKey() else {
            logger.info("Keychain already contains API key; migration skipped")
            return
        }

        // Try standard UserDefaults first, then App Group suite.
        let standardKey = UserDefaults.standard.string(forKey: userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appGroupKey = UserDefaults(suiteName: AppGroupStorage.suiteName)?
            .string(forKey: userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let existingKey = [standardKey, appGroupKey]
            .compactMap({ $0 })
            .first(where: { !$0.isEmpty }) else {
            logger.info("No API key in UserDefaults to migrate")
            return
        }

        if await saveAPIKey(existingKey) {
            logger.info("Migrated API key from UserDefaults to Keychain (UserDefaults copy kept for App Group sharing)")
            // Intentionally NOT deleting from UserDefaults — widgets and
            // extensions read the key from the App Group container.
        } else {
            logger.warning("Failed to migrate API key from UserDefaults to Keychain")
        }
    }

    /// Load API key with fallback chain:
    /// 1. Keychain (primary, secure)
    /// 2. UserDefaults "gemini_api_key" (fallback, for migration)
    /// 3. Environment variables GOOGLE_API_KEY / GEMINI_API_KEY
    /// Returns nil if none found.
    nonisolated func resolveAPIKey() async -> String? {
        // 1. Keychain (primary)
        if let key = await loadAPIKey(), !key.isEmpty {
            return key
        }

        // 2. UserDefaults fallback (standard then App Group)
        let standardKey = UserDefaults.standard.string(forKey: userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appGroupKey = UserDefaults(suiteName: AppGroupStorage.suiteName)?
            .string(forKey: userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let udKey = [standardKey, appGroupKey]
            .compactMap({ $0 })
            .first(where: { !$0.isEmpty }) {
            // Opportunistically save to Keychain for next time.
            await saveAPIKey(udKey)
            return udKey
        }

        // 3. Environment variables
        let envKeys = ["GOOGLE_API_KEY", "GEMINI_API_KEY"]
        for envName in envKeys {
            if let envValue = ProcessInfo.processInfo.environment[envName]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !envValue.isEmpty {
                return envValue
            }
        }

        return nil
    }

    // MARK: - Validation

    /// Basic format check: Google API keys start with "AIza" and are ~39 chars.
    func isValidKeyFormat(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // Google API keys are typically 39 characters starting with "AIza"
        return trimmed.hasPrefix("AIza") && (35...45).contains(trimmed.count)
    }

    // MARK: - Private Keychain Helpers

    /// Save data to the Keychain for the given account.
    /// Deletes any existing item first to handle updates cleanly.
    nonisolated private func save(data: Data, account: String) -> Bool {
        // Delete existing item first (SecItemAdd fails with errSecDuplicateItem otherwise).
        _ = delete(account: account)

        let query: [String: Any] = [
            kSecClass as String:              kSecClassGenericPassword,
            kSecAttrService as String:        service,
            kSecAttrAccount as String:        account,
            kSecAttrAccessible as String:     kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecValueData as String:          data
        ]

        let status = SecItemAdd(query as CFDictionary, nil)

        if status != errSecSuccess {
            logKeychainError("SecItemAdd", status: status)
            return false
        }
        return true
    }

    /// Load data from the Keychain for the given account.
    nonisolated private func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String:              kSecClassGenericPassword,
            kSecAttrService as String:        service,
            kSecAttrAccount as String:        account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecReturnData as String:         kCFBooleanTrue!,
            kSecMatchLimit as String:         kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        if status != errSecSuccess {
            logKeychainError("SecItemCopyMatching", status: status)
            return nil
        }

        return result as? Data
    }

    /// Delete an item from the Keychain for the given account.
    nonisolated private func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String:              kSecClassGenericPassword,
            kSecAttrService as String:        service,
            kSecAttrAccount as String:        account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!
        ]

        let status = SecItemDelete(query as CFDictionary)

        if status == errSecItemNotFound {
            // Nothing to delete; consider this a success.
            return true
        }

        if status != errSecSuccess {
            logKeychainError("SecItemDelete", status: status)
            return false
        }
        return true
    }

    /// Check whether an item exists in the Keychain without loading its data.
    nonisolated private func exists(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String:              kSecClassGenericPassword,
            kSecAttrService as String:        service,
            kSecAttrAccount as String:        account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecReturnData as String:         kCFBooleanFalse!
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    // MARK: - Error Logging

    /// Logs a Keychain error at warning level with the human-readable description.
    nonisolated private func logKeychainError(_ operation: String, status: OSStatus) {
        let message: String
        if let cfMessage = SecCopyErrorMessageString(status, nil) {
            message = cfMessage as String
        } else {
            message = "Unknown error"
        }
        logger.warning("\(operation) failed: \(message) (OSStatus \(status))")
    }
}

#endif
