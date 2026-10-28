#if os(macOS)
import Foundation
import Network
@testable import AIAgentApp

/// An in-process fake of the Python backend for the shell protocol
/// (docs/shell-protocol.md): a real WebSocket server on 127.0.0.1 (ephemeral
/// port) that a real `IPCClient` connects to. It answers `auth.hello` and
/// `device.register`, acknowledges every other request with `"ok"` like the
/// backend's `ShellIPCHandlers._ack`, records what the app sent, and pushes
/// `shell.run` / `shell.stop` / `shell.end` system events the way
/// `SystemMessage.lifecycle_event` frames them.
final class FakeShellBackend: @unchecked Sendable {
    struct Request {
        let method: String
        let params: [String: Any]
    }

    /// Copy of `IPCClient.requiredBackendFeatures` (the client refuses a
    /// backend that lacks one).
    static let features = [
        "prompt", "cancel", "device.register", "tool.confirm", "screen.capture_response", "ping",
        "session.create", "session.list", "session.history", "session.history_page", "models.list",
        "session.set_mode", "session.rename", "session.delete", "session.delete_many", "memory.list",
        "memory.delete", "notes.list", "notes.create", "notes.update", "notes.delete", "notes.get_image",
        "notes.list_versions", "system.session_events", "system.notes_events", "system.memory_events",
        "shell.output", "shell.done", "shell.stop", "shell.jobs",
        "shell.install_protection.v1",
    ]

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-shell-backend")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var requests: [Request] = []
    /// Tests waiting for a run's `shell.done` (`awaitDone`), resumed from `queue`.
    private var doneWaiters: [String: [(id: UUID, resume: CheckedContinuation<Bool, Never>)]] = [:]
    private var eventCounter = 0
    private let backendFeatures: [String]
    /// Optional wire replies for IPC compatibility tests. The fake supplies the
    /// real request id, so replies exercise the client's pending-RPC path.
    private let rpcResponses: [String: [String: Any]]
    private let ignoredMethods: Set<String>
    private(set) var port: UInt16 = 0

