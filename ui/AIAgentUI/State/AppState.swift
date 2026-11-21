//
//  AppState.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Singleton state management
//

import SwiftUI
import Combine
import Darwin

/// Endpoint selection shared by iOS startup and Settings.
enum RemoteMacEndpoint {
    static func connectURL(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            let host = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
            let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
            guard host.lowercased().hasSuffix(".ts.net"), labels.count >= 3,
                  labels.allSatisfy({ label in
                      !label.isEmpty && label.count <= 63 &&
                      label.first != "-" && label.last != "-" &&
                      label.unicodeScalars.allSatisfy { allowed.contains($0) }
                  }) else { return nil }
            candidate = "wss://\(host):8765"
        }

        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.percentEncodedQuery == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        if scheme == "ws", TailscaleEndpoint.isTailscaleHost(host) {
            components.scheme = "wss"
        } else if scheme != "wss" {
            return nil
        }
        return components.url?.absoluteString
    }
}

enum RemoteMacEndpointError: LocalizedError {
    case invalidEndpoint

    var errorDescription: String? { "The remote Mac requires a valid secure WebSocket endpoint." }
}

enum SessionMemoryMode: String, CaseIterable, Identifiable {
    case on
    case off
    case ephemeral

    var id: String { rawValue }

    var keepsConversation: Bool { self != .off }
    var remembersAcrossConversations: Bool { self == .on }

    func retainingConversation(_ enabled: Bool) -> SessionMemoryMode {
        enabled ? (self == .on ? .on : .ephemeral) : .off
    }

    func rememberingAcrossConversations(_ enabled: Bool) -> SessionMemoryMode {
        enabled ? .on : (self == .off ? .off : .ephemeral)
    }

    var displayName: String {
        switch self {
        case .on:
            return "Across conversations"
        case .off:
            return "Temporary"
        case .ephemeral:
            return "This conversation"
        }
    }

    var description: String {
        switch self {
        case .on:
            return "This conversation saves automatically. Relevant saved memories can be used in other chats."
        case .off:
            return "New messages stay in this running conversation only. Existing saved history is not deleted."
        case .ephemeral:
            return "This conversation saves automatically and survives restart. Cross-chat memory is off."
        }
    }
}

enum ResponseVerbosity: String, CaseIterable, Identifiable {
    case low
    case medium
    case high
    case extraHigh = "extra_high"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low:
            return "Low"
        case .medium:
            return "Medium"
        case .high:
            return "High"
        case .extraHigh:
            return "Extra High"
        }
    }

    var description: String {
        switch self {
        case .low:
            return "Compact replies for faster skim."
        case .medium:
            return "Balanced detail and readability."
        case .high:
            return "Richer explanations with more context."
        case .extraHigh:
            return "Deep-dive responses with alternatives and verification detail."
        }
    }
}

enum ResponsePresentationStyle: String, CaseIterable, Identifiable {
    case readablePro = "readable_pro"
    case glassEditorial = "glass_editorial"
    case denseTechnical = "dense_technical"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .readablePro:
            return "Readable Pro"
        case .glassEditorial:
            return "Glass Editorial"
        case .denseTechnical:
            return "Dense Technical"
        }
    }

    var description: String {
        switch self {
        case .readablePro:
            return "High-clarity hierarchy with clean spacing and scan-friendly structure."
        case .glassEditorial:
            return "Premium layered cards with richer accents and visual depth."
        case .denseTechnical:
            return "Compact, information-dense presentation optimized for technical reading."
        }
    }
}

enum StreamingAnimationStyle: String, CaseIterable, Identifiable {
    case waveReveal = "wave_reveal"
    case typewriterLuxe = "typewriter_luxe"
    case minimalMotion = "minimal_motion"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .waveReveal:
            return "Wave Reveal"
        case .typewriterLuxe:
            return "Typewriter Luxe"
        case .minimalMotion:
            return "Minimal Motion"
        }
    }

    var description: String {
        switch self {
        case .waveReveal:
            return "Smooth chunk reveal with a subtle progress accent."
        case .typewriterLuxe:
            return "Decorative staged reveal with soft pulse highlights."
        case .minimalMotion:
            return "Low-distraction updates with restrained transitions."
        }
    }
}

enum BrowseRestrictionProfile: String, CaseIterable, Identifiable {
    case strict
    case standard
    case flexible

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .strict:
            return "Strict"
        case .standard:
            return "Standard"
        case .flexible:
            return "Flexible"
        }
    }

    var description: String {
        switch self {
        case .strict:
            return "Current locked-down browsing behavior with full compliance gating."
        case .standard:
            return "Balanced browsing with fewer false blocks from robots availability and country inference."
        case .flexible:
            return "Broader browsing access while keeping SSRF, prompt-injection, and PII protections hard."
        }
    }

    var quickMenuDescription: String {
        switch self {
        case .strict:
            return "Highest restrictions and strict compliance enforcement."
        case .standard:
            return "Recommended balanced browsing with fewer false blocks."
        case .flexible:
            return "Broader access while still blocking SSRF, prompt-injection, and PII."
        }
    }
}

struct BrowsePolicyNotice: Equatable, Sendable {
    let profile: BrowseRestrictionProfile
    let message: String
    let hasWarnings: Bool

    var badgeText: String {
        if hasWarnings {
            return "Web warning"
        }
        return "Web \(profile.displayName)"
    }
}

enum ExecutionMode: String, CaseIterable, Identifiable {
    case direct
    case plan
    case teacher

    var id: String { rawValue }
    
    var config: ModeConfig {
        switch self {
        case .direct: return DirectModeConfig()
        case .plan: return PlanModeConfig()
        case .teacher: return TeacherModeConfig()
        }
    }

    var displayName: String { config.displayName }
    var description: String { config.description }
    var badgeText: String { config.badgeText }
}

struct SessionListItem: Identifiable, Equatable {
    let sessionId: String
    let title: String
    let memoryMode: SessionMemoryMode
    let updatedAt: Double
    let status: String
    /// Projects (Session 4): nil for a normal chat (Recents).
    var projectID: String? = nil

    var id: String { sessionId }

    var shortLabel: String {
        if title.count > 28 {
            return String(title.prefix(27)) + "…"
        }
        return title
    }

    init(from payload: IPCSessionSummary) {
        self.sessionId = payload.sessionId
        self.title = payload.title
        self.memoryMode = SessionMemoryMode(rawValue: payload.memoryMode) ?? .on
        self.updatedAt = payload.updatedAt
        self.status = payload.status
        self.projectID = payload.projectId
    }

    init(from payload: IPCCreatedSession) {
        self.sessionId = payload.sessionId
        self.title = payload.title
        self.memoryMode = SessionMemoryMode(rawValue: payload.memoryMode) ?? .on
        self.updatedAt = payload.createdAt
        self.status = "active"
    }

    init(
        sessionId: String,
        title: String,
        memoryMode: SessionMemoryMode,
        updatedAt: Double,
        status: String
    ) {
        self.sessionId = sessionId
        self.title = title
        self.memoryMode = memoryMode
        self.updatedAt = updatedAt
        self.status = status
    }

    func with(memoryMode: SessionMemoryMode) -> SessionListItem {
        SessionListItem(
            sessionId: sessionId,
            title: title,
            memoryMode: memoryMode,
            updatedAt: updatedAt,
            status: status
        )
    }
}

private struct PersistedSessionSummary: Codable, Sendable {
    let sessionId: String
    let title: String
    let memoryMode: String
    let updatedAt: Double
    let status: String

    init(from item: SessionListItem) {
        self.sessionId = item.sessionId
        self.title = item.title
        self.memoryMode = item.memoryMode.rawValue
        self.updatedAt = item.updatedAt
        self.status = item.status
    }

    func toSessionListItem() -> SessionListItem {
        SessionListItem(
            sessionId: sessionId,
            title: title,
            memoryMode: SessionMemoryMode(rawValue: memoryMode) ?? .on,
            updatedAt: updatedAt,
            status: status
        )
    }
}

struct PersistedConversationMessage: Codable, Sendable {
    let id: UUID
    let backendMessageId: String?
    let role: String
    let content: String
    let timestamp: Double
    let turnIndex: Int?

    @MainActor
    init(from row: MessageRowModel) {
        self.id = row.id
        self.backendMessageId = row.backendMessageId
        self.role = row.role.rawValue
        self.content = row.content
        self.timestamp = row.timestamp.timeIntervalSince1970
        self.turnIndex = row.turnIndex
    }

    @MainActor
    func toRowModel() -> MessageRowModel {
        MessageRowModel(
            id: id,
            backendMessageId: backendMessageId,
            role: MessageRole(rawValue: role) ?? .system,
            content: content,
            timestamp: Date(timeIntervalSince1970: timestamp),
            turnIndex: turnIndex,
            toolCall: nil,
            isStreaming: false
        )
    }
}

struct PersistedConversationWindow: Codable, Sendable {
    let sessionId: String
    let messages: [PersistedConversationMessage]
    let hasOlder: Bool
    let hasNewer: Bool
    let oldestTurnIndex: Int?
    let newestTurnIndex: Int?
    let updatedAt: Double
}

private struct PersistedSessionBootstrapState: Codable, Sendable {
    let sessions: [PersistedSessionSummary]
    let activeSessionId: String
    let activeSessionTitle: String
    let windows: [PersistedConversationWindow]
}

struct RequestTimeoutNotice: Identifiable, Equatable {
    let id: String
    let requestId: String
    let code: String
    let phase: String
    let operation: String
    let timeoutSeconds: Double?
    let elapsedSeconds: Double?
    let userMessage: String
    let timestamp: Date
}

/// A send can suspend for session recovery, model discovery or a socket write. An older
/// completion cannot acquire or release a newer chat's submission.
struct PromptSubmissionState {
    private(set) var id: UUID?

    mutating func begin() -> UUID? {
        guard id == nil else { return nil }
        let token = UUID()
        id = token
        return token
    }

    func owns(_ token: UUID, expectedSession: String, activeSession: String) -> Bool {
        id == token && (expectedSession.isEmpty || expectedSession == activeSession)
    }

    mutating func finish(_ token: UUID) {
        if id == token { id = nil }
    }
}

/// Global application state singleton
/// Manages all state that needs to be shared across the application
@MainActor
final class AppState: ObservableObject {
    
    // MARK: - Singleton Instance
    
    /// Shared singleton instance
    static let shared = AppState()
    
    // MARK: - Published State
    
    /// Current startup phase
    var startupPhase: StartupPhase {
        get { ConnectionState.shared.startupPhase }
        set { ConnectionState.shared.startupPhase = newValue }
    }
    
    /// Current agent operational status
    var status: AgentStatus {
        get { ChatState.shared.status }
        set { ChatState.shared.status = newValue }
    }

    /// Human-readable detail for the current status.
    var statusDetail: String {
        get { ChatState.shared.statusDetail }
        set { ChatState.shared.statusDetail = newValue }
    }
    
    /// Live row models for the current conversation window.
    var messageRows: [MessageRowModel] {
        get { ChatState.shared.messageRows }
        set { ChatState.shared.messageRows = newValue }
    }

    /// Whether older persisted messages exist above the loaded window.
    var hasOlderMessages: Bool {
        get { ChatState.shared.hasOlderMessages }
        set { ChatState.shared.hasOlderMessages = newValue }
    }

    /// Whether newer persisted messages exist below the loaded window.
    var hasNewerMessages: Bool {
        get { ChatState.shared.hasNewerMessages }
        set { ChatState.shared.hasNewerMessages = newValue }
    }

    /// Whether an older history page is currently being fetched.
    var isLoadingOlderMessages: Bool {
        get { ChatState.shared.isLoadingOlderMessages }
        set { ChatState.shared.isLoadingOlderMessages = newValue }
    }
    
    /// Current text in the input field
    var currentInput: String {
        get { ChatState.shared.currentInput }
        set { ChatState.shared.currentInput = newValue }
    }

    /// Live Gemini text-model catalog loaded from the backend.
    @Published private(set) var availableModels: [GeminiModelOption] = []

    /// Whether the frontend is currently refreshing the live Gemini model catalog.
    @Published private(set) var isLoadingModelCatalog: Bool = false

    /// Last catalog refresh error, if any.
    @Published private(set) var modelCatalogError: String?

    /// Currently selected Gemini model identifier.
    @Published var selectedModelId: String = "" {
        didSet {
            guard selectedModelId != oldValue else { return }
            UserDefaults.standard.set(selectedModelId, forKey: Self.selectedModelKey)
        }
    }

    var selectedModel: GeminiModelOption {
        if let liveMatch = availableModels.first(where: { $0.id == selectedModelId }) {
            return liveMatch
        }
        return GeminiModelOption.placeholder(name: selectedModelId)
    }

    var modelSelectionOptions: [GeminiModelOption] {
        if availableModels.isEmpty {
            return [selectedModel]
        }
        return availableModels
    }

