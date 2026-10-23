#if os(macOS)

import Foundation
import Testing
@testable import AIAgentApp

/// Every store-behaviour test runs against an in-memory `InMemoryKeychain`, so
/// no test ever reads or writes the owner's login keychain or waits on
/// securityd (CLAUDE.md: "tests must not touch production Keychain entries").
/// The exact dictionaries the production `SecItemKeychain` would receive are
/// pinned below, so the security attributes are still verified.
private func makeStore(
    service: String = "com.aiagent.tests.store",
    account: String = "gemini-api-key"
) -> (APIKeyStore, InMemoryKeychain) {
    let keychain = InMemoryKeychain()
    return (APIKeyStore(service: service, account: account, keychain: keychain), keychain)
}

private func validKey(_ fill: Character) -> String {
    "AIza" + String(repeating: fill, count: 35)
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

// MARK: - Store behaviour (in-memory keychain)

@Test
func apiKeyStoreRefusesToStoreACorruptedKey() async {
    let (store, keychain) = makeStore()
    let saved = await store.save("abc\u{0007}" + String(repeating: "k", count: 30))
    #expect(!saved)
    let present = await store.hasKey()
    #expect(!present)
    // A malformed key never reaches a write call at all.
    #expect(!keychain.calls.contains { $0.operation == .add || $0.operation == .update })
}

@Test
func apiKeyStoreRoundTripsThroughKeychain() async {
    let (store, keychain) = makeStore()
    let key = validKey("C")
    #expect(await store.save(key))
    #expect(await store.load() == key)
    #expect(await store.hasKey())
    #expect(keychain.itemCount == 1)
}

@Test
func apiKeyStoreFirstSaveFallsBackFromUpdateToAdd() async {
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("C")))
    // update (not found) -> add -> read-back.
    #expect(keychain.calls.map(\.operation) == [.update, .add, .copyMatching])
}

@Test
func apiKeyStoreOverwritesAnExistingKeyInPlace() async {
    let (store, keychain) = makeStore()
    let first = validKey("D")
    let second = validKey("E")
    #expect(await store.save(first))
    keychain.resetCalls()
    #expect(await store.save(second))
    #expect(await store.load() == second)
    // Updated in place: no delete-then-add window, still exactly one item.
    #expect(!keychain.calls.contains { $0.operation == .add || $0.operation == .delete })
    #expect(keychain.itemCount == 1)
}

@Test
func apiKeyStoreDeleteRemovesTheKey() async {
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("F")))
    #expect(await store.delete())
    #expect(await store.load() == nil)
    let stillPresent = await store.hasKey()
    #expect(!stillPresent)
    #expect(keychain.itemCount == 0)
}

@Test
func apiKeyStoreDeleteOfAnAbsentKeySucceeds() async {
    let (store, _) = makeStore()
    // errSecItemNotFound on delete means "already gone", which is success.
    #expect(await store.delete())
}

@Test
func apiKeyStoreDeleteReportsARealFailure() async {
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("F")))
    keychain.force(.delete, status: errSecInteractionNotAllowed)
    let deleted = await store.delete()
    #expect(!deleted)
}

@Test
func apiKeyStoreTrimsWhitespaceBeforeStoring() async throws {
    let (store, keychain) = makeStore()
    let key = validKey("G")
    #expect(await store.save("  \(key)\n"))
    #expect(await store.load() == key)
    let item = try #require(keychain.storedItems.first)
    let stored = try #require(item[kSecValueData as String] as? Data)
    #expect(stored == Data(key.utf8))
}

@Test
func apiKeyStoreRefusesToStoreAnEmptyKey() async {
    let (store, keychain) = makeStore()
    let savedBlank = await store.save("   ")
    #expect(!savedBlank)
    let stillPresent = await store.hasKey()
    #expect(!stillPresent)
    #expect(keychain.itemCount == 0)
}

@Test
func apiKeyStoreLoadReturnsNilWhenNothingStored() async {
    let (store, _) = makeStore()
    #expect(await store.load() == nil)
    let stillPresent = await store.hasKey()
    #expect(!stillPresent)
}

@Test
func apiKeyStoreDoesNotFallBackToAddWhenUpdateFailsForAnotherReason() async {
    let (store, keychain) = makeStore()
    let original = validKey("H")
    #expect(await store.save(original))
    keychain.force(.update, status: errSecInteractionNotAllowed)
    keychain.resetCalls()
    let saved = await store.save(validKey("I"))
    #expect(!saved)
    // The working key is kept: no add, no delete.
    #expect(keychain.calls.map(\.operation) == [.update])
    keychain.clearForced()
    #expect(await store.load() == original)
}

