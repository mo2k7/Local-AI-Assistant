#if os(macOS)

import Foundation
import Testing
@testable import AIAgentApp

// Assertions avoid `#expect(x == true/false)`: with the pinned swift-testing
// those pass vacuously. Compare enums / strings, or assert bare Bools.

private actor RequestLog {
    var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
}

private struct StubLoader: HTTPDataLoading {
    let log = RequestLog()
    let respond: @Sendable (URLRequest) throws -> (Int, String)

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        await log.record(request)
        let (status, body) = try respond(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}

private let sampleKey = "test-key-" + String(repeating: "q", count: 30)

@Test
func verifierAcceptsKeyGoogleAccepts() async {
    let loader = StubLoader { _ in (200, #"{"models":[]}"#) }
    let result = await APIKeyVerifier(loader: loader).verify(sampleKey)
    #expect(result == .valid)
}

@Test
func verifierSendsKeyInHeaderNeverInURL() async throws {
    let loader = StubLoader { _ in (200, "{}") }
    _ = await APIKeyVerifier(loader: loader).verify(sampleKey)
    let request = try #require(await loader.log.requests.first)
    #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == sampleKey)
    let url = request.url?.absoluteString ?? ""
    #expect(!url.contains(sampleKey))
    #expect(request.url?.host == "generativelanguage.googleapis.com")
}

@Test
func verifierReportsGooglesReasonWhenRejected() async {
    let body = #"{"error":{"code":401,"message":"API key not valid. Please pass a valid API key.","status":"UNAUTHENTICATED"}}"#
    for status in [400, 401, 403] {
        let loader = StubLoader { _ in (status, body) }
        let result = await APIKeyVerifier(loader: loader).verify(sampleKey)
        guard case .rejected(let message) = result else {
            Issue.record("HTTP \(status) should be a rejection, got \(result)")
            continue
        }
        #expect(message.contains("API key not valid"))
    }
}

@Test
func verifierNeverEchoesTheKeyBack() async {
    let body = #"{"error":{"message":"bad key \#(sampleKey)"}}"#
    let loader = StubLoader { _ in (401, body) }
    let result = await APIKeyVerifier(loader: loader).verify(sampleKey)
    guard case .rejected(let message) = result else {
        Issue.record("expected rejection"); return
    }
    #expect(!message.contains(sampleKey))
}

@Test
func verifierTreatsOutagesAsUnverifiedNotInvalid() async {
    for status in [500, 503] {
        let loader = StubLoader { _ in (status, "") }
        let result = await APIKeyVerifier(loader: loader).verify(sampleKey)
        guard case .unverifiable = result else {
            Issue.record("HTTP \(status) must not be reported as an invalid key: \(result)")
            continue
        }
    }
    let offline = StubLoader { _ in throw URLError(.notConnectedToInternet) }
    guard case .unverifiable = await APIKeyVerifier(loader: offline).verify(sampleKey) else {
        Issue.record("network failure must be unverifiable"); return
    }
}

@Test
func verifierCountsRateLimitedKeyAsValid() async {
    // 429 means Google authenticated the key and then throttled it.
    let loader = StubLoader { _ in (429, #"{"error":{"message":"quota"}}"#) }
    let result = await APIKeyVerifier(loader: loader).verify(sampleKey)
    #expect(result == .valid)
}

#endif
