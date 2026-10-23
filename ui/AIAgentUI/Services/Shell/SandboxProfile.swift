#if os(macOS)
import Darwin
import Foundation

/// Builds the `sandbox-exec` (SBPL) profile the chat shell runs under. The
/// sandbox is the backstop that holds even when the command classifier
/// misjudges a command.
///
/// Rule order matters: in SBPL a LATER matching rule wins. The profile is
///  1. `(allow default)`: reads, exec, IPC (the shell must work normally);
///  2. `(deny file-write*)`: no writes at all ...
///  3. ... except `writeRoots`, the temporary folder, `/dev/null`, `/dev/tty`,
///     the shell's own PTY and its already-open descriptors;
///  4. `deniedWrites` (sensitive home paths) AND the repo/dir files the owner's
///     own tools auto-execute (`.git/hooks`, `.git/config`, `.envrc`, …; C2)
///     are denied again, inside the roots too;
///  5. `extraWritePaths` (approved by the owner) are re-allowed: a folder (or
///     a path that doesn't exist yet) as a subtree, an existing file exactly;
///  5b. Ruling 77: the step-4 denies are emitted AGAIN, so a subtree grant
///     never re-opens a protected path beneath it (`D/.ssh`, `D/.zshrc`,
///     `D/Library`, `D/repo/.git/hooks`, …); then an approved path that is
///     ITSELF protected (named exactly, e.g. `<repo>/.git/config` for Ruling
///     60, or the new `<dest>/.git` of a `git init`) is re-allowed, alone;
///  6. `hardDeniedWrites` (the session's control folder) are denied last, so
///     nothing can re-allow them;
///  7. no other terminal is read/write-able, only the shell's own pty (I5);
///  8. no signalling outside this sandbox (I4) and no Apple Events;
///  9. `(deny mach-lookup)` with an allowlist of only the services the tools
///     need — so cfprefsd, LaunchServices, securityd, the pasteboard,
///     nsurlsessiond and launchd stay out of reach (Ruling 29);
/// 10. `(deny network*)` unless `allowNetwork`.
///
/// Every path is resolved to its real path (the kernel matches resolved
/// paths: `/var` is `/private/var`) and escaped for an SBPL string literal, so
/// a path with a quote or backslash can't break out of the profile.
enum SandboxProfile {
    /// The last path component that stands for "every top-level dot entry of
    /// the parent folder" (`~/.zshrc`, `~/.ssh`, …) in `deniedWrites`.
    static let dotEntriesComponent = ".*"

    /// `<folder>/.*`: denies writes to every top-level dot entry of `folder`.
    static func dotEntries(in folder: URL) -> URL {
        folder.appendingPathComponent(dotEntriesComponent, isDirectory: false)
    }

    /// The owner's sensitive home paths: top-level dotfiles (shell profiles
    /// included), `~/.ssh`, `~/.config` and `~/Library` (Keychains,
    /// LaunchAgents, preferences).
    static func defaultDeniedWrites(home: URL) -> [URL] {
        [dotEntries(in: home),
         home.appendingPathComponent(".ssh", isDirectory: true),
         home.appendingPathComponent(".config", isDirectory: true),
         home.appendingPathComponent("Library", isDirectory: true)]
    }

    /// Mach services bash and the standard CLI tools need. Derived empirically
    /// (ShellMachLookupTests): with everything else denied, `ls -l`, `whoami`
    /// and `id` need user/group name resolution; the rest work with none.
    static let baseMachServices = [
        "com.apple.system.opendirectoryd.libinfo",
        "com.apple.system.opendirectoryd.membership",
        "com.apple.sysmond",                      // I8: pgrep/process listing
    ]

    /// Expands an ASCII string into a case-insensitive SBPL regex fragment.
    /// `(?i)` is NOT honoured by the sandbox's regex engine (it fails OPEN), and
    /// the fs is case-insensitive (APFS), so `.GIT/config` would otherwise be a
    /// write to the real `.git/config` that a lowercase pattern misses.
    static func ci(_ s: String) -> String {
        s.map { c -> String in
            if c.isLetter, let lower = c.lowercased().first, let upper = c.uppercased().first, lower != upper {
                return "[\(lower)\(upper)]"
            }
            return String(c)
        }.joined()
    }