@Test
func apiKeyStoreReportsAFailedAdd() async {
    let (store, keychain) = makeStore()
    keychain.force(.add, status: errSecAuthFailed)
    let saved = await store.save(validKey("J"))
    #expect(!saved)
    #expect(keychain.itemCount == 0)
}

@Test
func apiKeyStoreReportsADuplicateOnAddAsFailure() async {
    // An item appears between the not-found update and the add (a race):
    // the add then fails with errSecDuplicateItem and save reports false.
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("K")))
    keychain.force(.update, status: errSecItemNotFound)
    let saved = await store.save(validKey("L"))
    #expect(!saved)
    keychain.clearForced()
    #expect(await store.load() == validKey("K"))
}

@Test
func apiKeyStoreSaveIsOnlyASuccessIfTheBytesReadBack() async {
    // A write the keychain claims succeeded but did not apply must not be
    // reported as saved.
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("M")))
    keychain.force(.update, status: errSecSuccess)  // "succeeds" without applying
    let saved = await store.save(validKey("N"))
    #expect(!saved)
}

@Test
func apiKeyStoreIgnoresACorruptedStoredValue() async {
    let (store, keychain) = makeStore()
    keychain.plant([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.tests.store",
        kSecAttrAccount as String: "gemini-api-key",
        kSecValueData as String: Data(("abc\u{200B}" + String(repeating: "k", count: 30)).utf8),
    ])
    #expect(await store.load() == nil)
}

@Test
func apiKeyStoreIgnoresANonUTF8StoredValue() async {
    let (store, keychain) = makeStore()
    keychain.plant([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.tests.store",
        kSecAttrAccount as String: "gemini-api-key",
        kSecValueData as String: Data([0xFF, 0xFE, 0xFD] + Array(repeating: 0x41, count: 30)),
    ])
    #expect(await store.load() == nil)
}

@Test
func apiKeyStoreNeverReadsASynchronizableOrForeignItem() async {
    // Only the non-synchronizable item at exactly this service/account is ours.
    let (store, keychain) = makeStore()
    keychain.plant([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.tests.store",
        kSecAttrAccount as String: "gemini-api-key",
        kSecAttrSynchronizable as String: kCFBooleanTrue!,
        kSecValueData as String: Data(validKey("S").utf8),
    ])
    keychain.plant([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.tests.other",
        kSecAttrAccount as String: "gemini-api-key",
        kSecValueData as String: Data(validKey("O").utf8),
    ])
    #expect(await store.load() == nil)
    let present = await store.hasKey()
    #expect(!present)
    // Saving adds our own item next to them; neither foreign item changes.
    #expect(await store.save(validKey("P")))
    #expect(await store.load() == validKey("P"))
    #expect(keychain.itemCount == 3)
    // Deleting removes only ours.
    #expect(await store.delete())
    #expect(keychain.itemCount == 2)
}

@Test
func apiKeyStoreTreatsAKeychainReadErrorAsNoKey() async {
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("Q")))
    keychain.force(.copyMatching, status: errSecInteractionNotAllowed)
    #expect(await store.load() == nil)
    let present = await store.hasKey()
    #expect(!present)
}

@Test
func apiKeyStoreHasKeyNeverRequestsTheSecret() async throws {
    let (store, keychain) = makeStore()
    #expect(await store.save(validKey("R")))
    keychain.resetCalls()
    #expect(await store.hasKey())
    #expect(keychain.calls.count == 1)
    let call = try #require(keychain.calls.first)
    #expect(call.operation == .copyMatching)
    #expect(!call.wantsResult)
    let returnData = try #require(call.query[kSecReturnData as String])
    #expect(!CFEqual(returnData as CFTypeRef, kCFBooleanTrue))
}

// MARK: - Production query dictionaries (pinned, no keychain involved)

/// Deterministic rendering of a SecItem dictionary using the raw CF values the
/// Security framework receives, e.g. `svce=com.aiagent.credentials`.
/// A changed constant, an added/removed key, or a Bool/String/Data type change
/// all change this string.
private func render(_ dictionary: [String: Any]) -> String {
    dictionary.keys.sorted().map { key -> String in
        let value = dictionary[key]! as CFTypeRef
        let type = CFGetTypeID(value)
        let rendered: String
        if type == CFBooleanGetTypeID() {
            rendered = "bool:\(CFBooleanGetValue((value as! CFBoolean)))"
        } else if type == CFStringGetTypeID() {
            rendered = "str:\(value as! String)"
        } else if type == CFDataGetTypeID() {
            rendered = "data:\(String(decoding: value as! Data, as: UTF8.self))"
        } else {
            rendered = "other(\(type)):\(value)"
        }
        return "\(key)=\(rendered)"
    }.joined(separator: ";")
}

