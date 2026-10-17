#if os(macOS)

import Foundation
import Testing
@testable import AIAgentApp

/// Every Keychain-touching test uses a per-test random service name so it can
/// never read, overwrite or delete the production `com.aiagent.credentials`
/// entry (CLAUDE.md: "tests must not touch production Keychain entries").
private func makeIsolatedStore() -> APIKeyStore {
    APIKeyStore(
        service: "com.aiagent.tests.\(UUID().uuidString)",
        account: "gemini-api-key"
    )
}

/// Runs `body` against a throwaway store and always awaits its removal, so a
/// test run never leaves entries behind in the developer's login keychain.
/// (`defer { Task { … } }` would not be awaited before the process exits.)
private func withIsolatedStore(_ body: (APIKeyStore) async -> Void) async {
    let store = makeIsolatedStore()
    await body(store)
    _ = await store.delete()
}

// MARK: - Validation

// NOTE: assertions avoid `#expect(x == true/false)` and optional-chained
// comparisons — with the pinned swift-testing those pass vacuously.

@Test
func apiKeyIntegrityAcceptsKeysRegardlessOfVendorPrefix() {
    // Integrity is format-agnostic; whether Google accepts a key is decided by
    // asking Google (APIKeyVerifier), not by guessing from its first letters.
    for key in [
        "AIza" + String(repeating: "A", count: 35),
        "AQ.Ab8RN6J" + String(repeating: "b", count: 40),
        "some_other-vendor.key/" + String(repeating: "9", count: 20),
    ] {
        let problem = APIKeyStore.validationMessage(for: key)
        #expect(problem == nil, "rejected a well-formed key: \(problem ?? "")")
    }
}

@Test
func apiKeyIntegrityRejectsCorruptedOrMalformedInput() {
    let body = String(repeating: "k", count: 30)
    let bad: [String] = [
        "", "   ",
        "short",                              // too short to be any real key
        String(repeating: "x", count: 600),   // implausibly long
        "abc def" + body,                     // inner whitespace
        "abc\n" + body,                       // line break inside
        "abc\u{0007}" + body,                 // control character
        "abc\u{200B}" + body,                 // zero-width space (invisible paste junk)
        "abcé" + body,                        // non-ASCII
    ]
    for key in bad {
        #expect(APIKeyStore.validationMessage(for: key) != nil, "accepted malformed key")
    }
}

@Test
func apiKeyIntegrityMessagesNeverPrescribeAPrefix() {
    for key in ["", "short", "abc def" + String(repeating: "k", count: 30)] {
        let message = APIKeyStore.validationMessage(for: key) ?? ""
        #expect(!message.contains("AIza"))
        #expect(!message.contains("AQ."))
    }
}

@Test
func apiKeyIntegrityIgnoresSurroundingWhitespace() {
    let key = "  AIza" + String(repeating: "B", count: 35) + "\n"
    #expect(APIKeyStore.validationMessage(for: key) == nil)
}

@Test
func apiKeyStoreRefusesToStoreACorruptedKey() async {
    await withIsolatedStore { store in
        let saved = await store.save("abc\u{0007}" + String(repeating: "k", count: 30))
        #expect(!saved)
        let present = await store.hasKey()
        #expect(!present)
    }
}

// MARK: - Keychain round-trip

@Test
func apiKeyStoreRoundTripsThroughKeychain() async {
    await withIsolatedStore { store in
        let key = "AIza" + String(repeating: "C", count: 35)
        #expect(await store.save(key))
        #expect(await store.load() == key)
        #expect(await store.hasKey())
    }
}

@Test
func apiKeyStoreOverwritesAnExistingKey() async {
    await withIsolatedStore { store in
        let first = "AIza" + String(repeating: "D", count: 35)
        let second = "AIza" + String(repeating: "E", count: 35)
        #expect(await store.save(first))
        #expect(await store.save(second))
        #expect(await store.load() == second)
    }
}

@Test
func apiKeyStoreDeleteRemovesTheKey() async {
    await withIsolatedStore { store in
        let key = "AIza" + String(repeating: "F", count: 35)
        #expect(await store.save(key))
        #expect(await store.delete())
        #expect(await store.load() == nil)
        let stillPresent = await store.hasKey()
        #expect(!stillPresent)
    }
}

@Test
func apiKeyStoreTrimsWhitespaceBeforeStoring() async {
    await withIsolatedStore { store in
        let key = "AIza" + String(repeating: "G", count: 35)
        #expect(await store.save("  \(key)\n"))
        #expect(await store.load() == key)
    }
}

@Test
func apiKeyStoreRefusesToStoreAnEmptyKey() async {
    await withIsolatedStore { store in
        let savedBlank = await store.save("   ")
        #expect(!savedBlank)
        let stillPresent = await store.hasKey()
        #expect(!stillPresent)
    }
}

@Test
func apiKeyStoreLoadReturnsNilWhenNothingStored() async {
    await withIsolatedStore { store in
        #expect(await store.load() == nil)
        let stillPresent = await store.hasKey()
        #expect(!stillPresent)
    }
}

#endif
