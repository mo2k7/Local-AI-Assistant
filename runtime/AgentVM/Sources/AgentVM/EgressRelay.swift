import Darwin
import Foundation
import Virtualization

/// The host end of the VM's only network path (agent environment, Phase C). agentd tunnels
/// each lane proxy connection to vsock port 9000; the first frame names the lane. The relay
/// connects that tunnel to the loopback port of the egress proxy registered for the lane's
/// current run and copies bytes both ways. The lane name only routes: the proxy itself
/// authenticates the run by its token, so a tunnel that claims another lane reaches a proxy
/// it has no credentials for. A tunnel for a lane without a run is closed at once.
public final class EgressRelay: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    public static let port: UInt32 = 9000
    static let maxTunnels = 64

    private let lock = NSLock()
    private var targets: [Int: UInt16] = [:]
    private var open = 0

    /// Routes `lane`'s tunnels to the egress proxy on 127.0.0.1:`port` (nil: no network).
    public func setTarget(lane: Int, port: UInt16?) {
        lock.lock()
        targets[lane] = port
        lock.unlock()
    }

    func target(for lane: Int) -> UInt16? {
        lock.lock(); defer { lock.unlock() }
        return targets[lane]
    }

    public func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                         from socketDevice: VZVirtioSocketDevice) -> Bool {
        lock.lock()
        guard open < Self.maxTunnels else { lock.unlock(); return false }
        open += 1
        lock.unlock()
        let thread = Thread { [self] in
            serve(connection)
            lock.lock(); open -= 1; lock.unlock()
        }
        thread.name = "agentvm.egress"
        thread.start()
        return true
    }

    private func serve(_ connection: VZVirtioSocketConnection) {
        let guest = connection.fileDescriptor
        defer { connection.close() }
        guard let lane = Self.readLane(guest), let port = target(for: lane) else { return }
        let host = socket(AF_INET, SOCK_STREAM, 0)
        guard host >= 0 else { return }
        defer { close(host) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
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
        let upstream = Thread { Self.copy(from: guest, to: host) }
        upstream.start()
        Self.copy(from: host, to: guest)
        shutdown(guest, SHUT_RDWR)
        shutdown(host, SHUT_RDWR)
        while upstream.isExecuting { usleep(1_000) }
    }

    /// The tunnel's first frame (4-byte length + JSON {"type":"tunnel","lane":n}), within 5 s.
    static func readLane(_ fd: Int32) -> Int? {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        defer {
            var none = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        }
        guard let header = readExactly(fd, 4) else { return nil }
        let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        guard length > 0, length <= 256, let body = readExactly(fd, length),
              let frame = try? AgentdProtocol.decodeBody(Data(body)),
              frame["type"] as? String == "tunnel", let lane = (frame["lane"] as? NSNumber)?.intValue,
              lane >= 0, lane < 64 else { return nil }
        return lane
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            offset += n
        }
        return buffer
    }

    private static func copy(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            var offset = 0
            while offset < n {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, n - offset) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { shutdown(source, SHUT_RD); return }
                offset += written
            }
        }
        shutdown(destination, SHUT_WR)
    }
}
