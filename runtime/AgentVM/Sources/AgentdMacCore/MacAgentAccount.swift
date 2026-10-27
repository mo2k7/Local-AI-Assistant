import AgentVM
import Darwin
import Foundation

/// The guest user the hidden Mac's commands run as (never root).
public struct MacAgentAccount: Sendable, Equatable {
    public let name: String
    public let uid: uid_t
    public let gid: gid_t
    /// Every group the account is in, its primary group included, sorted.
    public let groups: [gid_t]
    public let home: String

    public enum LookupError: Error, CustomStringConvertible {
        case unknown(String)

        public var description: String {
            switch self {
            case .unknown(let who): return "no such user: \(who)"
            }
        }
    }

    public static func current() throws -> MacAgentAccount {
        try lookup("uid \(getuid())") { entry, buffer, size, result in
            getpwuid_r(getuid(), entry, buffer, size, result)
        }
    }

    public static func named(_ name: String) throws -> MacAgentAccount {
        try lookup(name) { entry, buffer, size, result in getpwnam_r(name, entry, buffer, size, result) }
    }

    private static func lookup(
        _ who: String,
        _ call: (UnsafeMutablePointer<passwd>, UnsafeMutablePointer<CChar>, Int,
                 UnsafeMutablePointer<UnsafeMutablePointer<passwd>?>) -> Int32
    ) throws -> MacAgentAccount {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        let status = buffer.withUnsafeMutableBufferPointer { raw in
            call(&entry, raw.baseAddress!, raw.count, &result)
        }
        guard status == 0, result != nil, let namePointer = entry.pw_name, let dir = entry.pw_dir else {
            throw LookupError.unknown(who)
        }
        let name = String(cString: namePointer)
        return MacAgentAccount(name: name, uid: entry.pw_uid, gid: entry.pw_gid,
                               groups: groups(of: name, primary: entry.pw_gid), home: String(cString: dir))
    }

    private static func groups(of name: String, primary: gid_t) -> [gid_t] {
        var count: Int32 = 64
        while true {
            var list = [Int32](repeating: 0, count: Int(count))
            var found = count
            if getgrouplist(name, Int32(bitPattern: primary), &list, &found) == 0 {
                return Array(Set(list.prefix(Int(found)).map { gid_t(bitPattern: $0) } + [primary])).sorted()
            }
            guard count < 4096 else { return [primary] }
            count *= 2
        }
    }
}

/// The secret the hidden Mac's agent shares with the app (one-time setup writes both copies).
public enum MacAgentSecret {
    public enum LoadError: Error, CustomStringConvertible {
        case unreadable(String), notPrivate(String), malformed

        public var description: String {
            switch self {
            case .unreadable(let why): return "the secret can't be read: \(why)"
            case .notPrivate(let why): return "the secret file isn't private: \(why)"
            case .malformed: return "the secret file must hold exactly one 32-byte secret in hex"
            }
        }
    }

    /// Reads `path` (a regular file, never through a link, owned by `owner`, readable by
    /// nobody else) holding the secret as hex.
    public static func load(path: String, owner: uid_t) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw LoadError.unreadable(String(cString: strerror(errno))) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LoadError.unreadable("not a regular file")
        }
        guard info.st_uid == owner else { throw LoadError.notPrivate("owned by uid \(info.st_uid)") }
        guard info.st_mode & 0o077 == 0 else {
            throw LoadError.notPrivate(String(format: "mode %o", info.st_mode & 0o777))
        }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count > 0, count < bytes.count else { throw LoadError.malformed }
        let text = String(decoding: bytes[0..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let secret = AgentdProtocol.data(hex: text), secret.count == AgentdProtocol.secretBytes else {
            throw LoadError.malformed
        }
        return secret
    }
}