    /// Current memory mode for prompts in the active session
    @Published var memoryMode: SessionMemoryMode = .on {
        didSet {
            guard memoryMode != oldValue else { return }
            if memoryMode == .off, let streamingMessageId {
                nonRetainedMessageIDs.insert(streamingMessageId)
            }
            UserDefaults.standard.set(memoryMode.rawValue, forKey: Self.memoryModeKey)
            backendLogs.append("[MEMORY] Mode set to '\(memoryMode.rawValue)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }

    /// Current response verbosity for all outgoing prompts
    @Published var responseVerbosity: ResponseVerbosity = .medium {
        didSet {
            guard responseVerbosity != oldValue else { return }
            UserDefaults.standard.set(responseVerbosity.rawValue, forKey: Self.responseVerbosityKey)
            backendLogs.append("[VERBOSITY] Set to '\(responseVerbosity.rawValue)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }

    /// Whether deeper reasoning mode is enabled for outgoing prompts.
    @Published var deepThinkEnabled: Bool = false {
        didSet {
            guard deepThinkEnabled != oldValue else { return }
            UserDefaults.standard.set(deepThinkEnabled, forKey: Self.deepThinkKey)
            backendLogs.append("[DEEP_THINK] \(deepThinkEnabled ? "enabled" : "disabled")")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }

    // Presentation styles have been migrated to UIThemeState.swift

    /// Global browse restriction profile applied to web browsing tools.
    @Published var browseRestrictionProfile: BrowseRestrictionProfile = .standard {
        didSet {
            guard browseRestrictionProfile != oldValue else { return }
            UserDefaults.standard.set(
                browseRestrictionProfile.rawValue,
                forKey: Self.browseRestrictionProfileKey
            )
            backendLogs.append("[BROWSE_PROFILE] Set to '\(browseRestrictionProfile.rawValue)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }


    /// Registered device manifest for capability negotiation.
    var deviceBridgeManifest: DeviceBridgeManifest {
        get { ConnectionState.shared.deviceBridgeManifest }
        set { ConnectionState.shared.deviceBridgeManifest = newValue }
    }

    /// Backend-acknowledged capability registration snapshot.
    var registeredDevice: IPCRegisteredDevice? {
        get { ConnectionState.shared.registeredDevice }
        set { ConnectionState.shared.registeredDevice = newValue }
    }

    /// Prompt execution mode for new requests.
    @Published var executionMode: ExecutionMode = .direct {
        didSet {
            guard executionMode != oldValue else { return }
            UserDefaults.standard.set(executionMode.rawValue, forKey: Self.executionModeKey)
            backendLogs.append("[EXECUTION_MODE] Set to '\(executionMode.rawValue)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }

    /// Session currently bound to new prompts
    @Published var activeSessionId: String = "" {
        didSet {
            guard activeSessionId != oldValue else { return }
            UserDefaults.standard.set(activeSessionId, forKey: Self.activeSessionIdKey)
        }
    }

    /// Human-readable title for the active session
    @Published var activeSessionTitle: String = "New Session"

    /// Available sessions retrieved from backend storage
    @Published var sessions: [SessionListItem] = [] {
        didSet {
            ChatProjects.shared.update(sessions)  // Session 4: a project chat's prompts run in its project
            let removedIDs = Set(oldValue.map(\.sessionId)).subtracting(sessions.map(\.sessionId))
            guard !removedIDs.isEmpty else { return }
            // Initial restore has no prior IDs. Confirmed deletions and realtime
            // removals must promptly discard their cached conversation snapshots.
            bootstrapPersistDirty = true
            flushSessionBootstrapPersistence()
        }
    }

    /// Whether message history is currently loading for the active session
    @Published private(set) var isSessionHistoryLoading: Bool = false

    /// The chat whose history couldn't load (2026-10-27: a failed or skipped load left a blank
    /// chat that read as empty). The chat shows it with Retry; a successful load clears it.
    @Published private(set) var historyLoadFailure: HistoryLoadFailure?

    /// Whether a prompt submission is currently being prepared/sent
    @Published private var promptSubmission = PromptSubmissionState()
    var isSendingPrompt: Bool { promptSubmission.id != nil }
    
    /// Current tool call being displayed
    var currentToolCall: ToolCall? {
        get { ChatState.shared.currentToolCall }
        set { ChatState.shared.currentToolCall = newValue }
    }

    /// Active browse policy notice for the current response lifecycle.
    var activeBrowsePolicyNotice: BrowsePolicyNotice? {
        get { ChatState.shared.activeBrowsePolicyNotice }
        set { ChatState.shared.activeBrowsePolicyNotice = newValue }
    }

    /// Pending destructive tool call awaiting explicit user confirmation.
    var pendingDestructiveToolCall: ToolCall? {
        get { ChatState.shared.pendingDestructiveToolCall }
        set { ChatState.shared.pendingDestructiveToolCall = newValue }
    }

    /// Whether the one-time "Touch ID for sudo" setup sheet is up.
    var isSudoSetupSheetPresented: Bool {
        get { ChatState.shared.isSudoSetupSheetPresented }
        set { ChatState.shared.isSudoSetupSheetPresented = newValue }
    }

    /// Whether a live cancel request is waiting for backend acknowledgement.
    var isCancellationInFlight: Bool {
        get { ChatState.shared.isCancellationInFlight }
        set { ChatState.shared.isCancellationInFlight = newValue }
    }
    
    /// Whether the tool call details are expanded
    var isToolCallExpanded: Bool {
        get { ChatState.shared.isToolCallExpanded }
        set { ChatState.shared.isToolCallExpanded = newValue }
    }
    
    /// Whether the floating panel is visible
    @Published var isPanelVisible: Bool = true
    
    /// Accumulated streaming text for the current response
    var streamingText: String {
        get { ChatState.shared.streamingText }
        set { ChatState.shared.streamingText = newValue }
    }
    
    /// Whether the app is currently connected to the backend
    var isConnected: Bool {
        get { ConnectionState.shared.isConnected }
        set { ConnectionState.shared.isConnected = newValue }
    }

    /// How the app is currently connected.
    enum ConnectionMode: Equatable {
        case localBackend          // macOS: connected to local Python backend
        case remoteMac(String)     // iOS: connected to Mac via Tailscale (stores address)
        case standalone            // iOS: using IOSGeminiService with native tools
        case reconnecting(Int)     // iOS: auto-reconnecting (attempt number)
        case disconnected          // not connected

        var displayName: String {
            switch self {
            case .localBackend: return "Local Backend"
            case .remoteMac(let ip): return "Remote Mac (\(ip))"
            case .standalone: return "Standalone (iOS)"
            case .reconnecting(let n): return "Reconnecting (\(n)/3)…"
            case .disconnected: return "Disconnected"
            }
        }

        var systemImage: String {
            switch self {
            case .localBackend: return "desktopcomputer"
            case .remoteMac: return "network"
            case .standalone: return "iphone"
            case .reconnecting: return "arrow.triangle.2.circlepath"
            case .disconnected: return "wifi.slash"
            }
        }

        var isRemote: Bool {
            if case .remoteMac = self { return true }
            return false
        }
    }

    @Published var connectionMode: ConnectionMode = .disconnected

    /// Convenience: whether iOS is connected to a remote Mac backend
    var remoteBackendConnected: Bool { connectionMode.isRemote }
    
    /// Last error message
    @Published var lastError: String?

    /// Structured timeout notice for request-level model/tool/prompt timeouts.
    @Published var requestTimeoutNotice: RequestTimeoutNotice?
    
    /// Backend server logs (for debugging)
    var backendLogs: [String] = []

    /// User-selected file paths dropped into the UI and attached to new prompts.
    @Published var droppedFilePaths: [String] = []

    /// Notes for the active session.
    @Published var notes: [Note] = []

    /// Whether the notes panel is currently visible.
    @Published var isNotesPanelVisible: Bool = false

    /// Whether notes are being loaded from the backend.
    @Published private(set) var isNotesLoading: Bool = false

    /// In-memory cache for note images (image_id → platform image).

    /// Whether the Siri tip banner has been dismissed.
    @Published var hasShownSiriTip: Bool = UserDefaults.standard.bool(forKey: "hasShownSiriTip") {
        didSet { UserDefaults.standard.set(hasShownSiriTip, forKey: "hasShownSiriTip") }
    }

    // MARK: - Private Properties
    
    /// IPC client for backend communication
    private let ipcClient: IPCClient

    /// Session 2: the Skills library's and the Inbox's transport and the Inbox cards'
    /// responder (`tool.confirm`): the same backend connection.
    var ipcClientForSkillsInbox: IPCClient { ipcClient }

    /// Decides when the one-time "Touch ID for sudo" setup sheet may appear.
    let sudoSetupPolicy = SudoSetupPromptPolicy()

    /// Final review D1: re-sends `device.register` when the capabilities changed (Touch
    /// ID for sudo set up), on the sudo sheet closing and on the app becoming active.
    lazy var deviceRegistrationRefresher = DeviceRegistrationRefresher(
        capabilities: { [weak self] in self?.deviceBridgeManifest.capabilityNames ?? [] },
        register: { [weak self] names in
            guard let self else { return }
            self.registeredDevice = try await self.ipcClient.registerDevice(
                self.deviceBridgeManifest, capabilities: names)
        })
    #if os(macOS)
    private var deviceRefreshObserver: NSObjectProtocol?
    #endif

    /// Re-registers the device if its capabilities changed since the last registration.
    func refreshDeviceRegistration() async {
        await deviceRegistrationRefresher.refreshIfChanged()
    }

    #if os(macOS)
    /// Computer-Use OS-action agent: handles `computer.*` IPC lifecycle events
    /// (screen capture + pointer/keyboard/app/shell execution) on macOS.
    private var computerUseAgent: ComputerUseAgent?
    /// S4b: runs the shell tool's commands (docs/shell-protocol.md).
    private var shellIPCHandler: ShellIPCHandler?
    private var liveSessionGlue: LiveSessionGlue?
    private var systemEventRouter: SystemEventRouter?
    private var permissionsMissingObserver: NSObjectProtocol?
    #endif

    /// Abstracted AI model service (macOS: IPCClient wrapper, iOS: direct Gemini REST)
    private let geminiService: any GeminiServiceProtocol
    
    /// Backend launcher for process management (internal for Settings pairing UI access)
    let backendLauncher: BackendLauncher
    
    /// Cancellables for Combine subscriptions
    private var cancellables = Set<AnyCancellable>()

    private struct PendingSessionModeUpdate {
        let token: UInt64
        let desiredMode: SessionMemoryMode
        var rollbackMode: SessionMemoryMode
    }

    /// ID of the message currently being streamed to
    private var streamingMessageId: UUID?

    /// Cached index of the currently streaming message (fast path for hot update loop).
    private var streamingMessageIndex: Int?

    /// Execution mode used by the currently in-flight prompt, if any.
    private var activePromptExecutionMode: ExecutionMode?
    
    /// Whether the backend was started by this app
    private var backendStartedByApp: Bool = false

    /// Last known authenticated backend endpoint context for deterministic reconnect.
    private var lastConnectedEndpointURL: String?
    private var lastConnectedAuthToken: String?

    /// UserDefaults key for persisted model selection
    private static let selectedModelKey = "selectedModel"
    private static let memoryModeKey = "memoryMode"
    private static let responseVerbosityKey = "responseVerbosity"
    private static let deepThinkKey = "deepThinkEnabled"
    private static let responsePresentationStyleKey = "responsePresentationStyle"
    private static let readableProHighContrastKey = "readableProHighContrastEnabled"
    private static let streamingAnimationStyleKey = "streamingAnimationStyle"
    private static let browseRestrictionProfileKey = "browseRestrictionProfile"
    private static let executionModeKey = "executionMode"
    private static let activeSessionIdKey = "activeSessionId"
    private static let documentSessionMapKey = "documentSessionMap"
    private static let persistedSessionBootstrapStateKey = "persistedSessionBootstrapState"
    private static let autoConnectKey = "autoConnect"
    private static let reconnectOnFailureKey = "reconnectOnFailure"
    private static let remoteMacEndpointKey = "remote_mac_endpoint"
    private static let remoteMacAuthTokenKey = "remote_mac_auth_token"
    private static let maxDroppedFilePaths = 100
    private static let maxPersistedConversationWindows = 12
    private static let autoSessionCreateCooldownSeconds: TimeInterval = 2.0
    private var isBootstrappingSessions = false
    private var isRefreshingSessions = false
    private var pendingSessionRefreshAllowAutoCreate = false
    private var lastAutoCreatedSessionAt: Date?
    private var pendingHistoryLoadToken = UUID()
    private var completeResetTask: Task<Void, Never>?
    private var toolCallCleanupTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var bootstrapPersistTask: Task<Void, Never>?
    private var bootstrapPersistDirty = false
    private var bootstrapPersistSequence: UInt64 = 0
    private var pendingNotesRefreshAfterPrompt = false
    private var pendingNotesPanelRevealAfterPrompt = false
    private var reconnectAttemptCount: Int = 0
    private var isManualDisconnect = false
    private var startupInFlight = false
    private let initialHistoryPageSize = 50
    private let olderHistoryPageSize = 50
    private let maxRenderedLiveRows = 50
    private let bootstrapPersistDebounceNanoseconds: UInt64 = 350_000_000
    private var loadedOldestTurnIndex: Int?
    private var loadedNewestTurnIndex: Int?
    private let streamingRenderCoordinator = StreamingRenderCoordinator()
    private var sessionModeUpdateCounter: UInt64 = 0
    private var pendingSessionModeUpdates: [String: PendingSessionModeUpdate] = [:]
    private var lastKnownSessionModes: [String: SessionMemoryMode] = [:]
    private var reconciliationTask: Task<Void, Never>?
    private var pendingRealtimeRefreshTask: Task<Void, Never>?
    private var pendingRealtimeRefreshIncludeNotes = false
    private var lastRealtimeRefreshAt: Date = .distantPast
    private var lastLifecycleSeq: Int = 0
    private var lastKnownStoreVersion: Int = 0
    private var cachedConversationWindows: [String: PersistedConversationWindow] = [:]
    /// Temporary rows stay excluded even if retention is enabled later in the same chat.
    private var nonRetainedMessageIDs: Set<UUID> = []
    private let realtimePollIntervalNanoseconds: UInt64 = 30_000_000_000
    private let realtimeRefreshDebounceNanoseconds: UInt64 = 200_000_000

    var messages: [Message] {
        messageRows.map { $0.snapshot() }
    }
    
    // MARK: - Initialization
    
    private init() {
        self.ipcClient = IPCClient()
        #if os(macOS)
        self.geminiService = MacOSGeminiService(ipcClient: ipcClient)
        #else
        self.geminiService = IOSGeminiService()
        #endif
        #if os(macOS)
        self.backendLauncher = BackendLauncher(
            apiKeyProvider: { await APIKeyStore.shared.resolve() },
            tailscaleIdentityProvider: { BackendLauncher.detectTailscaleIdentity() },
            logFile: BackendLogFile.shared
        )
        #else
        self.backendLauncher = BackendLauncher()
        #endif
        self.selectedModelId = Self.loadSelectedModel()
        self.memoryMode = Self.loadMemoryMode()
        self.responseVerbosity = Self.loadResponseVerbosity()
        self.deepThinkEnabled = Self.loadDeepThinkEnabled()
        // Theme states migrated to UIThemeState
        self.browseRestrictionProfile = Self.loadBrowseRestrictionProfile()
        // Remote backend mode removed — all connections are now platform-native.
        self.deviceBridgeManifest = .current()
        self.executionMode = Self.loadExecutionMode()
        self.activeSessionId = Self.loadActiveSessionId()
        _ = restorePersistedSessionBootstrapState()
        setupBindings()
        setupBackendCallbacks()
        #if os(macOS)
        // D1: the owner coming back from Terminal after setting up Touch ID for sudo.
        deviceRefreshObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshDeviceRegistration() }
        }
        #endif

        // NOTE: We deliberately do NOT re-forward ChatState/ConnectionState
        // objectWillChange into AppState. Re-forwarding re-rendered every view
        // observing AppState on every streaming token (ChatState.streamingText
        // mutates per frame), defeating the AppState/ChatState/ConnectionState
        // render-scoping split this app's state is intentionally divided into.
        // Views that need those values observe the child state objects directly
        // (MainPanelView, MainContentAreaView, MainInputAreaView,
        // DocumentChatOverlay, InlineSettingsView, …); the proxy getters/setters
        // below remain only for non-view call sites. (H-1)
    }
    
    /// Sets up bindings between IPC client and app state
    private func setupBindings() {
        // Connection status binding
        ipcClient.$isConnected
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isConnected in
                guard let self else { return }
                let wasConnected = self.isConnected

                // In standalone iOS mode, don't let IPC client override connection status.
                // The IPC client is idle and always reports false.
                if self.connectionMode == .standalone && !isConnected {
                    return
                }

                self.isConnected = isConnected
                #if os(macOS)
                // J2: a lost backend ends any live computer-use work at once.
                if wasConnected && !isConnected { self.computerUseAgent?.backendDisconnected() }
                #endif
                if isConnected {
                    self.cancelReconnectLoop()
                    self.isManualDisconnect = false
                    self.status = .idle
                    self.statusDetail = ""
                    self.lastError = nil
                    self.requestTimeoutNotice = nil
                    self.startupPhase = .ready
                    self.connectionMode = .localBackend
                    self.startReconciliationLoopIfNeeded()
                    Self.persistEnvironmentAPIKeyIfNeeded(
                        environment: ProcessInfo.processInfo.environment
                    )
                    Task { @MainActor [weak self] in
                        await self?.refreshModelCatalogIfNeeded()
                        await self?.bootstrapSessionsIfNeeded()
                    }
                } else {
                    self.registeredDevice = nil
                    self.deviceRegistrationRefresher.reset()
                    self.stopReconciliationLoop()
                    self.resetDisconnectedUIState()
                    self.scheduleReconnectIfEligible(wasConnected: wasConnected)
                }
            }
            .store(in: &cancellables)
        
        // Error binding
        ipcClient.$lastError
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                if let error = error {
                    guard self?.isCancellationMessage(error) != true else { return }
                    self?.lastError = error
                    self?.status = .error(message: error)
                    self?.statusDetail = error
                }
            }
            .store(in: &cancellables)

        ipcClient.$isCancellationPending
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isPending in
                self?.isCancellationInFlight = isPending
            }
            .store(in: &cancellables)
        
        // Set up IPC callbacks
        setupIPCCallbacks()
    }
    
    private func setupIPCCallbacks() {
        ipcClient.onStatusChange = { [weak self] status, detail in
            guard let self else { return }
            if case .thinking = status { ChatState.shared.lastResultUsage = nil }
            self.runEventStream?.ingest(.status(status))
            let resolvedDetail = self.effectiveStatusDetail(for: status, detail: detail)
            if self.status != status {
                self.status = status
            }
            if self.statusDetail != resolvedDetail {
                self.statusDetail = resolvedDetail
            }
        }
        
        ipcClient.onStreamUpdate = { [weak self] delta, text, isDone in
            guard let self, let rowID = self.resolveStreamingRow()?.id else { return }
            self.runEventStream?.ingest(.stream(delta: delta, done: isDone))
            // Session 6 (time to first token): a reply's first words go on screen at once;
            // only what follows coalesces per frame (each later snapshot is longer, so the
            // coordinator never puts an older one back).
            if !isDone, !text.isEmpty, let row = self.resolveStreamingRow(expectedID: rowID),
               row.content.isEmpty {
                if text.utf8.count >= self.streamingText.utf8.count { self.streamingText = text }
                self.applyStreamingUpdate(rowID: rowID, delta: delta, finalText: text, finalize: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.resolveStreamingRow(expectedID: rowID) != nil else { return }
                if text.utf8.count >= self.streamingText.utf8.count { self.streamingText = text }
                await self.queueStreamingUpdate(rowID: rowID, delta: delta, fullText: text, isDone: isDone)
            }
        }

        ipcClient.onThoughtSummary = { [weak self] text, done in
            guard let self, let row = self.resolveStreamingRow() else { return }
            let recorder = TimelineRunRecorder.shared
            if recorder.ledger.record(for: row.id) == nil {
                recorder.observe(TimelineLive.liveSnapshot(
                    chat: ChatState.shared, app: self, isConnected: self.isConnected
                ))
            }
            recorder.recordThoughtSummary(rowID: row.id, delta: text, done: done)
        }
        
        ipcClient.onToolCall = { [weak self] toolCall in
            let fields = self?.supportsBackendFeature("system.approval_events") == true
                ? toolCall.arguments : toolCall.arguments.filter { $0.key != "expires_at_ms" }
            let toolCall = ToolCall(id: toolCall.id, name: toolCall.name, arguments: fields,
                                    status: toolCall.status, result: toolCall.result,
                                    error: toolCall.error, timestamp: toolCall.timestamp,
                                    callID: toolCall.callID)
            self?.runEventStream?.ingest(.toolCall(toolCall))
            self?.handleToolCallUpdate(toolCall)
            self?.onToolCallObserved?(toolCall)
        }
        
        ipcClient.onComplete = { [weak self] content in
            ChatState.shared.lastResultUsage = self?.ipcClient.lastResultUsage
            self?.runEventStream?.ingest(.result(content: content))
            self?.isCancellationInFlight = false
            self?.handleComplete(content: content)
            self?.foregroundPromptEnded()
        }
        
        ipcClient.onError = { [weak self] error in
            self?.foregroundPromptEnded()
            self?.preserveReceivedPartialAnswer()
            self?.runEventStream?.ingest(.failure(message: error))
            if self?.isCancellationMessage(error) == true {
                self?.handleCancellationCompletion()
                return
            }
            self?.lastError = error
            self?.status = .error(message: error)
            self?.statusDetail = error
            self?.activePromptExecutionMode = nil
            self?.markCurrentToolCallFailedIfNeeded(message: error)
            self?.finalizeStreamingMessage(removeIfEmpty: true)
            self?.scheduleToolCallCleanup(after: 2.0)
            if self?.isUnknownSessionError(error) == true {
                Task { @MainActor [weak self] in
                    await self?.recoverFromUnknownSessionError()
                }
            }
        }

        ipcClient.onCancelled = { [weak self] in
            self?.handleCancellationCompletion()
            self?.foregroundPromptEnded()
        }

        // Session 6: chats off screen keep answering; their events feed the sidebar dots.
        ipcClient.onBackgroundPrompt = { [weak self] requestId, sessionId, event in
            self?.handleBackgroundPrompt(requestId: requestId, sessionId: sessionId, event: event)
        }
        installChatPause()
        ParallelChats.shared.stop = { [weak self] sessionId in await self?.stopChat(sessionId) }

        ipcClient.onRequestTimeout = { [weak self] payload in
            self?.requestTimeoutNotice = RequestTimeoutNotice(
                id: "\(payload.requestId)-\(Date().timeIntervalSince1970)",
                requestId: payload.requestId,
                code: payload.code,
                phase: payload.phase,
                operation: payload.operation,
                timeoutSeconds: payload.timeoutSeconds,
                elapsedSeconds: payload.elapsedSeconds,
                userMessage: payload.userMessage,
                timestamp: Date()
            )
        }

        #if os(macOS)
        // Computer-Use OS-action agent shares the existing IPCClient instance.
        let cuAgent = ComputerUseAgent(ipc: ipcClient)
        self.computerUseAgent = cuAgent
        // S4b: the shell tool's bridge. It follows the connection itself, so a
        // lost backend ends every shell session before any later event lands.
        let shellHandler = ShellIPCHandler(ipc: ipcClient, state: .shared)
        shellHandler.bindConnection(ipcClient.$isConnected.eraseToAnyPublisher())
        self.shellIPCHandler = shellHandler
        // 13b-2: the live overlay (T12), owner-input monitor (T11) and
        // push-to-talk (T13a), bound to the agent's session lifecycle.
        cuAgent.overlayHitTester = LiveOverlayController.shared
        self.liveSessionGlue = LiveSessionGlue(agent: cuAgent, overlay: LiveOverlayController.shared)
        // Q4: the ONE wiring from a permission denial to the onboarding modal.
        permissionsMissingObserver = NotificationCenter.default.addObserver(
            forName: .computerUsePermissionsMissing, object: nil, queue: .main
        ) { note in
            let missing = note.userInfo?["missing"] as? [String] ?? ["accessibility", "screen_recording"]
            MainActor.assumeIsolated { ComputerUseAgent.showPermissionsOnboarding(missing: missing) }
        }

        // ⌘⌥Esc kill switch: cancel the in-flight perceive/act locally, forget
        // approved shell commands, drop the approval prompt, then send
        // computer.stop (which also makes the backend deny pending approvals).
        // Registered here (rather than AppDelegate) because ipcClient is owned by AppState.
        // Uses GlobalHotkeyManager's dedicated kill-switch path so it does not clobber Cmd+K.
        GlobalHotkeyManager.shared.onKillSwitchPressed = { [weak cuAgent] in
            cuAgent?.killSwitch()
        }
        GlobalHotkeyManager.shared.registerKillSwitch(
            keyCode: KeyCode.escape.rawValue,
            modifiers: [ModifierMask.command, ModifierMask.option].reduce(into: UInt32(0)) { $0 |= $1.rawValue }
        )
        #endif
        // Ruling 89: computer.* events reach the agent synchronously and in
        // arrival order; everything else is handled serially by the router.
        let router = SystemEventRouter(
            computer: { [weak self] event in
                #if os(macOS)
                self?.computerUseAgent?.handle(event)   // route computer.* to the OS-action agent
                #endif
            },
            other: { [weak self] event in await self?.handleSystemEvent(event) }
        )
        systemEventRouter = router
        ipcClient.onSystemEvent = { [weak router] event in
            router?.receive(event)
        }
        ReceiptFeatures.taskReceipt = { [weak self] in self?.supportsBackendFeature("task.receipt") ?? false }
        ReceiptFeatures.filesUndo = { [weak self] in self?.receiptUndoService != nil }
        ReceiptFeatures.taskList = { [weak self] in self?.supportsBackendFeature("task.list") ?? false }
    }

    private func setupBackendCallbacks() {
        backendLauncher.onStateChange = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .notStarted:
                    break
                case .starting:
                    self?.startupPhase = .startingBackend
                case .running:
                    self?.startupPhase = .connectingToBackend
                case .failed(let message):
                    self?.startupPhase = .failed(message)
                case .terminated:
                    if self?.backendStartedByApp == true {
                        self?.isConnected = false
                        self?.startupPhase = .failed("Backend server stopped unexpectedly")
                    }
                }
            }
        }
        
        backendLauncher.onServerReady = { [weak self] context in
            Task { @MainActor in
                guard let self = self else { return }
                do {
                    try await self.connectToEndpoint(url: context.endpointURL, authToken: context.authToken)
                } catch {
                    self.startupPhase = .failed("Could not connect to backend: \(error.localizedDescription)")
                }
            }
        }
        
        backendLauncher.onLogOutput = { [weak self] log in
            Task { @MainActor in
                self?.backendLogs.append(log)
                // Keep only last 100 logs
                if self?.backendLogs.count ?? 0 > 100 {
                    self?.backendLogs.removeFirst()
                }
            }
        }
        
        backendLauncher.onErrorOutput = { [weak self] error in
            Task { @MainActor in
                self?.backendLogs.append("[ERROR] \(error)")
            }
        }
    }
    
    // MARK: - Startup Methods
    
    /// Starts the application (called on app launch)
    func startup() async {
        guard !startupInFlight else { return }
        startupInFlight = true
        defer { startupInFlight = false }

        isManualDisconnect = false
        cancelReconnectLoop()
        startupPhase = .initializing

        // Yield once so the first frame renders immediately
        await Task.yield()

        guard Self.loadBoolSetting(key: Self.autoConnectKey, defaultValue: true) else {
            startupPhase = .ready
            status = .idle
            return
        }
        
        // First, try environment-provided backend config.
        startupPhase = .connectingToBackend

        let envEndpointURL = ProcessInfo.processInfo.environment["AI_AGENT_BACKEND_URL"]?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let envAuthToken = ProcessInfo.processInfo.environment["AI_AGENT_IPC_AUTH_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let envEndpointURL, !envEndpointURL.isEmpty {
            do {
                guard let envAuthToken, !envAuthToken.isEmpty else {
                    throw IPCRequestError.authConfigMissing
                }
                try await connectToEndpoint(url: envEndpointURL, authToken: envAuthToken)
                return
            } catch {
                backendLogs.append("[STARTUP] Failed configured backend endpoint: \(error.localizedDescription)")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
                failStartup(
                    "Configured backend endpoint failed: \(error.localizedDescription)",
                    connectionMode: .disconnected
                )
                return
            }
        }


        #if os(macOS)
        await startBackend()
        #else
        await startIOSGeminiService()
        #endif
    }
    
    /// Starts the Python backend server
    private func startBackend() async {
        startupPhase = .startingBackend
        backendStartedByApp = true
        
        do {
            let envEndpointURL = ProcessInfo.processInfo.environment["AI_AGENT_BACKEND_URL"]?.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if let envEndpointURL, !envEndpointURL.isEmpty {
                try await backendLauncher.start(customEndpointURL: envEndpointURL)
            } else {
                try await backendLauncher.start()
            }
            // Wait for server ready callback to connect
        } catch {
            startupPhase = .failed(error.localizedDescription)
        }
    }

    #if os(iOS)
    nonisolated static func normalizedRemoteMacHost(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
            guard let url = URL(string: trimmed), let host = url.host else { return nil }
            return host.hasSuffix(".") ? String(host.dropLast()) : host
        }
        return trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
    }

    nonisolated static func isDeprecatedRemoteMacAddress(_ input: String) -> Bool {
        guard let host = normalizedRemoteMacHost(from: input) else { return false }
        return TailscaleEndpoint.isTailscaleIP(host)
    }

    /// Initializes the iOS Gemini service with the stored API key.
    /// On iOS there is no Python backend — the app talks directly to Gemini REST API.
    /// If a remote Mac address is saved (via Tailscale), it must connect successfully.
    private func startIOSGeminiService(allowStandaloneOverride: Bool = false) async {
        startupPhase = .connectingToBackend

        // Try saved remote Mac Tailscale address first.
        let savedAddress = UserDefaults.standard.string(forKey: Self.remoteMacEndpointKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let savedAuthToken = UserDefaults.standard.string(forKey: Self.remoteMacAuthTokenKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let hasSavedRemoteConfig = (savedAddress?.isEmpty == false) || (savedAuthToken?.isEmpty == false)
        let requireRemoteMac = hasSavedRemoteConfig && !allowStandaloneOverride
        if requireRemoteMac {
            guard let savedAddress, !savedAddress.isEmpty else {
                failStartup(
                    "Remote Mac pairing is incomplete. Add the saved Mac address before startup can continue.",
                    connectionMode: .disconnected
                )
                return
            }
            guard let savedAuthToken, !savedAuthToken.isEmpty else {
                failStartup(
                    "Remote Mac pairing token is missing. Update the saved pairing credentials before startup can continue.",
                    connectionMode: .disconnected
                )
                return
            }
            if Self.isDeprecatedRemoteMacAddress(savedAddress) {
                backendLogs.append("[STARTUP] Refusing legacy Tailscale IPv4 remote address")
                failStartup(
                    "Enter your Mac's full domain (*.ts.net), not the 100.x Tailscale IP.",
                    connectionMode: .disconnected
                )
                return
            }

            let endpoint = tailscaleEndpointURL(from: savedAddress)
            connectionMode = .reconnecting(1)
            do {
                try await connectToEndpoint(url: endpoint, authToken: savedAuthToken)
                connectionMode = .remoteMac(savedAddress)
                return
            } catch {
                backendLogs.append("[STARTUP] Remote Mac connection failed: \(error.localizedDescription)")
                failStartup(
                    "Could not reach the remote Mac: \(error.localizedDescription)",
                    connectionMode: .disconnected
                )
                return
            }
        }

        // Standalone mode: use IOSGeminiService with native tools only when no remote Mac is configured.

        // Migrate from UserDefaults to Keychain (one-time)
        await IOSKeychainService.shared.migrateFromUserDefaultsIfNeeded()

        // Resolve API key from Keychain -> UserDefaults -> env vars
        guard let apiKey = await IOSKeychainService.shared.resolveAPIKey(),
              let iosService = geminiService as? IOSGeminiService else {
            failStartup(
                "Gemini API key not configured. Go to Settings to add your key.",
                connectionMode: .disconnected
            )
            return
        }
        iosService.setAPIKey(apiKey)
        UserDefaults.standard.set(apiKey, forKey: "gemini_api_key")
        // Sync to App Group so Siri intents and widgets can access the key.
        AppGroupStorage.shared.apiKey = apiKey

        isConnected = true
        connectionMode = .standalone
        status = .idle
        statusDetail = ""

        // Mark as ready immediately so the UI is interactive while
        // model catalog and sessions load concurrently in the background.
        startupPhase = .ready

        // Run model catalog fetch and session loading concurrently.
        async let modelTask: Void = loadModelCatalog(apiKey: apiKey)
        async let sessionTask: Void = loadLocalSessions()
        _ = await (modelTask, sessionTask)
    }

    /// Fetch the Gemini model catalog in the background.
    private func loadModelCatalog(apiKey: String) async {
        do {
            let liveModels = try await Self.fetchGeminiModelCatalog(apiKey: apiKey)
            availableModels = liveModels
            modelCatalogError = nil
            backendLogs.append("[STARTUP] Loaded \(liveModels.count) models from live Gemini API catalog")
        } catch {
            availableModels = []
            modelCatalogError = error.localizedDescription
            backendLogs.append("[STARTUP] Live catalog fetch failed: \(error.localizedDescription)")
        }
        if selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectedModelId = availableModels.first?.name ?? ""
        }
    }

    /// Load local sessions from disk in the background.
    private func loadLocalSessions() async {
        let localSessions = await IOSSessionStore.shared.listSessions(limit: 50)
        if localSessions.isEmpty {
            let newEntry = await IOSSessionStore.shared.createSession(
                title: nil,
                memoryMode: memoryMode.rawValue
            )
            let item = SessionListItem(
                sessionId: newEntry.sessionId,
                title: newEntry.title,
                memoryMode: SessionMemoryMode(rawValue: newEntry.memoryMode) ?? .on,
                updatedAt: newEntry.updatedAt,
                status: newEntry.status
            )
            sessions = [item]
            applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
        } else {
            sessions = localSessions.map { entry in
                SessionListItem(
                    sessionId: entry.sessionId,
                    title: entry.title,
                    memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                    updatedAt: entry.updatedAt,
                    status: entry.status
                )
            }
            let storedId = Self.loadActiveSessionId()
            if let restored = sessions.first(where: { $0.sessionId == storedId }) {
                applyActiveSession(id: restored.sessionId, title: restored.title, memoryMode: restored.memoryMode)
            } else if let first = sessions.first {
                applyActiveSession(id: first.sessionId, title: first.title, memoryMode: first.memoryMode)
            }
            if !activeSessionId.isEmpty {
                await loadLocalSessionMessages(for: activeSessionId)
            }
        }
    }

    /// Connects to a remote Mac backend (called from Settings).
    /// Accepts a Tailscale MagicDNS hostname, Tailscale IP, or full ws:// / wss:// URL.
    func connectToRemoteMac() async {
        let address = UserDefaults.standard.string(forKey: Self.remoteMacEndpointKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authToken = UserDefaults.standard.string(forKey: Self.remoteMacAuthTokenKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !address.isEmpty else {
            lastError = "Enter your Mac's Tailscale address"
            return
        }
        guard !authToken.isEmpty else {
            lastError = "Enter your Mac pairing token"
            return
        }
        guard !Self.isDeprecatedRemoteMacAddress(address) else {
            lastError = "Enter your Mac's Full domain (*.ts.net), not the 100.x Tailscale IP."
            return
        }

        let endpoint = tailscaleEndpointURL(from: address)

        connectionMode = .reconnecting(1)
        do {
            try await connectToEndpoint(url: endpoint, authToken: authToken)
            connectionMode = .remoteMac(address)
            lastError = nil
        } catch {
            connectionMode = .disconnected
            isConnected = false
            lastError = "Could not connect to the remote Mac: \(error.localizedDescription)"
        }
    }

    /// Constructs a WebSocket URL from a Tailscale hostname/IP or raw ws:// / wss:// URL.
    private func tailscaleEndpointURL(from input: String) -> String {
        RemoteMacEndpoint.connectURL(from: input) ?? ""
    }

    /// Disconnects from remote Mac and switches to standalone iOS mode.
    func disconnectRemoteAndGoStandalone() async {
        ipcClient.disconnect()
        connectionMode = .disconnected
        await startIOSGeminiService(allowStandaloneOverride: true)
    }
    #endif
    
    /// Connects to a specific backend WebSocket endpoint.
    private func connectToEndpoint(url: String, authToken: String?) async throws {
        #if os(iOS)
        guard let resolvedURL = RemoteMacEndpoint.connectURL(from: url) else {
            throw RemoteMacEndpointError.invalidEndpoint
        }
        #else
        let resolvedURL = url
        #endif
        startupPhase = .connectingToBackend
        ipcClient.configureAuthToken(authToken)
        try await ipcClient.connect(toWebSocketURL: resolvedURL)
        lastConnectedEndpointURL = resolvedURL
        lastConnectedAuthToken = authToken
        let capabilityNames = deviceBridgeManifest.capabilityNames
        let registered = try await ipcClient.registerDevice(
            deviceBridgeManifest, capabilities: capabilityNames)
        registeredDevice = registered
        deviceRegistrationRefresher.didRegister(capabilityNames)
        
        // Perform health check after connecting
        await performHealthCheck()
    }

    private func failStartup(_ message: String, connectionMode: ConnectionMode) {
        startupPhase = .failed(message)
        lastError = message
        isConnected = false
        self.connectionMode = connectionMode
        status = .idle
        statusDetail = ""
    }
    
    /// Performs health check to verify the backend is responsive
    private func performHealthCheck() async {
        startupPhase = .performingHealthCheck

        // Allow backend warmup and retry under transient startup or load pressure.
        let attempts = 5
        var delayNs: UInt64 = 200_000_000 // 200ms
        var pingSucceeded = false
        for _ in 0..<attempts {
            try? await Task.sleep(nanoseconds: delayNs)
            if await ipcClient.ping() {
                pingSucceeded = true
                break
            }
            delayNs = min(delayNs * 2, 1_000_000_000) // cap at 1s
        }

        if pingSucceeded {
            startupPhase = .loadingDiagnostics
            do {
                let diagnostics = try await ipcClient.getSystemDiagnostics()
                if diagnostics.status != "ok" {
                    ipcClient.disconnect()
                    let errorDetails = diagnostics.errors.joined(separator: ", ")
                    startupPhase = .failed("System Diagnostics Failed: \(errorDetails)")
                    lastError = "Diagnostics error: \(errorDetails)"
                    return
                }
            } catch {
                ipcClient.disconnect()
                startupPhase = .failed("Failed to run system diagnostics. Is the backend healthy?")
                lastError = "Diagnostics RPC failed: \(error.localizedDescription)"
                return
            }

            startupPhase = .loadingModels
            await refreshModelCatalogIfNeeded()

            startupPhase = .loadingSessions
            await refreshSessionsInternal(allowAutoCreate: activeSessionId.isEmpty)

            if !activeSessionId.isEmpty {
                await loadSessionMessages(for: activeSessionId)
                loadNotes()
            }

            startupPhase = .ready
            return
        }

        ipcClient.disconnect()
        startupPhase = .failed(
            "Backend health check failed after retries. Verify backend startup logs and retry."
        )
        lastError = "Health check failed: backend did not respond to ping after \(attempts) attempts"
    }
    
    /// Retries the startup process
    func retryStartup() async {
        isManualDisconnect = false
        cancelReconnectLoop()
        backendLauncher.terminate()
        backendStartedByApp = false
        await startup()
    }
    
    /// Shuts down the backend if we started it
    func shutdown() {
        isManualDisconnect = true
        cancelReconnectLoop()
        if backendStartedByApp {
            backendLauncher.terminate()
        }
        disconnect()
    }
    
    // MARK: - Public Methods
    
    /// Disconnects from the backend
    func disconnect() {
        isManualDisconnect = true
        cancelReconnectLoop()
        stopReconciliationLoop()
        ipcClient.disconnect()
        resetDisconnectedUIState()
    }
    
    /// Sends the current input as a prompt to the agent
    func sendPrompt() async {
        await submitPrompt(currentInput, inputPaths: droppedFilePaths, fromComposer: true)
    }

    /// Sends `text` as a prompt without touching the main composer's draft or attachments
    /// (T09 Q1: the document viewer). It goes through exactly the checks and request
    /// `sendPrompt()` uses; `input_paths` are the composer's attachments plus
    /// `extraInputPaths` (normalised and de-duplicated the same way). The caller builds
    /// the text: document text only ever travels inside T09's delimited reference block
    /// (CONFLICTS C30). Returns true when the request reached the backend.
    @discardableResult
    func sendPrompt(text: String, extraInputPaths: [String]) async -> Bool {
        let extra = Self.normalizeDroppedFilePaths(urls: extraInputPaths.map { URL(fileURLWithPath: $0) })
        var paths = droppedFilePaths
        for path in extra where !paths.contains(path) { paths.append(path) }
        if paths.count > Self.maxDroppedFilePaths {
            paths = Array(paths.suffix(Self.maxDroppedFilePaths))
        }
        return await submitPrompt(text, inputPaths: paths, fromComposer: false)
    }

    /// The one prompt path. `fromComposer` clears the main composer on send and puts the
    /// prompt back if it could not be sent; other callers keep the composer as it was.
    @discardableResult
    private func submitPrompt(_ prompt: String, inputPaths: [String], fromComposer: Bool) async -> Bool {
        guard !isSessionHistoryLoading else { return false }
        guard status.canSubmit else { return false }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // iOS standalone routes prompts through IOSPromptRouter + Gemini SDK directly,
        // so it never needs the Python IPC connection.  Only non-standalone paths
        // require a live backend socket.
        #if os(iOS)
        let requiresBackend = connectionMode != .standalone
        #else
        let requiresBackend = true
        #endif
        if requiresBackend {
            guard isConnected else {
                let message = "Not connected to backend"
                lastError = message
                status = .error(message: message)
                return false
            }
        }
        guard let submission = promptSubmission.begin() else { return false }
        defer { promptSubmission.finish(submission) }
        requestTimeoutNotice = nil
        let initialSession = activeSessionId
        guard await ensureActiveSession(), !Task.isCancelled,
              promptSubmission.owns(submission, expectedSession: initialSession, activeSession: activeSessionId)
        else { return false }

        let sessionForRequest = activeSessionId
        await refreshModelCatalogIfNeeded()
        guard !Task.isCancelled,
              promptSubmission.owns(submission, expectedSession: sessionForRequest, activeSession: activeSessionId),
              ensureModelSelectionReady() else { return false }

        let modelForRequest = selectedModelId
        if deepThinkEnabled {
            if !GeminiModelOption.supportsDeepThink(modelID: modelForRequest) {
                let message = "Deep Think requires a Gemini 2.5+ or Gemini 3+ reasoning model. Change model or disable Deep Think."
                lastError = message
                status = .error(message: message)
                return false
            }
        }
        let memoryModeForRequest = memoryMode.rawValue
        let executionModeForRequest = executionMode.rawValue
        let inputPathsForRequest = inputPaths
        let verbosityForRequest = responseVerbosity.rawValue
        let deepThinkForRequest = deepThinkEnabled
        let presentationStyleForRequest = UIThemeState.shared.responsePresentationStyle.rawValue
        let streamingAnimationForRequest = UIThemeState.shared.streamingAnimationStyle.rawValue
        let browseProfileForRequest = browseRestrictionProfile.rawValue
        completeResetTask?.cancel()
        completeResetTask = nil
        toolCallCleanupTask?.cancel()
        toolCallCleanupTask = nil
        pendingHistoryLoadToken = UUID()
        if fromComposer, currentInput == prompt { currentInput = "" }
        
        // Add user message
        let userMessage = Message.user(prompt)
        appendRow(MessageRowModel(message: userMessage))
        
        // Create placeholder assistant message for streaming
        let assistantMessage = Message.streamingAssistant()
        streamingMessageId = assistantMessage.id
        let assistantRow = MessageRowModel(message: assistantMessage)
        appendRow(assistantRow)
        // Trim FIRST — trimLiveConversationTailIfNeeded() may removeFirst(),
        // shifting every row index. Compute the cached streaming index only
        // afterwards so it points at the right row. (L)
        trimLiveConversationTailIfNeeded()
        streamingMessageIndex = messageRows.index(before: messageRows.endIndex)
        
        // Reset state
        streamingText = ""
        currentToolCall = nil
        activeBrowsePolicyNotice = nil
        isCancellationInFlight = false
        activePromptExecutionMode = ExecutionMode(rawValue: executionModeForRequest) ?? executionMode
        let isPlanRequest = executionModeForRequest == ExecutionMode.plan.rawValue
        let isTeacherRequest = executionModeForRequest == ExecutionMode.teacher.rawValue
        status = isPlanRequest ? .planning : .thinking
        if isPlanRequest {
            statusDetail = "Starting plan workflow..."
        } else if isTeacherRequest {
            statusDetail = "Starting teacher mode and autonomous notes..."
        } else {
            statusDetail = "Starting analysis..."
        }

        // Send the prompt with a stable snapshot of the currently selected model.
        // This avoids any race where UI selection changes during request setup.
        backendLogs.append(
            "[MODEL] Prompt model='\(modelForRequest)' session='\(sessionForRequest)' memory='\(memoryModeForRequest)' execution_mode='\(executionModeForRequest)' input_paths='\(inputPathsForRequest.count)' verbosity='\(verbosityForRequest)' deep_think='\(deepThinkForRequest)' presentation='\(presentationStyleForRequest)' stream_animation='\(streamingAnimationForRequest)' browse_profile='\(browseProfileForRequest)'"
        )
        if backendLogs.count > 100 {
            backendLogs.removeFirst()
        }

        #if os(iOS)
        if connectionMode == .standalone {
            IOSPromptRouter.shared.sendPrompt(
                prompt: prompt,
                sessionId: sessionForRequest,
                model: modelForRequest,
                assistantRow: assistantRow,
                chatState: ChatState.shared,
                geminiService: geminiService,
                appState: self
            )
            return true
        }
        #endif

        let correlationId = UUID().uuidString
        TaskEventRouter.shared.noteSubmitted(rowID: userMessage.id, session: sessionForRequest)
        ParallelChats.shared.began(sessionForRequest)
        UsageMeterStore.shared.foregroundRequestID = userMessage.id.uuidString
        let requestId = await ipcClient.send(
            prompt: prompt,
            model: modelForRequest,
            sessionId: sessionForRequest,
            memoryMode: memoryModeForRequest,
            executionMode: executionModeForRequest,
            inputPaths: inputPathsForRequest,
            verbosity: verbosityForRequest,
            presentationStyle: presentationStyleForRequest,
            streamingAnimation: streamingAnimationForRequest,
            browseProfile: browseProfileForRequest,
            deepThink: deepThinkForRequest,
            correlationId: correlationId,
            requestId: userMessage.id.uuidString
        )
        if requestId == nil {
            TaskEventRouter.shared.forgetSubmitted(rowID: userMessage.id)
            guard promptSubmission.owns(submission, expectedSession: sessionForRequest, activeSession: activeSessionId)
            else { return false }
            activePromptExecutionMode = nil
            if fromComposer, currentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currentInput = prompt
            }
            finalizeStreamingMessage(removeIfEmpty: true)
            markCurrentToolCallFailedIfNeeded(message: "Prompt was not sent to backend")
            scheduleToolCallCleanup(after: 2.0)
            if case .thinking = status {
                status = .idle
            } else if case .planning = status {
                status = .idle
            }
            statusDetail = ""
        }
        return requestId != nil
    }

    /// Updates the selected model identifier and persists it immediately.
    func setSelectedModel(_ modelId: String) {
        let normalized = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        guard selectedModelId != normalized else { return }
        selectedModelId = normalized
        lastError = nil
        backendLogs.append("[MODEL] Selected model '\(normalized)'")
        if backendLogs.count > 100 {
            backendLogs.removeFirst()
        }
    }

    func refreshModelCatalog(forceRefresh: Bool = false) async {
        if isLoadingModelCatalog { return }
        isLoadingModelCatalog = true
        defer { isLoadingModelCatalog = false }

        #if os(iOS)
        if connectionMode == .standalone {
            // Fetch live catalog directly from Gemini API
            if let apiKey = await IOSKeychainService.shared.resolveAPIKey() {
                do {
                    let liveModels = try await Self.fetchGeminiModelCatalog(apiKey: apiKey)
                    availableModels = liveModels
                    modelCatalogError = nil
                    backendLogs.append("[MODEL] Refreshed \(liveModels.count) models from Gemini API")
                } catch {
                    modelCatalogError = error.localizedDescription
                    backendLogs.append("[MODEL] Live catalog refresh failed: \(error.localizedDescription)")
                }
            } else {
                modelCatalogError = "Gemini API key not configured"
            }
            return
        }
        #endif

        // IPC-backed catalog refresh requires an active backend connection.
        guard isConnected else { return }

        do {
            let catalog = try await ipcClient.listModels(forceRefresh: forceRefresh)
            availableModels = catalog.models
            modelCatalogError = nil

            let liveModelIDs = Set(catalog.models.map(\.id))
            if selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !catalog.defaultModel.isEmpty {
                selectedModelId = catalog.defaultModel
            } else if !selectedModelId.isEmpty, !liveModelIDs.contains(selectedModelId) {
                selectedModelId = catalog.defaultModel
                backendLogs.append("[MODEL] Stored model unavailable; switched to live default '\(catalog.defaultModel)'")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
            }
        } catch {
            modelCatalogError = error.localizedDescription
            backendLogs.append("[MODEL] Live model catalog refresh failed: \(error.localizedDescription)")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        }
    }

    private func refreshModelCatalogIfNeeded() async {
        if availableModels.isEmpty || selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await refreshModelCatalog()
        }
    }

    // MARK: - Live Gemini Model Catalog (iOS Standalone)

    private enum GeminiModelCatalogError: LocalizedError {
        case invalidRequestURL
        case invalidResponse
        case httpStatus(Int)
        case apiError(String)
        case decodingFailed(String)
        case emptyCatalog

        var errorDescription: String? {
            switch self {
            case .invalidRequestURL:
                return "Invalid Gemini model catalog URL."
            case .invalidResponse:
                return "Gemini model catalog returned an invalid response."
            case .httpStatus(let statusCode):
                return "Gemini model catalog request failed with HTTP \(statusCode)."
            case .apiError(let message):
                return "Gemini model catalog request failed: \(message)"
            case .decodingFailed(let detail):
                return "Gemini model catalog response could not be decoded: \(detail)"
            case .emptyCatalog:
                return "Gemini returned an empty model catalog."
            }
        }
    }

    /// Fetch all available models from the Gemini REST API.
    private static func fetchGeminiModelCatalog(apiKey: String) async throws -> [GeminiModelOption] {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw GeminiModelCatalogError.invalidRequestURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiModelCatalogError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            if let apiError = try? JSONDecoder().decode(GeminiAPIErrorEnvelope.self, from: data),
               let message = apiError.error.message?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                throw GeminiModelCatalogError.apiError(message)
            }
            throw GeminiModelCatalogError.httpStatus(http.statusCode)
        }

        return try decodeGeminiModelCatalogResponse(data)
    }

    static func decodeGeminiModelCatalogResponse(_ data: Data) throws -> [GeminiModelOption] {
        let decoded: GeminiModelsResponse
        do {
            decoded = try JSONDecoder().decode(GeminiModelsResponse.self, from: data)
        } catch {
            let preview = String(data: data, encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(180) ?? ""
            let suffix = preview.isEmpty ? "" : " Response preview: \(preview)"
            throw GeminiModelCatalogError.decodingFailed("\(error.localizedDescription)\(suffix)")
        }

        let models = decoded.models.compactMap { model -> GeminiModelOption? in
            let shortName = model.name.replacingOccurrences(of: "models/", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !shortName.isEmpty else { return nil }

            let supportedActions = model.supportedGenerationMethods
            let loweredActions = supportedActions.map { $0.lowercased() }
            if !loweredActions.isEmpty && !loweredActions.contains(where: { $0.contains("generatecontent") }) {
                return nil
            }

            let isPreview = shortName.contains("preview") || shortName.contains("exp")
            let supportsDeepThink = shortName.contains("2.5") || shortName.contains("thinking")
            return GeminiModelOption(
                name: shortName,
                displayName: model.displayName,
                description: model.description,
                supportedActions: supportedActions,
                inputTokenLimit: model.inputTokenLimit ?? 0,
                outputTokenLimit: model.outputTokenLimit ?? 0,
                isPreview: isPreview,
                supportsDeepThink: supportsDeepThink
            )
        }
        .sorted { a, b in
            if a.isPreview != b.isPreview { return !a.isPreview }
            return a.name > b.name
        }
        guard !models.isEmpty else {
            throw GeminiModelCatalogError.emptyCatalog
        }
        return models
    }

    /// Response type for the Gemini models list API.
    private struct GeminiModelsResponse: Decodable {
        let models: [GeminiModelInfo]

        private enum CodingKeys: String, CodingKey {
            case models
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.models = try container.decodeIfPresent([GeminiModelInfo].self, forKey: .models) ?? []
        }
    }

    private struct GeminiModelInfo: Decodable {
        let name: String
        let displayName: String
        let description: String
        let supportedGenerationMethods: [String]
        let inputTokenLimit: Int?
        let outputTokenLimit: Int?

        private enum CodingKeys: String, CodingKey {
            case name
            case displayName
            case description
            case supportedGenerationMethods
            case supported_generation_methods
            case supportedActions
            case supported_actions
            case inputTokenLimit
            case input_token_limit
            case outputTokenLimit
            case output_token_limit
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.name = Self.decodeString(from: container, keys: [.name]) ?? ""
            self.displayName = Self.decodeString(from: container, keys: [.displayName]) ?? ""
            self.description = Self.decodeString(from: container, keys: [.description]) ?? ""
            self.supportedGenerationMethods = Self.decodeStringArray(
                from: container,
                forKeys: [.supportedGenerationMethods, .supported_generation_methods, .supportedActions, .supported_actions]
            )
            self.inputTokenLimit = Self.decodeInt(from: container, keys: [.inputTokenLimit, .input_token_limit])
            self.outputTokenLimit = Self.decodeInt(from: container, keys: [.outputTokenLimit, .output_token_limit])
        }

        private static func decodeString(
            from container: KeyedDecodingContainer<CodingKeys>,
            keys: [CodingKeys]
        ) -> String? {
            for key in keys {
                if let trimmed = ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !trimmed.isEmpty {
                    return trimmed
                }
            }
            return nil
        }

        private static func decodeStringArray(
            from container: KeyedDecodingContainer<CodingKeys>,
            forKeys keys: [CodingKeys]
        ) -> [String] {
            for key in keys {
                if let normalized = ((try? container.decodeIfPresent([String].self, forKey: key)) ?? nil)?
                    .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                    .filter({ !$0.isEmpty }),
                   !normalized.isEmpty {
                    return normalized
                }
                if let trimmed = ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !trimmed.isEmpty {
                    return [trimmed]
                }
            }
            return []
        }

        private static func decodeInt(
            from container: KeyedDecodingContainer<CodingKeys>,
            keys: [CodingKeys]
        ) -> Int? {
            for key in keys {
                if let value = ((try? container.decodeIfPresent(Int.self, forKey: key)) ?? nil) {
                    return value
                }
                if let trimmed = ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   let parsed = Int(trimmed) {
                    return parsed
                }
                if let value = ((try? container.decodeIfPresent(Double.self, forKey: key)) ?? nil) {
                    return Int(value)
                }
            }
            return nil
        }
    }

    private struct GeminiAPIErrorEnvelope: Decodable {
        let error: GeminiAPIErrorPayload
    }

    private struct GeminiAPIErrorPayload: Decodable {
        let message: String?
    }

    private func ensureModelSelectionReady() -> Bool {
        let selected = selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty {
            return true
        }
        let message = modelCatalogError.map { "Gemini model catalog unavailable: \($0)" }
            ?? "Gemini model catalog is unavailable. Reconnect and retry."
        lastError = message
        status = .error(message: message)
        return false
    }

    func setResponseVerbosity(_ verbosity: ResponseVerbosity) {
        guard responseVerbosity != verbosity else { return }
        responseVerbosity = verbosity
        lastError = nil
    }

    func setDeepThinkEnabled(_ enabled: Bool) {
        guard deepThinkEnabled != enabled else { return }
        deepThinkEnabled = enabled
        lastError = nil
    }

    func setResponsePresentationStyle(_ style: ResponsePresentationStyle) {
        UIThemeState.shared.responsePresentationStyle = style
    }

    func setReadableProHighContrastEnabled(_ enabled: Bool) {
        UIThemeState.shared.readableProHighContrastEnabled = enabled
    }

    func setStreamingAnimationStyle(_ style: StreamingAnimationStyle) {
        UIThemeState.shared.streamingAnimationStyle = style
    }

    func setBrowseRestrictionProfile(_ profile: BrowseRestrictionProfile) {
        guard browseRestrictionProfile != profile else { return }
        browseRestrictionProfile = profile
        lastError = nil
    }

    func setExecutionMode(_ mode: ExecutionMode) {
        guard executionMode != mode else { return }
        executionMode = mode
        lastError = nil
    }



    func submitPlanClarificationResponse(_ response: String) async {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await submitPrompt(trimmed, inputPaths: droppedFilePaths, fromComposer: false)
    }

    func addDroppedFiles(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let normalized = Self.normalizeDroppedFilePaths(urls: urls)
        guard !normalized.isEmpty else { return }

        var merged = droppedFilePaths
        for path in normalized {
            if merged.contains(path) {
                continue
            }
            merged.append(path)
        }
        if merged.count > Self.maxDroppedFilePaths {
            merged = Array(merged.suffix(Self.maxDroppedFilePaths))
        }
        droppedFilePaths = merged
        backendLogs.append("[INPUT_PATHS] Attached \(normalized.count) path(s)")
        if backendLogs.count > 100 {
            backendLogs.removeFirst()
        }
    }

    func removeDroppedFile(path: String) {
        droppedFilePaths.removeAll { $0 == path }
    }

    func clearDroppedFiles() {
        droppedFilePaths.removeAll(keepingCapacity: false)
    }

    func setMemoryMode(_ mode: SessionMemoryMode) {
        guard memoryMode != mode else { return }
        let sessionId = activeSessionId
        let previousMode = memoryMode
        memoryMode = mode
        lastError = nil

        guard !sessionId.isEmpty else {
            memoryMode = previousMode
            lastError = "No active session to update memory mode"
            return
        }

        applyLocalMemoryMode(mode, toSessionId: sessionId)

        #if os(iOS)
        // iOS standalone runs direct-to-Gemini with no IPC backend, so the
        // local mode change IS the full update — skip the remote round-trip.
        if connectionMode == .standalone {
            lastKnownSessionModes[sessionId] = mode
            backendLogs.append("[MEMORY] Mode set to \(mode.rawValue) for session \(sessionId.prefix(8))")
            if backendLogs.count > 100 { backendLogs.removeFirst() }
            return
        }
        #endif

        guard isConnected else {
            applyLocalMemoryMode(previousMode, toSessionId: sessionId)
            lastError = "Cannot update memory mode while disconnected"
            return
        }

        let rollbackMode = lastKnownSessionModes[sessionId] ?? previousMode
        let token = nextSessionModeUpdateToken()
        pendingSessionModeUpdates[sessionId] = PendingSessionModeUpdate(
            token: token,
            desiredMode: mode,
            rollbackMode: rollbackMode
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.ipcClient.setSessionMode(
                    sessionId: sessionId,
                    memoryMode: mode.rawValue
                )
                self.handleSessionModePersistSuccess(
                    response: updated,
                    token: token
                )
            } catch {
                self.handleSessionModePersistFailure(
                    sessionId: sessionId,
                    attemptedMode: mode,
                    token: token,
                    error: error
                )
            }
        }
    }

    func createNewSession() async {
        #if os(iOS)
        // iOS standalone is self-sufficient — sessions live in IOSSessionStore
        // (App Group-backed JSON) and do not require an IPC connection.
        if connectionMode == .standalone {
            lastError = nil
            let entry = await IOSSessionStore.shared.createSession(
                title: nil,
                memoryMode: memoryMode.rawValue
            )
            let item = SessionListItem(
                sessionId: entry.sessionId,
                title: entry.title,
                memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                updatedAt: entry.updatedAt,
                status: entry.status
            )
            let previousSessionId = activeSessionId
            upsertSession(item)
            applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
            clearMessages()
            if previousSessionId != item.sessionId {
                notes.removeAll()
                if isNotesPanelVisible {
                    loadNotes()
                }
            }
            status = .idle
            backendLogs.append("[SESSION] Created local '\(item.title)' (\(item.sessionId.prefix(8)))")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
            return
        }
        #endif

        // Non-standalone paths require a live IPC connection.
        guard isConnected else {
            let message = "Cannot create session while disconnected"
            lastError = message
            status = .error(message: message)
            return
        }

        lastError = nil
        do {
            let created = try await ipcClient.createSession(
                title: nil,
                memoryMode: memoryMode.rawValue
            )
            let item = SessionListItem(from: created)
            let previousSessionId = activeSessionId
            upsertSession(item)
            // Session 6: the chat on screen keeps answering off screen.
            parkVisibleChatIfAnswering()
            invalidateInFlightResponseState(resetStatus: true)
            applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
            UsageMeterStore.shared.startChat(item.sessionId)   // Session 7: zero, never stale
            clearMessages()
            if previousSessionId != item.sessionId {
                notes.removeAll()
                if isNotesPanelVisible {
                    loadNotes()
                }
            }
            status = .idle
            backendLogs.append("[SESSION] Created '\(item.title)' (\(item.sessionId.prefix(8)))")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        } catch {
            let message = "Failed to create session: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }

    func switchSession(_ session: SessionListItem, while canSwitch: () -> Bool = { true }) async {
        guard session.sessionId != activeSessionId, canSwitch() else { return }
        let targetSessionId = session.sessionId

        #if os(iOS)
        if connectionMode == .standalone {
            IOSPromptRouter.shared.cancel()
            invalidateInFlightResponseState(resetStatus: true)
            applyActiveSession(id: targetSessionId, title: session.title, memoryMode: session.memoryMode)
            clearConversationRows()
            notes.removeAll()
            lastError = nil
            status = .idle
            await loadLocalSessionMessages(for: targetSessionId)
            guard activeSessionId == targetSessionId else { return }
            currentToolCall = nil
            if isNotesPanelVisible { loadNotes() }
            backendLogs.append("[SESSION] Switched to local '\(session.title)' (\(session.sessionId.prefix(8)))")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
            return
        }
        #endif

        // Session 6: fetch the chat's newest page first, then switch everything in one main-actor
        // turn (one render, not two). The newest click wins if the owner clicks on meanwhile.
        let switchToken = UUID()
        latestSwitchToken = switchToken
        var prefetched: IPCSessionHistoryPage?
        if parkedChats[targetSessionId] == nil, isConnected {
            prefetched = try? await ipcClient.sessionHistoryPage(
                sessionId: targetSessionId, direction: "latest", limit: initialHistoryPageSize)
            guard !Task.isCancelled, canSwitch(), latestSwitchToken == switchToken,
                  session.sessionId != activeSessionId else { return }
        }

        // Session 6: a chat that is answering keeps answering off screen (parallel chats).
        parkVisibleChatIfAnswering()
        invalidateInFlightResponseState(resetStatus: true)
        applyActiveSession(id: targetSessionId, title: session.title, memoryMode: session.memoryMode)
        ParallelChats.shared.opened(targetSessionId)
        refreshChatUsage(targetSessionId)
        notes.removeAll()
        lastError = nil
        status = .idle
        if restoreParkedChat(targetSessionId) {
            if isNotesPanelVisible { loadNotes() }
            return
        }
        clearConversationRows()
        await loadSessionMessages(for: targetSessionId, prefetched: prefetched, while: canSwitch)
        guard activeSessionId == targetSessionId else { return }
        // History loading cleared the prior card before awaiting; a new card belongs to this chat.
        if isNotesPanelVisible { loadNotes() }
        backendLogs.append("[SESSION] Switched to '\(session.title)' (\(session.sessionId.prefix(8)))")
        if backendLogs.count > 100 {
            backendLogs.removeFirst()
        }
    }

    /// Retry from a chat whose history couldn't load: reconnects first if the agent isn't
    /// connected (a connect loads the open chat itself), then loads it if it's still missing.
    func retryHistoryLoad() async {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty, !isSessionHistoryLoading else { return }
        if !isConnected { await reconnect() }
        guard isConnected, activeSessionId == sessionId,
              historyLoadFailure?.sessionId == sessionId || messageRows.isEmpty else { return }
        await loadSessionMessages(for: sessionId)
    }

    /// Shows a chat a screen opened (the window's chat surface): switches to it, or, if it is
    /// already the open chat but its history didn't load, loads it again (never a silent blank).
    /// An open chat whose history loaded (empty or not) is left alone: no reload, no flicker.
    /// Not connected: nothing to do yet, a connect loads the open chat.
    func showChat(_ sessionId: String, while canSwitch: () -> Bool = { true }) async {
        guard canSwitch() else { return }
        if activeSessionId == sessionId {
            guard isConnected, historyLoadFailure?.sessionId == sessionId, messageRows.isEmpty,
                  !isSessionHistoryLoading else { return }
            await loadSessionMessages(for: sessionId, while: canSwitch)
            return
        }
        guard let item = sessions.first(where: { $0.sessionId == sessionId }) else { return }
        await switchSession(item, while: canSwitch)
    }

    /// Opens or resumes a document-specific chat session permanently linked to the URL.
    /// Returns the activeSessionId *before* the switch so the caller can pop back later.
    func pushDocumentSession(for url: URL) async -> String {
        let urlString = url.absoluteString
        var map = UserDefaults.standard.dictionary(forKey: Self.documentSessionMapKey) as? [String: String] ?? [:]
        
        let previousId = activeSessionId
        let existingId = map[urlString]
        
        // If we already have a session ID for this document, try to switch to it
        if let existingId = existingId, let target = sessions.first(where: { $0.sessionId == existingId }) {
            await switchSession(target)
            return previousId
        }

        let title = "Doc: \(url.lastPathComponent)"

        #if os(iOS)
        if connectionMode == .standalone {
            let entry = await IOSSessionStore.shared.createSession(
                title: title,
                memoryMode: SessionMemoryMode.on.rawValue
            )
            map[urlString] = entry.sessionId
            UserDefaults.standard.set(map, forKey: Self.documentSessionMapKey)

            let item = SessionListItem(
                sessionId: entry.sessionId,
                title: entry.title,
                memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                updatedAt: entry.updatedAt,
                status: entry.status
            )
            upsertSession(item)
            await switchSession(item)
            backendLogs.append("[DOCUMENT] Created local session for '\(url.lastPathComponent)'")
            if backendLogs.count > 100 { backendLogs.removeFirst() }
            return previousId
        }
        #endif

        // Non-standalone paths require a live IPC connection.
        guard isConnected else {
            let message = "Cannot create document session while disconnected"
            lastError = message
            status = .error(message: message)
            return previousId
        }

        // Otherwise, create a new session specifically for this document
        do {
            let created = try await ipcClient.createSession(
                title: title,
                memoryMode: SessionMemoryMode.on.rawValue
            )

            // Save mapping
            map[urlString] = created.sessionId
            UserDefaults.standard.set(map, forKey: Self.documentSessionMapKey)

            let item = SessionListItem(from: created)
            upsertSession(item)

            // Switch to it
            await switchSession(item)

            backendLogs.append("[DOCUMENT] Created Session for '\(url.lastPathComponent)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
            return previousId
        } catch {
            let message = "Failed to create document session: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
            return previousId
        }
    }

    func refreshSessions() async {
        await refreshSessionsInternal(allowAutoCreate: false)
    }

    func renameActiveSession(to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let message = "Session name cannot be empty"
            lastError = message
            status = .error(message: message)
            return
        }
        guard !activeSessionId.isEmpty else {
            let message = "No active session to rename"
            lastError = message
            status = .error(message: message)
            return
        }

        #if os(iOS)
        if connectionMode == .standalone {
            if let updatedEntry = await IOSSessionStore.shared.renameSession(activeSessionId, title: trimmed) {
                let item = SessionListItem(
                    sessionId: updatedEntry.sessionId,
                    title: updatedEntry.title,
                    memoryMode: SessionMemoryMode(rawValue: updatedEntry.memoryMode) ?? .on,
                    updatedAt: updatedEntry.updatedAt,
                    status: updatedEntry.status
                )
                upsertSession(item)
                applyActiveSession(id: item.sessionId, title: item.title)
                lastError = nil
                status = .idle
                backendLogs.append("[SESSION] Renamed local session to '\(item.title)'")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
            } else {
                let message = "Failed to rename session locally"
                lastError = message
                status = .error(message: message)
            }
            return
        }
        #endif

        // Non-standalone paths require a live IPC connection.
        guard isConnected else {
            let message = "Cannot rename session while disconnected"
            lastError = message
            status = .error(message: message)
            return
        }

        do {
            let updated = try await ipcClient.renameSession(sessionId: activeSessionId, title: trimmed)
            let item = SessionListItem(from: updated)
            upsertSession(item)
            applyActiveSession(id: item.sessionId, title: item.title)
            lastError = nil
            status = .idle
            backendLogs.append("[SESSION] Renamed active session to '\(item.title)'")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        } catch {
            let message = "Failed to rename session: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }

    func deleteSession(_ session: SessionListItem) async {
        #if os(iOS)
        if connectionMode == .standalone {
            lastError = nil
            let sessionId = session.sessionId
            let wasActiveSession = (sessionId == activeSessionId)

            if wasActiveSession {
                IOSPromptRouter.shared.cancel()
                invalidateInFlightResponseState(resetStatus: true)
                clearMessages()
                notes.removeAll()
            }

            let deleted = await IOSSessionStore.shared.deleteSession(sessionId)
            if deleted {
                if wasActiveSession {
                    activeSessionId = ""
                }
                sessions.removeAll { $0.sessionId == sessionId }

                // If this was the active session or no sessions remain, create a new one
                if wasActiveSession || sessions.isEmpty {
                    let localSessions = await IOSSessionStore.shared.listSessions(limit: 50)
                    if localSessions.isEmpty {
                        let newEntry = await IOSSessionStore.shared.createSession(
                            title: nil,
                            memoryMode: memoryMode.rawValue
                        )
                        let item = SessionListItem(
                            sessionId: newEntry.sessionId,
                            title: newEntry.title,
                            memoryMode: SessionMemoryMode(rawValue: newEntry.memoryMode) ?? .on,
                            updatedAt: newEntry.updatedAt,
                            status: newEntry.status
                        )
                        sessions = [item]
                        applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
                    } else {
                        sessions = localSessions.map { entry in
                            SessionListItem(
                                sessionId: entry.sessionId,
                                title: entry.title,
                                memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                                updatedAt: entry.updatedAt,
                                status: entry.status
                            )
                        }
                        if let first = sessions.first {
                            applyActiveSession(id: first.sessionId, title: first.title, memoryMode: first.memoryMode)
                            await loadLocalSessionMessages(for: first.sessionId)
                        }
                    }
                }

                status = .idle
                backendLogs.append("[SESSION] Deleted local '\(session.title)' (\(session.sessionId.prefix(8)))")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
            } else {
                let message = "Failed to delete session locally"
                lastError = message
                status = .error(message: message)
            }
            return
        }
        #endif

        // Non-standalone paths require a live IPC connection.
        guard isConnected else {
            let message = "Cannot delete session while disconnected"
            lastError = message
            status = .error(message: message)
            return
        }

        lastError = nil

        let sessionId = session.sessionId
        let wasActiveSession = (sessionId == activeSessionId)

        // Save state for rollback before any mutation
        let savedActiveSessionId = activeSessionId
        let savedActiveSessionTitle = activeSessionTitle
        let savedMessages = messages

        if wasActiveSession {
            await ipcClient.cancel()
            invalidateInFlightResponseState(resetStatus: true)
            clearMessages()
            notes.removeAll()
            activeSessionTitle = "Deleting..."
            status = .thinking
            statusDetail = "Deleting session..."
        }

        do {
            try await ipcClient.deleteSession(sessionId: sessionId)

            // Backend confirmed — now safe to clear active session
            if wasActiveSession {
                activeSessionId = ""
                notes.removeAll()
            }

            sessions.removeAll { $0.sessionId == sessionId }
            pendingSessionModeUpdates.removeValue(forKey: sessionId)
            lastKnownSessionModes.removeValue(forKey: sessionId)

            if wasActiveSession || sessions.isEmpty {
                await refreshSessionsInternal(allowAutoCreate: false)
            }

            status = .idle
            lastError = nil
            backendLogs.append("[SESSION] Deleted '\(session.title)' (\(session.sessionId.prefix(8)))")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        } catch {
            // Restore state on failure
            if wasActiveSession {
                activeSessionId = savedActiveSessionId
                activeSessionTitle = savedActiveSessionTitle
                rebuildConversationRows(from: savedMessages)
            }
            let message = "Failed to delete session: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }

    func deleteSessions(_ sessionsToDelete: [SessionListItem]) async {
        guard !sessionsToDelete.isEmpty else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            lastError = nil

            var seen = Set<String>()
            var uniqueIds: [String] = []
            for session in sessionsToDelete {
                if seen.insert(session.sessionId).inserted {
                    uniqueIds.append(session.sessionId)
                }
            }

            let activeIncluded = uniqueIds.contains(activeSessionId)
            if activeIncluded {
                IOSPromptRouter.shared.cancel()
                invalidateInFlightResponseState(resetStatus: true)
                clearMessages()
                notes.removeAll()
            }

            let result = await IOSSessionStore.shared.deleteSessions(uniqueIds)
            let deletedIdSet = Set(result.deleted)

            if activeIncluded && deletedIdSet.contains(activeSessionId) {
                activeSessionId = ""
            }
            sessions.removeAll { deletedIdSet.contains($0.sessionId) }

            // Reload session list
            let localSessions = await IOSSessionStore.shared.listSessions(limit: 50)
            if localSessions.isEmpty {
                let newEntry = await IOSSessionStore.shared.createSession(
                    title: nil,
                    memoryMode: memoryMode.rawValue
                )
                let item = SessionListItem(
                    sessionId: newEntry.sessionId,
                    title: newEntry.title,
                    memoryMode: SessionMemoryMode(rawValue: newEntry.memoryMode) ?? .on,
                    updatedAt: newEntry.updatedAt,
                    status: newEntry.status
                )
                sessions = [item]
                applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
            } else {
                sessions = localSessions.map { entry in
                    SessionListItem(
                        sessionId: entry.sessionId,
                        title: entry.title,
                        memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                        updatedAt: entry.updatedAt,
                        status: entry.status
                    )
                }
                if activeIncluded, let first = sessions.first {
                    applyActiveSession(id: first.sessionId, title: first.title, memoryMode: first.memoryMode)
                    await loadLocalSessionMessages(for: first.sessionId)
                }
            }

            if !result.failed.isEmpty {
                let message = "Deleted \(result.deleted.count) sessions; \(result.failed.count) failed."
                lastError = message
                status = .error(message: message)
            } else {
                status = .idle
                lastError = nil
            }
            backendLogs.append(
                "[SESSION] Local bulk delete requested=\(uniqueIds.count) deleted=\(result.deleted.count) failed=\(result.failed.count)"
            )
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
            return
        }
        #endif

        // Non-standalone paths require a live IPC connection.
        guard isConnected else {
            let message = "Cannot delete sessions while disconnected"
            lastError = message
            status = .error(message: message)
            return
        }

        lastError = nil

        // Deduplicate by session id while preserving first-seen order.
        var seen = Set<String>()
        var unique: [SessionListItem] = []
        unique.reserveCapacity(sessionsToDelete.count)
        for session in sessionsToDelete {
            if seen.insert(session.sessionId).inserted {
                unique.append(session)
            }
        }

        let requestedIds = unique.map(\.sessionId)
        let activeIncluded = requestedIds.contains(activeSessionId)

        // Save state for rollback before any mutation
        let savedActiveSessionId = activeSessionId
        let savedActiveSessionTitle = activeSessionTitle
        let savedMessages = messages

        if activeIncluded {
            await ipcClient.cancel()
            invalidateInFlightResponseState(resetStatus: true)
            clearMessages()
            notes.removeAll()
            activeSessionTitle = "Deleting..."
            status = .thinking
            statusDetail = "Deleting \(unique.count) sessions..."
        }

        do {
            let result = try await ipcClient.deleteSessions(sessionIds: requestedIds)
            let deletedIdSet = Set(result.deletedSessionIds)

            // Only clear active session if it was actually deleted
            let activeWasDeleted = activeIncluded && deletedIdSet.contains(savedActiveSessionId)
            if activeWasDeleted {
                activeSessionId = ""
                notes.removeAll()
            } else if activeIncluded {
                // Active session was requested but failed to delete — restore
                activeSessionId = savedActiveSessionId
                activeSessionTitle = savedActiveSessionTitle
                rebuildConversationRows(from: savedMessages)
            }

            sessions.removeAll { deletedIdSet.contains($0.sessionId) }
            for sessionId in deletedIdSet {
                pendingSessionModeUpdates.removeValue(forKey: sessionId)
                lastKnownSessionModes.removeValue(forKey: sessionId)
            }

            await refreshSessionsInternal(allowAutoCreate: false)

            if !result.failed.isEmpty {
                let failedCount = result.failed.count
                let message = "Deleted \(result.deletedSessionIds.count) sessions; \(failedCount) failed."
                lastError = message
                status = .error(message: message)
            } else {
                status = .idle
                lastError = nil
            }

            backendLogs.append(
                "[SESSION] Bulk delete requested=\(requestedIds.count) deleted=\(result.deletedSessionIds.count) failed=\(result.failed.count)"
            )
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
        } catch {
            // Total failure — restore everything
            if activeIncluded {
                activeSessionId = savedActiveSessionId
                activeSessionTitle = savedActiveSessionTitle
                rebuildConversationRows(from: savedMessages)
            }
            let message = "Failed to delete selected sessions: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }
    
    /// The owner's Stop on the chat (Session 3, mission-protocol §10): it stops at once; a reply
    /// whose helpers are still going then asks whether to stop them too.
    /// `askFirst: false` (a surface that can't show the question) applies its default, Stop Helpers.
    func stopChat(askFirst: Bool = true) async {
        let calls = resolveStreamingRow()?.laneCalls ?? []
        let helpers = DelegatedAgentLinks.stop == nil
            ? [] : HelperControls.liveHelpers(in: calls, store: RunStore.shared)
        await ChatHelperStop.shared.request(helpers: helpers)
        if !askFirst { await ChatHelperStop.shared.stopHelpers() }
    }

    /// Cancels the current operation
    func cancel() async {
        guard !isCancellationInFlight else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            IOSPromptRouter.shared.cancel()
            isCancellationInFlight = false
            pendingDestructiveToolCall = nil
            requestTimeoutNotice = nil
            finalizeStreamingMessage(removeIfEmpty: true)
            status = .idle
            statusDetail = ""
            return
        }
        #endif

        guard ipcClient.currentRequestId != nil else { return }
        isCancellationInFlight = true
        pendingDestructiveToolCall = nil
        requestTimeoutNotice = nil
        statusDetail = "Cancelling response..."
        await ipcClient.cancel()
    }

    func respondToDestructiveToolConfirmation(approved: Bool) async {
        guard let pending = pendingDestructiveToolCall else { return }
        pendingDestructiveToolCall = nil
        do {
            try await ipcClient.confirmCurrentToolExecution(approved: approved)
            // A denied permission request doesn't end the turn: the backend
            // tells the model, which adapts and keeps streaming.
            if !approved && pending.name != "request_permission" {
                markCurrentToolCallFailedIfNeeded(message: "Operation denied by user")
                scheduleToolCallCleanup(after: 1.2)
                status = .idle
            }
        } catch {
            let message = "Failed to send tool confirmation: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
            markCurrentToolCallFailedIfNeeded(message: message)
            scheduleToolCallCleanup(after: 2.0)
        }
    }

    func dismissDestructiveToolConfirmation() {
        pendingDestructiveToolCall = nil
    }

    /// Where inline approval cards send the owner's answer (the card never sees the IPC client).
    /// The host sends nothing when a card is answered, so once `tool.confirm` went out the
    /// owner's answer is reported to `runEventStream` (T01 Q1; never `.timedOut`).
    var approvalResponder: any ApprovalResponding {
        if supportsBackendFeature("system.approval_events") { return ipcClient }
        return ReportingApprovalResponder(base: ipcClient) { [weak self] approvalId, decision in
            self?.runEventStream?.approvalAnswered(id: approvalId, decision: decision)
        }
    }

    // MARK: - Redesign wiring (T13)

    /// Redesign run events (T01). Nil until the app's run-event router attaches one.
    var runEventStream: RunEventStream?

    /// Session 6: chats the owner switched away from while they were answering, by session id.
    var parkedChats: [String: ParkedChat] = [:]
    /// Session 6: the newest chat switch (an older one still fetching gives way to it).
    var latestSwitchToken: UUID?

    /// Every tool-call update as the host sent it, after `AppState` handled it (plan review,
    /// receipts). Display wiring only: it can't change or answer anything.
    var onToolCallObserved: (@MainActor (ToolCall) -> Void)?

    /// Backing service for the settings list of always-allowed shell commands.
    var shellAllowListService: any ShellAllowListing { ipcClient }

    /// Backing service for Task History and receipts (`task.list` / `task.receipt`).
    var taskService: any TaskListing { ipcClient }
    var receiptUndoService: (any ReceiptUndoService)? { ipcClient.supportsReceiptUndo ? ipcClient : nil }

    /// Optional features of the authenticated connection; empty while disconnected.
    var backendFeatures: Set<String> { ipcClient.backendFeatures }
    func supportsBackendFeature(_ name: String) -> Bool { ipcClient.supports(name) }

    /// Backing service for Settings › Privacy › Saved memories (`memory.list` / `memory.delete`).
    var memoryService: any MemoryListing { ipcClient }

    /// Agent runs (`run.*`, docs/runs-protocol.md): the Run board's client.
    var runsClient: any RunsClient { ipcClient }
    /// The running chat prompt's request id (what `prompt.steer` corrects), and the client.
    var currentPromptRequestID: String? { ipcClient.currentRequestId }
    var promptSteering: any PromptSteering { ipcClient }
    /// Pause after this step for the running chat prompt (`prompt.pause` / `prompt.continue`).
    var promptPausing: any PromptPausing { ipcClient }

    /// Handles a screen capture request from the backend.
    /// Automatically captures the screen via ScreenCaptureService and sends the result back.
    private func handleScreenCaptureRequest(requestId: String) {
        Task {
            do {
                let result = try await ScreenCaptureService.shared.captureScreen()
                try await ipcClient.sendScreenCapture(
                    requestId: requestId,
                    imageData: result.imageData,
                    ocrText: result.ocrText,
                    width: result.width,
                    height: result.height
                )
            } catch {
                // Send error response so the backend future doesn't hang
                do {
                    try await ipcClient.sendScreenCaptureError(
                        requestId: requestId,
                        error: error.localizedDescription
                    )
                } catch {
                    let message = "Failed to report screen capture error: \(error.localizedDescription)"
                    lastError = message
                    status = .error(message: message)
                    DebugLogger.log("screen_capture_error_response_failed", fields: [
                        "request_id": requestId,
                        "error": error.localizedDescription,
                    ])
                }
            }
        }
    }

    /// Handles a proxied tool execution request from the Mac backend.
    /// The backend determined this tool should run natively on the iOS device.
    private func handleProxiedToolExecution(toolName: String, arguments: [String: Any], proxyKey: String) {
        #if os(iOS)
        Task {
            DebugLogger.log("proxied_tool_start", fields: [
                "tool_name": toolName,
                "proxy_key": proxyKey,
            ])

            let result = await IOSToolExecutor.shared.execute(name: toolName, arguments: arguments)

            do {
                try await ipcClient.sendToolExecuteResponse(
                    proxyKey: proxyKey,
                    result: result
                )
                DebugLogger.log("proxied_tool_complete", fields: [
                    "tool_name": toolName,
                    "proxy_key": proxyKey,
                    "status": (result["status"] as? String) ?? "unknown",
                ])
            } catch {
                DebugLogger.log("proxied_tool_send_failed", fields: [
                    "tool_name": toolName,
                    "proxy_key": proxyKey,
                    "error": error.localizedDescription,
                ])
            }
        }
        #endif
    }
    
    /// Toggles the panel visibility
    func togglePanel() {
        isPanelVisible.toggle()
    }
    
    /// Clears all messages
    func clearMessages() {
        pendingHistoryLoadToken = UUID()
        clearConversationRows()
        isSessionHistoryLoading = false
        streamingText = ""
        currentToolCall = nil
        activeBrowsePolicyNotice = nil
        pendingDestructiveToolCall = nil
        isCancellationInFlight = false
        streamingMessageId = nil
        streamingMessageIndex = nil
        requestTimeoutNotice = nil
        Task {
            await streamingRenderCoordinator.cancelAll()
        }
    }

    func dismissRequestTimeoutNotice() {
        requestTimeoutNotice = nil
    }
    
    /// Toggles tool call expansion
    func toggleToolCallExpansion() {
        isToolCallExpanded.toggle()
    }

    // MARK: - Notes

    /// Toggles the notes panel visibility.
    func toggleNotesPanel() {
        if isNotesPanelVisible {
            NotesPanelController.shared.hide()
        } else {
            NotesPanelController.shared.show()
            if notes.isEmpty { loadNotes() }
        }
        isNotesPanelVisible = NotesPanelController.shared.isVisible
    }

    private var notesLoadGeneration = 0
    private var latestNotesLoad: Task<Bool, Never>?

    /// Loads notes for the session that requested them, even if the user switches chats before the task starts.
    func loadNotes() {
        let sessionId = activeSessionId
        Task { await refreshNotes(for: sessionId) }
    }

    @discardableResult
    func refreshNotes(for sessionId: String) async -> Bool {
        guard !sessionId.isEmpty, activeSessionId == sessionId, isConnected else { return false }
        notesLoadGeneration += 1
        let generation = notesLoadGeneration
        let load = Task { await loadNotesPage(for: sessionId, generation: generation) }
        latestNotesLoad = load
        var awaitedGeneration = generation
        var success = await load.value
        // Opening the drawer and switching chats can both request this same list. Only the
        // newest request publishes, so a receipt must await that result before reporting a miss.
        while activeSessionId == sessionId, awaitedGeneration != notesLoadGeneration,
              let latest = latestNotesLoad {
            awaitedGeneration = notesLoadGeneration
            success = await latest.value
        }
        return activeSessionId == sessionId && success
    }

    private func loadNotesPage(for sessionId: String, generation: Int) async -> Bool {
        guard generation == notesLoadGeneration, activeSessionId == sessionId else { return false }
        isNotesLoading = true
        defer {
            if notesLoadGeneration == generation { isNotesLoading = false }
        }

        do {
            let fetched: [Note]
            #if os(iOS)
            if connectionMode == .standalone {
                await IOSNoteStore.shared.migrateFromUserDefaultsIfNeeded(sessionId: sessionId)
                fetched = await IOSNoteStore.shared.listNotes(sessionId: sessionId).map { noteFromEntry($0) }
            } else {
                fetched = try await ipcClient.listNotes(sessionId: sessionId).map { $0.toNote() }
            }
            #else
            fetched = try await ipcClient.listNotes(sessionId: sessionId).map { $0.toNote() }
            #endif
            guard activeSessionId == sessionId else { return false }
            if generation == notesLoadGeneration {
                notes = fetched
                sortNotes()
            }
            return true
        } catch {
            DebugLogger.log("notes_load_error", fields: ["error": error.localizedDescription])
            return false
        }
    }

    /// Creates a new secondary tab in the active session.
    func createNote(
        content: String,
        title: String? = nil,
        workspaceKind: String = "tab",
        completion: ((Note) -> Void)? = nil
    ) {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let entry = await IOSNoteStore.shared.createNote(
                    sessionId: sessionId,
                    content: content,
                    source: "user",
                    title: title,
                    workspaceKind: workspaceKind
                )
                if self.activeSessionId == sessionId {
                    let note = self.noteFromEntry(entry)
                    self.notes.insert(note, at: 0)
                    self.sortNotes()
                    completion?(note)
                }
            }
            return
        }
        #endif

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ipcNote = try await self.ipcClient.createNote(
                    sessionId: sessionId,
                    content: content,
                    title: title,
                    workspaceKind: workspaceKind
                )
                if self.activeSessionId == sessionId {
                    let note = ipcNote.toNote()
                    self.notes.insert(note, at: 0)
                    self.sortNotes()
                    completion?(note)
                }
            } catch {
                let message = "Failed to create note: \(error.localizedDescription)"
                lastError = message
                status = .error(message: message)
                DebugLogger.log("notes_create_error", fields: ["error": error.localizedDescription])
            }
        }
    }

    /// Updates an existing note.
    func updateNote(noteId: String, content: String? = nil, isPinned: Bool? = nil, title: String? = nil) {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let updatedEntry = await IOSNoteStore.shared.updateNote(
                    sessionId: sessionId,
                    noteId: noteId,
                    content: content,
                    title: title,
                    isPinned: isPinned
                ) {
                    if self.activeSessionId == sessionId,
                       let index = self.notes.firstIndex(where: { $0.id == noteId }) {
                        self.notes[index] = self.noteFromEntry(updatedEntry)
                        self.sortNotes()
                    }
                }
            }
            return
        }
        #endif

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ipcNote = try await self.ipcClient.updateNote(
                    sessionId: sessionId,
                    noteId: noteId,
                    content: content,
                    isPinned: isPinned,
                    title: title
                )
                if self.activeSessionId == sessionId,
                   let index = self.notes.firstIndex(where: { $0.id == noteId }) {
                    self.notes[index] = ipcNote.toNote()
                    self.sortNotes()
                }
            } catch {
                let message = "Failed to update note: \(error.localizedDescription)"
                lastError = message
                status = .error(message: message)
                DebugLogger.log("notes_update_error", fields: ["error": error.localizedDescription])
            }
        }
    }

    /// Deletes a note.
    func deleteNote(noteId: String) {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let deleted = await IOSNoteStore.shared.deleteNote(sessionId: sessionId, noteId: noteId)
                if deleted, self.activeSessionId == sessionId {
                    self.notes.removeAll { $0.id == noteId }
                }
            }
            return
        }
        #endif

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.ipcClient.deleteNote(sessionId: sessionId, noteId: noteId)
                if deleted, self.activeSessionId == sessionId {
                    self.notes.removeAll { $0.id == noteId }
                }
            } catch {
                let message = "Failed to delete note: \(error.localizedDescription)"
                lastError = message
                status = .error(message: message)
                DebugLogger.log("notes_delete_error", fields: ["error": error.localizedDescription])
            }
        }
    }

    /// Fetches the version history for a note.
    func fetchNoteVersions(noteId: String) async -> [IPCNoteVersion] {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty, isConnected else { return [] }
        do {
            return try await ipcClient.listNoteVersions(sessionId: sessionId, noteId: noteId)
        } catch {
            DebugLogger.log("note_versions_fetch_error", fields: [
                "note_id": noteId,
                "error": error.localizedDescription,
            ])
            return []
        }
    }

    /// Sorts notes: session pad first, then pinned tabs, then tab order / recency.
    private func sortNotes() {
        notes.sort { lhs, rhs in
            if lhs.isDefaultTab != rhs.isDefaultTab { return lhs.isDefaultTab }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.tabOrder != rhs.tabOrder { return lhs.tabOrder < rhs.tabOrder }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    /// Reconnects to the backend
    func reconnect() async {
        isManualDisconnect = false
        cancelReconnectLoop()
        if await reconnectUsingLastKnownContext() {
            return
        }
        await startup()
    }

    private func reconnectUsingLastKnownContext() async -> Bool {
        guard let endpointURL = lastConnectedEndpointURL, !endpointURL.isEmpty else {
            return false
        }
        do {
            try await connectToEndpoint(url: endpointURL, authToken: lastConnectedAuthToken)
            return true
        } catch {
            backendLogs.append("[RECONNECT] Known endpoint reconnect failed: \(error.localizedDescription)")
            if backendLogs.count > 100 {
                backendLogs.removeFirst()
            }
            return false
        }
    }

    /// Applies side effects for the auto-connect preference at runtime.
    func handleAutoConnectPreferenceChanged(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.autoConnectKey)
        if !enabled {
            cancelReconnectLoop()
            return
        }
        guard !isConnected else { return }
        guard !isStartupPhaseInProgress else { return }
        Task { @MainActor [weak self] in
            await self?.startup()
        }
    }

    /// Applies side effects for reconnect-on-failure preference changes.
    func handleReconnectOnFailurePreferenceChanged(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.reconnectOnFailureKey)
        if !enabled {
            cancelReconnectLoop()
        }
    }


    private func startReconciliationLoopIfNeeded() {
        guard reconciliationTask == nil else { return }
        reconciliationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: self.realtimePollIntervalNanoseconds)
                guard !Task.isCancelled else { return }
                await self.performRealtimeRefresh(
                    includeNotes: self.isNotesPanelVisible || !self.notes.isEmpty,
                    skipIfRecent: true
                )
            }
        }
    }

    private func stopReconciliationLoop() {
        reconciliationTask?.cancel()
        reconciliationTask = nil
        pendingRealtimeRefreshTask?.cancel()
        pendingRealtimeRefreshTask = nil
        pendingRealtimeRefreshIncludeNotes = false
    }

    private func scheduleRealtimeRefresh(includeNotes: Bool) {
        pendingRealtimeRefreshIncludeNotes = pendingRealtimeRefreshIncludeNotes || includeNotes
        guard pendingRealtimeRefreshTask == nil else { return }
        pendingRealtimeRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.realtimeRefreshDebounceNanoseconds)
            let shouldLoadNotes = self.pendingRealtimeRefreshIncludeNotes
            self.pendingRealtimeRefreshIncludeNotes = false
            self.pendingRealtimeRefreshTask = nil
            await self.performRealtimeRefresh(includeNotes: shouldLoadNotes, skipIfRecent: false)
        }
    }

    private func performRealtimeRefresh(includeNotes: Bool, skipIfRecent: Bool) async {
        #if os(iOS)
        let isStandalone = connectionMode == .standalone
        #else
        let isStandalone = false
        #endif
        // iOS standalone refreshes against the local SQLite store; other modes need IPC.
        guard isConnected || isStandalone else { return }
        if streamingMessageId != nil {
            return
        }
        if skipIfRecent && Date().timeIntervalSince(lastRealtimeRefreshAt) < 1.0 {
            return
        }
        await refreshSessionsInternal(allowAutoCreate: false)
        if includeNotes, !activeSessionId.isEmpty, (isNotesPanelVisible || !notes.isEmpty) {
            loadNotes()
        }
        lastRealtimeRefreshAt = Date()
    }

    /// Shell tool events (shell.run / stop / end) drive the terminal drawer's own state.
    /// Returns true when `event` was one. (A seam: tests cannot build an AppState.)
    static func routeShellEvent(_ event: IPCSystemEvent, to shell: ShellState = .shared) -> Bool {
        #if os(macOS)
        FullAccessHelper.observe(event)  // agent environment G: leaving Full voids the helper's token
        #endif
        LandingStore.shared.observe(event)  // agent environment B5: shell.landed (Undo, conflicts)
        guard event.domain == "shell" else { return false }
        #if os(macOS)
        // S4b: the shell IPC handler runs the command and drives the drawer.
        if let handler = ShellIPCHandler.handler(for: shell) {
            handler.handle(event)
            return true
        }
        #endif
        shell.handle(event)
        return true
    }

    private func handleSystemEvent(_ event: IPCSystemEvent) async {
        // Approval resolutions are request-scoped and have their own task sequence.
        if event.domain == "approval", event.action == "resolved",
           supportsBackendFeature("system.approval_events"),
           let id = event.payload["approval_id"] as? String, id.hasPrefix("approval-"),
           let value = event.payload["decision"] as? String,
           let decision = RunEventMapper.hostApprovalDecision(value) {
            RunEventRouter.shared.handle(.approvalResolved(id, decision))
            return
        }
        // Before the lifecycle `seq` guard: shell events have their own state and ordering.
        if Self.routeShellEvent(event) { return }
        // Task events are request-scoped with their own `task_seq` (BACKEND.md R5).
        if TaskEventRouter.shared.route(event) { return }
        if let seq = event.seq {
            guard seq > lastLifecycleSeq else { return }
            lastLifecycleSeq = seq
        }

        switch event.domain {
        case "session":
            let eventSessionId = sessionIdFromSystemPayload(event.payload)
            if event.action == "deleted", eventSessionId == activeSessionId {
                notes.removeAll()
                clearMessages()
            }
            if event.action == "deleted", let eventSessionId { discardParkedChat(eventSessionId) }
            scheduleRealtimeRefresh(includeNotes: false)
        case "notes":
            let eventSessionId = sessionIdFromSystemPayload(event.payload)
            let shouldReloadNotes = (eventSessionId == activeSessionId)
            scheduleRealtimeRefresh(includeNotes: shouldReloadNotes)
        case "memory":
            let shouldReloadNotes = sessionIdFromSystemPayload(event.payload) == activeSessionId
            scheduleRealtimeRefresh(includeNotes: shouldReloadNotes)
        case "inbox":  // Session 2: refresh hints (docs/skills-inbox-protocol.md §2.4)
            InboxModel.shared.handle(action: event.action, payload: event.payload)
        case "skill":  // Session 2: the library changed (§1.8)
            Task { await SkillsLibraryModel.shared.reload() }
        case "device":
            if event.action == "screen_capture_requested",
               let requestId = event.payload["request_id"] as? String,
               !requestId.isEmpty {
                handleScreenCaptureRequest(requestId: requestId)
            } else if event.action == "tool_execute_request",
               let toolName = event.payload["tool_name"] as? String,
               let proxyKey = event.payload["proxy_key"] as? String,
               !toolName.isEmpty, !proxyKey.isEmpty {
                let arguments = event.payload["arguments"] as? [String: Any] ?? [:]
                handleProxiedToolExecution(toolName: toolName, arguments: arguments, proxyKey: proxyKey)
            }
        default:
            break
        }
    }

    private func sessionIdFromSystemPayload(_ payload: [String: Any]) -> String? {
        if let direct = payload["session_id"] as? String, !direct.isEmpty {
            return direct
        }
        if let session = payload["session"] as? [String: Any],
           let sessionId = session["session_id"] as? String,
           !sessionId.isEmpty {
            return sessionId
        }
        return nil
    }

    private func isUnknownSessionError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("unknown session") || lower.contains("missing session_id")
    }

    private func recoverFromUnknownSessionError() async {
        await refreshSessionsInternal(allowAutoCreate: false)
        if !activeSessionId.isEmpty {
            await loadSessionMessages(for: activeSessionId)
            if isNotesPanelVisible || !notes.isEmpty {
                loadNotes()
            }
        }
        if case .error = status {
            status = .idle
            statusDetail = ""
        }
    }
    
    // MARK: - Private Methods

    private func bootstrapSessionsIfNeeded() async {
        guard !isBootstrappingSessions else { return }
        #if os(iOS)
        let isStandalone = connectionMode == .standalone
        #else
        let isStandalone = false
        #endif
        // iOS standalone can bootstrap from the local store; other modes need IPC.
        guard isConnected || isStandalone else { return }
        isBootstrappingSessions = true
        defer { isBootstrappingSessions = false }
        await refreshSessionsInternal(allowAutoCreate: false)
    }

    private func scheduleReconnectIfEligible(wasConnected: Bool) {
        guard wasConnected else { return }
        guard !isManualDisconnect else { return }
        guard Self.loadBoolSetting(key: Self.autoConnectKey, defaultValue: true) else { return }
        guard Self.loadBoolSetting(key: Self.reconnectOnFailureKey, defaultValue: true) else { return }
        guard reconnectTask == nil else { return }

        reconnectAttemptCount = 0
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.reconnectTask = nil }

            let maxAttempts = 5
            while !Task.isCancelled {
                guard !self.isConnected else { return }
                guard !self.isManualDisconnect else { return }
                guard Self.loadBoolSetting(key: Self.autoConnectKey, defaultValue: true) else { return }
                guard Self.loadBoolSetting(key: Self.reconnectOnFailureKey, defaultValue: true) else { return }

                self.reconnectAttemptCount += 1
                let attempt = self.reconnectAttemptCount
                let delay = Self.reconnectDelayNanoseconds(forAttempt: attempt)
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                guard !self.isConnected else { return }
                guard !self.isManualDisconnect else { return }
                let connected = await self.reconnectUsingLastKnownContext()
                if connected || self.isConnected {
                    self.reconnectAttemptCount = 0
                    return
                }
                if attempt >= maxAttempts {
                    await self.startup()
                    return
                }
            }
        }
    }

    private func cancelReconnectLoop() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttemptCount = 0
    }

    private func ensureActiveSession() async -> Bool {
        if !activeSessionId.isEmpty,
           let current = sessions.first(where: { $0.sessionId == activeSessionId }) {
            synchronizeActiveMemoryModeWithSession(
                sessionId: current.sessionId,
                sessionMode: current.memoryMode
            )
            return true
        }

        #if os(iOS)
        if connectionMode == .standalone {
            // Create a local session if none exists
            let entry = await IOSSessionStore.shared.createSession(
                title: nil,
                memoryMode: memoryMode.rawValue
            )
            let item = SessionListItem(
                sessionId: entry.sessionId,
                title: entry.title,
                memoryMode: SessionMemoryMode(rawValue: entry.memoryMode) ?? .on,
                updatedAt: entry.updatedAt,
                status: entry.status
            )
            upsertSession(item)
            applyActiveSession(id: item.sessionId, title: item.title, memoryMode: item.memoryMode)
            return true
        }
        #endif

        // IPC-backed session recovery requires a live connection.
        guard isConnected else { return false }
        await refreshSessionsInternal(allowAutoCreate: true)
        return !activeSessionId.isEmpty &&
            sessions.contains(where: { $0.sessionId == activeSessionId })
    }

    private func refreshSessionsInternal(allowAutoCreate: Bool) async {
        #if os(iOS)
        if connectionMode == .standalone {
            await loadLocalSessions()
            return
        }
        #endif
        guard isConnected else { return }
        if isRefreshingSessions {
            pendingSessionRefreshAllowAutoCreate =
                pendingSessionRefreshAllowAutoCreate || allowAutoCreate
            return
        }

        isRefreshingSessions = true
        defer { isRefreshingSessions = false }

        var nextAllowAutoCreate = allowAutoCreate
        while isConnected {
            pendingSessionRefreshAllowAutoCreate = false
            await refreshSessionsInternalOnce(allowAutoCreate: nextAllowAutoCreate)
            guard pendingSessionRefreshAllowAutoCreate else { break }
            nextAllowAutoCreate = pendingSessionRefreshAllowAutoCreate
        }
    }

    private func refreshSessionsInternalOnce(allowAutoCreate: Bool) async {
        guard isConnected else { return }
        let previousActiveSessionId = activeSessionId
        do {
            // Incremental path: if we have a known cursor, fetch only changes.
            if lastKnownStoreVersion > 0 {
                let (delta, maxVer) = try await ipcClient.listSessionsSince(sinceVersion: lastKnownStoreVersion)
                if !delta.isEmpty {
                    mergeSessionsDelta(delta)
                    lastKnownStoreVersion = maxVer
                }
                return
            }

            let remote = try await ipcClient.listSessions(limit: 0)
            // Seed the cursor from the full fetch.
            let maxVer = remote.compactMap(\.storeVersion).max() ?? 0
            lastKnownStoreVersion = maxVer

            var merged: [SessionListItem] = []
            merged.reserveCapacity(remote.count)
            for payload in remote {
                var item = SessionListItem(from: payload)
                let backendMode = item.memoryMode
                lastKnownSessionModes[item.sessionId] = backendMode
                if let pending = pendingSessionModeUpdates[item.sessionId] {
                    if pending.desiredMode == backendMode {
                        pendingSessionModeUpdates.removeValue(forKey: item.sessionId)
                    } else {
                        item = item.with(memoryMode: pending.desiredMode)
                    }
                }
                merged.append(item)
            }
            let sorted = merged.sorted(by: { $0.updatedAt > $1.updatedAt })
            if sorted != sessions {
                sessions = sorted
                scheduleSessionBootstrapPersistence()
            }

            if let current = sessions.first(where: { $0.sessionId == activeSessionId }) {
                applyActiveSession(
                    id: current.sessionId,
                    title: current.title,
                    memoryMode: current.memoryMode
                )
                if messageRows.isEmpty {
                    await loadSessionMessages(for: current.sessionId)
                }
                return
            }

            let stored = Self.loadActiveSessionId()
            if !stored.isEmpty,
               let restored = sessions.first(where: { $0.sessionId == stored }) {
                let switchedSession = previousActiveSessionId != restored.sessionId
                applyActiveSession(
                    id: restored.sessionId,
                    title: restored.title,
                    memoryMode: restored.memoryMode
                )
                if switchedSession {
                    notes.removeAll()
                }
                await loadSessionMessages(for: restored.sessionId)
                if switchedSession && isNotesPanelVisible {
                    loadNotes()
                }
                return
            }

            if let first = sessions.first {
                let switchedSession = previousActiveSessionId != first.sessionId
                applyActiveSession(
                    id: first.sessionId,
                    title: first.title,
                    memoryMode: first.memoryMode
                )
                if switchedSession {
                    notes.removeAll()
                }
                await loadSessionMessages(for: first.sessionId)
                if switchedSession && isNotesPanelVisible {
                    loadNotes()
                }
                return
            }

            if sessions.isEmpty {
                pendingSessionModeUpdates.removeAll()
                lastKnownSessionModes.removeAll()
                if !activeSessionId.isEmpty {
                    activeSessionId = ""
                }
                activeSessionTitle = "No Session"
                notes.removeAll()
                if !messageRows.isEmpty {
                    clearMessages()
                }
            }

            guard allowAutoCreate else {
                return
            }

            if let lastAutoCreatedSessionAt,
               Date().timeIntervalSince(lastAutoCreatedSessionAt) < Self.autoSessionCreateCooldownSeconds {
                return
            }

            let created = try await ipcClient.createSession(
                title: nil,
                memoryMode: memoryMode.rawValue
            )
            lastAutoCreatedSessionAt = Date()
            let createdItem = SessionListItem(from: created)
            sessions = [createdItem]
            applyActiveSession(
                id: createdItem.sessionId,
                title: createdItem.title,
                memoryMode: createdItem.memoryMode
            )
            clearMessages()
            notes.removeAll()
            if isNotesPanelVisible {
                loadNotes()
            }
        } catch {
            let message = "Failed to load sessions: \(error.localizedDescription)"
            if shouldRecoverByRestartingBackend(after: error) {
                backendLogs.append("[SESSION] Session store/backend mismatch detected. Restarting managed backend.")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
                ipcClient.disconnect()
                await restartManagedBackendForRecovery()
                return
            }
            lastError = message
            status = .error(message: message)
        }
    }

    private func mergeSessionsDelta(_ delta: [IPCSessionSummary]) {
        var byId: [String: SessionListItem] = Dictionary(
            sessions.map { ($0.sessionId, $0) },
            uniquingKeysWith: { _, last in last }
        )
        for payload in delta {
            var item = SessionListItem(from: payload)
            let backendMode = item.memoryMode
            lastKnownSessionModes[item.sessionId] = backendMode
            if let pending = pendingSessionModeUpdates[item.sessionId] {
                if pending.desiredMode == backendMode {
                    pendingSessionModeUpdates.removeValue(forKey: item.sessionId)
                } else {
                    item = item.with(memoryMode: pending.desiredMode)
                }
            }
            byId[item.sessionId] = item
        }
        let sorted = byId.values.sorted(by: { $0.updatedAt > $1.updatedAt })
        if sorted != sessions {
            sessions = sorted
            scheduleSessionBootstrapPersistence()
        }
    }

    private func loadSessionMessages(for sessionId: String,
                                      prefetched: IPCSessionHistoryPage? = nil,
                                      while canLoad: () -> Bool = { true }) async {
        guard canLoad() else { return }
        #if os(iOS)
        if connectionMode == .standalone {
            await loadLocalSessionMessages(for: sessionId)
            return
        }
        #endif
        guard isConnected else {
            // Never a silent blank: the chat says its history couldn't load, with Retry.
            historyLoadFailure = HistoryLoadFailure(sessionId: sessionId,
                                                    detail: HistoryLoadFailure.notConnected)
            return
        }
        let loadToken = UUID()
        pendingHistoryLoadToken = loadToken
        isSessionHistoryLoading = true
        streamingText = ""
        streamingMessageId = nil
        streamingMessageIndex = nil
        currentToolCall = nil
        defer {
            if pendingHistoryLoadToken == loadToken {
                isSessionHistoryLoading = false
            }
        }
        do {
            let page: IPCSessionHistoryPage
            if let prefetched {
                page = prefetched  // Session 6: fetched before the switch, applied in one turn
            } else {
                page = try await ipcClient.sessionHistoryPage(
                    sessionId: sessionId,
                    direction: "latest",
                    limit: initialHistoryPageSize
                )
            }
            guard pendingHistoryLoadToken == loadToken, activeSessionId == sessionId else {
                return
            }
            let rows = page.messages.map(rowModel(from:))
            setConversationRows(
                rows,
                hasOlder: page.hasOlder,
                hasNewer: false,
                oldestTurnIndex: page.oldestTurnIndex,
                newestTurnIndex: page.newestTurnIndex
            )
            streamingText = ""
            streamingMessageId = nil
            streamingMessageIndex = nil
            lastError = nil
            historyLoadFailure = nil
        } catch {
            guard pendingHistoryLoadToken == loadToken, activeSessionId == sessionId else {
                return
            }
            if shouldRecoverByRestartingBackend(after: error) {
                backendLogs.append("[SESSION] History load mismatch detected. Restarting managed backend.")
                if backendLogs.count > 100 {
                    backendLogs.removeFirst()
                }
                ipcClient.disconnect()
                await restartManagedBackendForRecovery()
                return
            }

            let lower = error.localizedDescription.lowercased()
            if lower.contains("unknown session") || lower.contains("missing session_id") {
                historyLoadFailure = HistoryLoadFailure(sessionId: sessionId,
                                                        detail: HistoryLoadFailure.notFound)
                await refreshSessionsInternal(allowAutoCreate: false)
                return
            }

            let message = "Failed to load chat history: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
            historyLoadFailure = HistoryLoadFailure(sessionId: sessionId,
                                                    detail: String(error.localizedDescription.prefix(240)))
        }
    }

    private func nextSessionModeUpdateToken() -> UInt64 {
        sessionModeUpdateCounter &+= 1
        if sessionModeUpdateCounter == 0 {
            sessionModeUpdateCounter = 1
        }
        return sessionModeUpdateCounter
    }

    private func upsertSession(_ item: SessionListItem, rememberMode: Bool = true) {
        if rememberMode {
            lastKnownSessionModes[item.sessionId] = item.memoryMode
        }
        if let index = sessions.firstIndex(where: { $0.sessionId == item.sessionId }) {
            sessions[index] = item
        } else {
            sessions.insert(item, at: 0)
        }
        sessions.sort(by: { $0.updatedAt > $1.updatedAt })
        scheduleSessionBootstrapPersistence()
    }

    private func updateSessionMemoryModeIfPresent(
        sessionId: String,
        mode: SessionMemoryMode
    ) {
        guard let index = sessions.firstIndex(where: { $0.sessionId == sessionId }) else {
            return
        }
        guard sessions[index].memoryMode != mode else { return }
        sessions[index] = sessions[index].with(memoryMode: mode)
    }

    private func applyLocalMemoryMode(_ mode: SessionMemoryMode, toSessionId sessionId: String) {
        if activeSessionId == sessionId, memoryMode != mode {
            memoryMode = mode
        }
        updateSessionMemoryModeIfPresent(sessionId: sessionId, mode: mode)
    }

    private func handleSessionModePersistSuccess(
        response: IPCSessionSummary,
        token: UInt64
    ) {
        let updatedItem = SessionListItem(from: response)
        let resolvedSessionId = updatedItem.sessionId
        let backendMode = updatedItem.memoryMode
        lastKnownSessionModes[resolvedSessionId] = backendMode

        if let pending = pendingSessionModeUpdates[resolvedSessionId] {
            if pending.token != token {
                var newerPending = pending
                newerPending.rollbackMode = backendMode
                pendingSessionModeUpdates[resolvedSessionId] = newerPending
                upsertSession(
                    updatedItem.with(memoryMode: newerPending.desiredMode),
                    rememberMode: false
                )
                return
            }
            pendingSessionModeUpdates.removeValue(forKey: resolvedSessionId)
        }

        upsertSession(updatedItem)
        if activeSessionId == resolvedSessionId {
            synchronizeActiveMemoryModeWithSession(
                sessionId: resolvedSessionId,
                sessionMode: backendMode
            )
        }
        lastError = nil
    }

    private func handleSessionModePersistFailure(
        sessionId: String,
        attemptedMode: SessionMemoryMode,
        token: UInt64,
        error: Error
    ) {
        guard let pending = pendingSessionModeUpdates[sessionId],
              pending.token == token else {
            return
        }

        pendingSessionModeUpdates.removeValue(forKey: sessionId)
        let rollbackMode = pending.rollbackMode
        lastKnownSessionModes[sessionId] = rollbackMode
        applyLocalMemoryMode(rollbackMode, toSessionId: sessionId)

        let message = "Failed to update memory mode: \(error.localizedDescription)"
        lastError = message
        backendLogs.append(
            "[MEMORY] Failed to persist mode '\(attemptedMode.rawValue)' for session '\(sessionId)': \(error.localizedDescription)"
        )
        if backendLogs.count > 100 {
            backendLogs.removeFirst()
        }
    }

    nonisolated static func shouldApplyRemoteSessionMemoryMode(
        localMode: SessionMemoryMode,
        remoteMode: SessionMemoryMode,
        pendingDesiredMode: SessionMemoryMode?
    ) -> Bool {
        guard localMode != remoteMode else { return false }
        guard let pendingDesiredMode else { return true }
        return pendingDesiredMode == remoteMode
    }

    private func synchronizeActiveMemoryModeWithSession(
        sessionId: String,
        sessionMode: SessionMemoryMode
    ) {
        let pendingDesiredMode = pendingSessionModeUpdates[sessionId]?.desiredMode
        guard Self.shouldApplyRemoteSessionMemoryMode(
            localMode: memoryMode,
            remoteMode: sessionMode,
            pendingDesiredMode: pendingDesiredMode
        ) else {
            return
        }
        memoryMode = sessionMode
    }

    private func applyActiveSession(
        id: String,
        title: String,
        memoryMode: SessionMemoryMode? = nil
    ) {
        activeSessionId = id
        activeSessionTitle = title
        if let memoryMode {
            lastKnownSessionModes[id] = memoryMode
            synchronizeActiveMemoryModeWithSession(sessionId: id, sessionMode: memoryMode)
        }
        flushSessionBootstrapPersistence()
    }

    private func setConversationRows(
        _ rows: [MessageRowModel],
        hasOlder: Bool = false,
        hasNewer: Bool = false,
        oldestTurnIndex: Int? = nil,
        newestTurnIndex: Int? = nil
    ) {
        messageRows = rows
        hasOlderMessages = hasOlder
        hasNewerMessages = hasNewer
        loadedOldestTurnIndex = oldestTurnIndex
        loadedNewestTurnIndex = newestTurnIndex
        updateCachedConversationWindowForActiveSession()
        flushSessionBootstrapPersistence()
    }

    private func resetConversationWindowState() {
        hasOlderMessages = false
        hasNewerMessages = false
        isLoadingOlderMessages = false
        loadedOldestTurnIndex = nil
        loadedNewestTurnIndex = nil
    }

    private func clearConversationRows() {
        messageRows = []
        resetConversationWindowState()
        updateCachedConversationWindowForActiveSession()
        flushSessionBootstrapPersistence()
    }

    private func updateCachedConversationWindowForActiveSession() {
        let sessionId = activeSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else { return }

        let persistedMessages = Self.retainedConversationMessages(
            rows: messageRows,
            previous: cachedConversationWindows[sessionId]?.messages ?? [],
            mode: memoryMode,
            excludedIDs: &nonRetainedMessageIDs
        )

        if persistedMessages.isEmpty {
            cachedConversationWindows.removeValue(forKey: sessionId)
            return
        }

        cachedConversationWindows[sessionId] = PersistedConversationWindow(
            sessionId: sessionId,
            messages: persistedMessages,
            hasOlder: hasOlderMessages,
            hasNewer: hasNewerMessages,
            oldestTurnIndex: loadedOldestTurnIndex,
            newestTurnIndex: loadedNewestTurnIndex,
            updatedAt: Date().timeIntervalSince1970
        )
    }

    static func retainedConversationMessages(
        rows: [MessageRowModel],
        previous: [PersistedConversationMessage],
        mode: SessionMemoryMode,
        excludedIDs: inout Set<UUID>
    ) -> [PersistedConversationMessage] {
        guard mode.keepsConversation else {
            // Freeze the previously retained history; do not copy any new text.
            // Include empty streaming placeholders so later chunks stay private.
            excludedIDs.formUnion(rows.map(\.id))
            return previous
        }
        let priorByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        return rows.compactMap { row in
            if excludedIDs.contains(row.id) {
                return priorByID[row.id]
            }
            if row.isStreaming && row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            return PersistedConversationMessage(from: row)
        }
    }

    static func retainedConversationWindows(
        _ windows: [PersistedConversationWindow],
        sessionIDs: Set<String>
    ) -> [PersistedConversationWindow] {
        windows.filter { sessionIDs.contains($0.sessionId) }
    }

    private func updateCachedStreamingMessageSnapshot(for row: MessageRowModel) {
        let sessionId = activeSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else { return }
        if memoryMode == .off {
            nonRetainedMessageIDs.insert(row.id)
        }
        guard !nonRetainedMessageIDs.contains(row.id) else { return }

        guard var cachedWindow = cachedConversationWindows[sessionId] else {
            updateCachedConversationWindowForActiveSession()
            return
        }

        var messages = cachedWindow.messages
        guard let lastIndex = messages.lastIndex(where: { $0.id == row.id }) else {
            updateCachedConversationWindowForActiveSession()
            return
        }

        let trimmed = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.isStreaming && trimmed.isEmpty {
            messages.remove(at: lastIndex)
        } else {
            messages[lastIndex] = PersistedConversationMessage(from: row)
        }

        if messages.isEmpty {
            cachedConversationWindows.removeValue(forKey: sessionId)
            return
        }

        cachedWindow = PersistedConversationWindow(
            sessionId: cachedWindow.sessionId,
            messages: messages,
            hasOlder: hasOlderMessages,
            hasNewer: hasNewerMessages,
            oldestTurnIndex: loadedOldestTurnIndex,
            newestTurnIndex: loadedNewestTurnIndex,
            updatedAt: Date().timeIntervalSince1970
        )
        cachedConversationWindows[sessionId] = cachedWindow
    }

    private func scheduleSessionBootstrapPersistence() {
        bootstrapPersistDirty = true
        bootstrapPersistTask?.cancel()
        let delay = bootstrapPersistDebounceNanoseconds
        bootstrapPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, self.bootstrapPersistDirty else { return }
            self.flushSessionBootstrapPersistence()
        }
    }

    /// Session 6: a chat switch used to flush three times in one turn (each ending in a main-thread
    /// `UserDefaults` write); one flush at the end of the turn persists the same, newest state.
    private var bootstrapFlushScheduled = false

    private func flushSessionBootstrapPersistence() {
        bootstrapPersistTask?.cancel()
        bootstrapPersistTask = nil
        bootstrapPersistDirty = true
        // Removed chats lose their cached conversation at once (privacy); only the write waits.
        let retained = Self.retainedConversationWindows(
            Array(cachedConversationWindows.values), sessionIDs: Set(sessions.map(\.sessionId)))
        if retained.count != cachedConversationWindows.count {
            cachedConversationWindows = Dictionary(
                retained.map { ($0.sessionId, $0) }, uniquingKeysWith: { _, new in new })
        }
        guard !bootstrapFlushScheduled else { return }
        bootstrapFlushScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.bootstrapFlushScheduled = false
            self.performSessionBootstrapFlush()
        }
    }

    private func performSessionBootstrapFlush() {
        guard bootstrapPersistDirty || !cachedConversationWindows.isEmpty || !sessions.isEmpty else { return }
        bootstrapPersistDirty = false
        let retainedWindows = Self.retainedConversationWindows(
            Array(cachedConversationWindows.values), sessionIDs: Set(sessions.map(\.sessionId))
        )
        cachedConversationWindows = Dictionary(
            retainedWindows.map { ($0.sessionId, $0) }, uniquingKeysWith: { _, new in new }
        )
        let state = PersistedSessionBootstrapState(
            sessions: sessions.map(PersistedSessionSummary.init),
            activeSessionId: activeSessionId,
            activeSessionTitle: activeSessionTitle,
            windows: retainedWindows
                .sorted(by: { $0.updatedAt > $1.updatedAt })
                .prefix(Self.maxPersistedConversationWindows)
                .map { $0 }
        )
        let persistKey = Self.persistedSessionBootstrapStateKey
        bootstrapPersistSequence &+= 1
        let sequence = bootstrapPersistSequence
        Task.detached(priority: .utility) {
            do {
                let data = try JSONEncoder().encode(state)
                await MainActor.run { [weak self] in
                    guard let self, self.bootstrapPersistSequence == sequence else { return }
                    // Check and commit together so an older async snapshot cannot
                    // overwrite a newer privacy-filtered snapshot between actor hops.
                    UserDefaults.standard.set(data, forKey: persistKey)
                }
            } catch {
                DebugLogger.log("session_bootstrap_persist_failed", fields: ["error": error.localizedDescription])
            }
        }
    }

    @discardableResult
    private func restorePersistedSessionBootstrapState() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: Self.persistedSessionBootstrapStateKey) else {
            return false
        }
        do {
            let decoded = try JSONDecoder().decode(PersistedSessionBootstrapState.self, from: data)
            let restoredSessions = decoded.sessions.map { $0.toSessionListItem() }
            if !restoredSessions.isEmpty {
                sessions = restoredSessions.sorted(by: { $0.updatedAt > $1.updatedAt })
            }

            cachedConversationWindows = Dictionary(
                Self.retainedConversationWindows(
                    decoded.windows, sessionIDs: Set(restoredSessions.map(\.sessionId))
                ).map { ($0.sessionId, $0) }, uniquingKeysWith: { _, new in new }
            )

            let restoredActiveSessionId = activeSessionId.isEmpty ? decoded.activeSessionId : activeSessionId
            if !restoredActiveSessionId.isEmpty,
               let restoredSession = sessions.first(where: { $0.sessionId == restoredActiveSessionId }) {
                activeSessionId = restoredSession.sessionId
                activeSessionTitle = restoredSession.title
                synchronizeActiveMemoryModeWithSession(
                    sessionId: restoredSession.sessionId,
                    sessionMode: restoredSession.memoryMode
                )
            } else if !decoded.activeSessionTitle.isEmpty, activeSessionTitle == "New Session" {
                activeSessionTitle = decoded.activeSessionTitle
            }

            if let window = cachedConversationWindows[activeSessionId], !window.messages.isEmpty {
                messageRows = window.messages.map { $0.toRowModel() }
                hasOlderMessages = window.hasOlder
                hasNewerMessages = window.hasNewer
                loadedOldestTurnIndex = window.oldestTurnIndex
                loadedNewestTurnIndex = window.newestTurnIndex
            }
            return !sessions.isEmpty || !messageRows.isEmpty
        } catch {
            DebugLogger.log("session_bootstrap_restore_failed", fields: ["error": error.localizedDescription])
            return false
        }
    }

    private func snapshotMessageRows() -> [Message] {
        messageRows.map { $0.snapshot() }
    }

    private func rebuildConversationRows(
        from snapshot: [Message],
        hasOlder: Bool = false
    ) {
        setConversationRows(snapshot.map { MessageRowModel(message: $0) }, hasOlder: hasOlder)
    }

    private func rowModel(from entry: IPCSessionMessage) -> MessageRowModel {
        let role: MessageRole
        switch entry.role {
        case "user":
            role = .user
        case "assistant":
            role = .assistant
        default:
            role = .system
        }
        return MessageRowModel(
            message: Message(
                id: UUID(uuidString: entry.messageId) ?? UUID(),
                role: role,
                content: entry.content,
                timestamp: Date(timeIntervalSince1970: entry.createdAt)
            ),
            backendMessageId: entry.messageId,
            turnIndex: entry.turnIndex
        )
    }

    #if os(iOS)
    /// Converts a `StoredMessage` from IOSSessionStore to a `MessageRowModel`.
    private func rowModelFromStored(_ stored: StoredMessage) -> MessageRowModel {
        let role: MessageRole
        switch stored.role {
        case "user":
            role = .user
        case "assistant":
            role = .assistant
        default:
            role = .system
        }
        return MessageRowModel(
            message: Message(
                id: UUID(uuidString: stored.messageId) ?? UUID(),
                role: role,
                content: stored.content,
                timestamp: Date(timeIntervalSince1970: stored.createdAt)
            ),
            backendMessageId: stored.messageId,
            turnIndex: stored.turnIndex
        )
    }

    /// Loads messages from local IOSSessionStore for standalone iOS mode.
    /// No `isConnected` gate here — standalone mode never needs the IPC socket.
    private func loadLocalSessionMessages(for sessionId: String) async {
        let loadToken = UUID()
        pendingHistoryLoadToken = loadToken
        isSessionHistoryLoading = true
        streamingText = ""
        streamingMessageId = nil
        streamingMessageIndex = nil
        currentToolCall = nil
        defer {
            if pendingHistoryLoadToken == loadToken {
                isSessionHistoryLoading = false
            }
        }

        let result = await IOSSessionStore.shared.loadMessages(
            sessionId: sessionId,
            limit: initialHistoryPageSize
        )
        guard pendingHistoryLoadToken == loadToken, activeSessionId == sessionId else {
            return
        }
        let rows = result.messages.map(rowModelFromStored(_:))
        let oldestTurn = result.messages.first?.turnIndex
        let newestTurn = result.messages.last?.turnIndex
        setConversationRows(
            rows,
            hasOlder: result.hasMore,
            hasNewer: false,
            oldestTurnIndex: oldestTurn,
            newestTurnIndex: newestTurn
        )
        streamingText = ""
        streamingMessageId = nil
        streamingMessageIndex = nil
        lastError = nil
    }

    /// Converts a `NoteEntry` from IOSNoteStore to the app-level `Note` model.
    private func noteFromEntry(_ entry: NoteEntry) -> Note {
        Note(
            id: entry.noteId,
            title: entry.title,
            content: entry.content,
            workspaceKind: entry.workspaceKind,
            isDefaultTab: entry.isDefaultTab,
            tabOrder: entry.tabOrder,
            isPinned: entry.isPinned,
            source: entry.source,
            createdAt: Date(timeIntervalSince1970: entry.createdAt),
            updatedAt: Date(timeIntervalSince1970: entry.updatedAt)
        )
    }
    #endif

    private func appendRow(_ row: MessageRowModel) {
        messageRows.append(row)
        if let turnIndex = row.turnIndex {
            loadedNewestTurnIndex = max(loadedNewestTurnIndex ?? turnIndex, turnIndex)
            if loadedOldestTurnIndex == nil {
                loadedOldestTurnIndex = turnIndex
            }
        }
        updateCachedConversationWindowForActiveSession()
        scheduleSessionBootstrapPersistence()
    }

    private func trimLiveConversationTailIfNeeded() {
        guard messageRows.count > maxRenderedLiveRows else { return }
        let overflow = messageRows.count - maxRenderedLiveRows
        guard overflow > 0 else { return }
        messageRows.removeFirst(overflow)
        loadedOldestTurnIndex = messageRows.first?.turnIndex
        hasOlderMessages = hasOlderMessages || loadedOldestTurnIndex != nil
        hasNewerMessages = false
        updateCachedConversationWindowForActiveSession()
        scheduleSessionBootstrapPersistence()
    }

    func loadOlderMessages() async {
        guard !isLoadingOlderMessages else { return }
        guard let anchorTurnIndex = loadedOldestTurnIndex else { return }
        guard hasOlderMessages else { return }
        guard streamingMessageId == nil else { return }

        isLoadingOlderMessages = true
        defer { isLoadingOlderMessages = false }

        #if os(iOS)
        if connectionMode == .standalone {
            let result = await IOSSessionStore.shared.loadMessages(
                sessionId: activeSessionId,
                limit: olderHistoryPageSize,
                direction: "older",
                anchorTurnIndex: anchorTurnIndex
            )
            let olderRows = result.messages.map(rowModelFromStored(_:))
            guard !olderRows.isEmpty else {
                hasOlderMessages = result.hasMore
                return
            }
            messageRows.insert(contentsOf: olderRows, at: 0)
            if messageRows.count > maxRenderedLiveRows {
                let overflow = messageRows.count - maxRenderedLiveRows
                messageRows.removeLast(overflow)
                hasNewerMessages = true
            }
            hasOlderMessages = result.hasMore
            loadedOldestTurnIndex = olderRows.first?.turnIndex
            loadedNewestTurnIndex = messageRows.last?.turnIndex
            return
        }
        #endif

        // IPC-backed history pagination requires a live backend connection.
        guard isConnected else { return }

        do {
            let page = try await ipcClient.sessionHistoryPage(
                sessionId: activeSessionId,
                direction: "older",
                anchorTurnIndex: anchorTurnIndex,
                limit: olderHistoryPageSize
            )
            let olderRows = page.messages.map(rowModel(from:))
            guard !olderRows.isEmpty else {
                hasOlderMessages = page.hasOlder
                loadedOldestTurnIndex = page.oldestTurnIndex
                return
            }
            messageRows.insert(contentsOf: olderRows, at: 0)
            if messageRows.count > maxRenderedLiveRows {
                let overflow = messageRows.count - maxRenderedLiveRows
                messageRows.removeLast(overflow)
                hasNewerMessages = true
            }
            hasOlderMessages = page.hasOlder
            loadedOldestTurnIndex = page.oldestTurnIndex
            loadedNewestTurnIndex = messageRows.last?.turnIndex
        } catch {
            let message = "Failed to load older messages: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }

    func restoreLatestMessagesWindow() async {
        guard hasNewerMessages else { return }
        guard !isLoadingOlderMessages else { return }
        guard !activeSessionId.isEmpty else { return }
        guard streamingMessageId == nil else { return }

        #if os(iOS)
        if connectionMode == .standalone {
            // Local store keeps the full history in memory; just reload the
            // most recent window via the local-message loader.
            isLoadingOlderMessages = true
            defer { isLoadingOlderMessages = false }
            await loadLocalSessionMessages(for: activeSessionId)
            return
        }
        #endif

        guard isConnected else { return }
        isLoadingOlderMessages = true
        defer { isLoadingOlderMessages = false }

        do {
            let page = try await ipcClient.sessionHistoryPage(
                sessionId: activeSessionId,
                direction: "latest",
                limit: initialHistoryPageSize
            )
            let rows = page.messages.map(rowModel(from:))
            setConversationRows(
                rows,
                hasOlder: page.hasOlder,
                hasNewer: false,
                oldestTurnIndex: page.oldestTurnIndex,
                newestTurnIndex: page.newestTurnIndex
            )
        } catch {
            let message = "Failed to restore latest messages: \(error.localizedDescription)"
            lastError = message
            status = .error(message: message)
        }
    }
    
    private func queueStreamingUpdate(rowID: UUID, delta: String, fullText: String, isDone: Bool) async {
        guard resolveStreamingRow(expectedID: rowID) != nil else { return }
        await streamingRenderCoordinator.enqueue(
            rowID: rowID,
            delta: delta,
            // Pass the server's full accumulated snapshot on EVERY chunk (not
            // just the final one) so the coordinator applies it as an absolute
            // replace. This makes streaming immune to out-of-order/dropped/
            // duplicated deltas from the upstream async Task hops. (H-8)
            finalText: fullText,
            isDone: isDone
        ) { [weak self] pendingDelta, finalText, shouldFinalize in
            self?.applyStreamingUpdate(
                rowID: rowID,
                delta: pendingDelta,
                finalText: finalText,
                finalize: shouldFinalize
            )
        }
    }

    private func applyStreamingUpdate(
        rowID: UUID,
        delta: String,
        finalText: String?,
        finalize: Bool
    ) {
        guard let row = resolveStreamingRow(expectedID: rowID) else { return }
        if let finalText {
            row.replaceStreamingSnapshot(finalText)
        } else {
            row.appendContent(delta)
        }
        updateCachedStreamingMessageSnapshot(for: row)
        scheduleSessionBootstrapPersistence()
        if finalize {
            finalizeStreamingMessage()
        }
    }
    
    /// Finalizes the streaming message (marks as no longer streaming)
    private func finalizeStreamingMessage(removeIfEmpty: Bool = false) {
        guard let row = resolveStreamingRow() else {
            return
        }
        let completedRowID = row.id
        let coordinator = streamingRenderCoordinator
        defer { Task { await coordinator.discard(rowID: completedRowID) } }

        if removeIfEmpty,
           row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           row.toolCall == nil,
           let index = resolveStreamingMessageIndex() {
            messageRows.remove(at: index)
            streamingMessageId = nil
            streamingMessageIndex = nil
            return
        }

        row.isStreaming = false
        
        // Attach tool call if present
        if let toolCall = currentToolCall {
            row.toolCall = toolCall
        }
        
        streamingMessageId = nil
        streamingMessageIndex = nil
        updateCachedStreamingMessageSnapshot(for: row)
        flushSessionBootstrapPersistence()
    }
    
    /// Handles completion of a response
    private func handleComplete(content: String?) {
        isCancellationInFlight = false
        activePromptExecutionMode = nil
        if let content = content, !content.isEmpty, let row = resolveStreamingRow() {
            row.replaceContent(ToolResultFormatter.normalizeContent(content))
        }
        finalizeStreamingMessage()
        if let toolCall = currentToolCall, toolCall.status.isComplete {
            scheduleToolCallCleanup(after: 2.0)
        } else if currentToolCall != nil {
            scheduleToolCallCleanup(after: 0.9)
        }
        status = .complete
        statusDetail = "Completed"
        finalizeDeferredPromptSideEffects()

        scheduleCompleteReset(after: 2.0)
    }

    private func handleCancellationCompletion() {
        preserveReceivedPartialAnswer()
        isCancellationInFlight = false
        lastError = nil
        requestTimeoutNotice = nil
        pendingDestructiveToolCall = nil
        activeBrowsePolicyNotice = nil
        activePromptExecutionMode = nil
        markCurrentToolCallFailedIfNeeded(message: "Cancelled")
        finalizeStreamingMessage(removeIfEmpty: true)
        scheduleToolCallCleanup(after: 1.2)
        status = .idle
        statusDetail = ""
        finalizeDeferredPromptSideEffects()
        #if os(macOS)
        // A cancelled prompt ends its computer-use approval/session; the
        // backend's approval_resolved is dropped once the request is gone.
        ComputerUseApprovalController.shared.dismissAll()
        #endif
    }

    private func isCancellationMessage(_ message: String) -> Bool {
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.contains("request cancelled by user")
            || normalized.contains("request canceled by user")
    }

    /// A terminal event can arrive before the next render frame. Preserve the
    /// authoritative received snapshot before invalidating the streaming row.
    private func preserveReceivedPartialAnswer() {
        guard let row = resolveStreamingRow(), !ipcClient.streamingText.isEmpty else { return }
        row.replaceContent(ipcClient.streamingText)
    }

    private func resetDisconnectedUIState() {
        pendingHistoryLoadToken = UUID()
        completeResetTask?.cancel()
        completeResetTask = nil
        toolCallCleanupTask?.cancel()
        toolCallCleanupTask = nil
        Task {
            await streamingRenderCoordinator.cancelAll()
        }
        isSessionHistoryLoading = false
        promptSubmission = PromptSubmissionState()
        streamingMessageId = nil
        streamingMessageIndex = nil
        streamingText = ""
        currentToolCall = nil
        activeBrowsePolicyNotice = nil
        pendingDestructiveToolCall = nil
        isCancellationInFlight = false
        activePromptExecutionMode = nil
        requestTimeoutNotice = nil
        notes = []
        if isNotesPanelVisible {
            NotesPanelController.shared.hide()
        }
        isNotesPanelVisible = false
        isNotesLoading = false
        status = .idle
        statusDetail = ""
        pendingSessionModeUpdates.removeAll()
        lastKnownSessionModes.removeAll()
        lastLifecycleSeq = 0
        lastKnownStoreVersion = 0
        isRefreshingSessions = false
        pendingSessionRefreshAllowAutoCreate = false
        lastAutoCreatedSessionAt = nil

        if !restorePersistedSessionBootstrapState() {
            sessions = []
            activeSessionTitle = "Disconnected"
            clearConversationRows()
        }
    }

    private func invalidateInFlightResponseState(resetStatus: Bool) {
        pendingHistoryLoadToken = UUID()
        completeResetTask?.cancel()
        completeResetTask = nil
        toolCallCleanupTask?.cancel()
        toolCallCleanupTask = nil
        Task {
            await streamingRenderCoordinator.cancelAll()
        }
        streamingMessageId = nil
        streamingMessageIndex = nil
        streamingText = ""
        currentToolCall = nil
        activeBrowsePolicyNotice = nil
        pendingDestructiveToolCall = nil
        isCancellationInFlight = false
        activePromptExecutionMode = nil
        promptSubmission = PromptSubmissionState()
        if resetStatus {
            status = .idle
            statusDetail = ""
        }
    }

    /// The call an owner-approval card interrupted, resumed by the decision's update.
    private var toolCallInterruptedByApproval: ToolCall?

    private func handleToolCallUpdate(_ incomingToolCall: ToolCall) {
        if shouldSuppressToolCallCard(incomingToolCall) {
            if currentToolCall?.name == incomingToolCall.name {
                currentToolCall = nil
            }
            return
        }

        toolCallCleanupTask?.cancel()
        toolCallCleanupTask = nil

        var normalizedIncoming = incomingToolCall
        if let result = normalizedIncoming.result, !result.isEmpty {
            normalizedIncoming.result = ToolResultFormatter.normalizeContent(result)
        }

        // One identity per call, across an approval card in the middle (ToolCallContinuity).
        let resolution = ToolCallContinuity.resolve(
            current: currentToolCall, interrupted: toolCallInterruptedByApproval, incoming: normalizedIncoming)
        currentToolCall = resolution.call
        toolCallInterruptedByApproval = resolution.interrupted
        if let row = resolveStreamingRow() {
            let lanes = ToolLaneBoard.apply(row.laneCalls, incoming: normalizedIncoming)
            if lanes != row.laneCalls { row.laneCalls = lanes }
        }

        // Tools whose PENDING card means the backend is blocked on tool.confirm.
        // request_permission is the model's T1+ attestation (answered by the
        // Mac backend, which waits for this prompt). Both keep the alert.
        // Any tool may also ask for owner approval: its PENDING card carries `approval_id`
        // and is answered by the inline chat card (MessageListView), not by this alert.
        if let toolCall = currentToolCall, ApprovalRouting.route(for: toolCall) == .alert {
            pendingDestructiveToolCall = toolCall
        } else {
            pendingDestructiveToolCall = nil
        }

        if let toolCall = currentToolCall, sudoSetupPolicy.shouldPresent(for: toolCall) {
            isSudoSetupSheetPresented = true
        }

        updateBrowsePolicyNotice(from: currentToolCall)

        if let toolCall = currentToolCall, toolCall.status.isComplete {
            if let row = resolveStreamingRow() {
                row.toolCall = toolCall
            }

            // Auto-open notes panel when agent uses note tools successfully
            let noteTools: Set<String> = [
                "take_note",
                "update_note",
                "delete_note",
                "format_note",
                "merge_notes",
                "reorder_notes",
                "generate_quiz",
                "summarize_note",
            ]
            if noteTools.contains(toolCall.name), toolCall.status == .success {
                let teacherModeActive = (activePromptExecutionMode ?? executionMode) == .teacher
                if streamingMessageId != nil {
                    pendingNotesRefreshAfterPrompt = true
                    pendingNotesPanelRevealAfterPrompt =
                        pendingNotesPanelRevealAfterPrompt || teacherModeActive || !isNotesPanelVisible
                } else {
                    loadNotes()
                    if teacherModeActive || !isNotesPanelVisible {
                        NotesPanelController.shared.show()
                        isNotesPanelVisible = true
                    }
                }
            }

            scheduleToolCallCleanup(after: 2.0)
        }
    }

    private func finalizeDeferredPromptSideEffects() {
        if pendingNotesRefreshAfterPrompt {
            pendingNotesRefreshAfterPrompt = false
            loadNotes()
        }
        if pendingNotesPanelRevealAfterPrompt {
            pendingNotesPanelRevealAfterPrompt = false
            NotesPanelController.shared.show()
            isNotesPanelVisible = true
        }
    }

    private func resolveStreamingMessageIndex() -> Int? {
        guard let messageId = streamingMessageId else {
            streamingMessageIndex = nil
            return nil
        }
        if let cachedIndex = streamingMessageIndex,
           messageRows.indices.contains(cachedIndex),
           messageRows[cachedIndex].id == messageId {
            return cachedIndex
        }
        guard let resolvedIndex = messageRows.firstIndex(where: { $0.id == messageId }) else {
            streamingMessageIndex = nil
            return nil
        }
        streamingMessageIndex = resolvedIndex
        return resolvedIndex
    }

    private func resolveStreamingRow(expectedID: UUID? = nil) -> MessageRowModel? {
        guard let index = resolveStreamingMessageIndex() else { return nil }
        let row = messageRows[index]
        if let expectedID, row.id != expectedID {
            return nil
        }
        return row
    }

    private func shouldSuppressToolCallCard(_ toolCall: ToolCall) -> Bool {
        let modeForActivePrompt = activePromptExecutionMode ?? executionMode
        guard modeForActivePrompt == .plan else { return false }
        return false
    }

    private func updateBrowsePolicyNotice(from toolCall: ToolCall?) {
        guard let toolCall, toolCall.name == "browse_web" else {
            if currentToolCall?.name != "browse_web" {
                activeBrowsePolicyNotice = nil
            }
            return
        }

        let preview = (toolCall.result ?? toolCall.error ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preview.isEmpty else {
            activeBrowsePolicyNotice = nil
            return
        }

        let lines = preview
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let profile = lines
            .compactMap { line -> BrowseRestrictionProfile? in
                guard line.lowercased().hasPrefix("browse profile:") else { return nil }
                let value = line
                    .replacingOccurrences(of: "Browse profile:", with: "", options: [.caseInsensitive])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " `"))
                    .lowercased()
                return BrowseRestrictionProfile(rawValue: value)
            }
            .first ?? browseRestrictionProfile

        if let warningLine = lines.first(where: { $0.lowercased().hasPrefix("caution:") }) {
            let warningText = warningLine
                .replacingOccurrences(of: "Caution:", with: "", options: [.caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            activeBrowsePolicyNotice = BrowsePolicyNotice(
                profile: profile,
                message: warningText.isEmpty ? "Browse result returned policy warnings." : warningText,
                hasWarnings: true
            )
            return
        }

        guard profile != .strict else {
            activeBrowsePolicyNotice = nil
            return
        }

        activeBrowsePolicyNotice = BrowsePolicyNotice(
            profile: profile,
            message: "Relaxed \(profile.displayName.lowercased()) browsing rules were used for this result.",
            hasWarnings: false
        )
    }

    private func markCurrentToolCallFailedIfNeeded(message: String) {
        guard var toolCall = currentToolCall else { return }
        guard !toolCall.status.isComplete else { return }
        toolCall.status = .failed
        if toolCall.error == nil || toolCall.error?.isEmpty == true {
            toolCall.error = message
        }
        currentToolCall = toolCall
    }

    private func scheduleToolCallCleanup(after seconds: TimeInterval) {
        toolCallCleanupTask?.cancel()
        guard currentToolCall != nil else { return }
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        toolCallCleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard let self else { return }
            guard let toolCall = self.currentToolCall, toolCall.status.isComplete else {
                self.toolCallCleanupTask = nil
                return
            }
            self.currentToolCall = nil
            self.toolCallCleanupTask = nil
        }
    }

    private func scheduleCompleteReset(after seconds: TimeInterval) {
        completeResetTask?.cancel()
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        completeResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard let self else { return }
            if case .complete = self.status {
                self.status = .idle
                self.statusDetail = ""
            }
            self.completeResetTask = nil
        }
    }

    private func effectiveStatusDetail(for status: AgentStatus, detail: String?) -> String {
        let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseDetail: String
        if !trimmed.isEmpty {
            baseDetail = trimmed
        } else {
            switch status {
            case .idle:
                baseDetail = ""
            case .connecting:
                baseDetail = "Connecting to backend..."
            case .thinking:
                baseDetail = "Analyzing your request..."
            case .planning:
                baseDetail = "Building your plan..."
            case .planReady:
                baseDetail = "Plan is ready for review."
            case .awaitingApproval:
                baseDetail = "Waiting for confirmation."
            case .executingPlan:
                baseDetail = "Executing approved steps..."
            case .callingTool(let toolName):
                baseDetail = "Using \(toolName)"
            case .capturingScreen:
                baseDetail = "Reading screen contents..."
            case .streaming:
                baseDetail = "Writing the response..."
            case .error(let message):
                baseDetail = message
            case .complete:
                baseDetail = "Completed"
            }
        }

        let shouldAnnotateDeepThink: Bool
        switch status {
        case .thinking, .planning, .awaitingApproval, .executingPlan, .callingTool, .capturingScreen, .streaming:
            shouldAnnotateDeepThink = deepThinkEnabled
        default:
            shouldAnnotateDeepThink = false
        }

        guard shouldAnnotateDeepThink else {
            return baseDetail
        }
        if baseDetail.lowercased().contains("deep think") {
            return baseDetail
        }
        if baseDetail.isEmpty {
            return "Deep Think active"
        }
        return "Deep Think active | \(baseDetail)"
    }

    private static func loadSelectedModel() -> String {
        let stored = UserDefaults.standard.string(forKey: selectedModelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stored.isEmpty {
            return stored
        }
        return ""
    }

    private static func loadMemoryMode() -> SessionMemoryMode {
        if let rawValue = UserDefaults.standard.string(forKey: memoryModeKey),
           let mode = SessionMemoryMode(rawValue: rawValue) {
            return mode
        }
        let fallback: SessionMemoryMode = .on
        UserDefaults.standard.set(fallback.rawValue, forKey: memoryModeKey)
        return fallback
    }

    private static func loadResponseVerbosity() -> ResponseVerbosity {
        if let rawValue = UserDefaults.standard.string(forKey: responseVerbosityKey),
           let verbosity = ResponseVerbosity(rawValue: rawValue) {
            return verbosity
        }
        let fallback: ResponseVerbosity = .medium
        UserDefaults.standard.set(fallback.rawValue, forKey: responseVerbosityKey)
        return fallback
    }

    private static func loadDeepThinkEnabled() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: deepThinkKey) != nil {
            return defaults.bool(forKey: deepThinkKey)
        }
        let fallback = false
        defaults.set(fallback, forKey: deepThinkKey)
        return fallback
    }

    private static func loadResponsePresentationStyle() -> ResponsePresentationStyle {
        if let rawValue = UserDefaults.standard.string(forKey: responsePresentationStyleKey),
           let style = ResponsePresentationStyle(rawValue: rawValue) {
            return style
        }
        let fallback: ResponsePresentationStyle = .readablePro
        UserDefaults.standard.set(fallback.rawValue, forKey: responsePresentationStyleKey)
        return fallback
    }

    private static func loadReadableProHighContrastEnabled() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: readableProHighContrastKey) != nil {
            return defaults.bool(forKey: readableProHighContrastKey)
        }
        let fallback = true
        defaults.set(fallback, forKey: readableProHighContrastKey)
        return fallback
    }

    private static func loadStreamingAnimationStyle() -> StreamingAnimationStyle {
        if let rawValue = UserDefaults.standard.string(forKey: streamingAnimationStyleKey),
           let style = StreamingAnimationStyle(rawValue: rawValue) {
            return style
        }
        let fallback: StreamingAnimationStyle = .waveReveal
        UserDefaults.standard.set(fallback.rawValue, forKey: streamingAnimationStyleKey)
        return fallback
    }

    private static func loadBrowseRestrictionProfile() -> BrowseRestrictionProfile {
        if let rawValue = UserDefaults.standard.string(forKey: browseRestrictionProfileKey),
           let profile = BrowseRestrictionProfile(rawValue: rawValue) {
            return profile
        }
        let fallback: BrowseRestrictionProfile = .standard
        UserDefaults.standard.set(fallback.rawValue, forKey: browseRestrictionProfileKey)
        return fallback
    }


    private static func loadExecutionMode() -> ExecutionMode {
        if let rawValue = UserDefaults.standard.string(forKey: executionModeKey),
           let mode = ExecutionMode(rawValue: rawValue) {
            return mode
        }
        let fallback: ExecutionMode = .direct
        UserDefaults.standard.set(fallback.rawValue, forKey: executionModeKey)
        return fallback
    }

    nonisolated static func normalizeDroppedFilePaths(urls: [URL]) -> [String] {
        var normalized: [String] = []
        var seen = Set<String>()
        for url in urls {
            let resolved: URL
            if url.isFileURL {
                resolved = url.standardizedFileURL
            } else if let converted = URL(string: url.absoluteString), converted.isFileURL {
                resolved = converted.standardizedFileURL
            } else {
                continue
            }

            let path = resolved.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            normalized.append(path)
        }
        return normalized
    }

    private static func loadActiveSessionId() -> String {
        UserDefaults.standard.string(forKey: activeSessionIdKey) ?? ""
    }

    private var isStartupPhaseInProgress: Bool {
        switch startupPhase {
        case .initializing, .startingBackend, .connectingToBackend, .performingHealthCheck,
             .loadingDiagnostics, .loadingModels, .loadingSessions:
            return true
        case .ready, .failed:
            return false
        }
    }

    private static func reconnectDelayNanoseconds(forAttempt attempt: Int) -> UInt64 {
        let cappedAttempt = max(1, min(attempt, 5))
        let seconds = min(pow(2.0, Double(cappedAttempt - 1)), 8.0)
        return UInt64(seconds * 1_000_000_000)
    }

    static func persistEnvironmentAPIKeyIfNeeded(
        environment: [String: String],
        defaults: UserDefaults = .standard
    ) {
        let stored = defaults.string(forKey: "gemini_api_key")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard stored.isEmpty else { return }
        let candidates = [environment["GOOGLE_API_KEY"], environment["GEMINI_API_KEY"]]
        if let key = candidates.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            defaults.set(key, forKey: "gemini_api_key")
        }
    }

    private static func loadBoolSetting(key: String, defaultValue: Bool) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    private func shouldRecoverByRestartingBackend(after error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        if lower.contains("method not found: session.list") {
            return true
        }
        if lower.contains("method not found") && lower.contains("session") {
            return true
        }
        if lower.contains("no such table: sessions") {
            return true
        }
        if lower.contains("no such table: semantic_index") {
            return true
        }
        if lower.contains("no such table: messages") {
            return true
        }
        if lower.contains("no such table: summaries") {
            return true
        }
        return false
    }

    private func restartManagedBackendForRecovery() async {
        // Always terminate our managed launcher state before restart.
        backendLauncher.terminate()
        backendStartedByApp = false
        await startBackend()
    }
}

