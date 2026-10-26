// Headless stand-in for the Mac app's shell side, for the shell workload suite
// (tests/integration/shell_workload). Compiled by conftest.py together with the REAL
// sources: ui/AIAgentUI/Services/Shell/*.swift (ShellIPCHandler → ShellSession under
// sandbox-exec), ShellApprovalLatch.swift, State/ShellState.swift (the drawer) and its
// helpers, IPC/DebugLogger.swift, and declarations extracted verbatim from
// IPC/MessageProtocol.swift (IPCRequest, AnyCodable, SystemResponse) and
// Views/Approval/ApprovalCardModel.swift (ApprovalDisplayText). AgentVMRunner.swift is
// replaced by harness/AgentVMRunnerStub.swift (no VM here: the host engine runs everything). Only the
// transport around them is written here: a URLSessionWebSocketTask JSON-RPC client that
// does what IPCClient + AppState do for the shell (auth.hello, routing `shell`-domain
// system events to the handler, sending shell.* RPCs and waiting for each reply).
//
// Control protocol (JSON lines):
//   stdin  {"op":"send","raw":"<json-rpc text>"}   send a request (prompt, tool.confirm…)
//          {"op":"connect"} / {"op":"disconnect"}  connection changes (the handler follows)
//          {"op":"status","tag":"…"}               sessions / idle / drawer jobs / RPC stats
//          {"op":"drawer","run_id":"…","tag":"…"}  what the drawer holds for a run
//          {"op":"owner_stop","run_id":"…"}        the drawer's Stop button
//          {"op":"quit"}                           end every session, wait idle, exit
//   stdout {"ev":"ready"|"msg"|"status"|"drawer"|"send_error"|"disconnected"|"bye", …}
// The app is never launched: nothing here touches AppKit, the Keychain or the network
// beyond the loopback backend.
import Combine
import Foundation

/// Same shape as IPCClient.swift's (the real file pulls in the whole app).
struct IPCSystemEvent {
    let domain: String
    let action: String
    let payload: [String: Any]
    let seq: Int?
}

enum Out {
    private static let lock = NSLock()

    static func line(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else { return }
        line(text)
    }
}

struct HarnessError: Error, CustomStringConvertible {
    let description: String
}

@MainActor
final class Harness: ShellIPCSending {
    let url: URL
    let token: String
    let protocolVersion: String
    let state = ShellState()
    var handler: ShellIPCHandler!
    let connection = CurrentValueSubject<Bool, Never>(false)

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var pending: [String: CheckedContinuation<Void, Error>] = [:]
    private var pendingMethods: [String: String] = [:]
    private var sent: [String: Int] = [:]
    private var failed: [String: Int] = [:]

    init(url: URL, token: String, protocolVersion: String) {
        self.url = url
        self.token = token
        self.protocolVersion = protocolVersion
    }

    /// `ShellIPCHandler.productionSession` with ONE difference: a privileged run execs
    /// `/bin/echo` instead of `/usr/bin/sudo` (ShellSession's own test seam), so nothing in
    /// the suite can ever raise a real Touch ID / password prompt or run as root.
    static let session: ShellIPCHandler.SessionFactory = { config in
        ShellSession(sessionId: config.sessionId,
                     allowedRoots: config.allowedRoots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                     home: URL(fileURLWithPath: config.home, isDirectory: true), path: config.basePath,
                     hardDeniedWrites: config.hardDeniedWrites.map { URL(fileURLWithPath: $0) },
                     privilegedProgram: "/bin/echo")
    }

    func start() {
        handler = ShellIPCHandler(ipc: self, state: state, makeSession: Self.session)
        handler.bindConnection(connection.eraseToAnyPublisher())
        connect()
    }

    // MARK: Connection

