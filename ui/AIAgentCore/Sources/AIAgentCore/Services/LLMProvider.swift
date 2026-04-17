//
//  LLMProvider.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  Protocol the SiriAgentEngine depends on for streaming LLM
//  interaction.  The concrete `IOSGeminiService` lives in the main
//  app target and conforms to this via a thin adapter (wired in
//  Wave 5 Xcode consolidation).  Tests inject `MockLLMProvider` that
//  replays canned event sequences.
//
//  See spec §1.1 (layered architecture) and §3.3 (engine's stream
//  consumption contract).
//

import Foundation

/// Streaming LLM interaction contract.  The engine owns session
/// state + tool dispatch; the provider owns network + protocol.
@available(iOS 13.0, macOS 10.15, *)
public protocol LLMProvider: Sendable {

    /// Begin a streaming request.  Yields `LLMStreamEvent`s until
    /// the final `.complete(...)` or a terminal `.error(...)`.
    /// Cancellation via `Task.cancel()` MUST propagate and close
    /// the underlying HTTP stream.
    func sendPrompt(_ config: PromptConfigurationContract) -> AsyncThrowingStream<LLMStreamEvent, Error>

    /// Cancel any currently-running request.  Called by the engine
    /// on user cancel or hard-cut.  Safe to call if nothing is in
    /// flight.
    func cancelCurrentRequest() async
}

/// Decoupled prompt configuration.  Uses JSON strings for
/// collection-typed fields so this struct stays `Sendable` without
/// importing the concrete `ChatMessage` / tool-declaration types
/// from the app layer.
public struct PromptConfigurationContract: Sendable, Equatable {
    public let text: String
    public let model: String
    public let executionMode: String
    /// JSON-encoded `[ChatMessageSerialized]`.
    public let historyJSON: String
    public let systemInstruction: String
    /// JSON-encoded tool declarations forwarded to the provider.
    public let toolsJSON: String
    public let verbosity: String
    public let browseProfile: String
    public let deepThink: Bool
    public let sessionID: UUID

    public init(
        text: String,
        model: String,
        executionMode: String,
        historyJSON: String,
        systemInstruction: String,
        toolsJSON: String,
        verbosity: String,
        browseProfile: String,
        deepThink: Bool,
        sessionID: UUID
    ) {
        self.text = text
        self.model = model
        self.executionMode = executionMode
        self.historyJSON = historyJSON
        self.systemInstruction = systemInstruction
        self.toolsJSON = toolsJSON
        self.verbosity = verbosity
        self.browseProfile = browseProfile
        self.deepThink = deepThink
        self.sessionID = sessionID
    }
}

/// Events emitted by an `LLMProvider` stream.  Maps 1:1 onto the
/// internal Gemini streaming events the existing `IOSGeminiService`
/// already produces (see `ui/AIAgentUI/Services/iOS/IOSGeminiService.swift`)
/// — the adapter wired in Wave 5 just renames cases.
public enum LLMStreamEvent: Sendable, Equatable {
    case text(delta: String)
    case toolCall(name: String, argsJSON: String, status: String)
    case toolResult(name: String, resultJSON: String)
    case statusUpdate(tool: String?, detail: String?)
    case complete(finalContent: String?)
    case error(message: String)
    case cancelled
}

// MARK: - Mock for tests

/// Test double that replays a canned sequence of events.  Engines
/// unit-test against this to verify their event handling without
/// invoking a real Gemini request.
@available(iOS 13.0, macOS 10.15, *)
public final class MockLLMProvider: LLMProvider, @unchecked Sendable {
    public enum CannedStream: Sendable {
        case events([LLMStreamEvent])
        case eventsWithDelay([(LLMStreamEvent, TimeInterval)])
        case throwing(Error)
    }

    private let canned: CannedStream
    private var cancelCallCount: Int = 0
    private let lock = NSLock()

    public init(_ canned: CannedStream) {
        self.canned = canned
    }

    public var cancelCalls: Int {
        lock.lock(); defer { lock.unlock() }
        return cancelCallCount
    }

    public func sendPrompt(_ config: PromptConfigurationContract) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                switch canned {
                case .events(let events):
                    for event in events {
                        if Task.isCancelled { continuation.finish(throwing: CancellationError()); return }
                        continuation.yield(event)
                    }
                    continuation.finish()
                case .eventsWithDelay(let pairs):
                    for (event, delay) in pairs {
                        if Task.isCancelled { continuation.finish(throwing: CancellationError()); return }
                        if delay > 0 {
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                case .throwing(let error):
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public func cancelCurrentRequest() async {
        bumpCancelCount()
    }

    private func bumpCancelCount() {
        lock.lock(); defer { lock.unlock() }
        cancelCallCount += 1
    }
}