// MARK: - Preview Helpers

#if DEBUG
extension AppState {
    /// Creates mock state for previews
    static var preview: AppState {
        let state = AppState.shared
        state.rebuildConversationRows(from: [
            Message.user("Find all Python files in Documents"),
            Message.assistant("I found 15 Python files in your Documents folder:\n• main.py\n• config.py\n• utils.py")
        ])
        state.status = .idle
        state.isConnected = true
        state.startupPhase = .ready
        return state
    }
    
    /// Creates mock state showing streaming
    static var previewStreaming: AppState {
        let state = AppState.shared
        state.rebuildConversationRows(from: [
            Message.user("Find all Python files"),
            Message(role: .assistant, content: "Searching...", isStreaming: true)
        ])
        state.status = .streaming
        state.isConnected = true
        state.startupPhase = .ready
        return state
    }
    
    /// Creates mock state with tool call
    static var previewWithToolCall: AppState {
        let state = AppState.shared
        state.rebuildConversationRows(from: [
            Message.user("Search for Python files")
        ])
        state.currentToolCall = ToolCall(
            name: "files",
            arguments: [
                "query": .string("Python files"),
                "action": .string("find"),
                "folder_hint": .string("Documents")
            ],
            status: .executing
        )
        state.status = .callingTool(toolName: "files")
        state.isConnected = true
        state.startupPhase = .ready
        return state
    }
    
