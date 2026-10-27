import Darwin
import Foundation

/// A 32-byte secret kept as hex in a private file: the hidden Mac's agent secret (the app's
/// copy, and the guest's copy the one-time setup installs).
public enum SecretFile {
    public enum Failure: Error, CustomStringConvertible, Equatable {
        case unreadable(String), notPrivate(String), malformed, unwritable(String)

        public var description: String {
            switch self {
            case .unreadable(let why): return "the secret can't be read: \(why)"
            case .notPrivate(let why): return "the secret file isn't private: \(why)"
            case .malformed: return "the secret file must hold exactly one 32-byte secret in hex"
            case .unwritable(let why): return "the secret can't be saved: \(why)"
            }
        }
    }

    /// Reads `path`: a regular file, never through a link, owned by `owner`, readable by
    /// nobody else, holding exactly one secret as hex.
    public static func load(path: String, owner: uid_t) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unreadable(String(cString: strerror(errno))) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Failure.unreadable("not a regular file")
        }
        guard info.st_uid == owner else { throw Failure.notPrivate("owned by uid \(info.st_uid)") }
        guard info.st_mode & 0o077 == 0 else {
            throw Failure.notPrivate(String(format: "mode %o", info.st_mode & 0o777))
        }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count > 0, count < bytes.count else { throw Failure.malformed }
        let text = String(decoding: bytes[0..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let secret = AgentdProtocol.data(hex: text), secret.count == AgentdProtocol.secretBytes else {
            throw Failure.malformed
        }
        return secret
    }

    /// The secret at `path`, or a new random one written there (0600, created exclusively, so
    /// two callers never end up with different secrets).
    public static func loadOrCreate(path: String) throws -> Data {
        if FileManager.default.fileExists(atPath: path) || isLink(path) {
            return try load(path: path, owner: geteuid())
        }
        let secret = AgentdProtocol.randomBytes(AgentdProtocol.secretBytes)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if errno == EEXIST { return try load(path: path, owner: geteuid()) }
            throw Failure.unwritable(String(cString: strerror(errno)))
        }
        let text = Data((AgentdProtocol.hex(secret) + "\n").utf8)
        let written = text.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        close(fd)
        guard written == text.count, synced else {
            unlink(path)
            throw Failure.unwritable("short write")
        }
        return secret
    }

    private static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }
}
