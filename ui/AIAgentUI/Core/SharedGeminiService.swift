//
//  SharedGeminiService.swift
//  AIAgentUI
//
//  Lightweight Gemini client for use in extensions (keyboard, share, widgets).
//  Extensions have 30-60MB memory limits, so this is intentionally lean:
//  no tool-calling loop, no multi-turn history — just single prompt/response.
//  For full agent capabilities, deep-link to the main app.
//

import Foundation

/// Stripped-down Gemini client for extensions.
/// No tool calling loop, no multi-turn — just single prompt/response.
/// For full agent capabilities, deep-link to the main app.
final class SharedGeminiService: Sendable {

    // MARK: - Properties

    let apiKey: String
    let model: String

    private let baseURL = "https://generativelanguage.googleapis.com/v1beta"

    // MARK: - Errors

    enum ServiceError: LocalizedError {
        case missingAPIKey
        case invalidURL
        case httpError(statusCode: Int, message: String)
        case noContent
        case decodingFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return "Gemini API key is missing. Open the main app and add it in Settings."
            case .invalidURL:
                return "Failed to construct Gemini API URL."
            case .httpError(let code, let message):
                return "HTTP \(code): \(message)"
            case .noContent:
                return "The model returned an empty response."
            case .decodingFailed(let detail):
                return "Failed to decode Gemini response: \(detail)"
            }
        }
    }

    // MARK: - Init

    init(apiKey: String? = nil, model: String = "gemini-2.5-flash") {
        self.apiKey = apiKey ?? AppGroupStorage.shared.apiKey ?? ""
        self.model = model
    }

    // MARK: - Quick Prompt (non-streaming)

    /// Quick single-turn prompt (no streaming, no tools).
    /// Returns the full response text.
    /// - Parameters:
    ///   - text: The prompt text.
    ///   - timeout: HTTP timeout in seconds. Default 30s. Use shorter (e.g. 10s) for Siri.
    func quickPrompt(_ text: String, timeout: TimeInterval = 30) async throws -> String {
        guard !apiKey.isEmpty else {
            throw ServiceError.missingAPIKey
        }

        let urlString = "\(baseURL)/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw ServiceError.invalidURL
        }

        let requestBody = SharedGeminiRequest(
            contents: [SharedContent(role: "user", parts: [SharedPart(text: text)])]
        )

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = timeout

        let encoder = JSONEncoder()
        urlRequest.httpBody = try encoder.encode(requestBody)

        let (data, response) = try await URLSession.shared.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ServiceError.httpError(statusCode: 0, message: "Non-HTTP response")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ServiceError.httpError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        let decoder = JSONDecoder()
        let geminiResponse: SharedGeminiResponse
        do {
            geminiResponse = try decoder.decode(SharedGeminiResponse.self, from: data)
        } catch {
            throw ServiceError.decodingFailed(error.localizedDescription)
        }

        // Check for API-level error in the response body.
        if let apiError = geminiResponse.error {
            throw ServiceError.httpError(
                statusCode: apiError.code ?? 500,
                message: apiError.message ?? "Unknown API error"
            )
        }

        guard let candidate = geminiResponse.candidates?.first,
              let content = candidate.content,
              let text = content.parts.compactMap(\.text).first,
              !text.isEmpty else {
            throw ServiceError.noContent
        }

        return text
    }

    // MARK: - Streaming Prompt

    /// Streaming single-turn prompt.
    /// Returns chunks as they arrive via SSE.
    func streamPrompt(_ text: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !apiKey.isEmpty else {
                        throw ServiceError.missingAPIKey
                    }

                    let urlString = "\(baseURL)/models/\(model):streamGenerateContent?alt=sse&key=\(apiKey)"
                    guard let url = URL(string: urlString) else {
                        throw ServiceError.invalidURL
                    }

                    let requestBody = SharedGeminiRequest(
                        contents: [SharedContent(role: "user", parts: [SharedPart(text: text)])]
                    )

                    var urlRequest = URLRequest(url: url)
                    urlRequest.httpMethod = "POST"
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.timeoutInterval = 60

                    let encoder = JSONEncoder()
                    urlRequest.httpBody = try encoder.encode(requestBody)

                    let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)

                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw ServiceError.httpError(statusCode: 0, message: "Non-HTTP response")
                    }

                    guard (200...299).contains(httpResponse.statusCode) else {
                        // Read the error body from the byte stream.
                        var errorBody = ""
                        for try await line in bytes.lines {
                            errorBody += line
                            if errorBody.count > 2000 { break }
                        }
                        throw ServiceError.httpError(
                            statusCode: httpResponse.statusCode,
                            message: errorBody.isEmpty ? "HTTP \(httpResponse.statusCode)" : errorBody
                        )
                    }

                    let decoder = JSONDecoder()

                    for try await line in bytes.lines {
                        try Task.checkCancellation()

                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("data: ") else { continue }
                        let jsonString = String(trimmed.dropFirst(6))
                        guard !jsonString.isEmpty, jsonString != "[DONE]" else { continue }
                        guard let jsonData = jsonString.data(using: .utf8) else { continue }

                        let chunk: SharedGeminiResponse
                        do {
                            chunk = try decoder.decode(SharedGeminiResponse.self, from: jsonData)
                        } catch {
                            // Skip malformed chunks.
                            continue
                        }

                        // Check for API-level errors.
                        if let apiError = chunk.error {
                            throw ServiceError.httpError(
                                statusCode: apiError.code ?? 500,
                                message: apiError.message ?? "Unknown API error"
                            )
                        }

                        guard let candidate = chunk.candidates?.first,
                              let content = candidate.content else {
                            continue
                        }

                        for part in content.parts {
                            if let text = part.text, !text.isEmpty {
                                continuation.yield(text)
                            }
                        }

                        // Check finish reason for safety blocks.
                        if let reason = candidate.finishReason, reason == "SAFETY" {
                            throw ServiceError.httpError(
                                statusCode: 400,
                                message: "Response blocked by safety filters"
                            )
                        }
                    }

                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

// MARK: - Lightweight Codable Types (extension-safe)

/// Minimal request body — no tools, no system instruction, no generation config.
/// Keeps memory footprint small for extension use.
private struct SharedGeminiRequest: Encodable {
    let contents: [SharedContent]
}

private struct SharedContent: Codable {
    let role: String
    let parts: [SharedPart]
}

private struct SharedPart: Codable {
    let text: String?

    init(text: String) {
        self.text = text
    }
}

/// Minimal response — same structure as GeminiStreamChunk but self-contained
/// so the extension doesn't need to import the full GeminiAPITypes.
private struct SharedGeminiResponse: Decodable {
    let candidates: [SharedCandidate]?
    let error: SharedErrorResponse?
}

private struct SharedCandidate: Decodable {
    let content: SharedCandidateContent?
    let finishReason: String?
}

private struct SharedCandidateContent: Decodable {
    let parts: [SharedPart]
}

private struct SharedErrorResponse: Decodable {
    let code: Int?
    let message: String?
}