    /// Creates mock state showing startup
    static var previewStartup: AppState {
        let state = AppState.shared
        state.startupPhase = .startingBackend
        return state
    }
}
#endif

// MARK: - Session 6: parallel chats (appended)

/// A chat the owner switched away from while it was answering: its rows as they were on
/// screen and the in-flight state the live handlers need to carry on with it. What the prompt
/// receives meanwhile waits in `IPCClient`'s track and is replayed when the chat opens again.
struct ParkedChat {
    let requestId: String
    let rows: [MessageRowModel]
    let hasOlder: Bool
    let hasNewer: Bool
    let oldestTurnIndex: Int?
    let newestTurnIndex: Int?
    let streamingMessageId: UUID?
    let streamingText: String
    let executionMode: ExecutionMode?
    let currentToolCall: ToolCall?
    let interruptedToolCall: ToolCall?
    let pendingDestructiveToolCall: ToolCall?
    let browsePolicyNotice: BrowsePolicyNotice?
    let status: AgentStatus
    let statusDetail: String
    let lastResultUsage: ResultUsage?
    let runEventMapper: RunEventMapper?
}

extension AppState {
    /// Leaving the chat on screen while it answers: keep it running and remember it.
    func parkVisibleChatIfAnswering() {
        let sessionId = activeSessionId
        guard !sessionId.isEmpty, let requestId = ipcClient.currentRequestId,
              ipcClient.prompts[requestId]?.isInFlight == true else { return }
        // A terminal event can be queued for the next frame; keep what was received.
        preserveReceivedPartialAnswer()
        parkedChats[sessionId] = ParkedChat(
            requestId: requestId, rows: messageRows, hasOlder: hasOlderMessages,
            hasNewer: hasNewerMessages, oldestTurnIndex: loadedOldestTurnIndex,
            newestTurnIndex: loadedNewestTurnIndex, streamingMessageId: streamingMessageId,
            streamingText: streamingText, executionMode: activePromptExecutionMode,
            currentToolCall: currentToolCall, interruptedToolCall: toolCallInterruptedByApproval,
            pendingDestructiveToolCall: pendingDestructiveToolCall,
            browsePolicyNotice: activeBrowsePolicyNotice, status: status, statusDetail: statusDetail,
            lastResultUsage: ChatState.shared.lastResultUsage,
            runEventMapper: runEventStream?.swapMapper(RunEventMapper()))
        TimelineRunRecorder.shared.park(streamingMessageId)  // its run stays open, not ended
        ipcClient.focus(requestId: nil)
        UsageMeterStore.shared.foregroundRequestID = nil
    }

