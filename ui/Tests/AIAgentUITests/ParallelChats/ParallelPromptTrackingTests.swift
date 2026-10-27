#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Parallel chats at the IPC layer: a real `IPCClient` over a loopback WebSocket, with the
/// backend's own frames interleaved for two chats answering at the same time.
@MainActor
private final class Recorder {
    var liveText: [String] = []
    var liveCompletions: [String?] = []
    var liveToolCalls: [String] = []
    var liveCancels = 0
    var liveErrors: [String] = []
    var background: [(request: String, session: String?, event: BackgroundPromptEvent)] = []

    init(_ client: IPCClient) {
        client.onStreamUpdate = { [unowned self] _, text, _ in liveText.append(text) }
        client.onComplete = { [unowned self] content in liveCompletions.append(content) }
        client.onToolCall = { [unowned self] call in liveToolCalls.append("\(call.name):\(call.status)") }
        client.onCancelled = { [unowned self] in liveCancels += 1 }
        client.onError = { [unowned self] message in liveErrors.append(message) }
        client.onBackgroundPrompt = { [unowned self] request, session, event in
            background.append((request, session, event))
        }
    }

    func backgroundText(_ request: String) -> String? {
        background.last { if case .text = $0.event { return $0.request == request } else { return false } }
            .flatMap { if case .text(let text) = $0.event { text } else { nil } }
    }

    func finished(_ request: String) -> PromptTerminal? {
        background.last { if case .finished = $0.event { $0.request == request } else { false } }
            .flatMap { if case .finished(let terminal) = $0.event { terminal } else { nil } }
    }
}

@MainActor
private func connected() async throws -> (FakeChatBackend, IPCClient) {
    let backend = try FakeChatBackend()
    let client = IPCClient()
    try await connectForTest(client, to: backend.start(), token: "test-token")
    return (backend, client)
}

@MainActor
private func send(_ client: IPCClient, _ text: String, session: String) async -> String? {
    await client.send(prompt: text, model: "gemini-test", sessionId: session, memoryMode: "on",
                      executionMode: "direct", inputPaths: [], verbosity: "medium",
                      presentationStyle: "readable_pro", streamingAnimation: "minimal_motion",
                      browseProfile: "standard", deepThink: false, correlationId: UUID().uuidString)
}

@Suite("Parallel chats: prompt tracking", .serialized)
@MainActor
struct ParallelPromptTrackingTests {
    /// Seconds to wait for frames the main actor delivers (returns as soon as they arrive).
    static let deadline: Double = 120
    @Test func twoChatsStreamAtOnceAndNeitherAnswerLeaksIntoTheOther() async throws {
        let (backend, client) = try await connected()
        defer { client.disconnect(); backend.stop() }
        let recorder = Recorder(client)

        let a = try #require(await send(client, "Plan the trip", session: "chat-a"))
        client.focus(requestId: nil)  // the owner switches to chat B; chat A keeps answering
        let b = try #require(await send(client, "Fix the bug", session: "chat-b"))
        #expect(client.currentRequestId == b)
        #expect(Set(client.inFlightRequestIds) == [a, b])

        // The backend answers both at once, frames interleaved on one socket.
        backend.status(a, "streaming"); backend.status(b, "streaming")
        for i in 0..<20 {
            backend.delta(a, "alpha\(i) ")
            backend.delta(b, "bravo\(i) ")
        }
        backend.toolCall(a, name: "files", status: "pending", arguments: ["action": "list"])
        backend.result(b, "Fixed.")
        let alphaText = (0..<20).map { "alpha\($0) " }.joined()
        // A deadline, not a pace: both chats share one socket and one ordered main-queue path by
        // design (cheap: the chat gate streams five at once at p95 1.6 ms a frame). Only a test
        // process whose main actor is starved comes near it (load 195: 17 of 20 frames in 30 s,
        // in order, none dropped), so the deadline is generous; a healthy run takes 0.4 s.
        #expect(await eventually(Self.deadline) { recorder.liveCompletions == ["Fixed."] && recorder.backgroundText(a) == alphaText })

        // Chat B, on screen, saw only its own text; chat A's arrived only as background events.
        #expect(recorder.liveText.last == (0..<20).map { "bravo\($0) " }.joined())
        #expect(!recorder.liveText.contains { $0.contains("alpha") })
        #expect(recorder.liveToolCalls.isEmpty)
        #expect(recorder.background.allSatisfy { $0.request == a && $0.session == "chat-a" })
        #expect(recorder.background.contains { if case .toolCall(let call) = $0.event { call.name == "files" } else { false } })

        // Back to chat A: everything it received is replayed through the live callbacks.
        backend.result(a, "Here is the plan.")
        #expect(await eventually(Self.deadline) { recorder.finished(a) != nil })
        client.focus(requestId: a)
        #expect(recorder.liveText.last == alphaText)
        #expect(recorder.liveToolCalls == ["files:pending"])
        #expect(recorder.liveCompletions == ["Fixed.", "Here is the plan."])
        #expect(client.currentRequestId == nil)
        #expect(client.prompts.isEmpty)
    }

