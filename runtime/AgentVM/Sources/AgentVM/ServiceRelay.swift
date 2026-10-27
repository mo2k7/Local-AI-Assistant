import Darwin
import Foundation
import Virtualization

/// The host end of `mac port N` (vsock 9200). When the owner's mode lets a run reach the
/// Mac's local service on port N, the app opens (run, N) here and agentd listens on the
/// guest's 127.0.0.1:N for as long as that run lasts. Each guest connection arrives with a
/// first frame naming the run and the port; the relay connects it to the Mac's
/// 127.0.0.1:N only while that pair is open, and closing the run cuts its live tunnels.
/// A frame naming another run or port reaches nothing it wasn't given.
public final class ServiceRelay: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    public static let port: UInt32 = 9200
    static let maxTunnels = 64

    private let lock = NSLock()
    private var allowed: [String: Set<Int>] = [:]
    private var live: [String: Set<Int32>] = [:]
    private var open = 0

    /// Lets `runId`'s tunnels reach the Mac's 127.0.0.1:`port` until `close(runId:)`.
    public func allow(runId: String, port: Int) {
        guard (1...65_535).contains(port) else { return }
        lock.withLock { _ = allowed[runId, default: []].insert(port) }
    }

    public func isAllowed(runId: String, port: Int) -> Bool {
        lock.withLock { allowed[runId]?.contains(port) == true }
    }

    /// Forgets the run's ports and cuts its open tunnels (the run ended or was stopped).
    public func close(runId: String) {
        lock.withLock {
            allowed[runId] = nil
            // Shut down under the lock: a tunnel removes its descriptor under the lock
            // before closing it, so these are never a reused number.
            for fd in live.removeValue(forKey: runId) ?? [] { shutdown(fd, SHUT_RDWR) }
        }
    }

    public func closeAll() {
        lock.withLock {
            allowed.removeAll()
            for fd in live.values.flatMap({ $0 }) { shutdown(fd, SHUT_RDWR) }
            live.removeAll()
        }
    }

    public func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                         from socketDevice: VZVirtioSocketDevice) -> Bool {
        let accepted = lock.withLock {
            guard open < Self.maxTunnels else { return false }
            open += 1
            return true
        }
        guard accepted else { return false }
        let thread = Thread { [self] in
            serve(guest: connection.fileDescriptor)
            connection.close()
            lock.withLock { open -= 1 }
        }
        thread.name = "agentvm.service"
        thread.start()
        return true
    }

    /// One tunnel: `guest` is the vsock stream (its first frame names the run and port).
    func serve(guest: Int32) {
        guard let (runId, port) = Self.readTarget(guest) else { return }
        let host = socket(AF_INET, SOCK_STREAM, 0)
        guard host >= 0 else { return }
        defer { Darwin.close(host) }
        let registered = lock.withLock {
            guard allowed[runId]?.contains(port) == true else { return false }
            live[runId, default: []].insert(host)
            return true
        }
        guard registered else { return }
        defer { lock.withLock { _ = live[runId]?.remove(host) } }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(host, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return }
        var on: Int32 = 1
        _ = setsockopt(host, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(guest, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let upstream = Thread { EgressRelay.copy(from: guest, to: host) }
        upstream.start()
        EgressRelay.copy(from: host, to: guest)
        shutdown(guest, SHUT_RDWR)
        shutdown(host, SHUT_RDWR)
        while upstream.isExecuting { usleep(1_000) }
    }

    /// The first frame {"type":"svc","run_id":…,"port":N}, within 5 s.
    static func readTarget(_ fd: Int32) -> (String, Int)? {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        defer {
            var none = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        }
        guard let header = EgressRelay.readExactly(fd, 4) else { return nil }
        let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        guard length > 0, length <= 512, let body = EgressRelay.readExactly(fd, length),
              let frame = try? AgentdProtocol.decodeBody(Data(body)),
              frame["type"] as? String == "svc", let runId = frame["run_id"] as? String,
              !runId.isEmpty, runId.count <= 128,
              let port = (frame["port"] as? NSNumber)?.intValue, (1...65_535).contains(port) else { return nil }
        return (runId, port)
    }
}
