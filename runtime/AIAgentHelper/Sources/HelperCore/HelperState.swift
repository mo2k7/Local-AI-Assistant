import Foundation

/// What the helper remembers: the owner's pinned key, the epoch, and which app process
/// holds Full Access. Thread-safe; the XPC service and its tests drive it.
public final class HelperState: @unchecked Sendable {
    private let lock = NSLock()
    private let keyFile: URL
    private let clock: () -> Int64
    private var epoch: Int64
    private var fullPID: Int32?

    /// `keyFile` lives in a root-only folder in production.
    public init(keyFile: URL, clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.keyFile = keyFile
        self.clock = clock
        // A fresh epoch per helper start: no token from before a restart is ever current.
        epoch = Int64.random(in: 1...(Int64.max / 4))
    }

    public struct Status: Codable, Equatable, Sendable {
        public var epoch: Int64
        public var enrolled: Bool
        public var full: Bool
    }

    public func status(peerPID: Int32) -> Status {
        lock.withLock { Status(epoch: epoch, enrolled: pinnedKey() != nil, full: fullPID == peerPID) }
    }

    private func pinnedKey() -> Data? {
        try? Data(contentsOf: keyFile)
    }

    /// Pins the owner's key once (trust on first use, from the signed app only). The same
    /// key again is fine; a different one is refused until the pin is removed by the owner.
    public func enroll(ownerKeySPKI: Data) -> String? {
        guard !ownerKeySPKI.isEmpty, ownerKeySPKI.count <= 512 else { return "the key is malformed" }
        return lock.withLock {
            if let pinned = pinnedKey() {
                return pinned == ownerKeySPKI ? nil : "another owner key is already set up with the helper"
            }
            do {
                try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try ownerKeySPKI.write(to: keyFile, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
                return nil
            } catch {
                return "the owner key couldn't be saved"
            }
        }
    }

    public func beginFull(token: Data, signature: Data, peerPID: Int32) -> String? {
        lock.withLock {
            switch FullToken.verify(token: token, signature: signature, ownerKeySPKI: pinnedKey(), epoch: epoch,
                                    peerPID: peerPID, nowMs: clock()) {
            case .success:
                fullPID = peerPID
                return nil
            case .failure(let refusal):
                return refusal.description
            }
        }
    }

    /// Leaving Full, ⌘⌥Esc or the app going away: every token so far is void.
    public func revoke() {
        lock.withLock {
            epoch &+= 1
            fullPID = nil
        }
    }

    /// The connection from `pid` ended: if it held Full, Full ends with it.
    public func peerEnded(pid: Int32) {
        lock.withLock {
            if fullPID == pid {
                epoch &+= 1
                fullPID = nil
            }
        }
    }

    /// Whether `peerPID` may run host commands now (nil: yes).
    public func mayRun(peerPID: Int32) -> String? {
        lock.withLock { fullPID == peerPID ? nil : "Full Access isn't on for this app (Touch ID needed)" }
    }

    public var currentEpoch: Int64 { lock.withLock { epoch } }
}
