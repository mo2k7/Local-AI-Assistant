//
//  IPCClient.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - High-level IPC interface
//

import Foundation
import Combine
struct IPCSystemDiagnostics: Decodable {
    let status: String
    let apiKeyValid: Bool
    let dbConnected: Bool
    let toolsReady: Bool
    let errors: [String]

    enum CodingKeys: String, CodingKey {
        case status
        case apiKeyValid = "api_key_valid"
        case dbConnected = "db_connected"
        case toolsReady = "tools_ready"
        case errors
    }
}

struct IPCSessionSummary: Decodable, Identifiable {
    let sessionId: String
    let title: String
    let memoryMode: String
    let createdAt: Double
    let updatedAt: Double
    let lastActivity: Double
    let status: String
    let storeVersion: Int?
    /// Projects (Session 4): the project this chat belongs to; nil for a normal chat or an
    /// older backend.
    let projectId: String?

    var id: String { sessionId }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case title
        case memoryMode = "memory_mode"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastActivity = "last_activity"
        case status
        case storeVersion = "store_version"
        case projectId = "project_id"
    }
}

struct IPCSessionMessage: Decodable, Identifiable {
    let messageId: String
    let role: String
    let content: String
    let createdAt: Double
    let turnIndex: Int

    var id: String { messageId }

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
        case role
        case content
        case createdAt = "created_at"
        case turnIndex = "turn_index"
    }
}

struct IPCSessionHistoryPage: Decodable {
    let messages: [IPCSessionMessage]
    let direction: String
    let oldestTurnIndex: Int?
    let newestTurnIndex: Int?
    let hasOlder: Bool

    enum CodingKeys: String, CodingKey {
        case messages
        case direction
        case oldestTurnIndex = "oldest_turn_index"
        case newestTurnIndex = "newest_turn_index"
        case hasOlder = "has_older"
    }
}

struct IPCModelCatalog: Decodable {
    let defaultModel: String
    let models: [GeminiModelOption]

    enum CodingKeys: String, CodingKey {
        case defaultModel = "default_model"
        case models
    }
}

struct IPCRegisteredDevice: Decodable {
    let deviceId: String
    let platform: String
    let deviceName: String
    let appVersion: String
    let capabilities: [String]

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case platform
        case deviceName = "device_name"
        case appVersion = "app_version"
        case capabilities
    }
}

struct IPCCreatedSession: Decodable {
    let sessionId: String
    let title: String
    let memoryMode: String
    let createdAt: Double

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case title
        case memoryMode = "memory_mode"
        case createdAt = "created_at"
    }
}

struct IPCMemoryEntry: Decodable, Identifiable {
    let memoryId: String
    let kind: String
    let factKey: String
    let content: String
    let confidence: Double
    let trustFlags: [String]
    let policyFlags: [String]
    let updatedAt: Double

    var id: String { memoryId }

    enum CodingKeys: String, CodingKey {
        case memoryId = "memory_id"
        case kind
        case factKey = "fact_key"
        case content
        case confidence
        case trustFlags = "trust_flags"
        case policyFlags = "policy_flags"
        case updatedAt = "updated_at"
    }
}

private struct IPCShellAllowListResult: Decodable {
    let commands: [String]
}

private struct IPCDeleteMemoryResult: Decodable {
    let deleted: Bool
    let memoryId: String

    enum CodingKeys: String, CodingKey {
        case deleted
        case memoryId = "memory_id"
    }
}

private struct IPCDeleteSessionsResult: Decodable {
    struct FailedSession: Decodable {
        let sessionId: String
        let error: String

        enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case error
        }
    }

    let requestedCount: Int
    let deletedCount: Int
    let deletedSessionIds: [String]
    let failed: [FailedSession]

    enum CodingKeys: String, CodingKey {
        case requestedCount = "requested_count"
        case deletedCount = "deleted_count"
        case deletedSessionIds = "deleted_session_ids"
        case failed
    }
}

private struct IPCSessionListSinceResponse: Decodable {
    let sessions: [IPCSessionSummary]
    let maxVersion: Int

    enum CodingKeys: String, CodingKey {
        case sessions
        case maxVersion = "max_version"
    }
}

private struct IPCAuthHelloResponse: Decodable {
    let authenticated: Bool
    let protocolVersion: String
    let features: [String]
    let rotationToken: String?

    enum CodingKeys: String, CodingKey {
        case authenticated
        case protocolVersion = "protocol_version"
        case features
        case rotationToken = "rotation_token"
    }
}

struct IPCSystemEvent {
    let domain: String
    let action: String
    let payload: [String: Any]
    let seq: Int?
    /// The envelope id: the chat prompt a request-scoped event (`steer.*`) belongs to.
    var requestID: String? = nil
}

/// Hands a value that is only ever read on the receiving side across the
/// socket-queue → main-queue hop (the sender never touches it again).
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Ruling 89: one serial path for backend system events.
///
/// `computer`-domain events (perceive / act / ui / approvals, the session
/// ends) go to `computer` SYNCHRONOUSLY, in arrival order, before any await,
/// and never through one `Task` per event, which could reorder a stop
/// relative to a later act. Every other event is queued and handed to the
/// async `other` handler one at a time, also in arrival order.
@MainActor
final class SystemEventRouter {
    private let computer: @MainActor (IPCSystemEvent) -> Void
    private let other: @MainActor (IPCSystemEvent) async -> Void
    private var pending: [IPCSystemEvent] = []
    private var draining = false

    /// Agent runs: `run`-domain events carry their own per-run `seq` and are applied
    /// synchronously too (docs/runs-protocol.md §3), never behind the lifecycle queue.
    private let runs: RunStore
    /// Chat corrections: `steer`-domain statuses (§3.4), applied synchronously like runs.
    private let corrections: ChatCorrections
    /// Pause after this step for the chat prompt: `steer.pause` (§3.5).
    private let pause: ChatPause
    /// Session 7: `context.compacted` puts a plain-words marker in the chat timeline.
    private let context: ContextEvents
    private let recorder: TimelineRunRecorder

    init(computer: @escaping @MainActor (IPCSystemEvent) -> Void,
         other: @escaping @MainActor (IPCSystemEvent) async -> Void,
         runs: RunStore = .shared,
         corrections: ChatCorrections = .shared,
         pause: ChatPause = .shared,
         context: ContextEvents = .shared,
         recorder: TimelineRunRecorder = .shared) {
        self.computer = computer
        self.other = other
        self.runs = runs
        self.corrections = corrections
        self.pause = pause
        self.context = context
        self.recorder = recorder
    }

    func receive(_ event: IPCSystemEvent) {
        if event.domain == "computer" {
            computer(event)
            return
        }
        // Session 4: Session 3's run.layout / mission.changed go to the workspace window.
        if MissionEvents.receive(event) { return }
        // Session 4: access.changed also reaches the workspace pill (not consumed).
        WorkspaceAccessEvents.observe(event)
        ProjectEvents.observe(event)  // Session 4: project.changed reloads the window's projects
        // Session 6: usage.changed moves the usage meters, synchronously like runs.
        if UsageMeterStore.shared.receive(event) { return }
        // Session 6: a run (the workspace window's chat) that finishes or needs you notifies.
        if event.domain == "run", event.action == "state",
           let id = (event.payload["run"] as? [String: Any])?["id"] as? String {
            let before = runs.entry(id)?.snapshot.state
            _ = runs.receive(event)
            #if os(macOS)
            if let after = runs.entry(id)?.snapshot { RunChatNotifier.shared.observe(id, from: before, to: after) }
            #endif
            return
        }
        if runs.receive(event) { return }
        if pause.receive(event, recorder: recorder) { return }  // before corrections: both are `steer`
        if corrections.receive(event, recorder: recorder) { return }
        if context.receive(event, recorder: recorder) { return }
        pending.append(event)
        guard !draining else { return }
        draining = true
        Task { @MainActor [weak self] in
            while let self, !self.pending.isEmpty {
                let next = self.pending.removeFirst()
                await self.other(next)
            }
            self?.draining = false
        }
    }
}

/// How a prompt ended.
enum PromptTerminal {
    case completed(content: String?)
    case failed(message: String, code: Int?, data: [String: Any]?)
    case cancelled
}

/// One prompt this client sent and still follows (Session 6: parallel chats). Its text,
/// status and usage track every event; the visible chat's prompt (the foreground,
/// `currentRequestId`) is also delivered through the live callbacks, while a prompt whose chat
/// is off screen keeps the tool-call updates and ending it receives. Switching back replays
/// those through the same callbacks (`focus`) onto the chat as the app left it, so a chat
/// rebuilt after a switch is exactly the chat that never left the screen.
struct PromptTrack {
    /// Tool-call updates kept while a chat is off screen (the oldest are dropped past this).
    static let maxToolCalls = 256

