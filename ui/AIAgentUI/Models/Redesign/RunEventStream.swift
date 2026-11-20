//
//  RunEventStream.swift
//  AIAgentUI
//
//  Adapter from what `agent_host` sends today (JSON-RPC `status` / `stream` / `tool_call` /
//  `result` / `error`) to `RunEvent`.
//
//  - `AgentHostMessage` mirrors the payloads `MessageDispatcher` already hands to its
//    handlers, so nothing in `IPCClient`, `StreamingParser` or `AppState` changes.
//  - `RunEventMapper` is a pure, deterministic mapping (value type; its only state is
//    which steps and approval cards it has already seen).
//  - `RunEventStream` wraps the mapper behind an `AsyncStream<RunEvent>`. T13 attaches it;
//    the hook it needs in shared code is spelled out in handoff/requests/T01.md.
//
//  Honesty rules: no fake counts (a `result` maps to `.runCompleted`, never to a made-up
//  receipt), no deadline unless the host sends one, and a missing risk / owner-auth flag
//  reads as the strictest value (as `ToolCall`'s accessors already do).
//

import Foundation

// MARK: - Input

/// One backend message, in the shape `MessageDispatcher` already produces.
enum AgentHostMessage: Sendable, Equatable {
    /// `status` (thinking, calling_tool, plan_ready, error, …).
    case status(AgentStatus)
    /// `stream` text delta.
    case stream(delta: String, done: Bool)
    /// `tool_call` (pending / executing / success / failed, including approval cards).
    case toolCall(ToolCall)
    /// Successful `result`.
    case result(content: String?)
    /// `error`, or a `result` carrying an error.
    case failure(message: String)
}

extension AgentHostMessage {
    /// Pure conversion from an already-parsed IPC message. `system` messages (lifecycle,
    /// shell, computer use) have their own routers and map to nil.
    init?(_ parsed: IPCParsedMessage) {
        switch parsed {
        case .status(let response):
            self = .status(response.toAgentStatus())
        case .stream(let response):
            self = .stream(delta: response.delta, done: response.done)
        case .toolCall(let response):
            do {
                self = .toolCall(try response.toToolCall())
            } catch {
                self = .failure(message: error.localizedDescription)
            }
        case .result(let response):
            if let error = response.error {
                self = .failure(message: error.message)
            } else {
                self = .result(content: response.result?.content)
            }
        case .error(let response):
            self = .failure(message: response.error?.message ?? "Unknown error")
        case .system, .thought:
            return nil
        }
    }
}

// MARK: - Mapper

struct RunEventMapper: Sendable {
    private var steps: [String: StepNode] = [:]       // canonical tool-call key → step
    private var nextIndex = 1
    private var seenApprovals: Set<String> = []

    init() {}

    /// Maps one backend message to zero or more run events. `now` stamps step start
    /// times and durations; pass a fixed date in tests.
    mutating func map(_ message: AgentHostMessage, now: Date = Date()) -> [RunEvent] {
        switch message {
        case .status(let status):
            return Self.events(for: status)

        case .stream(let delta, let done):
            if delta.isEmpty && !done { return [] }
            return [.assistantText(delta: delta, isDone: done)]

        case .toolCall(let call):
            if call.status == .pending, call.isApprovalRequest {
                guard let request = Self.approvalRequest(from: call),
                      seenApprovals.insert(request.id).inserted else { return [] }
                return [.needsApproval(request)]
            }
            return stepEvents(for: call, now: now)

        case .result:
            return [.runCompleted]

        case .failure(let message):
            return [.error(message)]
        }
    }

    // MARK: Status

    static func events(for status: AgentStatus) -> [RunEvent] {
        switch status {
        case .planReady(let detail):
            guard let planID = planID(fromPlanReadyDetail: detail) else { return [] }
            return [.planProposed(planID: planID)]
        case .error(let message):
            return [.error(message)]
        default:
            return []
        }
    }

    /// The orchestrator sends `detail = "Plan ready: <plan_id>"` (orchestrator.py, plan mode).
    static func planID(fromPlanReadyDetail detail: String) -> String? {
        let prefix = "Plan ready:"
        guard detail.hasPrefix(prefix) else { return nil }
        let id = detail.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? nil : id
    }

