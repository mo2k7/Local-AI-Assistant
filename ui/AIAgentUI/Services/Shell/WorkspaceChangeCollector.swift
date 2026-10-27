import CoreServices
import Darwin
import Foundation

/// One change the host saw in a workspace clone during a VM edit run (sent to the backend as
/// `shell.done.vm_changes`; the lander decides what lands). Only the host observes the clone:
/// a guest that lies can't hide a write.
struct WorkspaceChange: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case upsert, delete }

    let root: Int
    let relative: String
    let kind: Kind
    let isDirectory: Bool
    let isSymlink: Bool
    let executable: Bool
    let size: Int64

    /// The `shell.done.vm_changes` entry, `root` being the real folder's path.
    func wire(rootPath: String) -> [String: Any] {
        ["root": rootPath, "relative": relative, "kind": kind.rawValue, "is_dir": isDirectory,
         "is_symlink": isSymlink, "executable": executable, "size": Int(size)]
    }
}

/// Watches workspace clones with FSEvents while a VM edit run executes. When FSEvents can't
/// vouch for what it saw (dropped events, MustScanSubDirs), the affected root falls back to a
/// bounded rescan comparing clone and real folder by (type, size, mtime, mode).
final class WorkspaceChangeCollector: @unchecked Sendable {
    static let maxChanges = 50_000

    struct Root: Sendable {
        let index: Int
        let clone: String
        let real: String
    }

    private let roots: [Root]
    private let lock = NSLock()
    private var paths: Set<String> = []
    private var rescanRoots: Set<Int> = []
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aiagent.shell.workspace-events")

    init(roots: [Root]) {
        self.roots = roots.map {
            Root(index: $0.index, clone: ClonedWorkspace.realPath($0.clone) ?? $0.clone, real: $0.real)
        }
    }

    /// Starts watching (events from now on). Returns false when FSEvents is unavailable; the
    /// collector then rescans every root at the end.
    @discardableResult
    func start() -> Bool {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let collector = Unmanaged<WorkspaceChangeCollector>.fromOpaque(info).takeUnretainedValue()
            // kFSEventStreamCreateFlagUseCFTypes: the paths are a CFArray of CFStrings.
            let list = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            collector.receive(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                           | kFSEventStreamCreateFlagUseCFTypes)
        guard let created = FSEventStreamCreate(nil, callback, &context, roots.map(\.clone) as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.02, flags)
        else {
            markAllForRescan()
            return false
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            markAllForRescan()
            return false
        }
        stream = created
        return true
    }

    func receive(_ list: [String], flags: [FSEventStreamEventFlags]) {
        let mustRescan = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
        lock.lock()
        for (index, path) in list.enumerated() {
            let flag = index < flags.count ? flags[index] : 0
            if flag & mustRescan != 0, let root = root(containing: path) {
                rescanRoots.insert(root.index)
            } else {
                paths.insert(path)
            }
        }
        lock.unlock()
    }

    func markAllForRescan() {
        lock.lock()
        rescanRoots.formUnion(roots.map(\.index))
        lock.unlock()
    }

    /// Stops watching after every event so far is delivered; returns the changes (sorted,
    /// deduplicated). `overflow` is true when there were more than `maxChanges`.
    func finish() -> (changes: [WorkspaceChange], overflow: Bool) {
        if let stream {
            FSEventStreamFlushSync(stream)
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        queue.sync {}  // callbacks already queued have run
        lock.lock()
        let seen = paths
        let rescans = rescanRoots
        lock.unlock()
        var byKey: [String: WorkspaceChange] = [:]
        for root in roots where rescans.contains(root.index) {
            for change in Self.rescan(root) { byKey["\(change.root)/\(change.relative)"] = change }
        }
        for path in seen {
            guard let root = root(containing: path), !rescans.contains(root.index),
                  let change = Self.change(at: path, in: root) else { continue }
            byKey["\(change.root)/\(change.relative)"] = change
        }
        let sorted = byKey.values.sorted { ($0.root, $0.relative) < ($1.root, $1.relative) }
        return (Array(sorted.prefix(Self.maxChanges)), sorted.count > Self.maxChanges)
    }

    private func root(containing path: String) -> Root? {
        roots.first { path == $0.clone || path.hasPrefix($0.clone + "/") }
    }

    static func change(at path: String, in root: Root) -> WorkspaceChange? {
        guard path.count > root.clone.count + 1 else { return nil }  // the root itself
        let relative = String(path.dropFirst(root.clone.count + 1))
        var info = stat()
        guard lstat(path, &info) == 0 else {
            // Gone from the clone: a delete, if the real folder has it.
            var real = stat()
            guard lstat(root.real + "/" + relative, &real) == 0 else { return nil }
            return WorkspaceChange(root: root.index, relative: relative, kind: .delete,
                                   isDirectory: (real.st_mode & S_IFMT) == S_IFDIR, isSymlink: false,
                                   executable: false, size: 0)
        }
        return upsert(relative, info, root: root.index)
    }

    static func upsert(_ relative: String, _ info: stat, root: Int) -> WorkspaceChange {
        let type = info.st_mode & S_IFMT
        return WorkspaceChange(root: root, relative: relative, kind: .upsert, isDirectory: type == S_IFDIR,
                               isSymlink: type == S_IFLNK, executable: type == S_IFREG && info.st_mode & 0o111 != 0,
                               size: Int64(info.st_size))
    }

    /// Clone vs real by (type, size, mtime, mode): upserts for what differs or is new, deletes
    /// for what the clone no longer has. Bounded by `maxChanges + 1` results.
    static func rescan(_ root: Root) -> [WorkspaceChange] {
        var out: [WorkspaceChange] = []
        var cloneEntries: Set<String> = []
        walk(root.clone) { relative, info in
            cloneEntries.insert(relative)
            var real = stat()
            let same = lstat(root.real + "/" + relative, &real) == 0
                && (real.st_mode & S_IFMT) == (info.st_mode & S_IFMT)
                && ((info.st_mode & S_IFMT) == S_IFDIR
                    || (real.st_size == info.st_size && real.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec
                        && real.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec && real.st_mode == info.st_mode))
            if !same { out.append(upsert(relative, info, root: root.index)) }
            return out.count <= maxChanges
        }
        walk(root.real) { relative, info in
            if !cloneEntries.contains(relative), !relative.hasPrefix(".ai-agent-trash") {
                out.append(WorkspaceChange(root: root.index, relative: relative, kind: .delete,
                                           isDirectory: (info.st_mode & S_IFMT) == S_IFDIR, isSymlink: false,
                                           executable: false, size: 0))
            }
            return out.count <= maxChanges
        }
        return out
    }

    /// Depth-first over `top` without following symlinks; `visit` returns false to stop.
    private static func walk(_ top: String, _ visit: (String, stat) -> Bool) {
        var stack = [""]
        while let relative = stack.popLast() {
            let folder = relative.isEmpty ? top : top + "/" + relative
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for name in names.sorted() {
                let child = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(top + "/" + child, &info) == 0 else { continue }
                guard visit(child, info) else { return }
                if (info.st_mode & S_IFMT) == S_IFDIR { stack.append(child) }
            }
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
