import Darwin
import Foundation

/// A run's APFS clones of the granted folders (agent environment, clone-and-land). Edit runs
/// in the VM see a clone read-write at the real folder's path; the backend lands what
/// changed (see agent_host/adapters/tools/shell/lander.py), so the real folder only ever
/// changes through the file rules. `clonefile` makes a clone in about the time a stat walk
/// takes and shares every block until one side writes.
///
/// Layout: `<base>/<id>/<n>` for the n-th folder, `base` created 0700 and checked to be a
/// real folder owned by this user. The backend's baseline (taken before the clone) decides
/// conflicts, so this type keeps no fingerprints.
final class ClonedWorkspace: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case unsupported(String)  // another volume (EXDEV) or a file system without clones
        case refused(String)      // a symlinked root or base, a bad id or path
        case failed(String)
    }

    typealias Cloner = (_ source: String, _ destination: String) -> Int32

    let id: String
    let folder: URL
    private(set) var clones: [(real: String, clone: String)] = []
    private let cloner: Cloner

    /// `~/Library/Caches/com.aiagent.AIAgentApp/workspaces`.
    static var defaultBase: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.aiagent.AIAgentApp/workspaces", isDirectory: true)
    }

    static func clonefileNoFollow(_ source: String, _ destination: String) -> Int32 {
        clonefile(source, destination, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY))
    }

    /// Creates the workspaces folder (0700, a real folder owned by this user) if needed.
    @discardableResult
    static func preparedBase(_ base: URL = ClonedWorkspace.defaultBase) throws -> URL {
        try ensurePrivateFolder(base)
        return base
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id != "." && id != ".."
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// The real path (symlinks resolved, never stripping /private), or nil if it can't be read.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    init(id: String, roots: [URL], base: URL = ClonedWorkspace.defaultBase,
         cloner: @escaping Cloner = ClonedWorkspace.clonefileNoFollow) throws {
        guard Self.isValidID(id) else { throw Failure.refused("invalid workspace id") }
        self.id = id
        self.cloner = cloner
        try Self.ensurePrivateFolder(base)
        guard let baseReal = Self.realPath(base.path) else { throw Failure.failed("workspaces folder unreadable") }
        folder = URL(fileURLWithPath: baseReal).appendingPathComponent(id, isDirectory: true)
        try Self.ensurePrivateFolder(folder)
        do {
            for (index, root) in roots.enumerated() {
                var info = stat()
                guard lstat(root.path, &info) == 0 else { throw Failure.failed("\(root.path) is missing") }
                guard (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw Failure.refused("\(root.path) is a symbolic link or not a folder")
                }
                guard let real = Self.realPath(root.path) else { throw Failure.failed("\(root.path) is unreadable") }
                let destination = folder.appendingPathComponent(String(index)).path
                if lstat(destination, &info) == 0 {  // reused workspace: keep the agent's clone
                    clones.append((real, destination))
                    continue
                }
                guard cloner(real, destination) == 0 else {
                    let code = errno
                    if code == EXDEV || code == ENOTSUP {
                        throw Failure.unsupported("\(real) can't be cloned (\(String(cString: strerror(code))))")
                    }
                    throw Failure.failed("clone of \(real) failed: \(String(cString: strerror(code)))")
                }
                clones.append((real, destination))
            }
        } catch {
            discard()
            throw error
        }
    }

    /// The clone that stands in for the real folder `real`, if any.
    func clonePath(forReal real: String) -> String? {
        clones.first { $0.real == real }?.clone
    }

    /// Brings files the owner changed in the real folder into the clone (the backend sends
    /// the list before an edit run). A path the owner deleted goes from the clone too.
    /// Folders and symlinks are never refreshed.
    ///
    /// The guest can write the clone, so it could swap a folder there for a symlink to
    /// somewhere else on the Mac: every step is fd-relative (openat with O_NOFOLLOW on each
    /// component, unlinkat, mkdirat, clonefileat), never a path walk the kernel resolves.
    func refresh(relativePaths: [String], root: Int) throws {
        guard clones.indices.contains(root) else { throw Failure.refused("no folder \(root)") }
        let (real, clone) = clones[root]
        for relative in relativePaths {
            guard Self.isPlainRelative(relative) else { throw Failure.refused("bad path \(relative)") }
            let parts = relative.split(separator: "/").map(String.init)
            let name = parts[parts.count - 1]
            let folders = Array(parts.dropLast())
            let targetParent = try Self.openChain(clone, folders, create: true)
            defer { close(targetParent) }
            var info = stat()
            let targetExists = fstatat(targetParent, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            if targetExists, (info.st_mode & S_IFMT) == S_IFDIR { continue }
            let sourceParent = try? Self.openChain(real, folders, create: false)
            defer { if let sourceParent { close(sourceParent) } }
            var sourceInfo = stat()
            let sourceExists = sourceParent.map { fstatat($0, name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 } ?? false
            if sourceExists, (sourceInfo.st_mode & S_IFMT) != S_IFREG { continue }
            if targetExists, unlinkat(targetParent, name, 0) != 0 {
                throw Failure.failed("refresh of \(relative) failed")
            }
            guard sourceExists, let sourceParent else { continue }
            guard clonefileat(sourceParent, name, targetParent, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0
            else { throw Failure.failed("refresh of \(relative) failed") }
        }
    }

    /// Opens `top/parts…` one real folder at a time (O_NOFOLLOW: a symlinked component fails),
    /// creating missing folders 0755 when asked. The caller closes the returned fd.
    static func openChain(_ top: String, _ parts: [String], create: Bool) throws -> Int32 {
        var fd = open(top, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.refused("\(top) is not a real folder") }
        for part in parts {
            var next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, create {
                if mkdirat(fd, part, 0o755) == 0 || errno == EEXIST {
                    next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            close(fd)
            guard next >= 0 else { throw Failure.refused("a folder on the way is a link or missing") }
            fd = next
        }
        return fd
    }

    /// Removes every clone (task end); unlanded changes go with it.
    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Session 3: removes the workspace folder `id` under `base` (a link there goes, never what
    /// it points to). True when it is gone; false for an id that isn't a plain name.
    @discardableResult
    static func discardFolder(id: String, base: URL = ClonedWorkspace.defaultBase) -> Bool {
        guard isValidID(id) else { return false }
        let folder = base.appendingPathComponent(id, isDirectory: false)
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return true }   // already gone
        if (info.st_mode & S_IFMT) == S_IFLNK {
            return unlink(folder.path) == 0
        }
        return (try? FileManager.default.removeItem(at: folder)) != nil
    }

    static func isPlainRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\0")
            && !path.split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    private static func ensurePrivateFolder(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw Failure.failed("can't create \(url.path)")
            }
            guard lstat(url.path, &info) == 0 else { throw Failure.failed("can't create \(url.path)") }
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            throw Failure.refused("\(url.path) must be a real folder owned by this user")
        }
    }
}