    /// Opening a chat that was answering off screen: put it back exactly as it was left, then
    /// replay what it received meanwhile through the live handlers. False: nothing parked.
    func restoreParkedChat(_ sessionId: String) -> Bool {
        guard let parked = parkedChats.removeValue(forKey: sessionId) else { return false }
        TimelineRunRecorder.shared.resume(parked.streamingMessageId)
        setConversationRows(parked.rows, hasOlder: parked.hasOlder, hasNewer: parked.hasNewer,
                            oldestTurnIndex: parked.oldestTurnIndex, newestTurnIndex: parked.newestTurnIndex)
        streamingMessageId = parked.streamingMessageId
        streamingMessageIndex = nil
        streamingText = parked.streamingText
        activePromptExecutionMode = parked.executionMode
        currentToolCall = parked.currentToolCall
        toolCallInterruptedByApproval = parked.interruptedToolCall
        pendingDestructiveToolCall = parked.pendingDestructiveToolCall
        activeBrowsePolicyNotice = parked.browsePolicyNotice
        status = parked.status
        statusDetail = parked.statusDetail
        ChatState.shared.lastResultUsage = parked.lastResultUsage
        if let mapper = parked.runEventMapper { _ = runEventStream?.swapMapper(mapper) }
        guard ipcClient.prompts[parked.requestId] != nil else {
            // The connection dropped while it was off screen: keep every word it received.
            finalizeStreamingMessage(removeIfEmpty: true)
            activePromptExecutionMode = nil
            currentToolCall = nil
            pendingDestructiveToolCall = nil
            status = .idle
            statusDetail = ""
            return true
        }
        UsageMeterStore.shared.foregroundRequestID = parked.requestId
        ipcClient.focus(requestId: parked.requestId)
        return true
    }

