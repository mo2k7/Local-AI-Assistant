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

@Test
func apiKeyValidationRejectsOAuthAccessTokens() {
    // The exact shape that silently broke backend start-up: an OAuth access
    // token pasted where an API key belongs. Google answers 401
    // ACCESS_TOKEN_TYPE_UNSUPPORTED, which the launcher could only report as a
    // generic "did not start in time".
    let message = APIKeyStore.validationMessage(for: "AQ.Ab8RN6JexampleTokenValue")
    #expect(message != nil)
    #expect(message?.contains("OAuth access token") == true)

    #expect(APIKeyStore.validationMessage(for: "ya29.a0ARexampleTokenValue") != nil)
}

@Test
func apiKeyValidationRejectsEmptyAndMalformedKeys() {
    #expect(APIKeyStore.validationMessage(for: "") != nil)
    #expect(APIKeyStore.validationMessage(for: "   ") != nil)
    #expect(APIKeyStore.validationMessage(for: "sk-not-a-google-key") != nil)
    // Right prefix, wrong length.
    #expect(APIKeyStore.validationMessage(for: "AIzaShort") != nil)
}

@Test
func apiKeyValidationAcceptsWellFormedStudioKey() {
    let key = "AIza" + String(repeating: "A", count: 35)  // 39 chars
    #expect(APIKeyStore.validationMessage(for: key) == nil)
}

@Test
func apiKeyValidationIgnoresSurroundingWhitespace() {
    let key = "  AIza" + String(repeating: "B", count: 35) + "\n"
    #expect(APIKeyStore.validationMessage(for: key) == nil)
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
        #expect(await store.hasKey() == false)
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
        #expect(await store.save("   ") == false)
        #expect(await store.hasKey() == false)
    }
}

@Test
func apiKeyStoreLoadReturnsNilWhenNothingStored() async {
    await withIsolatedStore { store in
        #expect(await store.load() == nil)
        #expect(await store.hasKey() == false)
    }
}

#endif
