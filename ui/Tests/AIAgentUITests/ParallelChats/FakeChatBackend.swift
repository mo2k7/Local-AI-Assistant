#if os(macOS)
import Foundation
import Network
@testable import AIAgentApp

/// A fake of the Python backend for chat prompts: a real WebSocket server on 127.0.0.1 that a
/// real `IPCClient` connects to. It answers `auth.hello` (and every other RPC with `"ok"`),
/// records each `prompt` and `cancel` without answering them, and pushes the backend's own
/// prompt frames (`status`, `stream`, `tool_call`, `result`, `error`) in the order the test
/// sends them, the way `agent_host/contracts/types/ipc_messages.py` builds them.
final class FakeChatBackend: @unchecked Sendable {
    struct Request {
        let id: String
        let method: String
        let params: [String: Any]
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-chat-backend")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var requests: [Request] = []
    /// `result.content` (a JSON string) per RPC method; anything else gets `"ok"`.
    private var rpcContent: [String: String]
    /// RPC methods that answer with an error frame (this message) instead.
    private var rpcFailures: [String: String] = [:]

    init(rpcContent: [String: String] = [:]) throws {
        self.rpcContent = rpcContent
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> String {
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if once.claim() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if once.claim() { cont.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return "ws://127.0.0.1:\(port)"
    }

    func stop() {
        lock.withLock { connections }.forEach { $0.cancel() }
        listener.cancel()
    }

    func dropConnections() {
        let all = lock.withLock { () -> [NWConnection] in
            defer { connections.removeAll() }
            return connections
        }
        all.forEach { $0.cancel() }
    }

    func requests(_ method: String) -> [Request] { lock.withLock { requests.filter { $0.method == method } } }

    /// From now on `method` answers `content` (and no longer fails).
    func setRPC(_ method: String, content: String) {
        lock.withLock { rpcContent[method] = content; rpcFailures[method] = nil }
    }

    /// From now on `method` answers with an error frame carrying `message`, as the backend does.
    func failRPC(_ method: String, message: String) {
        lock.withLock { rpcFailures[method] = message }
    }

    // MARK: The backend's prompt frames

    func status(_ id: String, _ status: String, _ detail: String = "") {
        push(["jsonrpc": "2.0", "id": id, "type": "status", "status": status, "detail": detail])
    }

    func delta(_ id: String, _ text: String) {
        push(["jsonrpc": "2.0", "id": id, "type": "stream", "delta": text, "done": false])
    }

    func toolCall(_ id: String, name: String, status: String, arguments: [String: Any] = [:],
                  result: String? = nil) {
        var call: [String: Any] = ["name": name, "arguments": arguments, "status": status]
        if let result { call["result"] = result }
        push(["jsonrpc": "2.0", "id": id, "type": "tool_call", "tool": call])
    }

    func result(_ id: String, _ content: String, usage: [String: Any]? = nil) {
        var result: [String: Any] = ["content": content]
        if let usage { result["usage"] = usage }
        push(["jsonrpc": "2.0", "id": id, "type": "result", "result": result])
    }

    func error(_ id: String, code: Int, message: String) {
        push(["jsonrpc": "2.0", "id": id, "type": "error", "error": ["code": code, "message": message]])
    }

    func push(_ message: [String: Any]) {
        guard let target = lock.withLock({ connections.last }),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        target.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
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
        lock.withLock { requests.append(Request(id: id, method: method, params: params)) }
        guard method != "prompt", method != "cancel" else { return }
        if let failure = lock.withLock({ rpcFailures[method] }) {
            let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "type": "error",
                                        "error": ["code": -32603, "message": failure]]
            guard let bytes = try? JSONSerialization.data(withJSONObject: reply) else { return }
            let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
            connection.send(content: bytes, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
            return
        }
        let content: String
        if method == "auth.hello" {
            let hello: [String: Any] = ["authenticated": true, "protocol_version": "2.0.0",
                                        "features": FakeShellBackend.features
                                            + ["result.usage", "prompt.steer", "usage.live"],
                                        "rotation_token": NSNull()]
            content = String(decoding: (try? JSONSerialization.data(withJSONObject: hello)) ?? Data(), as: UTF8.self)
        } else {
            content = lock.withLock { rpcContent[method] } ?? "ok"
        }
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "type": "result", "result": ["content": content]]
        guard let bytes = try? JSONSerialization.data(withJSONObject: reply) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: bytes, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
/// Connects `client` to `url`, retrying a slow `auth.hello` (the client's RPC timeout is 3 s;
/// a heavily loaded machine can take longer to answer the first handshake).
@MainActor
func connectForTest(_ client: IPCClient, to url: String, token: String, attempts: Int = 4) async throws {
    var lastError: Error?
    for _ in 0..<attempts {
        client.configureAuthToken("\(token)-\(UUID().uuidString.prefix(6))")
        do {
            try await client.connect(toWebSocketURL: url)
            return
        } catch {
            lastError = error
            client.disconnect()
        }
    }
    throw lastError ?? IPCRequestError.notConnected
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}
#endif