    // MARK: Steps

    private mutating func stepEvents(for call: ToolCall, now: Date) -> [RunEvent] {
        let key = Self.canonicalKey(for: call)
        let status = Self.stepStatus(for: call.status)
        var events: [RunEvent] = []

        if var step = steps[key], !Self.isTerminal(step.status) {
            step.status = status
            if Self.isTerminal(status), let started = step.startedAt {
                step.duration = max(0, now.timeIntervalSince(started))
            }
            if status == .fail, let error = call.error, !error.isEmpty { step.meta = error }
            steps[key] = step
            events.append(.stepUpdated(step))
            events.append(contentsOf: Self.output(of: call, stepID: step.id))
        } else {
            let index = nextIndex
            nextIndex += 1
            var step = StepNode(
                id: "step-\(index)",
                index: index,
                title: Self.stepTitle(for: call),
                meta: "",
                status: status,
                startedAt: now,
                duration: Self.isTerminal(status) ? 0 : nil,
                toolCall: StepToolCall(tool: Self.tool(forBackendName: call.name),
                                       name: call.name,
                                       arguments: call.arguments.mapValues(Self.plainText)),
                isUserCorrection: false
            )
            if status == .fail, let error = call.error, !error.isEmpty { step.meta = error }
            steps[key] = step
            events.append(.stepStarted(step))
            events.append(contentsOf: Self.output(of: call, stepID: step.id))
        }
        return events
    }

    private static func output(of call: ToolCall, stepID: String) -> [RunEvent] {
        guard call.status.isComplete, let result = call.result, !result.isEmpty else { return [] }
        return [.toolOutput(stepID: stepID, chunk: result)]
    }

    static func stepStatus(for status: ToolCallStatus) -> StepStatus {
        switch status {
        case .pending: return .pending
        case .executing: return .running
        case .success: return .ok
        case .failed: return .fail
        }
    }

    private static func isTerminal(_ status: StepStatus) -> Bool {
        switch status {
        case .pending, .running, .waiting: return false
        case .ok, .warn, .fail, .stopped, .denied, .notRun, .undone: return true
        }
    }

    /// "Files · propose" — the tool's display name plus its `action`, if any.
    static func stepTitle(for call: ToolCall) -> String {
        let name = displayName(forBackendTool: call.name)
        if case .string(let action)? = call.arguments["action"], !action.isEmpty {
            return "\(name) · \(action)"
        }
        return name
    }

    // MARK: Approval cards

    /// Maps a PENDING `tool_call` carrying `approval_id` to the card's request. Fields the
    /// backend doesn't send (sentence, target, what happens, why, asked by) are empty, and
    /// undo reads as `.cantUndo("")`: the card never promises an undo the host didn't state.
    static func approvalRequest(from call: ToolCall) -> ApprovalRequest? {
        guard let id = call.approvalId else { return nil }
        let risk = Risk(rawValue: call.approvalRisk.rawValue) ?? .high
        return ApprovalRequest(
            id: id,
            risk: risk,
            tool: displayName(forBackendTool: call.name),
            icon: iconKey(forBackendTool: call.name),
            title: call.approvalTitle,
            sentence: "",
            verbatim: call.approvalDetail,
            target: "",
            whatHappens: "",
            undo: .cantUndo(""),
            permission: call.approvalReasons.joined(separator: " · "),
            why: "",
            askedBy: "",
            deadline: deadline(from: call.arguments["expires_at_ms"]),
            offersAlways: call.approvalOffersAlways,
            requiresOwnerAuth: call.approvalRequiresOwnerAuth
        )
    }

    /// `expires_at_ms` (BACKEND.md R1) when the host sends it; nil otherwise.
    static func deadline(from value: ArgumentValue?) -> Date? {
        switch value {
        case .int(let ms)? where ms > 0: return Date(timeIntervalSince1970: Double(ms) / 1000)
        case .double(let ms)? where ms.isFinite && ms > 0: return Date(timeIntervalSince1970: ms / 1000)
        default: return nil
        }
    }

