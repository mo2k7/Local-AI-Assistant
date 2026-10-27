#if os(macOS)
import AgentVM
import AppKit
import Darwin
import Foundation
import UserNotifications

/// Carries out a `mac` call the backend allowed (agent environment, Phase F3). The backend
/// decided the route and, for `mac open`, how to open it safely; this re-checks what it
/// can at use, because the file may have changed since the backend looked:
///
/// - web page: an http(s) URL to the default browser, as a URL (never a path).
/// - view copy: the file is opened with no symlink anywhere in its path, must still be a
///   regular, non-executable file of a viewable type inside a granted folder, and is copied
///   through that descriptor into an app-owned folder. The copy is what opens, so a file
///   swapped after the check is never the one shown.
/// - reveal: the folder (never a bundle) is selected in Finder; nothing in it opens.
/// - clipboard (write from stdin, or read), notify, and `port N` (the run's guest port N
///   reaches the Mac's 127.0.0.1:N until the run ends).
///
/// Host commands and administrator commands (Full Access) go to the privileged helper
/// (`HostCommandRunning`, Phase G). The hidden Mac (Phase H) isn't set up yet: those calls
/// exit 127 saying so.
@MainActor
final class HostActionExecutor {
    /// The side effects, injectable so tests never touch the real Mac.
    struct Effects {
        var openURL: @MainActor (URL) -> Bool
        var openFile: @MainActor (URL) -> Bool
        var reveal: @MainActor (URL) -> Void
        var readClipboard: @MainActor () -> String?
        var writeClipboard: @MainActor (String) -> Bool
        var notify: @MainActor (_ title: String, _ body: String) -> Void

        static let live = Effects(
            openURL: { NSWorkspace.shared.open($0) },
            openFile: { NSWorkspace.shared.open($0) },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
            readClipboard: { NSPasteboard.general.string(forType: .string) },
            writeClipboard: { text in
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString(text, forType: .string)
            },
            notify: { title, body in
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                let request = UNNotificationRequest(identifier: "agent-mac-\(UUID().uuidString)",
                                                    content: content, trigger: nil)
                UNUserNotificationCenter.current().add(request) { _ in }
            })
    }

    /// What `mac open` may do below Full Access (the backend's `OpenPlan`).
    struct OpenPlan: Equatable {
        enum Kind: String { case webPage = "web_page", viewCopy = "view_copy", reveal }
        let kind: Kind
        let target: String
    }