    func connect() {
        generation += 1
        let gen = generation
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: url)
        self.session = session
        self.task = task
        task.resume()
        receive(task, generation: gen)
        let hello: [String: AnyCodable] = [
            "client_name": AnyCodable("shell-workload-harness"),
            "client_pid": AnyCodable(Int(ProcessInfo.processInfo.processIdentifier)),
            "protocol_version": AnyCodable(protocolVersion),
            "auth_token": AnyCodable(token),
        ]
        let request = IPCRequest(id: "harness-hello-\(gen)", method: "auth.hello", params: hello)
        guard let data = try? JSONEncoder().encode(request), let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { error in
            if let error { Out.emit(["ev": "connect_error", "error": String(describing: error)]) }
        }
    }

    func disconnect() {
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        failPending("disconnected")
        connection.send(false)   // the handler ends every shell session (connectionLost)
        Out.emit(["ev": "disconnected"])
    }

    private func failPending(_ why: String) {
        let waiting = pending
        pending.removeAll()
        pendingMethods.removeAll()
        for (_, continuation) in waiting { continuation.resume(throwing: HarnessError(description: why)) }
    }

    private nonisolated func receive(_ task: URLSessionWebSocketTask, generation gen: Int) {
        task.receive { [weak self] result in
            let data: Data?
            var failure: String?
            switch result {
            case .success(.string(let value)): data = Data(value.utf8)
            case .success(.data(let value)): data = value
            case .success: data = nil
            case .failure(let error): data = nil; failure = String(describing: error)
            }
            let box = UncheckedBox((data, failure))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    if let failure = box.value.1 {
                        self.connectionDropped(failure)
                        return
                    }
                    if let data = box.value.0 { self.ingest(data) }
                }
            }
            if failure == nil { self?.receive(task, generation: gen) }
        }
    }

    private func connectionDropped(_ why: String) {
        guard task != nil else { return }
        task = nil
        failPending(why)
        connection.send(false)
        Out.emit(["ev": "disconnected", "error": why])
    }

    // MARK: Incoming (SocketManager's newline-delimited framing, IPCClient, AppState.routeShellEvent)

    private var lineBuffer = Data()

    /// A frame may hold several JSON lines (or part of one): split on newlines like the
    /// app's StreamingParser, after delimiting the frame (SocketManager.delimitedData).
    private func ingest(_ frame: Data) {
        lineBuffer.append(frame)
        if lineBuffer.last != 0x0A { lineBuffer.append(0x0A) }
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<newline]
            lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            if let text = String(data: line, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespaces).isEmpty {
                incoming(text)
            }
        }
    }

    private func incoming(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            Out.emit(["ev": "bad_message"])
            return
        }
        let id = object["id"] as? String ?? ""
        let type = object["type"] as? String ?? ""
        if id.hasPrefix("harness-hello-") {
            if type == "result" {
                connection.send(true)
                Out.emit(["ev": "ready"])
            } else {
                Out.line("{\"ev\":\"auth_failed\",\"msg\":\(text)}")
            }
            return
        }
        if let continuation = pending.removeValue(forKey: id), type == "result" || type == "error" {
            let method = pendingMethods.removeValue(forKey: id) ?? "?"
            if type == "result" {
                continuation.resume()
            } else {
                failed[method, default: 0] += 1
                Out.line("{\"ev\":\"send_error\",\"method\":\"\(method)\",\"msg\":\(text)}")
                continuation.resume(throwing: HarnessError(description: "error reply to \(method)"))
            }
            return
        }
        // IPCClient.handleSystemMessage → AppState.routeShellEvent, with the real decoder types.
        if type == "system", let response = try? JSONDecoder().decode(SystemResponse.self, from: data),
           response.system.event == "lifecycle",
           let domain = response.system.domain?.trimmingCharacters(in: .whitespacesAndNewlines),
           let action = response.system.action?.trimmingCharacters(in: .whitespacesAndNewlines),
           domain == "shell", !action.isEmpty {
            let payload = response.system.payload?.mapValues { $0.value } ?? [:]
            handler.handle(IPCSystemEvent(domain: domain, action: action, payload: payload, seq: response.system.seq))
        }
        Out.line("{\"ev\":\"msg\",\"msg\":\(text)}")
    }

    // MARK: Outgoing shell RPCs (IPCClient.sendShell*: one request, wait for its reply)

    private func rpc(_ method: String, _ params: [String: Any]) async throws {
        guard let task else { throw HarnessError(description: "not connected") }
        var encoded = params.mapValues { AnyCodable($0) }
        encoded["correlation_id"] = AnyCodable(UUID().uuidString)
        let request = IPCRequest(method: method, params: encoded)
        let data = try JSONEncoder().encode(request)
        guard let text = String(data: data, encoding: .utf8) else { throw HarnessError(description: "encode") }
        sent[method, default: 0] += 1
        let id = request.id
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pending[id] = continuation
            pendingMethods[id] = method
            task.send(.string(text)) { error in
                guard let error else { return }
                let why = String(describing: error)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let waiting = self.pending.removeValue(forKey: id) {
                            self.pendingMethods[id] = nil
                            self.failed[method, default: 0] += 1
                            Out.emit(["ev": "send_error", "method": method, "error": why])
                            waiting.resume(throwing: HarnessError(description: why))
                        }
                    }
                }
            }
        }
    }

    func sendShellOutput(runId: String, text: String, seq: Int) async throws {
        try await rpc("shell.output", ShellWire.outputParams(runId: runId, text: text, seq: seq))
    }

    func sendShellDone(_ params: [String: Any]) async throws {
        Out.emit(["ev": "done_sent", "params": params])   // what left the app, for the suite
        try await rpc("shell.done", params)
    }

    func sendShellStop(runId: String) async throws {
        try await rpc("shell.stop", ShellWire.stopParams(runId: runId))
    }

    func sendShellJobs(sessionId: String, jobs: [BackgroundJobs.Job]) async throws {
        try await rpc("shell.jobs", ShellWire.jobsParams(sessionId: sessionId, jobs: jobs))
    }

    // MARK: Control

    func control(_ line: String) {
        guard let data = line.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = object["op"] as? String else { return }
        let tag = object["tag"] as? String ?? ""
        switch op {
        case "send":
            guard let raw = object["raw"] as? String, let task else {
                Out.emit(["ev": "send_error", "method": "raw", "error": "not connected"])
                return
            }
            task.send(.string(raw)) { error in
                if let error { Out.emit(["ev": "send_error", "method": "raw", "error": String(describing: error)]) }
            }
        case "connect":
            connect()
        case "disconnect":
            disconnect()
        case "status":
            Out.emit([
                "ev": "status", "tag": tag, "sessions": handler.sessionCount, "idle": handler.isIdle,
                "connected": task != nil,
                "drawer_jobs": state.jobs.map { ["run_id": $0.runId, "session_id": $0.sessionId] },
                "drawer_runs": state.runs.count, "sent": sent, "failed": failed,
            ])
        case "drawer":
            let runId = object["run_id"] as? String ?? ""
            guard let run = state.run(id: runId) else {
                Out.emit(["ev": "drawer", "tag": tag, "found": false])
                return
            }
            Out.emit([
                "ev": "drawer", "tag": tag, "found": true, "running": run.isRunning,
                "output": run.output, "output_bytes": run.outputBytes, "dropped_bytes": run.droppedBytes,
                "display": run.displayOutput, "summary": run.statusSummary,
            ])
        case "inject":
            // A forged backend event (a compromised or buggy backend): straight to the handler,
            // decoded with the real AnyCodable like any received payload.
            guard let action = object["action"] as? String, let raw = object["payload"],
                  let json = try? JSONSerialization.data(withJSONObject: raw),
                  let decoded = try? JSONDecoder().decode([String: AnyCodable].self, from: json) else { return }
            handler.handle(IPCSystemEvent(domain: "shell", action: action,
                                          payload: decoded.mapValues { $0.value }, seq: nil))
        case "owner_stop":
            if let runId = object["run_id"] as? String { handler.ownerStop(runId: runId) }
        case "quit":
            quit()
        default:
            Out.emit(["ev": "unknown_op", "op": op])
        }
    }

    func quit() {
        handler.connectionLost()   // every session ends: foreground runs and jobs are killed
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(15)
            while !handler.isIdle, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
            Out.emit(["ev": "bye", "idle": handler.isIdle])
            task?.cancel(with: .goingAway, reason: nil)
            exit(handler.isIdle ? 0 : 3)
        }
    }
}

struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@main
enum HarnessMain {
    static func main() async {
        var options: [String: String] = [:]
        var args = CommandLine.arguments.dropFirst().makeIterator()
        while let key = args.next() {
            if key.hasPrefix("--"), let value = args.next() { options[String(key.dropFirst(2))] = value }
        }
        guard let urlText = options["url"], let url = URL(string: urlText), let token = options["token"],
              let protocolVersion = options["protocol"] else {
            FileHandle.standardError.write(Data("usage: harness --url ws://… --token … --protocol …\n".utf8))
            exit(2)
        }
        let harness = Harness(url: url, token: token, protocolVersion: protocolVersion)
        harness.start()
        let reader = Thread {
            while let line = readLine(strippingNewline: true) {
                let box = UncheckedBox(line)
                DispatchQueue.main.async { MainActor.assumeIsolated { harness.control(box.value) } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { harness.quit() } }   // stdin closed
        }
        reader.start()
        while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }
}

// Computer-use symbols ShellApprovalLatch.swift (ShellRunner) names; the shell tool path
// never uses them.
struct OverlayApprovalToken { var isGenuine: Bool { false } }
enum ComputerUseApprovalRequest { static let shellPermissionNote = "" }
