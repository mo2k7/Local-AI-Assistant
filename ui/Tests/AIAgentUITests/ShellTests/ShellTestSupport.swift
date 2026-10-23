#if os(macOS)
import Darwin
import Foundation
@testable import AIAgentApp

/// A hermetic sandbox for one ShellSession test: a fake home (the only allowed
/// root), an "outside" folder next to it that is NOT writable, and a temp
/// root for the session's own folders. Real paths (`/private/var/...`).
struct ShellFixture {
    let base: URL
    let home: URL
    let outside: URL
    let tempRoot: URL

    static let path = "/usr/bin:/bin:/usr/sbin:/sbin"

    init() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: SandboxProfile.canonicalPath(fm.temporaryDirectory.path)!)
        base = tmp.appendingPathComponent("ShellTests-\(UUID().uuidString)", isDirectory: true)
        home = base.appendingPathComponent("home", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        tempRoot = base.appendingPathComponent("sessions", isDirectory: true)
        for dir in [home, outside, tempRoot, home.appendingPathComponent("sub", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func session(graceSeconds: TimeInterval = 2) -> ShellSession {
        ShellSession(sessionId: "test-\(UUID().uuidString.prefix(8))", allowedRoots: [home], home: home,
                     path: Self.path, tempRoot: tempRoot, graceSeconds: graceSeconds)
    }

    func cleanup() { try? FileManager.default.removeItem(at: base) }
}

/// Collects streamed output.
final class OutputSink: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []

    var text: String { lock.lock(); defer { lock.unlock() }; return chunks.joined() }
    var byteCount: Int { lock.lock(); defer { lock.unlock() }; return chunks.reduce(0) { $0 + $1.utf8.count } }

    var handler: @Sendable (String) -> Void {
        { [self] chunk in lock.lock(); chunks.append(chunk); lock.unlock() }
    }
}

extension ShellSession {
    /// Runs `command` and returns the result with its collected output.
    func exec(_ command: String, timeout: TimeInterval = 20, extraWritePaths: [URL] = [],
              allowNetwork: Bool = false, background: Bool = false, allowOpen: Bool = false,
              privileged: Bool = false, runId: String = UUID().uuidString) async -> (ShellRunResult, String) {
        let sink = OutputSink()
        let request = ShellRunRequest(runId: runId, command: command, timeout: timeout,
                                      extraWritePaths: extraWritePaths, allowNetwork: allowNetwork,
                                      background: background, allowOpen: allowOpen, privileged: privileged)
        let result = await run(request, onOutput: sink.handler)
        return (result, sink.text)
    }
}

/// A TCP listener on 127.0.0.1 (ephemeral port) that never accepts: a
/// connect still completes through the backlog. Closed by `close()`.
final class LoopbackListener {
    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else { Darwin.close(fd); throw POSIXError(.EADDRINUSE) }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        self.fd = fd
        port = UInt16(bigEndian: out.sin_port)
    }

    func close() { Darwin.close(fd) }
}

func processGone(_ pid: pid_t, within seconds: Double = 5) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if kill(pid, 0) != 0 && errno == ESRCH { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return false
}

func readPid(_ url: URL, within seconds: Double = 5) async -> pid_t? {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let text = try? String(contentsOf: url, encoding: .utf8),
           let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return nil
}
#endif