    static func hostApprovalDecision(_ value: String) -> ApprovalDecision? {
        switch value {
        case "once": return .allowOnce
        case "always": return .alwaysAllow
        case "deny", "disconnected", "undelivered": return .deny
        case "timedOut": return .timedOut
        default: return nil
        }
    }

    // MARK: Tool names

    static func tool(forBackendName name: String) -> Tool {
        switch name {
        case "files", "file_ops", "apply_ops": return .files
        case "shell", "run_shell": return .shell
        case "computer", "computer_use": return .computerUse
        case "notes", "create_note", "update_note": return .notes
        case "browse_web", "web_search", "web": return .web
        default: return .system
        }
    }

    static func displayName(forBackendTool name: String) -> String {
        switch tool(forBackendName: name) {
        case .files: return "Files"
        case .shell: return "Shell"
        case .computerUse: return "Computer Use"
        case .notes: return "Notes"
        case .web: return "Web"
        case .system:
            let words = name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return words.isEmpty ? name : words.joined(separator: " ")
        }
    }

    /// Prototype icon key (foundations/icons.md).
    static func iconKey(forBackendTool name: String) -> String {
        switch tool(forBackendName: name) {
        case .files: return "folder"
        case .shell: return "terminal"
        case .computerUse: return "pointer"
        case .notes: return "note"
        case .web: return "globe"
        case .system: return "shield"
        }
    }

    // MARK: Keys and text

    /// Same identity `ToolCall.merged(with:)` uses: name plus exact arguments.
    static func canonicalKey(for call: ToolCall) -> String {
        call.name + "|" + canonical(.dictionary(call.arguments))
    }

    private static func canonical(_ value: ArgumentValue) -> String {
        switch value {
        case .dictionary(let dict):
            let body = dict.keys.sorted().map { "\($0.debugDescription):\(canonical(dict[$0] ?? .null))" }
            return "{" + body.joined(separator: ",") + "}"
        case .array(let items):
            return "[" + items.map(canonical).joined(separator: ",") + "]"
        default:
            return value.displayValue
        }
    }

    /// Strings stay verbatim; everything else uses the existing display form.
    static func plainText(_ value: ArgumentValue) -> String {
        if case .string(let text) = value { return text }
        return value.displayValue
    }
}

// MARK: - Stream

/// `AsyncStream<RunEvent>` fed from backend messages. Single consumer.
@MainActor
final class RunEventStream {
    let events: AsyncStream<RunEvent>
    private let continuation: AsyncStream<RunEvent>.Continuation
    private var mapper = RunEventMapper()
    private let clock: @MainActor () -> Date

    init(clock: @escaping @MainActor () -> Date = { Date() }) {
        (events, continuation) = AsyncStream.makeStream(of: RunEvent.self, bufferingPolicy: .unbounded)
        self.clock = clock
    }

    /// Feed one backend message (what `MessageDispatcher` handed to `AppState`).
    func ingest(_ message: AgentHostMessage) {
        for event in mapper.map(message, now: clock()) {
            continuation.yield(event)
        }
    }

    /// Convenience for an already-parsed IPC message; `system` messages are ignored.
    func ingest(_ parsed: IPCParsedMessage) {
        guard let message = AgentHostMessage(parsed) else { return }
        ingest(message)
    }

    /// Session 6 (parallel chats): each chat's prompt keeps its own mapper state. Switching
    /// chats swaps it out and back, so one chat's steps never land in another's receipt.
    func swapMapper(_ next: RunEventMapper) -> RunEventMapper {
        defer { mapper = next }
        return mapper
    }

    /// The host sends nothing when a card is answered, so whoever sent `tool.confirm`
    /// reports the owner's answer here. Never call this with `.timedOut` from the UI.
    /// An event the app builds itself from backend data (the receipt `task.receipt` returned).
    func yield(_ event: RunEvent) {
        continuation.yield(event)
    }

    func approvalAnswered(id: String, decision: ApprovalDecision) {
        continuation.yield(.approvalAnswered(id, decision))
    }

    /// Ends the stream (the run's view went away).
    func finish() {
        continuation.finish()
    }

    deinit {
        continuation.finish()
    }
}
