#if os(macOS)

import Foundation
import Security
@testable import AIAgentApp

/// In-memory stand-in for the four `SecItem*` calls `APIKeyStore` makes, so
/// the store's real logic is tested without ever reaching securityd or the
/// owner's login keychain (CLAUDE.md: tests must not touch production Keychain
/// entries).
///
/// It reproduces the SecItem semantics the store relies on:
/// - `add` fails with `errSecDuplicateItem` when an item with the same primary
///   key (class, service, account, access group, synchronizable) exists.
/// - `update` / `copyMatching` / `delete` return `errSecItemNotFound` when the
///   query matches nothing; `update` rejects a search key (`kSecClass`) in the
///   changes with `errSecParam`.
/// - Every attribute in a query must equal the stored attribute. Control keys
///   (`kSecReturn*`, `kSecMatch*`, `kSecValueData`, `kSecUse*`) do not filter.
/// - A query without `kSecAttrSynchronizable` matches only non-synchronizable
///   items; `kSecAttrSynchronizableAny` matches both; an item added without the
///   attribute is stored as non-synchronizable.
/// - `copyMatching` hands back the item's data only for `kSecReturnData: true`
///   and a result pointer.
///
/// It also records every call so tests can pin the exact query dictionaries,
/// and can force a status per operation to drive the store's error paths.
final class InMemoryKeychain: KeychainItemOperations, @unchecked Sendable {

    enum Operation: String, Sendable {
        case add, update, copyMatching, delete
    }

    struct Call: @unchecked Sendable {
        let operation: Operation
        /// The query (or, for `add`, the attributes) exactly as passed.
        let query: [String: Any]
        /// `attributesToUpdate` for `update`, nil otherwise.
        let changes: [String: Any]?
        /// Whether the caller passed a result pointer (`copyMatching` only).
        let wantsResult: Bool
    }

    private let lock = NSLock()
    private var items: [[String: Any]] = []
    private var forced: [Operation: OSStatus] = [:]
    private var recorded: [Call] = []

    // MARK: - Test controls

    /// Every later call of `operation` returns `status` without touching the
    /// stored items (models a failing or silently ignored SecItem call).
    func force(_ operation: Operation, status: OSStatus) {
        lock.withLock { forced[operation] = status }
    }

    func clearForced() {
        lock.withLock { forced.removeAll() }
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    func resetCalls() {
        lock.withLock { recorded.removeAll() }
    }

    var itemCount: Int {
        lock.withLock { items.count }
    }

    /// Stored attributes of every item, for assertions on what was persisted.
    var storedItems: [[String: Any]] {
        lock.withLock { items }
    }

    /// Plants an item directly (e.g. a corrupted value written by something
    /// else), bypassing `add`.
    func plant(_ attributes: [String: Any]) {
        lock.withLock { items.append(Self.normalised(attributes)) }
    }

    // MARK: - KeychainItemOperations

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            recorded.append(Call(operation: .add, query: attributes, changes: nil, wantsResult: false))
            if let status = forced[.add] { return status }
            guard attributes[kSecClass as String] != nil,
                  attributes[kSecValueData as String] is Data else {
                return errSecParam
            }
            let item = Self.normalised(attributes)
            if items.contains(where: { Self.samePrimaryKey($0, item) }) {
                return errSecDuplicateItem
            }
            items.append(item)
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], attributesToUpdate: [String: Any]) -> OSStatus {
        lock.withLock {
            recorded.append(Call(operation: .update, query: query, changes: attributesToUpdate, wantsResult: false))
            if let status = forced[.update] { return status }
            if attributesToUpdate[kSecClass as String] != nil { return errSecParam }
            let hits = matchingIndices(query)
            guard !hits.isEmpty else { return errSecItemNotFound }
            var updated = items
            for index in hits {
                for (key, value) in attributesToUpdate { updated[index][key] = value }
            }
            for index in hits {
                let clash = updated.indices.contains {
                    $0 != index && Self.samePrimaryKey(updated[$0], updated[index])
                }
                if clash { return errSecDuplicateItem }
            }
            items = updated
            return errSecSuccess
        }
    }

    func copyMatching(_ query: [String: Any], result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        lock.withLock {
            recorded.append(Call(operation: .copyMatching, query: query, changes: nil, wantsResult: result != nil))
            if let status = forced[.copyMatching] { return status }
            guard let first = matchingIndices(query).first else { return errSecItemNotFound }
            if let result, Self.isTrue(query[kSecReturnData as String]) {
                result.pointee = items[first][kSecValueData as String] as AnyObject?
            }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            recorded.append(Call(operation: .delete, query: query, changes: nil, wantsResult: false))
            if let status = forced[.delete] { return status }
            let hits = Set(matchingIndices(query))
            guard !hits.isEmpty else { return errSecItemNotFound }
            items = items.enumerated().filter { !hits.contains($0.offset) }.map(\.element)
            return errSecSuccess
        }
    }

    // MARK: - Matching

    /// Keys that steer a SecItem call rather than describe the item.
    private static let controlKeys: Set<String> = Set([
        kSecReturnData, kSecReturnAttributes, kSecReturnRef, kSecReturnPersistentRef,
        kSecMatchLimit, kSecMatchSearchList, kSecMatchCaseInsensitive,
        kSecValueData, kSecValueRef, kSecValuePersistentRef,
        kSecUseKeychain, kSecUseDataProtectionKeychain, kSecUseAuthenticationContext,
    ].map { $0 as String })

    private static let primaryKeys: [String] = [
        kSecClass, kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup, kSecAttrSynchronizable,
    ].map { $0 as String }

    private func matchingIndices(_ query: [String: Any]) -> [Int] {
        items.indices.filter { Self.matches(items[$0], query) }
    }

    private static func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
        let syncKey = kSecAttrSynchronizable as String
        for (key, wanted) in query where !controlKeys.contains(key) {
            if key == syncKey, equal(wanted, kSecAttrSynchronizableAny) { continue }
            guard let stored = item[key], equal(stored, wanted) else { return false }
        }
        if query[syncKey] == nil, isTrue(item[syncKey]) { return false }
        return true
    }

    private static func samePrimaryKey(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
        primaryKeys.allSatisfy { key in
            switch (lhs[key], rhs[key]) {
            case (nil, nil): return true
            case let (l?, r?): return equal(l, r)
            default: return false
            }
        }
    }

    /// Stored items keep only item attributes and data; a missing
    /// synchronizable flag means "not synchronizable", as in the real keychain.
    private static func normalised(_ attributes: [String: Any]) -> [String: Any] {
        var item = attributes.filter {
            !controlKeys.contains($0.key) || $0.key == (kSecValueData as String)
        }
        if item[kSecAttrSynchronizable as String] == nil {
            item[kSecAttrSynchronizable as String] = kCFBooleanFalse
        }
        return item
    }

    private static func equal(_ lhs: Any, _ rhs: Any) -> Bool {
        CFEqual(lhs as CFTypeRef, rhs as CFTypeRef)
    }

    private static func isTrue(_ value: Any?) -> Bool {
        guard let value else { return false }
        return CFEqual(value as CFTypeRef, kCFBooleanTrue)
    }
}

#endif