    let requestId: String
    let sessionId: String?
    var streamingText = ""
    var streamDone = false
    var status: AgentStatus?
    var statusDetail: String?
    var toolCalls: [ToolCall] = []
    var usage: ResultUsage?
    var cancellationPending = false
    var terminal: PromptTerminal?

    var isInFlight: Bool { terminal == nil }

    mutating func record(_ call: ToolCall) {
        toolCalls.append(call)
        if toolCalls.count > Self.maxToolCalls { toolCalls.removeFirst(toolCalls.count - Self.maxToolCalls) }
    }
}

/// A background chat's prompt changed (its chat is not on screen).
enum BackgroundPromptEvent {
    case status(AgentStatus, String?)
    case text(String)
    case toolCall(ToolCall)
    case usage(ResultUsage)
    case finished(PromptTerminal)
}

struct IPCRequestTimeoutPayload {
    let requestId: String
    let code: String
    let phase: String
    let operation: String
    let timeoutSeconds: Double?
    let elapsedSeconds: Double?
    let userMessage: String
}

// Refusal data comes from the JSON decoder's immutable value tree (including
// nested value-type arrays/dictionaries and NSNull). AnyCodable erases that
// Sendable type. Constructors must keep this payload limited to owned JSON values.
enum IPCRequestError: LocalizedError, @unchecked Sendable {
    case notConnected
    case disconnected
    case timeout(method: String)
    case backend(message: String, code: Int?)
    case refused(reason: String, message: String, data: [String: AnyCodable] = [:])
    case invalidPayload(String)
    case authConfigMissing
    case protocolMismatch(expected: String, actual: String)
    case missingFeatures([String])

    var reason: String? {
        if case .refused(let reason, _, _) = self { return reason }
        return nil
    }

    var refusalData: [String: AnyCodable] {
        if case .refused(_, _, let data) = self { return data }
        return [:]
    }

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "IPC backend is not connected."
        case .disconnected:
            return "IPC connection was closed before the request completed."
        case .timeout(let method):
            return "Timed out waiting for '\(method)' response."
        case .backend(let message, let code):
            if let code {
                return "Backend error (\(code)): \(message)"
            }
            return "Backend error: \(message)"
        case .refused(_, let message, _):
            return message
        case .invalidPayload(let details):
            return "Invalid backend payload: \(details)"
        case .authConfigMissing:
            return "IPC auth token is missing; cannot authenticate to backend."
        case .protocolMismatch(let expected, let actual):
            return "IPC protocol mismatch. Expected \(expected), got \(actual)."
        case .missingFeatures(let features):
            return "IPC backend is missing required features: \(features.joined(separator: ", "))."
        }
    }
}

/// High-level IPC client that provides a clean async interface for communicating
/// with the backend via WebSocket transport.
@MainActor
final class IPCClient: ObservableObject {
    
    // MARK: - Published Properties
    
    /// Current connection status
    @Published private(set) var isConnected: Bool = false
    
    /// Last error that occurred
    @Published private(set) var lastError: String?
    
    /// Current streaming text (for the active request)
    @Published private(set) var streamingText: String = ""
    
    /// Whether currently streaming a response
    @Published private(set) var isStreaming: Bool = false
    /// Optional features of this authenticated backend; empty while disconnected.
    @Published private(set) var lastResultUsage: ResultUsage?

    @Published private(set) var backendFeatures: Set<String> = []

    func supports(_ feature: String) -> Bool { backendFeatures.contains(feature) }

    /// Whether a live cancellation request is waiting for backend acknowledgement.
    @Published private(set) var isCancellationPending: Bool = false
    
    // MARK: - Private Properties
    
    /// The underlying socket manager
    /// The transport (internal: tests feed received bytes through its `ingest`).
    let socketManager: SocketManager

    /// Shared token required for backend auth.hello handshake.
    private var authToken: String?

    /// One-time rotation token issued by the backend on auth success.
    /// Survives disconnect so reconnects can use it instead of the static bootstrap token.
    private var rotationToken: String?
    private var authConfigurationGeneration: UInt64 = 0

    /// Whether transport-level auth/version negotiation has completed.
    private var isAuthenticatedTransport: Bool = false

    /// Negotiated protocol version for the active connection.
    private(set) var negotiatedProtocolVersion: String?

    private let expectedProtocolVersion = "2.0.0"
    private let requiredBackendFeatures: Set<String> = [
        "prompt",
        "cancel",
        "device.register",
        "tool.confirm",
        "screen.capture_response",
        "ping",
        "session.create",
        "session.list",
        "session.history",
        "session.history_page",
        "models.list",
        "session.set_mode",
        "session.rename",
        "session.delete",
        "session.delete_many",
        "memory.list",
        "memory.delete",
        "notes.list",
        "notes.create",
        "notes.update",
        "notes.delete",
        "notes.list_versions",
        "system.session_events",
        "system.notes_events",
        "system.memory_events",
    ]
    
    /// The foreground prompt: the visible chat's request, delivered through the live callbacks.
    private(set) var currentRequestId: String?

    /// Every prompt this client sent and still follows, by request id (parallel chats).
    /// Finished prompts of chats not on screen stay until their chat is focused (newest kept).
    private(set) var prompts: [String: PromptTrack] = [:]
    private var finishedOrder: [String] = []
    static let maxFinishedBackgroundPrompts = 32

    /// A prompt of a chat that is not on screen changed: (request id, session id, event).
    var onBackgroundPrompt: ((String, String?, BackgroundPromptEvent) -> Void)?
    /// A prompt this client followed ended for good, on screen or not (done, stopped, failed,
    /// its connection lost, or never sent): once per prompt, with its request id.
    var onPromptEnded: ((String) -> Void)?

    /// The in-flight prompt of `sessionId`, if one is running or finished unseen.
    func promptRequest(forSession sessionId: String) -> String? {
        prompts.values.first { $0.sessionId == sessionId }?.requestId
    }

    /// Request ids of prompts still running, any chat.
    var inFlightRequestIds: [String] { prompts.values.filter(\.isInFlight).map(\.requestId) }

    /// Cancellables for Combine subscriptions
    private var cancellables = Set<AnyCancellable>()
    
    /// Pending ping request tracking
    private var pendingPingId: String?
    private var pendingPingContinuation: CheckedContinuation<Bool, Never>?
    private var pendingPingTimeoutTask: Task<Void, Never>?
    private var ignoredPingIds = Set<String>()

    /// Pending non-streaming RPC requests (session/memory methods).
    private var pendingRPCContinuations: [String: CheckedContinuation<String, Error>] = [:]
    private var pendingRPCTimeoutTasks: [String: Task<Void, Never>] = [:]
    let defaultRPCTimeout: Duration
    private let defaultRPCTimeoutNanoseconds: UInt64
    private let sessionDeleteRPCTimeoutNanoseconds: UInt64 = 45_000_000_000
    private let bridgeRedeemRPCTimeoutNanoseconds: UInt64 = 150_000_000_000
    private var requestStartTimes: [String: Date] = [:]
    private var lastDeliveredStatusSignature: String?
    private let pingTimeoutNanoseconds: UInt64 = {
        let env = ProcessInfo.processInfo.environment["AI_AGENT_PING_TIMEOUT_MS"]
        let value = UInt64(env ?? "") ?? 3_000
        let clamped = max(UInt64(500), min(value, UInt64(30_000)))
        return clamped * 1_000_000
    }()
    private let requestTimeoutErrorCode = -32014
    
    // MARK: - Callbacks
    
    /// Called when agent status changes
    var onStatusChange: ((AgentStatus, String?) -> Void)?
    
    /// Called when streaming text is updated
    var onStreamUpdate: ((String, String, Bool) -> Void)? // delta, text, isDone
    
    /// Provider reasoning summaries for the active request; never answer text.
    var onThoughtSummary: ((String, Bool) -> Void)?

    /// Called when a tool call is received
    var onToolCall: ((ToolCall) -> Void)?
    
    /// Called when the response is complete
    var onComplete: ((String?) -> Void)? // final content
    
    /// Called when an error occurs
    var onError: ((String) -> Void)?

    /// Called when the backend confirms the active request was cancelled.
    var onCancelled: (() -> Void)?

    /// Called when backend reports structured request-timeout metadata.
    var onRequestTimeout: ((IPCRequestTimeoutPayload) -> Void)?

    /// Called for backend lifecycle system events (session/notes/memory).
    var onSystemEvent: ((IPCSystemEvent) -> Void)?
    
    // MARK: - Initialization
    
    /// `rpcTimeout` is the default wait for a reply (3 s; some methods have their own). Tests that
    /// drive a fake backend on a busy machine pass a longer one; the app always uses 3 s.
    init(socketManager: SocketManager? = nil, rpcTimeout: Duration = .seconds(3)) {
        self.socketManager = socketManager ?? SocketManager()
        self.defaultRPCTimeout = rpcTimeout
        let parts = rpcTimeout.components
        self.defaultRPCTimeoutNanoseconds = UInt64(max(0, parts.seconds)) * 1_000_000_000
            + UInt64(max(0, parts.attoseconds) / 1_000_000_000)
        setupCallbacks()
    }
    
