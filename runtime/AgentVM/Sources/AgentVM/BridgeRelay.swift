import Darwin
import Foundation
import Virtualization

/// One `mac` call from the VM, after agentd stamped it with its run (signature checked).
public struct BridgeRequest: Sendable {
    public let runId: String
    public let argv: [String]
    /// The ticket object as JSON (the backend redeems it).
    public let ticket: Data
    public let stdin: Data
    /// Where the `mac` command ran in the VM (granted folders keep their Mac paths); a host
    /// command starts there when it exists on the Mac.
    public let cwd: String?

    public init(runId: String, argv: [String], ticket: Data, stdin: Data, cwd: String? = nil) {
        self.runId = runId
        self.argv = argv
        self.ticket = ticket
        self.stdin = stdin
        self.cwd = cwd
    }
}

/// What the Mac side answers a `mac` call with.
public struct BridgeReply: Sendable, Equatable {
    public var stdout: Data
    public var stderr: Data
    public var code: Int32
    /// `mac port N`, allowed: agentd opens the run's guest port N before the exit code.
    public var forwardPort: Int?

    public init(stdout: Data = Data(), stderr: Data = Data(), code: Int32, forwardPort: Int? = nil) {
        self.stdout = stdout
        self.stderr = stderr
        self.code = code
        self.forwardPort = forwardPort
    }

    public static func refused(_ why: String, code: Int32 = 126) -> BridgeReply {
        BridgeReply(stderr: Data((why.hasSuffix("\n") ? why : why + "\n").utf8), code: code)
    }
}

/// The host end of the `mac` bridge (vsock port 9100). Only agentd knows the boot secret,
/// so only agentd can stamp a call with its run: a lane that dials this port itself can't
/// forge a run, and a stamp over other words or another ticket fails the check.
public final class BridgeRelay: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    public static let port: UInt32 = 9100
    static let maxCalls = 16

    private let lock = NSLock()
    private var secret = Data()
    private var open = 0
    private var handler: (@Sendable (BridgeRequest) async -> BridgeReply)?

    func setSecret(_ value: Data) {
        lock.lock(); secret = value; lock.unlock()
    }

    public func setHandler(_ value: (@Sendable (BridgeRequest) async -> BridgeReply)?) {
        lock.lock(); handler = value; lock.unlock()
    }

    public func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                         from socketDevice: VZVirtioSocketDevice) -> Bool {
        lock.lock()
        guard open < Self.maxCalls else { lock.unlock(); return false }
        open += 1
        lock.unlock()
        Task.detached { [self] in
            await serve(connection)
            lock.withLock { open -= 1 }
        }
        return true
    }

    private func serve(_ connection: VZVirtioSocketConnection) async {
        let fd = connection.fileDescriptor
        defer { connection.close() }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let (key, handle) = lock.withLock { (secret, handler) }
        guard let frame = Self.readFrame(fd) else { return }
        let reply: BridgeReply
        if let request = Self.verify(frame, secret: key) {
            reply = await handle?(request) ?? .refused("mac: the Mac side of the bridge isn't running", code: 127)
        } else {
            reply = .refused("mac: the call wasn't stamped by the agent's environment")
        }
        Self.write(reply, to: fd)
    }

    /// The request if agentd's stamp checks out, else nil.
    static func verify(_ frame: [String: Any], secret: Data) -> BridgeRequest? {
        guard frame["type"] as? String == "mac", !secret.isEmpty,
              let runId = frame["run_id"] as? String, !runId.isEmpty, runId.count <= 128,
              let argv = frame["argv"] as? [String], !argv.isEmpty,
              let ticket = frame["ticket"] as? [String: Any], let stamp = frame["mac"] as? String,
              let ticketData = try? AgentdProtocol.canonicalJSON(ticket) else { return nil }
        let ticketId = ticket["ticket_id"] as? String ?? ""
        let expected = AgentdProtocol.bridgeStamp(secret: secret, runId: runId,
                                                  digest: AgentdProtocol.argvDigest(argv), ticketId: ticketId)
        guard AgentdProtocol.constantTimeEquals(stamp, expected) else { return nil }
        let stdin = (frame["stdin"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
        let cwd = (frame["cwd"] as? String).flatMap { $0.hasPrefix("/") && $0.utf8.count <= 4096
                                                      && !$0.contains("\0") ? $0 : nil }
        return BridgeRequest(runId: runId, argv: argv, ticket: ticketData, stdin: stdin, cwd: cwd)
    }

    static func readFrame(_ fd: Int32) -> [String: Any]? {
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var reader = AgentdProtocol.FrameReader()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var total = 0
        while total < 4 << 20 {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            total += n
            guard let frames = try? reader.feed(Data(buffer[0..<n])) else { return nil }
            if let first = frames.first { return first }
        }
        return nil
    }

    static func write(_ reply: BridgeReply, to fd: Int32) {
        for frame in frames(for: reply) {
            guard let bytes = try? AgentdProtocol.encode(frame) else { continue }
            bytes.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { return }
                    offset += n
                }
            }
        }
    }

    /// The reply as agentd reads it: the forward (if any) first, output, then the exit.
    static func frames(for reply: BridgeReply) -> [[String: Any]] {
        var frames: [[String: Any]] = []
        if let port = reply.forwardPort { frames.append(["type": "forward", "port": port]) }
        for (stream, data) in [("o", reply.stdout), ("e", reply.stderr)] where !data.isEmpty {
            var offset = 0
            while offset < data.count {
                let end = min(offset + AgentdProtocol.maxOutChunk, data.count)
                frames.append(["type": "out", "stream": stream, "data": data[offset..<end].base64EncodedString()])
                offset = end
            }
        }
        frames.append(["type": "exit", "code": Int(reply.code)])
        return frames
    }
}
