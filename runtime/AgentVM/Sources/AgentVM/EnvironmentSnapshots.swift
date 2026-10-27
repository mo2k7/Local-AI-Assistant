import Darwin
import Foundation

/// The agent's persistent environment disk (Phase D): a sparse raw image holding the
/// overlay's upper layer (what the agent installs), with APFS-clone snapshots.
///
/// Before an install, the guest syncs and the host clones the image into `snapshots/`
/// (instant, shares every block) and writes an "install in progress" marker naming that
/// snapshot. A clean finish removes the marker. If the VM or the app dies mid-install, the
/// next start finds the marker and rolls the disk back to the snapshot before booting, so
/// the environment always boots from a consistent state. The newest `keep` snapshots stay.
public struct EnvironmentSnapshots: Sendable {
    public static let defaultLogicalBytes: UInt64 = 40 << 30
    public let disk: URL
    public let folder: URL
    public let keep: Int

    public init(disk: URL, keep: Int = 10) {
        self.disk = disk
        folder = disk.deletingLastPathComponent().appendingPathComponent("snapshots", isDirectory: true)
        self.keep = keep
    }

    var marker: URL { folder.appendingPathComponent("install-in-progress") }

    /// Creates the sparse disk if it's missing (no blocks used until the guest writes).
    public func ensureDisk(logicalBytes: UInt64 = EnvironmentSnapshots.defaultLogicalBytes) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: disk.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: disk.path) else { return }
        let fd = open(disk.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentVMError.startFailed("can't create the environment disk") }
        defer { close(fd) }
        guard ftruncate(fd, off_t(logicalBytes)) == 0 else {
            throw AgentVMError.startFailed("can't size the environment disk")
        }
    }

    /// Clones the disk now (call while the VM is stopped, or after a guest sync).
    @discardableResult
    public func snapshot(now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        var target = folder.appendingPathComponent("env-\(stamp).img")
        var suffix = 1
        while FileManager.default.fileExists(atPath: target.path) {
            suffix += 1
            target = folder.appendingPathComponent("env-\(stamp)-\(suffix).img")
        }
        guard clonefile(disk.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw AgentVMError.startFailed("snapshot failed: \(String(cString: strerror(errno)))")
        }
        try prune()
        return target
    }

    /// Snapshots, newest first.
    public func list() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("env-") && $0.hasSuffix(".img") }.sorted(by: >)
            .map { folder.appendingPathComponent($0) }
    }

    public func prune() throws {
        for old in list().dropFirst(max(1, keep)) { try FileManager.default.removeItem(at: old) }
    }

    /// Puts `snapshot` back as the disk (VM stopped). The current disk is replaced whole.
    public func rollback(to snapshot: URL) throws {
        let fm = FileManager.default
        let staging = disk.deletingLastPathComponent().appendingPathComponent(".env-rollback.img")
        try? fm.removeItem(at: staging)
        guard clonefile(snapshot.path, staging.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw AgentVMError.startFailed("rollback failed: \(String(cString: strerror(errno)))")
        }
        guard rename(staging.path, disk.path) == 0 else {
            try? fm.removeItem(at: staging)
            throw AgentVMError.startFailed("rollback failed: \(String(cString: strerror(errno)))")
        }
    }

    /// Marks an install as started (after its snapshot).
    public func beginInstall(snapshot: URL) throws {
        try Data(snapshot.lastPathComponent.utf8).write(to: marker, options: .atomic)
    }

    public func finishInstall() {
        try? FileManager.default.removeItem(at: marker)
    }

    /// At start (VM stopped): an install that never finished is rolled back. Returns the
    /// snapshot used, if any.
    @discardableResult
    public func recoverIfInterrupted() throws -> URL? {
        guard let name = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        let snapshot = folder.appendingPathComponent(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard snapshot.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
              FileManager.default.fileExists(atPath: snapshot.path) else {
            finishInstall()  // nothing to roll back to: keep the disk as it is
            return nil
        }
        try rollback(to: snapshot)
        finishInstall()
        return snapshot
    }
}