    private func setupCallbacks() {
        // State change handling
        socketManager.onStateChange = { [weak self] state in
            Task { @MainActor in
                self?.handleStateChange(state)
            }
        }
        
        // Error handling
        socketManager.onError = { [weak self] error in
            Task { @MainActor in
                self?.handleError(error.localizedDescription)
            }
        }
        
        // Preserve wire order across status, text, summaries and completion. A
        // separate unstructured Task per chunk can reorder deltas or completion.
        socketManager.dispatcher.onStatusUpdate = { [weak self] status, requestId, detail in
            let event = UncheckedSendableBox((status, requestId, detail))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleStatusUpdate(event.value.0, requestId: event.value.1, detail: event.value.2)
                }
            }
        }
        socketManager.dispatcher.onStreamingUpdate = { [weak self] requestId, delta, text, isDone in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleStreamingUpdate(requestId: requestId, delta: delta, text: text, isDone: isDone)
                }
            }
        }
        socketManager.dispatcher.onThoughtSummary = { [weak self] requestId, delta, done in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.currentRequestId == requestId,
                          self.prompts[requestId]?.cancellationPending != true else { return }
                    self.onThoughtSummary?(delta, done)
                }
            }
        }
        socketManager.dispatcher.onToolCall = { [weak self] toolCall, requestId in
            let event = UncheckedSendableBox(toolCall)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleToolCall(event.value, requestId: requestId) }
            }
        }
        socketManager.dispatcher.onResultUsage = { [weak self] requestId, usage in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleResultUsage(requestId: requestId, usage: usage) }
            }
        }
        socketManager.dispatcher.onComplete = { [weak self] requestId, content in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleComplete(requestId: requestId, content: content) }
            }
        }
        socketManager.dispatcher.onError = { [weak self] requestId, message, code, data in
            let event = UncheckedSendableBox(data)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleError(message, requestId: requestId, code: code, data: event.value)
                }
            }
        }

        // Ruling 96: system messages (every computer-use event) reach
        // `handleSystemMessage` strictly in arrival order. The dispatcher runs
        // on the socket's serial queue, and `DispatchQueue.main.async` is FIFO;
        // a `Task` per message gives no ordering guarantee.
        socketManager.dispatcher.onSystemMessage = { [weak self] response, requestId in
            let message = UncheckedSendableBox((response, requestId))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleSystemMessage(message.value.0, requestId: message.value.1)
                }
            }
        }
    }
    

    // MARK: - Public Methods

    func configureAuthToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard authToken != normalized else { return }
        authToken = normalized
        authConfigurationGeneration &+= 1
        rotationToken = nil
        // A fresh launch credential defines a new authority. Drop the previous
        // authenticated transport and pending replies before a new hello.
        disconnect()
    }
    
    /// Connects to the backend using the configured WebSocket endpoint.
    func connect() async {
        let generation = authConfigurationGeneration
        do {
            try await socketManager.connect()
            try await authenticateAndNegotiate(generation: generation)
        } catch {
            guard generation == authConfigurationGeneration else { return }
            socketManager.disconnect()
            handleError(error.localizedDescription)
        }
    }
    
    /// Connects to a specific WebSocket endpoint URL.
    /// - Parameter url: Fully qualified `ws://` or `wss://` endpoint.
    func connect(toWebSocketURL url: String) async throws {
        let generation = authConfigurationGeneration
        try await socketManager.connect(toURLString: url)
        do {
            try await authenticateAndNegotiate(generation: generation)
        } catch {
            if generation == authConfigurationGeneration { socketManager.disconnect() }
            throw error
        }
    }
    
    /// Disconnects from the Python backend
    func disconnect() {
        isAuthenticatedTransport = false
        backendFeatures = []
        negotiatedProtocolVersion = nil
        isConnected = false
        isCancellationPending = false
        endAllPrompts()
        if let pendingPingId = pendingPingId {
            ignoredPingIds.insert(pendingPingId)
            completePingIfNeeded(requestId: pendingPingId, success: false)
        }
        failAllPendingRPCs(IPCRequestError.disconnected)
        requestStartTimes.removeAll()
        lastDeliveredStatusSignature = nil
        socketManager.disconnect()
    }
    
    /// Sends a prompt to the agent
    /// - Parameters:
    ///   - prompt: The user's prompt text
    ///   - model: The Gemini model to use for this request
    ///   - sessionId: Session identifier for memory partitioning.
    ///   - memoryMode: Memory behavior (`on`, `off`, `ephemeral`).
    ///   - executionMode: Prompt execution mode (`direct`, `plan`).
    ///   - inputPaths: Optional user-selected file paths for this prompt.
    ///   - verbosity: Response verbosity (`low`, `medium`, `high`, `extra_high`).
    ///   - presentationStyle: Response rendering style (`readable_pro`, `glass_editorial`, `dense_technical`).
    ///   - streamingAnimation: Streaming animation style (`wave_reveal`, `typewriter_luxe`, `minimal_motion`).
    ///   - browseProfile: Browse restriction profile (`strict`, `standard`, `flexible`).
    ///   - deepThink: Enables stronger reasoning mode for this prompt.
    /// - Returns: The request ID for tracking.
    @discardableResult
    func send(
        prompt: String,
        model: String,
        sessionId: String?,
        memoryMode: String?,
        executionMode: String,
        inputPaths: [String],
        verbosity: String,
        presentationStyle: String,
        streamingAnimation: String,
        browseProfile: String,
        deepThink: Bool,
        correlationId: String
    ) async -> String? {
        guard isConnected else {
            handleError("Not connected to backend")
            return nil
        }
        
        // Reset streaming state
        streamingText = ""
        isStreaming = true
        isCancellationPending = false
        lastDeliveredStatusSignature = nil
        let requestId = UUID().uuidString
        currentRequestId = requestId
        prompts[requestId] = PromptTrack(requestId: requestId, sessionId: sessionId)
        lastResultUsage = nil
        requestStartTimes[requestId] = Date()
        DebugLogger.log(
            "prompt_send",
            fields: [
                "request_id": requestId,
                "correlation_id": correlationId,
                "model": model,
                "session_id": sessionId ?? "none",
                "memory_mode": memoryMode ?? "none",
                "execution_mode": executionMode,
                "input_paths_count": String(inputPaths.count),
                "verbosity": verbosity,
                "presentation_style": presentationStyle,
                "stream_animation": streamingAnimation,
                "browse_profile": browseProfile,
                "deep_think": deepThink ? "true" : "false",
            ]
        )
        
        do {
            let sentRequestId = try await socketManager.sendPrompt(
                prompt,
                model: model,
                sessionId: sessionId,
                memoryMode: memoryMode,
                executionMode: executionMode,
                inputPaths: inputPaths.isEmpty ? nil : inputPaths,
                verbosity: verbosity,
                presentationStyle: presentationStyle,
                streamingAnimation: streamingAnimation,
                browseProfile: browseProfile,
                deepThink: deepThink,
                correlationId: correlationId,
                requestId: requestId
            )
            return sentRequestId
        } catch {
            prompts.removeValue(forKey: requestId)
            onPromptEnded?(requestId)
            if currentRequestId == requestId {
                currentRequestId = nil
                isCancellationPending = false
            }
            requestStartTimes.removeValue(forKey: requestId)
            handleError(error.localizedDescription)
            isStreaming = false
            return nil
        }
    }

    func createSession(title: String?, memoryMode: String) async throws -> IPCCreatedSession {
        var params: [String: AnyCodable] = ["memory_mode": AnyCodable(memoryMode)]
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["title"] = AnyCodable(title)
        }
        let content = try await sendRPC(method: "session.create", params: params)
        return try decodeJSONPayload(content, as: IPCCreatedSession.self)
    }

    func listSessions(limit: Int = 0) async throws -> [IPCSessionSummary] {
        let resolvedLimit = limit <= 0 ? 0 : min(limit, 5_000)
        let content = try await sendRPC(
            method: "session.list",
            params: ["limit": AnyCodable(resolvedLimit)]
        )
        return try decodeJSONPayload(content, as: [IPCSessionSummary].self)
    }

    func listSessionsSince(sinceVersion: Int, limit: Int = 200) async throws -> (sessions: [IPCSessionSummary], maxVersion: Int) {
        let content = try await sendRPC(
            method: "session.list_since",
            params: [
                "since_version": AnyCodable(sinceVersion),
                "limit": AnyCodable(max(1, min(limit, 500))),
            ]
        )
        let result = try decodeJSONPayload(content, as: IPCSessionListSinceResponse.self)
        return (result.sessions, result.maxVersion)
    }

    func getSystemDiagnostics() async throws -> IPCSystemDiagnostics {
        let content = try await sendRPC(method: "system.diagnostics", params: [:])
        return try decodeJSONPayload(content, as: IPCSystemDiagnostics.self)
    }

    func deleteSession(sessionId: String) async throws {
        _ = try await sendRPC(
            method: "session.delete",
            params: ["session_id": AnyCodable(sessionId)]
        )
    }

    func deleteSessions(sessionIds: [String]) async throws -> (deletedSessionIds: [String], failed: [String: String]) {
        let normalized = Array(
            Set(
                sessionIds
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ).sorted()
        guard !normalized.isEmpty else { return ([], [:]) }
        let content = try await sendRPC(
            method: "session.delete_many",
            params: ["session_ids": AnyCodable(normalized)]
        )
        let parsed = try decodeJSONPayload(content, as: IPCDeleteSessionsResult.self)
        var failedById: [String: String] = [:]
        for failure in parsed.failed {
            failedById[failure.sessionId] = failure.error
        }
        return (parsed.deletedSessionIds, failedById)
    }

    func sessionHistory(sessionId: String, limit: Int = 500) async throws -> [IPCSessionMessage] {
        let clamped = max(1, min(limit, 2000))
        let content = try await sendRPC(
            method: "session.history",
            params: [
                "session_id": AnyCodable(sessionId),
                "limit": AnyCodable(clamped),
            ]
        )
        return try decodeJSONPayload(content, as: [IPCSessionMessage].self)
    }

    func sessionHistoryPage(
        sessionId: String,
        direction: String,
        anchorTurnIndex: Int? = nil,
        limit: Int = 120
    ) async throws -> IPCSessionHistoryPage {
        var params: [String: AnyCodable] = [
            "session_id": AnyCodable(sessionId),
            "direction": AnyCodable(direction),
            "limit": AnyCodable(max(1, min(limit, 120))),
        ]
        if let anchorTurnIndex {
            params["anchor_turn_index"] = AnyCodable(anchorTurnIndex)
        }
        let content = try await sendRPC(
            method: "session.history_page",
            params: params
        )
        return try decodeJSONPayload(content, as: IPCSessionHistoryPage.self)
    }

    func listModels(forceRefresh: Bool = false) async throws -> IPCModelCatalog {
        let content = try await sendRPC(
            method: "models.list",
            params: ["force_refresh": AnyCodable(forceRefresh)]
        )
        return try decodeJSONPayload(content, as: IPCModelCatalog.self)
    }

    func renameSession(sessionId: String, title: String) async throws -> IPCSessionSummary {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = try await sendRPC(
            method: "session.rename",
            params: [
                "session_id": AnyCodable(sessionId),
                "title": AnyCodable(trimmed),
            ]
        )
        return try decodeJSONPayload(content, as: IPCSessionSummary.self)
    }

    func setSessionMode(sessionId: String, memoryMode: String) async throws -> IPCSessionSummary {
        let content = try await sendRPC(
            method: "session.set_mode",
            params: [
                "session_id": AnyCodable(sessionId),
                "memory_mode": AnyCodable(memoryMode),
            ]
        )
        return try decodeJSONPayload(content, as: IPCSessionSummary.self)
    }

    func listMemories(sessionId: String, limit: Int = 100) async throws -> [IPCMemoryEntry] {
        let clamped = max(1, min(limit, 500))
        let content = try await sendRPC(
            method: "memory.list",
            params: [
                "session_id": AnyCodable(sessionId),
                "limit": AnyCodable(clamped),
            ]
        )
        return try decodeJSONPayload(content, as: [IPCMemoryEntry].self)
    }

    func deleteMemory(sessionId: String, memoryId: String) async throws -> Bool {
        let content = try await sendRPC(
            method: "memory.delete",
            params: [
                "session_id": AnyCodable(sessionId),
                "memory_id": AnyCodable(memoryId),
            ]
        )
        let parsed = try decodeJSONPayload(content, as: IPCDeleteMemoryResult.self)
        return parsed.deleted
    }

    // MARK: - Notes

    func listNotes(sessionId: String, limit: Int = 200) async throws -> [IPCNote] {
        let clamped = max(1, min(limit, 500))
        let content = try await sendRPC(
            method: "notes.list",
            params: [
                "session_id": AnyCodable(sessionId),
                "limit": AnyCodable(clamped),
            ]
        )
        return try decodeJSONPayload(content, as: [IPCNote].self)
    }

    func createNote(
        sessionId: String,
        content: String,
        source: String = "user",
        title: String? = nil,
        workspaceKind: String? = nil
    ) async throws -> IPCNote {
        var params: [String: AnyCodable] = [
            "session_id": AnyCodable(sessionId),
            "content": AnyCodable(content),
            "source": AnyCodable(source),
        ]
        if let title {
            params["title"] = AnyCodable(title)
        }
        if let workspaceKind {
            params["workspace_kind"] = AnyCodable(workspaceKind)
        }
        let result = try await sendRPC(
            method: "notes.create",
            params: params
        )
        return try decodeJSONPayload(result, as: IPCNote.self)
    }

    func updateNote(
        sessionId: String,
        noteId: String,
        content: String? = nil,
        isPinned: Bool? = nil,
        title: String? = nil
    ) async throws -> IPCNote {
        var params: [String: AnyCodable] = [
            "session_id": AnyCodable(sessionId),
            "note_id": AnyCodable(noteId),
        ]
        if let content { params["content"] = AnyCodable(content) }
        if let isPinned { params["is_pinned"] = AnyCodable(isPinned) }
        if let title { params["title"] = AnyCodable(title) }
        let result = try await sendRPC(method: "notes.update", params: params)
        return try decodeJSONPayload(result, as: IPCNote.self)
    }

    func deleteNote(sessionId: String, noteId: String) async throws -> Bool {
        let content = try await sendRPC(
            method: "notes.delete",
            params: [
                "session_id": AnyCodable(sessionId),
                "note_id": AnyCodable(noteId),
            ]
        )
        let parsed = try decodeJSONPayload(content, as: IPCDeleteNoteResult.self)
        return parsed.deleted
    }

    func listNoteVersions(sessionId: String, noteId: String) async throws -> [IPCNoteVersion] {
        let content = try await sendRPC(
            method: "notes.list_versions",
            params: [
                "session_id": AnyCodable(sessionId),
                "note_id": AnyCodable(noteId),
            ]
        )
        return try decodeJSONPayload(content, as: [IPCNoteVersion].self)
    }

    /// `capabilities`: the names to report (the manifest's, read fresh, when nil).
    func registerDevice(_ manifest: DeviceBridgeManifest,
                        capabilities: [String]? = nil) async throws -> IPCRegisteredDevice {
        let names = (capabilities ?? manifest.capabilityNames).filter { name in
            supports(ShellCapabilities.installProtection) || !(name == "shell" || name.hasPrefix("shell."))
        }
        let content = try await sendRPC(
            method: "device.register",
            params: [
                "device_id": AnyCodable(manifest.deviceId),
                "platform": AnyCodable(manifest.platform),
                "device_name": AnyCodable(manifest.deviceName),
                "app_version": AnyCodable(manifest.appVersion),
                "capabilities": AnyCodable(names),
                "supported_tools": AnyCodable(manifest.supportedTools),
            ]
        )
        return try decodeJSONPayload(content, as: IPCRegisteredDevice.self)
    }

    func confirmCurrentToolExecution(approved: Bool) async throws {
        guard let requestId = currentRequestId else {
            throw IPCRequestError.invalidPayload("No active request awaiting confirmation.")
        }
        _ = try await sendRPC(
            method: "tool.confirm",
            params: [
                "request_id": AnyCodable(requestId),
                "approved": AnyCodable(approved),
            ]
        )
    }
    
    /// Answers a tool's owner-approval card (`approval_id` from its PENDING card).
    /// `decision` is "once", "always" or "deny"; `ownerAuthenticated` only after
    /// Touch ID or the login password succeeded for this card.
    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        _ = try await sendRPC(
            method: "tool.confirm",
            params: [
                "request_id": AnyCodable(approvalId),
                "approved": AnyCodable(decision != "deny"),
                "decision": AnyCodable(decision),
                "owner_authenticated": AnyCodable(ownerAuthenticated),
            ]
        )
    }

    // MARK: - Tasks and receipts (BACKEND.md R5)

    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult {
        var params: [String: AnyCodable] = ["limit": AnyCodable(max(1, min(limit, 100)))]
        if let sessionID { params["session_id"] = AnyCodable(sessionID) }
        if let beforeMs { params["before_ms"] = AnyCodable(beforeMs) }
        let content = try await sendRPC(method: "task.list", params: params)
        return try decodeJSONPayload(content, as: IPCTaskListResult.self)
    }

    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt {
        let content = try await sendRPC(method: "task.receipt", params: [
            "task_id": AnyCodable(taskID), "check_undo": AnyCodable(checkUndo),
        ])
        return try decodeJSONPayload(content, as: IPCTaskReceipt.self)
    }

    /// P2 accepts an explicit owner gesture over the authenticated Mac connection. P8
    /// additionally binds an owner signature to these exact IDs (architecture A-22).
    /// A host advertising any signing surface needs the signed transport before it can undo.
    static func supportsReceiptUndo(features: Set<String>) -> Bool {
        features.contains("files.undo") && features.isDisjoint(with: OwnerAuthMethods.features)
    }

    var supportsReceiptUndo: Bool { Self.supportsReceiptUndo(features: backendFeatures) }

    func filesUndo(taskID: String, opIDs: [String]) async throws -> IPCFilesUndoResult {
        guard isAuthenticatedTransport else { throw IPCRequestError.notConnected }
        guard supports("files.undo") else { throw IPCRequestError.missingFeatures(["files.undo"]) }
        guard supportsReceiptUndo else {
            throw IPCRequestError.refused(reason: "owner_auth_required",
                                          message: "This backend requires signed owner confirmation for undo.")
        }
        let content = try await sendRPC(method: "files.undo", params: [
            "task_id": AnyCodable(taskID), "op_ids": AnyCodable(opIDs),
        ])
        let reply = try decodeJSONPayload(content, as: IPCFilesUndoResult.self)
        guard reply.taskID == taskID else {
            throw IPCRequestError.invalidPayload("The undo reply belongs to a different task.")
        }
        return reply
    }

    // MARK: - Shell "always allow" list

    /// The exact shell commands the owner chose "Always allow" for.
    func shellAllowList() async throws -> [String] {
        let content = try await sendRPC(method: "shell.allow_list", params: [:])
        return try decodeJSONPayload(content, as: IPCShellAllowListResult.self).commands
    }

    /// Revokes one exact command from that list.
    func shellAllowRemove(_ command: String) async throws {
        _ = try await sendRPC(
            method: "shell.allow_remove",
            params: ["command": AnyCodable(command)]
        )
    }

    #if os(macOS)
    // MARK: - Shell run messages (docs/shell-protocol.md §3)

    /// `shell.output {run_id, text, seq}`: one redacted drawer chunk.
    func sendShellOutput(runId: String, text: String, seq: Int) async throws {
        _ = try await sendRPC(method: "shell.output",
                              params: Self.anyCodable(ShellWire.outputParams(runId: runId, text: text, seq: seq)))
    }

    /// `shell.done` (built by `ShellWire.doneParams`).
    func sendShellDone(_ params: [String: Any]) async throws {
        _ = try await sendRPC(method: "shell.done", params: Self.anyCodable(params))
    }

    /// `bridge.redeem {run_id, argv, ticket}` (Phase F): the backend's decision for one `mac`
    /// call from the agent's VM, as the JSON text of the result.
    func sendBridgeRedeem(_ params: [String: Any]) async throws -> String {
        try await sendRPC(method: "bridge.redeem", params: Self.anyCodable(params))
    }

    /// The agent environment's owner controls (access modes, landing undo, conflicts): UI-only
    /// RPCs, named here so nothing else can be sent through this door.
    static let agentEnvironmentMethods: Set<String> = [
        "access.list", "access.get", "access.set", "access.add_folder", "access.remove_folder", "access.set_folder",
        "shell.landing_undo", "shell.conflict_resolve",
    ]

    func sendAgentEnvironmentRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        guard Self.agentEnvironmentMethods.contains(method) else {
            throw IPCRequestError.invalidPayload("\(method) isn't an agent environment control")
        }
        return try await sendRPC(method: method, params: params)
    }

    /// `shell.stop {run_id}`: the owner pressed Stop in the drawer.
    func sendShellStop(runId: String) async throws {
        _ = try await sendRPC(method: "shell.stop", params: Self.anyCodable(ShellWire.stopParams(runId: runId)))
    }

    /// `shell.jobs {session_id, jobs}`: the session's live background jobs.
    func sendShellJobs(sessionId: String, jobs: [BackgroundJobs.Job]) async throws {
        _ = try await sendRPC(method: "shell.jobs", params: Self.anyCodable(
            ShellWire.jobsParams(sessionId: sessionId, jobs: jobs)))
    }

    private static func anyCodable(_ params: [String: Any]) -> [String: AnyCodable] {
        params.mapValues { AnyCodable($0) }
    }
    #endif

    /// Sends a screen capture response back to the backend.
    func sendScreenCapture(
        requestId: String,
        imageData: Data,
        ocrText: String,
        width: Int,
        height: Int
    ) async throws {
        _ = try await sendRPC(
            method: "screen.capture_response",
            params: [
                "request_id": AnyCodable(requestId),
                "image_data": AnyCodable(imageData.base64EncodedString()),
                "ocr_text": AnyCodable(ocrText),
                "width": AnyCodable(width),
                "height": AnyCodable(height),
            ]
        )
    }

    /// Sends an error response when screen capture fails.
    func sendScreenCaptureError(requestId: String, error: String) async throws {
        _ = try await sendRPC(
            method: "screen.capture_response",
            params: [
                "request_id": AnyCodable(requestId),
                "image_data": AnyCodable(""),
                "ocr_text": AnyCodable(""),
                "width": AnyCodable(0),
                "height": AnyCodable(0),
                "error": AnyCodable(error),
            ]
        )
    }

    /// Requests the backend abort the active computer-use session (kill switch).
    /// It also denies every pending computer-use approval.
    func sendComputerStop() async throws {
        _ = try await sendRPC(method: "computer.stop", params: [:])
    }

    /// Sends a proxied tool execution result back to the backend.
    func sendToolExecuteResponse(proxyKey: String, result: [String: Any]) async throws {
        _ = try await sendRPC(
            method: "tool.execute_response",
            params: [
                "proxy_key": AnyCodable(proxyKey),
                "result": AnyCodable(result),
            ]
        )
    }

    /// Cancels the foreground request (the visible chat's).
    func cancel() async {
        guard let requestId = currentRequestId else { return }
        await cancel(requestId: requestId)
    }

    /// Cancels one prompt, on screen or not (Stop on a chat that is working in the background).
    ///
    /// Session 6 (Stop is instant): the prompt ends here, in this call, the way a cancelled
    /// reply would end it; the backend's own reply waits on its durable outbox and is not
    /// waited for. Whatever the backend still sends for it is dropped, and the backend aborts
    /// the model's HTTP request when the cancel arrives.
    func cancel(requestId: String) async {
        guard var track = prompts[requestId], track.isInFlight, !track.cancellationPending else { return }
        let foreground = requestId == currentRequestId
        track.cancellationPending = true
        prompts[requestId] = track
        if foreground {
            forget(requestId)
            currentRequestId = nil
            isStreaming = false
            isCancellationPending = false
            onPromptEnded?(requestId)
            onCancelled?()
            emitStatusChange(.idle, nil)
        } else {
            finishInBackground(requestId, .cancelled)
        }
        guard isConnected else { return }
        // The prompt is already over on screen; a cancel that can't be sent changes nothing
        // here (a connection that dropped ends every prompt anyway).
        try? await socketManager.sendCancel(targetRequestId: requestId)
    }

    /// Makes `requestId` the foreground prompt (its chat is now on screen) and replays what
    /// it has received so far through the live callbacks, in order: status, text, tool calls,
    /// usage, then its ending if it already ended. `nil` puts every prompt in the background.
    func focus(requestId: String?) {
        currentRequestId = requestId
        lastDeliveredStatusSignature = nil
        guard let requestId, let track = prompts[requestId] else {
            currentRequestId = nil
            streamingText = ""
            isStreaming = false
            isCancellationPending = false
            lastResultUsage = nil
            return
        }
        streamingText = track.streamingText
        isStreaming = track.isInFlight && !track.streamDone && !track.cancellationPending
        isCancellationPending = track.cancellationPending
        lastResultUsage = track.usage
        if let status = track.status { emitStatusChange(status, track.statusDetail) }
        if !track.streamingText.isEmpty || track.streamDone {
            onStreamUpdate?("", track.streamingText, track.streamDone)
        }
        prompts[requestId]?.toolCalls.removeAll()
        for call in track.toolCalls { onToolCall?(call) }
        guard let terminal = track.terminal else { return }
        forget(requestId)
        currentRequestId = nil
        isStreaming = false
        isCancellationPending = false
        switch terminal {
        case .completed(let content):
            onComplete?(content)
            emitStatusChange(.complete, nil)
        case .cancelled:
            onCancelled?()
            emitStatusChange(.idle, nil)
        case .failed(let message, _, _):
            lastError = message
            onError?(message)
            emitStatusChange(.error(message: message), message)
        }
    }

    /// Drops a finished prompt the app no longer needs (its chat was deleted or reloaded).
    func forget(_ requestId: String) {
        prompts.removeValue(forKey: requestId)
        finishedOrder.removeAll { $0 == requestId }
    }

    /// A prompt not on screen ended: keep it for its chat's next focus, newest 32 only.
    private func finishInBackground(_ requestId: String, _ terminal: PromptTerminal) {
        guard var track = prompts[requestId] else { return }
        track.terminal = terminal
        prompts[requestId] = track
        finishedOrder.append(requestId)
        while finishedOrder.count > Self.maxFinishedBackgroundPrompts {
            prompts.removeValue(forKey: finishedOrder.removeFirst())
        }
        onBackgroundPrompt?(requestId, track.sessionId, .finished(terminal))
        onPromptEnded?(requestId)
    }

    /// The connection is gone: every prompt ends. Background chats hear it as a failure; the
    /// foreground chat is reset by the app's disconnect handling, as before.
    private func endAllPrompts() {
        let lost = "The connection to the backend was lost before this answer finished."
        let inFlight = prompts.values.filter(\.isInFlight).map(\.requestId)
        let background = prompts.values.filter { $0.isInFlight && $0.requestId != currentRequestId }
        prompts.removeAll()
        finishedOrder.removeAll()
        for track in background {
            onBackgroundPrompt?(track.requestId, track.sessionId,
                                .finished(.failed(message: lost, code: nil, data: nil)))
        }
        for requestId in inFlight { onPromptEnded?(requestId) }
    }
    
    /// Sends a ping to verify the backend is responsive
    /// - Returns: True if ping was successful (response received), false otherwise
    func ping() async -> Bool {
        guard isConnected else { return false }
        guard pendingPingId == nil else { return false }
        
        do {
            let requestId = try await socketManager.sendPing()
            return await withCheckedContinuation { continuation in
                pendingPingId = requestId
                pendingPingContinuation = continuation
                pendingPingTimeoutTask?.cancel()
                pendingPingTimeoutTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: pingTimeoutNanoseconds)
                    ignoredPingIds.insert(requestId)
                    completePingIfNeeded(requestId: requestId, success: false)
                }
            }
        } catch {
            return false
        }
    }
    
    /// Reconnects to the backend
    func reconnect() async {
        disconnect()
        await connect()
    }

    private func authenticateAndNegotiate(generation: UInt64) async throws {
        guard generation == authConfigurationGeneration else { throw IPCRequestError.disconnected }
        guard let authToken, !authToken.isEmpty else {
            throw IPCRequestError.authConfigMissing
        }

        let requestPid = Int(ProcessInfo.processInfo.processIdentifier)
        var authParams: [String: AnyCodable] = [
            "protocol_version": AnyCodable(expectedProtocolVersion),
            "client_name": AnyCodable("AIAgentUI"),
            "client_pid": AnyCodable(requestPid),
            "auth_token": AnyCodable(authToken),
        ]
        if let rotationToken {
            authParams["rotation_token"] = AnyCodable(rotationToken)
        }
        let content = try await sendRPC(
            method: "auth.hello",
            params: authParams
        )
        // A reply already queued before configureAuthToken must not restore
        // authority from the previous launch, or supply its reconnect token.
        guard generation == authConfigurationGeneration else { throw IPCRequestError.disconnected }
        let auth = try decodeJSONPayload(content, as: IPCAuthHelloResponse.self)
        guard auth.authenticated else {
            throw IPCRequestError.backend(message: "Backend rejected auth.hello", code: nil)
        }
        guard auth.protocolVersion == expectedProtocolVersion else {
            throw IPCRequestError.protocolMismatch(
                expected: expectedProtocolVersion,
                actual: auth.protocolVersion
            )
        }
        let featureSet = Set(auth.features)
        let missing = requiredBackendFeatures.subtracting(featureSet).sorted()
        if !missing.isEmpty {
            throw IPCRequestError.missingFeatures(missing)
        }

        // Store new rotation token for next reconnect.
        rotationToken = auth.rotationToken

        isAuthenticatedTransport = true
        backendFeatures = featureSet
        negotiatedProtocolVersion = auth.protocolVersion
        isConnected = true
        lastError = nil
        emitStatusChange(.idle, nil)
    }
    
    // MARK: - Private Handlers
    
    private func handleStateChange(_ state: SocketManager.ConnectionState) {
        DebugLogger.log("ipc_state_change", fields: ["state": String(describing: state)])
        switch state {
        case .connected:
            if isAuthenticatedTransport {
                isConnected = true
                lastError = nil
                emitStatusChange(.idle, nil)
            } else {
                isConnected = false
                emitStatusChange(.connecting, "Authenticating IPC session...")
            }
            
        case .disconnected:
            isAuthenticatedTransport = false
            backendFeatures = []
            negotiatedProtocolVersion = nil
            isConnected = false
            isStreaming = false
            isCancellationPending = false
            endAllPrompts()
            currentRequestId = nil
            if let pendingPingId = pendingPingId {
                ignoredPingIds.insert(pendingPingId)
                completePingIfNeeded(requestId: pendingPingId, success: false)
            }
            failAllPendingRPCs(IPCRequestError.disconnected)
            
        case .connecting:
            emitStatusChange(.connecting, nil)
            
        case .failed(let error):
            isAuthenticatedTransport = false
            backendFeatures = []
            negotiatedProtocolVersion = nil
            isConnected = false
            isStreaming = false
            isCancellationPending = false
            if let pendingPingId = pendingPingId {
                ignoredPingIds.insert(pendingPingId)
                completePingIfNeeded(requestId: pendingPingId, success: false)
            }
            failAllPendingRPCs(IPCRequestError.backend(message: error, code: nil))
            handleError(error)
            endAllPrompts()
        }
    }
    
    private func handleStatusUpdate(_ status: AgentStatus, requestId: String, detail: String?) {
        // Only this client's own prompts; a prompt being cancelled reports nothing more.
        guard var track = prompts[requestId], track.isInFlight, !track.cancellationPending else { return }
        track.status = status
        track.statusDetail = detail
        prompts[requestId] = track
        guard requestId == currentRequestId else {
            onBackgroundPrompt?(requestId, track.sessionId, .status(status, detail))
            return
        }

        emitStatusChange(status, detail)
        
        // Update streaming state based on status
        switch status {
        case .streaming:
            isStreaming = true
        case .complete, .error, .idle, .planReady:
            isStreaming = false
        default:
            break
        }
    }
    
    private func handleStreamingUpdate(requestId: String, delta: String, text: String, isDone: Bool) {
        guard var track = prompts[requestId], track.isInFlight, !track.cancellationPending else { return }
        let trackChanged = track.streamingText != text
        track.streamingText = text
        track.streamDone = track.streamDone || isDone
        prompts[requestId] = track
        guard requestId == currentRequestId else {
            if trackChanged { onBackgroundPrompt?(requestId, track.sessionId, .text(text)) }
            return
        }

        let isTextChanged = streamingText != text
        if isTextChanged {
            streamingText = text
        }
        if isTextChanged || isDone {
            onStreamUpdate?(delta, text, isDone)
        }
        
        if isDone {
            isStreaming = false
        }
    }
    
    private func handleToolCall(_ toolCall: ToolCall, requestId: String) {
        // Agent runs: a run's approval card goes to the Run board, not the chat stream.
        if toolCall.status == .pending, RunStore.shared.receiveApproval(toolCall, requestID: requestId) {
            return
        }
        guard var track = prompts[requestId], track.isInFlight, !track.cancellationPending else { return }
        guard requestId == currentRequestId else {
            track.record(toolCall)
            prompts[requestId] = track
            onBackgroundPrompt?(requestId, track.sessionId, .toolCall(toolCall))
            return
        }

        onToolCall?(toolCall)
        switch toolCall.status {
        case .pending, .executing:
            emitStatusChange(.callingTool(toolName: toolCall.name), "Using \(toolCall.name)")
        case .success, .failed:
            break
        }
    }
    
    private func handleComplete(requestId: String, content: String?) {
        if ignoredPingIds.remove(requestId) != nil {
            logRequestCompletion(requestId: requestId, kind: "ping_ignored", error: nil)
            return
        }
        if let pendingPingId = pendingPingId, pendingPingId == requestId {
            completePingIfNeeded(requestId: requestId, success: true)
            logRequestCompletion(requestId: requestId, kind: "ping", error: nil)
            return
        }
        if let continuation = pendingRPCContinuations.removeValue(forKey: requestId) {
            clearRPCTimeout(for: requestId)
            logRequestCompletion(requestId: requestId, kind: "rpc", error: nil)
            continuation.resume(returning: content ?? "")
            return
        }
        
        // Log completion to cleanup timing tracking regardless of active status
        logRequestCompletion(requestId: requestId, kind: "prompt", error: nil)

        guard let track = prompts[requestId], track.isInFlight else { return }
        guard requestId == currentRequestId else {
            finishInBackground(requestId, track.cancellationPending ? .cancelled : .completed(content: content))
            return
        }
        forget(requestId)
        onPromptEnded?(requestId)

        if track.cancellationPending {
            isStreaming = false
            isCancellationPending = false
            currentRequestId = nil
            onCancelled?()
            emitStatusChange(.idle, nil)
            return
        }

        isStreaming = false
        isCancellationPending = false
        currentRequestId = nil
        onComplete?(content)
        emitStatusChange(.complete, nil)
    }

    private func handleResultUsage(requestId: String, usage: ResultUsage?) {
        guard var track = prompts[requestId], track.isInFlight else { return }
        let reported = supports("result.usage") ? usage : nil
        guard reported != nil || track.usage != nil else { return }
        track.usage = reported
        prompts[requestId] = track
        guard requestId == currentRequestId else {
            if let reported { onBackgroundPrompt?(requestId, track.sessionId, .usage(reported)) }
            return
        }
        lastResultUsage = reported
    }

    private func emitStatusChange(_ status: AgentStatus, _ detail: String?) {
        let normalizedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let signature = "\(status.signatureKey)|\(normalizedDetail)"
        guard lastDeliveredStatusSignature != signature else { return }
        lastDeliveredStatusSignature = signature
        onStatusChange?(status, normalizedDetail.isEmpty ? nil : normalizedDetail)
    }
    
    private func _asString(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func _asDouble(_ value: Any?) -> Double? {
        if let value = value as? Double {
            return value.isFinite ? value : nil
        }
        if let value = value as? Int {
            return Double(value)
        }
        if let value = value as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Double(trimmed), parsed.isFinite else { return nil }
            return parsed
        }
        return nil
    }

    private func parseRequestTimeoutPayload(
        requestId: String?,
        code: Int?,
        data: [String: Any]?,
        normalizedMessage: String
    ) -> IPCRequestTimeoutPayload? {
        let isTimeoutCode = (code == requestTimeoutErrorCode)
        let dataCode = _asString(data?["code"])
        let dataLooksLikeTimeout = (dataCode?.hasSuffix("_timeout") == true)
        guard isTimeoutCode || dataLooksLikeTimeout else { return nil }

        let resolvedRequestId = _asString(data?["request_id"])
            ?? requestId?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "global"
        let resolvedCode = dataCode ?? "request_timeout"
        let phase = _asString(data?["phase"]) ?? "request"
        let operation = _asString(data?["operation"]) ?? "unknown"
        let timeoutSeconds = _asDouble(data?["timeout_seconds"])
        let elapsedSeconds = _asDouble(data?["elapsed_seconds"])
        let userMessage = _asString(data?["user_message"]) ?? normalizedMessage
        return IPCRequestTimeoutPayload(
            requestId: resolvedRequestId,
            code: resolvedCode,
            phase: phase,
            operation: operation,
            timeoutSeconds: timeoutSeconds,
            elapsedSeconds: elapsedSeconds,
            userMessage: userMessage
        )
    }

    private func handleError(
        _ message: String,
        requestId: String? = nil,
        code: Int? = nil,
        data: [String: Any]? = nil
    ) {
        let normalizedMessage: String = {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown backend error." : trimmed
        }()
        let userVisibleMessage: String = {
            guard let code else { return normalizedMessage }
            // Session 7: Google's own refusal reads as its plain sentence, not a backend error.
            if ProviderStop.isProviderReason(data?["reason"] as? String) { return normalizedMessage }
            let hasCode = normalizedMessage.contains("(\(code))")
                || normalizedMessage.contains("code \(code)")
            if hasCode {
                return normalizedMessage
            }
            return "Backend error (\(code)): \(normalizedMessage)"
        }()
        let timeoutPayload = parseRequestTimeoutPayload(
            requestId: requestId,
            code: code,
            data: data,
            normalizedMessage: normalizedMessage
        )

        if let requestId = requestId,
           let pendingPingId = pendingPingId,
           pendingPingId == requestId {
            completePingIfNeeded(requestId: requestId, success: false)
            logRequestCompletion(requestId: requestId, kind: "ping", error: userVisibleMessage)
            return
        }
        if let requestId = requestId, ignoredPingIds.remove(requestId) != nil {
            logRequestCompletion(requestId: requestId, kind: "ping_ignored", error: userVisibleMessage)
            return
        }
        if let requestId = requestId,
           let continuation = pendingRPCContinuations.removeValue(forKey: requestId) {
            clearRPCTimeout(for: requestId)
            logRequestCompletion(requestId: requestId, kind: "rpc", error: normalizedMessage)
            if let data, let reason = data["reason"] as? String {
                continuation.resume(throwing: IPCRequestError.refused(
                    reason: reason, message: message, data: data.mapValues { AnyCodable($0) }
                ))
            } else {
                continuation.resume(throwing: IPCRequestError.backend(message: normalizedMessage, code: code))
            }
            return
        }
        
        // Cleanup timing for prompt requests
        if let requestId = requestId {
             logRequestCompletion(requestId: requestId, kind: "prompt", error: normalizedMessage)
        }

        let isGlobalError = requestId == nil || requestId == "" || requestId == "global"
        let normalizedLower = normalizedMessage.lowercased()
        let isCancellation = code == -32800
            || normalizedLower.contains("request cancelled by user")
            || normalizedLower.contains("request canceled by user")

        // A request-scoped error ends that prompt only. One of a chat not on screen is kept
        // for that chat; one of no prompt this client follows is ignored.
        if let requestId = requestId, !isGlobalError {
            guard let track = prompts[requestId], track.isInFlight else { return }
            guard requestId == currentRequestId else {
                finishInBackground(requestId, isCancellation || track.cancellationPending
                    ? .cancelled : .failed(message: userVisibleMessage, code: code, data: data))
                return
            }
        }

        if let timeoutPayload {
            onRequestTimeout?(timeoutPayload)
        }

        if isGlobalError || requestId == currentRequestId {
            if let foreground = currentRequestId {
                let ended = prompts[foreground]?.isInFlight == true
                forget(foreground)
                if ended { onPromptEnded?(foreground) }
            }
            currentRequestId = nil
            isCancellationPending = false
        }
        if isCancellation {
            isCancellationPending = false
        }
        if isCancellation {
            lastError = nil
            isStreaming = false
            onCancelled?()
            emitStatusChange(.idle, nil)
            return
        }

        lastError = userVisibleMessage
        isStreaming = false
        onError?(userVisibleMessage)
        emitStatusChange(.error(message: userVisibleMessage), userVisibleMessage)
    }

    private func handleSystemMessage(_ response: SystemResponse, requestId: String) {
        guard response.system.event == "lifecycle" else { return }
        guard let domain = response.system.domain?.trimmingCharacters(in: .whitespacesAndNewlines),
              let action = response.system.action?.trimmingCharacters(in: .whitespacesAndNewlines),
              !domain.isEmpty,
              !action.isEmpty else {
            return
        }
        let payload = response.system.payload?.mapValues { $0.value } ?? [:]
        onSystemEvent?(
            IPCSystemEvent(
                domain: domain,
                action: action,
                payload: payload,
                seq: response.system.seq,
                requestID: requestId.isEmpty ? nil : requestId
            )
        )
    }
    
    private func completePingIfNeeded(requestId: String, success: Bool) {
        guard pendingPingId == requestId else { return }
        pendingPingId = nil
        pendingPingTimeoutTask?.cancel()
        pendingPingTimeoutTask = nil
        if let continuation = pendingPingContinuation {
            pendingPingContinuation = nil
            continuation.resume(returning: success)
        }
    }

    private func sendRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        guard socketManager.state == .connected else {
            throw IPCRequestError.notConnected
        }
        let correlationId = UUID().uuidString
        var finalParams = params
        if finalParams["correlation_id"] == nil {
            finalParams["correlation_id"] = AnyCodable(correlationId)
        }
        let request = IPCRequest(method: method, params: finalParams)
        let data = try JSONEncoder().encode(request)
        guard let payload = String(data: data, encoding: .utf8) else {
            throw IPCRequestError.invalidPayload("Could not encode request payload.")
        }
        return try await sendEncodedRPC(requestId: request.id, method: method, correlationId: correlationId,
                                        payload: payload)
    }

    /// Sends an already-encoded JSON-RPC request and waits for its reply.
    private func sendEncodedRPC(requestId: String, method: String, correlationId: String,
                                payload: String) async throws -> String {
        guard socketManager.state == .connected else {
            throw IPCRequestError.notConnected
        }
        requestStartTimes[requestId] = Date()
        DebugLogger.log(
            "rpc_send",
            fields: [
                "method": method,
                "request_id": requestId,
                "correlation_id": correlationId,
            ]
        )
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            pendingRPCContinuations[requestId] = continuation
            scheduleRPCTimeout(requestId: requestId, method: method)
            // A disconnect or timeout can retire this request before its write task runs.
            Task { @MainActor in
                guard pendingRPCContinuations[requestId] != nil else { return }
                do {
                    try await socketManager.send(payload)
                } catch {
                    if let pending = pendingRPCContinuations.removeValue(forKey: requestId) {
                        clearRPCTimeout(for: requestId)
                        requestStartTimes.removeValue(forKey: requestId)
                        pending.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func decodeJSONPayload<T: Decodable>(_ content: String, as type: T.Type) throws -> T {
        guard let data = content.data(using: .utf8) else {
            throw IPCRequestError.invalidPayload("Response is not UTF-8.")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw IPCRequestError.invalidPayload(error.localizedDescription)
        }
    }

    private func scheduleRPCTimeout(requestId: String, method: String) {
        pendingRPCTimeoutTasks[requestId]?.cancel()
        let timeout = rpcTimeoutNanoseconds(for: method)
        pendingRPCTimeoutTasks[requestId] = Task { @MainActor [weak self, timeout] in
            try? await Task.sleep(nanoseconds: timeout)
            guard let self else { return }
            guard let continuation = self.pendingRPCContinuations.removeValue(forKey: requestId) else {
                self.pendingRPCTimeoutTasks.removeValue(forKey: requestId)
                return
            }
            self.pendingRPCTimeoutTasks.removeValue(forKey: requestId)
            self.logRequestCompletion(
                requestId: requestId,
                kind: "rpc",
                error: "timeout waiting for \(method)"
            )
            continuation.resume(throwing: IPCRequestError.timeout(method: method))
        }
    }

    private func rpcTimeoutNanoseconds(for method: String) -> UInt64 {
        switch method {
        case "session.delete", "session.delete_many":
            return sessionDeleteRPCTimeoutNanoseconds
        case "bridge.redeem":
            // The backend may ask the owner on a card first (auto-denied at 2:00).
            return bridgeRedeemRPCTimeoutNanoseconds
        case "task.list", "task.receipt":
            return 10_000_000_000
        case "files.undo":
            return 120_000_000_000
        default:
            return defaultRPCTimeoutNanoseconds
        }
    }

    private func clearRPCTimeout(for requestId: String) {
        pendingRPCTimeoutTasks[requestId]?.cancel()
        pendingRPCTimeoutTasks.removeValue(forKey: requestId)
    }

    private func failAllPendingRPCs(_ error: Error) {
        if pendingRPCContinuations.isEmpty {
            return
        }
        let continuations = pendingRPCContinuations.values
        pendingRPCContinuations.removeAll()
        let timeoutTasks = pendingRPCTimeoutTasks.values
        pendingRPCTimeoutTasks.removeAll()
        for task in timeoutTasks {
            task.cancel()
        }
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
        requestStartTimes.removeAll()
    }

    private func logRequestCompletion(requestId: String, kind: String, error: String?) {
        let started = requestStartTimes.removeValue(forKey: requestId)
        let durationMs: String = {
            guard let started else { return "unknown" }
            return String(format: "%.1f", Date().timeIntervalSince(started) * 1000.0)
        }()
        var fields: [String: String] = [
            "kind": kind,
            "request_id": requestId,
            "duration_ms": durationMs,
        ]
        if let error {
            fields["error"] = error
        }
        DebugLogger.log("request_complete", fields: fields)
    }
}

// MARK: - Mock Client for Previews

#if DEBUG
extension IPCClient {
    /// Creates a mock client for SwiftUI previews
    static var mock: IPCClient {
        let client = IPCClient()
        // Mock is disconnected by default
        return client
    }
    
    /// Creates a mock client that simulates being connected
    static var mockConnected: IPCClient {
        let client = IPCClient()
        // Note: In a real mock, we'd set up fake data
        return client
    }
}
#endif

#if os(macOS)
// MARK: - Live computer use (docs/computer-use-live-protocol.md)

extension IPCClient: LiveComputerIPC {
    /// `computer.screen_state` (the provider's payload, verbatim). The payload
    /// (base64 PNG included) is JSON-encoded off the main actor.
    func sendScreenState(_ params: sending [String: Any]) async throws {
        let id = UUID().uuidString
        let correlation = UUID().uuidString
        let json: String? = await Task.detached(priority: .userInitiated) {
            var p = params
            p["correlation_id"] = correlation
            let request: [String: Any] = ["jsonrpc": kJSONRPCVersion, "id": id, "method": "computer.screen_state",
                                          "params": p]
            guard JSONSerialization.isValidJSONObject(request),
                  let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
        guard let json else { throw IPCRequestError.invalidPayload("Could not encode computer.screen_state.") }
        _ = try await sendEncodedRPC(requestId: id, method: "computer.screen_state", correlationId: correlation, payload: json)
    }

    /// `computer.act_result` (the executor's payload, verbatim).
    func sendActResult(_ params: sending [String: Any]) async throws {
        _ = try await sendRPC(method: "computer.act_result", params: params.mapValues { AnyCodable($0) })
    }

    /// `computer.control{action, mode?}`. The ONLY control sender.
    func sendControl(action: String, mode: String?) async throws {
        _ = try await sendRPC(method: "computer.control", params: Self.controlParams(action: action, mode: mode))
    }

    func sendFeedback(phase: String, id: String, text: String?, askId: String?) async throws {
        var params: [String: AnyCodable] = ["phase": AnyCodable(phase), "feedback_id": AnyCodable(id)]
        if let text { params["text"] = AnyCodable(text) }
        if let askId { params["ask_id"] = AnyCodable(askId) }
        _ = try await sendRPC(method: "computer.feedback", params: params)
    }

    /// `computer.steer{kind, text?, ask_id?, point?, element_id?}`.
    func sendSteer(kind: String, text: String?, askId: String?, point: CGPoint?, elementId: Int?) async throws {
        _ = try await sendRPC(method: "computer.steer", params: Self.steerParams(
            kind: kind, text: text, askId: askId, point: point, elementId: elementId))
    }

    /// `tool.confirm{request_id, approved, scope?}`: answers one pending
    /// confirmation by id (guard cards C9; task / per-action approvals with no
    /// scope). Independent of `currentRequestId`.
    func confirmToolExecution(requestId: String, approved: Bool, scope: String? = nil) async throws {
        _ = try await sendRPC(method: "tool.confirm", params: Self.toolConfirmParams(
            requestId: requestId, approved: approved, scope: scope))
    }

    nonisolated static func toolConfirmParams(requestId: String, approved: Bool, scope: String?) -> [String: AnyCodable] {
        var p: [String: AnyCodable] = ["request_id": AnyCodable(requestId), "approved": AnyCodable(approved)]
        if let scope { p["scope"] = AnyCodable(scope) }
        return p
    }

    nonisolated static func controlParams(action: String, mode: String?) -> [String: AnyCodable] {
        var p: [String: AnyCodable] = ["action": AnyCodable(action)]
        if let mode { p["mode"] = AnyCodable(mode) }
        return p
    }

    nonisolated static func steerParams(kind: String, text: String?, askId: String?, point: CGPoint?,
                                        elementId: Int?) -> [String: AnyCodable] {
        var p: [String: AnyCodable] = ["kind": AnyCodable(kind)]
        if let text { p["text"] = AnyCodable(text) }
        if let askId { p["ask_id"] = AnyCodable(askId) }
        if let point { p["point"] = AnyCodable(["x": Double(point.x), "y": Double(point.y)]) }
        if let elementId { p["element_id"] = AnyCodable(elementId) }
        return p
    }
}
#endif

#if os(macOS)
// MARK: - Shell (docs/shell-protocol.md)

extension IPCClient: ShellIPCSending {}
#endif

// MARK: - Agent runs (docs/runs-protocol.md)

extension IPCClient {
    /// `run.*` requests for `RunsClient` (Runs/RunsClient.swift); the reply's `result.content`.
    func sendRunRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendRPC(method: method, params: params)
    }
}

// MARK: - Skills and the Inbox (Session 2, docs/skills-inbox-protocol.md)

extension IPCClient {
    /// `skill.*`, `inbox.*` and `run.background` requests for `SkillsInboxTransport`
    /// (IPC/IPCClient+SkillsInbox.swift); the reply's `result.content`.
    func sendSkillsInboxRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendRPC(method: method, params: params)
    }
}

// MARK: - Mission control, layouts, spend, best-of-N (docs/mission-protocol.md)

extension IPCClient {
    /// Session 3 requests for `MissionClient` (Mission/MissionClient.swift); the reply's `result.content`.
    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendRPC(method: method, params: params)
    }
}

// MARK: - Projects (Session 4, docs/projects-protocol.md)

extension IPCClient {
    /// `project.*` and the session project requests for `ProjectsClient`; the reply's `result.content`.
    func sendProjectsRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendRPC(method: method, params: params)
    }
}