    /// A deleted chat: stop its prompt if it still runs, and forget it.
    func discardParkedChat(_ sessionId: String) {
        ParallelChats.shared.forget(sessionId)
        guard let parked = parkedChats.removeValue(forKey: sessionId) else { return }
        if ipcClient.prompts[parked.requestId]?.isInFlight == true {
            Task { await ipcClient.cancel(requestId: parked.requestId) }
            TimelineRunRecorder.shared.endParked(parked.streamingMessageId, outcome: .stoppedByYou, usage: nil)
        }
        ipcClient.forget(parked.requestId)
        ChatPause.shared.promptEnded(parked.requestId)
    }

    /// Stop a chat's answer from the sidebar, on screen or not (parallel chats).
    func stopChat(_ sessionId: String) async {
        if sessionId == activeSessionId {
            await ipcClient.cancel()
        } else if let parked = parkedChats[sessionId] {
            await ipcClient.cancel(requestId: parked.requestId)
        }
    }

    /// The chat on screen ended its prompt.
    func foregroundPromptEnded() {
        UsageMeterStore.shared.foregroundRequestID = nil
        guard !activeSessionId.isEmpty else { return }
        ParallelChats.shared.foregroundEnded(activeSessionId)
    }

    /// The chat on screen's usage total (its header), from the usage ledger.
    func refreshChatUsage(_ sessionId: String) {
        guard !sessionId.isEmpty, supportsBackendFeature("usage.live") else { return }
        let client = UsageClient(transport: ipcClient)
        Task { @MainActor in
            let mark = UsageMeterStore.shared.chatMark(sessionId)   // Session 7: drop a late reply
            guard let reply = try? await client.chatUsage(sessionID: sessionId) else { return }
            UsageMeterStore.shared.setChatTotal(sessionId, reply.total, helpers: reply.helpers,
                                                helperCount: reply.helperCount, since: mark)
        }
    }