    /// Document types a view copy may open (the backend's `_VIEWABLE`, kept in step by a test).
    nonisolated static let viewable: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "txt", "md", "csv",
        "tsv", "json", "log", "mp4", "mov", "m4a", "mp3", "wav",
    ]
    /// Folder suffixes macOS treats as one item (the backend's `BUNDLE_SUFFIXES`).
    nonisolated static let bundleSuffixes: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "prefpane", "appex", "xpc", "qlgenerator",
        "mdimporter", "saver", "workflow", "action", "service",
    ]
    nonisolated static let maxViewCopyBytes: Int64 = 512 << 20
    nonisolated static let maxClipboardBytes = 1 << 20
    nonisolated static let maxNotifyCharacters = 240

    private let effects: Effects
    private let viewCopies: URL
    private let hostCommands: (any HostCommandRunning)?
    private let hiddenMac: (any HiddenMacRunning)?
    /// An edit run's workspace clones (none for other runs): the hidden Mac writes there.
    private let editClones: @MainActor (String) async -> [VMClone]

    init(effects: Effects = .live, viewCopies: URL = HostActionExecutor.defaultViewCopies,
         hostCommands: (any HostCommandRunning)? = FullAccessHelper.shared,
         hiddenMac: (any HiddenMacRunning)? = HiddenMac.shared,
         editClones: @escaping @MainActor (String) async -> [VMClone] = {
             await AgentVMRunner.shared.editClones(forRun: $0)
         }) {
        self.effects = effects
        self.viewCopies = viewCopies
        self.hostCommands = hostCommands
        self.hiddenMac = hiddenMac
        self.editClones = editClones
    }

    /// A host command (Full Access), as the owner or as root, through the helper.
    private func hostCommand(_ argv: [String], asRoot: Bool, runId: String, cwd: String?, stdin: Data) async -> BridgeReply {
        guard let hostCommands else {
            return .refused("mac: running Mac commands needs the Full Access helper, which isn't installed", code: 127)
        }
        return await hostCommands.run(runId: runId, argv: argv, asRoot: asRoot, cwd: cwd, stdin: stdin)
    }

    /// The run's folders the backend also allows the hidden Mac to see (by real path).
    nonisolated static func visibleRoots(_ roots: [String], allowed: [String]) -> [String] {
        let allowedReal = Set(allowed.map(LaneProtocol.realPath))
        return roots.filter { allowedReal.contains(LaneProtocol.realPath($0)) }
    }

    nonisolated static var defaultViewCopies: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.aiagent.AIAgentApp/view-copies", isDirectory: true)
    }

    /// Runs one allowed call. `roots` are the run's granted folders (nil: the run is gone).
    /// `shareRoots`: the folders the backend lets the hidden Mac see (`hidden_mac` only).
    func execute(route: String, argv: [String], open plan: OpenPlan?, stdin: Data, runId: String,
                 roots: [String]?, services: ServiceRelay?, cwd: String? = nil,
                 shareRoots: [String] = []) async -> BridgeReply {
        switch route {
        case "hidden_mac":
            // Below Full Access: the command runs in the hidden Mac, the run's folders read-only.
            guard let roots else { return .refused("mac: the command this call belongs to has ended") }
            guard let hiddenMac else {
                return .refused("mac: the hidden Mac isn't available in this build of the app", code: 127)
            }
            let visible = Self.visibleRoots(roots, allowed: shareRoots)
            // An edit run's clones of those folders: writable there, landed with its edits.
            let byReal = Dictionary(visible.map { (LaneProtocol.realPath($0), $0) }, uniquingKeysWith: { a, _ in a })
            var clones: [String: String] = [:]
            for clone in await editClones(runId) {
                if let root = byReal[LaneProtocol.realPath(clone.real)] { clones[root] = clone.clone }
            }
            return await hiddenMac.run(runId: runId, argv: argv, cwd: cwd, stdin: stdin, roots: visible,
                                       clones: clones)
        case "host_root":
            // `mac sudo …`: the words after sudo run as root (the helper never runs sudo itself).
            guard argv.first == "sudo", argv.count >= 2, !argv[1].hasPrefix("-") else {
                return .refused("usage: mac sudo <command> [args...]", code: 2)
            }
            guard roots != nil else { return .refused("mac: the command this call belongs to has ended") }
            return await hostCommand(Array(argv.dropFirst()), asRoot: true, runId: runId, cwd: cwd, stdin: stdin)
        case "host":
            break
        default:
            return .refused("mac: unknown route \(route)", code: 127)
        }
        switch argv.first {
        case "open" where plan != nil:
            return await open(plan!, roots: roots)
        case "clipboard" where argv == ["clipboard"]:
            guard stdin.count <= Self.maxClipboardBytes, let text = String(data: stdin, encoding: .utf8) else {
                return .refused("mac: the clipboard takes UTF-8 text up to 1 MB", code: 1)
            }
            return effects.writeClipboard(text) ? BridgeReply(code: 0) : .refused("mac: couldn't set the clipboard", code: 1)
        case "clipboard" where argv == ["clipboard", "read"]:
            let text = effects.readClipboard() ?? ""
            return BridgeReply(stdout: Data(text.utf8.prefix(Self.maxClipboardBytes)), code: 0)
        case "notify":
            let body = argv.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return .refused("usage: mac notify <message>", code: 2) }
            effects.notify("From the agent's environment", String(body.prefix(Self.maxNotifyCharacters)))
            return BridgeReply(code: 0)
        case "port":
            guard argv.count == 2, let port = Int(argv[1]), (1...65_535).contains(port) else {
                return .refused("usage: mac port N", code: 2)
            }
            guard let services else {
                return .refused("mac: the agent's environment isn't running", code: 127)
            }
            guard roots != nil, services.allow(runId: runId, port: port) else {
                return .refused("mac: the command this call belongs to has ended")
            }
            return BridgeReply(stderr: Data("mac: your Mac's port \(port) is at 127.0.0.1:\(port) here until this command ends\n".utf8),
                               code: 0, forwardPort: port)
        case "screen":
            return .refused("mac: screen control runs through computer use; ask for it in the chat", code: 127)
        default:
            // Any other Mac command (or `open` beyond what's safe below Full): the backend
            // routed it to the host, which only Full Access does.
            guard roots != nil else { return .refused("mac: the command this call belongs to has ended") }
            return await hostCommand(argv, asRoot: false, runId: runId, cwd: cwd, stdin: stdin)
        }
    }

    // MARK: open

    private func open(_ plan: OpenPlan, roots: [String]?) async -> BridgeReply {
        switch plan.kind {
        case .webPage:
            guard let url = Self.webURL(plan.target), effects.openURL(url) else {
                return .refused("mac: that isn't a web address the browser can open", code: 1)
            }
            return BridgeReply(code: 0)
        case .reveal:
            guard let roots else { return .refused("mac: the command this call belongs to has ended") }
            switch Self.recheckFolder(plan.target, roots: roots) {
            case .failure(let why): return .refused("mac: \(why)")
            case .success(let url):
                effects.reveal(url)
                return BridgeReply(code: 0)
            }
        case .viewCopy:
            guard let roots else { return .refused("mac: the command this call belongs to has ended") }
            let target = plan.target
            let folder = viewCopies
            let copied = await Task.detached { Self.makeViewCopy(of: target, roots: roots, into: folder) }.value
            switch copied {
            case .failure(let why): return .refused("mac: \(why)")
            case .success(let copy):
                return effects.openFile(copy) ? BridgeReply(code: 0) : .refused("mac: no app could show that file", code: 1)
            }
        }
    }

    /// A strict http(s) URL with a host and no credentials (the backend's `_WEB_URL`).
    nonisolated static func webURL(_ text: String) -> URL? {
        guard !text.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
              let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }),
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    enum Recheck<T: Sendable>: Sendable { case success(T), failure(String) }

    /// The granted folders as real paths (a root may itself be spelled through a link).
    nonisolated static func realRoots(_ roots: [String]) -> [String] {
        roots.compactMap { root in
            guard let resolved = realpath(root, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    nonisolated static func isInside(_ path: String, roots: [String]) -> Bool {
        realRoots(roots).contains { root in
            path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
        }
    }

    nonisolated static func recheckFolder(_ target: String, roots: [String]) -> Recheck<URL> {
        guard target.hasPrefix("/"), !target.contains("\0"), isInside(target, roots: roots) else {
            return .failure("that folder isn't in a folder you gave the agent")
        }
        let fd = Darwin.open(target, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return .failure("that folder changed or has a link in its path") }
        defer { close(fd) }
        let suffix = (target as NSString).pathExtension.lowercased()
        var info = stat()
        let isBundle = bundleSuffixes.contains(suffix)
            || fstatat(fd, "Contents/Info.plist", &info, AT_SYMLINK_NOFOLLOW) == 0
        guard !isBundle else { return .failure("that's an app or bundle; it isn't revealed") }
        return .success(URL(fileURLWithPath: target, isDirectory: true))
    }

    /// Re-checks the file at use and copies it, through the descriptor that checked it, to
    /// `<folder>/<uuid>/<name>` (read-only). Old copies (a day) are cleared on the way.
    nonisolated static func makeViewCopy(of target: String, roots: [String], into folder: URL) -> Recheck<URL> {
        guard target.hasPrefix("/"), !target.contains("\0"), isInside(target, roots: roots) else {
            return .failure("that file isn't in a folder you gave the agent")
        }
        let name = (target as NSString).lastPathComponent
        guard viewable.contains((name as NSString).pathExtension.lowercased()) else {
            return .failure("that kind of file isn't opened from the agent's environment")
        }
        let source = Darwin.open(target, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard source >= 0 else { return .failure("that file changed or has a link in its path") }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .failure("that isn't a regular file anymore")
        }
        guard info.st_mode & 0o111 == 0 else { return .failure("that file is executable; it isn't opened") }
        guard Int64(info.st_size) <= maxViewCopyBytes else { return .failure("that file is too large to show") }
        clearOldCopies(in: folder)
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure("couldn't make a copy to show")
        }
        let copy = directory.appendingPathComponent(name)
        let destination = Darwin.open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard destination >= 0 else { return .failure("couldn't make a copy to show") }
        var ok = true
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var total: Int64 = 0
        copying: while true {
            let n = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            guard n > 0 else { ok = n == 0; break }
            total += Int64(n)
            guard total <= maxViewCopyBytes else { ok = false; break }
            var offset = 0
            while offset < n {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, n - offset) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { ok = false; break copying }
                offset += written
            }
        }
        ok = ok && fchmod(destination, 0o400) == 0
        close(destination)
        guard ok else {
            try? FileManager.default.removeItem(at: directory)
            return .failure("couldn't make a copy to show")
        }
        return .success(copy)
    }

    nonisolated static func clearOldCopies(in folder: URL, olderThan age: TimeInterval = 86_400) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for entry in entries {
            let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            guard created < cutoff else { continue }
            // A copy is read-only; make it removable first.
            if let files = try? manager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                for file in files { chmod(file.path, 0o600) }
            }
            try? manager.removeItem(at: entry)
        }
    }
}
#endif