    /// C2 (Rulings 48, 57): files the OWNER's own tools auto-execute from a repo
    /// or directory. Denied as writes anywhere under the roots (case-insensitive,
    /// matching the kernel-resolved path):
    /// - the `.git` entry ITSELF (`/\.git$`) — so it can't be created, renamed
    ///   (source or dest), deleted, symlinked or replaced by a gitfile;
    /// - `.git/{config,hooks,info,commondir,worktrees,modules}` at the top and
    ///   `.git/modules/.../{…}` at any submodule depth (`.*` crosses `/`);
    /// - `.envrc` / `.direnv` (direnv).
    /// `extraWritePaths` (approved) may re-allow a specific one for one run.
    /// Residual (documented): a bare repo dir NOT named `.git` is writable, but
    /// the owner's git only runs it if something points at it — which is denied
    /// — or the owner runs git inside it directly.
    static var autorunDenyRegexes: [String] { autorunRegexSources.map { "(regex \(quote($0)))" } }

    static var autorunRegexSources: [String] {
        [#"/\."# + ci("git") + "$"] + gitChildRegexSources
            + [#"/\."# + ci("envrc") + "$", #"/\."# + ci("direnv") + "(/|$)"]
    }

    /// The auto-run children of any `.git` (top level and nested submodules).
    static var gitChildRegexSources: [String] {
        let g = ci("git")
        let sub = ["config", "hooks", "info", "commondir", "worktrees", "modules"].map(ci).joined(separator: "|")
        let subNested = ["config", "hooks", "info", "commondir", "worktrees"].map(ci).joined(separator: "|")
        return [
            #"/\."# + g + "/(" + sub + ")(/|$)",
            #"/\."# + g + "/" + ci("modules") + "/.*/(" + subNested + ")(/|$)",
        ]
    }

    static var gitChildDenyRegexes: [String] { gitChildRegexSources.map { "(regex \(quote($0)))" } }

    /// A repository/dir auto-run path (C2): a `.git` entry or child, `.envrc`, `.direnv`.
    static func isAutorunProtected(_ url: URL) -> Bool {
        guard let real = canonicalPath(url.path) else { return false }
        return autorunPatterns.contains { $0.firstMatch(in: real, range: NSRange(real.startIndex..., in: real)) != nil }
    }

    /// Every `.git` entry itself (any case).
    static var gitEntryDenyRegex: String { "(regex \(quote(#"/\."# + ci("git") + "$")))" }

    /// The path's last component is `.git` (any case).
    static func isGitDirectory(_ url: URL) -> Bool {
        (canonicalPath(url.path) ?? url.path).split(separator: "/").last?.lowercased() == ".git"
    }
    /// Added only for an approved network run: DNS and TLS trust evaluation.
    static let networkMachServices = [
        "com.apple.dnssd.service",
        "com.apple.trustd",
        "com.apple.trustd.agent",
    ]
    /// Added only for an approved `open` run (Ruling 27): LaunchServices.
    static let launchServicesMachServices = [
        "com.apple.coreservices.launchservicesd",
        "com.apple.coreservices.quarantine-resolver",
    ]
    static let launchServicesMachRegex = #"^com\.apple\.lsd\."#

    static func make(writeRoots: [URL], deniedWrites: [URL], extraWritePaths: [URL], allowNetwork: Bool,
                     allowOpen: Bool = false, tempDirectory: URL? = nil, ttyPath: String? = nil,
                     hardDeniedWrites: [URL] = [], gitCreation: URL? = nil,
                     gitConfigWrites: [URL] = []) -> String {
        var lines = ["(version 1)", "(allow default)", "(deny file-write*)"]

        var allowed: [String] = []
        for root in writeRoots { allowed += allowFilters(root, directory: true) }
        let temp = tempDirectory ?? FileManager.default.temporaryDirectory
        allowed += allowFilters(temp, directory: true)
        for device in ["/dev/null", "/dev/tty", "/dev/stdout", "/dev/stderr"] {
            allowed.append("(literal \(quote(device)))")
        }
        allowed.append("(regex #\"^/dev/fd/[0-9]+$\")")       // descriptors the shell already holds
        if let ttyPath, ttyPath.hasPrefix("/dev/") {
            allowed.append("(literal \(quote(canonicalPath(ttyPath) ?? ttyPath)))")
        }
        lines.append("(allow file-write* " + allowed.joined(separator: " ") + ")")

        // Sensitive home paths plus (C2, Ruling 48) the repo/dir files the
        // OWNER's unsandboxed tools auto-execute — git hooks and config, and
        // direnv — anywhere under the roots. The regex matches the path the
        // kernel checks (already resolved), so a symlink can't dodge it.
        let denied = deniedWrites.flatMap(denyFilters) + Self.autorunDenyRegexes
        lines.append("(deny file-write* " + denied.joined(separator: " ") + ")")

        // extraWritePaths (approved, per run) may re-allow a specific denied
        // path — e.g. `<repo>/.git/config` for one `git remote add`.
        // A `.git` is never granted here: only a NEW one, below (Ruling 77d).
        let extra = extraWritePaths.filter { !isGitDirectory($0) }
            .flatMap { allowFilters($0, directory: isGrantFolder($0)) }
        if !extraWritePaths.isEmpty || gitCreation != nil || !gitConfigWrites.isEmpty {
            if !extra.isEmpty { lines.append("(allow file-write* " + extra.joined(separator: " ") + ")") }
            // Ruling 77: a grant never re-opens anything protected beneath it …
            lines.append("(deny file-write* " + denied.joined(separator: " ") + ")")
            // … unless that exact protected path is the one the owner approved
            // (Ruling 77b): re-allowed EXACTLY (literal), never as a subtree. The one
            // exception is a new repository's `.git` (git init / clone, Rulings
            // 48/57): its entry and children are re-allowed, then the auto-run
            // children (config, hooks, info, commondir, worktrees, modules, nested
            // modules) are denied again; `.git/config` itself only when named.
            // Ruling 77f: ONLY the argv `git init`/`git clone` run (`gitCreation`) gets
            // that grant, and only for a `.git` that does not exist when it starts (an
            // existing repository only ever gets its exact `.git/config`, Rulings
            // 60/67). Its ENTRY may only be created, as a directory (77e), never
            // unlinked, renamed or replaced (77d); its config is git's own to write.
            let protectedExtras = extraWritePaths.filter { isProtected($0, deniedWrites: deniedWrites) }
            var lexists: Bool {
                var st = stat()
                return gitCreation.map { lstat($0.path, &st) == 0 } ?? true
            }
            let newGitDirs = gitCreation.flatMap { isGitDirectory($0) && !lexists ? [$0] : nil } ?? []
            let gitDirs = newGitDirs.flatMap { allowFilters($0, directory: true) }
            if !gitDirs.isEmpty {
                let entries = newGitDirs.flatMap { allowFilters($0, directory: false) }
                lines.append("(allow file-write* " + gitDirs.joined(separator: " ") + ")")
                lines.append("(deny file-write* " + (entries + [gitEntryDenyRegex]).joined(separator: " ") + ")")
                // Ruling 77e: the entry may only be created as a DIRECTORY (never a
                // symlink, a file or a gitfile).
                lines.append("(allow file-write-create " + entries.map {
                    "(require-all \($0) (vnode-type DIRECTORY))"
                }.joined(separator: " ") + ")")
                lines.append("(deny file-write* " + gitChildDenyRegexes.joined(separator: " ") + ")")
                let configs = newGitDirs.flatMap { allowFilters($0.appendingPathComponent("config"), directory: false) }
                lines.append("(allow file-write* " + configs.joined(separator: " ") + ")")
            }
            // Ruling 77g (J1): a repository's protected files (config, …) only through
            // the git argv run, as REGULAR FILES (config and its lock; never a symlink).
            let configFiles = gitConfigWrites.flatMap { config in
                [config, config.deletingLastPathComponent().appendingPathComponent("config.lock")]
                    .flatMap { allowFilters($0, directory: false) }
                    .map { "(require-all \($0) (vnode-type REGULAR-FILE))" }
            }
            if !configFiles.isEmpty { lines.append("(allow file-write* " + configFiles.joined(separator: " ") + ")") }
            // Exactly named protected home paths (Ruling 77b; 77g M8): a folder's
            // contents are writable but never its entry (no rename, unlink or
            // replace); a file only as a regular file. Repository auto-run files
            // never get one here.
            let exactPaths = protectedExtras.filter { !isGitDirectory($0) && !isAutorunProtected($0) }
            for path in exactPaths {
                let literal = allowFilters(path, directory: false)
                guard !literal.isEmpty else { continue }
                if isDirectory(path) {
                    lines.append("(allow file-write* " + allowFilters(path, directory: true).joined(separator: " ") + ")")
                    lines.append("(deny file-write* " + literal.joined(separator: " ") + ")")
                } else {
                    lines.append("(allow file-write* " + literal.map {
                        "(require-all \($0) (vnode-type REGULAR-FILE))" }.joined(separator: " ") + ")")
                }
            }
        }

        let hard = hardDeniedWrites.flatMap(denyFilters)
        if !hard.isEmpty { lines.append("(deny file-write* " + hard.joined(separator: " ") + ")") }

        // I5: no other terminal is readable or writable (keystroke theft), only
        // the shell's own pty.
        let ownTty = ttyPath.flatMap { $0.hasPrefix("/dev/") ? (canonicalPath($0) ?? $0) : nil }
        lines.append("(deny file-read* (regex #\"^/dev/ttys[0-9]+$\") (literal \"/dev/ptmx\"))")
        lines.append("(deny file-write* (regex #\"^/dev/ttys[0-9]+$\") (literal \"/dev/ptmx\"))")
        if let ownTty {
            lines.append("(allow file-read* (literal \(quote(ownTty))))")
            lines.append("(allow file-write* (literal \(quote(ownTty))))")
        }

        // I4: no signalling processes outside this sandbox (e.g. `kill -9 -1`);
        // in-shell kills of the session's own jobs still work.
        lines.append("(deny signal)")
        lines.append("(allow signal (target same-sandbox))")

        lines.append("(deny appleevent-send)")

        // Ruling 29: deny all mach-lookups, then allow only the services the
        // tools need. This keeps LaunchServices/lsd (unless `open` is
        // approved), cfprefsd (defaults), securityd / SecurityServer
        // (Keychain), nsurlsessiond, the pasteboard and launchd job
        // submission out of reach by default — later rules win in SBPL.
        lines.append("(deny mach-lookup)")
        var machGlobal = Self.baseMachServices
        if allowNetwork { machGlobal += Self.networkMachServices }
        if allowOpen { machGlobal += Self.launchServicesMachServices }
        var machAllow = machGlobal.map { "(global-name \(quote($0)))" }
        if allowOpen { machAllow.append("(global-name-regex \(quote(Self.launchServicesMachRegex)))") }
        lines.append("(allow mach-lookup " + machAllow.joined(separator: " ") + ")")

        if !allowNetwork { lines.append("(deny network*)") }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Filters

    /// Allow rules use the resolved path only (that is what the kernel checks).
    /// A path whose real location can't be determined is not allowed at all.
    private static func allowFilters(_ url: URL, directory: Bool) -> [String] {
        guard url.isFileURL, let real = canonicalPath(url.path) else { return [] }
        return [directory ? "(subpath \(quote(real)))" : "(literal \(quote(real)))"]
    }

    /// Deny rules cover the resolved path AND the path as given, so a symlink
    /// in either never opens a hole.
    private static func denyFilters(_ url: URL) -> [String] {
        guard url.isFileURL else { return [] }
        if url.lastPathComponent == dotEntriesComponent {
            let parent = url.deletingLastPathComponent().path
            return spellings([canonicalPath(parent), lexical(parent)]).map {
                "(regex \(quote("^" + regexEscape($0 == "/" ? "" : $0) + "/\\.")))"
            }
        }
        return spellings([canonicalPath(url.path), lexical(url.path)]).map { "(subpath \(quote($0)))" }
    }

    /// Ruling 77b: every spelling of a path, with its `/System/Volumes/Data`
    /// firmlink form too, so a deny can't be dodged by the other spelling.
    static let dataVolume = "/System/Volumes/Data"

    private static func spellings(_ paths: [String?]) -> [String] {
        var out = Set<String>()
        for case let path? in paths {
            out.insert(path)
            if path.hasPrefix("/"), !path.lowercased().hasPrefix(dataVolume.lowercased() + "/") {
                out.insert(dataVolume + (path == "/" ? "" : path))
            }
        }
        return out.sorted()
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// A grant covers a subtree for an existing folder AND for a path that doesn't
    /// exist yet (a folder the command creates: an extract / clone target);
    /// only an existing non-folder is granted exactly. Protected entries beneath
    /// stay denied either way (Ruling 77, step 5b).
    static func isGrantFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return !exists || isDir.boolValue
    }

    /// Ruling 77: `url` itself is a protected path: a denied home path or inside
    /// one, a top-level home dot entry, or a repo/dir auto-run file (C2). Case-
    /// insensitive (APFS); a false positive only re-allows exactly the approved path.
    static func isProtected(_ url: URL, deniedWrites: [URL]) -> Bool {
        guard let real = canonicalPath(url.path) else { return false }
        let path = real.lowercased()
        for denied in deniedWrites {
            if denied.lastPathComponent == dotEntriesComponent {
                for parent in Set([canonicalPath(denied.deletingLastPathComponent().path),
                                   lexical(denied.deletingLastPathComponent().path)].compactMap { $0 }) {
                    if path.hasPrefix((parent == "/" ? "" : parent.lowercased()) + "/.") { return true }
                }
                continue
            }
            for root in Set([canonicalPath(denied.path), lexical(denied.path)].compactMap { $0 }) {
                let r = root.lowercased()
                if path == r || path.hasPrefix(r + "/") { return true }
            }
        }
        return autorunPatterns.contains { regex in
            regex.firstMatch(in: real, range: NSRange(real.startIndex..., in: real)) != nil
        }
    }

    /// The C2 auto-run patterns, compiled (the same text as `autorunDenyRegexes`).
    private static let autorunPatterns: [NSRegularExpression] = autorunRegexSources.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    // MARK: Paths and escaping

    /// An SBPL string literal: backslashes and double quotes escaped.
    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    /// Escapes every regex metacharacter so the path matches literally.
    static func regexEscape(_ s: String) -> String {
        let meta = Set("\\^$.|?*+()[]{}")
        var out = ""
        for ch in s {
            if meta.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    private static func lexical(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let standardized = (path as NSString).standardizingPath
        return standardized.isEmpty ? nil : standardized
    }

    /// The real path: the longest existing prefix resolved with `realpath(3)`,
    /// plus the components that don't exist yet. nil for a relative path, a
    /// path with a NUL, or a not-yet-existing tail containing `.`/`..`.
    static func canonicalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var components = (path as NSString).pathComponents.filter { $0 != "/" }
        var tail: [String] = []
        while true {
            let candidate = "/" + components.joined(separator: "/")
            if let resolved = realpathString(candidate) {
                if tail.contains(where: { $0 == "." || $0 == ".." }) { return nil }
                let joined = ([resolved == "/" ? "" : resolved] + tail.reversed()).joined(separator: "/")
                return joined.isEmpty ? "/" : joined
            }
            guard let last = components.popLast() else { return nil }
            tail.append(last)
        }
    }

    private static func realpathString(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
#endif
