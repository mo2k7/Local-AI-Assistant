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
    // A real OAuth access token pasted where an API key belongs.
    let message = APIKeyStore.validationMessage(for: "ya29.a0ARexampleTokenValue")
    #expect(message != nil)
    #expect(message?.contains("OAuth access token") == true)
}

@Test
func apiKeyValidationExplainsGoogleCloudAQKeys() throws {
    // Google Cloud "AQ." keys are API keys, not access tokens — but the Gemini
    // API rejects them (verified live: 401 ACCESS_TOKEN_TYPE_UNSUPPORTED on
    // both the AI Studio and Vertex endpoints). The message must say what the
    // key is and where to get one that works, not mislabel it.
    // (Unwrapped first: optional-chained comparisons inside #expect were
    // observed to pass vacuously with this swift-testing version.)
    let message = try #require(APIKeyStore.validationMessage(for: "AQ.Ab8RN6JexampleKeyValue"))
    let mislabelled = message.contains("OAuth access token")
    let namesGoogleCloud = message.contains("Google Cloud")
    let pointsToAIStudio = message.contains("aistudio.google.com/apikey")
    #expect(!mislabelled)
    #expect(namesGoogleCloud)
    #expect(pointsToAIStudio)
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