/// Structural equality on top of the rendering: identical key sets, and every
/// value identical by CF type and `CFEqual`.
private func expectIdentical(
    _ actual: [String: Any], _ expected: [String: Any], _ label: String
) {
    #expect(Set(actual.keys) == Set(expected.keys), "\(label): key set differs")
    for (key, want) in expected {
        guard let got = actual[key] else { continue }
        #expect(CFGetTypeID(got as CFTypeRef) == CFGetTypeID(want as CFTypeRef),
                "\(label)[\(key)]: CF type differs")
        #expect(CFEqual(got as CFTypeRef, want as CFTypeRef), "\(label)[\(key)]: value differs")
    }
}

@Test
func apiKeyStoreProductionQueryDictionariesArePinned() async throws {
    // Default coordinates = the production item (`APIKeyStore.shared`), but
    // backed by the in-memory keychain, so nothing real is touched.
    let keychain = InMemoryKeychain()
    let store = APIKeyStore(keychain: keychain)
    let key = validKey("Z")
    let data = Data(key.utf8)

    #expect(await store.save(key))     // update(miss) -> add -> read-back
    #expect(await store.save(key))     // update(hit)  -> read-back
    #expect(await store.load() == key) // read
    #expect(await store.hasKey())      // exists
    #expect(await store.delete())      // delete

    let calls = keychain.calls
    #expect(calls.map(\.operation) == [
        .update, .add, .copyMatching,
        .update, .copyMatching,
        .copyMatching,
        .copyMatching,
        .delete,
    ])
    try #require(calls.count == 8)

    let match: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.credentials",
        kSecAttrAccount as String: "gemini-api-key",
        kSecAttrSynchronizable as String: kCFBooleanFalse!,
    ]
    let changes: [String: Any] = [
        kSecValueData as String: data,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.credentials",
        kSecAttrAccount as String: "gemini-api-key",
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        kSecAttrSynchronizable as String: kCFBooleanFalse!,
        kSecValueData as String: data,
    ]
    let read: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.credentials",
        kSecAttrAccount as String: "gemini-api-key",
        kSecAttrSynchronizable as String: kCFBooleanFalse!,
        kSecReturnData as String: kCFBooleanTrue!,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    let exists: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aiagent.credentials",
        kSecAttrAccount as String: "gemini-api-key",
        kSecAttrSynchronizable as String: kCFBooleanFalse!,
        kSecReturnData as String: kCFBooleanFalse!,
    ]

    // Structural pins against the Security constants.
    expectIdentical(calls[0].query, match, "update.query")
    expectIdentical(try #require(calls[0].changes), changes, "update.changes")
    expectIdentical(calls[1].query, add, "add")
    expectIdentical(calls[2].query, read, "read-back")
    expectIdentical(calls[3].query, match, "update#2.query")
    expectIdentical(try #require(calls[3].changes), changes, "update#2.changes")
    expectIdentical(calls[4].query, read, "read-back#2")
    expectIdentical(calls[5].query, read, "load")
    expectIdentical(calls[6].query, exists, "hasKey")
    expectIdentical(calls[7].query, match, "delete")

    // Raw-value pins: what securityd actually receives, independent of how
    // the constants are spelled in Swift.
    #expect(render(calls[0].query)
        == "acct=str:gemini-api-key;class=str:genp;svce=str:com.aiagent.credentials;sync=bool:false")
    #expect(render(try #require(calls[0].changes))
        == "pdmn=str:cku;v_Data=data:\(key)")
    #expect(render(calls[1].query)
        == "acct=str:gemini-api-key;class=str:genp;pdmn=str:cku;svce=str:com.aiagent.credentials;sync=bool:false;v_Data=data:\(key)")
    #expect(render(calls[2].query)
        == "acct=str:gemini-api-key;class=str:genp;m_Limit=str:m_LimitOne;r_Data=bool:true;svce=str:com.aiagent.credentials;sync=bool:false")
    #expect(render(calls[6].query)
        == "acct=str:gemini-api-key;class=str:genp;r_Data=bool:false;svce=str:com.aiagent.credentials;sync=bool:false")
    #expect(render(calls[7].query)
        == "acct=str:gemini-api-key;class=str:genp;svce=str:com.aiagent.credentials;sync=bool:false")

    // Result pointers exactly as before: read passes one, exists passes nil.
    #expect(calls[2].wantsResult)
    #expect(calls[5].wantsResult)
    #expect(!calls[6].wantsResult)
}

@Test
func apiKeyStoreSharedInstanceUsesTheRealSecItemBackend() {
    // Constructing/inspecting `shared` performs no Keychain call.
    #expect(APIKeyStore.shared.keychain is SecItemKeychain)
}

#endif