    /// An event of a chat off screen: its dot, and a notification when it ends or needs you.
    /// When its prompt ends, its run in the timeline ends with it.
    func handleBackgroundPrompt(requestId: String, sessionId: String?, event: BackgroundPromptEvent) {
        ParallelChats.shared.receive(sessionId, event)
        guard case .finished(let terminal) = event, let sessionId,
              let parked = parkedChats[sessionId], parked.requestId == requestId else { return }
        let outcome: TimelineRunOutcome
        switch terminal {
        case .completed: outcome = .finished
        case .cancelled: outcome = .stoppedByYou
        case .failed(let message, _, _): outcome = .failed(message: message, connectionLost: !ipcClient.isConnected)
        }
        TimelineRunRecorder.shared.endParked(parked.streamingMessageId, outcome: outcome,
                                             usage: ipcClient.prompts[requestId]?.usage)
    }

    /// Pause after this step, per chat (Session 1's `ChatPause`): a prompt's pause ends only
    /// when that prompt does, and its notes go into its own chat's timeline, never another's.
    func installChatPause(_ pause: ChatPause = .shared) {
        ipcClient.onPromptEnded = { [weak pause] requestId in pause?.promptEnded(requestId) }
        pause.isInFlight = { [weak self] requestId in self?.ipcClient.prompts[requestId]?.isInFlight == true }
        pause.place = { [weak self] requestId in
            guard let self else { return .nowhere }
            if requestId == self.ipcClient.currentRequestId { return .live }
            let parked = self.parkedChats.values.first { $0.requestId == requestId }
            return parked?.streamingMessageId.map { .row($0) } ?? .nowhere
        }
    }

