#if os(macOS)

import Foundation
import Security
import Testing
@testable import AIAgentApp

// Opt-in check of `APIKeyStore` against the REAL Security framework, for
// confirming the in-memory fake's semantics on a developer Mac:
//
//     AIAGENT_UI_KEYCHAIN_TESTS=1 swift test --package-path ui \
//         --filter APIKeyStoreFileKeychain
//
// Skipped by default: it talks to securityd, which can block. It never uses
// the login keychain. Every call is pinned to a throwaway file keychain made
// in a temp directory (`kSecUseKeychain` on add, `kSecMatchSearchList` on
// the rest), and that keychain is deleted afterwards. Note that
// `SecKeychainCreate` lists the new keychain in the user's keychain search
// list until `SecKeychainDelete` removes it again.

private let keychainTestsOptedIn =
    ProcessInfo.processInfo.environment["AIAGENT_UI_KEYCHAIN_TESTS"] == "1"

/// Routes the production `SecItemKeychain` calls to one temporary file
/// keychain, so the default search list (and the login keychain) is never
/// consulted.
private final class TemporaryFileKeychain: KeychainItemOperations, @unchecked Sendable {
    struct CreateFailed: Error { let status: OSStatus }

    private let directory: URL
    private let keychain: SecKeychain
    private let real = SecItemKeychain()

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aiagent-keychain-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("tests.keychain-db").path
        let password = UUID().uuidString
        var created: SecKeychain?
        let status = password.withCString { pointer in
            SecKeychainCreate(path, UInt32(strlen(pointer)), pointer, false, nil, &created)
        }
        guard status == errSecSuccess, let created else {
            try? FileManager.default.removeItem(at: directory)
            throw CreateFailed(status: status)
        }
        keychain = created
    }

    func destroy() {
        SecKeychainDelete(keychain)
        try? FileManager.default.removeItem(at: directory)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        var attributes = attributes
        attributes[kSecUseKeychain as String] = keychain
        return real.add(attributes)
    }

    func update(_ query: [String: Any], attributesToUpdate: [String: Any]) -> OSStatus {
        real.update(scoped(query), attributesToUpdate: attributesToUpdate)
    }

    func copyMatching(_ query: [String: Any], result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        real.copyMatching(scoped(query), result: result)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        real.delete(scoped(query))
    }

    private func scoped(_ query: [String: Any]) -> [String: Any] {
        var query = query
        query[kSecMatchSearchList as String] = [keychain]
        return query
    }
}

@Suite(
    .enabled(if: keychainTestsOptedIn, "opt-in: set AIAGENT_UI_KEYCHAIN_TESTS=1 (real Security framework, temp file keychain)"),
    .serialized
)
struct APIKeyStoreFileKeychainTests {

    @Test
    func roundTripOverwriteAndDeleteOnARealFileKeychain() async throws {
        let backend = try TemporaryFileKeychain()
        defer { backend.destroy() }
        let store = APIKeyStore(service: "com.aiagent.tests.\(UUID().uuidString)", keychain: backend)
        let first = "AIza" + String(repeating: "T", count: 35)
        let second = "AIza" + String(repeating: "U", count: 35)

        #expect(await store.load() == nil)
        let presentBefore = await store.hasKey()
        #expect(!presentBefore)

        #expect(await store.save(first))   // update miss -> add
        #expect(await store.load() == first)
        #expect(await store.hasKey())

        #expect(await store.save(second))  // update in place
        #expect(await store.load() == second)

        #expect(await store.delete())
        #expect(await store.load() == nil)
        #expect(await store.delete())      // already gone is still success
    }
}

#endif
