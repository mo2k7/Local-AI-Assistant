//
//  APIKeyVerifier.swift
//  AIAgentUI
//
//  Asks Google whether a Gemini API key actually works before it is saved.
//  Validity is decided by the service, not by guessing from the key's prefix.
//

#if os(macOS)

import Foundation

/// Minimal seam over URLSession so tests can stub the network.
protocol HTTPDataLoading: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionLoader: HTTPDataLoading {
    /// Ephemeral: no cookies, cache or credential storage for key checks.
    let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

enum APIKeyVerification: Equatable, Sendable {
    /// Google authenticated the key.
    case valid
    /// Google refused the key; the message is Google's own reason.
    case rejected(String)
    /// Google could not be asked (offline, outage). Says nothing about the key.
    case unverifiable(String)
}

struct APIKeyVerifier: Sendable {
    /// The same endpoint the backend calls at startup (models.list).
    static let endpoint = URL(
        string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1"
    )!

    let loader: any HTTPDataLoading

    init(loader: any HTTPDataLoading = URLSessionLoader()) {
        self.loader = loader
    }

    func verify(_ rawKey: String) async -> APIKeyVerification {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        // Header, never a query parameter: URLs end up in logs and proxies.
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await loader.data(for: request)
        } catch {
            return .unverifiable("Couldn't reach Google to check the key (\(error.localizedDescription)).")
        }
        guard let http = response as? HTTPURLResponse else {
            return .unverifiable("Google returned an unexpected response.")
        }
        switch http.statusCode {
        case 200..<300, 429:
            // 429: authenticated, then rate-limited — the key itself is good.
            return .valid
        case 400, 401, 403:
            let reason = Self.googleMessage(from: data)
                ?? "Google rejected this API key (HTTP \(http.statusCode))."
            return .rejected(Self.scrub(reason, key: key))
        default:
            return .unverifiable("Google couldn't check the key right now (HTTP \(http.statusCode)).")
        }
    }

    private static func googleMessage(from data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any],
            let message = error["message"] as? String,
            !message.isEmpty
        else { return nil }
        return message
    }

    private static func scrub(_ text: String, key: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: "[REDACTED]")
    }
}

#endif