    @Test func switchingAwayMidStreamAndBackLosesNoText() async throws {
        let (backend, client) = try await connected()
        defer { client.disconnect(); backend.stop() }
        let recorder = Recorder(client)
        let a = try #require(await send(client, "Write a long story", session: "chat-a"))
        let words = (0..<60).map { "w\($0) " }

        for word in words[0..<20] { backend.delta(a, word) }
        #expect(await eventually(Self.deadline) { recorder.liveText.last == words[0..<20].joined() })
        client.focus(requestId: nil)  // switch away while it streams
        for word in words[20..<45] { backend.delta(a, word) }
        #expect(await eventually(Self.deadline) { recorder.backgroundText(a) == words[0..<45].joined() })
        #expect(recorder.liveText.last == words[0..<20].joined(), "nothing reached the hidden chat's view")

        client.focus(requestId: a)  // switch back mid-stream
        #expect(recorder.liveText.last == words[0..<45].joined())
        for word in words[45...] { backend.delta(a, word) }
        backend.result(a, words.joined())
        #expect(await eventually(Self.deadline) { recorder.liveCompletions == [words.joined()] })
        #expect(recorder.liveText.last == words.joined())
    }

    @Test func stoppingAChatOffScreenLeavesTheVisibleChatAlone() async throws {
        let (backend, client) = try await connected()
        defer { client.disconnect(); backend.stop() }
        let recorder = Recorder(client)
        let a = try #require(await send(client, "Long task", session: "chat-a"))
        client.focus(requestId: nil)
        let b = try #require(await send(client, "Quick question", session: "chat-b"))

        await client.cancel(requestId: a)
        #expect(await eventually(Self.deadline) { backend.requests("cancel").count == 1 })
        #expect(backend.requests("cancel").first?.params["request_id"] as? String == a)
        #expect(!client.isCancellationPending, "the visible chat is not the one stopping")
        backend.delta(a, "ignored after Stop")
        backend.error(a, code: -32800, message: "Request cancelled by user")
        backend.delta(b, "answer")
        backend.result(b, "answer")
        #expect(await eventually(Self.deadline) { recorder.liveCompletions == ["answer"] })
        guard case .cancelled? = recorder.finished(a) else {
            Issue.record("chat A should end as stopped, got \(String(describing: recorder.finished(a)))")
            return
        }
        #expect(recorder.backgroundText(a) == nil, "text after Stop is dropped")
        #expect(recorder.liveCancels == 0 && recorder.liveErrors.isEmpty)
    }

    @Test func aDroppedConnectionEndsChatsOffScreenAsFailures() async throws {
        let (backend, client) = try await connected()
        defer { client.disconnect(); backend.stop() }
        let recorder = Recorder(client)
        let a = try #require(await send(client, "First", session: "chat-a"))
        client.focus(requestId: nil)
        _ = try #require(await send(client, "Second", session: "chat-b"))
        backend.dropConnections()
        #expect(await eventually(Self.deadline) { recorder.finished(a) != nil })
        guard case .failed(let message, _, _)? = recorder.finished(a) else {
            Issue.record("chat A should fail when the connection drops")
            return
        }
        #expect(message.contains("connection"))
        #expect(client.prompts.isEmpty)
    }

    @Test func finishedChatsOffScreenAreKeptNewestFirstUpToTheCap() async throws {
        let (backend, client) = try await connected()
        defer { client.disconnect(); backend.stop() }
        let recorder = Recorder(client)
        var ids: [String] = []
        for index in 0..<(IPCClient.maxFinishedBackgroundPrompts + 3) {
            ids.append(try #require(await send(client, "Q\(index)", session: "chat-\(index)")))
            client.focus(requestId: nil)
        }
        for id in ids { backend.result(id, "done \(id)") }
        #expect(await eventually(Self.deadline) { recorder.background.filter { if case .finished = $0.event { true } else { false } }.count == ids.count })
        #expect(client.prompts.count == IPCClient.maxFinishedBackgroundPrompts)
        #expect(client.prompts[ids[0]] == nil && client.prompts[ids.last!] != nil)
        #expect(client.promptRequest(forSession: "chat-\(ids.count - 1)") == ids.last)
    }
}
#endif