    init(features: [String] = FakeShellBackend.features,
         rpcResponses: [String: [String: Any]] = [:],
         ignoredMethods: Set<String> = []) throws {
        backendFeatures = features
        self.rpcResponses = rpcResponses
        self.ignoredMethods = ignoredMethods
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Starts listening; returns the `ws://` URL.
    func start() async throws -> String {
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { cont.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.port = port
        return "ws://127.0.0.1:\(port)"
    }

    func stop() {
        lock.withLock { connections }.forEach { $0.cancel() }
        listener.cancel()
        let waiting = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            defer { doneWaiters.removeAll() }
            return doneWaiters.values.flatMap { $0.map { $0.resume } }
        }
        waiting.forEach { $0.resume(returning: false) }
    }

    /// Drops every client connection (the app sees the backend go away).
    func dropConnections() {
        let all = lock.withLock { () -> [NWConnection] in
            defer { connections.removeAll() }
            return connections
        }
        all.forEach { $0.cancel() }
    }

    // MARK: What the app sent

    var allRequests: [Request] { lock.withLock { requests } }

    func requests(_ method: String) -> [Request] { allRequests.filter { $0.method == method } }

    func outputs(runId: String) -> [Request] {
        requests("shell.output").filter { $0.params["run_id"] as? String == runId }
    }

    func dones(runId: String) -> [Request] {
        requests("shell.done").filter { $0.params["run_id"] as? String == runId }
    }

    /// An explicit gate on a run's first `shell.done`: true as soon as this fake receives it
    /// (resumed from the fake's own queue, so no poll has to win a turn on a busy main actor),
    /// false after `seconds` or when the fake stops.
    func awaitDone(runId: String, within seconds: Double) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let arrived = lock.withLock { () -> Bool in
                if requests.contains(where: { $0.method == "shell.done" && $0.params["run_id"] as? String == runId }) {
                    return true
                }
                doneWaiters[runId, default: []].append((id, continuation))
                return false
            }
            if arrived {
                continuation.resume(returning: true)
                return
            }
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                let expired = self.lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    guard let index = self.doneWaiters[runId]?.firstIndex(where: { $0.id == id }) else { return nil }
                    return self.doneWaiters[runId]?.remove(at: index).resume
                }
                expired?.resume(returning: false)
            }
        }
    }

    func streamedText(runId: String) -> String {
        outputs(runId: runId).compactMap { $0.params["text"] as? String }.joined()
    }

    // MARK: Backend → app events

    /// Sends `shell.<action>` as a system lifecycle event (Ruling 45 envelope).
    func sendShell(_ action: String, _ payload: [String: Any], requestId: String = "prompt-1") {
        let message: [String: Any] = [
            "jsonrpc": "2.0", "id": requestId, "type": "system",
            "system": ["event": "lifecycle", "domain": "shell", "action": action, "payload": payload],
        ]
        send(message)
    }

    // MARK: Plumbing

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle(data, on: connection) }
            if error == nil { self.receive(on: connection) }
        }
    }

    private func handle(_ data: Data, on connection: NWConnection) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String, let method = object["method"] as? String else { return }
        let params = object["params"] as? [String: Any] ?? [:]
        let doneFor = method == "shell.done" ? params["run_id"] as? String : nil
        let waiting = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            requests.append(Request(method: method, params: params))
            guard let doneFor else { return [] }
            return doneWaiters.removeValue(forKey: doneFor)?.map { $0.resume } ?? []
        }
        waiting.forEach { $0.resume(returning: true) }
        if ignoredMethods.contains(method) { return }
        if var response = rpcResponses[method] {
            response["jsonrpc"] = "2.0"
            response["id"] = id
            send(response, on: connection)
            return
        }
        let content: String
        switch method {
        case "auth.hello":
            content = Self.json(["authenticated": true, "protocol_version": "2.0.0",
                                 "features": backendFeatures, "rotation_token": NSNull()])
        case "device.register":
            content = Self.json(["device_id": params["device_id"] ?? "", "platform": params["platform"] ?? "",
                                 "device_name": params["device_name"] ?? "", "app_version": params["app_version"] ?? "",
                                 "capabilities": params["capabilities"] ?? [], "supported_tools": []])
        default:
            content = "ok"
        }
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "type": "result", "result": ["content": content]]
        send(reply, on: connection)
    }

    private func send(_ message: [String: Any], on connection: NWConnection? = nil) {
        guard let target = connection ?? lock.withLock({ connections.last }),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        target.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}

/// Holds a real loopback TCP connection without completing the WebSocket handshake.
/// This makes a connection attempt remain in the real SocketManager waiter.
final class GatedLoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gated-loopback-listener")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var readyPort: UInt16?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    @MainActor func start() async throws -> String {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: self.queue)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state, let port = self.listener.port?.rawValue else { return }
            self.lock.withLock { self.readyPort = port }
        }
        listener.start(queue: queue)
        guard await eventually(2, { self.lock.withLock { self.readyPort != nil } }),
              let port = lock.withLock({ readyPort }) else {
            throw GatedLoopbackError.listenerNotReady
        }
        return "ws://127.0.0.1:\(port)"
    }

    var accepted: Bool { lock.withLock { !connections.isEmpty } }

    func stop() {
        lock.withLock { connections }.forEach { $0.cancel() }
        listener.cancel()
    }
}

private enum GatedLoopbackError: Error { case listenerNotReady }

extension FakeShellBackend {
    /// The reply wait for an `IPCClient` driving this fake. The app's 3 s default was sized for
    /// an idle machine: under load the main actor can be busy longer than that, and an
    /// `auth.hello` that the fake answered at once still timed out.
    static let rpcTimeout: Duration = .seconds(20)
}

/// Polls `condition` on the main actor until it holds or `seconds` pass.
@MainActor
func eventually(_ seconds: Double = 15, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}
#endif