    /// Typing warms the provider connection (`model.warm`), when the backend offers it.
    func installModelWarmup(_ warmup: ModelWarmup = .shared, prep: SpeculativePrep = .shared) {
        warmup.send = { [weak self] in
            guard let self, self.supportsBackendFeature("model.warm") else { return }
            _ = try? await self.ipcClient.sendRunRPC(method: "model.warm", params: [:])
        }
        // Recall prepared while the owner types (their Privacy setting decides; on by default).
        prep.sessionID = { [weak self] in self?.activeSessionId ?? "" }
        prep.send = { [weak self] text, sessionID in
            guard let self, self.supportsBackendFeature("prompt.prepare") else { return }
            _ = try? await self.ipcClient.sendRunRPC(
                method: "prompt.prepare",
                params: ["text": AnyCodable(text), "session_id": AnyCodable(sessionID)])
        }
    }

    /// Notifications for chats off screen, titled with the owner's own chat title.
    func installChatNotifications(_ notifier: ChatNotifier) {
        ParallelChats.shared.notify = { [weak self] notice in
            let title = self?.sessions.first { $0.sessionId == notice.sessionId }?.title ?? ""
            Task { await notifier.notify(notice, chatTitle: title) }
        }
    }
}

// MARK: - Session 4 workspace window (appended)

extension AppState {
    /// Mission control's wire (`spend.*`, `mission.*`) for the workspace window's spend chip.
    var missionTransport: any MissionTransport { ipcClient }
    /// Session 5's `access.*` for the workspace pill.
    var accessTransport: any AccessModesTransport { ipcClient }
}
